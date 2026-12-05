-- Test 56: v6.10.2 Anti-Water-Walk (autoInteract Click-to-Move Guard) + Fishing Channel/Loot/Move Suppression + Offscreen Show
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local FH = ns.Features.FishingCardHud
local SCB = ns.Secure.FishingCastButton

------------------------------------------------------------------------
-- 1. Click-to-Move (autoInteract=1) crash-safe guard & auto-restore
------------------------------------------------------------------------
do
    local savedGetCVar = _G.GetCVar
    local savedSetCVar = _G.SetCVar
    local savedGetInvID = _G.GetInventoryItemID
    local savedCCVarGet = _G.C_CVar and _G.C_CVar.GetCVar
    local savedCCVarSet = _G.C_CVar and _G.C_CVar.SetCVar

    local cvarState = { autoInteract = "1" }
    local function mockGet(name) return cvarState[name] end
    local function mockSet(name, val) cvarState[name] = tostring(val); return true end
    _G.GetCVar = mockGet
    _G.SetCVar = mockSet
    if _G.C_CVar then
        _G.C_CVar.GetCVar = mockGet
        _G.C_CVar.SetCVar = mockSet
    end

    -- Equip fishing pole with fishingDoubleClick=true -> autoInteract must drop to "0" and journal "1"
    _G.GetInventoryItemID = function(_, slot) return slot == 16 and 6256 or nil end
    ns.Api.ProfileStore:Set("profession", "fishingDoubleClick", true)
    FH:Refresh()
    assertEq(cvarState.autoInteract, "0", "EasyCast with pole equipped must temporarily disable autoInteract (Click-to-Move) so player never walks into water")
    assertEq(FH.clickMoveGuarded, true, "FishingCardHud must record clickMoveGuarded=true")
    local journal = ns.Api.ProfileStore.db.v2.state.cvarRestoreJournal
    assertEq(journal and journal.autoInteract, "1", "Original autoInteract=1 must be journaled for crash-safe restore")

    -- Unequip pole -> autoInteract restores to "1" and journal clears
    _G.GetInventoryItemID = function(_, slot) return slot == 16 and 19019 or nil end
    FH:Refresh()
    assertEq(cvarState.autoInteract, "1", "Unequipping pole must restore original autoInteract=1")
    assertEq(FH.clickMoveGuarded, false, "clickMoveGuarded must reset to false")
    assertEq(journal and journal.autoInteract, nil, "cvarRestoreJournal.autoInteract must clear on restore")

    -- When autoInteract was already "0", journal must NOT be touched
    cvarState.autoInteract = "0"
    _G.GetInventoryItemID = function(_, slot) return slot == 16 and 6256 or nil end
    FH:Refresh()
    assertEq(cvarState.autoInteract, "0", "autoInteract=0 stays 0")
    assertEq(journal and journal.autoInteract, nil, "Must not journal autoInteract when already 0")

    -- Restore mocks & clean state
    _G.GetInventoryItemID = function(_, slot) return slot == 16 and 19019 or nil end
    FH:Close()
    _G.GetCVar = savedGetCVar
    _G.SetCVar = savedSetCVar
    if _G.C_CVar then
        _G.C_CVar.GetCVar = savedCCVarGet
        _G.C_CVar.SetCVar = savedCCVarSet
    end
    _G.GetInventoryItemID = savedGetInvID
end

------------------------------------------------------------------------
-- 2. Bobber click (channeling), LMB+RMB steering, swimming, loot open
--    MUST NEVER arm BUTTON2; offscreen Show & PostClick(down) safety!
------------------------------------------------------------------------
do
    local savedSetOverride = _G.SetOverrideBindingClick
    local savedClearOverride = _G.ClearOverrideBindings
    local savedCurPos = _G.GetCursorPosition
    local savedTime = _G.GetTime
    local savedChannel = _G.UnitChannelInfo
    local savedLmb = _G.IsMouseButtonDown
    local savedSwim = _G.IsSwimming
    local savedLootCount = _G.GetNumLootItems

    _G.SetOverrideBindingClick = function() return true end
    _G.ClearOverrideBindings = function() end

    local mockT = 300.0
    _G.GetTime = function() return mockT end
    _G.GetCursorPosition = function() return 600, 400 end

    local okAct = SCB:SetActive(true)
    assertEq(okAct, true, "SetActive(true) succeeds")
    assertEq(SCB.button:IsShown(), true, "Offscreen secure fishing button must remain Shown so SetOverrideBindingClick never drops")
    assertEq(SCB.button._attrs["*type1"], "spell", "Secure fishing button must set *type1=spell")

    -- (a) Clicking bobber while channeling Fishing must NOT arm BUTTON2!
    _G.UnitChannelInfo = function() return "낚시" end
    SCB:OnWorldMouseDown("RightButton")
    -- Even if channel ends right before MouseUp (bobber looted!), MouseUp must stay suppressed!
    _G.UnitChannelInfo = function() return nil end
    mockT = 300.06
    local okChan, stChan = SCB:OnWorldMouseUp("RightButton")
    assertEq(okChan, false, "Bobber right-click while channeling must NOT arm BUTTON2")
    assertEq(stChan, "SUPPRESSED", "Channeling bobber click must return SUPPRESSED")
    assertEq(SCB.bound, false, "BUTTON2 must stay unbound after bobber click")

    -- (b) Right-click within 0.25s grace window after bobber loot must also stay suppressed
    mockT = 300.15
    SCB:OnWorldMouseDown("RightButton")
    mockT = 300.20
    local okGrace = SCB:OnWorldMouseUp("RightButton")
    assertEq(okGrace, false, "Immediate post-bobber right-click (<0.25s) must stay suppressed")

    -- (c) LMB+RMB simultaneous forward steering must NOT arm BUTTON2
    mockT = 301.0
    _G.IsMouseButtonDown = function(b) return b == "LeftButton" end
    SCB:OnWorldMouseDown("RightButton")
    _G.IsMouseButtonDown = function() return false end
    mockT = 301.08
    local okSteer = SCB:OnWorldMouseUp("RightButton")
    assertEq(okSteer, false, "LMB+RMB steering must NOT arm BUTTON2")

    -- (d) Swimming must NOT arm BUTTON2
    mockT = 302.0
    _G.IsSwimming = function() return true end
    SCB:OnWorldMouseDown("RightButton")
    mockT = 302.08
    local okSwim = SCB:OnWorldMouseUp("RightButton")
    assertEq(okSwim, false, "Swimming right-click must NOT arm BUTTON2")
    _G.IsSwimming = function() return false end

    -- (e) Open loot frame must NOT arm BUTTON2
    mockT = 303.0
    _G.GetNumLootItems = function() return 1 end
    SCB:OnWorldMouseDown("RightButton")
    mockT = 303.08
    local okLoot = SCB:OnWorldMouseUp("RightButton")
    assertEq(okLoot, false, "Loot-open right-click must NOT arm BUTTON2")
    _G.GetNumLootItems = function() return 0 end

    -- (f) Clean stationary right-click after cooldown arms BUTTON2; PostClick(down=true) keeps bound, PostClick(down=false) disarms!
    mockT = 304.0
    SCB:OnWorldMouseDown("RightButton")
    mockT = 304.08
    local okClean, stClean = SCB:OnWorldMouseUp("RightButton")
    assertEq(okClean, true, "Clean stationary right-click must arm BUTTON2")
    assertEq(stClean, "ARMED", "Clean right-click status must be ARMED")
    assertEq(SCB.bound, true, "BUTTON2 must be bound")

    local postClick = SCB.button:GetScript("PostClick")
    assert(type(postClick) == "function", "PostClick handler must exist")
    postClick(SCB.button, "LeftButton", true)
    assertEq(SCB.bound, true, "PostClick on key-down (down=true) must NOT prematurely disarm before release casts!")
    postClick(SCB.button, "LeftButton", false)
    assertEq(SCB.bound, false, "PostClick on release (down=false) must cleanly disarm BUTTON2")

    SCB:SetActive(false)
    _G.UnitChannelInfo = savedChannel
    _G.IsMouseButtonDown = savedLmb
    _G.IsSwimming = savedSwim
    _G.GetNumLootItems = savedLootCount
    _G.GetCursorPosition = savedCurPos
    _G.GetTime = savedTime
    _G.SetOverrideBindingClick = savedSetOverride
    _G.ClearOverrideBindings = savedClearOverride
end

print("OK: 56_fishing_clickmove_guard_and_channel_suppression")
