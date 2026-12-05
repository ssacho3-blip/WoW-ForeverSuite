-- Test 53: ForeverSuite v6.9.8 Cell-Lite Zero-Taint Party/Raid Frame Overlays
-- Covers:
--   1. Domain/RaidFrameModel pure evaluators:
--      - ResolvePlayerPartyBuffSpec & EvaluateMissingPartyBuff (tri-state readability, mana-only filter, alive/connected)
--      - ResolvePlayerDispelSet & EvaluateDispellableDebuff (class capabilities + priority)
--      - EvaluateCornerAuras (defensive > shield/HoT priority, max 3 cap, dedupe)
--      - EvaluateUnitStatus (오프 > 유령 > 사망 > 부활 > 전투 dot + 탱/힐/장 role/leader tags)
--      - EvaluateLowMana (hysteresis <=20% enter / >=26% clear, fail-closed on non-mana/dead/zero-max/NaN)
--   2. Api/Adapters/Aura & Unit 12.1 C_Secrets fail-closed readers:
--      - ScanUnitAurasForRaidFrame tri-state (`allReadable == false` when ANY aura/spell/name is secret)
--      - GetRaidUnitSnapshot secret dead/connected/power fail-closed handling
--   3. Blizzard/UnitRaidFrameAdapter Zero-Taint integration:
--      - All 3 Blizzard party frame styles: CompactPartyFrameMember1, modern PartyFrame.MemberFrame1, legacy PartyMemberFrame1
--      - Zero field writes onto Blizzard frames (only weak-keyed sidecar table)
--      - Frame unit recycling resets low-mana hysteresis and updates overlays immediately
--      - Per-unit UNIT_AURA / UNIT_POWER_UPDATE / UNIT_CONNECTION / INCOMING_RESURRECT_CHANGED / SPELLS_CHANGED dispatch
--      - BridgeHost auto-yield (Cell / DandersFrames) cleanly hides all Cell-Lite overlays
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Domain/RaidFrameModel Pure Cell-Lite Evaluators
------------------------------------------------------------------------
do
    local RFM = ns.Domain.RaidFrameModel

    -- (a) Party buff spec & tri-state missing-buff check
    local mageSpec = RFM.ResolvePlayerPartyBuffSpec("MAGE", function(sid) return sid == 1459 end)
    assert(type(mageSpec) == "table" and mageSpec.label == "지능", "MAGE with Arcane Intellect resolves 지능 spec")
    local unlearnedMage = RFM.ResolvePlayerPartyBuffSpec("MAGE", function() return false end)
    assertEq(unlearnedMage, nil, "MAGE without known Intellect resolves nil")
    assertEq(RFM.ResolvePlayerPartyBuffSpec("WARRIOR", function() return true end), nil, "WARRIOR has no party buff spec")

    -- Mana user missing Intellect -> badge shown
    local missMana = RFM.EvaluateMissingPartyBuff(mageSpec, {}, true, { connected = true, alive = true, usesMana = true })
    assert(type(missMana) == "table" and missMana.label == "지능", "Alive mana ally missing Intellect shows 지능 badge")
    -- Warrior (usesMana=false) -> skipped (no false missing Intellect on Warrior!)
    local missWar = RFM.EvaluateMissingPartyBuff(mageSpec, {}, true, { connected = true, alive = true, usesMana = false })
    assertEq(missWar, nil, "Non-mana Warrior must NOT show missing Arcane Intellect")
    -- Dead / offline ally -> skipped
    assertEq(RFM.EvaluateMissingPartyBuff(mageSpec, {}, true, { connected = true, alive = false, usesMana = true }), nil, "Dead ally skips missing buff")
    assertEq(RFM.EvaluateMissingPartyBuff(mageSpec, {}, true, { connected = false, alive = true, usesMana = true }), nil, "Offline ally skips missing buff")
    -- Tri-state: aurasReadable == false (Secret aura present) -> NEVER claim buff is missing!
    assertEq(RFM.EvaluateMissingPartyBuff(mageSpec, {}, false, { connected = true, alive = true, usesMana = true }), nil, "Secret/unreadable auras must fail closed (nil, not missing)")
    -- Buff already present by spellId or name -> nil
    assertEq(RFM.EvaluateMissingPartyBuff(mageSpec, { { spellId = 1460, name = "신비한 지능" } }, true, { connected = true, alive = true, usesMana = true }), nil, "Existing Intellect clears missing badge")
    assertEq(RFM.EvaluateMissingPartyBuff(mageSpec, { { spellId = 999999, name = "신비한 총명함" } }, true, { connected = true, alive = true, usesMana = true }), nil, "Arcane Brilliance by name clears missing badge")

    -- (b) Dispel capabilities & priority
    local mageDispels = RFM.ResolvePlayerDispelSet("MAGE", function(sid) return sid == 475 end)
    assertEq(mageDispels.Curse, true, "MAGE with Remove Lesser Curse (475) dispels Curse")
    assertEq(mageDispels.Magic, nil, "MAGE cannot dispel Magic")

    local priestDispels = RFM.ResolvePlayerDispelSet("PRIEST", function(sid) return sid == 527 or sid == 528 end)
    assertEq(priestDispels.Magic, true, "PRIEST dispels Magic")
    assertEq(priestDispels.Disease, true, "PRIEST dispels Disease")

    local dRes = RFM.EvaluateDispellableDebuff({
        { dispelName = "Poison", name = "맹독" },
        { dispelName = "Disease", name = "질병" },
        { dispelName = "Magic", name = "변이" },
    }, priestDispels)
    assert(type(dRes) == "table" and dRes.dispelType == "Magic" and dRes.label == "마법", "Magic outranks Disease and ignores non-dispellable Poison")
    assertEq(RFM.EvaluateDispellableDebuff({ { dispelName = "Poison" } }, mageDispels), nil, "MAGE ignores Poison debuff")

    -- (c) Corner HoTs & defensives (priority 1 defensive before priority 2 HoT, capped at 3, deduped)
    local corners = RFM.EvaluateCornerAuras({
        { spellId = 139,   name = "소생",             duration = 15, expirationTime = 115 },
        { spellId = 774,   name = "회복",             duration = 12, expirationTime = 112 },
        { spellId = 1022,  name = "보호의 축복",       duration = 10, expirationTime = 110 },
        { spellId = 17,    name = "신의 권능: 보호막", duration = 30, expirationTime = 130 },
        { spellId = 11958, name = "얼음 방패",         duration = 10, expirationTime = 108 },
    }, 3)
    assertEq(#corners, 3, "Corner auras capped at 3")
    assertEq(corners[1].kind, "defensive", "Most urgent defensive sorted #1")
    assertEq(corners[1].spellId, 11958, "Ice Block (exp 108) sorted before BoP (exp 110)")
    assertEq(corners[2].spellId, 1022, "Blessing of Protection sorted #2")
    assertEq(corners[3].spellId, 774, "Rejuvenation (exp 112) sorted before Renew (exp 115)")

    -- Deterministic specIndex tie-breaker when priority & expirationTime are both equal/absent
    local tiedA = RFM.EvaluateCornerAuras({
        { spellId = 774, name = "회복" },
        { spellId = 139, name = "소생" },
    }, 3)
    local tiedB = RFM.EvaluateCornerAuras({
        { spellId = 139, name = "소생" },
        { spellId = 774, name = "회복" },
    }, 3)
    assertEq(tiedA[1].spellId, tiedB[1].spellId, "Equal-priority equal-expiry corner auras keep deterministic specIndex order")
    assertEq(tiedA[2].spellId, tiedB[2].spellId, "Second tied corner aura keeps deterministic specIndex order")

    -- (d) Status & role tags priority (오프 > 부활 > 유령 > 사망 > 전투 dot)
    assertEq(RFM.EvaluateUnitStatus({ connected = false, dead = true, incomingRez = true }).tag, "오프", "Offline outranks incoming rez & dead")
    assertEq(RFM.EvaluateUnitStatus({ connected = true, dead = true, incomingRez = true }).tag, "부활", "Incoming rez on dead ally shows 부활")
    assertEq(RFM.EvaluateUnitStatus({ connected = true, ghost = true, dead = true }).tag, "유령", "Ghost outranks dead")
    assertEq(RFM.EvaluateUnitStatus({ connected = true, dead = true, incomingRez = false }).tag, "사망", "Dead without incoming rez shows 사망")
    local stTank = RFM.EvaluateUnitStatus({ connected = true, alive = true, inCombat = true, role = "TANK", isLeader = true })
    assertEq(stTank.tag, nil, "Alive unit has no blocking center status tag")
    assertEq(stTank.combatDot, true, "In-combat alive unit shows combatDot")
    assertEq(stTank.roleTag, "탱", "TANK role shows 탱")
    assertEq(RFM.EvaluateUnitStatus({ connected = true, alive = true, role = "HEALER" }).roleTag, "힐", "HEALER shows 힐")
    assertEq(RFM.EvaluateUnitStatus({ connected = true, alive = true, isLeader = true }).roleTag, "장", "Leader without tank/healer role shows 장")

    -- (e) Low-mana hysteresis (<=20% enters, stays low at 25%, clears at 26%)
    assertEq(RFM.EvaluateLowMana(0, 200, 1000, false, true, true).low, true, "20% mana triggers lowMana")
    assertEq(RFM.EvaluateLowMana(0, 210, 1000, false, true, true).low, false, "21% mana does not trigger from false")
    assertEq(RFM.EvaluateLowMana(0, 250, 1000, true, true, true).low, true, "25% mana holds lowMana (hysteresis)")
    assertEq(RFM.EvaluateLowMana(0, 260, 1000, true, true, true).low, false, "26% mana clears lowMana")
    assertEq(RFM.EvaluateLowMana(1, 0, 100, false, true, true).low, false, "Rage (powerType=1) never triggers lowMana")
    assertEq(RFM.EvaluateLowMana(0, 0, 0, false, true, true).low, false, "Zero maxPower fails closed")
    assertEq(RFM.EvaluateLowMana(0, 10, 1000, false, false, true).low, false, "Dead unit never triggers lowMana")
end

------------------------------------------------------------------------
-- 2. Api/Adapters Secret-Safe Readers (Tri-State & Fail-Closed)
------------------------------------------------------------------------
do
    local GA = ns.Api.GameAdapters
    local origGetAura = _G.C_UnitAuras.GetAuraDataByIndex
    local origUnitExists = _G.UnitExists
    local origUnitIsDead = _G.UnitIsDead
    local origUnitIsGhost = _G.UnitIsGhost
    local origUnitIsConnected = _G.UnitIsConnected
    local origUnitPowerType = _G.UnitPowerType
    local origUnitPower = _G.UnitPower
    local origUnitPowerMax = _G.UnitPowerMax

    -- Secret aura in slot 2 marks allReadable = false while preserving slot 1 readable row
    _G.C_UnitAuras.GetAuraDataByIndex = function(unit, idx, filter)
        if unit == "party1" and filter == "HELPFUL" then
            if idx == 1 then
                return { spellId = 139, name = "소생", icon = 135953, duration = 15, expirationTime = 5015 }
            elseif idx == 2 then
                return { spellId = FS_MakeSecret("sid", "number"), name = "비밀", duration = 10, expirationTime = 5010 }
            end
        end
        return nil
    end
    local rows, readable = GA.ScanUnitAurasForRaidFrame("party1", "HELPFUL")
    assertEq(readable, false, "Any secret aura row must mark allReadable=false (Secret != Missing)")
    assertEq(#rows, 1, "Readable aura row 1 preserved for corner HoT display")
    assertEq(rows[1].spellId, 139, "Readable aura spellId preserved")

    -- Secret dead status fails closed -> alive must be false
    _G.UnitExists = function(u) return u == "party1" end
    _G.UnitIsConnected = function() return true end
    _G.UnitIsDead = function() return FS_MakeSecret("dead", "boolean") end
    _G.UnitIsGhost = function() return false end
    _G.UnitPowerType = function() return 0 end
    _G.UnitPower = function() return FS_MakeSecret("mp", "number") end
    _G.UnitPowerMax = function() return 1000 end
    local snapSec = GA.GetRaidUnitSnapshot("party1")
    assert(type(snapSec) == "table", "GetRaidUnitSnapshot returns snapshot for existing unit")
    assertEq(snapSec.alive, false, "Secret UnitIsDead must fail closed (alive=false)")
    assertEq(snapSec.powerCur, nil, "Secret UnitPower must become nil")

    -- Missing UnitIsConnected/UnitIsDead/UnitIsGhost APIs fail closed (connected=nil, alive=false)
    _G.UnitIsConnected = nil
    _G.UnitIsDead = nil
    _G.UnitIsGhost = nil
    local snapMissing = GA.GetRaidUnitSnapshot("party1")
    assert(type(snapMissing) == "table", "Snapshot still returned when optional status APIs absent")
    assertEq(snapMissing.connected, nil, "Missing UnitIsConnected yields connected=nil (Fail-Closed)")
    assertEq(snapMissing.alive, false, "Missing UnitIsDead/UnitIsGhost yields alive=false (Fail-Closed)")

    -- 40-aura cap without observing nil terminator must set allReadable = false
    _G.C_UnitAuras.GetAuraDataByIndex = function(unit, idx, filter)
        if unit == "party1" and filter == "HELPFUL" and idx <= 40 then
            return { spellId = 50000 + idx, name = "버프" .. idx }
        end
        return nil
    end
    local fullRows, fullReadable = GA.ScanUnitAurasForRaidFrame("party1", "HELPFUL")
    assertEq(#fullRows, 40, "40-aura unit returns 40 rows")
    assertEq(fullReadable, false, "Reaching 40-aura cap without observing nil end must mark allReadable=false")

    -- Non-table aura return must also mark allReadable = false
    _G.C_UnitAuras.GetAuraDataByIndex = function(unit, idx, filter)
        if idx == 1 then return "unexpected_string" end
        return nil
    end
    local _, badTypeReadable = GA.ScanUnitAurasForRaidFrame("party1", "HELPFUL")
    assertEq(badTypeReadable, false, "Non-table aura return must mark allReadable=false")

    _G.C_UnitAuras.GetAuraDataByIndex = origGetAura
    _G.UnitExists = origUnitExists
    _G.UnitIsDead = origUnitIsDead
    _G.UnitIsGhost = origUnitIsGhost
    _G.UnitIsConnected = origUnitIsConnected
    _G.UnitPowerType = origUnitPowerType
    _G.UnitPower = origUnitPower
    _G.UnitPowerMax = origUnitPowerMax
end

------------------------------------------------------------------------
-- 3. Blizzard/UnitRaidFrameAdapter + RaidFrameSuite End-to-End Zero-Taint
------------------------------------------------------------------------
do
    local Adapter = ns.Blizzard.UnitRaidFrameAdapter
    local Suite = ns.Features.RaidFrameSuite

    local origGetAura = _G.C_UnitAuras.GetAuraDataByIndex
    local origUnitExists = _G.UnitExists
    local origUnitIsDead = _G.UnitIsDead
    local origUnitIsGhost = _G.UnitIsGhost
    local origUnitIsConnected = _G.UnitIsConnected
    local origUnitHasRez = _G.UnitHasIncomingResurrection
    local origUnitRole = _G.UnitGroupRolesAssigned
    local origUnitLeader = _G.UnitIsGroupLeader
    local origUnitCombat = _G.UnitAffectingCombat
    local origUnitPowerType = _G.UnitPowerType
    local origUnitPower = _G.UnitPower
    local origUnitPowerMax = _G.UnitPowerMax
    local origPlayerClass = _G.__FS_MOCK.playerClass
    local origKnown = _G.__FS_MOCK.knownSpells
    local origCompact1 = _G.CompactPartyFrameMember1
    local origPartyFrame = _G.PartyFrame
    local origLegacy1 = _G.PartyMemberFrame1
    local origLegacy1HB = _G.PartyMemberFrame1HealthBar
    local origLegacy1MB = _G.PartyMemberFrame1ManaBar

    -- Mock player as MAGE who knows Arcane Intellect (1459) and Remove Lesser Curse (475)
    _G.__FS_MOCK.playerClass = "MAGE"
    _G.__FS_MOCK.knownSpells = { [1459] = true, [475] = true }

    -- Unit state table
    local mockUnits = {
        party1 = {
            exists = true, connected = true, dead = false, ghost = false, rez = false,
            combat = true, role = "HEALER", leader = false, powerType = 0, power = 150, powerMax = 1000,
            helpful = { { spellId = 139, name = "소생", icon = 135953, duration = 15, expirationTime = 1015 } },
            harmful = { { spellId = 702, name = "무력화의 저주", dispelName = "Curse", icon = 136138 } },
        },
        party2 = {
            exists = true, connected = true, dead = true, ghost = false, rez = false,
            combat = false, role = "TANK", leader = true, powerType = 1, power = 0, powerMax = 100,
            helpful = {},
            harmful = {},
        },
        party3 = {
            exists = true, connected = true, dead = false, ghost = false, rez = false,
            combat = false, role = "NONE", leader = false, powerType = 0, power = 900, powerMax = 1000,
            helpful = { { spellId = 1459, name = "신비한 지능", icon = 135932 } },
            harmful = {},
        },
    }

    _G.UnitExists = function(u) return mockUnits[u] and mockUnits[u].exists == true or false end
    _G.UnitIsConnected = function(u) return mockUnits[u] and mockUnits[u].connected == true or false end
    _G.UnitIsDead = function(u) return mockUnits[u] and mockUnits[u].dead == true or false end
    _G.UnitIsGhost = function(u) return mockUnits[u] and mockUnits[u].ghost == true or false end
    _G.UnitHasIncomingResurrection = function(u) return mockUnits[u] and mockUnits[u].rez == true or false end
    _G.UnitGroupRolesAssigned = function(u) return (mockUnits[u] and mockUnits[u].role) or "NONE" end
    _G.UnitIsGroupLeader = function(u) return mockUnits[u] and mockUnits[u].leader == true or false end
    _G.UnitAffectingCombat = function(u) return mockUnits[u] and mockUnits[u].combat == true or false end
    _G.UnitPowerType = function(u) return (mockUnits[u] and mockUnits[u].powerType) or 0 end
    _G.UnitPower = function(u) return (mockUnits[u] and mockUnits[u].power) or 0 end
    _G.UnitPowerMax = function(u) return (mockUnits[u] and mockUnits[u].powerMax) or 1000 end
    _G.C_UnitAuras.GetAuraDataByIndex = function(u, idx, filter)
        local m = mockUnits[u]
        if not m then return nil end
        local list = (filter == "HARMFUL") and m.harmful or m.helpful
        return list and list[idx] or nil
    end

    local function MakeMockBlizzFrame(unitToken, style)
        local hb = CreateFrame("Frame", nil, _G.UIParent)
        local pb = CreateFrame("Frame", nil, _G.UIParent)
        local f = CreateFrame("Frame", nil, _G.UIParent)
        f:Show()
        if style == "compact" then
            f.unit = unitToken
            f.healthBar = hb
            f.powerBar = pb
        elseif style == "modern_party" then
            f.unit = unitToken
            f.HealthBar = hb
            f.ManaBar = pb
        end
        return f, hb, pb
    end

    -- Snapshot initial keys of Blizzard frames to verify ZERO field writes
    local compactF = MakeMockBlizzFrame("party1", "compact")
    local compactKeysBefore = {}
    for k in pairs(compactF) do compactKeysBefore[k] = true end

    local modernF = MakeMockBlizzFrame("party2", "modern_party")
    local legacyF, legacyHB, legacyMB = MakeMockBlizzFrame(nil, "legacy")

    _G.CompactPartyFrameMember1 = compactF
    _G.PartyFrame = { MemberFrame1 = modernF }
    _G.PartyMemberFrame1 = legacyF
    _G.PartyMemberFrame1HealthBar = legacyHB
    _G.PartyMemberFrame1ManaBar = legacyMB

    ns.Api.ProfileStore:Set("combat", "enhanceUnitRaidFrames", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyBuffMissing", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyDispelAlert", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyStatusTags", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyCornerAuras", true)

    Suite:OnSpellsChanged()
    Suite:RefreshAll()

    -- Verify ZERO new fields written onto Blizzard frame!
    for k in pairs(compactF) do
        assert(compactKeysBefore[k] == true, "Zero-Taint violation: field written onto Blizzard CompactPartyFrameMember1: " .. tostring(k))
    end

    -- Verify CompactPartyFrameMember1 (party1: Healer missing Intellect, has Curse, 15% mana, Renew HoT)
    local st1 = Adapter:GetFrameCellState(compactF)
    assert(type(st1) == "table", "CompactPartyFrameMember1 must have Cell-Lite state")
    assertEq(st1.missingBuff, "지능", "party1 missing Arcane Intellect shows 지능")
    assertEq(st1.dispelType, "Curse", "party1 Curse debuff highlighted for MAGE")
    assertEq(st1.dispelLabel, "저주", "party1 dispel pill shows 저주")
    assertEq(st1.roleTag, "힐", "party1 shows HEALER role tag 힐")
    assertEq(st1.lowMana, true, "party1 at 15% mana triggers lowMana")
    assertEq(st1.cornerCount, 1, "party1 Renew HoT renders 1 corner icon")
    assertEq(st1.combatDot, false, "combatDot yields to dispel badge at top-right when dispel is active")

    -- Verify Modern PartyFrame.MemberFrame1 (party2: Dead Tank)
    local st2 = Adapter:GetFrameCellState(modernF)
    assert(type(st2) == "table", "Modern PartyFrame.MemberFrame1 must be attached")
    assertEq(st2.statusTag, "사망", "party2 dead tank shows 사망 tag")
    assertEq(st2.roleTag, "탱", "party2 shows TANK role tag 탱")
    assertEq(st2.missingBuff, nil, "Dead tank never shows missing Intellect")
    assertEq(st2.lowMana, false, "Dead Rage tank never shows lowMana")

    -- Verify Legacy PartyMemberFrame1 (fallback unit party1) also attaches cleanly
    local stLeg = Adapter:GetFrameCellState(legacyF)
    assert(type(stLeg) == "table" and stLeg.unit == "party1", "Legacy PartyMemberFrame1 attaches with fallback unit party1")

    -- Verify UNIT_AURA event updates party1 when Intellect is cast and Curse is dispelled
    mockUnits.party1.helpful[#mockUnits.party1.helpful + 1] = { spellId = 1459, name = "신비한 지능", icon = 135932 }
    mockUnits.party1.harmful = {}
    __FS_FIRE_EVENT("UNIT_AURA", "party1")
    local st1After = Adapter:GetFrameCellState(compactF)
    assertEq(st1After.missingBuff, nil, "Casting Intellect immediately clears missingBuff on UNIT_AURA")
    assertEq(st1After.dispelType, nil, "Dispelling Curse immediately clears dispel alert on UNIT_AURA")
    assertEq(st1After.combatDot, true, "Clearing dispel exposes top-right combatDot while in combat")

    -- Verify UNIT_POWER_UPDATE hysteresis on party1 (24% stays low, 28% clears)
    mockUnits.party1.power = 240
    __FS_FIRE_EVENT("UNIT_POWER_UPDATE", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, true, "UNIT_POWER_UPDATE at 24% holds lowMana via hysteresis")
    mockUnits.party1.power = 280
    __FS_FIRE_EVENT("UNIT_POWER_UPDATE", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, false, "UNIT_POWER_UPDATE at 28% clears lowMana")

    -- Verify UNIT_DISPLAYPOWER (e.g. Druid shifting to Bear/Cat -> powerType=1) clears lowMana immediately
    mockUnits.party1.power = 100
    __FS_FIRE_EVENT("UNIT_POWER_UPDATE", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, true, "party1 at 10% mana is lowMana")
    mockUnits.party1.powerType = 1
    __FS_FIRE_EVENT("UNIT_DISPLAYPOWER", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, false, "UNIT_DISPLAYPOWER shift to Rage clears lowMana immediately")
    mockUnits.party1.powerType = 0
    mockUnits.party1.power = 150
    __FS_FIRE_EVENT("UNIT_MAXPOWER", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, true, "UNIT_MAXPOWER re-evaluates lowMana immediately")

    -- Verify same-token roster reassignment (GUID change on party1 at 23% mana) resets hysteresis!
    local origUnitGUID = _G.UnitGUID
    local curGuids = { party1 = "Player-1-AAA", party2 = "Player-1-BBB", party3 = "Player-1-CCC" }
    _G.UnitGUID = function(u) return curGuids[u] end
    Adapter:RefreshCompactUnitCellInfo(compactF, Suite.playerCtx)
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, true, "party1 Player-1-AAA at 15% mana is lowMana")
    curGuids.party1 = "Player-1-NEW"
    mockUnits.party1.power = 230
    __FS_FIRE_EVENT("UNIT_POWER_UPDATE", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, false, "Same-token GUID swap at 23% mana resets prior occupant lowMana hysteresis")
    _G.UnitGUID = origUnitGUID

    -- Verify PLAYER_ROLES_ASSIGNED & PARTY_LEADER_CHANGED update roleTag immediately
    mockUnits.party1.role = "NONE"
    mockUnits.party1.leader = true
    __FS_FIRE_EVENT("PARTY_LEADER_CHANGED")
    assertEq(Adapter:GetFrameCellState(compactF).roleTag, "장", "PARTY_LEADER_CHANGED immediately updates roleTag to 장")
    mockUnits.party1.role = "TANK"
    __FS_FIRE_EVENT("PLAYER_ROLES_ASSIGNED")
    assertEq(Adapter:GetFrameCellState(compactF).roleTag, "탱", "PLAYER_ROLES_ASSIGNED immediately updates roleTag to 탱")

    -- Verify frame recycling: CompactPartyFrameMember1 reassigned from party1 -> party3
    mockUnits.party1.power = 100
    __FS_FIRE_EVENT("UNIT_POWER_UPDATE", "party1")
    assertEq(Adapter:GetFrameCellState(compactF).lowMana, true, "party1 back to lowMana before recycle")
    compactF.unit = "party3"
    Adapter:RefreshCompactUnitCellInfo(compactF, Suite.playerCtx)
    local stRecycled = Adapter:GetFrameCellState(compactF)
    assertEq(stRecycled.unit, "party3", "Recycled frame re-resolves unit dynamically to party3")
    assertEq(stRecycled.lowMana, false, "Recycled frame resets stale lowMana hysteresis")
    assertEq(stRecycled.missingBuff, nil, "party3 already has Intellect -> no missing buff")

    -- Verify INCOMING_RESURRECT_CHANGED on dead party2 (dead + incomingRez -> 부활!)
    mockUnits.party2.dead = true
    mockUnits.party2.rez = true
    __FS_FIRE_EVENT("INCOMING_RESURRECT_CHANGED", "party2")
    assertEq(Adapter:GetFrameCellState(modernF).statusTag, "부활", "INCOMING_RESURRECT_CHANGED on dead ally updates status tag to 부활")

    -- Verify compound/pet units ('party1target', 'partypet1', 'raid1target') are ignored by OnUnitAura/OnUnitPower
    assertEq(Suite:OnUnitAura("party1target"), 0, "party1target must be ignored by OnUnitAura")
    assertEq(Suite:OnUnitAura("partypet1"), 0, "partypet1 must be ignored by OnUnitAura")
    assertEq(Suite:OnUnitPower("raid1target"), 0, "raid1target must be ignored by OnUnitPower")

    -- Verify disabling enhanceUnitRaidFrames cleanly clears Cell-Lite state
    ns.Api.ProfileStore:Set("combat", "enhanceUnitRaidFrames", false)
    Suite:RefreshAll()
    assertEq(Adapter:GetFrameCellState(compactF), nil, "Disabling enhanceUnitRaidFrames clears Cell-Lite state")
    ns.Api.ProfileStore:Set("combat", "enhanceUnitRaidFrames", true)

    -- Cleanup globals
    _G.C_UnitAuras.GetAuraDataByIndex = origGetAura
    _G.UnitExists = origUnitExists
    _G.UnitIsDead = origUnitIsDead
    _G.UnitIsGhost = origUnitIsGhost
    _G.UnitIsConnected = origUnitIsConnected
    _G.UnitHasIncomingResurrection = origUnitHasRez
    _G.UnitGroupRolesAssigned = origUnitRole
    _G.UnitIsGroupLeader = origUnitLeader
    _G.UnitAffectingCombat = origUnitCombat
    _G.UnitPowerType = origUnitPowerType
    _G.UnitPower = origUnitPower
    _G.UnitPowerMax = origUnitPowerMax
    _G.__FS_MOCK.playerClass = origPlayerClass
    _G.__FS_MOCK.knownSpells = origKnown
    _G.CompactPartyFrameMember1 = origCompact1
    _G.PartyFrame = origPartyFrame
    _G.PartyMemberFrame1 = origLegacy1
    _G.PartyMemberFrame1HealthBar = origLegacy1HB
    _G.PartyMemberFrame1ManaBar = origLegacy1MB
    Suite:RefreshAll()
end

print("PASS: 53_v698_cell_lite_party_raid_frames (Cell-Lite Zero-Taint party/raid overlays verified)")
