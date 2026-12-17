-- Module: Secure/PartyUnitButtonFactory.lua
-- Responsibility: Cell / DandersFrames-grade 5-slot UIParent-direct SecureUnitButtonTemplate pool.
--                 - Smooth satin StatusBar texture (FS-StatusBar-Fill.tga) + darkened class-color health loss track
--                 - 3px slim power StatusBar with 1px pure black divider
--                 - Native WoW 12.1 Secret-Value C++ bar animation (raw UnitHealth / UnitPower passed to StatusBar)
--                 - 100% real graphical WoW textures (Role, Leader Crown, Raid Mark, Ready Check, Incoming Rez,
--                   Dispel Gradient + 18px Spell Icon, Missing Buff 18px Icon + Red Border, 3x 16px Framed HoTs)
--                 - Clean centered white typography (100% HP hidden by default; crisp soft shadow + thin outline)
--                 - Crisp 1px mouseover highlight, 2px Target/Aggro/Dispel border, _G.ClickCastFrames compatible
-- Layer: Secure (CreateFrame with SecureUnitButtonTemplate MUST parent to _G.UIParent; SetPoint relativeTo MUST be _G.UIParent or proven child->parent).
local _, ns = ...
ns.Secure = ns.Secure or {}

local type = type
local pcall = pcall
local tostring = tostring
local math_floor = math.floor

local MAX_SLOTS = 5
local CORNER_SLOTS = 3
local CORNER_SIZE = 14

local SATIN_BAR_TEX = "Interface\\AddOns\\ForeverSuite_Media_Assets\\UI\\FS-StatusBar-Fill.tga"
local FALLBACK_BAR_TEX = "Interface\\TargetingFrame\\UI-StatusBar"
local ROLE_TEX = "Interface\\LFGFrame\\UI-LFG-ICON-PORTRAITROLES"
local LEADER_TEX = "Interface\\GroupFrame\\UI-Group-LeaderIcon"
local RAID_MARK_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"
local REZ_TEX = "Interface\\RaidFrame\\Raid-Icon-Rez"
local READY_TEXTURES = {
    ready    = "Interface\\RaidFrame\\ReadyCheck-Ready",
    notready = "Interface\\RaidFrame\\ReadyCheck-NotReady",
    waiting  = "Interface\\RaidFrame\\ReadyCheck-Waiting",
}
-- Exact Blizzard LFG small-circle role texcoords (Classic Era / WoW Forever 1.60.1)
local ROLE_TEXCOORDS = {
    TANK    = { 0,      19/64, 22/64, 41/64 },
    HEALER  = { 20/64,  39/64, 1/64,  20/64 },
    DAMAGER = { 20/64,  39/64, 22/64, 41/64 },
}

local PartyUnitButtonFactory = {
    buttons = {},
    unitWatchActive = {},
    scale = 1.0,
    lastLayout = nil,
}
ns.Secure.PartyUnitButtonFactory = PartyUnitButtonFactory

local function IsMediaAssetsLoaded()
    if type(_G.C_AddOns) == "table" and type(_G.C_AddOns.IsAddOnLoaded) == "function" then
        local ok, loaded = pcall(_G.C_AddOns.IsAddOnLoaded, "ForeverSuite_Media_Assets")
        return ok and loaded == true
    end
    return true
end

local function ResolveBarTexture()
    if IsMediaAssetsLoaded() then
        if ns.UI and ns.UI.Tokens and ns.UI.Tokens.UI_ART and type(ns.UI.Tokens.UI_ART.statusFill) == "string" then
            return ns.UI.Tokens.UI_ART.statusFill
        end
        return SATIN_BAR_TEX
    end
    return FALLBACK_BAR_TEX
end

local function TruncateUtf8(str, maxCols)
    local s = tostring(str or "")
    local limit = maxCols or 12
    local i, cols, len = 1, 0, #s
    while i <= len do
        local b = string.byte(s, i)
        local step, w = 1, 1
        if b >= 240 then step, w = 4, 2
        elseif b >= 224 then step, w = 3, 2
        elseif b >= 192 then step, w = 2, 2
        end
        if (i + step - 1) > len or (cols + w) > limit then
            break
        end
        i = i + step
        cols = cols + w
    end
    return string.sub(s, 1, i - 1)
end

local function StyleCleanFont(fs, sizeHint, outlineFlag)
    if type(fs) ~= "table" then return end
    if type(fs.GetFont) == "function" and type(fs.SetFont) == "function" then
        local ok, path, sz = pcall(fs.GetFont, fs)
        if ok and type(path) == "string" and path ~= "" then
            pcall(fs.SetFont, fs, path, sizeHint or sz or 12, outlineFlag or "OUTLINE")
        end
    end
    if type(fs.SetShadowColor) == "function" then
        pcall(fs.SetShadowColor, fs, 0, 0, 0, 0.90)
    end
    if type(fs.SetShadowOffset) == "function" then
        pcall(fs.SetShadowOffset, fs, 1, -1)
    end
end

local function ApplyRaidMarkTexCoords(tex, idx)
    if not tex or type(idx) ~= "number" or idx < 1 or idx > 8 then return end
    if type(_G.SetRaidTargetIconTexture) == "function" then
        local ok = pcall(_G.SetRaidTargetIconTexture, tex, idx)
        if ok then return end
    end
    -- Standard 4x4 Blizzard raid icon grid fallback
    local col = (idx - 1) % 4
    local row = math_floor((idx - 1) / 4)
    if type(tex.SetTexCoord) == "function" then
        pcall(tex.SetTexCoord, tex, col * 0.25, (col + 1) * 0.25, row * 0.25, (row + 1) * 0.25)
    end
end

local function BuildEdges(layer, drawLayer, subLevel)
    local dl = drawLayer or "OVERLAY"
    local sl = subLevel or 5
    local top = layer:CreateTexture(nil, dl, nil, sl)
    top:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, 0)
    top:SetPoint("TOPRIGHT", layer, "TOPRIGHT", 0, 0)
    top:SetHeight(1)
    top:SetColorTexture(0, 0, 0, 1)

    local bottom = layer:CreateTexture(nil, dl, nil, sl)
    bottom:SetPoint("BOTTOMLEFT", layer, "BOTTOMLEFT", 0, 0)
    bottom:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 0)
    bottom:SetHeight(1)
    bottom:SetColorTexture(0, 0, 0, 1)

    local left = layer:CreateTexture(nil, dl, nil, sl)
    left:SetPoint("TOPLEFT", layer, "TOPLEFT", 0, -1)
    left:SetPoint("BOTTOMLEFT", layer, "BOTTOMLEFT", 0, 1)
    left:SetWidth(1)
    left:SetColorTexture(0, 0, 0, 1)

    local right = layer:CreateTexture(nil, dl, nil, sl)
    right:SetPoint("TOPRIGHT", layer, "TOPRIGHT", 0, -1)
    right:SetPoint("BOTTOMRIGHT", layer, "BOTTOMRIGHT", 0, 1)
    right:SetWidth(1)
    right:SetColorTexture(0, 0, 0, 1)

    return { top = top, bottom = bottom, left = left, right = right }
end

local function SetEdgesColor(edges, col, thick)
    if type(edges) ~= "table" or type(col) ~= "table" then return end
    local r, g, b, a = col[1] or 0, col[2] or 0, col[3] or 0, col[4] or 1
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

local function SetEdgesVisible(edges, vis)
    if type(edges) ~= "table" then return end
    if vis then
        edges.top:Show(); edges.bottom:Show(); edges.left:Show(); edges.right:Show()
    else
        edges.top:Hide(); edges.bottom:Hide(); edges.left:Hide(); edges.right:Hide()
    end
end

local function CreateFramedIcon(parent, size, borderCol)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(size, size)
    if type(holder.EnableMouse) == "function" then
        holder:EnableMouse(false)
    end
    local bg = holder:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(holder)
    local bc = borderCol or { 0, 0, 0, 1 }
    bg:SetColorTexture(bc[1], bc[2], bc[3], bc[4] or 1)
    local tex = holder:CreateTexture(nil, "ARTWORK")
    tex:SetPoint("TOPLEFT", holder, "TOPLEFT", 1, -1)
    tex:SetPoint("BOTTOMRIGHT", holder, "BOTTOMRIGHT", -1, 1)
    if type(tex.SetTexCoord) == "function" then
        pcall(tex.SetTexCoord, tex, 0.08, 0.92, 0.08, 0.92)
    end
    holder._bg = bg
    holder._tex = tex
    holder:Hide()
    return holder
end

function PartyUnitButtonFactory:EnsureButtons()
    if #self.buttons == MAX_SLOTS then
        return self.buttons
    end
    -- Combat-lockdown guard: never mutate secure button attributes during combat (/reload-in-combat safety)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("secure:partyGridEnsure", function()
                PartyUnitButtonFactory:EnsureButtons()
            end)
        end
        return self.buttons
    end
    local slots = (ns.Domain and ns.Domain.PartyGridModel and ns.Domain.PartyGridModel.SLOTS)
        or { "player", "party1", "party2", "party3", "party4" }
    local fontBody = (_G.FS_Font_Body ~= nil) and "FS_Font_Body" or "GameFontNormal"
    local fontSmall = (_G.FS_Font_Small ~= nil) and "FS_Font_Small" or "GameFontNormalSmall"
    local barTex = ResolveBarTexture()

    for i = 1, MAX_SLOTS do
        local unitToken = slots[i]
        local name = "ForeverSuiteV613PartyUnit" .. tostring(i)
        local btn = CreateFrame("Button", name, _G.UIParent, "SecureUnitButtonTemplate")
        btn:SetSize(128, 56)
        btn:SetFrameStrata("LOW")
        btn:SetClampedToScreen(true)
        btn:RegisterForClicks("AnyUp")
        btn:SetAttribute("unit", unitToken)
        btn:SetAttribute("*type1", "target")
        btn:SetAttribute("*type2", "togglemenu")
        btn._unitToken = unitToken
        btn._slotIndex = i
        btn._cellWidth = 128
        btn._cellHeight = 56

        -- Register for Blizzard Click-Casting / Clique compatibility
        if type(_G.ClickCastFrames) ~= "table" then
            _G.ClickCastFrames = {}
        end
        _G.ClickCastFrames[btn] = true

        -- Pure black outer backdrop frame (gives razor-clean 1px Cell/DandersFrames border silhouette)
        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(btn)
        bg:SetColorTexture(0.0, 0.0, 0.0, 1.0)
        btn._bg = bg

        -- Darkened class-color health-loss track behind hpBar (Cell `class_color_dark` look!)
        local hpLoss = btn:CreateTexture(nil, "BACKGROUND", nil, 1)
        hpLoss:SetPoint("TOPLEFT", btn, "TOPLEFT", 1, -1)
        hpLoss:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 5)
        hpLoss:SetColorTexture(0.10, 0.12, 0.16, 0.96)
        btn._hpLoss = hpLoss

        -- Native StatusBar for Health (smooth satin texture + 12.1 Secret-Value native C++ support)
        local hpBar = CreateFrame("StatusBar", nil, btn)
        hpBar:SetPoint("TOPLEFT", 1, -1)
        hpBar:SetPoint("BOTTOMRIGHT", -1, 5)
        if type(hpBar.SetStatusBarTexture) == "function" then
            pcall(hpBar.SetStatusBarTexture, hpBar, barTex)
        end
        if type(hpBar.SetMinMaxValues) == "function" then
            pcall(hpBar.SetMinMaxValues, hpBar, 0, 1)
        end
        if type(hpBar.SetValue) == "function" then
            pcall(hpBar.SetValue, hpBar, 1)
        end
        if type(hpBar.SetStatusBarColor) == "function" then
            pcall(hpBar.SetStatusBarColor, hpBar, 0.32, 0.56, 0.82, 1.0)
        end
        if type(hpBar.EnableMouse) == "function" then
            hpBar:EnableMouse(false)
        end
        btn._hpBar = hpBar

        -- v6.16.0: 12.1 Secret-Safe Incoming Heal Prediction StatusBar (sleek 6px emerald strip above power bar)
        local healPredBar = CreateFrame("StatusBar", nil, btn)
        healPredBar:SetPoint("BOTTOMLEFT", 1, 5)
        healPredBar:SetPoint("BOTTOMRIGHT", -1, 5)
        healPredBar:SetHeight(6)
        if type(btn.GetFrameLevel) == "function" and type(healPredBar.SetFrameLevel) == "function" then
            pcall(healPredBar.SetFrameLevel, healPredBar, (btn:GetFrameLevel() or 1) + 2)
        end
        if type(healPredBar.SetStatusBarTexture) == "function" then
            pcall(healPredBar.SetStatusBarTexture, healPredBar, barTex)
        end
        if type(healPredBar.SetMinMaxValues) == "function" then
            pcall(healPredBar.SetMinMaxValues, healPredBar, 0, 1)
        end
        if type(healPredBar.SetValue) == "function" then
            pcall(healPredBar.SetValue, healPredBar, 0)
        end
        if type(healPredBar.SetStatusBarColor) == "function" then
            pcall(healPredBar.SetStatusBarColor, healPredBar, 0.22, 0.94, 0.46, 0.65)
        end
        if type(healPredBar.EnableMouse) == "function" then
            healPredBar:EnableMouse(false)
        end
        healPredBar:Hide()
        btn._healPredBar = healPredBar

        -- v6.16.0: 12.1 Secret-Safe Damage Absorb / Shield StatusBar (crisp 4px cyan top accent bar)
        local absorbBar = CreateFrame("StatusBar", nil, btn)
        absorbBar:SetPoint("TOPLEFT", 1, -1)
        absorbBar:SetPoint("TOPRIGHT", -1, -1)
        absorbBar:SetHeight(4)
        if type(btn.GetFrameLevel) == "function" and type(absorbBar.SetFrameLevel) == "function" then
            pcall(absorbBar.SetFrameLevel, absorbBar, (btn:GetFrameLevel() or 1) + 2)
        end
        if type(absorbBar.SetStatusBarTexture) == "function" then
            pcall(absorbBar.SetStatusBarTexture, absorbBar, barTex)
        end
        if type(absorbBar.SetMinMaxValues) == "function" then
            pcall(absorbBar.SetMinMaxValues, absorbBar, 0, 1)
        end
        if type(absorbBar.SetValue) == "function" then
            pcall(absorbBar.SetValue, absorbBar, 0)
        end
        if type(absorbBar.SetStatusBarColor) == "function" then
            pcall(absorbBar.SetStatusBarColor, absorbBar, 0.35, 0.86, 1.00, 0.78)
        end
        if type(absorbBar.EnableMouse) == "function" then
            absorbBar:EnableMouse(false)
        end
        absorbBar:Hide()
        btn._absorbBar = absorbBar

        -- 3px slim power bar track + native StatusBar (with 1px pure black gap above via y=4)
        local pwrLoss = btn:CreateTexture(nil, "BACKGROUND", nil, 1)
        pwrLoss:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 1, 1)
        pwrLoss:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -1, 1)
        pwrLoss:SetHeight(3)
        pwrLoss:SetColorTexture(0.04, 0.06, 0.10, 0.96)
        btn._pwrLoss = pwrLoss

        local pwrBar = CreateFrame("StatusBar", nil, btn)
        pwrBar:SetPoint("BOTTOMLEFT", 1, 1)
        pwrBar:SetPoint("BOTTOMRIGHT", -1, 1)
        pwrBar:SetHeight(3)
        if type(pwrBar.SetStatusBarTexture) == "function" then
            pcall(pwrBar.SetStatusBarTexture, pwrBar, barTex)
        end
        if type(pwrBar.SetMinMaxValues) == "function" then
            pcall(pwrBar.SetMinMaxValues, pwrBar, 0, 1)
        end
        if type(pwrBar.SetValue) == "function" then
            pcall(pwrBar.SetValue, pwrBar, 1)
        end
        if type(pwrBar.SetStatusBarColor) == "function" then
            pcall(pwrBar.SetStatusBarColor, pwrBar, 0.14, 0.54, 0.98, 1.0)
        end
        if type(pwrBar.EnableMouse) == "function" then
            pwrBar:EnableMouse(false)
        end
        btn._pwrBar = pwrBar

        -- Dedicated high-level overlay frame above StatusBars for icons, borders, gradients & typography
        local overlay = CreateFrame("Frame", nil, btn)
        overlay:SetAllPoints(btn)
        if type(btn.GetFrameLevel) == "function" and type(overlay.SetFrameLevel) == "function" then
            pcall(overlay.SetFrameLevel, overlay, (btn:GetFrameLevel() or 1) + 6)
        end
        if type(overlay.EnableMouse) == "function" then
            overlay:EnableMouse(false)
        end
        btn._textLayer = overlay

        -- Dispel top-down translucent color gradient overlay (DandersFrames / Cell signature!)
        local dispelGrad = overlay:CreateTexture(nil, "BACKGROUND", nil, 1)
        dispelGrad:SetPoint("TOPLEFT", overlay, "TOPLEFT", 1, -1)
        dispelGrad:SetPoint("BOTTOMRIGHT", overlay, "BOTTOMRIGHT", -1, 5)
        dispelGrad:SetColorTexture(0.20, 0.60, 1.00, 0.28)
        dispelGrad:Hide()
        btn._dispelGrad = dispelGrad

        -- Low-mana subtle bottom accent strip (above 3px mana bar, zero text clutter!)
        local lowManaGlow = overlay:CreateTexture(nil, "ARTWORK", nil, 1)
        lowManaGlow:SetPoint("BOTTOMLEFT", overlay, "BOTTOMLEFT", 1, 4)
        lowManaGlow:SetPoint("BOTTOMRIGHT", overlay, "BOTTOMRIGHT", -1, 4)
        lowManaGlow:SetHeight(2)
        lowManaGlow:SetColorTexture(0.32, 0.72, 1.00, 0.95)
        lowManaGlow:Hide()
        btn._lowManaGlow = lowManaGlow

        -- Priority outer border (1px black default; 2px target/lowHP/aggro/dispel)
        btn._edges = BuildEdges(overlay, "OVERLAY", 5)

        -- Crisp 1px white mouseover highlight border (Cell signature — no washed-out gray fill!)
        local hoverEdges = BuildEdges(overlay, "OVERLAY", 6)
        SetEdgesColor(hoverEdges, { 1.0, 1.0, 1.0, 0.78 }, 1)
        SetEdgesVisible(hoverEdges, false)
        btn._hoverEdges = hoverEdges

        -- Real Graphical Role Icon (13x13, TOPLEFT 3, -3)
        local roleTex = overlay:CreateTexture(nil, "OVERLAY", nil, 3)
        roleTex:SetSize(13, 13)
        roleTex:SetPoint("TOPLEFT", overlay, "TOPLEFT", 3, -3)
        if type(roleTex.SetTexture) == "function" then
            pcall(roleTex.SetTexture, roleTex, ROLE_TEX)
        end
        roleTex:Hide()
        btn._roleTex = roleTex

        -- Real Graphical Leader Crown Icon (11x11, TOPLEFT 17, -3)
        local leaderTex = overlay:CreateTexture(nil, "OVERLAY", nil, 3)
        leaderTex:SetSize(11, 11)
        leaderTex:SetPoint("TOPLEFT", overlay, "TOPLEFT", 17, -3)
        if type(leaderTex.SetTexture) == "function" then
            pcall(leaderTex.SetTexture, leaderTex, LEADER_TEX)
        end
        leaderTex:Hide()
        btn._leaderTex = leaderTex

        -- Aggro corner indicator pip (Cell `aggroBlink` style: crisp 6x6 red diamond/square at TOPLEFT)
        local aggroPip = overlay:CreateTexture(nil, "OVERLAY", nil, 4)
        aggroPip:SetSize(6, 6)
        aggroPip:SetPoint("TOPRIGHT", overlay, "TOPRIGHT", -3, -3)
        aggroPip:SetColorTexture(1.00, 0.16, 0.12, 1.00)
        aggroPip:Hide()
        btn._aggroPip = aggroPip

        -- Dedicated high-level text/center-icon layer so labels & marks always render above framed HoT child frames
        local textLayer = CreateFrame("Frame", nil, overlay)
        textLayer:SetAllPoints(overlay)
        if type(textLayer.EnableMouse) == "function" then
            textLayer:EnableMouse(false)
        end
        if type(textLayer.SetFrameLevel) == "function" and type(overlay.GetFrameLevel) == "function" then
            pcall(textLayer.SetFrameLevel, textLayer, (overlay:GetFrameLevel() or 2) + 3)
        end
        btn._textLayer = textLayer

        -- Real Graphical Raid Target Icon (15x15, straddling top center border without colliding with handle)
        local raidIconTex = textLayer:CreateTexture(nil, "OVERLAY", nil, 6)
        raidIconTex:SetSize(15, 15)
        raidIconTex:SetPoint("TOP", textLayer, "TOP", 0, 2)
        if type(raidIconTex.SetTexture) == "function" then
            pcall(raidIconTex.SetTexture, raidIconTex, RAID_MARK_TEX)
        end
        raidIconTex:Hide()
        btn._raidIconTex = raidIconTex

        -- Real Graphical Ready Check Icon (20x20, CENTER)
        local readyTex = textLayer:CreateTexture(nil, "OVERLAY", nil, 7)
        readyTex:SetSize(20, 20)
        readyTex:SetPoint("CENTER", textLayer, "CENTER", 0, 2)
        readyTex:Hide()
        btn._readyTex = readyTex

        -- Real Graphical Incoming Resurrection Icon (18x18, CENTER)
        local rezTex = textLayer:CreateTexture(nil, "OVERLAY", nil, 6)
        rezTex:SetSize(18, 18)
        rezTex:SetPoint("CENTER", textLayer, "CENTER", 0, 6)
        if type(rezTex.SetTexture) == "function" then
            pcall(rezTex.SetTexture, rezTex, REZ_TEX)
        end
        rezTex:Hide()
        btn._rezTex = rezTex

        -- Real Graphical Dispel Debuff Spell Icon (18x18 framed in dispel color, TOPRIGHT -3, -3)
        local dispelIcon = CreateFramedIcon(overlay, 18, { 0.20, 0.60, 1.00, 1.00 })
        dispelIcon:SetPoint("TOPRIGHT", -3, -3)
        btn._dispelIcon = dispelIcon

        -- Real Graphical Missing Buff Icon (18x18 framed in crimson red, BOTTOMLEFT 3, 6)
        local missingIcon = CreateFramedIcon(overlay, 18, { 0.96, 0.24, 0.24, 0.96 })
        missingIcon:SetPoint("BOTTOMLEFT", 3, 6)
        btn._missingIcon = missingIcon

        -- 3 Framed HoT / Defensive Corner Icons (14x14 with crisp 1px black pixel frame, BOTTOMRIGHT)
        local c1 = CreateFramedIcon(overlay, CORNER_SIZE, { 0.0, 0.0, 0.0, 1.0 })
        c1:SetPoint("BOTTOMRIGHT", -3, 6)
        local c2 = CreateFramedIcon(overlay, CORNER_SIZE, { 0.0, 0.0, 0.0, 1.0 })
        c2:SetPoint("BOTTOMRIGHT", -19, 6)
        local c3 = CreateFramedIcon(overlay, CORNER_SIZE, { 0.0, 0.0, 0.0, 1.0 })
        c3:SetPoint("BOTTOMRIGHT", -35, 6)
        btn._corners = { c1, c2, c3 }

        -- Clean Centered Typography (Cell / DandersFrames signature!)
        local nameLbl = textLayer:CreateFontString(nil, "OVERLAY", fontBody)
        nameLbl:SetPoint("LEFT", textLayer, "LEFT", 6, 4)
        nameLbl:SetPoint("RIGHT", textLayer, "RIGHT", -6, 4)
        if type(nameLbl.SetJustifyH) == "function" then
            pcall(nameLbl.SetJustifyH, nameLbl, "CENTER")
        end
        if type(nameLbl.SetWordWrap) == "function" then
            pcall(nameLbl.SetWordWrap, nameLbl, false)
        end
        StyleCleanFont(nameLbl, 13, "OUTLINE")
        nameLbl:SetText(unitToken)
        nameLbl:SetTextColor(1.0, 1.0, 1.0, 1.0)
        btn._nameLbl = nameLbl

        -- Sub-status / Damaged HP% (hidden when 100% full HP so cells stay whisper-clean!)
        local statusLbl = textLayer:CreateFontString(nil, "OVERLAY", fontSmall)
        statusLbl:SetPoint("LEFT", textLayer, "LEFT", 6, -11)
        statusLbl:SetPoint("RIGHT", textLayer, "RIGHT", -6, -11)
        if type(statusLbl.SetJustifyH) == "function" then
            pcall(statusLbl.SetJustifyH, statusLbl, "CENTER")
        end
        if type(statusLbl.SetWordWrap) == "function" then
            pcall(statusLbl.SetWordWrap, statusLbl, false)
        end
        StyleCleanFont(statusLbl, 10, "OUTLINE")
        statusLbl:SetText("")
        statusLbl:SetTextColor(1.0, 1.0, 1.0, 0.96)
        btn._statusLbl = statusLbl

        -- Legacy test handles
        btn._hpFill = hpBar
        btn._pwrFill = pwrBar

        -- Safe read-only Unit Tooltip + crisp 1px white hover border (HookScript preserves ClickCast/template hooks)
        local function OnUnitEnter(self)
            SetEdgesVisible(self._hoverEdges, true)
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
        end
        local function OnUnitLeave(self)
            SetEdgesVisible(self._hoverEdges, false)
            if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
                pcall(_G.GameTooltip.Hide, _G.GameTooltip)
            end
        end
        if type(btn.HookScript) == "function" then
            pcall(btn.HookScript, btn, "OnEnter", OnUnitEnter)
            pcall(btn.HookScript, btn, "OnLeave", OnUnitLeave)
        else
            btn:SetScript("OnEnter", OnUnitEnter)
            btn:SetScript("OnLeave", OnUnitLeave)
        end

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
function PartyUnitButtonFactory:RenderSlotVisual(slotIdx, visual, liveRaw)
    local btn = self.buttons[slotIdx]
    if not btn or type(visual) ~= "table" then
        return false
    end
    if visual.visible == false then
        return false
    end

    local cellW = btn._cellWidth or 128

    -- Health bar + Cell-style darkened class-color loss background
    local hc = visual.hpColor or { 0.32, 0.56, 0.82 }
    local lc = visual.hpLossColor or { 0.08, 0.10, 0.14 }
    if btn._hpLoss then
        btn._hpLoss:SetColorTexture(lc[1], lc[2], lc[3], 0.96)
    end
    local hpBar = btn._hpBar
    if hpBar then
        if type(hpBar.SetStatusBarColor) == "function" then
            pcall(hpBar.SetStatusBarColor, hpBar, hc[1], hc[2], hc[3], 1.0)
        end
        local appliedRawHp = false
        if type(liveRaw) == "table" and type(liveRaw.hpCur) ~= "nil" and type(liveRaw.hpMax) ~= "nil"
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

    -- v6.16.0: 12.1 Secret-Safe Incoming Heal & Absorb Prediction StatusBars (ZERO Lua arithmetic on Secret Values!)
    local isAliveVis = (visual.statusKind ~= "dead" and visual.statusKind ~= "ghost" and visual.statusKind ~= "offline")
    local wantPred = (visual.showHealPredict ~= false) and isAliveVis
    local isSecretFn = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local healPredBar = btn._healPredBar
    if healPredBar then
        if wantPred then
            local appliedRawHeal = false
            local rawHealZero = false
            if type(liveRaw) == "table" and type(liveRaw.inHeal) ~= "nil" and type(liveRaw.hpMax) ~= "nil" then
                if isSecretFn and (not isSecretFn(liveRaw.inHeal)) and type(liveRaw.inHeal) == "number" and liveRaw.inHeal <= 0 then
                    rawHealZero = true
                elseif type(healPredBar.SetMinMaxValues) == "function" and type(healPredBar.SetValue) == "function" then
                    local ok1 = pcall(healPredBar.SetMinMaxValues, healPredBar, 0, liveRaw.hpMax)
                    local ok2 = ok1 and pcall(healPredBar.SetValue, healPredBar, liveRaw.inHeal)
                    appliedRawHeal = ok2 == true
                end
            end
            if appliedRawHeal then
                healPredBar:Show()
            elseif (not rawHealZero) and type(visual.healPredictRatio) == "number" and visual.healPredictRatio > 0 then
                if type(healPredBar.SetMinMaxValues) == "function" then pcall(healPredBar.SetMinMaxValues, healPredBar, 0, 1) end
                if type(healPredBar.SetValue) == "function" then pcall(healPredBar.SetValue, healPredBar, visual.healPredictRatio) end
                healPredBar:Show()
            else
                if type(healPredBar.SetValue) == "function" then pcall(healPredBar.SetValue, healPredBar, 0) end
                healPredBar:Hide()
            end
        else
            if type(healPredBar.SetValue) == "function" then pcall(healPredBar.SetValue, healPredBar, 0) end
            healPredBar:Hide()
        end
    end
    local absorbBar = btn._absorbBar
    if absorbBar then
        if wantPred then
            local appliedRawAbsorb = false
            local rawAbsorbZero = false
            if type(liveRaw) == "table" and type(liveRaw.absorb) ~= "nil" and type(liveRaw.hpMax) ~= "nil" then
                if isSecretFn and (not isSecretFn(liveRaw.absorb)) and type(liveRaw.absorb) == "number" and liveRaw.absorb <= 0 then
                    rawAbsorbZero = true
                elseif type(absorbBar.SetMinMaxValues) == "function" and type(absorbBar.SetValue) == "function" then
                    local ok1 = pcall(absorbBar.SetMinMaxValues, absorbBar, 0, liveRaw.hpMax)
                    local ok2 = ok1 and pcall(absorbBar.SetValue, absorbBar, liveRaw.absorb)
                    appliedRawAbsorb = ok2 == true
                end
            end
            if appliedRawAbsorb then
                absorbBar:Show()
            elseif (not rawAbsorbZero) and type(visual.absorbRatio) == "number" and visual.absorbRatio > 0 then
                if type(absorbBar.SetMinMaxValues) == "function" then pcall(absorbBar.SetMinMaxValues, absorbBar, 0, 1) end
                if type(absorbBar.SetValue) == "function" then pcall(absorbBar.SetValue, absorbBar, visual.absorbRatio) end
                absorbBar:Show()
            else
                if type(absorbBar.SetValue) == "function" then pcall(absorbBar.SetValue, absorbBar, 0) end
                absorbBar:Hide()
            end
        else
            if type(absorbBar.SetValue) == "function" then pcall(absorbBar.SetValue, absorbBar, 0) end
            absorbBar:Hide()
        end
    end

    -- 3px slim power bar + darkened power-loss track (respects v6.16.0 Shapeshift Mana Lock)
    local pc = visual.powerColor or { 0.14, 0.54, 0.98 }
    local plc = visual.powerLossColor or { 0.04, 0.06, 0.10 }
    if btn._pwrLoss then
        btn._pwrLoss:SetColorTexture(plc[1], plc[2], plc[3], 0.96)
    end
    local pwrBar = btn._pwrBar
    if pwrBar then
        if type(pwrBar.SetStatusBarColor) == "function" then
            pcall(pwrBar.SetStatusBarColor, pwrBar, pc[1], pc[2], pc[3], 1.0)
        end
        local appliedRawPwr = false
        local rawPCur = nil
        local rawPMax = nil
        if type(liveRaw) == "table" then
            if visual.powerLockedToMana and type(liveRaw.manaCur) ~= "nil" and type(liveRaw.manaMax) ~= "nil" then
                rawPCur = liveRaw.manaCur
                rawPMax = liveRaw.manaMax
            elseif type(liveRaw.powerCur) ~= "nil" and type(liveRaw.powerMax) ~= "nil" then
                rawPCur = liveRaw.powerCur
                rawPMax = liveRaw.powerMax
            end
        end
        if type(rawPCur) ~= "nil" and type(rawPMax) ~= "nil"
            and isAliveVis
            and type(pwrBar.SetMinMaxValues) == "function" and type(pwrBar.SetValue) == "function"
        then
            local ok1 = pcall(pwrBar.SetMinMaxValues, pwrBar, 0, rawPMax)
            local ok2 = ok1 and pcall(pwrBar.SetValue, pwrBar, rawPCur)
            appliedRawPwr = ok2 == true
        end
        if not appliedRawPwr then
            if type(pwrBar.SetMinMaxValues) == "function" then pcall(pwrBar.SetMinMaxValues, pwrBar, 0, 1) end
            if type(pwrBar.SetValue) == "function" then pcall(pwrBar.SetValue, pwrBar, visual.powerRatio or 0) end
        end
    end

    -- Real graphical Role icon
    local rc = visual.role and ROLE_TEXCOORDS[visual.role] or nil
    if btn._roleTex then
        if rc then
            if type(btn._roleTex.SetTexCoord) == "function" then
                pcall(btn._roleTex.SetTexCoord, btn._roleTex, rc[1], rc[2], rc[3], rc[4])
            end
            btn._roleTex:Show()
        else
            btn._roleTex:Hide()
        end
    end

    -- Real graphical Leader crown icon (shifts cleanly to left edge when no role icon is shown)
    if btn._leaderTex then
        if visual.isLeader then
            btn._leaderTex:ClearAllPoints()
            if rc then
                btn._leaderTex:SetPoint("TOPLEFT", 17, -3)
            else
                btn._leaderTex:SetPoint("TOPLEFT", 3, -3)
            end
            btn._leaderTex:Show()
        else
            btn._leaderTex:Hide()
        end
    end

    -- Aggro corner pip (shown when unit holds aggro and no dispel icon occupies TOPRIGHT)
    if btn._aggroPip then
        if visual.hasAggro and (not visual.dispel) then
            btn._aggroPip:Show()
        else
            btn._aggroPip:Hide()
        end
    end

    -- Real graphical Raid Target icon (Skull / Cross / Star / etc.)
    if btn._raidIconTex then
        if type(visual.raidTargetIndex) == "number" then
            ApplyRaidMarkTexCoords(btn._raidIconTex, visual.raidTargetIndex)
            btn._raidIconTex:Show()
        else
            btn._raidIconTex:Hide()
        end
    end

    -- Real graphical Ready Check icon
    if btn._readyTex then
        local rPath = visual.readyStatus and READY_TEXTURES[visual.readyStatus] or nil
        if rPath then
            if type(btn._readyTex.SetTexture) == "function" then
                pcall(btn._readyTex.SetTexture, btn._readyTex, rPath)
            end
            btn._readyTex:Show()
        else
            btn._readyTex:Hide()
        end
    end

    -- Real graphical Incoming Resurrection icon (yields cleanly when Ready Check icon occupies CENTER)
    if btn._rezTex then
        if visual.hasIncomingRes and (not visual.readyStatus) and (visual.statusKind == "dead" or visual.statusKind == "rez") then
            btn._rezTex:Show()
        else
            btn._rezTex:Hide()
        end
    end

    -- Dispel gradient + real 18x18 framed debuff spell icon
    if visual.dispel then
        local dc = visual.dispel.color or { 0.20, 0.60, 1.00, 0.96 }
        if btn._dispelGrad then
            local gradOk = false
            if type(btn._dispelGrad.SetGradient) == "function" and type(_G.CreateColor) == "function" then
                gradOk = pcall(function()
                    btn._dispelGrad:SetColorTexture(1, 1, 1, 1)
                    btn._dispelGrad:SetGradient(
                        "VERTICAL",
                        _G.CreateColor(dc[1], dc[2], dc[3], 0.02),
                        _G.CreateColor(dc[1], dc[2], dc[3], 0.42)
                    )
                end)
            end
            if not gradOk then
                btn._dispelGrad:SetColorTexture(dc[1], dc[2], dc[3], 0.28)
            end
            btn._dispelGrad:Show()
        end
        if btn._dispelIcon then
            if visual.dispel.icon then
                btn._dispelIcon._bg:SetColorTexture(dc[1], dc[2], dc[3], 1.0)
                pcall(btn._dispelIcon._tex.SetTexture, btn._dispelIcon._tex, visual.dispel.icon)
                btn._dispelIcon:Show()
            else
                btn._dispelIcon:Hide()
            end
        end
    else
        if btn._dispelGrad then btn._dispelGrad:Hide() end
        if btn._dispelIcon then btn._dispelIcon:Hide() end
    end

    -- Missing Buff real 18x18 crimson-framed icon (zero text spam!)
    if btn._missingIcon then
        if visual.missingBuff and visual.missingBuff.icon then
            pcall(btn._missingIcon._tex.SetTexture, btn._missingIcon._tex, visual.missingBuff.icon)
            btn._missingIcon:Show()
        else
            btn._missingIcon:Hide()
        end
    end

    -- Low mana subtle bottom blue accent glow (zero text spam!)
    if btn._lowManaGlow then
        if visual.lowMana then
            btn._lowManaGlow:Show()
        else
            btn._lowManaGlow:Hide()
        end
    end

    -- 3 Framed HoT / Defensive Corner Icons
    local ca = visual.cornerAuras or {}
    for cIdx = 1, CORNER_SLOTS do
        local holder = btn._corners[cIdx]
        local aura = ca[cIdx]
        if holder and aura and aura.icon then
            pcall(holder._tex.SetTexture, holder._tex, aura.icon)
            holder:Show()
        elseif holder then
            holder:Hide()
        end
    end

    -- Clean Centered Name + Sub-status (visual column width: CJK=2, ASCII=1; dims softly when center icon active)
    local maxCols = (cellW >= 120) and 12 or 10
    btn._nameLbl:SetText(TruncateUtf8(visual.name, maxCols))
    local centerIconActive = (btn._readyTex and btn._readyTex:IsShown()) or (btn._rezTex and btn._rezTex:IsShown())
    if type(btn._nameLbl.SetAlpha) == "function" then
        pcall(btn._nameLbl.SetAlpha, btn._nameLbl, centerIconActive and 0.35 or 1.0)
    end
    local subTxt = visual.statusText or ""
    btn._statusLbl:SetText(subTxt)
    if visual.statusKind == "dead" or visual.statusKind == "ghost" or visual.statusKind == "low_hp" then
        btn._statusLbl:SetTextColor(1.0, 0.36, 0.36, 1.0)
    elseif visual.statusKind == "offline" then
        btn._statusLbl:SetTextColor(0.76, 0.80, 0.88, 1.0)
    elseif visual.statusKind == "rez" then
        btn._statusLbl:SetTextColor(0.36, 1.00, 0.56, 1.0)
    else
        btn._statusLbl:SetTextColor(1.0, 1.0, 1.0, 0.94)
    end

    -- Priority border (2px for dispel/aggro/low_hp/target; 1px pure black default)
    local thick = (visual.borderKind == "default") and 1 or 2
    SetEdgesColor(btn._edges, visual.borderColor, thick)

    -- Range / Dead / Offline opacity
    if type(btn.SetAlpha) == "function" then
        pcall(btn.SetAlpha, btn, visual.alpha or 1.0)
    end
    return true
end

local function IsClickCastYielded()
    local cAddOns = _G.C_AddOns
    if type(cAddOns) == "table" and type(cAddOns.IsAddOnLoaded) == "function" then
        local thirdParty = { "Clique", "Clicked", "Cell" }
        for i = 1, #thirdParty do
            local ok, loaded = pcall(cAddOns.IsAddOnLoaded, thirdParty[i])
            if ok and loaded == true then
                return true, thirdParty[i]
            end
        end
    end
    return false, nil
end

local function ClearClickCastOnPool(buttons, isYielded)
    for i = 1, MAX_SLOTS do
        local btn = buttons[i]
        if btn and type(btn.SetAttribute) == "function" then
            local owned = btn._fsOwnedClickCast
            if type(owned) == "table" then
                for attrKey, meta in pairs(owned) do
                    local stillOwned = true
                    if type(btn.GetAttribute) == "function" then
                        local okG, curVal = pcall(btn.GetAttribute, btn, attrKey)
                        if okG and curVal ~= meta.written then
                            -- External addon (e.g. Clique/Clicked/Cell) overwrote this attribute: NEVER clobber it!
                            stillOwned = false
                        end
                    end
                    if stillOwned then
                        local restoreVal = meta.prev
                        if restoreVal == nil and attrKey == "type2" then
                            restoreVal = "togglemenu"
                        elseif restoreVal == nil and attrKey == "type1" then
                            restoreVal = "target"
                        end
                        pcall(btn.SetAttribute, btn, attrKey, restoreVal)
                    end
                end
            elseif (not isYielded) and type(btn._fsClickCastKeys) == "table" and #btn._fsClickCastKeys > 0 then
                for k = 1, #btn._fsClickCastKeys do
                    pcall(btn.SetAttribute, btn, btn._fsClickCastKeys[k], nil)
                end
            end
            btn._fsOwnedClickCast = {}
            btn._fsClickCastKeys = {}
        end
    end
end

-- v7.0.0 (A10) / v7.1.2 (P1-6): Strictly OOC SecureUnitButton click-casting attribute binder.
-- Tracks per-key ownership { prev, written } so Clique / Clicked / Cell attributes are NEVER clobbered on yield!
function PartyUnitButtonFactory:ApplyClickCastBindings(bindings)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    elseif type(_G.InCombatLockdown) == "function" and _G.InCombatLockdown() then
        return false, "IN_COMBAT"
    end
    local yielded, owner = IsClickCastYielded()
    if yielded then
        ClearClickCastOnPool(self.buttons, true)
        return false, "YIELDED:" .. tostring(owner)
    end
    local validated = (ns.Domain and ns.Domain.PartyGridModel and type(ns.Domain.PartyGridModel.ValidateClickCastBindings) == "function")
        and ns.Domain.PartyGridModel.ValidateClickCastBindings(bindings) or {}
    if type(validated) ~= "table" then
        validated = {}
    end
    local appliedCount = 0
    local failedAttrWrites = 0
    ClearClickCastOnPool(self.buttons, false)
    for i = 1, MAX_SLOTS do
        local btn = self.buttons[i]
        if btn and type(btn.SetAttribute) == "function" then
            btn._fsOwnedClickCast = btn._fsOwnedClickCast or {}
            btn._fsClickCastKeys = btn._fsClickCastKeys or {}
            if #validated > 0 then
                -- Preserve explicit Left-Click target only when ForeverSuite owns click-casting
                local curT1 = (type(btn.GetAttribute) == "function") and btn:GetAttribute("type1") or nil
                if curT1 == nil then
                    pcall(btn.SetAttribute, btn, "type1", "target")
                    btn._fsOwnedClickCast["type1"] = { prev = nil, written = "target" }
                end
            end
            for j = 1, #validated do
                local b = validated[j]
                local prevT = (type(btn.GetAttribute) == "function") and btn:GetAttribute(b.attrTypeKey) or nil
                local prevV = (type(btn.GetAttribute) == "function") and btn:GetAttribute(b.attrValKey) or nil
                local okT = pcall(btn.SetAttribute, btn, b.attrTypeKey, b.actionType)
                local okV = pcall(btn.SetAttribute, btn, b.attrValKey, b.value)
                if okT and okV then
                    if not btn._fsOwnedClickCast[b.attrTypeKey] then
                        btn._fsOwnedClickCast[b.attrTypeKey] = { prev = prevT, written = b.actionType }
                    else
                        btn._fsOwnedClickCast[b.attrTypeKey].written = b.actionType
                    end
                    if not btn._fsOwnedClickCast[b.attrValKey] then
                        btn._fsOwnedClickCast[b.attrValKey] = { prev = prevV, written = b.value }
                    else
                        btn._fsOwnedClickCast[b.attrValKey].written = b.value
                    end
                    btn._fsClickCastKeys[#btn._fsClickCastKeys + 1] = b.attrTypeKey
                    btn._fsClickCastKeys[#btn._fsClickCastKeys + 1] = b.attrValKey
                else
                    failedAttrWrites = failedAttrWrites + 1
                end
            end
            appliedCount = appliedCount + 1
        end
    end
    if failedAttrWrites > 0 then
        return false, "PARTIAL", appliedCount
    end
    return true, #validated, appliedCount
end
