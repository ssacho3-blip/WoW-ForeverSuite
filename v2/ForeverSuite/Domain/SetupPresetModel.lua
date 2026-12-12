-- Module: Domain/SetupPresetModel.lua
-- Responsibility: Curated Playstyle Presets (leveling/dungeon/economy/minimal), Undo key planning,
--                 and 5-minute Quick-Start command hints for /fs setup onboarding.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local ipairs = ipairs
local type = type
local tostring = tostring
local string_lower = string.lower
local string_gsub = string.gsub
local table_concat = table.concat

local SetupPresetModel = {}
ns.Domain.SetupPresetModel = SetupPresetModel

local PRESETS = {
    {
        id = "leveling",
        shortLabel = "레벨링",
        label = "레벨링 · 퀘스트 집중 (추천)",
        summary = "현재 지역 퀘스트 자동 추적 · 업글 화살표 · 낚시 HUD",
        settings = {
            { section = "ui",         key = "showHuds",            value = true },
            { section = "ui",         key = "showQuickDock",       value = true },
            { section = "ui",         key = "showWorldMapPins",    value = true },
            { section = "ui",         key = "tooltipUpgradeArrow", value = true },
            { section = "quest",      key = "currentZoneOnly",     value = true },
            { section = "quest",      key = "compactMode",         value = false },
            { section = "quest",      key = "autoAccept",          value = true },
            { section = "quest",      key = "autoTurnIn",          value = true },
            { section = "quest",      key = "autoSuperTrack",      value = true },
            { section = "combat",     key = "showConsumablesBar",  value = false },
            { section = "profession", key = "showFishingCard",     value = true },
        },
    },
    {
        id = "dungeon",
        shortLabel = "인던·레이드",
        label = "인던 · 레이드 전투 집중",
        summary = "소모품 바 · 위협/보스 타이머 · 파티 그리드 · 전투 중 퀘스트 페이드",
        settings = {
            { section = "ui",         key = "showHuds",            value = true },
            { section = "ui",         key = "tooltipBossDrops",    value = true },
            { section = "quest",      key = "combatFade",          value = true },
            { section = "combat",     key = "showEncounterTimer",  value = true },
            { section = "combat",     key = "showThreatMeter",     value = true },
            { section = "combat",     key = "showConsumablesBar",  value = true },
            { section = "combat",     key = "showPartyGrid",       value = true },
            { section = "combat",     key = "buffReminder",        value = true },
            { section = "profession", key = "showFishingCard",     value = false },
        },
    },
    {
        id = "economy",
        shortLabel = "생활·골드",
        label = "골드 파밍 · 낚시 · 채집 생활",
        summary = "낚시/어군 레이더 · 채집 추적 알림 · 안전 우편 수령 · 잡템 자동 판매",
        settings = {
            { section = "ui",         key = "showHuds",            value = true },
            { section = "ui",         key = "worldMapFishingPools", value = true },
            { section = "profession", key = "showFishingCard",     value = true },
            { section = "profession", key = "autoTrackFindFish",   value = true },
            { section = "profession", key = "gatheringTrackAlert", value = true },
            { section = "qol",        key = "mailboxSafeOpen",     value = true },
            { section = "merchant",   key = "autoSellJunk",        value = true },
            { section = "combat",     key = "showConsumablesBar",  value = false },
        },
    },
    {
        id = "minimal",
        shortLabel = "미니멀",
        label = "미니멀 · 외부 애드온 공존 경량",
        summary = "컴팩트 추적기 + 툴팁 보강만 유지 · 보조 HUD 최소화",
        settings = {
            { section = "ui",         key = "showHuds",            value = true },
            { section = "ui",         key = "showQuickDock",       value = false },
            { section = "ui",         key = "enhanceTooltips",     value = true },
            { section = "quest",      key = "compactMode",         value = true },
            { section = "combat",     key = "showThreatMeter",     value = false },
            { section = "combat",     key = "showConsumablesBar",  value = false },
            { section = "combat",     key = "showPartyGrid",       value = false },
            { section = "profession", key = "showFishingCard",     value = false },
        },
    },
}

local PRESET_BY_ID = {}
for _, p in ipairs(PRESETS) do
    PRESET_BY_ID[p.id] = p
end

local QUICK_START_HINTS = {
    { cmd = "/fs",      desc = "통합 허브" },
    { cmd = "/fs k",    desc = "명령 팔레트" },
    { cmd = "/fs bis",  desc = "맞춤 장비" },
    { cmd = "/fs gold", desc = "골드 파밍" },
    { cmd = "/fs move", desc = "HUD 이동" },
}

function SetupPresetModel.NormalizePresetId(raw)
    if type(raw) ~= "string" then
        return nil
    end
    local clean = string_gsub(string_lower(raw), "^%s*(.-)%s*$", "%1")
    if PRESET_BY_ID[clean] then
        return clean
    end
    return nil
end

function SetupPresetModel.GetPresets()
    local out = {}
    for i, p in ipairs(PRESETS) do
        out[i] = p
    end
    return out
end

function SetupPresetModel.GetPreset(rawId)
    local id = SetupPresetModel.NormalizePresetId(rawId)
    if not id then
        return nil
    end
    return PRESET_BY_ID[id]
end

function SetupPresetModel.GetDefaultPresetId()
    return "leveling"
end

function SetupPresetModel.BuildUndoKeys(rawId)
    local preset = SetupPresetModel.GetPreset(rawId)
    if not preset then
        return {}
    end
    local keys = {}
    local seen = {}
    for _, item in ipairs(preset.settings) do
        local k = item.section .. "." .. item.key
        if not seen[k] then
            seen[k] = true
            keys[#keys + 1] = { section = item.section, key = item.key }
        end
    end
    return keys
end

function SetupPresetModel.GetQuickStartHints()
    local out = {}
    for i, h in ipairs(QUICK_START_HINTS) do
        out[i] = h
    end
    return out
end

function SetupPresetModel.FormatQuickStartLine()
    local parts = {}
    for _, h in ipairs(QUICK_START_HINTS) do
        parts[#parts + 1] = h.cmd .. " " .. h.desc
    end
    return table_concat(parts, " · ")
end

function SetupPresetModel.FormatPresetSummary(rawId)
    local preset = SetupPresetModel.GetPreset(rawId)
    if not preset then
        return "미선택 (테마·폰트 정렬만 적용)"
    end
    return preset.label .. " (" .. tostring(#preset.settings) .. "항목)"
end
