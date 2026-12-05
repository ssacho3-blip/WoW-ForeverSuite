-- Test 57: v6.10.3 Full Audit P1 & P2 Fixes Regression Suite
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. P1-1: Pinned Dungeon QuickLoot Popup MUST become click-through in combat
------------------------------------------------------------------------
do
    local DB = ns.Features.DungeonBrowserPage
    DB:EnsureQuickLootHud()
    DB:SetQuickLootPinned(true)
    DB.quickLootPopup:Show()

    local popMouse, popWheel, row1Mouse = true, true, true
    local origPopMouse = DB.quickLootPopup.EnableMouse
    local origPopWheel = DB.quickLootPopup.EnableMouseWheel
    local origRowMouse = DB.quickLootRows[1].EnableMouse
    DB.quickLootPopup.EnableMouse = function(_, flag) popMouse = flag end
    DB.quickLootPopup.EnableMouseWheel = function(_, flag) popWheel = flag end
    DB.quickLootRows[1].EnableMouse = function(_, flag) row1Mouse = flag end

    DB:OnCombatChanged(true)
    assertEq(DB.quickLootClickThrough, true, "P1-1: Pinned checklist must enable click-through in combat")
    assertEq(popMouse, false, "P1-1: Popup EnableMouse must be false during combat")
    assertEq(popWheel, false, "P1-1: Popup EnableMouseWheel must be false during combat")
    assertEq(row1Mouse, false, "P1-1: Child checklist row EnableMouse must be false during combat")

    DB:OnCombatChanged(false)
    assertEq(DB.quickLootClickThrough, false, "P1-1: Combat exit must disable click-through")
    assertEq(popMouse, true, "P1-1: Popup EnableMouse must restore OOC")
    assertEq(popWheel, true, "P1-1: Popup EnableMouseWheel must restore OOC")
    assertEq(row1Mouse, true, "P1-1: Child row EnableMouse must restore OOC")

    DB.quickLootPopup.EnableMouse = origPopMouse
    DB.quickLootPopup.EnableMouseWheel = origPopWheel
    DB.quickLootRows[1].EnableMouse = origRowMouse
    DB:SetQuickLootPinned(false)
    DB.quickLootPopup:Hide()
end

------------------------------------------------------------------------
-- 2. P1-2: Field UNIT_INVENTORY_CHANGED skips heavy Dungeon ViewModel build
------------------------------------------------------------------------
do
    local DB = ns.Features.DungeonBrowserPage
    DB:EnsureQuickLootHud()
    DB.activeRun = nil
    DB.quickLootBtn:Hide()
    DB.quickLootPopup:Hide()

    local vmCalls = 0
    local origBuild = DB.BuildCurrentChecklistViewModel
    DB.BuildCurrentChecklistViewModel = function(...)
        vmCalls = vmCalls + 1
        return origBuild(...)
    end

    local ok = DB:RefreshQuickLootHud(false)
    assertEq(ok, false, "P1-2: RefreshQuickLootHud(false) must early-return in open world when hidden")
    assertEq(vmCalls, 0, "P1-2: Must NOT build heavy Dungeon ViewModel on field equipment swaps")

    DB.BuildCurrentChecklistViewModel = origBuild
end

------------------------------------------------------------------------
-- 3. P1-3: FishingCardHud 1s TickTimerOnly updates meta without SyncDock/QuestLog
------------------------------------------------------------------------
do
    local FH = ns.Features.FishingCardHud
    local SCB = ns.Secure.FishingCastButton
    FH:Open()

    local syncCalls = 0
    local origSync = SCB.SyncDock
    SCB.SyncDock = function(...)
        syncCalls = syncCalls + 1
        return origSync(...)
    end

    local qLogCalls = 0
    local origQLog = ns.Api.SafeAPI.CollectQuestLog
    ns.Api.SafeAPI.CollectQuestLog = function(...)
        qLogCalls = qLogCalls + 1
        return origQLog(...)
    end

    -- Same zone & pole -> lightweight TickTimerOnly must NOT re-sync dock or scan quest log
    local okTick = FH:TickTimerOnly()
    assertEq(okTick, true, "P1-3: TickTimerOnly succeeds on steady state")
    assertEq(syncCalls, 0, "P1-3: 1s tick must NOT call SyncDock on steady state")
    assertEq(qLogCalls, 0, "P1-3: 1s tick must NOT call CollectQuestLog on steady state")

    -- Changing zone promotes TickTimerOnly into full Refresh() automatically
    local prevZone = _G.__FS_MOCK.zoneText
    _G.__FS_MOCK.zoneText = "불모의 땅"
    FH:TickTimerOnly()
    assert(syncCalls >= 1, "P1-3: Zone change during tick must auto-promote to full Refresh()")
    _G.__FS_MOCK.zoneText = prevZone

    SCB.SyncDock = origSync
    ns.Api.SafeAPI.CollectQuestLog = origQLog
    FH:Close()
end

------------------------------------------------------------------------
-- 4. P1-4: Multi-zone Fishing row click MUST NOT send player to wrong continent
------------------------------------------------------------------------
do
    local FH = ns.Features.FishingCardHud
    FH:Init()
    local savedPos = _G.__FS_MOCK.playerPos
    _G.__FS_MOCK.playerPos = { mapID = 1411, x = 0.50, y = 0.50, facing = 0 } -- Durotar (Horde)

    local navCalls = 0
    local origSetTarget = ns.Features.NavigationHud.SetTarget
    ns.Features.NavigationHud.SetTarget = function(...)
        navCalls = navCalls + 1
        return true, "APPLIED"
    end

    local row1 = FH.fishRows[1]
    row1._fishEntry = {
        mapID = 1429, -- Elwynn Forest representative coord
        x = 0.44,
        y = 0.67,
        minSkill = 1,
        title = "빛깔좋은 망둥어",
        zone = "엘윈 숲 · 던 모로 · 듀로타 · 멀고어",
    }
    local printsBefore = #_G.__FS_MOCK.printed
    row1:GetScript("OnClick")(row1, "LeftButton")
    assertEq(navCalls, 0, "P1-4: Multi-zone fish clicked in Durotar must NOT set waypoint to Elwynn Forest")
    assert(#_G.__FS_MOCK.printed > printsBefore and string.find(_G.__FS_MOCK.printed[#_G.__FS_MOCK.printed], "현재 지역 수면", 1, true),
        "P1-4: Multi-zone fish on another map must print helpful local-water notice")

    -- Same mapID (player IS in Elwynn Forest 1429) still sets waypoint normally
    _G.__FS_MOCK.playerPos = { mapID = 1429, x = 0.40, y = 0.60, facing = 0 }
    row1:GetScript("OnClick")(row1, "LeftButton")
    assertEq(navCalls, 1, "P1-4: Multi-zone fish on matching mapID still sets waypoint")

    ns.Features.NavigationHud.SetTarget = origSetTarget
    _G.__FS_MOCK.playerPos = savedPos
end

------------------------------------------------------------------------
-- 5. P2-1 + P2-3: WorldMapOverlay mapID index cache & SafeAPI stub version
------------------------------------------------------------------------
do
    local WMO = ns.Features.WorldMapOverlay
    local mockPack = {
        entries = {
            { mapID = 1411, questID = 101 },
            { mapID = 1429, questID = 102 },
            { mapID = 1411, questID = 103 },
        },
    }
    local b1411 = WMO:GetIndexedQuestEntries(mockPack, 1411, 1)
    local b1429 = WMO:GetIndexedQuestEntries(mockPack, 1429, 1)
    assertEq(#b1411, 2, "P2-1: Indexed bucket for map 1411 has 2 entries")
    assertEq(#b1429, 1, "P2-1: Indexed bucket for map 1429 has 1 entry")
    -- Epoch bump rebuilds index cleanly
    mockPack.entries[4] = { mapID = 1411, questID = 104 }
    local b1411v2 = WMO:GetIndexedQuestEntries(mockPack, 1411, 2)
    assertEq(#b1411v2, 3, "P2-1: Epoch/length change invalidates and rebuilds mapID index")

    -- SafeAPI fallback version stub matches GetAddonVersion()
    local savedData = _G.ForeverSuiteData
    _G.ForeverSuiteData = nil
    _G.ForeverSuite_RegisterPack("_test_ver_stub", 6, { title = "stub" }, 1, 1, {})
    assertEq(_G.ForeverSuiteData.version, ns.Api.SafeAPI.GetAddonVersion(), "P2-3: SafeAPI data stub version must match GetAddonVersion()")
    _G.ForeverSuiteData = savedData
end

print("OK: 57_v6103_audit_p1_p2_fixes")
