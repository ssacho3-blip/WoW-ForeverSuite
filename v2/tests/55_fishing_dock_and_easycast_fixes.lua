-- Test 55: Fishing Secure Dock Geometry, High-DPI EasyCast Double-Right-Click & One-Key Interact UX
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local FH = ns.Features.FishingCardHud
local SCB = ns.Secure.FishingCastButton
local HL = ns.UI.HudLayout

------------------------------------------------------------------------
-- 1. Non-BOTTOMLEFT fallback anchor (e.g. TOPLEFT drag save) MUST keep
--    dockCastBtn & dockLureBtn inside viewport right on the card!
------------------------------------------------------------------------
do
    FH:Init()
    FH:Open()
    -- Simulate user dragging fishingCard to TOPLEFT (100, -200) while GetLeft() is temporarily nil (pre-layout pass)
    ns.Api.ProfileStore:SetLayout("fishingCard", {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 100,
        y = -200,
        scale = 1.0,
        hidden = false,
    })
    HL:ApplySavedAnchor("fishingCard")

    local origGetLeft = FH.card.GetLeft
    local origGetRight = FH.card.GetRight
    local origGetBottom = FH.card.GetBottom
    FH.card.GetLeft = function() return nil end
    FH.card.GetRight = function() return nil end
    FH.card.GetBottom = function() return nil end

    local ok, status = SCB:SyncDock(FH.card, true, { itemID = 6533, bonus = 100, count = 2, name = "아쿠아다이내믹 물고기 유인기" })
    assertEq(ok, true, "SyncDock must succeed with TOPLEFT fallback anchor")
    assertEq(status, "SHOWN", "SyncDock status must be SHOWN")
    assertEq(SCB.dockCastBtn:IsShown(), true, "dockCastBtn must be shown on TOPLEFT fallback")
    assertEq(SCB.dockLureBtn:IsShown(), true, "dockLureBtn must be shown on TOPLEFT fallback")

    local _, relCast, _, castX, castY = SCB.dockCastBtn:GetPoint(1)
    local _, relLure, _, lureX, lureY = SCB.dockLureBtn:GetPoint(1)
    assertEq(relCast, _G.UIParent, "dockCastBtn must still anchor strictly to UIParent")
    assertEq(relLure, _G.UIParent, "dockLureBtn must still anchor strictly to UIParent")
    -- UIParent height in mock is 1080; TOPLEFT (100, -200) with card height 174 -> uiBottom = 1080 - 200 - 174 = 706
    -- dockCastBtn BOTTOMLEFT -> (100 + 8, 706 + 8) = (108, 714)
    assert(castX >= 100 and castX <= 120, "dockCastBtn X must match TOPLEFT anchor (got " .. tostring(castX) .. ")")
    assert(castY >= 700 and castY <= 730, "dockCastBtn Y must be inside viewport, NOT negative! (got " .. tostring(castY) .. ")")
    assert(lureX >= 370 and lureX <= 400, "dockLureBtn X must align to card right edge (got " .. tostring(lureX) .. ")")
    assertEq(lureY, castY + 32, "dockLureBtn Y must sit in the middle row right side (castY + 32, next to swapBtn)")

    -- Restore live rect getters and flush 0.05s resync timer cleanly
    FH.card.GetLeft = origGetLeft
    FH.card.GetRight = origGetRight
    FH.card.GetBottom = origGetBottom
    __FS_FLUSH_AFTER_TIMERS()

    -- Scaled fallback (scale=1.25, TOPLEFT) + combat-time resync deferral verification
    ns.Api.ProfileStore:SetLayout("fishingCard", {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 80,
        y = -160,
        scale = 1.25,
        hidden = false,
    })
    HL:ApplySavedAnchor("fishingCard")
    FH.card.GetLeft = function() return nil end
    FH.card.GetRight = function() return nil end
    FH.card.GetBottom = function() return nil end
    local okSc, stSc = SCB:SyncDock(FH.card, true, nil)
    assertEq(okSc, true, "Scaled TOPLEFT fallback SyncDock succeeds")
    assertEq(stSc, "SHOWN", "Scaled TOPLEFT fallback status is SHOWN")
    local _, _, _, scCastX, scCastY = SCB.dockCastBtn:GetPoint(1)
    -- px = 0 + 80*1.25 = 100; py = 1080 - 160*1.25 = 880; h = 174*1.25 = 217.5 -> uiBottom = 662.5
    -- cbtn scale = 1.25 -> offsetX = 100/1.25 + 8 = 88, offsetY = 662.5/1.25 + 8 = 538
    assert(math.abs(scCastX - 88) <= 2, "Scaled dockCastBtn X must equal 88 (got " .. tostring(scCastX) .. ")")
    assert(math.abs(scCastY - 538) <= 2, "Scaled dockCastBtn Y must equal 538 (got " .. tostring(scCastY) .. ")")

    -- Entering combat before 0.05s resync fires must defer cleanly (zero protected mutation in combat!)
    local origCombat = _G.InCombatLockdown
    local prevEnabled = SCB.enabled
    SCB.enabled = true
    _G.InCombatLockdown = function() return true end
    local okCmbClick, stCmbClick = SCB:OnWorldRightClick()
    assertEq(okCmbClick, false, "OnWorldRightClick must refuse in combat")
    assertEq(stCmbClick, "IN_COMBAT", "OnWorldRightClick combat reason must be IN_COMBAT")
    __FS_FLUSH_AFTER_TIMERS()
    _G.InCombatLockdown = origCombat
    SCB.enabled = prevEnabled

    FH.card.GetLeft = origGetLeft
    FH.card.GetRight = origGetRight
    FH.card.GetBottom = origGetBottom
    HL:ResetOne("fishingCard")
    FH:Close()
end

------------------------------------------------------------------------
-- 2. High-DPI / Retina EasyCast double-right-click scale normalization &
--    generous 0.75s arming window (while still blocking real camera drags!)
------------------------------------------------------------------------
do
    local savedSetOverride = _G.SetOverrideBindingClick
    local savedClearOverride = _G.ClearOverrideBindings
    local savedCurPos = _G.GetCursorPosition
    local savedTime = _G.GetTime
    local savedEffScale = _G.UIParent.GetEffectiveScale

    _G.SetOverrideBindingClick = function() return true end
    _G.ClearOverrideBindings = function() end
    -- Simulate 4K/Retina display (effectiveScale = 2.0)
    _G.UIParent.GetEffectiveScale = function() return 2.0 end

    local mockT = 200.0
    local mockX, mockY = 1000, 800
    _G.GetTime = function() return mockT end
    _G.GetCursorPosition = function() return mockX, mockY end

    local okAct, stAct = SCB:SetActive(true)
    assertEq(okAct, true, "SetActive(true) succeeds")
    assertEq(stAct, "READY", "SetActive(true) enters READY")

    -- 15 physical px micro-jitter on 2.0 Retina (= 7.5 UI logical px <= 12) MUST arm!
    SCB:OnWorldMouseDown("RightButton")
    mockT, mockX, mockY = 200.12, 1015, 804
    local okRetina, stRetina = SCB:OnWorldMouseUp("RightButton")
    assertEq(okRetina, true, "Retina 15 physical px micro-jitter must arm EasyCast")
    assertEq(stRetina, "ARMED", "Retina click status must be ARMED")
    assert(SCB.armedUntil >= 200.80, "Armed window must give >=0.70s headroom for release-click (got " .. tostring(SCB.armedUntil - mockT) .. ")")
    assertEq(SCB.button._attrs.type1, "spell", "EasyCast button must bind type1=spell for default LeftButton override click")
    SCB:DisarmNow()

    -- 40 physical px real camera drag on 2.0 Retina (= 20 UI logical px > 12) MUST stay unarmed!
    mockT, mockX, mockY = 201.0, 1000, 800
    SCB:OnWorldMouseDown("RightButton")
    mockT, mockX, mockY = 201.10, 1040, 800
    local okDrag, stDrag = SCB:OnWorldMouseUp("RightButton")
    assertEq(okDrag, false, "Real camera drag on Retina must NOT arm BUTTON2")
    assertEq(stDrag, "DRAGGED", "Camera drag must return DRAGGED")
    assertEq(SCB.bound, false, "BUTTON2 must remain unbound after camera drag")

    SCB:SetActive(false)
    _G.UIParent.GetEffectiveScale = savedEffScale
    _G.GetCursorPosition = savedCurPos
    _G.GetTime = savedTime
    _G.SetOverrideBindingClick = savedSetOverride
    _G.ClearOverrideBindings = savedClearOverride
end

------------------------------------------------------------------------
-- 3. One-Key Interact button, auto-override, guide modal & optional EasyCast
------------------------------------------------------------------------
do
    local savedGetBindingKey = _G.GetBindingKey
    local savedGetInvID = _G.GetInventoryItemID
    local savedSetOverride = _G.SetOverrideBinding
    local savedClearOverride = _G.ClearOverrideBindings
    local savedRegDriver = _G.RegisterStateDriver
    local lastOverrideCmd, lastOverrideKey = nil, nil
    local driverRegistered = false
    _G.RegisterStateDriver = function(_, stateName, cond)
        if stateName == "combat" and cond == "[combat] 1; 0" then
            driverRegistered = true
            return true
        end
        return true
    end
    _G.SetOverrideBinding = function(_, _, key, cmd)
        lastOverrideKey, lastOverrideCmd = key, cmd
        return true
    end
    _G.ClearOverrideBindings = function() end

    -- Default: fishingDoubleClick=false; open guide modal to verify dblBtn lives inside guide modal
    _G.GetInventoryItemID = function() return 19019 end
    ns.Api.ProfileStore:Set("profession", "fishingDoubleClick", true)
    ns.Api.ProfileStore:Set("profession", "fishingInteractKey", "AUTO")
    _G.GetBindingKey = function(action)
        if action == "INTERACTTARGET" then return "F" end
        return nil
    end

    FH:Open()
    FH:ToggleGuideModal(true)
    assert(FH.guideModal and FH.guideModal:IsShown(), "Guide modal must open via ToggleGuideModal(true)")
    assertEq(FH.dblBtn._label:GetText(), "우클릭: 낚싯대 필요", "When double-click is ON without pole, guide dblBtn must clarify pole is required")
    assertEq(ns.Api.GameAdapters.GetFishingInteractKeySafe(), "F", "GetFishingInteractKeySafe reads INTERACTTARGET binding")

    -- Turning One-Key ON with native F binding shows "★ 원키 낚기: F" without overriding native key
    local ok1 = FH:ToggleOneKeyInteract(true, true)
    assertEq(ok1, true, "ToggleOneKeyInteract(true) succeeds")
    assertEq(FH.oneKeyBtn._label:GetText(), "★ 원키 낚기: F", "One-Key ON must show bound interact key F")
    assert(string.find(FH.oneKeyBtn._tooltipText or "", "[F]", 1, true), "One-Key tooltip must show bound key [F]")

    -- Missing native key binding automatically overrides F to INTERACTTARGET!
    _G.GetBindingKey = function() return nil end
    FH:Refresh()
    assertEq(FH.oneKeyBtn._label:GetText(), "★ 원키 낚기: F", "One-Key ON with no native binding must auto-bind F")
    assertEq(lastOverrideKey, "F", "Auto-override must bind key F")
    assertEq(lastOverrideCmd, "INTERACTTARGET", "Auto-override must target INTERACTTARGET")
    assertEq(driverRegistered, true, "Combat state driver must be registered before binding override key")
    assert(string.find(SCB.interactFrame._attrs["_onstate-combat"] or "", "'1'", 1, true), "_onstate-combat must handle string '1' as well as numeric 1")

    -- Picking G in fishingInteractKey rebinds override to G immediately
    ns.Api.ProfileStore:Set("profession", "fishingInteractKey", "G")
    assertEq(FH.oneKeyBtn._label:GetText(), "★ 원키 낚기: G", "Selecting G must update button to ★ 원키 낚기: G")
    assertEq(lastOverrideKey, "G", "Selecting G must bind override key G")

    -- Equipping fishing pole switches guide dblBtn to "우클릭 낚시: ON"
    _G.GetInventoryItemID = function(_, slot) return slot == 16 and 6256 or nil end
    FH:Refresh()
    assertEq(FH.dblBtn._label:GetText(), "우클릭 낚시: ON", "With pole equipped, dblBtn must show 우클릭 낚시: ON")

    FH:ToggleOneKeyInteract(false)
    assertEq(SCB.interactBoundKey, nil, "Turning One-Key OFF must clear interactBoundKey")
    FH:Close()
    assertEq(FH.guideModal:IsShown(), false, "Closing FishingCardHud must also hide guideModal")
    ns.Api.ProfileStore:Set("profession", "fishingDoubleClick", false)
    ns.Api.ProfileStore:Set("profession", "fishingInteractKey", "AUTO")
    _G.GetBindingKey = savedGetBindingKey
    _G.GetInventoryItemID = savedGetInvID
    _G.SetOverrideBinding = savedSetOverride
    _G.ClearOverrideBindings = savedClearOverride
    _G.RegisterStateDriver = savedRegDriver
end

print("OK: 55_fishing_dock_and_easycast_fixes")
