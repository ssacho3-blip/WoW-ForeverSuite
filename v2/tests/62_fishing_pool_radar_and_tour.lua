-- Test 62: FishRadar (v6.12) Pure Domain, Zero-Taint Auto-Record, Tour Routing, Find Fish Tracking, WorldMap Pins & Director Regression
local ns = _G.ForeverSuite
local origLoadAddOn = C_AddOns.LoadAddOn
C_AddOns.LoadAddOn = function(name)
    if string.find(tostring(name), "^ForeverSuite_Data") then
        local loaded = __FS_LOAD_DATA_ADDON(name)
        _G.__FS_MOCK.loadedAddOns[name] = loaded
        return loaded, loaded and nil or "LOAD_FAILED"
    end
    return origLoadAddOn(name)
end
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local function assertNear(actual, expected, eps, msg)
    assert(type(actual) == "number" and math.abs(actual - expected) <= (eps or 1e-4),
        (msg or "assertNear failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Pure Domain: FishingPoolModel parser (KO/EN, color escapes, no false positives)
------------------------------------------------------------------------
do
    local M = ns.Domain.FishingPoolModel
    assert(type(M) == "table", "Domain.FishingPoolModel must exist")

    local p1 = M.ParsePoolTooltip("|cff00ff00기름기 많은 아귀 떼|r")
    assert(p1 and p1.kind == "pool", "Korean fish school with color escape must parse as pool")
    assertEq(p1.name, "기름기 많은 아귀 떼", "Color escapes must be stripped")

    local p2 = M.ParsePoolTooltip("표류하는 잔해")
    assert(p2 and p2.kind == "wreckage", "Korean wreckage must parse as wreckage")

    local p3 = M.ParsePoolTooltip("Floating Wreckage")
    assert(p3 and p3.kind == "wreckage", "English Floating Wreckage must parse as wreckage")

    local p4 = M.ParsePoolTooltip("Firefin Snapper School")
    assert(p4 and p4.kind == "pool", "English School must parse as pool")

    local p5 = M.ParsePoolTooltip("돌연변이 물고기 떼\n낚시 숙련 필요")
    assert(p5 and p5.kind == "pool" and p5.name == "돌연변이 물고기 떼", "Must inspect title line first")

    -- False-positive resistance: body mention or non-pool titles MUST return nil
    assertEq(M.ParsePoolTooltip("낚시꾼 카툼"), nil, "NPC name must not match pool")
    assertEq(M.ParsePoolTooltip("튼튼한 낚싯대\n물고기 떼에서 잘 낚입니다"), nil, "Body-only mention must not false-positive")
    assertEq(M.ParsePoolTooltip("도둑 떼"), nil, "Non-fish mob group '도둑 떼' must not false-positive")
    assertEq(M.ParsePoolTooltip("Raw Sagefish"), nil, "Bag item 'Raw Sagefish' must not false-positive as pool")
    assertEq(M.ParsePoolTooltip("Oily Blackmouth"), nil, "Bag item 'Oily Blackmouth' must not false-positive as pool")
    assertEq(M.ParsePoolTooltip(""), nil, "Empty string must return nil")
    assertEq(M.ParsePoolTooltip(nil), nil, "nil must return nil")
end

------------------------------------------------------------------------
-- 2. Pure Domain: Metric MergePoolRecord (same map only, dedup radius, pruning cap, NaN guard)
------------------------------------------------------------------------
do
    local M = ns.Domain.FishingPoolModel
    local store = {}
    -- Map 1434 width=3812, height=2542 yards -> 0.005 in x is ~19m (< 28m merge radius)
    local opts = { worldWidth = 3812, worldHeight = 2542, mergeRadiusM = 28, maxPerMap = 5, maxTotal = 10 }

    local ok1, st1 = M.MergePoolRecord(store, {
        mapID = 1434, x = 0.2500, y = 0.5000, name = "맛둥어 떼", kind = "pool", source = "cast_player_pos", seenAt = 1000
    }, opts)
    assertEq(ok1, true, "First valid record must insert")
    assertEq(st1, "INSERTED", "First record status must be INSERTED")
    assertEq(#store, 1, "Store count must be 1")

    -- Nearby (~19m away) on same map MUST merge, not duplicate
    local ok2, st2 = M.MergePoolRecord(store, {
        mapID = 1434, x = 0.2550, y = 0.5000, name = "맛둥어 떼", kind = "pool", source = "cast_player_pos", seenAt = 1200
    }, opts)
    assertEq(ok2, true, "Nearby record must succeed")
    assertEq(st2, "MERGED", "Nearby record within 28m must merge")
    assertEq(#store, 1, "Merged record must not increase count")
    assertEq(store[1].seenCount, 2, "Merged record must increment seenCount")
    assertEq(store[1].lastSeenAt, 1200, "Merged record must update lastSeenAt")

    -- Different map at identical (x, y) MUST NOT merge
    local ok3, st3 = M.MergePoolRecord(store, {
        mapID = 1413, x = 0.2500, y = 0.5000, name = "돌연변이 물고기 떼", kind = "pool", source = "cast_player_pos", seenAt = 1300
    }, opts)
    assertEq(ok3, true, "Different map must insert")
    assertEq(st3, "INSERTED", "Different map must never merge")
    assertEq(#store, 2, "Store count must be 2")

    -- Invalid / NaN / out-of-range coords MUST be rejected
    local nan = 0 / 0
    assertEq(M.MergePoolRecord(store, { mapID = 1434, x = nan, y = 0.5, name = "어군" }, opts), false, "NaN x rejected")
    assertEq(M.MergePoolRecord(store, { mapID = 1434, x = -0.1, y = 0.5, name = "어군" }, opts), false, "Negative x rejected")
    assertEq(M.MergePoolRecord(store, { mapID = 1434, x = 1.2, y = 0.5, name = "어군" }, opts), false, "Out-of-range x rejected")
    assertEq(M.MergePoolRecord(store, { mapID = 0, x = 0.5, y = 0.5, name = "어군" }, opts), false, "Zero mapID rejected")

    -- Deterministic pruning when exceeding maxPerMap
    for i = 1, 8 do
        M.MergePoolRecord(store, {
            mapID = 1424, x = 0.1 * i, y = 0.5, name = "총명어 떼", kind = "pool", source = "cast_player_pos", seenAt = 2000 + i
        }, opts)
    end
    local count1424 = 0
    for _, rec in ipairs(store) do
        if rec.mapID == 1424 then count1424 = count1424 + 1 end
    end
    assertEq(count1424, 5, "Per-map cap (maxPerMap=5) must deterministically prune oldest entries")
end

------------------------------------------------------------------------
-- 3. Pure Domain: NN + 2-opt tour optimization (never worse than NN, edge cases 0/1/2, bearing math)
------------------------------------------------------------------------
do
    local M = ns.Domain.FishingPoolModel
    assertEq(#M.BuildOptimalTour({}, 0.5, 0.5), 0, "0-node tour empty")
    assertEq(#M.BuildOptimalTour({ { id = "a", x = 0.2, y = 0.2 } }, 0.5, 0.5), 1, "1-node tour size 1")
    local t2 = M.BuildOptimalTour({ { id = "far", x = 0.9, y = 0.9 }, { id = "near", x = 0.52, y = 0.52 } }, 0.5, 0.5)
    assertEq(t2[1].id, "near", "Tour must start at nearest pool to player")

    -- Crossing square/coastal pattern: 2-opt MUST NOT increase length over NN and should beat naive crossing order
    local pts = {
        { id = "p1", mapID = 1434, x = 0.20, y = 0.14 },
        { id = "p2", mapID = 1434, x = 0.40, y = 0.80 },
        { id = "p3", mapID = 1434, x = 0.22, y = 0.20 },
        { id = "p4", mapID = 1434, x = 0.36, y = 0.72 },
        { id = "p5", mapID = 1434, x = 0.25, y = 0.38 },
        { id = "p6", mapID = 1434, x = 0.30, y = 0.55 },
        { id = "p7", mapID = 1434, x = 0.28, y = 0.48 },
        { id = "p8", mapID = 1434, x = 0.34, y = 0.65 },
    }
    local rawLen = M.ComputeTourLength(pts, 3812, 2542)
    local tour, meta = M.BuildOptimalTour(pts, 0.19, 0.13, { worldWidth = 3812, worldHeight = 2542 })
    assertEq(#tour, #pts, "Optimized tour must preserve all nodes")
    assert(meta.twoOptLength <= meta.nnLength + 1e-6, "2-opt must never worsen NN tour length")
    assert(meta.twoOptLength < rawLen, "Optimized tour must shorten naive crossing path")

    -- Metric arrival check: requires valid worldWidth/worldHeight (fail-closed when missing!)
    local arrived, distM = M.CheckMetricArrival(0.2500, 0.5000, 0.2550, 0.5000, 3812, 2542, 30)
    assertEq(arrived, true, "19m distance must satisfy 30m arrival threshold")
    assert(type(distM) == "number" and distM > 15 and distM < 25, "Metric distance must be ~19m")

    local arrNoSize, reasonNoSize = M.CheckMetricArrival(0.2500, 0.5000, 0.2501, 0.5000, nil, nil, 30)
    assertEq(arrNoSize, false, "Missing map world size MUST fail-closed (no false auto-arrival)")
    assertEq(reasonNoSize, "NO_WORLD_SIZE", "Fail-closed reason must be NO_WORLD_SIZE")

    -- Relative bearing at identical position must not return NaN
    local rel = M.ComputeRelativeVector(0.5, 0.5, 0.5, 0.5, 0, 1000, 1000)
    assert(rel and rel.distM == 0 and rel.rx == 0 and rel.ry == 0, "Identical pos must return zero vector without NaN")
end

------------------------------------------------------------------------
-- 4. DirectorModel Regression: Mounted + Pinned Fishing HUD visibility
------------------------------------------------------------------------
do
    local DM = ns.Domain.DirectorModel
    -- Pole + Mounted + Pinned -> FISHING (visible during mounted pool tour!)
    assertEq(DM.ResolveState({ hasFishingPole = true, isMounted = true, isFishingPinned = true }), "FISHING",
        "Mounted + pinned fishing HUD must stay FISHING")
    -- Pole + Mounted + NOT Pinned -> EXPLORATION (existing behavior preserved!)
    assertEq(DM.ResolveState({ hasFishingPole = true, isMounted = true, isFishingPinned = false }), "EXPLORATION",
        "Mounted unpinned pole must remain EXPLORATION")
    -- NO Pole + Mounted + Pinned -> EXPLORATION (pin cannot bypass hasFishingPole signal in pure model)
    assertEq(DM.ResolveState({ hasFishingPole = false, isMounted = true, isFishingPinned = true }), "EXPLORATION",
        "Pure model must not enter FISHING when hasFishingPole=false")
    -- Higher priorities MUST remain strictly invariant
    assertEq(DM.ResolveState({ inCombat = true, hasFishingPole = true, isMounted = true, isFishingPinned = true }), "COMBAT",
        "COMBAT must preempt mounted+pinned FISHING")
    assertEq(DM.ResolveState({ isDeadOrGhost = true, hasFishingPole = true, isMounted = true, isFishingPinned = true }), "DEAD",
        "DEAD must preempt mounted+pinned FISHING")
end

------------------------------------------------------------------------
-- 5. Static LoD Pool Pack: ForeverSuite_Data/Pack_fishing_pools.lua (>= 100 verified coords)
------------------------------------------------------------------------
do
    ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.fishingPools
    assert(type(pack) == "table" and type(pack.entries) == "table", "Pack_fishing_pools must load into ForeverSuiteData.fishingPools")
    assert(#pack.entries >= 100, "Pack_fishing_pools must include >= 100 verified pool coordinates (got=" .. tostring(#pack.entries) .. ")")
    local byMap = {}
    for _, e in ipairs(pack.entries) do
        assert(type(e.mapID) == "number" and e.mapID > 0, "Pool entry mapID must be positive number")
        assert(type(e.x) == "number" and e.x >= 0 and e.x <= 1, "Pool entry x must be normalized 0..1")
        assert(type(e.y) == "number" and e.y >= 0 and e.y <= 1, "Pool entry y must be normalized 0..1")
        byMap[e.mapID] = (byMap[e.mapID] or 0) + 1
    end
    assert((byMap[1434] or 0) >= 50, "STV (1434) must have >= 50 verified pool points")
    assert((byMap[1440] or 0) >= 20, "Ashenvale (1440) must have >= 20 verified pool points")
    assert((byMap[1424] or 0) >= 15, "Hillsbrad (1424) must have >= 15 verified pool points")
    assert((byMap[1413] or 0) >= 10, "Barrens (1413) must have >= 10 verified pool points")
end

------------------------------------------------------------------------
-- 6. Features/FishingPoolRadar: Hover Alert (15s cooldown, NO auto-save on hover),
--    Confirmed Cast Auto-Record, Tour Lifecycle + Stale Arrival Isolation
------------------------------------------------------------------------
do
    local R = ns.Features.FishingPoolRadar
    assert(type(R) == "table", "Features.FishingPoolRadar must exist")
    R:StopTour()
    ns.Api.ProfileStore:SetState("fishingPoolsV1", { schema = 1, entries = {} })

    local now = 5000
    local origNow = ns.Api.GameAdapters.GetMonotonicTime
    local origPos = ns.Api.GameAdapters.GetPlayerPosition
    local origWorldSize = ns.Api.GameAdapters.GetMapWorldSize
    local origInCombat = ns.Api.SafeAPI.InCombat
    local inCombatFlag = false

    ns.Api.GameAdapters.GetMonotonicTime = function() return now end
    ns.Api.GameAdapters.GetPlayerPosition = function() return { mapID = 1434, x = 0.2500, y = 0.5000, facing = 0 } end
    ns.Api.GameAdapters.GetMapWorldSize = function(mid)
        if mid == 1434 then return 3812, 2542 end
        return nil, nil
    end
    ns.Api.SafeAPI.InCombat = function() return inCombatFlag end

    -- Hover detection: opt-in in v7.1+ (default false); verify opt-in notifies once, respects 15s cooldown, does NOT save on hover alone!
    ns.Api.ProfileStore:Set("profession", "fishingPoolHoverAlert", true)
    local alerted1 = R:OnWorldTooltipTitle("기름기 많은 아귀 떼")
    assertEq(alerted1, true, "First valid pool hover must alert")
    local alerted2 = R:OnWorldTooltipTitle("기름기 많은 아귀 떼")
    assertEq(alerted2, false, "Immediate repeat hover must respect 15s cooldown")
    local savedAfterHover = ns.Api.ProfileStore:GetState("fishingPoolsV1")
    assertEq(#(savedAfterHover and savedAfterHover.entries or {}), 0, "Hover alone MUST NOT save personal coordinates")

    now = 5020
    local alerted3 = R:OnWorldTooltipTitle("불지느러미 퉁돔 떼")
    assertEq(alerted3, true, "Hover after 15s cooldown must alert again")

    -- Confirmed cast auto-record: non-player / non-fishing / unconfirmed SENT must NOT record
    assertEq(R:OnSpellCastSent("target", "Cast-1", 7620), false, "Non-player cast must be ignored")
    assertEq(R:OnSpellCastSent("player", "Cast-2", 133), false, "Non-fishing spell must be ignored")
    assertEq(R:OnSpellCastSent("player", "Cast-3", 7620), true, "Player fishing SENT with recent pool hover should arm pending record")
    -- Before CHANNEL_START, still 0 records!
    local savedBeforeConfirm = ns.Api.ProfileStore:GetState("fishingPoolsV1")
    assertEq(#(savedBeforeConfirm and savedBeforeConfirm.entries or {}), 0, "Unconfirmed SENT must not record yet")
    -- Confirmed fishing channel start -> records player position with source='cast_player_pos'
    local okRec = R:OnSpellChannelStart("player", "Cast-3", 7620)
    assertEq(okRec, true, "Confirmed fishing channel start must persist pool record")
    local savedAfterConfirm = ns.Api.ProfileStore:GetState("fishingPoolsV1")
    assertEq(#(savedAfterConfirm and savedAfterConfirm.entries or {}), 1, "Confirmed cast must save 1 personal pool record")
    assertEq(savedAfterConfirm.entries[1].source, "cast_player_pos", "Saved record must tag source='cast_player_pos'")

    -- Tour Start + Next + Arrival ownership/revision isolation
    local okTour, countTour = R:StartTour()
    assertEq(okTour, true, "StartTour on STV (1434) must succeed")
    assert(countTour >= 40, "STV deduped tour must include >= 40 stops (got=" .. tostring(countTour) .. ")")
    local tourId = R.tourId
    local tourRev = R.tourRev
    local idxBefore = R.tourIndex

    -- Stale arrival with wrong revision MUST be ignored
    local staleOk = R:OnTourStopArrived(tourId, tourRev - 1, idxBefore)
    assertEq(staleOk, false, "Stale arrival with old tourRev must be ignored")
    assertEq(R.tourIndex, idxBefore, "Stale arrival must not advance tourIndex")

    -- Matching arrival MUST advance once (and second duplicate for same stopIndex is latched/ignored)
    local advOk = R:OnTourStopArrived(tourId, tourRev, idxBefore)
    assertEq(advOk, true, "Matching arrival must advance to next stop")
    assertEq(R.tourIndex, idxBefore + 1, "Tour index must increment by 1")
    local dupOk = R:OnTourStopArrived(tourId, tourRev, idxBefore)
    assertEq(dupOk, false, "Duplicate arrival for already-passed stop must be ignored")

    -- Manual Nav override or StopTour invalidates ownership
    R:StopTour()
    assertEq(R.tourActive, false, "StopTour must deactivate tour")
    assertEq(R:OnTourStopArrived(tourId, R.tourRev, R.tourIndex), false, "Arrival after StopTour must be ignored")

    -- Combat safety: hover/cast in combat must no-op cleanly
    inCombatFlag = true
    assertEq(R:OnWorldTooltipTitle("돌연변이 물고기 떼"), false, "Combat hover must no-op")
    inCombatFlag = false

    -- P1-1 Regression: 2 stops BOTH inside 12m arrival radius MUST NOT cause infinite recursion / stack overflow
    R:StopTour(true)
    R.tourId = R.tourId + 1
    R.tourRev = R.tourRev + 1
    R.tourActive = true
    R.tourMapID = 1434
    R.tourStops = {
        { id = "close1", mapID = 1434, x = 0.2500, y = 0.5000, name = "근접 어군 1" },
        { id = "close2", mapID = 1434, x = 0.2502, y = 0.5001, name = "근접 어군 2" },
    }
    R.tourIndex = 1
    R.visitedStops = {}
    R.latchedStopKey = nil
    R._advancing = false
    local adv1, stAdv1 = R:OnTourStopArrived(R.tourId, R.tourRev, 1)
    assertEq(adv1, true, "First close stop must advance cleanly without stack overflow")
    assertEq(stAdv1, "ADVANCED", "First close stop status must be ADVANCED")
    assertEq(R.tourIndex, 2, "Must advance to stop #2 while blocking synchronous reentrancy")
    local adv2, stAdv2 = R:OnTourStopArrived(R.tourId, R.tourRev, 2)
    assertEq(adv2, true, "Second and final stop must complete tour cleanly")
    assertEq(stAdv2, "TOUR_COMPLETE", "Visiting all stops must terminate with TOUR_COMPLETE")
    assertEq(R.tourActive, false, "Completed tour must deactivate")

    -- P2-1 Regression: 20m distance (>12m g.arrived, <=30m CheckMetricArrival) MUST trigger fishing_tour auto-advance
    R.tourId = R.tourId + 1
    R.tourRev = R.tourRev + 1
    R.tourActive = true
    R.tourMapID = 1434
    R.tourStops = {
        { id = "m1", mapID = 1434, x = 0.2550, y = 0.5000, name = "20m 어군" },
        { id = "m2", mapID = 1434, x = 0.3500, y = 0.6000, name = "원거리 어군" },
    }
    R.tourIndex = 1
    R.visitedStops = {}
    R.latchedStopKey = nil
    R._advancing = false
    R:ApplyCurrentStopToNav()
    -- ApplyCurrentStopToNav -> SetTarget -> Refresh() detects ~19m <= 30m and advances immediately to stop #2!
    assertEq(R.tourIndex, 2, "20m metric distance must trigger 30m fishing_tour auto-advance")
    R:StopTour(true)

    ns.Api.GameAdapters.GetMonotonicTime = origNow
    ns.Api.GameAdapters.GetPlayerPosition = origPos
    ns.Api.GameAdapters.GetMapWorldSize = origWorldSize
    ns.Api.SafeAPI.InCombat = origInCombat
end

------------------------------------------------------------------------
-- 7. Find Fish Tracking Auto-Switch & Safe Edge Restoration (Respects manual override)
------------------------------------------------------------------------
do
    local TS = ns.Features.TrackingSwitcher
    assert(type(TS.SyncFishingTracker) == "function", "TrackingSwitcher:SyncFishingTracker must exist")

    local activeIdx = 1
    local mockTrackers = {
        { index = 1, name = "약초 찾기", spellID = 2383, active = true },
        { index = 2, name = "물고기 찾기", spellID = 43308, active = false },
    }
    local function syncActiveFlags()
        for _, t in ipairs(mockTrackers) do t.active = (t.index == activeIdx) end
    end
    local origGet = ns.Api.GameAdapters.GetGatheringTrackers
    local origSet = ns.Api.GameAdapters.SetTrackingSafe
    ns.Api.GameAdapters.GetGatheringTrackers = function()
        syncActiveFlags()
        return mockTrackers
    end
    ns.Api.GameAdapters.SetTrackingSafe = function(idx, on)
        if on then activeIdx = idx end
        syncActiveFlags()
        return true
    end

    -- Equip pole -> auto switches from Herb (1) to Find Fish (2)
    ns.Api.ProfileStore:Set("profession", "autoTrackFindFish", true)
    local okOn, rOn = TS:SyncFishingTracker(true)
    assertEq(okOn, true, "Equipping pole must auto-switch to Find Fish")
    assertEq(rOn, "SWITCHED_TO_FIND_FISH", "Reason must be SWITCHED_TO_FIND_FISH")
    assertEq(activeIdx, 2, "Active tracker must now be Find Fish (2)")

    -- Unequip pole while still on Find Fish -> restores Herb (1)
    local okOff, rOff = TS:SyncFishingTracker(false)
    assertEq(okOff, true, "Unequipping pole must restore previous tracker")
    assertEq(rOff, "RESTORED_PREVIOUS", "Reason must be RESTORED_PREVIOUS")
    assertEq(activeIdx, 1, "Active tracker must be restored to Herb (1)")

    -- Re-equip -> Find Fish (2), then user manually switches to Herb (1)
    TS:SyncFishingTracker(true)
    assertEq(activeIdx, 2, "Re-switched to Find Fish")
    activeIdx = 1 -- user manually changed tracker while pole STILL equipped
    -- P1-2 Regression: repeat UNIT_INVENTORY_CHANGED with pole=true MUST NOT overwrite user's manual switch!
    local okRepeat, rRepeat = TS:SyncFishingTracker(true)
    assertEq(okRepeat, true, "Repeat pole=true check must succeed as no-op")
    assertEq(rRepeat, "ALREADY_HANDLED", "Must be edge-triggered and not re-force Find Fish")
    assertEq(activeIdx, 1, "User's manual Herb switch must NOT be clobbered while pole stays equipped")

    local okManual, rManual = TS:SyncFishingTracker(false)
    assertEq(rManual, "USER_CHANGED_SKIP_RESTORE", "Must not overwrite user manual tracking change on unequip")
    assertEq(activeIdx, 1, "User choice must remain intact")

    -- P2-3 Regression: if user manually disables ALL tracking (activeIdx=nil) before unequip, do NOT re-enable Herb!
    TS:SyncFishingTracker(true)
    assertEq(activeIdx, 2, "Switched to Find Fish again")
    activeIdx = nil
    local okNone, rNone = TS:SyncFishingTracker(false)
    assertEq(rNone, "USER_CHANGED_SKIP_RESTORE", "Manual disable (no active tracker) must skip restore")
    assertEq(activeIdx, nil, "Tracking must remain off when user turned it off")

    ns.Api.GameAdapters.GetGatheringTrackers = origGet
    ns.Api.GameAdapters.SetTrackingSafe = origSet
end

------------------------------------------------------------------------
-- 8. WorldMapOverlay: Fishing Pool pins appear when worldMapFishingPools=true
------------------------------------------------------------------------
do
    local WMO = ns.Features.WorldMapOverlay
    WMO:EnsureCard()
    ns.Api.ProfileStore:Set("ui", "worldMapFishingPools", true)
    WMO.activePreset = "quest"
    WMO.cachedPinKey = nil
    local pins = WMO:BuildPinListForMap(1434)
    local fishCount = 0
    for _, p in ipairs(pins) do
        if p.kind == "fishing_pool" then fishCount = fishCount + 1 end
    end
    assert(fishCount >= 10, "WorldMapOverlay must include fishing_pool pins on STV (1434) (got=" .. tostring(fishCount) .. ")")

    ns.Api.ProfileStore:Set("ui", "worldMapFishingPools", false)
    WMO.cachedPinKey = nil
    local pinsOff = WMO:BuildPinListForMap(1434)
    local fishCountOff = 0
    for _, p in ipairs(pinsOff) do
        if p.kind == "fishing_pool" then fishCountOff = fishCountOff + 1 end
    end
    assertEq(fishCountOff, 0, "Disabling worldMapFishingPools must hide fishing_pool pins")
    ns.Api.ProfileStore:Set("ui", "worldMapFishingPools", true)
end

print("[PASS] Test 62: FishRadar Pure Domain, Auto-Record, Tour, Find Fish, WorldMap Pins & Director Regression")
