-- Module: Bridges/EncounterTimelineBridge.lua
-- Responsibility: Read-only WoW 12.1 C_EncounterTimeline / C_EncounterWarnings bridge.
--                 Zero CLEU parsing, zero Secure frame mutation; auto-yields when DBM-Core or BigWigs is loaded.
-- Layer: Bridges (Rank 3: depends ONLY on Domain, Api, Secure).
local _, ns = ...
ns.Bridges = ns.Bridges or {}

local type = type
local pcall = pcall
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local table_sort = table.sort

local EncounterTimelineBridge = {}
ns.Bridges.EncounterTimelineBridge = EncounterTimelineBridge

function EncounterTimelineBridge:IsYielded()
    local probe = ns.Api and ns.Api.AddonProbe
    if probe and type(probe.IsLoaded) == "function" then
        if probe.IsLoaded("DBM-Core") or probe.IsLoaded("BigWigs") then
            return true
        end
    end
    return false
end

function EncounterTimelineBridge:IsAvailable()
    if self:IsYielded() then
        return false
    end
    local c121 = ns.Api and ns.Api.Compat121
    if not c121 then
        return false
    end
    local caps = c121:GetCapabilities()
    return caps.encounterTimeline == true
end

-- Returns normalized upcoming encounter events ({ id, label, remainingSec, source = "native_121" }) or {} Fail-Closed.
function EncounterTimelineBridge:GetUpcomingEvents(limit)
    local out = {}
    if not self:IsAvailable() then
        return out
    end
    local etNs = ns.Api.Compat121:GetNamespace("C_EncounterTimeline")
    if type(etNs) ~= "table" then
        return out
    end
    local fn = etNs.GetEventList or etNs.GetUpcomingEvents or etNs.GetCurrentEventList
    if type(fn) ~= "function" then
        return out
    end
    local ok, rawList = pcall(fn)
    if (not ok) or type(rawList) ~= "table" then
        return out
    end
    local cap = (type(limit) == "number" and limit >= 1) and math_floor(limit) or 3
    for _, ev in ipairs(rawList) do
        if type(ev) == "table" then
            local rawLabel = ev.spellName or ev.name or ev.label
            local rawRem = ev.remaining or ev.timeRemaining or ev.duration
            if (not ns.Api.SafeAPI.IsSecret(rawLabel)) and type(rawLabel) == "string" and rawLabel ~= ""
                and (not ns.Api.SafeAPI.IsSecret(rawRem)) and type(rawRem) == "number" and rawRem == rawRem and rawRem > 0
            then
                out[#out + 1] = {
                    id = (not ns.Api.SafeAPI.IsSecret(ev.id) and type(ev.id) == "number") and ev.id or #out + 1,
                    label = rawLabel,
                    remainingSec = rawRem,
                    source = "native_121",
                }
            end
        end
    end
    table_sort(out, function(a, b)
        if a.remainingSec ~= b.remainingSec then return a.remainingSec < b.remainingSec end
        return tostring(a.label) < tostring(b.label)
    end)
    while #out > cap do
        out[#out] = nil
    end
    return out
end

function EncounterTimelineBridge:FormatNextSummary(limit)
    local evs = self:GetUpcomingEvents(limit or 2)
    if #evs == 0 then
        return nil
    end
    local parts = {}
    for i = 1, #evs do
        parts[#parts + 1] = evs[i].label .. " " .. tostring(math_floor(evs[i].remainingSec + 0.5)) .. "s"
    end
    return "예고: " .. table.concat(parts, " · ")
end
