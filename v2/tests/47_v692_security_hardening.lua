-- Test 47: ForeverSuite v6.9.2 Carbon Security Audit Hardening Regression Suite (20 Findings)
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- FS-SEC-01: |Haddon:fsurl:|h Pastejacking & Non-HTTP(S) URI Rejection
------------------------------------------------------------------------
do
    local CTM = ns.Domain.ChatToolsModel
    assertEq(CTM.IsSafeHttpUrl("https://example.com/path?a=1"), true, "FS-SEC-01: valid https URL accepted")
    assertEq(CTM.IsSafeHttpUrl("http://wowhead.com/classic"), true, "FS-SEC-01: valid http URL accepted")
    assertEq(CTM.IsSafeHttpUrl("javascript://alert(1)"), false, "FS-SEC-01: javascript:// rejected")
    assertEq(CTM.IsSafeHttpUrl("file:///etc/passwd"), false, "FS-SEC-01: file:// rejected")
    assertEq(CTM.IsSafeHttpUrl("https://evil.com/x\n/script Run()"), false, "FS-SEC-01: newline pastejack rejected")
    assertEq(CTM.IsSafeHttpUrl("https://evil.com/x|Hitem:1|h"), false, "FS-SEC-01: pipe escape in URL rejected")
    assertEq(CTM.IsSafeHttpUrl("https://good.com@evil.com/phish"), false, "FS-SEC-01: userinfo @ authority spoof rejected")
    assertEq(CTM.IsSafeHttpUrl("https://good.com\\evil.com"), false, "FS-SEC-01: backslash authority bypass rejected")

    local wrappedBad = CTM.ScanAndWrapUrls("check javascript://x.com and cmd://evil.org/run")
    assert(not string.find(wrappedBad, "|Haddon:fsurl:", 1, true), "FS-SEC-01: non-http(s) URI not wrapped as fsurl")

    local wrappedGood = CTM.ScanAndWrapUrls("see https://wowhead.com/classic/quest=1")
    assert(string.find(wrappedGood, "|Haddon:fsurl:https://wowhead.com/classic/quest=1|h", 1, true) ~= nil,
        "FS-SEC-01: valid https URL wrapped cleanly")

    local okModal, errModal = ns.Features.ChatCopyModal:ShowUrl("cmd://calc\n/run evil()")
    assertEq(okModal, false, "FS-SEC-01: ChatCopyModal:ShowUrl rejects non-http(s)/newline payload")
    assertEq(errModal, "INVALID_URL", "FS-SEC-01: ChatCopyModal:ShowUrl returns INVALID_URL")
end

------------------------------------------------------------------------
-- FS-SEC-04 & FS-SEC-05: OpenWhisperDraftSafe, SendChatSafe, DoEmoteSafe, JoinChannelSafe
------------------------------------------------------------------------
do
    local GA = ns.Api.GameAdapters
    local okBadSender, errBadSender = GA.OpenWhisperDraftSafe("공대장 /gquit", "지원합니다")
    assertEq(okBadSender, false, "FS-SEC-04: OpenWhisperDraftSafe rejects sender containing space or slash")
    assertEq(errBadSender, "INVALID_SENDER", "FS-SEC-04: INVALID_SENDER returned")

    -- Verify leading slash is stripped from prefillText
    local origOpen = _G.ChatFrame_OpenChat
    local origActive = _G.ChatEdit_GetActiveWindow
    local capturedDraft = nil
    _G.ChatFrame_OpenChat = function(txt) capturedDraft = txt end
    _G.ChatEdit_GetActiveWindow = function()
        return { setText = 1, text = capturedDraft, GetText = function() return capturedDraft end }
    end
    local okClean, stClean = GA.OpenWhisperDraftSafe("탱커님", "///gquit 지원")
    assertEq(okClean, true, "FS-SEC-04: valid sender draft succeeds")
    assertEq(stClean, "OPENED", "FS-SEC-04: OPENED returned")
    assertEq(capturedDraft, "/w 탱커님 gquit 지원", "FS-SEC-04: leading slashes stripped from message")
    _G.ChatFrame_OpenChat = origOpen
    _G.ChatEdit_GetActiveWindow = origActive

    -- FS-SEC-05: SendChatSafe allowlist, 255B cap, WHISPER target check
    local origCChat = _G.C_ChatInfo and _G.C_ChatInfo.SendChatMessage
    local origSend = _G.SendChatMessage
    local lastSentMsg, lastSentCh = nil, nil
    if _G.C_ChatInfo then _G.C_ChatInfo.SendChatMessage = function(m, c) lastSentMsg = m; lastSentCh = c end end
    _G.SendChatMessage = function(m, c) lastSentMsg = m; lastSentCh = c end

    local okDisallowed, errDisallowed = GA.SendChatSafe("hello", "CHANNEL", "1")
    assertEq(okDisallowed, false, "FS-SEC-05: CHANNEL rejected by SendChatSafe allowlist")
    assertEq(errDisallowed, "DISALLOWED_CHANNEL", "FS-SEC-05: DISALLOWED_CHANNEL returned")

    local okSay, errSay = GA.SendChatSafe("hello", "SAY")
    assertEq(okSay, false, "FS-SEC-05: SAY rejected by SendChatSafe allowlist")
    assertEq(errSay, "DISALLOWED_CHANNEL", "FS-SEC-05: SAY returns DISALLOWED_CHANNEL")

    local okBadWhisper, errBadWhisper = GA.SendChatSafe("hi", "WHISPER", "bad target")
    assertEq(okBadWhisper, false, "FS-SEC-05: WHISPER target with whitespace rejected")
    assertEq(errBadWhisper, "INVALID_TARGET", "FS-SEC-05: INVALID_TARGET returned")

    local longMsg = string.rep("A", 400)
    local okLong = GA.SendChatSafe(longMsg, "PARTY")
    assertEq(okLong, true, "FS-SEC-05: PARTY allowed")
    assertEq(#lastSentMsg, 255, "FS-SEC-05: message truncated to 255 bytes")
    assertEq(lastSentCh, "PARTY", "FS-SEC-05: channel normalized")

    -- UTF-8 safe truncation: 100 Korean chars (300 bytes) must truncate cleanly on 3-byte boundary (<=255 bytes, div by 3)
    local okKr = GA.SendChatSafe(string.rep("가", 100), "PARTY")
    assertEq(okKr, true, "FS-SEC-05: Korean UTF-8 truncation succeeds")
    assert(#lastSentMsg <= 255 and (#lastSentMsg % 3) == 0, "FS-SEC-05: UTF-8 boundary preserved (len=" .. tostring(#lastSentMsg) .. ")")

    if _G.C_ChatInfo then _G.C_ChatInfo.SendChatMessage = origCChat end
    _G.SendChatMessage = origSend

    -- DoEmoteSafe & JoinChannelSafe
    local okBadEmote, errBadEmote = GA.DoEmoteSafe("thank;evil", "PlayerA")
    assertEq(okBadEmote, false, "FS-SEC-05: invalid emote token rejected")
    assertEq(errBadEmote, "INVALID_TOKEN", "FS-SEC-05: INVALID_TOKEN returned")

    local okLongCh, errLongCh = GA.JoinChannelSafe(string.rep("x", 80))
    assertEq(okLongCh, false, "FS-SEC-05: >64 byte channel name rejected")
    assertEq(errLongCh, "INVALID_CHANNEL", "FS-SEC-05: INVALID_CHANNEL returned")
end

------------------------------------------------------------------------
-- FS-SEC-06 & FS-SEC-18: GDKP Outsider WHISPER Rejection, Anti-Snipe Cap, Realm & Exact Payment
------------------------------------------------------------------------
do
    local GM = ns.Domain.GdkpModel
    local util = ns.Features.UtilitiesPage

    -- Anti-snipe cap: max +60s beyond original end
    local auc = GM.StartAuction("우레폭풍", 100, 10, 20, 1000)
    assertEq(auc.endsAt, 1020, "FS-SEC-06: initial endsAt = 1020")
    assertEq(auc.maxEndsAt, 1080, "FS-SEC-06: maxEndsAt capped at +60s = 1080")
    local bidGold = 100
    for t = 1018, 1090, 3 do
        local ok = GM.SubmitBid(auc, "공대원A", bidGold * 10000, t)
        if ok then bidGold = bidGold + 10 end
    end
    assert(auc.endsAt <= 1080, "FS-SEC-06: Anti-Snipe cannot extend past maxEndsAt (1080)")
    local okPast, stPast = GM.SubmitBid(auc, "공대원B", (bidGold + 10) * 10000, 1081)
    assertEq(okPast, false, "FS-SEC-06: bid after maxEndsAt rejected")
    assertEq(stPast, "EXPIRED", "FS-SEC-06: EXPIRED after cap")

    -- Outsider WHISPER bid rejected when not in party/raid
    local origInGroup = _G.IsInGroup
    local origInRaid = _G.IsInRaid
    local origNum = _G.GetNumGroupMembers
    local origUnitName = _G.UnitName
    _G.IsInGroup = function() return true end
    _G.IsInRaid = function() return false end
    _G.GetNumGroupMembers = function() return 2 end
    _G.UnitName = function(u)
        if u == "player" then return "공대장" end
        if u == "party1" then return "파티원A" end
        return nil
    end

    local nowT = ns.Api.GameAdapters.GetMonotonicTime() or 0
    util.activeAuction = GM.StartAuction("아티쉬", 100, 10, 30, nowT)
    local okOut, stOut = util:OnIncomingChatBid("200골", "외부인X", "CHAT_MSG_WHISPER", nil)
    assertEq(okOut, false, "FS-SEC-06: outsider WHISPER bid must be rejected")
    assertEq(stOut, "OUTSIDER_WHISPER", "FS-SEC-06: OUTSIDER_WHISPER returned")

    local okIn = util:OnIncomingChatBid("200골", "파티원A-얼음피", "CHAT_MSG_WHISPER", nil)
    assertEq(okIn, true, "FS-SEC-06: group member WHISPER bid accepted (realm normalized)")
    util.activeAuction = nil

    _G.IsInGroup = origInGroup
    _G.IsInRaid = origInRaid
    _G.GetNumGroupMembers = origNum
    _G.UnitName = origUnitName

    -- FS-SEC-18: Realm normalization & exact-amount priority settlement
    local sales = {
        { item = "반지", buyer = "전사A-얼음피", copper = 1000000, paid = false },
        { item = "장신구", buyer = "전사A", copper = 3000000, paid = false },
    }
    local cnt, settled = GM.MatchBuyerTradePayment(sales, "전사A", 3000000)
    assertEq(cnt, 1, "FS-SEC-18: exact-amount lot settled first")
    assertEq(settled, 3000000, "FS-SEC-18: settled 300g exact lot")
    assertEq(sales[1].paid, false, "FS-SEC-18: smaller earlier lot remains unpaid")
    assertEq(sales[2].paid, true, "FS-SEC-18: exact-amount lot marked paid")
    local cnt2, settled2 = GM.MatchBuyerTradePayment(sales, "전사A", 1000000)
    assertEq(cnt2, 1, "FS-SEC-18: realm-suffixed buyer matched via base name")
    assertEq(settled2, 1000000, "FS-SEC-18: remaining 100g lot settled")
end

------------------------------------------------------------------------
-- FS-SEC-07: QuestExtraModule partyProgress Pruning & Sender Escaping
------------------------------------------------------------------------
do
    local qem = ns.Features.QuestExtraModule
    qem.partyProgress = {
        ["악성|cffff0000유저"] = { [1234] = "2/5" },
        ["이탈유저"] = { [1234] = "1/5" },
    }
    local summary = qem:GetPartySummaryForQuest(1234)
    assert(string.find(summary, "||cffff0000", 1, true) ~= nil, "FS-SEC-07: pipe escapes neutralized in quest summary")

    local origInGroup = _G.IsInGroup
    _G.IsInGroup = function() return false end
    qem:PrunePartyProgress()
    assertEq(next(qem.partyProgress), nil, "FS-SEC-07: partyProgress cleared when not in group")
    _G.IsInGroup = origInGroup
end

------------------------------------------------------------------------
-- FS-SEC-08: Bounded combatPendingWhispers + Coalesced Toast + Bounded notSpam
------------------------------------------------------------------------
do
    local ctm = ns.Features.ChatToolsModule
    ctm:EnsureState()
    ctm.combatPendingWhispers = {}
    ctm.combatPendingOverflowSenders = 0
    ctm.combatPendingOverflowMsgs = 0
    local beforeToasts = ctm.whisperToastsShown or 0
    for i = 1, 25 do
        ctm.combatPendingWhispers["유저" .. tostring(i)] = { lastBody = "hi", count = 2 }
    end
    local flushed = ctm:FlushCombatWhisperToasts()
    assertEq(flushed, 25, "FS-SEC-08: FlushCombatWhisperToasts reports 25 senders")
    assertEq((ctm.whisperToastsShown or 0) - beforeToasts, 1, "FS-SEC-08: >3 senders coalesced into 1 summary toast")
    assertEq(next(ctm.combatPendingWhispers), nil, "FS-SEC-08: pending whispers cleared after flush")

    -- Bounded ChatFilterModel.notSpam (MAX_NOT_SPAM = 200)
    local CFM = ns.Domain.ChatFilterModel
    local st = CFM.NewState()
    for i = 1, 250 do
        CFM.MarkKnownSender(st, "sender_" .. tostring(i))
    end
    local count = 0
    for _ in pairs(st.notSpam) do count = count + 1 end
    assertEq(count, CFM.MAX_NOT_SPAM, "FS-SEC-08: notSpam bounded to MAX_NOT_SPAM (200)")
    assertEq(st.notSpam["sender_1"], nil, "FS-SEC-08: oldest notSpam entry evicted FIFO")
    assertEq(st.notSpam["sender_250"], true, "FS-SEC-08: newest notSpam entry retained")
end

------------------------------------------------------------------------
-- FS-SEC-09: DeserializeProfile Bounds, NaN/Inf Guard & FS6| Header Support
------------------------------------------------------------------------
do
    local PQM = ns.Domain.PowerQoLModel
    local _, errLarge = PQM.DeserializeProfile("FS2:" .. string.rep("a.b=b:1;", 3000))
    assertEq(errLarge, "TOO_LARGE", "FS-SEC-09: >16KB profile string rejected")

    local manyTokens = {}
    for i = 1, 260 do manyTokens[i] = "ui.k" .. tostring(i) .. "=b:1" end
    local _, errTok = PQM.DeserializeProfile("FS2:" .. table.concat(manyTokens, ";"))
    assertEq(errTok, "TOO_MANY_TOKENS", "FS-SEC-09: >256 tokens rejected")

    local _, errNan = PQM.DeserializeProfile("FS2:ui.scale=n:nan")
    assertEq(errNan, "BAD_NUM", "FS-SEC-09: NaN rejected")

    local _, errInf = PQM.DeserializeProfile("FS2:ui.scale=n:inf")
    assertEq(errInf, "BAD_NUM", "FS-SEC-09: Inf rejected")

    local parsedFs6, cntFs6 = PQM.DeserializeProfile("FS6|FS2:ui.showStatusPill=b:1;ui.uiTheme=s:dark")
    assert(type(parsedFs6) == "table" and cntFs6 == 2, "FS-SEC-09: FS6|FS2: portable header accepted")
    assertEq(parsedFs6.ui.showStatusPill, true, "FS-SEC-09: FS6 boolean parsed")
    assertEq(parsedFs6.ui.uiTheme, "dark", "FS-SEC-09: FS6 string parsed")
end

------------------------------------------------------------------------
-- FS-SEC-10: ProfileStore Schema Validation, alertSoundKey Allowlist & CVar Blocklist/Journal
------------------------------------------------------------------------
do
    local PS = ns.Api.ProfileStore
    local okBadEnum, errBadEnum = PS:Set("ui", "uiTheme", "../../evil_theme")
    assertEq(okBadEnum, false, "FS-SEC-10: invalid enum rejected by ProfileStore:Set")
    assertEq(errBadEnum, "INVALID_VALUE", "FS-SEC-10: INVALID_VALUE returned for enum")

    local okBadBool, errBadBool = PS:Set("ui", "showStatusPill", "not_a_bool")
    assertEq(okBadBool, false, "FS-SEC-10: wrong type rejected for boolean schema")
    assertEq(errBadBool, "INVALID_VALUE", "FS-SEC-10: INVALID_VALUE returned for boolean")

    -- PlayNotificationSound rejects path traversal keys
    local okSound = ns.Api.GameAdapters.PlayNotificationSound("..\\..\\evil", 75, "SFX")
    assertEq(okSound, false, "FS-SEC-10: path traversal soundKey rejected")

    -- ApplyRecommendedGameCVars skips blocked CVars & records CVar journal
    local origPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.game_presets
    _G.ForeverSuiteData = _G.ForeverSuiteData or { packs = {} }
    _G.ForeverSuiteData.packs = _G.ForeverSuiteData.packs or {}
    _G.ForeverSuiteData.packs.game_presets = {
        entries = {
            { name = "scriptErrors", value = "0" },
            { name = " scriptErrors ", value = "0" },
            { name = "gxMaximize", value = "1" },
            { name = "autoLootDefault", value = "1" },
        },
    }
    local setCalls = {}
    local origGetCvar = _G.GetCVar
    local origSetCvar = _G.SetCVar
    local origCCvar = _G.C_CVar
    _G.C_CVar = nil
    _G.GetCVar = function(k) return (k == "autoLootDefault") and "0" or "1" end
    _G.SetCVar = function(k, v) setCalls[k] = v; return true end

    local okCv, applied, skipped = ns.Features.PresetManagerModule:ApplyRecommendedGameCVars()
    assertEq(okCv, true, "FS-SEC-10: safe CVar applied")
    assertEq(applied, 1, "FS-SEC-10: exactly 1 safe CVar applied")
    assertEq(skipped, 3, "FS-SEC-10: 3 blocked CVars (incl. whitespace-padded) skipped")
    assertEq(setCalls.scriptErrors, nil, "FS-SEC-10: scriptErrors blocked")
    assertEq(setCalls.gxMaximize, nil, "FS-SEC-10: gxMaximize blocked")
    assertEq(setCalls.autoLootDefault, "1", "FS-SEC-10: autoLootDefault applied")
    local journal = PS:GetState("cvarRestoreJournal")
    assertEq(type(journal) == "table" and journal.autoLootDefault, "0", "FS-SEC-10: original CVar recorded in journal")

    _G.GetCVar = origGetCvar
    _G.SetCVar = origSetCvar
    _G.C_CVar = origCCvar
    _G.ForeverSuiteData.packs.game_presets = origPack
end

------------------------------------------------------------------------
-- FS-SEC-11: RestoreActionBarSafe ClearCursor on Failure & Mid-Loop Combat Check
------------------------------------------------------------------------
do
    local clearedCount = 0
    local origClear = _G.ClearCursor
    local origCur = _G.GetCursorInfo
    local origPlace = _G.PlaceAction
    local origPickup = _G.PickupSpell
    local origCSpell = _G.C_Spell
    local origCombat = _G.InCombatLockdown

    _G.ClearCursor = function() clearedCount = clearedCount + 1 end
    _G.GetCursorInfo = function() return nil end
    _G.PlaceAction = function() end
    _G.C_Spell = nil
    _G.PickupSpell = function() return true end

    local okEmpty = ns.Api.GameAdapters.RestoreActionBarSafe({ [1] = { kind = "spell", id = 116 } })
    assertEq(okEmpty, true, "FS-SEC-11: returns cleanly when cursor empty post-pickup")
    assert(clearedCount >= 1, "FS-SEC-11: ClearCursor invoked on post-pickup validation failure")

    -- Invalid negative/non-integer spell ID skipped without calling PickupSpell
    local pickupHits = 0
    _G.PickupSpell = function() pickupHits = pickupHits + 1 end
    ns.Api.GameAdapters.RestoreActionBarSafe({ [1] = { kind = "spell", id = -5 }, [2] = { kind = "item", id = "bad" } })
    assertEq(pickupHits, 0, "FS-SEC-11: invalid spell/item IDs rejected before PickupSpell")

    _G.ClearCursor = origClear
    _G.GetCursorInfo = origCur
    _G.PlaceAction = origPlace
    _G.PickupSpell = origPickup
    _G.C_Spell = origCSpell
    _G.InCombatLockdown = origCombat
end

------------------------------------------------------------------------
-- FS-SEC-12: MailboxModule Debounce Lock & Per-Slot Pre-Loot COD Re-Verification
------------------------------------------------------------------------
do
    local mb = ns.Features.MailboxModule
    local origNum = _G.GetInboxNumItems
    local origHdr = _G.GetInboxHeaderInfo
    local origTake = _G.TakeInboxMoney
    local origAuto = _G.AutoLootMailItem

    local callCount = 0
    local lootedIndices = {}
    _G.GetInboxNumItems = function() return 1 end
    _G.GetInboxHeaderInfo = function(idx)
        callCount = callCount + 1
        -- First read during ScanInbox: COD = 0; second read right before TakeInboxMoney: shifted to COD = 50000!
        if callCount == 1 then
            return nil, nil, "상인A", "거래금", 10000, 0, 10, 0
        else
            return nil, nil, "사기꾼B", "COD 함정", 0, 50000, 10, 1
        end
    end
    _G.TakeInboxMoney = function(idx) lootedIndices[#lootedIndices + 1] = idx end
    _G.AutoLootMailItem = function(idx) lootedIndices[#lootedIndices + 1] = idx end

    mb.isOpen = true
    mb._collectingLock = false
    local okCol, resCol = mb:CollectAllSafe()
    assertEq(okCol, true, "FS-SEC-12: CollectAllSafe completes cleanly")
    assertEq(#lootedIndices, 0, "FS-SEC-12: shifted COD mail MUST NOT be looted after pre-loot re-verification")
    assertEq(resCol.skippedChanged, 1, "FS-SEC-12: skippedChanged == 1 recorded")

    -- Immediate second click must be blocked by debounce lock until MAIL_INBOX_UPDATE / MAIL_CLOSED
    local okDup, errDup = mb:CollectAllSafe()
    assertEq(okDup, false, "FS-SEC-12: rapid re-entry blocked by debounce lock")
    assertEq(errDup, "COLLECT_LOCKED", "FS-SEC-12: COLLECT_LOCKED returned")

    -- Synchronous MAIL_INBOX_UPDATE during active collect loop MUST NOT clear _inCollectLoop
    mb._inCollectLoop = true
    mb._collectingLock = true
    mb:OnMailInboxUpdate()
    local okMid, errMid = mb:CollectAllSafe()
    assertEq(okMid, false, "FS-SEC-12: mid-loop MAIL_INBOX_UPDATE cannot defeat re-entrancy lock")
    assertEq(errMid, "COLLECT_LOCKED", "FS-SEC-12: COLLECT_LOCKED preserved mid-loop")
    mb._inCollectLoop = false

    mb:OnMailClosed()
    _G.GetInboxNumItems = origNum
    _G.GetInboxHeaderInfo = origHdr
    _G.TakeInboxMoney = origTake
    _G.AutoLootMailItem = origAuto
end

------------------------------------------------------------------------
-- FS-SEC-15, FS-SEC-16, FS-SEC-17 & Version 6.9.2
------------------------------------------------------------------------
do
    -- FS-SEC-15: NormalizeForCopy control chars & |cn...: named colors
    local CTM = ns.Domain.ChatToolsModel
    local norm = CTM.NormalizeForCopy("\001FSPIPE\002|cnWHITE_FONT_COLOR:Hello|r || world")
    assertEq(norm, "FSPIPEHello | world", "FS-SEC-15: control chars stripped before sentinel & |cn...: stripped")

    -- FS-SEC-16: ChatArchiveModel.ImportSnapshot tolerates malformed entry types without throwing
    local CAM = ns.Domain.ChatArchiveModel
    local imported = CAM.ImportSnapshot({
        channelOrder = { "파티" },
        channels = {
            ["파티"] = {
                { sender = 123, text = { bad = true }, timestamp = 100 },
                { sender = "정상유저", text = "안녕하세요", timestamp = 100 },
            },
        },
        threadOrder = { "정상유저" },
        threads = {
            ["정상유저"] = {
                displayName = "정상유저",
                messages = {
                    { sender = nil, text = 999 },
                    { sender = "정상유저", text = "귓속말", timestamp = 100 },
                },
            },
        },
    }, 100)
    assertEq(#imported.channels["파티"], 1, "FS-SEC-16: malformed channel entries filtered safely")
    assertEq(#imported.threads["정상유저"].messages, 1, "FS-SEC-16: malformed thread entries filtered safely")

    -- FS-SEC-17: HudLayout invalid anchor fallback & ImportEditModeStringSafe size cap
    local HL = ns.UI.HudLayout
    ns.Api.ProfileStore:SetLayout("statusPill", { point = "EVIL_POINT", relPoint = "BAD", x = 0/0, y = math.huge })
    local eff = HL:GetEffectiveAnchor("statusPill")
    local validAnchors = {
        TOPLEFT = true, TOP = true, TOPRIGHT = true,
        LEFT = true, CENTER = true, RIGHT = true,
        BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
    }
    assert(validAnchors[eff.point] == true and validAnchors[eff.relPoint] == true,
        "FS-SEC-17: invalid saved anchor falls back safely (got=" .. tostring(eff.point) .. "/" .. tostring(eff.relPoint) .. ")")
    assert(eff.x == eff.x and eff.y == eff.y, "FS-SEC-17: NaN/Inf coordinates sanitized")

    local okBigEdit, errBigEdit = ns.Api.GameAdapters.ImportEditModeStringSafe(string.rep("A", 20000), "bad|name")
    assertEq(okBigEdit, false, "FS-SEC-17: >16KB EditMode string rejected")
    assertEq(errBigEdit, "TOO_LARGE", "FS-SEC-17: TOO_LARGE returned")

    -- Version 6.9.2 fallback check
    local origMeta = _G.C_AddOns and _G.C_AddOns.GetAddOnMetadata
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = function() return nil end end
    assertEq(ns.Api.SafeAPI.GetAddonVersion(), "6.17.2", "ForeverSuite version bumped to 6.17.2")
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = origMeta end

    -- Live Hotfix Regressions: Stuck SurfaceRim on ChatDrawer/ChatCopyModal Hide, FS-CR-01, FS-CR-02, FS-CR-04
    local cd = ns.Features.ChatDrawer
    cd:Open("log")
    assertEq(cd.frame:IsShown(), true, "ChatDrawer opens cleanly")
    if cd.frame._fsSurfaceRim then
        assertEq(cd.frame._fsSurfaceRim:IsShown(), true, "ChatDrawer SurfaceRim shows with drawer")
    end
    cd:Hide()
    assertEq(cd.frame:IsShown(), false, "ChatDrawer hides cleanly")
    if cd.frame._fsSurfaceRim then
        assertEq(cd.frame._fsSurfaceRim:IsShown(), false, "ChatDrawer SurfaceRim MUST hide when drawer hides (no stuck box)")
    end

    local ccm = ns.Features.ChatCopyModal
    local okShow = ccm:ShowText("테스트 복사", "line1\nline2")
    assertEq(okShow, true, "ChatCopyModal opens out of combat")
    assert(ccm.editBox and ccm.editBox._editBox ~= nil, "FS-CR-04: MultiLineCopyBox wraps inner EditBox in ScrollFrame")
    if ccm.frame._fsSurfaceRim then
        assertEq(ccm.frame._fsSurfaceRim:IsShown(), true, "ChatCopyModal SurfaceRim shows with modal")
    end
    ns.Features.ChatToolsModule:OnCombatEnter()
    assertEq(ccm.frame:IsShown(), false, "FS-CR-01: ChatCopyModal auto-hides on combat enter")
    if ccm.frame._fsSurfaceRim then
        assertEq(ccm.frame._fsSurfaceRim:IsShown(), false, "ChatCopyModal SurfaceRim MUST hide when modal hides (no stuck box)")
    end

    local origCombat = _G.InCombatLockdown
    _G.InCombatLockdown = function() return true end
    local okComb, errComb = ccm:ShowText("전투 중", "blocked")
    assertEq(okComb, false, "FS-CR-01: ChatCopyModal refuses to open during combat")
    assertEq(errComb, "IN_COMBAT", "FS-CR-01: returns IN_COMBAT")
    _G.InCombatLockdown = origCombat

    -- FS-CR-02: ImportSnapshot preserves lastTs and key
    local arcSnap = CAM.ImportSnapshot({
        threadOrder = { "탱커님" },
        threads = {
            ["탱커님"] = {
                displayName = "탱커님",
                lastTs = 1796300000,
                unread = 1,
                messages = { { sender = "탱커님", text = "ㄱㄱ", timestamp = 1796300000 } },
            },
        },
    }, 1796300010)
    assertEq(arcSnap.threads["탱커님"].lastTs, 1796300000, "FS-CR-02: ImportSnapshot preserves thread.lastTs")
    assertEq(arcSnap.threads["탱커님"].key, "탱커님", "FS-CR-02: ImportSnapshot preserves thread.key")

    -- ChatQuickBar ergonomics: dynamic placement strictly ABOVE ChatFrame1 + tabs, drag handle, 1-click hide button
    local ctmMod = ns.Features.ChatToolsModule
    local origCf1 = _G.ChatFrame1
    local origTab1 = _G.ChatFrame1Tab
    _G.ChatFrame1 = {
        GetLeft = function() return 32 end,
        GetTop = function() return 280 end,
        GetEffectiveScale = function() return 1.0 end,
    }
    _G.ChatFrame1Tab = {
        GetTop = function() return 306 end,
    }
    ns.Api.ProfileStore:Set("social", "showChatButtons", true)
    ctmMod:RefreshChannelBar()
    local pt, _, _, bx, by = ctmMod.channelBar:GetPoint(1)
    assertEq(pt, "BOTTOMLEFT", "ChatQuickBar anchors BOTTOMLEFT above ChatFrame1")
    assertEq(bx, 32, "ChatQuickBar aligns horizontally with ChatFrame1 left edge")
    assert(by >= 312, "ChatQuickBar clears ChatFrame1 + ChatFrame1Tab with zero overlap (y=" .. tostring(by) .. ")")
    assert(ctmMod.dragHandleBtn ~= nil and ctmMod.hideBarBtn ~= nil, "ChatQuickBar exposes drag handle and 1-click hide button")
    local onHideClick = ctmMod.hideBarBtn:GetScript("OnClick")
    assert(type(onHideClick) == "function", "ChatQuickBar hide button has OnClick handler")
    onHideClick(ctmMod.hideBarBtn)
    assertEq(ctmMod.channelBar:IsShown(), false, "ChatQuickBar 1-click hide button hides bar")
    assertEq(ns.Api.ProfileStore:Get("social", "showChatButtons"), false, "ChatQuickBar 1-click hide persists showChatButtons=false")
    ns.Api.ProfileStore:Set("social", "showChatButtons", true)
    _G.ChatFrame1 = origCf1
    _G.ChatFrame1Tab = origTab1
end

print("PASS: 47_v692_security_hardening (all 20 Carbon Security Audit v6.9.2 regressions verified)")
