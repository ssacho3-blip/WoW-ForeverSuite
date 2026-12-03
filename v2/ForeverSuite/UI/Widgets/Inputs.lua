-- Module: UI/Widgets/Inputs.lua
-- Responsibility: Strangler Fig UI primitive slice (Inputs) attached to ns.UI.Widgets.
-- Layer: UI
local _, ns = ...
local T = ns.UI.Tokens
local NS = ns.UI.NineSlice
local Draw = ns.UI.Draw
local Motion = ns.UI.Motion
local Widgets = ns.UI.Widgets
local ApplyGradientSafe = Widgets._ApplyGradientSafe
local PaintGradientBg = Widgets._PaintGradientBg
local PaintBox = Widgets._PaintBox
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_min = math.min
local math_max = math.max
local math_floor = math.floor
local math_cos = math.cos
local math_sin = math.sin
local math_pi = math.pi
local table_insert = table.insert
local pcall = pcall
local type = type

-- 6. ListRow (interactive clipped flat row with left status accent, bottom separator, custom satin gauge, hover & tooltip)
function Widgets.ListRow(parent, height, onClick, opts)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(height or 24)
    row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    row._baseBg = { 0, 0, 0, 0 }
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

    local gauge = row:CreateTexture(nil, "BACKGROUND", nil, -1)
    gauge:SetTexture((T.UI_ART and T.UI_ART.statusFill) or (T.MEDIA and T.MEDIA.STATUSBAR_BLIZ) or "Interface\\TargetingFrame\\UI-StatusBar")
    gauge:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -1)
    gauge:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 1)
    gauge:SetWidth(1)
    gauge:Hide()
    row._gauge = gauge

    local spark = row:CreateTexture(nil, "ARTWORK")
    spark:SetWidth(2)
    spark:SetPoint("TOPRIGHT", gauge, "TOPRIGHT", 0, 0)
    spark:SetPoint("BOTTOMRIGHT", gauge, "BOTTOMRIGHT", 0, 0)
    spark:SetColorTexture(1, 0.96, 0.85, 0.70)
    spark:Hide()
    row._gaugeSpark = spark

    local rowOutline = (type(opts) == "table" and opts.outline) or nil
    row._right = Widgets.Label(row, "", "mono", T.TEXT.SECONDARY, { justifyH = "RIGHT", wordWrap = false, outline = rowOutline })
    row._right:SetPoint("RIGHT", row, "RIGHT", -T.SPACE.SM, 0)

    row._left = Widgets.Label(row, "", "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = rowOutline })
    row._left:SetPoint("LEFT", row, "LEFT", T.SPACE.SM, 0)
    row._left:SetPoint("RIGHT", row._right, "LEFT", -6, 0)
    row._fsOutline = rowOutline

    function row:SetGauge(pct, col, maxWidth)
        if type(pct) ~= "number" or pct <= 0 or not col then
            self._gauge:Hide()
            if self._gaugeSpark then self._gaugeSpark:Hide() end
            return
        end
        local clamped = (pct > 100) and 100 or pct
        local baseW = maxWidth or (type(self.GetWidth) == "function" and self:GetWidth()) or 220
        if not baseW or baseW < 20 then baseW = 220 end
        local w = math_floor((clamped / 100) * baseW + 0.5)
        if w < 2 then w = 2 end
        self._gauge:SetWidth(w)
        if type(self._gauge.SetVertexColor) == "function" then
            self._gauge:SetVertexColor(col[1], col[2], col[3], col[4] or 0.65)
        else
            self._gauge:SetColorTexture(col[1], col[2], col[3], col[4] or 0.65)
        end
        self._gauge:Show()
        if self._gaugeSpark then self._gaugeSpark:Show() end
    end

    function row:SetRowStyle(bgCol, accentCol, accentX, accentW, sepCol, leftPad, fadeRight, ribbonTex)
        self._baseBg = bgCol or { 0, 0, 0, 0 }
        self._fadeRight = fadeRight == true
        self._ribbonTex = ribbonTex
        if ribbonTex and type(self._fsBg.SetTexture) == "function" then
            pcall(self._fsBg.SetTexture, self._fsBg, ribbonTex)
            if type(self._fsBg.SetVertexColor) == "function" then
                pcall(self._fsBg.SetVertexColor, self._fsBg, self._baseBg[1] or 1, self._baseBg[2] or 1, self._baseBg[3] or 1, self._baseBg[4] or 0.90)
            end
        elseif self._fadeRight and (self._baseBg[4] or 0) > 0.01 then
            self._fsBg:SetColorTexture(1, 1, 1, 1)
            if not ApplyGradientSafe(self._fsBg, "HORIZONTAL",
                { self._baseBg[1], self._baseBg[2], self._baseBg[3], self._baseBg[4] or 0.5 },
                { self._baseBg[1], self._baseBg[2], self._baseBg[3], 0.0 }
            ) then
                self._fsBg:SetColorTexture(self._baseBg[1], self._baseBg[2], self._baseBg[3], self._baseBg[4] or 0)
            end
        else
            self._fsBg:SetColorTexture(self._baseBg[1], self._baseBg[2], self._baseBg[3], self._baseBg[4] or 0)
        end
        if accentCol and (accentW or 3) > 0 then
            self._accent:ClearAllPoints()
            self._accent:SetWidth(accentW or 3)
            self._accent:SetPoint("TOPLEFT", self, "TOPLEFT", accentX or 0, -2)
            self._accent:SetPoint("BOTTOMLEFT", self, "BOTTOMLEFT", accentX or 0, 2)
            self._accent:SetColorTexture(accentCol[1], accentCol[2], accentCol[3], accentCol[4] or 1)
            self._accent:Show()
        else
            self._accent:Hide()
        end
        if sepCol then
            self._sep:SetColorTexture(sepCol[1], sepCol[2], sepCol[3], sepCol[4] or 0.5)
            self._sep:Show()
        else
            self._sep:Hide()
        end
        if type(leftPad) == "number" then
            self._left:ClearAllPoints()
            self._left:SetPoint("LEFT", self, "LEFT", leftPad, 0)
            self._left:SetPoint("RIGHT", self._right, "LEFT", -6, 0)
        end
    end

    function row:SetTooltipHandler(onEnterFn, onLeaveFn)
        self._onTooltipEnter = onEnterFn
        self._onTooltipLeave = onLeaveFn
    end

    row:SetScript("OnEnter", function(self)
        if not self._ribbonTex then
            self._fsBg:SetColorTexture(T.SURFACE.HOVER[1], T.SURFACE.HOVER[2], T.SURFACE.HOVER[3], 0.65)
        elseif type(self._fsBg.SetVertexColor) == "function" then
            pcall(self._fsBg.SetVertexColor, self._fsBg, 1.0, 0.94, 0.78, 1.0)
        end
        if type(self._onTooltipEnter) == "function" then
            self._onTooltipEnter(self)
        end
    end)
    local function RestoreRowVisual(self)
        local bg = self._baseBg or { 0, 0, 0, 0 }
        if self._ribbonTex and type(self._fsBg.SetVertexColor) == "function" then
            pcall(self._fsBg.SetVertexColor, self._fsBg, bg[1] or 1, bg[2] or 1, bg[3] or 1, bg[4] or 0.90)
        elseif self._fadeRight and (bg[4] or 0) > 0.01 then
            self._fsBg:SetColorTexture(1, 1, 1, 1)
            if not ApplyGradientSafe(self._fsBg, "HORIZONTAL",
                { bg[1], bg[2], bg[3], bg[4] or 0.5 },
                { bg[1], bg[2], bg[3], 0.0 }
            ) then
                self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 0)
            end
        else
            self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 0)
        end
    end

    row:SetScript("OnLeave", function(self)
        RestoreRowVisual(self)
        if type(self._onTooltipLeave) == "function" then
            self._onTooltipLeave(self)
        end
    end)
    row:SetScript("OnHide", function(self)
        RestoreRowVisual(self)
    end)
    row:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    return row
end

-- 7. TabRail (Left vertical navigation rail with gold active indicator)
function Widgets.TabRail(parent, width, items, onSelect)
    local rail = CreateFrame("Frame", nil, parent)
    rail:SetWidth(width or 152)
    PaintBox(rail, T.SURFACE.SUNKEN, T.BORDER.SUBTLE)
    rail._buttons = {}
    rail._activeId = nil

    function rail:SetActive(id)
        self._activeId = id
        for _, item in ipairs(self._buttons) do
            local active = (item.id == id)
            local bg = active and T.SURFACE.GOLD_TINT or { 0, 0, 0, 0 }
            item.btn._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
            local tc = active and T.TEXT.GOLD or T.TEXT.SECONDARY
            item.btn._label:SetTextColor(tc[1], tc[2], tc[3], tc[4])
            if item.accent then
                item.accent:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
                if active then item.accent:Show() else item.accent:Hide() end
            end
        end
    end

    local y = -T.SPACE.SM
    for _, def in ipairs(items or {}) do
        local btn = CreateFrame("Button", nil, rail)
        btn:SetHeight(26)
        btn:SetPoint("TOPLEFT", rail, "TOPLEFT", T.SPACE.XS, y)
        btn:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -T.SPACE.XS, y)
        PaintBox(btn, { 0, 0, 0, 0 }, nil)
        local accent = btn:CreateTexture(nil, "ARTWORK")
        accent:SetWidth(2)
        accent:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, -4)
        accent:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 4)
        accent:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
        accent:Hide()
        local lbl = Widgets.Label(btn, def.label, "body", T.TEXT.SECONDARY)
        lbl:SetPoint("LEFT", btn, "LEFT", T.SPACE.MD, 0)
        btn._label = lbl
        btn:SetScript("OnClick", function()
            rail:SetActive(def.id)
            if onSelect then onSelect(def.id) end
        end)
        table_insert(rail._buttons, { id = def.id, btn = btn, accent = accent })
        y = y - 29
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(rail, function(self)
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            Widgets.SetBorderColor(self, T.BORDER.SUBTLE)
            self:SetActive(self._activeId)
        end)
    end
    return rail
end

-- 8. PillBar (preserves rounded 7-tex fill cleanly across selection, hover & live theme switch)
function Widgets.PillBar(parent, options, initialValue, onChange)
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetHeight(26)
    bar._pills = {}
    bar._value = initialValue

    local function RefreshOne(p)
        local sel = (p.value == bar._value)
        local bg = sel and T.SURFACE.GOLD_TINT or T.SURFACE.ELEVATED
        local bd = sel and T.BORDER.GOLD or T.BORDER.HAIRLINE
        local tc = sel and T.TEXT.GOLD or T.TEXT.SECONDARY
        p.btn._isGoldAccent = sel
        if p.btn._fsRoundedFill then
            p.btn._fsRoundedFill:SetColor(bg)
        elseif p.btn._fsBg then
            PaintGradientBg(p.btn._fsBg, bg, 0.80, 1.24)
        end
        if p.btn._sheen then
            p.btn._sheen:SetColorTexture(1, 0.92, 0.68, sel and 0.42 or 0.18)
        end
        Widgets.SetBorderColor(p.btn, bd)
        p.btn._label:SetTextColor(tc[1], tc[2], tc[3], tc[4])
    end

    local function Refresh()
        for _, p in ipairs(bar._pills) do
            RefreshOne(p)
        end
    end

    local x = 0
    for _, opt in ipairs(options or {}) do
        local pillRec
        local btn = Widgets.Button(bar, opt.label, opt.width or 84, 24, function()
            local prev = bar._value
            bar._value = opt.value
            Refresh()
            if onChange then
                local res = onChange(opt.value)
                if res == false then
                    bar._value = prev
                    Refresh()
                end
            end
        end)
        pillRec = { value = opt.value, btn = btn }
        btn:SetPoint("LEFT", bar, "LEFT", x, 0)
        btn:SetScript("OnLeave", function(self)
            self._label:ClearAllPoints()
            self._label:SetPoint("CENTER", self, "CENTER", 0, 0)
            RefreshOne(pillRec)
        end)
        btn:SetScript("OnMouseUp", function(self)
            self._label:ClearAllPoints()
            self._label:SetPoint("CENTER", self, "CENTER", 0, 0)
            RefreshOne(pillRec)
        end)
        if T and type(T.RegisterSurface) == "function" then
            T.RegisterSurface(btn, function()
                RefreshOne(pillRec)
            end)
        end
        table_insert(bar._pills, pillRec)
        x = x + (opt.width or 84) + T.SPACE.SM
    end
    function bar:SetValue(v)
        self._value = v
        Refresh()
    end
    Refresh()
    return bar
end

-- 9. Toggle (Fixed B4: full-row hover feedback, authentic gold checkmark icon, right-bounded label)
function Widgets.Toggle(parent, label, initialVal, onChange)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(26)
    row._checked = initialVal and true or false
    PaintBox(row, { 0, 0, 0, 0 }, nil)

    local box = CreateFrame("Frame", nil, row)
    box:SetSize(16, 16)
    box:SetPoint("LEFT", row, "LEFT", 4, 0)
    PaintBox(box, T.SURFACE.SUNKEN, T.BORDER.HAIRLINE)

    local check = box:CreateTexture(nil, "OVERLAY")
    check:SetSize(18, 18)
    check:SetPoint("CENTER", box, "CENTER", 1, 1)
    if type(check.SetTexture) == "function" then
        pcall(check.SetTexture, check, (T.MEDIA and T.MEDIA.CHECKMARK) or "Interface\\Buttons\\UI-CheckBox-Check")
    end
    if type(check.SetVertexColor) == "function" then
        pcall(check.SetVertexColor, check, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
    end

    local lbl = Widgets.Label(row, label, "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
    lbl:SetPoint("LEFT", box, "RIGHT", T.SPACE.SM, 0)
    lbl:SetPoint("RIGHT", row, "RIGHT", -8, 0)

    local function Sync()
        if row._checked then
            check:Show()
            Widgets.SetBorderColor(box, T.BORDER.GOLD)
            box._fsBg:SetColorTexture(T.SURFACE.GOLD_TINT[1], T.SURFACE.GOLD_TINT[2], T.SURFACE.GOLD_TINT[3], 0.90)
        else
            check:Hide()
            Widgets.SetBorderColor(box, T.BORDER.HAIRLINE)
            box._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], 0.95)
        end
    end

    function row:SetChecked(v)
        self._checked = v and true or false
        Sync()
    end

    row:SetScript("OnEnter", function(self)
        self._fsBg:SetColorTexture(T.SURFACE.HOVER[1], T.SURFACE.HOVER[2], T.SURFACE.HOVER[3], 0.45)
        Widgets.SetBorderColor(box, T.BORDER.GOLD)
    end)
    row:SetScript("OnLeave", function(self)
        self._fsBg:SetColorTexture(0, 0, 0, 0)
        Sync()
    end)
    row:SetScript("OnClick", function(self)
        local prev = self._checked
        self._checked = not prev
        Sync()
        if onChange then
            local res = onChange(self._checked)
            if res == false then
                self._checked = prev
                Sync()
            end
        end
    end)
    Sync()
    row._box = box
    row._check = check
    row._label = lbl
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(row, function()
            Sync()
            if type(check.SetVertexColor) == "function" then
                pcall(check.SetVertexColor, check, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            end
            lbl:SetTextColor(T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
        end)
    end
    return row
end

-- 10. Slider (Fixed B3: recessed groove track + live gold progress fill + single crisp thumb + silent programmatic set)
function Widgets.Slider(parent, label, minVal, maxVal, step, initialVal, onChange)
    local lo = minVal or 0
    local hi = maxVal or 100
    local init = initialVal or lo
    local function FormatValue(v)
        return (step and step < 1) and string.format("%.2f", v) or tostring(math_floor(v + 0.5))
    end
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetHeight(38)
    local lbl = Widgets.Label(holder, label, "small", T.TEXT.SECONDARY)
    lbl:SetPoint("TOPLEFT", holder, "TOPLEFT", 0, 0)
    local valTxt = Widgets.Label(holder, FormatValue(init), "mono", T.TEXT.GOLD)
    valTxt:SetPoint("TOPRIGHT", holder, "TOPRIGHT", 0, 0)

    local slider = CreateFrame("Slider", nil, holder)
    slider:SetOrientation("HORIZONTAL")
    slider:SetHeight(16)
    slider:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 2)
    slider:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 2)
    PaintBox(slider, T.SURFACE.SUNKEN, T.BORDER.HAIRLINE)

    -- Recessed groove texture
    local groove = slider:CreateTexture(nil, "BACKGROUND", nil, 0)
    groove:SetPoint("TOPLEFT", slider, "TOPLEFT", 1, -1)
    groove:SetPoint("BOTTOMRIGHT", slider, "BOTTOMRIGHT", -1, 1)
    if T.UI_ART and T.UI_ART.statusGroove and type(groove.SetTexture) == "function" then
        pcall(groove.SetTexture, groove, T.UI_ART.statusGroove)
    else
        groove:SetColorTexture(0.03, 0.03, 0.04, 0.90)
    end

    -- Live filled gold progress bar
    local fill = slider:CreateTexture(nil, "ARTWORK", nil, 1)
    fill:SetTexture((T.UI_ART and T.UI_ART.statusFill) or T.MEDIA.STATUSBAR_BLIZ)
    fill:SetPoint("TOPLEFT", slider, "TOPLEFT", 1, -2)
    fill:SetPoint("BOTTOMLEFT", slider, "BOTTOMLEFT", 1, 2)
    fill:SetWidth(2)
    if type(fill.SetVertexColor) == "function" then
        fill:SetVertexColor(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.92)
    end

    -- Native Blizzard Slider drag-hit texture (alpha 0 so only the single crisp visual knob renders without double-thumb overlap)
    if type(slider.SetThumbTexture) == "function" then
        pcall(slider.SetThumbTexture, slider, T.MEDIA.WHITE)
        local tObj = type(slider.GetThumbTexture) == "function" and slider:GetThumbTexture() or nil
        if tObj then
            if type(tObj.SetSize) == "function" then tObj:SetSize(16, 16) end
            if type(tObj.SetAlpha) == "function" then tObj:SetAlpha(0) end
            slider._thumbTex = tObj
        end
    end

    -- Single crisp gold visual thumb knob synced with ratio (consistent across WoW clients & headless mocks)
    local knob = slider:CreateTexture(nil, "OVERLAY")
    knob:SetSize(12, 16)
    knob:SetColorTexture(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 0.98)
    knob:SetPoint("CENTER", slider, "LEFT", 6, 0)
    slider._thumbKnob = knob
    slider._fillBar = fill

    local function SyncVisual(v)
        local span = hi - lo
        local ratio = (span > 0) and ((v - lo) / span) or 0
        if ratio < 0 then ratio = 0 end
        if ratio > 1 then ratio = 1 end
        local sw = (type(slider.GetWidth) == "function" and slider:GetWidth()) or 220
        if not sw or sw < 24 then sw = 220 end
        local usable = math_max(12, sw - 2)
        local fillW = math_max(2, math_floor(usable * ratio + 0.5))
        fill:SetWidth(fillW)
        local kx = 6 + math_floor((sw - 12) * ratio + 0.5)
        knob:ClearAllPoints()
        knob:SetPoint("CENTER", slider, "LEFT", kx, 0)
    end

    slider:SetMinMaxValues(lo, hi)
    slider:SetValueStep(step or 1)
    slider:SetObeyStepOnDrag(true)
    slider._fsSuppressOnChange = true
    slider:SetValue(init)
    slider._fsSuppressOnChange = false
    SyncVisual(init)

    function holder:SetValueSilent(v)
        local nv = tonumber(v) or lo
        if nv < lo then nv = lo end
        if nv > hi then nv = hi end
        slider._fsSuppressOnChange = true
        slider:SetValue(nv)
        slider._fsSuppressOnChange = false
        valTxt:SetText(FormatValue(nv))
        SyncVisual(nv)
    end

    slider:SetScript("OnValueChanged", function(self, v, userInput)
        valTxt:SetText(FormatValue(v))
        SyncVisual(v)
        if self._fsSuppressOnChange or userInput == false then
            return
        end
        if onChange then onChange(v) end
    end)
    slider:SetScript("OnEnter", function(self)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
    end)
    slider:SetScript("OnLeave", function(self)
        Widgets.SetBorderColor(self, T.BORDER.HAIRLINE)
    end)
    if type(slider.HookScript) == "function" then
        pcall(slider.HookScript, slider, "OnSizeChanged", function(self)
            local cur = (type(self.GetValue) == "function" and self:GetValue()) or init
            SyncVisual(cur)
        end)
    end

    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(holder, function()
            lbl:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
            valTxt:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            if slider._fsBg then
                slider._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            Widgets.SetBorderColor(slider, T.BORDER.HAIRLINE)
            if type(fill.SetVertexColor) == "function" then
                fill:SetVertexColor(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.92)
            end
            knob:SetColorTexture(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 0.98)
        end)
    end

    holder._slider = slider
    holder._valTxt = valTxt
    holder._fill = fill
    holder._thumbKnob = knob
    return holder
end

-- 11. SearchBox (Magnifying glass icon + inline clear X + gold focus ring)
local registeredEditBoxes = setmetatable({}, { __mode = "k" })

function Widgets.RegisterEditBox(box)
    if type(box) == "table" then
        registeredEditBoxes[box] = true
    end
    return box
end

function Widgets.ClearAllEditBoxFocus()
    local cleared = 0
    for box in pairs(registeredEditBoxes) do
        if type(box) == "table" and type(box.ClearFocus) == "function" then
            local hasFocus = (type(box.HasFocus) ~= "function")
            if not hasFocus then
                local ok, f = pcall(box.HasFocus, box)
                hasFocus = ok and f == true
            end
            if hasFocus then
                pcall(box.ClearFocus, box)
                cleared = cleared + 1
            end
        end
    end
    return cleared
end

function Widgets.SearchBox(parent, width, placeholder, onChange)
    local box = CreateFrame("EditBox", nil, parent)
    Widgets.RegisterEditBox(box)
    box:SetSize(width or 180, 24)
    box:SetAutoFocus(false)
    box:SetTextInsets(24, 20, 0, 0)
    box:SetFontObject(T.GetFont("small"))
    PaintBox(box, T.SURFACE.SUNKEN, T.BORDER.HAIRLINE)

    local icon = box:CreateTexture(nil, "ARTWORK")
    icon:SetSize(13, 13)
    icon:SetPoint("LEFT", box, "LEFT", 6, 0)
    if type(icon.SetTexture) == "function" then
        pcall(icon.SetTexture, icon, (T.MEDIA and T.MEDIA.SEARCH_ICON) or "Interface\\Common\\UI-Searchbox-Icon")
    end
    if type(icon.SetVertexColor) == "function" then
        pcall(icon.SetVertexColor, icon, T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 0.85)
    end

    local ph = Widgets.Label(box, placeholder or "검색...", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    ph:SetPoint("LEFT", box, "LEFT", 24, 0)
    ph:SetPoint("RIGHT", box, "RIGHT", -20, 0)

    local clearBtn = CreateFrame("Button", nil, box)
    clearBtn:SetSize(16, 16)
    clearBtn:SetPoint("RIGHT", box, "RIGHT", -4, 0)
    local clearLbl = Widgets.Label(clearBtn, "×", "small", T.TEXT.SECONDARY, { justifyH = "CENTER" })
    clearLbl:SetPoint("CENTER", clearBtn, "CENTER", 0, 0)
    clearBtn:Hide()
    clearBtn:SetScript("OnClick", function()
        box:SetText("")
        box:ClearFocus()
    end)

    box:SetScript("OnTextChanged", function(self)
        local txt = self:GetText() or ""
        if txt == "" then
            ph:Show()
            clearBtn:Hide()
        else
            ph:Hide()
            clearBtn:Show()
        end
        if onChange then onChange(txt) end
    end)
    box:SetScript("OnEditFocusGained", function(self)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
    end)
    box:SetScript("OnEditFocusLost", function(self)
        Widgets.SetBorderColor(self, T.BORDER.HAIRLINE)
    end)
    box:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(box, function(self)
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            local isFocused = (type(self.HasFocus) == "function") and (select(2, pcall(self.HasFocus, self)) == true)
            Widgets.SetBorderColor(self, isFocused and T.BORDER.GOLD or T.BORDER.HAIRLINE)
            ph:SetTextColor(T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3], 1)
            clearLbl:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
            if type(icon.SetVertexColor) == "function" then
                pcall(icon.SetVertexColor, icon, T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 0.85)
            end
        end)
    end
    box._placeholder = ph
    box._searchIcon = icon
    box._clearBtn = clearBtn
    return box
end

-- 12. MultiLineCopyBox (non-StaticPopup selectable clipped ScrollFrame + multi-line EditBox + ScrollBar for URL & chat log copy)
function Widgets.MultiLineCopyBox(parent, width, height, onEscape)
    local w = width or 480
    local h = height or 210
    local scroll = CreateFrame("ScrollFrame", nil, parent)
    scroll:SetSize(w, h)
    if type(scroll.SetClipsChildren) == "function" then
        pcall(scroll.SetClipsChildren, scroll, true)
    end
    local box = CreateFrame("EditBox", nil, scroll)
    Widgets.RegisterEditBox(box)
    box:SetWidth(math_max(40, w - 12))
    box:SetHeight(h)
    if type(box.SetMultiLine) == "function" then pcall(box.SetMultiLine, box, true) end
    if type(box.SetAutoFocus) == "function" then pcall(box.SetAutoFocus, box, false) end
    if type(box.SetMaxLetters) == "function" then pcall(box.SetMaxLetters, box, 0) end
    if type(box.SetFontObject) == "function" then
        pcall(box.SetFontObject, box, T.GetFont("mono"))
    end
    if type(box.SetTextColor) == "function" then
        pcall(box.SetTextColor, box, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
    end
    if type(scroll.SetScrollChild) == "function" then
        pcall(scroll.SetScrollChild, scroll, box)
    else
        box:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
        box:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", -12, 0)
    end

    local sb = nil
    local function SyncCopyScrollBar()
        if not sb then return end
        local cur = (type(scroll.GetVerticalScroll) == "function" and scroll:GetVerticalScroll()) or 0
        local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
        local viewH = (type(scroll.GetHeight) == "function" and scroll:GetHeight()) or h
        if maxS > 0 then
            sb:SetMetrics(cur, math_max(1, viewH), viewH + maxS)
        else
            sb:SetMetrics(0, 1, 0)
        end
    end
    if type(Widgets.ScrollBar) == "function" then
        sb = Widgets.ScrollBar(scroll, h, function(newOff)
            if type(scroll.SetVerticalScroll) == "function" then
                local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
                local target = math_max(0, math_min(maxS, newOff or 0))
                pcall(scroll.SetVerticalScroll, scroll, target)
            end
        end)
        sb:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", 0, 0)
        sb:SetPoint("BOTTOMRIGHT", scroll, "BOTTOMRIGHT", 0, 0)
        scroll._scrollBar = sb
    end

    if type(scroll.EnableMouse) == "function" then
        pcall(scroll.EnableMouse, scroll, true)
        scroll:SetScript("OnMouseDown", function()
            if type(box.SetFocus) == "function" then pcall(box.SetFocus, box) end
        end)
    end
    if type(scroll.EnableMouseWheel) == "function" and type(scroll.SetVerticalScroll) == "function" then
        pcall(scroll.EnableMouseWheel, scroll, true)
        scroll:SetScript("OnMouseWheel", function(self, delta)
            if type(self.UpdateScrollChildRect) == "function" then
                pcall(self.UpdateScrollChildRect, self)
            end
            local cur = (type(self.GetVerticalScroll) == "function" and self:GetVerticalScroll()) or 0
            local maxS = (type(self.GetVerticalScrollRange) == "function" and self:GetVerticalScrollRange()) or 0
            local nxt = cur - (delta * 24)
            if nxt < 0 then nxt = 0 end
            if nxt > maxS then nxt = maxS end
            self:SetVerticalScroll(nxt)
            SyncCopyScrollBar()
        end)
    end

    scroll._fsOriginalText = ""
    scroll._fsSettingText = false
    box:SetScript("OnTextChanged", function(self, userInput)
        if userInput and not scroll._fsSettingText then
            scroll._fsSettingText = true
            pcall(self.SetText, self, scroll._fsOriginalText or "")
            scroll._fsSettingText = false
            return
        end
        if type(scroll.UpdateScrollChildRect) == "function" then
            pcall(scroll.UpdateScrollChildRect, scroll)
        end
        SyncCopyScrollBar()
    end)
    box:SetScript("OnCursorChanged", function(_, _, y, _, ch)
        if type(scroll.GetVerticalScroll) ~= "function" or type(scroll.SetVerticalScroll) ~= "function" then
            return
        end
        if type(scroll.UpdateScrollChildRect) == "function" then
            pcall(scroll.UpdateScrollChildRect, scroll)
        end
        local viewH = (type(scroll.GetHeight) == "function" and scroll:GetHeight()) or h
        local cur = scroll:GetVerticalScroll() or 0
        local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
        local cursorTop = -(y or 0)
        local cursorBot = cursorTop + (ch or 14)
        local nxt = cur
        if cursorTop < cur then
            nxt = cursorTop
        elseif cursorBot > (cur + viewH) then
            nxt = cursorBot - viewH
        end
        if nxt < 0 then nxt = 0 end
        if nxt > maxS then nxt = maxS end
        if nxt ~= cur then
            pcall(scroll.SetVerticalScroll, scroll, nxt)
        end
        SyncCopyScrollBar()
    end)
    scroll:SetScript("OnSizeChanged", function(_, sw)
        if type(sw) == "number" and sw > 24 and type(box.SetWidth) == "function" then
            pcall(box.SetWidth, box, sw - 12)
        end
        if type(scroll.UpdateScrollChildRect) == "function" then
            pcall(scroll.UpdateScrollChildRect, scroll)
        end
        SyncCopyScrollBar()
    end)
    if type(scroll.HookScript) == "function" then
        pcall(scroll.HookScript, scroll, "OnShow", function(self)
            local sw = (type(self.GetWidth) == "function" and self:GetWidth()) or w
            if type(sw) == "number" and sw > 24 and type(box.SetWidth) == "function" then
                pcall(box.SetWidth, box, sw - 12)
            end
            if type(self.UpdateScrollChildRect) == "function" then
                pcall(self.UpdateScrollChildRect, self)
            end
            SyncCopyScrollBar()
        end)
    end
    box:SetScript("OnEscapePressed", function(self)
        if type(self.ClearFocus) == "function" then pcall(self.ClearFocus, self) end
        if type(onEscape) == "function" then pcall(onEscape, self) end
    end)
    -- Proxy EditBox API on the ScrollFrame wrapper so existing callers (SetText/GetText/SetFocus/HighlightText) work unchanged
    scroll._editBox = box
    function scroll:SetText(txt)
        local clean = tostring(txt or "")
        self._fsOriginalText = clean
        self._fsSettingText = true
        if type(box.SetText) == "function" then pcall(box.SetText, box, clean) end
        self._fsSettingText = false
        if type(self.UpdateScrollChildRect) == "function" then pcall(self.UpdateScrollChildRect, self) end
        if type(self.SetVerticalScroll) == "function" then pcall(self.SetVerticalScroll, self, 0) end
        SyncCopyScrollBar()
    end
    function scroll:GetText()
        if type(box.GetText) == "function" then
            local ok, v = pcall(box.GetText, box)
            if ok then return v end
        end
        return ""
    end
    function scroll:SetFocus()
        if type(box.SetFocus) == "function" then pcall(box.SetFocus, box) end
    end
    function scroll:ClearFocus()
        if type(box.ClearFocus) == "function" then pcall(box.ClearFocus, box) end
    end
    function scroll:HighlightText(a, b)
        if type(box.HighlightText) == "function" then pcall(box.HighlightText, box, a, b) end
    end
    return scroll
end
