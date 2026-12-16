-- Test 64: ForeverSuite v6.16.0 Regression Suite
--   1. D4: WoW Forever 1.60.1 Balance & Dungeon Quest XP Hotfix Pack (Pack_balance_1601.lua)
--   2. D1: WoW Forever Tier 1 New Raids LoD DB (지하 심굴 10인 8보스 3입구 · 하이잘 정상 20인 13보스)
--          + Single-File Hotswap Override Precedence (override > base) + Multi-Wing Definitions + Raid10/Raid20 filters
--   3. F1-A: 12.1 Secret-Safe UnitHealPredictionCalculator & Legacy Fallback + Fail-Closed nil
--   4. F1-B: PartyGridModel Shapeshift Mana Bar Lock (DRUID / PRIEST / SHAMAN) + HealPredict/Absorb Ratios
--   5. F1-C: PartyUnitButtonFactory Secret-Value RenderSlotVisual (0 crashes on FS_MakeSecret hpMax/inHeal/absorb/manaCur)
--   6. F1-D: UNIT_HEAL_PREDICTION & UNIT_ABSORB_AMOUNT_CHANGED Event Wiring (0.1s throttle, ZERO aura rescan)
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "assertEq failed") .. " (expected=" .. tostring(expected) .. ", got=" .. tostring(actual) .. ")")
    end
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

local origLoad = C_AddOns.LoadAddOn
C_AddOns.LoadAddOn = function(name)
    if string.find(tostring(name), "^ForeverSuite_Data") or name == "ForeverSuite_Media_Assets" then
        local loaded = __FS_LOAD_DATA_ADDON(name)
        _G.__FS_MOCK.loadedAddOns[name] = loaded
        return loaded, loaded and nil or "LOAD_FAILED"
    end
    return origLoad(name)
end

------------------------------------------------------------------------
-- 1. D4: 1.60.1 Balance & Dungeon Quest XP Hotfix Pack
------------------------------------------------------------------------
do
    local okBase = ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
    assertEq(okBase, true, "ForeverSuite_Data must load cleanly")
    local balPack = _G.ForeverSuiteData and _G.ForeverSuiteData.balance1601
    assert(type(balPack) == "table", "balance1601 metadata pack must be registered")
    assertEq(balPack._schema, 6, "balance1601 schema must be 6")
    assertEq(balPack.balancePatch, "1.60.1-202612", "balance1601 patch stamp must match 1.60.1-202612")

    local DBM = ns.Domain.DungeonBrowserModel
    local meta = DBM.GetBalanceHotfixMeta(balPack.entries)
    assert(type(meta) == "table", "GetBalanceHotfixMeta must return hotfix metadata")
    assertEq(meta.staminaHpAbove20, 15, "1.60.1 stamina HP above level 20 must be 15")
    assertEq(meta.consumableBonusPct, 25, "1.60.1 consumable bonus must be 25%")
    assertEq(meta.outdoorDmgPct, 20, "1.60.1 outdoor mob dmg increase must be 20%")
    assertEq(meta.dungeon50DmgPct, 10, "1.60.1 Lv50+ dungeon dmg increase must be 10%")
    assertEq(meta.dungeonQuestXpBoost, true, "1.60.1 dungeon quest XP boost flag must be true")
    assertEq(DBM.GetBalanceHotfixMeta(nil), nil, "Fail-Closed: GetBalanceHotfixMeta(nil) returns nil")
end

------------------------------------------------------------------------
-- 2. D1: Tier 1 New Raids LoD DB (지하 심굴 8보스 3입구 · 하이잘 정상 13보스) & Hotswap Overrides
------------------------------------------------------------------------
do
    local okDung = ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Dungeon")
    assertEq(okDung, true, "ForeverSuite_Data_Dungeon must load cleanly")
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    assert(type(packs.raid_t1_dungeons) == "table", "raid_t1_dungeons pack must load")
    assert(type(packs.raid_t1_bosses) == "table", "raid_t1_bosses pack must load")
    assert(type(packs.raid_t1_entrances) == "table", "raid_t1_entrances pack must load")
    assert(type(packs.raid_t1_overrides) == "table", "raid_t1_overrides hotswap pack must load")

    local DBM = ns.Domain.DungeonBrowserModel
    local DCM = ns.Domain.DungeonChecklistModel
    local DBP = ns.Features.DungeonBrowserPage

    local mergedD, mergedB, mergedE = DBP:GetMergedDungeonData()
    local r10 = DBM.FilterDungeons(mergedD, "", "raid10")
    local r20 = DBM.FilterDungeons(mergedD, "", "raid20")

    local foundBarrow, foundHyjal = nil, nil
    for _, d in ipairs(r10) do
        if d.id == "barrow_deeps" then foundBarrow = d end
    end
    for _, d in ipairs(r20) do
        if d.id == "hyjal_summit" then foundHyjal = d end
    end
    assert(foundBarrow ~= nil, "지하 심굴 must appear under raid10 filter")
    assertEq(foundBarrow.title, "지하 심굴", "Canonical Korean title for Barrow Deeps")
    assertEq(foundBarrow.instance, 3052, "Barrow Deeps live instance ID from GodJohnson-6.155")
    assertEq(foundBarrow.partySize, 10, "Barrow Deeps partySize must be 10")
    assertEq(foundBarrow.bossCount, 8, "Barrow Deeps declared bossCount must be 8")

    assert(foundHyjal ~= nil, "하이잘 정상 must appear under raid20 filter")
    assertEq(foundHyjal.title, "하이잘 정상", "Canonical Korean title for Hyjal Summit")
    assertEq(foundHyjal.instance, 2981, "Hyjal Summit live instance ID from GodJohnson-6.155")
    assertEq(foundHyjal.partySize, 20, "Hyjal Summit partySize must be 20")
    assertEq(foundHyjal.bossCount, 13, "Hyjal Summit declared bossCount must be 13")

    -- Verify exact boss counts & live GodJohnson-6.155 verified names + loot
    local bdBosses = DBM.GetBossesForDungeon(mergedB, foundBarrow)
    assertEq(#bdBosses, 8, "Barrow Deeps must have exactly 8 bosses")
    assertEq(bdBosses[1].titleEn, "Chillhowl", "Barrow Deeps boss 1 must be Chillhowl")
    assertEq(bdBosses[1].title, "한기포효", "Barrow Deeps boss 1 live Korean name")
    assert(bdBosses[1].itemCount > 0, "Barrow Deeps boss 1 must expose live loot items")
    assert(type(bdBosses[1].tip) == "string" and string.find(bdBosses[1].tip, "냉기 광역", 1, true) ~= nil, "H4: Curated tactical tip preserved over generic source text")
    assertEq(bdBosses[5].titleEn, "Amethrax", "Barrow Deeps boss 5 must be Amethrax")
    assertEq(bdBosses[8].titleEn, "Sonya Darkhallow", "Barrow Deeps boss 8 must be Sonya Darkhallow")
    -- B6: Mixed-version nil-resilience check
    assert(#DBM.MergeDungeons(packs.dungeons.entries, nil, nil) == #packs.dungeons.entries, "B6: MergeDungeons nil-safe")
    assert(#DBM.MergeBosses(packs.dungeon_bosses.entries, nil, nil) == #packs.dungeon_bosses.entries, "B6: MergeBosses nil-safe")

    local hsBosses = DBM.GetBossesForDungeon(mergedB, foundHyjal)
    assertEq(#hsBosses, 13, "Hyjal Summit must have exactly 13 live bosses")
    assertEq(hsBosses[1].title, "반달라", "Hyjal Summit boss 1 live Korean name")
    assertEq(hsBosses[1].status, "verified", "Hyjal Summit boss 1 is verified from live GodJohnson-6.155")
    assert(hsBosses[1].itemCount > 0, "Hyjal Summit boss 1 must expose live loot items")

    -- Verify 3 Barrow Deeps entrances & 1 Hyjal Summit entrance without instance==0 cross-contamination
    local bdEntCount, hsEntCount = 0, 0
    for _, e in ipairs(mergedE) do
        if e.dungeon == "지하 심굴" or e.dungeonKey == "barrow_deeps" or e.key == "barrow_deeps" then
            bdEntCount = bdEntCount + 1
        end
        if e.dungeon == "하이잘 정상" or e.dungeonKey == "hyjal_summit" or e.key == "hyjal_summit" then
            hsEntCount = hsEntCount + 1
        end
    end
    assertEq(bdEntCount, 3, "Barrow Deeps must expose all 3 entrances (Winterspring, Hyjal, Blackmaw)")
    assertEq(hsEntCount, 1, "Hyjal Summit must expose its Nordrassil entrance")

    -- Multi-wing support & alias resolution in DungeonChecklistModel
    assert(DCM.GetWingsForDungeon("barrow_deeps") ~= nil, "Barrow Deeps must define outer/inner wings")
    assert(DCM.GetWingsForDungeon("hyjal_summit") ~= nil, "Hyjal Summit must define entrance/branches/sanctum wings")
    local resolvedBD = DCM.ResolveActiveDungeon(mergedD, { name = "지하 심굴" })
    assert(resolvedBD and resolvedBD.id == "barrow_deeps", "ResolveActiveDungeon matches 지하 심굴")
    local resolvedHS = DCM.ResolveActiveDungeon(mergedD, { name = "하이잘 정상" })
    assert(resolvedHS and resolvedHS.id == "hyjal_summit", "ResolveActiveDungeon matches 하이잘 정상")

    -- Hotswap override precedence (override > base) without mutating source tables
    local patchedD = DBM.MergeDungeons(packs.dungeons.entries, packs.raid_t1_dungeons.entries, {
        { target = "dungeon", id = "barrow_deeps", instance = 3199, launchStatus = "개방 완료" },
    })
    local patchedB = DBM.MergeBosses(packs.dungeon_bosses.entries, packs.raid_t1_bosses.entries, {
        { target = "boss", bossKey = "hyjal_summit_01", npcID = 279001, title = "검증된 하이잘 수호자", itemsCsv = "280001,280002", itemCount = 2, status = "verified" },
    })
    local foundPatchedD = nil
    for _, d in ipairs(patchedD) do
        if d.id == "barrow_deeps" then foundPatchedD = d end
    end
    assertEq(foundPatchedD.instance, 3199, "Override must replace barrow_deeps instance ID cleanly")
    assertEq(foundPatchedD.launchStatus, "개방 완료", "Override must replace barrow_deeps launchStatus")
    assertEq(packs.raid_t1_dungeons.entries[1].instance, 0, "Override merge must NEVER mutate source pack table")

    local foundPatchedB = nil
    for _, b in ipairs(patchedB) do
        if b.bossKey == "hyjal_summit_01" then foundPatchedB = b end
    end
    assertEq(foundPatchedB.npcID, 279001, "Override must patch Hyjal boss 1 npcID")
    assertEq(foundPatchedB.title, "검증된 하이잘 수호자", "Override must patch Hyjal boss 1 Korean title")
    assertEq(foundPatchedB.status, "verified", "Override must flip status to verified")
    assertEq(packs.raid_t1_bosses.entries[9].npcID, 0, "Override merge must NEVER mutate source boss pack")
end

------------------------------------------------------------------------
-- 3. F1-A: 12.1 UnitHealPredictionCalculator + Legacy Fallback + Fail-Closed
------------------------------------------------------------------------
do
    local GA = ns.Api.GameAdapters
    local origCreate = _G.CreateUnitHealPredictionCalculator
    local origDetail = _G.UnitGetDetailedHealPrediction
    local origLegacyH = _G.UnitGetIncomingHeals
    local origLegacyA = _G.UnitGetTotalAbsorbs

    -- 3a. Fail-Closed when no API exists
    _G.CreateUnitHealPredictionCalculator = nil
    _G.UnitGetDetailedHealPrediction = nil
    _G.UnitGetIncomingHeals = nil
    _G.UnitGetTotalAbsorbs = nil
    GA.ResetHealPredictionCapability()
    assertEq(GA.CollectRawHealPrediction("party1"), nil, "Fail-Closed: absent heal pred APIs return nil")

    -- 3b. Legacy fallback when Calculator absent
    _G.UnitGetIncomingHeals = function(u) return (u == "party1") and 1250 or 0 end
    _G.UnitGetTotalAbsorbs = function(u) return (u == "party1") and 900 or 0 end
    GA.ResetHealPredictionCapability()
    local leg = GA.CollectRawHealPrediction("party1")
    assert(type(leg) == "table" and leg.source == "legacy", "Legacy fallback activates when Calculator absent")
    assertEq(leg.inHeal, 1250, "Legacy fallback reads incoming heals")
    assertEq(leg.absorb, 900, "Legacy fallback reads damage absorbs")

    -- 3c. 12.1 Calculator path (1-time reusable instance + Reset() anti-bleed + Secret Value passthrough)
    local createCount = 0
    local resetCount = 0
    local secHeal = FS_MakeSecret(1800)
    local secAbsorb = FS_MakeSecret(2400)
    _G.CreateUnitHealPredictionCalculator = function()
        createCount = createCount + 1
        return {
            _inHeal = nil,
            _absorb = nil,
            Reset = function(self)
                resetCount = resetCount + 1
                self._inHeal = nil
                self._absorb = nil
            end,
            GetIncomingHeals = function(self) return self._inHeal end,
            GetDamageAbsorbs = function(self) return self._absorb end,
        }
    end
    _G.UnitGetDetailedHealPrediction = function(unit, _, calc)
        if unit == "party1" then
            calc._inHeal = secHeal
            calc._absorb = secAbsorb
        end
    end
    GA.ResetHealPredictionCapability()
    local p1 = GA.CollectRawHealPrediction("party1")
    local p2 = GA.CollectRawHealPrediction("party2")
    assertEq(createCount, 1, "UnitHealPredictionCalculator must be created ONCE and reused (0 per-tick allocation)")
    assertEq(resetCount, 2, "Calculator Reset() must run before every unit query to prevent cross-unit bleed")
    assert(type(p1) == "table" and p1.source == "calculator", "Calculator mode preferred on 12.1 builds")
    assert(type(p1.inHeal) ~= "nil" and ns.Api.SafeAPI.IsSecret(p1.inHeal), "Secret incoming heal passes through untouched")
    assert(type(p1.absorb) ~= "nil" and ns.Api.SafeAPI.IsSecret(p1.absorb), "Secret absorb passes through untouched")
    assert(type(p2) == "table" and type(p2.inHeal) == "nil" and type(p2.absorb) == "nil", "party2 must NOT inherit stale party1 values")

    _G.CreateUnitHealPredictionCalculator = origCreate
    _G.UnitGetDetailedHealPrediction = origDetail
    _G.UnitGetIncomingHeals = origLegacyH
    _G.UnitGetTotalAbsorbs = origLegacyA
    GA.ResetHealPredictionCapability()
end

------------------------------------------------------------------------
-- 4. F1-B: PartyGridModel Shapeshift Mana Bar Lock & Heal/Absorb Ratios
------------------------------------------------------------------------
do
    local PGM = ns.Domain.PartyGridModel

    -- Druid in Bear Form (powerType=1 Rage, 45/100) with Mana (1800/6000 = 30%)
    local bearSnap = {
        exists = true, unit = "party1", name = "곰드루", classFile = "DRUID", role = "TANK",
        connected = true, alive = true, dead = false, ghost = false, inRange = true,
        hpCur = 7000, hpMax = 10000, inHeal = 2500, absorb = 1500,
        powerType = 1, usesMana = false, powerCur = 45, powerMax = 100,
        manaCur = 1800, manaMax = 6000,
    }
    local visLocked = PGM.EvaluateUnitVisual(bearSnap, nil, { lockMana = true, showHealPredict = true })
    assertEq(visLocked.powerLockedToMana, true, "Bear Druid with lockMana=true locks power bar to Mana")
    assertEq(visLocked.powerPct, 30, "Mana-locked Bear Druid computes 30% Mana instead of 45% Rage")
    assertEq(visLocked.powerColor[3], PGM.POWER_COLORS[0][3], "Mana-locked bar uses Mana Blue color")
    assert(math.abs(visLocked.healPredictRatio - 0.25) < 0.001, "healPredictRatio = 2500/10000 = 0.25")
    assert(math.abs(visLocked.absorbRatio - 0.15) < 0.001, "absorbRatio = 1500/10000 = 0.15")

    -- Same Bear Druid with lockMana=false reverts to Rage (45%, crimson)
    local visUnlocked = PGM.EvaluateUnitVisual(bearSnap, nil, { lockMana = false, showHealPredict = false })
    assertEq(visUnlocked.powerLockedToMana, false, "lockMana=false allows Rage display")
    assertEq(visUnlocked.powerPct, 45, "Unlocked Bear Druid shows 45% Rage")
    assertEq(visUnlocked.powerColor[1], PGM.POWER_COLORS[1][1], "Unlocked Bear Druid uses Rage Red color")
    assertEq(visUnlocked.healPredictRatio, 0, "showHealPredict=false zeroes healPredictRatio")
    assertEq(visUnlocked.absorbRatio, 0, "showHealPredict=false zeroes absorbRatio")

    -- Non-hybrid Warrior NEVER locks to mana
    local warSnap = {
        exists = true, unit = "player", name = "전사", classFile = "WARRIOR",
        connected = true, alive = true, hpCur = 8000, hpMax = 8000,
        powerType = 1, usesMana = false, powerCur = 60, powerMax = 100,
    }
    local visWar = PGM.EvaluateUnitVisual(warSnap, nil, { lockMana = true })
    assertEq(visWar.powerLockedToMana, false, "Warrior never locks power bar to mana")

    -- Low-mana alert works on shapeshifted Druid when mana <= 20%
    bearSnap.manaCur = 900 -- 15% mana
    local visLowMana = PGM.EvaluateUnitVisual(bearSnap, nil, { lockMana = true })
    assertEq(visLowMana.lowMana, true, "Shapeshifted Druid at 15% mana triggers lowMana alert")
end

------------------------------------------------------------------------
-- 5. F1-C: PartyUnitButtonFactory Secret-Value RenderSlotVisual Safety
------------------------------------------------------------------------
do
    local PGF = ns.Secure.PartyUnitButtonFactory
    PGF:EnsureButtons()
    local btn1 = PGF.buttons[1]
    assert(btn1 and btn1._healPredBar and btn1._absorbBar, "PartyUnitButtonFactory creates _healPredBar and _absorbBar")

    local bearVis = ns.Domain.PartyGridModel.EvaluateUnitVisual({
        exists = true, unit = "player", name = "변신드루", classFile = "DRUID",
        connected = true, alive = true, hpCur = 6000, hpMax = 10000,
        powerType = 1, usesMana = false, powerCur = 50, powerMax = 100,
        manaCur = 4000, manaMax = 8000, hasRawMana = true,
    }, nil, { lockMana = true, showHealPredict = true })

    local secRaw = {
        hpCur = FS_MakeSecret(6000),
        hpMax = FS_MakeSecret(10000),
        powerCur = FS_MakeSecret(50),
        powerMax = FS_MakeSecret(100),
        manaCur = FS_MakeSecret(4000),
        manaMax = FS_MakeSecret(8000),
        inHeal = FS_MakeSecret(2200),
        absorb = FS_MakeSecret(1800),
    }
    local okRender = PGF:RenderSlotVisual(1, bearVis, secRaw)
    assertEq(okRender, true, "RenderSlotVisual succeeds with 100% Secret Values on hp/power/mana/inHeal/absorb")
    assertEq(btn1._healPredBar:IsShown(), true, "_healPredBar shown when secret inHeal is active")
    assertEq(btn1._absorbBar:IsShown(), true, "_absorbBar shown when secret absorb is active")

    -- Plain 0 incoming heal / absorb cleanly hides bars
    PGF:RenderSlotVisual(1, bearVis, { hpCur = 6000, hpMax = 10000, inHeal = 0, absorb = 0 })
    assertEq(btn1._healPredBar:IsShown(), false, "_healPredBar hides cleanly when plain inHeal == 0")
    assertEq(btn1._absorbBar:IsShown(), false, "_absorbBar hides cleanly when plain absorb == 0")
end

------------------------------------------------------------------------
-- 6. F1-D: UNIT_HEAL_PREDICTION & UNIT_ABSORB_AMOUNT_CHANGED Wiring + 0.1s Throttle + 0 Aura Rescan
------------------------------------------------------------------------
do
    local PGH = ns.Features.PartyGridHud
    PGH:Init()
    PGH.previewMode = false
    _G.__FS_MOCK.inGroup = true
    _G.__FS_MOCK.inRaid = false
    PGH:SyncLayout()

    local origScan = ns.Api.GameAdapters.ScanUnitAurasForRaidFrame
    local auraScans = 0
    ns.Api.GameAdapters.ScanUnitAurasForRaidFrame = function(...)
        auraScans = auraScans + 1
        return {}, true
    end
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local fakeNow = 100.0
    ns.Api.GameAdapters.GetMonotonicTime = function() return fakeNow end

    PGH._healPredAt = {}
    PGH._auraCache = { player = { helpful = {}, harmful = {}, readable = true } }
    local origRefresh = PGH.RefreshUnit
    local refreshCalls = 0
    local lastRescanArg = nil
    PGH.RefreshUnit = function(self, u, rescan)
        refreshCalls = refreshCalls + 1
        lastRescanArg = rescan
        return origRefresh(self, u, rescan)
    end

    __FS_FIRE_EVENT("UNIT_HEAL_PREDICTION", "player")
    assertEq(refreshCalls, 1, "UNIT_HEAL_PREDICTION triggers PartyGridHud:RefreshUnit")
    assertEq(lastRescanArg, false, "UNIT_HEAL_PREDICTION must pass rescanAuras=false")
    assertEq(auraScans, 0, "UNIT_HEAL_PREDICTION must trigger ZERO aura scans")

    -- Second burst within 0.05s is throttled
    fakeNow = 100.05
    __FS_FIRE_EVENT("UNIT_ABSORB_AMOUNT_CHANGED", "player")
    assertEq(refreshCalls, 1, "0.1s per-unit throttle suppresses rapid back-to-back heal/absorb burst")

    -- After 0.12s, UNIT_ABSORB_AMOUNT_CHANGED executes cleanly
    fakeNow = 100.12
    __FS_FIRE_EVENT("UNIT_ABSORB_AMOUNT_CHANGED", "player")
    assertEq(refreshCalls, 2, "UNIT_ABSORB_AMOUNT_CHANGED executes after 0.1s throttle window")
    assertEq(auraScans, 0, "UNIT_ABSORB_AMOUNT_CHANGED must trigger ZERO aura scans")

    PGH.RefreshUnit = origRefresh
    ns.Api.GameAdapters.ScanUnitAurasForRaidFrame = origScan
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    _G.__FS_MOCK.inGroup = false
end

print("PASS: 64_v616_t1_raids_balance_healpred_manalock (1.60.1 Balance, Tier 1 Raids + Overrides, 12.1 HealPred & Mana Lock verified)")
