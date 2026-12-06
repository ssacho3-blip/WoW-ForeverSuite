-- Module: UI/Widgets/Controls.lua
-- Responsibility: Strangler Fig UI primitive slice (Controls) attached to ns.UI.Widgets.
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

-- BasaltButton (GodJohnson 3px left gold bar for Priority vs distinct checkbox+fill for Toggle)
function Widgets.BasaltButton(parent, label, width, height, onClick, opts)
    opts = type(opts) == "table" and opts or {}
    local variant = (opts.variant == "toggle") and "toggle" or "priority"
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width or 140, height or 28)
    btn._variant = variant
    btn._checked = opts.checked == true

    local baseBg = (variant == "priority") and T.SURFACE.ELEVATED or T.SURFACE.CARD
    local baseBd = (variant == "priority") and T.BORDER.GOLD_SOFT or T.BORDER.HAIRLINE
    PaintBox(btn, baseBg, baseBd, { radius = (T.RADIUS and T.RADIUS.BUTTON) or 4 })
    btn._overlayAlpha = 0

    local function ApplyRoundedOverlay(self, alpha)
        self._overlayAlpha = alpha or 0
        local bg = (self._variant == "priority") and T.SURFACE.ELEVATED or T.SURFACE.CARD
        local blended = (self._overlayAlpha > 0 and Draw and type(Draw.AlphaComposite) == "function")
            and Draw.AlphaComposite({ 1, 1, 1, self._overlayAlpha }, bg) or bg
        if self._fsRoundedFill then
            self._fsRoundedFill:SetColor(blended)
        elseif self._fsBg then
            self._fsBg:SetColorTexture(blended[1], blended[2], blended[3], blended[4] or 1)
        end
    end

    local textLeft = 10
    if variant == "priority" then
        local bar = btn:CreateTexture(nil, "ARTWORK", nil, 3)
        bar:SetWidth(3)
        bar:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -2)
        bar:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 2)
        bar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.72)
        btn._goldBar = bar
        textLeft = 12
    else
        local cb = CreateFrame("Frame", nil, btn)
        cb:SetSize(14, 14)
        cb:SetPoint("LEFT", btn, "LEFT", 8, 0)
        PaintBox(cb, btn._checked and T.SURFACE.GOLD_TINT or T.SURFACE.SUNKEN, btn._checked and T.BORDER.GOLD or T.BORDER.HAIRLINE)
        local ck = cb:CreateTexture(nil, "OVERLAY")
        ck:SetSize(15, 15)
        ck:SetPoint("CENTER", cb, "CENTER", 1, 1)
        if type(ck.SetTexture) == "function" then
            pcall(ck.SetTexture, ck, (T.MEDIA and T.MEDIA.CHECKMARK) or "Interface\\Buttons\\UI-CheckBox-Check")
        end
        if type(ck.SetVertexColor) == "function" then
            pcall(ck.SetVertexColor, ck, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
        end
        if not btn._checked then ck:Hide() end
        btn._checkBox = cb
        btn._checkMark = ck
        textLeft = 28
        if btn._checked then
            ApplyRoundedOverlay(btn, (T.OVERLAY and T.OVERLAY.SELECTED) or 0.12)
        end
    end

    local lbl = Widgets.Label(btn, label or "", "small",
        (variant == "priority") and T.TEXT.GOLD or T.TEXT.PRIMARY,
        { justifyH = "LEFT", wordWrap = false, outline = (variant == "priority") and "OUTLINE" or nil }
    )
    lbl:SetPoint("LEFT", btn, "LEFT", textLeft, 0)
    lbl:SetPoint("RIGHT", btn, "RIGHT", -8, 0)
    btn._label = lbl

    function btn:SetChecked(flag)
        if self._variant ~= "toggle" then return end
        self._checked = flag == true
        if self._checkMark then
            if self._checked then self._checkMark:Show() else self._checkMark:Hide() end
        end
        if self._checkBox then
            Widgets.SetBorderColor(self._checkBox, self._checked and T.BORDER.GOLD or T.BORDER.HAIRLINE)
            if self._checkBox._fsBg then
                local c = self._checked and T.SURFACE.GOLD_TINT or T.SURFACE.SUNKEN
                self._checkBox._fsBg:SetColorTexture(c[1], c[2], c[3], c[4] or 0.95)
            end
        end
        ApplyRoundedOverlay(self, self._checked and (T.OVERLAY and T.OVERLAY.SELECTED or 0.12) or 0)
    end

    btn:SetScript("OnEnter", function(self)
        ApplyRoundedOverlay(self, (T.OVERLAY and T.OVERLAY.HOVER) or 0.06)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
        if self._goldBar and Motion and type(Motion.Tween) == "function" then
            Motion.Tween(self, "goldBarAlpha", 0.72, 1.0, 0.15, function(a)
                self._goldBar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], a)
            end)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        local baseA = (self._variant == "toggle" and self._checked) and ((T.OVERLAY and T.OVERLAY.SELECTED) or 0.12) or 0
        ApplyRoundedOverlay(self, baseA)
        Widgets.SetBorderColor(self, (self._variant == "priority") and T.BORDER.GOLD_SOFT or T.BORDER.HAIRLINE)
        if self._goldBar then
            self._goldBar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.72)
        end
    end)
    btn:SetScript("OnMouseDown", function(self)
        ApplyRoundedOverlay(self, (T.OVERLAY and T.OVERLAY.PRESSED) or 0.18)
    end)
    btn:SetScript("OnMouseUp", function(self)
        local hovered = (type(self.IsMouseOver) == "function" and self:IsMouseOver())
        if hovered then
            ApplyRoundedOverlay(self, (T.OVERLAY and T.OVERLAY.HOVER) or 0.06)
        else
            local baseA = (self._variant == "toggle" and self._checked) and ((T.OVERLAY and T.OVERLAY.SELECTED) or 0.12) or 0
            ApplyRoundedOverlay(self, baseA)
            Widgets.SetBorderColor(self, (self._variant == "priority") and T.BORDER.GOLD_SOFT or T.BORDER.HAIRLINE)
        end
    end)
    btn:SetScript("OnClick", function(self, mouseBtn)
        if self._variant == "toggle" then
            self:SetChecked(not self._checked)
        end
        if onClick then onClick(self, mouseBtn, self._checked) end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(btn, function(self)
            local baseA = (self._variant == "toggle" and self._checked) and ((T.OVERLAY and T.OVERLAY.SELECTED) or 0.12) or 0
            ApplyRoundedOverlay(self, baseA)
            Widgets.SetBorderColor(self, (self._variant == "priority") and T.BORDER.GOLD_SOFT or T.BORDER.HAIRLINE)
            if self._goldBar then
                self._goldBar:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.72)
            end
            if self._checkBox then
                Widgets.SetBorderColor(self._checkBox, self._checked and T.BORDER.GOLD or T.BORDER.HAIRLINE)
                if self._checkBox._fsBg then
                    local c = self._checked and T.SURFACE.GOLD_TINT or T.SURFACE.SUNKEN
                    self._checkBox._fsBg:SetColorTexture(c[1], c[2], c[3], c[4] or 0.95)
                end
            end
            if self._checkMark and type(self._checkMark.SetVertexColor) == "function" then
                pcall(self._checkMark.SetVertexColor, self._checkMark, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
            end
            local tc = (self._variant == "priority") and T.TEXT.GOLD or T.TEXT.PRIMARY
            self._label:SetTextColor(tc[1], tc[2], tc[3], 1)
        end)
    end
    return btn
end

-- Contextual Korean onboarding pill button (GodJohnson "처음이라면 · 도움말" pattern)
function Widgets.HelpPill(parent, helpText, onClick)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(124, 22)
    btn._helpText = tostring(helpText or "ForeverSuite 기능 안내")
    PaintBox(btn, T.SURFACE.ELEVATED, T.BORDER.GOLD_SOFT, { radius = (T.RADIUS and T.RADIUS.PILL) or 11 })
    local lbl = Widgets.Label(btn, "처음이라면 · 도움말", "small", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false })
    lbl:SetPoint("CENTER", btn, "CENTER", 0, 0)
    btn._label = lbl

    btn:SetScript("OnEnter", function(self)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
        if _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
            pcall(function()
                _G.GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
                _G.GameTooltip:ClearLines()
                _G.GameTooltip:AddLine("처음이라면 · 도움말", T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
                _G.GameTooltip:AddLine(self._helpText, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], true)
                _G.GameTooltip:Show()
            end)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        Widgets.SetBorderColor(self, T.BORDER.GOLD_SOFT)
        if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
            pcall(_G.GameTooltip.Hide, _G.GameTooltip)
        end
    end)
    btn:SetScript("OnClick", function(self)
        if type(onClick) == "function" then
            onClick(self)
        else
            Widgets.Toast("처음이라면 · 도움말", self._helpText, "INFO", 5.0)
        end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(btn, function(self)
            if self._fsRoundedFill then
                self._fsRoundedFill:SetColor(T.SURFACE.ELEVATED)
            elseif self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.ELEVATED[1], T.SURFACE.ELEVATED[2], T.SURFACE.ELEVATED[3], T.SURFACE.ELEVATED[4] or 1)
            end
            Widgets.SetBorderColor(self, T.BORDER.GOLD_SOFT)
            lbl:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
        end)
    end
    return btn
end

-- 5. Button (v6.1 Rounded 4px forged button + true rounded alpha-composited hover/press + live theme refresh)
function Widgets.Button(parent, label, width, height, onClick, isGoldAccent)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width or 96, height or 26)
    btn._isGoldAccent = isGoldAccent and true or false
    btn._overlayAlpha = 0
    local function GetBaseBg()
        return btn._isGoldAccent and T.SURFACE.GOLD_TINT or T.SURFACE.ELEVATED
    end
    local function GetBaseBorder()
        return btn._isGoldAccent and T.BORDER.GOLD or T.BORDER.HAIRLINE
    end
    PaintBox(btn, GetBaseBg(), GetBaseBorder(), { radius = (T.RADIUS and T.RADIUS.BUTTON) or 4 })
    local sheen = btn:CreateTexture(nil, "ARTWORK", nil, 2)
    sheen:SetHeight(T.PixelSize(btn, 1))
    sheen:SetPoint("TOPLEFT", btn, "TOPLEFT", 4, -1)
    sheen:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -4, -1)
    sheen:SetColorTexture(1, 0.92, 0.68, isGoldAccent and 0.42 or 0.18)
    local lbl = Widgets.Label(btn, label, "small", isGoldAccent and T.TEXT.GOLD or T.TEXT.PRIMARY)
    lbl:SetPoint("CENTER", btn, "CENTER", 0, 0)
    btn._label = lbl
    btn._sheen = sheen

    local function ApplyFillWithOverlay(self, alpha)
        self._overlayAlpha = alpha or 0
        local bg = GetBaseBg()
        local col = (self._overlayAlpha > 0 and Draw and type(Draw.AlphaComposite) == "function")
            and Draw.AlphaComposite({ 1, 1, 1, self._overlayAlpha }, bg) or bg
        if self._fsRoundedFill then
            self._fsRoundedFill:SetColor(col)
        elseif self._fsBg then
            PaintGradientBg(self._fsBg, col, 0.78, 1.26)
        end
    end

    local function SyncBase(self)
        ApplyFillWithOverlay(self, 0)
        Widgets.SetBorderColor(self, GetBaseBorder())
        if self._label then
            local tc = self._isGoldAccent and T.TEXT.GOLD or T.TEXT.PRIMARY
            self._label:SetTextColor(tc[1], tc[2], tc[3], tc[4] or 1)
        end
        if self._sheen then
            self._sheen:SetColorTexture(1, 0.92, 0.68, self._isGoldAccent and 0.42 or 0.18)
        end
    end

    function btn:SetAccent(flag)
        self._isGoldAccent = flag and true or false
        SyncBase(self)
    end

    btn:SetScript("OnEnter", function(self)
        ApplyFillWithOverlay(self, (T.OVERLAY and T.OVERLAY.HOVER) or 0.06)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
    end)
    btn:SetScript("OnLeave", function(self)
        SyncBase(self)
        self._label:ClearAllPoints()
        self._label:SetPoint("CENTER", self, "CENTER", 0, 0)
    end)
    btn:SetScript("OnMouseDown", function(self)
        ApplyFillWithOverlay(self, (T.OVERLAY and T.OVERLAY.PRESSED) or 0.18)
        self._label:ClearAllPoints()
        self._label:SetPoint("CENTER", self, "CENTER", 0, -1)
    end)
    btn:SetScript("OnMouseUp", function(self)
        if type(self.IsMouseOver) == "function" and self:IsMouseOver() then
            ApplyFillWithOverlay(self, (T.OVERLAY and T.OVERLAY.HOVER) or 0.06)
        else
            SyncBase(self)
        end
        self._label:ClearAllPoints()
        self._label:SetPoint("CENTER", self, "CENTER", 0, 0)
    end)
    btn:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(btn, SyncBase)
    end
    return btn
end

-- 5b. MiniButton (sleek forged/ghost compact button with hover & press states)
function Widgets.MiniButton(parent, label, width, height, onClick, tooltipText, opts)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width or 42, height or 20)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn._active = false
    btn._ghost = type(opts) == "table" and opts.ghost == true
    btn._tooltipText = tooltipText
    PaintBox(btn, btn._ghost and { 0.08, 0.07, 0.08, 0.40 } or T.SURFACE.ELEVATED,
        btn._ghost and { 0.42, 0.34, 0.18, 0.30 } or T.BORDER.HAIRLINE, { gradient = not btn._ghost })
    local lbl = Widgets.Label(btn, label, "small", T.TEXT.PRIMARY, { justifyH = "CENTER", wordWrap = false })
    lbl:SetPoint("CENTER", btn, "CENTER", 0, 0)
    btn._label = lbl

    local function SyncStyle(self)
        local bg = self._active and T.SURFACE.GOLD_TINT
            or (self._ghost and { 0.08, 0.07, 0.08, 0.40 } or T.SURFACE.ELEVATED)
        local bd = self._active and T.BORDER.GOLD
            or (self._ghost and { 0.42, 0.34, 0.18, 0.30 } or T.BORDER.HAIRLINE)
        local tc = self._active and T.TEXT.GOLD or T.TEXT.SECONDARY
        if self._ghost and not self._active then
            self._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
        else
            PaintGradientBg(self._fsBg, bg, 0.80, 1.22)
        end
        Widgets.SetBorderColor(self, bd)
        self._label:SetTextColor(tc[1], tc[2], tc[3], tc[4])
    end

    function btn:SetActive(flag)
        self._active = flag and true or false
        SyncStyle(self)
    end

    function btn:SetLabel(text)
        self._label:SetText(tostring(text or ""))
    end

    btn:SetScript("OnEnter", function(self)
        PaintGradientBg(self._fsBg, T.SURFACE.HOVER, 0.86, 1.20)
        Widgets.SetBorderColor(self, T.BORDER.GOLD)
        if self._tooltipText and _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
            pcall(function()
                _G.GameTooltip:SetOwner(self, "ANCHOR_TOP")
                _G.GameTooltip:ClearLines()
                _G.GameTooltip:AddLine(self._tooltipText, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
                _G.GameTooltip:Show()
            end)
        end
    end)
    btn:SetScript("OnLeave", function(self)
        SyncStyle(self)
        if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
            pcall(_G.GameTooltip.Hide, _G.GameTooltip)
        end
    end)
    btn:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(btn, function(self)
            SyncStyle(self)
        end)
    end
    SyncStyle(btn)
    return btn
end

-- 12. Badge & Toast (Sculpted 9-slice PopupCard Toast with real shadow & dynamic wrapped height)
function Widgets.Badge(parent, text, semanticKey)
    local col = T.SEMANTIC[semanticKey] or T.TEXT.GOLD
    local f = CreateFrame("Frame", nil, parent)
    f:SetSize(68, 18)
    PaintBox(f, T.SURFACE.ELEVATED, col)
    local lbl = Widgets.Label(f, text, "small", col)
    lbl:SetPoint("CENTER", f, "CENTER", 0, 0)
    f._label = lbl
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(f, function(self)
            local curCol = T.SEMANTIC[semanticKey] or T.TEXT.GOLD
            if self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.ELEVATED[1], T.SURFACE.ELEVATED[2], T.SURFACE.ELEVATED[3], T.SURFACE.ELEVATED[4] or 1)
            end
            Widgets.SetBorderColor(self, curCol)
            lbl:SetTextColor(curCol[1], curCol[2], curCol[3], curCol[4] or 1)
        end)
    end
    return f
end

local sharedToast = nil
local toastGen = 0
local toastProtectFromInfoUntil = 0

function Widgets.Toast(titleText, bodyText, semanticKey, durationSec, opts)
    local now = (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function"
        and ns.Api.GameAdapters.GetMonotonicTime()) or 0
    -- Prevent lower-priority INFO toasts (e.g., BAG_UPDATE_DELAYED collection pickup) from clobbering a protected quest-complete banner
    if sharedToast and sharedToast:IsShown() and semanticKey == "INFO" and now > 0 and now < toastProtectFromInfoUntil then
        return sharedToast
    end
    local col = T.SEMANTIC[semanticKey] or T.BORDER.GOLD
    if not sharedToast then
        local card = Widgets.PopupCard(_G.UIParent, 356, 60, "ForeverSuiteV5Toast", T.ELEVATION.L1_CARD, { specialFrame = false })
        card:SetPoint("TOP", _G.UIParent, "TOP", 0, -68)
        local accent = card:CreateTexture(nil, "ARTWORK")
        accent:SetWidth(3)
        accent:SetPoint("TOPLEFT", card, "TOPLEFT", 3, -3)
        accent:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 3, 3)
        local t = Widgets.Label(card, "", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
        t:SetPoint("TOPLEFT", card, "TOPLEFT", 14, -10)
        t:SetPoint("TOPRIGHT", card, "TOPRIGHT", -14, -10)
        local b = Widgets.Label(card, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = true })
        b:SetWidth(328)
        b:SetPoint("TOPLEFT", t, "BOTTOMLEFT", 0, -4)
        b:SetPoint("RIGHT", card, "RIGHT", -14, 0)
        card._accent = accent
        card._title = t
        card._body = b
        sharedToast = card
    end
    toastGen = toastGen + 1
    local myGen = toastGen
    sharedToast._toastGen = myGen
    sharedToast:ClearAllPoints()
    local toastY = -18
    local editUnlocked = ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.IsUnlocked) == "function" and ns.UI.HudLayout:IsUnlocked()
    local topWidget = _G.UIWidgetTopCenterContainerFrame
    local topWidgetVis = false
    if type(topWidget) == "table" and type(topWidget.IsVisible) == "function" then
        local okW, visW = pcall(topWidget.IsVisible, topWidget)
        local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
        if okW and (not (isSec and isSec(visW))) and visW == true then
            topWidgetVis = true
        end
    end
    if editUnlocked or topWidgetVis then
        toastY = -68
    end
    if type(sharedToast.SetFrameStrata) == "function" then
        pcall(sharedToast.SetFrameStrata, sharedToast, "FULLSCREEN_DIALOG")
    end
    if type(sharedToast.SetIgnoreParentAlpha) == "function" then
        pcall(sharedToast.SetIgnoreParentAlpha, sharedToast, true)
    end
    if type(sharedToast.SetAlpha) == "function" then
        pcall(sharedToast.SetAlpha, sharedToast, 1.0)
    end
    sharedToast:SetPoint("TOP", _G.UIParent, "TOP", 0, toastY)
    sharedToast._accent:SetColorTexture(col[1], col[2], col[3], 1)
    sharedToast._title:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
    sharedToast._body:SetTextColor(T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
    sharedToast._title:SetText(tostring(titleText or ""))
    local bodyStr = tostring(bodyText or "")
    sharedToast._body:SetWidth(328)
    sharedToast._body:SetText(bodyStr)
    sharedToast:Show()
    if type(sharedToast.Raise) == "function" then
        pcall(sharedToast.Raise, sharedToast)
    end
    local bodyH = (type(sharedToast._body.GetStringHeight) == "function" and sharedToast._body:GetStringHeight()) or 0
    if type(bodyH) ~= "number" or bodyH <= 0 then
        local estLines = math_max(1, math_floor((#bodyStr / 44) + 0.99))
        bodyH = estLines * 15
    end
    sharedToast:SetHeight(math_max(60, math_min(160, 40 + math_floor(bodyH + 0.5))))
    local sec = (type(durationSec) == "number" and durationSec > 0) and durationSec or 4.5
    if type(opts) == "table" and opts.protectFromInfo == true and now > 0 then
        toastProtectFromInfoUntil = now + sec
    else
        toastProtectFromInfoUntil = 0
    end
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
        ns.Api.GameAdapters.RunAfter(sec, function()
            if toastGen == myGen and sharedToast then
                toastProtectFromInfoUntil = 0
                sharedToast:Hide()
            end
        end)
    end
    return sharedToast
end

function Widgets.HideToastIfGen(gen)
    if sharedToast and gen and toastGen == gen then
        toastProtectFromInfoUntil = 0
        sharedToast:Hide()
        return true
    end
    return false
end

-- 13. MinimapButton (Authentic WoW Circular Minimap Medallion with Blizzard Tracking Gold Ring!)
function Widgets.MinimapButton(name, initialAngle, onClick, onTooltip, onAngleChanged)
    local anchorParent = _G.Minimap or _G.UIParent
    local btn = CreateFrame("Button", name, anchorParent)
    btn:SetSize(31, 31)
    btn:SetFrameStrata(T.ELEVATION.L0_HUD)
    btn:SetClampedToScreen(true)
    btn:EnableMouse(true)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn:RegisterForDrag("LeftButton")

    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(21, 21)
    bg:SetPoint("CENTER", btn, "CENTER", 0, 0)
    bg:SetColorTexture(T.SURFACE.CANVAS[1], T.SURFACE.CANVAS[2], T.SURFACE.CANVAS[3], 0.94)
    if type(btn.CreateMaskTexture) == "function" and type(bg.AddMaskTexture) == "function" then
        pcall(function()
            local mask = btn:CreateMaskTexture()
            mask:SetTexture((T.MEDIA and T.MEDIA.PORTRAIT_MASK) or "Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
            mask:SetAllPoints(bg)
            bg:AddMaskTexture(mask)
        end)
    end
    btn._fsBg = bg

    local ring = btn:CreateTexture(nil, "OVERLAY")
    ring:SetSize(52, 52)
    ring:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0)
    ring:SetTexture((T.MEDIA and T.MEDIA.MINIMAP_RING) or "Interface\\Minimap\\MiniMap-TrackingBorder")
    if type(ring.SetVertexColor) == "function" then
        ring:SetVertexColor(0.95, 0.80, 0.36, 1)
    end
    btn._fsRing = ring

    local glyph = Widgets.Label(btn, "★", "heading", T.TEXT.GOLD, { outline = "OUTLINE" })
    glyph:SetPoint("CENTER", btn, "CENTER", 0, 1)
    btn._glyph = glyph
    btn._angle = ns.Domain.MinimapModel.NormalizeAngle(initialAngle)

    local function ResolveOuterRadius()
        local mw, mh = nil, nil
        if anchorParent and type(anchorParent.GetWidth) == "function" and type(anchorParent.GetHeight) == "function" then
            local okW, w = pcall(anchorParent.GetWidth, anchorParent)
            local okH, h = pcall(anchorParent.GetHeight, anchorParent)
            local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
            if okW and okH and type(w) == "number" and type(h) == "number"
                and (not (isSec and (isSec(w) or isSec(h))))
            then
                mw, mh = w, h
            end
        end
        local okR, radius = pcall(ns.Domain.MinimapModel.ComputeOuterRadius, mw, mh)
        return (okR and type(radius) == "number") and radius or ns.Domain.MinimapModel.DEFAULT_RADIUS
    end

    function btn:SetAngle(deg)
        if self._updatingAngle then
            return
        end
        self._updatingAngle = true
        self._angle = ns.Domain.MinimapModel.NormalizeAngle(deg)
        local radius = ResolveOuterRadius()
        self._radius = radius
        local dx, dy = ns.Domain.MinimapModel.AngleToOffset(self._angle, radius)
        self:ClearAllPoints()
        self:SetPoint("CENTER", anchorParent, "CENTER", dx, dy)
        self._updatingAngle = false
    end

    if anchorParent and type(anchorParent.HookScript) == "function" then
        pcall(anchorParent.HookScript, anchorParent, "OnSizeChanged", function()
            if btn and (not btn._updatingAngle) and type(btn.SetAngle) == "function" then
                btn:SetAngle(btn._angle)
            end
        end)
    end

    btn:SetScript("OnEnter", function(self)
        self._fsBg:SetColorTexture(T.SURFACE.GOLD_TINT[1], T.SURFACE.GOLD_TINT[2], T.SURFACE.GOLD_TINT[3], 1)
        if onTooltip then onTooltip(self) end
    end)
    btn:SetScript("OnLeave", function(self)
        self._fsBg:SetColorTexture(T.SURFACE.CANVAS[1], T.SURFACE.CANVAS[2], T.SURFACE.CANVAS[3], T.SURFACE.CANVAS[4])
        if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
            pcall(_G.GameTooltip.Hide, _G.GameTooltip)
        end
    end)
    btn:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    btn:SetScript("OnDragStart", function(self)
        self._isDragging = true
        self:SetScript("OnUpdate", function(f)
            if type(_G.GetCursorPosition) == "function" and type(anchorParent.GetCenter) == "function" then
                local okC, cx, cy = pcall(_G.GetCursorPosition)
                local okM, mx, my = pcall(anchorParent.GetCenter, anchorParent)
                local scale = (type(anchorParent.GetEffectiveScale) == "function" and anchorParent:GetEffectiveScale()) or 1
                if okC and okM and type(cx) == "number" and type(cy) == "number" and type(mx) == "number" and type(my) == "number" and scale > 0 then
                    local ang = ns.Domain.MinimapModel.CursorToAngle(cx / scale, cy / scale, mx, my)
                    if ang then
                        f:SetAngle(ang)
                    end
                end
            end
        end)
    end)
    btn:SetScript("OnDragStop", function(self)
        self._isDragging = false
        self:SetScript("OnUpdate", nil)
        if onAngleChanged then onAngleChanged(self._angle) end
    end)
    btn:SetScript("OnHide", function(self)
        self:SetScript("OnUpdate", nil)
        if self._isDragging then
            self._isDragging = false
            if onAngleChanged then onAngleChanged(self._angle) end
        end
    end)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(btn, function(self)
            self._fsBg:SetColorTexture(T.SURFACE.CANVAS[1], T.SURFACE.CANVAS[2], T.SURFACE.CANVAS[3], 0.94)
            self._glyph:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
        end)
    end

    btn:SetAngle(btn._angle)
    return btn
end

-- 14. MakeDraggable (Zero-Taint screen-clamped drag + 4px-snapped ProfileStore layout persistence)
function Widgets.MakeDraggable(frame, layoutKey, defaultAnchor)
    if not frame then return frame end
    if type(frame.SetClampedToScreen) == "function" then frame:SetClampedToScreen(true) end
    if type(frame.SetMovable) == "function" then frame:SetMovable(true) end
    if type(frame.EnableMouse) == "function" then frame:EnableMouse(true) end
    if type(frame.RegisterForDrag) == "function" then frame:RegisterForDrag("LeftButton") end

    if layoutKey and ns.Api and ns.Api.ProfileStore then
        local saved = ns.Api.ProfileStore:GetLayout(layoutKey)
        local a = (type(saved) == "table" and type(saved.point) == "string") and saved or defaultAnchor
        if type(a) == "table" and type(a.point) == "string" then
            frame:ClearAllPoints()
            frame:SetPoint(a.point, _G.UIParent, a.relPoint or a.point, a.x or 0, a.y or 0)
        end
    end

    frame:SetScript("OnDragStart", function(self)
        self._fsIsDragging = true
        if type(self.StartMoving) == "function" then
            self:StartMoving()
        end
    end)
    local function finishDrag(self)
        self._fsIsDragging = false
        if type(self.StopMovingOrSizing) == "function" then
            self:StopMovingOrSizing()
        end
        if layoutKey and ns.Api and ns.Api.ProfileStore and type(self.GetPoint) == "function" then
            local p, _, rp, x, y = self:GetPoint(1)
            if p then
                local sx = math_floor(((x or 0) / 4) + 0.5) * 4
                local sy = math_floor(((y or 0) / 4) + 0.5) * 4
                self:ClearAllPoints()
                self:SetPoint(p, _G.UIParent, rp or p, sx, sy)
                ns.Api.ProfileStore:SetLayout(layoutKey, {
                    point = p,
                    relPoint = rp or p,
                    x = sx,
                    y = sy,
                })
            end
        end
    end
    frame:SetScript("OnDragStop", finishDrag)
    if type(frame.HookScript) == "function" then
        pcall(frame.HookScript, frame, "OnHide", function(self)
            if self._fsIsDragging then
                finishDrag(self)
            elseif type(self.StopMovingOrSizing) == "function" then
                pcall(self.StopMovingOrSizing, self)
            end
        end)
    end
    frame._fsDraggableKey = layoutKey
    return frame
end

-- 15. MapPin (Borderless, zero-chrome WorldMap symbol pin with subtle hover halo & cluster count badge)
function Widgets.MapPin(parent, size, onClick, tooltipText)
    local btn = CreateFrame("Button", nil, parent)
    local sz = (type(size) == "number" and size > 0) and size or 16
    btn:SetSize(sz, sz)
    btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    btn._tooltipText = tooltipText

    local glow = btn:CreateTexture(nil, "BACKGROUND", nil, -1)
    glow:SetPoint("TOPLEFT", btn, "TOPLEFT", -3, 3)
    glow:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 3, -3)
    if type(glow.SetTexture) == "function" then
        pcall(glow.SetTexture, glow, "Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
    end
    if type(glow.SetBlendMode) == "function" then
        pcall(glow.SetBlendMode, glow, "ADD")
    end
    glow:SetAlpha(0)
    btn._glow = glow

    local tex = btn:CreateTexture(nil, "ARTWORK", nil, 1)
    tex:SetAllPoints(btn)
    btn._tex = tex

    local badgeBg = btn:CreateTexture(nil, "OVERLAY", nil, 1)
    badgeBg:SetSize(13, 11)
    badgeBg:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 4, -3)
    badgeBg:SetColorTexture(0.06, 0.05, 0.04, 0.88)
    badgeBg:Hide()
    btn._badgeBg = badgeBg

    local badge = Widgets.Label(btn, "", "small", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false, outline = "OUTLINE", fontSize = 9 })
    badge:SetPoint("CENTER", badgeBg, "CENTER", 0, 0)
    badge:Hide()
    btn._badge = badge

    btn._baseAlpha = 1.0
    btn._hovered = false

    function btn:Configure(iconPath, pinSize, alpha, trim, clusterCount)
        local s = (type(pinSize) == "number" and pinSize > 0) and pinSize or 16
        local a = (type(alpha) == "number") and alpha or 1.0
        self._baseAlpha = a
        self:SetSize(s, s)
        self:SetAlpha(self._hovered and 1.0 or a)
        if self._tex and type(self._tex.SetTexture) == "function" then
            pcall(self._tex.SetTexture, self._tex, iconPath)
            if type(self._tex.SetTexCoord) == "function" then
                if trim == false then
                    pcall(self._tex.SetTexCoord, self._tex, 0, 1, 0, 1)
                else
                    pcall(self._tex.SetTexCoord, self._tex, 0.08, 0.92, 0.08, 0.92)
                end
            end
        end
        if type(clusterCount) == "number" and clusterCount > 1 then
            local badgeTxt = (clusterCount > 99) and "99+" or tostring(clusterCount)
            self._badge:SetText(badgeTxt)
            self._badgeBg:SetWidth((clusterCount >= 10) and 18 or 13)
            self._badgeBg:Show()
            self._badge:Show()
        else
            self._badgeBg:Hide()
            self._badge:Hide()
        end
    end

    -- Compatibility shims for legacy pin callers/tests
    function btn:SetLabel(_) end
    function btn:SetActive(_) end

    btn:SetScript("OnHide", function(self)
        self._hovered = false
        if self._glow then self._glow:SetAlpha(0) end
        self:SetAlpha(self._baseAlpha or 1.0)
    end)

    btn:SetScript("OnEnter", function(self)
        self._hovered = true
        if self._glow then self._glow:SetAlpha(0.55) end
        self:SetAlpha(1.0)
        if self._tooltipText and _G.GameTooltip then
            _G.GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            local txt = tostring(self._tooltipText)
            local first = true
            for line in string.gmatch(txt .. "\n", "(.-)\n") do
                if line ~= "" then
                    if first then
                        _G.GameTooltip:SetText(line, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
                        first = false
                    else
                        _G.GameTooltip:AddLine(line, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], true)
                    end
                end
            end
            _G.GameTooltip:Show()
        end
    end)
    btn:SetScript("OnLeave", function(self)
        self._hovered = false
        if self._glow then self._glow:SetAlpha(0) end
        self:SetAlpha(self._baseAlpha or 1.0)
        if _G.GameTooltip then _G.GameTooltip:Hide() end
    end)
    btn:SetScript("OnClick", function(self, mouseBtn)
        if onClick then onClick(self, mouseBtn) end
    end)
    return btn
end
