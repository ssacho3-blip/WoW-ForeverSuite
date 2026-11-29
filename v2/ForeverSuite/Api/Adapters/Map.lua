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
        return nil, nil, nil
    end
    local ok, inInst, instType = pcall(_G.IsInInstance)
    if (not ok) or SafeAPI.IsSecret(inInst) or SafeAPI.IsSecret(instType) then
        return nil, nil, nil
    end
    local instName = ""
    if type(_G.GetInstanceInfo) == "function" then
        local okN, rawName = pcall(_G.GetInstanceInfo)
        if okN and (not SafeAPI.IsSecret(rawName)) and type(rawName) == "string" then
            instName = rawName
        end
    end
    return IsTruthy(inInst), (type(instType) == "string" and instType or "none"), instName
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
    local queriedApi = false
    if C_Map and type(C_Map.GetMapWorldSize) == "function" then
        queriedApi = true
        local ok, w, h = pcall(C_Map.GetMapWorldSize, mapID)
        if ok and (not SafeAPI.IsSecret(w)) and (not SafeAPI.IsSecret(h))
            and IsFinitePositive(w) and IsFinitePositive(h)
        then
            mapWorldSizeCache[mapID] = { w, h }
            return w, h
        end
    end
    if C_Map and type(C_Map.GetWorldPosFromMapPos) == "function" and type(_G.CreateVector2D) == "function" then
        queriedApi = true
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
    if queriedApi then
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
        SafeAPI.LoadDataPack("ForeverSuite_Data_MapPins")
    end
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    if type(packs) == "table" then
        local order = { "quest_routes", "class_quests", "dungeon_quests", "map_quest_starts" }
        for _, packKey in ipairs(order) do
            local pack = packs[packKey]
            if type(pack) == "table" and type(pack.entries) == "table" then
                for _, e in ipairs(pack.entries) do
                    if type(e) == "table" and e.questID == questID and IsValidWaypoint(e.mapID, e.x, e.y) then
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
