-- Module: Secure/PartyUnitButtonFactory.lua
-- Responsibility: UIParent-direct 5-slot SecureUnitButtonTemplate pool for Cell/IRF3-style Party Grid HUD.
--                 Left-click targets unit, right-click opens unit menu, registered in _G.ClickCastFrames.
--                 All protected layout / Show / Hide / RegisterUnitWatch mutations route through CombatQueue;
--                 in-combat visual updates touch ONLY non-protected textures & FontStrings (Zero-Taint).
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
local CORNER_SIZE = 13

local PartyUnitButtonFactory = {
    buttons = {},
    unitWatchActive = {},
    scale = 1.0,
    lastLayout = nil,
}
ns.Secure.PartyUnitButtonFactory = PartyUnitButtonFactory

local function TruncateUtf8(str, maxChars)
    local s = tostring(str or "")
    local limit = maxChars or 7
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

local function BuildEdges(btn)
    local top = btn:CreateTexture(nil, "OVERLAY")
    top:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0)
    top:SetHeight(1)
    top:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local bottom = btn:CreateTexture(nil, "OVERLAY")
    bottom:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(1)
    bottom:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local left = btn:CreateTexture(nil, "OVERLAY")
    left:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, -1)
    left:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 1)
    left:SetWidth(1)
    left:SetColorTexture(0.08, 0.09, 0.12, 0.96)

    local right = btn:CreateTexture(nil, "OVERLAY")
    right:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, -1)
    right:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 1)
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
        btn:SetSize(128, 46)
        btn:SetFrameStrata("LOW")
        btn:SetClampedToScreen(true)
        btn:RegisterForClicks("AnyUp")
        btn:SetAttribute("unit", unitToken)
        btn:SetAttribute("*type1", "target")
        btn:SetAttribute("*type2", "togglemenu")
        btn._unitToken = unitToken
        btn._slotIndex = i

        -- Register for Blizzard Click-Casting / Clique compatibility
        if type(_G.ClickCastFrames) ~= "table" then
            _G.ClickCastFrames = {}
        end
        _G.ClickCastFrames[btn] = true

        -- Dark obsidian card background (shows as missing-health track)
        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(btn)
        bg:SetColorTexture(0.06, 0.07, 0.09, 0.94)
        btn._bg = bg

        -- Health bar fill (left-anchored, width updated from ratio)
        local hpFill = btn:CreateTexture(nil, "ARTWORK")
        hpFill:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
        hpFill:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 7)
        hpFill:SetWidth(126)
        hpFill:SetColorTexture(0.32, 0.54, 0.78, 0.92)
        btn._hpFill = hpFill

        -- Subtle top gloss sheen on health bar (Cell/IRF3 crisp feel)
        local sheen = btn:CreateTexture(nil, "ARTWORK", nil, 1)
        sheen:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
        sheen:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -1, -1)
        sheen:SetHeight(1)
        sheen:SetColorTexture(1.0, 1.0, 1.0, 0.16)
        btn._sheen = sheen

        -- 1px separator above power bar
        local sep = btn:CreateTexture(nil, "ARTWORK", nil, 2)
        sep:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 6)
        sep:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 6)
        sep:SetHeight(1)
        sep:SetColorTexture(0.02, 0.02, 0.03, 0.95)
        btn._sep = sep

        -- Power bar track + fill (5px bottom strip)
        local pwrBg = btn:CreateTexture(nil, "BACKGROUND", nil, 1)
        pwrBg:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 1)
        pwrBg:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
        pwrBg:SetHeight(5)
        pwrBg:SetColorTexture(0.03, 0.04, 0.06, 0.96)
        btn._pwrBg = pwrBg

        local pwrFill = btn:CreateTexture(nil, "ARTWORK", nil, 1)
        pwrFill:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 1)
        pwrFill:SetHeight(5)
        pwrFill:SetWidth(126)
        pwrFill:SetColorTexture(0.16, 0.52, 0.96, 0.95)
        btn._pwrFill = pwrFill

        -- Hover highlight veil
        local hover = btn:CreateTexture(nil, "HIGHLIGHT")
        hover:SetAllPoints(btn)
        hover:SetColorTexture(1.0, 1.0, 1.0, 0.10)
        btn._hover = hover

        -- 1px / 2px priority border edges
        btn._edges = BuildEdges(btn)

        -- Role badge + Name (top-left)
        local roleLbl = btn:CreateFontString(nil, "OVERLAY", fontSmall)
        roleLbl:SetPoint("TOPLEFT", btn, "TOPLEFT", 5, -5)
        roleLbl:SetText("")
        btn._roleLbl = roleLbl

        local nameLbl = btn:CreateFontString(nil, "OVERLAY", fontBody)
        nameLbl:SetPoint("TOPLEFT", btn, "TOPLEFT", 20, -4)
        nameLbl:SetWidth(68)
        if type(nameLbl.SetJustifyH) == "function" then
            pcall(nameLbl.SetJustifyH, nameLbl, "LEFT")
        end
        if type(nameLbl.SetWordWrap) == "function" then
            pcall(nameLbl.SetWordWrap, nameLbl, false)
        end
        nameLbl:SetText(unitToken)
        nameLbl:SetTextColor(0.98, 0.98, 1.0, 1)
        btn._nameLbl = nameLbl

        -- HP% or Status tag (top-right)
        local statusLbl = btn:CreateFontString(nil, "OVERLAY", fontSmall)
        statusLbl:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -5, -5)
        statusLbl:SetWidth(44)
        if type(statusLbl.SetJustifyH) == "function" then
            pcall(statusLbl.SetJustifyH, statusLbl, "RIGHT")
        end
        if type(statusLbl.SetWordWrap) == "function" then
            pcall(statusLbl.SetWordWrap, statusLbl, false)
        end
        statusLbl:SetText("100%")
        statusLbl:SetTextColor(0.96, 0.97, 1.0, 1)
        btn._statusLbl = statusLbl

        -- Bottom-left micro alert badge (Dispel / Missing Buff / Low Mana)
        local alertLbl = btn:CreateFontString(nil, "OVERLAY", fontSmall)
        alertLbl:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 5, 9)
        alertLbl:SetWidth(72)
        if type(alertLbl.SetJustifyH) == "function" then
            pcall(alertLbl.SetJustifyH, alertLbl, "LEFT")
        end
        if type(alertLbl.SetWordWrap) == "function" then
            pcall(alertLbl.SetWordWrap, alertLbl, false)
        end
        alertLbl:SetText("")
        btn._alertLbl = alertLbl

        -- Ready check badge (center-top subtle tag)
        local rcLbl = btn:CreateFontString(nil, "OVERLAY", fontSmall)
        rcLbl:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -5, 22)
        rcLbl:SetText("")
        btn._rcLbl = rcLbl

        -- Corner HoT / Shield / Defensive micro icons (max 3, bottom-right above power bar)
        local corners = {}
        for cIdx = 1, CORNER_SLOTS do
            local tex = btn:CreateTexture(nil, "OVERLAY", nil, 2)
            tex:SetSize(CORNER_SIZE, CORNER_SIZE)
            tex:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -4 - (cIdx - 1) * (CORNER_SIZE + 2), 9)
            if type(tex.SetTexCoord) == "function" then
                pcall(tex.SetTexCoord, tex, 0.08, 0.92, 0.08, 0.92)
            end
            tex:Hide()
            corners[cIdx] = tex
        end
        btn._corners = corners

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
        local anc = cfg.anchor or { point = "TOPLEFT", relPoint = "TOPLEFT", x = 24, y = -134 }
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
                btn:SetPoint(anc.point or "TOPLEFT", _G.UIParent, anc.relPoint or "TOPLEFT", (anc.x or 24) + slot.dx, (anc.y or -134) + slot.dy)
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
function PartyUnitButtonFactory:RenderSlotVisual(slotIdx, visual)
    local btn = self.buttons[slotIdx]
    if not btn or type(visual) ~= "table" then
        return false
    end
    if visual.visible == false then
        return false
    end

    local cellW = btn._cellWidth or 128
    local innerW = math_max(4, cellW - 2)

    -- Health fill
    local hpW = math_floor(innerW * (visual.hpRatio or 0) + 0.5)
    if hpW < 1 then
        btn._hpFill:Hide()
    else
        btn._hpFill:SetWidth(hpW)
        local hc = visual.hpColor or { 0.32, 0.54, 0.78 }
        btn._hpFill:SetColorTexture(hc[1], hc[2], hc[3], 0.90)
        btn._hpFill:Show()
    end

    -- Power fill
    local pwrW = math_floor(innerW * (visual.powerRatio or 0) + 0.5)
    if pwrW < 1 then
        btn._pwrFill:Hide()
    else
        btn._pwrFill:SetWidth(pwrW)
        local pc = visual.powerColor or { 0.16, 0.52, 0.96 }
        btn._pwrFill:SetColorTexture(pc[1], pc[2], pc[3], 0.96)
        btn._pwrFill:Show()
    end

    -- Role + Leader + Name
    local roleTxt = ""
    if visual.isLeader then
        roleTxt = "★"
    elseif visual.roleTag then
        roleTxt = visual.roleTag
    end
    btn._roleLbl:SetText(roleTxt)
    if visual.isLeader then
        btn._roleLbl:SetTextColor(1.0, 0.85, 0.32, 1)
    elseif type(visual.roleColor) == "table" then
        btn._roleLbl:SetTextColor(visual.roleColor[1], visual.roleColor[2], visual.roleColor[3], 1)
    else
        btn._roleLbl:SetTextColor(0.82, 0.86, 0.92, 1)
    end

    btn._nameLbl:SetWidth(math_max(40, cellW - 60))
    btn._nameLbl:SetText(TruncateUtf8(visual.name, (cellW >= 120) and 7 or 5))

    -- Status / HP%
    btn._statusLbl:SetText(visual.statusText or "")
    if visual.statusKind == "dead" or visual.statusKind == "ghost" or visual.statusKind == "low_hp" then
        btn._statusLbl:SetTextColor(1.0, 0.42, 0.42, 1)
    elseif visual.statusKind == "offline" then
        btn._statusLbl:SetTextColor(0.62, 0.66, 0.74, 1)
    elseif visual.statusKind == "rez" then
        btn._statusLbl:SetTextColor(0.46, 0.96, 0.62, 1)
    else
        btn._statusLbl:SetTextColor(0.96, 0.97, 1.0, 1)
    end

    -- Alert badge (Dispel > Missing Buff > Low Mana)
    if visual.dispel then
        btn._alertLbl:SetText("해제:" .. tostring(visual.dispel.label or visual.dispel.type))
        local dc = visual.dispel.color or { 0.35, 0.75, 1.0 }
        btn._alertLbl:SetTextColor(dc[1], dc[2], dc[3], 1)
    elseif visual.missingBuff then
        btn._alertLbl:SetText(tostring(visual.missingBuff.label or "버프") .. "X")
        btn._alertLbl:SetTextColor(1.0, 0.56, 0.50, 1)
    elseif visual.lowMana then
        btn._alertLbl:SetText("마나부족")
        btn._alertLbl:SetTextColor(0.42, 0.74, 1.0, 1)
    else
        btn._alertLbl:SetText("")
    end

    -- Ready check indicator
    if visual.readyMark then
        btn._rcLbl:SetText(visual.readyMark.text or "")
        local rc = visual.readyMark.color or { 0.9, 0.9, 0.9 }
        btn._rcLbl:SetTextColor(rc[1], rc[2], rc[3], 1)
    else
        btn._rcLbl:SetText("")
    end

    -- Corner HoTs / Defensives (max 3)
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
