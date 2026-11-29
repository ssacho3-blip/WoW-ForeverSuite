-- Module: Domain/NavigationModel.lua
-- Responsibility: Pure 2D map-coordinate guidance (honest 3:2 map aspect compensation, map-unit distance, no fabricated yards/facing).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local tonumber = tonumber
local math_sqrt = math.sqrt
local math_atan2 = math.atan2
local math_pi = math.pi
local math_floor = math.floor
local string_format = string.format

local TWO_PI = math_pi * 2
-- Standard WoW zone map aspect ratio (width : height ~= 3 : 2) fallback when world yard dimensions are unavailable
local MAP_ASPECT_X = 1.5
local MAP_ASPECT_Y = 1.0
local ARRIVAL_MAP_UNITS = 0.8 -- ~0.8 map coordinate units (out of 100)
local ARRIVAL_METERS = 12.0   -- ~12m (~13 yd) crisp arrival radius when real map world size is available
local YARD_TO_METERS = 0.9144

local RELATIVE_ARROWS = { "↑", "↗", "→", "↘", "↓", "↙", "←", "↖" }

local NavigationModel = {}
ns.Domain.NavigationModel = NavigationModel

function NavigationModel.ParseWayArgs(raw)
    if type(raw) ~= "string" then
        return nil
    end
    local trimmed = raw:match("^%s*(.-)%s*$") or ""
    if trimmed == "" then
        return { cmd = "status" }
    end
    local low = trimmed:lower()
    if low == "clear" or low == "reset" or low == "off" or low == "해제" then
        return { cmd = "clear" }
    end
    -- Support "55.2 41.8", "55.2, 41.8", "55.2/41.8", "55.2:41.8", "(55.2, 41.8) label"
    local sx, sy, label = trimmed:match("^%(?%s*([%d%.]+)%s*[,/%s:]+%s*([%d%.]+)%s*%)?%s*(.*)$")
    local nx = tonumber(sx)
    local ny = tonumber(sy)
    if not nx or not ny or nx < 0 or nx > 100 or ny < 0 or ny > 100 then
        return nil
    end
    return {
        cmd = "set",
        x = nx / 100,
        y = ny / 100,
        label = (label and label ~= "") and label or string_format("%.1f, %.1f", nx, ny),
    }
end

-- Formats distance honestly: uses real meters/km when Blizzard world dimensions exist;
-- falls back cleanly to coordinate units when world dimensions are unavailable (Zero Fabrication).
function NavigationModel.FormatDistance(meters, mapUnits, unitMode)
    local mode = (type(unitMode) == "string" and unitMode ~= "") and unitMode or "km"
    local mu = (type(mapUnits) == "number" and mapUnits == mapUnits and mapUnits >= 0) and mapUnits or 0
    if mode == "coords" or type(meters) ~= "number" or meters ~= meters or meters < 0 then
        return string_format("%.1f좌표", mu)
    end
    if mode == "metric" then
        local roundedM = math_floor(meters + 0.5)
        if roundedM >= 1000 then
            local km = meters / 1000
            return (km >= 10) and string_format("%.1f km", km) or string_format("%.2f km", km)
        end
        return string_format("%d m", roundedM)
    elseif mode == "yd" then
        return string_format("%d yd", math_floor((meters / YARD_TO_METERS) + 0.5))
    end
    -- Default "km" mode: always displays kilometers (e.g. "1.25 km", "0.38 km")
    local km = meters / 1000
    if km >= 10 then
        return string_format("%.1f km", km)
    end
    return string_format("%.2f km", km)
end

-- Computes guidance distance and bearing.
-- When opts.worldWidth & opts.worldHeight (yards from C_Map.GetMapWorldSize) are provided,
-- computes real meters/km and exact yard-aspect bearing; otherwise falls back honestly to map units.
-- When facingRad is nil/unavailable, returns arrow="·" (never fabricates North).
function NavigationModel.ComputeGuidance(px, py, facingRad, tx, ty, opts)
    if type(px) ~= "number" or type(py) ~= "number" or type(tx) ~= "number" or type(ty) ~= "number" then
        return nil
    end
    local dx = (tx - px) * 100
    local dy = (py - ty) * 100 -- north is +dy
    local mapUnits = math_sqrt(dx * dx + dy * dy)

    local worldW = type(opts) == "table" and opts.worldWidth or nil
    local worldH = type(opts) == "table" and opts.worldHeight or nil
    local unitMode = type(opts) == "table" and opts.unitMode or "km"
    local hasWorld = (type(worldW) == "number" and worldW > 0 and worldW == worldW)
        and (type(worldH) == "number" and worldH > 0 and worldH == worldH)

    local distYards, distMeters, distKm = nil, nil, nil
    local ax, ay
    if hasWorld then
        local dxYards = (tx - px) * worldW
        local dyYards = (py - ty) * worldH
        distYards = math_sqrt(dxYards * dxYards + dyYards * dyYards)
        distMeters = distYards * YARD_TO_METERS
        distKm = distMeters / 1000
        ax, ay = dxYards, dyYards
    else
        ax = dx * MAP_ASPECT_X
        ay = dy * MAP_ASPECT_Y
    end

    local arrow = "·"
    local relAngle = nil
    if type(facingRad) == "number" then
        local targetBearing = math_atan2(ax, ay)
        if targetBearing < 0 then
            targetBearing = targetBearing + TWO_PI
        end
        local playerClockwise = (TWO_PI - (facingRad % TWO_PI)) % TWO_PI
        relAngle = (targetBearing - playerClockwise) % TWO_PI
        local sector = (math_floor((relAngle / (math_pi / 4)) + 0.5) % 8) + 1
        arrow = RELATIVE_ARROWS[sector] or "↑"
    end

    local arrived
    if hasWorld then
        arrived = (distMeters <= ARRIVAL_METERS)
    else
        arrived = (mapUnits <= ARRIVAL_MAP_UNITS)
    end
    local distText = NavigationModel.FormatDistance(distMeters, mapUnits, unitMode)

    return {
        mapUnits = mapUnits,
        distance = mapUnits / 100,
        distYards = distYards,
        distMeters = distMeters,
        distKm = distKm,
        distText = distText,
        arrived = arrived,
        arrow = arrow,
        relAngle = relAngle,
    }
end
