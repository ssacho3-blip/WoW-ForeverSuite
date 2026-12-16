-- Test 80: ForeverSuite v7.1.0 Wave 2 — A1 Party ETA ("어디?"), A2 SmartMailRouter, A3 DungeonRouteModel, A4 1.60.1 Mid-Dec Hotfix/Natural Flask/Dungeon AutoAccept, B1 LoreBooks, B2 Merchant Affordability & BagWatch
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

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- A1: PartyStatusModel.EvaluateMemberDistanceEta ("어디?")
------------------------------------------------------------------------
do
    local PSM = ns.Domain.PartyStatusModel
    assertTrue(type(PSM.EvaluateMemberDistanceEta) == "function", "A1: EvaluateMemberDistanceEta must exist")

    -- Same zone, 0.10 x-delta on a 4000yd wide map = 400yd -> at 11.2yd/s ~ 36s
    local sameZone = PSM.EvaluateMemberDistanceEta(
        { mapID = 1452, x = 0.50, y = 0.50, zone = "여명의 설원", online = true, inInstance = false },
        { mapID = 1452, x = 0.60, y = 0.50, dungeonName = "지하 심굴" },
        4000, 3000, 11.2
    )
    assertEq(sameZone.status, "APPROACHING", "A1: 400yd away is APPROACHING")
    assertEq(sameZone.yards, 400, "A1: yards=400")
    assertTrue(sameZone.etaSec >= 35 and sameZone.etaSec <= 37, "A1: etaSec ~ 36s")

    -- Inside instance
    local inside = PSM.EvaluateMemberDistanceEta(
        { mapID = 0, zone = "지하 심굴", online = true, inInstance = true },
        { mapID = 1452, x = 0.60, y = 0.50, dungeonName = "지하 심굴" },
        4000, 3000, 11.2
    )
    assertEq(inside.status, "IN_INSTANCE", "A1: inside instance status")

    -- Different zone (Zero Fabricated ETA!)
    local otherZone = PSM.EvaluateMemberDistanceEta(
        { mapID = 1454, x = 0.5, y = 0.5, zone = "오그리마", online = true, inInstance = false },
        { mapID = 1452, x = 0.60, y = 0.50, dungeonName = "지하 심굴" },
        4000, 3000, 11.2
    )
    assertEq(otherZone.status, "OTHER_ZONE", "A1: different mapID is OTHER_ZONE")
    assertEq(otherZone.etaSec, nil, "A1: different mapID must never fabricate ETA")
end

------------------------------------------------------------------------
-- A2: Smart Alt Mail Auto-Router (MailboxModel.PlanAltMailBatches)
------------------------------------------------------------------------
do
    local MM = ns.Domain.MailboxModel
    assertTrue(type(MM.PlanAltMailBatches) == "function", "A2: PlanAltMailBatches must exist")

    local bagItems = {
        { bag = 0, slot = 1, itemID = 13464, name = "황금 산삼", category = "herb", count = 20, isBound = false, isLocked = false },
        { bag = 0, slot = 2, itemID = 13463, name = "꿈풀", category = "herb", count = 10, isBound = false, isLocked = false },
        { bag = 0, slot = 3, itemID = 12359, name = "토륨 주괴", category = "ore", count = 20, isBound = false, isLocked = false },
        -- Must be Fail-Closed skipped (soulbound, protected, locked, self-recipient)
        { bag = 0, slot = 4, itemID = 13465, name = "산은초(귀속)", category = "herb", count = 5, isBound = true, isLocked = false },
        { bag = 0, slot = 5, itemID = 13466, name = "보호약초", category = "herb", count = 5, isBound = false, isLocked = false },
        { bag = 0, slot = 6, itemID = 13467, name = "잠긴약초", category = "herb", count = 5, isBound = false, isLocked = true },
    }
    local rules = {
        herb = "연금부캐",
        ore = "대장부캐",
        cloth = "본캐본인", -- self recipient must be skipped
    }
    local plan = MM.PlanAltMailBatches(bagItems, rules, {
        playerName = "본캐본인",
        protectedSet = { [13466] = true },
    })
    assertEq(#plan.batches, 2, "A2: 2 recipient batches (연금부캐, 대장부캐)")
    assertEq(plan.skippedBound, 1, "A2: 1 bound item skipped")
    assertEq(plan.skippedProtected, 1, "A2: 1 protected item skipped")
    assertEq(plan.skippedLocked, 1, "A2: 1 locked item skipped")
    local herbBatch = nil
    for i = 1, #plan.batches do
        if plan.batches[i].recipient == "연금부캐" then herbBatch = plan.batches[i] end
    end
    assertTrue(herbBatch ~= nil and #herbBatch.items == 2, "A2: herb batch has 2 safe items")

    -- P0-2: Unknown isBound (nil), missing playerName, and -Realm self-address MUST Fail-Closed!
    local noPlayerPlan = MM.PlanAltMailBatches(bagItems, rules, { playerName = nil })
    assertEq(#noPlayerPlan.batches, 0, "A2(P0-2): missing playerName must Fail-Closed")
    assertEq(noPlayerPlan.error, "PLAYER_NAME_UNKNOWN", "A2(P0-2): error tag set")

    local realmSelfPlan = MM.PlanAltMailBatches({
        { bag = 0, slot = 1, itemID = 13464, name = "황금 산삼", category = "herb", count = 5, isBound = false, isLocked = false },
        { bag = 0, slot = 2, itemID = 13463, name = "미상귀속", category = "ore", count = 5, isBound = nil, isLocked = false },
    }, { herb = "본캐본인-포에버", ore = "대장부캐" }, { playerName = "본캐본인" })
    assertEq(#realmSelfPlan.batches, 0, "A2(P0-2): -Realm self & nil isBound both skipped")
    assertEq(realmSelfPlan.skippedSelf, 1, "A2(P0-2): stripped -Realm self skipped")
    assertEq(realmSelfPlan.skippedBound, 1, "A2(P0-2): nil isBound Fail-Closed skipped")

    -- P0-1: SendAltMailBatchSafe must refuse when SendMailFrame (Tab 2) is hidden!
    local okSend, sendReason = ns.Api.GameAdapters.SendAltMailBatchSafe(herbBatch)
    assertEq(okSend, false, "A2(P0-1): must refuse send when SendMailFrame hidden")
    assertEq(sendReason, "SEND_TAB_REQUIRED", "A2(P0-1): reason SEND_TAB_REQUIRED")

    -- P1-1 (Cross-Family Review): Must refuse if SendMail attachment slots already contain a foreign item!
    local origSMF, origGMI, origSM = _G.SendMailFrame, _G.GetSendMailItem, _G.SendMail
    _G.SendMailFrame = { IsShown = function() return true end }
    _G.SendMail = function() end
    _G.GetSendMailItem = function(s) return (s == 1) and "외부아이템" or nil end
    local okForeign, foreignReason = ns.Api.GameAdapters.SendAltMailBatchSafe(herbBatch)
    assertEq(okForeign, false, "A2(P1-1): must refuse when foreign item already in SendMail slot")
    assertEq(foreignReason, "SEND_SLOTS_NOT_EMPTY", "A2(P1-1): reason SEND_SLOTS_NOT_EMPTY")
    _G.SendMailFrame, _G.GetSendMailItem, _G.SendMail = origSMF, origGMI, origSM
end

------------------------------------------------------------------------
-- A3: DungeonRouteModel (Numbered Boss Order & Auto-Check)
------------------------------------------------------------------------
do
    local DRM = ns.Domain.DungeonRouteModel
    assertTrue(type(DRM) == "table", "A3: DungeonRouteModel must exist")

    local bosses = {
        { name = "한기포효", npcID = 90001 },
        { name = "장로 얽힌발톱", npcID = 90002 },
        { name = "아메스랙스", npcID = 90003 },
    }
    local state = DRM.BuildRouteState("barrow_deeps", bosses, { ["한기포효"] = true })
    assertEq(state.totalCount, 3, "A3: 3 bosses in route")
    assertEq(state.killedCount, 1, "A3: 1 boss killed")
    assertEq(state.steps[1].step, 1, "A3: step 1 numbered")
    assertEq(state.steps[1].killed, true, "A3: step 1 killed")
    assertEq(state.steps[2].isNext, true, "A3: step 2 highlighted as next boss")
    assertEq(state.nextBossName, "장로 얽힌발톱", "A3: nextBossName is step 2")
end

------------------------------------------------------------------------
-- A4: 1.60.1 Mid-Dec Hotfix + Natural Flask + Dungeon Quest Auto-Accept
------------------------------------------------------------------------
do
    local CM = ns.Domain.ConsumablesModel
    local naturalCount = 0
    local hasCollidingRecipe = false
    for i = 1, #CM.CATALOG do
        local c = CM.CATALOG[i]
        if c and c.itemID == 274001 then hasCollidingRecipe = true end
        if c and c.category == "flask" and c.itemID >= 274273 and c.itemID <= 274276 then
            naturalCount = naturalCount + 1
        end
    end
    assertEq(hasCollidingRecipe, false, "A4(P0-5): colliding recipe ID 274001 must NOT be in ConsumablesModel")
    assertEq(naturalCount, 4, "A4(P0-5): all 4 verified Forever Natural Flasks (274273..274276) present")

    local dDef = ns.Api.ProfileStore:Get("quest", "autoAcceptDungeon")
    assertEq(dDef, true, "A4: quest.autoAcceptDungeon schema default must be true")

    -- Verify QuestAutomation separates open-world vs dungeon/raid auto-accept cleanly in BOTH directions (P1-5)
    assertTrue(type(ns.Features.QuestAutomation.ShouldAutoAcceptCurrentQuest) == "function", "A4: ShouldAutoAcceptCurrentQuest helper exists")
    ns.Api.ProfileStore:Set("quest", "autoAccept", false)
    ns.Api.ProfileStore:Set("quest", "autoAcceptDungeon", true)
    assertEq(ns.Features.QuestAutomation:ShouldAutoAcceptCurrentQuest(true), true, "A4: inside instance accepts when autoAcceptDungeon=true")
    assertEq(ns.Features.QuestAutomation:ShouldAutoAcceptCurrentQuest(false), false, "A4: open world refuses when autoAccept=false")
    ns.Api.ProfileStore:Set("quest", "autoAccept", true)
    ns.Api.ProfileStore:Set("quest", "autoAcceptDungeon", false)
    assertEq(ns.Features.QuestAutomation:ShouldAutoAcceptCurrentQuest(true), false, "A4(P1-5): disabling autoAcceptDungeon must block inside instance even if autoAccept=true")
    ns.Api.ProfileStore:Set("quest", "autoAcceptDungeon", true)
end

------------------------------------------------------------------------
-- B1: LoreBooksModel & LoreBooksModule (WoW Forever Collectible Books)
------------------------------------------------------------------------
do
    local LBM = ns.Domain.LoreBooksModel
    assertTrue(type(LBM) == "table" and #LBM.CATALOG >= 10, "B1: LoreBooksModel catalog must have >= 10 Forever books")

    local readSet = {}
    local p0 = LBM.GetBookProgress(readSet)
    assertEq(p0.readCount, 0, "B1: initially 0 books read")
    assertTrue(p0.totalCount >= 10, "B1: totalCount >= 10")

    local firstBook = LBM.CATALOG[1]
    local okM = LBM.MarkRead(readSet, firstBook.id)
    assertTrue(okM == true, "B1: MarkRead marks book")
    local p1 = LBM.GetBookProgress(readSet)
    assertEq(p1.readCount, 1, "B1: readCount incremented to 1")

    local foundByTitle = LBM.FindBookByTitle(firstBook.title)
    assertTrue(foundByTitle ~= nil and foundByTitle.id == firstBook.id, "B1: FindBookByTitle resolves catalog book")
    local knight = LBM.FindBookByTitle("기사와 숙녀")
    assertTrue(knight ~= nil and knight.mapID == 1423 and knight.itemID == 228138, "B1(P1-3): verified EPL coords & itemID for Knight and the Lady")
    assertTrue(type(ns.Features.LoreBooksModule) == "table", "B1: LoreBooksModule must exist")
end

------------------------------------------------------------------------
-- B2: Merchant Affordability Evaluator & BagWatchHud
------------------------------------------------------------------------
do
    local MM = ns.Domain.MerchantModel
    assertTrue(type(MM.EvaluateMerchantAffordability) == "function", "B2: EvaluateMerchantAffordability exists")
    assertTrue(type(MM.EvaluateBagWatch) == "function", "B2: EvaluateBagWatch exists")

    local mItems = {
        { index = 1, name = "비싼 탈것", price = 1000000, currencies = {} },
        { index = 2, name = "싼 물약", price = 500, currencies = {} },
        { index = 3, name = "토큰 교환품", price = 0, currencies = { { id = 999, need = 10 } } },
    }
    local ev = MM.EvaluateMerchantAffordability(mItems, 50000, { [999] = 4 })
    assertEq(ev[1].canAfford, false, "B2: expensive gold item unaffordable")
    assertEq(ev[1].reason, "GOLD", "B2: shortfall reason GOLD")
    assertEq(ev[2].canAfford, true, "B2: cheap item affordable")
    assertEq(ev[3].canAfford, false, "B2: insufficient token item unaffordable")
    assertEq(ev[3].reason, "CURRENCY", "B2: shortfall reason CURRENCY")

    local watchRes = MM.EvaluateBagWatch({
        { itemID = 13446, name = "일급 치유 물약", threshold = 5 },
        { itemID = 14530, name = "두꺼운 룬무늬 붕대", threshold = 10 },
    }, { [13446] = 3, [14530] = 20 })
    assertEq(watchRes[1].low, true, "B2: 3 <= 5 triggers low stock")
    assertEq(watchRes[2].low, false, "B2: 20 > 10 is ok")
    assertTrue(type(ns.Features.BagWatchHud) == "table", "B2: BagWatchHud must exist")
end

print(("PASS: 80_v71_wave2_where_smartmail_routes_hotfix_books_bagwatch (%d assertions)"):format(passed))
