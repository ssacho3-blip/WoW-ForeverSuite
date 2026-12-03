-- Module: Blizzard/WorldMapAdapter.lua
-- Responsibility: Zero-Taint read-only WorldMapFrame HookScript bridge (OnShow/OnHide callbacks, NavPort flush, canvas rect & mapID reader).
-- Layer: Blizzard (NEVER calls SetScript, AddDataProvider, AcquirePin, or writes fields on WorldMapFrame).
local _, ns = ...
ns.Blizzard = ns.Blizzard or {}

local pcall = pcall
local type = type
local ipairs = ipairs
local table_insert = table.insert

local WorldMapAdapter = {
    hooked = false,
    canvasClickHooked = false,
    onShowCallbacks = {},
    onHideCallbacks = {},
    onCanvasClickCallbacks = {},
    pinClickMode = false,
    _downX = nil,
    _downY = nil,
    _downMapID = nil,
    _downNx = nil,
    _downNy = nil,
    _revealFrame = nil,
    _revealTiles = {},
    _revealMapID = nil,
    _revealLayerIdx = nil,
    _revealMask = nil,
    _revealCount = 0,
}
ns.Blizzard.WorldMapAdapter = WorldMapAdapter

function WorldMapAdapter:SetPinClickMode(enabled)
    self.pinClickMode = enabled and true or false
end

function WorldMapAdapter:MatchesCanvasClickGesture(mouseBtn)
    local alt = ns.Api.GameAdapters.IsAltDown()
    local ctrl = ns.Api.GameAdapters.IsControlDown()
    local shift = ns.Api.GameAdapters.IsShiftDown()
    -- One-click [핀찍기] mode: plain LeftButton with no modifiers
    if self.pinClickMode and mouseBtn == "LeftButton" and (not alt) and (not ctrl) and (not shift) then
        return true, "pin_mode"
    end
    local mode = (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "worldMapClickNav")) or "alt_left"
    if mode == "off" then
        return false, "off"
    elseif mode == "shift_left" then
        return (mouseBtn == "LeftButton" and shift and (not alt) and (not ctrl)), mode
    end
    -- Default "alt_left": Alt+LeftClick (avoids RightClick zoom-out & Blizzard native Ctrl+LeftClick double-pin)
    return (mouseBtn == "LeftButton" and alt and (not ctrl) and (not shift)), "alt_left"
end

function WorldMapAdapter:RegisterCallbacks(onShow, onHide)
    if type(onShow) == "function" then
        table_insert(self.onShowCallbacks, onShow)
    end
    if type(onHide) == "function" then
        table_insert(self.onHideCallbacks, onHide)
    end
end

-- E6: Zero-Taint read-only WorldMap canvas modifier-click callback (Alt+RightClick or Ctrl+LeftClick -> /way)
function WorldMapAdapter:RegisterCanvasClickCallback(fn)
    if type(fn) == "function" then
        table_insert(self.onCanvasClickCallbacks, fn)
    end
end

-- E6: Read already-explored FileDataIDs for mapID so Fog-of-War overlay only reveals unexplored areas
function WorldMapAdapter.GetExploredFileSet(mapID)
    local explored = {}
    if type(mapID) ~= "number" or mapID <= 0 then return explored end
    if C_MapExplorationInfo and type(C_MapExplorationInfo.GetExploredMapTextures) == "function" then
        local list = ns.Api.SafeAPI.SafeRead(C_MapExplorationInfo.GetExploredMapTextures, mapID)
        if list ~= ns.Api.SafeAPI.UNAVAILABLE and type(list) == "table" then
            for _, info in ipairs(list) do
                if type(info) == "table" and type(info.fileDataIDs) == "table" then
                    for _, fid in ipairs(info.fileDataIDs) do
                        if type(fid) == "number" then explored[fid] = true end
                    end
                end
            end
        end
    end
    return explored
end

function WorldMapAdapter:GetViewingMapID()
    local wmf = _G.WorldMapFrame
    if type(wmf) == "table" and type(wmf.GetMapID) == "function" then
        local id = ns.Api.SafeAPI.SafeRead(wmf.GetMapID, wmf)
        if id ~= ns.Api.SafeAPI.UNAVAILABLE and type(id) == "number" and id > 0 then
            return id
        end
    end
    return nil
end

-- Returns { left, bottom, width, height, scale, clip, strata, level } in UIParent coordinate space (read-only), or nil.
-- Correctly converts ScrollContainer.Child coordinates by (canvasEffectiveScale / uiParentEffectiveScale)
-- and attaches the visible ScrollContainer viewport rectangle (`clip`) so zoomed-in pins & overlays never leak off-map!
function WorldMapAdapter:GetCanvasMetrics()
    local wmf = _G.WorldMapFrame
    if type(wmf) ~= "table" then
        return nil
    end
    local scroll = (type(wmf.ScrollContainer) == "table") and wmf.ScrollContainer or wmf
    local canvas = (type(scroll.Child) == "table") and scroll.Child or scroll
    if type(canvas.GetLeft) ~= "function" or type(canvas.GetBottom) ~= "function"
        or type(canvas.GetWidth) ~= "function" or type(canvas.GetHeight) ~= "function"
    then
        return nil
    end
    local U = ns.Api.SafeAPI.UNAVAILABLE
    local rawLeft = ns.Api.SafeAPI.SafeRead(canvas.GetLeft, canvas)
    local rawBottom = ns.Api.SafeAPI.SafeRead(canvas.GetBottom, canvas)
    local rawWidth = ns.Api.SafeAPI.SafeRead(canvas.GetWidth, canvas)
    local rawHeight = ns.Api.SafeAPI.SafeRead(canvas.GetHeight, canvas)
    local canvasScale = (type(canvas.GetEffectiveScale) == "function")
        and ns.Api.SafeAPI.SafeRead(canvas.GetEffectiveScale, canvas) or 1
    if rawLeft == U or rawBottom == U or rawWidth == U or rawHeight == U or canvasScale == U then
        return nil
    end
    if type(rawLeft) ~= "number" or type(rawBottom) ~= "number"
        or type(rawWidth) ~= "number" or rawWidth <= 0
        or type(rawHeight) ~= "number" or rawHeight <= 0
        or type(canvasScale) ~= "number" or canvasScale <= 0
    then
        return nil
    end

    local uiScale = 1
    if type(_G.UIParent) == "table" and type(_G.UIParent.GetEffectiveScale) == "function" then
        local s = ns.Api.SafeAPI.SafeRead(_G.UIParent.GetEffectiveScale, _G.UIParent)
        if s ~= U and type(s) == "number" and s > 0 then
            uiScale = s
        end
    end

    local ratio = canvasScale / uiScale
    local left = rawLeft * ratio
    local bottom = rawBottom * ratio
    local width = rawWidth * ratio
    local height = rawHeight * ratio

    local clip = nil
    if type(scroll.GetLeft) == "function" and type(scroll.GetBottom) == "function"
        and type(scroll.GetWidth) == "function" and type(scroll.GetHeight) == "function"
    then
        local sLeft = ns.Api.SafeAPI.SafeRead(scroll.GetLeft, scroll)
        local sBottom = ns.Api.SafeAPI.SafeRead(scroll.GetBottom, scroll)
        local sWidth = ns.Api.SafeAPI.SafeRead(scroll.GetWidth, scroll)
        local sHeight = ns.Api.SafeAPI.SafeRead(scroll.GetHeight, scroll)
        local sScale = (type(scroll.GetEffectiveScale) == "function")
            and ns.Api.SafeAPI.SafeRead(scroll.GetEffectiveScale, scroll) or canvasScale
        if sLeft ~= U and sBottom ~= U and sWidth ~= U and sHeight ~= U and sScale ~= U
            and type(sLeft) == "number" and type(sBottom) == "number"
            and type(sWidth) == "number" and sWidth > 0
            and type(sHeight) == "number" and sHeight > 0
            and type(sScale) == "number" and sScale > 0
        then
            local sRatio = sScale / uiScale
            clip = {
                left = sLeft * sRatio,
                bottom = sBottom * sRatio,
                right = (sLeft + sWidth) * sRatio,
                top = (sBottom + sHeight) * sRatio,
            }
        end
    end

    local strata = nil
    if type(wmf.GetFrameStrata) == "function" then
        local st = ns.Api.SafeAPI.SafeRead(wmf.GetFrameStrata, wmf)
        if st ~= U and type(st) == "string" and st ~= "" then
            strata = st
        end
    end
    local level = nil
    if type(wmf.GetFrameLevel) == "function" then
        local lv = ns.Api.SafeAPI.SafeRead(wmf.GetFrameLevel, wmf)
        if lv ~= U and type(lv) == "number" then
            level = lv
        end
    end

    return {
        left = left,
        bottom = bottom,
        width = width,
        height = height,
        scale = uiScale,
        canvasScale = canvasScale,
        clip = clip,
        strata = strata,
        level = level,
    }
end

-- Preferred zoomed/panned cursor reader via WorldMapFrame.ScrollContainer:GetNormalizedCursorPosition()
function WorldMapAdapter:GetNormalizedCursorPosition()
    local wmf = _G.WorldMapFrame
    if type(wmf) == "table" and type(wmf.ScrollContainer) == "table"
        and type(wmf.ScrollContainer.GetNormalizedCursorPosition) == "function"
    then
        local okN, rx, ry = pcall(wmf.ScrollContainer.GetNormalizedCursorPosition, wmf.ScrollContainer)
        if okN and type(rx) == "number" and type(ry) == "number"
            and (not ns.Api.SafeAPI.IsSecret(rx)) and (not ns.Api.SafeAPI.IsSecret(ry))
            and rx == rx and ry == ry and rx >= 0 and rx <= 1 and ry >= 0 and ry <= 1
        then
            return rx, ry
        end
    end
    return nil, nil
end

function WorldMapAdapter:Init()
    if self.hooked then
        return true
    end
    local wmf = _G.WorldMapFrame
    if type(wmf) == "table" and type(wmf.HookScript) == "function" then
        local okHide = pcall(wmf.HookScript, wmf, "OnHide", function()
            for _, fn in ipairs(WorldMapAdapter.onHideCallbacks) do
                pcall(fn)
            end
            if ns.Api and ns.Api.NavPort then
                pcall(ns.Api.NavPort.FlushIfSafe)
            end
        end)
        pcall(wmf.HookScript, wmf, "OnShow", function()
            for _, fn in ipairs(WorldMapAdapter.onShowCallbacks) do
                pcall(fn)
            end
        end)
        if not self.canvasClickHooked then
            local targetFrame = (type(wmf.ScrollContainer) == "table" and type(wmf.ScrollContainer.HookScript) == "function")
                and wmf.ScrollContainer or wmf
            if type(targetFrame.HookScript) == "function" then
                pcall(targetFrame.HookScript, targetFrame, "OnMouseDown", function(_, mouseBtn)
                    if mouseBtn == "LeftButton" then
                        local cx, cy = ns.Api.GameAdapters.GetCursorScreenPosition()
                        WorldMapAdapter._downX = cx
                        WorldMapAdapter._downY = cy
                        -- Snapshot mapID + normalized coords BEFORE Blizzard's OnMouseUp can drill into a sub-zone
                        WorldMapAdapter._downMapID = WorldMapAdapter:GetViewingMapID()
                        local dnx, dny = WorldMapAdapter:GetNormalizedCursorPosition()
                        WorldMapAdapter._downNx = dnx
                        WorldMapAdapter._downNy = dny
                    end
                end)
                -- E6: Configurable WorldMap click -> /way (Alt+LeftClick default, Shift+LeftClick, or [핀찍기] plain click)
                local okClick = pcall(targetFrame.HookScript, targetFrame, "OnMouseUp", function(_, mouseBtn)
                    local downX, downY = WorldMapAdapter._downX, WorldMapAdapter._downY
                    local downMapID, downNx, downNy = WorldMapAdapter._downMapID, WorldMapAdapter._downNx, WorldMapAdapter._downNy
                    WorldMapAdapter._downX, WorldMapAdapter._downY = nil, nil
                    WorldMapAdapter._downMapID, WorldMapAdapter._downNx, WorldMapAdapter._downNy = nil, nil

                    local matched, triggerMode = WorldMapAdapter:MatchesCanvasClickGesture(mouseBtn)
                    if not matched then return end
                    -- Guard against drag-pan firing as a pin click in plain-click pin mode
                    if triggerMode == "pin_mode" and downX and downY then
                        local ux, uy = ns.Api.GameAdapters.GetCursorScreenPosition()
                        if ux and uy then
                            local dx = ux - downX
                            local dy = uy - downY
                            if (dx * dx + dy * dy) > 36 then
                                return
                            end
                        end
                    end
                    local curMapID = WorldMapAdapter:GetViewingMapID()
                    local mapID = curMapID
                    local nx, ny = nil, nil
                    -- If Blizzard's own OnMouseUp switched maps (e.g. continent drill-down), use the OnMouseDown snapshot;
                    -- if snapshot coords were unavailable, abort rather than applying the new map's coords to the old mapID.
                    if downMapID and downMapID ~= curMapID then
                        if not (downNx and downNy) then return end
                        mapID = downMapID
                        nx, ny = downNx, downNy
                    end
                    if not mapID then return end
                    if not (nx and ny) and type(wmf.ScrollContainer) == "table" and type(wmf.ScrollContainer.GetNormalizedCursorPosition) == "function" then
                        local okN, rx, ry = pcall(wmf.ScrollContainer.GetNormalizedCursorPosition, wmf.ScrollContainer)
                        local SafeAPI = ns.Api and ns.Api.SafeAPI
                        if okN and (not SafeAPI or (not SafeAPI.IsSecret(rx) and not SafeAPI.IsSecret(ry)))
                            and type(rx) == "number" and type(ry) == "number" and rx >= 0 and rx <= 1 and ry >= 0 and ry <= 1
                        then
                            nx, ny = rx, ry
                        end
                    end
                    if not (nx and ny) then
                        local cx, cy = ns.Api.GameAdapters.GetCursorScreenPosition()
                        local metrics = WorldMapAdapter:GetCanvasMetrics()
                        if cx and cy and metrics then
                            nx, ny = ns.Domain.WorldMapModel.ComputeCursorCoords(cx, cy, metrics.scale, metrics.left, metrics.bottom, metrics.width, metrics.height)
                        end
                    end
                    if nx and ny then
                        for _, cb in ipairs(WorldMapAdapter.onCanvasClickCallbacks) do
                            pcall(cb, mapID, nx, ny, triggerMode)
                        end
                    end
                end)
                self.canvasClickHooked = okClick and true or false
            end
        end
        if okHide then
            self.hooked = true
            return true
        end
    end
    return false
end

local function IsLeatrixMapsLoaded()
    if type(_G.C_AddOns) == "table" and type(_G.C_AddOns.IsAddOnLoaded) == "function" then
        local ok, loaded = pcall(_G.C_AddOns.IsAddOnLoaded, "Leatrix_Maps")
        if ok and loaded then return true end
    end
    return false
end

function WorldMapAdapter:HideNativeReveal()
    if self._revealFrame and type(self._revealFrame.Hide) == "function" then
        pcall(self._revealFrame.Hide, self._revealFrame)
    end
    self._revealMapID = nil
    self._revealCount = 0
end

-- Zero-Taint native-layer Fog-of-War reveal: draws unexplored map tiles directly at
-- PIN_FRAME_LEVEL_MAP_EXPLORATION inside WorldMapFrame.ScrollContainer.Child at 100% alpha
-- (ZERO field writes onto WorldMapFrame, ZERO AddDataProvider/AcquirePin/SetScript,
--  and strictly BELOW player arrow, flight masters, quest blobs, and RareScanner pins).
function WorldMapAdapter:RenderNativeReveal(mapID, tiles, exploredSet)
    if IsLeatrixMapsLoaded() then
        self:HideNativeReveal()
        return false, "LEATRIX_ACTIVE"
    end
    local wmf = _G.WorldMapFrame
    local sc = (type(wmf) == "table") and wmf.ScrollContainer or nil
    local canvas = (type(sc) == "table") and sc.Child or nil
    if type(canvas) ~= "table" or type(canvas.GetObjectType) ~= "function" or type(_G.CreateFrame) ~= "function" then
        self:HideNativeReveal()
        return false, "NO_CANVAS"
    end
    if type(mapID) ~= "number" or mapID <= 0 or type(tiles) ~= "table" or #tiles == 0 then
        self:HideNativeReveal()
        return true, 0
    end

    local U = ns.Api.SafeAPI.UNAVAILABLE
    local layerIdx = 1
    if type(sc.GetCurrentLayerIndex) == "function" then
        local idx = ns.Api.SafeAPI.SafeRead(sc.GetCurrentLayerIndex, sc)
        if idx ~= U and (not ns.Api.SafeAPI.IsSecret(idx)) and type(idx) == "number" and idx >= 1 then
            layerIdx = idx
        end
    end

    local tileW, tileH = 256, 256

    local mask = nil
    if type(wmf.GetUseMaskTexture) == "function" and type(wmf.GetMaskTexture) == "function" then
        local useMask = ns.Api.SafeAPI.SafeRead(wmf.GetUseMaskTexture, wmf)
        if useMask == true then
            local m = ns.Api.SafeAPI.SafeRead(wmf.GetMaskTexture, wmf)
            if m ~= U and m ~= nil then mask = m end
        end
    end

    local expIds = {}
    if type(exploredSet) == "table" then
        for fid, v in pairs(exploredSet) do
            if v then expIds[#expIds + 1] = tostring(fid) end
        end
        table.sort(expIds)
    end
    local dataEpoch = (ns.Api.DataHub and type(ns.Api.DataHub.GetEpoch) == "function" and ns.Api.DataHub:GetEpoch()) or 0
    local revealSig = tostring(#tiles) .. ":" .. tostring(dataEpoch) .. ":" .. table.concat(expIds, ",")

    if self._revealFrame and self._revealMapID == mapID and self._revealLayerIdx == layerIdx
        and self._revealMask == mask and self._revealSig == revealSig
    then
        if type(self._revealFrame.Show) == "function" then
            pcall(self._revealFrame.Show, self._revealFrame)
        end
        return true, self._revealCount or 0
    end

    if not self._revealFrame then
        local okF, rf = pcall(_G.CreateFrame, "Frame", nil, canvas)
        if not okF or not rf then
            return false, "CREATE_FAILED"
        end
        pcall(rf.SetAllPoints, rf, canvas)
        if type(rf.EnableMouse) == "function" then pcall(rf.EnableMouse, rf, false) end
        -- Inherit parent canvas alpha naturally (never multiply GetGlobalAlpha twice)
        pcall(rf.SetAlpha, rf, 1)
        self._revealFrame = rf
        self._revealTiles = {}
    end

    local rf = self._revealFrame
    local targetLevel = nil
    if type(wmf.GetPinFrameLevelsManager) == "function" then
        local mgr = ns.Api.SafeAPI.SafeRead(wmf.GetPinFrameLevelsManager, wmf)
        if mgr ~= U and type(mgr) == "table" and type(mgr.GetValidFrameLevel) == "function" then
            local lv = ns.Api.SafeAPI.SafeRead(mgr.GetValidFrameLevel, mgr, "PIN_FRAME_LEVEL_MAP_EXPLORATION")
            if lv ~= U and (not ns.Api.SafeAPI.IsSecret(lv)) and type(lv) == "number" then
                targetLevel = lv
            end
        end
    end
    if not targetLevel and type(canvas.GetFrameLevel) == "function" then
        local clv = ns.Api.SafeAPI.SafeRead(canvas.GetFrameLevel, canvas)
        if clv ~= U and (not ns.Api.SafeAPI.IsSecret(clv)) and type(clv) == "number" then
            targetLevel = clv + 2
        end
    end
    if targetLevel and type(rf.SetFrameLevel) == "function" then
        pcall(rf.SetFrameLevel, rf, targetLevel)
    end

    local n = 0
    for _, tile in ipairs(tiles) do
        local subTiles = ns.Domain.WorldMapModel.ExpandRevealSubTiles(tile, exploredSet, tileW, tileH)
        for _, sub in ipairs(subTiles) do
            if n >= 128 then break end
            n = n + 1
            local tex = self._revealTiles[n]
            if not tex then
                tex = rf:CreateTexture(nil, "ARTWORK", nil, 1)
                self._revealTiles[n] = tex
            end
            if tex._fsMask ~= mask then
                if tex._fsMask and type(tex.RemoveMaskTexture) == "function" then
                    pcall(tex.RemoveMaskTexture, tex, tex._fsMask)
                end
                if mask and type(tex.AddMaskTexture) == "function" then
                    pcall(tex.AddMaskTexture, tex, mask)
                end
                tex._fsMask = mask
            end
            tex:ClearAllPoints()
            tex:SetPoint("TOPLEFT", rf, "TOPLEFT", sub.x, -sub.y)
            tex:SetSize(sub.w, sub.h)
            if type(tex.SetTexCoord) == "function" then
                pcall(tex.SetTexCoord, tex, 0, sub.u2 or 1, 0, sub.v2 or 1)
            end
            if type(tex.SetVertexColor) == "function" then
                pcall(tex.SetVertexColor, tex, 1, 1, 1, 1)
            end
            pcall(tex.SetTexture, tex, sub.fileID, nil, nil, "TRILINEAR")
            tex:SetAlpha(1)
            tex:Show()
        end
    end
    for i = n + 1, #self._revealTiles do
        self._revealTiles[i]:Hide()
    end

    self._revealMapID = mapID
    self._revealLayerIdx = layerIdx
    self._revealMask = mask
    self._revealSig = revealSig
    self._revealCount = n
    if n > 0 then
        pcall(rf.Show, rf)
    else
        pcall(rf.Hide, rf)
    end
    return true, n
end
