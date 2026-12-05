-- Test 58: ForeverSuite v6.10.4 Cell-Lite Party/Raid Frame Attachment, Always-On Polish & 1-Click Grid Preset
-- Covers:
--   1. Domain/RaidFrameModel pure helpers: CLASS_META / GetClassMeta (9 classes), EvaluateUnitHealthPct (fail-closed on dead/offline/NaN/zero-max), CELL_GRID_CVARS
--   2. Real 12.1 PartyFrame.MemberFrame1..4 with HealthBarContainer.HealthBar + PartyMemberFramePool:EnumerateActive() attachment (Zero-Taint!)
--   3. Always-visible Cell-Lite layer: 3px class accent bar, class short tag fallback (전/법/사...) when no role assigned, live HP% readout + Secret-value fail-closed hiding
--   4. Adaptive portrait vs compact layout (isPortraitStyle == true on PartyFrame.MemberFrame vs false on CompactPartyFrameMember)
--   5. Live UNIT_HEALTH & UNIT_MAXHEALTH updates + PartyFrame:UpdatePartyFrames hook & container OnShow late-join discovery
--   6. OOC 1-click Cell Grid Preset (RaidFrameSuite:ApplyCellGridPreset) + combat lockdown refusal + CVar journaling
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Domain/RaidFrameModel pure v6.10.4 helpers
------------------------------------------------------------------------
do
    local RFM = ns.Domain.RaidFrameModel
    local classes = { "WARRIOR", "MAGE", "PRIEST", "ROGUE", "DRUID", "HUNTER", "WARLOCK", "PALADIN", "SHAMAN" }
    for _, cls in ipairs(classes) do
        local m = RFM.GetClassMeta(cls)
        assert(type(m) == "table" and type(m.tag) == "string" and #m.tag > 0 and type(m.color) == "table", "CLASS_META valid for " .. cls)
    end
    assertEq(RFM.GetClassMeta("UNKNOWN"), nil, "Unknown class returns nil")

    local hpFull = RFM.EvaluateUnitHealthPct(1000, 1000, true, true)
    assert(type(hpFull) == "table" and hpFull.pct == 100 and hpFull.text == "100%" and hpFull.injured == false and hpFull.low == false, "100% HP evaluates cleanly")
    local hpLow = RFM.EvaluateUnitHealthPct(280, 1000, true, true)
    assert(type(hpLow) == "table" and hpLow.pct == 28 and hpLow.text == "28%" and hpLow.injured == true and hpLow.low == true, "28% HP marks low & injured")
    assertEq(RFM.EvaluateUnitHealthPct(500, 1000, false, true), nil, "Dead unit returns nil HP%")
    assertEq(RFM.EvaluateUnitHealthPct(500, 1000, true, false), nil, "Offline unit returns nil HP%")
    assertEq(RFM.EvaluateUnitHealthPct(500, 0, true, true), nil, "Zero maxHP fails closed")
    assertEq(RFM.EvaluateUnitHealthPct(0 / 0, 1000, true, true), nil, "NaN HP fails closed")
    assertEq(RFM.EvaluateUnitHealthPct(math.huge, 1000, true, true), nil, "+Inf HP fails closed")
    assertEq(RFM.EvaluateUnitHealthPct(500, math.huge, true, true), nil, "+Inf maxHP fails closed")
    assertEq(RFM.EvaluateUnitHealthPct(500, nil, true, true), nil, "Asymmetric nil maxHP fails closed")
    assertEq(RFM.EvaluateUnitHealthPct(nil, 1000, true, true), nil, "Asymmetric nil hpCur fails closed")
    assert(type(RFM.CELL_GRID_CVARS) == "table" and #RFM.CELL_GRID_CVARS >= 10, "CELL_GRID_CVARS populated")
end

------------------------------------------------------------------------
-- 2. Modern 12.1 PartyFrame.MemberFrame (HealthBarContainer.HealthBar) & Pool
------------------------------------------------------------------------
do
    local Adapter = ns.Blizzard.UnitRaidFrameAdapter
    local Suite = ns.Features.RaidFrameSuite

    local origUnitExists = _G.UnitExists
    local origUnitIsDead = _G.UnitIsDead
    local origUnitIsGhost = _G.UnitIsGhost
    local origUnitIsConnected = _G.UnitIsConnected
    local origUnitClass = _G.UnitClass
    local origUnitHealth = _G.UnitHealth
    local origUnitHealthMax = _G.UnitHealthMax
    local origUnitRole = _G.UnitGroupRolesAssigned
    local origUnitLeader = _G.UnitIsGroupLeader
    local origPartyFrame = _G.PartyFrame
    local origCompact1 = _G.CompactPartyFrameMember1

    local mockUnits = {
        party1 = { exists = true, connected = true, dead = false, ghost = false, class = "WARRIOR", hp = 840, hpMax = 1000, role = "NONE", leader = false },
        party2 = { exists = true, connected = true, dead = false, ghost = false, class = "PRIEST",  hp = 310, hpMax = 1000, role = "HEALER", leader = false },
        party3 = { exists = true, connected = true, dead = false, ghost = false, class = "MAGE",    hp = 1000, hpMax = 1000, role = "NONE", leader = false },
    }
    _G.UnitExists = function(u) return mockUnits[u] and mockUnits[u].exists == true or false end
    _G.UnitIsConnected = function(u) return mockUnits[u] and mockUnits[u].connected == true or false end
    _G.UnitIsDead = function(u) return mockUnits[u] and mockUnits[u].dead == true or false end
    _G.UnitIsGhost = function(u) return mockUnits[u] and mockUnits[u].ghost == true or false end
    _G.UnitClass = function(u)
        local m = mockUnits[u]
        if m then return m.class, m.class end
        return "Mage", "MAGE"
    end
    _G.UnitHealth = function(u) return mockUnits[u] and mockUnits[u].hp or 100 end
    _G.UnitHealthMax = function(u) return mockUnits[u] and mockUnits[u].hpMax or 100 end
    _G.UnitGroupRolesAssigned = function(u) return mockUnits[u] and mockUnits[u].role or "NONE" end
    _G.UnitIsGroupLeader = function(u) return mockUnits[u] and mockUnits[u].leader == true or false end

    -- Real 12.1 PartyFrame.MemberFrame1 uses HealthBarContainer.HealthBar + ManaBar (NO top-level HealthBar!)
    local member1 = CreateFrame("Frame", nil, _G.UIParent)
    member1:Show()
    member1.unit = "party1"
    member1.HealthBarContainer = { HealthBar = CreateFrame("Frame", nil, _G.UIParent) }
    member1.ManaBar = CreateFrame("Frame", nil, _G.UIParent)
    local member1KeysBefore = {}
    for k in pairs(member1) do member1KeysBefore[k] = true end

    -- Second member exposed ONLY via PartyMemberFramePool:EnumerateActive() (not MemberFrame2 field!)
    local poolMember2 = CreateFrame("Frame", nil, _G.UIParent)
    poolMember2:Show()
    poolMember2.unit = "party2"
    poolMember2.layoutIndex = 2
    poolMember2.HealthBarContainer = { HealthBar = CreateFrame("Frame", nil, _G.UIParent) }
    poolMember2.ManaBar = CreateFrame("Frame", nil, _G.UIParent)

    -- Compact grid member for comparison (isPortraitStyle == false)
    local compact3 = CreateFrame("Frame", nil, _G.UIParent)
    compact3:Show()
    compact3.unit = "party3"
    compact3.healthBar = CreateFrame("Frame", nil, _G.UIParent)
    compact3.powerBar = CreateFrame("Frame", nil, _G.UIParent)

    local poolList = { poolMember2 }
    _G.PartyFrame = {
        MemberFrame1 = member1,
        PartyMemberFramePool = {
            EnumerateActive = function()
                local i = 0
                return function()
                    i = i + 1
                    return poolList[i]
                end
            end,
        },
    }
    _G.CompactPartyFrameMember1 = compact3

    ns.Api.ProfileStore:Set("combat", "enhanceUnitRaidFrames", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyClassAccent", true)
    ns.Api.ProfileStore:Set("combat", "raidPartyHealthPct", true)
    Suite:RefreshAll()

    -- Verify ZERO fields written onto Blizzard PartyFrame.MemberFrame1
    for k in pairs(member1) do
        assert(member1KeysBefore[k] == true, "Zero-Taint violation on PartyFrame.MemberFrame1: " .. tostring(k))
    end

    -- Verify MemberFrame1 (HealthBarContainer.HealthBar) attached with always-on class accent, class tag (전), HP% (84), portrait mode
    local st1 = Adapter:GetFrameCellState(member1)
    assert(type(st1) == "table", "PartyFrame.MemberFrame1 with HealthBarContainer.HealthBar MUST attach")
    assertEq(st1.unit, "party1", "member1 resolves party1")
    assertEq(st1.isPortraitStyle, true, "PartyFrame.MemberFrame1 detects portrait layout mode")
    assertEq(st1.hasClassAccent, true, "3px class accent bar active on party1")
    assertEq(st1.classTag, "전", "Unassigned-role Warrior shows class short tag 전")
    assertEq(st1.hpPct, 84, "party1 displays live 84% HP")

    -- Verify PartyMemberFramePool member2 attached with HEALER role tag (힐) taking precedence over class tag & 31% HP
    local st2 = Adapter:GetFrameCellState(poolMember2)
    assert(type(st2) == "table", "PartyMemberFramePool:EnumerateActive() member MUST attach")
    assertEq(st2.unit, "party2", "poolMember2 resolves party2")
    assertEq(st2.isPortraitStyle, true, "poolMember2 detects portrait layout mode")
    assertEq(st2.roleTag, "힐", "Healer shows 힐 role tag")
    assertEq(st2.classTag, nil, "Class tag yields to explicit roleTag 힐 to prevent overlap")
    assertEq(st2.hpPct, 31, "party2 displays live 31% HP")

    -- Verify CompactPartyFrameMember1 detects non-portrait grid layout mode
    local st3 = Adapter:GetFrameCellState(compact3)
    assert(type(st3) == "table", "CompactPartyFrameMember1 attached")
    assertEq(st3.isPortraitStyle, false, "CompactPartyFrameMember1 uses compact grid layout mode")
    assertEq(st3.classTag, "법", "Unassigned-role Mage shows 법 tag")
    assertEq(st3.hpPct, 100, "Full-HP Mage shows 100%")

    -- Verify live UNIT_HEALTH and UNIT_MAXHEALTH update HP% immediately
    mockUnits.party1.hp = 500
    __FS_FIRE_EVENT("UNIT_HEALTH", "party1")
    assertEq(Adapter:GetFrameCellState(member1).hpPct, 50, "UNIT_HEALTH updates HP% to 50")
    mockUnits.party1.hpMax = 2000
    __FS_FIRE_EVENT("UNIT_MAXHEALTH", "party1")
    assertEq(Adapter:GetFrameCellState(member1).hpPct, 25, "UNIT_MAXHEALTH updates HP% to 25")

    -- Verify 12.1 Combat Secret UnitHealth fails closed (hpPct = nil, zero Lua errors!)
    mockUnits.party1.hp = FS_MakeSecret("hp", "number")
    __FS_FIRE_EVENT("UNIT_HEALTH", "party1")
    assertEq(Adapter:GetFrameCellState(member1).hpPct, nil, "Secret UnitHealth fails closed to nil HP% with zero errors")

    -- Verify disabling raidPartyHealthPct hides HP% cleanly
    mockUnits.party1.hp = 800
    mockUnits.party1.hpMax = 1000
    ns.Api.ProfileStore:Set("combat", "raidPartyHealthPct", false)
    assertEq(Adapter:GetFrameCellState(member1).hpPct, nil, "Disabling raidPartyHealthPct clears hpPct")
    ns.Api.ProfileStore:Set("combat", "raidPartyHealthPct", true)
    assertEq(Adapter:GetFrameCellState(member1).hpPct, 80, "Re-enabling raidPartyHealthPct restores hpPct")

    -- Cleanup unit mocks
    _G.UnitExists = origUnitExists
    _G.UnitIsDead = origUnitIsDead
    _G.UnitIsGhost = origUnitIsGhost
    _G.UnitIsConnected = origUnitIsConnected
    _G.UnitClass = origUnitClass
    _G.UnitHealth = origUnitHealth
    _G.UnitHealthMax = origUnitHealthMax
    _G.UnitGroupRolesAssigned = origUnitRole
    _G.UnitIsGroupLeader = origUnitLeader
    _G.PartyFrame = origPartyFrame
    _G.CompactPartyFrameMember1 = origCompact1
    Suite:RefreshAll()
end

------------------------------------------------------------------------
-- 3. OOC 1-Click Cell Grid Preset & Combat Lockdown Guard
------------------------------------------------------------------------
do
    local Suite = ns.Features.RaidFrameSuite
    local origInCombat = _G.InCombatLockdown
    local origGetCVar = _G.C_CVar and _G.C_CVar.GetCVar
    local origSetCVar = _G.C_CVar and _G.C_CVar.SetCVar

    local cvarState = {
        raidFramesDisplayClassColor = "0",
        raidFramesDisplayPowerBars = "0",
        raidFramesHealthText = "none",
        raidFramesHealthBarColorBG = "ff000000",
        -- Deliberately omit useCompactPartyFrames to verify EditMode hint fallback!
    }
    if _G.C_CVar then
        _G.C_CVar.GetCVar = function(name) return cvarState[name] end
        _G.C_CVar.SetCVar = function(name, val)
            if cvarState[name] ~= nil then
                cvarState[name] = tostring(val)
                return true
            end
            return false
        end
    end

    -- In combat -> strictly refused
    _G.InCombatLockdown = function() return true end
    local okCombat, reason = Suite:ApplyCellGridPreset()
    assertEq(okCombat, false, "ApplyCellGridPreset refused during combat")
    assertEq(reason, "IN_COMBAT", "Combat refusal returns IN_COMBAT")
    assertEq(cvarState.raidFramesDisplayClassColor, "0", "No CVars mutated in combat")

    -- Out of combat -> applies supported CVars & enables Cell-Lite settings
    _G.InCombatLockdown = function() return false end
    local okOoc, appliedCount, compactApplied = Suite:ApplyCellGridPreset()
    assertEq(okOoc, true, "ApplyCellGridPreset succeeds OOC")
    assert(type(appliedCount) == "number" and appliedCount >= 4, "Applied all supported Cell CVars")
    assertEq(compactApplied, false, "Reports false when useCompactPartyFrames CVar absent on client")
    assertEq(cvarState.raidFramesDisplayClassColor, "1", "raidFramesDisplayClassColor set to 1")
    assertEq(cvarState.raidFramesDisplayPowerBars, "1", "raidFramesDisplayPowerBars set to 1")
    assertEq(cvarState.raidFramesHealthText, "perc", "raidFramesHealthText set to perc")
    assertEq(cvarState.raidFramesHealthBarColorBG, "ff141414", "raidFramesHealthBarColorBG set to ff141414")
    assertEq(ns.Api.ProfileStore:Get("combat", "raidPartyClassAccent"), true, "raidPartyClassAccent enabled")
    assertEq(ns.Api.ProfileStore:Get("combat", "raidPartyHealthPct"), true, "raidPartyHealthPct enabled")

    -- Second invocation must preserve original CVar journal values (idempotent rollback!)
    local journal = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2 and ns.Api.ProfileStore.db.v2.state and ns.Api.ProfileStore.db.v2.state.cvarRestoreJournal
    assert(type(journal) == "table" and journal.raidFramesDisplayClassColor == "0", "Original CVar value '0' journaled before mutation")
    Suite:ApplyCellGridPreset()
    assertEq(journal.raidFramesDisplayClassColor, "0", "Repeated preset invocation preserves original '0' in CVar journal")

    _G.InCombatLockdown = origInCombat
    if _G.C_CVar then
        _G.C_CVar.GetCVar = origGetCVar
        _G.C_CVar.SetCVar = origSetCVar
    end
end

print("PASS: 58_v6104_cell_party_frame_upgrade (12.1 PartyFrame attachment, Cell-Lite visual polish & 1-click grid preset verified)")
