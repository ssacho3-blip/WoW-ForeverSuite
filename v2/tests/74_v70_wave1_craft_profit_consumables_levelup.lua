-- Test 74: ForeverSuite v7.0.0 Wave 1 (A1 Crafting Profit + BiS Auctionator Query, A2 Consumables Bar Duplicate-Eat Guard & OOC Queue, A5 Level-Up Newly Unlocked Spells)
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
-- A1: CraftingProfitModel (5% AH Cut, Fail-Closed missing prices, BiS Shopping Query)
------------------------------------------------------------------------
do
    local CPM = ns.Domain.CraftingProfitModel
    assertTrue(type(CPM) == "table" and type(CPM.CURATED_RECIPES) == "table" and #CPM.CURATED_RECIPES >= 15, "A1: curated recipes catalog must exist")

    local testRecipe = {
        outputItemID = 13452,
        outputQty = 1,
        title = "살쾡이의 비약",
        prof = "연금술",
        reagents = {
            { itemID = 13464, name = "황금 산삼", qty = 2 }, -- 2 x 10000 = 20000
            { itemID = 13463, name = "꿈풀", qty = 2 },      -- 2 x 15000 = 30000
        },
    }
    local prices = {
        [13452] = 100000, -- 10g sell -> 95000 net after 5% AH cut
        [13464] = 10000,
        [13463] = 15000,
    }
    local ev = CPM.EvaluateRecipeProfit(testRecipe, function(id) return prices[id] end)
    assertEq(ev.status, "OK", "A1: complete prices should yield OK")
    assertEq(ev.materialCost, 50000, "A1: materialCost = 50000c")
    assertEq(ev.outputPrice, 100000, "A1: outputPrice = 100000c")
    assertEq(ev.netRevenue, 95000, "A1: netRevenue after 5% AH cut = 95000c")
    assertEq(ev.netProfit, 45000, "A1: netProfit = 45000c")
    assertEq(ev.marginPct, 90, "A1: marginPct = 90%")

    -- Fail-Closed: missing reagent price MUST NOT fabricate 0c cost!
    local evMissing = CPM.EvaluateRecipeProfit(testRecipe, function(id)
        if id == 13463 then return nil end
        return prices[id]
    end)
    assertEq(evMissing.status, "MISSING_MAT_PRICE", "A1: missing reagent price must Fail-Closed")
    assertEq(evMissing.netProfit, nil, "A1: netProfit must be nil when reagent price missing")

    -- Fail-Closed: missing result price
    local evNoOut = CPM.EvaluateRecipeProfit(testRecipe, function(id)
        if id == 13452 then return nil end
        return prices[id]
    end)
    assertEq(evNoOut.status, "MISSING_OUTPUT_PRICE", "A1: missing result price must Fail-Closed")
    assertEq(evNoOut.netProfit, nil, "A1: netProfit must be nil when output price missing")

    -- Fail-Closed: malformed reagent row, fractional <1c price, and inf qty
    local evBadReagent = CPM.EvaluateRecipeProfit({
        outputItemID = 13452,
        outputQty = 1,
        title = "잘못된 레시피",
        reagents = { { itemID = 13464, qty = 2 }, { itemID = 0, qty = 1 } },
    }, function(id) return prices[id] end)
    assertEq(evBadReagent.status, "INVALID_RECIPE", "A1: malformed reagent row must fail-closed as INVALID_RECIPE")

    local evInfQty = CPM.EvaluateRecipeProfit({
        outputItemID = 13452,
        outputQty = 1,
        title = "무한 수량 레시피",
        reagents = { { itemID = 13464, qty = math.huge } },
    }, function(id) return prices[id] end)
    assertEq(evInfQty.status, "INVALID_RECIPE", "A1: inf reagent qty must fail-closed as INVALID_RECIPE")

    local evFracPrice = CPM.EvaluateRecipeProfit(testRecipe, function(id)
        if id == 13452 then return 0.4 end
        return prices[id]
    end)
    assertEq(evFracPrice.status, "MISSING_OUTPUT_PRICE", "A1: fractional <1c price must not floor to 0c")

    -- Ranking sorts OK by netProfit DESC, unpriced last
    local ranked = CPM.RankProfitableRecipes({
        { title = "손해 물약", outputItemID = 1, outputQty = 1, reagents = { { itemID = 2, qty = 1 } } },
        { title = "고수익 비약", outputItemID = 3, outputQty = 1, reagents = { { itemID = 2, qty = 1 } } },
        { title = "시세없음", outputItemID = 4, outputQty = 1, reagents = { { itemID = 999, qty = 1 } } },
    }, function(id)
        local p = { [1] = 5000, [2] = 10000, [3] = 40000, [4] = 50000 }
        return p[id]
    end)
    assertEq(ranked[1].recipe.title, "고수익 비약", "A1: highest profit ranked first")
    assertEq(ranked[2].recipe.title, "손해 물약", "A1: second priced ranked second")
    assertEq(ranked[3].recipe.title, "시세없음", "A1: missing price ranked last")

    -- BiS shopping query blocks BoP/NO items, allows BoE/YES items
    local qNo, reasonNo = CPM.BuildBiSShoppingQuery({ title = "귀속 투구" }, { ahStatus = "NO" })
    assertEq(qNo, nil, "A1: BoP item must be rejected from Auctionator shopping query")
    assertEq(reasonNo, "NOT_AH_BUYABLE", "A1: reason must be NOT_AH_BUYABLE")
    local qYes = CPM.BuildBiSShoppingQuery({ title = "사자의 심장 투구" }, { ahStatus = "YES" })
    assertTrue(type(qYes) == "table" and qYes.listName == "ForeverSuite BiS" and qYes.searchTerms[1] == "사자의 심장 투구", "A1: valid Auctionator shopping list payload")
end

------------------------------------------------------------------------
-- A2: ConsumablesModel (Duplicate-Eat Guard) + Secure ConsumablesBarFactory OOC Guard
------------------------------------------------------------------------
do
    local CM = ns.Domain.ConsumablesModel
    assertTrue(type(CM) == "table", "A2: ConsumablesModel must exist")

    local recs = CM.GetRecommendedConsumables("WARRIOR", 60, "melee", { [13452] = 4, [13928] = 5 })
    assertTrue(#recs > 0 and #recs <= 6, "A2: returns up to 6 recommendations")

    local slots = CM.EvaluateBarSlots({
        { itemID = 13452, name = "살쾡이의 비약", buffTokens = { "살쾡이" } },
        { itemID = 13928, name = "구운 오징어", buffTokens = { "포만감", "오징어" } },
        { itemID = 9206,  name = "거인의 비약", buffTokens = { "거인" } },
        { itemID = 13445, name = "최상급 방어의 비약", buffTokens = { "방어" } },
    }, {
        [13452] = 3,
        [13928] = 5,
        [9206]  = 2,
        [13445] = 0,
    }, {
        { name = "살쾡이의 비약", remainingSec = 1800 }, -- > 300s -> ACTIVE_LOCKED!
        { name = "포만감", remainingSec = 120 },         -- <= 300s -> EXPIRING!
    }, 300)

    assertEq(slots[1].state, "ACTIVE_LOCKED", "A2: active buff > 5m must be ACTIVE_LOCKED (duplicate-eat guard)")
    assertEq(slots[1].clickAllowed, false, "A2: ACTIVE_LOCKED slot must NOT be clickable")
    assertEq(slots[2].state, "EXPIRING", "A2: active buff <= 5m must be EXPIRING")
    assertEq(slots[2].clickAllowed, true, "A2: EXPIRING slot with bag stock must be clickable")
    assertEq(slots[3].state, "READY", "A2: unbuffed consumable with stock must be READY")
    assertEq(slots[3].clickAllowed, true, "A2: READY slot must be clickable")
    assertEq(slots[4].state, "MISSING", "A2: 0 stock consumable must be MISSING")
    assertEq(slots[4].clickAllowed, false, "A2: MISSING slot must NOT be clickable")

    -- Secure factory: UIParent direct parenting & combat lockdown guard
    local factory = ns.Secure.ConsumablesBarFactory
    assertTrue(type(factory) == "table", "A2: ConsumablesBarFactory must exist")
    _G.__FS_MOCK.inCombat = true
    local okCombat, stCombat = factory:ApplySlots(slots, true)
    assertEq(okCombat, false, "A2: Secure factory MUST refuse attribute writes in combat")
    assertEq(stCombat, "IN_COMBAT", "A2: combat status must be IN_COMBAT")

    _G.__FS_MOCK.inCombat = false
    local okOoc = factory:ApplySlots(slots, true)
    assertEq(okOoc, true, "A2: OOC ApplySlots must succeed")
    assertEq(factory.buttons[1]:GetParent(), _G.UIParent, "A2: SecureActionButton MUST parent directly to UIParent")
    assertEq(factory.buttons[1]:GetAttribute("type"), nil, "A2: ACTIVE_LOCKED button must have nil type attribute (duplicate-eat locked!)")
    assertEq(factory.buttons[3]:GetAttribute("type"), "item", "A2: READY button must have type=item")
    assertEq(factory.buttons[3]:GetAttribute("item"), "item:9206", "A2: READY button must target item:9206")

    -- Toggle HUD via controller + verify combat-transition CombatQueue:RunOrDefer -> PLAYER_REGEN_ENABLED flush
    ns.Api.ProfileStore:Set("combat", "showConsumablesBar", true)
    _G.__FS_MOCK.inCombat = true
    ns.Features.ConsumablesBarHud:Refresh()
    assertTrue(ns.Secure.CombatQueue:PendingCount() >= 1, "A2: Refresh in combat defers Secure apply to CombatQueue")
    _G.__FS_MOCK.inCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(ns.Secure.CombatQueue:PendingCount(), 0, "A2: PLAYER_REGEN_ENABLED flushes deferred consumables bar update")

    local hidden = ns.Features.ConsumablesBarHud:Toggle()
    assertEq(hidden, false, "A2: ConsumablesBarHud:Toggle hides bar")
    local shown = ns.Features.ConsumablesBarHud:Toggle()
    assertEq(shown, true, "A2: ConsumablesBarHud:Toggle re-enables bar")
    ns.Features.ConsumablesBarHud:Toggle()
end

------------------------------------------------------------------------
-- A5: SpellRankModel.GetNewlyUnlockedAtLevel & FormatLevelUpMessage + PLAYER_LEVEL_UP
------------------------------------------------------------------------
do
    local SRM = ns.Domain.SpellRankModel
    local rows = {
        { class = "MAGE", level = 20, spellID = 12051, costCopper = 18000 },
        { class = "MAGE", level = 20, spellID = 1953,  costCopper = 22000 },
        { class = "MAGE", level = 20, spellID = 1459,  costCopper = 10000 }, -- already known
        { class = "MAGE", level = 22, spellID = 3140,  costCopper = 25000 }, -- different level
        { class = "WARRIOR", level = 20, spellID = 845, costCopper = 20000 }, -- different class
    }
    local info = SRM.GetNewlyUnlockedAtLevel(rows, "MAGE", 20, { [1459] = true })
    assertEq(info.count, 2, "A5: exactly 2 unknown MAGE lv20 spells unlocked")
    assertEq(info.totalCopper, 40000, "A5: total training cost = 40000c (4g)")
    local msg = SRM.FormatLevelUpMessage(info, function(sid)
        if sid == 12051 then return "환기" end
        if sid == 1953 then return "점멸" end
        return nil
    end)
    assertTrue(type(msg) == "string" and string.find(msg, "Lv.20", 1, true) ~= nil, "A5: message includes level")
    assertTrue(string.find(msg, "2개", 1, true) ~= nil, "A5: message includes spell count")
    assertTrue(string.find(msg, "환기", 1, true) ~= nil, "A5: message includes resolved spell name")

    -- Empty when all known
    local emptyInfo = SRM.GetNewlyUnlockedAtLevel(rows, "MAGE", 20, { [12051] = true, [1953] = true, [1459] = true })
    assertEq(emptyInfo.count, 0, "A5: count 0 when all spells already known")
    assertEq(SRM.FormatLevelUpMessage(emptyInfo), nil, "A5: FormatLevelUpMessage returns nil when count=0")
end

print(("PASS: 74_v70_wave1_craft_profit_consumables_levelup (%d assertions)"):format(passed))
