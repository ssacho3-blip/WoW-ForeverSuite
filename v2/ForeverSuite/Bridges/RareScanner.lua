-- Module: Bridges/RareScanner.lua
-- Responsibility: License-compliant coexistence bridge for RareScanner_FOREVER (All Rights Reserved).
--                 NEVER extracts or redistributes RareScanner's proprietary DB; instead detects RareScanner,
--                 yields rare_alerts + world_map_rare_pins cleanly (0 duplicate pins/alerts), and exposes
--                 an OOC-safe 1-click `/rs route` trigger helper.
-- Layer: Bridges (Rank 3: depends ONLY on Domain, Api, Secure; zero Blizzard/UI/Features references).
local _, ns = ...
ns.Bridges = ns.Bridges or {}

local type = type
local pcall = pcall

local RareScannerBridge = {}
ns.Bridges.RareScanner = RareScannerBridge

function RareScannerBridge:IsInstalled()
    if ns.Bridges.BridgeHost and ns.Bridges.BridgeHost:GetState("rare_scanner") == "YIELDED" then
        return true
    end
    if ns.Api and ns.Api.AddonProbe and type(ns.Api.AddonProbe.IsLoaded) == "function" then
        return ns.Api.AddonProbe.IsLoaded("RareScanner") == true
    end
    return false
end

function RareScannerBridge:ShouldYieldRarePins()
    if ns.Bridges.BridgeHost and type(ns.Bridges.BridgeHost.IsFeatureYielded) == "function" then
        if ns.Bridges.BridgeHost:IsFeatureYielded("world_map_rare_pins")
            or ns.Bridges.BridgeHost:IsFeatureYielded("rare_alerts")
        then
            return true
        end
    end
    return self:IsInstalled()
end

-- OOC-safe 1-click `/rs route` trigger when RareScanner is installed (Zero-Taint, Fail-Closed).
function RareScannerBridge:TriggerRoute()
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if not self:IsInstalled() then
        return false, "NOT_INSTALLED"
    end
    local slashMap = _G.SlashCmdList
    if type(slashMap) == "table" then
        local fn = slashMap["RARESCANNER"] or slashMap["RARESCANNER_CMD"] or slashMap["RS"]
        if type(fn) == "function" then
            local ok = pcall(fn, "route")
            return ok == true, ok and "OK" or "FAILED"
        end
    end
    return false, "SLASH_UNAVAILABLE"
end

ns.Bridges.BridgeHost:Register({
    id = "rare_scanner",
    target = "RareScanner",
    mode = "yield",
    protected = false,
    yields = { "rare_alerts", "world_map_rare_pins" },
})
