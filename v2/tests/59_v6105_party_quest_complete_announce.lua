-- Test 59: ForeverSuite v6.10.5 Party Chat Quest Completion Announcer
-- Covers:
--   1. Default ON (social.questAnnounceParty == true) + 1-time migration preserves subsequent manual OFF toggle
--   2. TravelQuestModel.DiffQuestProgress(..., { completeOnly = true }): suppresses intermediate objectives,
--      emits completion-only announcement, ignores failed quests and instant-complete pickup quests
--   3. OOC party completion announces immediately to PARTY channel via QUEST_LOG_UPDATE / QUEST_WATCH_UPDATE without duplicates
--   4. In-combat quest completion queues safely (0 sends during combat) and flushes immediately on PLAYER_REGEN_ENABLED
--   5. Leaving party or converting to raid clears pendingQueue; stale (>120s) queued announcements drop cleanly
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Default ON & Pure Domain completeOnly Filter
------------------------------------------------------------------------
do
    assertEq(ns.Api.ProfileStore:Get("social", "questAnnounceParty"), true, "social.questAnnounceParty defaults to true in v6.10.5")
    assertEq(ns.Api.ProfileStore:GetState("v6105QuestAnnounceDefaultMigrated"), true, "v6.10.5 one-time migration flag set")

    local TQM = ns.Domain.TravelQuestModel
    local a0, st1 = TQM.DiffQuestProgress(nil, {
        { questID = 501, title = "데피아즈단 소탕", isComplete = false, objectives = { { text = "강도 0/8", finished = false } } },
    }, { completeOnly = true })
    assertEq(#a0, 0, "Prime emits 0 announcements")

    -- Intermediate objective completion must be suppressed in completeOnly mode
    local a1, st2 = TQM.DiffQuestProgress(st1, {
        { questID = 501, title = "데피아즈단 소탕", isComplete = false, objectives = { { text = "강도 8/8", finished = true } } },
        { questID = 502, title = "즉시 완료 퀘스트", isComplete = true, objectives = {} },
    }, { completeOnly = true })
    assertEq(#a1, 0, "completeOnly suppresses intermediate objectives and newly picked-up already-complete quests")

    -- Failed quest marked isComplete must never announce
    local aFail, st3 = TQM.DiffQuestProgress(st2, {
        { questID = 501, title = "데피아즈단 소탕", isComplete = true, isFailed = true, objectives = { { text = "강도 8/8", finished = true } } },
    }, { completeOnly = true })
    assertEq(#aFail, 0, "Failed quest must not announce completion")

    -- Full quest completion emits exactly 1 announcement
    local aDone, _ = TQM.DiffQuestProgress(st3, {
        { questID = 501, title = "데피아즈단 소탕", isComplete = true, isFailed = false, objectives = { { text = "강도 8/8", finished = true } } },
    }, { completeOnly = true })
    assertEq(#aDone, 1, "Full quest completion emits 1 announcement")
    assert(string.find(aDone[1], "[퀘스트 완료] 데피아즈단 소탕", 1, true) ~= nil, "Announcement includes Korean completion prefix and title")
end

------------------------------------------------------------------------
-- 2. End-to-End OOC Send, Combat Queue -> Flush on PLAYER_REGEN_ENABLED, Leave/Raid/TTL Guards
------------------------------------------------------------------------
do
    local Mod = ns.Features.QuestAnnounceModule
    local origCollect = ns.Api.SafeAPI.CollectQuestLog
    local origIsInGroup = ns.Api.GameAdapters.IsInGroupSafe
    local origIsInRaid = ns.Api.GameAdapters.IsInRaidSafe
    local origSendChat = ns.Api.GameAdapters.SendChatSafe
    local origLocked = ns.Api.GameAdapters.IsChatMessagingLocked
    local origTime = ns.Api.GameAdapters.GetMonotonicTime
    local origInCombat = _G.InCombatLockdown

    local mockQuests = {}
    local mockInGroup = true
    local mockInRaid = false
    local mockCombat = false
    local mockLocked = false
    local mockNow = 1000
    local sentLog = {}

    ns.Api.SafeAPI.CollectQuestLog = function() return mockQuests end
    ns.Api.GameAdapters.IsInGroupSafe = function() return mockInGroup end
    ns.Api.GameAdapters.IsInRaidSafe = function() return mockInRaid end
    ns.Api.GameAdapters.IsChatMessagingLocked = function() return mockLocked end
    ns.Api.GameAdapters.GetMonotonicTime = function() return mockNow end
    _G.InCombatLockdown = function() return mockCombat end
    ns.Api.GameAdapters.SendChatSafe = function(msg, ch)
        if mockCombat or mockLocked then
            return false, "LOCKED"
        end
        sentLog[#sentLog + 1] = { msg = msg, ch = ch }
        return true, "SENT"
    end

    -- Reset module state and prime with 2 incomplete quests
    Mod.prevState = nil
    Mod:ClearPending()
    ns.Api.ProfileStore:Set("social", "questAnnounceParty", true)
    mockQuests = {
        { questID = 901, title = "호거 현상수배", isComplete = false, objectives = { { text = "호거 처치 0/1", finished = false } } },
        { questID = 902, title = "놀 발톱 수집", isComplete = false, objectives = { { text = "놀 발톱 3/8", finished = false } } },
    }
    assertEq(Mod:OnQuestLogUpdate(), 0, "Prime sends 0 party messages")

    -- (a) OOC completion via QUEST_WATCH_UPDATE announces immediately to PARTY and does not duplicate on QUEST_LOG_UPDATE
    mockQuests[1].isComplete = true
    mockQuests[1].objectives[1].finished = true
    __FS_FIRE_EVENT("QUEST_WATCH_UPDATE")
    assertEq(#sentLog, 1, "OOC quest completion sends 1 PARTY message on QUEST_WATCH_UPDATE")
    assertEq(sentLog[1].ch, "PARTY", "Sent strictly to PARTY channel")
    assert(string.find(sentLog[1].msg, "호거 현상수배", 1, true) ~= nil, "Contains completed quest title")
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#sentLog, 1, "Subsequent QUEST_LOG_UPDATE does not duplicate announcement")

    -- (b) In-combat completion queues safely and flushes immediately on PLAYER_REGEN_ENABLED
    mockCombat = true
    mockNow = 1050
    mockQuests[2].isComplete = true
    mockQuests[2].objectives[1].finished = true
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#sentLog, 1, "Zero chat messages sent during combat lockdown")
    assertEq(#Mod.pendingQueue, 1, "In-combat completion queued in pendingQueue")

    mockCombat = false
    mockNow = 1058
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(#sentLog, 2, "Queued completion flushed immediately on PLAYER_REGEN_ENABLED")
    assert(string.find(sentLog[2].msg, "놀 발톱 수집", 1, true) ~= nil, "Flushed message matches combat-completed quest")
    assertEq(#Mod.pendingQueue, 0, "pendingQueue emptied after flush")

    -- (c) Leaving party clears queued message so it never leaks into a future party
    mockQuests[#mockQuests + 1] = { questID = 903, title = "서부 몰락지대 스튜", isComplete = false, objectives = {} }
    Mod:OnQuestLogUpdate()
    mockCombat = true
    mockNow = 1100
    mockQuests[3].isComplete = true
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#Mod.pendingQueue, 1, "Third quest queued in combat")
    mockInGroup = false
    __FS_FIRE_EVENT("GROUP_ROSTER_UPDATE")
    assertEq(#Mod.pendingQueue, 0, "Leaving party immediately clears pendingQueue")
    mockCombat = false
    mockInGroup = true
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(#sentLog, 2, "Cleared message never leaks into next party")

    -- (d) Raid suppression: never sends or retains queue in RAID
    mockInRaid = true
    mockQuests[#mockQuests + 1] = { questID = 904, title = "화산 심장부 퀘스트", isComplete = false, objectives = {} }
    Mod:OnQuestLogUpdate()
    mockQuests[4].isComplete = true
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#sentLog, 2, "Raid mode suppresses party quest announcements")
    assertEq(#Mod.pendingQueue, 0, "Raid mode does not queue announcements")
    mockInRaid = false

    -- (e) Stale TTL (>120s) drops expired queued entries
    mockQuests[#mockQuests + 1] = { questID = 905, title = "오래된 퀘스트", isComplete = false, objectives = {} }
    Mod:OnQuestLogUpdate()
    mockCombat = true
    mockNow = 1200
    mockQuests[5].isComplete = true
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#Mod.pendingQueue, 1, "Queued at t=1200")
    mockCombat = false
    mockNow = 1350
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(#sentLog, 2, "Stale (>120s) queued message dropped cleanly")
    assertEq(#Mod.pendingQueue, 0, "Queue cleared after dropping stale entry")

    -- (f) User manual OFF toggle respected
    ns.Api.ProfileStore:Set("social", "questAnnounceParty", false)
    mockQuests[#mockQuests + 1] = { questID = 906, title = "꺼짐 테스트", isComplete = false, objectives = {} }
    Mod:OnQuestLogUpdate()
    mockQuests[6].isComplete = true
    __FS_FIRE_EVENT("QUEST_LOG_UPDATE")
    assertEq(#sentLog, 2, "Manual OFF toggle suppresses announcements")
    ns.Api.ProfileStore:Set("social", "questAnnounceParty", true)

    -- (g) Unknown timestamp entry fails closed when monotonic clock is valid
    Mod:EnqueuePending("[퀘스트 완료] 타임스탬프 없음", 0)
    assertEq(#Mod.pendingQueue, 1, "Entry with missing timestamp queued")
    mockNow = 1400
    assertEq(Mod:FlushPending(), 0, "Missing-timestamp entry treated as stale when clock is available")
    assertEq(#Mod.pendingQueue, 0, "Stale missing-timestamp entry evicted cleanly")

    -- Restore mocks
    ns.Api.SafeAPI.CollectQuestLog = origCollect
    ns.Api.GameAdapters.IsInGroupSafe = origIsInGroup
    ns.Api.GameAdapters.IsInRaidSafe = origIsInRaid
    ns.Api.GameAdapters.SendChatSafe = origSendChat
    ns.Api.GameAdapters.IsChatMessagingLocked = origLocked
    ns.Api.GameAdapters.GetMonotonicTime = origTime
    _G.InCombatLockdown = origInCombat
    Mod.prevState = nil
    Mod:ClearPending()
end

print("PASS: 59_v6105_party_quest_complete_announce (default ON, completeOnly, combat queue flush, TTL & leave/raid guards verified)")
