-- Test 70: MarketRankModel + Auctionator Age + ProfessionPage Market Rank Tab + CodexPage Fishing Price Sort + FishingCardHud Price Sort
-- Covers:
--   1. Domain/MarketRankModel: ResolveFishItemID (typo/variant normalization), BuildFishRankings, BuildMaterialRankings, ComputeMountGoalProgress
--   2. Bridges/Auctionator: GetAuctionAge + cache invalidation + IsReady
--   3. ProfessionPage: "market" sub-tab (fish & materials sorted by AH price desc + mount gold goal + /way navigation) & materials tab price sort
--   4. CodexPage: "fishing" tab price_desc sort + my-skill filter + priced-only filter
--   5. FishingCardHud: zone fish sorted by quest-first then AH price desc + fixed typo fish IDs + /fs market & /fs fish rank commands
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
__FS_LOAD_DATA_ADDON("ForeverSuite_Data")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Profession")

------------------------------------------------------------------------
-- 1. Domain/MarketRankModel pure logic
------------------------------------------------------------------------
do
    local MRM = ns.Domain and ns.Domain.MarketRankModel
    assertTrue(type(MRM) == "table", "Domain/MarketRankModel must be loaded")

    -- 1a. Fish itemID normalization (fixes prior typo mismatches!)
    assertEq(MRM.ResolveFishItemID({ title = "불지느러미 퉁돔 (화염 기름·어군)" }), 6359, "Firefin Snapper (퉁돔)")
    assertEq(MRM.ResolveFishItemID({ title = "불지느러미 통돔" }), 6359, "Firefin Snapper (통돔 variant)")
    assertEq(MRM.ResolveFishItemID({ title = "밤비늘 퉁돔 (야간)" }), 13759, "Nightfin Snapper (퉁돔)")
    assertEq(MRM.ResolveFishItemID({ title = "겨울오징어 (겨울철)" }), 13755, "Winter Squid (no space)")
    assertEq(MRM.ResolveFishItemID({ title = "겨울 오징어" }), 13755, "Winter Squid (with space)")
    assertEq(MRM.ResolveFishItemID({ title = "하얀비늘 연어 (여명의 설원)" }), 13889, "White-scaled Salmon (하얀비늘)")
    assertEq(MRM.ResolveFishItemID({ title = "돌비늘 뱀장어 (돌비늘 기름)" }), 13422, "Stonescale Eel")
    assertEq(MRM.ResolveFishItemID({ title = "원소의 물 (폭풍의 만)" }), 7070, "Elemental Water")
    assertEq(MRM.ResolveFishItemID({ title = "돌연변이 물고기 (통곡 오아시스)" }), 6522, "Deviate Fish")
    assertEq(MRM.ResolveFishItemID({ title = "강력한 연어" }), 13888, "Mightfish")
    assertEq(MRM.ResolveFishItemID({ title = "총명어 떼" }), 21071, "Sagefish")
    assertEq(MRM.ResolveFishItemID({ itemID = 99999, title = "직접 지정" }), 99999, "Explicit itemID takes precedence")

    -- 1b. BuildFishRankings: price_desc + zero fabricated 0c + maxSkill + pricedOnly + pool merge
    local sampleFish = {
        { title = "빛깔좋은 망둥어", minSkill = 1, zone = "엘윈 숲", mapID = 1429, x = 0.44, y = 0.67 },
        { title = "돌연변이 물고기 (통곡 오아시스)", minSkill = 1, zone = "불모의 땅", mapID = 1413, x = 0.55, y = 0.42 },
        { title = "돌비늘 뱀장어 (티탄 영약)", minSkill = 205, zone = "타나리스", mapID = 1446, x = 0.67, y = 0.24 },
        { title = "불지느러미 퉁돔", minSkill = 130, zone = "가시덤불 골짜기", mapID = 1434, x = 0.27, y = 0.74 },
        { title = "작은 갯가재", minSkill = 1, zone = "듀로타", mapID = 1411, x = 0.59, y = 0.74 },
    }
    local samplePools = {
        { name = "총명어 떼", minSkill = 75, itemID = 21071, zone = "힐스브래드 구릉지", mapID = 1424, x = 0.55, y = 0.56 },
        { name = "돌연변이 물고기 떼", minSkill = 1, itemID = 6522, zone = "불모의 땅", mapID = 1413, x = 0.45, y = 0.22 },
    }
    local prices = {
        [6291] = 800,    -- 8s
        [6522] = 15000,  -- 1g 50s
        [13422] = 28000, -- 2g 80s
        [6359] = 9500,   -- 95s
        [21071] = 12000, -- 1g 20s
        -- [6299] 작은 갯가재: nil (no AH data)
    }
    local ranked, stats = MRM.BuildFishRankings(sampleFish, samplePools, function(id) return prices[id] end, function() return 0 end, {
        sortMode = "price_desc",
    })
    assertEq(#ranked, 6, "Merged 5 fish + 1 unique pool fish (deduped 6522)")
    assertEq(stats.pricedCount, 5, "5 fish have real AH prices")
    assertEq(ranked[1].itemID, 13422, "Most expensive fish first: Stonescale Eel (2g80s)")
    assertEq(ranked[1].stack20Copper, 560000, "20-stack value computed accurately")
    assertEq(ranked[2].itemID, 6522, "Second: Deviate Fish (1g50s)")
    assertEq(ranked[3].itemID, 21071, "Third: Sagefish from pool DB (1g20s)")
    assertEq(ranked[4].itemID, 6359, "Fourth: Firefin Snapper (95s)")
    assertEq(ranked[5].itemID, 6291, "Fifth: Brilliant Smallfish (8s)")
    assertEq(ranked[6].itemID, 6299, "Unpriced fish goes last")
    assertEq(ranked[6].unitCopper, nil, "Unpriced fish never fabricates 0c")

    -- maxSkill filter (skill = 150 -> excludes Stonescale Eel 205)
    local bySkill = MRM.BuildFishRankings(sampleFish, samplePools, function(id) return prices[id] end, nil, {
        sortMode = "price_desc",
        maxSkill = 150,
        pricedOnly = true,
    })
    assertEq(#bySkill, 4, "maxSkill=150 & pricedOnly filters out 205-skill eel and unpriced fish")
    assertEq(bySkill[1].itemID, 6522, "Best catchable fish at skill 150 is Deviate Fish")

    -- 1c. BuildMaterialRankings: price_desc + kind group filters + ownedOnly
    local sampleMats = {
        { itemID = 13468, kind = "herb" },    -- Black Lotus
        { itemID = 13464, kind = "herb" },    -- Golden Sansam
        { itemID = 12359, kind = "bar" },     -- Thorium Bar (grouped under ore)
        { itemID = 10620, kind = "ore" },     -- Thorium Ore (grouped under ore)
        { itemID = 7078,  kind = "element" }, -- Essence of Fire
        { itemID = 14047, kind = "cloth" },   -- Runecloth
        { itemID = 8170,  kind = "leather" }, -- Rugged Leather
        { itemID = 15416, kind = "scale" },   -- Black Dragonscale (grouped under leather)
        { itemID = 2589,  kind = "cloth" },   -- Linen Cloth (unpriced)
    }
    local matPrices = {
        [13468] = 450000, -- 45g
        [7078]  = 65000,  -- 6g 50s
        [15416] = 35000,  -- 3g 50s
        [12359] = 18000,  -- 1g 80s
        [13464] = 14000,  -- 1g 40s
        [10620] = 11000,  -- 1g 10s
        [8170]  = 8500,   -- 85s
        [14047] = 4000,   -- 40s
    }
    local matOwned = { [7078] = 3, [14047] = 40, [8170] = 12 }
    local matNames = {
        [13468] = "검은 연꽃",
        [13464] = "황금 산삼",
        [12359] = "토륨 주괴",
        [10620] = "토륨 광석",
        [7078]  = "불의 정수",
        [14047] = "룬무늬 옷감",
        [8170]  = "튼튼한 가죽",
        [15416] = "검은 용비늘",
        [2589]  = "리넨 옷감",
    }
    local allMats, matStats = MRM.BuildMaterialRankings(sampleMats,
        function(id) return matPrices[id] end,
        nil,
        function(id) return matNames[id] end,
        function(id) return matOwned[id] or 0 end,
        { sortMode = "price_desc", kindFilter = "all" }
    )
    assertEq(#allMats, 9, "All 9 materials returned")
    assertEq(matStats.pricedCount, 8, "8 materials priced")
    assertEq(allMats[1].itemID, 13468, "Most expensive material first: Black Lotus (45g)")
    assertEq(allMats[2].itemID, 7078, "Second material: Essence of Fire (6g50s)")
    assertEq(allMats[9].itemID, 2589, "Unpriced Linen Cloth goes last")
    assertEq(allMats[9].unitCopper, nil, "Unpriced material never fabricates 0c")

    -- Grouped kind filters (ore includes bar+ore+stone; leather includes leather+scale)
    local oreMats = MRM.BuildMaterialRankings(sampleMats, function(id) return matPrices[id] end, nil, function(id) return matNames[id] end, nil, { kindFilter = "ore" })
    assertEq(#oreMats, 2, "ore group includes ore + bar")
    assertEq(oreMats[1].itemID, 12359, "Thorium Bar > Thorium Ore")

    local leatherMats = MRM.BuildMaterialRankings(sampleMats, function(id) return matPrices[id] end, nil, function(id) return matNames[id] end, nil, { kindFilter = "leather" })
    assertEq(#leatherMats, 2, "leather group includes leather + scale")
    assertEq(leatherMats[1].itemID, 15416, "Black Dragonscale > Rugged Leather")

    -- ownedOnly filter
    local ownedMats = MRM.BuildMaterialRankings(sampleMats, function(id) return matPrices[id] end, nil, function(id) return matNames[id] end, function(id) return matOwned[id] or 0 end, { ownedOnly = true })
    assertEq(#ownedMats, 3, "ownedOnly returns only items with owned > 0")
    assertEq(ownedMats[1].itemID, 7078, "Most expensive owned material first")
    assertEq(ownedMats[1].ownedTotalCopper, 195000, "Owned total market value computed")

    -- 1d. ComputeMountGoalProgress (40 mount 100g = 1,000,000c; 60 mount 1,000g = 10,000,000c)
    local p40 = MRM.ComputeMountGoalProgress(250000, MRM.MOUNT_GOALS.mount40.copper, 15000)
    assertEq(p40.remainingCopper, 750000, "75g remaining for 40 mount")
    assertEq(p40.percent, 25, "25% toward 40 mount")
    assertEq(p40.unitsNeeded, 50, "75g / 1.5g = 50 Deviate Fish needed")
    assertEq(p40.stacksNeeded, 3, "ceil(50/20) = 3 stacks")
    assertEq(p40.achieved, false, "Not yet achieved")

    local pDone = MRM.ComputeMountGoalProgress(1200000, MRM.MOUNT_GOALS.mount40.copper, 15000)
    assertEq(pDone.achieved, true, "120g >= 100g achieved")
    assertEq(pDone.remainingCopper, 0, "0c remaining when achieved")
    assertEq(pDone.unitsNeeded, 0, "0 units needed when achieved")

    local pNoPrice = MRM.ComputeMountGoalProgress(250000, MRM.MOUNT_GOALS.mount40.copper, nil)
    assertEq(pNoPrice.unitsNeeded, nil, "No fabricated unitsNeeded when price is nil")

    -- Zero Fabricated Status: nil currentCopper must NOT fabricate 0c or unitsNeeded
    local pNoMoney = MRM.ComputeMountGoalProgress(nil, MRM.MOUNT_GOALS.mount40.copper, 15000)
    assertEq(pNoMoney.currentCopper, nil, "nil gold stays nil (never fabricated 0c)")
    assertEq(pNoMoney.percent, nil, "nil gold percent stays nil")
    assertEq(pNoMoney.unitsNeeded, nil, "nil gold unitsNeeded stays nil")

    -- KO search normalization: "겨울 오징어" (with space) matches "겨울오징어" (no space)
    local normFish = MRM.BuildFishRankings({
        { title = "겨울오징어 (겨울철)", minSkill = 250, zone = "아즈샤라" },
        { title = "밤비늘 퉁돔", minSkill = 205, zone = "타나리스" },
    }, nil, nil, nil, { query = "겨울 오징어" })
    assertEq(#normFish, 1, "Normalized search matches 겨울오징어 when searching 겨울 오징어")
    local normSnapper = MRM.BuildFishRankings({
        { title = "밤비늘 퉁돔", minSkill = 205, zone = "타나리스" },
    }, nil, nil, nil, { query = "밤비늘 통돔" })
    assertEq(#normSnapper, 1, "Normalized search matches 밤비늘 퉁돔 when searching 밤비늘 통돔")
end

------------------------------------------------------------------------
-- 2. Bridges/Auctionator: GetAuctionAge + cache invalidation
------------------------------------------------------------------------
do
    local origAuc = _G.Auctionator
    local ageCalls = 0
    local mockAge = 1
    _G.Auctionator = {
        API = {
            v1 = {
                GetAuctionPriceByItemID = function(_, id)
                    local map = {
                        [13422] = 28000,
                        [13759] = 19000,
                        [6522]  = 15000,
                        [6359]  = 11000,
                        [13755] = 24000,
                        [6358]  = 8000,
                        [13468] = 450000,
                        [7078]  = 65000,
                        [765]   = 1200,
                        [2447]  = 900,
                    }
                    return map[id]
                end,
                GetAuctionAgeByItemID = function(_, id)
                    ageCalls = ageCalls + 1
                    if id == 13422 then return mockAge end
                    return nil
                end,
                RegisterForDBUpdate = function() end,
                CreateShoppingList = function() end,
            },
        },
    }
    local bridge = ns.Bridges.Auctionator
    bridge:InvalidateCache()
    assertEq(bridge:IsReady(), true, "Auctionator bridge reports ready when API.v1 present")
    assertEq(bridge:GetAuctionAge(13422), 1, "GetAuctionAge returns age days")
    assertEq(bridge:GetAuctionAge(13422), 1, "GetAuctionAge uses cache on second call")
    assertEq(ageCalls, 1, "Age lookup cached")
    mockAge = 0
    bridge:InvalidateCache()
    assertEq(bridge:GetAuctionAge(13422), 0, "InvalidateCache clears age cache too")
    assertEq(bridge:GetAuctionAge(999999), nil, "Unknown item age returns nil")

    -- Transient pcall failure must NOT poison ageCache
    local origAgeFn = _G.Auctionator.API.v1.GetAuctionAgeByItemID
    local failOnce = true
    _G.Auctionator.API.v1.GetAuctionAgeByItemID = function(_, id)
        if id == 77777 and failOnce then
            failOnce = false
            error("transient db lock")
        end
        return 3
    end
    assertEq(bridge:GetAuctionAge(77777), nil, "Transient pcall failure returns nil")
    assertEq(bridge:GetAuctionAge(77777), 3, "Next call recovers because pcall failure was not cached")
    _G.Auctionator.API.v1.GetAuctionAgeByItemID = origAgeFn

    --------------------------------------------------------------------
    -- 3. ProfessionPage: "market" sub-tab (fish & materials sorted by AH price) + materials sort
    --------------------------------------------------------------------
    local origMoney = _G.GetMoney
    _G.GetMoney = function() return 300000 end -- 30g
    local PP = ns.Features.ProfessionPage
    local hub = ns.UI.CommandHub
    hub:EnsureWindow()
    hub:SelectPage("professions", true)

    -- Open market rank tab in fish mode
    assertTrue(type(PP.OpenMarketRank) == "function", "ProfessionPage:OpenMarketRank must exist")
    PP:OpenMarketRank("fish")
    assertEq(PP.activeTab, "market", "activeTab switched to market")
    assertEq(PP.marketMode, "fish", "marketMode set to fish")
    assertTrue(PP.rightRows[1]:IsShown(), "Top expensive fish row rendered")
    assertEq(PP.rightRows[1]._itemID, 13422, "Most expensive fish (Stonescale Eel 2g80s) at row 1")
    local row1Right = PP.rightRows[1]._right and PP.rightRows[1]._right:GetText() or ""
    assertTrue(row1Right:find("2g 80s", 1, true) ~= nil, "Row 1 displays real AH unit price")
    assertTrue(row1Right:find("말", 1, true) ~= nil, "Row 1 displays mount goal units needed")

    -- Clicking a fish row in Market Rank sets /way navigation target
    local origSetTarget = ns.Features.NavigationHud.SetTarget
    local navCalledWith = nil
    ns.Features.NavigationHud.SetTarget = function(_, mapID, x, y, title)
        navCalledWith = { mapID = mapID, x = x, y = y, title = title }
        return true, "APPLIED"
    end
    local onClickFn = PP.rightRows[1]:GetScript("OnClick")
    assertTrue(type(onClickFn) == "function", "Market row has OnClick handler")
    onClickFn(PP.rightRows[1], "LeftButton")
    assertTrue(type(navCalledWith) == "table" and type(navCalledWith.mapID) == "number", "Clicking ranked fish row triggers /way navigation")
    ns.Features.NavigationHud.SetTarget = origSetTarget

    -- Cycle mount goal (mount40 -> mount60)
    assertEq(PP:CycleMountGoal(), "mount60", "CycleMountGoal transitions to mount60 (1000g)")
    PP.mountGoalId = "mount40"
    PP:RenderRight()

    -- Switch to materials mode -> sorted by AH price desc
    PP:OpenMarketRank("materials", "all")
    assertEq(PP.marketMode, "materials", "marketMode switched to materials")
    assertTrue(PP.rightRows[1]:IsShown(), "Top expensive material row rendered")
    local topMatID = PP.rightRows[1]._itemID
    local topMatPrice = bridge:GetAuctionPrice(topMatID)
    local secondMatID = PP.rightRows[2]:IsShown() and PP.rightRows[2]._itemID or nil
    local secondMatPrice = secondMatID and bridge:GetAuctionPrice(secondMatID) or 0
    assertTrue(type(topMatPrice) == "number" and topMatPrice >= (secondMatPrice or 0), "Materials sorted by AH price descending")

    -- Materials tab ("재료·은행") also supports price sort toggle and syncs lastFilteredMaterials order
    PP:SelectSubTab("materials")
    assertTrue(type(PP.SetMaterialsSortByPrice) == "function", "ProfessionPage:SetMaterialsSortByPrice exists")
    PP:SetMaterialsSortByPrice(true)
    local matTabTopID = PP.rightRows[1]:IsShown() and PP.rightRows[1]._itemID or nil
    local matTabTopPrice = matTabTopID and bridge:GetAuctionPrice(matTabTopID) or 0
    assertTrue(matTabTopPrice > 0, "Materials tab sorted by AH price puts priced expensive materials first")
    assertEq(PP.lastFilteredMaterials[1].itemID, matTabTopID, "lastFilteredMaterials stays aligned with price-sorted rows")

    -- Combat Fail-Closed guard on OpenMarketRank
    local origInCombat = _G.InCombatLockdown
    _G.InCombatLockdown = function() return true end
    local okCombat, reasonCombat = PP:OpenMarketRank("fish")
    assertEq(okCombat, false, "OpenMarketRank blocked during combat")
    assertEq(reasonCombat, "IN_COMBAT", "OpenMarketRank returns IN_COMBAT reason")
    _G.InCombatLockdown = origInCombat

    --------------------------------------------------------------------
    -- 4. CodexPage: "fishing" tab price_desc sort & my-skill filter
    --------------------------------------------------------------------
    local CP = ns.Features.CodexPage
    hub:SelectPage("codex", true)
    CP:SelectPack("fishing")
    assertTrue(type(CP.SetFishingSortMode) == "function", "CodexPage:SetFishingSortMode exists")
    CP:SetFishingSortMode("price_desc")
    assertTrue(CP.rowPool[1]:IsShown(), "Codex fishing row 1 shown")
    assertEq(ns.Domain.MarketRankModel.ResolveFishItemID(CP.rowPool[1]._entry), 13422, "Codex fishing sorted by AH price desc puts Stonescale Eel first")
    local codexSub = CP.rowPool[1]._right and CP.rowPool[1]._right:GetText() or ""
    assertTrue(codexSub:find("2g 80s", 1, true) ~= nil, "Codex fishing row shows live AH price")

    -- Codex fishing my-skill filter (skill = 150 -> Stonescale Eel 205 filtered out, Deviate Fish 1g50s becomes #1)
    local origFishStat = ns.Api.GameAdapters.GetFishingStatusSafe
    ns.Api.GameAdapters.GetFishingStatusSafe = function() return { skill = 150, maxSkill = 225, hasLure = false } end
    CP.fishingMySkillOnly = true
    CP:RenderPack("")
    assertEq(ns.Domain.MarketRankModel.ResolveFishItemID(CP.rowPool[1]._entry), 6522, "Codex my-skill=150 filters out 205-skill Eel and promotes Deviate Fish")
    CP.fishingMySkillOnly = false
    ns.Api.GameAdapters.GetFishingStatusSafe = origFishStat

    --------------------------------------------------------------------
    -- 5. FishingCardHud: zone fish sorted by AH price desc + /fs market command
    --------------------------------------------------------------------
    local FH = ns.Features.FishingCardHud
    local origZone = ns.Api.GameAdapters.GetPlayerZoneText
    ns.Api.GameAdapters.GetPlayerZoneText = function() return "타나리스" end
    FH:Open()
    assertTrue(FH.fishRows[1]:IsShown(), "FishingCardHud row 1 shown in Tanaris")
    -- In Tanaris: Stonescale Eel (13422, 2g80s) > Winter Squid (13755, 2g40s) > Nightfin Snapper (13759, 1g90s)
    local hud1 = ns.Domain.MarketRankModel.ResolveFishItemID(FH.fishRows[1]._fishEntry)
    local hud2 = ns.Domain.MarketRankModel.ResolveFishItemID(FH.fishRows[2]._fishEntry)
    local hud3 = ns.Domain.MarketRankModel.ResolveFishItemID(FH.fishRows[3]._fishEntry)
    assertEq(hud1, 13422, "FishingCardHud Tanaris #1: Stonescale Eel (2g80s)")
    assertEq(hud2, 13755, "FishingCardHud Tanaris #2: Winter Squid (2g40s, fixed space mismatch!)")
    assertEq(hud3, 13759, "FishingCardHud Tanaris #3: Nightfin Snapper (1g90s, fixed 퉁돔/통돔 typo!)")
    FH:Close()

    -- Slash commands: /fs market & /fs fish rank
    assertTrue(type(_G.SlashCmdList["FOREVERSUITE"]) == "function", "/fs slash registered")
    _G.SlashCmdList["FOREVERSUITE"]("market fish")
    assertEq(PP.activeTab, "market", "/fs market fish opens ProfessionPage market tab")
    assertEq(PP.marketMode, "fish", "/fs market fish selects fish mode")
    _G.SlashCmdList["FOREVERSUITE"]("market mat")
    assertEq(PP.marketMode, "materials", "/fs market mat selects materials mode")
    _G.SlashCmdList["FOREVERSUITE"]("fish rank")
    assertEq(PP.activeTab, "market", "/fs fish rank opens fish market rank")
    assertEq(PP.marketMode, "fish", "/fs fish rank sets fish mode")

    ns.Api.GameAdapters.GetPlayerZoneText = origZone
    _G.GetMoney = origMoney
    _G.Auctionator = origAuc
    bridge:InvalidateCache()
end

print(("PASS: 70_market_rank_fish_and_materials (%d assertions)"):format(passed))
