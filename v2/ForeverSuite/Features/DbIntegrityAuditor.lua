-- Module: Features/DbIntegrityAuditor.lua
-- Responsibility: Zero-Taint live WoW 1.60.1 DB cross-verification command (/fsdb verify).
--                 Fail-Closed on missing/disabled required packs; audits cross-pack referential integrity,
--                 placeholders, coordinate bounds (including NaN/half-pairs), level consistency, and live
--                 client API cross-checks (C_Map, C_Item, C_QuestLog, C_Spell), saving report to SavedVariables.
-- Layer: Features (uses Api/* + Domain/* only; zero raw WoW API calls; zero CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local type = type
local string_match = string.match
local string_find = string.find
local string_gmatch = string.gmatch
local string_upper = string.upper

local DATA_PACK_ADDONS = {
    "ForeverSuite_Data",
    "ForeverSuite_Data_Dungeon",
    "ForeverSuite_Data_BiS",
    "ForeverSuite_Data_Profession",
    "ForeverSuite_Data_Reward",
    "ForeverSuite_Data_Pet",
    "ForeverSuite_Data_Atlas",
    "ForeverSuite_Data_MapPins",
    "ForeverSuite_Data_Items",
    "ForeverSuite_Data_QuestExtra",
    "ForeverSuite_Data_MapExtra",
}

local REQUIRED_SUBPACKS = {
    "dungeons",
    "dungeon_bosses",
    "dungeon_quests",
    "dungeon_loot",
    "bis",
    "rewards",
    "atlas_npcs",
    "map_quest_starts",
    "item_catalog",
    "quest_routes",
}

local DbIntegrityAuditor = {
    lastReport = nil,
}
ns.Features.DbIntegrityAuditor = DbIntegrityAuditor

local VALID_UIMAP_IDS = { [947] = true, [2482] = true, [2521] = true, [2548] = true, [2652] = true, [2665] = true }
for mid = 1411, 1459 do
    VALID_UIMAP_IDS[mid] = true
end

local function IsValidUiMapID(mid)
    return type(mid) == "number" and VALID_UIMAP_IDS[mid] == true
end

local function IsPlaceholderTitle(s)
    return type(s) == "string" and string_match(s, "^아이템 #%d+$") ~= nil
end

local function IsDummyQuestTitle(s)
    if type(s) ~= "string" or s == "" then return false end
    local up = string_upper(s)
    return (string_find(up, "<UNUSED>", 1, true) ~= nil) or (string_find(up, "<NYI>", 1, true) ~= nil)
end

local function PushSample(list, val, cap)
    if #list < (cap or 12) then
        list[#list + 1] = val
    end
end

function DbIntegrityAuditor:RunLiveAudit(opts)
    opts = type(opts) == "table" and opts or {}
    if ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end

    local failedAddons = {}
    if opts.loadPacks ~= false then
        for _, addonName in ipairs(DATA_PACK_ADDONS) do
            local okLoad = ns.Api.SafeAPI.LoadDataPack(addonName)
            if okLoad == false then
                failedAddons[#failedAddons + 1] = addonName
            end
        end
    end

    local packs = (_G.ForeverSuiteData and type(_G.ForeverSuiteData.packs) == "table") and _G.ForeverSuiteData.packs or {}

    -- Fail-Closed: verify all required sub-packs are compiled sharded packs (schema 2/6) and fully complete (not legacy stub / PENDING)
    local missingRequiredPacks = {}
    local incompletePacks = {}
    local incompleteSeen = {}
    local function MarkIncomplete(tag)
        if not incompleteSeen[tag] then
            incompleteSeen[tag] = true
            incompletePacks[#incompletePacks + 1] = tag
        end
    end
    for _, reqId in ipairs(REQUIRED_SUBPACKS) do
        local rp = packs[reqId]
        if type(rp) ~= "table" or type(rp.entries) ~= "table" or #rp.entries == 0 then
            missingRequiredPacks[#missingRequiredPacks + 1] = reqId
        elseif rp._schema ~= 2 and rp._schema ~= 6 then
            MarkIncomplete(reqId .. ":legacy_stub")
        elseif rp._complete ~= true or rp._status == "PENDING" then
            MarkIncomplete(reqId .. ":pending")
        end
    end
    for pid, p in pairs(packs) do
        if type(p) == "table" and (p._schema == 2 or p._schema == 6) then
            if p._complete ~= true or p._status == "PENDING" then
                MarkIncomplete(tostring(pid) .. ":pending")
            end
        end
    end

    local packCount = 0
    local totalRows = 0
    local badCoords = 0
    local badMapIDs = 0
    local placeholderTitles = 0
    local dummyQuestTitles = 0
    local badCoordSamples = {}
    local badMapSamples = {}
    local placeholderSamples = {}
    local dummyQuestSamples = {}
    local uniqueMaps = {}

    for pid, p in pairs(packs) do
        if type(p) == "table" and type(p.entries) == "table" then
            packCount = packCount + 1
            for _, row in ipairs(p.entries) do
                totalRows = totalRows + 1
                if type(row) == "table" then
                    if row.mapID ~= nil then
                        if not IsValidUiMapID(row.mapID) then
                            badMapIDs = badMapIDs + 1
                            PushSample(badMapSamples, tostring(pid) .. "=" .. tostring(row.mapID))
                        else
                            uniqueMaps[row.mapID] = true
                        end
                    elseif row.x ~= nil or row.y ~= nil then
                        badMapIDs = badMapIDs + 1
                        PushSample(badMapSamples, tostring(pid) .. "=nil_mapID")
                    end
                    if row.x ~= nil or row.y ~= nil then
                        if type(row.x) ~= "number" or type(row.y) ~= "number" or row.x ~= row.x or row.y ~= row.y then
                            badCoords = badCoords + 1
                            PushSample(badCoordSamples, tostring(pid) .. ":" .. tostring(row.questID or row.name or "?"))
                        elseif pid == "map_reveal" then
                            if row.x < 0 or row.y < 0 or (type(row.w) == "number" and row.w <= 0) or (type(row.h) == "number" and row.h <= 0) then
                                badCoords = badCoords + 1
                                PushSample(badCoordSamples, tostring(pid) .. ":" .. tostring(row.mapID or "?"))
                            end
                        elseif row.x < 0 or row.x > 1 or row.y < 0 or row.y > 1 then
                            badCoords = badCoords + 1
                            PushSample(badCoordSamples, tostring(pid) .. ":" .. tostring(row.questID or row.name or "?"))
                        end
                    end
                    if IsPlaceholderTitle(row.title) then
                        placeholderTitles = placeholderTitles + 1
                        PushSample(placeholderSamples, tostring(pid) .. ":" .. tostring(row.itemID or "?"))
                    end
                    if IsDummyQuestTitle(row.title) then
                        dummyQuestTitles = dummyQuestTitles + 1
                        PushSample(dummyQuestSamples, tostring(pid) .. ":" .. tostring(row.questID or "?"))
                    end
                end
            end
        end
    end

    -- 1. Cross-pack referential integrity: BiS / DungeonLoot / Rewards -> item_catalog (Fail-Closed: never skipped!)
    local itemCatalogSet = {}
    local catPack = packs.item_catalog
    if type(catPack) == "table" and type(catPack.entries) == "table" then
        for _, r in ipairs(catPack.entries) do
            if type(r) == "table" and type(r.itemID) == "number" and r.itemID > 0 then
                itemCatalogSet[r.itemID] = r.title or true
            end
        end
    end
    local missingCatalogItems = 0
    local missingCatalogSamples = {}
    for _, refPid in ipairs({ "bis", "dungeon_loot", "rewards" }) do
        local rp = packs[refPid]
        if type(rp) == "table" and type(rp.entries) == "table" then
            for _, r in ipairs(rp.entries) do
                if type(r) == "table" and type(r.itemID) == "number" and r.itemID > 0 and not itemCatalogSet[r.itemID] then
                    missingCatalogItems = missingCatalogItems + 1
                    PushSample(missingCatalogSamples, refPid .. "#" .. tostring(r.itemID))
                end
            end
        end
    end

    -- 2. MapPins integrity (minLevel <= level, Korean title presence, exact duplicates) & quest_routes dup notes
    local mpTotal, mpWithTitle, mpLevelInversions, mpExactDups = 0, 0, 0, 0
    local mpPack = packs.map_quest_starts
    if type(mpPack) == "table" and type(mpPack.entries) == "table" then
        local seenMp = {}
        for _, r in ipairs(mpPack.entries) do
            if type(r) == "table" then
                mpTotal = mpTotal + 1
                if type(r.title) == "string" and r.title ~= "" then
                    mpWithTitle = mpWithTitle + 1
                end
                if type(r.minLevel) == "number" and type(r.level) == "number" and r.level > 0 and r.minLevel > r.level then
                    mpLevelInversions = mpLevelInversions + 1
                end
                local dk = tostring(r.mapID) .. ":" .. tostring(r.questID) .. ":" .. tostring(r.npc) .. ":" .. tostring(r.x) .. ":" .. tostring(r.y)
                if seenMp[dk] then
                    mpExactDups = mpExactDups + 1
                else
                    seenMp[dk] = true
                end
            end
        end
    end

    local dupRouteNotes = 0
    local qrPack = packs.quest_routes
    if type(qrPack) == "table" and type(qrPack.entries) == "table" then
        for _, r in ipairs(qrPack.entries) do
            if type(r) == "table" and type(r.note) == "string" and string_find(r.note, " / ", 1, true) then
                local seen = {}
                for part in string_gmatch(r.note, "([^/]+)") do
                    local tr = string_match(part, "^%s*(.-)%s*$")
                    if seen[tr] then
                        dupRouteNotes = dupRouteNotes + 1
                        break
                    end
                    seen[tr] = true
                end
            end
        end
    end

    -- 3. Live WoW 1.60.1 Client API Cross-Checks (read-only, C_Secrets safe)
    local liveMapsChecked, liveMapsUnknown = 0, 0
    local unknownMapSamples = {}
    if type(ns.Api.GameAdapters.VerifyMapExists) == "function" then
        for mid in pairs(uniqueMaps) do
            local ok = ns.Api.GameAdapters.VerifyMapExists(mid)
            if ok ~= nil then
                liveMapsChecked = liveMapsChecked + 1
                if ok == false then
                    liveMapsUnknown = liveMapsUnknown + 1
                    PushSample(unknownMapSamples, mid)
                end
            end
        end
    end

    local liveItemsChecked, liveItemsUnknown, itemsTruncated = 0, 0, false
    local unknownItemSamples = {}
    if type(ns.Api.GameAdapters.VerifyItemExists) == "function" then
        local maxItemChecks = tonumber(opts.maxItemChecks) or 10000
        for iid in pairs(itemCatalogSet) do
            if liveItemsChecked >= maxItemChecks then
                itemsTruncated = true
                break
            end
            local ok = ns.Api.GameAdapters.VerifyItemExists(iid)
            if ok ~= nil then
                liveItemsChecked = liveItemsChecked + 1
                if ok == false then
                    liveItemsUnknown = liveItemsUnknown + 1
                    PushSample(unknownItemSamples, iid)
                end
            end
        end
    end

    local liveSpellsChecked, liveSpellsUnknown, spellsTruncated = 0, 0, false
    local unknownSpellSamples = {}
    local spPack = packs.training_spells
    if type(ns.Api.GameAdapters.VerifySpellExists) == "function" and type(spPack) == "table" and type(spPack.entries) == "table" then
        local maxSpellChecks = tonumber(opts.maxSpellChecks) or 2000
        local seenSp = {}
        for _, r in ipairs(spPack.entries) do
            if liveSpellsChecked >= maxSpellChecks then
                spellsTruncated = true
                break
            end
            if type(r) == "table" and type(r.spellID) == "number" and r.spellID > 0 and not seenSp[r.spellID] then
                seenSp[r.spellID] = true
                local ok = ns.Api.GameAdapters.VerifySpellExists(r.spellID)
                if ok ~= nil then
                    liveSpellsChecked = liveSpellsChecked + 1
                    if ok == false then
                        liveSpellsUnknown = liveSpellsUnknown + 1
                        PushSample(unknownSpellSamples, r.spellID)
                    end
                end
            end
        end
    end

    local liveQuestsChecked, liveQuestTitleMismatches, questsTruncated = 0, 0, false
    local questMismatchSamples = {}
    if type(ns.Api.GameAdapters.GetQuestTitle) == "function" and type(mpPack) == "table" and type(mpPack.entries) == "table" then
        local maxQuestChecks = tonumber(opts.maxQuestChecks) or 4000
        local seenQ = {}
        for _, r in ipairs(mpPack.entries) do
            if liveQuestsChecked >= maxQuestChecks then
                questsTruncated = true
                break
            end
            if type(r) == "table" and type(r.questID) == "number" and r.questID > 0 and not seenQ[r.questID] then
                seenQ[r.questID] = true
                local liveT = ns.Api.GameAdapters.GetQuestTitle(r.questID)
                if type(liveT) == "string" and liveT ~= "" then
                    liveQuestsChecked = liveQuestsChecked + 1
                    if type(r.title) == "string" and r.title ~= "" and r.title ~= liveT then
                        liveQuestTitleMismatches = liveQuestTitleMismatches + 1
                        PushSample(questMismatchSamples, tostring(r.questID) .. ":" .. r.title .. " != " .. liveT)
                    end
                end
            end
        end
    end

    local incomplete = (#missingRequiredPacks > 0) or (#incompletePacks > 0) or (#failedAddons > 0) or (packCount == 0) or (totalRows == 0)
    local mapPinsLowTitleCoverage = (mpTotal == 0) or (mpWithTitle < math.floor(mpTotal * 0.98))
    local hardIssues = badCoords + badMapIDs + placeholderTitles + dummyQuestTitles + missingCatalogItems + mpLevelInversions + mpExactDups + dupRouteNotes + (mapPinsLowTitleCoverage and 1 or 0)
    local liveTotalChecked = liveMapsChecked + liveItemsChecked + liveSpellsChecked + liveQuestsChecked
    local liveIssues = liveMapsUnknown + liveItemsUnknown + liveSpellsUnknown + liveQuestTitleMismatches
    local liveMissingCategories = {}
    if next(uniqueMaps) ~= nil and liveMapsChecked == 0 then liveMissingCategories[#liveMissingCategories + 1] = "maps" end
    if next(itemCatalogSet) ~= nil and liveItemsChecked == 0 then liveMissingCategories[#liveMissingCategories + 1] = "items" end
    if type(spPack) == "table" and type(spPack.entries) == "table" and #spPack.entries > 0 and liveSpellsChecked == 0 then
        liveMissingCategories[#liveMissingCategories + 1] = "spells"
    end
    local anyTruncated = itemsTruncated or spellsTruncated or questsTruncated
    local livePartial = anyTruncated or (#liveMissingCategories > 0)
    local liveStatus = (liveTotalChecked == 0) and "UNAVAILABLE" or ((liveIssues > 0) and "WARN" or (livePartial and "PARTIAL" or "PASS"))
    local status = incomplete and "INCOMPLETE"
        or ((hardIssues > 0) and "FAIL"
        or (((liveStatus == "WARN") or (liveStatus == "UNAVAILABLE")) and "WARN" or "PASS"))

    local report = {
        ok = (not incomplete) and (hardIssues == 0),
        status = status,
        liveStatus = liveStatus,
        packsLoaded = packCount,
        totalRows = totalRows,
        failedAddons = failedAddons,
        missingRequiredPacks = missingRequiredPacks,
        incompletePacks = incompletePacks,
        hardIssues = hardIssues,
        badCoords = badCoords,
        badCoordSamples = badCoordSamples,
        badMapIDs = badMapIDs,
        badMapSamples = badMapSamples,
        placeholderTitles = placeholderTitles,
        placeholderSamples = placeholderSamples,
        dummyQuestTitles = dummyQuestTitles,
        dummyQuestSamples = dummyQuestSamples,
        missingCatalogItems = missingCatalogItems,
        missingCatalogSamples = missingCatalogSamples,
        dupRouteNotes = dupRouteNotes,
        mapPinsTotal = mpTotal,
        mapPinsWithTitle = mpWithTitle,
        mapPinsLowTitleCoverage = mapPinsLowTitleCoverage,
        mapPinsLevelInversions = mpLevelInversions,
        mapPinsExactDups = mpExactDups,
        liveMapsChecked = liveMapsChecked,
        liveMapsUnknown = liveMapsUnknown,
        unknownMapSamples = unknownMapSamples,
        liveItemsChecked = liveItemsChecked,
        liveItemsUnknown = liveItemsUnknown,
        unknownItemSamples = unknownItemSamples,
        liveSpellsChecked = liveSpellsChecked,
        liveSpellsUnknown = liveSpellsUnknown,
        unknownSpellSamples = unknownSpellSamples,
        liveQuestsChecked = liveQuestsChecked,
        liveQuestTitleMismatches = liveQuestTitleMismatches,
        questMismatchSamples = questMismatchSamples,
        liveMissingCategories = liveMissingCategories,
        truncated = {
            items = itemsTruncated,
            spells = spellsTruncated,
            quests = questsTruncated,
        },
        savedToProfile = false,
    }
    self.lastReport = report
    if ns.Api and ns.Api.ProfileStore and type(ns.Api.ProfileStore.SetState) == "function" then
        report.savedToProfile = (ns.Api.ProfileStore:SetState("lastDbVerifyReport", report) ~= false)
    end
    return true, report
end

function DbIntegrityAuditor:PrintReport(report)
    if type(report) ~= "table" then return end
    local statusTxt
    if report.status == "INCOMPLETE" then
        statusTxt = "불완전(누락 " .. tostring(#(report.missingRequiredPacks or {}))
            .. " · 미완/레거시 " .. tostring(#(report.incompletePacks or {}))
            .. " · 로드실패 " .. tostring(#(report.failedAddons or {})) .. ")"
    elseif report.status == "FAIL" then
        statusTxt = "실패(" .. tostring(report.hardIssues) .. "건)"
    elseif report.status == "WARN" then
        statusTxt = (report.liveStatus == "UNAVAILABLE") and "주의(실기 API 미응답)" or "주의(실기 API 차이 존재)"
    else
        statusTxt = (report.liveStatus == "PARTIAL") and "정상(PASS · 일부 제한/미응답)" or "정상(PASS)"
    end
    ns.Api.SafeAPI.Print(
        "[DB 검증 " .. statusTxt .. "] 팩 " .. tostring(report.packsLoaded)
        .. "개 · 총 " .. tostring(report.totalRows) .. "행 · 카탈로그 누락 " .. tostring(report.missingCatalogItems)
        .. " · 플레이스홀더 " .. tostring(report.placeholderTitles)
        .. " · 더미퀘 " .. tostring(report.dummyQuestTitles or 0)
        .. " · 좌표오류 " .. tostring(report.badCoords)
    )
    ns.Api.SafeAPI.Print(
        "  월드맵 핀 제목: " .. tostring(report.mapPinsWithTitle) .. "/" .. tostring(report.mapPinsTotal)
        .. " · 레벨역전 " .. tostring(report.mapPinsLevelInversions)
        .. " · 중복 " .. tostring(report.mapPinsExactDups)
    )
    local truncParts = {}
    if type(report.truncated) == "table" then
        if report.truncated.items then truncParts[#truncParts + 1] = "아이템" end
        if report.truncated.spells then truncParts[#truncParts + 1] = "스킬" end
        if report.truncated.quests then truncParts[#truncParts + 1] = "퀘스트" end
    end
    local truncNote = (#truncParts > 0) and (" [상한절삭: " .. table.concat(truncParts, ",") .. "]") or ""
    local missCatNote = (#(report.liveMissingCategories or {}) > 0)
        and (" [미응답 범주: " .. table.concat(report.liveMissingCategories, ",") .. "]") or ""
    ns.Api.SafeAPI.Print(
        "  실기 API 대조(" .. tostring(report.liveStatus or "?") .. "): 맵 " .. tostring(report.liveMapsChecked)
        .. "개(미확인 " .. tostring(report.liveMapsUnknown)
        .. ") · 아이템 " .. tostring(report.liveItemsChecked) .. "개(미확인 " .. tostring(report.liveItemsUnknown)
        .. ") · 스킬 " .. tostring(report.liveSpellsChecked or 0) .. "개(미확인 " .. tostring(report.liveSpellsUnknown or 0)
        .. ") · 퀘스트 제목 " .. tostring(report.liveQuestsChecked) .. "개(차이 " .. tostring(report.liveQuestTitleMismatches) .. ")"
        .. truncNote .. missCatNote
    )
    if #(report.missingRequiredPacks or {}) > 0 then
        ns.Api.SafeAPI.Print("  [누락 필수 팩] " .. table.concat(report.missingRequiredPacks, ", "))
    end
    if #(report.failedAddons or {}) > 0 then
        ns.Api.SafeAPI.Print("  [로드 실패 애드온] " .. table.concat(report.failedAddons, ", "))
    end
    if #(report.incompletePacks or {}) > 0 then
        ns.Api.SafeAPI.Print("  [미완/레거시 팩] " .. table.concat(report.incompletePacks, ", "))
    end
    if report.savedToProfile == false then
        ns.Api.SafeAPI.Print("  [안내] 읽기 전용 프로필 상태여서 검증 리포트를 SavedVariables에 저장하지 못했습니다.")
    end
end
