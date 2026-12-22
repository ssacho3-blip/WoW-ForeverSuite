-- Test 82: Opus 5.6 Audit Fixes Regression Suite (Lua Runtime)
-- Covers:
--   1. ProfileMigrationModel.ResolveDeviceLayout prefers latest v2.layout over stale v5 devices.legacy
--   2. Boot/Events.lua isolates module errors in combatStart, combatEnd, enterWorld, logoutCleanup
--   3. InstanceTrackerModule merges short-window re-entry into same dungeon (no double lockout count)
--      unless explicit instance reset occurred, and restores >2h activeRun on /reload inside same dungeon
--   4. FishingCastButton:SyncDock clears fsVisible=false on GEOMETRY_UNAVAILABLE
local ns = _G.ForeverSuite

local passed = 0
local function assertEq(actual, expected, msg)
    assert(actual == expected, ("FAIL [%s]: expected=%s, actual=%s"):format(msg, tostring(expected), tostring(actual)))
    passed = passed + 1
end
local function assertTrue(cond, msg)
    assert(cond, "FAIL [" .. tostring(msg) .. "]")
    passed = passed + 1
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- 1. HUD Layout Regression Fix (v5 migration + scale/resolution change)
------------------------------------------------------------------------
do
    local Mig = ns.Domain.ProfileMigrationModel
    local PS = ns.Api.ProfileStore
    local v5 = {
        schemaVersion = 5,
        v2 = {
            settings = {},
            layout = { hudWidget = { point = "CENTER", x = 1, y = 1 } },
            state = {},
        },
    }
    local migrated = Mig.Migrate(v5, {})
    assertEq(migrated.v2.profiles.devices.legacy.hudWidget.x, 1, "HUD-LAYOUT: v5 legacy seeded at x=1")

    -- Simulate user moving HUD to x=500 on scale 1.0 (writes deviceKey + v2.layout)
    local dev1 = Mig.MakeDeviceKey(1920, 1080, 1.0, false)
    migrated.v2.profiles.devices[dev1] = { hudWidget = { point = "CENTER", x = 500, y = 250 } }
    migrated.v2.layout.hudWidget = { point = "CENTER", x = 500, y = 250 }

    -- User changes UI scale 1.0 -> 0.8 (new device key): MUST inherit 500 from v2.layout, NOT 1 from devices.legacy!
    local dev2 = Mig.MakeDeviceKey(1920, 1080, 0.8, false)
    local resolved = Mig.ResolveDeviceLayout(migrated, "hudWidget", dev2, false)
    assertTrue(type(resolved) == "table", "HUD-LAYOUT: resolved layout table returned")
    assertEq(resolved.x, 500, "HUD-LAYOUT: new scale inherits latest v2.layout x=500 instead of stale legacy x=1")
    assertEq(resolved.y, 250, "HUD-LAYOUT: new scale inherits latest v2.layout y=250")

    -- When v2.layout has no entry, legacy fallback still works
    migrated.v2.layout.legacyOnly = nil
    migrated.v2.profiles.devices.legacy.legacyOnly = { point = "TOP", x = 42, y = -10 }
    local legRes = Mig.ResolveDeviceLayout(migrated, "legacyOnly", dev2, false)
    assertEq(legRes.x, 42, "HUD-LAYOUT: devices.legacy still serves as last-resort fallback")

    -- Non-table truthy devices[devKey] corruption must be repaired safely without indexing error
    local devCorrupt = Mig.MakeDeviceKey(2560, 1440, 1.0, false)
    migrated.v2.profiles.devices[devCorrupt] = true
    local corRes = Mig.ResolveDeviceLayout(migrated, "hudWidget", devCorrupt, false)
    assertEq(corRes.x, 500, "HUD-LAYOUT: truthy non-table devices[devKey] repaired cleanly")

    -- ProfileStore round-trip smoke check
    assertEq(PS:SetLayout("opusTestHud", { point = "CENTER", x = 321, y = 123 }), true, "HUD-LAYOUT: SetLayout succeeds")
    local got = PS:GetLayout("opusTestHud")
    assertEq(got.x, 321, "HUD-LAYOUT: GetLayout returns saved x=321")
end

------------------------------------------------------------------------
-- 2. Boot/Events.lua Per-Module Error Isolation
------------------------------------------------------------------------
do
    local origErrHandler = _G.geterrorhandler
    local caughtErrors = {}
    _G.geterrorhandler = function()
        return function(e) caughtErrors[#caughtErrors + 1] = tostring(e) end
    end

    -- 2a. PLAYER_REGEN_DISABLED: HudLayout:IsUnlocked() AND FishingCardHud errors must NOT block PartyGridHud:OnCombatStart
    local origHudUnlock = ns.UI.HudLayout.IsUnlocked
    local origFishCombat = ns.Features.FishingCardHud.OnCombatEntered
    local origPartyCombat = ns.Features.PartyGridHud.OnCombatStart
    local partyCombatCalls = 0
    ns.UI.HudLayout.IsUnlocked = function() error("injected hud unlock fault") end
    ns.Features.FishingCardHud.OnCombatEntered = function() error("injected fishing combat fault") end
    ns.Features.PartyGridHud.OnCombatStart = function() partyCombatCalls = partyCombatCalls + 1 end

    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(partyCombatCalls, 1, "EVENT-ISO: PartyGridHud:OnCombatStart still ran after HudLayout+FishingCardHud errors")
    assertTrue(#caughtErrors >= 2, "EVENT-ISO: both injected errors reported via geterrorhandler")

    ns.UI.HudLayout.IsUnlocked = origHudUnlock
    ns.Features.FishingCardHud.OnCombatEntered = origFishCombat
    ns.Features.PartyGridHud.OnCombatStart = origPartyCombat

    -- 2b. PLAYER_LOGOUT: FishingCardHud error must NOT block ChatToolsModule:SaveArchive
    caughtErrors = {}
    local origSoundBoost = ns.Features.FishingCardHud.soundBoost
    local origToggleSound = ns.Features.FishingCardHud.ToggleSoundBoost
    local origSaveArchive = ns.Features.ChatToolsModule.SaveArchive
    local archiveSaved = 0
    ns.Features.FishingCardHud.soundBoost = true
    ns.Features.FishingCardHud.ToggleSoundBoost = function() error("injected logout fault") end
    ns.Features.ChatToolsModule.SaveArchive = function() archiveSaved = archiveSaved + 1 end

    __FS_FIRE_EVENT("PLAYER_LOGOUT")
    assertEq(archiveSaved, 1, "EVENT-ISO: ChatToolsModule:SaveArchive still ran after logout error")
    assertTrue(#caughtErrors >= 1, "EVENT-ISO: logout fault reported via geterrorhandler")

    ns.Features.FishingCardHud.soundBoost = origSoundBoost
    ns.Features.FishingCardHud.ToggleSoundBoost = origToggleSound
    ns.Features.ChatToolsModule.SaveArchive = origSaveArchive
    _G.geterrorhandler = origErrHandler
end

------------------------------------------------------------------------
-- 3. InstanceTrackerModule: Re-entry Merge + Reset Split + >2h /reload Restore
------------------------------------------------------------------------
do
    local ITM = ns.Features.InstanceTrackerModule
    local origGI = _G.GetInstanceInfo
    local origPN = ns.Api.GameAdapters.GetPlayerName
    local origNow = _G.__FS_MOCK.now

    ns.Api.GameAdapters.GetPlayerName = function() return "수리전사" end
    ns.Api.ProfileStore:SetState("instanceLogV1", nil)
    ITM.activeRun = nil
    ITM.lastResetAt = 0

    -- Enter Deadmines at t=100000
    _G.__FS_MOCK.now = 100000
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 1, "일반", 5, 0, false, 36 end
    local st1 = ITM:OnZoneChanged()
    assertEq(st1.count1h, 1, "INST-MERGE: initial entry count1h=1")

    -- Exit alive to repair at t=100300
    _G.__FS_MOCK.now = 100300
    _G.GetInstanceInfo = function() return "서부 몰락지대", "none", 0, "", 0, 0, false, 0 end
    ITM:OnZoneChanged()
    assertEq(ITM.activeRun, nil, "INST-MERGE: exiting alive completes activeRun")

    -- Re-enter SAME dungeon 60s later (t=100360): MUST merge into existing run -> count1h stays 1!
    _G.__FS_MOCK.now = 100360
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 1, "일반", 5, 0, false, 36 end
    local st2 = ITM:OnZoneChanged()
    assertEq(st2.count1h, 1, "INST-MERGE: 60s re-entry into same dungeon does NOT double-count (count1h=1)")
    assertEq(ITM.activeRun.enteredAt, 100000, "INST-MERGE: original enteredAt preserved across re-entry")

    -- Exit again at t=100500, explicitly reset instances at t=100510, re-enter at t=100520 -> MUST count as 2!
    _G.__FS_MOCK.now = 100500
    _G.GetInstanceInfo = function() return "서부 몰락지대", "none", 0, "", 0, 0, false, 0 end
    ITM:OnZoneChanged()

    _G.__FS_MOCK.now = 100510
    __FS_FIRE_EVENT("CHAT_MSG_SYSTEM", "죽음의 폐광 인스턴스가 초기화되었습니다.")

    _G.__FS_MOCK.now = 100520
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 1, "일반", 5, 0, false, 36 end
    local st3 = ITM:OnZoneChanged()
    assertEq(st3.count1h, 2, "INST-MERGE: explicit instance reset starts fresh lockout (count1h=2)")
    assertEq(ITM.activeRun.enteredAt, 100520, "INST-MERGE: new enteredAt=100520 after reset")

    -- /reload inside the SAME dungeon after 2.5 hours (9000s > 7200s): MUST restore activeRun, not drop it!
    ITM.activeRun = nil
    _G.__FS_MOCK.now = 109520
    ITM:OnZoneChanged()
    assertTrue(ITM.activeRun ~= nil, "INST-RELOAD-2H: activeRun restored after >2h /reload inside same dungeon")
    assertEq(ITM.activeRun.enteredAt, 100520, "INST-RELOAD-2H: original enteredAt=100520 preserved after 2.5h")

    -- Reset message detector: accepts EN/KR instance resets, rejects unrelated reset text (EN & KR)
    assertEq(ns.Domain.InstanceLogModel.IsInstanceResetMessage("All instances have been reset."), true, "INST-RESET-MSG: accepts EN plural reset")
    assertEq(ns.Domain.InstanceLogModel.IsInstanceResetMessage("The Deadmines has been reset."), true, "INST-RESET-MSG: accepts EN singular reset")
    assertEq(ns.Domain.InstanceLogModel.IsInstanceResetMessage("Your talents have been reset."), false, "INST-RESET-MSG: rejects unrelated EN talent reset")
    assertEq(ns.Domain.InstanceLogModel.IsInstanceResetMessage("특성이 초기화되었습니다."), false, "INST-RESET-MSG: rejects unrelated KR talent reset")

    -- Switching difficulty (Normal 1 -> Heroic 2) on same dungeon MUST NOT merge into previous Normal run!
    _G.__FS_MOCK.now = 109600
    _G.GetInstanceInfo = function() return "서부 몰락지대", "none", 0, "", 0, 0, false, 0 end
    ITM:OnZoneChanged()
    _G.__FS_MOCK.now = 109630
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 2, "영웅", 5, 0, false, 36 end
    local stDiff = ITM:OnZoneChanged()
    assertEq(stDiff.count1h, 1, "INST-DIFF: Heroic difficulty re-entry starts fresh 1h run (older runs aged >1h)")
    assertEq(stDiff.count24h, 3, "INST-DIFF: Heroic difficulty re-entry increments 24h count to 3 (not merged)")
    assertEq(ITM.activeRun.enteredAt, 109630, "INST-DIFF: new enteredAt=109630 for different difficultyID=2")

    -- Missing realm adapter (bare name only): >7200s unlimited-age restore MUST NOT trigger
    local origCanonRealm = ns.Api.SafeAPI.GetCanonicalRealm
    ns.Api.SafeAPI.GetCanonicalRealm = function() return "" end
    ITM.lastResetAt = 0
    ns.Api.ProfileStore:SetState("instanceLogV1", {
        schema = 1,
        runs = {},
        activeRun = {
            instanceName = "죽음의 폐광",
            instanceID = 36,
            instanceType = "party",
            difficultyID = 1,
            character = "수리전사",
            enteredAt = 100000,
        },
        activeRunsByChar = {
            ["수리전사"] = {
                instanceName = "죽음의 폐광",
                instanceID = 36,
                instanceType = "party",
                difficultyID = 1,
                character = "수리전사",
                enteredAt = 100000,
            },
        },
        lastResetAt = 0,
    })
    ITM.activeRun = nil
    _G.__FS_MOCK.now = 107201
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 1, "일반", 5, 0, false, 36 end
    ITM:OnZoneChanged()
    assertEq(ITM.activeRun.enteredAt, 107201, "INST-RELOAD-NOREALM: bare-name savedRun expires after 7201s")
    ns.Api.SafeAPI.GetCanonicalRealm = origCanonRealm

    _G.GetInstanceInfo = origGI
    ns.Api.GameAdapters.GetPlayerName = origPN
    _G.__FS_MOCK.now = origNow
end

------------------------------------------------------------------------
-- 4. FishingCastButton:SyncDock clears fsVisible=false on GEOMETRY_UNAVAILABLE
------------------------------------------------------------------------
do
    local FCB = ns.Secure.FishingCastButton
    local cbtn, lbtn = FCB:EnsureDockButtons()
    assertTrue(cbtn ~= nil and lbtn ~= nil, "FISH-VIS: dock buttons exist")
    cbtn:SetAttribute("fsVisible", true)
    lbtn:SetAttribute("fsVisible", true)

    local origGetEff = ns.UI.HudLayout.GetEffectiveAnchor
    ns.UI.HudLayout.GetEffectiveAnchor = function() return nil end
    local fakeAnchor = {
        GetLeft = function() return nil end,
        GetRight = function() return nil end,
        GetBottom = function() return nil end,
    }
    local ok, reason = FCB:SyncDock(fakeAnchor, true, nil)
    assertEq(ok, false, "FISH-VIS: returns false on unavailable geometry")
    assertEq(reason, "GEOMETRY_UNAVAILABLE", "FISH-VIS: returns GEOMETRY_UNAVAILABLE")
    assertEq(cbtn:GetAttribute("fsVisible"), false, "FISH-VIS: dockCastBtn fsVisible cleared to false")
    assertEq(lbtn:GetAttribute("fsVisible"), false, "FISH-VIS: dockLureBtn fsVisible cleared to false")

    ns.UI.HudLayout.GetEffectiveAnchor = origGetEff
end

print(("PASS: 82_v713_opus_audit_fixes (%d assertions)"):format(passed))
