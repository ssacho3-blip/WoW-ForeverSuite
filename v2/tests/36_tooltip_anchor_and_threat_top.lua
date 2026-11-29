-- Test 36: Center/Draggable Tooltip Anchor (target quest & status tooltip) & Top/Draggable ThreatMeterHud
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. TooltipAnchor: default center-right placement, HudLayout unlock/lock, and 3 anchor modes
------------------------------------------------------------------------
assertEq(ns.Api.ProfileStore:Get("ui", "tooltipAnchorMode"), "anchor", "tooltipAnchorMode defaults to 'anchor' (center-screen free placement)")
local anchor = ns.Features.TooltipEnhanceModule:EnsureTooltipAnchor()
assert(anchor ~= nil, "ForeverSuiteTooltipAnchor frame created")
assertEq(anchor:IsShown(), false, "Tooltip anchor starts hidden during normal gameplay")

local recTT = ns.UI.HudLayout.registry.tooltipAnchor
assert(recTT ~= nil, "tooltipAnchor registered in HudLayout")
assertEq(recTT.defaultAnchor.point, "BOTTOM", "tooltipAnchor defaults to BOTTOM (above ActionBars, clear of character center)")
assertEq(recTT.defaultAnchor.x, 140, "tooltipAnchor default x=140 (clear of RangeHud, ChatFrame & ActionBars)")
assertEq(recTT.defaultAnchor.y, 212, "tooltipAnchor default y=212")

-- /fs move unlock previews anchor for dragging, lock hides it again
ns.UI.HudLayout:SetUnlocked(true)
assertEq(anchor:IsShown(), true, "tooltipAnchor previews visibly during /fs move unlock")
ns.UI.HudLayout:SetUnlocked(false)
assertEq(anchor:IsShown(), false, "tooltipAnchor hides cleanly when /fs move locks")

-- Verify GameTooltip_SetDefaultAnchor hook across anchor (OOC + in-combat), cursor, default, and legacy cursorTooltip
local hookedFn = nil
local savedHook = _G.hooksecurefunc
local savedSetDef = _G.GameTooltip_SetDefaultAnchor
_G.GameTooltip_SetDefaultAnchor = function() end
_G.hooksecurefunc = function(name, fn)
    if name == "GameTooltip_SetDefaultAnchor" then
        hookedFn = fn
    end
end
ns.Blizzard.TooltipAdapter.cursorHooked = false
ns.Blizzard.TooltipAdapter:InitCursorAnchor(function()
    return ns.Features.TooltipEnhanceModule:ResolveTooltipAnchor()
end)
assert(type(hookedFn) == "function", "InitCursorAnchor registered GameTooltip_SetDefaultAnchor hook")

local function MakeMockTT()
    local tt = { _ownerAnchor = nil, _point = nil, _relTo = nil, _cleared = false }
    function tt:IsForbidden() return false end
    function tt:SetOwner(_, a) self._ownerAnchor = a end
    function tt:ClearAllPoints() self._cleared = true end
    function tt:SetPoint(pt, relTo) self._point = pt; self._relTo = relTo end
    return tt
end

-- Mode: "anchor" (OOC) — clears Blizzard bottom-right and pins directly to anchor without redundant SetOwner
local tt1 = MakeMockTT()
hookedFn(tt1, _G.UIParent)
assertEq(tt1._cleared, true, "anchor mode clears Blizzard bottom-right points")
assertEq(tt1._relTo, anchor, "anchor mode pins GameTooltip to ForeverSuiteTooltipAnchor")

-- Mode: "anchor" (In-Combat: must STILL anchor at center, never jump back to bottom-right)
local savedCombat = _G.__FS_MOCK.inCombat
_G.__FS_MOCK.inCombat = true
local ttCombat = MakeMockTT()
hookedFn(ttCombat, _G.UIParent)
assertEq(ttCombat._relTo, anchor, "anchor mode keeps tooltip anchored during combat")

-- Mode: "cursor" (In-Combat: falls back cleanly to center anchor instead of jumping to bottom-right!)
ns.Api.ProfileStore:Set("ui", "tooltipAnchorMode", "cursor")
local ttCurCombat = MakeMockTT()
hookedFn(ttCurCombat, _G.UIParent)
assertEq(ttCurCombat._relTo, anchor, "cursor mode falls back to center anchor in combat")
_G.__FS_MOCK.inCombat = savedCombat

-- Mode: "cursor" (OOC)
local ttCur = MakeMockTT()
hookedFn(ttCur, _G.UIParent)
assertEq(ttCur._ownerAnchor, "ANCHOR_CURSOR", "cursor mode anchors tooltip to ANCHOR_CURSOR OOC")

-- Mode: "default"
ns.Api.ProfileStore:Set("ui", "tooltipAnchorMode", "default")
local ttDef = MakeMockTT()
hookedFn(ttDef, _G.UIParent)
assertEq(ttDef._ownerAnchor, nil, "default mode leaves Blizzard default anchor untouched")

-- Legacy ui.cursorTooltip = true overrides to cursor
ns.Api.ProfileStore:Set("ui", "cursorTooltip", true)
local ttLeg = MakeMockTT()
hookedFn(ttLeg, _G.UIParent)
assertEq(ttLeg._ownerAnchor, "ANCHOR_CURSOR", "Legacy cursorTooltip=true still anchors to ANCHOR_CURSOR")

-- Restore tooltip settings & hooks
ns.Api.ProfileStore:Set("ui", "cursorTooltip", false)
ns.Api.ProfileStore:Set("ui", "tooltipAnchorMode", "anchor")
_G.hooksecurefunc = savedHook
_G.GameTooltip_SetDefaultAnchor = savedSetDef

------------------------------------------------------------------------
-- 2. ThreatMeterHud: TOP placement + free drag (OOC direct drag + in-combat Shift+drag)
------------------------------------------------------------------------
ns.Features.ThreatMeterHud:Init()
local recTM = ns.UI.HudLayout.registry.threatMeter
assert(recTM ~= nil, "threatMeter registered in HudLayout")
assertEq(recTM.defaultAnchor.point, "TOP", "ThreatMeterHud defaults to TOP (upper-center-left, clear of MinimapCluster, BuffFrame, TargetFrame, NavArrow)")
assertEq(recTM.defaultAnchor.x, -228, "ThreatMeterHud default x=-228")
assertEq(recTM.defaultAnchor.y, -96, "ThreatMeterHud default y=-96")
assertEq(recTM.directDrag, true, "ThreatMeterHud enables direct drag repositioning")

local tmCard = ns.Features.ThreatMeterHud.card
-- B1 regression: all threat rows must have mouse disabled so dragging ANYWHERE over the meter drags the card!
for i = 1, #ns.Features.ThreatMeterHud.rows do
    local r = ns.Features.ThreatMeterHud.rows[i]
    assertEq(r:IsMouseEnabled(), false, "B1 regression: ThreatMeterHud row #" .. tostring(i) .. " must have EnableMouse(false) so drag works across whole card")
end
local onStart = tmCard:GetScript("OnDragStart")
local onStop = tmCard:GetScript("OnDragStop")
assert(type(onStart) == "function" and type(onStop) == "function", "ThreatMeterHud wires OnDragStart/OnDragStop")

-- In-combat: blocked without Shift (no accidental boss drags), allowed WITH Shift, and OnHide mid-drag cleanly stops & saves!
_G.__FS_MOCK.inCombat = true
local savedShift = ns.Api.GameAdapters.IsShiftDown
ns.Api.GameAdapters.IsShiftDown = function() return false end
onStart(tmCard)
assert(not tmCard._fsDirectDragging, "ThreatMeterHud blocks accidental drag in combat without Shift")
ns.Api.GameAdapters.IsShiftDown = function() return true end
onStart(tmCard)
assertEq(tmCard._fsDirectDragging, true, "ThreatMeterHud allows Shift+drag repositioning live in combat")
-- Simulate combat ending & hiding card mid-drag (OnHide safety cleanup)
tmCard:Show()
tmCard:Hide()
assertEq(tmCard._fsDirectDragging, false, "OnHide mid-drag cleanly ends _fsDirectDragging and persists position")
onStart(tmCard)
onStop(tmCard)
assertEq(tmCard._fsDirectDragging, false, "ThreatMeterHud saves position on Shift+drag stop")

ns.Api.GameAdapters.IsShiftDown = savedShift
_G.__FS_MOCK.inCombat = savedCombat

print("OK: 36_tooltip_anchor_and_threat_top")
