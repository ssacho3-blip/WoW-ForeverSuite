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

-- Format positive copper amount into concise Korean currency ("3골 45실", "80실", "50동").
-- Returns nil on missing/zero/negative input (Zero Fabricated Status: never invents "0골").
function SpellRankModel.FormatCopper(copper)
    if type(copper) ~= "number" or copper ~= copper or copper <= 0 then
        return nil
    end
    local c = math_floor(copper + 0.5)
    local g = math_floor(c / 10000)
    local s = math_floor((c % 10000) / 100)
    local b = c % 100
    if g > 0 then
        return (s > 0) and (tostring(g) .. "골 " .. tostring(s) .. "실") or (tostring(g) .. "골")
    elseif s > 0 then
        return (b > 0) and (tostring(s) .. "실 " .. tostring(b) .. "동") or (tostring(s) .. "실")
    end
    return tostring(b) .. "동"
end

-- Summarize unlearned trainer spell costs for (playerClass, playerLevel) from training_prices pack.
-- Returns nil if trainingRows is unavailable/empty or playerClass/playerLevel invalid (Zero Fabricated Status).
function SpellRankModel.SummarizeTrainingCosts(trainingRows, playerClass, playerLevel, knownSpellSet)
    if type(trainingRows) ~= "table" or #trainingRows == 0 then
        return nil
    end
    if type(playerClass) ~= "string" or playerClass == "" then
        return nil
    end
    if type(playerLevel) ~= "number" or playerLevel ~= playerLevel or playerLevel < 1 then
        return nil
    end
    local cls = string.upper(playerClass)
    local lv = math_floor(playerLevel)
    local known = type(knownSpellSet) == "table" and knownSpellSet or {}

    local matchedClass = 0
    local unlearnedNow, copperNow = 0, 0
    local upcomingCount, copperUpcoming = 0, 0
    for _, row in ipairs(trainingRows) do
        if type(row) == "table" and row.class == cls
            and IsValidSpellID(row.spellID)
            and type(row.level) == "number" and row.level >= 1
            and type(row.costCopper) == "number" and row.costCopper > 0
        then
            matchedClass = matchedClass + 1
            if not known[row.spellID] then
                if row.level <= lv then
                    unlearnedNow = unlearnedNow + 1
                    copperNow = copperNow + math_floor(row.costCopper)
                elseif row.level <= (lv + 2) then
                    upcomingCount = upcomingCount + 1
                    copperUpcoming = copperUpcoming + math_floor(row.costCopper)
                end
            end
        end
    end
    if matchedClass == 0 then
        return nil
    end
    return {
        unlearnedCount = unlearnedNow,
        totalCopper = copperNow,
        totalFormatted = SpellRankModel.FormatCopper(copperNow),
        upcomingCount = upcomingCount,
        upcomingCopper = copperUpcoming,
        upcomingFormatted = SpellRankModel.FormatCopper(copperUpcoming),
    }
end

-- Explicit batch upgrade status classifier (NOOP | SUCCESS | PENDING | PARTIAL | FAILED).
function SpellRankModel.ClassifyUpgradeBatchStatus(upgraded, pending, failed, total)
    local t = tonumber(total) or 0
    local u = tonumber(upgraded) or 0
    local p = tonumber(pending) or 0
    local f = tonumber(failed) or 0
    if t <= 0 then return "NOOP" end
    if f > 0 and (u + p) == 0 then return "FAILED" end
    if f > 0 and (u + p) > 0 then return "PARTIAL" end
    if p > 0 then return "PENDING" end
    return "SUCCESS"
end

-- What's Training? style level-up unlock filter: returns exact spells newly unlocked at newLevel (not yet known).
function SpellRankModel.GetNewlyUnlockedAtLevel(trainingRows, playerClass, newLevel, knownSpellSet)
    if type(trainingRows) ~= "table" or #trainingRows == 0 then return nil end
    if type(playerClass) ~= "string" or playerClass == "" then return nil end
    if type(newLevel) ~= "number" or newLevel ~= newLevel or newLevel < 1 then return nil end

    local cls = string.upper(playerClass)
    local lv = math_floor(newLevel)
    local known = type(knownSpellSet) == "table" and knownSpellSet or {}
    local spells = {}
    local totalCopper = 0
    for _, row in ipairs(trainingRows) do
        if type(row) == "table" and row.class == cls
            and IsValidSpellID(row.spellID)
            and type(row.level) == "number" and math_floor(row.level) == lv
            and not known[row.spellID]
        then
            local cost = (type(row.costCopper) == "number" and row.costCopper > 0) and math_floor(row.costCopper) or 0
            totalCopper = totalCopper + cost
            spells[#spells + 1] = {
                spellID = row.spellID,
                level = lv,
                costCopper = cost,
                costFormatted = SpellRankModel.FormatCopper(cost),
            }
        end
    end
    table_sort(spells, function(a, b)
        if a.costCopper ~= b.costCopper then return a.costCopper > b.costCopper end
        return a.spellID < b.spellID
    end)
    return {
        level = lv,
        count = #spells,
        spells = spells,
        totalCopper = totalCopper,
        totalFormatted = SpellRankModel.FormatCopper(totalCopper),
    }
end

function SpellRankModel.FormatLevelUpMessage(unlockInfo, resolveNameFn)
    if type(unlockInfo) ~= "table" or (unlockInfo.count or 0) <= 0 then
        return nil
    end
    local names = {}
    local limit = (unlockInfo.count > 4) and 4 or unlockInfo.count
    for i = 1, limit do
        local sp = unlockInfo.spells[i]
        local nm = (type(resolveNameFn) == "function") and resolveNameFn(sp.spellID) or nil
        names[#names + 1] = (type(nm) == "string" and nm ~= "") and nm or ("#" .. tostring(sp.spellID))
    end
    local more = (unlockInfo.count > limit) and (" 외 " .. tostring(unlockInfo.count - limit) .. "건") or ""
    local costStr = unlockInfo.totalFormatted and (" · 총 " .. unlockInfo.totalFormatted) or ""
    return "Lv." .. tostring(unlockInfo.level) .. " 달성! 교관 신규 습득 스킬 "
        .. tostring(unlockInfo.count) .. "개" .. costStr .. ": " .. table.concat(names, ", ") .. more
end
