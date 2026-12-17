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

local LABEL_KEYS = { "spellName", "name", "label" }
local REM_KEYS = { "remaining", "timeRemaining" }

local function PickPlainString(tbl, keys)
    if type(tbl) ~= "table" then return nil end
    for i = 1, #keys do
        local v = tbl[keys[i]]
        if type(v) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(v)) and type(v) == "string" and v ~= "" then
            return v
        end
    end
    return nil
end

local function PickPlainPositiveNumber(tbl, keys)
    if type(tbl) ~= "table" then return nil end
    for i = 1, #keys do
        local v = tbl[keys[i]]
        if type(v) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(v)) and type(v) == "number" and v == v and v > 0 then
            return v
        end
    end
    return nil
end

local function ResolveRemainingSeconds(ev)
    local direct = PickPlainPositiveNumber(ev, REM_KEYS)
    if direct then
        return direct
    end
    -- Only derive from duration when a plain startTime is also provided (never freeze on raw total duration)
    local st = ev.startTime
    local dur = ev.duration
    if type(st) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(st)) and type(st) == "number" and st == st
        and type(dur) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(dur)) and type(dur) == "number" and dur == dur and dur > 0
    then
        local ga = ns.Api and ns.Api.GameAdapters
        local now = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
        if type(now) == "number" and now > 0 then
            local rem = (st + dur) - now
            if rem > 0 then
                return rem
            end
        end
    end
    return nil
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
    for _, rawItem in ipairs(rawList) do
        local ev = nil
        local fallbackId = nil
        if type(rawItem) == "table" then
            ev = rawItem
        elseif type(rawItem) == "number" and (not ns.Api.SafeAPI.IsSecret(rawItem)) then
            -- P2-2: Real 12.1 C_EncounterTimeline.GetEventList() returns numeric event IDs -> resolve via GetEventInfo & GetEventTimeRemaining
            fallbackId = rawItem
            local info = nil
            if type(etNs.GetEventInfo) == "function" then
                local okInfo, rawInfo = pcall(etNs.GetEventInfo, rawItem)
                if okInfo and (not ns.Api.SafeAPI.IsSecret(rawInfo)) and type(rawInfo) == "table" then
                    info = rawInfo
                end
            end
            local remVal = nil
            if type(etNs.GetEventTimeRemaining) == "function" then
                local okRem, rawRem = pcall(etNs.GetEventTimeRemaining, rawItem)
                if okRem and (not ns.Api.SafeAPI.IsSecret(rawRem)) and type(rawRem) == "number" and rawRem == rawRem then
                    remVal = rawRem
                end
            end
            if type(info) == "table" then
                ev = {
                    id = rawItem,
                    label = info.label or info.spellName or info.name or info.text or info.title,
                    remaining = remVal or info.remaining or info.timeRemaining or info.remainingDuration,
                    startTime = info.startTime,
                    duration = info.duration,
                }
            end
        end
        if type(ev) == "table" then
            local rawLabel = PickPlainString(ev, LABEL_KEYS)
            local rawRem = ResolveRemainingSeconds(ev)
            if type(rawLabel) == "string" and type(rawRem) == "number" and rawRem > 0 then
                local rawId = ev.id
                local safeId = (type(rawId) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(rawId)) and type(rawId) == "number")
                    and rawId or (fallbackId or (#out + 1))
                out[#out + 1] = {
                    id = safeId,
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
