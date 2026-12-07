-- Module: Api/Compat121.lua
-- Responsibility: Single 1-time runtime feature-detection registry for WoW 12.1 (Interface 16001) native C++ APIs:
--                 C_CurveUtil, UnitHealPredictionCalculator, C_EncounterTimeline/Warnings, C_CooldownViewer, C_DamageMeter.
--                 Zero unverified direct globals; 100% Fail-Closed when absent on older/mock builds.
-- Layer: Api
local _, ns = ...
ns.Api = ns.Api or {}

local type = type
local tostring = tostring

local Compat121 = {
    _cached = nil,
}
ns.Api.Compat121 = Compat121

function Compat121:GetNamespace(globalName)
    if type(globalName) ~= "string" or globalName == "" then
        return nil
    end
    if ns.Api.AddonProbe and type(ns.Api.AddonProbe.GetGlobal) == "function" then
        return ns.Api.AddonProbe.GetGlobal(globalName)
    end
    return rawget(_G, globalName)
end

function Compat121:Reset()
    self._cached = nil
end

function Compat121:GetCapabilities(forceRefresh)
    if self._cached and not forceRefresh then
        return self._cached
    end
    local curveNs = self:GetNamespace("C_CurveUtil")
    local etNs = self:GetNamespace("C_EncounterTimeline")
    local ewNs = self:GetNamespace("C_EncounterWarnings")
    local cvNs = self:GetNamespace("C_CooldownViewer")
    local dmNs = self:GetNamespace("C_DamageMeter")
    local createHealCalc = self:GetNamespace("CreateUnitHealPredictionCalculator")
    local detailHealPred = self:GetNamespace("UnitGetDetailedHealPrediction")

    local caps = {
        curveUtil = (type(curveNs) == "table" and type(curveNs.CreateColorCurve) == "function"),
        healPrediction = (type(createHealCalc) == "function" and type(detailHealPred) == "function"),
        encounterTimeline = (type(etNs) == "table") and (
            type(etNs.GetEventList) == "function"
            or type(etNs.GetUpcomingEvents) == "function"
            or type(etNs.GetCurrentEventList) == "function"
        ),
        encounterWarnings = (type(ewNs) == "table"),
        cooldownViewer = (type(cvNs) == "table") and (
            type(cvNs.GetCooldownViewerCategorySet) == "function"
            or type(cvNs.GetCooldownViewerCooldownInfo) == "function"
        ),
        damageMeter = (type(dmNs) == "table") and (
            type(dmNs.GetCombatSessionFromType) == "function"
            or type(dmNs.GetAvailableCombatSessions) == "function"
        ),
    }
    self._cached = caps
    return caps
end

function Compat121:FormatDiagnosticSummary(forceRefresh)
    local c = self:GetCapabilities(forceRefresh)
    local function mark(flag) return flag and "ON" or "OFF" end
    return "12.1 API: Curve=" .. mark(c.curveUtil)
        .. " · HealCalc=" .. mark(c.healPrediction)
        .. " · Timeline=" .. mark(c.encounterTimeline)
        .. " · Warnings=" .. mark(c.encounterWarnings)
        .. " · CDViewer=" .. mark(c.cooldownViewer)
        .. " · DmgMeter=" .. mark(c.damageMeter)
end
