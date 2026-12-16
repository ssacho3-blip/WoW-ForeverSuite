-- Module: Domain/RaidPrepModel.lua
-- Responsibility: Pure Lua 5.1 OOC Raid Prep & Doping evaluator (5/10/20/40-player rosters):
--                 class buffs (FORT/MOTW/INT/BLESS), Flask/Elixir (incl. Forever Natural Flasks),
--                 Food, Soulstone count, and Fail-Closed C_Secrets protection (never accuses unreadable auras or in-combat).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local string_find = string.find
local string_lower = string.lower
local table_concat = table.concat

local RaidPrepModel = {}
ns.Domain.RaidPrepModel = RaidPrepModel

RaidPrepModel.CLASS_BUFF_GROUPS = {
    {
        id = "FORT",
        label = "인내",
        castingClass = "PRIEST",
        requiresMana = false,
        spellIds = { 1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564, 25389, 25392 },
        names = { "신의 권능: 인내", "인내의 기원", "power word: fortitude", "prayer of fortitude" },
    },
    {
        id = "MOTW",
        label = "야생",
        castingClass = "DRUID",
        requiresMana = false,
        spellIds = { 1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850, 26990, 26991 },
        names = { "야생의 징표", "야생의 선물", "mark of the wild", "gift of the wild" },
    },
    {
        id = "INT",
        label = "지능",
        castingClass = "MAGE",
        requiresMana = true,
        spellIds = { 1459, 1460, 1461, 10156, 10157, 23028, 27126, 27127 },
        names = { "신비한 지능", "신비한 총명함", "arcane intellect", "arcane brilliance" },
    },
    {
        id = "BLESS",
        label = "축복",
        castingClass = "PALADIN",
        requiresMana = false,
        spellIds = {
            19740, 19834, 19835, 19836, 19837, 19838, 25291, 25782,
            19742, 19850, 19852, 19853, 19854, 25290, 25894,
            20217, 25898, 1038, 25895, 19977, 19978, 19979, 25890,
            20911, 20912, 20913, 20914, 25899,
        },
        names = {
            "힘의 축복", "지혜의 축복", "왕의 축복", "구원의 축복", "빛의 축복", "성역의 축복",
            "blessing of", "greater blessing of",
        },
    },
}

RaidPrepModel.FLASK_ELIXIR_TOKENS = {
    "자연의 정확성", "자연의 공격성", "자연의 정밀함", "자연의 신속함",
    "natural accuracy", "natural aggression", "natural precision", "natural swiftness",
    "자연의 영약", "natural flask",
    "티탄의 영약", "티탄", "titans",
    "강력한 마력의 영약", "강력한 마력", "supreme power",
    "순수한 지혜의 영약", "순수한 지혜", "distilled wisdom",
    "영약", "비약", "flask", "elixir",
    "살쾡이", "mongoose", "거인의 비약", "giants", "마도사의 피", "mageblood",
    "상급 비전", "greater arcane", "최상급 방어", "superior defense",
}

RaidPrepModel.FOOD_TOKENS = {
    "포만감", "well fed", "기운 회복", "체력 및 정신력 증가", "마나 회복",
}

RaidPrepModel.SOULSTONE_TOKENS = {
    "영혼석", "soulstone",
}

local MANA_CLASSES = {
    MAGE = true,
    PRIEST = true,
    WARLOCK = true,
    PALADIN = true,
    SHAMAN = true,
    DRUID = true,
    HUNTER = true,
}

local function MatchAura(auras, spellIds, tokens)
    if type(auras) ~= "table" then return false end
    for i = 1, #auras do
        local a = auras[i]
        if type(a) == "table" then
            local sid = a.spellId
            if type(sid) == "number" and sid > 0 and type(spellIds) == "table" then
                for j = 1, #spellIds do
                    if spellIds[j] == sid then
                        return true
                    end
                end
            end
            local nm = a.name
            if type(nm) == "string" and nm ~= "" and type(tokens) == "table" then
                local low = string_lower(nm)
                for j = 1, #tokens do
                    if string_find(low, tokens[j], 1, true) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- Pure Fail-Closed raid prep evaluator (OOC only).
function RaidPrepModel.EvaluateRaidPrep(members, opts)
    opts = type(opts) == "table" and opts or {}
    local out = {
        status = "OK",
        totalChecked = 0,
        readableCount = 0,
        unknownCount = 0,
        offlineCount = 0,
        deadCount = 0,
        flaskOk = 0,
        foodOk = 0,
        soulstoneCount = 0,
        hasWarlock = false,
        activeClassBuffs = {},
        missingFlask = {},
        missingFood = {},
        missingClassBuffs = { FORT = {}, MOTW = {}, INT = {}, BLESS = {} },
        rows = {},
    }

    if opts.inCombat == true then
        out.status = "IN_COMBAT"
        return out
    end
    if type(members) ~= "table" or #members == 0 then
        out.status = "EMPTY"
        return out
    end

    local presentClasses = {}
    for i = 1, #members do
        local m = members[i]
        if type(m) == "table" and m.online ~= false and type(m.classFile) == "string" then
            presentClasses[m.classFile] = true
        end
    end
    out.hasWarlock = presentClasses.WARLOCK == true

    local activeGroups = {}
    for i = 1, #RaidPrepModel.CLASS_BUFF_GROUPS do
        local g = RaidPrepModel.CLASS_BUFF_GROUPS[i]
        if presentClasses[g.castingClass] then
            activeGroups[#activeGroups + 1] = g
            out.activeClassBuffs[#out.activeClassBuffs + 1] = g.id
        end
    end

    for i = 1, #members do
        local m = members[i]
        if type(m) == "table" then
            out.totalChecked = out.totalChecked + 1
            local name = (type(m.name) == "string" and m.name ~= "") and m.name or ("멤버" .. tostring(i))
            local cls = type(m.classFile) == "string" and m.classFile or "UNKNOWN"
            local online = (m.online ~= false)
            local dead = (m.dead == true)
            local readable = (m.aurasReadable == true) and online and (not dead)

            local row = {
                name = name,
                classFile = cls,
                online = online,
                dead = dead,
                readable = readable,
                hasFlask = nil,
                hasFood = nil,
                hasSoulstone = false,
                missingBuffs = {},
            }

            if not online then
                out.offlineCount = out.offlineCount + 1
            elseif dead then
                out.deadCount = out.deadCount + 1
            elseif not readable then
                -- Fail-Closed: Secret / unreadable auras MUST NEVER accuse the player
                out.unknownCount = out.unknownCount + 1
            else
                out.readableCount = out.readableCount + 1
                local auras = m.auras
                local hasFlask = MatchAura(auras, nil, RaidPrepModel.FLASK_ELIXIR_TOKENS)
                local hasFood = MatchAura(auras, nil, RaidPrepModel.FOOD_TOKENS)
                local hasSS = MatchAura(auras, { 20707 }, RaidPrepModel.SOULSTONE_TOKENS)
                row.hasFlask = hasFlask
                row.hasFood = hasFood
                row.hasSoulstone = hasSS

                if hasFlask then
                    out.flaskOk = out.flaskOk + 1
                else
                    out.missingFlask[#out.missingFlask + 1] = name
                end
                if hasFood then
                    out.foodOk = out.foodOk + 1
                else
                    out.missingFood[#out.missingFood + 1] = name
                end
                if hasSS then
                    out.soulstoneCount = out.soulstoneCount + 1
                end

                for gIdx = 1, #activeGroups do
                    local g = activeGroups[gIdx]
                    local needed = (not g.requiresMana) or (MANA_CLASSES[cls] == true)
                    if needed then
                        local hasB = MatchAura(auras, g.spellIds, g.names)
                        if not hasB then
                            row.missingBuffs[#row.missingBuffs + 1] = g.label
                            local bucket = out.missingClassBuffs[g.id]
                            if bucket then
                                bucket[#bucket + 1] = name
                            end
                        end
                    end
                end
            end

            out.rows[#out.rows + 1] = row
        end
    end

    return out
end

local function TruncateList(names, maxNames)
    if type(names) ~= "table" or #names == 0 then return "" end
    local cap = maxNames or 4
    local picked = {}
    for i = 1, #names do
        if i <= cap then
            picked[#picked + 1] = names[i]
        end
    end
    local s = table_concat(picked, ",")
    if #names > cap then
        s = s .. " 외" .. tostring(#names - cap)
    end
    return s
end

-- Formats a compact Korean chat summary (<= maxBytes, default 240) safe for /ra or /p.
function RaidPrepModel.FormatMissingPrepReport(summary, maxBytes)
    if type(summary) ~= "table" then return "" end
    if summary.status == "IN_COMBAT" then
        return "[ForeverSuite] 전투 중 도핑 점검을 일시 중지했습니다."
    end
    local limit = (type(maxBytes) == "number" and maxBytes >= 60) and maxBytes or 240
    local parts = {}

    if type(summary.missingFlask) == "table" and #summary.missingFlask > 0 then
        parts[#parts + 1] = "영약/비약(" .. tostring(#summary.missingFlask) .. "): " .. TruncateList(summary.missingFlask, 3)
    end
    if type(summary.missingFood) == "table" and #summary.missingFood > 0 then
        parts[#parts + 1] = "음식(" .. tostring(#summary.missingFood) .. "): " .. TruncateList(summary.missingFood, 3)
    end

    for i = 1, #RaidPrepModel.CLASS_BUFF_GROUPS do
        local g = RaidPrepModel.CLASS_BUFF_GROUPS[i]
        local miss = summary.missingClassBuffs and summary.missingClassBuffs[g.id]
        if type(miss) == "table" and #miss > 0 then
            parts[#parts + 1] = g.label .. "(" .. tostring(#miss) .. "): " .. TruncateList(miss, 3)
        end
    end

    if summary.hasWarlock and (summary.soulstoneCount or 0) == 0 then
        parts[#parts + 1] = "영혼석 0"
    end

    if #parts == 0 then
        if (summary.unknownCount or 0) > 0 then
            return "[도핑점검] 확인된 인원 모두 준비 완료 (미확인 " .. tostring(summary.unknownCount) .. "명)"
        end
        return "[도핑점검] 전원 영약·음식·직업버프 준비 완료!"
    end

    local prefix = "[도핑점검] "
    local msg = prefix
    local function TruncateUtf8Bytes(s, maxB)
        if #s <= maxB then return s end
        local idx, lastGood, len = 1, 0, #s
        while idx <= len do
            local b = string.byte(s, idx)
            local step = (b >= 240 and 4) or (b >= 224 and 3) or (b >= 192 and 2) or 1
            if (idx + step - 1) > maxB then break end
            lastGood = idx + step - 1
            idx = idx + step
        end
        return lastGood > 0 and string.sub(s, 1, lastGood) or ""
    end
    for i = 1, #parts do
        local seg = (i == 1) and parts[i] or (" · " .. parts[i])
        if (#msg + #seg) <= limit then
            msg = msg .. seg
        elseif i == 1 then
            msg = TruncateUtf8Bytes(prefix .. parts[1], limit)
            break
        else
            break
        end
    end
    return msg
end
