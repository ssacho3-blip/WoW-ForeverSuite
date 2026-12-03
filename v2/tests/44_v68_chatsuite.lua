-- Test 44: ForeverSuite v6.8 ChatSuite (AC-1..AC-10 ATDD/DDT/BDD Suite)
-- Covers: C_Secrets lineID deferred recovery, UTF-8/Korean token URL scanner & 255-byte guard,
--         Channel shortening & copy normalization, Soft Quarantine + 20-line throttle + lineId memoization,
--         Bounded SV archive (12ch/300 lines/50 LRU threads/200 msgs/14d TTL/160KB/10% slack),
--         Honest delivery state machine (PENDING->DELIVERED/FAILED), Coexistence 5 chat addons lock,
--         DirectorModel 6-state chatQuickBar/chatBackdrop channels, ChatFrameAdapter Zero-Taint HookScript,
--         and ChatDrawer / ChatCopyModal / Coalesced Combat-Suppressed Toast.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- AC-10: DirectorModel 6 states x 2 new chat alpha channels
------------------------------------------------------------------------
local DM = ns.Domain.DirectorModel
local ALL_STATES = { "EDIT_OVERRIDE", "EXPLORATION", "FISHING", "DIALOGUE", "COMBAT", "DEAD" }
for _, st in ipairs(ALL_STATES) do
    local mat = DM.GetAlphaMatrix(st)
    assert(type(mat.chatQuickBar) == "number", "DirectorModel missing chatQuickBar for " .. st)
    assert(type(mat.chatBackdrop) == "number", "DirectorModel missing chatBackdrop for " .. st)
end

------------------------------------------------------------------------
-- AC-2: UTF-8/Korean Token URL Scanner, 255-byte Guard, Channel Shorten & Copy Normalizer
------------------------------------------------------------------------
local CTM = ns.Domain.ChatToolsModel
assert(type(CTM.ScanAndWrapUrls) == "function", "ChatToolsModel.ScanAndWrapUrls must exist")
assert(type(CTM.ShortenChannelTags) == "function", "ChatToolsModel.ShortenChannelTags must exist")
assert(type(CTM.NormalizeForCopy) == "function", "ChatToolsModel.NormalizeForCopy must exist")

-- Version numbers & plain decimals MUST NOT become URLs
local vOut, vCnt = CTM.ScanAndWrapUrls("패치 1.60.1 그리고 3.5배율 적용됨")
assertEq(vCnt, 0, "version numbers must not be treated as URLs")
assertEq(vOut, "패치 1.60.1 그리고 3.5배율 적용됨", "version text unchanged")

-- Existing |H...|h hyperlinks MUST NOT be corrupted
local hlIn = "득템 |cff0070dd|Hitem:12345::::::::60|h[test.com 검]|h|r 축하!"
local hlOut, hlCnt = CTM.ScanAndWrapUrls(hlIn)
assertEq(hlCnt, 0, "text inside existing hyperlink must be ignored")
assertEq(hlOut, hlIn, "existing hyperlink must remain verbatim")

-- Korean-adjacent URL & full-width CJK punctuation boundary
local krIn = "공략사이트www.wowhead.com/classic。확인하세요（discord.gg/forever）"
local krOut, krCnt = CTM.ScanAndWrapUrls(krIn)
assertEq(krCnt, 2, "must detect both Korean-adjacent URL and CJK-bracketed bare TLD URL")
assert(string.find(krOut, "|Haddon:fsurl:https://www.wowhead.com/classic|h[www.wowhead.com/classic]|h", 1, true), "Korean-adjacent www wrapped cleanly")
assert(string.find(krOut, "|Haddon:fsurl:https://discord.gg/forever|h[discord.gg/forever]|h", 1, true), "CJK-bracketed discord.gg wrapped cleanly")
assert(string.find(krOut, "공략사이트|cff", 1, true), "Korean prefix preserved intact")

-- 255-byte limit guard: wrapping a near-255-byte message must preserve original safely
local longPad = string.rep("a", 230)
local nearLimit = longPad .. " https://example.com"
local limOut, limCnt = CTM.ScanAndWrapUrls(nearLimit)
assertEq(limCnt, 0, "must skip wrapping when wrapped result exceeds 255-byte chat limit")
assertEq(limOut, nearLimit, "near-limit message preserved verbatim")

-- Malformed UTF-8 bytes must not crash scanner
local badUtf8 = "\255\254테스트 https://wowf.kr/ok \128"
local okBad, badOut, badCnt = pcall(CTM.ScanAndWrapUrls, badUtf8)
assert(okBad == true and badCnt == 1 and string.find(badOut, "|Haddon:fsurl:https://wowf.kr/ok|h", 1, true), "malformed UTF-8 survives safely")

-- Hyperlink-preserving channel shortening & realm stripping
local chIn = "|Hchannel:GUILD|h[길드]|h |Hplayer:아서스-아즈샤라:1:GUILD|h[아서스-아즈샤라]|h: 안녕"
local chOut = CTM.ShortenChannelTags(chIn, { stripRealm = true })
assert(string.find(chOut, "|Hchannel:GUILD|h[길]|h", 1, true), "guild channel shortened while preserving |Hchannel|h link")
assert(string.find(chOut, "|Hplayer:아서스-아즈샤라:1:GUILD|h[아서스]|h", 1, true), "realm stripped from display while preserving |Hplayer|h target")

-- Copy normalizer: {rt1..8}, strip |T/|A, mask |K...|k, unescape ||, normalize |4singular:plural;
local copyRaw = "점사 |TInterface\\TargetingFrame\\UI-RaidTargetingIcon_8:0|t |T137004:0|t |A:atlas:16:16|a |Kbn123|k 5 |4시간:시간들; a||b"
local copyClean = CTM.NormalizeForCopy(copyRaw)
assert(string.find(copyClean, "{rt8}", 1, true), "named raid target icon -> {rt8}")
assert(string.find(copyClean, "{rt4}", 1, true), "fileID raid target icon -> {rt4}")
assert(not string.find(copyClean, "|T", 1, true) and not string.find(copyClean, "|A", 1, true), "other textures/atlases stripped")
assert(not string.find(copyClean, "|K", 1, true), "protected |K...|k masked")
assert(string.find(copyClean, "a|b", 1, true), "escaped || unescaped to single |")
assert(string.find(copyClean, "5 시간들", 1, true), "|4singular:plural; resolved cleanly")

------------------------------------------------------------------------
-- AC-5 & AC-8: ChatFilterModel (Memoization across 7 frames, 20-line throttle, Soft Quarantine + Restore)
------------------------------------------------------------------------
local CFM = ns.Domain.ChatFilterModel
assert(type(CFM) == "table", "Domain.ChatFilterModel must exist")

local fState = CFM.NewState()
local words = CFM.ParseFilterWords("골드판매, 최저가, 대리육성")

-- Known contact is NEVER filtered even if message contains filter word
local dFriend = CFM.EvaluateMessage(fState, {
    event = "CHAT_MSG_WHISPER",
    text = "골드판매 하는 봇 조심해",
    sender = "길드원",
    guid = "Player-1-0001",
    lineId = 501,
    isFriendly = true,
    now = 1000,
}, words)
assertEq(dFriend.action, "ALLOW", "known/friendly contact must never be quarantined")

-- Same lineId dispatched across 7 ChatFrames: identical result, quarantine count increments ONLY ONCE
for frameIdx = 1, 7 do
    local dec = CFM.EvaluateMessage(fState, {
        event = "CHAT_MSG_CHANNEL",
        text = "최저가 골드판매 즉시배송",
        sender = "스팸봇",
        guid = "Player-1-9999",
        lineId = 777,
        isFriendly = false,
        now = 1005,
    }, words)
    assertEq(dec.action, "QUARANTINE", "frame #" .. tostring(frameIdx) .. " must consistently quarantine")
end
assertEq(#fState.quarantine, 1, "7 frames with same lineId must record quarantine ONCE")

-- Missing lineId (0/nil) fallback key deduplication across multiple frames at same tick
for _ = 1, 5 do
    local dec0 = CFM.EvaluateMessage(fState, {
        event = "CHAT_MSG_WHISPER",
        text = "대리육성 문의 주세요",
        sender = "봇2",
        guid = "Player-1-8888",
        lineId = 0,
        isFriendly = false,
        now = 1010,
    }, words)
    assertEq(dec0.action, "QUARANTINE", "lineId=0 fallback must still quarantine")
end
assertEq(#fState.quarantine, 2, "5 frames with lineId=0 at same tick must increment quarantine ONCE")

-- 20-line sliding duplicate throttle for repeated identical ad from same GUID
local firstAd = CFM.EvaluateMessage(fState, {
    event = "CHAT_MSG_CHANNEL",
    text = "화심 막공 모집합니다 귓주세요!",
    sender = "광고러",
    guid = "Player-1-7777",
    lineId = 801,
    isFriendly = false,
    now = 1020,
}, words)
assertEq(firstAd.action, "ALLOW", "first ad allowed")
local dupAd = CFM.EvaluateMessage(fState, {
    event = "CHAT_MSG_CHANNEL",
    text = "화심 막공 모집합니다 귓주세요!",
    sender = "광고러",
    guid = "Player-1-7777",
    lineId = 802,
    isFriendly = false,
    now = 1025,
}, words)
assertEq(dupAd.action, "QUARANTINE", "duplicate spam within 20-line window quarantined")
assertEq(dupAd.reason, "DUPLICATE_THROTTLE", "reason is DUPLICATE_THROTTLE")

-- AC-8: 1-click restore preserves message, marks sender trusted (notSpam), and prevents re-entry
local qId = fState.quarantine[1].id
local restored = CFM.RestoreQuarantined(fState, qId)
assert(restored ~= nil and restored.sender == "스팸봇", "RestoreQuarantined returns original entry")
assertEq(fState.notSpam["스팸봇"], true, "restored sender whitelisted as notSpam")
local afterRestore = CFM.EvaluateMessage(fState, {
    event = "CHAT_MSG_CHANNEL",
    text = "최저가 골드판매 즉시배송",
    sender = "스팸봇",
    guid = "Player-1-9999",
    lineId = 778,
    isFriendly = false,
    now = 1030,
}, words)
assertEq(afterRestore.action, "ALLOW", "restored sender is no longer quarantined")

------------------------------------------------------------------------
-- AC-7 & AC-9: ChatArchiveModel (Bounds, TTL, 10% Slack Compaction, Honest Delivery State Machine, Deferred lineID)
------------------------------------------------------------------------
local CAM = ns.Domain.ChatArchiveModel
assert(type(CAM) == "table", "Domain.ChatArchiveModel must exist")

local arc = CAM.NewArchive()
-- Channel cap (12 channels max, 300 lines/ch max, color codes stripped)
for c = 1, 15 do
    CAM.AppendChannelLog(arc, "채널" .. tostring(c), {
        sender = "유저",
        text = "|cff00ff00색상테스트|r 내용 " .. tostring(c),
        timestamp = 10000 + c,
    })
end
assert(#arc.channelOrder <= 12, "max 12 channels enforced (got=" .. tostring(#arc.channelOrder) .. ")")
local ch15 = arc.channels["채널15"]
assert(ch15 and not string.find(ch15[1].text, "|cff", 1, true), "color codes stripped before SV storage")

-- 10% slack single-pass compaction at 300-line cap
for i = 1, 360 do
    CAM.AppendChannelLog(arc, "파티", { sender = "유저", text = "라인 " .. tostring(i), timestamp = 20000 + i })
end
assert(#arc.channels["파티"] <= 330, "10% slack cap keeps lines bounded")
CAM.PruneArchive(arc, 20500)
assert(#arc.channels["파티"] <= 300, "PruneArchive compacts to <=300 lines")

-- 50 LRU threads cap & 200 msgs/thread cap
for t = 1, 60 do
    CAM.AppendWhisper(arc, "유저" .. tostring(t), {
        dir = "IN",
        sender = "유저" .. tostring(t),
        text = "안녕 " .. tostring(t),
        timestamp = 30000 + t,
    })
end
assert(#arc.threadOrder <= 50, "max 50 whisper threads (LRU) enforced")

-- 14-day TTL eviction + total byte budget cap (160KB)
CAM.AppendChannelLog(arc, "오래된", { sender = "옛유저", text = "15일전 로그", timestamp = 100 })
CAM.PruneArchive(arc, 100 + (15 * 86400))
assert(arc.channels["오래된"] == nil or #arc.channels["오래된"] == 0, "14-day TTL evicts stale logs")

-- AC-9: Honest Delivery State Machine (PENDING -> DELIVERED ONLY on echo; timeout -> FAILED; error -> FAILED)
local pendingMsg = CAM.RegisterPendingWhisper(arc, "제이나", "혈장 가실?", 50000)
assertEq(pendingMsg.status, "PENDING", "initial outgoing status is PENDING")
-- Timeout without echo MUST become FAILED (NEVER fabricate DELIVERED)
local timedOut = CAM.SweepPendingTimeouts(arc, 50015, 12)
assertEq(timedOut, 1, "timeout sweeps 1 expired pending whisper")
assertEq(pendingMsg.status, "FAILED", "timeout transitions PENDING -> FAILED, never DELIVERED")

-- Echo resolves PENDING -> DELIVERED
local pending2 = CAM.RegisterPendingWhisper(arc, "스랄", "초대 감사합니다", 50100)
local resolvedEcho = CAM.ResolveWhisperEcho(arc, "스랄", "초대 감사합니다", 50101)
assertEq(resolvedEcho, true, "echo matches pending whisper")
assertEq(pending2.status, "DELIVERED", "server echo transitions PENDING -> DELIVERED")

-- ERR_CHAT_PLAYER_NOT_FOUND_S transitions PENDING -> FAILED
local pending3 = CAM.RegisterPendingWhisper(arc, "없는유저", "계세요?", 50200)
local failedByErr = CAM.FailWhisperByError(arc, "'없는유저' 님을 찾을 수 없습니다.", "'%s' 님을 찾을 수 없습니다.")
assertEq(failedByErr, true, "not-found error matches pending whisper")
assertEq(pending3.status, "FAILED", "not-found error transitions PENDING -> FAILED")

-- AC-1: Deferred Secret lineID queue (0 fabricated text, recovers with original timestamp)
local heldOk = CAM.HoldDeferredLine(arc, { event = "CHAT_MSG_WHISPER", lineId = 99901, arrivedAt = 60000 })
assertEq(heldOk, true, "non-secret lineId queued for deferred recovery")
assertEq(#arc.deferred, 1, "1 deferred entry waiting")
-- Secret / missing lineId rejected fail-closed
assertEq(CAM.HoldDeferredLine(arc, { event = "CHAT_MSG_WHISPER", lineId = nil, arrivedAt = 60001 }), false, "missing lineId rejected")
local released = CAM.DrainDeferred(arc, 60005, function(lineId)
    if lineId == 99901 then
        return "복구된 귓속말", "제이나", "Player-1-0042", false
    end
    return nil
end)
assertEq(#released, 1, "1 deferred message recovered")
assertEq(released[1].timestamp, 60000, "original arrival timestamp preserved")
assertEq(released[1].text, "복구된 귓속말", "recovered real text")
assertEq(#arc.deferred, 0, "deferred queue drained")

-- Censored line MUST NOT be stored in archive
local censStored = CAM.AppendChannelLog(arc, "일반", { sender = "유저", text = "검열", timestamp = 60010, censored = true })
assertEq(censStored, false, "censored text must never be stored in SV archive")

------------------------------------------------------------------------
-- AC-1 (Live Runtime): Secret msg in ChatToolsModule filter -> 0 string ops, passthrough, lineID queued
------------------------------------------------------------------------
local CTM_Mod = ns.Features.ChatToolsModule
local secMsg = FS_MakeSecret("secret_chat_body", "string")
local secSender = FS_MakeSecret("secret_sender", "string")
local histBefore = #CTM_Mod.history
local defBefore = #CTM_Mod.archive.deferred
local okSec, rSec = CTM_Mod:OnChatEvent("CHAT_MSG_WHISPER", secMsg, secSender, nil, nil, nil, nil, nil, nil, nil, nil, 88811)
assertEq(okSec, false, "secret event returns false")
assertEq(rSec, "SECRET", "secret event returns SECRET")
assertEq(#CTM_Mod.history, histBefore, "secret text never stored in history")
assertEq(#CTM_Mod.archive.deferred, defBefore + 1, "non-secret lineID queued in deferred recovery")

------------------------------------------------------------------------
-- AC-4: Coexistence 5 chat addons lock (Chattynator -> 0 hooks / 0 filters; Prat -> 0 text filters)
------------------------------------------------------------------------
local Coex = ns.Domain.Coexistence
assert(Coex.DEFAULT_POLICIES.chattynator ~= nil, "Chattynator policy registered")
assert(Coex.DEFAULT_POLICIES.prat_3_0 ~= nil, "Prat-3.0 policy registered")
assert(Coex.DEFAULT_POLICIES.basic_chat_mods ~= nil, "BasicChatMods policy registered")
assert(Coex.DEFAULT_POLICIES.ls_glass ~= nil, "ls_Glass policy registered")

local chattyRes = Coex.ResolveAll({ Chattynator = { loaded = true } }, {}, {}, {})
assertEq(Coex.ShouldYieldFeature(chattyRes, "chat_frame_skin"), true, "Chattynator yields chat_frame_skin")
assertEq(Coex.ShouldYieldFeature(chattyRes, "chat_text_filter"), true, "Chattynator yields chat_text_filter")
local pratRes = Coex.ResolveAll({ ["Prat-3.0"] = { loaded = true } }, {}, {}, {})
assertEq(Coex.ShouldYieldFeature(pratRes, "chat_text_filter"), true, "Prat-3.0 yields chat_text_filter")

-- Verify ChatFrameAdapter installs 0 hooks when yielded
local CFA = ns.Blizzard.ChatFrameAdapter
assert(type(CFA) == "table", "Blizzard.ChatFrameAdapter must exist")
local hookCalls = 0
local mockCF = {
    HookScript = function() hookCalls = hookCalls + 1 end,
    GetNumMessages = function() return 0 end,
    IsShown = function() return true end,
}
local attachedYielded = CFA:AttachFrame(mockCF, nil, nil, { yielded = true })
assertEq(attachedYielded, false, "AttachFrame refuses when yielded")
assertEq(hookCalls, 0, "0 hooks installed when Chattynator yields")

------------------------------------------------------------------------
-- AC-6: Combat suppresses Drawer & Toasts; Combat leave flushes 1 coalesced toast per conversation
------------------------------------------------------------------------
local Drawer = ns.Features.ChatDrawer
assert(type(Drawer) == "table", "Features.ChatDrawer must exist")
Drawer:Open("whisper")
assert(Drawer.frame and Drawer.frame:IsShown() == true, "ChatDrawer opens OOC")

_G.__FS_MOCK.inCombat = true
__FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
assert(Drawer.frame:IsShown() == false, "ChatDrawer auto-hides on COMBAT")

local toastsBeforeCombat = CTM_Mod.whisperToastsShown or 0
CTM_Mod:OnChatEvent("CHAT_MSG_WHISPER", "전투중 메시지 1", "제이나", nil, nil, nil, nil, nil, nil, nil, nil, 70001)
CTM_Mod:OnChatEvent("CHAT_MSG_WHISPER", "전투중 메시지 2", "제이나", nil, nil, nil, nil, nil, nil, nil, nil, 70002)
assertEq(CTM_Mod.whisperToastsShown or 0, toastsBeforeCombat, "0 whisper toasts emitted during COMBAT")

_G.__FS_MOCK.inCombat = false
__FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
assertEq(CTM_Mod.whisperToastsShown, toastsBeforeCombat + 1, "post-combat flushes exactly 1 coalesced toast for 제이나")

------------------------------------------------------------------------
-- Review Regression Fixes (B-1, B-2, B-3, B-4):
------------------------------------------------------------------------
-- B-1: Quarantined spam MUST NOT leak into archive or whisper toasts via OnChatEvent
CTM_Mod:SetSpamKeywords("최저가골드")
local toastsBeforeSpam = CTM_Mod.whisperToastsShown or 0
local threadsBeforeSpam = CTM_Mod.archive.threads["스팸귀신"]
local spamFiltered = CTM_Mod:FilterChatMessage(nil, "CHAT_MSG_WHISPER", "최저가골드 즉시배송", "스팸귀신", nil, nil, nil, nil, nil, nil, nil, nil, 91001, "Player-1-6666")
assertEq(spamFiltered, true, "B-1: FilterChatMessage suppresses spam whisper")
local okSpamEv, rSpamEv = CTM_Mod:OnChatEvent("CHAT_MSG_WHISPER", "최저가골드 즉시배송", "스팸귀신", nil, nil, nil, nil, nil, nil, nil, nil, 91001, "Player-1-6666")
assertEq(okSpamEv, false, "B-1: OnChatEvent returns false for quarantined message")
assertEq(rSpamEv, "QUARANTINED", "B-1: OnChatEvent returns QUARANTINED")
assertEq(CTM_Mod.whisperToastsShown or 0, toastsBeforeSpam, "B-1: 0 whisper toasts for quarantined spam")
assertEq(CTM_Mod.archive.threads["스팸귀신"], threadsBeforeSpam, "B-1: quarantined spam not archived in whisper threads")

-- B-2: Duplicate HoldDeferredLine for the same lineId across 7 frames + OnChatEvent enqueues ONCE
local defCountBeforeDup = #CTM_Mod.archive.deferred
for _ = 1, 7 do
    CTM_Mod:FilterChatMessage(nil, "CHAT_MSG_WHISPER", FS_MakeSecret("s", "string"), FS_MakeSecret("u", "string"), nil, nil, nil, nil, nil, nil, nil, nil, 92002)
end
CTM_Mod:OnChatEvent("CHAT_MSG_WHISPER", FS_MakeSecret("s", "string"), FS_MakeSecret("u", "string"), nil, nil, nil, nil, nil, nil, nil, nil, 92002)
assertEq(#CTM_Mod.archive.deferred, defCountBeforeDup + 1, "B-2: same secret lineId deduplicated to 1 deferred entry")

-- B-3: ChatFrameAdapter historyBuffer:PushFront post-hook mutates formatted display entry in-place (and skips Secret)
local savedHookSecure = _G.hooksecurefunc
local pushPostHooks = {}
_G.hooksecurefunc = function(tbl, method, fn)
    if type(tbl) == "table" and method == "PushFront" then
        pushPostHooks[tbl] = fn
    elseif type(savedHookSecure) == "function" then
        savedHookSecure(tbl, method, fn)
    end
end
local mockBuf = {
    headIndex = 0,
    maxElements = 128,
    elements = {},
}
function mockBuf:PushFront(entry)
    self.headIndex = self.headIndex + 1
    self.elements[self.headIndex] = entry
    if pushPostHooks[self] then
        pushPostHooks[self](self)
    end
end
local mockDisplayCF = {
    HookScript = function() end,
    GetNumMessages = function() return 0 end,
    IsShown = function() return true end,
    historyBuffer = mockBuf,
}
local attachedDisp = CFA:AttachFrame(mockDisplayCF, nil, nil, {
    yielded = false,
    enableFormatHook = true,
    onFormatDisplayLine = function(line) return CTM.ShortenChannelTags(line, { stripRealm = true }) end,
})
assertEq(attachedDisp, true, "B-3: mockDisplayCF attached with historyBuffer PushFront hook")
mockBuf:PushFront({ message = "|Hchannel:GUILD|h[길드]|h |Hplayer:아서스-아즈샤라:1:GUILD|h[아서스-아즈샤라]|h: 안녕" })
assertEq(
    mockBuf.elements[1].message,
    "|Hchannel:GUILD|h[길]|h |Hplayer:아서스-아즈샤라:1:GUILD|h[아서스]|h: 안녕",
    "B-3: PushFront post-hook mutates rendered buffer entry.message in-place"
)
local secEntryMsg = FS_MakeSecret("secret_buf_line", "string")
mockBuf:PushFront({ message = secEntryMsg })
assert(ns.Api.SafeAPI.IsSecret(mockBuf.elements[2].message) == true, "B-3: Secret buffer entry.message passed untouched")
_G.hooksecurefunc = savedHookSecure

-- B-4: ChatDrawer ESC closes while non-ESC key keeps keyboard propagation intact
Drawer:Open("whisper")
assertEq(Drawer.frame:IsShown(), true, "B-4: drawer open before ESC")
local keyFn = Drawer.frame._scripts and Drawer.frame._scripts["OnKeyDown"]
assert(type(keyFn) == "function", "B-4: drawer has OnKeyDown handler")
keyFn(Drawer.frame, "W")
assertEq(Drawer.frame:IsShown(), true, "B-4: WASD movement key does not close drawer")
keyFn(Drawer.frame, "ESCAPE")
assertEq(Drawer.frame:IsShown(), false, "B-4: ESCAPE closes drawer cleanly")

-- Default auto-show of chatQuickBar on login + explicit user toggle-off respected after 1-time v6.8 upgrade
assertEq(ns.Api.ProfileStore:Get("social", "showChatButtons"), true, "showChatButtons defaults to true on login")
assert(CTM_Mod.channelBar ~= nil and CTM_Mod.channelBar:IsShown() == true, "chatQuickBar auto-shown on PLAYER_LOGIN")
ns.Api.ProfileStore:Set("social", "showChatButtons", false)
assertEq(CTM_Mod.channelBar:IsShown(), false, "explicit user toggle-off hides chatQuickBar")
ns.Api.ProfileStore:Set("social", "showChatButtons", true)
assertEq(CTM_Mod.channelBar:IsShown(), true, "explicit user toggle-on restores chatQuickBar")

print("OK: 44_v68_chatsuite (AC-1..AC-10 + Review B1..B4 + AutoShow)")
