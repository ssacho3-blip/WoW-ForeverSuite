-- Module: Bridges/DamageMeterBridge.lua
-- Responsibility: Opt-in (default OFF) read-only WoW 12.1 C_DamageMeter bridge.
--                 Zero CLEU parsing; auto-yields when Details! is loaded; Zero Fabricated DPS/HPS.
-- Layer: Bridges (Rank 3: depends ONLY on Domain, Api, Secure).
local _, ns = ...
ns.Bridges = ns.Bridges or {}

local type = type
local pcall = pcall
local ipairs = ipairs
local math_floor = math.floor
local table_sort = table.sort

local DamageMeterBridge = {}
ns.Bridges.DamageMeterBridge = DamageMeterBridge

function DamageMeterBridge:IsYielded()
    local probe = ns.Api and ns.Api.AddonProbe
    if probe and type(probe.IsLoaded) == "function" then
        if probe.IsLoaded("Details") then
            return true
        end
    end
    return false
end

function DamageMeterBridge:IsEnabled()
    return ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("combat", "showNativeDamageMeter") == true
end

function DamageMeterBridge:IsAvailable()
    if self:IsYielded() or (not self:IsEnabled()) then
        return false
    end
    local c121 = ns.Api and ns.Api.Compat121
    if not c121 then
        return false
    end
    local caps = c121:GetCapabilities()
    return caps.damageMeter == true
end

local function PickPlainTable(tbl, keys)
    if type(tbl) ~= "table" then return nil end
    for i = 1, #keys do
        local v = tbl[keys[i]]
        if type(v) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(v)) and type(v) == "table" then
            return v
        end
    end
    return nil
end

local function PickPlainNumber(tbl, keys)
    if type(tbl) ~= "table" then return nil end
    for i = 1, #keys do
        local v = tbl[keys[i]]
        if type(v) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(v)) and type(v) == "number" and v == v then
            return v
        end
    end
    return nil
end

local SOURCES_KEYS = { "combatSources", "sources" }
local TOTAL_KEYS = { "totalAmount", "total" }
local DPS_KEYS = { "amountPerSecond", "perSecond" }

-- Returns { available = bool, yielded = bool, enabled = bool, rows = { { name, total, perSecond } } }.
-- Strictly Fail-Closed: returns empty rows when unavailable/secret/disabled (never fabricates metrics).
function DamageMeterBridge:GetSessionSummary(limit, meterType)
    local yielded = self:IsYielded()
    local enabled = self:IsEnabled()
    if yielded or (not enabled) or (not self:IsAvailable()) then
        return {
            available = false,
            yielded = yielded,
            enabled = enabled,
            rows = {},
        }
    end
    local dmNs = ns.Api.Compat121:GetNamespace("C_DamageMeter")
    if type(dmNs) ~= "table" or type(dmNs.GetCombatSessionFromType) ~= "function" then
        return { available = false, yielded = false, enabled = true, rows = {} }
    end
    -- SessionType 1 = Current Combat; MeterType 0 = DamageDone (default)
    local mType = (type(meterType) == "number") and math_floor(meterType) or 0
    local ok, session = pcall(dmNs.GetCombatSessionFromType, 1, mType)
    if (not ok) or type(session) ~= "table" then
        return { available = false, yielded = false, enabled = true, rows = {} }
    end
    local sources = PickPlainTable(session, SOURCES_KEYS)
    if type(sources) ~= "table" then
        return { available = true, yielded = false, enabled = true, rows = {} }
    end
    local rows = {}
    for _, src in ipairs(sources) do
        if type(src) == "table" then
            local nm = src.name
            local total = PickPlainNumber(src, TOTAL_KEYS)
            local ps = PickPlainNumber(src, DPS_KEYS)
            if type(nm) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(nm)) and type(nm) == "string" and nm ~= ""
                and type(total) == "number"
            then
                local safePs = (type(ps) == "number") and math_floor(ps + 0.5) or 0
                rows[#rows + 1] = {
                    name = nm,
                    total = math_floor(total + 0.5),
                    perSecond = safePs,
                }
            end
        end
    end
    table_sort(rows, function(a, b)
        if a.total ~= b.total then return a.total > b.total end
        return a.name < b.name
    end)
    local cap = (type(limit) == "number" and limit >= 1) and math_floor(limit) or 5
    while #rows > cap do
        rows[#rows] = nil
    end
    return {
        available = true,
        yielded = false,
        enabled = true,
        rows = rows,
    }
end
