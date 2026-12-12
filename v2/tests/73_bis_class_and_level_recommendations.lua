-- Test 73: BiS Browser Automatic Class-Fit & Level-Fit Recommendations (9 Classes + Lv 40 Armor Unlocks + UI Toggles)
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

local M = ns.Domain.BiSBrowserModel

------------------------------------------------------------------------
-- 1. Pure Domain: Lv 40 Armor Unlock, Relics, Stat Relevance & Level Windows
------------------------------------------------------------------------
do
    -- Classic Lv 40 Plate / Mail unlock gates
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "판금", slot = "가슴", equipSlot = 5 }, nil, 25), false, "Lv25 Warrior cannot wear Plate")
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "판금", slot = "가슴", equipSlot = 5 }, nil, 40), true, "Lv40 Warrior unlocks Plate")
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "사슬", slot = "가슴", equipSlot = 5 }, nil, 25), true, "Lv25 Warrior wears Mail")
    assertEq(M.CanClassUseEquipment("PALADIN", { itemType = "판금", slot = "머리", equipSlot = 1 }, nil, 39), false, "Lv39 Paladin cannot wear Plate")
    assertEq(M.CanClassUseEquipment("HUNTER",  { itemType = "사슬", slot = "다리", equipSlot = 7 }, nil, 35), false, "Lv35 Hunter cannot wear Mail")
    assertEq(M.CanClassUseEquipment("HUNTER",  { itemType = "사슬", slot = "다리", equipSlot = 7 }, nil, 40), true, "Lv40 Hunter unlocks Mail")
    assertEq(M.CanClassUseEquipment("SHAMAN",  { itemType = "사슬", slot = "어깨", equipSlot = 3 }, nil, 39), false, "Lv39 Shaman cannot wear Mail")
    assertEq(M.CanClassUseEquipment("SHAMAN",  { itemType = "사슬", slot = "어깨", equipSlot = 3 }, nil, 40), true, "Lv40 Shaman unlocks Mail")

    -- Relic filtering ('성물' / 성서 / 우상 / 토템)
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "성물", slot = "성물", title = "열정의 성서" }, nil, 60), false, "Warrior cannot equip Libram relic")
    assertEq(M.CanClassUseEquipment("PALADIN", { itemType = "성물", slot = "성물", title = "열정의 성서" }, nil, 60), true, "Paladin can equip Libram")
    assertEq(M.CanClassUseEquipment("PALADIN", { itemType = "성물", slot = "성물", title = "야생의 토템" }, nil, 60), false, "Paladin cannot equip Shaman Totem")
    assertEq(M.CanClassUseEquipment("DRUID",   { itemType = "성물", slot = "성물", title = "달의 우상" }, nil, 60), true, "Druid can equip Idol")
    assertEq(M.CanClassUseEquipment("SHAMAN",  { itemType = "성물", slot = "성물", title = "폭풍의 토템" }, nil, 60), true, "Shaman can equip Totem")

    -- Class recommendation: exclude irrelevant Cloth & opposite-archetype stats
    assertEq(M.IsRecommendedForClass("WARRIOR", { itemType = "천", slot = "머리", equipSlot = 1, note = "지능 +10" }, nil, 30, nil), false, "Warrior excludes Cloth armor")
    assertEq(M.IsRecommendedForClass("ROGUE",   { itemType = "천", slot = "손", equipSlot = 10, note = "민첩 +5" }, nil, 30, nil), false, "Rogue excludes Cloth armor")
    assertEq(M.IsRecommendedForClass("WARRIOR", { itemType = "기타", slot = "목", equipSlot = 2, note = "지능 +12 / 주문 공격력 +14" }, nil, 45, nil), false, "Warrior excludes pure caster necklace")
    assertEq(M.IsRecommendedForClass("WARRIOR", { itemType = "기타", slot = "목", equipSlot = 2, note = "힘 +10 / 체력 +8" }, nil, 45, nil), true, "Warrior accepts physical necklace")
    assertEq(M.IsRecommendedForClass("MAGE",    { itemType = "기타", slot = "손가락", equipSlot = 11, note = "힘 +9 / 전투력 +16" }, nil, 45, nil), false, "Mage excludes pure melee ring")
    assertEq(M.IsRecommendedForClass("MAGE",    { itemType = "천", slot = "가슴", equipSlot = 5, note = "지능 +15 / 주문 공격력 +18" }, nil, 45, nil), true, "Mage accepts caster cloth")
    assertEq(M.IsRecommendedForClass("MAGE",    { itemType = "마법봉", slot = "원거리", equipSlot = 18 }, nil, 25, nil), true, "Mage can use Wand")
    assertEq(M.IsRecommendedForClass("WARRIOR", { itemType = "마법봉", slot = "원거리", equipSlot = 18 }, nil, 25, nil), false, "Warrior cannot use Wand")

    -- Level window & effective level calculation
    local lo25, hi25 = M.GetLevelWindow(25)
    assertEq(lo25, 15, "Lv25 min window = 15")
    assertEq(hi25, 28, "Lv25 max window = 28")
    local lo60, hi60 = M.GetLevelWindow(60)
    assertEq(lo60, 50, "Lv60 endgame min window = 50")
    assertEq(hi60, 60, "Lv60 endgame max window = 60")

    assertEq(M.GetEffectiveLevel({ reqLevel = 27, itemLevel = 32 }), 27, "reqLevel takes precedence")
    assertEq(M.GetEffectiveLevel({ reqLevel = 0, itemLevel = 25 }), 20, "reqLevel=0 uses itemLevel-5 heuristic")
    assertEq(M.MatchesLevelFilter({ reqLevel = 27, itemLevel = 32 }, 25), true, "Lv27 item fits Lv25 window (soon equipable)")
    assertEq(M.MatchesLevelFilter({ reqLevel = 60, itemLevel = 66 }, 25), false, "Lv60 raid item excluded for Lv25")
    assertEq(M.MatchesLevelFilter({ reqLevel = 10, itemLevel = 15 }, 25), false, "Lv10 low item excluded for Lv25")
    assertEq(M.MatchesLevelFilter({ reqLevel = 58, itemLevel = 63 }, 60), true, "Lv58 item fits Lv60 endgame")
    assertEq(M.MatchesLevelFilter({ reqLevel = 25, itemLevel = 30 }, 60), false, "Lv25 item excluded at Lv60 endgame")

    -- Level badge formatting
    assertEq(M.GetLevelBadge({ reqLevel = 27, itemLevel = 32 }, 25), "Lv27(곧착용)", "Near-future reqLevel tagged 곧착용")
    assertEq(M.GetLevelBadge({ reqLevel = 55, itemLevel = 60 }, 25), "Lv55(부족)", "Far-future reqLevel tagged 부족")
    assertEq(M.GetLevelBadge({ reqLevel = 24, itemLevel = 29 }, 25), "Lv24", "Equipable reqLevel shown cleanly")

    -- Status text formatter lives in Domain (MVVM purity)
    local st = M.FormatStatusText(42, { classOnly = true, levelOnly = true, playerClass = "MAGE", playerLevel = 32, slotFilter = "all", sourceFilter = "ah" })
    assertTrue(st:find("마법사", 1, true) ~= nil, "Status text displays localized player class")
    assertTrue(st:find("Lv.32(22~35)", 1, true) ~= nil, "Status text displays player level & active range")
    assertTrue(st:find("경매 O", 1, true) ~= nil, "Status text displays active source filter")

    -- FC-1: Live C_Item.GetItemInfoInstant metadata stub regression checks (cloak, shield, Lv39/40 plate, ring, paladin dagger)
    local liveCloak = { classID = 4, subclassID = 1, equipLoc = "INVTYPE_CLOAK" }
    local liveShield = { classID = 4, subclassID = 6, equipLoc = "INVTYPE_SHIELD" }
    local livePlate = { classID = 4, subclassID = 4, equipLoc = "INVTYPE_CHEST" }
    local liveRing = { classID = 4, subclassID = 0, equipLoc = "INVTYPE_FINGER" }
    local liveDagger = { classID = 2, subclassID = 15, equipLoc = "INVTYPE_WEAPON" }
    assertEq(M.IsRecommendedForClass("WARRIOR", { title = "라이브 망토", slot = "등", itemType = "천", equipSlot = 15 }, liveCloak, 25, nil), true, "FC-1: Live Cloth Cloak (INVTYPE_CLOAK) IS recommended for Lv25 Warrior")
    assertEq(M.IsRecommendedForClass("SHAMAN",  { title = "라이브 방패", slot = "방패", itemType = "방패", equipSlot = 17 }, liveShield, 20, nil), true, "FC-1: Live Shield IS recommended for Lv20 Shaman")
    assertEq(M.IsRecommendedForClass("MAGE",    { title = "라이브 방패", slot = "방패", itemType = "방패", equipSlot = 17 }, liveShield, 20, nil), false, "FC-1: Live Shield rejected for Lv20 Mage")
    assertEq(M.IsRecommendedForClass("WARRIOR", { title = "라이브 판금", slot = "가슴", itemType = "판금", equipSlot = 5 }, livePlate, 39, nil), false, "FC-1: Live Plate rejected for Lv39 Warrior")
    assertEq(M.IsRecommendedForClass("WARRIOR", { title = "라이브 판금", slot = "가슴", itemType = "판금", equipSlot = 5 }, livePlate, 40, nil), true, "FC-1: Live Plate allowed for Lv40 Warrior")
    assertEq(M.IsRecommendedForClass("WARRIOR", { title = "라이브 반지", slot = "손가락", itemType = "기타", equipSlot = 11 }, liveRing, 25, nil), true, "FC-1: Live Ring (subclass 0) allowed for Lv25 Warrior")
    assertEq(M.IsRecommendedForClass("PALADIN", { title = "라이브 단검", slot = "한손", itemType = "단검", equipSlot = 16 }, liveDagger, 60, nil), false, "FC-7: Live Dagger (subclass 15) rejected for Paladin")

    -- FC-2: Ambiguous static relic without class keyword fails closed
    assertEq(M.CanClassUseEquipment("PALADIN", { itemType = "성물", slot = "성물", title = "미상 성물" }, nil, 60), false, "FC-2: Ambiguous static relic fails closed for Paladin")
    assertEq(M.CanClassUseEquipment("PALADIN", { itemType = "성물", slot = "성물", title = "Mystery Relic", altName = "Libram of Hope" }, nil, 60), true, "FC-2: English altName 'Libram' matches Paladin")

    -- FC-3: Zero Fabricated Status when playerClass/playerLevel unknown
    local stUnk = M.FormatStatusText(10, { classOnly = true, levelOnly = true, playerClass = nil, playerLevel = nil, slotFilter = "all" })
    assertTrue(stUnk:find("직업 정보 미확인", 1, true) ~= nil, "FC-3: Unknown class surfaced honestly in status text")
    assertTrue(stUnk:find("레벨 정보 미확인", 1, true) ~= nil, "FC-3: Unknown level surfaced honestly in status text")
    local emptyTitleUnk = M.GetEmptyStateMessage("all", true, nil)
    assertTrue(emptyTitleUnk:find("현재 레벨", 1, true) == nil, "FC-3: Empty state does not claim level filter when playerLevel is nil")

    -- FC-5: NaN / float playerLevel guarded safely
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "판금", slot = "가슴", equipSlot = 5 }, nil, 39.9), false, "FC-5: Float Lv39.9 floors to 39 and blocks Plate")
    assertEq(M.CanClassUseEquipment("WARRIOR", { itemType = "판금", slot = "가슴", equipSlot = 5 }, nil, 0/0), true, "FC-5: NaN playerLevel handled without crash")

    -- FC-6: Ring (12->11) & Trinket (14->13) canonicalization verified through IsRecommendedForClass
    assertEq(M.ResolveEquipSlot({ equipSlot = 12 }), 11, "FC-6: Ring slot 12 canonicalizes to 11")
    assertEq(M.ResolveEquipSlot({ equipSlot = 14 }), 13, "FC-6: Trinket slot 14 canonicalizes to 13")
    assertEq(M.IsRecommendedForClass("WARRIOR", { title = "두번째 반지", equipSlot = 12, itemType = "기타" }, liveRing, 25, nil), true, "FC-6: Slot 12 ring passes universal slot exemption")
end

------------------------------------------------------------------------
-- 2. End-to-End BiSBrowserPage Integration on Real 4,016-Item BiS DB
------------------------------------------------------------------------
do
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origLevel = ns.Api.GameAdapters.GetPlayerLevel

    local hub = ns.UI.CommandHub
    local BP = ns.Features.BiSBrowserPage
    hub:EnsureWindow()

    -- Defaults MUST be classOnly=true and levelOnly=true
    assertEq(BP.classOnly, true, "BiSBrowserPage defaults classOnly=true")
    assertEq(BP.levelOnly, true, "BiSBrowserPage defaults levelOnly=true")

    -- Simulate Lv 28 MAGE
    ns.Api.GameAdapters.GetPlayerClass = function() return "MAGE" end
    ns.Api.GameAdapters.GetPlayerLevel = function() return 28 end
    hub:SelectPage("bis", true)

    assertTrue(BP.selectedRec ~= nil, "Lv28 Mage gets recommended BiS items automatically")
    local stMage = BP.statusLbl:GetText() or ""
    assertTrue(stMage:find("마법사", 1, true) ~= nil and stMage:find("Lv.28(18~31)", 1, true) ~= nil, "Status bar reflects Lv28 Mage filter")

    -- Inspect rendered rows: ALL must be Mage-usable AND within Lv 18..31 (zero Plate/Mail/Leather, zero Lv 60 raid items!)
    local rows = BP.virtualList and BP.virtualList._data or {}
    assertTrue(#rows >= 20, "Lv28 Mage has substantial level-appropriate BiS choices (got " .. tostring(#rows) .. ")")
    for _, rec in ipairs(rows) do
        local it = rec.item
        assertTrue(it.itemType ~= "판금" and it.itemType ~= "사슬" and it.itemType ~= "가죽", "Lv28 Mage never sees Plate/Mail/Leather: " .. tostring(it.title))
        assertTrue((it.reqLevel or 0) <= 31, "Lv28 Mage never sees reqLevel > 31: " .. tostring(it.title) .. " (req=" .. tostring(it.reqLevel) .. ")")
    end

    -- Simulate Lv 25 WARRIOR: Plate MUST be excluded (< Lv 40), and Lv 60 items MUST be excluded
    ns.Api.GameAdapters.GetPlayerClass = function() return "WARRIOR" end
    ns.Api.GameAdapters.GetPlayerLevel = function() return 25 end
    BP:Render("")
    local w25Rows = BP.virtualList and BP.virtualList._data or {}
    assertTrue(#w25Rows >= 30, "Lv25 Warrior has level-appropriate BiS choices (got " .. tostring(#w25Rows) .. ")")
    for _, rec in ipairs(w25Rows) do
        local it = rec.item
        assertTrue(it.itemType ~= "판금", "Lv25 Warrior excludes Plate (< Lv40): " .. tostring(it.title))
        assertTrue(it.itemType ~= "천" or it.slot == "등" or it.slot == "망토", "Lv25 Warrior excludes non-cloak Cloth: " .. tostring(it.title))
        assertTrue((it.reqLevel or 0) <= 28, "Lv25 Warrior excludes reqLevel > 28: " .. tostring(it.title))
    end

    -- Simulate Lv 55 WARRIOR: Plate IS unlocked and present!
    ns.Api.GameAdapters.GetPlayerLevel = function() return 55 end
    BP:Render("")
    local w55Rows = BP.virtualList and BP.virtualList._data or {}
    local sawPlate = false
    for _, rec in ipairs(w55Rows) do
        if rec.item.itemType == "판금" then sawPlate = true end
        assertTrue((rec.item.reqLevel or 0) <= 58, "Lv55 Warrior excludes reqLevel > 58")
    end
    assertTrue(sawPlate, "Lv55 Warrior includes unlocked Plate armor")

    -- Turning OFF levelOnly reveals Lv 60 endgame Plate even at Lv 25
    ns.Api.GameAdapters.GetPlayerLevel = function() return 25 end
    BP:SetLevelOnly(false)
    local allLvRows = BP.virtualList and BP.virtualList._data or {}
    local sawLv60Plate = false
    for _, rec in ipairs(allLvRows) do
        if rec.item.itemType == "판금" and (rec.item.reqLevel or 0) >= 55 then
            sawLv60Plate = true
            break
        end
    end
    assertTrue(sawLv60Plate, "Disabling levelOnly allows previewing Lv 60 endgame Plate at Lv 25")

    -- Restore defaults & mocks
    BP:SetLevelOnly(true)
    BP:SetClassOnly(true)
    ns.Api.GameAdapters.GetPlayerClass = origClass
    ns.Api.GameAdapters.GetPlayerLevel = origLevel
end

print(("PASS: 73_bis_class_and_level_recommendations (%d assertions)"):format(passed))
