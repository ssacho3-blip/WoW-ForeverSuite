-- Module: UI/Widgets/TextComposites.lua
-- Responsibility: Strangler Fig composite widget slice attached to ns.UI.Widgets.
-- Layer: UI
local _, ns = ...
local W = ns.UI.Widgets
local T = ns.UI.Tokens
local Motion = ns.UI.Motion
local PaintBox = W._CompositePaintBox
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local table_insert = table.insert
local string_gsub = string.gsub
local string_sub = string.sub

-- 17. ScrollText: Visual-width UTF-8/Korean & WoW-color-code aware text viewer (zero truncation)
local function WrapLinesForViewport(rawText, unitsPerLine)
    local out = {}
    local cap = math_max(18, unitsPerLine or 60)
    local src = tostring(rawText or "")
    src = string_gsub(src, "\r\n", "\n")
    local pos = 1
    local len = #src
    while pos <= len do
        local nl = string.find(src, "\n", pos, true)
        local seg
        if nl then
            seg = string_sub(src, pos, nl - 1)
            pos = nl + 1
        else
            seg = string_sub(src, pos, len)
            pos = len + 1
        end
        if seg == "" then
            out[#out + 1] = ""
        else
            local curStart = 1
            local segLen = #seg
            local i = 1
            local lineW = 0
            local lastSpaceEnd = nil
            local lastSpaceW = 0
            local lastSpaceColor = nil
            local activeColor = nil
            local lineStartColor = nil
            local function EmitChunk(rawChunk, carryColor)
                local prefix = lineStartColor or ""
                local suffix = (carryColor ~= nil) and "|r" or ""
                out[#out + 1] = prefix .. rawChunk .. suffix
                lineStartColor = carryColor
            end
            while i <= segLen do
                local b = string.byte(seg, i)
                local adv = 1
                local charW = 1.0
                local nextColor = activeColor
                if b == 124 then -- '|' WoW escape code
                    local nxt = string.byte(seg, i + 1)
                    if nxt == 99 and (i + 9) <= segLen then -- |cXXXXXXXX
                        adv = 10
                        charW = 0
                        nextColor = string_sub(seg, i, i + 9)
                    elseif nxt == 114 and (i + 1) <= segLen then -- |r
                        adv = 2
                        charW = 0
                        nextColor = nil
                    elseif nxt == 72 then -- |H...|h (hyperlink start tag)
                        local close = string.find(seg, "|h", i + 2, true)
                        if close then
                            adv = (close + 1) - i + 1
                            charW = 0
                        end
                    elseif nxt == 104 and (i + 1) <= segLen then -- |h (hyperlink end tag)
                        adv = 2
                        charW = 0
                    elseif nxt == 84 then -- |T...|t (inline texture)
                        local close = string.find(seg, "|t", i + 2, true)
                        if close then
                            adv = (close + 1) - i + 1
                            charW = 1.8
                        end
                    elseif nxt == 65 then -- |A...|a (inline atlas)
                        local close = string.find(seg, "|a", i + 2, true)
                        if close then
                            adv = (close + 1) - i + 1
                            charW = 1.8
                        end
                    elseif nxt == 124 and (i + 1) <= segLen then -- || escaped pipe
                        adv = 2
                        charW = 1.0
                    end
                elseif b >= 240 then
                    adv = 4
                    charW = 2.0
                elseif b >= 224 then
                    adv = 3
                    charW = 1.85 -- Korean Hangul / CJK glyph width
                elseif b >= 192 then
                    adv = 2
                    charW = 1.15
                elseif b == 32 then
                    adv = 1
                    charW = 0.60
                end
                if (i + adv - 1) > segLen then
                    adv = segLen - i + 1
                end
                if lineW > 0 and (lineW + charW) > cap then
                    if lastSpaceEnd and lastSpaceW >= (cap * 0.50) then
                        EmitChunk(string_sub(seg, curStart, lastSpaceEnd - 1), lastSpaceColor)
                        activeColor = lastSpaceColor
                        curStart = lastSpaceEnd + 1
                        i = curStart
                    else
                        EmitChunk(string_sub(seg, curStart, i - 1), activeColor)
                        curStart = i
                    end
                    lineW = 0
                    lastSpaceEnd = nil
                    lastSpaceW = 0
                    lastSpaceColor = nil
                else
                    activeColor = nextColor
                    if b == 32 then
                        lastSpaceEnd = i
                        lastSpaceW = lineW
                        lastSpaceColor = activeColor
                    end
                    lineW = lineW + charW
                    i = i + adv
                end
            end
            if curStart <= segLen then
                EmitChunk(string_sub(seg, curStart, segLen), nil)
            end
        end
    end
    if #out == 0 then
        out[1] = ""
    end
    return out
end

function W.ScrollText(parent, width, height, opts)
    opts = opts or {}
    local lineH = opts.lineHeight or 17
    local h = height or 220
    local w = width or 380
    local visibleLines = math_max(3, math_floor((h - 12) / lineH))
    local charsPerLine = opts.charsPerLine or math_max(28, math_floor((w - 28) / 6.2))

    local box = CreateFrame("Frame", nil, parent)
    box:SetSize(w, h)
    if type(box.SetClipsChildren) == "function" then
        box:SetClipsChildren(true)
    end
    if opts.plain ~= true then
        PaintBox(box, opts.bgCol or T.SURFACE.SUNKEN, opts.borderCol or T.BORDER.SUBTLE)
    end
    box:EnableMouseWheel(true)

    box._lines = {}
    box._rawText = ""
    box._offset = 0
    box._visibleLines = visibleLines
    box._charsPerLine = charsPerLine
    box._rows = {}
    box._fixedCharsPerLine = opts.charsPerLine
    box._lineH = lineH

    local sb = W.ScrollBar(box, h - 8, function(newOff)
        box._offset = newOff
        box:Render()
    end)
    sb:SetPoint("TOPRIGHT", box, "TOPRIGHT", -3, -4)
    sb:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -3, 4)
    box._scrollBar = sb

    local function EnsureRowCount(count)
        for i = #box._rows + 1, count do
            local fs = W.Label(box, "", opts.fontRole or "small", opts.color or T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
            fs:SetPoint("TOPLEFT", box, "TOPLEFT", 8, -(6 + (i - 1) * lineH))
            fs:SetPoint("TOPRIGHT", box, "TOPRIGHT", -16, -(6 + (i - 1) * lineH))
            box._rows[i] = fs
        end
    end
    EnsureRowCount(visibleLines)

    function box:Render()
        local total = #self._lines
        local maxOff = math_max(0, total - self._visibleLines)
        if self._offset > maxOff then self._offset = maxOff end
        if self._offset < 0 then self._offset = 0 end
        EnsureRowCount(self._visibleLines)
        for i = 1, #self._rows do
            local fs = self._rows[i]
            if i <= self._visibleLines then
                local line = self._lines[self._offset + i]
                if line ~= nil then
                    fs:SetText(line)
                    fs:Show()
                else
                    fs:SetText("")
                    fs:Hide()
                end
            else
                fs:SetText("")
                fs:Hide()
            end
        end
        self._scrollBar:SetMetrics(self._offset, self._visibleLines, total)
    end

    function box:SetText(text)
        self._rawText = tostring(text or "")
        self._lines = WrapLinesForViewport(self._rawText, self._charsPerLine)
        self._offset = 0
        self:Render()
    end

    function box:GetText()
        return self._rawText
    end

    function box:ScrollBy(delta)
        self._scrollBar:Step(delta)
    end

    box:SetScript("OnMouseWheel", function(self, delta)
        self:ScrollBy((delta > 0) and -3 or 3)
    end)
    if type(box.HookScript) == "function" then
        pcall(box.HookScript, box, "OnSizeChanged", function(self, nw, nh)
            local effW = (type(nw) == "number" and nw > 40) and nw or ((type(self.GetWidth) == "function" and self:GetWidth()) or w)
            local effH = (type(nh) == "number" and nh > 24) and nh or ((type(self.GetHeight) == "function" and self:GetHeight()) or h)
            local newVis = math_max(3, math_floor((effH - 12) / self._lineH))
            local newChars = self._fixedCharsPerLine or math_max(28, math_floor((effW - 28) / 6.2))
            if newVis ~= self._visibleLines or newChars ~= self._charsPerLine then
                self._visibleLines = newVis
                self._charsPerLine = newChars
                if self._rawText and self._rawText ~= "" then
                    self._lines = WrapLinesForViewport(self._rawText, self._charsPerLine)
                end
                self:Render()
            end
        end)
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(box, function(self)
            if opts.plain ~= true then
                local bg = opts.bgCol or T.SURFACE.SUNKEN
                if self._fsBg then
                    self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
                end
                W.SetBorderColor(self, opts.borderCol or T.BORDER.SUBTLE)
            end
            local tc = opts.color or T.TEXT.PRIMARY
            for i = 1, #self._rows do
                self._rows[i]:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 1)
            end
        end)
    end

    return box
end

-- 18. StatCard: Compact clickable KPI/summary tile (icon + caption + value + subtitle)
function W.StatCard(parent, width, height, opts)
    opts = opts or {}
    local card = CreateFrame("Button", nil, parent)
    card:SetSize(width or 176, height or 68)
    card:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    local function GetBaseBg() return opts.bgCol or T.SURFACE.CARD end
    local function GetBaseBd() return opts.borderCol or T.BORDER.HAIRLINE end
    PaintBox(card, GetBaseBg(), GetBaseBd())

    local icon = W.IconFrame(card, T.ICON.MD)
    icon:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -10)
    icon:SetIcon(opts.icon, opts.iconBorderCol or T.BORDER.GOLD_SOFT, opts.glyph or "★")

    local cap = W.Label(card, opts.caption or "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    cap:SetPoint("TOPLEFT", card, "TOPLEFT", 10 + T.ICON.MD + 8, -9)
    cap:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -9)

    local val = W.Label(card, opts.value or "-", "heading", opts.valueCol or T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    val:SetPoint("TOPLEFT", card, "TOPLEFT", 10 + T.ICON.MD + 8, -25)
    val:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -25)

    local sub = W.Label(card, opts.sub or "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    sub:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 10, 7)
    sub:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -10, 7)

    card._icon = icon
    card._caption = cap
    card._value = val
    card._sub = sub

    function card:SetMetrics(valueText, subText, valueCol, iconTex)
        if valueText ~= nil then self._value:SetText(tostring(valueText)) end
        if subText ~= nil then self._sub:SetText(tostring(subText)) end
        if valueCol then self._value:SetTextColor(valueCol[1], valueCol[2], valueCol[3], valueCol[4] or 1) end
        if iconTex then self._icon:SetIcon(iconTex, opts.iconBorderCol or T.BORDER.GOLD_SOFT) end
    end

    card:SetScript("OnEnter", function(self)
        if opts.onClick then
            self._fsBg:SetColorTexture(T.SURFACE.HOVER[1], T.SURFACE.HOVER[2], T.SURFACE.HOVER[3], 0.96)
            W.SetBorderColor(self, T.BORDER.GOLD_SOFT)
        end
    end)
    card:SetScript("OnLeave", function(self)
        local bg = GetBaseBg()
        self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
        W.SetBorderColor(self, GetBaseBd())
    end)
    card:SetScript("OnClick", function(self, mouseBtn)
        if opts.onClick then opts.onClick(self, mouseBtn) end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(card, function(self)
            local bg = GetBaseBg()
            if self._fsBg then
                self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4] or 1)
            end
            W.SetBorderColor(self, GetBaseBd())
            cap:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
            if not opts.valueCol then
                val:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            end
            sub:SetTextColor(T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3], 1)
        end)
    end

    return card
end

-- 19. EmptyState: Clean centered empty/unloaded state card with optional CTA button
function W.EmptyState(parent, opts)
    opts = opts or {}
    local f = CreateFrame("Frame", nil, parent)
    PaintBox(f, T.SURFACE.SUNKEN, T.BORDER.SUBTLE)

    local icon = W.IconFrame(f, T.ICON.LG)
    icon:SetPoint("CENTER", f, "CENTER", 0, 32)
    icon:SetIcon(opts.icon, T.BORDER.GOLD_SOFT, opts.glyph or "★")

    local title = W.Label(f, opts.title or "표시할 항목이 없습니다", "heading", T.TEXT.PRIMARY, { justifyH = "CENTER", wordWrap = false })
    title:SetPoint("TOP", icon, "BOTTOM", 0, -10)

    local desc = W.Label(f, opts.desc or "", "small", T.TEXT.SECONDARY, { justifyH = "CENTER", wordWrap = true })
    desc:SetPoint("TOP", title, "BOTTOM", 0, -6)
    desc:SetWidth(320)

    f._icon = icon
    f._title = title
    f._desc = desc

    if opts.ctaLabel and opts.onCta then
        local btn = W.Button(f, opts.ctaLabel, opts.ctaWidth or 148, 26, opts.onCta, true)
        btn:SetPoint("TOP", desc, "BOTTOM", 0, -14)
        f._ctaBtn = btn
    end

    function f:SetMessage(titleText, descText)
        if titleText ~= nil then self._title:SetText(tostring(titleText)) end
        if descText ~= nil then self._desc:SetText(tostring(descText)) end
    end

    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self)
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            W.SetBorderColor(self, T.BORDER.SUBTLE)
            title:SetTextColor(T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
            desc:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
        end)
    end

    f:Hide()
    return f
end

-- 20. FlowPillGroup: Single-state multi-row wrapping pill bar (replaces dual PillBar hacks)
function W.FlowPillGroup(parent, options, initialValue, maxWidth, onChange)
    local group = CreateFrame("Frame", nil, parent)
    local wrapW = maxWidth or 740
    group._pills = {}
    group._value = initialValue

    local function RefreshOne(p)
        local sel = (p.value == group._value)
        local bg = sel and T.SURFACE.GOLD_TINT or T.SURFACE.ELEVATED
        local bd = sel and T.BORDER.GOLD or T.BORDER.HAIRLINE
        local tc = sel and T.TEXT.GOLD or T.TEXT.SECONDARY
        p.btn._isGoldAccent = sel
        if p.btn._fsRoundedFill then
            p.btn._fsRoundedFill:SetColor(bg)
        elseif p.btn._fsBg then
            p.btn._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
        end
        if p.btn._sheen then
            p.btn._sheen:SetColorTexture(1, 0.92, 0.68, sel and 0.42 or 0.18)
        end
        W.SetBorderColor(p.btn, bd)
        p.btn._label:SetTextColor(tc[1], tc[2], tc[3], tc[4])
    end

    local function Refresh()
        for _, p in ipairs(group._pills) do
            RefreshOne(p)
        end
    end

    local x = 0
    local y = 0
    local gapX = 6
    local gapY = 6
    local pillH = 22

    for _, opt in ipairs(options or {}) do
        local pw = opt.width or 68
        if x > 0 and (x + pw) > wrapW then
            x = 0
            y = y - (pillH + gapY)
        end
        local pillRec
        local btn = W.Button(group, opt.label, pw, pillH, function()
            local prev = group._value
            group._value = opt.value
            Refresh()
            if onChange then
                local res = onChange(opt.value)
                if res == false then
                    group._value = prev
                    Refresh()
                end
            end
        end)
        pillRec = { value = opt.value, btn = btn }
        btn:SetPoint("TOPLEFT", group, "TOPLEFT", x, y)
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
        table_insert(group._pills, pillRec)
        x = x + pw + gapX
    end

    local totalH = (-y) + pillH
    group:SetSize(wrapW, totalH)
    group._totalHeight = totalH

    function group:SetValue(v, silent)
        self._value = v
        Refresh()
        if (not silent) and onChange then
            onChange(v)
        end
    end

    function group:GetValue()
        return self._value
    end

    Refresh()
    return group
end

-- 21. DetailPanel: Right-hand inspection panel (Header w/ Icon + ScrollText body + optional Footer CTA bar)
function W.DetailPanel(parent, width, height, opts)
    opts = opts or {}
    local w = width or 440
    local h = height or 420
    local panel = W.Card(parent, w, h)

    local header = CreateFrame("Frame", nil, panel)
    header:SetHeight(52)
    header:SetPoint("TOPLEFT", panel, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -1, -1)
    PaintBox(header, T.SURFACE.CARD_ALT, nil)

    local icon = W.IconFrame(header, T.ICON.LG)
    icon:SetPoint("LEFT", header, "LEFT", 10, 0)

    local title = W.Label(header, opts.title or "", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    title:SetPoint("TOPLEFT", header, "TOPLEFT", 10 + T.ICON.LG + 10, -10)
    title:SetPoint("TOPRIGHT", header, "TOPRIGHT", -10, -10)

    local sub = W.Label(header, opts.subtitle or "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    sub:SetPoint("TOPLEFT", header, "TOPLEFT", 10 + T.ICON.LG + 10, -29)
    sub:SetPoint("TOPRIGHT", header, "TOPRIGHT", -10, -29)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(header, function()
            if header._fsBg then
                header._fsBg:SetColorTexture(T.SURFACE.CARD_ALT[1], T.SURFACE.CARD_ALT[2], T.SURFACE.CARD_ALT[3], T.SURFACE.CARD_ALT[4] or 1)
            end
            title:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            sub:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
        end)
    end

    local footerH = opts.hasFooter and 36 or 0
    local bodyH = math_max(80, h - 54 - footerH - 12)
    local body = W.ScrollText(panel, w - 16, bodyH, {
        bgCol = T.SURFACE.SUNKEN,
        borderCol = T.BORDER.SUBTLE,
        lineHeight = opts.lineHeight or 17,
    })
    body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 8, -6)
    body:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, footerH + 6)

    panel._header = header
    panel._icon = icon
    panel._title = title
    panel._sub = sub
    panel._body = body

    if opts.hasFooter then
        local footer = CreateFrame("Frame", nil, panel)
        footer:SetHeight(footerH)
        footer:SetPoint("BOTTOMLEFT", panel, "BOTTOMLEFT", 8, 4)
        footer:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -8, 4)
        panel._footer = footer
    end

    function panel:SetHeader(titleText, subText, iconTex, borderCol, fallbackGlyph)
        self._title:SetText(tostring(titleText or ""))
        self._sub:SetText(tostring(subText or ""))
        self._icon:SetIcon(iconTex, borderCol or T.BORDER.GOLD_SOFT, fallbackGlyph or "★")
    end

    function panel:SetBodyText(text)
        self._body:SetText(text)
    end

    return panel
end
