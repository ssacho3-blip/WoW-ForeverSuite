-- Module: UI/Widgets/Containers.lua
-- Responsibility: Strangler Fig UI primitive slice (Containers) attached to ns.UI.Widgets.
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

function Widgets.RegisterSpecialFrame(name)
    if type(name) ~= "string" or name == "" or type(_G.UISpecialFrames) ~= "table" then
        return false
    end
    for i = 1, #_G.UISpecialFrames do
        if _G.UISpecialFrames[i] == name then
            return true
        end
    end
    table_insert(_G.UISpecialFrames, name)
    return true
end

-- 1. Window (L2 sculpted 9-slice window with real baked 16px outer drop shadow & instant theme switching)
function Widgets.Window(name, width, height, titleText)
    local f = CreateFrame("Frame", name, _G.UIParent)
    f:SetSize(width, height)
    f:SetFrameStrata(T.ELEVATION.L2_HUB)
    f:SetClampedToScreen(true)
    if type(f.SetToplevel) == "function" then f:SetToplevel(true) end
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self) self:StartMoving() end)
    f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
    if type(f.HookScript) == "function" then
        pcall(f.HookScript, f, "OnShow", function(self)
            if type(self.Raise) == "function" then pcall(self.Raise, self) end
        end)
        pcall(f.HookScript, f, "OnHide", function(self)
            if type(self.StopMovingOrSizing) == "function" then pcall(self.StopMovingOrSizing, self) end
        end)
    end

    -- Real high-DPI 9-slice sculpted border + baked outer drop shadow (zero UI-Tooltip-Border!)
    if NS and type(NS.Apply) == "function" then
        NS.Apply(f, NS.WindowPresetForTheme(), { layer = "BACKGROUND", sublevel = -6 })
    end
    PaintBox(f, T.SURFACE.CANVAS, nil, { bgSublevel = -5 })
    if Draw and type(Draw.ApplyInkUV) == "function" then
        Draw.ApplyInkUV(f, f, T.SURFACE.INK_TINT)
    end
    if Draw and type(Draw.CreateSurfaceRim) == "function" then
        Draw.CreateSurfaceRim(f, T.BORDER.GOLD)
    end

    local header = CreateFrame("Frame", nil, f)
    header:SetHeight(40)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 3, -3)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -3, -3)
    PaintBox(header, T.SURFACE.HEADER or { 0.118, 0.095, 0.068, 0.96 }, nil, { gradient = true, loMult = 0.80, hiMult = 1.28 })

    local goldRule = header:CreateTexture(nil, "ARTWORK")
    goldRule:SetHeight(T.PixelSize(header, 1))
    goldRule:SetPoint("BOTTOMLEFT", header, "BOTTOMLEFT", 0, 0)
    goldRule:SetPoint("BOTTOMRIGHT", header, "BOTTOMRIGHT", 0, 0)
    goldRule:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.85)

    local title = Widgets.Label(header, titleText or "ForeverSuite", "title", T.TEXT.GOLD, { outline = "OUTLINE" })
    title:SetPoint("LEFT", header, "LEFT", T.SPACE.LG, 0)

    local closeBtn = Widgets.Button(header, "×", 26, 24, function()
        if Motion and type(Motion.InstantHide) == "function" then
            Motion.InstantHide(f)
        else
            f:Hide()
        end
    end)
    closeBtn:SetPoint("RIGHT", header, "RIGHT", -T.SPACE.SM, 0)

    f._header = header
    f._headerRule = goldRule
    f._title = title
    f._closeBtn = closeBtn

    local function RefreshWindowTheme(self, themeId)
        if self._fsNineSlice and NS then
            self._fsNineSlice:SetPreset(NS.WindowPresetForTheme(themeId))
        end
        if self._fsBg then
            self._fsBg:SetColorTexture(T.SURFACE.CANVAS[1], T.SURFACE.CANVAS[2], T.SURFACE.CANVAS[3], T.SURFACE.CANVAS[4])
        end
        if header._fsBg then
            PaintGradientBg(header._fsBg, T.SURFACE.HEADER, 0.80, 1.28)
        end
        if goldRule then
            goldRule:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.85)
        end
        if title then
            title:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
        end
        if self._fsSurfaceRim and self._fsSurfaceRim.__fsHairline then
            self._fsSurfaceRim.__fsHairline:SetColor(T.BORDER.GOLD)
        end
        if Draw and type(Draw.RefreshInkTint) == "function" then
            Draw.RefreshInkTint(self, T.SURFACE.INK_TINT)
        end
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, RefreshWindowTheme)
    elseif T and type(T.RegisterThemeListener) == "function" then
        T.RegisterThemeListener(function(themeId)
            RefreshWindowTheme(f, themeId)
        end)
    end

    if type(name) == "string" then
        Widgets.RegisterSpecialFrame(name)
    end
    f:Hide()
    return f
end

-- 1b. PopupCard (L2 sculpted floating popup/overlay using high-DPI 9-slice small frame + baked shadow)
function Widgets.PopupCard(parent, width, height, name, strata, opts)
    local f = CreateFrame("Frame", name, parent or _G.UIParent)
    if width and height then
        f:SetSize(width, height)
    end
    if strata then
        f:SetFrameStrata(strata)
    end
    if type(f.SetToplevel) == "function" then
        f:SetToplevel(true)
    end
    if type(f.HookScript) == "function" then
        pcall(f.HookScript, f, "OnShow", function(self)
            if type(self.Raise) == "function" then pcall(self.Raise, self) end
        end)
        pcall(f.HookScript, f, "OnHide", function(self)
            if type(self.StopMovingOrSizing) == "function" then pcall(self.StopMovingOrSizing, self) end
        end)
    end
    local allowSpecial = not (type(opts) == "table" and opts.specialFrame == false)
    if allowSpecial and type(name) == "string" and name ~= "" and name ~= "ForeverSuiteV5Toast" then
        Widgets.RegisterSpecialFrame(name)
    end
    if NS and type(NS.Apply) == "function" then
        NS.Apply(f, NS.PopupPresetForTheme(), { layer = "BACKGROUND", sublevel = -6 })
    end
    PaintBox(f, T.SURFACE.CANVAS, nil, { bgSublevel = -5 })
    if Draw and type(Draw.ApplyInkUV) == "function" then
        Draw.ApplyInkUV(f, f, T.SURFACE.INK_TINT)
    end
    if Draw and type(Draw.CreateSurfaceRim) == "function" then
        Draw.CreateSurfaceRim(f, T.BORDER.GOLD_SOFT)
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self, themeId)
            if self._fsNineSlice and NS then
                self._fsNineSlice:SetPreset(NS.PopupPresetForTheme(themeId))
            end
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.CANVAS[1], T.SURFACE.CANVAS[2], T.SURFACE.CANVAS[3], T.SURFACE.CANVAS[4])
            end
            if self._fsSurfaceRim and self._fsSurfaceRim.__fsHairline then
                self._fsSurfaceRim.__fsHairline:SetColor(T.BORDER.GOLD_SOFT)
            end
            if Draw and type(Draw.RefreshInkTint) == "function" then
                Draw.RefreshInkTint(self, T.SURFACE.INK_TINT)
            end
        end)
    end
    f._fsSurfaceLevel = "L2_POPUP"
    return f
end

-- 2. Card (L1 Quiet Surface: rounded 7-tex obsidian + seamless InkUV + rounded 1px __fsHairline; ZERO UI-Tooltip-Border!)
function Widgets.Card(parent, width, height, name, strata)
    local f = CreateFrame("Frame", name, parent or _G.UIParent)
    if width and height then
        f:SetSize(width, height)
    end
    if strata then
        f:SetFrameStrata(strata)
    end
    PaintBox(f, T.SURFACE.CARD, T.BORDER.HAIRLINE, { radius = (T.RADIUS and T.RADIUS.PANEL) or 6 })
    if Draw and type(Draw.ApplyInkUV) == "function" then
        Draw.ApplyInkUV(f, parent, T.SURFACE.INK_TINT)
    end
    local topSheen = f:CreateTexture(nil, "ARTWORK")
    topSheen:SetHeight(T.PixelSize(f, 1))
    topSheen:SetPoint("TOPLEFT", f, "TOPLEFT", 6, -1)
    topSheen:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -1)
    topSheen:SetColorTexture(0.96, 0.88, 0.68, 0.12)
    f._fsTopSheen = topSheen
    f._fsSurfaceLevel = "L1_QUIET"
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self)
            if self._fsRoundedFill then
                self._fsRoundedFill:SetColor(T.SURFACE.CARD)
            elseif self._fsBg then
                PaintGradientBg(self._fsBg, T.SURFACE.CARD, 0.90, 1.08)
            end
            Widgets.SetBorderColor(self, T.BORDER.HAIRLINE)
            if Draw and type(Draw.RefreshInkTint) == "function" then
                Draw.RefreshInkTint(self, T.SURFACE.INK_TINT)
            end
        end)
    end
    return f
end

-- 2b. HudGlass (ElvUI / Details!-style sleek translucent dark-glass HUD; zero clunky walls!)
function Widgets.HudGlass(parent, width, height, name, strata, opts)
    opts = type(opts) == "table" and opts or {}
    local f = CreateFrame("Frame", name, parent or _G.UIParent)
    if width and height then
        f:SetSize(width, height)
    end
    if strata then
        f:SetFrameStrata(strata)
    end
    local bg = opts.bg or T.SURFACE.HUD_GLASS
    local bd = opts.border or T.BORDER.HUD_GLASS
    PaintBox(f, bg, bd, { gradient = true, loMult = 0.88, hiMult = 1.14 })

    local sheen = f:CreateTexture(nil, "ARTWORK")
    sheen:SetHeight(T.PixelSize(f, 1))
    sheen:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    sheen:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    sheen:SetColorTexture(0.95, 0.86, 0.62, 0.22)
    f._fsGlassSheen = sheen

    if opts.accentBar then
        local bar = f:CreateTexture(nil, "ARTWORK")
        bar:SetWidth(3)
        bar:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
        bar:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 1, 1)
        bar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.90)
        f._fsAccentBar = bar
    end
    f._fsHudStyle = "glass"
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self)
            local curBg = opts.bg or T.SURFACE.HUD_GLASS
            local curBd = opts.border or T.BORDER.HUD_GLASS
            if self._fsBg then
                PaintGradientBg(self._fsBg, curBg, 0.88, 1.14)
            end
            Widgets.SetBorderColor(self, curBd)
            if self._fsAccentBar then
                self._fsAccentBar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.90)
            end
        end)
    end
    return f
end

-- 2c. HudFloating (100% borderless L0 floating HUD with optional fade ribbon OR radial readability scrim)
function Widgets.HudFloating(parent, width, height, name, strata)
    local f = CreateFrame("Frame", name, parent or _G.UIParent)
    if width and height then
        f:SetSize(width, height)
    end
    if strata then
        f:SetFrameStrata(strata)
    end
    f:SetClampedToScreen(true)

    local radial = f:CreateTexture(nil, "BACKGROUND", nil, -4)
    if type(radial.SetTexture) == "function" then
        pcall(radial.SetTexture, radial, (T.UI_ART and T.UI_ART.scrimRadial) or T.MEDIA.WHITE)
    end
    radial:SetAllPoints(f)
    radial:Hide()
    f._radialScrim = radial

    local leftHalf = f:CreateTexture(nil, "BACKGROUND", nil, -3)
    leftHalf:SetPoint("TOPLEFT", f, "TOPLEFT", 0, 0)
    leftHalf:SetPoint("BOTTOMRIGHT", f, "BOTTOM", 0, 0)
    leftHalf:Hide()

    local rightHalf = f:CreateTexture(nil, "BACKGROUND", nil, -3)
    rightHalf:SetPoint("TOPLEFT", f, "TOP", 0, 0)
    rightHalf:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    rightHalf:Hide()

    f._ribbonL = leftHalf
    f._ribbonR = rightHalf
    f._fsHudStyle = "floating"

    function f:SetRadialScrim(alpha, r, g, b)
        local a = tonumber(alpha) or 0
        if a <= 0 then
            self._radialScrim:Hide()
            return
        end
        if type(self._radialScrim.SetVertexColor) == "function" then
            pcall(self._radialScrim.SetVertexColor, self._radialScrim, r or 0.04, g or 0.03, b or 0.05, a)
        end
        self._radialScrim:Show()
    end

    function f:SetRibbon(col, centerAlpha, edgeYTop, edgeYBot)
        if not col or (centerAlpha or 0) <= 0 then
            self._ribbonL:Hide()
            self._ribbonR:Hide()
            return
        end
        local topOff = edgeYTop or 0
        local botOff = edgeYBot or 0
        self._ribbonL:ClearAllPoints()
        self._ribbonL:SetPoint("TOPLEFT", self, "TOPLEFT", 0, topOff)
        self._ribbonL:SetPoint("BOTTOMRIGHT", self, "BOTTOM", 0, botOff)
        self._ribbonR:ClearAllPoints()
        self._ribbonR:SetPoint("TOPLEFT", self, "TOP", 0, topOff)
        self._ribbonR:SetPoint("BOTTOMRIGHT", self, "BOTTOMRIGHT", 0, botOff)
        self._ribbonL:SetColorTexture(1, 1, 1, 1)
        self._ribbonR:SetColorTexture(1, 1, 1, 1)
        local ca = centerAlpha or 0.55
        if not ApplyGradientSafe(self._ribbonL, "HORIZONTAL", { col[1], col[2], col[3], 0 }, { col[1], col[2], col[3], ca }) then
            self._ribbonL:SetColorTexture(col[1], col[2], col[3], ca * 0.7)
        end
        if not ApplyGradientSafe(self._ribbonR, "HORIZONTAL", { col[1], col[2], col[3], ca }, { col[1], col[2], col[3], 0 }) then
            self._ribbonR:SetColorTexture(col[1], col[2], col[3], ca * 0.7)
        end
        self._ribbonL:Show()
        self._ribbonR:Show()
    end

    return f
end

-- 2d. StatusBarTrack (Custom sculpted groove + glossy satin fill bar + bright leading spark)
function Widgets.StatusBarTrack(parent, width, height)
    local holder = CreateFrame("Frame", nil, parent)
    if width and height then
        holder:SetSize(width, height)
    end
    local track = holder:CreateTexture(nil, "BACKGROUND")
    track:SetAllPoints(holder)
    if T.UI_ART and T.UI_ART.statusGroove and type(track.SetTexture) == "function" then
        pcall(track.SetTexture, track, T.UI_ART.statusGroove)
        if type(track.SetVertexColor) == "function" then
            pcall(track.SetVertexColor, track, 0.85, 0.82, 0.80, 0.88)
        end
    else
        track:SetColorTexture(0.03, 0.03, 0.04, 0.78)
    end

    local fill = holder:CreateTexture(nil, "ARTWORK")
    fill:SetTexture((T.UI_ART and T.UI_ART.statusFill) or (T.MEDIA and T.MEDIA.STATUSBAR_BLIZ) or "Interface\\TargetingFrame\\UI-StatusBar")
    fill:SetPoint("TOPLEFT", holder, "TOPLEFT", 1, -1)
    fill:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 1, 1)
    fill:SetWidth(1)
    fill:Hide()

    local spark = holder:CreateTexture(nil, "OVERLAY")
    spark:SetWidth(2)
    spark:SetPoint("TOPRIGHT", fill, "TOPRIGHT", 0, 0)
    spark:SetPoint("BOTTOMRIGHT", fill, "BOTTOMRIGHT", 0, 0)
    spark:SetColorTexture(1, 0.96, 0.82, 0.88)
    spark:Hide()

    holder._track = track
    holder._fill = fill
    holder._spark = spark

    function holder:SetProgress(ratio, col, maxW)
        local r = (type(ratio) == "number") and ratio or 0
        if r <= 0 then
            self._fill:Hide()
            self._spark:Hide()
            return
        end
        if r > 1 then r = 1 end
        local bw = maxW or (type(self.GetWidth) == "function" and self:GetWidth()) or 160
        if not bw or bw < 10 then bw = 160 end
        local w = math_max(2, math_floor((bw - 2) * r + 0.5))
        local c = col or T.BORDER.GOLD
        self._fill:SetWidth(w)
        if type(self._fill.SetVertexColor) == "function" then
            self._fill:SetVertexColor(c[1], c[2], c[3], c[4] or 0.94)
        end
        self._fill:Show()
        self._spark:Show()
    end

    return holder
end

-- 3. Surface (L0 chrome-free HUD container)
function Widgets.HudContainer(name, width, height)
    local f = CreateFrame("Frame", name, _G.UIParent)
    f:SetSize(width, height)
    f:SetFrameStrata(T.ELEVATION.L0_HUD)
    f:SetClampedToScreen(true)
    return f
end

-- 4. SectionHeader
function Widgets.SectionHeader(parent, text)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetHeight(24)
    local lbl = Widgets.Label(holder, text, "heading", T.TEXT.GOLD)
    lbl:SetPoint("LEFT", holder, "LEFT", 0, 0)
    local line = holder:CreateTexture(nil, "ARTWORK")
    line:SetHeight(T.PixelSize(holder, 1))
    line:SetPoint("BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
    line:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
    line:SetColorTexture(T.BORDER.SUBTLE[1], T.BORDER.SUBTLE[2], T.BORDER.SUBTLE[3], T.BORDER.SUBTLE[4])
    holder._label = lbl
    holder._line = line
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(holder, function()
            lbl:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            line:SetColorTexture(T.BORDER.SUBTLE[1], T.BORDER.SUBTLE[2], T.BORDER.SUBTLE[3], T.BORDER.SUBTLE[4])
        end)
    end
    return holder
end
