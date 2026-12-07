-- Test 69: v6.17.5 Combat HUD Hardening:
--   1. ProcCooldownHud 12.1 C_Secrets cooldown persistence, UNIT_SPELLCAST_SUCCEEDED tracking & binding dedup
--   2. CombatHudPack combat range HUD nil preservation (never false) + Priest/Paladin friendly healing range
--   3. Shaman totem bar combat C_Secrets persistence + 0% idle CPU ticker suppression
--   4. ThreatMeterHud PLAYER_REGEN_DISABLED explicit inCombatOverride (zero flicker) & PLAYER_TARGET_CHANGED sync
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local passed = 0
local function assertEq(actual, expected, msg)
    assert(actual == expected, ("FAIL [%s]: expected=%s, actual=%s"):format(msg, tostring(expected), tostring(actual)))
    passed = passed + 1
end

local function assertTrue(cond, msg)
    assert(cond, "FAIL [" .. tostring(msg) .. "]")
    passed = passed + 1
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- 1. ProcCooldownHud: 12.1 Secret cooldown persistence + cast tracking + binding dedup
------------------------------------------------------------------------
do
    local PCH = ns.Features.ProcCooldownHud
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local origCSpell = _G.C_Spell
    local origDurUtil = _G.C_DurationUtil

    local now = 500.0
    local mockCooldowns = {}
    local bindCalls = 0
    local cancelledBinds = 0

    ns.Api.GameAdapters.GetPlayerClass = function() return "PRIEST" end
    ns.Api.GameAdapters.GetMonotonicTime = function() return now end
    _G.C_Spell = {
        GetSpellCooldown = function(sid) return mockCooldowns[sid] end,
        GetSpellCooldownDuration = function(sid)
            local cd = mockCooldowns[sid]
            if not cd or cd._ended then return nil end
            return { _sid = sid }
        end,
        IsSpellInRange = origCSpell and origCSpell.IsSpellInRange,
        GetSpellInfo = origCSpell and origCSpell.GetSpellInfo,
        IsSpellKnown = origCSpell and origCSpell.IsSpellKnown,
    }
    _G.C_DurationUtil = {
        CreateDurationTextBinding = function(durObj, fs)
            bindCalls = bindCalls + 1
            return {
                dur = durObj,
                fs = fs,
                Cancel = function() cancelledBinds = cancelledBinds + 1 end,
            }
        end,
    }

    ns.Api.ProfileStore:Set("combat", "showSkillCooldowns", true)
    PCH.knownActiveCdIds = {}
    PCH.combatCastCdIds = {}
    PCH:ClearAllCdBindings()

    -- OOC: Priest Power Infusion (10060) on 120s cooldown
    mockCooldowns[10060] = { startTime = 480, duration = 120, isEnabled = true }
    local shownOoc = PCH:RefreshCooldowns()
    assertEq(shownOoc, 1, "OOC Power Infusion cooldown shown")
    assertTrue(PCH.cdCard:IsShown() == true, "Cooldown card visible OOC")
    assertEq(PCH.cdRows[1]:GetText(), "마력 주입", "Power Infusion row label")
    assertEq(bindCalls, 1, "Native cooldown duration bound once")

    -- Combat start: startTime & duration become Secret Values!
    local secStart = FS_MakeSecret("cd_st", "number")
    local secDur = FS_MakeSecret("cd_dur", "number")
    mockCooldowns[10060] = { startTime = secStart, duration = secDur, isEnabled = true }
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertTrue(PCH.cdCard:IsShown() == true, "Cooldown HUD MUST stay visible when combat masks startTime/duration as Secret")
    assertTrue(PCH.cdTicker == nil, "Pure native-bound Secret cooldown stops 0.25s Lua polling ticker")

    -- Repeated SPELL_UPDATE_COOLDOWN reuses existing binding without leaking
    local bindsBefore = bindCalls
    __FS_FIRE_EVENT("SPELL_UPDATE_COOLDOWN")
    assertEq(bindCalls, bindsBefore, "Same spellId binding reused without duplicate CreateDurationTextBinding")

    -- Mid-combat cast of Psychic Scream (8122) while cooldown numbers are Secret -> tracked via UNIT_SPELLCAST_SUCCEEDED!
    mockCooldowns[8122] = { startTime = secStart, duration = secDur, isEnabled = true }
    __FS_FIRE_EVENT("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-1", 8122)
    local names = {}
    for i = 1, 4 do
        local t = PCH.cdRows[i]:GetText()
        if t ~= "" then names[t] = true end
    end
    assertTrue(names["마력 주입"] == true and names["영혼의 절규"] == true,
        "Both pre-combat and mid-combat Secret cooldowns visible simultaneously")

    -- Uncast spell (Inner Focus 14751) with Secret numbers and no activeHint MUST NOT fabricate a cooldown row!
    mockCooldowns[14751] = { startTime = secStart, duration = secDur, isEnabled = true }
    PCH:RefreshCooldowns()
    assertTrue(PCH.cdRows[3]:GetText() == "", "Uncast spell without activeHint never fabricates a cooldown row")

    -- Cooldowns finish (isActive == false / nil durObj) -> cleared and bindings cancelled
    mockCooldowns[10060].isActive = false
    mockCooldowns[8122]._ended = true
    local shownDone = PCH:RefreshCooldowns()
    assertEq(shownDone, 0, "Finished Secret cooldowns (isActive=false / nil durObj) clear cleanly")
    assertTrue(PCH.cdCard:IsShown() == false and cancelledBinds >= 2, "Card hides and bindings cleaned up")

    ns.Api.GameAdapters.GetPlayerClass = origClass
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    _G.C_Spell = origCSpell
    _G.C_DurationUtil = origDurUtil
end

------------------------------------------------------------------------
-- 2. Target Range HUD: nil preservation + Priest friendly healing range in combat
------------------------------------------------------------------------
do
    local CHP = ns.Features.CombatHudPack
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origCSpell = _G.C_Spell
    local origExists = _G.UnitExists
    local origCanAttack = _G.UnitCanAttack

    local hostileTarget = false
    local spellRangeMap = {}

    ns.Api.GameAdapters.GetPlayerClass = function() return "PRIEST" end
    _G.UnitExists = function(u) return u == "target" end
    _G.UnitCanAttack = function(_, u) return (u == "target") and hostileTarget or false end
    _G.C_Spell = {
        IsSpellInRange = function(sid, u)
            if u ~= "target" then return nil end
            return spellRangeMap[sid]
        end,
    }

    -- IsSpellInRangeSafe MUST preserve nil (never coerce nil -> false)
    spellRangeMap = {}
    assertEq(ns.Api.GameAdapters.IsSpellInRangeSafe(585, "target"), nil, "IsSpellInRangeSafe preserves nil for invalid/unknown spell")

    -- Combat friendly target (ally tank): Smite(585)=nil, Lesser Heal(2050)=true -> shows "치유 사거리 내 V"
    hostileTarget = false
    spellRangeMap = { [585] = nil, [2050] = true }
    CHP:RefreshRange(true)
    assertTrue(CHP.rangeFrame:IsShown() == true, "Friendly target range shown in combat for Priest")
    assertEq(CHP.rangeLabel:GetText(), "치유 사거리 내 V", "Priest targeting in-range ally displays healing range in-range")

    -- Ally moves out of healing range (2050=false) -> shows "치유 사거리 밖 X"
    spellRangeMap = { [2050] = false }
    CHP:RefreshRange(true)
    assertTrue(CHP.rangeFrame:IsShown() == true, "Out-of-range ally shown")
    assertEq(CHP.rangeLabel:GetText(), "치유 사거리 밖 X", "Priest targeting out-of-range ally displays healing out-of-range")

    -- Combat hostile target: Smite(585)=true -> shows "사거리 내 V"
    hostileTarget = true
    spellRangeMap = { [585] = true, [2050] = nil }
    CHP:RefreshRange(true)
    assertTrue(CHP.rangeFrame:IsShown() == true and CHP.rangeLabel:GetText() == "사거리 내 V",
        "Hostile target uses offensive spell range")

    -- Low-level / unknown spells returning nil -> cleanly hidden (never false "사거리 밖 X")
    spellRangeMap = {}
    CHP:RefreshRange(true)
    assertTrue(CHP.rangeFrame:IsShown() == false, "All-nil spell checks hide range HUD instead of false out-of-range")

    ns.Api.GameAdapters.GetPlayerClass = origClass
    _G.C_Spell = origCSpell
    _G.UnitExists = origExists
    _G.UnitCanAttack = origCanAttack
end

------------------------------------------------------------------------
-- 3. Shaman Totem Bar: combat Secret duration persistence + 0% idle ticker
------------------------------------------------------------------------
do
    local CAH = ns.Features.CombatAssistHud
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origTotemInfo = _G.GetTotemInfo
    local origHealth = ns.Api.GameAdapters.GetPlayerHealth
    local origDead = ns.Api.GameAdapters.IsPlayerDeadOrGhost

    ns.Api.GameAdapters.GetPlayerClass = function() return "SHAMAN" end
    ns.Api.GameAdapters.GetPlayerHealth = function() return 1000, 1000 end
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = function() return false end

    local secStart = FS_MakeSecret("totem_st", "number")
    local secDur = FS_MakeSecret("totem_dur", "number")
    _G.GetTotemInfo = function(slot)
        if slot == 1 then
            return true, "불타는 토템", secStart, secDur, 135825
        end
        return false, "", 0, 0, nil
    end

    local st = CAH:Refresh(true)
    assertEq(st, "SHAMAN_TOTEMS", "Shaman active totem stays visible when startTime/duration are Secret")
    assertTrue(CAH.strip:IsShown() == true and string.find(CAH.label:GetText(), "불 활성", 1, true) ~= nil,
        "Secret-duration totem renders honest active badge without fabricated seconds")
    assertTrue(CAH.totemTicker == nil, "Secret-only totem does not spin 1.0s Lua polling ticker")

    ns.Api.GameAdapters.GetPlayerClass = origClass
    _G.GetTotemInfo = origTotemInfo
    ns.Api.GameAdapters.GetPlayerHealth = origHealth
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = origDead
end

------------------------------------------------------------------------
-- 4. ThreatMeterHud: PLAYER_REGEN_DISABLED immediate show (no InCombatLockdown flicker)
------------------------------------------------------------------------
do
    local TMH = ns.Features.ThreatMeterHud
    local origInCombat = ns.Api.SafeAPI.InCombat
    local origRoster = ns.Api.GameAdapters.GetRosterUnitTokens
    local origSample = ns.Api.GameAdapters.GetUnitThreatSample

    ns.Api.SafeAPI.InCombat = function() return false end -- Simulates PLAYER_REGEN_DISABLED before InCombatLockdown flips true
    ns.Api.GameAdapters.GetRosterUnitTokens = function() return { "player" }, true end
    ns.Api.GameAdapters.GetUnitThreatSample = function()
        return { unit = "player", name = "사제", class = "PRIEST", isPlayer = true, isSecret = false, isTanking = false, status = 1, scaledPct = 72, threatValue = 4500 }
    end

    ns.Api.ProfileStore:Set("combat", "showThreatMeter", true)
    TMH:OnCombatStart()
    assertTrue(TMH.card:IsShown() == true, "ThreatMeterHud displays immediately on OnCombatStart even before InCombatLockdown() returns true")

    TMH:OnCombatEnd()
    assertTrue(TMH.card:IsShown() == false, "ThreatMeterHud hides cleanly on OnCombatEnd")

    ns.Api.SafeAPI.InCombat = origInCombat
    ns.Api.GameAdapters.GetRosterUnitTokens = origRoster
    ns.Api.GameAdapters.GetUnitThreatSample = origSample
end

print(("PASS: 69_combat_cooldown_range_totem_threat_fixes (%d assertions)"):format(passed))
