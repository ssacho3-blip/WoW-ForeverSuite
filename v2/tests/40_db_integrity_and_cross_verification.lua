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

------------------------------------------------------------------------
-- 6. v6.5.8 Regressions: 0 <UNUSED>/<NYI> dummy quests, live icon/name fallback,
--    optional PENDING pack, Secret name -> nil, and per-category liveMissingCategories
------------------------------------------------------------------------
assertEq(rep.dummyQuestTitles, 0, "v6.5.8: 0 <UNUSED>/<NYI> Blizzard dummy quests across all compiled packs")

do
    local packs = _G.ForeverSuiteData.packs
    -- Dummy quest Fail-Closed check
    local cq = packs.class_quests
    assert(type(cq) == "table" and type(cq.entries) == "table" and #cq.entries >= 600, "v6.5.8: class_quests loaded with >=600 clean rows")
    cq.entries[#cq.entries + 1] = { questID = 999999, title = "<NYI> Test Quest" }
    local _, dummyRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(dummyRep.ok, false, "v6.5.8: <NYI> dummy quest fails live audit")
    assertEq(dummyRep.status, "FAIL", "v6.5.8: <NYI> dummy quest elevates status to FAIL")
    assert(dummyRep.dummyQuestTitles >= 1, "v6.5.8: dummyQuestTitles counts <NYI> quest")
    cq.entries[#cq.entries] = nil

    -- Optional sharded pack PENDING -> INCOMPLETE
    local hp = packs.hunter_pets
    if type(hp) == "table" then
        local savedC, savedS = hp._complete, hp._status
        hp._complete = false
        hp._status = "PENDING"
        local _, optPendRep = AUD:RunLiveAudit({ loadPacks = false })
        assertEq(optPendRep.ok, false, "v6.5.8: optional sharded pack PENDING must fail closed")
        assertEq(optPendRep.status, "INCOMPLETE", "v6.5.8: optional sharded pack PENDING reports INCOMPLETE")
        hp._complete, hp._status = savedC, savedS
    end

    -- Per-category liveMissingCategories: maps responds, items & spells return nil -> PARTIAL
    local sMap1, sItem1, sSpell1, sTitle1 = ns.Api.GameAdapters.VerifyMapExists, ns.Api.GameAdapters.VerifyItemExists, ns.Api.GameAdapters.VerifySpellExists, ns.Api.GameAdapters.GetQuestTitle
    ns.Api.GameAdapters.VerifyMapExists = function() return true end
    ns.Api.GameAdapters.VerifyItemExists = function() return nil end
    ns.Api.GameAdapters.VerifySpellExists = function() return nil end
    ns.Api.GameAdapters.GetQuestTitle = function() return nil end
    local _, partCatRep = AUD:RunLiveAudit({ loadPacks = false })
    assertEq(partCatRep.liveStatus, "PARTIAL", "v6.5.8: partial live API availability surfaces liveStatus='PARTIAL'")
    assert(#(partCatRep.liveMissingCategories or {}) >= 2, "v6.5.8: liveMissingCategories records missing items & spells categories")
    ns.Api.GameAdapters.VerifyMapExists = sMap1
    ns.Api.GameAdapters.VerifyItemExists = sItem1
    ns.Api.GameAdapters.VerifySpellExists = sSpell1
    ns.Api.GameAdapters.GetQuestTitle = sTitle1

    -- Live item icon & name fallbacks (verified WoW 1.60.1 C_Item.GetItemInfoInstant / C_Item.GetItemInfo + C_Secrets safety)
    local origInst2 = C_Item.GetItemInfoInstant
    local origInfo2 = C_Item.GetItemInfo
    C_Item.GetItemInfoInstant = function(id)
        if id == 235893 then return 235893, "Armor", "Miscellaneous", "INVTYPE_HOLDABLE", 133738 end
        return origInst2 and origInst2(id)
    end
    C_Item.GetItemInfo = function(id)
        if id == 111111 then return "링켄의 철제 장화" end
        if id == 222222 then return "실기에서 덮어쓰면 안됨" end
        return origInfo2 and origInfo2(id)
    end
    assertEq(ns.Api.GameAdapters.GetItemIconSafe(235893, ""), 133738, "v6.5.8: GetItemIconSafe resolves live C_Item.GetItemInfoInstant icon for items with empty catalog icon")
    assertEq(ns.Api.GameAdapters.ResolveItemDisplayName(111111, "Linken's Boots of Iron"), "링켄의 철제 장화", "v6.5.8: ResolveItemDisplayName upgrades ASCII-only English title via live client Korean name")
    assertEq(ns.Api.GameAdapters.ResolveItemDisplayName(222222, "이미 한글 아이템"), "이미 한글 아이템", "v6.5.8: ResolveItemDisplayName preserves compiled Korean title without live override")
    C_Item.GetItemInfoInstant = origInst2
    C_Item.GetItemInfo = origInfo2

    -- N4: Secret map/spell name returns nil (unverifiable), NEVER false (missing)
    local origIsSec = ns.Api.SafeAPI.IsSecret
    local origGetMap2 = C_Map.GetMapInfo
    local origGetSpell2 = C_Spell and C_Spell.GetSpellInfo or nil
    local secretToken = "__SECRET_NAME__"
    ns.Api.SafeAPI.IsSecret = function(v) return v == secretToken or (origIsSec and origIsSec(v)) end
    C_Map.GetMapInfo = function() return { name = secretToken } end
    assertEq(ns.Api.GameAdapters.VerifyMapExists(1436), nil, "v6.5.8 N4: Secret map name returns nil (unverifiable), not false")
    if C_Spell then
        C_Spell.GetSpellInfo = function() return { name = secretToken } end
        assertEq(ns.Api.GameAdapters.VerifySpellExists(116), nil, "v6.5.8 N4: Secret spell name returns nil (unverifiable), not false")
        C_Spell.GetSpellInfo = origGetSpell2
    end
    C_Map.GetMapInfo = origGetMap2
    ns.Api.SafeAPI.IsSecret = origIsSec
end

------------------------------------------------------------------------
-- 7. v6.5.9 Regressions: GodJohnson 6.8 DB upgrade, ClassQuestLateData354 (+329),
--    ItemTranslation445 (10,103), and WoW Forever 1.60.1.71139 manifest sync
------------------------------------------------------------------------
do
    local packs = _G.ForeverSuiteData.packs
    local man = _G.ForeverSuiteData.manifest
    assert(type(man) == "table", "v6.5.9: ForeverSuiteData.manifest loaded")
    assertEq(man.builtForBuild, "71139", "v6.5.9: manifest builtForBuild synced to live 1.60.1.71139")
    assert(type(man.upstreamSource) == "string" and string.find(man.upstreamSource, "^GodJohnson%-6%.") ~= nil, "v6.5.9+: manifest upstreamSource tracks GodJohnson 6.x (got=" .. tostring(man.upstreamSource) .. ")")
    assert(#(packs.class_quests and packs.class_quests.entries or {}) >= 950, "v6.5.9: class_quests includes ClassQuestLateData354 (>=950 rows)")
    assert(#(packs.item_translations and packs.item_translations.entries or {}) >= 10000, "v6.5.9: item_translations includes expanded ItemTranslation445 (>=10,000 rows)")
    assert(#(packs.dungeon_loot and packs.dungeon_loot.entries or {}) >= 5357, "v6.5.9: dungeon_loot updated from GJ 6.8 (>=5,357 rows)")
    assert(#(packs.item_catalog and packs.item_catalog.entries or {}) >= 6862, "v6.5.9: item_catalog updated from GJ 6.8 (>=6,862 rows)")

    -- Row-level assertions for ClassQuestLateData354 englishName354 fallback, ItemTranslation445, and rewards schema
    local lateQuest = nil
    for _, q in ipairs(packs.class_quests.entries) do
        if q.questID == 97185 then lateQuest = q break end
    end
    assert(type(lateQuest) == "table", "v6.5.9: ClassQuestLateData354 questID=97185 must exist in class_quests")
    assertEq(lateQuest.title, "정의와 응보", "v6.5.9: questID=97185 Korean title preserved")
    assertEq(lateQuest.altName, "Justice and Retribution", "v6.5.9: questID=97185 englishName354 fallback preserved in altName")

    local foundTrans = nil
    for _, tr in ipairs(packs.item_translations.entries) do
        if tr.kind == "item" and tr.itemID == 246062 then foundTrans = tr break end
    end
    assert(type(foundTrans) == "table", "v6.5.9: expanded ItemTranslation445 itemID=246062 must exist")
    assertEq(foundTrans.ko, "심문관의 안면보호대", "v6.5.9: itemID=246062 Korean translation matches GJ 6.8")

    local rewNonEmpty = 0
    for _, rw in ipairs(packs.rewards.entries) do
        assert(type(rw.title) == "string" and rw.title ~= "", "v6.5.9: every rewards row must have non-empty title")
        rewNonEmpty = rewNonEmpty + 1
    end
    assert(rewNonEmpty >= 1540, "v6.5.9: all >=1540 rewards rows verified non-empty")
end

print("OK: 40_db_integrity_and_cross_verification")
