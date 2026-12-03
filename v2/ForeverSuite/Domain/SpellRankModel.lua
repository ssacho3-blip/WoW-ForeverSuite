-- Module: Domain/SpellRankModel.lua
-- Responsibility: Pure action-bar outdated spell rank audit & upgrade planning model (Zero WoW APIs).
--                 Enforces spell-family disambiguation (Fail-Closed on ambiguous duplicate ranks/families).
-- Layer: Domain (pure Lua 5.1; no Blizzard globals, no Frame calls).
local _, ns = ...
ns.Domain = ns.Domain or {}

local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local tostring = tostring
local type = type
local math_floor = math.floor
local table_sort = table.sort
local string_match = string.match

local SpellRankModel = {}
ns.Domain.SpellRankModel = SpellRankModel

local function IsValidIntegralSlot(slot)
    return type(slot) == "number" and slot == slot and slot >= 1 and slot <= 120 and math_floor(slot) == slot
end

local function IsValidSpellID(id)
    return type(id) == "number" and id == id and id >= 1 and math_floor(id) == id
end

-- Extract integer rank from Korean ("12 레벨", "12 등급", "12단계") or English ("Rank 12") subtext.
function SpellRankModel.ParseRankNumber(subtext)
    if type(subtext) ~= "string" or subtext == "" then
        return nil
    end
    local n = string_match(subtext, "(%d+)%s*레벨")
        or string_match(subtext, "(%d+)%s*등급")
        or string_match(subtext, "(%d+)%s*단계")
        or string_match(subtext, "[Rr][Aa][Nn][Kk]%s*(%d+)")
    local num = n and tonumber(n) or nil
    if num and num >= 1 and num <= 99 and math_floor(num) == num then
        return num
    end
    return nil
end

-- Build highest known rank lookup keyed by spell name from known spellbook entries:
-- knownSpells = { { spellID = number, name = string, subtext = string, rank = number?, skillLine = string? }, ... }
-- Fail-Closed: if two distinct spellIDs share the same (name, rank) OR distinct non-empty skillLines share a name,
-- the name is marked ambiguous and excluded from automatic upgrade recommendations.
function SpellRankModel.BuildMaxRankMap(knownSpells)
    local byName = {}
    local ranksSeen = {}
    local lineSeen = {}
    local ambiguous = {}
    if type(knownSpells) ~= "table" then
        return byName, ambiguous
    end
    for _, sp in ipairs(knownSpells) do
        if type(sp) == "table" and type(sp.name) == "string" and sp.name ~= "" and IsValidSpellID(sp.spellID) then
            local rk = (type(sp.rank) == "number" and sp.rank >= 1 and math_floor(sp.rank) == sp.rank)
                and sp.rank or SpellRankModel.ParseRankNumber(sp.subtext)
            if rk and rk >= 1 then
                local nm = sp.name
                ranksSeen[nm] = ranksSeen[nm] or {}
                local prevIdAtRank = ranksSeen[nm][rk]
                if prevIdAtRank and prevIdAtRank ~= sp.spellID then
                    ambiguous[nm] = true
                else
                    ranksSeen[nm][rk] = sp.spellID
                end
                if type(sp.skillLine) == "string" and sp.skillLine ~= "" then
                    if lineSeen[nm] and lineSeen[nm] ~= sp.skillLine then
                        ambiguous[nm] = true
                    else
                        lineSeen[nm] = sp.skillLine
                    end
                end
                local cur = byName[nm]
                if (not cur) or rk > cur.rank then
                    byName[nm] = {
                        spellID = sp.spellID,
                        name = nm,
                        rank = rk,
                        skillLine = (type(sp.skillLine) == "string" and sp.skillLine ~= "") and sp.skillLine or "",
                        familyKey = ((type(sp.skillLine) == "string" and sp.skillLine ~= "") and (sp.skillLine .. ":" .. nm)) or nm,
                        subtext = tostring(sp.subtext or (tostring(rk) .. " 레벨")),
                    }
                end
            end
        end
    end
    for nm in pairs(ambiguous) do
        byName[nm] = nil
    end
    return byName, ambiguous
end

-- Audit action bar spell slots against highest known unambiguous ranks.
-- actionSlots = { { slot = number, spellID = number, name = string, subtext = string, rank = number? }, ... }
-- ignoredSet = { [familyKey or spellName] = true } (optional; e.g. intentional downranked heals/Frostbolt Rank 1)
function SpellRankModel.AuditActionSlots(actionSlots, maxRankMap, ignoredSet)
    local outdated = {}
    local ignoredCount = 0
    if type(actionSlots) ~= "table" or type(maxRankMap) ~= "table" then
        return outdated, ignoredCount
    end
    local ign = type(ignoredSet) == "table" and ignoredSet or {}
    for _, act in ipairs(actionSlots) do
        if type(act) == "table" and IsValidIntegralSlot(act.slot)
            and type(act.name) == "string" and act.name ~= ""
            and IsValidSpellID(act.spellID)
        then
            local curRank = (type(act.rank) == "number" and act.rank >= 1 and math_floor(act.rank) == act.rank)
                and act.rank or SpellRankModel.ParseRankNumber(act.subtext)
            local best = maxRankMap[act.name]
            if curRank and best and best.rank > curRank and best.spellID ~= act.spellID then
                local famKey = best.familyKey or act.name
                if ign[famKey] == true or ign[act.name] == true then
                    ignoredCount = ignoredCount + 1
                else
                    outdated[#outdated + 1] = {
                        slot = act.slot,
                        name = act.name,
                        familyKey = famKey,
                        skillLine = best.skillLine or "",
                        currentSpellID = act.spellID,
                        currentRank = curRank,
                        currentSubtext = tostring(act.subtext or (tostring(curRank) .. " 레벨")),
                        maxSpellID = best.spellID,
                        maxRank = best.rank,
                        maxSubtext = best.subtext,
                        upgradeDelta = best.rank - curRank,
                    }
                end
            end
        end
    end
    table_sort(outdated, function(a, b)
        if a.slot ~= b.slot then return a.slot < b.slot end
        return a.name < b.name
    end)
    return outdated, ignoredCount
end

-- Human-readable bar/button label for WoW Classic 1..120 action slot numbers.
function SpellRankModel.FormatSlotLabel(slot)
    if not IsValidIntegralSlot(slot) then return "슬롯 ?" end
    local bar = ((slot - 1) - ((slot - 1) % 12)) / 12 + 1
    local btn = ((slot - 1) % 12) + 1
    return "바 " .. tostring(bar) .. " · " .. tostring(btn) .. "번"
end
