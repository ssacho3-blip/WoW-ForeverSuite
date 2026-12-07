-- Module: Blizzard/UnitRaidFrameAdapter.lua
-- Responsibility: Zero-Taint non-destructive 1.60.1 (12.1 Engine) Unit & Raid Frame enhancer:
--                 1px UIParent sibling pixel border + SetAlphaFromBoolean mana separator,
--                 ColorCurve <=35% low-health crimson border & optional 100% full-HP dim veil,
--                 C_ClassColor opaque class tint, target/aggro border highlight,
--                 Target/Focus combat crossed-swords sibling badge, and CustomAuraContainerTemplate player dispel glow.
-- Layer: Blizzard (Rank 3: ZERO SetScript, ZERO field writes onto Blizzard frames, ZERO Bridges/Features refs, ZERO EditModeManagerFrame).
local _, ns = ...
ns.Blizzard = ns.Blizzard or {}

local type = type
local pcall = pcall
local pairs = pairs
local ipairs = ipairs
local next = next
local select = select
local setmetatable = setmetatable
local string_find = string.find

local overlayByFrame = setmetatable({}, { __mode = "k" })
local hookedVisibility = setmetatable({}, { __mode = "k" })
local combatBadges = {}
local dispelGlowContainer = nil
local hookedUnitSetup = false
local hookedMiniSetup = false
local hookedSelection = false
local hookedPartyUpdate = false
local hookedLegacyPartyUpdate = false

local UnitRaidFrameAdapter = {
    enabled = false,
    opts = {},
    lowHpCurve = nil,
    fullFadeVeilCurve = nil,
}
ns.Blizzard.UnitRaidFrameAdapter = UnitRaidFrameAdapter

local function IsSecret(v)
    return ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(v) == true
end

local function SafeIsForbidden(frame)
    if IsSecret(frame) or type(frame) ~= "table" then return true end
    if type(frame.IsForbidden) == "function" then
        local ok, f = pcall(frame.IsForbidden, frame)
        if (not ok) or IsSecret(f) or f == true then return true end
    end
    return false
end

local function SafeIsShown(frame)
    if type(frame) ~= "table" then
        return false
    end
    if type(frame.IsVisible) == "function" then
        local okV, v = pcall(frame.IsVisible, frame)
        if okV and (not IsSecret(v)) then
            return v == true
        end
    end
    if type(frame.IsShown) ~= "function" then
        return false
    end
    local ok, s = pcall(frame.IsShown, frame)
    if not ok or IsSecret(s) then
        return false
    end
    return s == true
end

local function SyncOverlayStrata(overlay, targetFrame, fallbackStrata)
    if type(overlay) ~= "table" or type(overlay.SetFrameStrata) ~= "function" then
        return
    end
    local st = fallbackStrata or "LOW"
    if type(targetFrame) == "table" and type(targetFrame.GetFrameStrata) == "function" then
        local ok, s = pcall(targetFrame.GetFrameStrata, targetFrame)
        if ok and (not IsSecret(s)) and type(s) == "string" and s ~= "" then
            st = s
        end
    end
    pcall(overlay.SetFrameStrata, overlay, st)
    if type(targetFrame) == "table" and type(targetFrame.GetFrameLevel) == "function" and type(overlay.SetFrameLevel) == "function" then
        local okL, lvl = pcall(targetFrame.GetFrameLevel, targetFrame)
        if okL and (not IsSecret(lvl)) and type(lvl) == "number" then
            pcall(overlay.SetFrameLevel, overlay, lvl + 3)
        end
    end
end

local function SafeFrameUnit(frame, fallbackUnit)
    if type(frame) ~= "table" then return nil end
    local ok, u = pcall(function() return frame.unit end)
    if not ok or IsSecret(u) then
        return nil
    end
    if type(u) == "string" and u ~= "" then
        if string_find(u, "nameplate", 1, true) then
            return nil
        end
        return u
    end
    if type(fallbackUnit) == "string" and fallbackUnit ~= "" then
        return fallbackUnit
    end
    return nil
end

-- Resolves healthBar, powerBar, and portrait-style flag across all 4 Blizzard party/raid frame variants
-- without touching Blizzard frame fields:
--   1) CompactPartyFrameMember1..5 / CompactRaidFrame1..40 (.healthBar / .powerBar)
--   2) Modern 12.1 PartyFrame.MemberFrame1..4 (.HealthBarContainer.HealthBar / .ManaBar)
--   3) Classic/Mid PartyFrame.MemberFrame1..4 (.HealthBar / .ManaBar)
--   4) Legacy PartyMemberFrame1..4 (_G["PartyMemberFrameNHealthBar"] / _G["PartyMemberFrameNManaBar"])
local function ResolveFrameBars(frame, legacyIndex)
    if type(frame) ~= "table" then return nil, nil, false end
    local okH, hb, hasContainer, hasPortrait = pcall(function()
        local hbc = frame.HealthBarContainer
        local contHb = (type(hbc) == "table") and hbc.HealthBar or nil
        local bar = frame.healthBar or frame.HealthBar or contHb
        local port = (frame.Portrait ~= nil) or (frame.portrait ~= nil) or (type(hbc) == "table")
        return bar, (type(hbc) == "table"), port
    end)
    local okP, pb = pcall(function()
        local mbc = frame.ManaBarContainer
        local contPb = (type(mbc) == "table") and mbc.ManaBar or nil
        return frame.powerBar or frame.ManaBar or contPb
    end)
    hb = (okH and (not IsSecret(hb)) and type(hb) == "table") and hb or nil
    pb = (okP and (not IsSecret(pb)) and type(pb) == "table") and pb or nil
    local isPortrait = (okH and (hasContainer == true or hasPortrait == true)) or (type(legacyIndex) == "number")
    if (not isPortrait) and hb then
        local okCompact, hasCompactBar = pcall(function() return frame.healthBar ~= nil end)
        if okCompact and hasCompactBar == false then
            isPortrait = true
        end
    end
    if (not hb) and type(legacyIndex) == "number" then
        local lhb = _G["PartyMemberFrame" .. legacyIndex .. "HealthBar"]
        local lpb = _G["PartyMemberFrame" .. legacyIndex .. "ManaBar"]
        if type(lhb) == "table" then hb = lhb end
        if type(lpb) == "table" then pb = lpb end
    end
    return hb, pb, isPortrait == true
end

local function SafeCreateMiniFontString(parent, fontSize, justifyH)
    if type(parent) ~= "table" or type(parent.CreateFontString) ~= "function" then
        return nil
    end
    local ok, fs = pcall(parent.CreateFontString, parent, nil, "OVERLAY", "GameFontNormalSmall")
    if not ok or type(fs) ~= "table" then
        return nil
    end
    if type(fs.SetFont) == "function" and type(_G.STANDARD_TEXT_FONT) == "string" then
        pcall(fs.SetFont, fs, _G.STANDARD_TEXT_FONT, fontSize or 10, "OUTLINE")
    end
    if justifyH and type(fs.SetJustifyH) == "function" then
        pcall(fs.SetJustifyH, fs, justifyH)
    end
    if type(fs.SetWordWrap) == "function" then
        pcall(fs.SetWordWrap, fs, false)
    end
    return fs
end

local function PixelThickness(holder, pxCount)
    local count = (type(pxCount) == "number" and pxCount >= 1) and pxCount or 1
    if _G.PixelUtil and type(_G.PixelUtil.GetNearestPixelSize) == "function" and type(holder.GetEffectiveScale) == "function" then
        local okS, scale = pcall(holder.GetEffectiveScale, holder)
        if okS and (not IsSecret(scale)) and type(scale) == "number" and scale > 0 then
            local okP, sz = pcall(_G.PixelUtil.GetNearestPixelSize, count, scale, 1)
            if okP and (not IsSecret(sz)) and type(sz) == "number" and sz > 0 then
                return sz
            end
        end
    end
    return count
end

local function BuildFourEdges(holder, r, g, b, a, drawLayer, subLevel)
    local edges = {}
    if type(holder.CreateTexture) ~= "function" then
        return edges
    end
    local names = { "top", "bottom", "left", "right" }
    for i = 1, #names do
        local okT, tex = pcall(holder.CreateTexture, holder, nil, drawLayer or "OVERLAY", nil, subLevel or 1)
        if okT and type(tex) == "table" then
            if type(tex.SetColorTexture) == "function" then
                pcall(tex.SetColorTexture, tex, r, g, b, a)
            end
            edges[names[i]] = tex
        end
    end
    return edges
end

local function LayoutFourEdges(holder, edges, thickness)
    if type(edges) ~= "table" then return end
    local t = thickness or 1
    if edges.top then
        pcall(edges.top.ClearAllPoints, edges.top)
        pcall(edges.top.SetPoint, edges.top, "TOPLEFT", holder, "TOPLEFT", 0, 0)
        pcall(edges.top.SetPoint, edges.top, "TOPRIGHT", holder, "TOPRIGHT", 0, 0)
        pcall(edges.top.SetHeight, edges.top, t)
    end
    if edges.bottom then
        pcall(edges.bottom.ClearAllPoints, edges.bottom)
        pcall(edges.bottom.SetPoint, edges.bottom, "BOTTOMLEFT", holder, "BOTTOMLEFT", 0, 0)
        pcall(edges.bottom.SetPoint, edges.bottom, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, 0)
        pcall(edges.bottom.SetHeight, edges.bottom, t)
    end
    if edges.left then
        pcall(edges.left.ClearAllPoints, edges.left)
        pcall(edges.left.SetPoint, edges.left, "TOPLEFT", holder, "TOPLEFT", 0, -t)
        pcall(edges.left.SetPoint, edges.left, "BOTTOMLEFT", holder, "BOTTOMLEFT", 0, t)
        pcall(edges.left.SetWidth, edges.left, t)
    end
    if edges.right then
        pcall(edges.right.ClearAllPoints, edges.right)
        pcall(edges.right.SetPoint, edges.right, "TOPRIGHT", holder, "TOPRIGHT", 0, -t)
        pcall(edges.right.SetPoint, edges.right, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", 0, t)
        pcall(edges.right.SetWidth, edges.right, t)
    end
end

local function SetEdgesColor(edges, r, g, b, a)
    if type(edges) ~= "table" then return end
    for _, key in ipairs({ "top", "bottom", "left", "right" }) do
        local tex = edges[key]
        if type(tex) == "table" and type(tex.SetColorTexture) == "function" then
            pcall(tex.SetColorTexture, tex, r, g, b, a)
        end
    end
end

local function EnsureCurves()
    local model = ns.Domain and ns.Domain.RaidFrameModel
    local ga = ns.Api and ns.Api.GameAdapters
    if not (model and ga and type(ga.BuildColorCurve) == "function") then
        return
    end
    if not UnitRaidFrameAdapter.lowHpCurve then
        local pts = model.BuildHealthCurveSpec("low_alert", 35, 0.95, 0.0)
        UnitRaidFrameAdapter.lowHpCurve = ga.BuildColorCurve(pts)
    end
    if not UnitRaidFrameAdapter.fullFadeVeilCurve then
        -- Dim veil sibling: transparent (0.0) when injured, subtle dark veil (0.42) at full HP
        local veilPts = {
            { x = 0.0,   r = 0.05, g = 0.05, b = 0.07, a = 0.0 },
            { x = 0.992, r = 0.05, g = 0.05, b = 0.07, a = 0.0 },
            { x = 0.999, r = 0.05, g = 0.05, b = 0.07, a = 0.42 },
            { x = 1.0,   r = 0.05, g = 0.05, b = 0.07, a = 0.42 },
        }
        UnitRaidFrameAdapter.fullFadeVeilCurve = ga.BuildColorCurve(veilPts)
    end
end

local LayoutCompactOverlay
local SyncSelectionAndThreatBorder
local HideAllCellIndicators

local function CreateCompactOverlay(frame)
    if overlayByFrame[frame] then
        return overlayByFrame[frame]
    end
    if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then
        return nil
    end
    local ok, holder = pcall(_G.CreateFrame, "Frame", nil, _G.UIParent)
    if not ok or type(holder) ~= "table" then
        return nil
    end
    SyncOverlayStrata(holder, frame, "LOW")
    pcall(holder.EnableMouse, holder, false)

    local edges = BuildFourEdges(holder, 0.04, 0.04, 0.05, 0.95, "OVERLAY", 2)
    local classAccentBar = nil
    local topHighlight = nil
    local separator = nil
    if type(holder.CreateTexture) == "function" then
        local okCA, ca = pcall(holder.CreateTexture, holder, nil, "OVERLAY", nil, 3)
        if okCA and type(ca) == "table" then
            if type(ca.SetColorTexture) == "function" then
                pcall(ca.SetColorTexture, ca, 0.45, 0.55, 0.72, 0.96)
            end
            pcall(ca.Hide, ca)
            classAccentBar = ca
        end
        local okTH, th = pcall(holder.CreateTexture, holder, nil, "OVERLAY", nil, 2)
        if okTH and type(th) == "table" then
            if type(th.SetColorTexture) == "function" then
                pcall(th.SetColorTexture, th, 0.96, 0.98, 1.00, 0.14)
            end
            topHighlight = th
        end
        local okSep, sep = pcall(holder.CreateTexture, holder, nil, "OVERLAY", nil, 2)
        if okSep and type(sep) == "table" then
            if type(sep.SetColorTexture) == "function" then
                pcall(sep.SetColorTexture, sep, 0.04, 0.04, 0.05, 0.92)
            end
            separator = sep
        end
    end

    -- Dedicated sibling frame for ColorCurve <=35% low-health crimson alert
    local lowHpFrame, lowHpEdges = nil, nil
    local okL, lf = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okL and type(lf) == "table" then
        pcall(lf.EnableMouse, lf, false)
        pcall(lf.SetAllPoints, lf, holder)
        pcall(lf.SetAlpha, lf, 0)
        lowHpEdges = BuildFourEdges(lf, 0.94, 0.20, 0.20, 1.0, "OVERLAY", 4)
        lowHpFrame = lf
    end

    -- Dedicated sibling veil for optional 100% full-HP fade (never touches Blizzard frame alpha)
    local fullVeil = nil
    local okF, fv = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okF and type(fv) == "table" then
        pcall(fv.EnableMouse, fv, false)
        pcall(fv.SetAllPoints, fv, holder)
        pcall(fv.SetAlpha, fv, 0)
        if type(fv.CreateTexture) == "function" then
            local okFT, ftex = pcall(fv.CreateTexture, fv, nil, "ARTWORK", nil, 1)
            if okFT and type(ftex) == "table" then
                pcall(ftex.SetAllPoints, ftex, fv)
                if type(ftex.SetColorTexture) == "function" then
                    pcall(ftex.SetColorTexture, ftex, 0.04, 0.04, 0.06, 1.0)
                end
            end
        end
        fullVeil = fv
    end

    -- Dedicated sibling veil for combat 40yd out-of-range dimming
    local rangeVeil = nil
    local okR, rv = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okR and type(rv) == "table" then
        pcall(rv.EnableMouse, rv, false)
        pcall(rv.SetAllPoints, rv, holder)
        pcall(rv.SetAlpha, rv, 0)
        if type(rv.CreateTexture) == "function" then
            local okRT, rtex = pcall(rv.CreateTexture, rv, nil, "ARTWORK", nil, 2)
            if okRT and type(rtex) == "table" then
                pcall(rtex.SetAllPoints, rtex, rv)
                if type(rtex.SetColorTexture) == "function" then
                    pcall(rtex.SetColorTexture, rtex, 0.03, 0.03, 0.05, 1.0)
                end
            end
        end
        rangeVeil = rv
    end

    -- v6.9.8 Cell-Lite: Dispellable debuff colored border + top-right type pill
    local dispelFrame, dispelEdges, dispelBadge, dispelBg, dispelLabel = nil, nil, nil, nil, nil
    local okD, df = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okD and type(df) == "table" then
        pcall(df.EnableMouse, df, false)
        pcall(df.SetAllPoints, df, holder)
        dispelEdges = BuildFourEdges(df, 0.20, 0.60, 1.00, 0.96, "OVERLAY", 6)
        local okDB, db = pcall(_G.CreateFrame, "Frame", nil, df)
        if okDB and type(db) == "table" then
            pcall(db.EnableMouse, db, false)
            pcall(db.SetSize, db, 26, 13)
            pcall(db.SetPoint, db, "TOPRIGHT", df, "TOPRIGHT", -2, -2)
            if type(db.CreateTexture) == "function" then
                local okBG, bg = pcall(db.CreateTexture, db, nil, "BACKGROUND")
                if okBG and type(bg) == "table" then
                    pcall(bg.SetAllPoints, bg, db)
                    if type(bg.SetColorTexture) == "function" then
                        pcall(bg.SetColorTexture, bg, 0.20, 0.60, 1.00, 0.92)
                    end
                    dispelBg = bg
                end
            end
            dispelLabel = SafeCreateMiniFontString(db, 9, "CENTER")
            if dispelLabel then
                pcall(dispelLabel.SetPoint, dispelLabel, "CENTER", db, "CENTER", 0, 0)
                if type(dispelLabel.SetTextColor) == "function" then
                    pcall(dispelLabel.SetTextColor, dispelLabel, 1, 1, 1, 1)
                end
            end
            dispelBadge = db
        end
        pcall(df.Hide, df)
        dispelFrame = df
    end

    -- v6.9.8 Cell-Lite: Missing class party buff micro-icon (top-left, gold rim)
    local missingBuffFrame, missingBuffIcon = nil, nil
    local okMB, mbf = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okMB and type(mbf) == "table" then
        pcall(mbf.EnableMouse, mbf, false)
        pcall(mbf.SetSize, mbf, 15, 15)
        pcall(mbf.SetPoint, mbf, "TOPLEFT", holder, "TOPLEFT", 2, -2)
        if type(mbf.CreateTexture) == "function" then
            local okRim, rim = pcall(mbf.CreateTexture, mbf, nil, "BACKGROUND")
            if okRim and type(rim) == "table" and type(rim.SetColorTexture) == "function" then
                pcall(rim.SetAllPoints, rim, mbf)
                pcall(rim.SetColorTexture, rim, 0.95, 0.78, 0.24, 0.95)
            end
            local okI, ico = pcall(mbf.CreateTexture, mbf, nil, "OVERLAY")
            if okI and type(ico) == "table" then
                pcall(ico.SetPoint, ico, "TOPLEFT", mbf, "TOPLEFT", 1, -1)
                pcall(ico.SetPoint, ico, "BOTTOMRIGHT", mbf, "BOTTOMRIGHT", -1, 1)
                if type(ico.SetTexCoord) == "function" then
                    pcall(ico.SetTexCoord, ico, 0.08, 0.92, 0.08, 0.92)
                end
                missingBuffIcon = ico
            end
        end
        pcall(mbf.Hide, mbf)
        missingBuffFrame = mbf
    end

    -- v6.9.8 / v6.10.4 Cell-Lite: Role/leader micro-tag (탱/힐/장), class fallback tag (전/법/사...), Secret-safe HP%
    local roleLabel = SafeCreateMiniFontString(holder, 9, "LEFT")
    if roleLabel then
        pcall(roleLabel.SetPoint, roleLabel, "TOPLEFT", holder, "TOPLEFT", 19, -2)
        pcall(roleLabel.Hide, roleLabel)
    end

    local classTagLabel = SafeCreateMiniFontString(holder, 9, "LEFT")
    if classTagLabel then
        pcall(classTagLabel.SetPoint, classTagLabel, "TOPLEFT", holder, "TOPLEFT", 6, -2)
        pcall(classTagLabel.Hide, classTagLabel)
    end

    local hpPctLabel = SafeCreateMiniFontString(holder, 9, "RIGHT")
    if hpPctLabel then
        pcall(hpPctLabel.SetPoint, hpPctLabel, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", -3, 2)
        pcall(hpPctLabel.Hide, hpPctLabel)
    end

    local statusPill, statusLabel = nil, nil
    local okSP, sp = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okSP and type(sp) == "table" then
        pcall(sp.EnableMouse, sp, false)
        pcall(sp.SetSize, sp, 32, 14)
        pcall(sp.SetPoint, sp, "CENTER", holder, "CENTER", 0, 0)
        if type(sp.CreateTexture) == "function" then
            local okBg, bg = pcall(sp.CreateTexture, sp, nil, "BACKGROUND")
            if okBg and type(bg) == "table" and type(bg.SetColorTexture) == "function" then
                pcall(bg.SetAllPoints, bg, sp)
                pcall(bg.SetColorTexture, bg, 0.05, 0.06, 0.09, 0.86)
            end
        end
        statusLabel = SafeCreateMiniFontString(sp, 9, "CENTER")
        if statusLabel then
            pcall(statusLabel.SetPoint, statusLabel, "CENTER", sp, "CENTER", 0, 0)
        end
        pcall(sp.Hide, sp)
        statusPill = sp
    end

    local combatDot = nil
    if type(holder.CreateTexture) == "function" then
        local okCD, cd = pcall(holder.CreateTexture, holder, nil, "OVERLAY", nil, 5)
        if okCD and type(cd) == "table" then
            pcall(cd.SetSize, cd, 6, 6)
            pcall(cd.SetPoint, cd, "TOPRIGHT", holder, "TOPRIGHT", -3, -3)
            if type(cd.SetColorTexture) == "function" then
                pcall(cd.SetColorTexture, cd, 0.96, 0.26, 0.22, 0.96)
            end
            pcall(cd.Hide, cd)
            combatDot = cd
        end
    end

    -- v6.9.8 Cell-Lite: Low-mana (<=20%, hysteresis clear >=26%) bottom-right badge + bottom mana strip
    local lowManaPill, lowManaLabel, lowManaStrip = nil, nil, nil
    local okLM, lmp = pcall(_G.CreateFrame, "Frame", nil, holder)
    if okLM and type(lmp) == "table" then
        pcall(lmp.EnableMouse, lmp, false)
        pcall(lmp.SetSize, lmp, 26, 12)
        pcall(lmp.SetPoint, lmp, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", -2, 2)
        if type(lmp.CreateTexture) == "function" then
            local okBg, bg = pcall(lmp.CreateTexture, lmp, nil, "BACKGROUND")
            if okBg and type(bg) == "table" and type(bg.SetColorTexture) == "function" then
                pcall(bg.SetAllPoints, bg, lmp)
                pcall(bg.SetColorTexture, bg, 0.10, 0.24, 0.56, 0.90)
            end
        end
        lowManaLabel = SafeCreateMiniFontString(lmp, 8, "CENTER")
        if lowManaLabel then
            pcall(lowManaLabel.SetPoint, lowManaLabel, "CENTER", lmp, "CENTER", 0, 0)
            pcall(lowManaLabel.SetText, lowManaLabel, "마나")
            if type(lowManaLabel.SetTextColor) == "function" then
                pcall(lowManaLabel.SetTextColor, lowManaLabel, 0.72, 0.90, 1.0, 1)
            end
        end
        pcall(lmp.Hide, lmp)
        lowManaPill = lmp
    end
    if type(holder.CreateTexture) == "function" then
        local okMS, ms = pcall(holder.CreateTexture, holder, nil, "OVERLAY", nil, 5)
        if okMS and type(ms) == "table" then
            pcall(ms.SetPoint, ms, "BOTTOMLEFT", holder, "BOTTOMLEFT", 1, 1)
            pcall(ms.SetPoint, ms, "BOTTOMRIGHT", holder, "BOTTOMRIGHT", -1, 1)
            pcall(ms.SetHeight, ms, 2)
            if type(ms.SetColorTexture) == "function" then
                pcall(ms.SetColorTexture, ms, 0.26, 0.64, 1.00, 0.95)
            end
            pcall(ms.Hide, ms)
            lowManaStrip = ms
        end
    end

    -- v6.9.8 Cell-Lite: Up to 3 corner HoT / shield / defensive micro-icons (bottom-left)
    local cornerSlots = {}
    for cIdx = 1, 3 do
        local okCF, cf = pcall(_G.CreateFrame, "Frame", nil, holder)
        if okCF and type(cf) == "table" then
            pcall(cf.EnableMouse, cf, false)
            pcall(cf.SetSize, cf, 13, 13)
            pcall(cf.SetPoint, cf, "BOTTOMLEFT", holder, "BOTTOMLEFT", 2 + (cIdx - 1) * 14, 2)
            local borderTex, icoTex, cdFrame = nil, nil, nil
            if type(cf.CreateTexture) == "function" then
                local okB, bt = pcall(cf.CreateTexture, cf, nil, "BACKGROUND")
                if okB and type(bt) == "table" and type(bt.SetColorTexture) == "function" then
                    pcall(bt.SetAllPoints, bt, cf)
                    pcall(bt.SetColorTexture, bt, 0.12, 0.80, 0.45, 0.95)
                    borderTex = bt
                end
                local okI, it = pcall(cf.CreateTexture, cf, nil, "OVERLAY")
                if okI and type(it) == "table" then
                    pcall(it.SetPoint, it, "TOPLEFT", cf, "TOPLEFT", 1, -1)
                    pcall(it.SetPoint, it, "BOTTOMRIGHT", cf, "BOTTOMRIGHT", -1, 1)
                    if type(it.SetTexCoord) == "function" then
                        pcall(it.SetTexCoord, it, 0.08, 0.92, 0.08, 0.92)
                    end
                    icoTex = it
                end
            end
            local okCD, cdf = pcall(_G.CreateFrame, "Cooldown", nil, cf, "CooldownFrameTemplate")
            if okCD and type(cdf) == "table" then
                pcall(cdf.SetAllPoints, cdf, cf)
                if type(cdf.SetHideCountdownNumbers) == "function" then
                    pcall(cdf.SetHideCountdownNumbers, cdf, true)
                end
                cdFrame = cdf
            end
            pcall(cf.Hide, cf)
            cornerSlots[cIdx] = { frame = cf, border = borderTex, icon = icoTex, cooldown = cdFrame }
        end
    end

    local rec = {
        holder = holder,
        edges = edges,
        classAccentBar = classAccentBar,
        topHighlight = topHighlight,
        separator = separator,
        lowHpFrame = lowHpFrame,
        lowHpEdges = lowHpEdges,
        fullVeil = fullVeil,
        rangeVeil = rangeVeil,
        dispelFrame = dispelFrame,
        dispelEdges = dispelEdges,
        dispelBadge = dispelBadge,
        dispelBg = dispelBg,
        dispelLabel = dispelLabel,
        missingBuffFrame = missingBuffFrame,
        missingBuffIcon = missingBuffIcon,
        roleLabel = roleLabel,
        classTagLabel = classTagLabel,
        hpPctLabel = hpPctLabel,
        statusPill = statusPill,
        statusLabel = statusLabel,
        combatDot = combatDot,
        lowManaPill = lowManaPill,
        lowManaLabel = lowManaLabel,
        lowManaStrip = lowManaStrip,
        cornerSlots = cornerSlots,
        lowManaActive = false,
        isPortraitStyle = false,
        lastUnit = nil,
        lastGuid = nil,
        fallbackUnit = nil,
        legacyIndex = nil,
        borderState = "normal",
    }
    overlayByFrame[frame] = rec

    if not hookedVisibility[frame] and type(frame.HookScript) == "function" then
        hookedVisibility[frame] = true
        pcall(frame.HookScript, frame, "OnShow", function(f)
            local r = overlayByFrame[f]
            if r and UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                LayoutCompactOverlay(f)
                SyncSelectionAndThreatBorder(f)
                UnitRaidFrameAdapter:RefreshCompactUnitHealth(f)
                UnitRaidFrameAdapter:RefreshCompactUnitCellInfo(f, UnitRaidFrameAdapter.playerCtx)
            end
        end)
        pcall(frame.HookScript, frame, "OnHide", function(f)
            local r = overlayByFrame[f]
            if r then
                if HideAllCellIndicators then
                    HideAllCellIndicators(r)
                end
                pcall(r.holder.Hide, r.holder)
                r.lowManaActive = false
            end
        end)
    end
    return rec
end

local function IsPartyStyleFrame(frame, fallbackUnit)
    if type(fallbackUnit) == "string" and string_find(fallbackUnit, "^party") then
        return true
    end
    if type(frame) == "table" then
        local okN, fname = pcall(function() return type(frame.GetName) == "function" and frame:GetName() or nil end)
        if okN and type(fname) == "string" then
            if string_find(fname, "CompactPartyFrame", 1, true)
                or string_find(fname, "PartyMemberFrame", 1, true)
                or fname == "PartyFrame"
            then
                return true
            end
        end
        local okP, par = pcall(function() return type(frame.GetParent) == "function" and frame:GetParent() or nil end)
        if okP and par ~= nil and (par == _G.PartyFrame or par == _G.CompactPartyFrame) then
            return true
        end
    end
    return false
end

LayoutCompactOverlay = function(frame)
    local rec = overlayByFrame[frame]
    if not rec then return end
    local hb, pb, isPortrait = ResolveFrameBars(frame, rec.legacyIndex)
    if type(hb) ~= "table" then
        pcall(rec.holder.Hide, rec.holder)
        return
    end
    rec.isPortraitStyle = (isPortrait == true)
    local bottomTarget = pb or hb
    local px = PixelThickness(rec.holder, 1)
    local px2 = PixelThickness(rec.holder, 2)
    local px3 = PixelThickness(rec.holder, 3)

    pcall(rec.holder.ClearAllPoints, rec.holder)
    pcall(rec.holder.SetPoint, rec.holder, "TOPLEFT", hb, "TOPLEFT", -px, px)
    pcall(rec.holder.SetPoint, rec.holder, "BOTTOMRIGHT", bottomTarget, "BOTTOMRIGHT", px, -px)
    LayoutFourEdges(rec.holder, rec.edges, px)
    if rec.classAccentBar then
        pcall(rec.classAccentBar.ClearAllPoints, rec.classAccentBar)
        pcall(rec.classAccentBar.SetPoint, rec.classAccentBar, "TOPLEFT", rec.holder, "TOPLEFT", px, -px)
        pcall(rec.classAccentBar.SetPoint, rec.classAccentBar, "BOTTOMLEFT", rec.holder, "BOTTOMLEFT", px, px)
        pcall(rec.classAccentBar.SetWidth, rec.classAccentBar, px3)
    end
    if rec.topHighlight then
        pcall(rec.topHighlight.ClearAllPoints, rec.topHighlight)
        pcall(rec.topHighlight.SetPoint, rec.topHighlight, "TOPLEFT", rec.holder, "TOPLEFT", px + px3, -px)
        pcall(rec.topHighlight.SetPoint, rec.topHighlight, "TOPRIGHT", rec.holder, "TOPRIGHT", -px, -px)
        pcall(rec.topHighlight.SetHeight, rec.topHighlight, px)
    end
    if rec.lowHpFrame and rec.lowHpEdges then
        LayoutFourEdges(rec.lowHpFrame, rec.lowHpEdges, px2)
    end
    if rec.dispelFrame and rec.dispelEdges then
        LayoutFourEdges(rec.dispelFrame, rec.dispelEdges, px2)
    end
    -- Adaptive Cell-Lite anchor geometry: keep portrait bars clean (anchor badges outside right/below)
    if rec.missingBuffFrame then
        pcall(rec.missingBuffFrame.ClearAllPoints, rec.missingBuffFrame)
        if rec.isPortraitStyle then
            pcall(rec.missingBuffFrame.SetPoint, rec.missingBuffFrame, "BOTTOMRIGHT", rec.holder, "TOPRIGHT", 0, 2)
        else
            pcall(rec.missingBuffFrame.SetPoint, rec.missingBuffFrame, "TOPLEFT", rec.holder, "TOPLEFT", px + px3 + 2, -2)
        end
    end
    if rec.dispelBadge then
        pcall(rec.dispelBadge.ClearAllPoints, rec.dispelBadge)
        if rec.isPortraitStyle then
            pcall(rec.dispelBadge.SetPoint, rec.dispelBadge, "LEFT", rec.holder, "RIGHT", 36, 0)
        else
            pcall(rec.dispelBadge.SetPoint, rec.dispelBadge, "TOPRIGHT", rec.dispelFrame, "TOPRIGHT", -2, -2)
        end
    end
    if type(rec.cornerSlots) == "table" then
        for cIdx = 1, #rec.cornerSlots do
            local slot = rec.cornerSlots[cIdx]
            if slot and slot.frame then
                pcall(slot.frame.ClearAllPoints, slot.frame)
                if rec.isPortraitStyle then
                    pcall(slot.frame.SetPoint, slot.frame, "TOPLEFT", rec.holder, "BOTTOMLEFT", (cIdx - 1) * 14, -2)
                else
                    pcall(slot.frame.SetPoint, slot.frame, "BOTTOMLEFT", rec.holder, "BOTTOMLEFT", px + px3 + 2 + (cIdx - 1) * 14, 2)
                end
            end
        end
    end

    if rec.separator then
        if pb then
            pcall(rec.separator.ClearAllPoints, rec.separator)
            pcall(rec.separator.SetPoint, rec.separator, "TOPLEFT", hb, "BOTTOMLEFT", 0, px)
            pcall(rec.separator.SetPoint, rec.separator, "TOPRIGHT", hb, "BOTTOMRIGHT", 0, px)
            pcall(rec.separator.SetHeight, rec.separator, px)
            local okShown, shownVal = pcall(pb.IsShown, pb)
            if okShown then
                if type(rec.separator.SetAlphaFromBoolean) == "function" then
                    pcall(rec.separator.SetAlphaFromBoolean, rec.separator, shownVal, 1, 0)
                elseif not IsSecret(shownVal) then
                    pcall(rec.separator.SetAlpha, rec.separator, shownVal == true and 1 or 0)
                end
            end
        else
            pcall(rec.separator.SetAlpha, rec.separator, 0)
        end
    end

    SyncOverlayStrata(rec.holder, frame, "LOW")
    local hiddenParty = (UnitRaidFrameAdapter.blizzardPartyHidden == true) and IsPartyStyleFrame(frame, rec.fallbackUnit)
    if (not hiddenParty) and SafeIsShown(frame) and UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
        pcall(rec.holder.Show, rec.holder)
    else
        pcall(rec.holder.Hide, rec.holder)
    end
end

SyncSelectionAndThreatBorder = function(frame)
    if IsSecret(frame) or SafeIsForbidden(frame) then return end
    local rec = overlayByFrame[frame]
    if not rec then return end
    if (not UnitRaidFrameAdapter.enabled) or UnitRaidFrameAdapter.opts.yieldedRaid then
        pcall(rec.holder.Hide, rec.holder)
        return
    end
    local unit = SafeFrameUnit(frame, rec.fallbackUnit)
    if not unit then return end

    local isTarget = false
    if type(_G.UnitIsUnit) == "function" then
        local okT, tVal = pcall(_G.UnitIsUnit, unit, "target")
        if okT and (not IsSecret(tVal)) and tVal == true then
            isTarget = true
        end
    end
    local threat = ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.GetUnitThreatSituationSafe(unit) or 0
    if isTarget then
        rec.borderState = "target"
        SetEdgesColor(rec.edges, 0.30, 0.88, 0.50, 0.98)
    elseif threat >= 2 then
        rec.borderState = "aggro"
        SetEdgesColor(rec.edges, 0.94, 0.25, 0.25, 0.98)
    else
        rec.borderState = "normal"
        SetEdgesColor(rec.edges, 0.04, 0.04, 0.05, 0.95)
    end
end

function UnitRaidFrameAdapter:AttachCompactFrame(frame, fallbackUnit, legacyIndex)
    if (not self.enabled) or self.opts.yieldedRaid == true then
        return false
    end
    if IsSecret(frame) or SafeIsForbidden(frame) then
        return false
    end
    local hb = ResolveFrameBars(frame, legacyIndex)
    if type(hb) ~= "table" then
        return false
    end
    local rec = CreateCompactOverlay(frame)
    if not rec then
        return false
    end
    if type(fallbackUnit) == "string" and fallbackUnit ~= "" then
        rec.fallbackUnit = fallbackUnit
    end
    if type(legacyIndex) == "number" then
        rec.legacyIndex = legacyIndex
    end
    LayoutCompactOverlay(frame)
    SyncSelectionAndThreatBorder(frame)
    self:RefreshCompactUnitHealth(frame)
    self:RefreshCompactUnitCellInfo(frame, self.playerCtx)
    return true
end

function UnitRaidFrameAdapter:ScanCompactFrames()
    if (not self.enabled) or self.opts.yieldedRaid == true then
        return 0
    end
    local count = 0
    local seen = {}
    local function TryAttach(f, fallbackUnit, legacyIndex)
        if type(f) ~= "table" or seen[f] then
            return
        end
        seen[f] = true
        if self:AttachCompactFrame(f, fallbackUnit, legacyIndex) then
            count = count + 1
        end
    end
    for i = 1, 5 do
        TryAttach(_G["CompactPartyFrameMember" .. i])
    end
    -- Modern 12.1 PartyFrame.MemberFrame1..4 + PartyMemberFramePool:EnumerateActive() (when raid-style party frames are OFF)
    local partyCont = _G.PartyFrame
    if type(partyCont) == "table" and not SafeIsForbidden(partyCont) then
        for i = 1, 4 do
            local okM, mf = pcall(function() return partyCont["MemberFrame" .. i] end)
            if okM and type(mf) == "table" then
                TryAttach(mf, "party" .. i)
            end
        end
        local okPool, pool = pcall(function() return partyCont.PartyMemberFramePool end)
        if okPool and type(pool) == "table" and type(pool.EnumerateActive) == "function" then
            local okEnum, iter, state, initVal = pcall(pool.EnumerateActive, pool)
            if okEnum and type(iter) == "function" then
                local idx = 0
                local okLoop = pcall(function()
                    for mf in iter, state, initVal do
                        idx = idx + 1
                        if type(mf) == "table" and not SafeIsForbidden(mf) then
                            local layoutIdx = (type(mf.layoutIndex) == "number" and mf.layoutIndex >= 1 and mf.layoutIndex <= 4)
                                and mf.layoutIndex or idx
                            TryAttach(mf, "party" .. layoutIdx)
                        end
                    end
                end)
                if not okLoop then
                    -- Fail-Closed: ignore broken pool iterator without polluting frames
                end
            end
        end
    end
    -- Legacy Classic PartyMemberFrame1..4
    for i = 1, 4 do
        TryAttach(_G["PartyMemberFrame" .. i], "party" .. i, i)
    end
    for i = 1, 40 do
        TryAttach(_G["CompactRaidFrame" .. i])
    end
    for g = 1, 8 do
        for m = 1, 5 do
            TryAttach(_G["CompactRaidGroup" .. g .. "Member" .. m])
        end
    end
    return count
end

local function ApplyHealthPctVisual(rec, hpCur, hpMax, alive, connected, showHealthPct, hasDispel, isLowMana, hasCombatDot)
    if not (rec and rec.hpPctLabel) then return nil end
    local model = ns.Domain and ns.Domain.RaidFrameModel
    if (not showHealthPct) or (not model) or type(model.EvaluateUnitHealthPct) ~= "function" then
        pcall(rec.hpPctLabel.Hide, rec.hpPctLabel)
        return nil
    end
    local eval = model.EvaluateUnitHealthPct(hpCur, hpMax, alive, connected)
    if not eval then
        pcall(rec.hpPctLabel.Hide, rec.hpPctLabel)
        return nil
    end
    pcall(rec.hpPctLabel.SetText, rec.hpPctLabel, eval.text)
    if type(rec.hpPctLabel.SetTextColor) == "function" then
        if eval.low then
            pcall(rec.hpPctLabel.SetTextColor, rec.hpPctLabel, 1.00, 0.36, 0.36, 1.0)
        elseif eval.pct <= 65 then
            pcall(rec.hpPctLabel.SetTextColor, rec.hpPctLabel, 1.00, 0.84, 0.32, 1.0)
        else
            pcall(rec.hpPctLabel.SetTextColor, rec.hpPctLabel, 0.94, 0.97, 0.95, 0.96)
        end
    end
    pcall(rec.hpPctLabel.ClearAllPoints, rec.hpPctLabel)
    if rec.isPortraitStyle then
        if type(rec.hpPctLabel.SetJustifyH) == "function" then
            pcall(rec.hpPctLabel.SetJustifyH, rec.hpPctLabel, "LEFT")
        end
        pcall(rec.hpPctLabel.SetPoint, rec.hpPctLabel, "LEFT", rec.holder, "RIGHT", 4, 4)
        pcall(rec.hpPctLabel.Show, rec.hpPctLabel)
    else
        if type(rec.hpPctLabel.SetJustifyH) == "function" then
            pcall(rec.hpPctLabel.SetJustifyH, rec.hpPctLabel, "RIGHT")
        end
        if not isLowMana then
            pcall(rec.hpPctLabel.SetPoint, rec.hpPctLabel, "BOTTOMRIGHT", rec.holder, "BOTTOMRIGHT", -3, 2)
            pcall(rec.hpPctLabel.Show, rec.hpPctLabel)
        elseif (not hasDispel) and (not hasCombatDot) then
            pcall(rec.hpPctLabel.SetPoint, rec.hpPctLabel, "TOPRIGHT", rec.holder, "TOPRIGHT", -3, -2)
            pcall(rec.hpPctLabel.Show, rec.hpPctLabel)
        else
            pcall(rec.hpPctLabel.Hide, rec.hpPctLabel)
        end
    end
    return eval.pct
end

function UnitRaidFrameAdapter:RefreshCompactUnitHealth(frame)
    local rec = overlayByFrame[frame]
    if not rec then return false end
    local unit = SafeFrameUnit(frame, rec.fallbackUnit)
    if not unit then return false end
    local ga = ns.Api and ns.Api.GameAdapters
    if not ga then return false end
    EnsureCurves()

    local applied = false
    if rec.lowHpFrame then
        if self.opts.lowHealthGlow ~= false and self.lowHpCurve ~= nil then
            applied = ga.ApplyHealthCurveAlphaOpaque(unit, rec.lowHpFrame, self.lowHpCurve) or applied
        else
            pcall(rec.lowHpFrame.SetAlpha, rec.lowHpFrame, 0)
        end
    end
    if rec.fullVeil then
        if self.opts.fullHpFade == true and self.fullFadeVeilCurve ~= nil then
            applied = ga.ApplyHealthCurveAlphaOpaque(unit, rec.fullVeil, self.fullFadeVeilCurve) or applied
        else
            pcall(rec.fullVeil.SetAlpha, rec.fullVeil, 0)
        end
    end
    -- v6.10.4: Live Secret-safe HP% readout (cleanly hides when Secret/dead/offline)
    if rec.hpPctLabel and type(ga.GetUnitHealthSafe) == "function" then
        local showHp = (self.opts.partyHealthPct ~= false) and SafeIsShown(frame)
        local cs = rec.cellState
        local alive = (type(cs) ~= "table") or (cs.statusTag == nil)
        local connected = (type(cs) ~= "table") or (cs.statusTag ~= "오프")
        if showHp and alive and connected then
            local hpCur, hpMax = ga.GetUnitHealthSafe(unit)
            local pct = ApplyHealthPctVisual(
                rec, hpCur, hpMax, true, true, true,
                type(cs) == "table" and cs.dispelType ~= nil,
                rec.lowManaActive == true,
                type(cs) == "table" and cs.combatDot == true
            )
            if type(cs) == "table" then
                cs.hpPct = pct
            end
            if pct ~= nil then applied = true end
        else
            pcall(rec.hpPctLabel.Hide, rec.hpPctLabel)
            if type(cs) == "table" then
                cs.hpPct = nil
            end
        end
    end
    return applied
end

HideAllCellIndicators = function(rec)
    if not rec then return end
    if rec.classAccentBar then pcall(rec.classAccentBar.Hide, rec.classAccentBar) end
    if rec.dispelFrame then pcall(rec.dispelFrame.Hide, rec.dispelFrame) end
    if rec.missingBuffFrame then pcall(rec.missingBuffFrame.Hide, rec.missingBuffFrame) end
    if rec.roleLabel then pcall(rec.roleLabel.Hide, rec.roleLabel) end
    if rec.classTagLabel then pcall(rec.classTagLabel.Hide, rec.classTagLabel) end
    if rec.hpPctLabel then pcall(rec.hpPctLabel.Hide, rec.hpPctLabel) end
    if rec.statusPill then pcall(rec.statusPill.Hide, rec.statusPill) end
    if rec.combatDot then pcall(rec.combatDot.Hide, rec.combatDot) end
    if rec.lowManaPill then pcall(rec.lowManaPill.Hide, rec.lowManaPill) end
    if rec.lowManaStrip then pcall(rec.lowManaStrip.Hide, rec.lowManaStrip) end
    if type(rec.cornerSlots) == "table" then
        for i = 1, #rec.cornerSlots do
            local s = rec.cornerSlots[i]
            if s and s.frame then pcall(s.frame.Hide, s.frame) end
        end
    end
    rec.lowManaActive = false
    rec.lastGuid = nil
    rec.cellState = nil
end

local function ApplyLowManaVisual(rec, snap, showStatusTags)
    local model = ns.Domain and ns.Domain.RaidFrameModel
    if not (rec and model) then return false end
    if (not showStatusTags) or type(snap) ~= "table" then
        rec.lowManaActive = false
        if rec.lowManaPill then pcall(rec.lowManaPill.Hide, rec.lowManaPill) end
        if rec.lowManaStrip then pcall(rec.lowManaStrip.Hide, rec.lowManaStrip) end
        return false
    end
    local res = model.EvaluateLowMana(snap.powerType, snap.powerCur, snap.powerMax, rec.lowManaActive, snap.alive, snap.connected)
    rec.lowManaActive = (res.low == true)
    if res.low == true then
        if rec.lowManaPill then pcall(rec.lowManaPill.Show, rec.lowManaPill) end
        if rec.lowManaStrip then pcall(rec.lowManaStrip.Show, rec.lowManaStrip) end
    else
        if rec.lowManaPill then pcall(rec.lowManaPill.Hide, rec.lowManaPill) end
        if rec.lowManaStrip then pcall(rec.lowManaStrip.Hide, rec.lowManaStrip) end
    end
    return res.low == true
end

function UnitRaidFrameAdapter:SetPlayerContext(ctx)
    self.playerCtx = (type(ctx) == "table") and ctx or {}
end

function UnitRaidFrameAdapter:RefreshCompactUnitCellInfo(frame, playerCtx)
    local rec = overlayByFrame[frame]
    if not rec then return false end
    if (not self.enabled) or self.opts.yieldedRaid == true or not SafeIsShown(frame) then
        HideAllCellIndicators(rec)
        return false
    end
    local unit = SafeFrameUnit(frame, rec.fallbackUnit)
    if not unit then
        HideAllCellIndicators(rec)
        return false
    end
    if rec.lastUnit ~= unit then
        rec.lastUnit = unit
        rec.lastGuid = nil
        rec.lowManaActive = false
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local model = ns.Domain and ns.Domain.RaidFrameModel
    if not (ga and model and type(ga.GetRaidUnitSnapshot) == "function") then
        HideAllCellIndicators(rec)
        return false
    end
    local snap = ga.GetRaidUnitSnapshot(unit)
    if type(snap) ~= "table" then
        HideAllCellIndicators(rec)
        return false
    end
    if snap.guid ~= nil and rec.lastGuid ~= snap.guid then
        rec.lastGuid = snap.guid
        rec.lowManaActive = false
    end

    local ctx = (type(playerCtx) == "table") and playerCtx or (type(self.playerCtx) == "table" and self.playerCtx or {})
    local showMissing = (self.opts.partyBuffMissing ~= false)
    local showDispel = (self.opts.partyDispelAlert ~= false) and (self.opts.yieldedDispel ~= true)
    local showStatus = (self.opts.partyStatusTags ~= false)
    local showCorners = (self.opts.partyCornerAuras ~= false)
    local showClassAccent = (self.opts.partyClassAccent ~= false)
    local showHealthPct = (self.opts.partyHealthPct ~= false)

    -- 0. Always-visible Cell-Lite 3px class-colored left accent bar (C++ opaque primary + Domain RGB fallback)
    local classMeta = (type(model.GetClassMeta) == "function") and model.GetClassMeta(snap.classFile) or nil
    local hasClassAccent = false
    if rec.classAccentBar then
        if showClassAccent then
            local colored = (type(ga.ApplyClassColorOpaque) == "function") and ga.ApplyClassColorOpaque(unit, rec.classAccentBar, 0.96) or false
            if (not colored) and classMeta and type(classMeta.color) == "table" and type(rec.classAccentBar.SetColorTexture) == "function" then
                local c = classMeta.color
                pcall(rec.classAccentBar.SetColorTexture, rec.classAccentBar, c[1], c[2], c[3], 0.96)
                colored = true
            end
            if colored then
                pcall(rec.classAccentBar.Show, rec.classAccentBar)
                hasClassAccent = true
            else
                pcall(rec.classAccentBar.Hide, rec.classAccentBar)
            end
        else
            pcall(rec.classAccentBar.Hide, rec.classAccentBar)
        end
    end

    -- 1. Status tag & role/leader indicator
    local statusEval = model.EvaluateUnitStatus(snap)
    local hasDispel = false
    local dispelEval = nil
    local missingEval = nil
    local cornerList = {}

    -- 2. Dispellable debuff alert (HARMFUL scan only when enabled & player can dispel at least 1 type)
    if showDispel and type(ctx.dispelSet) == "table" and next(ctx.dispelSet) ~= nil and type(ga.ScanUnitAurasForRaidFrame) == "function" then
        local harmful = ga.ScanUnitAurasForRaidFrame(unit, "HARMFUL")
        dispelEval = model.EvaluateDispellableDebuff(harmful, ctx.dispelSet)
    end
    if dispelEval and rec.dispelFrame then
        hasDispel = true
        local col = dispelEval.color or { 0.20, 0.60, 1.00, 0.92 }
        SetEdgesColor(rec.dispelEdges, col[1], col[2], col[3], col[4] or 0.95)
        if rec.dispelBg and type(rec.dispelBg.SetColorTexture) == "function" then
            pcall(rec.dispelBg.SetColorTexture, rec.dispelBg, col[1], col[2], col[3], 0.92)
        end
        if rec.dispelLabel and type(rec.dispelLabel.SetText) == "function" then
            pcall(rec.dispelLabel.SetText, rec.dispelLabel, dispelEval.label)
        end
        pcall(rec.dispelFrame.Show, rec.dispelFrame)
    elseif rec.dispelFrame then
        pcall(rec.dispelFrame.Hide, rec.dispelFrame)
    end

    -- 3. Helpful aura scan (shared between Missing Party Buff & Corner HoTs/Defensives to avoid double C_UnitAuras scan)
    local needHelpful = (showMissing and type(ctx.partyBuffSpec) == "table") or showCorners
    local helpful, helpfulReadable = {}, false
    if needHelpful and type(ga.ScanUnitAurasForRaidFrame) == "function" then
        helpful, helpfulReadable = ga.ScanUnitAurasForRaidFrame(unit, "HELPFUL")
    end

    -- Missing class party buff badge (tri-state Fail-Closed: requires helpfulReadable == true)
    if showMissing and type(ctx.partyBuffSpec) == "table" then
        missingEval = model.EvaluateMissingPartyBuff(ctx.partyBuffSpec, helpful, helpfulReadable, snap)
    end
    if missingEval and rec.missingBuffFrame then
        if rec.missingBuffIcon and type(rec.missingBuffIcon.SetTexture) == "function" then
            pcall(rec.missingBuffIcon.SetTexture, rec.missingBuffIcon, missingEval.icon)
        end
        pcall(rec.missingBuffFrame.Show, rec.missingBuffFrame)
    elseif rec.missingBuffFrame then
        pcall(rec.missingBuffFrame.Hide, rec.missingBuffFrame)
    end

    -- Role/leader micro-tag (탱/힐/장) + always-visible class short tag fallback (전/법/사...) when no role assigned
    local showRoleTag = (showStatus and statusEval.roleTag ~= nil)
    local px = PixelThickness(rec.holder, 1)
    local px3 = PixelThickness(rec.holder, 3)
    local leftBase = hasClassAccent and (px + px3 + 3) or 3
    if showRoleTag and rec.roleLabel then
        pcall(rec.roleLabel.ClearAllPoints, rec.roleLabel)
        if rec.isPortraitStyle then
            pcall(rec.roleLabel.SetPoint, rec.roleLabel, "LEFT", rec.holder, "RIGHT", 4, -5)
        else
            local xOff = missingEval and (leftBase + 16) or leftBase
            pcall(rec.roleLabel.SetPoint, rec.roleLabel, "TOPLEFT", rec.holder, "TOPLEFT", xOff, -2)
        end
        pcall(rec.roleLabel.SetText, rec.roleLabel, statusEval.roleTag)
        local rc = statusEval.roleColor or { 1, 1, 1, 1 }
        if type(rec.roleLabel.SetTextColor) == "function" then
            pcall(rec.roleLabel.SetTextColor, rec.roleLabel, rc[1], rc[2], rc[3], rc[4] or 1)
        end
        pcall(rec.roleLabel.Show, rec.roleLabel)
    elseif rec.roleLabel then
        pcall(rec.roleLabel.Hide, rec.roleLabel)
    end

    local shownClassTag = nil
    if rec.classTagLabel then
        if showClassAccent and (not showRoleTag) and classMeta and type(classMeta.tag) == "string" then
            shownClassTag = classMeta.tag
            pcall(rec.classTagLabel.ClearAllPoints, rec.classTagLabel)
            if rec.isPortraitStyle then
                pcall(rec.classTagLabel.SetPoint, rec.classTagLabel, "LEFT", rec.holder, "RIGHT", 4, -5)
            else
                local xOff = missingEval and (leftBase + 16) or leftBase
                pcall(rec.classTagLabel.SetPoint, rec.classTagLabel, "TOPLEFT", rec.holder, "TOPLEFT", xOff, -2)
            end
            pcall(rec.classTagLabel.SetText, rec.classTagLabel, classMeta.tag)
            local cc = classMeta.color or { 0.85, 0.88, 0.94 }
            if type(rec.classTagLabel.SetTextColor) == "function" then
                pcall(rec.classTagLabel.SetTextColor, rec.classTagLabel, cc[1], cc[2], cc[3], 0.96)
            end
            pcall(rec.classTagLabel.Show, rec.classTagLabel)
        else
            pcall(rec.classTagLabel.Hide, rec.classTagLabel)
        end
    end

    -- Center status pill (오프/유령/사망/부활) & top-right combat micro-dot
    if showStatus and statusEval.tag and rec.statusPill then
        if rec.statusLabel and type(rec.statusLabel.SetText) == "function" then
            pcall(rec.statusLabel.SetText, rec.statusLabel, statusEval.tag)
            local sc = statusEval.color or { 1, 1, 1, 1 }
            if type(rec.statusLabel.SetTextColor) == "function" then
                pcall(rec.statusLabel.SetTextColor, rec.statusLabel, sc[1], sc[2], sc[3], sc[4] or 1)
            end
        end
        pcall(rec.statusPill.Show, rec.statusPill)
    elseif rec.statusPill then
        pcall(rec.statusPill.Hide, rec.statusPill)
    end
    if rec.combatDot then
        if showStatus and statusEval.combatDot and (not hasDispel) then
            pcall(rec.combatDot.Show, rec.combatDot)
        else
            pcall(rec.combatDot.Hide, rec.combatDot)
        end
    end

    -- 4. Corner HoT / Shield / Defensive micro-icons (up to 3)
    if showCorners and snap.alive == true and snap.connected == true then
        cornerList = model.EvaluateCornerAuras(helpful, 3)
    end
    if type(rec.cornerSlots) == "table" then
        for i = 1, #rec.cornerSlots do
            local slot = rec.cornerSlots[i]
            local item = cornerList[i]
            if slot and item then
                if slot.icon and type(slot.icon.SetTexture) == "function" then
                    pcall(slot.icon.SetTexture, slot.icon, item.icon)
                end
                if slot.border and type(slot.border.SetColorTexture) == "function" then
                    if item.kind == "defensive" then
                        pcall(slot.border.SetColorTexture, slot.border, 0.96, 0.76, 0.22, 0.96)
                    elseif item.kind == "shield" then
                        pcall(slot.border.SetColorTexture, slot.border, 0.88, 0.92, 1.00, 0.96)
                    else
                        pcall(slot.border.SetColorTexture, slot.border, 0.18, 0.86, 0.48, 0.96)
                    end
                end
                if slot.cooldown and type(slot.cooldown.SetCooldown) == "function" then
                    if type(item.duration) == "number" and item.duration > 0 and type(item.expirationTime) == "number" and item.expirationTime > 0 then
                        local startT = item.expirationTime - item.duration
                        if startT < 0 then startT = 0 end
                        pcall(slot.cooldown.SetCooldown, slot.cooldown, startT, item.duration)
                    elseif type(slot.cooldown.Clear) == "function" then
                        pcall(slot.cooldown.Clear, slot.cooldown)
                    end
                end
                pcall(slot.frame.Show, slot.frame)
            elseif slot and slot.frame then
                pcall(slot.frame.Hide, slot.frame)
            end
        end
    end

    -- 5. Low-mana warning (with hysteresis) & Secret-safe live HP% readout
    local isLowMana = ApplyLowManaVisual(rec, snap, showStatus)
    local shownCombatDot = (showStatus and statusEval.combatDot and not hasDispel) == true
    local hpPct = ApplyHealthPctVisual(
        rec, snap.hpCur, snap.hpMax, snap.alive, snap.connected,
        showHealthPct and (statusEval.tag == nil),
        hasDispel, isLowMana, shownCombatDot
    )

    rec.cellState = {
        unit = unit,
        classFile = snap.classFile,
        classTag = shownClassTag,
        hasClassAccent = hasClassAccent,
        isPortraitStyle = rec.isPortraitStyle == true,
        hpPct = hpPct,
        missingBuff = missingEval and missingEval.label or nil,
        dispelType = dispelEval and dispelEval.dispelType or nil,
        dispelLabel = dispelEval and dispelEval.label or nil,
        statusTag = statusEval.tag,
        roleTag = statusEval.roleTag,
        combatDot = shownCombatDot,
        lowMana = isLowMana,
        cornerCount = #cornerList,
    }
    return true
end

function UnitRaidFrameAdapter:RefreshCompactUnitPower(frame)
    local rec = overlayByFrame[frame]
    if not rec then return false end
    if (not self.enabled) or self.opts.yieldedRaid == true or not SafeIsShown(frame) then
        ApplyLowManaVisual(rec, nil, false)
        return false
    end
    local unit = SafeFrameUnit(frame, rec.fallbackUnit)
    if not unit then
        ApplyLowManaVisual(rec, nil, false)
        return false
    end
    if rec.lastUnit ~= unit then
        rec.lastUnit = unit
        rec.lastGuid = nil
        rec.lowManaActive = false
    end
    local ga = ns.Api and ns.Api.GameAdapters
    if not (ga and type(ga.GetRaidUnitSnapshot) == "function") then return false end
    local snap = ga.GetRaidUnitSnapshot(unit)
    if type(snap) ~= "table" then
        ApplyLowManaVisual(rec, nil, false)
        return false
    end
    if snap.guid ~= nil and rec.lastGuid ~= snap.guid then
        rec.lastGuid = snap.guid
        rec.lowManaActive = false
    end
    local isLow = ApplyLowManaVisual(rec, snap, self.opts.partyStatusTags ~= false)
    local cs = rec.cellState
    if type(cs) == "table" then
        cs.lowMana = isLow
        if rec.hpPctLabel and self.opts.partyHealthPct ~= false and cs.statusTag == nil then
            cs.hpPct = ApplyHealthPctVisual(
                rec, snap.hpCur, snap.hpMax, snap.alive, snap.connected, true,
                cs.dispelType ~= nil, isLow, cs.combatDot == true
            )
        end
    end
    return true
end

function UnitRaidFrameAdapter:OnUnitAura(unit, playerCtx)
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    if IsSecret(unit) or type(unit) ~= "string" or unit == "" then return 0 end
    local updated = 0
    for f, rec in pairs(overlayByFrame) do
        if f and rec and (not SafeIsForbidden(f)) and SafeFrameUnit(f, rec.fallbackUnit) == unit then
            self:RefreshCompactUnitCellInfo(f, playerCtx)
            updated = updated + 1
        end
    end
    return updated
end

function UnitRaidFrameAdapter:OnUnitStatus(unit, playerCtx)
    return self:OnUnitAura(unit, playerCtx)
end

function UnitRaidFrameAdapter:OnUnitPower(unit)
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    if IsSecret(unit) or type(unit) ~= "string" or unit == "" then return 0 end
    local updated = 0
    for f, rec in pairs(overlayByFrame) do
        if f and rec and (not SafeIsForbidden(f)) and SafeFrameUnit(f, rec.fallbackUnit) == unit then
            self:RefreshCompactUnitPower(f)
            updated = updated + 1
        end
    end
    return updated
end

function UnitRaidFrameAdapter:RefreshAllCellInfo(playerCtx, resetHysteresis)
    if type(playerCtx) == "table" then
        self.playerCtx = playerCtx
    end
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    local updated = 0
    for f, rec in pairs(overlayByFrame) do
        if f and rec and not SafeIsForbidden(f) then
            if resetHysteresis == true then
                rec.lowManaActive = false
            end
            if self:RefreshCompactUnitCellInfo(f, self.playerCtx) then
                updated = updated + 1
            end
        end
    end
    return updated
end

function UnitRaidFrameAdapter:GetFrameCellState(frame)
    local rec = overlayByFrame[frame]
    return rec and rec.cellState or nil
end

function UnitRaidFrameAdapter:OnUnitHealth(unit)
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    if IsSecret(unit) or type(unit) ~= "string" or unit == "" then return 0 end
    local updated = 0
    for f, rec in pairs(overlayByFrame) do
        if f and rec and (not SafeIsForbidden(f)) and SafeFrameUnit(f, rec.fallbackUnit) == unit then
            self:RefreshCompactUnitHealth(f)
            updated = updated + 1
        end
    end
    return updated
end

function UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    local updated = 0
    for f in pairs(overlayByFrame) do
        if f and not SafeIsForbidden(f) then
            SyncSelectionAndThreatBorder(f)
            updated = updated + 1
        end
    end
    return updated
end

function UnitRaidFrameAdapter:RefreshAllRanges(friendlySpellId)
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    local ga = ns.Api and ns.Api.GameAdapters
    if not ga then return 0 end
    local updated = 0
    for f, rec in pairs(overlayByFrame) do
        if rec and rec.rangeVeil and not SafeIsForbidden(f) then
            local unit = SafeFrameUnit(f, rec.fallbackUnit)
            if unit and self.opts.rangeFade ~= false and SafeIsShown(f) then
                local inRange, isSec, rawSec = ga.CheckFriendlyUnitRange(unit, friendlySpellId)
                if isSec and type(rec.rangeVeil.SetAlphaFromBoolean) == "function" then
                    pcall(rec.rangeVeil.SetAlphaFromBoolean, rec.rangeVeil, rawSec, 0, 0.46)
                elseif inRange == false then
                    pcall(rec.rangeVeil.SetAlpha, rec.rangeVeil, 0.46)
                else
                    pcall(rec.rangeVeil.SetAlpha, rec.rangeVeil, 0)
                end
                updated = updated + 1
            else
                pcall(rec.rangeVeil.SetAlpha, rec.rangeVeil, 0)
            end
        end
    end
    return updated
end

function UnitRaidFrameAdapter:ClearAllRangeVeils()
    for _, rec in pairs(overlayByFrame) do
        if rec and rec.rangeVeil then
            pcall(rec.rangeVeil.SetAlpha, rec.rangeVeil, 0)
        end
    end
end

function UnitRaidFrameAdapter:RelayoutAll()
    for f in pairs(overlayByFrame) do
        if f and not SafeIsForbidden(f) then
            LayoutCompactOverlay(f)
        end
    end
end

-- ============================================================================
-- Target / Focus Combat Status Sibling Badge (UIParent-owned, Zero-Taint)
-- ============================================================================

local function EnsureCombatBadge(key, anchorFrame)
    if combatBadges[key] then
        return combatBadges[key]
    end
    if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" or type(anchorFrame) ~= "table" then
        return nil
    end
    local ok, badge = pcall(_G.CreateFrame, "Frame", nil, _G.UIParent)
    if not ok or type(badge) ~= "table" then
        return nil
    end
    SyncOverlayStrata(badge, anchorFrame, "LOW")
    pcall(badge.SetSize, badge, 22, 22)
    pcall(badge.EnableMouse, badge, false)
    pcall(badge.SetPoint, badge, "TOPRIGHT", anchorFrame, "TOPRIGHT", -6, -12)
    if type(anchorFrame.HookScript) == "function" then
        pcall(anchorFrame.HookScript, anchorFrame, "OnHide", function()
            if combatBadges[key] then pcall(combatBadges[key].Hide, combatBadges[key]) end
        end)
    end
    if type(badge.CreateTexture) == "function" then
        local okBg, bg = pcall(badge.CreateTexture, badge, nil, "BACKGROUND")
        if okBg and type(bg) == "table" and type(bg.SetColorTexture) == "function" then
            pcall(bg.SetAllPoints, bg, badge)
            pcall(bg.SetColorTexture, bg, 0.08, 0.04, 0.04, 0.85)
        end
        local okI, ico = pcall(badge.CreateTexture, badge, nil, "OVERLAY")
        if okI and type(ico) == "table" then
            pcall(ico.SetPoint, ico, "TOPLEFT", badge, "TOPLEFT", 2, -2)
            pcall(ico.SetPoint, ico, "BOTTOMRIGHT", badge, "BOTTOMRIGHT", -2, 2)
            if type(ico.SetTexture) == "function" then
                pcall(ico.SetTexture, ico, "Interface\\Icons\\ABILITY_DUALWIELD")
            end
            if type(ico.SetTexCoord) == "function" then
                pcall(ico.SetTexCoord, ico, 0.08, 0.92, 0.08, 0.92)
            end
        end
    end
    pcall(badge.Hide, badge)
    combatBadges[key] = badge
    return badge
end

function UnitRaidFrameAdapter:RefreshCombatBadges()
    local allow = self.enabled and (self.opts.yieldedUnit ~= true) and (self.opts.targetCombatIcon ~= false)
    local ga = ns.Api and ns.Api.GameAdapters
    local targets = {
        { key = "target", unit = "target", frame = _G.TargetFrame },
        { key = "focus",  unit = "focus",  frame = _G.FocusFrame },
    }
    for i = 1, #targets do
        local t = targets[i]
        local badge = combatBadges[t.key]
        if allow and type(t.frame) == "table" and not SafeIsForbidden(t.frame) then
            local inCombat = ga and ga.IsUnitInCombatSafe(t.unit) == true
            if inCombat and SafeIsShown(t.frame) then
                badge = badge or EnsureCombatBadge(t.key, t.frame)
                if badge then
                    SyncOverlayStrata(badge, t.frame, "LOW")
                    pcall(badge.Show, badge)
                end
            elseif badge then
                pcall(badge.Hide, badge)
            end
        elseif badge then
            pcall(badge.Hide, badge)
        end
    end
end

-- ============================================================================
-- Player Dispellable Debuff Glow (12.1 CustomAuraContainerTemplate + C++ Pulse)
-- ============================================================================

local function AttachPulseAnimation(frame)
    if type(frame.CreateAnimationGroup) ~= "function" then
        return nil
    end
    local okG, ag = pcall(frame.CreateAnimationGroup, frame)
    if not okG or type(ag) ~= "table" then return nil end
    pcall(ag.SetLooping, ag, "REPEAT")
    if type(ag.CreateAnimation) == "function" then
        local ok1, a1 = pcall(ag.CreateAnimation, ag, "Alpha")
        if ok1 and type(a1) == "table" then
            pcall(a1.SetFromAlpha, a1, 0.95)
            pcall(a1.SetToAlpha, a1, 0.30)
            pcall(a1.SetDuration, a1, 0.55)
            pcall(a1.SetOrder, a1, 1)
        end
        local ok2, a2 = pcall(ag.CreateAnimation, ag, "Alpha")
        if ok2 and type(a2) == "table" then
            pcall(a2.SetFromAlpha, a2, 0.30)
            pcall(a2.SetToAlpha, a2, 0.95)
            pcall(a2.SetDuration, a2, 0.55)
            pcall(a2.SetOrder, a2, 2)
        end
    end
    pcall(ag.Play, ag)
    return ag
end

function UnitRaidFrameAdapter:EnsurePlayerDispelGlow()
    local function applyDispelGlow()
        local allow = UnitRaidFrameAdapter.enabled
            and (UnitRaidFrameAdapter.opts.yieldedDispel ~= true)
            and (UnitRaidFrameAdapter.opts.playerDispelGlow ~= false)
        if not allow then
            if dispelGlowContainer then
                pcall(dispelGlowContainer.SetEnabled, dispelGlowContainer, false)
                pcall(dispelGlowContainer.Hide, dispelGlowContainer)
            end
            return false
        end
        if dispelGlowContainer then
            pcall(dispelGlowContainer.SetEnabled, dispelGlowContainer, true)
            pcall(dispelGlowContainer.Show, dispelGlowContainer)
            return true
        end
        if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" or type(_G.PlayerFrame) ~= "table" then
            return false
        end
        local ok, container = pcall(_G.CreateFrame, "AuraContainer", nil, _G.UIParent, "CustomAuraContainerTemplate")
        if not ok or type(container) ~= "table" or type(container.AddAuraSlot) ~= "function" then
            return false
        end
        pcall(container.SetSize, container, 1, 1)
        pcall(container.SetPoint, container, "CENTER", _G.PlayerFrame, "CENTER", 0, 0)
        pcall(container.SetEnabled, container, false)
        if type(container.SetEditModePreviewEnabled) == "function" then
            pcall(container.SetEditModePreviewEnabled, container, false)
        end
        local dispelTypes = (ns.Domain and ns.Domain.RaidFrameModel and ns.Domain.RaidFrameModel.DISPEL_TYPES) or {}
        for i = 1, #dispelTypes do
            local info = dispelTypes[i]
            pcall(container.AddAuraSlot, container, info.name, "HARMFUL|DISPELLABLE", {
                candidateFilters = { includeDispelTypes = { [info.name] = true } },
                initializeFrame = function(auraFrame)
                    pcall(auraFrame.SetSize, auraFrame, 1, 1)
                    pcall(auraFrame.SetPoint, auraFrame, "CENTER", _G.PlayerFrame, "CENTER", 0, 0)
                    if type(auraFrame.SetHideTooltipInCombat) == "function" then
                        pcall(auraFrame.SetHideTooltipInCombat, auraFrame, true)
                    end
                    local okH, host = pcall(_G.CreateFrame, "Frame", nil, auraFrame)
                    if okH and type(host) == "table" then
                        pcall(host.SetPoint, host, "TOPLEFT", _G.PlayerFrame, "TOPLEFT", 16, -12)
                        pcall(host.SetPoint, host, "BOTTOMRIGHT", _G.PlayerFrame, "BOTTOMRIGHT", -10, 12)
                        local r, g, b, a = info.color[1], info.color[2], info.color[3], info.color[4]
                        if _G.AuraUtil and type(_G.AuraUtil.GetAuraBorderColor) == "function" then
                            local okCol, colObj = pcall(_G.AuraUtil.GetAuraBorderColor, info.name)
                            if okCol and type(colObj) == "table" and type(colObj.GetRGBA) == "function" then
                                local okRGBA, cr, cg, cb, ca = pcall(colObj.GetRGBA, colObj)
                                if okRGBA and (not IsSecret(cr)) and type(cr) == "number" then
                                    r, g, b, a = cr, cg, cb, ca or 0.92
                                end
                            end
                        end
                        local edges = BuildFourEdges(host, r, g, b, a, "OVERLAY", 5)
                        LayoutFourEdges(host, edges, 3)
                        AttachPulseAnimation(host)
                    end
                end,
            })
        end
        if type(container.SetUnit) == "function" then
            pcall(container.SetUnit, container, "player")
        end
        pcall(container.SetEnabled, container, true)
        pcall(container.Show, container)
        dispelGlowContainer = container
        return true
    end

    if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
        local okQ = ns.Secure.CombatQueue:RunOrDefer("raid:dispelGlow", applyDispelGlow)
        return okQ == true
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false
    end
    return applyDispelGlow()
end

-- ============================================================================
-- Lifecycle: ApplyConfig / HideAll / InstallHooks
-- ============================================================================

function UnitRaidFrameAdapter:HideAll()
    for _, rec in pairs(overlayByFrame) do
        if rec then
            HideAllCellIndicators(rec)
            pcall(rec.holder.Hide, rec.holder)
        end
    end
    for _, badge in pairs(combatBadges) do
        pcall(badge.Hide, badge)
    end
    if dispelGlowContainer then
        local function hideGlow()
            if dispelGlowContainer and (not UnitRaidFrameAdapter.enabled or UnitRaidFrameAdapter.opts.yieldedDispel == true or UnitRaidFrameAdapter.opts.playerDispelGlow == false) then
                pcall(dispelGlowContainer.SetEnabled, dispelGlowContainer, false)
                pcall(dispelGlowContainer.Hide, dispelGlowContainer)
            end
        end
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("raid:dispelGlow", hideGlow)
        elseif not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat()) then
            hideGlow()
        end
    end
end

function UnitRaidFrameAdapter:ApplyConfig(opts)
    opts = (type(opts) == "table") and opts or {}
    self.opts = opts
    self.enabled = (opts.enabled ~= false)

    if not self.enabled then
        self:HideAll()
        return false
    end

    EnsureCurves()

    if not opts.yieldedRaid then
        if type(_G.hooksecurefunc) == "function" then
            if (not hookedUnitSetup) and type(_G.DefaultCompactUnitFrameSetup) == "function" then
                local ok = pcall(_G.hooksecurefunc, "DefaultCompactUnitFrameSetup", function(frame)
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        UnitRaidFrameAdapter:AttachCompactFrame(frame)
                    end
                end)
                if ok then hookedUnitSetup = true end
            end
            if (not hookedMiniSetup) and type(_G.DefaultCompactMiniFrameSetup) == "function" then
                local ok = pcall(_G.hooksecurefunc, "DefaultCompactMiniFrameSetup", function(frame)
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        UnitRaidFrameAdapter:AttachCompactFrame(frame)
                    end
                end)
                if ok then hookedMiniSetup = true end
            end
            if (not hookedSelection) and type(_G.CompactUnitFrame_UpdateSelectionHighlight) == "function" then
                local ok = pcall(_G.hooksecurefunc, "CompactUnitFrame_UpdateSelectionHighlight", function(frame)
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        SyncSelectionAndThreatBorder(frame)
                    end
                end)
                if ok then hookedSelection = true end
            end
            if (not self._hookedSetUnit) and type(_G.CompactUnitFrame_SetUnit) == "function" then
                local ok = pcall(_G.hooksecurefunc, "CompactUnitFrame_SetUnit", function(frame)
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        if overlayByFrame[frame] then
                            LayoutCompactOverlay(frame)
                            SyncSelectionAndThreatBorder(frame)
                            UnitRaidFrameAdapter:RefreshCompactUnitHealth(frame)
                            UnitRaidFrameAdapter:RefreshCompactUnitCellInfo(frame, UnitRaidFrameAdapter.playerCtx)
                        end
                    end
                end)
                if ok then self._hookedSetUnit = true end
            end
            if (not hookedPartyUpdate) and type(_G.PartyFrame) == "table" and type(_G.PartyFrame.UpdatePartyFrames) == "function" then
                local ok = pcall(_G.hooksecurefunc, _G.PartyFrame, "UpdatePartyFrames", function()
                    if UnitRaidFrameAdapter.blizzardPartyHidden then
                        UnitRaidFrameAdapter:SetBlizzardPartyHidden(true)
                        return
                    end
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        UnitRaidFrameAdapter:ScanCompactFrames()
                        UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
                    end
                end)
                if ok then hookedPartyUpdate = true end
            end
            if (not hookedLegacyPartyUpdate) and type(_G.PartyMemberFrame_UpdateMember) == "function" then
                local ok = pcall(_G.hooksecurefunc, "PartyMemberFrame_UpdateMember", function(frame)
                    if UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                        if type(frame) == "table" and not SafeIsForbidden(frame) then
                            local idx = (type(frame.GetID) == "function") and select(2, pcall(frame.GetID, frame)) or nil
                            if type(idx) == "number" and idx >= 1 and idx <= 4 then
                                UnitRaidFrameAdapter:AttachCompactFrame(frame, "party" .. idx, idx)
                            else
                                UnitRaidFrameAdapter:AttachCompactFrame(frame)
                            end
                        end
                    end
                end)
                if ok then hookedLegacyPartyUpdate = true end
            end
        end
        local containers = { _G.CompactPartyFrame, _G.CompactRaidFrameContainer, _G.PartyFrame }
        for ci = 1, #containers do
            local cont = containers[ci]
            if type(cont) == "table" and (not hookedVisibility[cont]) and type(cont.HookScript) == "function" then
                hookedVisibility[cont] = true
                pcall(cont.HookScript, cont, "OnHide", function()
                    UnitRaidFrameAdapter:RelayoutAll()
                end)
                pcall(cont.HookScript, cont, "OnShow", function()
                    UnitRaidFrameAdapter:ScanCompactFrames()
                    UnitRaidFrameAdapter:RelayoutAll()
                    UnitRaidFrameAdapter:RefreshAllCellInfo(UnitRaidFrameAdapter.playerCtx)
                end)
            end
        end
        if type(opts.playerCtx) == "table" then
            self.playerCtx = opts.playerCtx
        end
        self:ScanCompactFrames()
        for f in pairs(overlayByFrame) do
            if f and not SafeIsForbidden(f) then
                LayoutCompactOverlay(f)
                self:RefreshCompactUnitHealth(f)
                self:RefreshCompactUnitCellInfo(f, self.playerCtx)
            end
        end
    else
        for _, rec in pairs(overlayByFrame) do
            if rec then
                HideAllCellIndicators(rec)
                pcall(rec.holder.Hide, rec.holder)
            end
        end
    end

    self:RefreshCombatBadges()
    self:EnsurePlayerDispelGlow()
    return true
end

-- v6.13.0: Zero-Taint OOC suppression for Blizzard default PartyFrame / CompactPartyFrame / PartyMemberFrame1..4
-- when ForeverSuite's independent Cell/IRF3 PartyGridHud is active (never calls SetScript or mutates frame fields).
local hookedPartySuppress = setmetatable({}, { __mode = "k" })
local suppressedPartyFrames = setmetatable({}, { __mode = "k" })
local origMouseByFrame = setmetatable({}, { __mode = "k" })

local function IsFrameObject(frame)
    local t = type(frame)
    return t == "table" or t == "userdata"
end

local function HideOwnPartyOverlays()
    for f, ov in pairs(overlayByFrame) do
        if ov and ov.holder and IsPartyStyleFrame(f, ov.fallbackUnit) then
            pcall(ov.holder.Hide, ov.holder)
        end
    end
end

local function ApplyFrameHideState(frame, hidden, allowMouseMutation)
    if (not IsFrameObject(frame)) or SafeIsForbidden(frame) then
        return false
    end
    if type(frame.SetAlpha) == "function" then
        pcall(frame.SetAlpha, frame, hidden and 0 or 1)
    end
    if allowMouseMutation ~= false and type(frame.EnableMouse) == "function" then
        if hidden then
            if origMouseByFrame[frame] == nil then
                if type(frame.IsMouseEnabled) == "function" then
                    local okM, wasEnabled = pcall(frame.IsMouseEnabled, frame)
                    if okM and type(wasEnabled) == "boolean" then
                        origMouseByFrame[frame] = wasEnabled
                    else
                        origMouseByFrame[frame] = true
                    end
                else
                    origMouseByFrame[frame] = true
                end
            end
            if origMouseByFrame[frame] == true then
                pcall(frame.EnableMouse, frame, false)
            end
        else
            local orig = origMouseByFrame[frame]
            origMouseByFrame[frame] = nil
            if orig ~= nil then
                pcall(frame.EnableMouse, frame, orig == true)
            elseif type(frame.IsMouseEnabled) ~= "function" then
                pcall(frame.EnableMouse, frame, true)
            end
        end
    end
    if hidden then
        suppressedPartyFrames[frame] = true
    else
        suppressedPartyFrames[frame] = nil
    end
    -- v6.16.1: Route overlay restore through LayoutCompactOverlay so enabled/yieldedRaid gates are never bypassed
    local ov = overlayByFrame[frame]
    if ov and ov.holder then
        if hidden and type(ov.holder.Hide) == "function" then
            pcall(ov.holder.Hide, ov.holder)
        elseif not hidden then
            LayoutCompactOverlay(frame)
        end
    end
    return true
end

local ApplyBlizzardPartyHiddenNow

local function HookSuppressOnce(frame)
    if (not IsFrameObject(frame)) or hookedPartySuppress[frame] or type(frame.HookScript) ~= "function" then
        return
    end
    hookedPartySuppress[frame] = true
    pcall(frame.HookScript, frame, "OnShow", function(fr)
        if UnitRaidFrameAdapter.blizzardPartyHidden then
            -- SetAlpha(0) and hiding addon-owned overlays are 100% combat-legal (prevents mid-combat pop-back!)
            ApplyFrameHideState(fr, true, false)
            HideOwnPartyOverlays()
            if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
                UnitRaidFrameAdapter:SetBlizzardPartyHidden(true)
            else
                ApplyBlizzardPartyHiddenNow(true)
            end
        end
    end)
end

ApplyBlizzardPartyHiddenNow = function(hidden)
    local inCombat = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat()
    if hidden then
        -- Always hide addon-owned party overlays immediately (combat-legal!)
        HideOwnPartyOverlays()
    end
    if inCombat then
        -- Combat-legal alpha symmetry: hide OR restore alpha immediately without touching EnableMouse
        if hidden then
            if IsFrameObject(_G.PartyFrame) and not SafeIsForbidden(_G.PartyFrame) then
                ApplyFrameHideState(_G.PartyFrame, true, false)
            end
            if IsFrameObject(_G.CompactPartyFrame) and not SafeIsForbidden(_G.CompactPartyFrame) then
                ApplyFrameHideState(_G.CompactPartyFrame, true, false)
            end
            for i = 1, 4 do
                local leg = _G["PartyMemberFrame" .. tostring(i)]
                if IsFrameObject(leg) and not SafeIsForbidden(leg) then
                    ApplyFrameHideState(leg, true, false)
                end
            end
        else
            local toRestore = {}
            for f in pairs(suppressedPartyFrames) do
                toRestore[#toRestore + 1] = f
            end
            for i = 1, #toRestore do
                ApplyFrameHideState(toRestore[i], false, false)
            end
            if IsFrameObject(_G.PartyFrame) and not SafeIsForbidden(_G.PartyFrame) then
                ApplyFrameHideState(_G.PartyFrame, false, false)
            end
            if IsFrameObject(_G.CompactPartyFrame) and not SafeIsForbidden(_G.CompactPartyFrame) then
                ApplyFrameHideState(_G.CompactPartyFrame, false, false)
            end
        end
        return false
    end
    local pf = _G.PartyFrame
    if IsFrameObject(pf) and not SafeIsForbidden(pf) then
        ApplyFrameHideState(pf, hidden, true)
        if hidden then HookSuppressOnce(pf) end
        for i = 1, 4 do
            local mem = pf["MemberFrame" .. tostring(i)]
            if IsFrameObject(mem) then
                ApplyFrameHideState(mem, hidden, true)
                if hidden then HookSuppressOnce(mem) end
            end
        end
        -- Modern 12.1 PartyFrame.PartyMemberFramePool active members
        local okPool, pool = pcall(function() return pf.PartyMemberFramePool end)
        if okPool and type(pool) == "table" and type(pool.EnumerateActive) == "function" then
            local okEnum, iter, state, initVal = pcall(pool.EnumerateActive, pool)
            if okEnum and type(iter) == "function" then
                pcall(function()
                    for mf in iter, state, initVal do
                        if IsFrameObject(mf) and not SafeIsForbidden(mf) then
                            ApplyFrameHideState(mf, hidden, true)
                            if hidden then HookSuppressOnce(mf) end
                        end
                    end
                end)
            end
        end
    end
    local cpf = _G.CompactPartyFrame
    if IsFrameObject(cpf) and not SafeIsForbidden(cpf) then
        ApplyFrameHideState(cpf, hidden, true)
        if hidden then HookSuppressOnce(cpf) end
        if IsFrameObject(_G.CompactPartyFrameTitle) then
            ApplyFrameHideState(_G.CompactPartyFrameTitle, hidden, false)
        end
        if IsFrameObject(_G.CompactPartyFrameBorderFrame) then
            ApplyFrameHideState(_G.CompactPartyFrameBorderFrame, hidden, false)
        end
        for i = 1, 5 do
            local mem = _G["CompactPartyFrameMember" .. tostring(i)]
            if IsFrameObject(mem) then
                ApplyFrameHideState(mem, hidden, true)
                if hidden then HookSuppressOnce(mem) end
            end
            local pet = _G["CompactPartyFramePet" .. tostring(i)]
            if IsFrameObject(pet) then
                ApplyFrameHideState(pet, hidden, true)
                if hidden then HookSuppressOnce(pet) end
            end
        end
    end
    for i = 1, 4 do
        local leg = _G["PartyMemberFrame" .. tostring(i)]
        if IsFrameObject(leg) then
            ApplyFrameHideState(leg, hidden, true)
            if hidden then HookSuppressOnce(leg) end
        end
    end
    -- Symmetric restore of every frame previously suppressed (even if pool changed)
    if not hidden then
        local toRestore = {}
        for f in pairs(suppressedPartyFrames) do
            toRestore[#toRestore + 1] = f
        end
        for i = 1, #toRestore do
            ApplyFrameHideState(toRestore[i], false, true)
        end
    end
    return true
end

function UnitRaidFrameAdapter:SetBlizzardPartyHidden(hidden)
    local wantHide = (hidden == true)
    self.blizzardPartyHidden = wantHide
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        -- Apply combat-legal immediate alpha + addon-overlay suppression right away, defer EnableMouse/pool sweep
        ApplyBlizzardPartyHiddenNow(wantHide)
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("raid:hideBlizzParty", function()
                ApplyBlizzardPartyHiddenNow(UnitRaidFrameAdapter.blizzardPartyHidden == true)
            end)
        end
        return false, "IN_COMBAT"
    end
    return ApplyBlizzardPartyHiddenNow(wantHide)
end

function UnitRaidFrameAdapter:GetStats()
    local tracked = 0
    for _ in pairs(overlayByFrame) do
        tracked = tracked + 1
    end
    return {
        enabled = self.enabled == true,
        trackedCount = tracked,
        hooksInstalled = (hookedUnitSetup or hookedMiniSetup or hookedSelection) == true,
        hasLowHpCurve = self.lowHpCurve ~= nil,
        hasFullFadeCurve = self.fullFadeVeilCurve ~= nil,
        hasDispelGlow = dispelGlowContainer ~= nil,
    }
end
