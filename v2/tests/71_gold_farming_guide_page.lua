-- Test 71: GoldGuideModel + GoldGuidePage (Life/Economy Rail Page: Level-Aware Fast Gold Farming Guide + Fish/Materials AH Rankings)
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
-- 1. Domain/GoldGuideModel pure logic
------------------------------------------------------------------------
do
    local GGM = ns.Domain and ns.Domain.GoldGuideModel
    assertTrue(type(GGM) == "table", "Domain/GoldGuideModel must be loaded")

    -- 1a. Level bracket resolution
    assertEq(GGM.ResolveBracketForLevel(1), "lv1_20", "Lv 1 -> lv1_20")
    assertEq(GGM.ResolveBracketForLevel(20), "lv1_20", "Lv 20 -> lv1_20")
    assertEq(GGM.ResolveBracketForLevel(21), "lv21_35", "Lv 21 -> lv21_35")
    assertEq(GGM.ResolveBracketForLevel(35), "lv21_35", "Lv 35 -> lv21_35")
    assertEq(GGM.ResolveBracketForLevel(36), "lv36_45", "Lv 36 -> lv36_45")
    assertEq(GGM.ResolveBracketForLevel(45), "lv36_45", "Lv 45 -> lv36_45")
    assertEq(GGM.ResolveBracketForLevel(46), "lv46_55", "Lv 46 -> lv46_55")
    assertEq(GGM.ResolveBracketForLevel(55), "lv46_55", "Lv 55 -> lv46_55")
    assertEq(GGM.ResolveBracketForLevel(56), "lv56_60", "Lv 56 -> lv56_60")
    assertEq(GGM.ResolveBracketForLevel(60), "lv56_60", "Lv 60 -> lv56_60")
    assertEq(GGM.ResolveBracketForLevel(nil), "lv1_20", "nil level defaults cleanly to lv1_20")
    assertEq(GGM.ResolveBracketForLevel("42"), "lv36_45", "string numeric level coerces cleanly")
    assertEq(GGM.ResolveBracketForLevel(0 / 0), "lv1_20", "NaN level resolves safely to lv1_20")
    assertEq(GGM.FormatCount(12500), "12,500", "FormatCount adds thousands separators")
    assertEq(GGM.FormatCount(nil), nil, "FormatCount returns nil on invalid input")

    -- 1b. Default mount goal per level
    assertEq(GGM.GetDefaultMountGoalForLevel(25), "mount40", "Lv < 40 targets 40-mount (100g)")
    assertEq(GGM.GetDefaultMountGoalForLevel(39), "mount40", "Lv 39 targets 40-mount (100g)")
    assertEq(GGM.GetDefaultMountGoalForLevel(40), "mount60", "Lv >= 40 targets 60-mount (1000g)")
    assertEq(GGM.GetDefaultMountGoalForLevel(60), "mount60", "Lv 60 targets 60-mount (1000g)")

    -- 1c. Every bracket has >= 4 verified routes with valid mapID/x/y coordinates
    for _, bId in ipairs({ "lv1_20", "lv21_35", "lv36_45", "lv46_55", "lv56_60" }) do
        local rows = GGM.BuildLevelRecommendations({ bracketId = bId })
        assertTrue(#rows >= 4, "Bracket " .. bId .. " has at least 4 curated routes (got " .. tostring(#rows) .. ")")
        for i = 1, #rows do
            assertTrue(type(rows[i].mapID) == "number" and rows[i].mapID > 0, "Route " .. tostring(rows[i].id) .. " has valid mapID")
            assertTrue(type(rows[i].x) == "number" and rows[i].x > 0 and rows[i].x < 1, "Route has normalized x")
            assertTrue(type(rows[i].y) == "number" and rows[i].y > 0 and rows[i].y < 1, "Route has normalized y")
            assertTrue(type(rows[i].why) == "string" and #rows[i].why > 0, "Route explains why it makes fast gold")
        end
    end

    -- 1d. Live AH price lifts highest-value route to top & computes mount units (Zero Fabricated Status)
    local prices = {
        [6359]  = 18000, -- 불지느러미 퉁돔 1g 80s
        [21071] = 26000, -- 총명어 2g 60s
        [7067]  = 9000,  -- 원소의 대지 90s
    }
    local recs, meta = GGM.BuildLevelRecommendations({
        level = 30,
        bracketId = "auto",
        faction = "Alliance",
        currentCopper = 220000, -- 22g
        goalCopper = 1000000,   -- 100g (remaining 78g = 780,000c)
        getPriceFn = function(iid) return prices[iid] end,
    })
    assertEq(meta.effectiveBracket, "lv21_35", "Auto bracket for Lv 30 resolves to lv21_35")
    assertTrue(meta.pricedCount >= 2, "At least 2 routes priced in lv21_35")
    assertEq(recs[1].bestItemID, 21071, "Highest AH-priced route (Sagefish 2g60s) sorts first")
    assertEq(recs[1].bestPriceCopper, 26000, "Best AH unit price recorded accurately")
    assertEq(recs[1].mountUnitsNeeded, 30, "78g / 2.6g = 30 units needed for 40-mount")

    -- Unpriced routes never fabricate 0c or unitsNeeded
    local noPriceRecs = GGM.BuildLevelRecommendations({
        level = 30,
        bracketId = "auto",
        currentCopper = 220000,
        goalCopper = 1000000,
        getPriceFn = function() return nil end,
    })
    assertEq(noPriceRecs[1].bestPriceCopper, nil, "Missing AH price stays nil (never 0c)")
    assertEq(noPriceRecs[1].mountUnitsNeeded, nil, "Missing AH price yields nil mountUnitsNeeded")

    -- Tag filtering: fishing vs gather vs mob
    local fishOnly = GGM.BuildLevelRecommendations({ bracketId = "lv21_35", tagFilter = "fishing" })
    assertTrue(#fishOnly >= 1, "fishing filter returns fishing/pool routes")
    for i = 1, #fishOnly do
        assertTrue(fishOnly[i].category == "fishing", "fishing filter excludes non-fishing routes")
    end
end

------------------------------------------------------------------------
-- 2. CommandHub Rail Registration ("생활 · 경제" group) + GoldGuidePage UI
------------------------------------------------------------------------
do
    local hub = ns.UI.CommandHub
    local GGP = ns.Features.GoldGuidePage
    assertTrue(type(GGP) == "table", "Features/GoldGuidePage must be loaded")
    assertEq(GGP.group, "life", "GoldGuidePage belongs to 'life' (생활 · 경제) group")

    local groups = hub:BuildGroupedRailSpec()
    local foundInLife = false
    for _, g in ipairs(groups) do
        if g.key == "life" then
            for _, item in ipairs(g.items) do
                if item.id == "goldguide" then
                    foundInLife = true
                end
            end
        end
    end
    assertTrue(foundInLife, "GoldGuidePage is registered under '생활 · 경제' rail group")

    local origAuc = _G.Auctionator
    local origMoney = _G.GetMoney
    local origLevel = ns.Api.GameAdapters.GetPlayerLevel
    local origFaction = ns.Api.GameAdapters.GetPlayerFaction

    _G.GetMoney = function() return 350000 end -- 35g
    ns.Api.GameAdapters.GetPlayerLevel = function() return 32 end
    ns.Api.GameAdapters.GetPlayerFaction = function() return "Alliance" end
    _G.Auctionator = {
        API = {
            v1 = {
                GetAuctionPriceByItemID = function(_, id)
                    local m = {
                        [21071] = 25000, -- 총명어 2g 50s
                        [6359]  = 16000, -- 불지느러미 퉁돔 1g 60s
                        [13422] = 32000, -- 돌비늘 뱀장어 3g 20s
                        [13468] = 450000,-- 검은 연꽃 45g
                        [7078]  = 60000, -- 불의 정수 6g
                    }
                    return m[id]
                end,
                GetAuctionAgeByItemID = function() return 0 end,
                RegisterForDBUpdate = function() end,
            },
        },
    }
    ns.Bridges.Auctionator:InvalidateCache()

    hub:EnsureWindow()
    hub:SelectPage("goldguide", true)

    -- Default tab is "recommend" with auto level detection (Lv 32 -> lv21_35, 40-mount 100g)
    assertEq(GGP.activeTab, "recommend", "Default tab is recommend")
    assertTrue(GGP.rows[1]:IsShown(), "Recommendation row 1 is rendered")
    local bannerTxt = GGP.goalBannerLbl and GGP.goalBannerLbl:GetText() or ""
    assertTrue(bannerTxt:find("Lv.32", 1, true) ~= nil, "Banner displays live player level Lv.32")
    assertTrue(bannerTxt:find("35g", 1, true) ~= nil, "Banner displays live player gold")

    -- Clicking recommendation row triggers /way navigation
    local origSetTarget = ns.Features.NavigationHud.SetTarget
    local navHit = nil
    ns.Features.NavigationHud.SetTarget = function(_, mapID, x, y, title)
        navHit = { mapID = mapID, x = x, y = y, title = title }
        return true, "APPLIED"
    end
    local onClick = GGP.rows[1]:GetScript("OnClick")
    assertTrue(type(onClick) == "function", "Recommendation row has OnClick handler")
    onClick(GGP.rows[1], "LeftButton")
    assertTrue(type(navHit) == "table" and type(navHit.mapID) == "number", "Clicking farming route triggers /way navigation")
    ns.Features.NavigationHud.SetTarget = origSetTarget

    -- Switch to Tab 2: "fish" (비싼 물고기 순)
    GGP:SelectSubTab("fish")
    assertEq(GGP.activeTab, "fish", "Switched to fish ranking tab")
    assertTrue(GGP.rows[1]:IsShown(), "Top fish row shown")
    assertEq(GGP.rows[1]._itemID, 13422, "Most expensive fish (Stonescale Eel 3g20s) ranked #1")

    -- Switch to Tab 3: "materials" (비싼 재료 순)
    GGP:SelectSubTab("materials")
    assertEq(GGP.activeTab, "materials", "Switched to materials ranking tab")
    assertTrue(GGP.rows[1]:IsShown(), "Top material row shown")
    local topMatPrice = ns.Bridges.Auctionator:GetAuctionPrice(GGP.rows[1]._itemID)
    assertTrue(type(topMatPrice) == "number" and topMatPrice > 0, "Top material is live AH priced")

    -- Slash command /fs gold opens GoldGuidePage in recommend mode (and blocks in combat)
    local origCombat = _G.InCombatLockdown
    _G.InCombatLockdown = function() return true end
    local okC, reasonC = GGP:OpenGuide("recommend")
    assertEq(okC, false, "OpenGuide Fail-Closed during combat")
    assertEq(reasonC, "IN_COMBAT", "OpenGuide returns IN_COMBAT during combat")
    _G.InCombatLockdown = origCombat

    _G.SlashCmdList["FOREVERSUITE"]("gold")
    assertEq(hub.activePageId, "goldguide", "/fs gold opens goldguide page")
    assertEq(GGP.activeTab, "recommend", "/fs gold defaults to level recommendation tab")

    ns.Api.GameAdapters.GetPlayerLevel = origLevel
    ns.Api.GameAdapters.GetPlayerFaction = origFaction
    _G.GetMoney = origMoney
    _G.Auctionator = origAuc
    ns.Bridges.Auctionator:InvalidateCache()
end

print(("PASS: 71_gold_farming_guide_page (%d assertions)"):format(passed))
