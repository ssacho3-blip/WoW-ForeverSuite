-- Module: Secure/PartyUnitButtonFactory.lua
-- Responsibility: UIParent-direct 5-slot SecureUnitButtonTemplate pool for Cell/IRF3-style Party Grid HUD.
--                 Uses native WoW StatusBar for HP & Power (12.1 Secret-Value native C++ animation),
--                 high-level non-interactive overlay layer for crisp OUTLINE + drop-shadow typography
--                 (zero overlap between Name/HP% and Alert/Corners), Left-click target, Right-click menu,
--                 _G.ClickCastFrames compatibility, and CombatQueue-routed protected layout mutations.
-- Layer: Secure (CreateFrame with SecureUnitButtonTemplate MUST parent to _G.UIParent; SetPoint relativeTo MUST be _G.UIParent or proven child->parent).
local _, ns = ...
ns.Secure = ns.Secure or {}

local type = type
local pcall = pcall
local tostring = tostring
local math_floor = math.floor
local math_max = math.max

local MAX_SLOTS = 5
local CORNER_SLOTS = 3
local CORNER_SIZE = 14
local BAR_TEX = "Interface\\Buttons\\WHITE8x8"

local PartyUnitButtonFactory = {
    buttons = {},
    unitWatchActive = {},
    scale = 1.0,
    lastLayout = nil,
}
ns.Secure.PartyUnitButtonFactory = PartyUnitButtonFactory

local function TruncateUtf8(str, maxChars)
    local s = tostring(str or "")
    local limit = maxChars or 8
    if #s <= limit then return s end
    local i, count, len = 1, 0, #s
    while i <= len and count < limit do
        local b = string.byte(s, i)
        local step = 1
        if b >= 240 then step = 4
        elseif b >= 224 then step = 3
        elseif b >= 192 then step = 2
        end
        if (i + step - 1) > len then
            break
        end
        i = i + step
        count = count + 1
    end
    return string.sub(s, 1, i - 1)
end

local function StyleCrispFont(fs, sizeHint)
    if type(fs) ~= "table" then return end
    if type(fs.GetFont) == "function" and type(fs.SetFont) == "function" then
        local ok, path, sz = pcall(fs.GetFont, fs)
        if ok and type(path) == "string" and path ~= "" then
            pcall(fs.SetFont, fs, path, sizeHint or sz or 11, "OUTLINE")
        end
    end
    if type(fs.SetShadowColor) == "function" then
        pcall(fs.SetShadowColor, fs, 0, 0, 0, 0.95)
    end
    if type(fs.SetShadowOffset) == "function" then
        pcall(fs.SetShadowOffset, fs, 1, -1)
    end
end

local function BuildEdges(layer)
    local top = layer:CreateTexture(nil, "OVERLAY", nil, 5)
    top:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", layer, "TOPRIGHT", 0, 0)
    top:SetHeight(1)
    top:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local bottom = layer:CreateTexture(nil, "OVERLAY", nil, 5)
    bottom:SetPoint("BOTTOMLEFT", layer, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(1)
    bottom:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local left = layer:CreateTexture(nil, "OVERLAY", nil, 5)
    left:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, -1)
    left:SetPoint("BOTTOMLEFT", layer, "BOTTOMLEFT", 0, 1)
    left:SetWidth(1)
    left:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local right = layer:CreateTexture(nil, "OVERLAY", nil, 5)
    right:SetPoint("TOPRIGHT", layer, "TOPRIGHT", 0, -1)
    right:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 1)
    right:SetWidth(1)
    right:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    return { top = top, bottom = bottom, left = left, right = right }
end

local function SetEdgesColor(edges, col, thick)
    if type(edges) ~= "table" or type(col) ~= "table" then return end
    local r, g, b, a = col[1] or 0.08, col[2] or 0.09, col[3] or 0.12, col[4] or 0.96
    local px = thick or 1
    edges.top:SetHeight(px)
    edges.bottom:SetHeight(px)
    edges.left:SetWidth(px)
    edges.right:SetWidth(px)
    edges.top:SetColorTexture(r, g, b, a)
    edges.bottom:SetColorTexture(r, g, b, a)
    edges.left:SetColorTexture(r, g, b, a)
    edges.right:SetColorTexture(r, g, b, a)
end

function PartyUnitButtonFactory:EnsureButtons()
    if #self.buttons == MAX_SLOTS then
        return self.buttons
    end
    local slots = (ns.Domain and ns.Domain.PartyGridModel and ns.Domain.PartyGridModel.SLOTS)
        or { "player", "party1", "party2", "party3", "party4" }
    local fontBody = (_G.FS_Font_Body ~= nil) and "FS_Font_Body" or "GameFontNormalSmall"
    local fontSmall = (_G.FS_Font_Small ~= nil) and "FS_Font_Small" or "GameFontNormalSmall"

    for i = 1, MAX_SLOTS do
        local unitToken = slots[i]
        local name = "ForeverSuiteV613PartyUnit" .. tostring(i)
        local btn = CreateFrame("Button", name, _G.UIParent, "SecureUnitButtonTemplate")
        btn:SetSize(160, 48)
        btn:SetFrameStrata("LOW")
        btn:SetClampedToScreen(true)
        btn:RegisterForClicks("AnyUp")
        btn:SetAttribute("unit", unitToken)
        btn:SetAttribute("*type1", "target")
        btn:SetAttribute("*type2", "togglemenu")
        btn._unitToken = unitToken
        btn._slotIndex = i
        btn._cellWidth = 160
        btn._cellHeight = 48

        -- Register for Blizzard Click-Casting / Clique compatibility
        if type(_G.ClickCastFrames) ~= "table" then
            _G.ClickCastFrames = {}
        end
        _G.ClickCastFrames[btn] = true

        -- Dark obsidian card background (missing-health track)
        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(btn)
        bg:SetColorTexture(0.06, 0.07, 0.09, 0.94)
        btn._bg = bg

        -- Native StatusBar for Health (handles WoW 12.1 Secret Values natively in C++)
        local hpBar = CreateFrame("StatusBar", nil, btn)
        hpBar:SetPoint("TOPLEFT", 1, -1)
        hpBar:SetPoint("BOTTOMRIGHT", -1, 7)
        if type(hpBar.SetStatusBarTexture) == "function" then
            pcall(hpBar.SetStatusBarTexture, hpBar, BAR_TEX)
        end
        if type(hpBar.SetMinMaxValues) == "function" then
            pcall(hpBar.SetMinMaxValues, hpBar, 0, 1)
        end
        if type(hpBar.SetValue) == "function" then
            pcall(hpBar.SetValue, hpBar, 1)
        end
        if type(hpBar.SetStatusBarColor) == "function" then
            pcall(hpBar.SetStatusBarColor, hpBar, 0.32, 0.54, 0.78, 0.92)
        end
        if type(hpBar.EnableMouse) == "function" then
            hpBar:EnableMouse(false)
        end
        btn._hpBar = hpBar

        -- Power bar track + native StatusBar (5px bottom strip)
        local pwrBg = btn:CreateTexture(nil, "BACKGROUND", nil, 1)
        pwrBg:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 1)
        pwrBg:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
        pwrBg:SetHeight(5)
        pwrBg:SetColorTexture(0.03, 0.04, 0.06, 0.96)
        btn._pwrBg = pwrBg

        local pwrBar = CreateFrame("StatusBar", nil, btn)
        pwrBar:SetPoint("BOTTOMLEFT", 1, 1)
        pwrBar:SetPoint("BOTTOMRIGHT", -1, 1)
        pwrBar:SetHeight(5)
        if type(pwrBar.SetStatusBarTexture) == "function" then
            pcall(pwrBar.SetStatusBarTexture, pwrBar, BAR_TEX)
        end
        if type(pwrBar.SetMinMaxValues) == "function" then
            pcall(pwrBar.SetMinMaxValues, pwrBar, 0, 1)
        end
        if type(pwrBar.SetValue) == "function" then
            pcall(pwrBar.SetValue, pwrBar, 1)
        end
        if type(pwrBar.SetStatusBarColor) == "function" then
            pcall(pwrBar.SetStatusBarColor, pwrBar, 0.16, 0.52, 0.96, 0.96)
        end
        if type(pwrBar.EnableMouse) == "function" then
            pwrBar:EnableMouse(false)
        end
        btn._pwrBar = pwrBar

        -- Dedicated high-level overlay frame so typography, scrim, borders & corner icons ALWAYS render above StatusBars
        local textLayer = CreateFrame("Frame", nil, btn)
        textLayer:SetAllPoints(btn)
        if type(btn.GetFrameLevel) == "function" and type(textLayer.SetFrameLevel) == "function" then
            pcall(textLayer.SetFrameLevel, textLayer, (btn:GetFrameLevel() or 1) + 4)
        end
        if type(textLayer.EnableMouse) == "function" then
            textLayer:EnableMouse(false)
        end
        btn._textLayer = textLayer

        -- Subtle top gloss + dark legibility veil over bright class bars (Priest white / Rogue yellow / Paladin pink)
        local sheen = textLayer:CreateTexture(nil, "BACKGROUND")
        sheen:SetPoint("TOPLEFT", textLayer, "TOPLEFT", 1, -1)
        sheen:SetPoint("TOPRIGHT", textLayer, "TOPRIGHT", -1, -1)
        sheen:SetHeight(1)
        sheen:SetColorTexture(1.0, 1.0, 1.0, 0.18)

        local legibilityScrim = textLayer:CreateTexture(nil, "BACKGROUND", nil, 1)
        legibilityScrim:SetPoint("TOPLEFT", textLayer, "TOPLEFT", 1, -1)
        legibilityScrim:SetPoint("BOTTOMRIGHT", textLayer, "BOTTOMRIGHT", -1, 7)
        legibilityScrim:SetColorTexture(0.0, 0.0, 0.0, 0.28)

        -- 1px separator above power bar
        local sep = textLayer:CreateTexture(nil, "ARTWORK")
        sep:SetPoint("BOTTOMLEFT", textLayer, "BOTTOMLEFT", 1, 6)
        sep:SetPoint("BOTTOMRIGHT", textLayer, "BOTTOMRIGHT", -1, 6)
        sep:SetHeight(1)
        sep:SetColorTexture(0.02, 0.02, 0.03, 0.96)

        -- Hover highlight veil (on btn so native Button HIGHLIGHT triggers)
        local hover = btn:CreateTexture(nil, "HIGHLIGHT")
        hover:SetAllPoints(btn)
        hover:SetColorTexture(1.0, 1.0, 1.0, 0.12)
        btn._hover = hover

        -- 1px / 2px priority border edges
        btn._edges = BuildEdges(textLayer)

        -- TOP ROW: Role badge (left) + Name (strictly clipped before statusLbl) + HP%/Status (right)
        local roleLbl = textLayer:CreateFontString(nil, "OVERLAY", fontSmall)
        roleLbl:SetPoint("TOPLEFT", textLayer, "TOPLEFT", 6, -5)
        roleLbl:SetWidth(14)
        StyleCrispFont(roleLbl, 11)
        roleLbl:SetText("")
        btn._roleLbl = roleLbl

        local statusLbl = textLayer:CreateFontString(nil, "OVERLAY", fontSmall)
        statusLbl:SetPoint("TOPRIGHT", textLayer, "TOPRIGHT", -6, -5)
        statusLbl:SetWidth(44)
        if type(statusLbl.SetJustifyH) == "function" then
            pcall(statusLbl.SetJustifyH, statusLbl, "RIGHT")
        end
        if type(statusLbl.SetWordWrap) == "function" then
            pcall(statusLbl.SetWordWrap, statusLbl, false)
        end
        StyleCrispFont(statusLbl, 11)
        statusLbl:SetText("100%")
        statusLbl:SetTextColor(1.0, 1.0, 1.0, 1)
        btn._statusLbl = statusLbl

        local nameLbl = textLayer:CreateFontString(nil, "OVERLAY", fontBody)
        nameLbl:SetPoint("TOPLEFT", textLayer, "TOPLEFT", 21, -5)
        nameLbl:SetPoint("TOPRIGHT", textLayer, "TOPRIGHT", -52, -5)
        if type(nameLbl.SetJustifyH) == "function" then
            pcall(nameLbl.SetJustifyH, nameLbl, "LEFT")
        end
        if type(nameLbl.SetWordWrap) == "function" then
            pcall(nameLbl.SetWordWrap, nameLbl, false)
        end
        StyleCrispFont(nameLbl, 12)
        nameLbl:SetText(unitToken)
        nameLbl:SetTextColor(1.0, 1.0, 1.0, 1)
        btn._nameLbl = nameLbl

        -- BOTTOM ROW: Unified alert / ready badge (left, strictly clear of corners) + 3 corner HoT icons (right)
        local alertLbl = textLayer:CreateFontString(nil, "OVERLAY", fontSmall)
        alertLbl:SetPoint("BOTTOMLEFT", textLayer, "BOTTOMLEFT", 6, 9)
        alertLbl:SetPoint("BOTTOMRIGHT", textLayer, "BOTTOMRIGHT", -56, 9)
        if type(alertLbl.SetJustifyH) == "function" then
            pcall(alertLbl.SetJustifyH, alertLbl, "LEFT")
        end
        if type(alertLbl.SetWordWrap) == "function" then
            pcall(alertLbl.SetWordWrap, alertLbl, false)
        end
        StyleCrispFont(alertLbl, 10)
        alertLbl:SetText("")
        btn._alertLbl = alertLbl

        local corners = {}
        for cIdx = 1, CORNER_SLOTS do
            local tex = textLayer:CreateTexture(nil, "OVERLAY", nil, 3)
            tex:SetSize(CORNER_SIZE, CORNER_SIZE)
            tex:SetPoint("BOTTOMRIGHT", textLayer, "BOTTOMRIGHT", -5 - (cIdx - 1) * (CORNER_SIZE + 2), 9)
            if type(tex.SetTexCoord) == "function" then
                pcall(tex.SetTexCoord, tex, 0.08, 0.92, 0.08, 0.92)
            end
            tex:Hide()
            corners[cIdx] = tex
        end
        btn._corners = corners

        -- Legacy field compatibility for unit tests
        btn._hpFill = hpBar
        btn._pwrFill = pwrBar
        btn._rcLbl = alertLbl

        -- Safe read-only Unit Tooltip on hover
        btn:SetScript("OnEnter", function(self)
            if _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
                local u = self:GetAttribute("unit") or self._unitToken
                if type(u) == "string" and u ~= "" then
                    pcall(function()
                        _G.GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
                        if type(_G.GameTooltip.SetUnit) == "function" then
                            _G.GameTooltip:SetUnit(u)
                        end
                        _G.GameTooltip:Show()
                    end)
                end
            end
        end)
        btn:SetScript("OnLeave", function()
            if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
                pcall(_G.GameTooltip.Hide, _G.GameTooltip)
            end
        end)

        btn:Hide()
        self.buttons[i] = btn
        self.unitWatchActive[i] = false
    end

    return self.buttons
end

local function SetUnitWatchSafe(btn, slotIdx, enable)
    if enable then
        if not PartyUnitButtonFactory.unitWatchActive[slotIdx] then
            if type(_G.RegisterUnitWatch) == "function" then
                pcall(_G.RegisterUnitWatch, btn)
            end
            PartyUnitButtonFactory.unitWatchActive[slotIdx] = true
        end
    else
        if PartyUnitButtonFactory.unitWatchActive[slotIdx] then
            if type(_G.UnregisterUnitWatch) == "function" then
                pcall(_G.UnregisterUnitWatch, btn)
            end
            PartyUnitButtonFactory.unitWatchActive[slotIdx] = false
        end
    end
end

-- Protected layout & visibility application (always routes via CombatQueue:RunOrDefer).
-- opts = { anchor = { point, relPoint, x, y }, geometry = ComputeGridGeometry(...), mode = "hidden"|"group"|"preview", scale = number }
function PartyUnitButtonFactory:ApplyLayout(opts)
    self.lastLayout = opts
    return ns.Secure.CombatQueue:RunOrDefer("secure:partyGridLayout", function()
        local cfg = PartyUnitButtonFactory.lastLayout
        if type(cfg) ~= "table" then
            return
        end
        local buttons = PartyUnitButtonFactory:EnsureButtons()
        local geo = cfg.geometry
        local anc = cfg.anchor or { point = "TOPLEFT", relPoint = "TOPLEFT", x = 24, y = -215 }
        local sc = (type(cfg.scale) == "number" and cfg.scale >= 0.50 and cfg.scale <= 1.80) and cfg.scale or 1.0
        PartyUnitButtonFactory.scale = sc
        local mode = cfg.mode or "hidden"

        for i = 1, MAX_SLOTS do
            local btn = buttons[i]
            local slot = geo and geo.slots and geo.slots[i]
            if btn and slot then
                btn:SetSize(slot.w, slot.h)
                if type(btn.SetScale) == "function" then
                    pcall(btn.SetScale, btn, sc)
                end
                btn:ClearAllPoints()
                btn:SetPoint(anc.point or "TOPLEFT", _G.UIParent, anc.relPoint or "TOPLEFT", (anc.x or 24) + slot.dx, (anc.y or -215) + slot.dy)
                btn._cellWidth = slot.w
                btn._cellHeight = slot.h

                if mode == "preview" then
                    SetUnitWatchSafe(btn, i, false)
                    btn:Show()
                elseif mode == "group" then
                    if type(cfg.slotExists) == "table" and cfg.slotExists[i] ~= true then
                        SetUnitWatchSafe(btn, i, true)
                        btn:Hide()
                    else
                        SetUnitWatchSafe(btn, i, true)
                        btn:Show()
                    end
                else
                    SetUnitWatchSafe(btn, i, false)
                    btn:Hide()
                end
            end
        end
    end)
end

-- Non-protected visual update: 100% safe to call during combat!
-- liveRaw (optional) = { hpCur, hpMax, powerCur, powerMax } passed directly to C++ StatusBar for 12.1 Secret-Value support.
function PartyUnitButtonFactory:RenderSlotVisual(slotIdx, visual, liveRaw)
    local btn = self.buttons[slotIdx]
    if not btn or type(visual) ~= "table" then
        return false
    end
    if visual.visible == false then
        return false
    end

    local cellW = btn._cellWidth or 160

    -- Health bar (native C++ StatusBar supports 12.1 Secret values when liveRaw is provided!)
    local hpBar = btn._hpBar
    local hc = visual.hpColor or { 0.32, 0.54, 0.78 }
    if hpBar then
        if type(hpBar.SetStatusBarColor) == "function" then
            pcall(hpBar.SetStatusBarColor, hpBar, hc[1], hc[2], hc[3], 0.92)
        end
        local appliedRawHp = false
        if type(liveRaw) == "table" and liveRaw.hpCur ~= nil and liveRaw.hpMax ~= nil
            and visual.statusKind ~= "dead" and visual.statusKind ~= "ghost" and visual.statusKind ~= "offline"
            and type(hpBar.SetMinMaxValues) == "function" and type(hpBar.SetValue) == "function"
        then
            local ok1 = pcall(hpBar.SetMinMaxValues, hpBar, 0, liveRaw.hpMax)
            local ok2 = ok1 and pcall(hpBar.SetValue, hpBar, liveRaw.hpCur)
            appliedRawHp = ok2 == true
        end
        if not appliedRawHp then
            if type(hpBar.SetMinMaxValues) == "function" then pcall(hpBar.SetMinMaxValues, hpBar, 0, 1) end
            if type(hpBar.SetValue) == "function" then pcall(hpBar.SetValue, hpBar, visual.hpRatio or 0) end
        end
    end

    -- Power bar (native C++ StatusBar supports 12.1 Secret values!)
    local pwrBar = btn._pwrBar
    local pc = visual.powerColor or { 0.16, 0.52, 0.96 }
    if pwrBar then
        if type(pwrBar.SetStatusBarColor) == "function" then
            pcall(pwrBar.SetStatusBarColor, pwrBar, pc[1], pc[2], pc[3], 0.96)
        end
        local appliedRawPwr = false
        if type(liveRaw) == "table" and liveRaw.powerCur ~= nil and liveRaw.powerMax ~= nil
            and visual.statusKind ~= "dead" and visual.statusKind ~= "ghost" and visual.statusKind ~= "offline"
            and type(pwrBar.SetMinMaxValues) == "function" and type(pwrBar.SetValue) == "function"
        then
            local ok1 = pcall(pwrBar.SetMinMaxValues, pwrBar, 0, liveRaw.powerMax)
            local ok2 = ok1 and pcall(pwrBar.SetValue, pwrBar, liveRaw.powerCur)
            appliedRawPwr = ok2 == true
        end
        if not appliedRawPwr then
            if type(pwrBar.SetMinMaxValues) == "function" then pcall(pwrBar.SetMinMaxValues, pwrBar, 0, 1) end
            if type(pwrBar.SetValue) == "function" then pcall(pwrBar.SetValue, pwrBar, visual.powerRatio or 0) end
        end
    end

    -- Role + Leader + Name (strictly anchored clear of statusLbl)
    local roleTxt = ""
    if visual.isLeader then
        roleTxt = "★"
    elseif visual.roleTag then
        roleTxt = visual.roleTag
    end
    btn._roleLbl:SetText(roleTxt)
    if visual.isLeader then
        btn._roleLbl:SetTextColor(1.0, 0.88, 0.34, 1)
    elseif type(visual.roleColor) == "table" then
        btn._roleLbl:SetTextColor(visual.roleColor[1], visual.roleColor[2], visual.roleColor[3], 1)
    else
        btn._roleLbl:SetTextColor(0.92, 0.94, 0.98, 1)
    end

    local maxChars = (cellW >= 150) and 8 or 5
    btn._nameLbl:SetText(TruncateUtf8(visual.name, maxChars))

    -- Status / HP%
    btn._statusLbl:SetText(visual.statusText or "")
    if visual.statusKind == "dead" or visual.statusKind == "ghost" or visual.statusKind == "low_hp" then
        btn._statusLbl:SetTextColor(1.0, 0.44, 0.44, 1)
    elseif visual.statusKind == "offline" then
        btn._statusLbl:SetTextColor(0.72, 0.76, 0.84, 1)
    elseif visual.statusKind == "rez" then
        btn._statusLbl:SetTextColor(0.46, 0.98, 0.64, 1)
    else
        btn._statusLbl:SetTextColor(1.0, 1.0, 1.0, 1)
    end

    -- Unified bottom-left badge (Dispel > Missing Buff > Low Mana > Ready Check) — zero overlap!
    if visual.dispel then
        btn._alertLbl:SetText("해제:" .. tostring(visual.dispel.label or visual.dispel.type))
        local dc = visual.dispel.color or { 0.40, 0.80, 1.0 }
        btn._alertLbl:SetTextColor(dc[1], dc[2], dc[3], 1)
    elseif visual.missingBuff then
        btn._alertLbl:SetText(tostring(visual.missingBuff.label or "버프") .. "X")
        btn._alertLbl:SetTextColor(1.0, 0.64, 0.56, 1)
    elseif visual.lowMana then
        btn._alertLbl:SetText("마나부족")
        btn._alertLbl:SetTextColor(0.48, 0.78, 1.0, 1)
    elseif visual.readyMark then
        btn._alertLbl:SetText("준비:" .. tostring(visual.readyMark.text or ""))
        local rc = visual.readyMark.color or { 0.9, 0.9, 0.9 }
        btn._alertLbl:SetTextColor(rc[1], rc[2], rc[3], 1)
    else
        btn._alertLbl:SetText("")
    end

    -- Corner HoTs / Defensives (max 3, bottom-right clear of alertLbl)
    local ca = visual.cornerAuras or {}
    for cIdx = 1, CORNER_SLOTS do
        local tex = btn._corners[cIdx]
        local aura = ca[cIdx]
        if tex and aura and aura.icon then
            pcall(tex.SetTexture, tex, aura.icon)
            tex:Show()
        elseif tex then
            tex:Hide()
        end
    end

    -- Priority border (2px for dispel/aggro/low_hp, 1px for target/default)
    local thick = (visual.borderKind == "dispel" or visual.borderKind == "aggro" or visual.borderKind == "low_hp") and 2 or 1
    SetEdgesColor(btn._edges, visual.borderColor, thick)

    -- Range / Dead / Offline opacity
    if type(btn.SetAlpha) == "function" then
        pcall(btn.SetAlpha, btn, visual.alpha or 1.0)
    end
    return true
end
