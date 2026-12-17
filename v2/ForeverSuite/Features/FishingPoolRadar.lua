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
    if ns.Api.GameAdapters and type(ns.Api.GameAdapters.PlayNotificationSound) == "function" then
        ns.Api.GameAdapters.PlayNotificationSound(8959)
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

-- v7.0.0 (A9): FarmHud Lite — Zero-Taint OOC gathering minimap center overlay with auto-yield & auto-restore on combat
function FishingPoolRadar:IsFarmHudYielded()
    return ns.Api and ns.Api.SafeAPI
        and type(ns.Api.SafeAPI.IsAddOnLoadedByName) == "function"
        and ns.Api.SafeAPI.IsAddOnLoadedByName("FarmHud") == true
end

local function ApplyClassicMinimapFallback(mm)
    if mm and type(mm.ClearAllPoints) == "function" and type(mm.SetPoint) == "function" then
        pcall(function()
            mm:ClearAllPoints()
            mm:SetPoint("CENTER", _G.MinimapCluster or _G.UIParent, "TOP", 9, -92)
            if type(mm.SetScale) == "function" then mm:SetScale(1.0) end
            if type(mm.SetAlpha) == "function" then mm:SetAlpha(1.0) end
            if type(mm.EnableMouse) == "function" then mm:EnableMouse(true) end
        end)
    end
end

local function ApplyMinimapSnapshot(mm, snap)
    if not (mm and type(snap) == "table") then
        return false
    end
    local pts = (type(snap.points) == "table" and #snap.points > 0) and snap.points or nil
    if (not pts) and type(snap.point) == "string" then
        pts = { { point = snap.point, relTo = snap.relTo, relPoint = snap.relPoint, x = snap.x, y = snap.y } }
    end
    if not pts then
        return false
    end
    local okAnchor = pcall(function()
        if type(mm.ClearAllPoints) == "function" and type(mm.SetPoint) == "function" then
            mm:ClearAllPoints()
            for i = 1, #pts do
                local pt = pts[i]
                mm:SetPoint(pt.point, pt.relTo or _G.MinimapCluster or _G.UIParent, pt.relPoint or pt.point, pt.x or 0, pt.y or 0)
            end
        end
    end)
    if not okAnchor then
        return false
    end
    local okProps = pcall(function()
        if type(mm.SetScale) == "function" and type(snap.scale) == "number" and snap.scale > 0 then
            mm:SetScale(snap.scale)
        end
        if type(mm.SetAlpha) == "function" and type(snap.alpha) == "number" then
            mm:SetAlpha(snap.alpha)
        end
        if type(mm.EnableMouse) == "function" and type(snap.mouseEnabled) == "boolean" then
            mm:EnableMouse(snap.mouseEnabled)
        end
    end)
    if not okProps then
        return false
    end
    -- Verify anchor actually took effect when GetPoint is readable
    if type(mm.GetPoint) == "function" then
        local okV, vp = pcall(mm.GetPoint, mm, 1)
        local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
        if okV and (not (isSec and isSec(vp))) and type(vp) == "string" and vp ~= pts[1].point then
            return false
        end
    end
    return true
end

function FishingPoolRadar:RestoreFarmHudOverlay(silent)
    if not self.farmHudActive then
        return false, "INACTIVE"
    end
    -- P1-5: NEVER call ClearAllPoints/SetPoint/SetScale on Minimap during combat lockdown; defer to CombatQueue!
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("farmHudRestore", function()
                FishingPoolRadar:RestoreFarmHudOverlay(silent)
            end)
        end
        return false, "DEFERRED"
    end
    local mm = _G.Minimap
    local snap = self._farmHudSavedMinimap
    if not (mm and type(snap) == "table") then
        if mm then ApplyClassicMinimapFallback(mm) end
        self.farmHudActive = false
        self._farmHudSavedMinimap = nil
        self._farmHudRestoreTries = 0
        return false, "NO_SNAPSHOT"
    end
    local okRestore = ApplyMinimapSnapshot(mm, snap)
    if not okRestore then
        local tries = (self._farmHudRestoreTries or 0) + 1
        self._farmHudRestoreTries = tries
        if tries <= 3 and ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("farmHudRestore", function()
                FishingPoolRadar:RestoreFarmHudOverlay(true)
            end)
            return false, "DEFERRED"
        end
        ApplyClassicMinimapFallback(mm)
        self.farmHudActive = false
        self._farmHudSavedMinimap = nil
        self._farmHudRestoreTries = 0
        return false, "RESTORE_FAILED"
    end
    self.farmHudActive = false
    self._farmHudSavedMinimap = nil
    self._farmHudRestoreTries = 0
    if not silent then
        ns.Api.SafeAPI.Print("FarmHud Lite 종료 (미니맵 원래 위치 복원)")
    end
    return true, false
end

function FishingPoolRadar:ToggleFarmHudOverlay()
    if self:IsFarmHudYielded() then
        if self.farmHudActive then
            self:RestoreFarmHudOverlay(true)
        end
        ns.Api.SafeAPI.Print("FarmHud 애드온이 로드되어 있어 FarmHud Lite가 자동 양보합니다.")
        return false, "YIELDED"
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 FarmHud Lite를 전환할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if self.farmHudActive then
        return self:RestoreFarmHudOverlay(false)
    end
    local mm = _G.Minimap
    if not mm then
        ns.Api.SafeAPI.Print("미니맵 프레임을 찾을 수 없어 FarmHud Lite를 시작할 수 없습니다.")
        return false, "NO_MINIMAP"
    end
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local points = {}
    if type(mm.GetPoint) == "function" then
        local numPts = 1
        if type(mm.GetNumPoints) == "function" then
            local okN, n = pcall(mm.GetNumPoints, mm)
            if okN and (not (isSec and isSec(n))) and type(n) == "number" and n >= 1 then
                numPts = math_floor(n)
            end
        end
        for i = 1, numPts do
            local okP, p, rt, rp, ox, oy = pcall(mm.GetPoint, mm, i)
            if okP and (not (isSec and (isSec(p) or isSec(rp) or isSec(ox) or isSec(oy)))) and type(p) == "string" then
                points[#points + 1] = {
                    point = p,
                    relTo = rt,
                    relPoint = (type(rp) == "string" and rp) or p,
                    x = (type(ox) == "number") and ox or 0,
                    y = (type(oy) == "number") and oy or 0,
                }
            end
        end
    end
    if #points == 0 then
        ns.Api.SafeAPI.Print("미니맵 기준 앵커를 확인할 수 없어 FarmHud Lite를 시작하지 않았습니다.")
        return false, "NO_ANCHOR"
    end
    local origScale = 1.0
    if type(mm.GetScale) == "function" then
        local okS, s = pcall(mm.GetScale, mm)
        if okS and (not (isSec and isSec(s))) and type(s) == "number" and s == s and s > 0 then origScale = s end
    end
    local origAlpha = 1.0
    if type(mm.GetAlpha) == "function" then
        local okA, a = pcall(mm.GetAlpha, mm)
        if okA and (not (isSec and isSec(a))) and type(a) == "number" and a == a and a >= 0 then origAlpha = a end
    end
    local origMouse = true
    if type(mm.IsMouseEnabled) == "function" then
        local okM, m = pcall(mm.IsMouseEnabled, mm)
        if okM and (not (isSec and isSec(m))) and type(m) == "boolean" then origMouse = m end
    end
    local snap = {
        point = points[1].point,
        relTo = points[1].relTo,
        relPoint = points[1].relPoint,
        x = points[1].x,
        y = points[1].y,
        points = points,
        scale = origScale,
        alpha = origAlpha,
        mouseEnabled = origMouse,
    }
    self._farmHudSavedMinimap = snap
    local okSet = pcall(function()
        if type(mm.ClearAllPoints) == "function" then mm:ClearAllPoints() end
        if type(mm.SetPoint) == "function" then mm:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 0) end
        if type(mm.SetScale) == "function" then mm:SetScale(1.6) end
        if type(mm.SetAlpha) == "function" then mm:SetAlpha(0.55) end
        if type(mm.EnableMouse) == "function" then mm:EnableMouse(false) end
    end)
    if not okSet then
        local okRest = ApplyMinimapSnapshot(mm, snap)
        if (not okRest) and (not ns.Api.SafeAPI.InCombat()) then
            ApplyClassicMinimapFallback(mm)
        end
        self._farmHudSavedMinimap = nil
        return false, "APPLY_FAILED"
    end
    self.farmHudActive = true
    self._farmHudRestoreTries = 0
    ns.Api.SafeAPI.Print("FarmHud Lite ON (화면 중앙 반투명 미니맵 · 전투 시작 시 자동 복원)")
    return true, true
end
