-- Test 40: Multi-Vector DB Integrity Gate, Cross-Pack Referential Integrity, Faction POI Filter,
--          WorldMap Korean Quest Titles & Live /fsdb verify Cross-Verification Suite
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "assertEq failed") .. " (expected=" .. tostring(expected) .. ", got=" .. tostring(actual) .. ")")
    end
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

local origLoad = C_AddOns.LoadAddOn
C_AddOns.LoadAddOn = function(name)
    if string.find(tostring(name), "^ForeverSuite_Data") or name == "ForeverSuite_Media_Assets" then
        local loaded = __FS_LOAD_DATA_ADDON(name)
        _G.__FS_MOCK.loadedAddOns[name] = loaded
        return loaded, loaded and nil or "LOAD_FAILED"
    end
    return origLoad(name)
end

------------------------------------------------------------------------
-- 1. Full 11-Pack Cross-Pack Referential Integrity Audit via DbIntegrityAuditor
------------------------------------------------------------------------
local AUD = ns.Features.DbIntegrityAuditor
assert(type(AUD) == "table" and type(AUD.RunLiveAudit) == "function", "DbIntegrityAuditor module must be loaded")

-- Combat guard: /fsdb verify refuses to load packs in combat (Zero-Taint invariant)
_G.__FS_MOCK.inCombat = true
local okCombat, reasonCombat = AUD:RunLiveAudit()
assertEq(okCombat, false, "DbIntegrityAuditor blocks pack audit in combat")
assertEq(reasonCombat, "IN_COMBAT", "DbIntegrityAuditor returns IN_COMBAT reason")
_G.__FS_MOCK.inCombat = false

local okAud, rep = AUD:RunLiveAudit({ loadPacks = true, maxItemChecks = 50, maxQuestChecks = 50 })
assertEq(okAud, true, "DbIntegrityAuditor succeeds OOC")
assert(type(rep) == "table", "Audit returns structured report table")
assert(rep.packsLoaded >= 25, "Expected >= 25 sub-packs loaded across 11 LoD addons (got=" .. tostring(rep.packsLoaded) .. ")")
assert(rep.totalRows >= 25000, "Expected >= 25,000 DB rows audited (got=" .. tostring(rep.totalRows) .. ")")
assertEq(rep.badCoords, 0, "Zero out-of-range [0..1] map coordinates across all packs")
assertEq(rep.placeholderTitles, 0, "Zero '아이템 #<ID>' placeholders across all packs")
assertEq(rep.missingCatalogItems, 0, "100% of BiS/DungeonLoot/Rewards itemIDs must exist in item_catalog")
assertEq(rep.mapPinsLevelInversions, 0, "Zero minLevel > level inversions in map_quest_starts")
assertEq(rep.mapPinsExactDups, 0, "Zero exact duplicate rows in map_quest_starts")
assert(rep.mapPinsTotal >= 3500, "Expected >= 3,500 map_quest_starts pins (got=" .. tostring(rep.mapPinsTotal) .. ")")
assert(rep.mapPinsWithTitle >= math.floor(rep.mapPinsTotal * 0.98),
    "Expected >= 98% Korean quest titles in map_quest_starts (got=" .. tostring(rep.mapPinsWithTitle) .. "/" .. tostring(rep.mapPinsTotal) .. ")")
assertEq(rep.ok, true, "Overall DB integrity audit must pass with hardIssues == 0")

-- Report persisted cleanly in SavedVariables state for Mac Studio inspection
local savedRep = ns.Api.ProfileStore:GetState("lastDbVerifyReport")
assert(type(savedRep) == "table" and savedRep.ok == true and savedRep.totalRows == rep.totalRows,
    "DbIntegrityAuditor persists structured report into ProfileStore state")

------------------------------------------------------------------------
-- 2. Additional Intra-Pack Integrity Checks (Dungeons bossCount, QuestRoutes duplicate notes)
------------------------------------------------------------------------
local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs or {}
do
    local dMap = {}
    for _, d in ipairs((packs.dungeons and packs.dungeons.entries) or {}) do
        dMap[d.id] = d
    end
    local bossCountByD = {}
    for _, b in ipairs((packs.dungeon_bosses and packs.dungeon_bosses.entries) or {}) do
        assert(dMap[b.dungeonKey] ~= nil, "Orphan dungeon_bosses dungeonKey: " .. tostring(b.dungeonKey))
        bossCountByD[b.dungeonKey] = (bossCountByD[b.dungeonKey] or 0) + 1
    end
    for id, d in pairs(dMap) do
        assertEq(bossCountByD[id] or 0, d.bossCount or 0, "Declared bossCount must equal actual dungeon_bosses count for " .. tostring(id))
    end
    for _, dq in ipairs((packs.dungeon_quests and packs.dungeon_quests.entries) or {}) do
        assert(dMap[dq.dungeonKey] ~= nil, "Orphan dungeon_quests dungeonKey: " .. tostring(dq.dungeonKey))
    end
    -- Zero duplicate slash notes like "채집·열기 / 채집·열기" in quest_routes
    for _, qr in ipairs((packs.quest_routes and packs.quest_routes.entries) or {}) do
        if type(qr.note) == "string" and string.find(qr.note, " / ", 1, true) then
            local seen = {}
            for part in string.gmatch(qr.note, "([^/]+)") do
                local trimmed = string.match(part, "^%s*(.-)%s*$")
                assert(not seen[trimmed], "Duplicate slash note in quest_routes #" .. tostring(qr.questID) .. ": " .. qr.note)
                seen[trimmed] = true
            end
        end
    end
end

------------------------------------------------------------------------
-- 3. WorldMapModel Faction Normalization & POI Opposite-Faction Filtering
------------------------------------------------------------------------
local WMM = ns.Domain.WorldMapModel
assertEq(WMM.NormalizeFaction("A"), "Alliance", "NormalizeFaction 'A' -> Alliance")
assertEq(WMM.NormalizeFaction("Alliance"), "Alliance", "NormalizeFaction 'Alliance' -> Alliance")
assertEq(WMM.NormalizeFaction("H"), "Horde", "NormalizeFaction 'H' -> Horde")
assertEq(WMM.NormalizeFaction("Horde"), "Horde", "NormalizeFaction 'Horde' -> Horde")
assertEq(WMM.NormalizeFaction("AH"), "Both", "NormalizeFaction 'AH' -> Both")
assertEq(WMM.NormalizeFaction("Both"), "Both", "NormalizeFaction 'Both' -> Both")
assertEq(WMM.NormalizeFaction(""), "Both", "NormalizeFaction '' -> Both")

local mixedPois = {
    { mapID = 1434, x = 0.27, y = 0.77, name = "얼라 트레이너", category = "trainer", faction = "A" },
    { mapID = 1434, x = 0.32, y = 0.29, name = "호드 트레이너", category = "trainer", faction = "H" },
    { mapID = 1434, x = 0.28, y = 0.76, name = "중립 경매인", category = "service", faction = "AH" },
}
local allyPois = WMM.FilterPOIs(mixedPois, 1434, "all", "", 10, "Alliance")
assertEq(#allyPois, 2, "Alliance FilterPOIs excludes Horde-only 'H' POI while keeping 'A' and 'AH'")
for _, p in ipairs(allyPois) do
    assert(p.faction ~= "H", "Alliance player must never see Horde-only POI")
end
local hordePois = WMM.FilterPOIs(mixedPois, 1434, "all", "", 10, "Horde")
assertEq(#hordePois, 2, "Horde FilterPOIs excludes Alliance-only 'A' POI while keeping 'H' and 'AH'")

------------------------------------------------------------------------
-- 4. WorldMapOverlay Displays Real Korean Quest Title on `!` Pins (+ Live API Fallback)
------------------------------------------------------------------------
_G.__FS_MOCK.playerFaction = "Alliance"
_G.__FS_MOCK.level = 12
local WMO = ns.Features.WorldMapOverlay
WMO:InvalidatePinCache()
local westfallPins = WMO:BuildPinListForMap(1436)
local sawKoreanQuestPin = false
for _, p in ipairs(westfallPins) do
    if p.kind == "quest" then
        assert(string.find(p.label or "", "^퀘스트 #") == nil,
            "Westfall quest pin #" .. tostring(p.questID) .. " must display Korean title instead of raw '#ID': " .. tostring(p.label))
        sawKoreanQuestPin = true
    end
end
assertEq(sawKoreanQuestPin, true, "Westfall (1436) renders Korean-titled quest start pins")

-- Live API fallback when a synthetic quest pin has no compiled title
local origGetTitle = C_QuestLog.GetTitleForQuestID
C_QuestLog.GetTitleForQuestID = function(qid)
    if qid == 999991 then return "실기 라이브 퀘스트 제목" end
    return origGetTitle and origGetTitle(qid) or nil
end
assertEq(ns.Api.GameAdapters.GetQuestTitle(999991), "실기 라이브 퀘스트 제목", "GameAdapters.GetQuestTitle reads live C_QuestLog title safely")
C_QuestLog.GetTitleForQuestID = origGetTitle

------------------------------------------------------------------------
-- 5. /fsdb verify Slash Command, Fail-Closed Empty/Disabled Guard & Live API Mismatch Detection Probe
------------------------------------------------------------------------
-- B2 Fail-Closed regression: disabled/missing data packs MUST report ok=false & status="INCOMPLETE" (never false PASS!)
do
    local savedData = _G.ForeverSuiteData
    local savedLoad = C_AddOns.LoadAddOn
    local savedIsLoaded = C_AddOns.IsAddOnLoaded
    local savedExists = C_AddOns.DoesAddOnExist
    _G.ForeverSuiteData = { packs = {} }
    C_AddOns.DoesAddOnExist = function() return true end
    C_AddOns.IsAddOnLoaded = function() return false end
    C_AddOns.LoadAddOn = function() return false, "DISABLED" end
    local okEmpty, emptyRep = AUD:RunLiveAudit({ loadPacks = true })
    assertEq(okEmpty, true, "Fail-Closed: RunLiveAudit completes cleanly even when packs disabled")
    assertEq(emptyRep.ok, false, "Fail-Closed B2: 0 loaded packs MUST NEVER report ok=true")
    assertEq(emptyRep.status, "INCOMPLETE", "Fail-Closed B2: 0 loaded packs must report status=INCOMPLETE")
    assert(#emptyRep.missingRequiredPacks >= 5, "Fail-Closed B2: missingRequiredPacks enumerates absent required packs")
    assert(#emptyRep.failedAddons >= 1, "Fail-Closed B2: failedAddons records DISABLED load failures")
    _G.ForeverSuiteData = savedData
    C_AddOns.LoadAddOn = savedLoad
    C_AddOns.IsAddOnLoaded = savedIsLoaded
    C_AddOns.DoesAddOnExist = savedExists
end

-- B2-① & B2-② Fail-Closed regressions: legacy stub (no schema 2/6) & PENDING shard MUST report INCOMPLETE / ok=false
do
    local packs = _G.ForeverSuiteData.packs
    local savedBis = packs.bis
    packs.bis = { entries = { { itemID = 100, title = "레거시 폴백 11행" } } } -- legacy stub without _schema / _complete
    local _, legRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(legRep.ok, false, "Fail-Closed B2-1: legacy stub bis pack must NOT pass audit")
    assertEq(legRep.status, "INCOMPLETE", "Fail-Closed B2-1: legacy stub bis pack must report INCOMPLETE")
    assert(#(legRep.incompletePacks or {}) >= 1, "Fail-Closed B2-1: incompletePacks records bis:legacy_stub")
    packs.bis = savedBis

    local savedComplete = packs.map_quest_starts._complete
    local savedStatus = packs.map_quest_starts._status
    packs.map_quest_starts._complete = false
    packs.map_quest_starts._status = "PENDING"
    local _, pendRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(pendRep.ok, false, "Fail-Closed B2-2: PENDING partial shard must NOT pass audit")
    assertEq(pendRep.status, "INCOMPLETE", "Fail-Closed B2-2: PENDING partial shard must report INCOMPLETE")
    packs.map_quest_starts._complete = savedComplete
    packs.map_quest_starts._status = savedStatus
end

-- N1, N2, N4, N5 regressions: NaN/half-pair coords, <98% MapPins title coverage, UNAVAILABLE, truncated, savedToProfile=false, faction cacheKey
do
    local packs = _G.ForeverSuiteData.packs
    -- NaN and half-pair coords + low MapPins title coverage (<98%)
    local savedEntries = packs.map_quest_starts.entries
    packs.map_quest_starts.entries = {
        { mapID = 1436, questID = 1, x = 0 / 0, y = 0.5, level = 10, minLevel = 5, npc = "N", title = "" },
        { mapID = 1436, questID = 2, x = 0.5, y = nil, level = 10, minLevel = 5, npc = "N", title = "" },
    }
    local _, badRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(badRep.ok, false, "N2/N5: NaN + half-pair coords and 0% MapPins titles must FAIL")
    assertEq(badRep.status, "FAIL", "N2/N5: structural failure reports FAIL")
    assertEq(badRep.badCoords, 2, "N5: both NaN and half-pair coords counted in badCoords")
    assertEq(badRep.mapPinsLowTitleCoverage, true, "N2: <98% MapPins title coverage flagged")
    packs.map_quest_starts.entries = savedEntries

    -- Truncated live check + savedToProfile=false (with clean live API mocks so PARTIAL isn't masked by mock map misses)
    local origSetState = ns.Api.ProfileStore.SetState
    local sMap0, sItem0, sSpell0, sTitle0 = ns.Api.GameAdapters.VerifyMapExists, ns.Api.GameAdapters.VerifyItemExists, ns.Api.GameAdapters.VerifySpellExists, ns.Api.GameAdapters.GetQuestTitle
    ns.Api.GameAdapters.VerifyMapExists = function() return true end
    ns.Api.GameAdapters.VerifyItemExists = function() return true end
    ns.Api.GameAdapters.VerifySpellExists = function() return true end
    ns.Api.GameAdapters.GetQuestTitle = function() return nil end
    ns.Api.ProfileStore.SetState = function() return false end
    local _, truncRep = AUD:RunLiveAudit({ loadPacks = false, maxItemChecks = 5 })
    assertEq(truncRep.truncated.items, true, "N1: maxItemChecks cap records truncated.items=true")
    assertEq(truncRep.liveStatus, "PARTIAL", "N1: truncated live probe surfaces liveStatus='PARTIAL'")
    assertEq(truncRep.savedToProfile, false, "N5: read-only ProfileStore sets savedToProfile=false")
    ns.Api.ProfileStore.SetState = origSetState
    ns.Api.GameAdapters.VerifyMapExists = sMap0
    ns.Api.GameAdapters.VerifyItemExists = sItem0
    ns.Api.GameAdapters.VerifySpellExists = sSpell0
    ns.Api.GameAdapters.GetQuestTitle = sTitle0

    -- UNAVAILABLE live APIs -> top-level WARN (not silent PASS)
    local sMap, sItem, sSpell, sTitle = ns.Api.GameAdapters.VerifyMapExists, ns.Api.GameAdapters.VerifyItemExists, ns.Api.GameAdapters.VerifySpellExists, ns.Api.GameAdapters.GetQuestTitle
    ns.Api.GameAdapters.VerifyMapExists = function() return nil end
    ns.Api.GameAdapters.VerifyItemExists = function() return nil end
    ns.Api.GameAdapters.VerifySpellExists = function() return nil end
    ns.Api.GameAdapters.GetQuestTitle = function() return nil end
    local _, unavailRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(unavailRep.liveStatus, "UNAVAILABLE", "N1: 0 live API responses reports liveStatus='UNAVAILABLE'")
    assertEq(unavailRep.status, "WARN", "N1: UNAVAILABLE live probes elevate status to WARN")
    ns.Api.GameAdapters.VerifyMapExists = sMap
    ns.Api.GameAdapters.VerifyItemExists = sItem
    ns.Api.GameAdapters.VerifySpellExists = sSpell
    ns.Api.GameAdapters.GetQuestTitle = sTitle

    -- Faction change invalidates WorldMapOverlay pin cache (cacheKey includes faction)
    local origUF = _G.UnitFactionGroup
    _G.UnitFactionGroup = function() return "Alliance", "얼라이언스" end
    local allianceMapPins = WMO:BuildPinListForMap(1436)
    local allianceCacheKey = WMO.cachedPinKey
    _G.UnitFactionGroup = function() return "Horde", "호드" end
    local hordeMapPins = WMO:BuildPinListForMap(1436)
    local hordeCacheKey = WMO.cachedPinKey
    assert(type(allianceCacheKey) == "string" and allianceCacheKey ~= hordeCacheKey, "N5: changing player faction invalidates WorldMapOverlay cacheKey")
    assert(#allianceMapPins >= 1 and #hordeMapPins ~= #allianceMapPins, "N5: faction switch refreshes pin list without stale cache")
    _G.UnitFactionGroup = origUF
end

local origGetMapInfo = C_Map.GetMapInfo
local origGetItemInst = C_Item.GetItemInfoInstant
local origGetSpellInfo = C_Spell and C_Spell.GetSpellInfo or nil
C_Map.GetMapInfo = function(mid)
    if mid == 1453 then return nil end -- simulate unknown mapID
    return origGetMapInfo and origGetMapInfo(mid) or { name = "Map" .. tostring(mid) }
end
C_Item.GetItemInfoInstant = function(iid)
    if iid == 4643 then return nil end -- simulate unregistered itemID
    return iid
end
if C_Spell then
    C_Spell.GetSpellInfo = function(sid)
        if sid == 116 then return nil end -- simulate unknown spellID
        return { name = "Spell" .. tostring(sid) }
    end
end
local slashFn = _G.SlashCmdList["FOREVERSUITEDB"]
assert(type(slashFn) == "function", "/fsdb slash handler must exist")
slashFn("verify")
local probeRep = AUD.lastReport
assert(type(probeRep) == "table", "/fsdb verify populates lastReport")
assert(probeRep.liveMapsChecked >= 1 and probeRep.liveMapsUnknown >= 1, "Live map cross-check detects unknown mapID")
assert(probeRep.liveItemsChecked >= 1 and probeRep.liveItemsUnknown >= 1, "Live item cross-check detects unregistered itemID")
assertEq(probeRep.liveStatus, "WARN", "Live API discrepancies surface liveStatus='WARN'")
assertEq(probeRep.status, "WARN", "Live API discrepancies surface top-level status='WARN' instead of silent PASS")
C_Map.GetMapInfo = origGetMapInfo
C_Item.GetItemInfoInstant = origGetItemInst
if C_Spell then C_Spell.GetSpellInfo = origGetSpellInfo end

print("OK: 40_db_integrity_and_cross_verification")
