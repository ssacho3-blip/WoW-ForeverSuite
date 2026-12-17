-- Module: Features/WorldBuffModule.lua
-- Responsibility: World Buff drop yell listener & cooldown tracker with automatic yield to NovaWorldBuffs.
-- Layer: Features (pure domain logic in Domain/WorldBuffModel; zero raw CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local ipairs = ipairs
local tostring = tostring

local WorldBuffModule = {
    initialized = false,
}
ns.Features.WorldBuffModule = WorldBuffModule

function WorldBuffModule:IsYielded()
    return ns.Api and ns.Api.SafeAPI
        and type(ns.Api.SafeAPI.IsAddOnLoadedByName) == "function"
        and ns.Api.SafeAPI.IsAddOnLoadedByName("NovaWorldBuffs") == true
end

function WorldBuffModule:Init()
    self.initialized = true
    return true
end

function WorldBuffModule:GetStore()
    local ps = ns.Api and ns.Api.ProfileStore
    if not ps then return {} end
    local st = ps:GetState("worldBuffTimers")
    if type(st) ~= "table" then
        st = {}
    end
    return st
end

function WorldBuffModule:GetScopeKey()
    local model = ns.Domain and ns.Domain.WorldBuffModel
    local realm = ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetCanonicalRealm) == "function"
        and ns.Api.SafeAPI.GetCanonicalRealm() or "ForeverKR"
    local faction = ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerFaction) == "function"
        and ns.Api.GameAdapters.GetPlayerFaction() or "Neutral"
    if model and type(model.MakeScopeKey) == "function" then
        return model.MakeScopeKey(realm, faction)
    end
    return tostring(realm) .. ":" .. tostring(faction)
end

function WorldBuffModule:OnMonsterYell(msg, speaker)
    if self:IsYielded() then
        return false, "YIELDED"
    end
    if ns.Api and ns.Api.SafeAPI then
        if ns.Api.SafeAPI.IsSecret(msg) or ns.Api.SafeAPI.IsSecret(speaker) then
            return false, "SECRET"
        end
    end
    -- Guard: boss combat yells inside dungeons/raids (e.g., Onyxia's Lair / BWL) must NEVER trigger city World Buff timers
    if type(_G.IsInInstance) == "function" then
        local okInst, inInst, instType = pcall(_G.IsInInstance)
        if not okInst or ns.Api.SafeAPI.IsSecret(inInst) or ns.Api.SafeAPI.IsSecret(instType) then
            return false, "INSTANCE_UNVERIFIABLE"
        end
        if inInst == true and instType ~= "none" then
            return false, "IN_INSTANCE"
        end
    end
    local model = ns.Domain and ns.Domain.WorldBuffModel
    if not (model and type(model.MatchBossYell) == "function") then
        return false, "NO_MODEL"
    end
    local matched = model.MatchBossYell(msg, speaker)
    if not matched then
        return false, "NO_MATCH"
    end
    local nowSec = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetEpochTimestamp) == "function"
        and ns.Api.GameAdapters.GetEpochTimestamp() or 0
    if type(nowSec) ~= "number" or nowSec <= 0 then
        return false, "NO_CLOCK"
    end
    local origStore = self:GetStore()
    local store = {}
    for k, v in pairs(origStore) do
        if type(k) == "string" and string.find(k, ":", 1, true) and type(v) == "table" then
            store[k] = v
        end
    end
    local faction = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerFaction) == "function"
        and ns.Api.GameAdapters.GetPlayerFaction() or nil
    local scopeKey = self:GetScopeKey()
    if not model.RecordDrop(store, matched.id, nowSec, faction, speaker, scopeKey) then
        return false, "RECORD_FAILED"
    end
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        ns.Api.ProfileStore:SetState("worldBuffTimers", store)
    end
    if matched.cooldownSec > 0 then
        ns.Api.SafeAPI.Print("월드버프 관측: " .. tostring(matched.label) .. " 드랍 감지 (다음 쿨다운 " .. model.FormatRemaining(matched.cooldownSec) .. ")")
    else
        ns.Api.SafeAPI.Print("월드버프 관측: " .. tostring(matched.label) .. " 드랍 감지")
    end
    return true, tostring(matched.id)
end

function WorldBuffModule:GetSummaryText()
    if self:IsYielded() then
        return "월드버프: NovaWorldBuffs 연동 중"
    end
    local model = ns.Domain and ns.Domain.WorldBuffModel
    if not model then return "월드버프: 집계 없음" end
    local nowSec = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetEpochTimestamp) == "function"
        and ns.Api.GameAdapters.GetEpochTimestamp() or 0
    local states = model.GetCooldownStates(self:GetStore(), nowSec, self:GetScopeKey())
    return model.FormatSummaryLine(states)
end

function WorldBuffModule:PrintStatus()
    if self:IsYielded() then
        ns.Api.SafeAPI.Print("월드버프 타이머: NovaWorldBuffs가 로드되어 자동 양보 중입니다.")
        return false, "YIELDED"
    end
    local model = ns.Domain and ns.Domain.WorldBuffModel
    if not model then return false, "NO_MODEL" end
    local nowSec = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetEpochTimestamp) == "function"
        and ns.Api.GameAdapters.GetEpochTimestamp() or 0
    local states = model.GetCooldownStates(self:GetStore(), nowSec, self:GetScopeKey())
    ns.Api.SafeAPI.Print("=== 월드버프 쿨다운 현황 ===")
    for _, st in ipairs(states) do
        local statusTxt = "미관측"
        if st.cooldownSec == 0 and type(st.lastDropAt) == "number" then
            statusTxt = "관측됨 (고정 쿨다운 없음)"
        elseif st.ready == true then
            statusTxt = "드랍 가능"
        elseif type(st.remainingSec) == "number" then
            statusTxt = "남은 쿨 " .. model.FormatRemaining(st.remainingSec)
        end
        ns.Api.SafeAPI.Print(" - " .. tostring(st.label) .. ": " .. statusTxt)
    end
    return true
end
