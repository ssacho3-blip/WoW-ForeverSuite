-- Test 72: Expanded Full Item/BiS DB (BiS 4,000+ & ItemCatalog 23,000+) + BiS Source/Auction Classification & Readability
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
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_BiS")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Items")

------------------------------------------------------------------------
-- 1. Expanded DB Volume & Zero Duplicate Acquisition Verification
------------------------------------------------------------------------
do
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs or {}
    local bisEntries = packs.bis and packs.bis.entries or {}
    local catEntries = packs.item_catalog and packs.item_catalog.entries or {}

    assertTrue(#bisEntries >= 3500, "Expanded BiS DB must contain >= 3,500 items (got " .. tostring(#bisEntries) .. ")")
    assertTrue(#catEntries >= 20000, "Expanded item_catalog DB must contain >= 20,000 items (got " .. tostring(#catEntries) .. ")")

    local hasQuest, hasDungeon, hasWorld, hasCraft, hasVendor, hasBindEquip, hasBindPickup = 0, 0, 0, 0, 0, 0, 0
    local SLOT_NOISE = {
        ["머리"]=true, ["목"]=true, ["어깨"]=true, ["등"]=true, ["망토"]=true,
        ["가슴"]=true, ["손목"]=true, ["손"]=true, ["허리"]=true, ["다리"]=true,
        ["발"]=true, ["손가락"]=true, ["장신구"]=true, ["방패"]=true,
        ["한손"]=true, ["한손 장비"]=true, ["양손"]=true, ["양손 장비"]=true,
        ["주장비"]=true, ["보조장비"]=true, ["원거리"]=true, ["원거리 장비"]=true,
        ["마법봉"]=true, ["성물"]=true,
    }
    local slotOnlyAcqCount = 0
    local stormclothItem = nil
    for _, it in ipairs(bisEntries) do
        if it.sourceKind == "quest" then hasQuest = hasQuest + 1
        elseif it.sourceKind == "dungeon" then hasDungeon = hasDungeon + 1
        elseif it.sourceKind == "world" then hasWorld = hasWorld + 1
        elseif it.sourceKind == "craft" then hasCraft = hasCraft + 1
        elseif it.sourceKind == "vendor" then hasVendor = hasVendor + 1
        end
        if it.bind == "equip" then hasBindEquip = hasBindEquip + 1 end
        if it.bind == "pickup" then hasBindPickup = hasBindPickup + 1 end
        if type(it.acq) == "string" and SLOT_NOISE[it.acq] then
            slotOnlyAcqCount = slotOnlyAcqCount + 1
        end
        if it.itemID == 10010 then stormclothItem = it end
    end
    assertEq(slotOnlyAcqCount, 0, "Zero BiS entries have bare slot-only acq noise")
    assertTrue(hasQuest >= 200, "BiS DB tags >= 200 quest reward items (got " .. tostring(hasQuest) .. ")")
    assertTrue(hasDungeon >= 300, "BiS DB tags >= 300 genuine dungeon/raid drop items (got " .. tostring(hasDungeon) .. ")")
    assertTrue(hasWorld >= 20, "BiS DB tags >= 20 world drop items (got " .. tostring(hasWorld) .. ")")
    assertTrue(hasCraft >= 900, "BiS DB tags >= 900 crafted items from professions join (got " .. tostring(hasCraft) .. ")")
    assertTrue(hasVendor >= 700, "BiS DB tags >= 700 vendor/reputation/honor items (got " .. tostring(hasVendor) .. ")")
    assertTrue(hasBindEquip >= 100, "BiS DB preserves BoE bind='equip' metadata")
    assertTrue(hasBindPickup >= 300, "BiS DB preserves BoP bind='pickup' metadata")
    assertTrue(stormclothItem ~= nil and stormclothItem.sourceKind == "craft" and tostring(stormclothItem.acq):find("제작(재봉술", 1, true) ~= nil, "Stormcloth Pants (#10010) accurately classified as Tailoring craft")

    -- Zero Blizzard internal dummy/OLD/TEST/Monster items in item_catalog
    local dummyCount = 0
    for _, c in ipairs(catEntries) do
        local t = tostring(c.title or "")
        if t:match("^OLD[A-Z]") or t:match("^OLD ") or t:match("^TEST") or t:match("^Monster %-") or t:match("^zzOLD") or t:find("[PH]", 1, true) then
            dummyCount = dummyCount + 1
        end
    end
    assertEq(dummyCount, 0, "Zero Blizzard OLD/TEST/Monster/PH dummy entries in item_catalog")
end

------------------------------------------------------------------------
-- 2. Domain/BiSBrowserModel: CleanAcquisitionText, ClassifySourceAndAuction, FormatStatsMultiline
------------------------------------------------------------------------
do
    local M = ns.Domain.BiSBrowserModel
    assertTrue(type(M.CleanAcquisitionText) == "function", "CleanAcquisitionText exists")
    assertTrue(type(M.ClassifySourceAndAuction) == "function", "ClassifySourceAndAuction exists")
    assertTrue(type(M.FormatStatsMultiline) == "function", "FormatStatsMultiline exists")

    -- Deduplicates repeated segments & strips leaked slot prefix
    local c1 = M.CleanAcquisitionText("한손 장비 · 가시덩굴 우리 · 일반 몹 · 가시덩굴 우리 · 일반 몹")
    assertEq(c1, "가시덩굴 우리 · 일반 몹", "Strips slot prefix and collapses repeated segments")

    local c2 = M.CleanAcquisitionText("퀘스트 보상 · 데피아즈단 (서부 몰락지대 · 그라이언) · 데피아즈단")
    assertEq(c2, "퀘스트 보상 · 데피아즈단 (서부 몰락지대 · 그라이언)", "Removes redundant trailing substring")

    -- Multiline stat readability
    local ml = M.FormatStatsMultiline("힘 +10 / 체력 +8 / +24 전투력")
    assertTrue(ml:find("  · 힘 +10\n  · 체력 +8\n  · +24 전투력", 1, true) ~= nil, "Formats stats into clean bullet lines")

    -- Source & AH buyability classification (Zero Fabricated Status)
    local qMeta = M.ClassifySourceAndAuction({ title = "서부 몰락지대 튜닉", sourceKind = "quest", bind = "pickup", acq = "퀘스트 보상 · 데피아즈단" }, nil, nil)
    assertEq(qMeta.sourceKind, "quest", "Quest item classified as quest")
    assertEq(qMeta.sourceTag, "[퀘스트]", "Quest badge")
    assertEq(qMeta.ahStatus, "NO", "Quest BoP item is NOT buyable on AH")

    local wMeta = M.ClassifySourceAndAuction({ title = "스라소니 장화", sourceKind = "world", bind = "equip", acq = "월드 드랍" }, nil, 45000)
    assertEq(wMeta.sourceKind, "world", "World drop classified as world")
    assertEq(wMeta.sourceTag, "[월드드랍]", "World drop badge")
    assertEq(wMeta.ahStatus, "YES", "BoE world drop with AH price is buyable on AH")
    assertEq(wMeta.ahPrice, 45000, "Live AH price preserved")

    local dBoEMeta = M.ClassifySourceAndAuction({ title = "집행자의 도끼", sourceKind = "dungeon", bind = "equip", acq = "검은심연의 나락 · 일반 몹" }, nil, nil)
    assertEq(dBoEMeta.sourceKind, "dungeon", "Dungeon trash drop classified as dungeon")
    assertEq(dBoEMeta.ahStatus, "YES", "Dungeon trash BoE (bind='equip') is buyable on AH")

    local liveBoPMeta = M.ClassifySourceAndAuction({ title = "보스 드랍 검", sourceKind = "dungeon", acq = "폐광 · 밴클리프" }, 1, nil)
    assertEq(liveBoPMeta.ahStatus, "NO", "Live bindType=1 (BoP) marks AH as NO")

    local liveBoEMeta = M.ClassifySourceAndAuction({ title = "미상 장비", acq = "" }, 2, nil)
    assertEq(liveBoEMeta.ahStatus, "YES", "Live bindType=2 (BoE) marks AH as YES")

    local unkMeta = M.ClassifySourceAndAuction({ title = "미확인 장비", acq = "" }, nil, nil)
    assertEq(unkMeta.ahStatus, "UNKNOWN", "Unknown bind & no AH price stays UNKNOWN (Zero Fabricated Status)")
    assertEq(unkMeta.ahPrice, nil, "Missing AH price stays nil")

    -- P1-1: Authoritative liveBindType=1 (BoP) overrides stale static bind='equip' AND stray AH price
    local liveOverrideBoP = M.ClassifySourceAndAuction(
        { title = "귀속 테스트 검", sourceKind = "dungeon", bind = "equip", acq = "폐광 · 밴클리프" },
        1,
        99000
    )
    assertEq(liveOverrideBoP.ahStatus, "NO", "Live bindType=1 (BoP) overrides static bind='equip' and stray ahPrice")
    assertEq(liveOverrideBoP.ahPrice, nil, "Live BoP suppresses misleading AH price")

    -- P1-1: Authoritative liveBindType=2 (BoE) overrides static bind='pickup'
    local liveOverrideBoE = M.ClassifySourceAndAuction(
        { title = "착귀 테스트 반지", sourceKind = "dungeon", bind = "pickup", acq = "스칼로맨스" },
        2,
        12000
    )
    assertEq(liveOverrideBoE.ahStatus, "YES", "Live bindType=2 (BoE) overrides static bind='pickup'")
    assertEq(liveOverrideBoE.ahPrice, 12000, "Live BoE retains valid AH price")

    -- P1-2: World drop with unknown bind and no AH price stays UNKNOWN (Zero Fabricated Status)
    local worldUnk = M.ClassifySourceAndAuction({ title = "미확인 월드 드랍", sourceKind = "world", bind = "", acq = "월드 드랍" }, nil, nil)
    assertEq(worldUnk.ahStatus, "UNKNOWN", "World drop without bind or AH evidence stays UNKNOWN (ZFS)")

    -- P1-4: Multi-source item (craft + world drop) is discoverable under both 'craft' and 'drop' filters
    local dualSample = {
        { itemID = 90001, title = "이중 획득 투구", slot = "머리", itemLevel = 55, sourceKind = "craft", bind = "equip", acq = "제작(대장기술 275) · 월드 드랍" },
    }
    local craftHits = M.FilterAndCompare(dualSample, { sourceFilter = "craft" })
    local dropHits = M.FilterAndCompare(dualSample, { sourceFilter = "drop" })
    assertEq(#craftHits, 1, "Dual-source craft+drop item appears in craft filter")
    assertEq(#dropHits, 1, "Dual-source craft+drop item also appears in drop filter")

    -- P2: CleanAcquisitionText preserves short (<4 byte) tokens & FormatStatsMultiline preserves unspaced '/'
    local cShort = M.CleanAcquisitionText("T1 세트 · T1")
    assertEq(cShort, "T1 세트 · T1", "Short <4 byte segment is not stripped as redundant substring")
    local mlSlash = M.FormatStatsMultiline("민첩/체력 +5 / 치명타 +1%")
    assertEq(mlSlash, "  · 민첩/체력 +5\n  · 치명타 +1%", "Unspaced slash inside a stat label is preserved")

    -- F-RR1: liveBindType=3 (BoU) reports BoU distinctly from BoE (2)
    local liveBoU = M.ClassifySourceAndAuction({ title = "사용귀속 장비", acq = "" }, 3, nil)
    assertEq(liveBoU.ahStatus, "YES", "Live bindType=3 (BoU) is buyable on AH")
    assertTrue(liveBoU.ahDetail:find("BoU", 1, true) ~= nil, "Live bindType=3 reports BoU, not BoE")

    -- F-RR2: Unknown numeric liveBindType (>=5) stays UNKNOWN with nil effectivePrice (ZFS)
    local liveFuture = M.ClassifySourceAndAuction({ title = "미래 귀속 타입", bind = "equip", acq = "" }, 5, 10000)
    assertEq(liveFuture.ahStatus, "UNKNOWN", "Unknown liveBindType=5 stays UNKNOWN (ZFS)")
    assertEq(liveFuture.ahPrice, nil, "Unknown liveBindType=5 does not fabricate AH price")

    -- F-RR3: Verify compiled BiS DB contains expected cleanAcq markers matching MatchesSourceFilter constants
    local bisEntries = _G.ForeverSuiteData.packs.bis.entries
    local foundQuestMarker, foundCraftMarker, foundDropMarker = false, false, false
    for _, it in ipairs(bisEntries) do
        local c = M.CleanAcquisitionText(it.acq)
        if c:find("퀘스트 보상", 1, true) then foundQuestMarker = true end
        if c:find("제작(", 1, true) then foundCraftMarker = true end
        if c:find("드랍", 1, true) or c:find("일반 몹", 1, true) then foundDropMarker = true end
    end
    assertTrue(foundQuestMarker, "Compiled BiS pack contains '퀘스트 보상' marker")
    assertTrue(foundCraftMarker, "Compiled BiS pack contains '제작(' marker")
    assertTrue(foundDropMarker, "Compiled BiS pack contains '드랍'/'일반 몹' marker")

    -- F-RR4: MVVM ViewModel empty-state & status suffix helpers
    local ahTitle, ahDesc = M.GetEmptyStateMessage("ah")
    assertTrue(ahTitle:find("경매", 1, true) ~= nil and ahDesc:find("Auctionator", 1, true) ~= nil, "AH empty state message lives in ViewModel")
    assertEq(M.GetSourceFilterSuffix("ah"), " · 경매 O", "Status suffix helper lives in ViewModel")

    -- P2: GetItemBindTypeSafe caps repeated nil lookups per uncacheable itemID (max 3 calls)
    local origCItem = _G.C_Item
    local origGetItemInfo = _G.GetItemInfo
    local calls = 0
    _G.C_Item = {
        GetItemInfo = function()
            calls = calls + 1
            return nil
        end,
    }
    _G.GetItemInfo = nil
    for _ = 1, 10 do
        assertEq(ns.Api.GameAdapters.GetItemBindTypeSafe(9999991), nil, "Uncacheable item returns nil")
    end
    assertEq(calls, 3, "GetItemBindTypeSafe stops retrying uncacheable itemID after 3 misses")
    _G.C_Item = origCItem
    _G.GetItemInfo = origGetItemInfo
end

------------------------------------------------------------------------
-- 3. BiSBrowserPage UI Integration: Source Filters + AH Check + Detail Card Readability
------------------------------------------------------------------------
do
    local origAuc = _G.Auctionator
    _G.Auctionator = {
        API = {
            v1 = {
                GetAuctionPriceByItemID = function(_, id)
                    if id == 1121 then return 45000 end -- 스라소니 장화 4g 50s
                    if id == 720 then return 32000 end  -- 투사의 장갑 3g 20s
                    return nil
                end,
                RegisterForDBUpdate = function() end,
            },
        },
    }
    ns.Bridges.Auctionator:InvalidateCache()

    local hub = ns.UI.CommandHub
    local BP = ns.Features.BiSBrowserPage
    hub:EnsureWindow()
    hub:SelectPage("bis", true)

    assertTrue(BP.sourcePillBar ~= nil, "BiSBrowserPage exposes sourcePillBar")

    -- Filter: quest only
    BP:SetSourceFilter("quest")
    assertEq(BP.sourceFilter, "quest", "sourceFilter switches to quest")
    assertTrue(BP.selectedRec ~= nil and BP.selectedRec.sourceMeta.sourceKind == "quest", "Quest filter selects quest items only")
    local qDetail = BP.detailPanel and BP.detailPanel._body and BP.detailPanel._body:GetText() or ""
    assertTrue(qDetail:find("■ 획득 방식: [퀘스트]", 1, true) ~= nil, "Detail card shows structured source section")
    assertTrue(qDetail:find("■ 경매장 구매: [X]", 1, true) ~= nil, "Detail card shows [X] AH non-buyable for quest reward")

    -- Filter: AH buyable only
    BP:SetSourceFilter("ah")
    assertEq(BP.sourceFilter, "ah", "sourceFilter switches to ah")
    assertTrue(BP.selectedRec ~= nil and BP.selectedRec.sourceMeta.ahStatus == "YES", "AH filter selects AH-buyable items only")
    local ahDetail = BP.detailPanel and BP.detailPanel._body and BP.detailPanel._body:GetText() or ""
    assertTrue(ahDetail:find("■ 경매장 구매: [O]", 1, true) ~= nil, "Detail card shows [O] AH buyable status")

    -- Search specific priced item (스라소니 장화 #1121) -> shows live price 4g 50s
    BP:Render("스라소니 장화")
    assertTrue(BP.selectedRec ~= nil and BP.selectedRec.item.itemID == 1121, "Found Feet of the Lynx (#1121)")
    local lynxDetail = BP.detailPanel._body:GetText() or ""
    assertTrue(lynxDetail:find("4g 50s", 1, true) ~= nil, "Detail card shows live Auctionator price 4g 50s")
    assertTrue(lynxDetail:find("  · ", 1, true) ~= nil, "Detail card renders stats as clean multiline bullets")

    -- Reset filter
    BP:SetSourceFilter("all")

    _G.Auctionator = origAuc
    ns.Bridges.Auctionator:InvalidateCache()
end

print(("PASS: 72_bis_source_auction_and_db_upgrade (%d assertions)"):format(passed))
