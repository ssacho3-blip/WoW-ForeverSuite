-- Test 37: Unit Quest Tooltip & Clicked-Target Quest Pill (e.g. Goretusk -> Goretusk Liver) + Quest Complete Dingdong Chime Fix
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local TM = ns.Domain.TooltipModel
local TEM = ns.Features.TooltipEnhanceModule
local QEM = ns.Features.QuestExtraModule

------------------------------------------------------------------------
-- 1. Domain TooltipModel.MatchUnitQuestObjectives (user's exact boar -> liver example!)
------------------------------------------------------------------------
local activeQuests = {
    {
        questID = 22,
        title = "뿔엄니멧돼지 간 파이",
        isComplete = false,
        objectives = {
            { text = "뿔엄니멧돼지 간: 3/8", finished = false },
        },
    },
    {
        questID = 38,
        title = "서부 몰락지대 스튜",
        isComplete = false,
        objectives = {
            { text = "뿔엄니멧돼지 주둥이: 1/3", finished = false },
            { text = "식인독수리 고기: 3/3", finished = true },
        },
    },
}

-- Direct & prefix-stripped Korean mob names match item-drop objectives!
local m1 = TM.MatchUnitQuestObjectives("새끼 뿔엄니멧돼지", activeQuests, {})
assertEq(#m1, 2, "'새끼 뿔엄니멧돼지' matches both Goretusk Liver and Goretusk Snout objectives")
assertEq(m1[1].questID, 22, "First match is quest #22 (뿔엄니멧돼지 간 파이)")
assertEq(m1[1].objectiveText, "뿔엄니멧돼지 간: 3/8", "Objective text preserved accurately")

local m2 = TM.MatchUnitQuestObjectives("뿔엄니 멧돼지", activeQuests, {})
assertEq(#m2, 2, "Space-separated '뿔엄니 멧돼지' matches compound-noun '뿔엄니멧돼지 간'")

-- Unrelated mobs MUST NOT false-match (B2 regression: shared role noun / short objective / ASCII substring)
local fpQuests = {
    { questID = 501, title = "데피아즈단 소탕", isComplete = false, objectives = { { text = "데피아즈 광부 처치: 0/10", finished = false } } },
    { questID = 502, title = "검은바위 침공", isComplete = false, objectives = { { text = "검은바위 전사 처치: 0/8", finished = false } } },
    { questID = 503, title = "Blackrock Threat", isComplete = false, objectives = { { text = "Blackrock Warrior slain: 0/8", finished = false } } },
    { questID = 504, title = "알 수집", isComplete = false, objectives = { { text = "알: 0/5", finished = false } } },
    { questID = 505, title = "Mining Ore", isComplete = false, objectives = { { text = "Ore: 0/5", finished = false } } },
    { questID = 506, title = "피 수집", isComplete = false, objectives = { { text = "피 3/8", finished = false } } },
}
assertEq(#TM.MatchUnitQuestObjectives("코볼트 광부", fpQuests, {}), 0, "B2 regression: '코볼트 광부' must NOT match '데피아즈 광부'")
assertEq(#TM.MatchUnitQuestObjectives("멀록 전사", fpQuests, {}), 0, "B2 regression: '멀록 전사' must NOT match '검은바위 전사'")
assertEq(#TM.MatchUnitQuestObjectives("Murloc Warrior", fpQuests, {}), 0, "B2 regression: 'Murloc Warrior' must NOT match 'Blackrock Warrior'")
assertEq(#TM.MatchUnitQuestObjectives("알터랙 설인", fpQuests, {}), 0, "B2 regression: '알터랙 설인' must NOT match short objective '알'")
assertEq(#TM.MatchUnitQuestObjectives("Gorebeak", fpQuests, {}), 0, "B2 regression: 'Gorebeak' must NOT match short substring 'Ore'")
-- N6 UTF-8 safety: fullwidth colon / no-colon Korean counter must not corrupt last Hangul character ("피 3/8")
local mUtf8 = TM.MatchUnitQuestObjectives("피", fpQuests, {})
assertEq(#mUtf8, 0, "N6 regression: short 3-byte Hangul '피' does not corrupt UTF-8 or false-match")

-- Blizzard server relevance flag (isBlizzRelated=true) matches species suffix "멧돼지"
local mBlizz = TM.MatchUnitQuestObjectives("서부 몰락지대 멧돼지", activeQuests, { isBlizzRelated = true })
assert(#mBlizz >= 1 and mBlizz[1].questID == 22, "Blizzard-flagged '서부 몰락지대 멧돼지' matches '뿔엄니멧돼지 간'")

-- Dedup against existing Blizzard tooltip lines
local mDedup = TM.MatchUnitQuestObjectives("뿔엄니멧돼지", activeQuests, {
    existingLines = { "뿔엄니멧돼지", "레벨 14 야수", "뿔엄니멧돼지 간: 3/8" },
})
assertEq(mDedup[1].alreadyOnTooltip, true, "Objective already on Blizzard tooltip flagged alreadyOnTooltip=true")
assertEq(mDedup[2].alreadyOnTooltip, false, "Missing objective flagged alreadyOnTooltip=false")

------------------------------------------------------------------------
-- 2. Live OnUnitTooltip & Clicked-Target Quest Pill (PLAYER_TARGET_CHANGED + QUEST_WATCH_UPDATE)
------------------------------------------------------------------------
local savedCollect = ns.Api.SafeAPI.CollectQuestLog
local savedUnitExists = _G.UnitExists
local savedUnitName = _G.UnitName
local savedUnitIsPlayer = _G.UnitIsPlayer
local savedRelated = _G.C_QuestLog and _G.C_QuestLog.UnitIsRelatedToActiveQuest

local mockTarget = { exists = true, name = "큰 뿔엄니멧돼지", isPlayer = false, related = true }
_G.UnitExists = function(u) return (u == "target" or u == "mouseover") and mockTarget.exists or false end
_G.UnitName = function(u) return (u == "target" or u == "mouseover") and mockTarget.name or nil end
_G.UnitIsPlayer = function() return mockTarget.isPlayer end
if _G.C_QuestLog then
    _G.C_QuestLog.UnitIsRelatedToActiveQuest = function() return mockTarget.related end
end
ns.Api.SafeAPI.CollectQuestLog = function() return activeQuests end

-- (a) OnUnitTooltip injects quest lines onto GameTooltip without duplicating Blizzard lines
local addedLines = {}
local mockUnitTT = {
    IsForbidden = function() return false end,
    AddLine = function(_, txt) addedLines[#addedLines + 1] = txt end,
    AddDoubleLine = function(_, l, r) addedLines[#addedLines + 1] = l .. " | " .. tostring(r) end,
}
local addedCnt = TEM:OnUnitTooltip(mockUnitTT, "mouseover", { "큰 뿔엄니멧돼지", "레벨 16 야수" })
assert(addedCnt >= 2, "OnUnitTooltip adds quest title + objective lines for Goretusk")
assert(string.find(addedLines[1], "뿔엄니멧돼지 간 파이", 1, true) ~= nil, "Injected line shows quest title")
assert(string.find(addedLines[2], "뿔엄니멧돼지 간: 3/8", 1, true) ~= nil, "Injected line shows liver progress 3/8")

-- (b) Clicking the boar (PLAYER_TARGET_CHANGED) pops up ForeverSuiteTargetQuestPill!
__FS_FIRE_EVENT("PLAYER_TARGET_CHANGED")
assert(TEM.targetQuestPill ~= nil and TEM.targetQuestPill:IsShown() == true, "Clicking quest mob shows TargetQuestPill")
assert(string.find(TEM.targetQuestPill._titleLbl:GetText(), "뿔엄니멧돼지 간 파이", 1, true) ~= nil, "TargetQuestPill displays quest title")
assert(string.find(TEM.targetQuestPill._objLbl:GetText(), "뿔엄니멧돼지 간: 3/8", 1, true) ~= nil, "TargetQuestPill displays objective progress")

-- (c) Clearing target or targeting a player hides TargetQuestPill cleanly
mockTarget.isPlayer = true
__FS_FIRE_EVENT("PLAYER_TARGET_CHANGED")
assertEq(TEM.targetQuestPill:IsShown(), false, "Targeting a player hides TargetQuestPill")
mockTarget.isPlayer = false
mockTarget.exists = false
__FS_FIRE_EVENT("PLAYER_TARGET_CHANGED")
assertEq(TEM.targetQuestPill:IsShown(), false, "Clearing target hides TargetQuestPill")

------------------------------------------------------------------------
-- 3. PlayNotificationSound nil-failure fallback + Quest Objective & Completion Dingdong Chime
------------------------------------------------------------------------
local savedPlaySoundFile = _G.PlaySoundFile
local savedPlaySound = _G.PlaySound
local savedMono = ns.Api.GameAdapters.GetMonotonicTime
local mockTime = 500.0
ns.Api.GameAdapters.GetMonotonicTime = function() return mockTime end

-- (a) WoW PlaySoundFile returning nil (failure) MUST NOT swallow silence -> falls back to PlaySound(619)!
local soundIds = {}
_G.PlaySoundFile = function() return nil end
_G.PlaySound = function(id, ch) soundIds[#soundIds + 1] = { id = id, ch = ch }; return true end
local okFallback = ns.Api.GameAdapters.PlayNotificationSound("dingdong", 75, "Master", false)
assertEq(okFallback, true, "PlayNotificationSound falls back cleanly when PlaySoundFile returns nil")
assertEq(#soundIds, 1, "Fallback PlaySound called once")
assertEq(soundIds[1].id, 619, "dingdong nil-failure falls back to SoundKitID 619 (quest_complete)")

-- (b) Individual objective completion + all-objectives-finished completion chime via QUEST_WATCH_UPDATE!
local playedFilePaths = {}
_G.PlaySoundFile = function(p) playedFilePaths[#playedFilePaths + 1] = p; return true, 1 end
ns.Api.ProfileStore:Set("quest", "completionSound", true)
ns.Api.ProfileStore:Set("ui", "alertSoundKey", "dingdong")
QEM.notifiedCollections = {}
QEM.notifiedObjectives = {}
QEM.lastCompletionSoundAt = -999

-- Prime initial unfinished quest state (2 objectives: liver 3/8, snout 1/3)
local qLogState = {
    {
        questID = 9022,
        title = "뿔엄니멧돼지 간 파이",
        isComplete = false,
        objectives = {
            { text = "뿔엄니멧돼지 간: 3/8", finished = false },
            { text = "뿔엄니멧돼지 주둥이: 1/3", finished = false },
        },
    },
}
ns.Api.SafeAPI.CollectQuestLog = function() return qLogState end
QEM:PrimeCompletedQuests()
assertEq(#playedFilePaths, 0, "PrimeCompletedQuests does not chime on login")

-- Objective 1 reaches 8/8 while Objective 2 is still 1/3 -> plays objective chime!
qLogState[1].objectives[1] = { text = "뿔엄니멧돼지 간: 8/8", finished = true }
mockTime = 505.0
__FS_FIRE_EVENT("QUEST_WATCH_UPDATE", 9022)
assertEq(#playedFilePaths, 1, "Completing individual objective via QUEST_WATCH_UPDATE plays dingdong chime")
assert(string.find(playedFilePaths[1], "dingdong_75.ogg", 1, true) ~= nil, "Objective chime plays dingdong_75.ogg")

-- Objective 2 reaches 3/3 (all objectives finished even before C_QuestLog.IsComplete flips) -> plays full quest complete chime via QUEST_LOG_UPDATE!
qLogState[1].objectives[2] = { text = "뿔엄니멧돼지 주둥이: 3/3", finished = true }
mockTime = 508.0
__FS_FIRE_EVENT("QUEST_LOG_UPDATE")
assertEq(#playedFilePaths, 2, "All objectives finished immediately plays full quest complete dingdong chime via QUEST_LOG_UPDATE")
assertEq(QEM.notifiedCollections[9022], true, "Full quest completion recorded to prevent duplicate chimes")

-- B1 regression: Empty quest log at login -> delayed arrival of 2 already-completed quests MUST NOT spam chimes/toasts!
QEM.questLogPrimed = false
QEM.notifiedCollections = {}
QEM.notifiedObjectives = {}
QEM.primedObjectiveQuests = {}
local countBeforeB1 = #playedFilePaths
ns.Api.SafeAPI.CollectQuestLog = function() return {} end
QEM:PrimeCompletedQuests()
assertEq(QEM.questLogPrimed, false, "B1 regression: empty login quest log leaves questLogPrimed=false")
ns.Api.SafeAPI.CollectQuestLog = function()
    return {
        { questID = 9101, title = "이미 완료된 퀘스트 1", isComplete = true, objectives = { { text = "목표 5/5", finished = true } } },
        { questID = 9102, title = "이미 완료된 퀘스트 2", isComplete = true, objectives = { { text = "목표 3/3", finished = true } } },
    }
end
mockTime = 520.0
local trigB1 = QEM:CheckCollectionAlerts()
assertEq(trigB1, 0, "B1 regression: first delayed populated quest log primes silently with 0 triggers")
assertEq(#playedFilePaths, countBeforeB1, "B1 regression: zero dingdong chimes on delayed login quest load")
assertEq(QEM.questLogPrimed, true, "B1 regression: questLogPrimed becomes true after first populated snapshot")

-- N3 regression: failed quest with finished objectives MUST NOT announce completion!
ns.Api.SafeAPI.CollectQuestLog = function()
    return {
        { questID = 9103, title = "실패한 호위 퀘스트", isComplete = false, isFailed = true, objectives = { { text = "호위 1/1", finished = true } } },
    }
end
mockTime = 525.0
QEM:CheckCollectionAlerts()
assertEq(#playedFilePaths, countBeforeB1, "N3 regression: failed quest never plays completion chime")

-- B3 regression: real Secret proxy n / ttName / raw in TooltipAdapter.TranslateVisibleLines must NOT throw comparison errors!
local secretNum = _G.FS_MakeSecret("tt_num_lines", "number")
local secretStr = _G.FS_MakeSecret("tt_name", "string")
local secretRaw = _G.FS_MakeSecret("tt_line_text", "string")
local ttSecN = { IsForbidden = function() return false end, NumLines = function() return secretNum end, GetName = function() return "OkTT" end }
local ttSecName = { IsForbidden = function() return false end, NumLines = function() return 3 end, GetName = function() return secretStr end }
_G["SecretRawTTTextLeft2"] = { GetText = function() return secretRaw end }
local ttSecRaw = { IsForbidden = function() return false end, NumLines = function() return 2 end, GetName = function() return "SecretRawTT" end }
assertEq(ns.Blizzard.TooltipAdapter.TranslateVisibleLines(ttSecN, function(s) return s end), 0, "B3 regression: Secret NumLines safely returns 0")
assertEq(ns.Blizzard.TooltipAdapter.TranslateVisibleLines(ttSecName, function(s) return s end), 0, "B3 regression: Secret GetName safely returns 0")
assertEq(ns.Blizzard.TooltipAdapter.TranslateVisibleLines(ttSecRaw, function(s) return s end), 0, "B3 regression: Secret line text safely returns 0")
_G["SecretRawTTTextLeft2"] = nil

-- Restore mocks
ns.Api.SafeAPI.CollectQuestLog = savedCollect
_G.UnitExists = savedUnitExists
_G.UnitName = savedUnitName
_G.UnitIsPlayer = savedUnitIsPlayer
if _G.C_QuestLog then
    _G.C_QuestLog.UnitIsRelatedToActiveQuest = savedRelated
end
_G.PlaySoundFile = savedPlaySoundFile
_G.PlaySound = savedPlaySound
ns.Api.GameAdapters.GetMonotonicTime = savedMono

print("OK: 37_unit_quest_tooltip_and_dingdong")
