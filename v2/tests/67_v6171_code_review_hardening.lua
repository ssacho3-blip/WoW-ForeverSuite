-- Test 67: ForeverSuite v6.17.1 Full Code Review Hardening (P1 x7 + P2 x9 Regression Suite)
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local passed = 0
local function assertEq(actual, expected, msg)
    assert(actual == expected, ("FAIL [%s]: expected=%s, actual=%s"):format(msg, tostring(expected), tostring(actual)))
    passed = passed + 1
end

local function assertTrue(cond, msg)
    assert(cond, "FAIL [" .. tostring(msg) .. "]")
    passed = passed + 1
end

ns.Features.Bootstrap:Init()

------------------------------------------------------------------------
-- 1. [P1-1] Secret-Safe Bridge Field Selection (zero `secret or fallback` truthiness)
------------------------------------------------------------------------
do
    local DMB = ns.Bridges.DamageMeterBridge
    local ETB = ns.Bridges.EncounterTimelineBridge
    local origIsSecret = ns.Api.SafeAPI.IsSecret
    local origDM = _G.C_DamageMeter
    local origET = _G.C_EncounterTimeline
    local origTime = ns.Api.GameAdapters.GetMonotonicTime

    local SECRET_SENTINEL = { __secret = true }
    ns.Api.SafeAPI.IsSecret = function(v)
        if v == SECRET_SENTINEL then return true end
        return origIsSecret(v)
    end

    -- DamageMeterBridge: primary field is Secret, secondary field is plain -> safely picks secondary without truthiness error
    ns.Api.ProfileStore:Set("combat", "showNativeDamageMeter", true)
    _G.C_DamageMeter = {
        GetCombatSessionFromType = function()
            return {
                combatSources = {
                    { name = "전사", totalAmount = SECRET_SENTINEL, total = 15200, amountPerSecond = SECRET_SENTINEL, perSecond = 410.4 },
                    { name = SECRET_SENTINEL, totalAmount = 99999, amountPerSecond = 999 },
                },
            }
        end,
    }
    ns.Api.Compat121:Reset()
    local dm = DMB:GetSessionSummary(5, 0)
    assertTrue(dm.available == true, "DamageMeterBridge available when enabled")
    assertEq(#dm.rows, 1, "DamageMeterBridge drops Secret-named row and safely extracts plain fallback total/perSecond")
    assertEq(dm.rows[1].name, "전사", "DamageMeterBridge row name")
    assertEq(dm.rows[1].total, 15200, "DamageMeterBridge fallback total extracted safely")
    assertEq(dm.rows[1].perSecond, 410, "DamageMeterBridge fallback perSecond extracted safely")
    ns.Api.ProfileStore:Set("combat", "showNativeDamageMeter", false)

    -- EncounterTimelineBridge: Secret primary fields + raw duration without startTime rejected vs startTime+duration derived
    ns.Api.GameAdapters.GetMonotonicTime = function() return 1000 end
    _G.C_EncounterTimeline = {
        GetEventList = function()
            return {
                { id = 1, spellName = SECRET_SENTINEL, name = "화염 숨결", remaining = SECRET_SENTINEL, timeRemaining = 7.4 },
                { id = 2, spellName = "잘못된 총지속", duration = 30 }, -- no startTime -> must be ignored!
                { id = 3, spellName = "암흑 폭풍", startTime = 995, duration = 12 }, -- 995+12-1000 = 7s -> valid!
            }
        end,
    }
    ns.Api.Compat121:Reset()
    local evs = ETB:GetUpcomingEvents(5)
    assertEq(#evs, 2, "EncounterTimelineBridge skips raw duration-only events and keeps valid remaining/startTime+duration events")
    assertEq(evs[1].label, "암흑 폭풍", "startTime+duration event sorted first (7.0s < 7.4s)")
    assertEq(evs[1].remainingSec, 7, "startTime+duration remainingSec computed accurately")
    assertEq(evs[2].label, "화염 숨결", "Secret spellName bypassed safely to plain name")

    ns.Api.SafeAPI.IsSecret = origIsSecret
    _G.C_DamageMeter = origDM
    _G.C_EncounterTimeline = origET
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    ns.Api.Compat121:Reset()
end

------------------------------------------------------------------------
-- 2. [P1-2] ProcCooldownHud Weapon Enchant Secret Expiration Guard + Slash Management
------------------------------------------------------------------------
do
    local PCH = ns.Features.ProcCooldownHud
    local origIsSecret = ns.Api.SafeAPI.IsSecret
    local origWE = _G.GetWeaponEnchantInfo

    local SECRET_EXP = 99999
    ns.Api.SafeAPI.IsSecret = function(v)
        if v == SECRET_EXP then return true end
        return origIsSecret(v)
    end
    _G.GetWeaponEnchantInfo = function()
        return true, SECRET_EXP, 1, 100, false, nil, 0, 0
    end

    PCH:ClearFixedProcRules()
    local okAdd, norm = PCH:AddFixedProcRule({ id = "mh_test", kind = "weapon_enchant", slot = 16, label = "주무기 부여!" })
    assertTrue(okAdd == true and norm.id == "mh_test", "AddFixedProcRule accepts valid weapon_enchant rule")
    local triggered, hitId = PCH:RefreshProcs()
    assertTrue(triggered == true and hitId == "mh_test", "RefreshProcs handles Secret mhExp without arithmetic error")

    local list = PCH:ListFixedProcRules()
    assertEq(#list, 1, "ListFixedProcRules returns 1 custom rule")
    local okRem, cnt = PCH:RemoveFixedProcRule("mh_test")
    assertTrue(okRem == true and cnt == 1, "RemoveFixedProcRule removes matching rule by id")
    assertEq(#PCH:ListFixedProcRules(), 0, "ListFixedProcRules empty after removal")

    -- Re-add and verify ClearFixedProcRules
    PCH:AddFixedProcRule({ kind = "aura", auraName = "테스트 집중" })
    assertEq(#PCH:ListFixedProcRules(), 1, "Rule added before clear")
    PCH:ClearFixedProcRules()
    assertEq(#PCH:ListFixedProcRules(), 0, "ClearFixedProcRules empties custom rules")

    ns.Api.SafeAPI.IsSecret = origIsSecret
    _G.GetWeaponEnchantInfo = origWE
end

------------------------------------------------------------------------
-- 3. [P1-3] PartyGridHud Trailing-Edge Flush on Throttled Heal Prediction
------------------------------------------------------------------------
do
    local PGH = ns.Features.PartyGridHud
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local origRunAfter = ns.Api.GameAdapters.RunAfter
    local origRefreshUnit = PGH.RefreshUnit

    local now = 500.0
    local scheduled = {}
    local refreshedUnits = {}
    ns.Api.GameAdapters.GetMonotonicTime = function() return now end
    ns.Api.GameAdapters.RunAfter = function(delay, fn)
        scheduled[#scheduled + 1] = { delay = delay, fn = fn }
    end
    PGH.RefreshUnit = function(_, unit)
        refreshedUnits[#refreshedUnits + 1] = unit
        return 1
    end
    PGH._healPredAt = {}
    PGH._healPredPending = {}

    -- First event runs immediately
    PGH:OnUnitHealPrediction("party1")
    assertEq(#refreshedUnits, 1, "First UNIT_HEAL_PREDICTION refreshes immediately")
    assertEq(#scheduled, 0, "No trailing flush scheduled on unthrottled call")

    -- Burst events within 0.10s schedule exactly ONE trailing flush
    now = 500.03
    PGH:OnUnitHealPrediction("party1")
    now = 500.05
    PGH:OnUnitHealPrediction("party1")
    assertEq(#refreshedUnits, 1, "Throttled burst does not spam immediate refresh")
    assertEq(#scheduled, 1, "Exactly one trailing flush scheduled per unit")

    -- Fire scheduled trailing callback -> final 0-heal update delivered cleanly
    now = 500.10
    scheduled[1].fn()
    assertEq(#refreshedUnits, 2, "Trailing flush executes final RefreshUnit so heal bar never sticks")
    assertTrue(PGH._healPredPending["party1"] == nil, "Pending flag cleared after flush")

    ns.Api.GameAdapters.GetMonotonicTime = origTime
    ns.Api.GameAdapters.RunAfter = origRunAfter
    PGH.RefreshUnit = origRefreshUnit
end

------------------------------------------------------------------------
-- 4. [P1-4] + [P2-7] LedgerPage GPH Baseline Isolation & Loot Parsing/Subclasses
------------------------------------------------------------------------
do
    local LP = ns.Features.LedgerPage
    local origAuc = ns.Bridges.Auctionator.GetAuctionPrice
    local origSell = ns.Api.GameAdapters.GetItemSellPrice
    local origMeta = ns.Api.GameAdapters.GetItemEquipMetaSafe

    ns.Bridges.Auctionator.GetAuctionPrice = function() return nil end
    ns.Api.GameAdapters.GetItemSellPrice = function() return 1000 end

    -- Simulate 50g earned before GPH reset
    LP.sessionIncome = 500000
    LP.sessionExpense = 0
    LP.gphStartedAt = 100
    LP.gphCoinBaseline = 0
    LP.gphLootCopper = 0
    LP.gphGatherCopper = 0

    local before = LP:GetLiveGphBreakdown(1900)
    assertEq(before.rawCoinCopper, 500000, "Pre-reset rawCoinCopper includes 50g")

    -- Reset GPH session -> baseline snapshots 50g so post-reset rawCoin starts at 0!
    LP:ResetGphSession(2000)
    assertEq(LP.gphCoinBaseline, 500000, "ResetGphSession snapshots session net coin baseline")
    local afterNoGain = LP:GetLiveGphBreakdown(2020)
    assertEq(afterNoGain.rawCoinCopper, 0, "Post-reset GPH has 0 rawCoin leakage from prior session")
    assertEq(afterNoGain.totalGph, 0, "Post-reset GPH does not fabricate spike from old session coin")

    -- Subsequent 2g earned counts accurately
    LP.sessionIncome = 520000
    local afterGain = LP:GetLiveGphBreakdown(3800) -- 1800s = 0.5h
    assertEq(afterGain.rawCoinCopper, 20000, "Only post-reset delta (+2g) counted")
    assertEq(afterGain.rawCoinGph, 40000, "+2g in 30m = 4g/h")

    -- Korean trailing period "x3." + Cloth subclassID=5 -> loot (not gather)
    ns.Api.GameAdapters.GetItemEquipMetaSafe = function() return { classID = 7, subclassID = 5 } end
    local rCloth = LP:OnLootChatMessage("아이템을 받았습니다: |cffffffff|Hitem:2589::::::::60:::::::|h[리넨 옷감]|h|r x3.")
    assertTrue(rCloth and rCloth.count == 3 and rCloth.copper == 3000, "Korean pushed-item + trailing period x3. parsed cleanly")
    assertEq(LP.gphLootCopper, 3000, "Trade Goods Cloth (subclass 5) classified as loot, not gather")
    assertEq(LP.gphGatherCopper, 0, "Cloth does not inflate gatherMarketCopper")

    -- English "You receive item" + Herb subclassID=9 -> gather
    ns.Api.GameAdapters.GetItemEquipMetaSafe = function() return { classID = 7, subclassID = 9 } end
    local rHerb = LP:OnLootChatMessage("You receive item: |cff1eff00|Hitem:13468::::::::60:::::::|h[Black Lotus]|h|r x2.")
    assertTrue(rHerb and rHerb.count == 2, "English 'You receive item' x2. parsed cleanly")
    assertEq(LP.gphGatherCopper, 2000, "Herb (subclass 9) classified as gather")

    ns.Bridges.Auctionator.GetAuctionPrice = origAuc
    ns.Api.GameAdapters.GetItemSellPrice = origSell
    ns.Api.GameAdapters.GetItemEquipMetaSafe = origMeta
end

------------------------------------------------------------------------
-- 5. [P1-5] + [P2-6] TooltipModel Shield / Relic / Ranged / Lv40 Armor Compatibility
------------------------------------------------------------------------
do
    local TM = ns.Domain.TooltipModel
    local emptySnap = {
        readable = true,
        physicalSlots = {
            [5]  = { readable = true, occupied = true, ilvl = 30 },
            [17] = { readable = true, occupied = false, ilvl = 0 },
            [18] = { readable = true, occupied = false, ilvl = 0 },
        },
    }

    -- Shield (classID=4, subclassID=6)
    local shield = { equipLoc = "INVTYPE_SHIELD", classID = 4, subclassID = 6 }
    assertTrue(TM.EvaluateItemUpgrade(shield, 55, emptySnap, "MAGE", 60) == nil, "Mage cannot equip Shield -> nil")
    assertTrue(TM.EvaluateItemUpgrade(shield, 55, emptySnap, "DRUID", 60) == nil, "Druid cannot equip Shield -> nil")
    assertTrue(TM.EvaluateItemUpgrade(shield, 55, emptySnap, "WARRIOR", 60) ~= nil, "Warrior can equip Shield -> upgrade")
    assertTrue(TM.EvaluateItemUpgrade(shield, 55, emptySnap, "SHAMAN", 60) ~= nil, "Shaman can equip Shield -> upgrade")

    -- Relics (Libram=7, Idol=8, Totem=9)
    local libram = { equipLoc = "INVTYPE_RELIC", classID = 4, subclassID = 7 }
    local idol = { equipLoc = "INVTYPE_RELIC", classID = 4, subclassID = 8 }
    local totem = { equipLoc = "INVTYPE_RELIC", classID = 4, subclassID = 9 }
    assertTrue(TM.EvaluateItemUpgrade(libram, 60, emptySnap, "WARRIOR", 60) == nil, "Warrior cannot equip Libram")
    assertTrue(TM.EvaluateItemUpgrade(libram, 60, emptySnap, "PALADIN", 60) ~= nil, "Paladin can equip Libram")
    assertTrue(TM.EvaluateItemUpgrade(idol, 60, emptySnap, "SHAMAN", 60) == nil, "Shaman cannot equip Idol")
    assertTrue(TM.EvaluateItemUpgrade(idol, 60, emptySnap, "DRUID", 60) ~= nil, "Druid can equip Idol")
    assertTrue(TM.EvaluateItemUpgrade(totem, 60, emptySnap, "DRUID", 60) == nil, "Druid cannot equip Totem")
    assertTrue(TM.EvaluateItemUpgrade(totem, 60, emptySnap, "SHAMAN", 60) ~= nil, "Shaman can equip Totem")

    -- Ranged (Wand=19, Bow=2)
    local wand = { equipLoc = "INVTYPE_RANGEDRIGHT", classID = 2, subclassID = 19 }
    local bow = { equipLoc = "INVTYPE_RANGED", classID = 2, subclassID = 2 }
    assertTrue(TM.EvaluateItemUpgrade(wand, 50, emptySnap, "DRUID", 60) == nil, "Druid with empty slot 18 cannot equip Wand")
    assertTrue(TM.EvaluateItemUpgrade(wand, 50, emptySnap, "WARRIOR", 60) == nil, "Warrior cannot equip Wand")
    assertTrue(TM.EvaluateItemUpgrade(wand, 50, emptySnap, "MAGE", 60) ~= nil, "Mage can equip Wand")
    assertTrue(TM.EvaluateItemUpgrade(bow, 50, emptySnap, "DRUID", 60) == nil, "Druid cannot equip Bow")
    assertTrue(TM.EvaluateItemUpgrade(bow, 50, emptySnap, "MAGE", 60) == nil, "Mage cannot equip Bow")
    assertTrue(TM.EvaluateItemUpgrade(bow, 50, emptySnap, "HUNTER", 60) ~= nil, "Hunter can equip Bow")

    -- Lv < 40 Plate/Mail unlock gate
    local plate = { equipLoc = "INVTYPE_CHEST", classID = 4, subclassID = 4 }
    local mail = { equipLoc = "INVTYPE_CHEST", classID = 4, subclassID = 3 }
    assertTrue(TM.EvaluateItemUpgrade(plate, 42, emptySnap, "WARRIOR", 35) == nil, "Lv35 Warrior cannot wear Plate yet")
    assertTrue(TM.EvaluateItemUpgrade(plate, 42, emptySnap, "WARRIOR", 40) ~= nil, "Lv40 Warrior can wear Plate")
    assertTrue(TM.EvaluateItemUpgrade(mail, 42, emptySnap, "HUNTER", 35) == nil, "Lv35 Hunter cannot wear Mail yet")
    assertTrue(TM.EvaluateItemUpgrade(mail, 42, emptySnap, "HUNTER", 40) ~= nil, "Lv40 Hunter can wear Mail")
end

------------------------------------------------------------------------
-- 6. [P1-6] + [P1-7] CombatAssistHud Active-Only Totem Ticker & Pet Icon Offset
------------------------------------------------------------------------
do
    local CAH = ns.Features.CombatAssistHud
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origTotems = ns.Api.GameAdapters.GetShamanTotemsSafe
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local origStartTicker = ns.Api.GameAdapters.StartTicker
    local origCancelTicker = ns.Api.GameAdapters.CancelTicker
    local origPet = ns.Api.GameAdapters.GetPetHappinessSafe

    local activeTickers = 0
    local cancelledTickers = 0
    ns.Api.GameAdapters.StartTicker = function(interval, fn)
        activeTickers = activeTickers + 1
        return { interval = interval, fn = fn }
    end
    ns.Api.GameAdapters.CancelTicker = function()
        cancelledTickers = cancelledTickers + 1
    end
    ns.Api.GameAdapters.GetPlayerClass = function() return "SHAMAN" end
    ns.Api.GameAdapters.GetMonotonicTime = function() return 100 end
    ns.Api.GameAdapters.GetShamanTotemsSafe = function()
        return { { slot = 1, name = "불타는 토템", startTime = 80, duration = 60 } }
    end

    local st1 = CAH:Refresh(true)
    assertEq(st1, "SHAMAN_TOTEMS", "Shaman active totem enters SHAMAN_TOTEMS state")
    assertTrue(CAH.totemTicker ~= nil and activeTickers == 1, "Active-only 1.0s totem ticker started")

    -- Totem expires -> ticker immediately stopped (0% idle CPU)
    ns.Api.GameAdapters.GetMonotonicTime = function() return 200 end
    local st2 = CAH:Refresh(true)
    assertEq(st2, "CLEAR", "Expired totem clears strip")
    assertTrue(CAH.totemTicker == nil and cancelledTickers == 1, "Totem ticker cancelled immediately when 0 totems remain")

    -- Hunter pet unhappy alert shifts label offset +10 and resets to 0 on clear
    ns.Api.GameAdapters.GetPlayerClass = function() return "HUNTER" end
    ns.Api.GameAdapters.GetPetHappinessSafe = function() return { happiness = 1, damagePct = 75, loyaltyRate = -1 } end
    local lastPointX = nil
    local origSetPoint = CAH.label.SetPoint
    CAH.label.SetPoint = function(self, pt, rel, relPt, x, y)
        lastPointX = x
        return origSetPoint(self, pt, rel, relPt, x, y)
    end
    local st3 = CAH:Refresh(true)
    assertEq(st3, "PET_HAPPINESS", "Hunter unhappy pet enters PET_HAPPINESS")
    assertEq(lastPointX, 10, "Label offset shifts +10px to clear petIcon")
    ns.Api.GameAdapters.GetPetHappinessSafe = function() return { happiness = 3, damagePct = 125, loyaltyRate = 1 } end
    CAH:Refresh(true)
    assertEq(lastPointX, 0, "Label offset resets to 0 when petIcon hidden")
    CAH.label.SetPoint = origSetPoint

    ns.Api.GameAdapters.GetPlayerClass = origClass
    ns.Api.GameAdapters.GetShamanTotemsSafe = origTotems
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    ns.Api.GameAdapters.StartTicker = origStartTicker
    ns.Api.GameAdapters.CancelTicker = origCancelTicker
    ns.Api.GameAdapters.GetPetHappinessSafe = origPet
end

------------------------------------------------------------------------
-- 7. [P2] Caching, Merge Key Alignment, XP Badge Delta & HealPred Legacy Fallback
------------------------------------------------------------------------
do
    -- DungeonBrowserPage memoization
    local DBP = ns.Features.DungeonBrowserPage
    DBP._mergedDungeonCache = nil
    local d1, b1, e1 = DBP:GetMergedDungeonData()
    local d2, b2, e2 = DBP:GetMergedDungeonData()
    assertTrue(d1 == d2 and b1 == b2 and e1 == e2, "GetMergedDungeonData memoizes merged tables across consecutive calls")

    -- DungeonBrowserModel MergeBosses dungeonKey#order dedup & MergeEntrances composite override isolation
    local DBM = ns.Domain.DungeonBrowserModel
    local mb = DBM.MergeBosses(
        { { dungeonKey = "test_raid", order = 1, title = "Old Boss" } },
        { { dungeonKey = "test_raid", order = 1, title = "New Boss" } },
        { { target = "boss", dungeonKey = "test_raid", order = 1, tip = "Hotfix Tip" } }
    )
    assertEq(#mb, 1, "MergeBosses deduplicates rows without bossKey via dungeonKey#order")
    assertEq(mb[1].title, "New Boss", "Later pack supersedes base row")
    assertEq(mb[1].tip, "Hotfix Tip", "Override applied via dungeonKey#order")

    local me = DBM.MergeEntrances(
        {
            { dungeon = "던전A", key = "main", note = "A-old" },
            { dungeon = "던전B", key = "main", note = "B-old" },
        },
        {},
        { { target = "entrance", dungeon = "던전A", key = "main", note = "A-new" } }
    )
    assertEq(me[1].note, "A-new", "Composite dungeon:key entrance override updates target dungeon")
    assertEq(me[2].note, "B-old", "Composite override does not bleed into another dungeon sharing key='main'")

    -- TooltipEnhanceModule gear snapshot cache + invalidation
    local TTM = ns.Features.TooltipEnhanceModule
    local origGearFn = ns.Api.GameAdapters.GetEquippedGearSnapshot
    local calls = 0
    ns.Api.GameAdapters.GetEquippedGearSnapshot = function()
        calls = calls + 1
        return { readable = true, physicalSlots = {} }
    end
    TTM:InvalidateEquippedGearCache()
    local s1 = TTM:GetCachedEquippedGearSnapshot()
    local s2 = TTM:GetCachedEquippedGearSnapshot()
    assertTrue(s1 == s2 and calls == 1, "GetCachedEquippedGearSnapshot avoids repeated 18-slot scans")
    TTM:InvalidateEquippedGearCache()
    local s3 = TTM:GetCachedEquippedGearSnapshot()
    assertTrue(s3 ~= nil and calls == 2, "InvalidateEquippedGearCache forces fresh read after gear swap")
    ns.Api.GameAdapters.GetEquippedGearSnapshot = origGearFn

    -- QuestTrackerView RefreshXpBuffBadgeIfChanged delta-check
    local QTV = ns.Features.QuestTrackerView
    local origScan = ns.Api.GameAdapters.ScanPlayerHelpfulAuras
    local origLvl = ns.Api.GameAdapters.GetPlayerLevel
    local origQTime = ns.Api.GameAdapters.GetMonotonicTime
    ns.Api.GameAdapters.GetPlayerLevel = function() return 45 end
    ns.Api.GameAdapters.GetMonotonicTime = function() return 1000 end
    local stacks = 1
    ns.Api.GameAdapters.ScanPlayerHelpfulAuras = function()
        return { { spellId = 433106, name = "충분한 휴식", applications = stacks, expirationTime = 4600 } }, true
    end
    QTV:Init()
    QTV:Render({}, {})
    assertTrue(QTV:RefreshXpBuffBadgeIfChanged() == false, "Unchanged XP badge skips redundant re-render")
    stacks = 2
    assertTrue(QTV:RefreshXpBuffBadgeIfChanged() == true, "Changed Sleeping Bag stack (1->2) triggers live badge refresh")
    ns.Api.GameAdapters.ScanPlayerHelpfulAuras = origScan
    ns.Api.GameAdapters.GetPlayerLevel = origLvl
    ns.Api.GameAdapters.GetMonotonicTime = origQTime

    -- Unit.lua EnsureHealPredictionMode transient calculator failure -> legacy fallback
    local origCalc = _G.CreateUnitHealPredictionCalculator
    local origDet = _G.UnitGetDetailedHealPrediction
    local origLegH = _G.UnitGetIncomingHeals
    _G.CreateUnitHealPredictionCalculator = function() error("transient") end
    _G.UnitGetDetailedHealPrediction = function() end
    _G.UnitGetIncomingHeals = function() return 777 end
    ns.Api.GameAdapters.ResetHealPredictionCapability()
    local pred = ns.Api.GameAdapters.CollectRawHealPrediction("party1")
    assertTrue(pred and pred.source == "legacy" and pred.inHeal == 777, "Transient calculator failure falls back cleanly to legacy API")
    _G.CreateUnitHealPredictionCalculator = origCalc
    _G.UnitGetDetailedHealPrediction = origDet
    _G.UnitGetIncomingHeals = origLegH
    ns.Api.GameAdapters.ResetHealPredictionCapability()
end

print(("PASS: 67_v6171_code_review_hardening (%d assertions)"):format(passed))
