-- Module: Features/ConsumablesBarHud.lua
-- Responsibility: Nova Consumes Helper-style 1-click Consumables Bar controller (duplicate-eat guard, OOC CombatQueue sync,
--                 and level/class recommended consumables briefing via /fs consumes).
-- Layer: Features (delegates evaluation to Domain/ConsumablesModel and Secure buttons to Secure/ConsumablesBarFactory).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local ipairs = ipairs
local tostring = tostring

local ConsumablesBarHud = {
    lastStates = {},
    initialized = false,
}
ns.Features.ConsumablesBarHud = ConsumablesBarHud

local function CollectBagCounts()
    local counts = {}
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.ScanBagsAndBankCounts) == "function" then
        local c = ns.Api.GameAdapters.ScanBagsAndBankCounts(false)
        if type(c) == "table" then
            counts = c
        end
    end
    return counts
end

local function CollectPlayerBuffs()
    local buffs = {}
    if not (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerAurasSafe) == "function") then
        return buffs
    end
    local auras = ns.Api.GameAdapters.GetPlayerAurasSafe()
    if type(auras) ~= "table" then
        return buffs
    end
    local isSec = ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local now = (type(ns.Api.GameAdapters.GetMonotonicTime) == "function" and ns.Api.GameAdapters.GetMonotonicTime()) or 0
    for _, a in ipairs(auras) do
        if type(a) == "table" then
            local nm = a.name
            if (not (isSec and isSec(nm))) and type(nm) == "string" and nm ~= "" then
                local rem = nil
                local exp = a.expirationTime
                if (not (isSec and isSec(exp))) and type(exp) == "number" and exp == exp and exp > 0 and now > 0 then
                    rem = exp - now
                    if rem < 0 then rem = 0 end
                end
                buffs[#buffs + 1] = { name = nm, remainingSec = rem }
            end
        end
    end
    return buffs
end

function ConsumablesBarHud:Refresh()
    -- P0-1 / P1-1: Never scan bags/auras or capture stale closures during combat lockdown;
    -- defer a fresh post-combat recompute cleanly via CombatQueue:RunOrDefer.
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("consumablesBar:refresh", function()
                ConsumablesBarHud:Refresh()
            end)
        end
        return self.lastStates
    end

    local showBar = ns.Api.ProfileStore and ns.Api.ProfileStore:Get("combat", "showConsumablesBar") == true
    local cls = ns.Api.GameAdapters.GetPlayerClass()
    local lv = ns.Api.GameAdapters.GetPlayerLevel()
    local bagCounts = CollectBagCounts()
    local recs = ns.Domain.ConsumablesModel.GetRecommendedConsumables(cls, lv, nil, bagCounts)
    local states = ns.Domain.ConsumablesModel.EvaluateBarSlots(recs, bagCounts, CollectPlayerBuffs(), 300)
    self.lastStates = states

    ns.Secure.ConsumablesBarFactory:ApplySlots(states, showBar, function(itemID)
        return ns.Api.GameAdapters.GetItemIconSafe(itemID)
    end)
    return states
end

function ConsumablesBarHud:Toggle()
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false
    end
    local cur = ns.Api.ProfileStore:Get("combat", "showConsumablesBar") == true
    ns.Api.ProfileStore:Set("combat", "showConsumablesBar", not cur)
    self:Refresh()
    ns.Api.SafeAPI.Print("원클릭 소모품 바: " .. ((not cur) and "표시 (중복 섭취 방지 활성)" or "숨김"))
    return not cur
end

function ConsumablesBarHud:PrintRecommendations()
    local states = self:Refresh()
    ns.Api.SafeAPI.Print("=== 현재 레벨·직업 추천 소모품 (" .. tostring(#states) .. "종) ===")
    for _, st in ipairs(states) do
        local tag = (st.state == "ACTIVE_LOCKED") and "[적용중]" or ((st.state == "EXPIRING") and "[만료임박]" or ((st.state == "READY") and "[준비]" or "[미보유]"))
        ns.Api.SafeAPI.Print("  " .. tag .. " " .. tostring(st.item.name) .. " (보유 " .. tostring(st.count) .. "개)")
    end
    return states
end

function ConsumablesBarHud:Init()
    if self.initialized then return true end
    self.initialized = true
    self:Refresh()
    return true
end
