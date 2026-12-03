-- Test 45: ForeverSuite v6.9 Unit/Raid Frame Suite (AC-1..AC-5 ATDD/DDT/BDD Suite)
-- Covers: Domain/RaidFrameModel (ColorCurve specs, 9-class range spells, dispel palette, targeted cast sort/cap, readiness),
--         Domain/Coexistence (10 raid/unit-frame/boss-mod auto-yield policies),
--         Api/Adapters/Unit 12.1 C++ opaque helpers (ColorCurve, C_ClassColor, IsSpellInRange/UnitInRange secret fallback,
--         UnitIsUnit(caster.."target","player") + C_Spell.IsSpellImportant, OOC ClickCast),
--         Blizzard/UnitRaidFrameAdapter Zero-Taint sibling border + SetAlphaFromBoolean + ColorCurve + Dispel AuraContainer,
--         and Features/RaidFrameSuite Personal Targeted Cast HUD + combat-only range ticker (0.00ms OOC idle).
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- AC-1: Domain/RaidFrameModel pure rules
------------------------------------------------------------------------
local RFM = ns.Domain.RaidFrameModel
assert(type(RFM) == "table", "Domain.RaidFrameModel must exist")
assertEq(#RFM.DISPEL_TYPES, 5, "5 canonical dispel types registered")

local lowPts = RFM.BuildHealthCurveSpec("low_alert", 35, 0.95, 0.0)
assert(type(lowPts) == "table" and #lowPts == 4, "low_alert curve has 4 step control points")
assertEq(lowPts[1].x, 0.0, "low_alert starts at 0.0")
assertEq(lowPts[1].a, 0.95, "low_alert alpha is 0.95 at 0%")
assert(lowPts[2].x > 0.348 and lowPts[2].x < 0.350, "low_alert below step sits just under 0.35")
assert(lowPts[3].x > 0.350 and lowPts[3].x < 0.352, "low_alert above step sits just over 0.35")
assertEq(lowPts[3].a, 0.0, "low_alert alpha drops to 0.0 above threshold")
assertEq(lowPts[4].x, 1.0, "low_alert ends at 1.0")

local fullPts = RFM.BuildHealthCurveSpec("full_fade", 100, 1.0, 0.45)
assert(type(fullPts) == "table" and #fullPts == 3, "100% full_fade curve uses 3 control points")
assertEq(fullPts[2].a, 1.0, "injured units stay at full alpha")
assertEq(fullPts[3].a, 0.45, "full HP fades to 0.45")
assertEq(RFM.BuildHealthCurveSpec("invalid", 50), nil, "invalid curve mode returns nil")

-- 9-class friendly range spell resolution
local druidSpell = RFM.ResolveFriendlyRangeSpell("DRUID", function(sid) return sid == 8936 end)
assertEq(druidSpell, 8936, "DRUID resolves Regrowth (8936) when known")
local warSpell = RFM.ResolveFriendlyRangeSpell("WARRIOR", function() return true end)
assertEq(warSpell, nil, "WARRIOR has no friendly ranged spell -> nil (UnitInRange fallback)")

-- Bounded targeted cast evaluator (max 4, important first, drops expired)
local evaluated = RFM.EvaluateTargetedCasts({
    nameplate1 = { caster = "nameplate1", spellId = 101, name = "어둠의 화살", important = false, endTime = 105 },
    nameplate2 = { caster = "nameplate2", spellId = 102, name = "치명적 강타", important = true,  endTime = 108 },
    nameplate3 = { caster = "nameplate3", spellId = 103, name = "만료 주문",   important = true,  endTime = 95 },
    nameplate4 = { caster = "nameplate4", spellId = 104, name = "화염구",     important = false, endTime = 104 },
    nameplate5 = { caster = "nameplate5", spellId = 105, name = "냉기 화살",   important = false, endTime = 106 },
    nameplate6 = { caster = "nameplate6", spellId = 106, name = "보스 광역기", important = true,  endTime = 103 },
}, 100, 4)
assertEq(#evaluated, 4, "EvaluateTargetedCasts caps at maxVisible=4 and drops expired")
assertEq(evaluated[1].spellId, 106, "most urgent important cast sorted #1")
assertEq(evaluated[2].spellId, 102, "second important cast sorted #2")
assertEq(evaluated[3].spellId, 104, "earlier non-important cast sorted #3")

local readyNative = RFM.EvaluateRaidReadiness({}, true)
assert(string.find(readyNative.frameSummary, "v6.9", 1, true), "native readiness reports v6.9 active")
local readyExt = RFM.EvaluateRaidReadiness({ danders_frames = "YIELDED", bigwigs = "YIELDED" }, true)
assert(string.find(readyExt.frameSummary, "DandersFrames", 1, true), "external DandersFrames yield reflected")
assert(string.find(readyExt.bossSummary, "BigWigs", 1, true), "external BigWigs active reflected")

------------------------------------------------------------------------
-- AC-2: Domain/Coexistence 10 raid/unit-frame/boss-mod policies
------------------------------------------------------------------------
local Coex = ns.Domain.Coexistence
local expectedPolicies = {
    "danders_frames", "better_blizz_frames", "grid2", "vuhdo", "cell",
    "inven_raid_frames_3", "inven_unit_frames", "elvui", "bigwigs", "dbm_core",
}
for _, pid in ipairs(expectedPolicies) do
    assert(Coex.DEFAULT_POLICIES[pid] ~= nil, "Coexistence policy missing: " .. pid)
end

-- Verify DandersFrames yields raid_frame_skin, unit_frame_skin, raid_dispel_glow, raid_target_cast_alert
local Host = ns.Bridges.BridgeHost
local origLoaded = _G.C_AddOns and _G.C_AddOns.IsAddOnLoaded
local origExist = _G.C_AddOns and _G.C_AddOns.DoesAddOnExist
if _G.C_AddOns then
    _G.C_AddOns.IsAddOnLoaded = function(name) return name == "DandersFrames" or name == "BigWigs" end
    _G.C_AddOns.DoesAddOnExist = function(name) return name == "DandersFrames" or name == "BigWigs" end
end
Host:ResolveAll(nil, { playerClass = "PRIEST" })
assertEq(Host:GetState("danders_frames"), "YIELDED", "DandersFrames resolves to YIELDED")
assertEq(Host:IsFeatureYielded("raid_frame_skin"), true, "DandersFrames yields raid_frame_skin")
assertEq(Host:IsFeatureYielded("unit_frame_skin"), true, "DandersFrames yields unit_frame_skin")
assertEq(Host:IsFeatureYielded("raid_dispel_glow"), true, "DandersFrames yields raid_dispel_glow")
assertEq(Host:IsFeatureYielded("raid_target_cast_alert"), true, "DandersFrames yields raid_target_cast_alert")
assertEq(Host:IsFeatureYielded("boss_mod_timers"), true, "BigWigs yields boss_mod_timers")

-- Restore clean (no external raid addon) state for native adapter tests
if _G.C_AddOns then
    _G.C_AddOns.IsAddOnLoaded = origLoaded
    _G.C_AddOns.DoesAddOnExist = origExist
end
Host:ResolveAll(nil, { playerClass = "PRIEST" })
assertEq(Host:IsFeatureYielded("raid_frame_skin"), false, "raid_frame_skin active when no external raid frame present")

------------------------------------------------------------------------
-- AC-3: Api/Adapters/Unit 12.1 C++ Opaque Helpers (Secret-Safe)
------------------------------------------------------------------------
local GA = ns.Api.GameAdapters
local savedCurveUtil = _G.C_CurveUtil
local savedCreateColor = _G.CreateColor
local savedUnitHealthPct = _G.UnitHealthPercent
local savedClassColor = _G.C_ClassColor
local savedUnitClassBase = _G.UnitClassBase
local savedIsSecret = _G.issecretvalue

local secretAlphaSentinel = { __secret = true }
local secretClassSentinel = { __secret = true }
_G.issecretvalue = function(v) return type(v) == "table" and v.__secret == true end
_G.CreateColor = function(r, g, b, a)
    return {
        r = r, g = g, b = b, a = a,
        GetRGBA = function(self) return self.r, self.g, self.b, self.a end,
        GetRGB = function(self) return self.r, self.g, self.b end,
    }
end
_G.C_CurveUtil = {
    CreateColorCurve = function()
        local pts = {}
        return {
            points = pts,
            SetType = function(self, t) self.curveType = t end,
            AddPoint = function(self, x, col) pts[#pts + 1] = { x = x, col = col } end,
        }
    end,
}
_G.UnitHealthPercent = function(unit, ignorePred, curve)
    return {
        GetRGBA = function()
            if unit == "party1" then return 1, 0, 0, secretAlphaSentinel end
            return 1, 1, 1, 0
        end,
    }
end
_G.UnitClassBase = function() return secretClassSentinel end
_G.C_ClassColor = {
    GetClassColor = function(cls)
        assert(cls == secretClassSentinel, "secret class passed opaquely to C_ClassColor.GetClassColor")
        return { GetRGB = function() return 0.78, 0.61, 0.43 end }
    end,
}

local builtCurve = GA.BuildColorCurve(lowPts)
assert(type(builtCurve) == "table" and #builtCurve.points == 4, "BuildColorCurve builds 4 points")

local alphaReceived = nil
local fakeOverlay = { SetAlpha = function(_, a) alphaReceived = a end }
assertEq(GA.ApplyHealthCurveAlphaOpaque("party1", fakeOverlay, builtCurve), true, "ApplyHealthCurveAlphaOpaque succeeds on secret alpha")
assertEq(alphaReceived, secretAlphaSentinel, "secret alpha passed straight to SetAlpha with zero Lua comparison")

local barR, barG, barB
local fakeBar = { SetStatusBarColor = function(_, r, g, b) barR, barG, barB = r, g, b end }
assertEq(GA.ApplyClassColorOpaque("party1", fakeBar, 1.0), true, "ApplyClassColorOpaque succeeds on secret class")
assert(barR > 0.77 and barG > 0.60, "opaque class RGB applied to StatusBar")

------------------------------------------------------------------------
-- AC-4: Blizzard/UnitRaidFrameAdapter Zero-Taint Invariants
------------------------------------------------------------------------
local Adapter = ns.Blizzard.UnitRaidFrameAdapter

-- Build a mock Blizzard CompactPartyFrameMember1 and track any illegal direct field writes
local mockKeysBefore = {}
local sepAlphaBool = nil
local mockPowerBar = { IsShown = function() return true end }
local mockHealthBar = {
    SetStatusBarColor = function() end,
    GetWidth = function() return 80 end,
}
local mockCompact = {
    unit = "party1",
    healthBar = mockHealthBar,
    powerBar = mockPowerBar,
    IsForbidden = function() return false end,
    IsShown = function() return true end,
    HookScript = function(self, ev, fn) end,
}
for k in pairs(mockCompact) do mockKeysBefore[k] = true end
_G.CompactPartyFrameMember1 = mockCompact

-- Mock TargetFrame & UnitAffectingCombat
local mockTargetFrame = {
    IsForbidden = function() return false end,
    IsShown = function() return true end,
}
_G.TargetFrame = mockTargetFrame
local savedAffectingCombat = _G.UnitAffectingCombat
_G.UnitAffectingCombat = function(u) return u == "target" end

-- Mock AuraContainer creation for PlayerFrame dispel glow
local mockDispelSlots = 0
local origCreateFrame = _G.CreateFrame
_G.PlayerFrame = { IsForbidden = function() return false end, IsShown = function() return true end }
_G.CreateFrame = function(frameType, name, parent, template)
    if frameType == "AuraContainer" and template == "CustomAuraContainerTemplate" then
        local c = origCreateFrame("Frame", name, parent)
        c.AddAuraSlot = function(_, slotName, filter, opts)
            mockDispelSlots = mockDispelSlots + 1
            if opts and type(opts.initializeFrame) == "function" then
                local auraBtn = origCreateFrame("Frame", nil, c)
                auraBtn.SetHideTooltipInCombat = function() end
                opts.initializeFrame(auraBtn)
            end
        end
        c.SetEnabled = function(self, en) self._enabled = en end
        c.SetUnit = function(self, u) self._unit = u end
        return c
    end
    local f = origCreateFrame(frameType, name, parent, template)
    if type(f.CreateTexture) == "function" then
        local origCT = f.CreateTexture
        f.CreateTexture = function(self, ...)
            local t = origCT(self, ...)
            if type(t) == "table" and type(t.SetAlphaFromBoolean) ~= "function" then
                t.SetAlphaFromBoolean = function(_, b, tA, fA) sepAlphaBool = b end
            end
            return t
        end
    end
    return f
end

Adapter.lowHpCurve = nil
Adapter.fullFadeVeilCurve = nil
local okApply = Adapter:ApplyConfig({
    enabled = true,
    lowHealthGlow = true,
    fullHpFade = true,
    rangeFade = true,
    playerDispelGlow = true,
    targetCombatIcon = true,
    yieldedRaid = false,
    yieldedUnit = false,
    yieldedDispel = false,
})
assertEq(okApply, true, "UnitRaidFrameAdapter:ApplyConfig succeeds")

-- CRITICAL ZERO-TAINT CHECK: ZERO new keys written onto mockCompact (Blizzard frame)!
for k in pairs(mockCompact) do
    assert(mockKeysBefore[k] == true, "ZERO-TAINT VIOLATION: unexpected field written onto Blizzard CompactUnitFrame: " .. tostring(k))
end
assertEq(sepAlphaBool, true, "mana separator used SetAlphaFromBoolean")
assertEq(mockDispelSlots, 5, "CustomAuraContainerTemplate registered all 5 dispel type slots")

local stats = Adapter:GetStats()
assert(stats.trackedCount >= 1, "CompactPartyFrameMember1 tracked in weak table")
assertEq(stats.hasLowHpCurve, true, "lowHpCurve built")
assertEq(stats.hasFullFadeCurve, true, "fullFadeVeilCurve built")
assertEq(stats.hasDispelGlow, true, "player dispel glow container active")

-- UNIT_HEALTH refreshes tracked party1 frame without crashing
assert(Adapter:OnUnitHealth("party1") >= 1, "OnUnitHealth updates tracked party1 compact frame")

------------------------------------------------------------------------
-- AC-5: Features/RaidFrameSuite Personal Targeted Cast HUD & Range Ticker
------------------------------------------------------------------------
local Suite = ns.Features.RaidFrameSuite
local savedUnitExists = _G.UnitExists
local savedUnitCanAttack = _G.UnitCanAttack
local savedUnitIsUnit = _G.UnitIsUnit
local savedUnitCastingInfo = _G.UnitCastingInfo
local savedIsInRaid = _G.IsInRaid
local savedIsSpellImportant = _G.C_Spell and _G.C_Spell.IsSpellImportant

_G.UnitExists = function(u) return u == "nameplate3" or u == "player" or u == "party1" end
_G.UnitCanAttack = function(a, b) return a == "player" and b == "nameplate3" end
_G.UnitIsUnit = function(a, b) return a == "nameplate3target" and b == "player" end
_G.UnitCastingInfo = function(u)
    if u == "nameplate3" then
        return "어둠의 화살", "어둠의 화살", 136197, 1000, 9999999999, false, nil, false, 686
    end
end
if _G.C_Spell then
    _G.C_Spell.IsSpellImportant = function(sid) return sid == 686 end
end

local shownCount = Suite:OnEnemyCastEvent("UNIT_SPELLCAST_START", "nameplate3")
assertEq(shownCount, 1, "Personal Targeted Cast HUD displays hostile cast targeting player")
assert(Suite.castHud and Suite.castHud:IsShown() == true, "targetedCastHud frame is shown")

local afterStop = Suite:OnEnemyCastEvent("UNIT_SPELLCAST_STOP", "nameplate3")
assertEq(afterStop, 0, "Personal Targeted Cast HUD clears on UNIT_SPELLCAST_STOP")
assert(Suite.castHud:IsShown() == false, "targetedCastHud frame hidden when no active casts")

-- Combat-only range ticker invariant: 0 ticker OOC, active in combat+group, cancelled on combat leave
_G.IsInRaid = function() return true end
Suite:OnCombatEnd()
assertEq(Suite.rangeTicker, nil, "OOC range ticker MUST be nil (0.00ms idle CPU)")
Suite:OnCombatStart()
assert(Suite.rangeTicker ~= nil, "In-combat raid range ticker starts cleanly")
Suite:OnCombatEnd()
assertEq(Suite.rangeTicker, nil, "Range ticker cancelled immediately on PLAYER_REGEN_ENABLED")

-- OOC ClickCast guard
local savedInCombatLockdown = _G.InCombatLockdown
local clickCastOpened = false
_G.ToggleClickBindingFrame = function() clickCastOpened = true end
_G.InCombatLockdown = function() return true end
local ccOkCombat, ccReason = Suite:OpenClickCastSettings()
assertEq(ccOkCombat, false, "OpenClickCastSettings blocked during combat")
assertEq(ccReason, "IN_COMBAT", "returns IN_COMBAT reason")
_G.InCombatLockdown = function() return false end
local ccOkOoc = Suite:OpenClickCastSettings()
assertEq(ccOkOoc, true, "OpenClickCastSettings succeeds OOC")
assertEq(clickCastOpened, true, "ToggleClickBindingFrame invoked OOC")

-- Restore mocked globals cleanly
_G.C_CurveUtil = savedCurveUtil
_G.CreateColor = savedCreateColor
_G.UnitHealthPercent = savedUnitHealthPct
_G.C_ClassColor = savedClassColor
_G.UnitClassBase = savedUnitClassBase
_G.issecretvalue = savedIsSecret
_G.UnitAffectingCombat = savedAffectingCombat
_G.CreateFrame = origCreateFrame
_G.UnitExists = savedUnitExists
_G.UnitCanAttack = savedUnitCanAttack
_G.UnitIsUnit = savedUnitIsUnit
_G.UnitCastingInfo = savedUnitCastingInfo
_G.IsInRaid = savedIsInRaid
_G.InCombatLockdown = savedInCombatLockdown
if _G.C_Spell then _G.C_Spell.IsSpellImportant = savedIsSpellImportant end

print("PASS: 45_v69_unit_raid_frame_suite (all AC-1..AC-5 assertions verified)")
