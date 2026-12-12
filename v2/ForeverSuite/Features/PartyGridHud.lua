-- Module: Features/PartyGridHud.lua
-- Responsibility: ForeverSuite v6.14.0 Cell / DandersFrames-grade Independent Party Grid HUD
--                 - Clean 128x56 (vertical) / 124x58 (horizontal) 5-slot grid with 2px spacing
--                 - Whisper-clean hover-fade handle (exact 128px width matching grid, zero protrusion)
--                   with subtle [⚙] gear toggle opening a sleek floating Party Tools popover
--                   (세로/가로, 준비확인, 풀10, 버프보고, 던전리셋 + graphical 8-mark raid icons)
--                 - 12.1 Secret-Safe native StatusBar animation + Zero-Taint OOC Blizzard PartyFrame hide
-- Layer: Features (uses UI/Widgets + Domain/PartyGridModel + Secure/PartyUnitButtonFactory + Api/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local type = type
local pcall = pcall
local tostring = tostring
local math_floor = math.floor

local ANCHOR_W = 128
local ANCHOR_H = 16
local RANGE_TICK_SEC = 0.50
local HEAL_PRED_THROTTLE_SEC = 0.10
local RAID_MARK_TEX = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"

local PartyGridHud = {
    anchorFrame = nil,
    gearBtn = nil,
    orientBtn = nil,
    toolsPopup = nil,
    markPopup = nil, -- alias to toolsPopup for backward test compatibility
    markBtns = {},
    previewMode = false,
    rangeTicker = nil,
    _healPredAt = {},
    playerCtx = { partyBuffSpec = nil, dispelSet = {} },
}
ns.Features.PartyGridHud = PartyGridHud

local function IsYieldedRaid()
    return ns.Bridges and ns.Bridges.BridgeHost
        and type(ns.Bridges.BridgeHost.IsFeatureYielded) == "function"
        and ns.Bridges.BridgeHost:IsFeatureYielded("raid_frame_skin") == true
end

local function IsEnabled()
    if ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.IsAllHudsEnabled) == "function" then
        if not ns.UI.HudLayout:IsAllHudsEnabled() then
            return false
        end
    end
    if IsYieldedRaid() then
        return false
    end
    return ns.Api.ProfileStore:Get("combat", "showPartyGrid") ~= false
end

local function IsInPartyOnly()
    local ga = ns.Api and ns.Api.GameAdapters
    if not ga then return false end
    local inGroup = (type(ga.IsInGroupSafe) == "function") and ga.IsInGroupSafe() or false
    if not inGroup then return false end
    local isRaid = (type(ga.IsInRaidSafe) == "function") and ga.IsInRaidSafe() or false
    return not isRaid
end

local function SafeReadUnitExists(unit)
    if unit == "player" then return true end
    if type(_G.UnitExists) ~= "function" then return false end
    local v = ns.Api.SafeAPI.SafeRead(_G.UnitExists, unit)
    return v ~= ns.Api.SafeAPI.UNAVAILABLE and (v == true or v == 1)
end

local function SafeReadUnitInRange(unit)
    if unit == "player" then return true end
    if type(_G.UnitInRange) == "function" then
        local ok, inRange, checked = pcall(_G.UnitInRange, unit)
        if ok and (not ns.Api.SafeAPI.IsSecret(inRange)) and (not ns.Api.SafeAPI.IsSecret(checked)) then
            if checked == false then
                return true
            end
            return inRange == true or inRange == 1
        end
    end
    return true
end

local function SafeReadIsTarget(unit)
    if type(_G.UnitIsUnit) ~= "function" then return false end
    local v = ns.Api.SafeAPI.SafeRead(_G.UnitIsUnit, unit, "target")
    return v ~= ns.Api.SafeAPI.UNAVAILABLE and (v == true or v == 1)
end

local function SafeReadThreatStatus(unit)
    if type(_G.UnitThreatSituation) ~= "function" then return 0 end
    local v = ns.Api.SafeAPI.SafeRead(_G.UnitThreatSituation, unit)
    if v ~= ns.Api.SafeAPI.UNAVAILABLE and type(v) == "number" then
        return v
    end
    return 0
end

local function SafeReadIncomingRes(unit)
    if type(_G.UnitHasIncomingResurrection) ~= "function" then return false end
    local v = ns.Api.SafeAPI.SafeRead(_G.UnitHasIncomingResurrection, unit)
    return v ~= ns.Api.SafeAPI.UNAVAILABLE and (v == true or v == 1)
end

local function SafeReadRaidTargetIndex(unit)
    if type(_G.GetRaidTargetIndex) ~= "function" then return nil end
    local v = ns.Api.SafeAPI.SafeRead(_G.GetRaidTargetIndex, unit)
    if v ~= ns.Api.SafeAPI.UNAVAILABLE and type(v) == "number" and v >= 1 and v <= 8 then
        return math_floor(v)
    end
    return nil
end

local function MaskPlainNumber(v)
    if type(v) == "number" and not ns.Api.SafeAPI.IsSecret(v) then
        return v
    end
    return nil
end

local function CollectRawLiveBars(unit, wantHealPredict, wantManaLock)
    local raw = {}
    if type(_G.UnitHealth) == "function" and type(_G.UnitHealthMax) == "function" then
        local okC, hc = pcall(_G.UnitHealth, unit)
        local okM, hm = pcall(_G.UnitHealthMax, unit)
        -- WoW 12.1 Secret Values forbid `~= nil` direct comparison; type() returns plain string safely
        if okC and okM and type(hc) ~= "nil" and type(hm) ~= "nil" then
            raw.hpCur = hc
            raw.hpMax = hm
        end
    end
    if type(_G.UnitPower) == "function" and type(_G.UnitPowerMax) == "function" then
        local okC, pc = pcall(_G.UnitPower, unit)
        local okM, pm = pcall(_G.UnitPowerMax, unit)
        if okC and okM and type(pc) ~= "nil" and type(pm) ~= "nil" then
            raw.powerCur = pc
            raw.powerMax = pm
        end
    end
    local ga = ns.Api and ns.Api.GameAdapters
    if wantManaLock and ga and type(ga.CollectRawUnitMana) == "function" then
        local mc, mm = ga.CollectRawUnitMana(unit)
        if type(mc) ~= "nil" and type(mm) ~= "nil" then
            raw.manaCur = mc
            raw.manaMax = mm
        end
    end
    if wantHealPredict and ga and type(ga.CollectRawHealPrediction) == "function" then
        local pred = ga.CollectRawHealPrediction(unit)
        if type(pred) == "table" then
            if type(pred.inHeal) ~= "nil" then
                raw.inHeal = pred.inHeal
            end
            if type(pred.absorb) ~= "nil" then
                raw.absorb = pred.absorb
            end
        end
    end
    return raw
end

local function GetVisualEvalOptions()
    return {
        lockMana = ns.Api.ProfileStore:Get("combat", "partyGridLockMana") ~= false,
        showHealPredict = ns.Api.ProfileStore:Get("combat", "partyGridShowHealPredict") ~= false,
    }
end

local function CollectLiveUnitSnapshot(unit, auraCache, rescanAuras)
    if not SafeReadUnitExists(unit) then
        return { exists = false, unit = unit }
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local snap = (ga and type(ga.GetRaidUnitSnapshot) == "function") and ga.GetRaidUnitSnapshot(unit) or {}
    if type(snap) ~= "table" then snap = {} end

    local name = unit
    if type(_G.UnitName) == "function" then
        local okN, rawN = pcall(_G.UnitName, unit)
        if okN and (not ns.Api.SafeAPI.IsSecret(rawN)) and type(rawN) == "string" and rawN ~= "" then
            name = rawN
        end
    end

    local cached = (type(auraCache) == "table") and auraCache[unit] or nil
    local helpful, harmful, aurasReadable
    if (not rescanAuras) and type(cached) == "table" then
        helpful = cached.helpful
        harmful = cached.harmful
        aurasReadable = cached.readable == true
    else
        local hReadable, dReadable = false, false
        helpful, harmful = {}, {}
        if ga and type(ga.ScanUnitAurasForRaidFrame) == "function" then
            helpful, hReadable = ga.ScanUnitAurasForRaidFrame(unit, "HELPFUL")
            harmful, dReadable = ga.ScanUnitAurasForRaidFrame(unit, "HARMFUL")
        end
        aurasReadable = (hReadable == true) and (dReadable == true)
        if type(auraCache) == "table" then
            auraCache[unit] = { helpful = helpful, harmful = harmful, readable = aurasReadable }
        end
    end

    return {
        exists = true,
        unit = unit,
        name = name,
        classFile = snap.classFile,
        role = snap.role,
        isLeader = snap.isLeader == true,
        raidTargetIndex = SafeReadRaidTargetIndex(unit),
        connected = snap.connected ~= false,
        alive = snap.alive ~= false,
        dead = snap.dead == true,
        ghost = snap.ghost == true,
        inRange = SafeReadUnitInRange(unit),
        hpCur = MaskPlainNumber(snap.hpCur),
        hpMax = MaskPlainNumber(snap.hpMax),
        hpPct = MaskPlainNumber(snap.hpPct),
        powerType = MaskPlainNumber(snap.powerType),
        usesMana = snap.usesMana == true,
        powerCur = MaskPlainNumber(snap.powerCur),
        powerMax = MaskPlainNumber(snap.powerMax),
        manaCur = MaskPlainNumber(snap.manaCur),
        manaMax = MaskPlainNumber(snap.manaMax),
        isTarget = SafeReadIsTarget(unit),
        threatStatus = SafeReadThreatStatus(unit),
        hasIncomingRes = SafeReadIncomingRes(unit),
        readyStatus = (ga and type(ga.GetReadyCheckStatusSafe) == "function") and ga.GetReadyCheckStatusSafe(unit) or nil,
        helpfulAuras = helpful,
        harmfulAuras = harmful,
        aurasReadable = aurasReadable,
    }
end

function PartyGridHud:ResolvePlayerContext()
    if ns.Features.RaidFrameSuite and type(ns.Features.RaidFrameSuite.playerCtx) == "table" then
        self.playerCtx = ns.Features.RaidFrameSuite.playerCtx
        return self.playerCtx
    end
    return self.playerCtx
end

function PartyGridHud:GetOrientation()
    local o = ns.Api.ProfileStore:Get("combat", "partyGridOrientation")
    return (o == "horizontal") and "horizontal" or "vertical"
end

function PartyGridHud:EnsureToolsPopup()
    if self.toolsPopup then
        return self.toolsPopup
    end
    -- Sleek 2-row floating Party Tools card (only shown on [⚙] click — zero resting clutter!)
    local popup = W.PopupCard(_G.UIParent, 232, 62, "ForeverSuiteV614PartyToolsPopup", T.ELEVATION.L1_PANEL, {
        specialFrame = false,
    })
    popup:SetClampedToScreen(true)
    popup:EnableMouse(true)

    -- Row 1: Action tools (배치, 준비, 풀10, 버프, 리셋)
    local orientBtn = W.MiniButton(popup, "세로", 40, 22, function()
        PartyGridHud:ToggleOrientation()
    end, "파티창 세로(5×1) ↔ 가로(1×5) 전환")
    orientBtn:SetPoint("TOPLEFT", popup, "TOPLEFT", 6, -6)
    self.orientBtn = orientBtn

    local readyBtn = W.MiniButton(popup, "준비", 40, 22, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerReadyCheck() end
        popup:Hide()
    end, "전투 준비 확인 (/readycheck)")
    readyBtn:SetPoint("LEFT", orientBtn, "RIGHT", 4, 0)

    local pullBtn = W.MiniButton(popup, "풀10", 42, 22, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerPullTimer() end
        popup:Hide()
    end, "10초 풀링 카운트다운")
    pullBtn:SetPoint("LEFT", readyBtn, "RIGHT", 4, 0)

    local buffBtn = W.MiniButton(popup, "버프", 40, 22, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:ReportMissingBuffs() end
        popup:Hide()
    end, "누락된 직업 버프 파티 보고")
    buffBtn:SetPoint("LEFT", pullBtn, "RIGHT", 4, 0)

    local resetBtn = W.MiniButton(popup, "리셋", 42, 22, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerResetInstances() end
        popup:Hide()
    end, "인스턴스 던전 초기화")
    resetBtn:SetPoint("LEFT", buffBtn, "RIGHT", 4, 0)

    -- Row 2: Real graphical Raid Target Icons (8 marks + clear X)
    local marks = (ns.Domain and ns.Domain.PartyStatusModel and ns.Domain.PartyStatusModel.RAID_MARKS) or {}
    self.markBtns = {}
    for i = 1, #marks do
        local m = marks[i]
        local tip = (m.index == 0) and "대상 징표 해제" or ("대상에 [" .. m.name .. "] 징표 지정")
        local labelTxt = (m.index == 0) and "×" or ""
        local btn = W.MiniButton(popup, labelTxt, 22, 22, function()
            if ns.Features.PartyStatusHud and type(ns.Features.PartyStatusHud.ApplyTargetMark) == "function" then
                ns.Features.PartyStatusHud:ApplyTargetMark(m.index, m.name)
            end
            popup:Hide()
        end, tip, { ghost = true })
        btn:SetPoint("BOTTOMLEFT", popup, "BOTTOMLEFT", 6 + (i - 1) * 24, 6)
        if m.index >= 1 and m.index <= 8 then
            local tex = btn:CreateTexture(nil, "ARTWORK")
            tex:SetSize(15, 15)
            tex:SetPoint("CENTER", btn, "CENTER", 0, 0)
            if type(tex.SetTexture) == "function" then
                pcall(tex.SetTexture, tex, RAID_MARK_TEX)
            end
            if type(_G.SetRaidTargetIconTexture) == "function" then
                pcall(_G.SetRaidTargetIconTexture, tex, m.index)
            else
                local col = (m.index - 1) % 4
                local row = math_floor((m.index - 1) / 4)
                if type(tex.SetTexCoord) == "function" then
                    pcall(tex.SetTexCoord, tex, col * 0.25, (col + 1) * 0.25, row * 0.25, (row + 1) * 0.25)
                end
            end
            btn._markTex = tex
        end
        self.markBtns[i] = btn
    end

    if type(popup.HookScript) == "function" then
        pcall(popup.HookScript, popup, "OnHide", function()
            local bar = PartyGridHud.anchorFrame
            local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
            local hovered = false
            if bar and type(bar.IsMouseOver) == "function" then
                local ok, over = pcall(bar.IsMouseOver, bar)
                hovered = ok and over == true
            end
            if type(PartyGridHud._setHandleAlpha) == "function" then
                PartyGridHud._setHandleAlpha((unlocked or hovered) and 1.0 or 0.28)
            end
        end)
    end

    popup:Hide()
    self.toolsPopup = popup
    self.markPopup = popup
    return popup
end

function PartyGridHud:ToggleToolsPopup()
    local popup = self:EnsureToolsPopup()
    if popup:IsShown() then
        popup:Hide()
        return false
    end
    local orient = self:GetOrientation()
    if self.orientBtn and self.orientBtn._label then
        self.orientBtn._label:SetText(orient == "horizontal" and "가로" or "세로")
    end
    if self.anchorFrame then
        popup:ClearAllPoints()
        popup:SetPoint("BOTTOMLEFT", self.anchorFrame, "TOPLEFT", 0, 4)
    end
    popup:Show()
    return true
end

function PartyGridHud:Init()
    if self.anchorFrame then
        return self.anchorFrame
    end
    -- Whisper-clean 128x16 hover-fade handle matching grid width (no ugly protruding bar!)
    local bar = W.HudFloating(_G.UIParent, ANCHOR_W, ANCHOR_H, "ForeverSuiteV613PartyGridAnchor", T.ELEVATION.L0_HUD)
    bar:EnableMouse(true)

    local dragPill = bar:CreateTexture(nil, "BACKGROUND")
    dragPill:SetAllPoints(bar)
    dragPill:SetColorTexture(0.06, 0.07, 0.10, 0.55)
    bar._dragPill = dragPill

    local titleLbl = W.Label(bar, "PARTY · Shift이동", "small", { 0.86, 0.88, 0.94, 0.90 }, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    titleLbl:SetPoint("LEFT", bar, "LEFT", 4, 0)
    bar._titleLbl = titleLbl

    local gearBtn = W.MiniButton(bar, "", 18, 14, function()
        PartyGridHud:ToggleToolsPopup()
    end, "파티 도구 열기 (가로/세로 · 징표 · 준비확인 · 풀10 · 버프 · 리셋)", { ghost = true })
    gearBtn:SetPoint("RIGHT", bar, "RIGHT", -1, 0)
    titleLbl:SetPoint("RIGHT", gearBtn, "LEFT", -2, 0)
    local gearTex = gearBtn:CreateTexture(nil, "ARTWORK")
    gearTex:SetSize(12, 12)
    gearTex:SetPoint("CENTER", gearBtn, "CENTER", 0, 0)
    if type(gearTex.SetTexture) == "function" then
        pcall(gearTex.SetTexture, gearTex, "Interface\\Buttons\\UI-OptionsButton")
    end
    gearBtn._gearTex = gearTex
    self.gearBtn = gearBtn

    -- Idle state: subtle whisper alpha (0.28) so the Cell/DandersFrames grid silhouette stays 100% clean;
    -- lights up to 1.0 on hover or when HUD edit mode / tools popover is active.
    local function SetHandleAlpha(a)
        if type(bar.SetAlpha) == "function" then
            pcall(bar.SetAlpha, bar, a)
        end
    end
    self._setHandleAlpha = SetHandleAlpha
    self._auraCache = {}
    bar:SetScript("OnEnter", function() SetHandleAlpha(1.0) end)
    bar:SetScript("OnLeave", function()
        local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
        local popOpen = PartyGridHud.toolsPopup and PartyGridHud.toolsPopup:IsShown()
        SetHandleAlpha((unlocked or popOpen) and 1.0 or 0.28)
    end)
    if type(gearBtn.HookScript) == "function" then
        pcall(gearBtn.HookScript, gearBtn, "OnEnter", function() SetHandleAlpha(1.0) end)
        pcall(gearBtn.HookScript, gearBtn, "OnLeave", function()
            local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
            local popOpen = PartyGridHud.toolsPopup and PartyGridHud.toolsPopup:IsShown()
            SetHandleAlpha((unlocked or popOpen) and 1.0 or 0.28)
        end)
    end

    self.anchorFrame = bar
    self._initializing = true
    ns.UI.HudLayout:Register("partyGridHud", bar, {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 24,
        y = -215,
    }, "파티창 (Cell/DandersFrames 그리드)", function()
        if not PartyGridHud._initializing then
            PartyGridHud:SyncLayout()
        end
    end, { pinTop = true })
    self._initializing = false

    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("partyGridHud", bar, { requireShift = true })
    end

    bar:Hide()
    if ns.Secure and ns.Secure.PartyUnitButtonFactory then
        ns.Secure.PartyUnitButtonFactory:EnsureButtons()
    end
    return bar
end

function PartyGridHud:SyncBlizzardSuppression()
    if not (ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter
        and type(ns.Blizzard.UnitRaidFrameAdapter.SetBlizzardPartyHidden) == "function")
    then
        return false
    end
    local hideOpt = ns.Api.ProfileStore:Get("combat", "partyGridHideBlizzard") ~= false
    local wantHide = IsEnabled() and hideOpt
    return ns.Blizzard.UnitRaidFrameAdapter:SetBlizzardPartyHidden(wantHide)
end

function PartyGridHud:StopRangeTicker()
    if self.rangeTicker then
        ns.Api.GameAdapters.CancelTicker(self.rangeTicker)
        self.rangeTicker = nil
    end
end

local function HasVisibleButtonsOnScreen()
    local factory = ns.Secure and ns.Secure.PartyUnitButtonFactory
    if not (factory and type(factory.buttons) == "table") then
        return false
    end
    for i = 1, #factory.buttons do
        local b = factory.buttons[i]
        if b and type(b.IsShown) == "function" then
            local ok, shown = pcall(b.IsShown, b)
            if ok and shown == true then
                return true
            end
        end
    end
    return false
end

function PartyGridHud:SyncRangeTicker()
    local combatFallback = ns.Api.SafeAPI.InCombat() and HasVisibleButtonsOnScreen()
    local need = ((IsEnabled() and IsInPartyOnly()) or combatFallback) and (not self.previewMode)
    if need then
        if not self.rangeTicker then
            self.rangeTicker = ns.Api.GameAdapters.StartTicker(RANGE_TICK_SEC, function()
                local active = (IsEnabled() and IsInPartyOnly()) or (ns.Api.SafeAPI.InCombat() and HasVisibleButtonsOnScreen())
                if (not active) or PartyGridHud.previewMode then
                    PartyGridHud:StopRangeTicker()
                    return
                end
                PartyGridHud:RefreshVisuals(false)
            end)
        end
    else
        self:StopRangeTicker()
    end
end

function PartyGridHud:SyncLayout()
    self:Init()
    local enabled = IsEnabled()
    local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
    local showToolbar = ns.Api.ProfileStore:Get("combat", "partyGridShowToolbar") ~= false
    local orient = self:GetOrientation()
    if self.orientBtn and self.orientBtn._label then
        self.orientBtn._label:SetText(orient == "horizontal" and "가로" or "세로")
    end

    local mode = "hidden"
    if enabled then
        if self.previewMode then
            mode = "preview"
        elseif IsInPartyOnly() then
            mode = "group"
        end
    end

    local showBar = unlocked or (mode ~= "hidden" and showToolbar)
    if showBar then
        self.anchorFrame:Show()
        local popOpen = self.toolsPopup and self.toolsPopup:IsShown()
        if type(self.anchorFrame.SetAlpha) == "function" then
            pcall(self.anchorFrame.SetAlpha, self.anchorFrame, (unlocked or popOpen) and 1.0 or 0.28)
        end
    else
        self.anchorFrame:Hide()
        if self.toolsPopup then
            self.toolsPopup:Hide()
        end
    end

    local effAnchor = ns.UI.HudLayout:GetEffectiveAnchor("partyGridHud")
    local toolbarH = showBar and ANCHOR_H or 0
    local geo = ns.Domain.PartyGridModel.ComputeGridGeometry({
        orientation = orient,
        toolbarHeight = toolbarH,
    })
    if self.anchorFrame and type(self.anchorFrame.SetWidth) == "function" and type(geo.toolbarWidth) == "number" then
        pcall(self.anchorFrame.SetWidth, self.anchorFrame, geo.toolbarWidth)
    end
    -- Prevent edge drag pile-up: keep full 5-cell grid footprint clamped inside screen bounds
    if self.anchorFrame and type(self.anchorFrame.SetClampRectInsets) == "function" then
        local rightPad = math.max(0, (geo.totalWidth or 128) - (geo.toolbarWidth or 128))
        local bottomPad = math.max(0, (geo.totalHeight or 290) - ANCHOR_H)
        pcall(self.anchorFrame.SetClampRectInsets, self.anchorFrame, 0, rightPad, 0, -bottomPad)
    end

    local slotExists = nil
    if mode == "group" then
        slotExists = {}
        local slots = ns.Domain.PartyGridModel.SLOTS
        for i = 1, #slots do
            slotExists[i] = SafeReadUnitExists(slots[i])
        end
    end

    if ns.Secure and ns.Secure.PartyUnitButtonFactory then
        local anchorX = effAnchor.x or 24
        local anchorY = effAnchor.y or -215
        local anchorPt = effAnchor.point or "TOPLEFT"
        local anchorRel = effAnchor.relPoint or "TOPLEFT"
        local sc = effAnchor.scale or 1.0
        -- pinTop=true guarantees effAnchor is TOPLEFT in anchorFrame's exact coordinate space (zero scale/edge drift);
        -- only fall back to live GetLeft/GetTop conversion if a legacy non-TOPLEFT anchor is loaded.
        if anchorPt ~= "TOPLEFT" and self.anchorFrame
            and type(self.anchorFrame.GetLeft) == "function" and type(self.anchorFrame.GetTop) == "function"
            and _G.UIParent and type(_G.UIParent.GetTop) == "function" and type(_G.UIParent.GetLeft) == "function"
        then
            local okL, l = pcall(self.anchorFrame.GetLeft, self.anchorFrame)
            local okT, t = pcall(self.anchorFrame.GetTop, self.anchorFrame)
            local okUL, uL = pcall(_G.UIParent.GetLeft, _G.UIParent)
            local okUT, uT = pcall(_G.UIParent.GetTop, _G.UIParent)
            if okL and okT and okUL and okUT
                and (not ns.Api.SafeAPI.IsSecret(l)) and (not ns.Api.SafeAPI.IsSecret(t))
                and (not ns.Api.SafeAPI.IsSecret(uL)) and (not ns.Api.SafeAPI.IsSecret(uT))
                and type(l) == "number" and type(t) == "number" and type(uL) == "number" and type(uT) == "number"
            then
                local effScale = 1.0
                if type(self.anchorFrame.GetEffectiveScale) == "function" and type(_G.UIParent.GetEffectiveScale) == "function" then
                    local okAS, aS = pcall(self.anchorFrame.GetEffectiveScale, self.anchorFrame)
                    local okUS, uS = pcall(_G.UIParent.GetEffectiveScale, _G.UIParent)
                    if okAS and okUS and type(aS) == "number" and type(uS) == "number" and aS > 0 and uS > 0 then
                        effScale = aS / uS
                    end
                end
                anchorPt = "TOPLEFT"
                anchorRel = "TOPLEFT"
                anchorX = l - (uL / effScale)
                anchorY = t - (uT / effScale)
            end
        end
        ns.Secure.PartyUnitButtonFactory:ApplyLayout({
            anchor = {
                point = anchorPt,
                relPoint = anchorRel,
                x = anchorX,
                y = anchorY,
            },
            geometry = geo,
            mode = mode,
            slotExists = slotExists,
            scale = sc,
        })
    end

    self:SyncBlizzardSuppression()
    self:SyncRangeTicker()
    if mode ~= "hidden" or (ns.Api.SafeAPI.InCombat() and HasVisibleButtonsOnScreen()) then
        self:RefreshVisuals(true)
    end
    return mode
end

local PREVIEW_FALLBACK_CTX = {
    dispelSet = { Magic = true, Curse = true, Poison = true, Disease = true },
    partyBuffSpec = {
        label = "인내",
        requiresMana = false,
        spellIds = { 1243, 21562 },
        names = { "신의 권능: 인내", "인내의 기원" },
        icon = "Interface\\Icons\\Spell_Holy_WordFortitude",
    },
}

function PartyGridHud:RefreshVisuals(rescanAuras)
    if not self.anchorFrame then
        return 0
    end
    local combatFrozenGuard = ns.Api.SafeAPI.InCombat() and HasVisibleButtonsOnScreen()
    if (not IsEnabled()) and (not combatFrozenGuard) then
        return 0
    end
    local factory = ns.Secure and ns.Secure.PartyUnitButtonFactory
    if not factory then
        return 0
    end
    self:ResolvePlayerContext()
    local model = ns.Domain.PartyGridModel
    local updated = 0

    local evalOpts = GetVisualEvalOptions()
    if self.previewMode then
        local snaps = model.BuildPreviewSnapshots()
        local pCtx = self.playerCtx
        if type(pCtx) ~= "table" or (type(pCtx.dispelSet) ~= "table") or (not pCtx.dispelSet.Magic) then
            pCtx = PREVIEW_FALLBACK_CTX
        end
        for i = 1, #snaps do
            local vis = model.EvaluateUnitVisual(snaps[i], pCtx, evalOpts)
            if factory:RenderSlotVisual(i, vis) then
                updated = updated + 1
            end
        end
        return updated
    end

    if (not IsInPartyOnly()) and (not combatFrozenGuard) then
        return 0
    end

    self._auraCache = self._auraCache or {}
    local doAuras = (rescanAuras ~= false)
    for i = 1, #model.SLOTS do
        local unit = model.SLOTS[i]
        local snap = CollectLiveUnitSnapshot(unit, self._auraCache, doAuras)
        if snap and snap.exists then
            local liveRaw = CollectRawLiveBars(unit, evalOpts.showHealPredict, evalOpts.lockMana)
            if type(liveRaw.manaCur) ~= "nil" and type(liveRaw.manaMax) ~= "nil" then
                snap.hasRawMana = true
            end
            local vis = model.EvaluateUnitVisual(snap, self.playerCtx, evalOpts)
            if factory:RenderSlotVisual(i, vis, liveRaw) then
                updated = updated + 1
            end
        end
    end
    return updated
end

function PartyGridHud:RefreshUnit(unit, rescanAuras)
    local combatFrozenGuard = ns.Api.SafeAPI.InCombat() and HasVisibleButtonsOnScreen()
    if self.previewMode or ((not IsEnabled() or not IsInPartyOnly()) and (not combatFrozenGuard)) then
        return 0
    end
    if ns.Api.SafeAPI.IsSecret(unit) or type(unit) ~= "string" then
        return 0
    end
    self:ResolvePlayerContext()
    self._auraCache = self._auraCache or {}
    local doAuras = (rescanAuras == true)
    local evalOpts = GetVisualEvalOptions()
    local slots = ns.Domain.PartyGridModel.SLOTS
    for i = 1, #slots do
        if slots[i] == unit then
            local snap = CollectLiveUnitSnapshot(unit, self._auraCache, doAuras)
            if snap and snap.exists then
                local liveRaw = CollectRawLiveBars(unit, evalOpts.showHealPredict, evalOpts.lockMana)
                if type(liveRaw.manaCur) ~= "nil" and type(liveRaw.manaMax) ~= "nil" then
                    snap.hasRawMana = true
                end
                local vis = ns.Domain.PartyGridModel.EvaluateUnitVisual(snap, self.playerCtx, evalOpts)
                if ns.Secure.PartyUnitButtonFactory:RenderSlotVisual(i, vis, liveRaw) then
                    return 1
                end
            end
            return 0
        end
    end
    return 0
end

-- v6.16.0 / v6.17.1: Throttled (0.1s per-unit) heal/absorb prediction handler with trailing-edge flush (ZERO aura rescan, ZERO stuck bars!)
function PartyGridHud:OnUnitHealPrediction(unit)
    if ns.Api.SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return 0
    end
    if ns.Api.ProfileStore:Get("combat", "partyGridShowHealPredict") == false then
        return 0
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local now = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
    self._healPredAt = self._healPredAt or {}
    self._healPredPending = self._healPredPending or {}
    local prev = self._healPredAt[unit]
    if type(prev) == "number" and now > 0 and (now - prev) < HEAL_PRED_THROTTLE_SEC then
        -- Schedule exactly one trailing flush per unit so final 0-heal/0-absorb state is never permanently dropped
        if not self._healPredPending[unit] and ga and type(ga.RunAfter) == "function" then
            local delay = HEAL_PRED_THROTTLE_SEC - (now - prev)
            if delay < 0.02 then delay = 0.02 end
            self._healPredPending[unit] = true
            ga.RunAfter(delay, function()
                self._healPredPending[unit] = nil
                local tNow = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
                self._healPredAt[unit] = tNow
                self:RefreshUnit(unit, false)
            end)
        end
        return 0
    end
    self._healPredAt[unit] = now
    self._healPredPending[unit] = nil
    return self:RefreshUnit(unit, false)
end

function PartyGridHud:ToggleOrientation()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 파티창 세로/가로 배치를 전환할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    local nextOrient = (self:GetOrientation() == "horizontal") and "vertical" or "horizontal"
    ns.Api.ProfileStore:Set("combat", "partyGridOrientation", nextOrient)
    self:SyncLayout()
    ns.Api.SafeAPI.Print("파티창 배치 전환: " .. (nextOrient == "horizontal" and "가로(1×5)" or "세로(5×1)"))
    return true, nextOrient
end

function PartyGridHud:SetPreview(enabled)
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 파티창 미리보기를 전환할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    self.previewMode = (enabled == true)
    self:SyncLayout()
    return true, self.previewMode
end

function PartyGridHud:TogglePreview()
    return self:SetPreview(not self.previewMode)
end

function PartyGridHud:OnGroupRosterUpdate()
    self:SyncLayout()
end

function PartyGridHud:OnCombatStart()
    if self.toolsPopup then
        self.toolsPopup:Hide()
    end
    self:RefreshVisuals()
end

function PartyGridHud:SyncClickCastBindings()
    if ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("partyGridClickCast", function()
                PartyGridHud:SyncClickCastBindings()
            end)
        end
        return false, "DEFERRED"
    end
    local factory = ns.Secure and ns.Secure.PartyUnitButtonFactory
    if not (factory and type(factory.ApplyClickCastBindings) == "function") then
        return false, "NO_FACTORY"
    end
    local enabled = ns.Api.ProfileStore:Get("combat", "partyGridClickCast") == true
    if not enabled then
        return factory:ApplyClickCastBindings({})
    end
    local custom = ns.Api.ProfileStore:GetState("partyClickCast")
    local bindings = nil
    if type(custom) == "table" and #custom > 0 then
        bindings = custom
    else
        local pCls = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerClass) == "function"
            and ns.Api.GameAdapters.GetPlayerClass() or nil
        bindings = ns.Domain.PartyGridModel.GetDefaultClassClickCast(pCls)
    end
    return factory:ApplyClickCastBindings(bindings)
end

function PartyGridHud:OnCombatEnd()
    self:SyncLayout()
    self:SyncClickCastBindings()
end

function PartyGridHud:HandleSlash(arg)
    local sub = string.lower(string.match(tostring(arg or ""), "^%s*(%S*)") or "")
    if sub == "preview" or sub == "test" then
        local ok, on = self:TogglePreview()
        if ok then
            ns.Api.SafeAPI.Print(on and "파티창 5인 미리보기 ON (솔로 테스트 모드 · 다시 입력하면 종료)" or "파티창 5인 미리보기 OFF")
        end
    elseif sub == "h" or sub == "horizontal" or sub == "가로" then
        if ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.Print("전투 중에는 파티창 배치를 바꿀 수 없습니다.")
            return
        end
        ns.Api.ProfileStore:Set("combat", "partyGridOrientation", "horizontal")
        self:SyncLayout()
        ns.Api.SafeAPI.Print("파티창 배치: 가로(1×5)")
    elseif sub == "v" or sub == "vertical" or sub == "세로" then
        if ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.Print("전투 중에는 파티창 배치를 바꿀 수 없습니다.")
            return
        end
        ns.Api.ProfileStore:Set("combat", "partyGridOrientation", "vertical")
        self:SyncLayout()
        ns.Api.SafeAPI.Print("파티창 배치: 세로(5×1)")
    elseif sub == "off" or sub == "hide" then
        if ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.Print("전투 중에는 파티창을 끄거나 켤 수 없습니다. 전투 종료 후 다시 시도하세요.")
            return
        end
        ns.Api.ProfileStore:Set("combat", "showPartyGrid", false)
        self.previewMode = false
        self:SyncLayout()
        ns.Api.SafeAPI.Print("독립 Cell/DandersFrames 파티창 OFF (블리자드 기본 파티창 복원)")
    elseif sub == "on" or sub == "show" then
        if ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.Print("전투 중에는 파티창을 끄거나 켤 수 없습니다. 전투 종료 후 다시 시도하세요.")
            return
        end
        ns.Api.ProfileStore:Set("combat", "showPartyGrid", true)
        self:SyncLayout()
        ns.Api.SafeAPI.Print("독립 Cell/DandersFrames 파티창 ON")
    elseif sub == "clickcast" or sub == "클릭시전" then
        local mode = string.lower(string.match(tostring(arg or ""), "^%s*%S+%s+(%S*)") or "")
        local nextVal = not (ns.Api.ProfileStore:Get("combat", "partyGridClickCast") == true)
        if mode == "on" or mode == "1" then nextVal = true
        elseif mode == "off" or mode == "0" then nextVal = false end
        ns.Api.ProfileStore:Set("combat", "partyGridClickCast", nextVal)
        local okCC, statusCC = self:SyncClickCastBindings()
        if not okCC and type(statusCC) == "string" and string.sub(statusCC, 1, 7) == "YIELDED" then
            ns.Api.SafeAPI.Print("파티 클릭-캐스팅: 외부 애드온(" .. tostring(statusCC) .. ")이 감지되어 자동 양보합니다.")
        elseif not okCC and statusCC == "DEFERRED" then
            ns.Api.SafeAPI.Print("파티 클릭-캐스팅 설정 저장됨 (전투 종료 후 적용)")
        else
            ns.Api.SafeAPI.Print(nextVal and "파티 클릭-캐스팅 ON (우클릭/Shift+우클릭/Ctrl+우클릭 기본 지원)" or "파티 클릭-캐스팅 OFF (우클릭 메뉴 복원)")
        end
    else
        self:TogglePreview()
    end
end
