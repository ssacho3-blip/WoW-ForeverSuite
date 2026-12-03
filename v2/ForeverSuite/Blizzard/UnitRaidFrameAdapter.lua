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

local function SafeFrameUnit(frame)
    if type(frame) ~= "table" then return nil end
    local ok, u = pcall(function() return frame.unit end)
    if not ok or IsSecret(u) or type(u) ~= "string" or u == "" then
        return nil
    end
    if string_find(u, "nameplate", 1, true) then
        return nil
    end
    return u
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

    local rec = {
        holder = holder,
        edges = edges,
        separator = separator,
        lowHpFrame = lowHpFrame,
        lowHpEdges = lowHpEdges,
        fullVeil = fullVeil,
        rangeVeil = rangeVeil,
        borderState = "normal",
    }
    overlayByFrame[frame] = rec

    if not hookedVisibility[frame] and type(frame.HookScript) == "function" then
        hookedVisibility[frame] = true
        pcall(frame.HookScript, frame, "OnShow", function(f)
            local r = overlayByFrame[f]
            if r and UnitRaidFrameAdapter.enabled and not UnitRaidFrameAdapter.opts.yieldedRaid then
                pcall(r.holder.Show, r.holder)
            end
        end)
        pcall(frame.HookScript, frame, "OnHide", function(f)
            local r = overlayByFrame[f]
            if r then
                pcall(r.holder.Hide, r.holder)
            end
        end)
    end
    return rec
end

local function LayoutCompactOverlay(frame)
    local rec = overlayByFrame[frame]
    if not rec then return end
    local hb = frame.healthBar
    if type(hb) ~= "table" then
        pcall(rec.holder.Hide, rec.holder)
        return
    end
    local pb = (type(frame.powerBar) == "table") and frame.powerBar or nil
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
    local unit = SafeFrameUnit(frame)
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

function UnitRaidFrameAdapter:AttachCompactFrame(frame)
    if (not self.enabled) or self.opts.yieldedRaid == true then
        return false
    end
    if IsSecret(frame) or SafeIsForbidden(frame) then
        return false
    end
    if type(frame.healthBar) ~= "table" then
        return false
    end
    local rec = CreateCompactOverlay(frame)
    if not rec then
        return false
    end
    LayoutCompactOverlay(frame)
    SyncSelectionAndThreatBorder(frame)
    self:RefreshCompactUnitHealth(frame)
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
    local unit = SafeFrameUnit(frame)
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

function UnitRaidFrameAdapter:OnUnitHealth(unit)
    if (not self.enabled) or self.opts.yieldedRaid == true then return 0 end
    if IsSecret(unit) or type(unit) ~= "string" or unit == "" then return 0 end
    local updated = 0
    for f in pairs(overlayByFrame) do
        if f and not SafeIsForbidden(f) and SafeFrameUnit(f) == unit then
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
            local unit = SafeFrameUnit(f)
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
                        end
                    end
                end)
                if ok then self._hookedSetUnit = true end
            end
        end
        local containers = { _G.CompactPartyFrame, _G.CompactRaidFrameContainer }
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
        self:ScanCompactFrames()
        for f in pairs(overlayByFrame) do
            if f and not SafeIsForbidden(f) then
                LayoutCompactOverlay(f)
                self:RefreshCompactUnitHealth(f)
            end
        end
    else
        for _, rec in pairs(overlayByFrame) do
            if rec then pcall(rec.holder.Hide, rec.holder) end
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
