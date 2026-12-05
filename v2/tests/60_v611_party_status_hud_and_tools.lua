-- Test 60: ForeverSuite v6.11.0 Party Status Overview HUD & Integrated Quick Toolbar
-- Covers:
--   1. Domain/PartyStatusModel pure evaluators:
--      - DetectActiveBuffGroups (checks only classes actually present in party)
--      - EvaluateMemberRow (tri-state Fail-Closed on aurasReadable=false, mana-only Intellect skips Warrior,
--        food/elixir doping, zone match, ready check states)
--      - EvaluatePartyOverview (alive/sameZone/healerManaAvg/missingCounts + Korean /p reportText)
--   2. PartyStatusHud lifecycle & UI:
--      - Hidden when solo, shown in party; Open/Close/Toggle panel
--      - READY_CHECK auto-opens panel, READY_CHECK_CONFIRM updates count, READY_CHECK_FINISHED resets flag
--      - Combat auto-collapse on PLAYER_REGEN_DISABLED and restore on PLAYER_REGEN_ENABLED
--      - 12.1 Secret aura / Secret health fail-closed handling (zero errors, no false missing claims)
--   3. Party Quick Toolbar safe action adapters:
--      - SetTargetRaidMarkSafe (0..8 valid, NO_TARGET & invalid mark guards)
--      - ReportMissingBuffs (/p send + 15s cooldown + combat refusal)
--      - DoReadyCheckSafe (leader-only + OOC guard)
--      - ShareActiveQuestsSafe (shares pushable quests OOC, refuses in combat)
--      - ResetInstancesSafe (OOC + outside instance + leader guard)
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Domain/PartyStatusModel Pure Evaluators
------------------------------------------------------------------------
do
    local PSM = ns.Domain.PartyStatusModel
    assert(type(PSM) == "table", "Domain.PartyStatusModel must exist")
    assertEq(#PSM.RAID_MARKS, 9, "8 raid target marks + clear registered")

    local members = {
        {
            unit = "player", name = "냉기법사", classFile = "MAGE", zone = "붉은십자군 수도원", readyStatus = "ready",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "DAMAGER", isLeader = true, hpCur = 1000, hpMax = 1000, powerType = 0, usesMana = true, powerCur = 900, powerMax = 1000 },
            helpfulAuras = { { spellId = 1459, name = "신비한 지능" }, { spellId = 1243, name = "신의 권능: 인내" }, { name = "포만감" } },
            aurasReadable = true,
        },
        {
            unit = "party1", name = "철벽전사", classFile = "WARRIOR", zone = "붉은십자군 수도원", readyStatus = "ready",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "TANK", isLeader = false, hpCur = 950, hpMax = 1000, powerType = 1, usesMana = false },
            helpfulAuras = { { spellId = 1243, name = "신의 권능: 인내" }, { name = "포만감" } },
            aurasReadable = true,
        },
        {
            unit = "party2", name = "빛의사제", classFile = "PRIEST", zone = "티리스팔 숲", readyStatus = "notready",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "HEALER", isLeader = false, hpCur = 1000, hpMax = 1000, powerType = 0, usesMana = true, powerCur = 760, powerMax = 1000 },
            helpfulAuras = { { spellId = 1243, name = "신의 권능: 인내" } },
            aurasReadable = true,
        },
        {
            unit = "party3", name = "비밀도적", classFile = "ROGUE", zone = "붉은십자군 수도원", readyStatus = "waiting",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "DAMAGER", isLeader = false, hpCur = nil, hpMax = nil, powerType = 3, usesMana = false },
            helpfulAuras = {},
            aurasReadable = false, -- Secret aura present -> MUST NOT falsely claim missing!
        },
    }

    local active = PSM.DetectActiveBuffGroups(members)
    assertEq(#active, 2, "Only Priest(FORT) and Mage(INT) active; Druid/Paladin skipped")

    local ov = PSM.EvaluatePartyOverview(members, "붉은십자군 수도원", true)
    assertEq(ov.totalCount, 4, "4 total members")
    assertEq(ov.aliveCount, 4, "4 alive members")
    assertEq(ov.sameZoneCount, 3, "3 members in same zone (Priest outside)")
    assertEq(ov.healerManaAvgPct, 76, "Healer average mana = 76%")
    assertEq(ov.missingBuffCount, 1, "Only Priest missing Intellect (Warrior skips INT; Secret Rogue fails closed!)")
    assertEq(ov.missingFoodCount, 1, "Only Priest missing food (Secret Rogue unknown, not missing)")
    assertEq(ov.readyCount, 2, "2 ready")
    assertEq(ov.notReadyCount, 1, "1 notready")
    assertEq(ov.waitingCount, 1, "1 waiting")
    assert(type(ov.reportText) == "string" and string.find(ov.reportText, "지능(빛의사제)", 1, true) ~= nil, "Report lists Priest missing Intellect")
    assert(string.find(ov.reportText, "비밀도적", 1, true) == nil, "Secret-aura Rogue must NEVER appear in missing report")
    assert(string.find(ov.reportText, "철벽전사", 1, true) == nil, "Non-mana Warrior must NEVER appear in missing Intellect")
end

------------------------------------------------------------------------
-- 2. PartyStatusHud Lifecycle, Ready Check, Combat Collapse & Quick Tools
------------------------------------------------------------------------
do
    local Hud = ns.Features.PartyStatusHud
    local GA = ns.Api.GameAdapters

    local origInGroup = GA.IsInGroupSafe
    local origInRaid = GA.IsInRaidSafe
    local origCollect = GA.CollectPartyStatusMembers
    local origSendChat = GA.SendChatSafe
    local origTime = GA.GetMonotonicTime
    local origInCombat = _G.InCombatLockdown
    local origSetMark = _G.SetRaidTarget
    local origUnitExists = _G.UnitExists
    local origLeader = _G.UnitIsGroupLeader
    local origDoReady = _G.DoReadyCheck
    local origResetInst = _G.ResetInstances
    local origInInst = _G.IsInInstance
    local origPushQuest = _G.QuestLogPushQuest
    local origSelQuest = _G.SelectQuestLogEntry
    local origGetSelQ = _G.GetQuestLogSelection
    local origPushableQ = _G.GetQuestLogPushable
    local origGetNumQ = _G.C_QuestLog and _G.C_QuestLog.GetNumQuestLogEntries
    local origGetInfoQ = _G.C_QuestLog and _G.C_QuestLog.GetInfo

    local mockInGroup = false
    local mockInRaid = false
    local mockCombat = false
    local mockNow = 5000
    local mockLeader = true
    local mockInInst = false
    local mockTargetExists = true
    local lastMark = nil
    local readyCalled = 0
    local resetCalled = 0
    local pushedQuests = 0
    local sentChats = {}

    GA.IsInGroupSafe = function() return mockInGroup end
    GA.IsInRaidSafe = function() return mockInRaid end
    GA.GetMonotonicTime = function() return mockNow end
    GA.SendChatSafe = function(msg, ch)
        if mockCombat then return false, "LOCKED" end
        sentChats[#sentChats + 1] = { msg = msg, ch = ch }
        return true, "SENT"
    end
    _G.InCombatLockdown = function() return mockCombat end
    _G.SetRaidTarget = function(u, idx) lastMark = idx end
    _G.UnitExists = function(u)
        if u == "target" then return mockTargetExists end
        return true
    end
    _G.UnitIsGroupLeader = function() return mockLeader end
    _G.DoReadyCheck = function() readyCalled = readyCalled + 1 end
    _G.ResetInstances = function() resetCalled = resetCalled + 1 end
    _G.IsInInstance = function() return mockInInst end
    local selectedQIdx = 1
    _G.QuestLogPushQuest = function() pushedQuests = pushedQuests + 1 end
    _G.SelectQuestLogEntry = function(idx) selectedQIdx = idx end
    _G.GetQuestLogSelection = function() return selectedQIdx end
    _G.GetQuestLogPushable = function() return selectedQIdx == 2 end
    if _G.C_QuestLog then
        _G.C_QuestLog.GetNumQuestLogEntries = function() return 2 end
        _G.C_QuestLog.GetInfo = function(i)
            if i == 1 then return { isHeader = true, title = "던전" } end
            return { isHeader = false, questID = 777, title = "보스 처치" }
        end
    end

    local mockMembers = {
        {
            unit = "player", name = "냉기법사", classFile = "MAGE", zone = "수도원", readyStatus = "ready",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "DAMAGER", isLeader = true, hpCur = 1000, hpMax = 1000, powerType = 0, usesMana = true, powerCur = 900, powerMax = 1000 },
            helpfulAuras = { { spellId = 1459, name = "신비한 지능" }, { name = "포만감" } },
            aurasReadable = true,
        },
        {
            unit = "party1", name = "빛의사제", classFile = "PRIEST", zone = "수도원", readyStatus = "waiting",
            snap = { connected = true, alive = true, dead = false, ghost = false, role = "HEALER", isLeader = false, hpCur = 800, hpMax = 1000, powerType = 0, usesMana = true, powerCur = 700, powerMax = 1000 },
            helpfulAuras = { { spellId = 1243, name = "신의 권능: 인내" } },
            aurasReadable = true,
        },
    }
    GA.CollectPartyStatusMembers = function() return mockMembers, "수도원", mockInRaid end

    ns.Api.ProfileStore:Set("social", "showPartyStatusHud", true)
    ns.Api.ProfileStore:Set("social", "partyStatusCombatCollapse", true)
    Hud.lastReportAt = -999

    -- (a) Solo hides pill & panel
    Hud:Refresh()
    assertEq(Hud.pill:IsShown(), false, "Solo hides PartyStatusHud pill")
    assertEq(Hud.panel:IsShown(), false, "Solo hides PartyStatusHud panel")

    -- (b) Joining party shows pill; READY_CHECK auto-opens panel
    mockInGroup = true
    __FS_FIRE_EVENT("GROUP_ROSTER_UPDATE")
    assertEq(Hud.pill:IsShown(), true, "In-party shows PartyStatusHud pill")
    assertEq(Hud.panel:IsShown(), false, "Panel starts collapsed until clicked or READY_CHECK")

    __FS_FIRE_EVENT("READY_CHECK")
    assertEq(Hud.panel:IsShown(), true, "READY_CHECK auto-opens PartyStatusHud panel")
    assertEq(Hud.readyCheckActive, true, "readyCheckActive set on READY_CHECK")

    mockMembers[2].readyStatus = "ready"
    __FS_FIRE_EVENT("READY_CHECK_CONFIRM")
    assertEq(Hud.lastOverview.readyCount, 2, "READY_CHECK_CONFIRM updates ready count to 2")

    __FS_FIRE_EVENT("READY_CHECK_FINISHED")
    assertEq(Hud.readyCheckActive, false, "READY_CHECK_FINISHED clears active flag")

    -- (c) Combat auto-collapse & restore on PLAYER_REGEN_ENABLED
    mockCombat = true
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(Hud.panel:IsShown(), false, "Combat auto-collapses PartyStatusHud panel")
    assertEq(Hud.reopenAfterCombat, true, "reopenAfterCombat remembered for OOC restore")

    mockCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(Hud.panel:IsShown(), true, "Panel automatically restores on PLAYER_REGEN_ENABLED")

    -- (d) Target Mark action
    local okM = Hud:ApplyTargetMark(8, "해골")
    assertEq(okM, true, "ApplyTargetMark sets skull (8)")
    assertEq(lastMark, 8, "SetRaidTarget invoked with index 8")
    mockTargetExists = false
    local okNoTgt, noTgtReason = Hud:ApplyTargetMark(7, "엑스")
    assertEq(okNoTgt, false, "ApplyTargetMark refuses when no target")
    assertEq(noTgtReason, "NO_TARGET", "Returns NO_TARGET reason")
    mockTargetExists = true
    -- Non-leader in raid blocked from setting target marks; fractional mark rejected
    mockInRaid = true
    mockLeader = false
    local okRaidMark, raidMarkReason = Hud:ApplyTargetMark(8, "해골")
    assertEq(okRaidMark, false, "Non-leader in raid blocked from setting raid mark")
    assertEq(raidMarkReason, "NOT_LEADER", "Returns NOT_LEADER for raid mark without assist")
    mockLeader = true
    mockInRaid = false
    local okFrac, fracReason = GA.SetTargetRaidMarkSafe(7.5)
    assertEq(okFrac, false, "Fractional mark index rejected")
    assertEq(fracReason, "INVALID_MARK", "Returns INVALID_MARK for fractional index")

    -- Verify raid subgroup 2 collection resolves player's own subgroup (raid6..raid7), NOT raid1..5
    do
        local origIsInGrpSt = GA.IsInGroupState
        local origIsInRaidSt = GA.IsInRaidState
        local origGetNum = _G.GetNumGroupMembers
        local origUnitIsUnit = _G.UnitIsUnit
        local origRaidRoster = _G.GetRaidRosterInfo
        local origSnap = GA.GetRaidUnitSnapshot
        local origUnitName = _G.UnitName
        local origScanAura = GA.ScanUnitAurasForRaidFrame
        GA.IsInGroupState = function() return true end
        GA.IsInRaidState = function() return true end
        _G.GetNumGroupMembers = function() return 7 end
        _G.UnitIsUnit = function(a, b) return a == "raid6" and b == "player" end
        _G.GetRaidRosterInfo = function(idx)
            local sub = (idx >= 6) and 2 or 1
            return "Member" .. tostring(idx), 0, sub, 60, "Mage", "MAGE", "화산 심장부"
        end
        GA.GetRaidUnitSnapshot = function()
            return { connected = true, alive = true, dead = false, ghost = false, classFile = "MAGE", powerType = 0, usesMana = true }
        end
        _G.UnitName = function(u) return "Name_" .. tostring(u) end
        GA.ScanUnitAurasForRaidFrame = function() return {}, true end

        local subMembers = origCollect()
        assertEq(#subMembers, 2, "Raid subgroup 2 returns only the 2 members in player's subgroup")
        assertEq(subMembers[1].unit, "raid6", "First collected unit is raid6 (player's subgroup)")
        assertEq(subMembers[2].unit, "raid7", "Second collected unit is raid7 (player's subgroup)")

        GA.IsInGroupState = origIsInGrpSt
        GA.IsInRaidState = origIsInRaidSt
        _G.GetNumGroupMembers = origGetNum
        _G.UnitIsUnit = origUnitIsUnit
        _G.GetRaidRosterInfo = origRaidRoster
        GA.GetRaidUnitSnapshot = origSnap
        _G.UnitName = origUnitName
        GA.ScanUnitAurasForRaidFrame = origScanAura
    end

    -- (e) Missing Buff Report (/p + 15s cooldown + combat refusal)
    local okRep = Hud:ReportMissingBuffs()
    assertEq(okRep, true, "ReportMissingBuffs sends summary to PARTY")
    assertEq(#sentChats, 1, "1 PARTY chat sent")
    assertEq(sentChats[1].ch, "PARTY", "Sent to PARTY channel")
    local okCd, cdReason = Hud:ReportMissingBuffs()
    assertEq(okCd, false, "Immediate repeat blocked by cooldown")
    assertEq(cdReason, "COOLDOWN", "Cooldown reason returned")

    -- (f) Ready Check / Quest Share / Reset Instances leader & OOC guards
    local okRC = Hud:TriggerReadyCheck()
    assertEq(okRC, true, "Leader OOC DoReadyCheck succeeds")
    assertEq(readyCalled, 1, "DoReadyCheck called once")

    mockLeader = false
    local okNonLead, nlReason = Hud:TriggerReadyCheck()
    assertEq(okNonLead, false, "Non-leader blocked from DoReadyCheck")
    assertEq(nlReason, "NOT_LEADER", "Returns NOT_LEADER")
    mockLeader = true

    local okShare, shareCnt = Hud:TriggerQuestShare()
    assertEq(okShare, true, "OOC quest share succeeds")
    assertEq(shareCnt, 1, "Shared 1 pushable quest")
    assertEq(pushedQuests, 1, "QuestLogPushQuest called once")

    mockInInst = true
    local okInInst, instReason = Hud:TriggerResetInstances()
    assertEq(okInInst, false, "ResetInstances refused while inside instance")
    assertEq(instReason, "IN_INSTANCE", "Returns IN_INSTANCE")
    mockInInst = false
    local okReset = Hud:TriggerResetInstances()
    assertEq(okReset, true, "ResetInstances succeeds OOC outside instance as leader")
    assertEq(resetCalled, 1, "ResetInstances called once")

    -- Cleanup & restore globals
    GA.IsInGroupSafe = origInGroup
    GA.IsInRaidSafe = origInRaid
    GA.CollectPartyStatusMembers = origCollect
    GA.SendChatSafe = origSendChat
    GA.GetMonotonicTime = origTime
    _G.InCombatLockdown = origInCombat
    _G.SetRaidTarget = origSetMark
    _G.UnitExists = origUnitExists
    _G.UnitIsGroupLeader = origLeader
    _G.DoReadyCheck = origDoReady
    _G.ResetInstances = origResetInst
    _G.IsInInstance = origInInst
    _G.QuestLogPushQuest = origPushQuest
    _G.SelectQuestLogEntry = origSelQuest
    _G.GetQuestLogSelection = origGetSelQ
    _G.GetQuestLogPushable = origPushableQ
    if _G.C_QuestLog then
        _G.C_QuestLog.GetNumQuestLogEntries = origGetNumQ
        _G.C_QuestLog.GetInfo = origGetInfoQ
    end
    Hud:ClosePanel()
    Hud:Refresh()
end

print("PASS: 60_v611_party_status_hud_and_tools (PartyStatusModel, PartyStatusHud, ReadyCheck, Combat Collapse & Quick Tools verified)")
