-- Module: Domain/BossBriefingModel.lua
-- Responsibility: Pure Lua 5.1 boss tactics role filter (all/tank/healer/dps), 1-click raid/party
--                 chat briefing formatter (<= 220 bytes/line), and anti-spam broadcast cooldown guard.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local tostring = tostring
local string_find = string.find
local string_lower = string.lower
local string_sub = string.sub
local string_gmatch = string.gmatch
local table_concat = table.concat

local BossBriefingModel = {
    ROLES = { "all", "tank", "healer", "dps" },
    ROLE_LABELS = {
        all = "전체",
        tank = "탱커",
        healer = "힐러",
        dps = "딜러",
    },
    DEFAULT_COOLDOWN_SEC = 5,
}
ns.Domain.BossBriefingModel = BossBriefingModel

local ROLE_KEYWORDS = {
    tank = { "탱", "도발", "교대", "인계", "어그로", "머리", "방향", "생존기", "방어", "tank", "taunt", "swap" },
    healer = { "힐", "치유", "해제", "디버프", "광역", "마나", "보호막", "공포", "heal", "dispel", "cleanse" },
    dps = { "딜", "점사", "차단", "토템", "쫄", "산개", "바닥", "회피", "광폭", "dps", "interrupt", "spread", "add" },
}

local function TruncateUtf8Bytes(str, maxBytes)
    local s = tostring(str or "")
    local limit = maxBytes or 220
    if #s <= limit then return s end
    local i = 1
    local lastGood = 0
    local len = #s
    while i <= len do
        local b = string.byte(s, i)
        local step = 1
        if b >= 240 then step = 4
        elseif b >= 224 then step = 3
        elseif b >= 192 then step = 2
        end
        if (i + step - 1) > limit then
            break
        end
        lastGood = i + step - 1
        i = i + step
    end
    if lastGood <= 0 then return "" end
    return string_sub(s, 1, lastGood)
end

local function NormalizeRole(role)
    if type(role) ~= "string" then return "all" end
    local r = string_lower(role)
    if r == "tank" or r == "탱" or r == "탱커" then return "tank" end
    if r == "healer" or r == "heal" or r == "힐" or r == "힐러" then return "healer" end
    if r == "dps" or r == "딜" or r == "딜러" then return "dps" end
    return "all"
end

local function ExtractRoleSentence(text, role)
    if type(text) ~= "string" or text == "" then return "" end
    local kws = ROLE_KEYWORDS[role]
    if type(kws) ~= "table" then return text end
    local matched = {}
    for seg in string_gmatch(text, "[^%.!\n]+") do
        local trimmed = seg:match("^%s*(.-)%s*$") or ""
        if trimmed ~= "" then
            local low = string_lower(trimmed)
            for i = 1, #kws do
                if string_find(low, kws[i], 1, true) then
                    matched[#matched + 1] = trimmed
                    break
                end
            end
        end
    end
    if #matched > 0 then
        return table_concat(matched, " · ")
    end
    return text
end

local function CleanStrategyText(raw)
    if type(raw) ~= "string" then return "" end
    local s = raw:gsub("^%s+", ""):gsub("%s+$", "")
    if s == "" then return "" end
    -- Filter placeholder / source-only disclaimers so briefings never broadcast fabricated/unverified copy
    local low = string_lower(s)
    if string_find(s, "공략 미확인", 1, true)
        or string_find(s, "추후 업데이트", 1, true)
        or string_find(s, "공개 전리품 자료", 1, true)
        or string_find(s, "클래식 전리품 참고", 1, true)
        or string_find(low, "tbd", 1, true)
        or s:match("^출처%s*[:：].*$")
    then
        return ""
    end
    -- Strip trailing source tags like "(출처: ...)"
    s = s:gsub("%s*%(%s*출처%s*[:：][^%)]*%)", "")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

function BossBriefingModel.BuildRoleBriefing(bossEntry, role)
    if type(bossEntry) ~= "table" then return "" end
    local normRole = NormalizeRole(role)
    local tips = type(bossEntry.roleTips) == "table" and bossEntry.roleTips or nil

    if normRole ~= "all" and tips and type(tips[normRole]) == "string" and tips[normRole] ~= "" then
        return tips[normRole]
    end

    -- P2-9: Include real pack `tip` field (384/394 bosses in Pack_dungeon_bosses_01.lua & T1 raids store tactics in `tip`!)
    -- Note: Use explicit fixed loop bound (1..5), NEVER `#candidates` on a sparse Lua table containing leading nils!
    local candidates = {
        [1] = bossEntry.summary,
        [2] = bossEntry.tactics,
        [3] = bossEntry.mechanics,
        [4] = bossEntry.tip,
        [5] = bossEntry.note,
    }
    local rawSummary = ""
    for i = 1, 5 do
        local cleaned = CleanStrategyText(candidates[i])
        if cleaned ~= "" then
            rawSummary = cleaned
            break
        end
    end

    if normRole == "all" then
        if tips then
            local parts = {}
            if type(tips.tank) == "string" and tips.tank ~= "" then parts[#parts + 1] = "[탱] " .. tips.tank end
            if type(tips.healer) == "string" and tips.healer ~= "" then parts[#parts + 1] = "[힐] " .. tips.healer end
            if type(tips.dps) == "string" and tips.dps ~= "" then parts[#parts + 1] = "[딜] " .. tips.dps end
            if #parts > 0 then
                return table_concat(parts, " / ")
            end
        end
        return rawSummary
    end

    return ExtractRoleSentence(rawSummary, normRole)
end

function BossBriefingModel.BuildChatLines(bossEntry, role, maxLines)
    if type(bossEntry) ~= "table" then return {} end
    local normRole = NormalizeRole(role)
    local cap = (type(maxLines) == "number" and maxLines >= 1 and maxLines <= 5) and maxLines or 3
    local bossName = (type(bossEntry.name) == "string" and bossEntry.name ~= "") and bossEntry.name or (bossEntry.title or "보스")
    local roleTag = BossBriefingModel.ROLE_LABELS[normRole] or "전체"

    local lines = {}
    local tips = type(bossEntry.roleTips) == "table" and bossEntry.roleTips or nil
    if normRole == "all" and tips and (tips.tank or tips.healer or tips.dps) then
        local order = {
            { key = "tank", tag = "탱" },
            { key = "healer", tag = "힐" },
            { key = "dps", tag = "딜" },
        }
        for i = 1, #order do
            local t = tips[order[i].key]
            if type(t) == "string" and t ~= "" and #lines < cap then
                local prefix = (i == 1) and ("[" .. bossName .. "] ") or ""
                lines[#lines + 1] = TruncateUtf8Bytes(prefix .. "[" .. order[i].tag .. "] " .. t, 220)
            end
        end
        if #lines > 0 then return lines end
    end

    local body = BossBriefingModel.BuildRoleBriefing(bossEntry, normRole)
    if body == "" then
        -- P2-9: Zero Fabricated Status — return empty lines (EMPTY_BRIEFING) instead of broadcasting placeholder text!
        return {}
    end
    local header = "[" .. bossName .. " · " .. roleTag .. "] "
    local combined = header .. body
    if #combined <= 220 or cap == 1 then
        lines[1] = TruncateUtf8Bytes(combined, 220)
        return lines
    end

    -- Split cleanly across up to cap lines
    local idx = 1
    for seg in string_gmatch(body, "[^%.!\n]+") do
        local trimmed = seg:match("^%s*(.-)%s*$") or ""
        if trimmed ~= "" and #lines < cap then
            local pfx = (idx == 1) and header or ("  - ")
            lines[#lines + 1] = TruncateUtf8Bytes(pfx .. trimmed, 220)
            idx = idx + 1
        end
    end
    if #lines == 0 then
        lines[1] = TruncateUtf8Bytes(combined, 220)
    end
    return lines
end

function BossBriefingModel.CanBroadcast(nowSec, lastSentSec, cooldownSec)
    local cd = (type(cooldownSec) == "number" and cooldownSec >= 0) and cooldownSec or BossBriefingModel.DEFAULT_COOLDOWN_SEC
    if type(nowSec) ~= "number" or nowSec ~= nowSec then return false end
    if type(lastSentSec) ~= "number" or lastSentSec ~= lastSentSec then return true end
    return (nowSec - lastSentSec) >= cd
end
