-- Module: Api/Adapters/Map.lua
-- Responsibility: Strangler Fig adapter slice (Map) attached to ns.Api.GameAdapters.
-- Layer: Api
local _, ns = ...
local SafeAPI = ns.Api.SafeAPI
local UNAVAILABLE = SafeAPI.UNAVAILABLE
local GameAdapters = ns.Api.GameAdapters
local IsTruthy = GameAdapters._IsTruthy
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local tostring = tostring
local string_match = string.match

function GameAdapters.GetPlayerZoneText()
    local z = SafeAPI.SafeRead(_G.GetRealZoneText)
    if z ~= UNAVAILABLE and type(z) == "string" and z ~= "" then
        return z
    end
    if z == UNAVAILABLE then
        local z2 = SafeAPI.SafeRead(_G.GetZoneText)
        if z2 ~= UNAVAILABLE and type(z2) == "string" and z2 ~= "" then
            return z2
        end
    end
    return ""
end

function GameAdapters.GetPlayerZoneContext()
    local aliases, seen = {}, {}
    local function addAlias(raw)
        if raw ~= UNAVAILABLE and (not SafeAPI.IsSecret(raw)) and type(raw) == "string" and raw ~= "" and not seen[raw] then
            seen[raw] = true
            aliases[#aliases + 1] = raw
        end
    end

    local realZ = SafeAPI.SafeRead(_G.GetRealZoneText)
    local zoneZ = SafeAPI.SafeRead(_G.GetZoneText)
    local subZ = SafeAPI.SafeRead(_G.GetSubZoneText)
    addAlias(realZ)
    addAlias(zoneZ)
    addAlias(subZ)

    local mapID, parentMapID = nil, nil
    local zoneMapType = (_G.Enum and _G.Enum.UIMapType and _G.Enum.UIMapType.Zone) or 3
    if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
        local mid = SafeAPI.SafeRead(C_Map.GetBestMapForUnit, "player")
        if mid ~= UNAVAILABLE and type(mid) == "number" and mid > 0 then
            mapID = mid
            if type(C_Map.GetMapInfo) == "function" then
                local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mid)
                if info ~= UNAVAILABLE and type(info) == "table" then
                    addAlias(info.name)
                    local pMid = (not SafeAPI.IsSecret(info.parentMapID)) and info.parentMapID or nil
                    if type(pMid) == "number" and pMid > 0 and pMid ~= mid then
                        local pInfo = SafeAPI.SafeRead(C_Map.GetMapInfo, pMid)
                        -- Include parent map ONLY when parent is a Zone (Enum.UIMapType.Zone == 3), never Continent(2)/World(1)/Cosmic(0)
                        if pInfo ~= UNAVAILABLE and type(pInfo) == "table"
                            and (not SafeAPI.IsSecret(pInfo.mapType)) and pInfo.mapType == zoneMapType
                        then
                            parentMapID = pMid
                            addAlias(pInfo.name)
                        end
                    end
                end
            end
        end
    end

    local localQuestIDs = {}
    local function collectMapPOIs(mid)
        if not (mid and mid > 0 and _G.C_QuestLog and type(_G.C_QuestLog.GetQuestsOnMap) == "function") then
            return
        end
        local rows = SafeAPI.SafeRead(_G.C_QuestLog.GetQuestsOnMap, mid)
        if rows == UNAVAILABLE or type(rows) ~= "table" then
            return
        end
        for i = 1, #rows do
            local r = rows[i]
            if type(r) == "table" and (not SafeAPI.IsSecret(r.questID)) and type(r.questID) == "number" and r.questID > 0 then
                local isStart = (not SafeAPI.IsSecret(r.isQuestStart)) and (r.isQuestStart == true)
                local depth = (not SafeAPI.IsSecret(r.childDepth)) and r.childDepth or 0
                local rMap = (not SafeAPI.IsSecret(r.mapID)) and r.mapID or nil
                if (not isStart) and (type(depth) ~= "number" or depth == 0) and (rMap == nil or rMap == mid) then
                    localQuestIDs[r.questID] = true
                end
            end
        end
    end
    collectMapPOIs(mapID)
    collectMapPOIs(parentMapID)

    local primary = aliases[1] or ""
    return {
        zone = primary,
        aliases = aliases,
        mapID = mapID,
        parentMapID = parentMapID,
        localQuestIDs = localQuestIDs,
    }
end

function GameAdapters.GetPlayerPosition()
    if not (C_Map and type(C_Map.GetBestMapForUnit) == "function" and type(C_Map.GetPlayerMapPosition) == "function") then
        return nil
    end
    local mapID = SafeAPI.SafeRead(C_Map.GetBestMapForUnit, "player")
    if mapID == UNAVAILABLE or type(mapID) ~= "number" or mapID <= 0 then
        return nil
    end
    local pos = SafeAPI.SafeRead(C_Map.GetPlayerMapPosition, mapID, "player")
    if pos == UNAVAILABLE or type(pos) ~= "table" then
        return nil
    end
    local x, y = pos.x, pos.y
    if (x == nil or y == nil) and type(pos.GetXY) == "function" then
        local okXY, gx, gy = pcall(pos.GetXY, pos)
        if okXY then x, y = gx, gy end
    end
    if SafeAPI.IsSecret(x) or SafeAPI.IsSecret(y) or type(x) ~= "number" or type(y) ~= "number" then
        return nil
    end
    -- Honest facing: nil if unavailable (never fabricates 0 / North)
    local facing = SafeAPI.SafeRead(_G.GetPlayerFacing)
    return {
        mapID = mapID,
        x = x,
        y = y,
        facing = (facing ~= UNAVAILABLE and type(facing) == "number") and facing or nil,
    }
end

function GameAdapters.GetZoneLayerID(unit)
    if type(_G.UnitGUID) ~= "function" then
        return nil
    end
    local guid = SafeAPI.SafeRead(_G.UnitGUID, unit or "target")
    if guid == UNAVAILABLE or type(guid) ~= "string" then
        return nil
    end
    local zoneUID = string_match(guid, "^%a+%-%d+%-%d+%-%d+%-(%d+)%-")
    return zoneUID and tonumber(zoneUID) or nil
end

function GameAdapters.GetInstanceContext()
    if type(_G.IsInInstance) ~= "function" then
        return nil, nil, nil, nil, ""
    end
    local ok, inInst, instType = pcall(_G.IsInInstance)
    if (not ok) or SafeAPI.IsSecret(inInst) or SafeAPI.IsSecret(instType) then
        return nil, nil, nil, nil, ""
    end
    local instName = ""
    local instanceID = nil
    if type(_G.GetInstanceInfo) == "function" then
        local okN, rawName, _, _, _, _, _, _, rawInstID = pcall(_G.GetInstanceInfo)
        if okN then
            if (not SafeAPI.IsSecret(rawName)) and type(rawName) == "string" then
                instName = rawName
            end
            if (not SafeAPI.IsSecret(rawInstID)) and type(rawInstID) == "number" and rawInstID > 0 then
                instanceID = rawInstID
            end
        end
    end
    local subZone = ""
    if type(_G.GetSubZoneText) == "function" then
        local sz = SafeAPI.SafeRead(_G.GetSubZoneText)
        if sz ~= UNAVAILABLE and type(sz) == "string" then
            subZone = sz
        end
    end
    return IsTruthy(inInst), (type(instType) == "string" and instType or "none"), instName, instanceID, subZone
end

-- v6.10.0: Secret-safe saved instance lockout boss kill reader (raids / locked heroics).
-- Returns list of killed boss names for the matching locked instance (empty list when unlocked/unavailable).
function GameAdapters.GetSavedInstanceBossKills(targetInstID, targetInstName)
    local out = {}
    if type(_G.GetNumSavedInstances) ~= "function" or type(_G.GetSavedInstanceInfo) ~= "function"
        or type(_G.GetSavedInstanceEncounterInfo) ~= "function"
    then
        return out
    end
    local num = SafeAPI.SafeRead(_G.GetNumSavedInstances)
    if num == UNAVAILABLE or type(num) ~= "number" or num <= 0 then
        return out
    end
    for i = 1, num do
        local ok, name, _, _, _, locked, _, _, _, _, _, numEncounters, _, _, savedInstID = pcall(_G.GetSavedInstanceInfo, i)
        if ok and (not SafeAPI.IsSecret(locked)) and locked == true then
            local idMatch = (type(targetInstID) == "number" and targetInstID > 0
                and (not SafeAPI.IsSecret(savedInstID)) and savedInstID == targetInstID)
            local nameMatch = (not idMatch) and type(targetInstName) == "string" and targetInstName ~= ""
                and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name == targetInstName
            if (idMatch or nameMatch) and (not SafeAPI.IsSecret(numEncounters)) and type(numEncounters) == "number" and numEncounters > 0 then
                for eIdx = 1, numEncounters do
                    local okE, bossName, _, isKilled = pcall(_G.GetSavedInstanceEncounterInfo, i, eIdx)
                    if okE and (not SafeAPI.IsSecret(isKilled)) and isKilled == true
                        and (not SafeAPI.IsSecret(bossName)) and type(bossName) == "string" and bossName ~= ""
                    then
                        out[#out + 1] = bossName
                    end
                end
                break
            end
        end
    end
    return out
end

local mapWorldSizeCache = {}

local function IsFinitePositive(n)
    return type(n) == "number" and n > 0 and n == n and n < math.huge
end

-- Zero-Fabrication zone world dimensions in yards via Blizzard C_Map.GetMapWorldSize / GetWorldPosFromMapPos.
-- Returns (widthYards, heightYards) or (nil, nil) when unavailable (never fabricates fake zone sizes).
function GameAdapters.GetMapWorldSize(mapID)
    if SafeAPI.IsSecret(mapID) or type(mapID) ~= "number" or mapID <= 0 then
        return nil, nil
    end
    local cached = mapWorldSizeCache[mapID]
    if cached ~= nil then
        if cached == false then
            return nil, nil
        end
        return cached[1], cached[2]
    end
    local queriedClean = false
    if C_Map and type(C_Map.GetMapWorldSize) == "function" then
        local ok, w, h = pcall(C_Map.GetMapWorldSize, mapID)
        if ok and (not SafeAPI.IsSecret(w)) and (not SafeAPI.IsSecret(h)) then
            queriedClean = true
            if IsFinitePositive(w) and IsFinitePositive(h) then
                mapWorldSizeCache[mapID] = { w, h }
                return w, h
            end
        end
    end
    if C_Map and type(C_Map.GetWorldPosFromMapPos) == "function" and type(_G.CreateVector2D) == "function" then
        local okV0, v0 = pcall(_G.CreateVector2D, 0, 0)
        local okV1, v1 = pcall(_G.CreateVector2D, 1, 1)
        if okV0 and okV1 and v0 and v1 then
            local ok0, _, p0 = pcall(C_Map.GetWorldPosFromMapPos, mapID, v0)
            local ok1, _, p1 = pcall(C_Map.GetWorldPosFromMapPos, mapID, v1)
            if ok0 and ok1 and type(p0) == "table" and type(p1) == "table" then
                local x0, y0 = p0.x, p0.y
                local x1, y1 = p1.x, p1.y
                if (not SafeAPI.IsSecret(x0)) and (not SafeAPI.IsSecret(y0))
                    and (not SafeAPI.IsSecret(x1)) and (not SafeAPI.IsSecret(y1))
                    and type(x0) == "number" and type(y0) == "number"
                    and type(x1) == "number" and type(y1) == "number"
                then
                    queriedClean = true
                    local w = math.abs(y1 - y0)
                    local h = math.abs(x1 - x0)
                    if IsFinitePositive(w) and IsFinitePositive(h) then
                        mapWorldSizeCache[mapID] = { w, h }
                        return w, h
                    end
                end
            end
        end
    end
    if queriedClean then
        mapWorldSizeCache[mapID] = false
    end
    return nil, nil
end

function GameAdapters.ClearMapWorldSizeCache()
    for k in pairs(mapWorldSizeCache) do
        mapWorldSizeCache[k] = nil
    end
end

-- Returns true if mapID is a Zone/Dungeon/Micro/Orphan map (not Cosmic=0, World=1, or Continent=2).
-- When C_Map.GetMapInfo is unavailable or has no mapType field, defaults to true so minimal environments still work.
function GameAdapters.IsZoneLevelMap(mapID)
    if SafeAPI.IsSecret(mapID) or type(mapID) ~= "number" or mapID <= 0 then
        return false
    end
    if C_Map and type(C_Map.GetMapInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mapID)
        if info ~= UNAVAILABLE and type(info) == "table"
            and (not SafeAPI.IsSecret(info.mapType)) and type(info.mapType) == "number"
        then
            local zoneType = (_G.Enum and _G.Enum.UIMapType and _G.Enum.UIMapType.Zone) or 3
            return info.mapType >= zoneType
        end
    end
    return true
end

function GameAdapters.GetMapName(mapID)
    if type(mapID) ~= "number" or mapID <= 0 then return nil end
    if C_Map and type(C_Map.GetMapInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mapID)
        if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.name) and type(info.name) == "string" then
            return info.name
        end
    end
    return nil
end

local function IsValidWaypoint(m, x, y)
    if SafeAPI.IsSecret(m) or SafeAPI.IsSecret(x) or SafeAPI.IsSecret(y) then
        return false
    end
    if type(m) ~= "number" or m <= 0 or math.floor(m) ~= m then
        return false
    end
    if type(x) ~= "number" or type(y) ~= "number" then
        return false
    end
    if x < 0 or x > 1 or y < 0 or y > 1 then
        return false
    end
    return (x > 0 or y > 0)
end

local function ReadQuestTitleSafe(questID)
    if C_QuestLog and type(C_QuestLog.GetTitleForQuestID) == "function" then
        local t = SafeAPI.SafeRead(C_QuestLog.GetTitleForQuestID, questID)
        if t ~= UNAVAILABLE and type(t) == "string" and t ~= "" then
            return t
        end
    end
    if C_QuestLog and type(C_QuestLog.GetLogIndexForQuestID) == "function" and type(C_QuestLog.GetInfo) == "function" then
        local idx = SafeAPI.SafeRead(C_QuestLog.GetLogIndexForQuestID, questID)
        if idx ~= UNAVAILABLE and type(idx) == "number" and idx > 0 then
            local info = SafeAPI.SafeRead(C_QuestLog.GetInfo, idx)
            if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.title) and type(info.title) == "string" and info.title ~= "" then
                return info.title
            end
        end
    end
    return nil
end

function GameAdapters.GetQuestTitle(questID)
    if type(questID) ~= "number" or questID <= 0 then return nil end
    return ReadQuestTitleSafe(questID)
end

-- Live WoW 1.60.1 client cross-verification probes (Zero-Taint read-only, C_Secrets safe)
function GameAdapters.VerifyMapExists(mapID)
    if type(mapID) ~= "number" or mapID <= 0 then return nil end
    if C_Map and type(C_Map.GetMapInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mapID)
        if info == UNAVAILABLE then return nil end
        if type(info) == "table" then
            if SafeAPI.IsSecret(info.name) then return nil end
            if type(info.name) == "string" and info.name ~= "" then
                return true, info.name
            end
        end
        return false, nil
    end
    return nil
end

function GameAdapters.VerifyItemExists(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then return nil end
    local fn = (C_Item and type(C_Item.GetItemInfoInstant) == "function" and C_Item.GetItemInfoInstant)
        or (type(GetItemInfoInstant) == "function" and GetItemInfoInstant)
        or nil
    if not fn then return nil end
    local v = SafeAPI.SafeRead(fn, itemID)
    if v == UNAVAILABLE then return nil end
    return (type(v) == "number" and v > 0)
end

function GameAdapters.VerifySpellExists(spellID)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Spell.GetSpellInfo, spellID)
        if info == UNAVAILABLE then return nil end
        if type(info) == "table" then
            if SafeAPI.IsSecret(info.name) then return nil end
            return type(info.name) == "string" and info.name ~= ""
        end
        return false
    end
    return nil
end

local function ReadQuestReadyState(questID)
    if C_QuestLog and type(C_QuestLog.IsComplete) == "function" then
        local v = SafeAPI.SafeRead(C_QuestLog.IsComplete, questID)
        if v ~= UNAVAILABLE and IsTruthy(v) then
            return true
        end
    end
    if C_QuestLog and type(C_QuestLog.ReadyForTurnIn) == "function" then
        local v = SafeAPI.SafeRead(C_QuestLog.ReadyForTurnIn, questID)
        if v ~= UNAVAILABLE and IsTruthy(v) then
            return true
        end
    end
    return false
end

local CAPITAL_MAP_IDS = { 1453, 1454, 1455, 1456, 1457, 1458 }

function GameAdapters.IsQuestReadyForTurnIn(questID)
    if SafeAPI.IsSecret(questID) or type(questID) ~= "number" or questID <= 0 then
        return false
    end
    return SafeAPI.IsQuestInLog(questID) and ReadQuestReadyState(questID)
end

-- 4-Tier Zero-Taint, C_Secrets-safe Quest Waypoint Resolver (WoW Forever 1.60.1 + ForeverSuite LoD DB fallback).
-- Returns { mapID, x, y, isComplete, title, waypointText, source } or nil.
function GameAdapters.ResolveQuestWaypoint(questID, allowLoadPacks)
    if SafeAPI.IsSecret(questID) or type(questID) ~= "number" or questID <= 0 then
        return nil
    end
    local isComplete = ReadQuestReadyState(questID)
    local title = ReadQuestTitleSafe(questID)
    local wpText = ""
    if C_QuestLog and type(C_QuestLog.GetNextWaypointText) == "function" then
        local t = SafeAPI.SafeRead(C_QuestLog.GetNextWaypointText, questID)
        if t ~= UNAVAILABLE and type(t) == "string" then
            wpText = t
        end
    end

    -- Tier 1: Native Blizzard C_QuestLog.GetNextWaypoint(questID) -> (mapID, x, y)
    if C_QuestLog and type(C_QuestLog.GetNextWaypoint) == "function" then
        local ok, m, x, y = pcall(C_QuestLog.GetNextWaypoint, questID)
        if ok and IsValidWaypoint(m, x, y) then
            return { mapID = m, x = x, y = y, isComplete = isComplete, title = title, waypointText = wpText, source = "blizz_waypoint" }
        end
    end

    -- Tier 2: Native Blizzard QuestPOIGetIconInfo(questID) + GetQuestUiMapID(questID, true)
    local questUiMapID = nil
    if type(_G.GetQuestUiMapID) == "function" then
        local okM, qm = pcall(_G.GetQuestUiMapID, questID, true)
        if okM and not SafeAPI.IsSecret(qm) and type(qm) == "number" and qm > 0 then
            questUiMapID = qm
        end
    end
    if type(_G.QuestPOIGetIconInfo) == "function" and questUiMapID then
        local okP, ended, px, py = pcall(_G.QuestPOIGetIconInfo, questID)
        if okP and not SafeAPI.IsSecret(ended) and IsValidWaypoint(questUiMapID, px, py) then
            if (not isComplete) or IsTruthy(ended) then
                return { mapID = questUiMapID, x = px, y = py, isComplete = isComplete, title = title, waypointText = wpText, source = "blizz_poi_icon" }
            end
        end
    end

    -- Tier 3: Per-map waypoint & quest POI scan (skip multi-map scan in combat to avoid burst allocations)
    if C_QuestLog and not SafeAPI.InCombat() then
        local candidates = {}
        local seenMap = {}
        local function AddMap(m)
            if type(m) == "number" and m > 0 and math.floor(m) == m and not seenMap[m] then
                seenMap[m] = true
                candidates[#candidates + 1] = m
            end
        end
        local pos = GameAdapters.GetPlayerPosition()
        if pos and type(pos.mapID) == "number" then
            AddMap(pos.mapID)
            if C_Map and type(C_Map.GetMapInfo) == "function" then
                local info = SafeAPI.SafeRead(C_Map.GetMapInfo, pos.mapID)
                if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.parentMapID) then
                    AddMap(info.parentMapID)
                end
            end
        end
        AddMap(questUiMapID)
        if isComplete then
            for _, cm in ipairs(CAPITAL_MAP_IDS) do
                AddMap(cm)
            end
        end
        for _, m in ipairs(candidates) do
            if type(C_QuestLog.GetNextWaypointForMap) == "function" then
                local okW, wx, wy = pcall(C_QuestLog.GetNextWaypointForMap, questID, m)
                if okW and IsValidWaypoint(m, wx, wy) then
                    return { mapID = m, x = wx, y = wy, isComplete = isComplete, title = title, waypointText = wpText, source = "blizz_map_waypoint" }
                end
            end
            if type(C_QuestLog.GetQuestsOnMap) == "function" then
                local okQ, pois = pcall(C_QuestLog.GetQuestsOnMap, m)
                if okQ and not SafeAPI.IsSecret(pois) and type(pois) == "table" then
                    for _, poi in ipairs(pois) do
                        if type(poi) == "table" and not SafeAPI.IsSecret(poi) then
                            local okF, pqid, isStart, isEnd, px, py = pcall(function()
                                return poi.questID, poi.isQuestStart, poi.isQuestEnd, poi.x, poi.y
                            end)
                            if okF and (not SafeAPI.IsSecret(pqid)) and pqid == questID
                                and (not SafeAPI.IsSecret(isStart)) and (not isStart)
                                and IsValidWaypoint(m, px, py)
                            then
                                if (not isComplete) or (not SafeAPI.IsSecret(isEnd) and isEnd == true) or (isEnd == nil) then
                                    return { mapID = m, x = px, y = py, isComplete = isComplete, title = title, waypointText = wpText, source = "blizz_map_poi" }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Tier 4: ForeverSuite compiled LoD Quest Coordinate DB fallback (OOC lazy-load only when requested)
    if allowLoadPacks and not SafeAPI.InCombat() then
        SafeAPI.LoadDataPack("ForeverSuite_Data_QuestExtra")
        SafeAPI.LoadDataPack("ForeverSuite_Data_Dungeon")
        SafeAPI.LoadDataPack("ForeverSuite_Data_MapPins")
    end
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    if type(packs) == "table" then
        -- Pass 1 (Complete / ready to turn in): prioritize verified Turn-In NPC coordinates over Start NPC
        if isComplete then
            local qr = packs.quest_routes
            if type(qr) == "table" and type(qr.entries) == "table" then
                local turninCand = nil
                for _, e in ipairs(qr.entries) do
                    if type(e) == "table" and e.questID == questID and IsValidWaypoint(e.mapID, e.x, e.y) then
                        if e.kind == "dialogue" then
                            return {
                                mapID = e.mapID,
                                x = e.x,
                                y = e.y,
                                isComplete = true,
                                title = title or e.title,
                                waypointText = (type(e.title) == "string" and e.title ~= "") and ("완료 보고: " .. e.title) or wpText,
                                source = "fs_pack_quest_routes",
                            }
                        elseif e.kind == "turnin" and not turninCand then
                            turninCand = e
                        end
                    end
                end
                if turninCand then
                    return {
                        mapID = turninCand.mapID,
                        x = turninCand.x,
                        y = turninCand.y,
                        isComplete = true,
                        title = title or turninCand.title,
                        waypointText = (type(turninCand.title) == "string" and turninCand.title ~= "") and ("완료 보고: " .. turninCand.title) or wpText,
                        source = "fs_pack_dungeon_turnin",
                    }
                end
            end
            for _, packKey in ipairs({ "dungeon_quests", "dungeon_steps" }) do
                local pack = packs[packKey]
                if type(pack) == "table" and type(pack.entries) == "table" then
                    for _, e in ipairs(pack.entries) do
                        if type(e) == "table" and e.questID == questID and IsValidWaypoint(e.turninMapID, e.turninX, e.turninY) then
                            local npcLbl = (type(e.turninNpc) == "string" and e.turninNpc ~= "" and e.turninNpc)
                                or (type(e.npc) == "string" and e.npc ~= "" and e.npc)
                                or (type(e.giver) == "string" and e.giver ~= "" and e.giver)
                                or (type(e.title) == "string" and e.title) or ""
                            return {
                                mapID = e.turninMapID,
                                x = e.turninX,
                                y = e.turninY,
                                isComplete = true,
                                title = title or e.title,
                                waypointText = (npcLbl ~= "") and ("완료 보고: " .. npcLbl) or wpText,
                                source = "fs_pack_dungeon_turnin",
                            }
                        end
                    end
                end
            end
            -- Fail-closed for completed quests: never redirect a completed quest back to a Start-NPC pack when no verified turn-in exists
            return nil
        end

        -- Pass 2 (In-progress only): start / objective route lookup (strictly exclude turn-in / dialogue finish routes)
        local order = { "quest_routes", "class_quests", "dungeon_quests", "dungeon_steps", "map_quest_starts" }
        for _, packKey in ipairs(order) do
            local pack = packs[packKey]
            if type(pack) == "table" and type(pack.entries) == "table" then
                for _, e in ipairs(pack.entries) do
                    if type(e) == "table" and e.questID == questID
                        and (packKey ~= "quest_routes" or (e.kind ~= "turnin" and e.kind ~= "dialogue"))
                        and IsValidWaypoint(e.mapID, e.x, e.y)
                    then
                        local note = (type(e.npc) == "string" and e.npc ~= "" and ("NPC: " .. e.npc))
                            or (type(e.giver) == "string" and e.giver ~= "" and ("NPC: " .. e.giver))
                            or (type(e.title) == "string" and e.title) or wpText
                        return {
                            mapID = e.mapID,
                            x = e.x,
                            y = e.y,
                            isComplete = isComplete,
                            title = title or e.title,
                            waypointText = note,
                            source = "fs_pack_" .. packKey,
                        }
                    end
                end
            end
        end
    end

    return nil
end

-- Returns active/in-progress & completed turn-in quest pins located on mapID (Zero-Taint, C_Secrets-safe).
-- Combines Blizzard C_QuestLog.GetQuestsOnMap(mapID) with active quest log waypoints for mapID so zones like
-- Westfall (1436) always display accepted quest objectives & turn-in `?` markers alongside unaccepted `!` starts.
function GameAdapters.GetActiveQuestPinsOnMap(mapID)
    local out = {}
    if SafeAPI.IsSecret(mapID) or type(mapID) ~= "number" or mapID <= 0 then
        return out
    end
    local activeQuests = SafeAPI.CollectQuestLog()
    local byQid = {}
    for _, q in ipairs(activeQuests) do
        if type(q) == "table" and type(q.questID) == "number" and q.questID > 0 then
            byQid[q.questID] = q
        end
    end
    local superID = SafeAPI.GetSuperTrackedQuestID()
    local seenQid = {}

    local function SummarizeObjective(q, isComplete)
        if isComplete then return "완료 보고 가능" end
        if type(q) == "table" and type(q.objectives) == "table" then
            for _, o in ipairs(q.objectives) do
                if type(o) == "table" and o.finished ~= true and type(o.text) == "string" and o.text ~= "" then
                    return o.text
                end
            end
        end
        return ""
    end

    local function PushPin(qid, x, y, isEndHint, sourceTag)
        if seenQid[qid] then return end
        local q = byQid[qid]
        if not q then return end
        seenQid[qid] = true
        local isComp = (q.isComplete == true) or (isEndHint == true) or ReadQuestReadyState(qid)
        out[#out + 1] = {
            questID = qid,
            mapID = mapID,
            x = x,
            y = y,
            title = q.title or ReadQuestTitleSafe(qid) or ("퀘스트 #" .. tostring(qid)),
            isComplete = isComp,
            isSuperTracked = (superID == qid),
            objectiveSummary = SummarizeObjective(q, isComp),
            source = sourceTag,
        }
    end

    -- 1. Blizzard C_QuestLog.GetQuestsOnMap(mapID): server-verified POIs for accepted quests on this map
    if C_QuestLog and type(C_QuestLog.GetQuestsOnMap) == "function" then
        local rows = SafeAPI.SafeRead(C_QuestLog.GetQuestsOnMap, mapID)
        if rows ~= UNAVAILABLE and type(rows) == "table" then
            for _, poi in ipairs(rows) do
                if type(poi) == "table" and not SafeAPI.IsSecret(poi) then
                    local okF, pqid, isStart, isEnd, px, py = pcall(function()
                        return poi.questID, poi.isQuestStart, poi.isQuestEnd, poi.x, poi.y
                    end)
                    if okF and (not SafeAPI.IsSecret(pqid)) and type(pqid) == "number" and pqid > 0
                        and (not SafeAPI.IsSecret(isStart)) and (not isStart)
                        and IsValidWaypoint(mapID, px, py)
                    then
                        local endFlag = (not SafeAPI.IsSecret(isEnd)) and (isEnd == true)
                        PushPin(pqid, px, py, endFlag, "blizz_map_poi")
                    end
                end
            end
        end
    end

    local BLIZZ_WP_SOURCES = {
        blizz_waypoint = true,
        blizz_poi_icon = true,
        blizz_map_waypoint = true,
        blizz_map_poi = true,
    }
    -- 2. Per-quest map waypoint fallback for any remaining active quest belonging to mapID
    --    (accept ONLY Blizzard-verified objective/turn-in sources; never place active pins on static quest-giver start coords!)
    for _, q in ipairs(activeQuests) do
        local qid = q.questID
        if type(qid) == "number" and qid > 0 and not seenQid[qid] then
            local placed = false
            if C_QuestLog and type(C_QuestLog.GetNextWaypointForMap) == "function" then
                local okW, wx, wy = pcall(C_QuestLog.GetNextWaypointForMap, qid, mapID)
                if okW and IsValidWaypoint(mapID, wx, wy) then
                    PushPin(qid, wx, wy, q.isComplete == true, "blizz_map_waypoint")
                    placed = true
                end
            end
            if not placed and (q.mapID == mapID or q.primaryMapID == mapID) then
                local wp = GameAdapters.ResolveQuestWaypoint(qid, false)
                if wp and wp.mapID == mapID and BLIZZ_WP_SOURCES[wp.source] and IsValidWaypoint(mapID, wp.x, wp.y) then
                    PushPin(qid, wp.x, wp.y, wp.isComplete == true or q.isComplete == true, wp.source)
                end
            end
        end
    end

    -- Sort: Completed turn-in `?` first, then super-tracked active quest, then remaining by questID
    table.sort(out, function(a, b)
        if a.isComplete ~= b.isComplete then return a.isComplete end
        if a.isSuperTracked ~= b.isSuperTracked then return a.isSuperTracked end
        return a.questID < b.questID
    end)
    return out
end

function GameAdapters.GetCursorScreenPosition()
    if type(_G.GetCursorPosition) ~= "function" then
        return nil, nil
    end
    local ok, x, y = pcall(_G.GetCursorPosition)
    if (not ok) or SafeAPI.IsSecret(x) or SafeAPI.IsSecret(y) or type(x) ~= "number" or type(y) ~= "number" then
        return nil, nil
    end
    return x, y
end

-- KPI-11: Secret-safe Corpse map position walker (C_DeathInfo.GetCorpseMapPosition)
function GameAdapters.GetCorpsePosition(deathMapID)
    if not (C_DeathInfo and type(C_DeathInfo.GetCorpseMapPosition) == "function") then
        return nil
    end
    local candidates, seen = {}, {}
    local function Add(mid)
        if type(mid) == "number" and mid > 0 and not seen[mid] then
            seen[mid] = true
            candidates[#candidates + 1] = mid
        end
    end
    if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
        local cur = SafeAPI.SafeRead(C_Map.GetBestMapForUnit, "player")
        if cur ~= UNAVAILABLE then Add(cur) end
    end
    Add(deathMapID)
    if C_Map and type(C_Map.GetMapInfo) == "function" then
        for i = 1, 4 do
            local mid = candidates[i]
            if not mid then break end
            local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mid)
            if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.parentMapID) then
                Add(info.parentMapID)
            end
        end
    end
    for _, mid in ipairs(candidates) do
        local pos = SafeAPI.SafeRead(C_DeathInfo.GetCorpseMapPosition, mid)
        if pos ~= UNAVAILABLE and type(pos) == "table" then
            local x, y = pos.x, pos.y
            if (x == nil or y == nil) and type(pos.GetXY) == "function" then
                local okXY, gx, gy = pcall(pos.GetXY, pos)
                if okXY then x, y = gx, gy end
            end
            if (not SafeAPI.IsSecret(x)) and (not SafeAPI.IsSecret(y))
                and type(x) == "number" and type(y) == "number"
                and x > 0 and x < 1 and y > 0 and y < 1
            then
                return { mapID = mid, x = x, y = y }
            end
        end
    end
    return nil
end

-- A1 ("어디?"): Secret-safe party/raid unit map coordinate reader (OOC/explore).
function GameAdapters.GetUnitMapPositionSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then return nil end
    local online = true
    if type(_G.UnitIsConnected) == "function" then
        local c = SafeAPI.SafeRead(_G.UnitIsConnected, unit)
        if c ~= UNAVAILABLE then online = IsTruthy(c) end
    end
    local zone = nil
    if unit == "player" then
        zone = GameAdapters.GetPlayerZoneText()
    elseif type(_G.GetRaidRosterInfo) == "function" and string.sub(unit, 1, 4) == "raid" then
        local rIdx = tonumber(string.sub(unit, 5))
        if rIdx then
            local ok, _, _, _, _, _, _, rZone = pcall(_G.GetRaidRosterInfo, rIdx)
            if ok and (not SafeAPI.IsSecret(rZone)) and type(rZone) == "string" and rZone ~= "" then
                zone = rZone
            end
        end
    end
    if not online then
        return { online = false, zone = zone, inInstance = false }
    end
    local inInst = false
    if unit == "player" and type(_G.IsInInstance) == "function" then
        local okI, isInst, instType = pcall(_G.IsInInstance)
        if okI and (not SafeAPI.IsSecret(isInst)) and IsTruthy(isInst)
            and (not SafeAPI.IsSecret(instType)) and (instType == "party" or instType == "raid")
        then
            inInst = true
        end
    end
    if not (C_Map and type(C_Map.GetBestMapForUnit) == "function" and type(C_Map.GetPlayerMapPosition) == "function") then
        return { online = true, zone = zone, inInstance = inInst }
    end
    local mapID = SafeAPI.SafeRead(C_Map.GetBestMapForUnit, unit)
    if mapID == UNAVAILABLE or type(mapID) ~= "number" or mapID <= 0 then
        return { online = true, zone = zone, inInstance = inInst }
    end
    if type(C_Map.GetMapInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mapID)
        if info ~= UNAVAILABLE and type(info) == "table" then
            if (not zone or zone == "") and (not SafeAPI.IsSecret(info.name)) and type(info.name) == "string" then
                zone = info.name
            end
            local dungeonMapType = (_G.Enum and _G.Enum.UIMapType and _G.Enum.UIMapType.Dungeon) or 4
            if (not SafeAPI.IsSecret(info.mapType)) and info.mapType == dungeonMapType then
                inInst = true
            end
        end
    end
    local pos = SafeAPI.SafeRead(C_Map.GetPlayerMapPosition, mapID, unit)
    local x, y = nil, nil
    if pos ~= UNAVAILABLE and type(pos) == "table" then
        x, y = pos.x, pos.y
        if (x == nil or y == nil) and type(pos.GetXY) == "function" then
            local okXY, gx, gy = pcall(pos.GetXY, pos)
            if okXY then x, y = gx, gy end
        end
        if SafeAPI.IsSecret(x) or SafeAPI.IsSecret(y) or type(x) ~= "number" or type(y) ~= "number" then
            x, y = nil, nil
        end
    end
    return { mapID = mapID, x = x, y = y, zone = zone, online = true, inInstance = inInst }
end

-- A4: Returns true when player is currently inside a 5-man dungeon or raid instance.
function GameAdapters.IsPlayerInDungeonOrRaidSafe()
    if type(_G.IsInInstance) ~= "function" then
        return false
    end
    local ok, isInst, instType = pcall(_G.IsInInstance)
    if (not ok) or SafeAPI.IsSecret(isInst) or SafeAPI.IsSecret(instType) then
        return false
    end
    return IsTruthy(isInst) and (instType == "party" or instType == "raid")
end
