-- Test 33: WorldMap Level-Appropriate Quest Pin Filter, SSOT Green Range & Same-NPC Deduplication
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local WM = ns.Domain.WorldMapModel
local QTM = ns.Domain.QuestTrackerModel

-- 1. SSOT Classic green-range parity across all critical boundaries (Lv 5, 6, 54, 55, 59, 60)
for _, lv in ipairs({ 1, 5, 6, 9, 10, 19, 20, 39, 40, 54, 55, 57, 59, 60 }) do
    assertEq(WM.GetClassicGreenRange(lv), QTM.GetQuestGreenRange(lv), "WorldMapModel.GetClassicGreenRange matches QuestTrackerModel at Lv " .. tostring(lv))
end
assertEq(WM.IsQuestLevelAppropriate(47, 40, 57, { levelFilter = "available" }), true, "Lv 47 quest is green at Lv 57 (range 11) -> visible in available mode")
assertEq(WM.IsQuestLevelAppropriate(1, 1, 5, { levelFilter = "available" }), false, "Lv 1 quest is gray at Lv 5 (range 4) -> hidden in available mode")

-- 2. Pure Domain rule: IsQuestLevelAppropriate (leveling Lv 20 + nil/0 edge cases)
assertEq(WM.IsQuestLevelAppropriate(20, 15, 20, { levelFilter = "appropriate" }), true, "Exact level quest is appropriate")
assertEq(WM.IsQuestLevelAppropriate(15, 10, 20, { levelFilter = "appropriate" }), true, "-5 level quest is appropriate")
assertEq(WM.IsQuestLevelAppropriate(14, 10, 20, { levelFilter = "appropriate" }), false, "-6 level low quest hidden in appropriate mode")
assertEq(WM.IsQuestLevelAppropriate(23, 18, 20, { levelFilter = "appropriate" }), true, "+3 level quest is appropriate")
assertEq(WM.IsQuestLevelAppropriate(24, 18, 20, { levelFilter = "appropriate" }), false, "+4 level red quest hidden in appropriate mode")
assertEq(WM.IsQuestLevelAppropriate(22, 21, 20, { levelFilter = "appropriate" }), false, "minLevel > playerLevel unaccepted quest MUST be hidden")
assertEq(WM.IsQuestLevelAppropriate(10, 5, nil, { levelFilter = "appropriate" }), true, "Nil playerLevel fails open safely")
assertEq(WM.IsQuestLevelAppropriate(0, 0, 20, { levelFilter = "appropriate" }), true, "Unknown quest level 0 passes if minLevel ok")

-- 3. Max level 60 band (Lv 53..60 endgame visible, Lv 1..52 clutter hidden)
assertEq(WM.IsQuestLevelAppropriate(53, 50, 60, { levelFilter = "appropriate" }), true, "Lv 53 endgame quest visible at Lv 60")
assertEq(WM.IsQuestLevelAppropriate(60, 55, 60, { levelFilter = "appropriate" }), true, "Lv 60 quest visible at Lv 60")
assertEq(WM.IsQuestLevelAppropriate(52, 48, 60, { levelFilter = "appropriate" }), false, "Lv 52 quest hidden at Lv 60 in appropriate mode")
assertEq(WM.IsQuestLevelAppropriate(10, 5, 60, { levelFilter = "all" }), true, "All mode includes low-level quests")

-- 4. FilterQuestPins: level filtering + proximity sorting (unknown level last) + same-NPC coordinate deduplication
local samplePins = {
    { mapID = 1413, questID = 100, level = 0,  minLevel = 0,  faction = "Horde", x = 0.45, y = 0.45, npc = "미상NPC" },
    { mapID = 1413, questID = 101, level = 10, minLevel = 8,  faction = "Horde", x = 0.50, y = 0.50, npc = "저렙NPC" },
    { mapID = 1413, questID = 102, level = 22, minLevel = 16, faction = "Horde", x = 0.52, y = 0.52, npc = "적정NPC_A" },
    { mapID = 1413, questID = 103, level = 20, minLevel = 15, faction = "Horde", x = 0.52, y = 0.52, npc = "적정NPC_A" },
    { mapID = 1413, questID = 104, level = 21, minLevel = 21, faction = "Horde", x = 0.55, y = 0.55, npc = "미충족NPC" },
    { mapID = 1413, questID = 105, level = 26, minLevel = 18, faction = "Horde", x = 0.60, y = 0.60, npc = "고렙NPC" },
    { mapID = 1413, questID = 106, level = 18, minLevel = 14, faction = "Horde", x = 0.65, y = 0.65, npc = "적정NPC_B" },
}
local filtered = WM.FilterQuestPins(samplePins, 1413, {
    faction = "Horde",
    playerLevel = 20,
    levelFilter = "appropriate",
    dedupeCoords = true,
    limit = 20,
})
assertEq(#filtered, 3, "Only 3 deduplicated level-appropriate spots remain at Lv 20")
assertEq(filtered[1].questID, 103, "Closest-to-player-level quest (#103 Lv 20) sorted first")
assertEq(filtered[1].extraCount, 1, "Second quest at same coordinate (#102) collapsed into extraCount=1")
assertEq(filtered[2].questID, 106, "Second NPC quest (#106 Lv 18) sorted ahead of unknown-level quest")
assertEq(filtered[3].questID, 100, "Unknown-level quest (#100 Lv 0) sorted last (distance 999)")

-- 5. Default setting + live WorldMapOverlay integration WITHOUT manual InvalidatePinCache (proves cacheKey auto-invalidates!)
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter"), "appropriate", "worldMapQuestLevelFilter defaults to appropriate")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_MapPins")
local wmo = ns.Features.WorldMapOverlay
wmo:EnsureCard()
assert(wmo.questLvBtn ~= nil, "WorldMapOverlay exposes 1-click [적정퀘만] mode button")

local origGetLv = ns.Api.GameAdapters.GetPlayerLevel
local origGetFac = ns.Api.GameAdapters.GetPlayerFaction
ns.Api.GameAdapters.GetPlayerFaction = function() return "Horde" end

-- Lv 60 in Durotar -> 0 quest pins in appropriate mode
ns.Api.GameAdapters.GetPlayerLevel = function() return 60 end
local list60 = wmo:BuildPinListForMap(1411)
local qCnt60 = 0
for _, item in ipairs(list60) do
    if item.kind == "quest" then qCnt60 = qCnt60 + 1 end
end
assertEq(qCnt60, 0, "Lv 60 character sees 0 Durotar starter quest pins in appropriate mode")

-- Level changes to Lv 7 WITHOUT calling InvalidatePinCache() -> cacheKey MUST auto-miss and recompute!
ns.Api.GameAdapters.GetPlayerLevel = function() return 7 end
local list7 = wmo:BuildPinListForMap(1411)
local qPackById = {}
for _, qp in ipairs(_G.ForeverSuiteData.packs.map_quest_starts.entries) do
    if qp.mapID == 1411 then qPackById[qp.questID] = qp end
end
local qCnt7 = 0
for _, item in ipairs(list7) do
    if item.kind == "quest" then
        qCnt7 = qCnt7 + 1
        local raw = qPackById[item.questID]
        assert(raw ~= nil, "Returned quest pin exists in Durotar pack")
        assert((raw.minLevel or 0) <= 7, "Returned Durotar pin minLevel <= 7 (got=" .. tostring(raw.minLevel) .. ")")
        assert((raw.level or 0) >= 2 and (raw.level or 0) <= 10, "Returned Durotar pin level in [2..10] for Lv 7 (got=" .. tostring(raw.level) .. ")")
    end
end
assert(qCnt7 >= 1 and qCnt7 <= 20, "Lv 7 character sees appropriate Durotar quests (got=" .. tostring(qCnt7) .. ")")

-- Switching to 'all' reveals Durotar quests even at Lv 60 (again without manual InvalidatePinCache!)
ns.Api.ProfileStore:Set("ui", "worldMapQuestLevelFilter", "all")
ns.Api.GameAdapters.GetPlayerLevel = function() return 60 end
local list60All = wmo:BuildPinListForMap(1411)
local qCnt60All = 0
for _, item in ipairs(list60All) do
    if item.kind == "quest" then qCnt60All = qCnt60All + 1 end
end
assert(qCnt60All > 0, "Setting worldMapQuestLevelFilter='all' restores Durotar quest pins at Lv 60 automatically")

-- Collapse/expand visibility symmetry for questLvBtn
wmo:SetCollapsed(true)
assertEq(wmo.questLvBtn:IsShown(), false, "questLvBtn hides when WorldMapOverlay collapses")
wmo:SetCollapsed(false)
assertEq(wmo.questLvBtn:IsShown(), true, "questLvBtn shows when WorldMapOverlay expands")

-- Restore
ns.Api.ProfileStore:Set("ui", "worldMapQuestLevelFilter", "appropriate")
ns.Api.GameAdapters.GetPlayerLevel = origGetLv
ns.Api.GameAdapters.GetPlayerFaction = origGetFac
wmo:InvalidatePinCache()

print("OK: 33_worldmap_quest_level_filter")
