-- Module: Features/WorldMapOverlay.lua
-- Responsibility: Zero-Taint UIParent-owned WorldMap coordinate bar & current-zone Service NPC / Trainer / Dungeon Entrance quick launcher.
-- Layer: Features (uses UI/Widgets + Blizzard/WorldMapAdapter read-only hooks; ZERO SetScript/AddDataProvider/AcquirePin on WorldMapFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local type = type

local OVERLAY_WIDTH = 324
local COLLAPSED_HEIGHT = 32
local EXPANDED_HEIGHT = 250
local MAX_POI_ROWS = 5
local MAX_CANVAS_PINS = 64

local CLICK_HINT_LABELS = {
    alt_left = "Alt+좌클릭",
    shift_left = "Shift+좌클릭",
    off = "Ctrl+좌클릭",
}

local WorldMapOverlay = {
    card = nil,
    pinLayer = nil,
    pinPool = {},
    revealTexPool = {},
    heatTexPool = {},
    petHeatTexPool = {},
    headerLabel = nil,
    coordLabel = nil,
    zoneLabel = nil,
    wayInput = nil,
    wayGoBtn = nil,
    wayClearBtn = nil,
    pinModeBtn = nil,
    pinClickMode = false,
    poiRows = {},
    ticker = nil,
    activeCategory = "all",
    activePreset = nil,
    showQuestPins = true,
    showFogReveal = nil,
    showGatherHeatmap = nil,
    showPetHeatmap = nil,
    showFishingPools = nil,
    collapsed = true,
    presetBar = nil,
    filterBar = nil,
    extraBar = nil,
    collapseBtn = nil,
    lastMapID = nil,
    lastZoneName = nil,
    lastCanvasSig = nil,
    lastPinsEnabled = nil,
    cachedPinKey = nil,
    cachedPinList = nil,
    initialized = false,
}
ns.Features.WorldMapOverlay = WorldMapOverlay

local function CollectCombinedPOIs()
    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Atlas")
    end
    local atlasPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.atlas_npcs
    if type(atlasPack) == "table" and type(atlasPack.entries) == "table" and #atlasPack.entries > 0 then
        local merged = {}
        local seen = {}
        for _, p in ipairs(ns.Domain.WorldMapModel.CORE_POIS) do
            merged[#merged + 1] = p
            seen[tostring(p.mapID) .. ":" .. tostring(p.name)] = true
        end
        for _, p in ipairs(atlasPack.entries) do
            local k = tostring(p.mapID) .. ":" .. tostring(p.name)
            if not seen[k] then
                merged[#merged + 1] = p
                seen[k] = true
            end
        end
        return merged
    end
    return ns.Domain.WorldMapModel.CORE_POIS
end

function WorldMapOverlay:GetActivePreset()
    if type(self.activePreset) == "string" then
        return ns.Domain.WorldMapModel.NormalizeMapPreset(self.activePreset)
    end
    local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "worldMapPreset")
    return ns.Domain.WorldMapModel.NormalizeMapPreset(saved)
end

function WorldMapOverlay:SetPreset(presetId)
    local norm = ns.Domain.WorldMapModel.NormalizeMapPreset(presetId)
    self.activePreset = norm
    self.activeCategory = "all"
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        ns.Api.ProfileStore:Set("ui", "worldMapPreset", norm)
    end
    if self.presetBar and type(self.presetBar.SetValue) == "function" then
        self.presetBar:SetValue(norm)
    end
    if self.filterBar and type(self.filterBar.SetValue) == "function" then
        self.filterBar:SetValue("all")
    end
    self:InvalidatePinCache()
    self:RefreshPOIs(self.lastMapID)
    local m = ns.Blizzard.WorldMapAdapter:GetCanvasMetrics()
    if self.lastMapID and m then
        self:RenderCanvasPins(self.lastMapID, m)
    end
    return norm
end

function WorldMapOverlay:EnsureCard()
    if self.card then
        return self.card
    end
    -- Clean World Map v2: Leatrix-style slim 32px coordinate bar by default + collapsible [필터 ▾] drawer
    local initH = self.collapsed and COLLAPSED_HEIGHT or EXPANDED_HEIGHT
    local card = W.PopupCard(_G.UIParent, OVERLAY_WIDTH, initH, "ForeverSuiteWorldMapOverlay", T.ELEVATION.L3_OVERLAY, { specialFrame = false })
    W.MakeDraggable(card, "worldMapOverlay", { point = "TOPLEFT", relPoint = "TOPLEFT", x = 32, y = -96 })

    local coord = W.Label(card, "내 위치: -  |  커서: -", "mono", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
    coord:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -9)
    coord:SetPoint("TOPRIGHT", card, "TOPRIGHT", -72, -9)

    local collapseBtn = W.MiniButton(card, self.collapsed and "필터 +" or "접기 -", 60, 20, function()
        WorldMapOverlay:SetCollapsed(not WorldMapOverlay.collapsed)
    end, "월드맵 필터 · 프리셋 · 좌표 내비 열기 / 접기")
    collapseBtn:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -6)

    local zone = W.Label(card, "지도: - · Alt+좌클릭 /way", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    zone:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -33)
    zone:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -33)

    -- MapTidy-style 1-click preset switcher (default: 퀘스트 집중)
    local curPreset = self:GetActivePreset()
    local presetBar = W.PillBar(card, {
        { value = "quest",  label = "퀘스트",    width = 68 },
        { value = "travel", label = "던전·교통", width = 76 },
        { value = "npc",    label = "마을NPC",   width = 70 },
        { value = "clean",  label = "핀숨김",    width = 62 },
    }, curPreset, function(val)
        WorldMapOverlay:SetPreset(val)
    end)
    presetBar:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -50)
    presetBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -50)

    -- Inline coordinate input bar + 1-click [핀찍기] map navigation toggle
    local wayInput = W.SearchBox(card, 166, "좌표 (55.2 41.8)", nil)
    wayInput:SetHeight(20)
    wayInput:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -76)
    wayInput:SetScript("OnEnterPressed", function(selfBox)
        WorldMapOverlay:SubmitWayInput(selfBox:GetText())
        selfBox:ClearFocus()
    end)

    local wayGoBtn = W.MiniButton(card, "이동", 40, 20, function()
        WorldMapOverlay:SubmitWayInput(wayInput:GetText())
        wayInput:ClearFocus()
    end, "입력한 좌표로 내비게이션 화살표 시작 (현재 보고 있는 지도 기준)")
    wayGoBtn:SetPoint("LEFT", wayInput, "RIGHT", 4, 0)

    local wayClearBtn = W.MiniButton(card, "해제", 38, 20, function()
        if ns.Features.NavigationHud then
            ns.Features.NavigationHud:Clear()
        end
        ns.Api.SafeAPI.Print("내비게이션 목적지를 해제했습니다.")
    end, "현재 활성 내비게이션 화살표 해제")
    wayClearBtn:SetPoint("LEFT", wayGoBtn, "RIGHT", 4, 0)

    local pinModeBtn = W.MiniButton(card, "핀찍기", 48, 20, function()
        WorldMapOverlay:SetPinClickMode(not WorldMapOverlay.pinClickMode)
    end, "켜면 월드맵 아무 곳이나 일반 좌클릭으로 바로 내비게이션 지정 (Ctrl+좌클릭 기본 핀도 자동 연동)")
    pinModeBtn:SetPoint("LEFT", wayClearBtn, "RIGHT", 4, 0)

    -- Layer toggles: Fog-of-War Reveal (default ON!), Gather Heatmap, Pet Heatmap, Fishing Pools, Quest Level Filter
    local revealDefaultOn = (ns.Api.ProfileStore:Get("ui", "worldMapReveal") ~= false)
    local revealBtn = W.MiniButton(card, "안개제거", 60, 18, function(btn)
        local nextVal = not (ns.Api.ProfileStore:Get("ui", "worldMapReveal") ~= false)
        ns.Api.ProfileStore:Set("ui", "worldMapReveal", nextVal)
        WorldMapOverlay.showFogReveal = nextVal
        btn:SetActive(nextVal)
        WorldMapOverlay.lastCanvasSig = nil
        WorldMapOverlay:Tick()
    end, "미탐험 지역 안개 제거 (전체 지도 개방 · 기본 ON)")
    revealBtn:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -100)
    revealBtn:SetActive(revealDefaultOn)

    local heatBtn = W.MiniButton(card, "채집맵", 50, 18, function(btn)
        local nextVal = not (ns.Api.ProfileStore:Get("ui", "worldMapHeatmap") == true)
        ns.Api.ProfileStore:Set("ui", "worldMapHeatmap", nextVal)
        WorldMapOverlay.showGatherHeatmap = nextVal
        btn:SetActive(nextVal)
        WorldMapOverlay.lastCanvasSig = nil
        WorldMapOverlay:Tick()
    end, "현재 지역 약초·광맥 채집 밀도 히트맵 토글")
    heatBtn:SetPoint("LEFT", revealBtn, "RIGHT", 4, 0)
    heatBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapHeatmap") == true)

    local petHeatBtn = W.MiniButton(card, "야수맵", 50, 18, function(btn)
        local nextVal = not (ns.Api.ProfileStore:Get("ui", "worldMapPetHeatmap") == true)
        ns.Api.ProfileStore:Set("ui", "worldMapPetHeatmap", nextVal)
        WorldMapOverlay.showPetHeatmap = nextVal
        btn:SetActive(nextVal)
        WorldMapOverlay.lastCanvasSig = nil
        WorldMapOverlay:Tick()
    end, "현재 지역 사냥꾼 야수 출현 밀도 히트맵 토글")
    petHeatBtn:SetPoint("LEFT", heatBtn, "RIGHT", 4, 0)
    petHeatBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapPetHeatmap") == true)

    local fishPoolDefaultOn = (ns.Api.ProfileStore:Get("ui", "worldMapFishingPools") ~= false)
    local fishPoolBtn = W.MiniButton(card, "어군핀", 50, 18, function(btn)
        local nextVal = not (ns.Api.ProfileStore:Get("ui", "worldMapFishingPools") ~= false)
        ns.Api.ProfileStore:Set("ui", "worldMapFishingPools", nextVal)
        WorldMapOverlay.showFishingPools = nextVal
        btn:SetActive(nextVal)
        WorldMapOverlay.cachedPinKey = nil
        WorldMapOverlay.lastCanvasSig = nil
        WorldMapOverlay:Tick()
    end, "현재 지역 어군(물고기 떼·표류 잔해) 스폰 핀 표시 토글")
    fishPoolBtn:SetPoint("LEFT", petHeatBtn, "RIGHT", 4, 0)
    fishPoolBtn:SetActive(fishPoolDefaultOn)

    local function SyncQuestLvButton(btn, mode)
        if not btn then return end
        local m = mode or "appropriate"
        local lbl = (m == "all") and "전체퀘" or ((m == "available") and "회색제외" or "적정퀘만")
        btn:SetLabel(lbl)
        btn:SetActive(m ~= "all")
    end
    self._syncQuestLvButton = SyncQuestLvButton

    local questLvBtn = W.MiniButton(card, "적정퀘만", 68, 18, function(btn)
        local cur = ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter") or "appropriate"
        local nextMode = (cur == "appropriate") and "available" or ((cur == "available") and "all" or "appropriate")
        local ok = ns.Api.ProfileStore:Set("ui", "worldMapQuestLevelFilter", nextMode)
        if ok ~= false then
            SyncQuestLvButton(btn, nextMode)
        end
    end, "월드맵 퀘스트 레벨 필터 순환: 적정퀘만(-5/+3 · 60Lv은 53~60) → 회색제외 → 전체퀘")
    questLvBtn:SetPoint("LEFT", fishPoolBtn, "RIGHT", 4, 0)
    SyncQuestLvButton(questLvBtn, ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter") or "appropriate")

    local filterBar = W.PillBar(card, {
        { value = "all", label = "전체", width = 48 },
        { value = "dungeon", label = "던전", width = 48 },
        { value = "trainer", label = "상급자", width = 58 },
        { value = "service", label = "서비스", width = 58 },
        { value = "transport", label = "교통편", width = 60 },
    }, self.activeCategory, function(cat)
        WorldMapOverlay.activeCategory = cat
        WorldMapOverlay.cachedPinKey = nil
        WorldMapOverlay:RefreshPOIs(WorldMapOverlay.lastMapID)
        local m = ns.Blizzard.WorldMapAdapter:GetCanvasMetrics()
        if WorldMapOverlay.lastMapID and m then
            WorldMapOverlay:RenderCanvasPins(WorldMapOverlay.lastMapID, m)
        end
    end)
    filterBar:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -122)
    filterBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -122)

    for i = 1, MAX_POI_ROWS do
        local row = W.ListRow(card, 20, function(btn, mouseBtn)
            if mouseBtn and mouseBtn ~= "LeftButton" then return end
            local p = btn._poi
            if type(p) ~= "table" or type(p.mapID) ~= "number" then return end
            local title = tostring(p.name or "목적지")
            local ok, status
            if ns.Features.NavigationHud then
                ok, status = ns.Features.NavigationHud:SetTarget(p.mapID, p.x, p.y, title)
            else
                ok, status = ns.Api.NavPort.SetWaypoint(p.mapID, p.x, p.y)
            end
            if status == "ARRIVED" then
                ns.Api.SafeAPI.Print("이미 목적지 근처입니다: " .. title)
            elseif ok and status == "APPLIED" then
                ns.Api.SafeAPI.Print("지도 목적지 연결: " .. title .. " (" .. ns.Domain.WorldMapModel.FormatCoordPair(p.x, p.y) .. ")")
            elseif status == "DEFERRED" then
                ns.Api.SafeAPI.Print("화살표 활성화 (기본 핀은 지도/전투 종료 후 적용): " .. title)
            else
                ns.Api.SafeAPI.Print("화살표 안내 시작 (기본 핀 미지원 지역): " .. title)
            end
        end)
        row:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -(146 + (i - 1) * 20))
        row:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -(146 + (i - 1) * 20))
        row:Hide()
        self.poiRows[i] = row
    end

    card:Hide()
    self.card = card
    self.headerLabel = zone
    self.coordLabel = coord
    self.zoneLabel = zone
    self.presetBar = presetBar
    self.wayInput = wayInput
    self.wayGoBtn = wayGoBtn
    self.wayClearBtn = wayClearBtn
    self.pinModeBtn = pinModeBtn
    self.filterBar = filterBar
    self.revealBtn = revealBtn
    self.heatBtn = heatBtn
    self.petHeatBtn = petHeatBtn
    self.fishPoolBtn = fishPoolBtn
    self.questLvBtn = questLvBtn
    self.collapseBtn = collapseBtn
    self:SyncHeaderHint()
    self:SetCollapsed(self.collapsed)
    return card
end

function WorldMapOverlay:SyncHeaderHint()
    if not self.zoneLabel then return end
    local clickMode = (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "worldMapClickNav")) or "alt_left"
    local hint = self.pinClickMode and "지도 좌클릭 대기 중" or (CLICK_HINT_LABELS[clickMode] or "Alt+좌클릭")
    local zName = self.lastZoneName or "-"
    self.zoneLabel:SetText("지도: " .. zName .. " · " .. hint .. " /way")
end

function WorldMapOverlay:SetPinClickMode(enabled)
    self.pinClickMode = enabled and true or false
    if ns.Blizzard and ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.SetPinClickMode) == "function" then
        ns.Blizzard.WorldMapAdapter:SetPinClickMode(self.pinClickMode)
    end
    if self.pinModeBtn then
        self.pinModeBtn:SetActive(self.pinClickMode)
    end
    self:SyncHeaderHint()
    return self.pinClickMode
end

function WorldMapOverlay:SubmitWayInput(rawText)
    local parsed = ns.Domain.NavigationModel and ns.Domain.NavigationModel.ParseWayArgs(tostring(rawText or ""))
    if not parsed or parsed.cmd == "status" then
        ns.Api.SafeAPI.Print("좌표 형식 오류: 예) 55.2 41.8 또는 55.2, 41.8 광맥")
        return false, "INVALID_INPUT"
    end
    if parsed.cmd == "clear" then
        if ns.Features.NavigationHud then
            ns.Features.NavigationHud:Clear()
        end
        ns.Api.SafeAPI.Print("내비게이션 목적지를 해제했습니다.")
        return true, "CLEARED"
    end
    local viewMapID = ns.Blizzard and ns.Blizzard.WorldMapAdapter and ns.Blizzard.WorldMapAdapter:GetViewingMapID() or nil
    local pos = ns.Api.GameAdapters.GetPlayerPosition()
    local isZone = ns.Api.GameAdapters.IsZoneLevelMap
    local targetMapID = nil
    local fallbackNotice = nil
    if type(viewMapID) == "number" and viewMapID > 0 and ((type(isZone) ~= "function") or isZone(viewMapID)) then
        targetMapID = viewMapID
    elseif pos and type(pos.mapID) == "number" and pos.mapID > 0 and ((type(isZone) ~= "function") or isZone(pos.mapID)) then
        targetMapID = pos.mapID
        if type(viewMapID) == "number" and viewMapID > 0 then
            fallbackNotice = true
        end
    end
    if not targetMapID then
        ns.Api.SafeAPI.Print("대륙/월드 지도가 아닌 지역 지도를 연 뒤 좌표를 입력해 주세요.")
        return false, "NON_ZONE_MAP"
    end
    local mName = ns.Api.GameAdapters.GetMapName(targetMapID) or ("Map #" .. tostring(targetMapID))
    local label = parsed.label
    if label == string.format("%.1f, %.1f", parsed.x * 100, parsed.y * 100) then
        label = mName .. " " .. label
    end
    local ok, status = false, "NO_HUD"
    if ns.Features.NavigationHud then
        ok, status = ns.Features.NavigationHud:SetTarget(targetMapID, parsed.x, parsed.y, label)
    end
    if status == "ARRIVED" then
        ns.Api.SafeAPI.Print("이미 목적지 근처입니다: " .. label)
    elseif fallbackNotice then
        ns.Api.SafeAPI.Print("좌표 내비게이션 설정 (대륙 지도 대신 현재 지역 '" .. mName .. "' 기준): " .. label)
    else
        ns.Api.SafeAPI.Print("좌표 내비게이션 설정: " .. label)
    end
    return true, status or (ok and "OK" or "SET")
end

function WorldMapOverlay:SetCollapsed(flag)
    self.collapsed = flag and true or false
    if not self.card then return end
    if self.collapseBtn then
        self.collapseBtn:SetLabel(self.collapsed and "필터 +" or "접기 -")
        self.collapseBtn:SetActive(not self.collapsed)
    end
    if self.collapsed then
        if self.pinClickMode then
            self:SetPinClickMode(false)
        end
        if self.wayInput and type(self.wayInput.ClearFocus) == "function" then
            self.wayInput:ClearFocus()
        end
        self.card:SetHeight(COLLAPSED_HEIGHT)
        if self.zoneLabel then self.zoneLabel:Hide() end
        if self.presetBar then self.presetBar:Hide() end
        if self.wayInput then self.wayInput:Hide() end
        if self.wayGoBtn then self.wayGoBtn:Hide() end
        if self.wayClearBtn then self.wayClearBtn:Hide() end
        if self.pinModeBtn then self.pinModeBtn:Hide() end
        if self.revealBtn then self.revealBtn:Hide() end
        if self.heatBtn then self.heatBtn:Hide() end
        if self.petHeatBtn then self.petHeatBtn:Hide() end
        if self.fishPoolBtn then self.fishPoolBtn:Hide() end
        if self.questLvBtn then self.questLvBtn:Hide() end
        if self.filterBar then self.filterBar:Hide() end
        for i = 1, MAX_POI_ROWS do
            if self.poiRows[i] then self.poiRows[i]:Hide() end
        end
    else
        self.card:SetHeight(EXPANDED_HEIGHT)
        if self.zoneLabel then self.zoneLabel:Show() end
        if self.presetBar then self.presetBar:Show() end
        if self.wayInput then self.wayInput:Show() end
        if self.wayGoBtn then self.wayGoBtn:Show() end
        if self.wayClearBtn then self.wayClearBtn:Show() end
        if self.pinModeBtn then self.pinModeBtn:Show() end
        if self.revealBtn then self.revealBtn:Show() end
        if self.heatBtn then self.heatBtn:Show() end
        if self.petHeatBtn then self.petHeatBtn:Show() end
        if self.fishPoolBtn then self.fishPoolBtn:Show() end
        if self.questLvBtn then self.questLvBtn:Show() end
        if self.filterBar then self.filterBar:Show() end
        self:RefreshPOIs(self.lastMapID)
    end
end

function WorldMapOverlay:RefreshPOIs(mapID)
    if not self.card or self.collapsed then return end
    local faction = ns.Api.GameAdapters.GetPlayerFaction()
    local pois = ns.Domain.WorldMapModel.FilterPOIs(CollectCombinedPOIs(), mapID, self.activeCategory, "", MAX_POI_ROWS, faction)
    for i = 1, MAX_POI_ROWS do
        local row = self.poiRows[i]
        local p = pois[i]
        if p then
            row._poi = p
            row._left:SetText(tostring(p.name or "NPC"))
            row._right:SetText(ns.Domain.WorldMapModel.FormatCoordPair(p.x, p.y))
            row:Show()
        else
            row._poi = nil
            row:Hide()
        end
    end
end

function WorldMapOverlay:EnsurePinLayer()
    if self.pinLayer then
        return self.pinLayer
    end
    -- Zero-Taint UIParent-owned pin overlay (NEVER AddDataProvider / AcquirePin / child of WorldMapFrame!)
    local layer = W.HudContainer("ForeverSuiteWorldMapPinLayer", 1, 1)
    layer:SetFrameStrata(T.ELEVATION.L3_OVERLAY)
    layer:EnableMouse(false)
    layer:Hide()
    self.pinLayer = layer
    return layer
end

local STRATA_ABOVE = {
    BACKGROUND = "DIALOG",
    LOW = "DIALOG",
    MEDIUM = "DIALOG",
    HIGH = "DIALOG",
    DIALOG = "FULLSCREEN",
    FULLSCREEN = "FULLSCREEN_DIALOG",
    FULLSCREEN_DIALOG = "FULLSCREEN_DIALOG",
    TOOLTIP = "TOOLTIP",
}

local function IsTopModalBlockingMapPins()
    local hub = ns.UI and ns.UI.CommandHub and ns.UI.CommandHub.window
    if type(hub) == "table" and type(hub.IsShown) == "function" and hub:IsShown() then
        return true
    end
    local pal = ns.Features and ns.Features.CommandPalette and ns.Features.CommandPalette.frame
    if type(pal) == "table" and type(pal.IsShown) == "function" and pal:IsShown() then
        return true
    end
    return false
end

function WorldMapOverlay:SyncMapStrata(metrics)
    local rawStrata = (type(metrics) == "table" and type(metrics.strata) == "string" and metrics.strata ~= "")
        and metrics.strata or "HIGH"
    -- Promote strictly above WorldMapFrame.ScrollContainer / internal MapCanvas pins (FrameLevel 2000+)
    -- so ForeverSuite pins and coordinate bar are NEVER occluded behind the map canvas!
    local targetStrata = STRATA_ABOVE[rawStrata] or T.ELEVATION.L3_OVERLAY
    local baseLevel = (type(metrics) == "table" and type(metrics.level) == "number") and metrics.level or 10
    local pinLevel = (rawStrata == "FULLSCREEN_DIALOG" or rawStrata == "TOOLTIP") and (baseLevel + 3000) or (baseLevel + 20)
    local cardLevel = pinLevel + 20
    if self.pinLayer then
        if type(self.pinLayer.SetFrameStrata) == "function" then
            pcall(self.pinLayer.SetFrameStrata, self.pinLayer, targetStrata)
        end
        if type(self.pinLayer.SetFrameLevel) == "function" then
            pcall(self.pinLayer.SetFrameLevel, self.pinLayer, pinLevel)
        end
    end
    if self.card then
        local savedPos = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("worldMapOverlay")
        if not (type(savedPos) == "table" and type(savedPos.point) == "string") then
            local host = (_G.WorldMapFrame and _G.WorldMapFrame.ScrollContainer) or _G.WorldMapFrame
            if type(host) == "table" and type(host.GetLeft) == "function" and type(host.GetTop) == "function" then
                local okL, hl = pcall(host.GetLeft, host)
                local okT, ht = pcall(host.GetTop, host)
                if okL and okT and type(hl) == "number" and type(ht) == "number"
                    and (not ns.Api.SafeAPI.IsSecret(hl)) and (not ns.Api.SafeAPI.IsSecret(ht))
                    and hl >= 0 and ht > 0
                then
                    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
                    local uiScale = 1.0
                    if _G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function" then
                        local okU, u = pcall(_G.UIParent.GetEffectiveScale, _G.UIParent)
                        if okU and (not (isSec and isSec(u))) and type(u) == "number" and u > 0 then
                            uiScale = u
                        end
                    end
                    local hScale = uiScale
                    if type(host.GetEffectiveScale) == "function" then
                        local okH, hs = pcall(host.GetEffectiveScale, host)
                        if okH and (not (isSec and isSec(hs))) and type(hs) == "number" and hs > 0 then
                            hScale = hs
                        end
                    end
                    local ratio = hScale / uiScale
                    local cardScale = 1.0
                    if type(self.card.GetScale) == "function" then
                        local okCS, cs = pcall(self.card.GetScale, self.card)
                        if okCS and (not (isSec and isSec(cs))) and type(cs) == "number" and cs > 0 then
                            cardScale = cs
                        end
                    end
                    if cardScale == 1.0 and type(self.card._fsHudScale) == "number" and self.card._fsHudScale > 0 then
                        cardScale = self.card._fsHudScale
                    end
                    self.card:ClearAllPoints()
                    self.card:SetPoint("TOPLEFT", _G.UIParent, "BOTTOMLEFT", (hl * ratio + 12) / cardScale, (ht * ratio - 12) / cardScale)
                end
            end
        end
        if type(self.card.SetFrameStrata) == "function" then
            pcall(self.card.SetFrameStrata, self.card, targetStrata)
        end
        if type(self.card.SetFrameLevel) == "function" then
            pcall(self.card.SetFrameLevel, self.card, cardLevel)
        end
        local rim = self.card._fsSurfaceRim
        if rim then
            if type(rim.SetFrameStrata) == "function" then
                pcall(rim.SetFrameStrata, rim, targetStrata)
            end
            if type(rim.SetFrameLevel) == "function" then
                pcall(rim.SetFrameLevel, rim, cardLevel + 1)
            end
        end
    end
end

function WorldMapOverlay:EnsureCanvasPin(idx)
    if self.pinPool[idx] then
        return self.pinPool[idx]
    end
    local layer = self:EnsurePinLayer()
    -- Clean World Map v2: borderless, zero-chrome symbol pin (replaces heavy 22x22 square MiniButton box)
    local pin = W.MapPin(layer, 16, function(btn)
        local p = btn._pinData
        if type(p) ~= "table" or type(p.mapID) ~= "number" then return end
        local title = tostring(p.label or p.name or ("퀘스트 #" .. tostring(p.questID or "")))
        local isActiveQuestPin = (p.kind == "quest_active" or p.kind == "quest_turnin") and type(p.questID) == "number" and p.questID > 0
        if isActiveQuestPin then
            ns.Api.NavPort.RequestSuperTrack(p.questID)
            if ns.Features.NavigationHud then
                ns.Features.NavigationHud.dismissedQuestID = nil
                ns.Features.NavigationHud:SetTarget(p.mapID, p.x, p.y, title, {
                    source = "quest",
                    questID = p.questID,
                    isComplete = (p.kind == "quest_turnin"),
                })
            end
        elseif ns.Features.NavigationHud then
            ns.Features.NavigationHud:SetTarget(p.mapID, p.x, p.y, title)
        else
            ns.Api.NavPort.SetWaypoint(p.mapID, p.x, p.y)
        end
        ns.Api.SafeAPI.Print("월드맵 핀 내비게이션: " .. title .. " (" .. ns.Domain.WorldMapModel.FormatCoordPair(p.x, p.y) .. ")")
    end, "클릭하여 /way 안내")
    pin:Hide()
    self.pinPool[idx] = pin
    return pin
end

function WorldMapOverlay:HidePinButtonsOnly()
    for i = 1, #self.pinPool do
        self.pinPool[i]:Hide()
    end
end

function WorldMapOverlay:HideCanvasPins()
    self:HidePinButtonsOnly()
    for i = 1, #self.revealTexPool do
        self.revealTexPool[i]:Hide()
    end
    for i = 1, #self.heatTexPool do
        self.heatTexPool[i]:Hide()
    end
    for i = 1, #self.petHeatTexPool do
        self.petHeatTexPool[i]:Hide()
    end
    if self.pinLayer then
        self.pinLayer:Hide()
    end
end

-- E6: Quick map gesture (configurable Alt/Shift click or 1-click [핀찍기] mode) - set /way to clicked map coords
function WorldMapOverlay:PinCurrentCursorLocation(explicitMapID, explicitNx, explicitNy, triggerMode)
    local mapID = explicitMapID or ns.Blizzard.WorldMapAdapter:GetViewingMapID()
    local nx, ny = explicitNx, explicitNy
    if not (type(nx) == "number" and type(ny) == "number") then
        local cx, cy = ns.Api.GameAdapters.GetCursorScreenPosition()
        local metrics = ns.Blizzard.WorldMapAdapter:GetCanvasMetrics()
        if not (mapID and cx and cy and metrics) then return false end
        nx, ny = ns.Domain.WorldMapModel.ComputeCursorCoords(cx, cy, metrics.scale, metrics.left, metrics.bottom, metrics.width, metrics.height)
    end
    if not (mapID and nx and ny) then return false end
    if type(ns.Api.GameAdapters.IsZoneLevelMap) == "function" and not ns.Api.GameAdapters.IsZoneLevelMap(mapID) then
        if triggerMode == "pin_mode" then
            self:SetPinClickMode(false)
        end
        ns.Api.SafeAPI.Print("대륙/월드 지도가 아닌 지역 지도에서 클릭해 주세요.")
        return false, "NON_ZONE_MAP"
    end
    local mName = ns.Api.GameAdapters.GetMapName(mapID) or ("Map #" .. tostring(mapID))
    local label = mName .. " " .. ns.Domain.WorldMapModel.FormatCoordPair(nx, ny)
    if ns.Features.NavigationHud then
        ns.Features.NavigationHud:SetTarget(mapID, nx, ny, label)
    end
    if triggerMode == "pin_mode" then
        self:SetPinClickMode(false)
    end
    ns.Api.SafeAPI.Print("지도 커서 /way 설정: " .. label)
    return true
end

-- E6 & E7: Render Zero-Taint Fog-of-War Reveal (native exploration layer at 100% alpha underneath all Blizzard pins,
--          with UIParent fallback for mocks), Gather Heatmap, and Hunter Pet Heatmap overlays
function WorldMapOverlay:RenderMapExtras(mapID, metrics)
    for i = 1, #self.revealTexPool do self.revealTexPool[i]:Hide() end
    for i = 1, #self.heatTexPool do self.heatTexPool[i]:Hide() end
    for i = 1, #self.petHeatTexPool do self.petHeatTexPool[i]:Hide() end
    if not (mapID and metrics) then
        if ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.HideNativeReveal) == "function" then
            ns.Blizzard.WorldMapAdapter:HideNativeReveal()
        end
        return 0, 0, 0
    end
    local modalBlocking = IsTopModalBlockingMapPins()
    local wantReveal
    if self.showFogReveal ~= nil then
        wantReveal = (self.showFogReveal == true)
    else
        wantReveal = (ns.Api.ProfileStore:Get("ui", "worldMapReveal") ~= false)
    end
    local wantHeat
    if self.showGatherHeatmap ~= nil then
        wantHeat = (self.showGatherHeatmap == true)
    else
        wantHeat = (ns.Api.ProfileStore:Get("ui", "worldMapHeatmap") == true)
    end
    local wantPetHeat
    if self.showPetHeatmap ~= nil then
        wantPetHeat = (self.showPetHeatmap == true)
    else
        wantPetHeat = (ns.Api.ProfileStore:Get("ui", "worldMapPetHeatmap") == true)
    end
    if not wantReveal then
        if ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.HideNativeReveal) == "function" then
            ns.Blizzard.WorldMapAdapter:HideNativeReveal()
        end
    end
    if not (wantReveal or wantHeat or wantPetHeat) then return 0, 0, 0 end

    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_MapExtra")
        if wantHeat or wantPetHeat then ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Media_Assets") end
    end
    local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
    local revCount, heatCount, petHeatCount = 0, 0, 0

    if wantReveal then
        if packs.map_reveal and type(packs.map_reveal.entries) == "table" then
            local exploredSet = ns.Blizzard.WorldMapAdapter.GetExploredFileSet(mapID)
            local tiles = ns.Domain.WorldMapModel.FilterRevealTiles(packs.map_reveal.entries, mapID)
            local usedNative, nativeInfo = false, nil
            if ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.RenderNativeReveal) == "function" then
                usedNative, nativeInfo = ns.Blizzard.WorldMapAdapter:RenderNativeReveal(mapID, tiles, exploredSet)
            end
            if usedNative then
                revCount = (type(nativeInfo) == "number") and nativeInfo or 0
            elseif (not modalBlocking) and nativeInfo ~= "LEATRIX_ACTIVE" then
                local layer = self:EnsurePinLayer()
                layer:Show()
                for _, tile in ipairs(tiles) do
                    local subTiles = ns.Domain.WorldMapModel.ExpandRevealSubTiles(tile, exploredSet)
                    for _, sub in ipairs(subTiles) do
                        if revCount >= 128 then break end
                        local rLeft = metrics.left + ((sub.x / 1002.0) * metrics.width)
                        local rTop = metrics.bottom + ((1 - (sub.y / 668.0)) * metrics.height)
                        local rW = (sub.w / 1002.0) * metrics.width
                        local rH = (sub.h / 668.0) * metrics.height
                        local cl, cb, cw, ch, nu1, nu2, nv1, nv2 = ns.Domain.WorldMapModel.ClipOverlayRect(
                            rLeft, rTop - rH, rLeft + rW, rTop, 0, sub.u2 or 1, 0, sub.v2 or 1, metrics.clip
                        )
                        if cl and cw > 0.5 and ch > 0.5 then
                            revCount = revCount + 1
                            local tx = self.revealTexPool[revCount]
                            if not tx then
                                tx = layer:CreateTexture(nil, "BACKGROUND")
                                self.revealTexPool[revCount] = tx
                            end
                            pcall(tx.SetTexture, tx, sub.fileID)
                            if type(tx.SetTexCoord) == "function" then
                                pcall(tx.SetTexCoord, tx, nu1, nu2, nv1, nv2)
                            end
                            tx:SetAlpha(0.85)
                            tx:SetSize(cw, ch)
                            tx:ClearAllPoints()
                            tx:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", cl, cb)
                            tx:Show()
                        end
                    end
                end
            end
        elseif ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.HideNativeReveal) == "function" then
            ns.Blizzard.WorldMapAdapter:HideNativeReveal()
        end
    end

    if modalBlocking then
        return revCount, 0, 0
    end

    local layer = (wantHeat or wantPetHeat) and self:EnsurePinLayer() or nil
    if layer then layer:Show() end

    if wantHeat and packs.gather_heatmap and type(packs.gather_heatmap.entries) == "table" then
        local heats = ns.Domain.WorldMapModel.FilterGatherHeatmaps(packs.gather_heatmap.entries, mapID, 4)
        for _, h in ipairs(heats) do
            local cl, cb, cw, ch, nu1, nu2, nv1, nv2 = ns.Domain.WorldMapModel.ClipOverlayRect(
                metrics.left, metrics.bottom, metrics.left + metrics.width, metrics.bottom + metrics.height,
                h.u1 or 0, h.u2 or 1, h.v1 or 0, h.v2 or 1, metrics.clip
            )
            if cl and cw > 0.5 and ch > 0.5 then
                heatCount = heatCount + 1
                local tx = self.heatTexPool[heatCount]
                if not tx then
                    tx = layer:CreateTexture(nil, "ARTWORK")
                    self.heatTexPool[heatCount] = tx
                end
                pcall(tx.SetTexture, tx, h.file)
                if type(tx.SetTexCoord) == "function" then
                    pcall(tx.SetTexCoord, tx, nu1, nu2, nv1, nv2)
                end
                tx:SetAlpha(0.45)
                tx:SetSize(cw, ch)
                tx:ClearAllPoints()
                tx:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", cl, cb)
                tx:Show()
            end
        end
    end

    if wantPetHeat and packs.pet_heatmap and type(packs.pet_heatmap.entries) == "table" then
        local pHeats = ns.Domain.WorldMapModel.FilterPetHeatmaps(packs.pet_heatmap.entries, mapID, 12)
        for _, ph in ipairs(pHeats) do
            local rx0 = type(ph.x0) == "number" and ph.x0 or 0
            local rx1 = type(ph.x1) == "number" and ph.x1 or 1
            local ry0 = type(ph.y0) == "number" and ph.y0 or 0
            local ry1 = type(ph.y1) == "number" and ph.y1 or 1
            local minX, maxX = (rx0 <= rx1) and rx0 or rx1, (rx0 <= rx1) and rx1 or rx0
            local minY, maxY = (ry0 <= ry1) and ry0 or ry1, (ry0 <= ry1) and ry1 or ry0
            local rLeft = metrics.left + (minX * metrics.width)
            local rRight = metrics.left + (maxX * metrics.width)
            local rTop = metrics.bottom + ((1 - minY) * metrics.height)
            local rBottom = metrics.bottom + ((1 - maxY) * metrics.height)
            local cl, cb, cw, ch, nu1, nu2, nv1, nv2 = ns.Domain.WorldMapModel.ClipOverlayRect(
                rLeft, rBottom, rRight, rTop,
                ph.u1 or 0, ph.u2 or 1, ph.v1 or 0, ph.v2 or 1, metrics.clip
            )
            if cl and cw > 1 and ch > 1 then
                petHeatCount = petHeatCount + 1
                local tx = self.petHeatTexPool[petHeatCount]
                if not tx then
                    tx = layer:CreateTexture(nil, "ARTWORK")
                    self.petHeatTexPool[petHeatCount] = tx
                end
                pcall(tx.SetTexture, tx, ph.file)
                if type(tx.SetTexCoord) == "function" then
                    pcall(tx.SetTexCoord, tx, nu1, nu2, nv1, nv2)
                end
                tx:SetAlpha(0.60)
                tx:SetSize(cw, ch)
                tx:ClearAllPoints()
                tx:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", cl, cb)
                tx:Show()
            end
        end
    end
    return revCount, heatCount, petHeatCount
end

local PIN_ICON_BY_KIND = {
    quest = "Interface\\GossipFrame\\AvailableQuestIcon",
    quest_turnin = "Interface\\GossipFrame\\ActiveQuestIcon",
    quest_active = "Interface\\Icons\\INV_Scroll_03",
    dungeon = "Interface\\Icons\\INV_Misc_Map_01",
    fishing_pool = "Interface\\Icons\\Trade_Fishing",
    trainer = "Interface\\Icons\\Trade_BlackSmithing",
    transport = T.ICON.CUSTOM.transport,
    service = T.ICON.CUSTOM.coinGold,
}

function WorldMapOverlay:GetIndexedQuestEntries(qPack, mapID, dataEpoch)
    local entries = qPack and qPack.entries
    if type(entries) ~= "table" then return nil end
    local count = #entries
    if self._qIndexRef ~= entries or self._qIndexCount ~= count or self._qIndexEpoch ~= dataEpoch then
        local byMap = {}
        for i = 1, count do
            local qp = entries[i]
            if type(qp) == "table" and type(qp.mapID) == "number" then
                local bucket = byMap[qp.mapID]
                if not bucket then
                    bucket = {}
                    byMap[qp.mapID] = bucket
                end
                bucket[#bucket + 1] = qp
            end
        end
        self._qIndexRef = entries
        self._qIndexCount = count
        self._qIndexEpoch = dataEpoch
        self._qIndexByMap = byMap
    end
    return self._qIndexByMap and self._qIndexByMap[mapID] or {}
end

function WorldMapOverlay:InvalidatePinCache()
    self.cachedPinKey = nil
    self.cachedPinList = nil
    self.lastCanvasSig = nil
end

function WorldMapOverlay:BuildPinListForMap(mapID)
    local preset = self:GetActivePreset()
    if preset == "clean" then
        return {}
    end
    local allowQuests = self.showQuestPins and ns.Domain.WorldMapModel.AllowsPinKindForPreset("quest", preset, self.activeCategory)
    if allowQuests and not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_MapPins")
    end
    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Atlas")
    end
    local qPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.map_quest_starts
    local atlasPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.atlas_npcs
    local qReady = (not allowQuests) or (type(qPack) == "table" and type(qPack.entries) == "table")
    local atlasReady = (type(atlasPack) == "table" and type(atlasPack.entries) == "table")
    local dataEpoch = (ns.Api.DataHub and type(ns.Api.DataHub.GetEpoch) == "function" and ns.Api.DataHub:GetEpoch()) or 0
    local playerLv = ns.Api.GameAdapters.GetPlayerLevel()
    local levelFilter = (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter")) or "appropriate"
    local activePins = (allowQuests and type(ns.Api.GameAdapters.GetActiveQuestPinsOnMap) == "function")
        and ns.Api.GameAdapters.GetActiveQuestPinsOnMap(mapID) or {}
    local activeSigParts = {}
    for _, ap in ipairs(activePins) do
        activeSigParts[#activeSigParts + 1] = tostring(ap.questID) .. ":" .. (ap.isComplete and "1" or "0")
            .. ":" .. (ap.isSuperTracked and "S" or "N")
            .. ":" .. tostring(math.floor((ap.x or 0) * 200 + 0.5)) .. "," .. tostring(math.floor((ap.y or 0) * 200 + 0.5))
            .. ":" .. tostring(ap.objectiveSummary or "")
    end
    local factionKey = tostring(ns.Api.GameAdapters.GetPlayerFaction() or "")
    local allowFishPools = (ns.Api.ProfileStore:Get("ui", "worldMapFishingPools") ~= false)
    local allowLoreBooks = (ns.Api.ProfileStore:Get("ui", "showLoreBookPins") == true)
    local loreReadSig = (allowLoreBooks and ns.Features.LoreBooksModule and type(ns.Features.LoreBooksModule.GetReadSignature) == "function")
        and ns.Features.LoreBooksModule:GetReadSignature() or 0
    local yieldRarePins = (ns.Bridges and ns.Bridges.RareScanner and type(ns.Bridges.RareScanner.ShouldYieldRarePins) == "function"
        and ns.Bridges.RareScanner:ShouldYieldRarePins() == true) or false
    local cacheKey = tostring(mapID) .. "|" .. tostring(preset) .. "|" .. tostring(self.activeCategory) .. "|" .. tostring(allowQuests)
        .. "|" .. tostring(allowFishPools) .. "|" .. tostring(allowLoreBooks) .. ":" .. tostring(loreReadSig) .. "|" .. tostring(yieldRarePins)
        .. "|" .. tostring(playerLv or 0) .. "|" .. tostring(levelFilter) .. "|" .. factionKey
        .. "|" .. tostring(qReady) .. "|" .. tostring(atlasReady)
        .. "|" .. tostring(dataEpoch) .. "|" .. table.concat(activeSigParts, ",")
    if qReady and self.cachedPinKey == cacheKey and type(self.cachedPinList) == "table" then
        return self.cachedPinList
    end

    local combined = {}
    -- 0. Accepted Completed Turn-In `?` & Active Objective `★` pins on this map (priority #1, deduped per coord bucket)
    if allowQuests and #activePins > 0 then
        local activeByCoord = {}
        for _, ap in ipairs(activePins) do
            local isComp = (ap.isComplete == true)
            local ck = (isComp and "T:" or "A:") .. tostring(math.floor((ap.x or 0) * 200 + 0.5)) .. ":" .. tostring(math.floor((ap.y or 0) * 200 + 0.5))
            local existing = activeByCoord[ck]
            if existing then
                existing._extraCount = (existing._extraCount or 0) + 1
                if ap.isSuperTracked == true then existing.isSuperTracked = true end
                existing.label = existing._baseLabel .. " 외 " .. tostring(existing._extraCount) .. "건"
            else
                local objNote = (type(ap.objectiveSummary) == "string" and ap.objectiveSummary ~= "")
                    and (" (" .. ap.objectiveSummary .. ")") or ""
                local baseLbl = (isComp and "[완료 보고] " or "[진행 중] ") .. tostring(ap.title or ("퀘스트 #" .. tostring(ap.questID))) .. objNote
                local rec = {
                    mapID = ap.mapID,
                    x = ap.x,
                    y = ap.y,
                    questID = ap.questID,
                    kind = isComp and "quest_turnin" or "quest_active",
                    glyph = isComp and "?" or "★",
                    icon = isComp and PIN_ICON_BY_KIND.quest_turnin or PIN_ICON_BY_KIND.quest_active,
                    borderCol = isComp and T.SEMANTIC.SUCCESS or (ap.isSuperTracked and T.BORDER.GOLD or T.SEMANTIC.INFO),
                    active = true,
                    isSuperTracked = (ap.isSuperTracked == true),
                    label = baseLbl,
                    _baseLabel = baseLbl,
                    _extraCount = 0,
                }
                activeByCoord[ck] = rec
                combined[#combined + 1] = rec
            end
        end
    end

    -- 1. Unaccepted Quest Start `!` pins from ForeverSuite_Data_MapPins (filtered by current level band by default)
    if allowQuests and type(qPack) == "table" and type(qPack.entries) == "table" then
        local mapEntries = self:GetIndexedQuestEntries(qPack, mapID, dataEpoch)
        local compSet, logSet = {}, {}
        for _, qp in ipairs(mapEntries) do
            if type(qp.questID) == "number" then
                compSet[qp.questID] = ns.Api.GameAdapters.IsQuestCompleted(qp.questID)
                logSet[qp.questID] = ns.Api.SafeAPI.IsQuestInLog(qp.questID)
                if type(qp.prereqID) == "number" and qp.prereqID > 0 then
                    compSet[qp.prereqID] = ns.Api.GameAdapters.IsQuestCompleted(qp.prereqID)
                end
            end
        end
        local qPins = ns.Domain.WorldMapModel.FilterQuestPins(mapEntries, mapID, {
            faction = ns.Api.GameAdapters.GetPlayerFaction(),
            completedSet = compSet,
            inLogSet = logSet,
            playerLevel = playerLv,
            levelFilter = levelFilter,
            dedupeCoords = (levelFilter ~= "all"),
            limit = (levelFilter == "all") and 26 or 20,
        })
        for _, qp in ipairs(qPins) do
            local _, diffCol = ns.Domain.QuestTrackerModel.GetClassicDifficulty(qp.level, playerLv)
            local extraTxt = (type(qp.extraCount) == "number" and qp.extraCount > 0)
                and (" 외 " .. tostring(qp.extraCount) .. "건") or ""
            local liveTitle = (type(qp.title) == "string" and qp.title ~= "") and qp.title
                or (type(ns.Api.GameAdapters.GetQuestTitle) == "function" and ns.Api.GameAdapters.GetQuestTitle(qp.questID))
                or ("퀘스트 #" .. tostring(qp.questID))
            combined[#combined + 1] = {
                mapID = qp.mapID,
                x = qp.x,
                y = qp.y,
                questID = qp.questID,
                kind = "quest",
                glyph = "!",
                icon = PIN_ICON_BY_KIND.quest,
                borderCol = diffCol or T.BORDER.GOLD,
                active = true,
                label = liveTitle .. " (" .. tostring(qp.npc or "") .. " · " .. ((type(qp.level) == "number" and qp.level > 0) and ("Lv." .. tostring(qp.level)) or "Lv.-") .. ")" .. extraTxt,
            }
        end
    end

    -- 2. Service NPC / Trainer / Dungeon Entrance / Transport Dock pins (preset-filtered BEFORE capping; NPC preset allows up to 40 so capital trainers are never truncated)
    local pois = ns.Domain.WorldMapModel.FilterPOIs(CollectCombinedPOIs(), mapID, self.activeCategory, "", 500, ns.Api.GameAdapters.GetPlayerFaction())
    local poiLimit = (preset == "npc") and 40 or 16
    local poiAdded = 0
    for _, p in ipairs(pois) do
        local cat = p.category or "service"
        local skipRare = yieldRarePins and (cat == "rare" or cat == "treasure" or cat == "chest")
        if (not skipRare) and ns.Domain.WorldMapModel.AllowsPinKindForPreset(cat, preset, self.activeCategory) then
            poiAdded = poiAdded + 1
            if poiAdded <= poiLimit then
                local g = (cat == "dungeon") and "D"
                    or ((cat == "trainer") and "T"
                    or ((cat == "transport") and "B" or "S"))
                combined[#combined + 1] = {
                    mapID = p.mapID,
                    x = p.x,
                    y = p.y,
                    kind = cat,
                    glyph = g,
                    icon = PIN_ICON_BY_KIND[cat] or PIN_ICON_BY_KIND.service,
                    borderCol = (cat == "dungeon" or cat == "transport") and T.BORDER.GOLD or T.SEMANTIC.INFO,
                    active = (cat == "dungeon" or cat == "transport"),
                    label = tostring(p.name or "NPC"),
                }
            end
        end
    end

    -- 3. FishRadar: Verified Static + Personal Fishing Pool pins (toggleable via [어군핀])
    if allowFishPools and ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.GetMergedPoolsForMap) == "function" then
        local fPools = ns.Features.FishingPoolRadar:GetMergedPoolsForMap(mapID)
        local poolCap = 40
        for i = 1, #fPools do
            if i > poolCap then break end
            local fp = fPools[i]
            local skillNote = (type(fp.minSkill) == "number" and fp.minSkill > 0) and (" · 숙련 " .. tostring(fp.minSkill)) or ""
            local obsNote = (type(fp.seenCount) == "number" and fp.seenCount > 0) and (" · 관측 " .. tostring(fp.seenCount) .. "회") or ""
            combined[#combined + 1] = {
                mapID = mapID,
                x = fp.x,
                y = fp.y,
                kind = "fishing_pool",
                glyph = "F",
                icon = PIN_ICON_BY_KIND.fishing_pool,
                borderCol = (fp.kind == "wreckage") and T.BORDER.GOLD or T.SEMANTIC.INFO,
                active = false,
                label = "[어군] " .. tostring(fp.name or "물고기 떼") .. skillNote .. obsNote,
            }
        end
    end

    -- 4. B1: WoW Forever Collectible Lore Books pins (opt-in, auto-yields when RareScanner is active)
    if ns.Features.LoreBooksModule and type(ns.Features.LoreBooksModule.GetPinsForMap) == "function" then
        local books = ns.Features.LoreBooksModule:GetPinsForMap(mapID)
        for i = 1, #books do
            local bk = books[i]
            combined[#combined + 1] = {
                mapID = mapID,
                x = bk.x,
                y = bk.y,
                kind = "quest_start",
                glyph = "B",
                icon = PIN_ICON_BY_KIND.quest_start,
                borderCol = T.BORDER.GOLD,
                active = false,
                label = "[도서] " .. tostring(bk.title or "수집 도서"),
            }
        end
    end

    if qReady and atlasReady then
        self.cachedPinKey = cacheKey
        self.cachedPinList = combined
    end
    return combined
end

function WorldMapOverlay:SetFocusedQuest(questID)
    local nextID = (type(questID) == "number" and questID > 0) and questID or nil
    if self.focusedQuestID == nextID then
        return self.focusedQuestID
    end
    self.focusedQuestID = nextID
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsWorldMapShown() then
        self:Tick()
    end
    return self.focusedQuestID
end

function WorldMapOverlay:GetFocusedQuest()
    return self.focusedQuestID
end

function WorldMapOverlay:ClearFocusIfMatch(questID)
    if type(questID) == "number" and questID > 0 and self.focusedQuestID == questID then
        self:SetFocusedQuest(nil)
        return true
    end
    return false
end

function WorldMapOverlay:SetHighlightedQuest(questID)
    local nextID = (type(questID) == "number" and questID > 0) and questID or nil
    if self.hoveredQuestID == nextID then
        return
    end
    self.hoveredQuestID = nextID
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsWorldMapShown() then
        self:Tick()
    end
end

function WorldMapOverlay:RenderCanvasPins(mapID, metrics)
    if not (mapID and metrics) or IsTopModalBlockingMapPins() then
        self:HideCanvasPins()
        return 0
    end
    if ns.Api.ProfileStore:Get("ui", "showWorldMapPins") == false then
        self:HidePinButtonsOnly()
        return 0
    end
    local combined = self:BuildPinListForMap(mapID)
    if type(self.focusedQuestID) == "number" and self.focusedQuestID > 0 then
        combined = ns.Domain.WorldMapModel.FilterPinsByFocus(combined, self.focusedQuestID)
    end
    if #combined == 0 then
        self:HidePinButtonsOnly()
        return 0
    end
    local layer = self:EnsurePinLayer()
    layer:Show()

    local superID = ns.Api.SafeAPI.GetSuperTrackedQuestID() or 0
    local hasSuperOnMap = false
    for i = 1, #combined do
        local it = combined[i]
        if it.isSuperTracked == true or (superID > 0 and it.questID == superID and it.kind == "quest_active") then
            hasSuperOnMap = true
            break
        end
    end

    local zoomFactor = 1.0
    if type(metrics.clip) == "table" and type(metrics.clip.left) == "number" and type(metrics.clip.right) == "number" then
        local clipW = metrics.clip.right - metrics.clip.left
        if clipW > 0 and type(metrics.width) == "number" and metrics.width > 0 then
            zoomFactor = metrics.width / clipW
        end
    end

    local projected = {}
    local cap = (#combined > MAX_CANVAS_PINS) and MAX_CANVAS_PINS or #combined
    for i = 1, cap do
        local item = combined[i]
        local sx, sy = ns.Domain.WorldMapModel.ProjectMapToScreen(item.x, item.y, metrics)
        if sx and sy then
            local isSuper = (item.isSuperTracked == true) or (superID > 0 and item.questID == superID and item.kind == "quest_active")
            local isHovered = (type(self.hoveredQuestID) == "number" and self.hoveredQuestID > 0 and item.questID == self.hoveredQuestID)
            local spec = ns.Domain.WorldMapModel.GetPinVisualSpec(item.kind, {
                isSuperTracked = isSuper,
                hasSuperTrack = hasSuperOnMap,
                isHovered = isHovered,
                zoomFactor = zoomFactor,
            })
            projected[#projected + 1] = { item = item, sx = sx, sy = sy, spec = spec }
        end
    end

    local clusterRadius = (zoomFactor >= 1.5) and 14 or 20
    local clusters = ns.Domain.WorldMapModel.ClusterScreenPins(projected, clusterRadius)
    local shown = 0
    for i = 1, #clusters do
        local cl = clusters[i]
        local rep = cl.rep
        local spec = cl.spec or {}
        shown = shown + 1
        local pin = self:EnsureCanvasPin(shown)
        pin._pinData = rep
        pin._clusterCount = cl.count
        pin._tooltipText = ns.Domain.WorldMapModel.FormatClusterTooltip(cl)
        if type(pin.Configure) == "function" then
            pin:Configure(rep.icon, spec.size or 16, spec.alpha or 1.0, spec.trim, cl.count)
        end
        pin:ClearAllPoints()
        pin:SetPoint("CENTER", _G.UIParent, "BOTTOMLEFT", cl.sx, cl.sy)
        pin:Show()
    end
    for i = shown + 1, #self.pinPool do
        self.pinPool[i]:Hide()
    end
    return shown
end

function WorldMapOverlay:Tick()
    if ns.Api.ProfileStore:Get("ui", "showWorldMapOverlay") == false then
        self:StopAndHide()
        return
    end
    if not ns.Api.SafeAPI.IsWorldMapShown() then
        self:StopAndHide()
        return
    end
    self:EnsureCard()

    local pos = ns.Api.GameAdapters.GetPlayerPosition()
    local playerTxt = pos and ns.Domain.WorldMapModel.FormatCoordPair(pos.x, pos.y) or "-"

    local metrics = ns.Blizzard.WorldMapAdapter:GetCanvasMetrics()
    self:SyncMapStrata(metrics)

    local cursorTxt = "-"
    local nx, ny = ns.Blizzard.WorldMapAdapter:GetNormalizedCursorPosition()
    if not (nx and ny) and metrics then
        local cx, cy = ns.Api.GameAdapters.GetCursorScreenPosition()
        if cx and cy then
            nx, ny = ns.Domain.WorldMapModel.ComputeCursorCoords(
                cx, cy, metrics.scale, metrics.left, metrics.bottom, metrics.width, metrics.height
            )
        end
    end
    if nx and ny then
        cursorTxt = ns.Domain.WorldMapModel.FormatCoordPair(nx, ny)
    end

    self.coordLabel:SetText("내 위치: " .. playerTxt .. "  |  커서: " .. cursorTxt)

    local mapID = ns.Blizzard.WorldMapAdapter:GetViewingMapID()
    local pinsEnabled = (ns.Api.ProfileStore:Get("ui", "showWorldMapPins") ~= false)
    local clipSig = (metrics and metrics.clip)
        and (tostring(metrics.clip.left) .. ":" .. tostring(metrics.clip.bottom) .. ":" .. tostring(metrics.clip.right) .. ":" .. tostring(metrics.clip.top))
        or ""
    local lvFilter = (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter")) or "appropriate"
    local preset = self:GetActivePreset()
    local curLv = ns.Api.GameAdapters.GetPlayerLevel() or 0
    local dataEpoch = (ns.Api.DataHub and type(ns.Api.DataHub.GetEpoch) == "function" and ns.Api.DataHub:GetEpoch()) or 0
    local superID = ns.Api.SafeAPI.GetSuperTrackedQuestID() or 0
    local modalBlocking = IsTopModalBlockingMapPins() and "1" or "0"
    local canvasSig = metrics
        and (tostring(metrics.left) .. ":" .. tostring(metrics.bottom) .. ":" .. tostring(metrics.width) .. ":" .. tostring(metrics.height) .. ":" .. clipSig .. ":" .. tostring(curLv) .. ":" .. tostring(lvFilter) .. ":" .. tostring(preset) .. ":" .. tostring(dataEpoch) .. ":" .. tostring(superID) .. ":" .. modalBlocking)
        or ""
    if mapID ~= self.lastMapID or canvasSig ~= self.lastCanvasSig or pinsEnabled ~= self.lastPinsEnabled then
        local mapChanged = (mapID ~= self.lastMapID)
        self.lastMapID = mapID
        self.lastCanvasSig = canvasSig
        self.lastPinsEnabled = pinsEnabled
        if mapChanged then
            local mName = mapID and ns.Api.GameAdapters.GetMapName(mapID) or nil
            self.lastZoneName = mName or (mapID and ("#" .. tostring(mapID)) or "-")
            self:SyncHeaderHint()
            self:RefreshPOIs(mapID)
        end
        self:RenderCanvasPins(mapID, metrics)
        self:RenderMapExtras(mapID, metrics)
    end
end

function WorldMapOverlay:OnWorldMapShown()
    if ns.Api.ProfileStore:Get("ui", "showWorldMapOverlay") == false then
        return
    end
    local card = self:EnsureCard()
    self.activePreset = nil
    if self.presetBar and type(self.presetBar.SetValue) == "function" then
        self.presetBar:SetValue(self:GetActivePreset())
    end
    if self.revealBtn then
        self.showFogReveal = (ns.Api.ProfileStore:Get("ui", "worldMapReveal") ~= false)
        self.revealBtn:SetActive(self.showFogReveal)
    end
    if self.heatBtn then
        self.showGatherHeatmap = (ns.Api.ProfileStore:Get("ui", "worldMapHeatmap") == true)
        self.heatBtn:SetActive(self.showGatherHeatmap)
    end
    if self.petHeatBtn then
        self.showPetHeatmap = (ns.Api.ProfileStore:Get("ui", "worldMapPetHeatmap") == true)
        self.petHeatBtn:SetActive(self.showPetHeatmap)
    end
    if self.fishPoolBtn then
        self.showFishingPools = (ns.Api.ProfileStore:Get("ui", "worldMapFishingPools") ~= false)
        self.fishPoolBtn:SetActive(self.showFishingPools)
    end
    if self.questLvBtn and type(self._syncQuestLvButton) == "function" then
        self._syncQuestLvButton(self.questLvBtn, ns.Api.ProfileStore:Get("ui", "worldMapQuestLevelFilter") or "appropriate")
    end
    self:SyncHeaderHint()
    card:Show()
    self.lastMapID = false
    self.lastCanvasSig = nil
    self.cachedPinKey = nil
    self:Tick()
    if not self.ticker then
        -- ≤10Hz (0.12s) ticker; cancelled immediately when WorldMap hides (Invariant I3)
        self.ticker = ns.Api.GameAdapters.StartTicker(0.12, function()
            WorldMapOverlay:Tick()
        end)
    end
end

function WorldMapOverlay:StopAndHide()
    if self.pinClickMode then
        self:SetPinClickMode(false)
    end
    if self.wayInput and type(self.wayInput.ClearFocus) == "function" then
        self.wayInput:ClearFocus()
    end
    if self.ticker then
        ns.Api.GameAdapters.CancelTicker(self.ticker)
        self.ticker = nil
    end
    self:HideCanvasPins()
    if ns.Blizzard.WorldMapAdapter and type(ns.Blizzard.WorldMapAdapter.HideNativeReveal) == "function" then
        ns.Blizzard.WorldMapAdapter:HideNativeReveal()
    end
    if self.card then
        self.card:Hide()
    end
end

function WorldMapOverlay:ApplyVisibility()
    -- Sync extra-overlay toggles cleanly when SettingsPage changes ProfileStore while map is open/closed
    self.showFogReveal = nil
    self.showGatherHeatmap = nil
    self.showPetHeatmap = nil
    self.showFishingPools = nil
    self.activePreset = nil
    if self.presetBar and type(self.presetBar.SetValue) == "function" then
        self.presetBar:SetValue(self:GetActivePreset())
    end
    if self.revealBtn then self.revealBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapReveal") ~= false) end
    if self.heatBtn then self.heatBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapHeatmap") == true) end
    if self.petHeatBtn then self.petHeatBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapPetHeatmap") == true) end
    if self.fishPoolBtn then self.fishPoolBtn:SetActive(ns.Api.ProfileStore:Get("ui", "worldMapFishingPools") ~= false) end
    if ns.Api.ProfileStore:Get("ui", "showWorldMapOverlay") == false then
        self:StopAndHide()
    elseif ns.Api.SafeAPI.IsWorldMapShown() then
        self:OnWorldMapShown()
    end
end

function WorldMapOverlay:Init()
    if self.initialized then
        return true
    end
    -- One-time Clean World Map v2 migration: enable fog-free full map & clean quest preset for existing profiles
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()
        and ns.Api.ProfileStore:GetState("worldMapCleanV2Migrated") ~= true
    then
        ns.Api.ProfileStore:Set("ui", "worldMapReveal", true)
        if not ns.Api.ProfileStore:Get("ui", "worldMapPreset") then
            ns.Api.ProfileStore:Set("ui", "worldMapPreset", "quest")
        end
        ns.Api.ProfileStore:SetState("worldMapCleanV2Migrated", true)
    end
    ns.Blizzard.WorldMapAdapter:RegisterCallbacks(
        function() WorldMapOverlay:OnWorldMapShown() end,
        function() WorldMapOverlay:StopAndHide() end
    )
    ns.Blizzard.WorldMapAdapter:RegisterCanvasClickCallback(function(mapID, nx, ny, triggerMode)
        WorldMapOverlay:PinCurrentCursorLocation(mapID, nx, ny, triggerMode)
    end)
    self.initialized = true
    if ns.Api.SafeAPI.IsWorldMapShown() then
        self:OnWorldMapShown()
    end
    return true
end
