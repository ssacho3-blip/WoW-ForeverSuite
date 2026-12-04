-- Test 49: ForeverSuite v6.9.4 Trainer Coordinates, AreaID->uiMapID Reconciliation & WorldMap/Dock Integrity
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local function assertNear(actual, expected, eps, msg)
    assert(type(actual) == "number" and math.abs(actual - expected) <= eps,
        (msg or "assertNear failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. " +/- " .. tostring(eps) .. ")")
end

------------------------------------------------------------------------
-- 1. Pack_prof_trainers: Stormwind & Redridge reconciled to Forever 1.60.1 + 0 recipe/material vendors
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Profession")
local trainers = _G.ForeverSuiteData.packs.prof_trainers.entries
assert(type(trainers) == "table" and #trainers >= 200 and #trainers < 300,
    "prof_trainers must contain only actual trainers/books/master quests (got=" .. tostring(#trainers) .. ")")

local foundGelman, foundTherum, foundLucan, foundAlma, vendorCount = false, false, false, false, 0
for _, t in ipairs(trainers) do
    if t.role and t.role ~= "교관" and t.role ~= "교본 상인" and t.role ~= "숙련 퀘스트" then
        vendorCount = vendorCount + 1
    end
    if t.mapID == 1453 and string.find(t.title or "", "겔만 스톤핸드", 1, true) then
        foundGelman = true
        assertNear(t.x, 0.5925, 0.01, "Gelman Stonehand Stormwind X reconciled to Forever 1.60.1")
        assertNear(t.y, 0.3783, 0.01, "Gelman Stonehand Stormwind Y reconciled to Forever 1.60.1")
    elseif t.mapID == 1453 and string.find(t.title or "", "테룸 딥포지", 1, true) then
        foundTherum = true
        assertNear(t.x, 0.6366, 0.01, "Therum Deepforge Stormwind X reconciled")
        assertNear(t.y, 0.3701, 0.01, "Therum Deepforge Stormwind Y reconciled")
    elseif t.mapID == 1453 and string.find(t.title or "", "루칸 코르델", 1, true) then
        foundLucan = true
        assertNear(t.x, 0.5290, 0.01, "Lucan Cordell Stormwind X reconciled")
        assertNear(t.y, 0.7446, 0.01, "Lucan Cordell Stormwind Y reconciled")
    elseif t.mapID == 1433 and string.find(t.title or "", "알마 제인로즈", 1, true) then
        foundAlma = true
        assertNear(t.x, 0.1660, 0.01, "Alma Jainrose Redridge X reconciled to Forever 1.60.1")
        assertNear(t.y, 0.4580, 0.01, "Alma Jainrose Redridge Y reconciled to Forever 1.60.1")
    end
end
assert(foundGelman and foundTherum and foundLucan and foundAlma, "All key Stormwind/Redridge trainers must be present")
assertEq(vendorCount, 0, "Zero recipe/material vendors leaked into prof_trainers")

------------------------------------------------------------------------
-- 2. Pack_bag_quest_items: ZERO AreaTableID leaks (all converted to valid Forever 1.60.1 uiMapIDs)
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_QuestExtra")
local bq = _G.ForeverSuiteData.packs.bag_quest_items.entries
local bqWithMap, bqSw, bqZephras = 0, 0, 0
for _, r in ipairs(bq) do
    if r.mapID ~= nil then
        bqWithMap = bqWithMap + 1
        assert((r.mapID >= 1411 and r.mapID <= 1459) or r.mapID == 2482 or r.mapID == 2521 or r.mapID == 2548 or r.mapID == 2652 or r.mapID == 2665,
            "bag_quest_items must only contain valid Forever uiMapIDs (got=" .. tostring(r.mapID) .. ")")
        if r.mapID == 1453 then bqSw = bqSw + 1 end
        if r.mapID == 2521 then bqZephras = bqZephras + 1 end
    end
end
assert(bqWithMap >= 550, "bag_quest_items preserved converted coordinates (got=" .. tostring(bqWithMap) .. ")")
assert(bqSw >= 40, "Stormwind bag quest items mapped from AreaID 1519 -> uiMapID 1453 (got=" .. tostring(bqSw) .. ")")
assert(bqZephras >= 10, "Zephras Isle bag quest items mapped from AreaID 16593 -> uiMapID 2521 (got=" .. tostring(bqZephras) .. ")")

------------------------------------------------------------------------
-- 3. Stormwind dungeon_quests & class_quests reconciled
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Dungeon")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Atlas")
local foundQ387, foundQ95161, foundQ94773 = false, false, false
for _, q in ipairs(_G.ForeverSuiteData.packs.dungeon_quests.entries) do
    if q.questID == 387 and q.mapID == 1453 then
        foundQ387 = true
        assertNear(q.x, 0.5149, 0.01, "Quest 387 Warden Thelwater X reconciled")
        assertNear(q.y, 0.6938, 0.01, "Quest 387 Warden Thelwater Y reconciled")
    elseif q.questID == 95161 and q.mapID == 1453 then
        foundQ95161 = true
        assertNear(q.x, 0.5631, 0.01, "Quest 95161 Matron Nightingale X reconciled")
        assertNear(q.y, 0.5399, 0.01, "Quest 95161 Matron Nightingale Y reconciled")
    end
end
for _, q in ipairs(_G.ForeverSuiteData.packs.class_quests.entries) do
    if q.questID == 94773 and q.mapID == 1453 then
        foundQ94773 = true
        assertNear(q.x, 0.4953, 0.01, "Quest 94773 Divine Grace X reconciled to Forever Cathedral")
        assertNear(q.y, 0.4460, 0.01, "Quest 94773 Divine Grace Y reconciled to Forever Cathedral")
    end
end
assert(foundQ387 and foundQ95161 and foundQ94773, "Reconciled Stormwind dungeon/class quests must be present")

------------------------------------------------------------------------
-- 4. WorldMapModel.CORE_POIS & ForeverSuite_Data curated packs synced to Forever 1.60.1
------------------------------------------------------------------------
local brdFound = false
for _, p in ipairs(ns.Domain.WorldMapModel.CORE_POIS) do
    if p.mapID == 1427 and string.find(p.name, "검은바위 나락", 1, true) then
        brdFound = true
        assertNear(p.x, 0.3480, 0.01, "CORE_POIS BRD entrance X matches Forever compiled DB")
        assertNear(p.y, 0.8530, 0.01, "CORE_POIS BRD entrance Y matches Forever compiled DB")
    end
end
assert(brdFound, "CORE_POIS BRD entry verified")

------------------------------------------------------------------------
-- 5. CharacterDockPanel: accepts AH neutral trainers & prefers faction capital when off-map
------------------------------------------------------------------------
local origClass = ns.Api.GameAdapters.GetPlayerClass
local origFac = ns.Api.GameAdapters.GetPlayerFaction
local origPos = ns.Api.GameAdapters.GetPlayerPosition
local origSetTarget = ns.Features.NavigationHud.SetTarget
local captured = nil
ns.Features.NavigationHud.SetTarget = function(_, mid, x, y, title)
    captured = { mapID = mid, x = x, y = y, title = title }
end

-- Off-map Alliance Mage in Westfall (1436, no Mage trainer) -> must route to Stormwind (1453), NOT Dun Morogh (1426)!
ns.Api.GameAdapters.GetPlayerClass = function() return "MAGE" end
ns.Api.GameAdapters.GetPlayerFaction = function() return "Alliance" end
ns.Api.GameAdapters.GetPlayerPosition = function() return { mapID = 1436, x = 0.50, y = 0.50 } end
local okM, recM = ns.Features.CharacterDockPanel:NavigateToNearestClassTrainer()
assertEq(okM, true, "Alliance Mage in Westfall finds trainer")
assertEq(recM.mapID, 1453, "Off-map Alliance Mage routes to Stormwind (1453) capital, not starting zone")

-- Neutral AH Druid trainer in Moonglade (1450) when player is in Moonglade -> must be accepted!
ns.Api.GameAdapters.GetPlayerClass = function() return "DRUID" end
ns.Api.GameAdapters.GetPlayerFaction = function() return "Horde" end
ns.Api.GameAdapters.GetPlayerPosition = function() return { mapID = 1450, x = 0.52, y = 0.40 } end
local okD, recD = ns.Features.CharacterDockPanel:NavigateToNearestClassTrainer()
assertEq(okD, true, "Horde Druid in Moonglade finds neutral AH trainer Loganaar")
assertEq(recD.mapID, 1450, "Same-map neutral AH Druid trainer selected in Moonglade (1450)")

-- Explicit Neutral player must only match Both/AH trainers (never Alliance/Horde-only trainers)
ns.Api.GameAdapters.GetPlayerClass = function() return "DRUID" end
ns.Api.GameAdapters.GetPlayerFaction = function() return "Neutral" end
ns.Api.GameAdapters.GetPlayerPosition = function() return { mapID = 1453, x = 0.50, y = 0.50 } end
local okN, recN = ns.Features.CharacterDockPanel:NavigateToNearestClassTrainer()
assertEq(okN, true, "Neutral Druid finds Both/AH trainer")
assertEq(recN.mapID, 1450, "Neutral Druid selects Moonglade (1450) Both/AH trainer instead of Alliance Stormwind trainer")

ns.Api.GameAdapters.GetPlayerClass = origClass
ns.Api.GameAdapters.GetPlayerFaction = origFac
ns.Api.GameAdapters.GetPlayerPosition = origPos
ns.Features.NavigationHud.SetTarget = origSetTarget

------------------------------------------------------------------------
-- 6. WorldMapOverlay: NPC preset raises POI cap above 10 & includes profession trainers in 'trainer' filter
------------------------------------------------------------------------
local WMO = ns.Features.WorldMapOverlay
local origFac2 = ns.Api.GameAdapters.GetPlayerFaction
ns.Api.GameAdapters.GetPlayerFaction = function() return "Alliance" end
WMO:SetPreset("npc")
WMO.activeCategory = "trainer"
WMO:InvalidatePinCache()
local swPins = WMO:BuildPinListForMap(1453)
assert(#swPins > 15, "Stormwind trainer filter must not truncate at 10 (got=" .. tostring(#swPins) .. ")")
local hasProfTrainerPin = false
for _, p in ipairs(swPins) do
    if string.find(p.label or "", "채광 상급자", 1, true) or string.find(p.label or "", "대장기술 상급자", 1, true) then
        hasProfTrainerPin = true
        break
    end
end
assert(hasProfTrainerPin, "WorldMap 'trainer' filter includes profession trainers alongside class trainers")
WMO:SetPreset("quest")
ns.Api.GameAdapters.GetPlayerFaction = origFac2

------------------------------------------------------------------------
-- 7. DbIntegrityAuditor catches invalid AreaTableIDs & nil mapID with coords fail-closed offline
------------------------------------------------------------------------
local okAudit, rep = ns.Features.DbIntegrityAuditor:RunLiveAudit({ loadPacks = true })
assertEq(okAudit, true, "DbIntegrityAuditor runs cleanly")
assertEq(rep.badMapIDs, 0, "All compiled packs have 0 invalid uiMapIDs")
assertEq(rep.badCoords, 0, "All compiled packs have 0 badCoords")

-- Inject synthetic bad AreaTableID and confirm fail-closed detection
local origEntries = _G.ForeverSuiteData.packs.bag_quest_items.entries
_G.ForeverSuiteData.packs.bag_quest_items.entries = { { itemID = 999999, mapID = 1519, x = 0.5, y = 0.5, title = "오염 테스트" } }
local _, badRep = ns.Features.DbIntegrityAuditor:RunLiveAudit({ loadPacks = false })
_G.ForeverSuiteData.packs.bag_quest_items.entries = origEntries
assertEq(badRep.badMapIDs, 1, "DbIntegrityAuditor flags injected AreaTableID 1519 as badMapID")
assertEq(badRep.ok, false, "DbIntegrityAuditor fails closed when badMapIDs > 0")

-- Inject synthetic coordinate-bearing row with mapID == nil and confirm fail-closed detection
_G.ForeverSuiteData.packs.bag_quest_items.entries = { { itemID = 999998, x = 0.5, y = 0.5, title = "mapID 누락 테스트" } }
local _, nilMapRep = ns.Features.DbIntegrityAuditor:RunLiveAudit({ loadPacks = false })
_G.ForeverSuiteData.packs.bag_quest_items.entries = origEntries
assertEq(nilMapRep.badMapIDs, 1, "DbIntegrityAuditor flags coordinate-bearing row with nil mapID")
assertEq(nilMapRep.ok, false, "DbIntegrityAuditor fails closed when coordinate-bearing row has nil mapID")

print("OK: 49_v694_trainer_coords_and_uimap_integrity")
