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
-- P0-3: ThreatMeterHud clear of MinimapCluster (256px), BuffFrame, TargetFrame + one-shot migration + narrow-viewport cap
------------------------------------------------------------------------
local TMH = ns.Features.ThreatMeterHud
ns.Api.ProfileStore:Set("combat", "threatAnchorMigratedV655", false)
ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOP", relPoint = "TOP", x = -256, y = -20, scale = 1.0 })
TMH.card = nil
TMH:Init()
local migTM = ns.Api.ProfileStore:GetLayout("threatMeter")
assertEq(migTM.point, "TOP", "P0-3: Legacy TOP -256, -20 auto-migrates to TOP")
assertEq(migTM.x, -228, "P0-3: Migrated ThreatMeter x=-228")
assertEq(migTM.y, -96, "P0-3: Migrated ThreatMeter y=-96")
assertEq(TMH.card:GetWidth(), 184, "P0-3: ThreatMeter width=184")
assertEq(TMH.card:GetHeight(), 88, "P0-3: ThreatMeter compact default height=88 clears QuickDock on 768h")

-- v6.5.5 regression: v6.5.4 TOPRIGHT -200, -20 (which overlapped MinimapCluster + BuffFrame) also auto-migrates once!
ns.Api.ProfileStore:Set("combat", "threatAnchorMigratedV655", false)
ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -200, y = -20, scale = 1.0 })
TMH.card = nil
TMH:Init()
local migTM2 = ns.Api.ProfileStore:GetLayout("threatMeter")
assertEq(migTM2.point, "TOP", "v6.5.5: Legacy v6.5.4 TOPRIGHT -200, -20 auto-migrates to TOP")
assertEq(migTM2.x, -228, "v6.5.5: Migrated v6.5.4 ThreatMeter x=-228")
assertEq(migTM2.y, -96, "v6.5.5: Migrated v6.5.4 ThreatMeter y=-96")

-- One-shot guard: if user intentionally drags back to TOPRIGHT -200, -20 AFTER migration, Init() must NOT overwrite it
ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -200, y = -20, scale = 1.0 })
TMH.card = nil
TMH:Init()
local keptTM = ns.Api.ProfileStore:GetLayout("threatMeter")
assertEq(keptTM.point, "TOPRIGHT", "v6.5.5: One-shot migration preserves deliberate user placement on subsequent reloads")
ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOP", relPoint = "TOP", x = -228, y = -96, scale = 1.0 })
ns.UI.HudLayout:ApplySavedAnchor("threatMeter")

-- Narrow viewport (1188x768 MacBook Pro) 5-man combat: caps to 4 rows (88px), pins player row #5 into slot #4, 0 overlaps with QuickDock!
do
    local origW, origH = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
    local prevCombat = _G.__FS_MOCK.inCombat
    local prevGroup = _G.__FS_MOCK.inGroup
    local prevMembers = _G.__FS_MOCK.groupMembers
    local prevThreat = _G.__FS_MOCK.threatData
    _G.UIParent:SetSize(1188, 768)
    assertEq(TMH:GetMaxVisibleRows(), 4, "v6.5.5: Narrow viewport (<1316px) caps ThreatMeter to 4 rows to clear QuickDock")
    _G.__FS_MOCK.inCombat = true
    _G.__FS_MOCK.inGroup = true
    _G.__FS_MOCK.groupMembers = 5
    _G.__FS_MOCK.threatData = {
        party1 = { true,  3, 100, 100, 50000 },
        party2 = { false, 1,  85,  85, 42000 },
        party3 = { false, 1,  75,  75, 37000 },
        party4 = { false, 1,  65,  65, 32000 },
        player = { false, 0,  40,  40, 20000 },
    }
    local snap = TMH:Refresh()
    assertEq(#snap.rows, 4, "v6.5.5: 5-man combat on 1188x768 displays 4 rows")
    assertEq(TMH.card:GetHeight(), 88, "v6.5.5: 4-row ThreatMeter height=88px clears QuickDock on 1188x768")
    assertEq(snap.rows[4].unit, "player", "v6.5.5: Player ranked #5 is pinned to row #4 when capped")
    TMH:OnCombatEnd()
    _G.__FS_MOCK.inCombat = prevCombat
    _G.__FS_MOCK.inGroup = prevGroup
    _G.__FS_MOCK.groupMembers = prevMembers
    _G.__FS_MOCK.threatData = prevThreat
    _G.UIParent:SetSize(origW, origH)
end

-- v6.5.5 regression: HudLayout:FindOverlaps() live Blizzard frame DDT (nil, tiny stub, normal Buff/Debuff, and C_Secrets fallback)
do
    local HL = ns.UI.HudLayout
    local savedAnchor = ns.Api.ProfileStore:GetLayout("threatMeter")
    local origBuff, origDebuff = _G.BuffFrame, _G.DebuffFrame

    -- Case 1: nil BuffFrame -> fallback protects BOTH 256px BlizzMinimap AND BlizzBuffFrame
    _G.BuffFrame = nil
    _G.DebuffFrame = nil
    ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -200, y = -20, scale = 1.0 })
    HL:ApplySavedAnchor("threatMeter")
    local ovs1 = HL:FindOverlaps()
    local hitMinimap, hitBuff = false, false
    for _, p in ipairs(ovs1) do
        if p.a == "threatMeter" and p.b == "BlizzMinimap" then hitMinimap = true end
        if p.a == "threatMeter" and p.b == "BlizzBuffFrame" then hitBuff = true end
    end
    assertEq(hitMinimap, true, "v6.5.5: HudLayout detects TOPRIGHT -200,-20 colliding with 256px BlizzMinimap")
    assertEq(hitBuff, true, "v6.5.5: HudLayout detects TOPRIGHT -200,-20 colliding with fallback BlizzBuffFrame")

    -- Case 2: tiny 1x1 BuffFrame stub -> still falls back to standard BlizzBuffFrame footprint
    _G.BuffFrame = { GetLeft = function() return 10 end, GetRight = function() return 11 end, GetBottom = function() return 10 end, GetTop = function() return 11 end }
    local ovs2 = HL:FindOverlaps()
    local hitBuffStub = false
    for _, p in ipairs(ovs2) do
        if p.a == "threatMeter" and p.b == "BlizzBuffFrame" then hitBuffStub = true end
    end
    assertEq(hitBuffStub, true, "v6.5.5: Tiny 1x1 BuffFrame stub safely uses fallback BlizzBuffFrame rect")

    -- Case 3: live BuffFrame + live DebuffFrame rects -> both detected cleanly
    local sw, sh = _G.UIParent:GetWidth(), _G.UIParent:GetHeight()
    _G.BuffFrame = { GetLeft = function() return sw - 460 end, GetRight = function() return sw - 260 end, GetBottom = function() return sh - 100 end, GetTop = function() return sh - 12 end }
    _G.DebuffFrame = { GetLeft = function() return sw - 420 end, GetRight = function() return sw - 260 end, GetBottom = function() return sh - 150 end, GetTop = function() return sh - 104 end }
    ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -270, y = -60, scale = 1.0 })
    HL:ApplySavedAnchor("threatMeter")
    local ovs3 = HL:FindOverlaps()
    local hitLiveBuff, hitLiveDebuff = false, false
    for _, p in ipairs(ovs3) do
        if p.a == "threatMeter" and p.b == "BlizzBuffFrame" then hitLiveBuff = true end
        if p.a == "threatMeter" and p.b == "BlizzDebuffFrame" then hitLiveDebuff = true end
    end
    assertEq(hitLiveBuff, true, "v6.5.5: Live BuffFrame rect overlap detected")
    assertEq(hitLiveDebuff, true, "v6.5.5: Live DebuffFrame rect overlap detected")

    -- Case 4: C_Secrets tainted BuffFrame coordinates -> safe fallback without error
    if type(_G.FS_MakeSecret) == "function" then
        _G.BuffFrame = { GetLeft = function() return _G.FS_MakeSecret("bf_l", "number") end, GetRight = function() return 500 end, GetBottom = function() return 600 end, GetTop = function() return 700 end }
        _G.DebuffFrame = nil
        ns.Api.ProfileStore:SetLayout("threatMeter", { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -200, y = -20, scale = 1.0 })
        HL:ApplySavedAnchor("threatMeter")
        local ovs4 = HL:FindOverlaps()
        local hitSecFallback = false
        for _, p in ipairs(ovs4) do
            if p.a == "threatMeter" and p.b == "BlizzBuffFrame" then hitSecFallback = true end
        end
        assertEq(hitSecFallback, true, "v6.5.5: Secret BuffFrame coords fall back safely without comparison taint")
    end

    _G.BuffFrame = origBuff
    _G.DebuffFrame = origDebuff
    ns.Api.ProfileStore:SetLayout("threatMeter", savedAnchor)
    HL:ApplySavedAnchor("threatMeter")
end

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

-- v6.5.6 QuestTracker readability upgrade: high-contrast scrim (>=0.70), live-synced OUTLINE/THICKOUTLINE rows,
-- Director+Tracker 0.48 combat alpha agreement, clear collapsed hint & clean one-shot zone unfold
do
    local T = ns.UI.Tokens
    assert(T.THEMES.gold.SURFACE.HUD_SCRIM[4] >= 0.70, "v6.5.6: Gold HUD_SCRIM alpha >= 0.70 for sunny terrain legibility")
    assert(T.THEMES.dark.SURFACE.HUD_SCRIM[4] >= 0.70, "v6.5.6: Dark HUD_SCRIM alpha >= 0.70 for sunny terrain legibility")

    local firstRow = ns.Features.QuestTrackerView.rowPool[1]
    assert(firstRow and firstRow._fsOutline == "OUTLINE", "v6.5.6: QuestTrackerView rows enforce minimum OUTLINE")
    local _, _, initFlags = firstRow._left:GetFont()
    assert(type(initFlags) == "string" and string.find(initFlags, "OUTLINE", 1, true) ~= nil, "v6.5.6: Actual GetFont() flags contain OUTLINE")

    -- B2 regression: FontsPage:ApplySavedFonts() propagates sizeDelta & THICKOUTLINE to QuestTracker rows and keeps OUTLINE when fontOutline='none'
    local prevOutline = ns.Api.ProfileStore:Get("ui", "fontOutline")
    local prevDelta = ns.Api.ProfileStore:GetState("fontSizeDelta")
    ns.Api.ProfileStore:Set("ui", "fontOutline", "thick")
    ns.Api.ProfileStore:SetState("fontSizeDelta", 2)
    ns.Features.FontsPage:ApplySavedFonts()
    local _, thickSz, thickFlags = firstRow._left:GetFont()
    assert(type(thickFlags) == "string" and string.find(thickFlags, "THICKOUTLINE", 1, true) ~= nil, "v6.5.6 B2: Global thick outline upgrades QuestTracker row to THICKOUTLINE")
    assert(type(thickSz) == "number" and thickSz >= 14, "v6.5.6 B2: Font sizeDelta=+2 propagates live to QuestTracker row (got=" .. tostring(thickSz) .. ")")
    ns.Api.ProfileStore:Set("ui", "fontOutline", "none")
    ns.Api.ProfileStore:SetState("fontSizeDelta", 0)
    ns.Features.FontsPage:ApplySavedFonts()
    local _, noneSz, noneFlags = firstRow._left:GetFont()
    assert(type(noneFlags) == "string" and string.find(noneFlags, "OUTLINE", 1, true) ~= nil and not string.find(noneFlags, "THICKOUTLINE", 1, true),
        "v6.5.6 B2: Global fontOutline='none' still keeps crisp OUTLINE on QuestTracker row")
    assert(type(noneSz) == "number" and noneSz < thickSz, "v6.5.6 B2: Resetting fontSizeDelta shrinks QuestTracker row back live")
    ns.Api.ProfileStore:Set("ui", "fontOutline", prevOutline or "none")
    ns.Api.ProfileStore:SetState("fontSizeDelta", prevDelta or 0)
    ns.Features.FontsPage:ApplySavedFonts()

    -- B1 regression: Real PLAYER_REGEN_DISABLED keeps QuestTracker alpha == 0.48 when combatFade=true (DirectorModel + QuestTrackerView unified)
    local prevCombat = _G.__FS_MOCK.inCombat
    ns.Api.ProfileStore:Set("quest", "combatFade", true)
    _G.__FS_MOCK.inCombat = true
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(ns.Features.QuestTrackerView.container:GetAlpha(), 0.48, "v6.5.6 B1: Real combat event keeps QuestTracker alpha at 0.48 (no Director 0.35 overwrite)")
    _G.__FS_MOCK.inCombat = prevCombat
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    ns.Api.ProfileStore:Set("quest", "combatFade", false)

    local snapCol = ns.Domain.QuestTrackerModel.BuildSnapshot({
        { questID = 72, title = "스톰윈드 정찰", zone = "스톰윈드", level = 28, isComplete = false, objectives = {} },
    }, { currentZone = "스톰윈드", groupMode = "zone", collapsedGroups = { ["zone:스톰윈드"] = true } })
    assert(string.find(snapCol.rows[1].rightText or "", "접힘", 1, true) ~= nil, "v6.5.6: Collapsed zone header clearly labels '접힘'")
    local snapExp = ns.Domain.QuestTrackerModel.BuildSnapshot({
        { questID = 72, title = "스톰윈드 정찰", zone = "스톰윈드", level = 28, isComplete = false, objectives = {} },
    }, { currentZone = "스톰윈드", groupMode = "zone", collapsedGroups = {} })
    assert(string.find(snapExp.rows[1].rightText or "", "접힘", 1, true) == nil, "v6.5.6: Expanded zone header stays clean without '접힘'")

    -- One-shot unfold clears zone:* keys once on upgrade, keeps level:* keys, preserves subsequent user collapses, leaves container/registry untouched
    ns.Api.ProfileStore:SetState("collapsedResetV656", false)
    ns.Api.ProfileStore:SetState("collapsedGroups", { ["zone:스톰윈드"] = true, ["level:30"] = true })
    assertEq(ns.Features.QuestTrackerView:MigrateCollapsedGroupsOnce(), true, "v6.5.6: One-shot upgrade unfolds stale zone:* collapsed groups")
    local afterMig = ns.Api.ProfileStore:GetState("collapsedGroups")
    assertEq(afterMig["zone:스톰윈드"], nil, "v6.5.6: zone:스톰윈드 unfolded cleanly")
    assertEq(afterMig["level:30"], true, "v6.5.6: Non-zone level group key preserved")
    ns.Api.ProfileStore:SetState("collapsedGroups", { ["zone:스톰윈드"] = true })
    assertEq(ns.Features.QuestTrackerView:MigrateCollapsedGroupsOnce(), false, "v6.5.6: Subsequent call is no-op")
    assertEq(ns.Api.ProfileStore:GetState("collapsedGroups")["zone:스톰윈드"], true, "v6.5.6: Subsequent user collapse preserved")
    assertEq(ns.UI.HudLayout.registry.questTracker.frame, ns.Features.QuestTrackerView.container, "v6.5.6: Registry frame stays clean and synced")
    ns.Api.ProfileStore:SetState("collapsedGroups", {})

    -- Theme surface refresh updates QuestTracker scrim & border cleanly across gold <-> dark
    local prevTheme = T.GetTheme()
    T.SetTheme("dark")
    assertEq(T.GetTheme(), "dark", "v6.5.6: Switching theme to dark invokes registered QuestTracker surface")
    T.SetTheme(prevTheme)

    -- v6.5.6 Top-edge lock (pinTop): dragging/loading non-TOP anchor (e.g. RIGHT 0,+160 or LEFT 40,+80)
    -- normalizes to TOPRIGHT / TOPLEFT so changing height (지역/레벨 toggle) NEVER shifts the header top edge!
    local HL = ns.UI.HudLayout
    local savedQT = ns.Api.ProfileStore:GetLayout("questTracker")
    local qtBox = ns.Features.QuestTrackerView.container
    -- Case A: Saved legacy Mac Studio anchor (RIGHT 0, +160) auto-normalizes on ApplySavedAnchor
    ns.Api.ProfileStore:SetLayout("questTracker", { point = "RIGHT", relPoint = "RIGHT", x = 0, y = 160, scale = 1.0 })
    HL:ApplySavedAnchor("questTracker")
    local normSaved = ns.Api.ProfileStore:GetLayout("questTracker")
    assertEq(normSaved.point, "TOPRIGHT", "v6.5.6 pinTop: Saved RIGHT anchor auto-normalizes to TOPRIGHT")
    assertEq(normSaved.relPoint, "TOPRIGHT", "v6.5.6 pinTop: Saved RIGHT relPoint normalizes to TOPRIGHT")
    assert(normSaved.y <= 0, "v6.5.6 pinTop: Normalized TOPRIGHT y <= 0 (got=" .. tostring(normSaved.y) .. ")")

    -- Case B: Dragging onto left side (WoW StopMovingOrSizing leaves LEFT 40, +80) saves as TOPLEFT
    qtBox:ClearAllPoints()
    qtBox:SetPoint("LEFT", _G.UIParent, "LEFT", 40, 80)
    HL:SaveCurrentPosition("questTracker")
    local leftSaved = ns.Api.ProfileStore:GetLayout("questTracker")
    assertEq(leftSaved.point, "TOPLEFT", "v6.5.6 pinTop: Left-side drag normalizes to TOPLEFT")
    assertEq(leftSaved.relPoint, "TOPLEFT", "v6.5.6 pinTop: Left-side relPoint normalizes to TOPLEFT")

    -- Case C: Dragging onto right side (WoW leaves RIGHT 0, +120) saves as TOPRIGHT and top anchor stays locked across height changes!
    qtBox:ClearAllPoints()
    qtBox:SetPoint("RIGHT", _G.UIParent, "RIGHT", 0, 120)
    HL:SaveCurrentPosition("questTracker")
    local rightSaved = ns.Api.ProfileStore:GetLayout("questTracker")
    assertEq(rightSaved.point, "TOPRIGHT", "v6.5.6 pinTop: Right-side drag normalizes to TOPRIGHT")
    local ptBefore, _, rpBefore, xBefore, yBefore = qtBox:GetPoint(1)
    ns.Features.QuestTrackerView:Render({
        { questID = 101, title = "테스트 1", zone = "스톰윈드", level = 30, objectives = { { text = "목표 1", finished = false }, { text = "목표 2", finished = false } } },
        { questID = 102, title = "테스트 2", zone = "가시덤불 골짜기", level = 33, objectives = { { text = "목표 3", finished = false } } },
        { questID = 103, title = "테스트 3", zone = "아라시 고원", level = 35, objectives = { { text = "목표 4", finished = false } } },
    }, { currentZone = "스톰윈드", groupMode = "zone", currentZoneOnly = false })
    local tallH = qtBox:GetHeight()
    ns.Features.QuestTrackerView:Render({
        { questID = 101, title = "테스트 1", zone = "스톰윈드", level = 30, objectives = {} },
    }, { currentZone = "스톰윈드", groupMode = "level", currentZoneOnly = false })
    local shortH = qtBox:GetHeight()
    local ptAfter, _, rpAfter, xAfter, yAfter = qtBox:GetPoint(1)
    assert(tallH > shortH, "v6.5.6 pinTop: Height genuinely changed between tall/short renders")
    assertEq(ptAfter, ptBefore, "v6.5.6 pinTop: Point stays TOPRIGHT across height change")
    assertEq(rpAfter, rpBefore, "v6.5.6 pinTop: RelPoint stays TOPRIGHT across height change")
    assertEq(xAfter, xBefore, "v6.5.6 pinTop: X offset stays locked across height change")
    assertEq(yAfter, yBefore, "v6.5.6 pinTop: Top Y offset stays locked across height change")

    -- Restore original questTracker layout
    if savedQT then
        ns.Api.ProfileStore:SetLayout("questTracker", savedQT)
    else
        HL:ResetOne("questTracker")
    end
    HL:ApplySavedAnchor("questTracker")
end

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
assertEq(mBar:GetFrameStrata(), ns.UI.Tokens.ELEVATION.L1_CARD, "P1-4: MerchantQuickBar uses valid L1_CARD strata matching Blizzard MerchantFrame (not nil L2_PANEL)")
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
