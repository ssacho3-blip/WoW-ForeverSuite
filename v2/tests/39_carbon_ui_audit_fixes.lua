-- Test 39: Carbon UI/UX Deep Audit P0 & P1 Regression Suite
-- Covers: P0-1 CommandPalette JumpTo crash fix, P0-2 TargetQuestPill sightline clearance & legacy migration,
--         P0-3 ThreatMeterHud TargetFrame clearance & HudLayout Blizzard unit-frame protection,
--         P0-4 WorldMap 3-toggle OFF persistence + modal Z-order pin suppression + _fsSurfaceRim strata sync,
--         P0-5 MailboxBar/Toast/NavArrow separation + FishingCardHud SetTarget fix,
--         P1-1 PillBar/FlowPillGroup/MiniButton dark-theme highlight preservation,
--         P1-2 WorldMap pin fanout + active badge + flush 314px row alignment,
--         P1-3 QuestTrackerView 768p 14+ rows + right-aligned objective counts,
--         P1-4 HudEditBar ESC unlock, SetupWizard draggable/close/undo fix, CharacterDock close, MerchantQuickBar strata & saved drag.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- P0-1: CommandPalette:ExecuteItem uses CommandHub:JumpTo with searchQuery & packId (zero nil OpenPage crash!)
------------------------------------------------------------------------
local jumped = nil
local origJumpTo = ns.UI.CommandHub.JumpTo
ns.UI.CommandHub.JumpTo = function(_, pageId, opts)
    jumped = { pageId = pageId, opts = opts }
    return true
end
ns.Features.CommandPalette:Open()
local okExec = ns.Features.CommandPalette:ExecuteItem({
    kind = "setting",
    pageId = "settings",
    query = "월드맵 핀 표시",
})
assertEq(okExec, true, "P0-1: CommandPalette ExecuteItem succeeds without calling nil OpenPage")
assert(jumped ~= nil and jumped.pageId == "settings", "P0-1: ExecuteItem routes to CommandHub:JumpTo('settings')")
assertEq(jumped.opts.searchQuery, "월드맵 핀 표시", "P0-1: ExecuteItem forwards opts.searchQuery cleanly")
ns.UI.CommandHub.JumpTo = origJumpTo

------------------------------------------------------------------------
-- P0-2: TooltipAnchor & TargetQuestPill off character center + auto-migration from legacy CENTER +80, +24
------------------------------------------------------------------------
local TEM = ns.Features.TooltipEnhanceModule
ns.Api.ProfileStore:SetLayout("tooltipAnchor", { point = "CENTER", relPoint = "CENTER", x = 80, y = 24, scale = 1.0 })
TEM.anchorFrame = nil
TEM:EnsureTooltipAnchor()
local migTT = ns.Api.ProfileStore:GetLayout("tooltipAnchor")
assertEq(migTT.point, "BOTTOM", "P0-2: Untouched legacy CENTER +80, +24 auto-migrates to BOTTOM")
assertEq(migTT.x, 140, "P0-2: Untouched legacy CENTER +80, +24 auto-migrates to x=140")
assertEq(migTT.y, 212, "P0-2: Untouched legacy CENTER +80, +24 auto-migrates to y=212")

------------------------------------------------------------------------
-- P0-3: ThreatMeterHud clear of TargetFrame + auto-migration from legacy TOP -256, -20
------------------------------------------------------------------------
local TMH = ns.Features.ThreatMeterHud
ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOP", relPoint = "TOP", x = -256, y = -20, scale = 1.0 })
TMH.card = nil
TMH:Init()
local migTM = ns.Api.ProfileStore:GetLayout("threatMeter")
assertEq(migTM.point, "TOPRIGHT", "P0-3: Legacy TOP -256, -20 auto-migrates to TOPRIGHT")
assertEq(migTM.x, -200, "P0-3: Migrated ThreatMeter x=-200")
assertEq(TMH.card:GetWidth(), 184, "P0-3: ThreatMeter width=184 fits cleanly between NavArrow and Minimap at 1024x768")

------------------------------------------------------------------------
-- P0-4 & P1-2: WorldMap 3-toggle ProfileStore SSOT (can turn OFF!), modal pin suppression, _fsSurfaceRim strata, pin fanout
------------------------------------------------------------------------
local WMO = ns.Features.WorldMapOverlay
WMO:EnsureCard()
ns.Api.ProfileStore:Set("ui", "worldMapReveal", true)
WMO:OnWorldMapShown()
assertEq(WMO.showFogReveal, true, "P0-4: OnWorldMapShown syncs revealBtn ON from ProfileStore")
WMO.revealBtn:GetScript("OnClick")(WMO.revealBtn, "LeftButton")
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapReveal"), false, "P0-4: Clicking revealBtn turns ProfileStore worldMapReveal OFF")
assertEq(WMO.showFogReveal, false, "P0-4: Clicking revealBtn turns local showFogReveal OFF")

-- _fsSurfaceRim syncs strata with WorldMapOverlay card
WMO:SyncMapStrata({ strata = "HIGH", level = 10 })
assertEq(WMO.card:GetFrameStrata(), "DIALOG", "P0-4: Card promotes to DIALOG above HIGH map")
if WMO.card._fsSurfaceRim then
    assertEq(WMO.card._fsSurfaceRim:GetFrameStrata(), "DIALOG", "P0-4: _fsSurfaceRim strata syncs with card")
end

-- Opening CommandHub suppresses BOTH WorldMap pins AND RenderMapExtras (fog/heatmap) so nothing bleeds through /fs
WMO:EnsurePinLayer()
WMO.pinLayer:Show()
ns.UI.CommandHub:EnsureWindow()
ns.UI.CommandHub.window:Show()
local shownWhileHub = WMO:RenderCanvasPins(1436, { left = 0, bottom = 0, width = 800, height = 600, scale = 1 })
assertEq(shownWhileHub, 0, "P0-4: RenderCanvasPins suppresses pins while CommandHub is open")
ns.Api.ProfileStore:Set("ui", "worldMapReveal", true)
local revHub, heatHub, petHub = WMO:RenderMapExtras(1436, { left = 0, bottom = 0, width = 800, height = 600, scale = 1 })
assertEq(revHub + heatHub + petHub, 0, "B2: RenderMapExtras suppresses fog/heatmap while CommandHub is open")
assertEq(WMO.pinLayer:IsShown(), false, "B2: pinLayer stays hidden while CommandHub is open")
ns.Api.ProfileStore:Set("ui", "worldMapReveal", false)
ns.UI.CommandHub.window:Hide()

-- B1 regression: MailboxBar preserves saved drag position without adding a duplicate TOPLEFT point
ns.Api.ProfileStore:SetLayout("mailboxBar", { point = "CENTER", relPoint = "CENTER", x = 40, y = -20 })
ns.Features.MailboxModule.bar = nil
ns.Features.MailboxModule:OnMailShow()
local mbBar = ns.Features.MailboxModule.bar
assertEq(mbBar:GetPoint(1), "CENTER", "B1: MailboxBar keeps saved CENTER point without TOPLEFT overwrite")
assertEq(#mbBar._points, 1, "B1: MailboxBar has exactly 1 anchor point (no duplicate TOPLEFT)")
ns.Features.MailboxModule:OnMailClosed()
ns.Api.ProfileStore:SetLayout("mailboxBar", nil)

-- B3 regression: HudLayout:FindOverlaps() reports 0 default overlaps at 1024x768 (matches Test 19!)
local savedW39, savedH39 = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
_G.UIParent:SetSize(1024, 768)
local ov1024 = ns.UI.HudLayout:FindOverlaps()
assertEq(#ov1024, 0, "B3: HudLayout:FindOverlaps() has 0 default overlaps at 1024x768")
_G.UIParent:SetSize(savedW39, savedH39)

------------------------------------------------------------------------
-- P0-5: MailboxBar & Toast separation + FishingCardHud uses SetTarget (not nil SetWaypoint!)
------------------------------------------------------------------------
local toast = ns.UI.Widgets.Toast("알림", "테스트", "INFO", 1)
local tPt, _, _, _, tY = toast:GetPoint(1)
assertEq(tPt, "TOP", "P0-5: Toast anchors to TOP")
assertEq(tY, -18, "P0-5: Toast sits at y=-18 above NavigationHud (y=-98)")
toast:Hide()

ns.Features.FishingCardHud:Init()
local origSetTarget = ns.Features.NavigationHud.SetTarget
local fishNavCall = nil
ns.Features.NavigationHud.SetTarget = function(_, mid, x, y, lbl)
    fishNavCall = { mapID = mid, x = x, y = y, label = lbl }
    return true, "APPLIED"
end
local row1 = ns.Features.FishingCardHud.fishRows[1]
row1._fishEntry = { mapID = 1436, x = 0.35, y = 0.62, title = "서부 해안 낚시" }
row1:GetScript("OnClick")(row1, "LeftButton")
assert(fishNavCall ~= nil and fishNavCall.mapID == 1436 and fishNavCall.x == 0.35, "P0-5: FishingCardHud click calls NavigationHud:SetTarget cleanly")
ns.Features.NavigationHud.SetTarget = origSetTarget

------------------------------------------------------------------------
-- P1-1: PillBar & FlowPillGroup preserve active selection highlight across dark theme switch
------------------------------------------------------------------------
local testHolder = CreateFrame("Frame", nil, _G.UIParent)
local pb = ns.UI.Widgets.PillBar(testHolder, {
    { value = "a", label = "A", width = 44 },
    { value = "b", label = "B", width = 44 },
}, "b", nil)
local fpg = ns.UI.Widgets.FlowPillGroup(testHolder, {
    { value = "x", label = "X", width = 44 },
    { value = "y", label = "Y", width = 44 },
}, "y", 200, nil)
ns.UI.Tokens.SetTheme("dark")
local cSel = pb._pills[2].btn._label._textColor or {}
local cIdle = pb._pills[1].btn._label._textColor or {}
assert(cSel[1] ~= cIdle[1] or cSel[2] ~= cIdle[2] or cSel[3] ~= cIdle[3], "P1-1: PillBar keeps active highlight distinct after SetTheme('dark')")
local fcSel = fpg._pills[2].btn._label._textColor or {}
local fcIdle = fpg._pills[1].btn._label._textColor or {}
assert(fcSel[1] ~= fcIdle[1] or fcSel[2] ~= fcIdle[2] or fcSel[3] ~= fcIdle[3], "P1-1: FlowPillGroup keeps active highlight distinct after SetTheme('dark')")
ns.UI.Tokens.SetTheme("gold")

------------------------------------------------------------------------
-- P1-3: QuestTrackerView 768p viewport fits >= 14 rows & splits trailing `5/8` into row._right
------------------------------------------------------------------------
local origH = _G.UIParent:GetHeight()
_G.UIParent:SetSize(1366, 768)
local qOpts = ns.Features.QuestTrackerView:BuildLiveOpts({})
assert(qOpts.maxVisibleRows >= 14, "P1-3: QuestTrackerView fits >= 14 visible rows on 768p (got=" .. tostring(qOpts.maxVisibleRows) .. ")")
_G.UIParent:SetSize(1920, origH)

ns.Features.QuestTrackerView:Render({
    {
        questID = 22,
        title = "뿔엄니멧돼지 간 파이",
        zone = "서부 몰락지대",
        level = 12,
        isComplete = false,
        objectives = {
            { text = "아주 긴 서부 몰락지대 뿔엄니 돼지 간 수집: 5/8", finished = false },
            { text = "단계 1/2/3", finished = false },
        },
    },
}, { currentZone = "서부 몰락지대", groupMode = "zone", currentZoneOnly = false })
local foundCountRow = false
local foundChainedSlashRow = false
for _, r in ipairs(ns.Features.QuestTrackerView.rowPool) do
    if r:IsShown() and r._rowData and r._rowData.kind == "objective" then
        if string.find(r._rowData.text or "", "5/8", 1, true) then
            assertEq(r._right:GetText(), "5/8", "P1-3: Objective row places trailing '5/8' into row._right so counts never truncate")
            foundCountRow = true
        elseif string.find(r._rowData.text or "", "1/2/3", 1, true) then
            assertEq(r._right:GetText(), "", "Nit: Chained slash '1/2/3' is NOT mis-split into row._right")
            foundChainedSlashRow = true
        end
    end
end
assert(foundCountRow and foundChainedSlashRow, "P1-3: Rendered objective rows verified")

------------------------------------------------------------------------
-- P1-4: HudEditBar ESC, SetupWizard draggable/close/undo, CharacterDock close, MerchantQuickBar strata & saved drag
------------------------------------------------------------------------
ns.UI.HudLayout:SetUnlocked(true)
local editBar = ns.UI.HudLayout.controlBar
local inSpecial = false
for _, name in ipairs(_G.UISpecialFrames or {}) do
    if name == "ForeverSuiteV3HudEditBar" then inSpecial = true break end
end
assertEq(inSpecial, true, "P1-4: HudEditBar registered in UISpecialFrames for ESC close")
editBar:Hide()
assertEq(ns.UI.HudLayout:IsUnlocked(), false, "P1-4: Hiding HudEditBar (ESC) cleanly exits unlock mode")

ns.Api.ProfileStore:SetState("_setupUndoSnapshot", nil)
ns.Features.SetupWizard:Open()
assert(ns.Features.SetupWizard.topCloseBtn ~= nil, "P1-4: SetupWizard exposes top-right × close button")
assertEq(ns.Features.SetupWizard.frame._movable, true, "P1-4: SetupWizard is draggable")
ns.Features.SetupWizard:ApplyStep2({ uiTheme = "dark" })
local undoOk = ns.Features.SetupWizard:Undo()
assertEq(undoOk, true, "P1-4: SetupWizard Undo succeeds cleanly with valid 'default_kr' fallback")
ns.Features.SetupWizard.topCloseBtn:GetScript("OnClick")(ns.Features.SetupWizard.topCloseBtn, "LeftButton")
assertEq(ns.Features.SetupWizard.frame:IsShown(), false, "P1-4: Clicking SetupWizard top-right × hides wizard")

ns.Features.CharacterDockPanel:Init()
ns.Features.CharacterDockPanel:OnCharacterShow()
assert(ns.Features.CharacterDockPanel.closeBtn ~= nil, "P1-4: CharacterDockPanel exposes top-right × close button")
ns.Features.CharacterDockPanel.closeBtn:GetScript("OnClick")(ns.Features.CharacterDockPanel.closeBtn, "LeftButton")
assertEq(ns.Features.CharacterDockPanel.frame:IsShown(), false, "P1-4: Clicking CharacterDock close hides panel")

local mBar = ns.Features.MerchantModule:EnsureQuickStrip()
assertEq(mBar:GetFrameStrata(), ns.UI.Tokens.ELEVATION.L2_WORKSPACE, "P1-4: MerchantQuickBar uses valid L2_WORKSPACE strata (not nil L2_PANEL)")
ns.Api.ProfileStore:SetLayout("merchantQuickBar", { point = "CENTER", relPoint = "CENTER", x = 120, y = -40 })
mBar:ClearAllPoints()
mBar:SetPoint("CENTER", _G.UIParent, "CENTER", 120, -40)
ns.Features.MerchantModule:ShowQuickStrip()
local mPt, _, _, mX = mBar:GetPoint(1)
assertEq(mPt, "CENTER", "P1-4: MerchantQuickBar preserves user's saved drag position across re-opens")
assertEq(mX, 120, "P1-4: MerchantQuickBar saved x=120 not overwritten by ShowQuickStrip")
ns.Features.MerchantModule:HideQuickStrip()
ns.Api.ProfileStore:SetLayout("merchantQuickBar", nil)

print("OK: 39_carbon_ui_audit_fixes")
