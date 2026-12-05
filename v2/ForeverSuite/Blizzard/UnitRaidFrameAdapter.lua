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

-- Resolves healthBar and powerBar across all 3 Blizzard party/raid frame variants without touching Blizzard frame fields:
--   1) CompactPartyFrameMember1..5 / CompactRaidFrame1..40 (.healthBar / .powerBar)
--   2) Modern 12.1 PartyFrame.MemberFrame1..4 (.HealthBar / .ManaBar)
--   3) Legacy PartyMemberFrame1..4 (_G["PartyMemberFrameNHealthBar"] / _G["PartyMemberFrameNManaBar"])
local function ResolveFrameBars(frame, legacyIndex)
    if type(frame) ~= "table" then return nil, nil end
    local okH, hb = pcall(function() return frame.healthBar or frame.HealthBar end)
    local okP, pb = pcall(function() return frame.powerBar or frame.ManaBar end)
    hb = (okH and (not IsSecret(hb)) and type(hb) == "table") and hb or nil
    pb = (okP and (not IsSecret(pb)) and type(pb) == "table") and pb or nil
    if (not hb) and type(legacyIndex) == "number" then
        local lhb = _G["PartyMemberFrame" .. legacyIndex .. "HealthBar"]
        local lpb = _G["PartyMemberFrame" .. legacyIndex .. "ManaBar"]
        if type(lhb) == "table" then hb = lhb end
        if type(lpb) == "table" then pb = lpb end
    end
    return hb, pb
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
    local separator = nil
    if type(holder.CreateTexture) == "function" then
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

    -- v6.9.8 Cell-Lite: Role / leader micro-tag (탱/힐/장), center status pill (오프/유령/사망/부활), combat dot
    local roleLabel = SafeCreateMiniFontString(holder, 9, "LEFT")
    if roleLabel then
        pcall(roleLabel.SetPoint, roleLabel, "TOPLEFT", holder, "TOPLEFT", 19, -2)
        pcall(roleLabel.Hide, roleLabel)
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
        statusPill = statusPill,
        statusLabel = statusLabel,
        combatDot = combatDot,
        lowManaPill = lowManaPill,
        lowManaLabel = lowManaLabel,
        lowManaStrip = lowManaStrip,
        cornerSlots = cornerSlots,
        lowManaActive = false,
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
                pcall(r.holder.Show, r.holder)
                UnitRaidFrameAdapter:RefreshCompactUnitCellInfo(f, UnitRaidFrameAdapter.playerCtx)
            end
        end)
        pcall(frame.HookScript, frame, "OnHide", function(f)
            local r = overlayByFrame[f]
            if r then
                pcall(r.holder.Hide, r.holder)
                r.lowManaActive = false
            end
        end)
    end
    return rec
end

local function LayoutCompactOverlay(frame)
    local rec = overlayByFrame[frame]
    if not rec then return end
    local hb, pb = ResolveFrameBars(frame, rec.legacyIndex)
    if type(hb) ~= "table" then
        pcall(rec.holder.Hide, rec.holder)
        return
    end
    local bottomTarget = pb or hb
    local px = PixelThickness(rec.holder, 1)
    local px2 = PixelThickness(rec.holder, 2)

    pcall(rec.holder.ClearAllPoints, rec.holder)
    pcall(rec.holder.SetPoint, rec.holder, "TOPLEFT", hb, "TOPLEFT", -px, px)
    pcall(rec.holder.SetPoint, rec.holder, "BOTTOMRIGHT", bottomTarget, "BOTTOMRIGHT", px, -px)
    LayoutFourEdges(rec.holder, rec.edges, px)
    if rec.lowHpFrame and rec.lowHpEdges then
        LayoutFourEdges(rec.lowHpFrame, rec.lowHpEdges, px2)
    end
    if rec.dispelFrame and rec.dispelEdges then
        LayoutFourEdges(rec.dispelFrame, rec.dispelEdges, px2)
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
    if SafeIsShown(frame) and UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
        pcall(rec.holder.Show, rec.holder)
    else
        pcall(rec.holder.Hide, rec.holder)
    end
end

local function SyncSelectionAndThreatBorder(frame)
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
    for i = 1, 5 do
        local f = _G["CompactPartyFrameMember" .. i]
        if type(f) == "table" and self:AttachCompactFrame(f) then
            count = count + 1
        end
    end
    -- Modern 12.1 EditMode PartyFrame.MemberFrame1..4 (when raid-style party frames are OFF)
    local partyCont = _G.PartyFrame
    if type(partyCont) == "table" and not SafeIsForbidden(partyCont) then
        for i = 1, 4 do
            local okM, mf = pcall(function() return partyCont["MemberFrame" .. i] end)
            if okM and type(mf) == "table" and self:AttachCompactFrame(mf, "party" .. i) then
                count = count + 1
            end
        end
    end
    -- Legacy Classic PartyMemberFrame1..4
    for i = 1, 4 do
        local f = _G["PartyMemberFrame" .. i]
        if type(f) == "table" and self:AttachCompactFrame(f, "party" .. i, i) then
            count = count + 1
        end
    end
    for i = 1, 40 do
        local f = _G["CompactRaidFrame" .. i]
        if type(f) == "table" and self:AttachCompactFrame(f) then
            count = count + 1
        end
    end
    for g = 1, 8 do
        for m = 1, 5 do
            local f = _G["CompactRaidGroup" .. g .. "Member" .. m]
            if type(f) == "table" and self:AttachCompactFrame(f) then
                count = count + 1
            end
        end
    end
    return count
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
    return applied
end

local function HideAllCellIndicators(rec)
    if not rec then return end
    if rec.dispelFrame then pcall(rec.dispelFrame.Hide, rec.dispelFrame) end
    if rec.missingBuffFrame then pcall(rec.missingBuffFrame.Hide, rec.missingBuffFrame) end
    if rec.roleLabel then pcall(rec.roleLabel.Hide, rec.roleLabel) end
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

    -- Role/leader micro-tag (shifts left if missing-buff icon is hidden so no empty gap)
    if showStatus and statusEval.roleTag and rec.roleLabel then
        local xOff = missingEval and 19 or 3
        pcall(rec.roleLabel.ClearAllPoints, rec.roleLabel)
        pcall(rec.roleLabel.SetPoint, rec.roleLabel, "TOPLEFT", rec.holder, "TOPLEFT", xOff, -2)
        pcall(rec.roleLabel.SetText, rec.roleLabel, statusEval.roleTag)
        local rc = statusEval.roleColor or { 1, 1, 1, 1 }
        if type(rec.roleLabel.SetTextColor) == "function" then
            pcall(rec.roleLabel.SetTextColor, rec.roleLabel, rc[1], rc[2], rc[3], rc[4] or 1)
        end
        pcall(rec.roleLabel.Show, rec.roleLabel)
    elseif rec.roleLabel then
        pcall(rec.roleLabel.Hide, rec.roleLabel)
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

    -- 5. Low-mana warning (with hysteresis)
    local isLowMana = ApplyLowManaVisual(rec, snap, showStatus)

    rec.cellState = {
        unit = unit,
        missingBuff = missingEval and missingEval.label or nil,
        dispelType = dispelEval and dispelEval.dispelType or nil,
        dispelLabel = dispelEval and dispelEval.label or nil,
        statusTag = statusEval.tag,
        roleTag = statusEval.roleTag,
        combatDot = (showStatus and statusEval.combatDot and not hasDispel) == true,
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
    if type(rec.cellState) == "table" then
        rec.cellState.lowMana = isLow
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
                    UnitRaidFrameAdapter:RelayoutAll()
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
