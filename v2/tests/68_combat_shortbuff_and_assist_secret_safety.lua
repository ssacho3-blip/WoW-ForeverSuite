-- Test 68: Priest/Class Short Buff HUD combat C_Secrets persistence, binding dedup,
--          Aura unavailable skip, CombatAssistHud 12.1 Secret-safe low-HP ColorCurve,
--          and optional buffReminderInCombat gate.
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
-- 1. Short Buff HUD: Priest combat C_Secrets persistence & binding dedup
------------------------------------------------------------------------
do
    local CHP = ns.Features.CombatHudPack
    local origUnitAuras = _G.C_UnitAuras
    local origDurUtil = _G.C_DurationUtil
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local origStartTicker = ns.Api.GameAdapters.StartTicker
    local origCancelTicker = ns.Api.GameAdapters.CancelTicker

    local now = 1000.0
    local mockAuras = {}
    local bindCalls = 0
    local cancelledBindings = 0
    local tickerCount = 0

    ns.Api.GameAdapters.GetMonotonicTime = function() return now end
    ns.Api.GameAdapters.StartTicker = function(interval, fn)
        tickerCount = tickerCount + 1
        return { interval = interval, fn = fn, Cancel = function() end }
    end
    ns.Api.GameAdapters.CancelTicker = function() end

    _G.C_UnitAuras = {
        GetAuraDataByIndex = function(unit, idx, filter)
            if unit == "player" and filter == "HELPFUL" then
                return mockAuras[idx]
            end
            return nil
        end,
        GetAuraDuration = function(unit, instId)
            if unit == "player" and instId ~= nil then
                return { _opaque = instId }
            end
            return nil
        end,
        GetPlayerAuraBySpellID = origUnitAuras and origUnitAuras.GetPlayerAuraBySpellID,
    }
    _G.C_DurationUtil = {
        CreateDurationTextBinding = function(durObj, fs)
            bindCalls = bindCalls + 1
            return {
                dur = durObj,
                fs = fs,
                Cancel = function()
                    cancelledBindings = cancelledBindings + 1
                end,
            }
        end,
    }

    ns.Api.ProfileStore:Set("combat", "showShortBuffHud", true)
    CHP.knownShortAuraIds = {}
    CHP.knownLongAuraIds = {}
    CHP:ClearAllBuffBindings()

    -- OOC: Priest has PW:Shield (30s), Renew (15s), and PW:Fortitude (1800s)
    mockAuras = {
        { name = "신의 권능: 인내", spellId = 10938, auraInstanceID = 201, duration = 1800, expirationTime = 2800 },
        { name = "신의 권능: 보호막", spellId = 10901, auraInstanceID = 101, duration = 30, expirationTime = 1025 },
        { name = "소생", spellId = 10929, auraInstanceID = 102, duration = 15, expirationTime = 1012 },
    }
    CHP:RefreshShortBuffs()
    assertTrue(CHP.buffFrame:IsShown() == true, "OOC short buffs shown")
    assertEq(CHP.buffLabels[1]:GetText(), "소생", "Soonest buff (Renew 12s) sorted first")
    assertEq(CHP.buffLabels[2]:GetText(), "신의 권능: 보호막", "Second buff (PW:Shield 25s) sorted second")
    assertEq(CHP.buffLabels[3]:GetText(), "", "Long buff PW:Fortitude excluded from slot 3")
    assertEq(bindCalls, 2, "Native duration bound once per active slot")

    -- Combat start: 12.1 C_Secrets masks duration & expirationTime as Secret Values!
    local secDur = FS_MakeSecret("dur", "number")
    local secExp = FS_MakeSecret("exp", "number")
    mockAuras = {
        { name = "신의 권능: 인내", spellId = 10938, auraInstanceID = 201, duration = secDur, expirationTime = secExp },
        { name = "신의 권능: 보호막", spellId = 10901, auraInstanceID = 101, duration = secDur, expirationTime = secExp },
        { name = "소생", spellId = 10929, auraInstanceID = 102, duration = secDur, expirationTime = secExp },
    }
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertTrue(CHP.buffFrame:IsShown() == true, "Short Buff HUD MUST stay visible on combat entry when duration/expirationTime become Secret")
    assertTrue(CHP.buffTicker == nil, "Pure native-bound Secret buffs stop 0.25s Lua polling ticker (0% idle CPU)")

    -- Repeated UNIT_AURA with same auraInstanceIDs must NOT recreate native bindings
    local bindsAfterCombatStart = bindCalls
    CHP:RefreshShortBuffs()
    assertEq(bindCalls, bindsAfterCombatStart, "Existing auraInstanceID bindings are reused without leaking new bindings")

    -- New combat-cast short buff (Fade, inst 103) appears while newly cast long buff (Inner Fire, inst 202) is filtered out
    mockAuras[4] = { name = "소실", spellId = 586, auraInstanceID = 103, duration = secDur, expirationTime = secExp }
    mockAuras[5] = { name = "내면의 열정", spellId = 10952, auraInstanceID = 202, duration = secDur, expirationTime = secExp }
    CHP:RefreshShortBuffs()
    assertTrue(CHP.buffFrame:IsShown() == true, "Short Buff HUD remains shown with new combat short buff")
    local shownNames = {}
    for i = 1, 4 do
        local txt = CHP.buffLabels[i]:GetText()
        if txt ~= "" then shownNames[txt] = true end
    end
    assertTrue(shownNames["소생"] == true and shownNames["신의 권능: 보호막"] == true and shownNames["소실"] == true,
        "Combat short buffs (Renew, PW:Shield, Fade) all displayed")
    assertTrue(shownNames["신의 권능: 인내"] == nil and shownNames["내면의 열정"] == nil,
        "Long buffs (PW:Fortitude, Inner Fire) excluded even when duration is Secret")

    -- Expiring-soon long buff (<=30s left OOC) stays tracked into combat
    mockAuras = {
        { name = "신의 권능: 인내", spellId = 10938, auraInstanceID = 301, duration = 1800, expirationTime = 1020 },
    }
    CHP:RefreshShortBuffs()
    assertTrue(CHP.buffFrame:IsShown() == true and CHP.buffLabels[1]:GetText() == "신의 권능: 인내",
        "Expiring-soon (20s left) long buff shown OOC")
    mockAuras = {
        { name = "신의 권능: 인내", spellId = 10938, auraInstanceID = 301, duration = secDur, expirationTime = secExp },
    }
    CHP:RefreshShortBuffs()
    assertTrue(CHP.buffFrame:IsShown() == true and CHP.buffLabels[1]:GetText() == "신의 권능: 인내",
        "Expiring-soon long buff stays visible after combat masks duration")

    -- Aura.lua skips UNAVAILABLE slot 1 instead of breaking out of loop early
    mockAuras = {
        [1] = FS_MakeSecret("opaque_aura_row", "table"),
        [2] = { name = "소생", spellId = 10929, auraInstanceID = 401, duration = 15, expirationTime = 1010 },
    }
    local scanned = ns.Api.GameAdapters.GetPlayerHelpfulAuras()
    assertEq(#scanned, 1, "GetPlayerHelpfulAuras skips Secret slot 1 and still reads slot 2")
    assertEq(scanned[1].name, "소생", "Slot 2 Renew preserved after Secret slot 1")

    -- Clear buffs -> bindings cancelled and frame hidden
    mockAuras = {}
    CHP:RefreshShortBuffs()
    assertTrue(CHP.buffFrame:IsShown() == false, "Short Buff HUD hides when no short buffs remain")
    assertTrue(cancelledBindings >= 1, "Old duration bindings cleaned up on hide")

    _G.C_UnitAuras = origUnitAuras
    _G.C_DurationUtil = origDurUtil
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    ns.Api.GameAdapters.StartTicker = origStartTicker
    ns.Api.GameAdapters.CancelTicker = origCancelTicker
end

------------------------------------------------------------------------
-- 2. CombatAssistHud: 12.1 Secret-safe Low-HP ColorCurve & buffReminderInCombat
------------------------------------------------------------------------
do
    local CAH = ns.Features.CombatAssistHud
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origHealth = ns.Api.GameAdapters.GetPlayerHealth
    local origDead = ns.Api.GameAdapters.IsPlayerDeadOrGhost
    local origCurveUtil = _G.C_CurveUtil
    local origCreateColor = _G.CreateColor
    local origUnitHealthPct = _G.UnitHealthPercent
    local origUnitAuras = _G.C_UnitAuras

    local mockPct = 0.80
    _G.CreateColor = function(r, g, b, a)
        return { GetRGBA = function() return r, g, b, a end }
    end
    _G.C_CurveUtil = {
        CreateColorCurve = function()
            local pts = {}
            return {
                SetType = function() end,
                AddPoint = function(_, x, col)
                    pts[#pts + 1] = { x = x, col = col }
                end,
                _eval = function(pct)
                    local chosen = pts[#pts]
                    for i = 1, #pts do
                        if pct <= pts[i].x then
                            chosen = pts[i]
                            break
                        end
                    end
                    return chosen and chosen.col or _G.CreateColor(1, 1, 1, 0)
                end,
            }
        end,
    }
    _G.UnitHealthPercent = function(unit, _, curve)
        if unit == "player" and curve and type(curve._eval) == "function" then
            return curve._eval(mockPct)
        end
        return _G.CreateColor(1, 1, 1, 0)
    end

    ns.Api.GameAdapters.GetPlayerClass = function() return "PRIEST" end
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = function() return false end
    ns.Api.GameAdapters.GetPlayerHealth = function() return nil, nil end -- Simulated 12.1 Secret HP
    CAH.lowHpCurve = nil

    -- Combat Secret HP at 80% -> overlay mounted with C-side alpha 0.0 (invisible until <=30%)
    mockPct = 0.80
    local stHigh = CAH:Refresh(true)
    assertEq(stHigh, "LOW_HP_SECRET", "Secret HP in combat mounts C-side ColorCurve low-HP guard")
    assertTrue(CAH.lowHpSecretWrap:IsShown() == true, "lowHpSecretWrap shown for C-side alpha evaluation")
    assertEq(CAH.lowHpSecretWrap:GetAlpha(), 0.0, "At 80% HP, ColorCurve keeps overlay fully transparent (alpha=0)")

    -- Combat Secret HP drops to 20% -> C-side alpha becomes 1.0 (visible warning!)
    mockPct = 0.20
    local stLow = CAH:Refresh(true)
    assertEq(stLow, "LOW_HP_SECRET", "Secret HP at 20% stays in LOW_HP_SECRET state")
    assertEq(CAH.lowHpSecretWrap:GetAlpha(), 1.0, "At 20% HP, ColorCurve reveals danger warning (alpha=1.0)")

    -- Ghost/Dead suppresses Secret low-HP overlay completely
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = function() return true end
    local stDead = CAH:Refresh(true)
    assertEq(stDead, "CLEAR", "Dead/ghost suppresses Secret low-HP overlay")
    assertTrue(CAH.lowHpSecretWrap:IsShown() == false, "lowHpSecretWrap hidden when dead/ghost")

    -- Priest buffReminderInCombat toggle (default OFF hides in combat; ON keeps alert when readable, fail-closed when Secret)
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = function() return false end
    ns.Api.GameAdapters.GetPlayerHealth = function() return 1000, 1000 end
    _G.__FS_MOCK.playerClass = "PRIEST"
    _G.__FS_MOCK.knownSpells = { [1243] = true, [588] = true }
    _G.__FS_MOCK.activeAuras = {}
    _G.__FS_MOCK.auraSecret = false

    assertEq(ns.Api.ProfileStore:Get("combat", "buffReminderInCombat"), false, "buffReminderInCombat defaults to false")
    assertEq(CAH:Refresh(false), "MISSING_BUFF", "Priest missing buffs shown OOC")
    assertEq(CAH:Refresh(true), "CLEAR", "Default behavior hides buff reminder in combat")

    ns.Api.ProfileStore:Set("combat", "buffReminderInCombat", true)
    local stCombatBuff = CAH:Refresh(true)
    assertEq(stCombatBuff, "MISSING_BUFF", "With buffReminderInCombat=true, Priest missing buffs stay shown in combat")
    assertTrue(CAH.strip:IsShown() == true and string.find(CAH.label:GetText(), "신의 권능: 인내", 1, true) ~= nil,
        "Priest Fortitude missing text visible in combat when enabled")

    -- Secret aura in combat still fails closed even with buffReminderInCombat=true
    _G.__FS_MOCK.auraSecret = true
    local stCombatSecret = CAH:Refresh(true)
    assertEq(stCombatSecret, "AURA_UNAVAILABLE", "Secret aura in combat fails closed without false missing-buff warning")
    _G.__FS_MOCK.auraSecret = false
    ns.Api.ProfileStore:Set("combat", "buffReminderInCombat", false)

    ns.Api.GameAdapters.GetPlayerClass = origClass
    ns.Api.GameAdapters.GetPlayerHealth = origHealth
    ns.Api.GameAdapters.IsPlayerDeadOrGhost = origDead
    _G.C_CurveUtil = origCurveUtil
    _G.CreateColor = origCreateColor
    _G.UnitHealthPercent = origUnitHealthPct
    _G.C_UnitAuras = origUnitAuras
end

print(("PASS: 68_combat_shortbuff_and_assist_secret_safety (%d assertions)"):format(passed))
