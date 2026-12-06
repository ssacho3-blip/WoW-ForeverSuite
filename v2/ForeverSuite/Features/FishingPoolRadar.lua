-- Module: Features/FishingPoolRadar.lua
-- Responsibility: FishRadar v6.12 orchestrator: read-only hover pool alert (15s cooldown, zero hover write),
--                 confirmed fishing-cast player-position observation recorder (fishingPoolsV1),
--                 and NN + 2-opt coastal/river pool tour controller synced with NavigationHud.
-- Layer: Features (Zero-Taint; receives plain tooltip titles via Blizzard/TooltipAdapter; never touches GameTooltip directly).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor

local HOVER_ALERT_COOLDOWN_SEC = 15.0
local HOVER_CACHE_TTL_SEC = 3.5
local ARRIVE_RADIUS_M = 30.0

local FISHING_SPELL_IDS = {
    [7620] = true,
    [7731] = true,
    [7732] = true,
    [18248] = true,
    [33095] = true,
}

local FishingPoolRadar = {
    initialized = false,
    lastAlertAt = 0,
    lastHoverPool = nil,
    lastHoverAt = 0,
    pendingCast = nil, -- { guid, poolName, poolKind, armedAt }
    tourActive = false,
    tourId = 0,
    tourRev = 0,
    tourMapID = nil,
    tourStops = nil,
    tourIndex = 0,
    visitedStops = nil,
    latchedStopKey = nil,
    _advancing = false,
}
ns.Features.FishingPoolRadar = FishingPoolRadar

local function GetNow()
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function" then
        local t = ns.Api.GameAdapters.GetMonotonicTime()
        if type(t) == "number" and t == t then return t end
    end
    return 0
end

local function GetSafePlayerPosDTO()
    local pos = ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerPosition) == "function"
        and ns.Api.GameAdapters.GetPlayerPosition() or nil
    if type(pos) ~= "table" then return nil end
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local mapID, x, y = pos.mapID, pos.x, pos.y
    if (isSec and (isSec(mapID) or isSec(x) or isSec(y))) then
        return nil
    end
    if type(mapID) ~= "number" or mapID <= 0 or mapID ~= mapID then return nil end
    if type(x) ~= "number" or x ~= x or x < 0 or x > 1 then return nil end
    if type(y) ~= "number" or y ~= y or y < 0 or y > 1 then return nil end
    return { mapID = mapID, x = x, y = y }
end

local function GetSafeWorldSize(mapID)
    if type(mapID) ~= "number" or mapID <= 0 then return nil, nil end
    if not (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMapWorldSize) == "function") then
        return nil, nil
    end
    local w, h = ns.Api.GameAdapters.GetMapWorldSize(mapID)
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    if isSec and (isSec(w) or isSec(h)) then return nil, nil end
    if type(w) == "number" and type(h) == "number" and w == w and h == h and w > 0 and h > 0 then
        return w, h
    end
    return nil, nil
end

local function ReadPersonalEntries()
    if not (ns.Api and ns.Api.ProfileStore and type(ns.Api.ProfileStore.GetState) == "function") then
        return {}
    end
    local raw = ns.Api.ProfileStore:GetState("fishingPoolsV1")
    if type(raw) == "table" and raw.schema == 1 and type(raw.entries) == "table" then
        return raw.entries
    end
    return {}
end

local function WritePersonalEntries(entries)
    if not (ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false
    end
    ns.Api.ProfileStore:SetState("fishingPoolsV1", {
        schema = 1,
        entries = entries,
    })
    return true
end

function FishingPoolRadar:Init()
    if self.initialized then
        return true
    end
    self.initialized = true
    if ns.Blizzard and ns.Blizzard.TooltipAdapter and type(ns.Blizzard.TooltipAdapter.InitWorldTooltipHook) == "function" then
        ns.Blizzard.TooltipAdapter:InitWorldTooltipHook(function(title)
            FishingPoolRadar:OnWorldTooltipTitle(title)
        end)
    end
    return true
end

-- Returns merged read-only static + personal pool coordinates for mapID (never mutates static pack).
function FishingPoolRadar:GetMergedPoolsForMap(mapID, dedupStatic)
    if type(mapID) ~= "number" or mapID <= 0 then
        return {}
    end
    if ns.Api and ns.Api.SafeAPI and (not ns.Api.SafeAPI.InCombat()) then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
    end
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.fishingPools
    local staticEntries = (type(pack) == "table" and type(pack.entries) == "table") and pack.entries or {}
    local personalEntries = ReadPersonalEntries()
    local wW, wH = GetSafeWorldSize(mapID)
    return ns.Domain.FishingPoolModel.CombineStaticAndPersonal(staticEntries, personalEntries, mapID, {
        worldWidth = wW,
        worldHeight = wH,
        dedupStatic = dedupStatic == true,
    })
end

-- Read-only hover pool observer: alerts with 15s cooldown & caches hover name briefly; NEVER writes SavedVariables on hover.
function FishingPoolRadar:OnWorldTooltipTitle(rawTitle)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(rawTitle) then
        return false
    end
    local parsed = ns.Domain.FishingPoolModel.ParsePoolTooltip(rawTitle)
    if not parsed then
        return false
    end
    local now = GetNow()
    self.lastHoverPool = parsed
    self.lastHoverAt = now

    if ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("profession", "fishingPoolHoverAlert") == false then
        return false
    end
    if self.lastAlertAt > 0 and now >= self.lastAlertAt and (now - self.lastAlertAt) < HOVER_ALERT_COOLDOWN_SEC then
        return false
    end
    self.lastAlertAt = now
    local kindTag = (parsed.kind == "wreckage") and "표류 잔해" or "어군"
    ns.Api.SafeAPI.Print("★ " .. kindTag .. " 감지: " .. tostring(parsed.name))
    if ns.Api.GameAdapters and type(ns.Api.GameAdapters.PlayAlertSound) == "function" then
        ns.Api.GameAdapters.PlayAlertSound(8959)
    end
    return true
end

-- Arms pending observation ONLY on player fishing spell cast when a pool was recently hovered.
function FishingPoolRadar:OnSpellCastSent(unit, castGUID, spellID)
    if ns.Api and ns.Api.SafeAPI then
        if ns.Api.SafeAPI.InCombat() then return false end
        if ns.Api.SafeAPI.IsSecret(unit) or ns.Api.SafeAPI.IsSecret(spellID) or ns.Api.SafeAPI.IsSecret(castGUID) then
            return false
        end
    end
    if unit ~= "player" or not FISHING_SPELL_IDS[spellID] then
        return false
    end
    local now = GetNow()
    if (not self.lastHoverPool) or (now - (self.lastHoverAt or 0)) > HOVER_CACHE_TTL_SEC then
        self.pendingCast = nil
        return false
    end
    self.pendingCast = {
        guid = (type(castGUID) == "string" and castGUID ~= "") and castGUID or nil,
        poolName = self.lastHoverPool.name,
        poolKind = self.lastHoverPool.kind,
        armedAt = now,
    }
    return true
end

-- Commits personal pool observation ONLY when fishing channel actually starts (confirmed cast, player position).
function FishingPoolRadar:OnSpellChannelStart(unit, castGUID, spellID)
    if ns.Api and ns.Api.SafeAPI then
        if ns.Api.SafeAPI.InCombat() then return false end
        if ns.Api.SafeAPI.IsSecret(unit) or ns.Api.SafeAPI.IsSecret(spellID) or ns.Api.SafeAPI.IsSecret(castGUID) then
            return false
        end
    end
    if unit ~= "player" or not FISHING_SPELL_IDS[spellID] then
        return false
    end
    local pending = self.pendingCast
    self.pendingCast = nil
    if type(pending) ~= "table" then
        return false
    end
    if pending.guid and type(castGUID) == "string" and castGUID ~= "" and pending.guid ~= castGUID then
        return false
    end
    local now = GetNow()
    if (now - (pending.armedAt or 0)) > 5.0 then
        return false
    end
    local pos = GetSafePlayerPosDTO()
    if not pos then
        return false
    end
    local wW, wH = GetSafeWorldSize(pos.mapID)
    local entries = {}
    local existing = ReadPersonalEntries()
    for i = 1, #existing do
        entries[i] = existing[i]
    end
    local ok, status = ns.Domain.FishingPoolModel.MergePoolRecord(entries, {
        mapID = pos.mapID,
        x = pos.x,
        y = pos.y,
        name = pending.poolName,
        kind = pending.poolKind,
        source = "cast_player_pos",
        precision = "player",
        seenAt = math_floor(now),
    }, {
        worldWidth = wW,
        worldHeight = wH,
    })
    if not ok then
        return false
    end
    WritePersonalEntries(entries)
    if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.InvalidatePinCache) == "function" then
        ns.Features.WorldMapOverlay:InvalidatePinCache()
    end
    if status == "INSERTED" then
        ns.Api.SafeAPI.Print("어군 위치 자동 기록: " .. tostring(pending.poolName) .. " (" .. ns.Domain.WorldMapModel.FormatCoordPair(pos.x, pos.y) .. ")")
    end
    return true, status
end

function FishingPoolRadar:ApplyCurrentStopToNav()
    if (not self.tourActive) or type(self.tourStops) ~= "table" or #self.tourStops == 0 then
        return false, "INACTIVE"
    end
    local idx = self.tourIndex
    if idx < 1 or idx > #self.tourStops then
        idx = 1
        self.tourIndex = 1
    end
    local stop = self.tourStops[idx]
    local label = "어군 [" .. tostring(idx) .. "/" .. tostring(#self.tourStops) .. "] " .. tostring(stop.name or "어군")
    if ns.Features.NavigationHud and type(ns.Features.NavigationHud.SetTarget) == "function" then
        ns.Features.NavigationHud:SetTarget(self.tourMapID, stop.x, stop.y, label, {
            source = "fishing_tour",
            tourId = self.tourId,
            tourRev = self.tourRev,
            stopIndex = idx,
        })
    end
    if ns.Features.FishingCardHud and ns.Features.FishingCardHud.visible then
        ns.Features.FishingCardHud:Refresh()
    end
    return true, stop
end

function FishingPoolRadar:StartTour()
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 어군 순회를 시작할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    local pos = GetSafePlayerPosDTO()
    if not pos then
        ns.Api.SafeAPI.Print("현재 위치 좌표를 확인할 수 없어 어군 순회를 시작할 수 없습니다.")
        return false, "NO_POSITION"
    end
    local pools = self:GetMergedPoolsForMap(pos.mapID, true)
    if #pools == 0 then
        ns.Api.SafeAPI.Print("현재 지역에 등록된 어군 스폰이 없습니다. 어군에서 낚시하면 자동으로 기록됩니다.")
        return false, "NO_POOLS"
    end
    local wW, wH = GetSafeWorldSize(pos.mapID)
    local tour = ns.Domain.FishingPoolModel.BuildOptimalTour(pools, pos.x, pos.y, {
        worldWidth = wW,
        worldHeight = wH,
    })
    if #tour == 0 then
        return false, "NO_POOLS"
    end
    self.tourId = self.tourId + 1
    self.tourRev = self.tourRev + 1
    self.tourActive = true
    self.tourMapID = pos.mapID
    self.tourStops = tour
    self.tourIndex = 1
    self.visitedStops = {}
    self.latchedStopKey = nil
    self._advancing = false
    self:ApplyCurrentStopToNav()
    ns.Api.SafeAPI.Print("어군 순회 시작: 총 " .. tostring(#tour) .. "개 지점 (최단 해안·수역 순회)")
    return true, #tour
end

function FishingPoolRadar:StopTour(silent)
    if not self.tourActive then
        return false
    end
    local prevTourId = self.tourId
    self.tourActive = false
    self.tourRev = self.tourRev + 1
    self.tourMapID = nil
    self.tourStops = nil
    self.tourIndex = 0
    self.visitedStops = nil
    self.latchedStopKey = nil
    self._advancing = false
    if ns.Features.NavigationHud and ns.Features.NavigationHud.target
        and ns.Features.NavigationHud.target.source == "fishing_tour"
        and ns.Features.NavigationHud.target.tourId == prevTourId
    then
        ns.Features.NavigationHud:Clear()
    end
    if ns.Features.FishingCardHud and ns.Features.FishingCardHud.visible then
        ns.Features.FishingCardHud:Refresh()
    end
    if not silent then
        ns.Api.SafeAPI.Print("어군 순회를 종료했습니다.")
    end
    return true
end

function FishingPoolRadar:ToggleTour()
    if self.tourActive then
        self:StopTour(false)
        return false
    end
    local ok = self:StartTour()
    return ok == true
end

function FishingPoolRadar:NextStop()
    if (not self.tourActive) or type(self.tourStops) ~= "table" or #self.tourStops == 0 then
        return self:StartTour()
    end
    self.tourIndex = (self.tourIndex % #self.tourStops) + 1
    self.tourRev = self.tourRev + 1
    self.latchedStopKey = nil
    self:ApplyCurrentStopToNav()
    return true, self.tourIndex
end

-- Ownership-validated, reentrancy-guarded single-latch arrival callback with full-tour completion termination.
function FishingPoolRadar:OnTourStopArrived(tourId, tourRev, stopIndex)
    if not self.tourActive then
        return false, "INACTIVE"
    end
    if self._advancing then
        return false, "REENTRANT"
    end
    if tourId ~= self.tourId or tourRev ~= self.tourRev or stopIndex ~= self.tourIndex then
        return false, "STALE_EVENT"
    end
    local key = tostring(tourId) .. ":" .. tostring(tourRev) .. ":" .. tostring(stopIndex)
    if self.latchedStopKey == key then
        return false, "ALREADY_LATCHED"
    end
    self.latchedStopKey = key
    if type(self.tourStops) ~= "table" or #self.tourStops <= 1 then
        self:StopTour(false)
        return true, "TOUR_COMPLETE"
    end
    self.visitedStops = self.visitedStops or {}
    self.visitedStops[stopIndex] = true

    -- Find next unvisited stop; if every stop has been visited, terminate cleanly (prevents infinite circular recursion)
    local total = #self.tourStops
    local nextIdx = nil
    for step = 1, total do
        local cand = ((stopIndex - 1 + step) % total) + 1
        if not self.visitedStops[cand] then
            nextIdx = cand
            break
        end
    end
    if not nextIdx then
        ns.Api.SafeAPI.Print("현재 지역 어군 순회 완료 (" .. tostring(total) .. "/" .. tostring(total) .. ").")
        self:StopTour(true)
        return true, "TOUR_COMPLETE"
    end

    self._advancing = true
    self.tourIndex = nextIdx
    self.tourRev = self.tourRev + 1
    self.latchedStopKey = nil
    local okApply, errApply = pcall(self.ApplyCurrentStopToNav, self)
    self._advancing = false
    if not okApply then
        return false, tostring(errApply)
    end
    return true, "ADVANCED"
end

function FishingPoolRadar:OnZoneChanged()
    if not self.tourActive then return false end
    local pos = GetSafePlayerPosDTO()
    if pos and self.tourMapID and pos.mapID ~= self.tourMapID then
        self:StopTour(true)
        return true
    end
    return false
end

function FishingPoolRadar:GetTourStatus()
    if not self.tourActive or type(self.tourStops) ~= "table" or #self.tourStops == 0 then
        return { active = false, index = 0, total = 0, mapID = nil }
    end
    return {
        active = true,
        index = self.tourIndex,
        total = #self.tourStops,
        mapID = self.tourMapID,
        stop = self.tourStops[self.tourIndex],
        arriveRadiusM = ARRIVE_RADIUS_M,
    }
end
