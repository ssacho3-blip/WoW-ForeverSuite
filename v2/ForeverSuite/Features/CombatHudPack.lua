-- Module: Features/CombatHudPack.lua
-- Responsibility: KPI-10 Combat & Utility HUD Pack (Combo Points pips, Target Range Display, Short Buff Expiry Bar,
--                 and On-Screen Clock; all UIParent-owned, zero-taint, 0% idle CPU when inactive/disabled).
-- Layer: Features (uses UI/Widgets + Domain/CombatHudModel + Api/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local string_format = string.format
local tostring = tostring

local CombatHudPack = {
    comboFrame = nil,
    comboPips = {},
    rangeFrame = nil,
    rangeLabel = nil,
    rangeTicker = nil,
    buffFrame = nil,
    buffLabels = {},
    buffTicker = nil,
    buffBindings = {},
    knownShortAuraIds = {},
    knownLongAuraIds = {},
    clockFrame = nil,
    clockLabel = nil,
    clockTicker = nil,
    initialized = false,
}
ns.Features.CombatHudPack = CombatHudPack

local function ToneColor(tone)
    if tone == "SUCCESS" then return T.SEMANTIC.SUCCESS end
    if tone == "GOLD" then return T.TEXT.GOLD end
    if tone == "WARN" then return T.SEMANTIC.WARN end
    if tone == "DANGER" then return T.SEMANTIC.DANGER end
    return T.TEXT.PRIMARY
end

function CombatHudPack:Init()
    if self.initialized then return end
    self.initialized = true

    -- 1. Combo Points HUD (v5.0 Borderless Floating 5 Sculpted Gem Orbs + Additive Halo on 5CP; fixes B7!)
    local cf = W.HudFloating(_G.UIParent, 186, 30, "ForeverSuiteComboHud", T.ELEVATION.L0_HUD)
    cf:SetRadialScrim(0.42, 0.03, 0.025, 0.04)
    cf:EnableMouse(false)
    for i = 1, 5 do
        local xOff = 8 + (i - 1) * 30
        local glow = cf:CreateTexture(nil, "BACKGROUND", nil, -1)
        glow:SetSize(36, 36)
        glow:SetPoint("LEFT", cf, "LEFT", xOff - 4, 0)
        if type(glow.SetTexture) == "function" then
            pcall(glow.SetTexture, glow, (T.UI_ART and T.UI_ART.gemGlow) or T.MEDIA.WHITE)
        end
        if type(glow.SetBlendMode) == "function" then
            pcall(glow.SetBlendMode, glow, "ADD")
        end
        glow:Hide()

        local gem = cf:CreateTexture(nil, "ARTWORK")
        gem:SetSize(28, 28)
        gem:SetPoint("LEFT", cf, "LEFT", xOff, 0)
        if type(gem.SetTexture) == "function" then
            pcall(gem.SetTexture, gem, (T.UI_ART and T.UI_ART.gemEmpty) or T.MEDIA.WHITE)
        end
        self.comboPips[i] = { tex = gem, glow = glow, lit = false }
    end
    local comboNum = W.Label(cf, "", "heading", T.TEXT.GOLD, { justifyH = "CENTER", outline = "OUTLINE" })
    comboNum:SetPoint("RIGHT", cf, "RIGHT", -6, 0)
    self.comboCountLbl = comboNum
    cf:Hide()
    self.comboFrame = cf
    ns.UI.HudLayout:Register("comboHud", cf, {
        point = "CENTER",
        relPoint = "CENTER",
        x = 0,
        y = -116,
    }, "콤보 포인트 HUD")

    -- 2. Target Range Display HUD (v5.0 Borderless Floating Typography + Soft Radial Scrim)
    local rf = W.HudFloating(_G.UIParent, 136, 24, "ForeverSuiteRangeHud", T.ELEVATION.L0_HUD)
    rf:SetRadialScrim(0.44, 0.03, 0.03, 0.04)
    rf:EnableMouse(false)
    local rLbl = W.Label(rf, "", "heading", T.TEXT.PRIMARY, { justifyH = "CENTER", wordWrap = false, outline = "OUTLINE" })
    rLbl:SetPoint("CENTER", rf, "CENTER", 0, 0)
    rf:Hide()
    self.rangeFrame = rf
    self.rangeLabel = rLbl
    ns.UI.HudLayout:Register("rangeHud", rf, {
        point = "CENTER",
        relPoint = "CENTER",
        x = 0,
        y = -148,
    }, "대상 사거리 HUD")

    -- 3. Short Buff Expiry Bar (v5.0 Borderless Floating WeakAuras-style Countdown Bars)
    local bf = W.HudFloating(_G.UIParent, 200, 96, "ForeverSuiteShortBuffHud", T.ELEVATION.L0_HUD)
    bf:SetRadialScrim(0.32, 0.03, 0.03, 0.04)
    bf:EnableMouse(false)
    self.buffBars = {}
    self.buffTimeLabels = {}
    for i = 1, 4 do
        local track = W.StatusBarTrack(bf, 184, 16)
        track:SetPoint("TOPLEFT", bf, "TOPLEFT", 8, -(8 + (i - 1) * 20))
        track:Hide()
        self.buffBars[i] = track
        local tLbl = W.Label(bf, "", "small", T.TEXT.GOLD, { justifyH = "RIGHT", wordWrap = false, outline = "OUTLINE" })
        tLbl:SetPoint("TOPRIGHT", bf, "TOPRIGHT", -10, -(9 + (i - 1) * 20))
        tLbl:SetWidth(48)
        self.buffTimeLabels[i] = tLbl
        local lbl = W.Label(bf, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
        lbl:SetPoint("TOPLEFT", bf, "TOPLEFT", 12, -(9 + (i - 1) * 20))
        lbl:SetPoint("TOPRIGHT", tLbl, "TOPLEFT", -4, 0)
        self.buffLabels[i] = lbl
    end
    bf:Hide()
    self.buffFrame = bf
    ns.UI.HudLayout:Register("shortBuffHud", bf, {
        point = "CENTER",
        relPoint = "CENTER",
        x = 206,
        y = -72,
    }, "단기 버프 만료 HUD")

    -- 4. On-Screen Compact Clock (v5.0 Borderless Floating Typography like GodJohnson ScreenClock208)
    local clf = W.HudFloating(_G.UIParent, 174, 24, "ForeverSuiteClockHud", T.ELEVATION.L0_HUD)
    clf:SetRadialScrim(0.42, 0.03, 0.03, 0.04)
    local cLbl = W.Label(clf, "", "mono", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false, outline = "OUTLINE" })
    cLbl:SetPoint("CENTER", clf, "CENTER", 0, 0)
    clf:Hide()
    self.clockFrame = clf
    self.clockLabel = cLbl
    ns.UI.HudLayout:Register("clockHud", clf, {
        point = "TOPRIGHT",
        relPoint = "TOPRIGHT",
        x = -24,
        y = -216,
    }, "온스크린 시계")
    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("clockHud", clf, { requireShift = true })
    end

    self:RefreshAll()
end

function CombatHudPack:RefreshCombo()
    if not self.comboFrame then return end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return end
    if ns.Api.ProfileStore:Get("combat", "showComboHud") == false then
        self.comboFrame:Hide()
        return
    end
    local pts, maxP = ns.Api.GameAdapters.GetComboPointsSafe()
    local st = ns.Domain.CombatHudModel.EvaluateComboPoints(pts, maxP)
    if not st.active then
        self.comboFrame:Hide()
        return
    end
    local litPath = (T.UI_ART and T.UI_ART.gemLit) or T.MEDIA.WHITE
    local emptyPath = (T.UI_ART and T.UI_ART.gemEmpty) or T.MEDIA.WHITE
    for i = 1, 5 do
        local pip = self.comboPips[i]
        local isLit = (i <= st.count)
        pip.lit = isLit
        if isLit then
            if type(pip.tex.SetTexture) == "function" then
                pcall(pip.tex.SetTexture, pip.tex, litPath)
            end
            if type(pip.tex.SetVertexColor) == "function" then
                if st.isFull then
                    pcall(pip.tex.SetVertexColor, pip.tex, 1.00, 0.42, 0.24, 1.00)
                else
                    pcall(pip.tex.SetVertexColor, pip.tex, 1.00, 0.92, 0.62, 1.00)
                end
            end
            if pip.glow then
                if st.isFull then
                    if type(pip.glow.SetVertexColor) == "function" then
                        pcall(pip.glow.SetVertexColor, pip.glow, 1.00, 0.55, 0.18, 0.85)
                    end
                    pip.glow:Show()
                else
                    pip.glow:Hide()
                end
            end
        else
            if type(pip.tex.SetTexture) == "function" then
                pcall(pip.tex.SetTexture, pip.tex, emptyPath)
            end
            if type(pip.tex.SetVertexColor) == "function" then
                pcall(pip.tex.SetVertexColor, pip.tex, 0.72, 0.68, 0.64, 0.85)
            end
            if pip.glow then pip.glow:Hide() end
        end
    end
    if self.comboCountLbl then
        self.comboCountLbl:SetText(tostring(st.count))
        local nc = st.isFull and T.SEMANTIC.DANGER or T.TEXT.GOLD
        self.comboCountLbl:SetTextColor(nc[1], nc[2], nc[3], 1)
    end
    self.comboFrame:Show()
end

local CLASS_HOSTILE_RANGE_SPELLS = {
    MAGE    = { 133, 116 },
    WARLOCK = { 686, 172 },
    PRIEST  = { 585, 589 },
    HUNTER  = { 75, 1978, 3044 },
    DRUID   = { 5176, 8921 },
    SHAMAN  = { 403, 8042 },
    PALADIN = { 20271 },
    WARRIOR = { 100, 355, 78 },
    ROGUE   = { 2764, 1752 },
}

local CLASS_FRIENDLY_RANGE_SPELLS = {
    PRIEST  = { 2050, 2061, 139, 17, 1243 },
    PALADIN = { 635, 19750, 19740, 19742 },
    DRUID   = { 5185, 774, 1126 },
    SHAMAN  = { 331, 8004 },
    MAGE    = { 1459, 475 },
    WARLOCK = { 5697 },
}

local function ProbeSpellListInRange(spellList, unit)
    if type(spellList) ~= "table" then return nil end
    for i = 1, #spellList do
        local res = ns.Api.GameAdapters.IsSpellInRangeSafe(spellList[i], unit)
        if res ~= nil then
            return res
        end
    end
    return nil
end

function CombatHudPack:StopRangeTicker()
    if self.rangeTicker then
        ns.Api.GameAdapters.CancelTicker(self.rangeTicker)
        self.rangeTicker = nil
    end
end

function CombatHudPack:RefreshRange(inCombatOverride)
    if not self.rangeFrame then return end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return end
    local inCombat = (inCombatOverride == true) or (inCombatOverride == nil and ns.Api.SafeAPI.InCombat())
    if ns.Api.ProfileStore:Get("combat", "showRangeHud") == false then
        self:StopRangeTicker()
        self.rangeFrame:Hide()
        return
    end
    -- I3: In combat (when CheckInteractDistance is skipped), use combat-safe C_Spell.IsSpellInRange!
    -- v6.17.5: Support friendly healing/buff range spells for healers targeting allies in combat.
    if inCombat then
        local cls = ns.Api.GameAdapters.GetPlayerClass()
        local isHostile = nil
        if type(ns.Api.GameAdapters.IsTargetHostileSafe) == "function" then
            isHostile = ns.Api.GameAdapters.IsTargetHostileSafe()
        end
        local inRange = nil
        if cls then
            if isHostile == false then
                inRange = ProbeSpellListInRange(CLASS_FRIENDLY_RANGE_SPELLS[cls], "target")
            elseif isHostile == true then
                inRange = ProbeSpellListInRange(CLASS_HOSTILE_RANGE_SPELLS[cls], "target")
            else
                inRange = ProbeSpellListInRange(CLASS_HOSTILE_RANGE_SPELLS[cls], "target")
                if inRange == nil then
                    inRange = ProbeSpellListInRange(CLASS_FRIENDLY_RANGE_SPELLS[cls], "target")
                end
            end
        end
        if inRange == nil then
            self:StopRangeTicker()
            self.rangeFrame:Hide()
            return
        end
        local c = inRange and T.SEMANTIC.SUCCESS or T.SEMANTIC.DANGER
        local prefix = (isHostile == false) and "치유 " or ""
        self.rangeLabel:SetText(inRange and (prefix .. "사거리 내 V") or (prefix .. "사거리 밖 X"))
        self.rangeLabel:SetTextColor(c[1], c[2], c[3], 1)
        self.rangeFrame:Show()
        if not self.rangeTicker then
            self.rangeTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
                CombatHudPack:RefreshRange()
            end)
        end
        return
    end
    local hasT, d10, d11, d28a, d28b = ns.Api.GameAdapters.GetTargetRangeFlags()
    local res = ns.Domain.CombatHudModel.ClassifyTargetRange(hasT, d10, d11, d28a, d28b)
    if not res then
        self:StopRangeTicker()
        self.rangeFrame:Hide()
        return
    end
    local c = ToneColor(res.tone)
    self.rangeLabel:SetText(res.label)
    self.rangeLabel:SetTextColor(c[1], c[2], c[3], 1)
    self.rangeFrame:Show()
    if not self.rangeTicker then
        self.rangeTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
            CombatHudPack:RefreshRange()
        end)
    end
end

local function ClearBuffBinding(bindings, slotIdx)
    if type(bindings) ~= "table" then return end
    local rec = bindings[slotIdx]
    if type(rec) == "table" and type(rec.binding) == "table" then
        if type(rec.binding.Cancel) == "function" then
            pcall(rec.binding.Cancel, rec.binding)
        elseif type(rec.binding.Unbind) == "function" then
            pcall(rec.binding.Unbind, rec.binding)
        end
    end
    bindings[slotIdx] = nil
end

function CombatHudPack:ClearAllBuffBindings()
    if type(self.buffBindings) ~= "table" then
        self.buffBindings = {}
        return
    end
    for i = 1, 4 do
        ClearBuffBinding(self.buffBindings, i)
    end
end

function CombatHudPack:StopBuffTicker()
    if self.buffTicker then
        ns.Api.GameAdapters.CancelTicker(self.buffTicker)
        self.buffTicker = nil
    end
end

function CombatHudPack:RefreshShortBuffs()
    if not self.buffFrame then return end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return end
    if ns.Api.ProfileStore:Get("combat", "showShortBuffHud") == false then
        self:StopBuffTicker()
        self:ClearAllBuffBindings()
        self.buffFrame:Hide()
        return
    end
    local now = ns.Api.GameAdapters.GetMonotonicTime()
    local auras = ns.Api.GameAdapters.GetPlayerHelpfulAuras()

    self.knownShortAuraIds = self.knownShortAuraIds or {}
    self.knownLongAuraIds = self.knownLongAuraIds or {}
    self.buffBindings = self.buffBindings or {}

    local seenInst = {}
    for _, a in ipairs(auras) do
        if type(a) == "table" and a.auraInstanceID ~= nil then
            local instId = a.auraInstanceID
            seenInst[instId] = true
            if a.durationSecret ~= true and type(a.duration) == "number" then
                local expiringSoon = (type(now) == "number" and type(a.expirationTime) == "number"
                    and a.expirationTime > now and (a.expirationTime - now) <= 30)
                if a.duration <= 0 or (a.duration > 60 and not expiringSoon) then
                    self.knownLongAuraIds[instId] = true
                    self.knownShortAuraIds[instId] = nil
                else
                    self.knownShortAuraIds[instId] = {
                        name = a.name,
                        duration = a.duration,
                        expirationTime = a.expirationTime,
                    }
                    self.knownLongAuraIds[instId] = nil
                end
            end
        end
    end
    for instId in pairs(self.knownShortAuraIds) do
        if not seenInst[instId] then self.knownShortAuraIds[instId] = nil end
    end
    for instId in pairs(self.knownLongAuraIds) do
        if not seenInst[instId] then self.knownLongAuraIds[instId] = nil end
    end

    local list = ns.Domain.CombatHudModel.FilterShortBuffs(auras, now, 30, 4, {
        allowSecretDuration = true,
        knownShortIds = self.knownShortAuraIds,
        knownLongIds = self.knownLongAuraIds,
    })
    if #list == 0 then
        self:StopBuffTicker()
        self:ClearAllBuffBindings()
        self.buffFrame:Hide()
        return
    end
    local durAdapter = ns.Api and ns.Api.Adapters and ns.Api.Adapters.Duration
    local needsNumericTicker = false
    for i = 1, 4 do
        local b = list[i]
        local lbl = self.buffLabels[i]
        local tLbl = self.buffTimeLabels and self.buffTimeLabels[i]
        local bar = self.buffBars and self.buffBars[i]
        if b then
            local c = b.urgent and T.SEMANTIC.DANGER or T.TEXT.GOLD
            local boundNative = false
            local existing = self.buffBindings[i]
            if tLbl and durAdapter and type(durAdapter.BindAuraDuration) == "function" and b.auraInstanceID ~= nil then
                if existing and existing.auraInstanceID == b.auraInstanceID then
                    boundNative = true
                else
                    ClearBuffBinding(self.buffBindings, i)
                    local okBind, binding = durAdapter.BindAuraDuration("player", b.auraInstanceID, tLbl)
                    if okBind == true then
                        boundNative = true
                        self.buffBindings[i] = { auraInstanceID = b.auraInstanceID, binding = binding }
                    end
                end
            else
                ClearBuffBinding(self.buffBindings, i)
            end

            local hasRem = (type(b.remaining) == "number")
            if hasRem then
                needsNumericTicker = true
            end
            if tLbl then
                lbl:SetText(tostring(b.name))
                if not boundNative then
                    if hasRem then
                        tLbl:SetText(string_format("%.1fs", b.remaining))
                    else
                        tLbl:SetText("활성")
                    end
                end
                tLbl:SetTextColor(c[1], c[2], c[3], 1)
                tLbl:Show()
            else
                if hasRem then
                    lbl:SetText(string_format("%s  %.1fs", tostring(b.name), b.remaining))
                else
                    lbl:SetText(tostring(b.name))
                end
            end
            lbl:SetTextColor(c[1], c[2], c[3], 1)
            lbl:Show()
            if bar then
                local progress = hasRem and math.min(1, math.max(0.04, b.remaining / 30)) or 1.0
                bar:SetProgress(progress, { c[1], c[2], c[3], 0.42 }, 184)
                bar:Show()
            end
        else
            ClearBuffBinding(self.buffBindings, i)
            lbl:SetText("")
            lbl:Hide()
            if tLbl then tLbl:SetText(""); tLbl:Hide() end
            if bar then bar:Hide() end
        end
    end
    self.buffFrame:SetHeight(16 + (#list * 20))
    self.buffFrame:Show()
    if needsNumericTicker then
        if not self.buffTicker then
            self.buffTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
                CombatHudPack:RefreshShortBuffs()
            end)
        end
    else
        self:StopBuffTicker()
    end
end

function CombatHudPack:StopClockTicker()
    if self.clockTicker then
        ns.Api.GameAdapters.CancelTicker(self.clockTicker)
        self.clockTicker = nil
    end
end

function CombatHudPack:RefreshClock()
    if not self.clockFrame then return end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return end
    if ns.Api.ProfileStore:Get("ui", "showScreenClock") ~= true then
        self:StopClockTicker()
        self.clockFrame:Hide()
        return
    end
    local lh, lm, sh, sm = ns.Api.GameAdapters.GetClockInfo()
    self.clockLabel:SetText(ns.Domain.CombatHudModel.FormatClockText(lh, lm, sh, sm))
    self.clockFrame:Show()
    if not self.clockTicker then
        self.clockTicker = ns.Api.GameAdapters.StartTicker(1.0, function()
            CombatHudPack:RefreshClock()
        end)
    end
end

function CombatHudPack:RefreshAll()
    self:RefreshCombo()
    self:RefreshRange()
    self:RefreshShortBuffs()
    self:RefreshClock()
end
