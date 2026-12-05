-- Test 52: ForeverSuite v6.9.7 Gnomeregan & Global Chain Quest Coordinates, Turn-In Routing, and Faction Step Filtering
-- Covers:
--   1. DungeonBrowserModel.FilterStepsForDungeon faction isolation (Alliance never sees Horde Orgrimmar #2841),
--      exclusiveCsv deduplication (4601..4606 vs 2951..2953), and topological prerequisite ordering (#2926 before #2962, cycle-safe).
--   2. Map.ResolveQuestWaypoint turn-in priority for completed chain/breadcrumb quests (#2923, #2927, #2842, #2947)
--      while skipping kind="turnin" rows when incomplete.
--   3. QuestTrackerView:EnrichCompletedTurnInZones trusts fs_pack_dungeon_turnin and LookupLoadedDialogueRoute kind="turnin".
--   4. DungeonBrowserPage steps tab shows faction bar, enforces faction isolation, and routes ready-to-turn-in rows to turninMapID.
--   5. Compiled LoD packs verify Gnomeregan #2922/#2926/#2928 Forever 1.60.1 coords + turn-ins & class quests #26/#27 side parity.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local function assertNear(actual, expected, tol, msg)
    assert(type(actual) == "number" and math.abs(actual - expected) <= (tol or 0.005),
        (msg or "assertNear failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. DungeonBrowserModel.FilterStepsForDungeon: Faction + Exclusive Dedupe + Chain Sort
------------------------------------------------------------------------
do
    local M = ns.Domain.DungeonBrowserModel
    local gnomer = { id = "gnomer", title = "놈리건" }
    local steps = {
        { questID = 2841, dungeon = "놈리건", faction = "Horde", questLevel = 35, title = "기술 전쟁", mapID = 1454, x = 0.7599, y = 0.2541 },
        { questID = 2949, dungeon = "놈리건", faction = "Horde", questLevel = 34, title = "반지의 귀환", requiresCsv = "2945" },
        { questID = 2962, dungeon = "놈리건", faction = "Alliance", questLevel = 30, title = "유일한 치료법", requiresCsv = "2926", mapID = 1426, x = 0.4589, y = 0.4939 },
        { questID = 2926, dungeon = "놈리건", faction = "Alliance", questLevel = 27, title = "폐기물 수집", mapID = 1426, x = 0.4589, y = 0.4939 },
        { questID = 2928, dungeon = "놈리건", faction = "Alliance", questLevel = 30, title = "회전천공식 발굴기", mapID = 1453, x = 0.6263, y = 0.3411 },
        { questID = 2951, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "삐까뻔쩍세척기 5200!", exclusiveCsv = "4601,4602" },
        { questID = 4601, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "삐까뻔쩍세척기 5200!", exclusiveCsv = "2951,4602" },
        { questID = 4602, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "삐까뻔쩍세척기 5200!", exclusiveCsv = "2951,4601" },
        { questID = 2999, dungeon = "놈리건", faction = "", questLevel = 30, title = "진영 미지정 단계" },
    }

    local allyRows = M.FilterStepsForDungeon(steps, gnomer, {}, {}, "Alliance")
    local ids, pos = {}, {}
    for i, r in ipairs(allyRows) do
        ids[r.step.questID] = true
        pos[r.step.questID] = i
    end
    assertEq(ids[2841], nil, "Alliance must NOT see Horde #2841 (Orgrimmar)")
    assertEq(ids[2949], nil, "Alliance must NOT see Horde #2949")
    assertEq(ids[2926], true, "Alliance must see #2926")
    assertEq(ids[2962], true, "Alliance must see #2962")
    assertEq(ids[2928], true, "Alliance must see #2928")
    assertEq(ids[2951], true, "Canonical #2951 must be kept")
    assertEq(ids[4601], nil, "Duplicate exclusive variant #4601 must be suppressed when #2951 present")
    assertEq(ids[4602], nil, "Duplicate exclusive variant #4602 must be suppressed when #2951 present")
    assertEq(ids[2999], true, "Unknown/empty faction step fails open")
    assert(pos[2926] < pos[2962], "Prerequisite #2926 must sort strictly before dependent #2962")

    -- If player actually completed variant #4601, keep #4601 and suppress #2951/#4602
    local allyComp4601 = M.FilterStepsForDungeon(steps, gnomer, {}, { [4601] = true }, "Alliance")
    local ids4601 = {}
    for _, r in ipairs(allyComp4601) do ids4601[r.step.questID] = true end
    assertEq(ids4601[4601], true, "Completed exclusive variant #4601 must be preserved")
    assertEq(ids4601[2951], nil, "Uncompleted #2951 suppressed when exclusive variant #4601 is completed")

    -- Horde filter must exclude Alliance steps
    local hordeRows = M.FilterStepsForDungeon(steps, gnomer, {}, {}, "Horde")
    local hIds = {}
    for _, r in ipairs(hordeRows) do hIds[r.step.questID] = true end
    assertEq(hIds[2841], true, "Horde must see #2841")
    assertEq(hIds[2926], nil, "Horde must NOT see Alliance #2926")
    assertEq(hIds[2928], nil, "Horde must NOT see Alliance #2928")

    -- Cycle safety in requiresCsv must terminate deterministically (input-order independent: 9001 before 9002)
    local cyclic1 = {
        { questID = 9001, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "A", requiresCsv = "9002" },
        { questID = 9002, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "B", requiresCsv = "9001" },
    }
    local cyclic2 = { cyclic1[2], cyclic1[1] }
    local cycOut1 = M.FilterStepsForDungeon(cyclic1, gnomer, {}, {}, "All")
    local cycOut2 = M.FilterStepsForDungeon(cyclic2, gnomer, {}, {}, "All")
    assertEq(#cycOut1, 2, "Cycle in requiresCsv must terminate safely and keep both steps")
    assertEq(cycOut1[1].step.questID, 9001, "Deterministic cycle order #1")
    assertEq(cycOut2[1].step.questID, 9001, "Cycle order must be input-order independent")

    -- Symmetric one-sided exclusiveCsv + 3-quest chain (100 conflicts 200, 200 conflicts 300 -> 100 & 300 kept, 200 suppressed!)
    local exclChain = {
        { questID = 100, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "Q100" },
        { questID = 200, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "Q200", exclusiveCsv = "100,300" },
        { questID = 300, dungeon = "놈리건", faction = "Both", questLevel = 30, title = "Q300" },
    }
    local exOut = M.FilterStepsForDungeon(exclChain, gnomer, {}, {}, "All")
    local exIds = {}
    for _, r in ipairs(exOut) do exIds[r.step.questID] = true end
    assertEq(exIds[100], true, "Symmetric exclusive: lower-ID 100 kept even when only 200 declares exclusiveCsv")
    assertEq(exIds[200], nil, "Symmetric exclusive: 200 suppressed by 100")
    assertEq(exIds[300], true, "3-quest exclusive: compatible 300 must NOT be suppressed by suppressed 200")
end

------------------------------------------------------------------------
-- 2. ResolveQuestWaypoint + QuestTrackerView Turn-In Routing for Chain Quests
------------------------------------------------------------------------
do
    local prevPacks = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    _G.ForeverSuiteData = _G.ForeverSuiteData or {}
    _G.ForeverSuiteData.packs = {
        quest_routes = {
            entries = {
                { kind = "turnin", questID = 2923, mapID = 1455, x = 0.6940, y = 0.5040, title = "수석땜장이 오버스파크" },
                { kind = "turnin", questID = 2842, mapID = 1434, x = 0.2760, y = 0.7748, title = "무법항 스쿠티" },
            },
        },
        dungeon_quests = {
            entries = {
                {
                    dungeonKey = "gnomer", dungeonName = "놈리건", faction = "Horde",
                    questID = 2842, title = "선임기술자 스쿠티",
                    mapID = 1454, x = 0.7549, y = 0.2536, npc = "오그리마 소빅",
                    turninMapID = 1434, turninX = 0.2760, turninY = 0.7748, turninNpc = "무법항 스쿠티",
                },
            },
        },
        dungeon_steps = {
            entries = {
                {
                    dungeon = "놈리건", faction = "Alliance",
                    questID = 2947, title = "반지의 귀환",
                    turninMapID = 1455, turninX = 0.3600, turninY = 0.0340, turninNpc = "탈바쉬 델 키젤",
                },
            },
        },
        map_quest_starts = {
            entries = {
                { questID = 2923, mapID = 1453, x = 0.5105, y = 0.4839, npc = "수사 세르노", title = "수석땜장이 오버스파크" },
                { questID = 2842, mapID = 1454, x = 0.7549, y = 0.2536, npc = "소빅", title = "선임기술자 스쿠티" },
            },
        },
    }

    -- Temporarily stub C_QuestLog.IsComplete to control ready-for-turn-in state
    local origIsComplete = C_QuestLog and C_QuestLog.IsComplete
    local origGetNextWp = C_QuestLog and C_QuestLog.GetNextWaypoint
    local origGetQuestsOnMap = C_QuestLog and C_QuestLog.GetQuestsOnMap
    local origGetNextWpMap = C_QuestLog and C_QuestLog.GetNextWaypointForMap
    local origQuestPOI = _G.QuestPOIGetIconInfo
    local completeFlags = { [2923] = true, [2842] = true, [2947] = true }
    if C_QuestLog then
        C_QuestLog.IsComplete = function(qid) return completeFlags[qid] == true end
        C_QuestLog.GetNextWaypoint = function() return nil end
        C_QuestLog.GetNextWaypointForMap = function() return nil end
        C_QuestLog.GetQuestsOnMap = function() return nil end
    end
    _G.QuestPOIGetIconInfo = nil

    -- Completed breadcrumb #2923 must route to Ironforge (1455), NOT start Stormwind (1453)
    local wp2923 = ns.Api.GameAdapters.ResolveQuestWaypoint(2923, false)
    assert(wp2923 ~= nil, "Resolved waypoint for completed #2923 must exist")
    assertEq(wp2923.mapID, 1455, "Completed #2923 must route to Ironforge (1455), not Stormwind (1453)")
    assertNear(wp2923.x, 0.6940, 0.01, "Completed #2923 turnin X")
    assertEq(wp2923.source, "fs_pack_dungeon_turnin", "Completed #2923 uses trusted turnin source")

    -- Completed #2842 must route to Booty Bay (1434), NOT start Orgrimmar (1454)
    local wp2842 = ns.Api.GameAdapters.ResolveQuestWaypoint(2842, false)
    assert(wp2842 ~= nil, "Resolved waypoint for completed #2842 must exist")
    assertEq(wp2842.mapID, 1434, "Completed #2842 must route to Booty Bay (1434), not Orgrimmar (1454)")
    assertNear(wp2842.x, 0.2760, 0.01, "Completed #2842 turnin X")

    -- Completed #2947 (dungeon_steps turnin) must route to Ironforge Talvash (1455)
    local wp2947 = ns.Api.GameAdapters.ResolveQuestWaypoint(2947, false)
    assert(wp2947 ~= nil, "Resolved waypoint for completed #2947 must exist")
    assertEq(wp2947.mapID, 1455, "Completed #2947 must route to Ironforge (1455)")
    assertEq(wp2947.source, "fs_pack_dungeon_turnin", "Completed #2947 uses trusted turnin source")

    -- Incomplete #2842 must NOT use kind="turnin"; falls back to Start/Dungeon Orgrimmar (1454)
    completeFlags[2842] = false
    local wp2842Inc = ns.Api.GameAdapters.ResolveQuestWaypoint(2842, false)
    assert(wp2842Inc ~= nil, "Incomplete #2842 must resolve")
    assertEq(wp2842Inc.mapID, 1454, "Incomplete #2842 must skip kind=turnin and resolve start map (1454)")

    -- Completed quest with ONLY a start entry (no verified turn-in) must fail-closed (return nil, never redirect back to start!)
    _G.ForeverSuiteData.packs.map_quest_starts.entries[#_G.ForeverSuiteData.packs.map_quest_starts.entries + 1] = {
        questID = 99988, mapID = 1453, x = 0.5, y = 0.5, npc = "시작 전용 NPC", title = "시작 전용",
    }
    completeFlags[99988] = true
    assertEq(ns.Api.GameAdapters.ResolveQuestWaypoint(99988, false), nil, "Completed quest with no verified turnin must fail-closed (nil)")

    -- Incomplete quest must skip kind="dialogue" finish routes too
    _G.ForeverSuiteData.packs.quest_routes.entries[#_G.ForeverSuiteData.packs.quest_routes.entries + 1] = {
        kind = "dialogue", questID = 99987, mapID = 1455, x = 0.6, y = 0.5, title = "완료 대화 NPC",
    }
    completeFlags[99987] = false
    assertEq(ns.Api.GameAdapters.ResolveQuestWaypoint(99987, false), nil, "Incomplete quest must skip kind=dialogue finish route")

    -- QuestTrackerView:EnrichCompletedTurnInZones must trust fs_pack_dungeon_turnin
    local qt = ns.Features.QuestTrackerView
    qt:ClearTurnInCache(false)
    local enriched = qt:EnrichCompletedTurnInZones({
        { questID = 2923, title = "수석땜장이 오버스파크", isComplete = true },
    })
    assertEq(enriched[1].turnInMapID, 1455, "QuestTrackerView must enrich completed #2923 with Ironforge (1455)")

    -- Restore stubs & packs
    if C_QuestLog then
        C_QuestLog.IsComplete = origIsComplete
        C_QuestLog.GetNextWaypoint = origGetNextWp
        C_QuestLog.GetNextWaypointForMap = origGetNextWpMap
        C_QuestLog.GetQuestsOnMap = origGetQuestsOnMap
    end
    _G.QuestPOIGetIconInfo = origQuestPOI
    _G.ForeverSuiteData.packs = prevPacks
end

------------------------------------------------------------------------
-- 3. Compiled LoD Pack Integrity Spot-Check (Gnomeregan + Class Quests #26/#27)
------------------------------------------------------------------------
do
    local function loadPackFile(path)
        local fn, err = loadfile(path)
        if not fn then return false, err end
        fn("ForeverSuite_Test", {})
        return true
    end
    -- Load compiled Gnomeregan & Atlas shards if present relative to repo root
    local okDQ = loadPackFile("v2/ForeverSuite_Data_Dungeon/Pack_dungeon_quests_01.lua")
    local okDS = loadPackFile("v2/ForeverSuite_Data_Dungeon/Pack_dungeon_steps_01.lua")
    local okQR = loadPackFile("v2/ForeverSuite_Data_QuestExtra/Pack_quest_routes_02.lua")
    local okCQ = loadPackFile("v2/ForeverSuite_Data_Atlas/Pack_class_quests_01.lua")
    if okDQ and okDS and okQR and okCQ then
        local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs or {}
        local dqById, dsById, qrTurninById, cqById = {}, {}, {}, {}
        for _, e in ipairs((packs.dungeon_quests and packs.dungeon_quests.entries) or {}) do
            if type(e) == "table" and e.dungeonKey == "gnomer" then dqById[e.questID] = e end
        end
        for _, e in ipairs((packs.dungeon_steps and packs.dungeon_steps.entries) or {}) do
            if type(e) == "table" then dsById[e.questID] = e end
        end
        for _, e in ipairs((packs.quest_routes and packs.quest_routes.entries) or {}) do
            if type(e) == "table" and e.kind == "turnin" then qrTurninById[e.questID] = e end
        end
        for _, e in ipairs((packs.class_quests and packs.class_quests.entries) or {}) do
            if type(e) == "table" then cqById[e.questID] = e end
        end

        assert(dqById[2922] and dqById[2922].mapID == 1455, "Compiled Gnomeregan #2922 must have Ironforge mapID=1455")
        assert(dqById[2926] and dqById[2926].mapID == 1426, "Compiled Gnomeregan #2926 must exist with Dun Morogh mapID=1426")
        assert(dqById[2928] and dqById[2928].mapID == 1453, "Compiled Gnomeregan #2928 must have Stormwind mapID=1453")
        assertNear(dqById[2928].x, 0.6263, 0.005, "Compiled Gnomeregan #2928 Forever Stormwind X")
        assertNear(dqById[2928].y, 0.3411, 0.005, "Compiled Gnomeregan #2928 Forever Stormwind Y")

        assert(dsById[2928] and dsById[2928].mapID == 1453, "Compiled Gnomeregan step #2928 must have Forever Stormwind mapID=1453")
        assert(dsById[2922] and dsById[2922].dungeon == "놈리건", "Compiled Gnomeregan step #2922 must carry dungeon='놈리건'")
        assert(dsById[2951] and type(dsById[2951].exclusiveCsv) == "string" and dsById[2951].exclusiveCsv ~= "", "Step #2951 must export exclusiveCsv")

        assert(qrTurninById[2923] and qrTurninById[2923].mapID == 1455, "Compiled turnin route #2923 must point to Ironforge (1455)")
        assert(qrTurninById[2927] and qrTurninById[2927].mapID == 1426, "Compiled turnin route #2927 must point to Dun Morogh (1426)")
        assert(qrTurninById[2842] and qrTurninById[2842].mapID == 1434, "Compiled turnin route #2842 must point to Booty Bay (1434)")
        assert(qrTurninById[2947] and qrTurninById[2947].mapID == 1455, "Compiled turnin route #2947 must point to Ironforge (1455)")

        assert(cqById[26] and cqById[26].side == 1 and cqById[26].mapID == 1457, "Class quest #26 (Alliance, Darnassus -> #29) must be Alliance side=1 at 1457")
        assert(cqById[27] and cqById[27].side == 2 and cqById[27].mapID == 1456, "Class quest #27 (Horde, Thunder Bluff -> #28) must be Horde side=2 at 1456")
        assert(cqById[5641] and cqById[5641].mapID == 1455, "Class quest #5641 (Chastise) must reconcile to Forever Ironforge (1455)")
        assert(cqById[5645] and cqById[5645].mapID == 1453, "Class quest #5645 (Chastise) must reconcile to Forever Stormwind (1453)")
        assert(cqById[5646] and cqById[5646].mapID == 1454 and cqById[5646].title == "어둠의 희생", "Class quest #5646 must have Forever title '어둠의 희생' at Orgrimmar (1454)")
        assert(cqById[5923] and cqById[5923].mapID == 1457, "Class quest #5923 (Heeding the Call) must reconcile to Forever Darnassus (1457)")
        assert(cqById[5925] and cqById[5925].mapID == 1438, "Class quest #5925 (Heeding the Call) must reconcile to Forever Teldrassil (1438)")

        -- Verify 0 cross-map contradictions between compiled class_quests and Forever map_quest_starts
        local mqById = {}
        for _, e in ipairs((packs.map_quest_starts and packs.map_quest_starts.entries) or {}) do
            if type(e) == "table" and type(e.questID) == "number" and type(e.mapID) == "number" then
                mqById[e.questID] = mqById[e.questID] or {}
                mqById[e.questID][e.mapID] = true
            end
        end
        local cqMapContradictions = 0
        for qid, row in pairs(cqById) do
            if type(row.mapID) == "number" and mqById[qid] and not mqById[qid][row.mapID] then
                cqMapContradictions = cqMapContradictions + 1
            end
        end
        assertEq(cqMapContradictions, 0, "Zero cross-map contradictions allowed between class_quests and map_quest_starts")
    end
end

------------------------------------------------------------------------
-- 4. DungeonBrowserPage Steps & Quests Tab Click/Faction/Turn-In Guard
------------------------------------------------------------------------
do
    local hub = ns.UI.CommandHub
    local win = hub:EnsureWindow()
    win:Show()
    hub:SelectPage("dungeons")
    local dbp = ns.Features.DungeonBrowserPage
    local nav = ns.Features.NavigationHud
    nav:Clear()

    local prevPacks = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    _G.ForeverSuiteData = _G.ForeverSuiteData or {}
    _G.ForeverSuiteData.packs = {
        dungeons = { entries = { { id = "gnomer", title = "놈리건", instance = 90, mapID = 1426, x = 0.24, y = 0.40 } } },
        dungeon_quests = {
            entries = {
                { dungeonKey = "gnomer", dungeonName = "놈리건", faction = "Alliance", questID = 2904, title = "곤경에 빠진 케르노비", inside = true, turninMapID = 1434, turninX = 0.2760, turninY = 0.7748, turninNpc = "스쿠티" },
                { dungeonKey = "gnomer", dungeonName = "놈리건", faction = "Alliance", questID = 2928, title = "회전천공식 발굴기", mapID = 1453, x = 0.6263, y = 0.3411, npc = "소리없는 쇼니", turninMapID = 1453, turninX = 0.6263, turninY = 0.3411 },
                { dungeonKey = "gnomer", dungeonName = "놈리건", faction = "Horde", questID = 2841, title = "기술 전쟁", mapID = 1454, x = 0.7599, y = 0.2541, npc = "노그" },
            },
        },
        dungeon_steps = {
            entries = {
                { dungeon = "놈리건", faction = "Horde", questID = 2841, questLevel = 35, title = "기술 전쟁", giver = "노그", mapID = 1454, x = 0.7599, y = 0.2541 },
                { dungeon = "놈리건", faction = "Alliance", questID = 2904, questLevel = 30, title = "곤경에 빠진 케르노비", giver = "케르노비", turninMapID = 1434, turninX = 0.2760, turninY = 0.7748, turninNpc = "스쿠티" },
                { dungeon = "놈리건", faction = "Alliance", questID = 2928, questLevel = 30, title = "회전천공식 발굴기", giver = "소리없는 쇼니", mapID = 1453, x = 0.6263, y = 0.3411 },
            },
        },
    }

    local origIsReady = ns.Api.GameAdapters.IsQuestReadyForTurnIn
    local readyMap = {}
    ns.Api.GameAdapters.IsQuestReadyForTurnIn = function(qid) return readyMap[qid] == true end

    dbp.selectedDungeon = _G.ForeverSuiteData.packs.dungeons.entries[1]
    dbp.questFaction = "Alliance"
    dbp.activeTab = "steps"
    dbp:RenderRight()

    assertEq(dbp.questFactionBar:IsShown(), true, "Steps tab must show questFactionBar")
    -- Alliance steps tab must NOT include Horde #2841 ("기술 전쟁"); only #2904 and #2928
    local stepRowsShown = 0
    for i = 1, 5 do
        local r = dbp.rightRows[i]
        if r and r:IsShown() and type(r._onActivate) == "function" then
            stepRowsShown = stepRowsShown + 1
        end
    end
    assertEq(stepRowsShown, 2, "Alliance steps tab shows exactly 2 Alliance steps (0 Horde leak)")

    -- Clicking unaccepted indoor #2904 must NOT route to turninMapID (1434 Booty Bay)!
    dbp.rightRows[1]._onActivate()
    assertEq(nav.target, nil, "Unaccepted indoor #2904 must NOT set turn-in waypoint before readyTurnIn")

    -- Once #2904 IS ready to turn in, clicking it MUST route to Booty Bay (1434)!
    readyMap[2904] = true
    dbp:RenderRight()
    dbp.rightRows[1]._onActivate()
    assert(nav.target ~= nil and nav.target.mapID == 1434, "Ready-to-turn-in #2904 MUST route to turninMapID (1434)")

    -- Clicking #2928 (start coords) must route to Forever Stormwind (1453, 0.6263, 0.3411)
    dbp.rightRows[2]._onActivate()
    assert(nav.target ~= nil and nav.target.mapID == 1453, "Clicking #2928 must route to Stormwind (1453)")
    assertNear(nav.target.x, 0.6263, 0.005, "#2928 nav target X")
    assertNear(nav.target.y, 0.3411, 0.005, "#2928 nav target Y")

    -- Also verify quests tab unaccepted indoor #2904 guard
    nav:Clear()
    readyMap[2904] = false
    dbp.activeTab = "quests"
    dbp:RenderRight()
    dbp.rightRows[1]._onActivate()
    assertEq(nav.target, nil, "Quests tab unaccepted indoor #2904 must NOT route to turn-in")

    nav:Clear()
    ns.Api.GameAdapters.IsQuestReadyForTurnIn = origIsReady
    _G.ForeverSuiteData.packs = prevPacks
    win:Hide()
end

------------------------------------------------------------------------
-- 5. AutoGreeting: Paladin Retribution Aura / Passive Auras / Totems
--    Must NEVER Spam Thank-You Messages on Range Toggle or Duration==0
------------------------------------------------------------------------
do
    local AGM = ns.Domain.AutoGreetingModel
    local ag = ns.Features.AutoGreetingModule
    local origNow = _G.__FS_MOCK.now
    local origInGroup = _G.__FS_MOCK.inGroup
    local origInRaid = _G.__FS_MOCK.inRaid
    local origUnitNames = _G.__FS_MOCK.unitNames
    local origAuraList = _G.__FS_MOCK.auraList
    local origSentChats = _G.__FS_MOCK.sentChats
    local origSentEmotes = _G.__FS_MOCK.sentEmotes

    -- Pure Domain built-in passive aura / totem exclusion checks
    assertEq(AGM.IsBuffExcluded("응보의 오라", ""), true, "Paladin Retribution Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("기원의 오라", ""), true, "Paladin Devotion Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("집중의 오라", ""), true, "Paladin Concentration Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("화염 저항의 오라", ""), true, "Paladin Resistance Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("정조준 오라", ""), true, "Hunter Trueshot Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("대지력 토템", ""), true, "Shaman totem buff must be excluded by default")
    assertEq(AGM.IsBuffExcluded("피의 서약", ""), true, "Warlock Blood Pact must be excluded by default")
    assertEq(AGM.IsBuffExcluded("무리의 우두머리", ""), true, "Druid Leader of the Pack must be excluded by default")
    assertEq(AGM.IsBuffExcluded("Retribution Aura", ""), true, "English Retribution Aura must be excluded by default")
    assertEq(AGM.IsBuffExcluded("힘의 축복", ""), false, "Paladin Blessing of Might must remain allowed")
    assertEq(AGM.IsBuffExcluded("신의 권능: 인내", ""), false, "Priest Fortitude must remain allowed")
    assertEq(AGM.IsBuffExcluded("가시 3등급", "가시, 수중 호흡"), true, "Custom CSV exclusion still matches")

    -- Runtime UNIT_AURA simulation: Paladin moving in/out of 30yd range with 응보의 오라 (duration=0)
    ns.Api.ProfileStore:Set("social", "autoThankBuff", true)
    ag.state.cooldowns = {}
    ag.state.aurasPrimed = true
    ag.state.rosterSynced = true
    ag.state.knownMembers = { ["영웅"] = true, ["빛성기사"] = true }
    ag.state.seenAuras = {}
    _G.__FS_MOCK.now = 9000
    _G.__FS_MOCK.inGroup = true
    _G.__FS_MOCK.inRaid = false
    _G.__FS_MOCK.unitNames = { player = "영웅", party1 = "빛성기사" }
    _G.__FS_MOCK.sentChats = {}
    _G.__FS_MOCK.sentEmotes = {}

    -- Step 1: Receive Retribution Aura (duration=0, expirationTime=0) -> 0 messages
    _G.__FS_MOCK.auraList = {
        { spellId = 7294, name = "응보의 오라", sourceUnit = "party1", duration = 0, expirationTime = 0 },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 0, "Retribution Aura (duration=0) must send 0 chats")
    assertEq(#_G.__FS_MOCK.sentEmotes, 0, "Retribution Aura (duration=0) must send 0 emotes")

    -- Step 2: Paladin walks >30yd away (aura drops), then returns 70s later (>60s cooldown) -> still 0 messages!
    _G.__FS_MOCK.now = 9030
    _G.__FS_MOCK.auraList = {}
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    _G.__FS_MOCK.now = 9100
    _G.__FS_MOCK.auraList = {
        { spellId = 7294, name = "응보의 오라", sourceUnit = "party1", duration = 0, expirationTime = 0 },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 0, "Retribution Aura range re-entry after >60s must send 0 chats")

    -- Step 3: Fail-Closed on zero/secret/missing duration, secret/missing/infinite expirationTime,
    --         secret isFromPlayerOrPlayerPet, and non-player / nil / unavailable UnitIsPlayer
    _G.__FS_MOCK.now = 9200
    _G.__FS_MOCK.unitIsPlayerFlags = { npc1 = false, unknown1 = nil }
    _G.__FS_MOCK.unitNames = { player = "영웅", party1 = "빛성기사", npc1 = "수호병", unknown1 = "미확인" }
    _G.__FS_MOCK.auraList = {
        { spellId = 99991, name = "알수없는 패시브", sourceUnit = "party1", duration = 0, expirationTime = 0 },
        { spellId = 99992, name = "비밀지속 버프", sourceUnit = "party1", duration = FS_MakeSecret("dur", "number"), expirationTime = 9500 },
        { spellId = 99993, name = "무지속 버프", sourceUnit = "party1" },
        { spellId = 99994, name = "비밀만료 버프", sourceUnit = "party1", duration = 300, expirationTime = FS_MakeSecret("exp", "number") },
        { spellId = 99995, name = "누락만료 버프", sourceUnit = "party1", duration = 300 },
        { spellId = 99996, name = "무한만료 버프", sourceUnit = "party1", duration = 300, expirationTime = math.huge },
        { spellId = 99997, name = "비밀출처 버프", sourceUnit = "party1", duration = 300, expirationTime = 9500, isFromPlayerOrPlayerPet = FS_MakeSecret("self", "boolean") },
        { spellId = 99998, name = "NPC 버프", sourceUnit = "npc1", duration = 300, expirationTime = 9500 },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 0, "Zero/secret/missing/infinite duration/expiry, secret origin, and NPC caster must fail closed with 0 chats")
    _G.__FS_MOCK.unitIsPlayerFlags = nil

    -- Also verify missing _G.UnitIsPlayer fails closed (0 chats)
    local savedUnitIsPlayer = _G.UnitIsPlayer
    _G.UnitIsPlayer = nil
    _G.__FS_MOCK.now = 9250
    _G.__FS_MOCK.auraList = {
        { spellId = 99999, name = "검증불가 버프", sourceUnit = "party1", duration = 300, expirationTime = 9550 },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 0, "Missing UnitIsPlayer API must fail closed with 0 chats")
    _G.UnitIsPlayer = savedUnitIsPlayer

    -- Step 4: True slot-order exclusion test:
    --         Slot 1 has an otherwise-eligible timed buff (300s, valid expiry, player caster) excluded ONLY by name ('토템'),
    --         and Slot 2 has real castable Blessing of Might (300s) -> must skip Slot 1 and thank ONLY for Slot 2!
    _G.__FS_MOCK.now = 9300
    _G.__FS_MOCK.auraList = {
        { spellId = 88801, name = "대지력 토템", sourceUnit = "party1", duration = 300, expirationTime = 9600 },
        { spellId = 19740, name = "힘의 축복", sourceUnit = "party1", duration = 300, expirationTime = 9600 },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 1, "Excluded timed buff in slot 1 must not mask real Blessing of Might in slot 2")
    assert(string.find(_G.__FS_MOCK.sentChats[1].msg, "힘의 축복", 1, true) ~= nil, "Thank-you chat must name '힘의 축복', not '대지력 토템'")

    -- Step 5: Direct OnExternalBuffReceived with '응보의 오라' is also blocked by Domain filter
    _G.__FS_MOCK.now = 9500
    local okAura, rAura = ag:OnExternalBuffReceived("빛성기사", "응보의 오라")
    assertEq(okAura, false, "Direct OnExternalBuffReceived('응보의 오라') must be rejected")
    assertEq(rAura, "BUFF_EXCLUDED", "Direct OnExternalBuffReceived('응보의 오라') returns BUFF_EXCLUDED")

    _G.__FS_MOCK.now = origNow
    _G.__FS_MOCK.inGroup = origInGroup
    _G.__FS_MOCK.inRaid = origInRaid
    _G.__FS_MOCK.unitNames = origUnitNames
    _G.__FS_MOCK.auraList = origAuraList
    _G.__FS_MOCK.sentChats = origSentChats
    _G.__FS_MOCK.sentEmotes = origSentEmotes
end


