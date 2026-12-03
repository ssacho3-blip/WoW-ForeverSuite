-- Module: UI/CompositeWidgets.lua
-- Responsibility: ForeverSuite v3.0 Obsidian & Burnished Gold composite widget library
--                 (IconFrame, IconRow, ScrollBar, ScrollText, StatCard, EmptyState,
--                  FlowPillGroup, DetailPanel, GroupedTabRail, ActionInputBar, CopyPasteModal).
-- Layer: UI (0-KB custom asset policy; built-in WoW icon UV trim; zero XML templates; zero taint).
local _, ns = ...
ns.UI = ns.UI or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local Motion = ns.UI.Motion
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local table_insert = table.insert
local string_gsub = string.gsub
local string_sub = string.sub

local function PaintBox(frame, bgColor, borderColor)
    local bg = frame:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(frame)
    bg:SetColorTexture(bgColor[1], bgColor[2], bgColor[3], bgColor[4] or 1)
    frame._fsBg = bg

    if borderColor then
        local px = T.PixelSize(frame, 1)
        local top = frame:CreateTexture(nil, "BORDER")
        top:SetHeight(px)
        top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        top:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1)

        local bottom = frame:CreateTexture(nil, "BORDER")
        bottom:SetHeight(px)
        bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        bottom:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1)

        local left = frame:CreateTexture(nil, "BORDER")
        left:SetWidth(px)
        left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
        left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        left:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1)

        local right = frame:CreateTexture(nil, "BORDER")
        right:SetWidth(px)
        right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
        right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
        right:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], borderColor[4] or 1)

        frame._fsBorders = { top, bottom, left, right }
    end
end


W._CompositePaintBox = PaintBox

-- 14. IconFrame: 1px bordered WoW icon with 0.08..0.92 UV trim & glyph fallback
function W.IconFrame(parent, size)
    local sz = size or T.ICON.SM
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(sz, sz)
    PaintBox(f, T.SURFACE.SUNKEN, T.BORDER.HAIRLINE)

    local tex = f:CreateTexture(nil, "ARTWORK")
    tex:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    tex:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -1, 1)
    if type(tex.SetTexCoord) == "function" then
        local tr = T.ICON.TRIM
        tex:SetTexCoord(tr[1], tr[2], tr[3], tr[4])
    end
    tex:Hide()

    local glyph = W.Label(f, "", "small", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false })
    glyph:SetPoint("CENTER", f, "CENTER", 0, 0)
    glyph:Hide()

    local ring = f:CreateTexture(nil, "OVERLAY")
    ring:SetAllPoints(f)
    if T.UI_ART and T.UI_ART.iconRing and type(ring.SetTexture) == "function" then
        pcall(ring.SetTexture, ring, T.UI_ART.iconRing)
        if type(ring.SetVertexColor) == "function" then
            pcall(ring.SetVertexColor, ring, T.BORDER.HAIRLINE[1], T.BORDER.HAIRLINE[2], T.BORDER.HAIRLINE[3], 0.85)
        end
    else
        ring:Hide()
    end

    f._tex = tex
    f._glyph = glyph
    f._ring = ring
    f._iconPath = nil

    function f:SetIcon(iconTex, borderCol, fallbackGlyph)
        local bd = borderCol or T.BORDER.HAIRLINE
        W.SetBorderColor(self, bd)
        if self._ring and type(self._ring.SetVertexColor) == "function" then
            pcall(self._ring.SetVertexColor, self._ring, bd[1], bd[2], bd[3], bd[4] or 0.90)
        end
        if iconTex and iconTex ~= "" then
            self._iconPath = iconTex
            if type(self._tex.SetTexture) == "function" then
                self._tex:SetTexture(iconTex)
            end
            self._tex:Show()
            self._glyph:Hide()
        elseif fallbackGlyph and fallbackGlyph ~= "" then
            self._iconPath = nil
            self._tex:Hide()
            self._glyph:SetText(tostring(fallbackGlyph))
            self._glyph:SetTextColor(bd[1], bd[2], bd[3], 1)
            self._glyph:Show()
        else
            self._iconPath = T.ICON.FALLBACK
            if type(self._tex.SetTexture) == "function" then
                self._tex:SetTexture(T.ICON.FALLBACK)
            end
            self._tex:Show()
            self._glyph:Hide()
        end
    end

    function f:SetQualityBorder(quality)
        local q = (type(quality) == "number") and T.QUALITY[quality] or T.BORDER.HAIRLINE
        W.SetBorderColor(self, q)
        if self._ring and type(self._ring.SetVertexColor) == "function" then
            pcall(self._ring.SetVertexColor, self._ring, q[1], q[2], q[3], q[4] or 0.90)
        end
    end

    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self)
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
        end)
    end

    return f
end

-- 15. IconRow: Interactive 1- or 2-line row with left IconFrame, title, optional subtitle, right value, hover & tooltip
function W.IconRow(parent, height, onClick)
    local h = height or 32
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(h)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row._baseBg = { 0, 0, 0, 0 }
    row._selected = false
    PaintBox(row, row._baseBg, nil)

    local accent = row:CreateTexture(nil, "ARTWORK")
    accent:SetWidth(3)
    accent:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2)
    accent:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 2)
    accent:Hide()
    row._accent = accent

    local sep = row:CreateTexture(nil, "ARTWORK")
    sep:SetHeight(T.PixelSize(row, 1))
    sep:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
    sep:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
    sep:Hide()
    row._sep = sep

    local iconSize = (h >= 34) and T.ICON.MD or T.ICON.SM
    local icon = W.IconFrame(row, iconSize)
    icon:SetPoint("LEFT", row, "LEFT", 6, 0)
    row._icon = icon

    local rightLbl = W.Label(row, "", "mono", T.TEXT.SECONDARY, { justifyH = "RIGHT", wordWrap = false })
    rightLbl:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row._right = rightLbl

    local titleLbl = W.Label(row, "", "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
    titleLbl:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    titleLbl:SetPoint("RIGHT", rightLbl, "LEFT", -8, 0)
    row._left = titleLbl

    local subLbl = W.Label(row, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    subLbl:Hide()
    row._sub = subLbl
    row._iconSize = iconSize

    function row:SetData(opts)
        opts = opts or {}
        -- Set right text FIRST so GetStringWidth() gives exact right-edge padding for 2-line layout
        self._right:SetText(tostring(opts.rightText or ""))
        local rc = opts.rightCol or T.TEXT.SECONDARY
        self._right:SetTextColor(rc[1], rc[2], rc[3], rc[4] or 1)

        local hasSub = (opts.subtitle and opts.subtitle ~= "") and true or false
        local leftX = 8
        if opts.showIcon == false then
            self._icon:Hide()
        else
            self._icon:Show()
            self._icon:SetIcon(opts.icon, opts.borderCol, opts.fallbackGlyph)
            leftX = 6 + (self._iconSize or T.ICON.SM) + 8
        end

        self._left:ClearAllPoints()
        self._sub:ClearAllPoints()
        local rowW = (type(self.GetWidth) == "function" and self:GetWidth()) or 360
        if type(rowW) ~= "number" or rowW <= 0 then rowW = 360 end
        local availForRight = math_max(20, rowW - leftX - 48)
        local maxRightW = math_min(180, math_floor(rowW * 0.40), availForRight)
        if type(self._right.SetWidth) == "function" then
            self._right:SetWidth(0)
        end
        local rw = (type(self._right.GetStringWidth) == "function" and self._right:GetStringWidth()) or 0
        if type(self._right.SetWidth) == "function" and rw > maxRightW then
            self._right:SetWidth(maxRightW)
        end
        local effRightW = (rw > 0) and math_min(rw, maxRightW) or ((opts.rightText and opts.rightText ~= "") and math_min(84, maxRightW) or 0)
        if hasSub then
            local rightPad = (effRightW > 0) and (effRightW + 16) or 10
            self._left:SetPoint("TOPLEFT", self, "TOPLEFT", leftX, -3)
            self._left:SetPoint("TOPRIGHT", self, "TOPRIGHT", -rightPad, -3)
            self._sub:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", leftX, 3)
            self._sub:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", -rightPad, 3)
            self._sub:SetText(tostring(opts.subtitle))
            local sc = opts.subCol or T.TEXT.MUTED
            self._sub:SetTextColor(sc[1], sc[2], sc[3], sc[4] or 1)
            self._sub:Show()
        else
            self._left:SetPoint("LEFT", self, "LEFT", leftX, 0)
            self._left:SetPoint("RIGHT", self._right, "LEFT", -8, 0)
            self._sub:SetText("")
            self._sub:Hide()
        end

        self._left:SetText(tostring(opts.title or ""))
        local tc = opts.titleCol or T.TEXT.PRIMARY
        self._left:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 1)

        self._selected = opts.selected == true
        local bg = opts.bgCol
        if not bg then
            bg = self._selected and T.SURFACE.GOLD_TINT or { 0, 0, 0, 0 }
        end
        self._baseBg = bg
        self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 0)

        local ac = opts.accentCol or (self._selected and T.BORDER.GOLD or nil)
        if ac then
            self._accent:SetColorTexture(ac[1], ac[2], ac[3], ac[4] or 1)
            self._accent:Show()
        else
            self._accent:Hide()
        end

        if opts.sepCol then
            self._sep:SetColorTexture(opts.sepCol[1], opts.sepCol[2], opts.sepCol[3], opts.sepCol[4] or 0.5)
            self._sep:Show()
        else
            self._sep:Hide()
        end

        if opts.onTooltipEnter ~= nil then
            self._onTooltipEnter = opts.onTooltipEnter
        end
        if opts.onTooltipLeave ~= nil then
            self._onTooltipLeave = opts.onTooltipLeave
        end
        self._payload = opts.payload
    end

    function row:SetTooltipHandler(onEnterFn, onLeaveFn)
        self._onTooltipEnter = onEnterFn
        self._onTooltipLeave = onLeaveFn
    end

    row:SetScript("OnEnter", function(self)
        self._fsBg:SetColorTexture(T.SURFACE.HOVER[1], T.SURFACE.HOVER[2], T.SURFACE.HOVER[3], 0.78)
        if type(self._onTooltipEnter) == "function" then
            self._onTooltipEnter(self)
        end
    end)
    row:SetScript("OnLeave", function(self)
        local bg = self._baseBg or { 0, 0, 0, 0 }
        self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 0)
        if type(self._onTooltipLeave) == "function" then
            self._onTooltipLeave(self)
        end
    end)
    row:SetScript("OnHide", function(self)
        local bg = self._baseBg or { 0, 0, 0, 0 }
        self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 0)
    end)
    row:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    return row
end

-- 16. ScrollBar: 100% procedural 10px warm antique-bronze scrollbar with real drag & track click (zero XML template taint)
function W.ScrollBar(parent, height, onChange)
    local sb = CreateFrame("Frame", nil, parent)
    sb:SetSize(10, height or 200)
    sb:EnableMouse(true)
    PaintBox(sb, T.SURFACE.SUNKEN, T.BORDER.SUBTLE)

    local function GetThumbIdle()
        return (T.BORDER and T.BORDER.THUMB_IDLE) or { 0.47, 0.37, 0.21, 0.88 }
    end
    local thumb = CreateFrame("Button", nil, sb)
    thumb:SetSize(8, 36)
    thumb:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    if type(thumb.RegisterForDrag) == "function" then
        thumb:RegisterForDrag("LeftButton")
    end
    thumb:SetPoint("TOP", sb, "TOP", 0, -1)
    PaintBox(thumb, GetThumbIdle(), nil)

    sb._thumb = thumb
    sb._offset = 0
    sb._visible = 10
    sb._total = 0
    sb._height = height or 200
    sb._travel = 1
    sb._dragging = false

    local function UpdateThumb()
        local total = sb._total or 0
        local vis = math_max(1, sb._visible or 1)
        local maxOff = math_max(0, total - vis)
        if maxOff <= 0 then
            sb:Hide()
            return
        end
        sb:Show()
        local trackH = (type(sb.GetHeight) == "function" and sb:GetHeight()) or sb._height
        if not trackH or trackH < 24 then trackH = sb._height end
        local usableH = math_max(16, trackH - 2)
        local thumbH = math_min(usableH, math_max(16, math_floor((vis / total) * usableH)))
        local travel = math_max(1, usableH - thumbH)
        sb._travel = travel
        local ratio = math_min(1, math_max(0, (sb._offset or 0) / maxOff))
        local topY = -1 - math_floor(ratio * travel)
        thumb:SetHeight(thumbH)
        thumb:ClearAllPoints()
        thumb:SetPoint("TOP", sb, "TOP", 0, topY)
    end

    local function SetOffsetAndNotify(nextOff)
        local maxOff = math_max(0, (sb._total or 0) - math_max(1, sb._visible or 1))
        local clamped = math_min(maxOff, math_max(0, math_floor((nextOff or 0) + 0.5)))
        if clamped ~= sb._offset then
            sb._offset = clamped
            UpdateThumb()
            if onChange then onChange(sb._offset) end
        end
        return sb._offset
    end

    function sb:SetMetrics(offset, visible, total)
        self._visible = math_max(1, visible or 1)
        self._total = math_max(0, total or 0)
        local maxOff = math_max(0, self._total - self._visible)
        self._offset = math_min(maxOff, math_max(0, offset or 0))
        UpdateThumb()
        return self._offset
    end

    function sb:Step(delta)
        return SetOffsetAndNotify((self._offset or 0) + (delta or 0))
    end

    local function ReadScaledCursorY()
        if type(_G.GetCursorPosition) ~= "function" then return nil end
        local ok, _, cy = pcall(_G.GetCursorPosition)
        if not ok or type(cy) ~= "number" then return nil end
        local scale = (type(sb.GetEffectiveScale) == "function" and sb:GetEffectiveScale()) or 1
        if type(scale) ~= "number" or scale <= 0 then scale = 1 end
        return cy / scale
    end

    local function StopDrag()
        sb._dragging = false
        thumb:SetScript("OnUpdate", nil)
        local ti = GetThumbIdle()
        thumb._fsBg:SetColorTexture(ti[1], ti[2], ti[3], ti[4])
    end

    thumb:SetScript("OnEnter", function(self)
        self._fsBg:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.95)
    end)
    thumb:SetScript("OnLeave", function(self)
        if not sb._dragging then
            local ti = GetThumbIdle()
            self._fsBg:SetColorTexture(ti[1], ti[2], ti[3], ti[4])
        end
    end)
    thumb:SetScript("OnDragStart", function()
        local startY = ReadScaledCursorY()
        if not startY then return end
        local maxOff = math_max(0, (sb._total or 0) - math_max(1, sb._visible or 1))
        if maxOff <= 0 then return end
        sb._dragging = true
        local startOff = sb._offset or 0
        thumb._fsBg:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1.0)
        thumb:SetScript("OnUpdate", function()
            local curY = ReadScaledCursorY()
            if not curY then return end
            local liveMaxOff = math_max(0, (sb._total or 0) - math_max(1, sb._visible or 1))
            if liveMaxOff <= 0 then
                StopDrag()
                return
            end
            local travel = math_max(1, sb._travel or 1)
            local dy = startY - curY
            local nextOff = startOff + (dy / travel) * liveMaxOff
            SetOffsetAndNotify(nextOff)
        end)
    end)
    thumb:SetScript("OnDragStop", StopDrag)
    thumb:SetScript("OnHide", StopDrag)

    sb:SetScript("OnMouseDown", function(_, mouseBtn)
        local page = math_max(1, math_floor((sb._visible or 4) / 2))
        local curY = ReadScaledCursorY()
        if curY and type(thumb.GetTop) == "function" and type(thumb.GetBottom) == "function" then
            local top = thumb:GetTop()
            local bot = thumb:GetBottom()
            if type(top) == "number" and curY > top then
                sb:Step(-page)
                return
            elseif type(bot) == "number" and curY < bot then
                sb:Step(page)
                return
            end
        end
        if mouseBtn == "RightButton" then
            sb:Step(-page)
        else
            sb:Step(page)
        end
    end)

    sb:EnableMouseWheel(true)
    sb:SetScript("OnMouseWheel", function(_, delta)
        sb:Step((delta > 0) and -2 or 2)
    end)
    if type(sb.HookScript) == "function" then
        pcall(sb.HookScript, sb, "OnSizeChanged", function()
            UpdateThumb()
        end)
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(sb, function(self)
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            W.SetBorderColor(self, T.BORDER.SUBTLE)
            if not self._dragging then
                local ti = GetThumbIdle()
                thumb._fsBg:SetColorTexture(ti[1], ti[2], ti[3], ti[4])
            end
        end)
    end

    sb:Hide()
    return sb
end
