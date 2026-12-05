-- Module: Domain/AutoGreetingModel.lua
-- Responsibility: Pure Auto Greeting state machine (join / welcome / buff-thank), template expansion,
--                 strict cooldown boundary (now < expiresAt), and login/reload/raid burst suppression (Invariant I4).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local string_find = string.find
local string_gmatch = string.gmatch
local string_gsub = string.gsub
local string_lower = string.lower
local string_match = string.match

local AutoGreetingModel = {
    DEFAULTS = {
        join = "안녕하세요. {레벨}렙 {직업} 입니다.",
        welcome = "{이름}님 어서오세요!",
        buff = "{이름}님 {버프} 감사합니다!",
    },
    COOLDOWN_SEC = {
        join = 45,
        welcome = 15,
        buff = 60,
    },
    -- Passive party auras, totems, pet auras, and hunter aspects repeatedly drop and re-apply
    -- on range movement; never treat them as single-target cast buffs.
    DEFAULT_EXCLUDED_BUFFS = {
        "오라",
        "토템",
        "피의 서약",
        "무리의 우두머리",
        "치타의 무리",
        "야생의 상",
        "aura",
        "totem",
        "blood pact",
        "leader of the pack",
        "aspect of the pack",
        "aspect of the wild",
    },
    -- v6.11.1: Exact-match player-castable friendly class buffs (used ONLY when sourceUnit == nil;
    -- exact match prevents substring false positives on NPC/world buffs like "Blessing of Blackfathom").
    KNOWN_EXTERNAL_CLASS_BUFFS = {
        ["신의 권능: 인내"] = true, ["인내의 기원"] = true,
        ["power word: fortitude"] = true, ["prayer of fortitude"] = true,
        ["신비한 지능"] = true, ["신비한 총명함"] = true,
        ["arcane intellect"] = true, ["arcane brilliance"] = true,
        ["야생의 징표"] = true, ["야생의 선물"] = true,
        ["mark of the wild"] = true, ["gift of the wild"] = true,
        ["힘의 축복"] = true, ["상급 힘의 축복"] = true,
        ["지혜의 축복"] = true, ["상급 지혜의 축복"] = true,
        ["왕의 축복"] = true, ["상급 왕의 축복"] = true,
        ["구원의 축복"] = true, ["상급 구원의 축복"] = true,
        ["빛의 축복"] = true, ["상급 빛의 축복"] = true,
        ["성역의 축복"] = true, ["상급 성역의 축복"] = true,
        ["blessing of might"] = true, ["greater blessing of might"] = true,
        ["blessing of wisdom"] = true, ["greater blessing of wisdom"] = true,
        ["blessing of kings"] = true, ["greater blessing of kings"] = true,
        ["blessing of salvation"] = true, ["greater blessing of salvation"] = true,
        ["blessing of light"] = true, ["greater blessing of light"] = true,
        ["blessing of sanctuary"] = true, ["greater blessing of sanctuary"] = true,
        ["천상의 정신"] = true, ["정신력의 기원"] = true,
        ["divine spirit"] = true, ["prayer of spirit"] = true,
        ["어둠의 보호"] = true, ["암흑 보호의 기원"] = true,
        ["shadow protection"] = true, ["prayer of shadow protection"] = true,
        ["가시"] = true, ["thorns"] = true,
        ["수중 호흡"] = true, ["unending breath"] = true,
        ["수면 걷기"] = true, ["water walking"] = true,
    },
}
ns.Domain.AutoGreetingModel = AutoGreetingModel

function AutoGreetingModel.IsKnownExternalClassBuff(buffName)
    if type(buffName) ~= "string" or buffName == "" then
        return false
    end
    local trimmed = string_match(buffName, "^%s*(.-)%s*$") or ""
    return AutoGreetingModel.KNOWN_EXTERNAL_CLASS_BUFFS[string_lower(trimmed)] == true
end

function AutoGreetingModel.IsBuffExcluded(buffName, customCsv)
    if type(buffName) ~= "string" or buffName == "" then
        return false
    end
    local low = string_lower(buffName)
    for _, pat in ipairs(AutoGreetingModel.DEFAULT_EXCLUDED_BUFFS) do
        if string_find(low, pat, 1, true) then
            return true
        end
    end
    if type(customCsv) == "string" and customCsv ~= "" then
        for tok in string_gmatch(customCsv, "[^,]+") do
            local t = string_match(tok, "^%s*(.-)%s*$") or ""
            if t ~= "" and string_find(low, string_lower(t), 1, true) then
                return true
            end
        end
    end
    return false
end

function AutoGreetingModel.FormatTemplate(template, vars)
    local raw = (type(template) == "string" and template ~= "") and template or ""
    if raw == "" then
        return ""
    end
    local v = type(vars) == "table" and vars or {}
    local out = raw
    out = string_gsub(out, "{이름}", tostring(v.name or ""))
    out = string_gsub(out, "{레벨}", tostring(v.level or ""))
    out = string_gsub(out, "{직업}", tostring(v.className or ""))
    out = string_gsub(out, "{버프}", tostring(v.buffName or ""))
    -- Strip pipe escapes to prevent chat link/color injection
    out = string_gsub(out, "|", "")
    return out
end

-- Decides whether an auto-greeting is allowed right now (Fail-Closed on combat/lockdown/uninitialized/cooldown).
-- Cooldown boundary: blocked while now < expiresAt; allowed once now >= expiresAt.
function AutoGreetingModel.CanSend(kind, ctx, state)
    if type(ctx) ~= "table" or type(state) ~= "table" then
        return false, "INVALID_CTX"
    end
    if ctx.enabled ~= true then
        return false, "DISABLED"
    end
    if ctx.inCombat == true or ctx.chatLockdown == true then
        return false, "LOCKED"
    end
    if ctx.rosterSynced ~= true then
        return false, "ROSTER_NOT_SYNCED"
    end
    if type(ctx.now) ~= "number" then
        return false, "NO_CLOCK"
    end
    local cd = AutoGreetingModel.COOLDOWN_SEC[kind] or 30
    local key = (kind == "welcome" or kind == "buff")
        and (kind .. ":" .. tostring(ctx.targetKey or "")) or kind
    local expiresAt = state.cooldowns and state.cooldowns[key]
    if type(expiresAt) == "number" and ctx.now < expiresAt then
        return false, "COOLDOWN"
    end
    -- Suppress join/welcome burst inside raids unless explicitly allowed
    if (kind == "join" or kind == "welcome") and ctx.isRaid == true and ctx.allowInRaid ~= true then
        return false, "RAID_SUPPRESSED"
    end
    return true, "OK", key, ctx.now + cd
end
