-- Test 50: ForeverSuite v6.9.5 Minimap Outer-Rim Placement, Master/Per-HUD Visibility Toggle & Global/Direct Scale Controls
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local function assertNear(actual, expected, eps, msg)
    assert(type(actual) == "number" and math.abs(actual - expected) <= eps,
        (msg or "assertNear failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. " +/- " .. tostring(eps) .. ")")
end

------------------------------------------------------------------------
-- 1. MinimapModel & MinimapButton: button sits OUTSIDE the minimap rim dynamically
------------------------------------------------------------------------
local MM = ns.Domain.MinimapModel
assertEq(MM.ComputeOuterRadius(140, 140), 84, "140px minimap outer radius = 70 + 14 = 84px")
assertEq(MM.ComputeOuterRadius(196, 196), 112, "196px Forever minimap outer radius = 98 + 14 = 112px")
assertEq(MM.ComputeOuterRadius(200, 190), 114, "non-square 200x190 minimap uses max half + 14 = 114px")
assertEq(MM.ComputeOuterRadius(0, 0), MM.DEFAULT_RADIUS, "invalid minimap size falls back to DEFAULT_RADIUS (104)")
assertEq(MM.ComputeOuterRadius(1920, 1080), MM.DEFAULT_RADIUS, "UIParent-sized frame falls back to DEFAULT_RADIUS (104)")

local mb = ns.Features.MinimapButton.button
assert(mb ~= nil and mb:IsShown() == true, "MinimapButton initialized and visible")
-- Mock Minimap starts at 140x140 -> radius 84 (outside half=70!)
assertEq(mb._radius, 84, "MinimapButton computes live outer radius (84 > 70) on 140px mock Minimap")

-- Simulate WoW Forever 1.60.1 196x196 Minimap resize -> button automatically moves outside 98px rim!
_G.Minimap:SetSize(196, 196)
mb:SetAngle(0)
assertEq(mb._radius, 112, "MinimapButton dynamically shifts outside 196px Forever Minimap rim (radius=112)")
local _, _, _, offX, offY = mb:GetPoint(1)
assertEq(offX, 112, "0 deg offset places button 112px East (14px outside 98px rim)")
assertEq(offY, 0, "0 deg vertical offset is 0")
_G.Minimap:SetSize(140, 140)
mb:SetAngle(220)

------------------------------------------------------------------------
-- 2. Master HUD Hide/Show Toggle (Settings ui.showHuds, /fs hud, Minimap Ctrl+RightClick)
------------------------------------------------------------------------
local HL = ns.UI.HudLayout
local sp = ns.Features.StatusPillHud.card
local qd = ns.Features.QuickDockHud.bar
local qt = ns.Features.QuestTrackerView.container
assert(sp and sp:IsShown() == true, "StatusPill visible by default")
assert(qd and qd:IsShown() == true, "QuickDock visible by default")

-- Turn OFF all HUDs via ProfileStore (Settings toggle)
assertEq(HL:SetAllHudsEnabled(false), true, "SetAllHudsEnabled(false) succeeds")
assertEq(HL:IsAllHudsEnabled(), false, "IsAllHudsEnabled() is false")
assertEq(sp:IsShown(), false, "StatusPill hidden when showHuds=false")
assertEq(qd:IsShown(), false, "QuickDock hidden when showHuds=false")
assertEq(qt:IsShown(), false, "QuestTracker hidden when showHuds=false")

-- Anti-resurrection guard: calling Show() directly while showHuds=false must NOT resurrect HUD!
sp:Show()
assertEq(sp:IsShown(), false, "Anti-resurrection OnShow hook keeps StatusPill hidden while showHuds=false")
ns.Features.StatusPillHud:ApplyVisibility()
assertEq(sp:IsShown(), false, "Feature ApplyVisibility cannot resurrect HUD while showHuds=false")

-- CursorTrailHud must also stay hidden when showHuds=false even if showCursorRing=true
ns.Api.ProfileStore:Set("ui", "showCursorRing", true)
assertEq(ns.Features.CursorTrailHud.ring:IsShown(), false, "CursorTrailHud suppressed when showHuds=false")
ns.Api.ProfileStore:Set("ui", "showCursorRing", false)

-- Ctrl+RightClick on MinimapButton turns all HUDs back ON
_G.__FS_MOCK.ctrlDown = true
mb:FireScript("OnClick", "RightButton")
_G.__FS_MOCK.ctrlDown = false
assertEq(HL:IsAllHudsEnabled(), true, "Minimap Ctrl+RightClick restores showHuds=true")
assertEq(sp:IsShown(), true, "StatusPill reappears when showHuds restored to true")
assertEq(qd:IsShown(), true, "QuickDock reappears when showHuds restored to true")

-- Slash command /fs hud off & /fs hud on
_G.SlashCmdList["FOREVERSUITE"]("hud off")
assertEq(HL:IsAllHudsEnabled(), false, "/fs hud off hides all HUDs")
assertEq(sp:IsShown(), false, "StatusPill hidden by /fs hud off")
_G.SlashCmdList["FOREVERSUITE"]("hud on")
assertEq(HL:IsAllHudsEnabled(), true, "/fs hud on restores all HUDs")
assertEq(sp:IsShown(), true, "StatusPill restored by /fs hud on")

------------------------------------------------------------------------
-- 3. Per-HUD Hide/Show Toggle (HudLayout:SetHidden / Edit Mode preview & lock enforcement)
------------------------------------------------------------------------
local okH, isHid = HL:SetHidden("statusPill", true)
assertEq(okH, true, "SetHidden('statusPill', true) succeeds")
assertEq(isHid, true, "statusPill marked individually hidden")
assertEq(sp:IsShown(), false, "Individually hidden statusPill is hidden immediately")
assertEq(qd:IsShown(), true, "Other HUDs (QuickDock) remain visible when only statusPill is hidden")

-- Unlocking /fs move reveals hidden HUD for editing with [숨김] indicator
HL:SetUnlocked(true)
assertEq(sp:IsShown(), true, "Edit mode temporarily reveals hidden HUD so user can select & unhide it")
assert(HL.registry.statusPill.overlay and string.find(HL.registry.statusPill.overlay._lbl:GetText(), "[숨김]", 1, true),
    "Hidden HUD overlay displays [숨김] label in edit mode")
HL:Select("statusPill")
assertEq(HL.controlBar._toggleHideBtn._label:GetText(), "표시", "Toggle button shows '표시' when hidden HUD is selected")

-- Locking /fs move re-hides the hidden HUD cleanly
HL:SetUnlocked(false)
assertEq(sp:IsShown(), false, "Exiting edit mode re-hides individually hidden HUD")

-- Unhiding via ToggleHidden restores visibility
local okU, nowHid = HL:ToggleHidden("statusPill")
assertEq(okU, true, "ToggleHidden succeeds")
assertEq(nowHid, false, "statusPill unhidden")
assertEq(sp:IsShown(), true, "statusPill visible again after unhide")

------------------------------------------------------------------------
-- 4. Global HUD Scale (ui.hudScale + /fs hud scale) & Direct Per-HUD Wheel/Grip Resize + Hub Scale
------------------------------------------------------------------------
-- Global HUD scale multiplies cleanly with per-HUD scale
assertEq(ns.Api.ProfileStore:Set("ui", "hudScale", 0.80), true, "Setting ui.hudScale=0.80 succeeds")
assertNear(sp._fsHudScale, 0.80, 0.001, "StatusPill effective scale becomes 0.80")
assertNear(qd._fsHudScale, 0.80, 0.001, "QuickDock effective scale becomes 0.80")

-- Per-HUD scale combines with global scale (1.25 * 0.80 = 1.00)
local okS, perS = HL:SetScale("statusPill", 1.25)
assertEq(okS, true, "Per-HUD SetScale succeeds")
assertNear(perS, 1.25, 0.001, "Stored per-HUD scale is 1.25")
assertNear(sp._fsHudScale, 1.00, 0.001, "Effective scale = per-HUD 1.25 * global 0.80 = 1.00")

-- Reset global scale via /fs hud scale 1.0
_G.SlashCmdList["FOREVERSUITE"]("hud scale 1.0")
assertNear(HL:GetGlobalScale(), 1.0, 0.001, "/fs hud scale 1.0 resets global scale")
assertNear(sp._fsHudScale, 1.25, 0.001, "StatusPill scale updates to 1.25 after global scale reset")

-- Edit mode: mouse wheel & bottom-right resize grip on overlay adjust per-HUD scale!
HL:SetUnlocked(true)
local ov = HL.registry.statusPill.overlay
assert(ov ~= nil and ov._resizeGrip ~= nil, "Drag overlay includes bottom-right resize grip")
ov:FireScript("OnMouseWheel", -1)
assertNear(HL:GetEffectiveAnchor("statusPill").scale, 1.20, 0.001, "Mouse wheel down shrinks selected HUD by 5% (1.25 -> 1.20)")
ov:FireScript("OnMouseWheel", 1)
assertNear(HL:GetEffectiveAnchor("statusPill").scale, 1.25, 0.001, "Mouse wheel up enlarges selected HUD by 5% (1.20 -> 1.25)")

-- Simulate bottom-right resize grip drag right by 48px (+0.20 scale: deltaPx = 48/2 = 24 -> 24/120 = +0.20)
_G.__FS_MOCK.cursorX = 500
_G.__FS_MOCK.cursorY = 500
ov._resizeGrip:FireScript("OnMouseDown")
_G.__FS_MOCK.cursorX = 548
_G.__FS_MOCK.cursorY = 500
ov._resizeGrip:FireScript("OnUpdate")
ov._resizeGrip:FireScript("OnMouseUp")
assertNear(HL:GetEffectiveAnchor("statusPill").scale, 1.45, 0.01, "Corner resize grip drag scales HUD smoothly")
assertEq(ov._resizeGrip._scripts["OnUpdate"], nil, "Corner resize grip clears OnUpdate on release (0% CPU)")

-- CommandHub scale syncs bidirectionally with ui.hubScale setting
local hub = ns.UI.CommandHub
hub:EnsureWindow()
assertEq(ns.Api.ProfileStore:Set("ui", "hubScale", 0.90), true, "ui.hubScale slider updates CommandHub scale")
assertNear(hub:GetUserScale(), 0.90, 0.001, "CommandHub:GetUserScale() reflects ui.hubScale")
hub:SetUserScale(1.0)
assertNear(ns.Api.ProfileStore:Get("ui", "hubScale"), 1.0, 0.001, "CommandHub:SetUserScale syncs back to ui.hubScale")

-- ResetAll cleanly restores scales and visibility
HL:ResetAll()
assertEq(HL:IsAllHudsEnabled(), true, "ResetAll restores showHuds=true")
assertNear(HL:GetGlobalScale(), 1.0, 0.001, "ResetAll restores hudScale=1.0")
assertNear(HL:GetEffectiveAnchor("statusPill").scale, 1.0, 0.001, "ResetAll restores per-HUD scale=1.0")
assertEq(HL:IsHudIndividuallyHidden("statusPill"), false, "ResetAll clears individual hidden flags")

------------------------------------------------------------------------
-- 5. Round-1 Review Regressions (M-1..M-4 + Minors: Combat Safety, Effective Scale Normalization, ResetOne onReset, Persistence)
------------------------------------------------------------------------
-- M-1 & Minor #1: Locking edit mode during combat MUST NOT call Hide() directly on protected frame (defers to CombatQueue)
do
    local qdRec = HL.registry.quickDock
    assert(qdRec ~= nil and qdRec.frame ~= nil, "quickDock registered")
    local origIsProt = qdRec.frame.IsProtected
    local origHide = qdRec.frame.Hide
    local hideCalledInCombat = 0
    qdRec.frame.IsProtected = function() return true end
    qdRec.frame.Hide = function(self)
        if ns.Api.SafeAPI.InCombat() then
            hideCalledInCombat = hideCalledInCombat + 1
        end
        return origHide(self)
    end
    HL:SetUnlocked(true)
    HL:SetHidden("quickDock", true)
    _G.__FS_MOCK.inCombat = true
    _G.__FS_MOCK.affectingCombat = true
    HL:SetUnlocked(false)
    assertEq(hideCalledInCombat, 0, "M-1: SetUnlocked(false) must never call Hide() on protected frame in combat")
    -- Also test OnShow hook in combat on protected frame -> must defer, not call Hide()
    qdRec.frame:FireScript("OnShow")
    assertEq(hideCalledInCombat, 0, "Minor #1: OnShow hook must defer protected Hide() in combat")
    _G.__FS_MOCK.inCombat = false
    _G.__FS_MOCK.affectingCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(qdRec.frame:IsShown(), false, "M-1: Deferred protected Hide() executes immediately on PLAYER_REGEN_ENABLED")
    qdRec.frame.IsProtected = origIsProt
    qdRec.frame.Hide = origHide
    HL:SetHidden("quickDock", false)
end

-- M-2: Global hudScale=0.80 must be respected in pinTop NormalizeAnchorToTop and Nudge/ResolveOverlaps
do
    assertEq(ns.Api.ProfileStore:Set("ui", "hudScale", 0.80), true, "M-2: set global hudScale=0.80")
    HL:SetScale("questTracker", 1.0)
    -- Simulate dragging questTracker to BOTTOMRIGHT (non-top anchor) -> SaveCurrentPosition normalizes using effScale (0.80)!
    qt:ClearAllPoints()
    qt:SetPoint("CENTER", _G.UIParent, "CENTER", 200, 100)
    HL:SaveCurrentPosition("questTracker")
    local norm = HL:GetEffectiveAnchor("questTracker")
    assertEq(norm.point, "TOPRIGHT", "M-2: pinTop normalizes CENTER right-side anchor to TOPRIGHT")
    assertNear(norm.scale, 1.0, 0.001, "M-2: NormalizeAnchorToTop preserves per-HUD scale (1.0), not effective scale (0.80)")
    assertNear(qt._fsHudScale, 0.80, 0.001, "M-2: Applied effective scale remains 0.80 after pinTop normalization")
    HL:Nudge("questTracker", -16, -16)
    local afterNudge = HL:GetEffectiveAnchor("questTracker")
    assertNear(afterNudge.scale, 1.0, 0.001, "M-2: Nudge preserves per-HUD scale")
    assertEq(ns.Api.ProfileStore:Set("ui", "hudScale", 1.0), true, "M-2: restore global hudScale=1.0")
    HL:ResetOne("questTracker")
end

-- M-3: CommandHub scale stays synchronized between GetUserScale() and ui.hubScale even in combat
do
    _G.__FS_MOCK.inCombat = true
    _G.__FS_MOCK.affectingCombat = true
    hub:SetUserScale(0.85)
    assertNear(hub:GetUserScale(), 0.85, 0.001, "M-3: CommandHub:SetUserScale updates GetUserScale() consistently in combat")
    assertNear(ns.Api.ProfileStore:Get("ui", "hubScale"), 0.85, 0.001, "M-3: ui.hubScale stays in sync during combat")
    _G.__FS_MOCK.inCombat = false
    _G.__FS_MOCK.affectingCombat = false
    hub:SetUserScale(1.0)
end

-- M-4: ResetOne on custom onReset HUD (chatQuickBar) clears hidden AND re-shows frame
do
    local cb = ns.Features.ChatToolsModule.channelBar
    assert(cb ~= nil, "chatQuickBar initialized")
    HL:SetHidden("chatQuickBar", true)
    assertEq(cb:IsShown(), false, "M-4: chatQuickBar hidden individually")
    HL:ResetOne("chatQuickBar")
    assertEq(HL:IsHudIndividuallyHidden("chatQuickBar"), false, "M-4: ResetOne clears hidden on custom onReset HUD")
    assertEq(cb:IsShown(), true, "M-4: ResetOne republishes visibility so custom onReset HUD reappears")
end

-- Hidden flag persists across Nudge, SetScale, and SaveCurrentPosition; grip OnHide clears OnUpdate
do
    HL:SetHidden("statusPill", true)
    HL:Nudge("statusPill", 8, 0)
    assertEq(HL:IsHudIndividuallyHidden("statusPill"), true, "hidden persists across Nudge")
    HL:SetScale("statusPill", 1.10)
    assertEq(HL:IsHudIndividuallyHidden("statusPill"), true, "hidden persists across SetScale")
    HL:SaveCurrentPosition("statusPill")
    assertEq(HL:IsHudIndividuallyHidden("statusPill"), true, "hidden persists across SaveCurrentPosition")

    HL:SetUnlocked(true)
    local ov2 = HL.registry.statusPill.overlay
    ov2._resizeGrip:FireScript("OnMouseDown")
    assert(ov2._resizeGrip._scripts["OnUpdate"] ~= nil, "resize grip installs OnUpdate on drag")
    ov2._resizeGrip:FireScript("OnHide")
    assertEq(ov2._resizeGrip._scripts["OnUpdate"], nil, "resize grip clears OnUpdate on OnHide")
    HL:SetUnlocked(false)
    HL:ResetOne("statusPill")
end

-- Minor #3: /fs hud off in read-only mode fails closed without flipping state
do
    local prevRO = ns.Api.ProfileStore.readOnly
    ns.Api.ProfileStore.readOnly = true
    _G.SlashCmdList["FOREVERSUITE"]("hud off")
    assertEq(HL:IsAllHudsEnabled(), true, "Minor #3: /fs hud off fails closed in read-only mode")
    ns.Api.ProfileStore.readOnly = prevRO
end

-- Minor #5: Secret Minimap dimensions fall back safely to DEFAULT_RADIUS without throwing
do
    local origGW = _G.Minimap.GetWidth
    _G.Minimap.GetWidth = function() return FS_MakeSecret("mm_w", "number") end
    mb:SetAngle(45)
    assertEq(mb._radius, MM.DEFAULT_RADIUS, "Minor #5: Secret Minimap width safely falls back to DEFAULT_RADIUS")
    _G.Minimap.GetWidth = origGW
    mb:SetAngle(220)
end

print("OK: 50_v695_minimap_outer_hud_toggle_and_scale")
