-- Module: Features/RaidFrameSuite.lua
-- Responsibility: ForeverSuite v6.9 Unit/Raid Frame Suite orchestrator:
--                 Coordinates Zero-Taint Blizzard/UnitRaidFrameAdapter with Bridges/BridgeHost auto-yield (10 raid/boss policies),
--                 manages combat-only 40yd range ticker (0.00ms OOC idle CPU),
--                 and renders Personal Targeted Enemy Cast Alert HUD (UnitIsUnit(caster.."target","player") + IsSpellImportant).
-- Layer: Features (uses UI/Widgets + Domain/RaidFrameModel + Api/GameAdapters + Blizzard/UnitRaidFrameAdapter + Bridges/BridgeHost).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local type = type
local pairs = pairs
local ipairs = ipairs
local pcall = pcall
local tostring = tostring

local MAX_CAST_SLOTS = 4
local RANGE_TICK_SECONDS = 0.50

local function TruncateUtf8(str, maxChars)
    local s = tostring(str or "")
    local limit = maxChars or 6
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

local RaidFrameSuite = {
    initialized = false,
    castHud = nil,
    castSlots = {},
    activeCasts = {},
    rangeTicker = nil,
    friendlyRangeSpellId = nil,
    playerCtx = {
        partyBuffSpec = nil,
        dispelSet = {},
    },
}
ns.Features.RaidFrameSuite = RaidFrameSuite

local function IsYielded(featureKey)
    return ns.Bridges and ns.Bridges.BridgeHost
        and type(ns.Bridges.BridgeHost.IsFeatureYielded) == "function"
        and ns.Bridges.BridgeHost:IsFeatureYielded(featureKey) == true
end

local function IsInAnyGroup()
    if type(_G.IsInRaid) == "function" then
        local ok, r = pcall(_G.IsInRaid)
        if ok and r == true then return true end
    end
    if type(_G.IsInGroup) == "function" then
        local ok, g = pcall(_G.IsInGroup)
        if ok and g == true then return true end
    end
    return false
end

local function IsSpellKnownSafe(sid)
    if C_Spell and type(C_Spell.IsSpellKnown) == "function" then
        local k = ns.Api.SafeAPI.SafeRead(C_Spell.IsSpellKnown, sid)
        return k ~= ns.Api.SafeAPI.UNAVAILABLE and (k == true or k == 1)
    elseif type(_G.IsPlayerSpell) == "function" then
        local k = ns.Api.SafeAPI.SafeRead(_G.IsPlayerSpell, sid)
        return k ~= ns.Api.SafeAPI.UNAVAILABLE and (k == true or k == 1)
    end
    return false
end

local function IsGroupOrPlayerUnit(unit)
    if type(unit) ~= "string" or unit == "" then
        return false
    end
    if unit == "player" then
        return true
    end
    if string.match(unit, "^party%d+$") ~= nil then
        return true
    end
    if string.match(unit, "^raid%d+$") ~= nil then
        return true
    end
    return false
end

function RaidFrameSuite:ResolvePlayerCapabilities()
    local cls = ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.GetPlayerClass()
    if not cls then
        self.friendlyRangeSpellId = nil
        self.playerCtx = { partyBuffSpec = nil, dispelSet = {} }
        return self.playerCtx
    end
    local model = ns.Domain.RaidFrameModel
    self.friendlyRangeSpellId = model.ResolveFriendlyRangeSpell(cls, IsSpellKnownSafe)
    self.playerCtx = {
        partyBuffSpec = model.ResolvePlayerPartyBuffSpec(cls, IsSpellKnownSafe),
        dispelSet = model.ResolvePlayerDispelSet(cls, IsSpellKnownSafe),
    }
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter and type(ns.Blizzard.UnitRaidFrameAdapter.SetPlayerContext) == "function" then
        ns.Blizzard.UnitRaidFrameAdapter:SetPlayerContext(self.playerCtx)
    end
    return self.playerCtx
end

function RaidFrameSuite:ResolveRangeSpell()
    self:ResolvePlayerCapabilities()
    return self.friendlyRangeSpellId
end

function RaidFrameSuite:CollectAdapterOptions()
    local ps = ns.Api.ProfileStore
    return {
        enabled          = ps:Get("combat", "enhanceUnitRaidFrames") ~= false,
        lowHealthGlow    = ps:Get("combat", "raidLowHealthGlow") ~= false,
        fullHpFade       = ps:Get("combat", "raidFullHpFade") == true,
        rangeFade        = ps:Get("combat", "raidRangeFade") ~= false,
        playerDispelGlow = ps:Get("combat", "playerDispelGlow") ~= false,
        targetCombatIcon = ps:Get("combat", "targetCombatIcon") ~= false,
        partyBuffMissing = ps:Get("combat", "raidPartyBuffMissing") ~= false,
        partyDispelAlert = ps:Get("combat", "raidPartyDispelAlert") ~= false,
        partyStatusTags  = ps:Get("combat", "raidPartyStatusTags") ~= false,
        partyCornerAuras = ps:Get("combat", "raidPartyCornerAuras") ~= false,
        partyClassAccent = ps:Get("combat", "raidPartyClassAccent") ~= false,
        partyHealthPct   = ps:Get("combat", "raidPartyHealthPct") ~= false,
        playerCtx        = self.playerCtx,
        yieldedRaid      = IsYielded("raid_frame_skin"),
        yieldedUnit      = IsYielded("unit_frame_skin"),
        yieldedDispel    = IsYielded("raid_dispel_glow"),
    }
end

function RaidFrameSuite:EnsureCastHud()
    if self.castHud then
        return self.castHud
    end
    local hud = W.HudFloating(_G.UIParent, 248, 48, "ForeverSuiteTargetedCastHud", T.ELEVATION.L0_HUD)
    hud:SetRadialScrim(0.46, 0.34, 0.08, 0.08)
    hud:SetRibbon({ 0.36, 0.08, 0.08 }, 0.78, 0, 0)
    hud:EnableMouse(false)

    local title = W.Label(hud, "나를 향한 적 시전", "small", T.SEMANTIC.DANGER, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    title:SetPoint("TOPLEFT", hud, "TOPLEFT", 8, -4)
    title:SetPoint("TOPRIGHT", hud, "TOPRIGHT", -8, -4)
    self.castTitle = title

    for i = 1, MAX_CAST_SLOTS do
        local slot = W.IconFrame(hud, 22)
        slot:SetPoint("BOTTOMLEFT", hud, "BOTTOMLEFT", 6 + (i - 1) * 60, 4)
        local tag = W.Label(slot, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
        tag:SetPoint("LEFT", slot, "RIGHT", 3, 0)
        tag:SetWidth(33)
        slot:Hide()
        self.castSlots[i] = { frame = slot, label = tag }
    end

    hud:Hide()
    self.castHud = hud
    ns.UI.HudLayout:Register("targetedCastHud", hud, {
        point = "TOP",
        relPoint = "TOP",
        x = 0,
        y = -10,
    }, "적 주요 시전 경고 HUD")
    return hud
end

function RaidFrameSuite:StopRangeTicker()
    if self.rangeTicker then
        ns.Api.GameAdapters.CancelTicker(self.rangeTicker)
        self.rangeTicker = nil
    end
end

function RaidFrameSuite:SyncRangeTicker(inCombatOverride)
    local inCombat
    if inCombatOverride ~= nil then
        inCombat = (inCombatOverride == true)
    else
        inCombat = ns.Api.SafeAPI.InCombat() == true
    end
    local opts = self:CollectAdapterOptions()
    local need = inCombat and opts.enabled and (not opts.yieldedRaid) and opts.rangeFade and IsInAnyGroup()
    if need then
        if not self.rangeTicker then
            self:ResolveRangeSpell()
            self.rangeTicker = ns.Api.GameAdapters.StartTicker(RANGE_TICK_SECONDS, function()
                local curOpts = RaidFrameSuite:CollectAdapterOptions()
                if (not ns.Api.SafeAPI.InCombat()) or (not IsInAnyGroup()) or (not curOpts.enabled) or curOpts.yieldedRaid or (not curOpts.rangeFade) then
                    RaidFrameSuite:StopRangeTicker()
                    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
                        ns.Blizzard.UnitRaidFrameAdapter:ClearAllRangeVeils()
                    end
                    return
                end
                if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
                    ns.Blizzard.UnitRaidFrameAdapter:RefreshAllRanges(RaidFrameSuite.friendlyRangeSpellId)
                end
            end)
        end
        if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
            ns.Blizzard.UnitRaidFrameAdapter:RefreshAllRanges(self.friendlyRangeSpellId)
        end
    else
        self:StopRangeTicker()
        if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
            ns.Blizzard.UnitRaidFrameAdapter:ClearAllRangeVeils()
        end
    end
end

function RaidFrameSuite:RenderTargetedCasts()
    local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
    local allow = ns.Api.ProfileStore:Get("combat", "personalTargetedCastAlert") ~= false
        and not IsYielded("raid_target_cast_alert")
    if not allow then
        if self.castHud and not unlocked then self.castHud:Hide() end
        return 0
    end
    local now = (ns.Api.GameAdapters.GetMonotonicTime and ns.Api.GameAdapters.GetMonotonicTime()) or 0
    local list = ns.Domain.RaidFrameModel.EvaluateTargetedCasts(self.activeCasts, now, MAX_CAST_SLOTS)
    if #list == 0 then
        if self.castHud and not unlocked then self.castHud:Hide() end
        return 0
    end
    local hud = self:EnsureCastHud()
    local hasImportant = false
    for i = 1, MAX_CAST_SLOTS do
        local s = self.castSlots[i]
        local rec = list[i]
        if rec and s then
            if rec.important then hasImportant = true end
            if type(s.frame.SetIcon) == "function" then
                pcall(s.frame.SetIcon, s.frame, rec.icon or T.ICON.CUSTOM.alert or "Interface\\Icons\\Spell_Shadow_ShadowBolt")
            elseif s.frame.icon and type(s.frame.icon.SetTexture) == "function" then
                pcall(s.frame.icon.SetTexture, s.frame.icon, rec.icon or "Interface\\Icons\\Spell_Shadow_ShadowBolt")
            end
            local shortName = TruncateUtf8(rec.name, 4)
            s.label:SetText(rec.important and ("[!]" .. shortName) or shortName)
            local col = rec.important and T.SEMANTIC.DANGER or T.TEXT.GOLD
            s.label:SetTextColor(col[1], col[2], col[3], 1)
            s.frame:Show()
        elseif s then
            s.frame:Hide()
        end
    end
    if self.castTitle then
        self.castTitle:SetText(hasImportant and "[위험] 나를 향한 주요 적 시전!" or "나를 향한 적 시전")
    end
    hud:Show()
    return #list
end

function RaidFrameSuite:OnEnemyCastEvent(event, casterUnit)
    if ns.Api.SafeAPI.IsSecret(casterUnit) or type(casterUnit) ~= "string" or casterUnit == "" then
        return 0
    end
    if casterUnit == "player" or casterUnit == "pet" then
        return 0
    end
    if event == "UNIT_SPELLCAST_STOP" or event == "UNIT_SPELLCAST_CHANNEL_STOP"
        or event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_FAILED"
        or event == "NAME_PLATE_UNIT_REMOVED"
    then
        self.activeCasts[casterUnit] = nil
        return self:RenderTargetedCasts()
    end
    local rec = ns.Api.GameAdapters.ReadEnemyCastTargetingPlayer(casterUnit)
    if rec then
        self.activeCasts[casterUnit] = rec
    else
        self.activeCasts[casterUnit] = nil
    end
    return self:RenderTargetedCasts()
end

function RaidFrameSuite:ClearTargetedCasts()
    for k in pairs(self.activeCasts) do
        self.activeCasts[k] = nil
    end
    if self.castHud and not (ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()) then
        self.castHud:Hide()
    end
end

function RaidFrameSuite:Init()
    if self.initialized then
        return true
    end
    self.initialized = true
    self:EnsureCastHud()
    self:ResolveRangeSpell()
    self:RefreshAll()
    return true
end

function RaidFrameSuite:RefreshAll()
    local opts = self:CollectAdapterOptions()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:ApplyConfig(opts)
    end
    self:SyncRangeTicker()
    self:RenderTargetedCasts()
    return opts
end

function RaidFrameSuite:OnUnitHealth(unit)
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        return ns.Blizzard.UnitRaidFrameAdapter:OnUnitHealth(unit)
    end
    return 0
end

function RaidFrameSuite:OnUnitAura(unit)
    if not IsGroupOrPlayerUnit(unit) then
        return 0
    end
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        return ns.Blizzard.UnitRaidFrameAdapter:OnUnitAura(unit, self.playerCtx)
    end
    return 0
end

function RaidFrameSuite:OnUnitStatus(unit)
    if not IsGroupOrPlayerUnit(unit) then
        return 0
    end
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        return ns.Blizzard.UnitRaidFrameAdapter:OnUnitStatus(unit, self.playerCtx)
    end
    return 0
end

function RaidFrameSuite:OnUnitPower(unit)
    if not IsGroupOrPlayerUnit(unit) then
        return 0
    end
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        return ns.Blizzard.UnitRaidFrameAdapter:OnUnitPower(unit)
    end
    return 0
end

function RaidFrameSuite:OnSpellsChanged()
    self:ResolvePlayerCapabilities()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllCellInfo(self.playerCtx)
    end
end

function RaidFrameSuite:OnTargetOrFocusChanged()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RefreshCombatBadges()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
    end
end

function RaidFrameSuite:OnThreatUpdate()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
    end
end

function RaidFrameSuite:OnGroupRosterUpdate()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:ScanCompactFrames()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllCellInfo(self.playerCtx, true)
    end
    self:SyncRangeTicker()
end

function RaidFrameSuite:OnEnterWorld()
    self:ResolveRangeSpell()
    self:RefreshAll()
end

function RaidFrameSuite:OnScaleChanged()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RelayoutAll()
    end
end

function RaidFrameSuite:OnCombatStart()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RefreshCombatBadges()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllSelectionAndThreat()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllCellInfo(self.playerCtx)
    end
    self:SyncRangeTicker(true)
end

function RaidFrameSuite:OnCombatEnd()
    self:ClearTargetedCasts()
    self:SyncRangeTicker(false)
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter then
        ns.Blizzard.UnitRaidFrameAdapter:RefreshCombatBadges()
        ns.Blizzard.UnitRaidFrameAdapter:RefreshAllCellInfo(self.playerCtx)
    end
end

function RaidFrameSuite:OpenClickCastSettings()
    return ns.Api.GameAdapters.OpenBlizzardClickCast()
end

function RaidFrameSuite:GetTrackedFrameCount()
    if ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter and type(ns.Blizzard.UnitRaidFrameAdapter.GetStats) == "function" then
        local st = ns.Blizzard.UnitRaidFrameAdapter:GetStats()
        if type(st) == "table" and type(st.trackedCount) == "number" then
            return st.trackedCount
        end
    end
    return 0
end

-- v6.10.4: Safe OOC 1-click Cell-style party/raid grid CVar & overlay preset (never touches EditModeManagerFrame).
function RaidFrameSuite:ApplyCellGridPreset()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 파티창 Cell 스타일 프리셋을 적용할 수 없습니다. 전투 종료 후 다시 시도하세요.")
        if W and type(W.Toast) == "function" then
            W.Toast("Cell 스타일 적용 불가", "전투 종료 후 다시 클릭하세요.", "WARN", 3.0)
        end
        return false, "IN_COMBAT", false
    end

    local ps = ns.Api.ProfileStore
    local enableKeys = {
        "enhanceUnitRaidFrames",
        "raidLowHealthGlow",
        "raidPartyClassAccent",
        "raidPartyHealthPct",
        "raidPartyBuffMissing",
        "raidPartyDispelAlert",
        "raidPartyStatusTags",
        "raidPartyCornerAuras",
    }
    for i = 1, #enableKeys do
        ps:Set("combat", enableKeys[i], true)
    end

    local cvarList = (ns.Domain and ns.Domain.RaidFrameModel and ns.Domain.RaidFrameModel.CELL_GRID_CVARS) or {}
    local appliedCvars = 0
    local compactCvarApplied = false
    for i = 1, #cvarList do
        local cv = cvarList[i]
        if type(cv) == "table" and type(cv.name) == "string" and type(cv.value) == "string" then
            local existing, gStatus = ns.Api.GameAdapters.GetCVarSafe(cv.name)
            local canApply = (existing ~= nil) or (gStatus == "UNSUPPORTED" and cv.optional ~= true)
            if canApply then
                if existing ~= nil and ps and type(ps.RecordCvarJournal) == "function" then
                    ps:RecordCvarJournal(cv.name, existing)
                end
                if ns.Api.GameAdapters.SetCVarSafe(cv.name, cv.value) then
                    appliedCvars = appliedCvars + 1
                    if cv.name == "useCompactPartyFrames" then
                        compactCvarApplied = true
                    end
                end
            end
        end
    end

    self:RefreshAll()
    local tracked = self:GetTrackedFrameCount()
    ns.Api.SafeAPI.Print(
        "파티창 Cell 스타일 프리셋 적용 완료 (CVar " .. tostring(appliedCvars) .. "개 반영 · 추적 프레임 " .. tostring(tracked) .. "개)"
    )
    if not compactCvarApplied then
        ns.Api.SafeAPI.Print("직사각형 그리드 전환 팁: [ESC > 편집 모드 > 파티창 > 공격대 스타일 파티창 사용]을 체크하세요.")
    end
    if W and type(W.Toast) == "function" then
        W.Toast("Cell 스타일 프리셋 적용", "직업색·자원바·체력% 오버레이 활성화 (CVar " .. tostring(appliedCvars) .. "개)", "SUCCESS", 3.5)
    end
    return true, appliedCvars, compactCvarApplied
end

function RaidFrameSuite:GetReadinessSummary()
    local states = {}
    if ns.Bridges and ns.Bridges.BridgeHost and type(ns.Bridges.BridgeHost.resolved) == "table" then
        for id, rec in pairs(ns.Bridges.BridgeHost.resolved) do
            if type(rec) == "table" then
                states[id] = rec.state
            end
        end
    end
    local nativeOn = ns.Api.ProfileStore:Get("combat", "enhanceUnitRaidFrames") ~= false
    return ns.Domain.RaidFrameModel.EvaluateRaidReadiness(states, nativeOn)
end
