-- Test 65: ForeverSuite v6.16.1 Regression Suite
--   1. D3: Special Item Tooltip Meta 4 Categories (Flask / D0.5 Ectoplasmic / Pure Blood Summon / Camp & Sleeping Bag)
--   2. F3-A: Tooltip ▲ +iLvl Upgrade Arrow (class armor compatibility, paired ring/trinket slots, Fail-Closed)
--   3. F3-B: Real-Time GPH Farming Meter (Auctionator priority -> Vendor fallback, <10s Fail-Closed, 30-session ring buffer)
--   4. F4-A: Independent Zone & Quest Sort Modes (Questie v12.18 BM; Zero-Taint QuestTrackerModel)
--   5. F4-B: Sleeping Bag / XP Buff 1-Line Badge (Snuggies BM; Lv<60 stacks+remaining, Lv60 silent, QuestTrackerView footer)
--   6. D2: Bridges/RareScanner.lua Coexistence Yield (All Rights Reserved compliant, /rs route OOC trigger & pin yield)
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "assertEq failed") .. " (expected=" .. tostring(expected) .. ", got=" .. tostring(actual) .. ")")
    end
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- 1. D3: Special Item Tooltip Meta 4 Categories
------------------------------------------------------------------------
do
    local TM = ns.Domain.TooltipModel
    local flask = TM.GetSpecialItemHint(13510)
    assert(type(flask) == "table" and flask.kind == "flask", "Flask of the Titans has flask special meta")
    local d05 = TM.GetSpecialItemHint(21986)
    assert(type(d05) == "table" and d05.kind == "d05", "Ectoplasmic Distiller has d05 special meta")
    local summon = TM.GetSpecialItemHint(19933)
    assert(type(summon) == "table" and summon.kind == "summon", "Summon catalyst has summon special meta")
    local camp = TM.GetSpecialItemHint(211527)
    assert(type(camp) == "table" and camp.kind == "camp", "Cozy Sleeping Bag has camp special meta")
    assertEq(TM.GetSpecialItemHint(999999), nil, "Unknown item returns nil special meta")

    local lines = TM.BuildItemLines(211527, 0, 1, nil, { showSpecialMeta = true })
    local sawCamp = false
    for _, ln in ipairs(lines) do
        if ln.left == "야영 · 침낭" then sawCamp = true end
    end
    assertEq(sawCamp, true, "BuildItemLines emits special meta hint for Cozy Sleeping Bag")
end

------------------------------------------------------------------------
-- 2. F3-A: Tooltip ▲ +iLvl Upgrade Arrow (Class Armor + Paired Slots + Fail-Closed)
------------------------------------------------------------------------
do
    local TM = ns.Domain.TooltipModel
    local eqSnap = {
        readable = true,
        physicalSlots = {
            [1]  = { readable = true, occupied = true, ilvl = 52 }, -- Head
            [11] = { readable = true, occupied = true, ilvl = 60 }, -- Ring 1
            [12] = { readable = true, occupied = true, ilvl = 48 }, -- Ring 2 (lower)
            [13] = { readable = true, occupied = true, ilvl = 55 }, -- Trinket 1
            [14] = { readable = true, occupied = false, ilvl = nil }, -- Trinket 2 (empty)
        },
    }

    -- Plate Helm (classID=4, subclassID=4) rejected for MAGE, accepted for WARRIOR
    local plateHelm = { equipLoc = "INVTYPE_HEAD", classID = 4, subclassID = 4 }
    assertEq(TM.EvaluateItemUpgrade(plateHelm, 64, eqSnap, "MAGE"), nil, "Mage must NOT see Plate helm as upgrade")
    local warUp = TM.EvaluateItemUpgrade(plateHelm, 64, eqSnap, "WARRIOR")
    assert(type(warUp) == "table" and warUp.isUpgrade == true and warUp.delta == 12, "Warrior sees +12 iLvl upgrade on Plate helm")

    -- Equal/lower ilvl returns nil
    assertEq(TM.EvaluateItemUpgrade(plateHelm, 52, eqSnap, "WARRIOR"), nil, "Equal ilvl returns nil")
    assertEq(TM.EvaluateItemUpgrade(plateHelm, 45, eqSnap, "WARRIOR"), nil, "Lower ilvl returns nil")

    -- Paired ring compares against min(60, 48) = 48
    local ringMeta = { equipLoc = "INVTYPE_FINGER", classID = 4, subclassID = 0 }
    local ringUp = TM.EvaluateItemUpgrade(ringMeta, 58, eqSnap, "MAGE")
    assert(type(ringUp) == "table" and ringUp.delta == 10, "Paired ring compares against lower equipped ring (48 -> 58 = +10)")

    -- Empty 2nd trinket slot flags empty-slot upgrade
    local trinkMeta = { equipLoc = "INVTYPE_TRINKET", classID = 4, subclassID = 0 }
    local trinkUp = TM.EvaluateItemUpgrade(trinkMeta, 50, eqSnap, "MAGE")
    assert(type(trinkUp) == "table" and trinkUp.equippedIlvl == 0, "Empty 2nd trinket slot flagged as equippable upgrade")

    -- Fail-Closed when unreadable
    assertEq(TM.EvaluateItemUpgrade(plateHelm, 70, { readable = false }, "WARRIOR"), nil, "Unreadable gear snapshot fails closed")
end

------------------------------------------------------------------------
-- 3. F3-B: Real-Time GPH Farming Meter + Auctionator/Vendor Fallback + 30-Session Ring Buffer
------------------------------------------------------------------------
do
    local LM = ns.Domain.LedgerModel
    local LP = ns.Features.LedgerPage

    -- Valuation priority: Auctionator > Vendor > nil
    local vAuc = LM.EvaluateItemValuation(13468, 2, 500000, 1000)
    assertEq(vAuc.source, "auctionator", "Auctionator price takes priority over vendor price")
    assertEq(vAuc.copper, 1000000, "Auctionator valuation multiplies quantity")

    local vVen = LM.EvaluateItemValuation(13468, 3, nil, 2500)
    assertEq(vVen.source, "vendor", "Vendor fallback used when Auctionator unavailable")
    assertEq(vVen.copper, 7500, "Vendor fallback multiplies quantity")

    assertEq(LM.EvaluateItemValuation(13468, 1, nil, 0), nil, "Fail-Closed nil when neither auction nor vendor price exists")

    -- <10s elapsed fails closed (zero fake spikes)
    assertEq(LM.ComputeGphBreakdown({ startedAt = 100, rawCoinCopper = 50000 }, 105), nil, "<10s elapsed must return nil")

    -- 1800s (30 min) -> exact 2x hourly scaling
    local bd = LM.ComputeGphBreakdown({
        startedAt = 1000,
        rawCoinCopper = 100000,
        lootMarketCopper = 200000,
        gatherMarketCopper = 300000,
        usedAuctionPrice = true,
        usedVendorFallback = false,
    }, 2800)
    assert(type(bd) == "table", "Valid 30m session computes GPH breakdown")
    assertEq(bd.rawCoinGph, 200000, "rawCoinGph = 20g/h")
    assertEq(bd.lootMarketGph, 400000, "lootMarketGph = 40g/h")
    assertEq(bd.gatherMarketGph, 600000, "gatherMarketGph = 60g/h")
    assertEq(bd.totalGph, 1200000, "totalGph = 120g/h")
    assertEq(bd.priceTag, "경매장 시세", "Price tag reflects Auctionator market source")

    -- 30-session ring buffer enforcement
    local hist = {}
    for i = 1, 35 do
        hist = LM.AppendGphHistory(hist, { id = i, totalGph = i * 1000 }, 30)
    end
    assertEq(#hist, 30, "GPH history strictly caps at 30 sessions")
    assertEq(hist[1].id, 6, "Oldest sessions evicted FIFO from ring buffer")
    assertEq(hist[30].id, 35, "Newest session retained at tail")

    -- Live LedgerPage OnLootChatMessage (Trade Goods -> gather, Vendor fallback when no Auctionator)
    local origAuc = ns.Bridges.Auctionator.GetAuctionPrice
    local origSell = ns.Api.GameAdapters.GetItemSellPrice
    local origMeta = ns.Api.GameAdapters.GetItemEquipMetaSafe
    ns.Bridges.Auctionator.GetAuctionPrice = function() return nil end
    ns.Api.GameAdapters.GetItemSellPrice = function() return 4000 end
    ns.Api.GameAdapters.GetItemEquipMetaSafe = function() return { classID = 7, subclassID = 9 } end

    LP.gphStartedAt = 100
    LP.gphLootCopper = 0
    LP.gphGatherCopper = 0
    LP.gphUsedAuctionPrice = false
    LP.gphUsedVendorFallback = false
    local rec = LP:OnLootChatMessage("아이템을 획득했습니다: |cff1eff00|Hitem:13468::::::::60:::::::|h[검은 연꽃]|h|r x2")
    assert(type(rec) == "table" and rec.source == "vendor" and rec.copper == 8000, "OnLootChatMessage attributes vendor fallback x2")
    assertEq(LP.gphGatherCopper, 8000, "Trade Goods (classID=7) attributed to gatherMarketCopper")
    local liveBd = LP:GetLiveGphBreakdown(1900)
    assert(liveBd and liveBd.priceTag == "상점가 기준", "Vendor fallback surfaces explicit [상점가 기준] tag")

    ns.Bridges.Auctionator.GetAuctionPrice = origAuc
    ns.Api.GameAdapters.GetItemSellPrice = origSell
    ns.Api.GameAdapters.GetItemEquipMetaSafe = origMeta
end

------------------------------------------------------------------------
-- 4. F4-A: Independent Zone & Quest Sort Modes (Questie v12.18 BM)
------------------------------------------------------------------------
do
    local QTM = ns.Domain.QuestTrackerModel
    local quests = {
        { questID = 101, title = "나 퀘스트", level = 25, zone = "가시덤불 골짜기", isComplete = false },
        { questID = 102, title = "가 퀘스트", level = 15, zone = "가시덤불 골짜기", isComplete = true },
        { questID = 201, title = "완료 보고 퀘스트", level = 20, zone = "타나리스", isComplete = true },
        { questID = 301, title = "현재 지역 퀘스트", level = 22, zone = "불모의 땅", isComplete = false },
    }

    -- turnin_first floats zones with completed turn-ins above non-complete current zone
    local snapTi = QTM.BuildSnapshot(quests, {
        groupMode = "zone",
        zoneSortMode = "turnin_first",
        questSortMode = "level_asc",
        currentZone = "불모의 땅",
    })
    assertEq(snapTi.rows[1].kind, "header", "First row is zone header")
    assert(string.find(snapTi.rows[1].text, "가시덤불 골짜기", 1, true) ~= nil
        or string.find(snapTi.rows[1].text, "타나리스", 1, true) ~= nil,
        "turnin_first floats zones with completed turn-ins to the top")

    -- alpha zone sort + level_asc quest sort inside group
    local snapAlpha = QTM.BuildSnapshot(quests, {
        groupMode = "zone",
        zoneSortMode = "alpha",
        questSortMode = "level_asc",
        currentZone = "타나리스",
    })
    assert(string.find(snapAlpha.rows[1].text, "가시덤불 골짜기", 1, true) ~= nil, "alpha zone sort orders 가시덤불 first")
    assertEq(snapAlpha.rows[2].questID, 102, "level_asc orders Lv15 quest before Lv25 quest inside group")
    assertEq(snapAlpha.rows[3].questID, 101, "level_asc orders Lv25 quest second")

    -- P0 SWO regression: super-tracked quest in zone Z alongside non-super quest in zone Z + quest in zone A
    local swoQuests = {
        { questID = 501, title = "Z-Super", level = 30, zone = "타나리스", isComplete = false },
        { questID = 502, title = "Z-Other", level = 20, zone = "타나리스", isComplete = true },
        { questID = 503, title = "A-Quest", level = 15, zone = "가시덤불", isComplete = false },
    }
    local snapSwo = QTM.BuildSnapshot(swoQuests, {
        groupMode = "zone",
        zoneSortMode = "current_first",
        questSortMode = "level_asc",
        superTrackedQuestID = 501,
        currentZone = "불모의 땅",
    })
    assert(string.find(snapSwo.rows[1].text, "타나리스", 1, true) ~= nil, "SWO: super-tracked zone floats cleanly to top")
    assertEq(snapSwo.rows[2].questID, 501, "SWO: super-tracked quest sits first inside its zone")
    assertEq(snapSwo.rows[3].questID, 502, "SWO: sibling quest stays contiguous in same zone")
end

------------------------------------------------------------------------
-- 5. F4-B: Sleeping Bag / XP Buff 1-Line Badge (Snuggies BM)
------------------------------------------------------------------------
do
    local CAM = ns.Domain.CombatAlertModel
    local auras = {
        { spellId = 433106, name = "충분한 휴식", applications = 3, expirationTime = 5000 },
    }
    local badge = CAM.EvaluateXpBuffBadge(auras, 1400, 42)
    assert(type(badge) == "table" and badge.isSleepingBag == true, "Detects Sleeping Bag XP aura")
    assertEq(badge.stacks, 3, "Reads 3 stacks cleanly")
    assert(string.find(badge.text, "침낭 XP 3중첩", 1, true) ~= nil, "Formats Korean stack badge cleanly")
    assert(string.find(badge.text, "1시간 0분", 1, true) ~= nil, "Formats remaining duration cleanly")

    -- Silent at level 60
    assertEq(CAM.EvaluateXpBuffBadge(auras, 1400, 60), nil, "XP buff badge stays silent at Lv60")
end

------------------------------------------------------------------------
-- 6. D2: Bridges/RareScanner.lua Coexistence Yield & /rs route Trigger
------------------------------------------------------------------------
do
    local RS = ns.Bridges.RareScanner
    local Host = ns.Bridges.BridgeHost
    assert(type(RS) == "table", "Bridges.RareScanner must be loaded")

    -- When absent: not installed, does not yield pins, TriggerRoute returns NOT_INSTALLED
    _G.__FS_MOCK.loadedAddOns["RareScanner"] = false
    Host:ResolveAll({}, { playerClass = "WARRIOR", inCombat = false })
    assertEq(RS:IsInstalled(), false, "RareScanner absent -> IsInstalled() == false")
    assertEq(RS:ShouldYieldRarePins(), false, "RareScanner absent -> ShouldYieldRarePins() == false")
    local okMiss, rsnMiss = RS:TriggerRoute()
    assertEq(okMiss, false, "TriggerRoute fails closed when RareScanner absent")
    assertEq(rsnMiss, "NOT_INSTALLED", "TriggerRoute returns NOT_INSTALLED")

    -- When present: yields rare_alerts & world_map_rare_pins, invokes /rs route OOC, blocks in combat
    _G.__FS_MOCK.loadedAddOns["RareScanner"] = true
    Host:ResolveAll({}, { playerClass = "WARRIOR", inCombat = false })
    assertEq(Host:GetState("rare_scanner"), "YIELDED", "RareScanner policy stays YIELDED")
    assertEq(Host:IsFeatureYielded("world_map_rare_pins"), true, "RareScanner yields world_map_rare_pins")
    assertEq(RS:ShouldYieldRarePins(), true, "ShouldYieldRarePins() == true when installed")

    local routedArg = nil
    local origSlash = _G.SlashCmdList["RARESCANNER"]
    _G.SlashCmdList["RARESCANNER"] = function(arg) routedArg = arg end

    local okRoute, stRoute = RS:TriggerRoute()
    assertEq(okRoute, true, "TriggerRoute invokes RareScanner slash handler OOC")
    assertEq(stRoute, "OK", "TriggerRoute returns OK")
    assertEq(routedArg, "route", "TriggerRoute passes 'route' argument")

    _G.__FS_MOCK.inCombat = true
    local okCombat, stCombat = RS:TriggerRoute()
    assertEq(okCombat, false, "TriggerRoute fails closed in combat")
    assertEq(stCombat, "IN_COMBAT", "TriggerRoute returns IN_COMBAT")
    _G.__FS_MOCK.inCombat = false

    _G.SlashCmdList["RARESCANNER"] = origSlash
    _G.__FS_MOCK.loadedAddOns["RareScanner"] = false
    Host:ResolveAll({}, { playerClass = "WARRIOR", inCombat = false })
end

print("PASS: 65_v6161_tooltip_gph_questsort_rarescanner (D3 Meta, F3 iLvl+GPH, F4 Sort+SleepingBag, D2 RareScanner verified)")
