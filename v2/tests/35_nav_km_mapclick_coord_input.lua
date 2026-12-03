-- Test 35: Navigation km/metric distance, native map pin sync, configurable map-click nav, and WorldMap inline coordinate input
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(a, b, msg)
    if a ~= b then
        error((msg or "assertEq failed") .. " (got=" .. tostring(a) .. ", expected=" .. tostring(b) .. ")")
    end
end

local NM = ns.Domain.NavigationModel

------------------------------------------------------------------------
-- 1. ParseWayArgs: flexible Korean/Inven/Wowhead coordinate formats
------------------------------------------------------------------------
local p1 = NM.ParseWayArgs("55.2 41.8")
assert(p1 and p1.cmd == "set" and math.abs(p1.x - 0.552) < 1e-6 and math.abs(p1.y - 0.418) < 1e-6, "Space coords parsed")
local p2 = NM.ParseWayArgs("55.2, 41.8 광맥")
assert(p2 and p2.cmd == "set" and p2.label == "광맥", "Comma coords + label parsed")
local p3 = NM.ParseWayArgs("35.6/10.8 네싱워리")
assert(p3 and p3.cmd == "set" and math.abs(p3.x - 0.356) < 1e-6 and p3.label == "네싱워리", "Slash coords parsed")
local p4 = NM.ParseWayArgs("(42.5:68.0) 여관")
assert(p4 and p4.cmd == "set" and math.abs(p4.x - 0.425) < 1e-6 and math.abs(p4.y - 0.68) < 1e-6 and p4.label == "여관", "Parenthesized colon coords parsed")
local p5 = NM.ParseWayArgs("해제")
assert(p5 and p5.cmd == "clear", "Korean '해제' clears waypoint")
assertEq(NM.ParseWayArgs("120 40"), nil, "Out-of-range coords rejected")

------------------------------------------------------------------------
-- 2. FormatDistance & ComputeGuidance with real world size (km / metric / coords)
------------------------------------------------------------------------
assertEq(NM.FormatDistance(1250, 20, "km"), "1.25 km", "km mode formats >1km with 2 decimals")
assertEq(NM.FormatDistance(380, 5, "km"), "0.38 km", "km mode formats <1km in km as requested")
assertEq(NM.FormatDistance(12400, 90, "km"), "12.4 km", "km mode formats >=10km with 1 decimal")
assertEq(NM.FormatDistance(380, 5, "metric"), "380 m", "metric mode formats <1km in meters")
assertEq(NM.FormatDistance(999.6, 5, "metric"), "1.00 km", "metric mode rounds 999.6m cleanly to 1.00 km (never '1000 m')")
assertEq(NM.FormatDistance(1250, 20, "metric"), "1.25 km", "metric mode formats >=1km in km")
assertEq(NM.FormatDistance(1250, 20.5, "coords"), "20.5좌표", "coords mode formats map units")
assertEq(NM.FormatDistance(nil, 10.0, "km"), "10.0좌표", "Zero fabrication: falls back to coords when meters unavailable")

-- Elwynn Forest real world size: 3470.8 x 2314.6 yards
-- Moving 0.50 vertically = 1157.3 yards = 1058.235 meters -> "1.06 km"
local gKm = NM.ComputeGuidance(0.50, 0.50, 0, 0.50, 0.00, {
    worldWidth = 3470.8,
    worldHeight = 2314.6,
    unitMode = "km",
})
assert(gKm ~= nil, "ComputeGuidance with world size returns result")
assertEq(gKm.distText, "1.06 km", "Elwynn half-height vertical distance formats as 1.06 km")
assertEq(gKm.arrow, "↑", "Due north while facing north shows ↑")
assertEq(gKm.arrived, false, "1.06 km away is not arrived")
assert(type(gKm.distance) == "number" and math.abs(gKm.distance - 0.50) < 1e-6, "Normalized distance ratio populated")

-- Arrival within 12m (0.005 * 2314.6 yd = 11.57 yd = 10.58 m <= 12m)
local gNear = NM.ComputeGuidance(0.50, 0.50, 0, 0.50, 0.495, {
    worldWidth = 3470.8,
    worldHeight = 2314.6,
    unitMode = "km",
})
assertEq(gNear.arrived, true, "10.6m away triggers arrival when world size is known")

-- B1 regression: 0.7 map units (<= 0.8) on a large map is ~14.8m (> 12m) -> MUST NOT arrive early!
local gB1 = NM.ComputeGuidance(0.50, 0.50, 0, 0.50, 0.493, {
    worldWidth = 3470.8,
    worldHeight = 2314.6,
    unitMode = "km",
})
assert(gB1.mapUnits < 0.8 and gB1.distMeters > 12, "B1 test setup: <0.8 map units yet >12m")
assertEq(gB1.arrived, false, "B1 regression: >12m MUST NOT trigger early arrival via mapUnits fallback")

------------------------------------------------------------------------
-- 3. GameAdapters.GetMapWorldSize (Tier 1 + Tier 2 + Zero-Fabrication Tier 3)
------------------------------------------------------------------------
local savedGetMapWorldSize = _G.C_Map.GetMapWorldSize
local savedGetWorldPos = _G.C_Map.GetWorldPosFromMapPos
local savedCreateVec = _G.CreateVector2D

ns.Api.GameAdapters.ClearMapWorldSizeCache()
_G.C_Map.GetMapWorldSize = function(mid)
    if mid == 1429 then return 3470.8, 2314.6 end
    return nil, nil
end
local w1, h1 = ns.Api.GameAdapters.GetMapWorldSize(1429)
assert(math.abs(w1 - 3470.8) < 1e-3 and math.abs(h1 - 2314.6) < 1e-3, "Tier 1 C_Map.GetMapWorldSize returns real zone yards")

-- Tier 2 fallback via GetWorldPosFromMapPos
_G.C_Map.GetMapWorldSize = nil
_G.CreateVector2D = function(x, y) return { x = x, y = y } end
_G.C_Map.GetWorldPosFromMapPos = function(mid, vec)
    if mid == 1411 then
        if vec.x == 0 and vec.y == 0 then return 1, { x = 1000, y = 2000 } end
        if vec.x == 1 and vec.y == 1 then return 1, { x = -2525, y = -3287.5 } end
    end
    return nil, nil
end
local w2, h2 = ns.Api.GameAdapters.GetMapWorldSize(1411)
assert(math.abs(w2 - 5287.5) < 1e-3 and math.abs(h2 - 3525) < 1e-3, "Tier 2 GetWorldPosFromMapPos computes real zone yards")

-- Tier 3 honest nil when map size is unknown
local wNil, hNil = ns.Api.GameAdapters.GetMapWorldSize(999999)
assertEq(wNil, nil, "Unknown map returns honest nil width (zero fabrication)")
assertEq(hNil, nil, "Unknown map returns honest nil height (zero fabrication)")

------------------------------------------------------------------------
-- 4. NavigationHud live km display + setting toggle + USER_WAYPOINT_UPDATED sync
------------------------------------------------------------------------
_G.C_Map.GetMapWorldSize = function(mid)
    if mid == 1411 then return 5287.5, 3525.0 end
    return nil, nil
end
ns.Api.GameAdapters.ClearMapWorldSizeCache()

assertEq(ns.Api.ProfileStore:Get("ui", "navDistanceUnit"), "km", "navDistanceUnit defaults to km")
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapSyncNativePin"), true, "worldMapSyncNativePin defaults to true")
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapClickNav"), "alt_left", "worldMapClickNav defaults to alt_left")

_G.__FS_MOCK.playerPos = { mapID = 1411, x = 0.50, y = 0.50, facing = 0 }
ns.Features.NavigationHud:SetTarget(1411, 0.50, 0.30, "오그리마 방향")
-- 0.20 * 3525 yd = 705 yd = 644.652 m -> "0.64 km"
assertEq(ns.Features.NavigationHud.distLbl:GetText(), "0.64 km", "NavigationHud displays real km distance by default")

ns.Api.ProfileStore:Set("ui", "navDistanceUnit", "metric")
assertEq(ns.Features.NavigationHud.distLbl:GetText(), "645 m", "Switching navDistanceUnit to metric updates HUD live to meters")

ns.Api.ProfileStore:Set("ui", "navDistanceUnit", "coords")
assertEq(ns.Features.NavigationHud.distLbl:GetText(), "20.0좌표", "Switching navDistanceUnit to coords updates HUD live")

ns.Api.ProfileStore:Set("ui", "navDistanceUnit", "km")
ns.Features.NavigationHud:Clear()

-- Native Blizzard map pin (Ctrl+LeftClick -> USER_WAYPOINT_UPDATED) auto-starts arrow without claiming ownership
_G.__FS_MOCK.userWaypoint = { uiMapID = 1411, position = { x = 0.60, y = 0.40 } }
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
assert(ns.Features.NavigationHud.target ~= nil, "USER_WAYPOINT_UPDATED activates NavigationHud")
assertEq(ns.Features.NavigationHud.target.source, "native_pin", "Synced native pin marks source=native_pin")
assertEq(ns.Api.NavPort.ownedWaypoint, nil, "Synced native pin does NOT claim NavPort ownership")
assert(string.find(ns.Features.NavigationHud.distLbl:GetText(), "km", 1, true), "Synced native pin displays distance in km")

-- Removing native Blizzard pin auto-clears the synced arrow
_G.__FS_MOCK.userWaypoint = nil
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
assertEq(ns.Features.NavigationHud.target, nil, "Clearing Blizzard native pin auto-clears native_pin arrow")

-- Setting worldMapSyncNativePin=false disables auto-sync
ns.Api.ProfileStore:Set("ui", "worldMapSyncNativePin", false)
_G.__FS_MOCK.userWaypoint = { uiMapID = 1411, position = { x = 0.65, y = 0.35 } }
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
assertEq(ns.Features.NavigationHud.target, nil, "Disabled worldMapSyncNativePin ignores USER_WAYPOINT_UPDATED")
ns.Api.ProfileStore:Set("ui", "worldMapSyncNativePin", true)
_G.__FS_MOCK.userWaypoint = nil

------------------------------------------------------------------------
-- 5. WorldMapOverlay inline coordinate bar + configurable map-click & [핀찍기] mode
------------------------------------------------------------------------
local wmo = ns.Features.WorldMapOverlay
wmo:EnsureCard()
assert(wmo.wayInput ~= nil and wmo.wayGoBtn ~= nil and wmo.wayClearBtn ~= nil and wmo.pinModeBtn ~= nil,
    "WorldMapOverlay exposes inline coord input, go, clear, and pin-click toggle")

-- Submit coordinate input targeting the currently viewed WorldMap zone (1429 Elwynn) even while player is in 1411
local savedViewMap = ns.Blizzard.WorldMapAdapter.GetViewingMapID
ns.Blizzard.WorldMapAdapter.GetViewingMapID = function() return 1429 end
local okSub = wmo:SubmitWayInput("35.6, 10.8 골드샤이어")
assertEq(okSub, true, "WorldMapOverlay:SubmitWayInput parses and sets waypoint")
assert(ns.Features.NavigationHud.target ~= nil and ns.Features.NavigationHud.target.mapID == 1429,
    "SubmitWayInput targets currently viewed mapID (1429)")
assertEq(ns.Features.NavigationHud.target.label, "골드샤이어", "SubmitWayInput preserves custom label")
ns.Blizzard.WorldMapAdapter.GetViewingMapID = savedViewMap

-- Configurable map click gesture (shift_left) & 1-click [핀찍기] mode
local savedAlt, savedCtrl, savedShift = ns.Api.GameAdapters.IsAltDown, ns.Api.GameAdapters.IsControlDown, ns.Api.GameAdapters.IsShiftDown
ns.Api.GameAdapters.IsAltDown = function() return false end
ns.Api.GameAdapters.IsControlDown = function() return false end
ns.Api.GameAdapters.IsShiftDown = function() return true end
ns.Api.ProfileStore:Set("ui", "worldMapClickNav", "shift_left")
local mShift, modeShift = ns.Blizzard.WorldMapAdapter:MatchesCanvasClickGesture("LeftButton")
assertEq(mShift, true, "worldMapClickNav=shift_left matches Shift+LeftClick")
assertEq(modeShift, "shift_left", "Returns shift_left mode")

-- Plain click with [핀찍기] active
ns.Api.GameAdapters.IsShiftDown = function() return false end
wmo:SetPinClickMode(true)
local mPin, modePin = ns.Blizzard.WorldMapAdapter:MatchesCanvasClickGesture("LeftButton")
assertEq(mPin, true, "PinClickMode matches plain LeftButton click")
assertEq(modePin, "pin_mode", "Returns pin_mode trigger")
wmo:PinCurrentCursorLocation(1411, 0.42, 0.61, "pin_mode")
assertEq(wmo.pinClickMode, false, "PinClickMode auto-disables after placing 1 pin")
assert(ns.Features.NavigationHud.target ~= nil and math.abs(ns.Features.NavigationHud.target.x - 0.42) < 1e-6,
    "PinCurrentCursorLocation sets NavigationHud target")

-- Collapse / expand hides and restores coordinate input bar while keeping 32px / 250px heights
wmo:SetCollapsed(true)
assertEq(wmo.card:GetHeight(), 32, "Collapsed WorldMapOverlay remains 32px")
assertEq(wmo.wayInput:IsShown(), false, "wayInput hides on collapse")
assertEq(wmo.pinModeBtn:IsShown(), false, "pinModeBtn hides on collapse")
wmo:SetCollapsed(false)
assertEq(wmo.card:GetHeight(), 250, "Expanded WorldMapOverlay remains 250px")
assertEq(wmo.wayInput:IsShown(), true, "wayInput restores on expand")
assertEq(wmo.pinModeBtn:IsShown(), true, "pinModeBtn restores on expand")
wmo:SetCollapsed(true)

-- B2 regression: queued pendingWaypoint A while map is open MUST be cancelled when user places native pin B
_G.__FS_MOCK.worldMapShown = true
ns.Features.NavigationHud:SetTarget(1411, 0.25, 0.25, "목적지 A")
assert(ns.Api.NavPort.pendingWaypoint ~= nil, "Manual target while map open queues pendingWaypoint A")
_G.__FS_MOCK.userWaypoint = { uiMapID = 1411, position = { x = 0.72, y = 0.68 } }
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
assertEq(ns.Api.NavPort.pendingWaypoint, nil, "B2 regression: native pin B cancels stale pendingWaypoint A")
_G.__FS_MOCK.worldMapShown = false
ns.Api.NavPort.FlushIfSafe()
assert(ns.Features.NavigationHud.target ~= nil and math.abs(ns.Features.NavigationHud.target.x - 0.72) < 1e-4,
    "B2 regression: closing WorldMap keeps native pin B instead of reverting to A")

-- M1 end-to-end regression: native_pin (0.72) -> death -> corpse pin (0.20) -> revive restores BOTH arrow AND map pin to 0.72 with ownedWaypoint=nil
local savedGetCorpse = ns.Api.GameAdapters.GetCorpsePosition
local savedIsDead = _G.UnitIsDeadOrGhost
_G.UnitIsDeadOrGhost = function() return true end
ns.Api.GameAdapters.GetCorpsePosition = function() return { mapID = 1411, x = 0.20, y = 0.20 } end
_G.__FS_MOCK.userWaypoint = { uiMapID = 1411, position = { x = 0.72, y = 0.68 } }
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
ns.Features.CorpseGuideModule:OnPlayerDead()
ns.Features.CorpseGuideModule:Refresh()
assert(math.abs(ns.Features.NavigationHud.target.x - 0.20) < 1e-4, "M1 setup: corpse guide overrides arrow to 0.20")
assert(math.abs(_G.__FS_MOCK.userWaypoint.position.x - 0.20) < 1e-4, "M1 setup: corpse guide sets map pin to 0.20")
-- Immediate revive (map closed)
_G.UnitIsDeadOrGhost = function() return false end
ns.Features.CorpseGuideModule:OnPlayerRevived()
assertEq(ns.Features.NavigationHud.target.source, "native_pin", "M1 regression: revived target keeps source=native_pin")
assert(math.abs(ns.Features.NavigationHud.target.x - 0.72) < 1e-4, "M1 regression: revived arrow restores to 0.72")
assert(math.abs(_G.__FS_MOCK.userWaypoint.position.x - 0.72) < 1e-4, "M1 regression: revived Blizzard map pin restores to 0.72 (not stuck on corpse 0.20)")
assertEq(ns.Api.NavPort.ownedWaypoint, nil, "M1 regression: reviving native_pin does NOT steal NavPort ownership")
-- Deferred revive (WorldMap open during revive -> disown preserved across FlushIfSafe!)
_G.UnitIsDeadOrGhost = function() return true end
ns.Features.CorpseGuideModule:OnPlayerDead()
ns.Features.CorpseGuideModule:Refresh()
_G.__FS_MOCK.worldMapShown = true
_G.UnitIsDeadOrGhost = function() return false end
ns.Features.CorpseGuideModule:OnPlayerRevived()
_G.__FS_MOCK.worldMapShown = false
ns.Api.NavPort.FlushIfSafe()
assert(math.abs(_G.__FS_MOCK.userWaypoint.position.x - 0.72) < 1e-4, "M1 deferred regression: FlushIfSafe restores native map pin to 0.72")
assertEq(ns.Api.NavPort.ownedWaypoint, nil, "M1 deferred regression: FlushIfSafe preserves disown (ownedWaypoint == nil)")
ns.Api.GameAdapters.GetCorpsePosition = savedGetCorpse
_G.UnitIsDeadOrGhost = savedIsDead

-- M2 regression: deleting a previously applied manual owned pin on Blizzard map clears NavigationHud arrow
ns.Features.NavigationHud:SetTarget(1411, 0.33, 0.44, "수동 핀")
assert(ns.Api.NavPort.ownedWaypoint ~= nil, "Manual pin applied OOC/map-closed marks ownedWaypoint")
_G.__FS_MOCK.userWaypoint = nil
__FS_FIRE_EVENT("USER_WAYPOINT_UPDATED")
assertEq(ns.Features.NavigationHud.target, nil, "M2 regression: deleting owned manual pin on map clears arrow")

-- B3 regression: Continent map (mapType=2) rejected for canvas click & falls back to player zone for SubmitWayInput
local savedGetMapInfo = _G.C_Map.GetMapInfo
_G.C_Map.GetMapInfo = function(mid)
    if mid == 1414 then return { mapID = 1414, name = "칼림도어", mapType = 2 } end
    if mid == 1411 then return { mapID = 1411, name = "듀로타", mapType = 3 } end
    if mid == 1429 then return { mapID = 1429, name = "엘윈 숲", mapType = 3 } end
    return savedGetMapInfo and savedGetMapInfo(mid) or nil
end
local okContClick, reasonContClick = wmo:PinCurrentCursorLocation(1414, 0.50, 0.50, "pin_mode")
assertEq(okContClick, false, "B3 regression: clicking Continent map (mapType=2) is rejected")
assertEq(reasonContClick, "NON_ZONE_MAP", "B3 regression: returns NON_ZONE_MAP")
assertEq(wmo.pinClickMode, false, "B3 regression: rejected continent click exits pin_mode")

local savedViewMapB3 = ns.Blizzard.WorldMapAdapter.GetViewingMapID
ns.Blizzard.WorldMapAdapter.GetViewingMapID = function() return 1414 end
local okSubFallback = wmo:SubmitWayInput("44.0 55.0 폴백테스트")
assertEq(okSubFallback, true, "B3 regression: SubmitWayInput on Continent map falls back to player's Zone map")
assertEq(ns.Features.NavigationHud.target.mapID, 1411, "B3 regression: fallback uses player Zone mapID (1411), not Continent (1414)")
ns.Blizzard.WorldMapAdapter.GetViewingMapID = savedViewMapB3
_G.C_Map.GetMapInfo = savedGetMapInfo

-- M4 regression: collapsing WorldMapOverlay cancels active pinClickMode
wmo:SetPinClickMode(true)
wmo:SetCollapsed(true)
assertEq(wmo.pinClickMode, false, "M4 regression: collapsing WorldMapOverlay exits pinClickMode")
wmo:SetCollapsed(false)

-- Cleanup mocks
ns.Api.GameAdapters.IsAltDown = savedAlt
ns.Api.GameAdapters.IsControlDown = savedCtrl
ns.Api.GameAdapters.IsShiftDown = savedShift
ns.Api.ProfileStore:Set("ui", "worldMapClickNav", "alt_left")
ns.Features.NavigationHud:Clear()
_G.C_Map.GetMapWorldSize = savedGetMapWorldSize
_G.C_Map.GetWorldPosFromMapPos = savedGetWorldPos
_G.CreateVector2D = savedCreateVec
ns.Api.GameAdapters.ClearMapWorldSizeCache()

print("OK: 35_nav_km_mapclick_coord_input")
