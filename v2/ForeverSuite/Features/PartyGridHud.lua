-- Module: Features/PartyGridHud.lua
-- Responsibility: ForeverSuite v6.13.0 Cell/IRF3-style Independent Rectangular Party Grid HUD
--                 with docked slim mini party toolbar (orientation toggle, raid marks popover,
--                 ready check, 10s pull, missing buff report, instance reset), 5-man solo preview mode,
--                 12.1 Secret-Safe unit rendering, and Zero-Taint Blizzard PartyFrame suppression.
-- Layer: Features (uses UI/Widgets + Domain/PartyGridModel + Secure/PartyUnitButtonFactory + Api/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local type = type
local pcall = pcall
local tostring = tostring

local ANCHOR_W = 216
local ANCHOR_H = 22
local RANGE_TICK_SEC = 0.50

local PartyGridHud = {
    anchorFrame = nil,
    orientBtn = nil,
    markPopup = nil,
    markBtns = {},
    previewMode = false,
    rangeTicker = nil,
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

local function CollectRawLiveBars(unit)
    local raw = {}
    if type(_G.UnitHealth) == "function" and type(_G.UnitHealthMax) == "function" then
        local okC, hc = pcall(_G.UnitHealth, unit)
        local okM, hm = pcall(_G.UnitHealthMax, unit)
        if okC and okM and hc ~= nil and hm ~= nil then
            raw.hpCur = hc
            raw.hpMax = hm
        end
    end
    if type(_G.UnitPower) == "function" and type(_G.UnitPowerMax) == "function" then
        local okC, pc = pcall(_G.UnitPower, unit)
        local okM, pm = pcall(_G.UnitPowerMax, unit)
        if okC and okM and pc ~= nil and pm ~= nil then
            raw.powerCur = pc
            raw.powerMax = pm
        end
    end
    return raw
end

local function CollectLiveUnitSnapshot(unit)
    if not SafeReadUnitExists(unit) then
        return { exists = false, unit = unit }
    end
    local ga = ns.Api.GameAdapters
    local snap = (type(ga.GetRaidUnitSnapshot) == "function") and ga.GetRaidUnitSnapshot(unit) or {}
    if type(snap) ~= "table" then snap = {} end

    local name = unit
    if type(_G.UnitName) == "function" then
        local okN, rawN = pcall(_G.UnitName, unit)
        if okN and (not ns.Api.SafeAPI.IsSecret(rawN)) and type(rawN) == "string" and rawN ~= "" then
            name = rawN
        end
    end

    local helpful, hReadable = {}, false
    local harmful, dReadable = {}, false
    if type(ga.ScanUnitAurasForRaidFrame) == "function" then
        helpful, hReadable = ga.ScanUnitAurasForRaidFrame(unit, "HELPFUL")
        harmful, dReadable = ga.ScanUnitAurasForRaidFrame(unit, "HARMFUL")
    end

    return {
        exists = true,
        unit = unit,
        name = name,
        classFile = snap.classFile,
        role = snap.role,
        isLeader = snap.isLeader == true,
        connected = snap.connected ~= false,
        alive = snap.alive ~= false,
        dead = snap.dead == true,
        ghost = snap.ghost == true,
        inRange = SafeReadUnitInRange(unit),
        hpCur = snap.hpCur,
        hpMax = snap.hpMax,
        powerType = snap.powerType,
        usesMana = snap.usesMana == true,
        powerCur = snap.powerCur,
        powerMax = snap.powerMax,
        isTarget = SafeReadIsTarget(unit),
        threatStatus = SafeReadThreatStatus(unit),
        hasIncomingRes = SafeReadIncomingRes(unit),
        readyStatus = (type(ga.GetReadyCheckStatusSafe) == "function") and ga.GetReadyCheckStatusSafe(unit) or nil,
        helpfulAuras = helpful,
        harmfulAuras = harmful,
        aurasReadable = (hReadable == true) and (dReadable == true),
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

function PartyGridHud:EnsureMarkPopup()
    if self.markPopup then
        return self.markPopup
    end
    local popup = W.PopupCard(_G.UIParent, 260, 28, "ForeverSuiteV613PartyMarkPopup", T.ELEVATION.L1_PANEL, {
        specialFrame = false,
    })
    popup:SetClampedToScreen(true)
    popup:EnableMouse(true)

    local marks = (ns.Domain and ns.Domain.PartyStatusModel and ns.Domain.PartyStatusModel.RAID_MARKS) or {}
    self.markBtns = {}
    for i = 1, #marks do
        local m = marks[i]
        local tip = (m.index == 0) and "대상 징표 해제" or ("대상에 [" .. m.name .. "] 징표")
        local btn = W.MiniButton(popup, m.short, 26, 20, function()
            if ns.Features.PartyStatusHud and type(ns.Features.PartyStatusHud.ApplyTargetMark) == "function" then
                ns.Features.PartyStatusHud:ApplyTargetMark(m.index, m.name)
            end
            popup:Hide()
        end, tip)
        btn:SetPoint("LEFT", popup, "LEFT", 4 + (i - 1) * 28, 0)
        if btn._label and type(m.color) == "table" then
            btn._label:SetTextColor(m.color[1], m.color[2], m.color[3], 1)
        end
        self.markBtns[i] = btn
    end
    popup:Hide()
    self.markPopup = popup
    return popup
end

function PartyGridHud:ToggleMarkPopup()
    local popup = self:EnsureMarkPopup()
    if popup:IsShown() then
        popup:Hide()
        return false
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
    local bar = W.HudGlass(_G.UIParent, ANCHOR_W, ANCHOR_H, "ForeverSuiteV613PartyGridAnchor", T.ELEVATION.L0_HUD, {
        bg = { 0.055, 0.062, 0.082, 0.88 },
        border = T.BORDER.GOLD_SOFT,
    })
    bar:EnableMouse(true)

    local orientBtn = W.MiniButton(bar, "세로", 36, 18, function()
        PartyGridHud:ToggleOrientation()
    end, "파티창 세로/가로 배치 전환 (Shift+드래그로 이동)", { ghost = true })
    orientBtn:SetPoint("LEFT", bar, "LEFT", 4, 0)
    self.orientBtn = orientBtn

    local markBtn = W.MiniButton(bar, "징", 24, 18, function()
        PartyGridHud:ToggleMarkPopup()
    end, "대상 공격대 징표 지정 (8종 + 해제)", { ghost = true })
    markBtn:SetPoint("LEFT", bar, "LEFT", 42, 0)

    local readyBtn = W.MiniButton(bar, "준비", 34, 18, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerReadyCheck() end
    end, "전투 준비 확인 (/readycheck)", { ghost = true })
    readyBtn:SetPoint("LEFT", bar, "LEFT", 68, 0)

    local pullBtn = W.MiniButton(bar, "풀10", 36, 18, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerPullTimer() end
    end, "10초 풀링 카운트다운", { ghost = true })
    pullBtn:SetPoint("LEFT", bar, "LEFT", 104, 0)

    local buffBtn = W.MiniButton(bar, "버프", 34, 18, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:ReportMissingBuffs() end
    end, "누락된 직업 버프/도핑 파티창 보고", { ghost = true })
    buffBtn:SetPoint("LEFT", bar, "LEFT", 142, 0)

    local resetBtn = W.MiniButton(bar, "리셋", 34, 18, function()
        if ns.Features.PartyStatusHud then ns.Features.PartyStatusHud:TriggerResetInstances() end
    end, "인스턴스 던전 초기화", { ghost = true })
    resetBtn:SetPoint("LEFT", bar, "LEFT", 178, 0)

    self.anchorFrame = bar
    self._initializing = true
    ns.UI.HudLayout:Register("partyGridHud", bar, {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 24,
        y = -215,
    }, "파티창 (Cell/IRF3 그리드)", function()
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

function PartyGridHud:SyncRangeTicker()
    local need = IsEnabled() and IsInPartyOnly() and (not self.previewMode)
    if need then
        if not self.rangeTicker then
            self.rangeTicker = ns.Api.GameAdapters.StartTicker(RANGE_TICK_SEC, function()
                if (not IsEnabled()) or (not IsInPartyOnly()) or PartyGridHud.previewMode then
                    PartyGridHud:StopRangeTicker()
                    return
                end
                PartyGridHud:RefreshVisuals()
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
    else
        self.anchorFrame:Hide()
        if self.markPopup then
            self.markPopup:Hide()
        end
    end

    local effAnchor = ns.UI.HudLayout:GetEffectiveAnchor("partyGridHud")
    local toolbarH = showBar and ANCHOR_H or 0
    local geo = ns.Domain.PartyGridModel.ComputeGridGeometry({
        orientation = orient,
        toolbarHeight = toolbarH,
    })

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
        -- Always resolve exact TOPLEFT coordinates from anchorFrame when live geometry exists (prevents detach after drag!)
        if self.anchorFrame and type(self.anchorFrame.GetLeft) == "function" and type(self.anchorFrame.GetTop) == "function"
            and _G.UIParent and type(_G.UIParent.GetHeight) == "function"
        then
            local okL, l = pcall(self.anchorFrame.GetLeft, self.anchorFrame)
            local okT, t = pcall(self.anchorFrame.GetTop, self.anchorFrame)
            local okH, uiH = pcall(_G.UIParent.GetHeight, _G.UIParent)
            if okL and okT and okH
                and (not ns.Api.SafeAPI.IsSecret(l)) and (not ns.Api.SafeAPI.IsSecret(t)) and (not ns.Api.SafeAPI.IsSecret(uiH))
                and type(l) == "number" and type(t) == "number" and type(uiH) == "number" and uiH > 0
            then
                local effSc = (type(self.anchorFrame.GetScale) == "function" and self.anchorFrame:GetScale()) or sc
                if type(effSc) ~= "number" or effSc <= 0 then effSc = 1.0 end
                anchorPt = "TOPLEFT"
                anchorRel = "TOPLEFT"
                anchorX = l
                anchorY = t - (uiH / effSc)
                sc = effSc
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
    if mode ~= "hidden" then
        self:RefreshVisuals()
    end
    return mode
end

function PartyGridHud:RefreshVisuals()
    if not self.anchorFrame then
        return 0
    end
    if not IsEnabled() then
        return 0
    end
    local factory = ns.Secure and ns.Secure.PartyUnitButtonFactory
    if not factory then
        return 0
    end
    self:ResolvePlayerContext()
    local model = ns.Domain.PartyGridModel
    local updated = 0

    if self.previewMode then
        local snaps = model.BuildPreviewSnapshots()
        for i = 1, #snaps do
            local vis = model.EvaluateUnitVisual(snaps[i], self.playerCtx)
            if factory:RenderSlotVisual(i, vis) then
                updated = updated + 1
            end
        end
        return updated
    end

    if not IsInPartyOnly() then
        return 0
    end

    for i = 1, #model.SLOTS do
        local unit = model.SLOTS[i]
        local snap = CollectLiveUnitSnapshot(unit)
        if snap and snap.exists then
            local vis = model.EvaluateUnitVisual(snap, self.playerCtx)
            local liveRaw = CollectRawLiveBars(unit)
            if factory:RenderSlotVisual(i, vis, liveRaw) then
                updated = updated + 1
            end
        end
    end
    return updated
end

function PartyGridHud:RefreshUnit(unit)
    if self.previewMode or (not IsEnabled()) or (not IsInPartyOnly()) then
        return 0
    end
    if ns.Api.SafeAPI.IsSecret(unit) or type(unit) ~= "string" then
        return 0
    end
    local slots = ns.Domain.PartyGridModel.SLOTS
    for i = 1, #slots do
        if slots[i] == unit then
            local snap = CollectLiveUnitSnapshot(unit)
            if snap and snap.exists then
                local vis = ns.Domain.PartyGridModel.EvaluateUnitVisual(snap, self.playerCtx)
                local liveRaw = CollectRawLiveBars(unit)
                if ns.Secure.PartyUnitButtonFactory:RenderSlotVisual(i, vis, liveRaw) then
                    return 1
                end
            end
            return 0
        end
    end
    return 0
end

function PartyGridHud:ToggleOrientation()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 파티창 세로/가로 배치를 전환할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    local nextOrient = (self:GetOrientation() == "horizontal") and "vertical" or "horizontal"
    ns.Api.ProfileStore:Set("combat", "partyGridOrientation", nextOrient)
    self:SyncLayout()
    ns.Api.SafeAPI.Print("파티창 배치 전환: " .. (nextOrient == "horizontal" and "가로(1x5)" or "세로(5x1)"))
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
    if self.markPopup then
        self.markPopup:Hide()
    end
    self:RefreshVisuals()
end

function PartyGridHud:OnCombatEnd()
    self:SyncLayout()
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
        ns.Api.SafeAPI.Print("파티창 배치: 가로(1x5)")
    elseif sub == "v" or sub == "vertical" or sub == "세로" then
        if ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.Print("전투 중에는 파티창 배치를 바꿀 수 없습니다.")
            return
        end
        ns.Api.ProfileStore:Set("combat", "partyGridOrientation", "vertical")
        self:SyncLayout()
        ns.Api.SafeAPI.Print("파티창 배치: 세로(5x1)")
    elseif sub == "off" or sub == "hide" then
        ns.Api.ProfileStore:Set("combat", "showPartyGrid", false)
        self.previewMode = false
        self:SyncLayout()
        ns.Api.SafeAPI.Print("독립 Cell/IRF3 파티창 OFF (블리자드 기본 파티창 복원)")
    elseif sub == "on" or sub == "show" then
        ns.Api.ProfileStore:Set("combat", "showPartyGrid", true)
        self:SyncLayout()
        ns.Api.SafeAPI.Print("독립 Cell/IRF3 파티창 ON")
    else
        self:TogglePreview()
    end
end
