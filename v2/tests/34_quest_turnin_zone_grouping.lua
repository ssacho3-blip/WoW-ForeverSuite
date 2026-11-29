-- Test 34: Quest Tracker Zone-Mode Turn-In Relocation, Allowlist, B2 Consistency & O(1) Cache
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local QTM = ns.Domain.QuestTrackerModel
local QTV = ns.Features.QuestTrackerView

-- 1. Completed dungeon quest turning in at Orgrimmar (1454) appears under Orgrimmar group!
local quests = {
    { questID = 9101, title = "통곡의 동굴의 지도자들", zone = "통곡의 동굴", level = 22, isComplete = true, turnInMapID = 1454, turnInZone = "오그리마", turnInHint = "나랄렉스 보고", objectives = { { text = "군주 코브란 1/1", finished = true } } },
    { questID = 9102, title = "오그리마 성문 순찰", zone = "오그리마", level = 15, isComplete = false, mapID = 1454, objectives = { { text = "정찰 0/5", finished = false } } },
    { questID = 9103, title = "불모의 땅 사냥", zone = "불모의 땅", level = 18, isComplete = false, mapID = 1413, objectives = { { text = "초원사자 2/8", finished = false } } },
}

local snapAll = QTM.BuildSnapshot(quests, {
    groupMode = "zone",
    currentZone = "오그리마",
    currentMapID = 1454,
    currentZoneOnly = false,
})
assertEq(snapAll.groups[1].label, "오그리마", "Current zone (Orgrimmar) is top group")
assertEq(#snapAll.groups[1].quests, 2, "Orgrimmar group contains active Orgrimmar quest + completed turn-in quest")
assertEq(snapAll.groups[1].turnInCount, 1, "Orgrimmar group reports turnInCount=1")
assertEq(snapAll.groups[1].quests[1].quest.questID, 9101, "Completed turn-in quest sorts first inside its turn-in zone")
assertEq(snapAll.rows[1].rightText, "(2 · 완료 1)", "Zone header rightText highlights pending turn-in count")
assertEq(snapAll.rows[2].rightText, "완료 보고", "Relocated turn-in quest shows '완료 보고' badge")
assertEq(snapAll.rows[2].turnInRelocated, true, "Relocated turn-in quest marks turnInRelocated=true")
assert(string.find(snapAll.rows[3].text, "완료 보고 (나랄렉스 보고)", 1, true) ~= nil,
    "Relocated turn-in quest emits green turn-in hint line (got=" .. tostring(snapAll.rows[3].text) .. ")")

-- 2. B2 regression test: Player is in Barrens (1413), completed Barrens quest turns in at Orgrimmar (1454)
--    -> Orgrimmar group MUST NOT be marked as currentZone, and Barrens currentZoneOnly MUST NOT show Orgrimmar!
local barrensToOrg = {
    { questID = 9150, title = "불모의 땅 보고서", zone = "불모의 땅", mapID = 1413, level = 18, isComplete = true, turnInMapID = 1454, turnInZone = "오그리마", objectives = {} },
    { questID = 9151, title = "불모의 땅 사냥", zone = "불모의 땅", mapID = 1413, level = 18, isComplete = false, objectives = {} },
}
local snapInBarrens = QTM.BuildSnapshot(barrensToOrg, {
    groupMode = "zone",
    currentZone = "불모의 땅",
    currentMapID = 1413,
    currentZoneOnly = false,
})
assertEq(snapInBarrens.groups[1].label, "불모의 땅", "Player's actual current zone (Barrens) stays top group")
assertEq(snapInBarrens.groups[1].isCurrentZone, true, "Barrens group isCurrentZone=true")
assertEq(snapInBarrens.groups[2].label, "오그리마", "Relocated turn-in quest placed in Orgrimmar group")
assertEq(snapInBarrens.groups[2].isCurrentZone, false, "Orgrimmar group MUST NOT be marked isCurrentZone while player is in Barrens")

local snapBarrensOnly = QTM.BuildSnapshot(barrensToOrg, {
    groupMode = "zone",
    currentZone = "불모의 땅",
    currentMapID = 1413,
    currentZoneOnly = true,
})
assertEq(snapBarrensOnly.questCount, 1, "currentZoneOnly in Barrens shows only quest active in Barrens (not Orgrimmar turn-in)")
assertEq(snapBarrensOnly.groups[1].quests[1].quest.questID, 9151, "Active Barrens quest retained")

-- 3. currentZoneOnly=true in Orgrimmar MUST include completed quest turning in at Orgrimmar!
local snapCurOnly = QTM.BuildSnapshot(quests, {
    groupMode = "zone",
    currentZone = "오그리마",
    currentMapID = 1454,
    currentZoneOnly = true,
})
assertEq(snapCurOnly.questCount, 2, "currentZoneOnly=true keeps active Orgrimmar quest + completed turn-in quest for Orgrimmar")
assertEq(snapCurOnly.hiddenCount, 1, "Unrelated Barrens active quest hidden")

-- 4. Fallback via Blizzard localQuestIDs + whitespace-only zone normalization does NOT duplicate groups
local snapLocalFallback = QTM.BuildSnapshot({
    { questID = 9201, title = "비밀 보고서 전달", zone = "불모의 땅", level = 20, isComplete = true, objectives = {} },
    { questID = 9202, title = "공백 정규화 테스트", zone = "썬더블러프", level = 20, isComplete = true, turnInZone = "썬더 블러프", objectives = {} },
}, {
    groupMode = "zone",
    currentZone = "썬더 블러프",
    currentMapID = 1456,
    localQuestIDs = { [9201] = true },
    currentZoneOnly = false,
})
assertEq(snapLocalFallback.groups[1].label, "썬더 블러프", "Completed quest in localQuestIDs groups under currentZone")
assertEq(snapLocalFallback.rows[2].rightText, "완료 보고", "Local fallback relocated turn-in shows '완료 보고'")
local effZ, reloc = QTM.ResolveEffectiveZone({ questID = 9202, zone = "썬더블러프", turnInZone = "썬더 블러프", isComplete = true }, nil, "")
assertEq(reloc, false, "Whitespace-only difference between logZone and turnInZone is NOT relocated")
assertEq(effZ, "썬더블러프", "Whitespace-only match preserves canonical logZone")

-- 5. Level mode preserves plain header rightText without zone turn-in suffix
local snapLevel = QTM.BuildSnapshot(quests, { groupMode = "level", currentZone = "오그리마", currentMapID = 1454 })
assertEq(snapLevel.rows[1].rightText, "(2)", "Level mode header uses plain count '(2)'")

-- 6. B1 allowlist + M2 O(1) cache in QuestTrackerView:EnrichCompletedTurnInZones
QTV:ClearTurnInCache()
local resolveCalls = {}
local origResolve = ns.Api.GameAdapters.ResolveQuestWaypoint
local origMapName = ns.Api.GameAdapters.GetMapName
ns.Api.GameAdapters.ResolveQuestWaypoint = function(qid)
    resolveCalls[qid] = (resolveCalls[qid] or 0) + 1
    if qid == 9301 then return { mapID = 1454, x = 0.5, y = 0.5, isComplete = true, waypointText = "스랄에게 보고", source = "blizz_waypoint" } end
    if qid == 9302 then return { mapID = 1411, x = 0.4, y = 0.4, isComplete = true, waypointText = "시작NPC", source = "fs_pack_map_quest_starts" } end
    if qid == 9304 then return { mapID = 1457, x = 0.3, y = 0.3, isComplete = true, waypointText = "직업시작", source = "fs_pack_class_quests" } end
    if qid == 9305 then return { mapID = 1413, x = 0.4, y = 0.4, isComplete = true, waypointText = "던전시작", source = "fs_pack_dungeon_quests" } end
    return nil
end
ns.Api.GameAdapters.GetMapName = function(mid)
    if mid == 1454 then return "오그리마" end
    if mid == 1411 then return "듀로타" end
    if mid == 1457 then return "다르나서스" end
    if mid == 1413 then return "불모의 땅" end
    return nil
end

local function makeLiveBatch()
    return {
        { questID = 9301, title = "완료 퀘스트", zone = "불모의 땅", isComplete = true },
        { questID = 9302, title = "시작팩 제외", zone = "불모의 땅", isComplete = true },
        { questID = 9303, title = "미완료 퀘스트", zone = "불모의 땅", isComplete = false },
        { questID = 9304, title = "직업팩 시작NPC 제외", zone = "달의 숲", isComplete = true },
        { questID = 9305, title = "던전팩 시작NPC 제외", zone = "통곡의 동굴", isComplete = true },
    }
end

local batch1 = makeLiveBatch()
QTV:EnrichCompletedTurnInZones(batch1)
assertEq(batch1[1].turnInZone, "오그리마", "Trusted blizz_waypoint resolves turnInZone")
assertEq(batch1[1].turnInHint, "스랄에게 보고", "Trusted blizz_waypoint preserves turnInHint")
assertEq(batch1[2].turnInZone, nil, "B1: rejects fs_pack_map_quest_starts")
assertEq(batch1[3].turnInZone, nil, "Skips incomplete quests")
assertEq(batch1[4].turnInZone, nil, "B1: rejects fs_pack_class_quests")
assertEq(batch1[5].turnInZone, nil, "B1: rejects fs_pack_dungeon_quests")

-- Second refresh with fresh quest tables MUST hit O(1) cache (zero repeat ResolveQuestWaypoint calls!)
local batch2 = makeLiveBatch()
QTV:EnrichCompletedTurnInZones(batch2)
assertEq(batch2[1].turnInZone, "오그리마", "Second refresh retrieves turnInZone from O(1) cache")
assertEq(resolveCalls[9301], 1, "M2: ResolveQuestWaypoint called exactly ONCE for cached questID 9301")
assertEq(resolveCalls[9302], 1, "M2: Negative result cached so unresolved questID 9302 is not re-scanned")

QTV:ClearTurnInCache()
ns.Api.GameAdapters.ResolveQuestWaypoint = origResolve
ns.Api.GameAdapters.GetMapName = origMapName

print("OK: 34_quest_turnin_zone_grouping")
