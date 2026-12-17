-- Test 81: v7.1.2 GPT-6.3 Astra Deep Audit Hardening Regression Suite
-- Covers all P1-1..P1-8, P2-1..P2-12, and P3-1..P3-3 fixes against real adapter/feature/data paths!
local ns = _G.ForeverSuite

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error("FAIL [" .. tostring(msg) .. "]: expected=" .. tostring(expected) .. ", actual=" .. tostring(actual))
    end
    assert(true)
end

local function assertTrue(cond, msg)
    if not cond then
        error("FAIL [" .. tostring(msg) .. "]")
    end
    assert(true)
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- 1. MAIL-REALM-01 (P1-1): Realm+Faction Scoped Alt Mail Routing
------------------------------------------------------------------------
do
    local MM = ns.Domain.MailboxModel
    local MMod = ns.Features.MailboxModule
    local origRealm = _G.__FS_MOCK.realm

    -- Register herb route on RealmA
    _G.__FS_MOCK.realm = "RealmA"
    assertEq(MMod:HandleRouteCommand("herb 연금부캐"), true, "MAIL-REALM-01: register route on RealmA")
    -- Reject extra whitespace tokens (P1-1)
    assertEq(MMod:HandleRouteCommand("herb 연금부캐 추가토큰"), false, "MAIL-REALM-01: reject unexpected trailing token")

    -- Switch to RealmB: RealmA's route MUST NOT match on RealmB!
    _G.__FS_MOCK.realm = "RealmB"
    local planB = MMod:PlanAltMailBatches()
    assertEq(#planB.batches, 0, "MAIL-REALM-01: RealmA route must NOT leak to RealmB")

    -- Direct domain check: bare string or mismatched realm blocked when requireRealmMatch=true
    local bag = { { bag = 0, slot = 1, itemID = 13464, name = "황금 산삼", category = "herb", count = 5, isBound = false, isLocked = false } }
    local crossPlan = MM.PlanAltMailBatches(bag, { herb = { target = "연금부캐", realm = "RealmA", faction = "Alliance" } }, {
        playerName = "본캐",
        currentRealm = "RealmB",
        currentFaction = "Alliance",
        requireRealmMatch = true,
    })
    assertEq(#crossPlan.batches, 0, "MAIL-REALM-01: cross-realm target blocked")
    assertEq(crossPlan.skippedRealmMismatch, 1, "MAIL-REALM-01: skippedRealmMismatch counted")

    local barePlan = MM.PlanAltMailBatches(bag, { herb = "연금부캐" }, {
        playerName = "본캐",
        currentRealm = "RealmA",
        requireRealmMatch = true,
    })
    assertEq(#barePlan.batches, 0, "MAIL-REALM-01: unverified bare string blocked when requireRealmMatch=true")

    _G.__FS_MOCK.realm = origRealm
end

------------------------------------------------------------------------
-- 2. MAIL-ATTACH-01 (P1-2) & MAIL-ASYNC-01 (P2-3): Exact Multiset Verify & Fail-Closed Collect
------------------------------------------------------------------------
do
    local origSMF, origMF = _G.SendMailFrame, _G.MailFrame
    local origGMI, origSM, origClear = _G.GetSendMailItem, _G.SendMail, _G.ClearSendMail
    local origContainer = _G.C_Container
    local sendCalls = 0
    local clearCalls = 0

    local batch2 = {
        recipient = "연금부캐",
        subject = "Test",
        items = {
            { bag = 0, slot = 1, itemID = 13464, count = 5 },
            { bag = 0, slot = 2, itemID = 13465, count = 3 },
        },
    }

    _G.MailFrame = { IsShown = function() return true end }
    _G.SendMailFrame = { IsShown = function() return true end, IsVisible = function() return false end }
    _G.SendMail = function() sendCalls = sendCalls + 1 end
    _G.ClearSendMail = function() clearCalls = clearCalls + 1 end
    _G.GetSendMailItem = function() return nil end
    local okVis, rVis = ns.Api.GameAdapters.SendAltMailBatchSafe(batch2)
    assertEq(okVis, false, "MAIL-ATTACH-01: hidden parent (IsVisible=false) must refuse")
    assertEq(rVis, "SEND_TAB_REQUIRED", "MAIL-ATTACH-01: reason SEND_TAB_REQUIRED")
    assertEq(sendCalls, 0, "MAIL-ATTACH-01: SendMail called 0 times when IsVisible=false")

    -- Partial attach (1 of 2 items actually lands in send slots) -> MUST NOT call SendMail!
    local attachedSlots = {}
    _G.SendMailFrame = { IsShown = function() return true end, IsVisible = function() return true end }
    _G.C_Container = {
        GetContainerItemInfo = function(b, s)
            if b == 0 and s == 1 then return { itemID = 13464, stackCount = 5, isBound = false, isLocked = false } end
            if b == 0 and s == 2 then return { itemID = 13465, stackCount = 3, isBound = false, isLocked = false } end
            return nil
        end,
        UseContainerItem = function(b, s)
            if s == 1 then
                attachedSlots[1] = { "황금 산삼", 13464, 1, 5 }
            end
            -- slot 2 silently fails to attach!
        end,
    }
    _G.GetSendMailItem = function(idx)
        local row = attachedSlots[idx]
        if row then return row[1], row[2], row[3], row[4] end
        return nil
    end
    local okPart, rPart = ns.Api.GameAdapters.SendAltMailBatchSafe(batch2)
    assertEq(okPart, false, "MAIL-ATTACH-01: partial attach must abort")
    assertEq(rPart, "ATTACH_COUNT_MISMATCH", "MAIL-ATTACH-01: reason ATTACH_COUNT_MISMATCH")
    assertEq(sendCalls, 0, "MAIL-ATTACH-01: SendMail called 0 times on partial attach")

    -- Wrong itemID attached -> MUST NOT call SendMail!
    attachedSlots = {}
    _G.C_Container.UseContainerItem = function(b, s)
        if s == 1 then attachedSlots[1] = { "황금 산삼", 13464, 1, 5 } end
        if s == 2 then attachedSlots[2] = { "엉뚱한템", 99999, 1, 3 } end
    end
    local okWrong, rWrong = ns.Api.GameAdapters.SendAltMailBatchSafe(batch2)
    assertEq(okWrong, false, "MAIL-ATTACH-01: mismatched itemID must abort")
    assertEq(rWrong, "ATTACH_ITEM_MISMATCH", "MAIL-ATTACH-01: reason ATTACH_ITEM_MISMATCH")
    assertEq(sendCalls, 0, "MAIL-ATTACH-01: SendMail called 0 times on wrong itemID")

    -- Exact multiset match -> SUCCEEDS!
    attachedSlots = {}
    _G.C_Container.UseContainerItem = function(b, s)
        if s == 1 then attachedSlots[1] = { "황금 산삼", 13464, 1, 5 } end
        if s == 2 then attachedSlots[2] = { "은초롱이", 13465, 1, 3 } end
    end
    local okGood, nGood = ns.Api.GameAdapters.SendAltMailBatchSafe(batch2)
    assertEq(okGood, true, "MAIL-ATTACH-01: exact multiset match succeeds")
    assertEq(nGood, 2, "MAIL-ATTACH-01: verified 2 items")
    assertEq(sendCalls, 1, "MAIL-ATTACH-01: SendMail called once")

    -- MAIL-REALM-01 (Sol #1): Cross-realm recipient (Name-OtherRealm) MUST be blocked at Model, Module, AND Adapter!
    local origRealmFn = _G.GetRealmName
    _G.GetRealmName = function() return "로크홀라" end
    local planXRealm = ns.Domain.MailboxModel.PlanAltMailBatches({
        { bag = 0, slot = 1, itemID = 13464, name = "황금 산삼", category = "herb", count = 5, isBound = false, isLocked = false },
    }, {
        herb = { target = "부캐-다른서버", realm = "로크홀라", faction = "Horde" },
    }, {
        playerName = "본캐",
        currentRealm = "로크홀라",
        currentFaction = "Horde",
        requireRealmMatch = true,
    })
    assertEq(#planXRealm.batches, 0, "MAIL-REALM-01: explicit -OtherRealm recipient overrides rule.realm and blocks batch")
    assertEq(planXRealm.skippedRealmMismatch, 1, "MAIL-REALM-01: cross-realm recipient counted in skippedRealmMismatch")

    local okRegX, errRegX = ns.Features.MailboxModule:HandleRouteCommand("herb 부캐-다른서버")
    assertEq(okRegX, false, "MAIL-REALM-01: HandleRouteCommand rejects cross-realm recipient at registration")
    assertEq(errRegX, "CROSS_REALM_REJECTED", "MAIL-REALM-01: returns CROSS_REALM_REJECTED")

    local batchXRealm = {
        recipient = "부캐-다른서버",
        subject = "테스트",
        items = { { bag = 0, slot = 1, itemID = 13464, count = 5 } },
    }
    local sendBeforeX = sendCalls
    local okSendX, errSendX = ns.Api.GameAdapters.SendAltMailBatchSafe(batchXRealm)
    assertEq(okSendX, false, "MAIL-REALM-01: SendAltMailBatchSafe rejects cross-realm recipient directly")
    assertEq(errSendX, "CROSS_REALM_REJECTED", "MAIL-REALM-01: adapter returns CROSS_REALM_REJECTED")
    assertEq(sendCalls, sendBeforeX, "MAIL-REALM-01: SendMail MUST NOT be called for cross-realm recipient")

    -- MAIL-REALM-02 (Sol R2 #3): When BOTH GetNormalizedRealmName & GetRealmName fail, MUST NOT fall back to "ForeverKR"!
    local origNormRealmFn = _G.GetNormalizedRealmName
    _G.GetNormalizedRealmName = function() return nil end
    _G.GetRealmName = function() return nil end
    assertEq(ns.Api.SafeAPI.GetVerifiedRealm(), nil, "MAIL-REALM-02: GetVerifiedRealm returns nil when both realm APIs fail")
    local okRegFk = ns.Features.MailboxModule:HandleRouteCommand("herb 부캐-ForeverKR")
    assertEq(okRegFk, false, "MAIL-REALM-02: HandleRouteCommand refuses ForeverKR suffix when realm APIs fail")
    local okSendFk, errSendFk = ns.Api.GameAdapters.SendAltMailBatchSafe({
        recipient = "부캐-ForeverKR",
        subject = "테스트",
        items = { { bag = 0, slot = 1, itemID = 13464, count = 5 } },
    })
    assertEq(okSendFk, false, "MAIL-REALM-02: SendAltMailBatchSafe rejects ForeverKR suffix when realm APIs fail")
    assertEq(errSendFk, "CROSS_REALM_REJECTED", "MAIL-REALM-02: adapter returns CROSS_REALM_REJECTED on unknown live realm")
    _G.GetNormalizedRealmName = origNormRealmFn
    _G.GetRealmName = origRealmFn

    -- MAIL-LEGACY-NOTICE-01 (Claude R2 P2 #1): smartMailRoutesV1 legacy migration notice prints once
    do
        local ps = ns.Api.ProfileStore
        local origPrintN = ns.Api.SafeAPI.Print
        local noticeMsgs = {}
        ns.Api.SafeAPI.Print = function(msg) noticeMsgs[#noticeMsgs + 1] = tostring(msg) end
        ps:SetState("smartMailRoutesV1", { herb = "예전부캐" })
        ns.Features.MailboxModule._notifiedLegacyMailRoutes = false
        ns.Features.MailboxModule:HandleRouteCommand("list")
        local sawNotice = false
        for i = 1, #noticeMsgs do
            if noticeMsgs[i]:find("v7.1.2", 1, true) then sawNotice = true end
        end
        assertEq(sawNotice, true, "MAIL-LEGACY-NOTICE-01: smartMailRoutesV1 triggers v7.1.2 migration notice")
        ps:SetState("smartMailRoutesV1", nil)
        ns.Api.SafeAPI.Print = origPrintN
    end

    -- MAIL-ASYNC-01 (P2-3 / Sol #4): Unconfirmed nil-return, partial bag-full, and header-error MUST NOT fabricate completion!
    local MMod = ns.Features.MailboxModule
    local origNum, origHdr, origTakeM, origAutoLoot = _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.TakeInboxMoney, _G.AutoLootMailItem
    local origPrint = ns.Api.SafeAPI.Print
    local printedMsgs = {}
    ns.Api.SafeAPI.Print = function(msg) printedMsgs[#printedMsgs + 1] = tostring(msg) end
    local takeCalls = 0
    _G.GetInboxNumItems = function() return 1 end
    _G.GetInboxHeaderInfo = function() return nil, nil, "경매장", "판매", 5000, 0, 30, 0 end
    -- Case A: explicit false return -> 0 requested, 0 confirmed
    _G.TakeInboxMoney = function() takeCalls = takeCalls + 1; return false end
    MMod.isOpen = true
    MMod._collectingLock = false
    local okCol, resCol = MMod:CollectAllSafe()
    assertEq(okCol, true, "MAIL-ASYNC-01: CollectAllSafe completes cleanly on false return")
    assertEq(resCol.takenMails, 0, "MAIL-ASYNC-01: rejected TakeInboxMoney reports 0 confirmed takenMails")
    assertEq(resCol.requestedMails, 0, "MAIL-ASYNC-01: explicit false return reports 0 requestedMails")

    -- Case B (Sol #4): real WoW nil return while inbox slot stays unchanged (e.g. bag full / async pending)
    printedMsgs = {}
    _G.TakeInboxMoney = function() takeCalls = takeCalls + 1; return nil end
    MMod._collectingLock = false
    local okNil, resNil = MMod:CollectAllSafe()
    assertEq(okNil, true, "MAIL-ASYNC-01: CollectAllSafe completes cleanly on nil return")
    assertEq(resNil.requestedMails, 1, "MAIL-ASYNC-01: nil return records 1 server request")
    assertEq(resNil.pendingMails, 1, "MAIL-ASYNC-01: unchanged inbox slot records 1 pendingMail")
    assertEq(resNil.takenMails, 0, "MAIL-ASYNC-01: unconfirmed nil return MUST report 0 confirmed takenMails")
    assertEq(resNil.takenMoney, 0, "MAIL-ASYNC-01: unconfirmed nil return MUST report 0 confirmed takenMoney")
    local lastMsg = printedMsgs[#printedMsgs] or ""
    assert(lastMsg:find("요청", 1, true) ~= nil, "MAIL-ASYNC-01: chat message honestly states server request pending")
    assert(lastMsg:find("골드", 1, true) == nil, "MAIL-ASYNC-01: chat message MUST NOT fabricate unconfirmed looted gold")

    -- Case C (Sol R2 #4a): Partial loot — gold taken (5000->0), but attachment remains (1->1, bag full) MUST NOT report completion!
    printedMsgs = {}
    local goldLootedPartial = false
    _G.GetInboxHeaderInfo = function()
        return nil, nil, "경매장", "판매+아이템", (goldLootedPartial and 0 or 5000), 0, 30, 1
    end
    _G.TakeInboxMoney = function() goldLootedPartial = true; return nil end
    _G.AutoLootMailItem = function() return nil end
    MMod._collectingLock = false
    local okPart, resPart = MMod:CollectAllSafe()
    assertEq(okPart, true, "MAIL-ASYNC-02: partial loot completes cleanly")
    assertEq(resPart.confirmedMails, 0, "MAIL-ASYNC-02: partial loot (item left in mail) MUST NOT count as confirmedMail")
    assertEq(resPart.pendingMails, 1, "MAIL-ASYNC-02: partial loot recorded as pendingMail")
    assertEq(resPart.confirmedMoney, 5000, "MAIL-ASYNC-02: gold delta recorded accurately")
    local partMsg = printedMsgs[#printedMsgs] or ""
    assert(partMsg:find("완료", 1, true) == nil, "MAIL-ASYNC-02: partial loot MUST NOT print 완료")
    assert(partMsg:find("요청", 1, true) ~= nil, "MAIL-ASYNC-02: partial loot prints 요청")

    -- Case D (Sol R2 #4b): Post-take GetInboxHeaderInfo throws error -> UNVERIFIED (MUST NOT count as confirmed!)
    printedMsgs = {}
    local hdrReadSeq = 0
    _G.GetInboxHeaderInfo = function()
        hdrReadSeq = hdrReadSeq + 1
        if hdrReadSeq <= 2 then
            return nil, nil, "경매장", "에러테스트", 5000, 0, 30, 0
        end
        error("simulated GetInboxHeaderInfo failure")
    end
    _G.TakeInboxMoney = function() return nil end
    MMod._collectingLock = false
    local okErrH, resErrH = MMod:CollectAllSafe()
    assertEq(okErrH, true, "MAIL-ASYNC-03: post-take header error handled safely")
    assertEq(resErrH.confirmedMails, 0, "MAIL-ASYNC-03: post-take header error MUST NOT count as confirmedMail")
    assertEq(resErrH.confirmedMoney, 0, "MAIL-ASYNC-03: post-take header error MUST NOT count as confirmedMoney")
    assertEq(resErrH.pendingMails, 1, "MAIL-ASYNC-03: post-take header error counted as pendingMail")

    -- Case E (Sol R3 #4): Gold taken (5000->0), AutoLootMailItem returns false (reqItems=false) while attachment remains (1->1) -> MUST NOT report completion!
    printedMsgs = {}
    local goldOnlyTaken = false
    _G.GetInboxHeaderInfo = function()
        return nil, nil, "경매장", "부분실패", (goldOnlyTaken and 0 or 5000), 0, 30, 1
    end
    _G.TakeInboxMoney = function() goldOnlyTaken = true; return nil end
    _G.AutoLootMailItem = function() return false end
    MMod._collectingLock = false
    local okPF, resPF = MMod:CollectAllSafe()
    assertEq(okPF, true, "MAIL-ASYNC-04: gold-ok + item-false completes cleanly")
    assertEq(resPF.confirmedMails, 0, "MAIL-ASYNC-04: remaining attachment MUST NOT mark mail confirmed even when AutoLootMailItem returned false")
    assertEq(resPF.pendingMails, 1, "MAIL-ASYNC-04: recorded as pendingMail")
    local pfMsg = printedMsgs[#printedMsgs] or ""
    assert(pfMsg:find("완료", 1, true) == nil, "MAIL-ASYNC-04: MUST NOT print 완료 when attachment remains")

    -- Case F (Sol R4 #4): Mixed batch (mail 1 succeeds, item-only mail 2 AutoLootMailItem returns false) -> failedMails == 1, MUST NOT print 완료!
    printedMsgs = {}
    local m1Cleared = false
    _G.GetInboxNumItems = function() return 2 end
    _G.GetInboxHeaderInfo = function(i)
        if i == 1 then
            if m1Cleared then return nil, nil, "경매장", "골드성공", 0, 0, 30, 0 end
            return nil, nil, "경매장", "골드성공", 5000, 0, 30, 0
        end
        return nil, nil, "경매장", "첨부실패", 0, 0, 30, 1
    end
    _G.TakeInboxMoney = function(i) if i == 1 then m1Cleared = true end; return nil end
    _G.AutoLootMailItem = function() return false end
    MMod._collectingLock = false
    local okMix, resMix = MMod:CollectAllSafe()
    assertEq(okMix, true, "MAIL-ASYNC-05: mixed batch completes cleanly")
    assertEq(resMix.confirmedMails, 1, "MAIL-ASYNC-05: mail 1 confirmed")
    assertEq(resMix.failedMails, 1, "MAIL-ASYNC-05: failed item-only mail 2 recorded in failedMails")
    local mixMsg = printedMsgs[#printedMsgs] or ""
    assert(mixMsg:find("완료", 1, true) == nil, "MAIL-ASYNC-05: mixed batch with failed mail MUST NOT print 완료")

    -- Case G (Sol R4 #4): Inbox count shrinks (same-sender/subject shift) -> UNVERIFIED, confirmedMails == 0!
    printedMsgs = {}
    local inboxCountShift = 2
    _G.GetInboxNumItems = function() return inboxCountShift end
    _G.GetInboxHeaderInfo = function(i)
        if i == 1 then
            return nil, nil, "경매장", "동일제목", (inboxCountShift == 2 and 5000 or 0), 0, 30, 0
        end
        return nil, nil, "경매장", "동일제목", 0, 0, 30, 0
    end
    _G.TakeInboxMoney = function() inboxCountShift = 1; return nil end
    MMod._collectingLock = false
    local okShift, resShift = MMod:CollectAllSafe()
    assertEq(okShift, true, "MAIL-ASYNC-06: inbox count shift handled safely")
    assertEq(resShift.confirmedMails, 0, "MAIL-ASYNC-06: inbox count shift returns UNVERIFIED (confirmedMails=0)")
    assertEq(resShift.pendingMails, 1, "MAIL-ASYNC-06: inbox count shift counted as pendingMail")

    MMod.isOpen = false
    ns.Api.SafeAPI.Print = origPrint
    _G.AutoLootMailItem = origAutoLoot

    _G.GetInboxNumItems, _G.GetInboxHeaderInfo, _G.TakeInboxMoney = origNum, origHdr, origTakeM
    _G.SendMailFrame, _G.MailFrame = origSMF, origMF
    _G.GetSendMailItem, _G.SendMail, _G.ClearSendMail = origGMI, origSM, origClear
    _G.C_Container = origContainer
end

------------------------------------------------------------------------
-- 3. MIG-PROTECT-01 (P1-3): v5->v6 Union Merge of Protected Items
------------------------------------------------------------------------
do
    local PM = ns.Domain.ProfileMigrationModel
    local defaults = ns.Features.Boot and ns.Features.Boot.Schemas and ns.Features.Boot.Schemas.DEFAULTS or {}
    local rawV2 = {
        schemaVersion = 5,
        v2 = {
            protectedItems = { [1001] = true },
        },
    }
    local legacyV1 = {
        account = {
            utility = {
                protectedItems = { [2002] = true },
            },
        },
    }
    local migrated, ro, status = PM.Migrate(rawV2, defaults, legacyV1)
    assertEq(ro, false, "MIG-PROTECT-01: migration writable")
    assertEq(status, "OK", "MIG-PROTECT-01: migration OK")
    assertEq(migrated.v2.protectedItems[1001], true, "MIG-PROTECT-01: existing V2 protected ID 1001 preserved")
    assertEq(migrated.v2.protectedItems[2002], true, "MIG-PROTECT-01: legacy V1 protected ID 2002 union-merged")

    -- Corrupted non-table protectedItems flagged Fail-Closed
    local badV2 = { schemaVersion = 5, v2 = { protectedItems = "corrupted" } }
    local badMig = PM.Migrate(badV2, defaults, nil)
    assertEq(badMig.v2._protectedItemsCorrupted, true, "MIG-PROTECT-01: corrupted protectedItems sets Fail-Closed flag")
end

------------------------------------------------------------------------
-- 4. SEC-CONSUME-01 (P1-4 & P3-3): Real Aura Adapter Wiring, Secret Lock & Disabled Skip
------------------------------------------------------------------------
do
    local CBH = ns.Features.ConsumablesBarHud
    local CBF = ns.Secure.ConsumablesBarFactory
    local origUA = _G.C_UnitAuras
    local origScan = ns.Api.GameAdapters.ScanBagsAndBankCounts
    local origCls, origLv = ns.Api.GameAdapters.GetPlayerClass, ns.Api.GameAdapters.GetPlayerLevel
    local bagScanCalls = 0

    ns.Api.GameAdapters.GetPlayerClass = function() return "MAGE" end
    ns.Api.GameAdapters.GetPlayerLevel = function() return 60 end
    ns.Api.GameAdapters.ScanBagsAndBankCounts = function()
        bagScanCalls = bagScanCalls + 1
        return { [274275] = 2, [13512] = 1 }
    end

    -- P3-3: When disabled, Refresh() must NOT scan bags!
    ns.Api.ProfileStore:Set("combat", "showConsumablesBar", false)
    bagScanCalls = 0
    CBH:Refresh()
    assertEq(bagScanCalls, 0, "SEC-CONSUME-01(P3-3): disabled bar skips bag scan")

    -- P1-4: Enable bar with active Natural Precision flask aura (30 min left) via real C_UnitAuras!
    ns.Api.ProfileStore:Set("combat", "showConsumablesBar", true)
    _G.__FS_MOCK.now = 1000
    _G.C_UnitAuras = {
        GetAuraDataByIndex = function(unit, idx, filter)
            if unit == "player" and filter == "HELPFUL" and idx == 1 then
                return { name = "자연의 정밀함", spellId = 274275, duration = 3600, expirationTime = 2800 }
            end
            return nil
        end,
    }
    local states = CBH:Refresh()
    local foundNatural = nil
    local foundSlotIdx = nil
    for i, st in ipairs(states) do
        if st.item and st.item.itemID == 274275 then
            foundNatural = st
            foundSlotIdx = i
            break
        end
    end
    assertTrue(foundNatural ~= nil, "SEC-CONSUME-01: Lv60 Mage recommends Natural Precision flask #274275")
    assertEq(foundNatural.state, "ACTIVE_LOCKED", "SEC-CONSUME-01: active flask locked via real ScanUnitAurasForRaidFrame")
    assertEq(foundNatural.clickAllowed, false, "SEC-CONSUME-01: clickAllowed=false for active flask")
    assertEq(CBF.buttons[foundSlotIdx]:GetAttribute("type"), nil, "SEC-CONSUME-01: Secure button attribute cleared")

    -- Secret aura -> Fail-Closed UNVERIFIED_LOCKED (never allows duplicate eat when buffs unreadable!)
    _G.C_UnitAuras = {
        GetAuraDataByIndex = function(unit, idx, filter)
            if idx == 1 then return { name = FS_MakeSecret("auraName", "string"), spellId = 123 } end
            return nil
        end,
    }
    local secStates = CBH:Refresh()
    assertEq(secStates[foundSlotIdx].state, "UNVERIFIED_LOCKED", "SEC-CONSUME-01: secret aura locks consumable slot Fail-Closed")
    assertEq(secStates[foundSlotIdx].clickAllowed, false, "SEC-CONSUME-01: clickAllowed=false on secret aura")

    ns.Api.ProfileStore:Set("combat", "showConsumablesBar", false)
    CBH:Refresh()
    _G.C_UnitAuras = origUA
    ns.Api.GameAdapters.ScanBagsAndBankCounts = origScan
    ns.Api.GameAdapters.GetPlayerClass, ns.Api.GameAdapters.GetPlayerLevel = origCls, origLv
end

------------------------------------------------------------------------
-- 5. SEC-FARMHUD-01 (P1-5 & P2-1): Combat Lockdown Defer + Multi-Point + Secret Alpha
------------------------------------------------------------------------
do
    local FPR = ns.Features.FishingPoolRadar
    local origMM = _G.Minimap
    local setPointCalls = 0
    local activePts = {
        { "TOPRIGHT", _G.UIParent, "TOPRIGHT", -12, -12 },
        { "TOPLEFT", _G.UIParent, "TOPRIGHT", -152, -12 },
    }
    local mm = {
        GetNumPoints = function() return #activePts end,
        GetPoint = function(_, i)
            local p = activePts[i]
            if p then return p[1], p[2], p[3], p[4], p[5] end
            return nil
        end,
        ClearAllPoints = function() activePts = {} end,
        SetPoint = function(_, pt, rt, rp, x, y)
            setPointCalls = setPointCalls + 1
            activePts[#activePts + 1] = { pt, rt, rp, x, y }
        end,
        GetScale = function() return 1.0 end,
        SetScale = function() end,
        GetAlpha = function() return 1.0 end,
        SetAlpha = function() end,
        IsMouseEnabled = function() return true end,
        EnableMouse = function() end,
    }
    _G.Minimap = mm
    _G.__FS_MOCK.inCombat = false
    assertEq(FPR:ToggleFarmHudOverlay(), true, "SEC-FARMHUD-01: OOC enable succeeds")
    setPointCalls = 0

    -- Enter combat WITH inCombat=true: RestoreFarmHudOverlay MUST defer (0 SetPoint calls in combat)!
    _G.__FS_MOCK.inCombat = true
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(setPointCalls, 0, "SEC-FARMHUD-01: ZERO Minimap SetPoint calls during active combat lockdown")
    assertEq(FPR.farmHudActive, true, "SEC-FARMHUD-01: remains pending until OOC")

    -- Exit combat -> CombatQueue flushes and restores BOTH anchor points!
    _G.__FS_MOCK.inCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(FPR.farmHudActive, false, "SEC-FARMHUD-01: restored cleanly on PLAYER_REGEN_ENABLED")
    assertEq(#activePts, 2, "SEC-FARMHUD-01: both original Minimap anchor points preserved")

    -- P2-1: Secret GetAlpha in Director:StepTween does not throw
    local secFrame = {
        GetAlpha = function() return FS_MakeSecret("alpha", "number") end,
        SetAlpha = function() end,
    }
    ns.UI.Director:RegisterChannel("testSecAlpha", secFrame)
    ns.UI.Director.targets["testSecAlpha"] = 0.5
    local okStep = pcall(ns.UI.Director.StepTween, ns.UI.Director, 0.016)
    assertEq(okStep, true, "SEC-FARMHUD-01(P2-1): Director:StepTween survives Secret GetAlpha without error")
    ns.UI.Director.channels["testSecAlpha"] = nil
    ns.UI.Director.targets["testSecAlpha"] = nil

    _G.Minimap = origMM
end

------------------------------------------------------------------------
-- 6. SEC-CLIQUE-01 (P1-6): Clique External Attribute Preservation
------------------------------------------------------------------------
do
    local PBF = ns.Secure.PartyUnitButtonFactory
    _G.__FS_MOCK.inCombat = false
    PBF:EnsureButtons()
    -- Reset ForeverSuite ownership and simulate Clique writing type2="spell" / spell2="치유"
    PBF:ApplyClickCastBindings({})
    local b1 = PBF.buttons[1]
    b1:SetAttribute("type2", "spell")
    b1:SetAttribute("spell2", "치유")

    local origCAddOns = _G.C_AddOns
    _G.C_AddOns = { IsAddOnLoaded = function(name) return name == "Clique" end }
    local okY, stY = PBF:ApplyClickCastBindings(ns.Domain.PartyGridModel.GetDefaultClassClickCast("PRIEST"))
    assertEq(okY, false, "SEC-CLIQUE-01: yields to Clique")
    assertEq(stY, "YIELDED:Clique", "SEC-CLIQUE-01: reason YIELDED:Clique")
    assertEq(b1:GetAttribute("type2"), "spell", "SEC-CLIQUE-01: Clique's external type2='spell' MUST NOT be overwritten!")
    assertEq(b1:GetAttribute("spell2"), "치유", "SEC-CLIQUE-01: Clique's external spell2='치유' MUST NOT be wiped!")
    _G.C_AddOns = origCAddOns
end

------------------------------------------------------------------------
-- 7. FISH-CVAR-01 (P1-7): Read-Only Guard & Shared CVar Ownership
------------------------------------------------------------------------
do
    local GA = ns.Api.GameAdapters
    local PS = ns.Api.ProfileStore
    local origRO = PS.readOnly
    PS.readOnly = true
    local okRO, rRO = GA.SetFishingOneKeyInteractSafe(true)
    assertEq(okRO, false, "FISH-CVAR-01: read-only profile blocks CVar mutation")
    assertEq(rRO, "NO_JOURNAL_STORE", "FISH-CVAR-01: returns NO_JOURNAL_STORE")
    PS.readOnly = origRO

    -- Shared CVar ownership: SoftTargetPreset ON + OneKey ON -> OneKey OFF must KEEP SoftTargetInteract="3"!
    assertEq(GA.ApplySoftTargetFishingPreset(true), true, "FISH-CVAR-01: SoftTarget preset ON")
    assertEq(GA.SetFishingOneKeyInteractSafe(true), true, "FISH-CVAR-01: OneKey ON")
    assertEq(GA.SetFishingOneKeyInteractSafe(false), true, "FISH-CVAR-01: OneKey OFF")
    assertEq(_G.C_CVar.GetCVar("SoftTargetInteract"), "3", "FISH-CVAR-01: shared SoftTargetInteract stays '3' while preset still active")
    assertEq(GA.ApplySoftTargetFishingPreset(false), true, "FISH-CVAR-01: SoftTarget preset OFF restores original")
    assertEq(_G.C_CVar.GetCVar("SoftTargetInteract"), "1", "FISH-CVAR-01: restored to original '1' when last owner releases")
end

------------------------------------------------------------------------
-- 8. QUEST-COST-01 (P1-8): Required Currency & Item Donation Guard
------------------------------------------------------------------------
do
    local origCur, origItems = _G.__FS_MOCK.questReqCurrencies, _G.__FS_MOCK.questReqItems
    _G.__FS_MOCK.questReqMoney = 0
    _G.__FS_MOCK.questReqItems = 0
    _G.__FS_MOCK.questReqCurrencies = 1
    _G.__FS_MOCK.questChoices = 1
    local okC, rC = ns.Api.GameAdapters.CompleteQuestSafe()
    assertEq(okC, false, "QUEST-COST-01: CompleteQuestSafe blocks currency donation quest")
    assertEq(rC, "CURRENCY_DONATION_CONFIRM_REQUIRED", "QUEST-COST-01: reason CURRENCY_DONATION_CONFIRM_REQUIRED")
    local okT, rT = ns.Api.GameAdapters.TurnInQuestSafe()
    assertEq(okT, false, "QUEST-COST-01: TurnInQuestSafe blocks currency donation quest")
    assertEq(rT, "CURRENCY_DONATION_CONFIRM_REQUIRED", "QUEST-COST-01: turn-in reason CURRENCY_DONATION_CONFIRM_REQUIRED")

    _G.__FS_MOCK.questReqCurrencies = 0
    _G.__FS_MOCK.questReqItems = 1
    local okTI, rTI = ns.Api.GameAdapters.TurnInQuestSafe()
    assertEq(okTI, false, "QUEST-COST-01: TurnInQuestSafe also blocks item donation quest")
    assertEq(rTI, "ITEM_DONATION_CONFIRM_REQUIRED", "QUEST-COST-01: turn-in item donation blocked")
    _G.__FS_MOCK.questReqCurrencies, _G.__FS_MOCK.questReqItems = origCur, origItems
end

------------------------------------------------------------------------
-- 9. P2-2 (EncounterTimeline IDs), P2-4 (Offline Raid Member), P2-5 (Merchant API/Index)
------------------------------------------------------------------------
do
    -- P2-2: EncounterTimeline numeric event IDs
    local origET = _G.C_EncounterTimeline
    _G.C_EncounterTimeline = {
        GetEventList = function() return { 101, 102 } end,
        GetEventInfo = function(id)
            if id == 101 then return { spellName = "화염 숨결" } end
            if id == 102 then return { label = "꼬리 휘두르기" } end
            return nil
        end,
        GetEventTimeRemaining = function(id) return (id == 101) and 12 or 5 end,
    }
    ns.Api.Compat121:Reset()
    local evs = ns.Bridges.EncounterTimelineBridge:GetUpcomingEvents(3)
    assertEq(#evs, 2, "TIMELINE-ID-01(P2-2): numeric event IDs resolved via GetEventInfo + GetEventTimeRemaining")
    assertEq(evs[1].id, 102, "TIMELINE-ID-01(P2-2): sorted by soonest remainingSec")
    assertEq(evs[1].label, "꼬리 휘두르기", "TIMELINE-ID-01(P2-2): label extracted")
    _G.C_EncounterTimeline = origET
    ns.Api.Compat121:Reset()

    -- P2-4: Offline Warlock must stay online=false
    local origSnap = ns.Api.GameAdapters.GetRaidUnitSnapshot
    local origIR, origNG, origUN = _G.IsInRaid, _G.GetNumGroupMembers, _G.UnitName
    _G.IsInRaid = function() return true end
    _G.GetNumGroupMembers = function() return 1 end
    _G.UnitName = function() return "오프흑마" end
    ns.Api.GameAdapters.GetRaidUnitSnapshot = function()
        return { classFile = "WARLOCK", connected = false, dead = false, ghost = false }
    end
    local roster = ns.Api.GameAdapters.CollectRaidPrepRoster()
    assertEq(roster[1].online, false, "RAID-OFFLINE-01(P2-4): snap.connected==false preserved as online=false")
    local prep = ns.Domain.RaidPrepModel.EvaluateRaidPrep(roster, { inCombat = false })
    assertEq(prep.offlineCount, 1, "RAID-OFFLINE-01(P2-4): offlineCount == 1")
    assertEq(prep.hasWarlock, false, "RAID-OFFLINE-01(P2-4): offline warlock does not trigger false soulstone warning")
    ns.Api.GameAdapters.GetRaidUnitSnapshot = origSnap
    _G.IsInRaid, _G.GetNumGroupMembers, _G.UnitName = origIR, origNG, origUN

    -- P2-5: Legacy GetMerchantItemInfo 8th return (extendedCost) vs 7th (isUsable), plus C_MerchantFrame.GetItemInfo
    local origNumM, origInfoM, origCM = _G.GetMerchantNumItems, _G.GetMerchantItemInfo, _G.C_MerchantFrame
    _G.C_MerchantFrame = nil
    _G.GetMerchantNumItems = function() return 1 end
    -- 7th=true (isUsable), 8th=false (NOT extendedCost!)
    _G.GetMerchantItemInfo = function() return "일반 물약", 1, 500, 1, -1, true, true, false end
    local mLegacy = ns.Api.GameAdapters.ScanMerchantItemsSafe()
    assertEq(#mLegacy, 1, "MERCHANT-API-01(P2-5): legacy item scanned")
    assertEq(#mLegacy[1].currencies, 0, "MERCHANT-API-01(P2-5): 7th return isUsable=true MUST NOT be misread as extendedCost")

    _G.GetMerchantItemInfo = nil
    _G.C_MerchantFrame = {
        GetItemInfo = function() return { name = "현대 상점템", price = 1200, hasExtendedCost = false } end,
    }
    local mMod = ns.Api.GameAdapters.ScanMerchantItemsSafe()
    assertEq(#mMod, 1, "MERCHANT-API-01(P2-5): C_MerchantFrame.GetItemInfo works when legacy global absent")
    assertEq(mMod[1].price, 1200, "MERCHANT-API-01(P2-5): modern price extracted")
    _G.GetMerchantNumItems, _G.GetMerchantItemInfo, _G.C_MerchantFrame = origNumM, origInfoM, origCM
end

------------------------------------------------------------------------
-- 10. INSTANCE-RELOAD-01 (P2-6 & P2-7): /reload ActiveRun Restore & Unknown Safety
------------------------------------------------------------------------
do
    local ITM = ns.Features.InstanceTrackerModule
    local origGI = _G.GetInstanceInfo
    local origPN = ns.Api.GameAdapters.GetPlayerName
    ns.Api.GameAdapters.GetPlayerName = function() return "테스트전사" end
    _G.__FS_MOCK.now = 50000
    _G.GetInstanceInfo = function() return "죽음의 폐광", "party", 1, "일반", 5, 0, false, 36 end
    ITM.activeRun = nil
    ITM:OnZoneChanged()
    assertTrue(ITM.activeRun ~= nil and ITM.activeRun.enteredAt == 50000, "INSTANCE-RELOAD-01: initial entry recorded at 50000")

    -- Simulate /reload: in-memory activeRun cleared, 120s later OnZoneChanged fires
    ITM.activeRun = nil
    _G.__FS_MOCK.now = 50120
    ITM:OnZoneChanged()
    assertTrue(ITM.activeRun ~= nil and ITM.activeRun.enteredAt == 50000, "INSTANCE-RELOAD-01(P2-6): /reload preserves original enteredAt=50000")

    -- Transient Secret from GetInstanceInfo MUST NOT terminate activeRun (P2-7)
    _G.GetInstanceInfo = function() return FS_MakeSecret("inst", "string"), "party", 1, "", 5, 0, false, 36 end
    ITM:OnZoneChanged()
    assertTrue(ITM.activeRun ~= nil and ITM.activeRun.enteredAt == 50000, "INSTANCE-RELOAD-01(P2-7): transient Secret preserves activeRun")

    _G.GetInstanceInfo = origGI
    ns.Api.GameAdapters.GetPlayerName = origPN
end

------------------------------------------------------------------------
-- 11. T1-ROUTE-01 (P2-8), BRIEF-TIP-01 (P2-9), T1-KEY-01 (P2-10), DATARESOLVER-01 (P2-12)
------------------------------------------------------------------------
do
    __FS_LOAD_DATA_ADDON("ForeverSuite_Data")
    __FS_LOAD_DATA_ADDON("ForeverSuite_Data_Dungeon")

    local DBP = ns.Features.DungeonBrowserPage
    local dungeons, allBosses = DBP:GetMergedDungeonData()
    local barrow, hyjal = nil, nil
    for _, d in ipairs(dungeons) do
        if d.id == "barrow_deeps" then barrow = d end
        if d.id == "hyjal_summit" then hyjal = d end
    end
    assertTrue(barrow ~= nil and hyjal ~= nil, "T1-ROUTE-01: real Barrow Deeps & Hyjal dungeons loaded")

    DBP.selectedDungeon = barrow
    local routeB = DBP:GetBossRouteState()
    assertEq(routeB.totalCount, 8, "T1-ROUTE-01(P2-8): Barrow Deeps route sees all 8 real bosses")

    DBP.selectedDungeon = hyjal
    local routeH = DBP:GetBossRouteState()
    assertEq(routeH.totalCount, 13, "T1-ROUTE-01(P2-8): Hyjal Summit route sees all 13 real bosses")

    -- P2-9: Real curated T1 boss `tip` (Barrow Deeps Khalith) populates BossBriefingModel; source-only/unverified returns {}
    local barrowBosses = ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, barrow)
    local khalith = nil
    for _, b in ipairs(barrowBosses) do
        if type(b.tip) == "string" and b.tip:find("독", 1, true) then khalith = b; break end
    end
    assertTrue(khalith ~= nil, "BRIEF-TIP-01: real Barrow Deeps boss with curated tactics tip exists")
    local bLines = ns.Domain.BossBriefingModel.BuildChatLines(khalith, "all", 3)
    assertTrue(#bLines >= 1 and (not bLines[1]:find("핵심 기믹 확인 후 전투 시작", 1, true)), "BRIEF-TIP-01(P2-9): real tip used instead of placeholder")
    local emptyLines = ns.Domain.BossBriefingModel.BuildChatLines({ name = "미확인보스", tip = "공략 미확인" }, "all", 3)
    assertEq(#emptyLines, 0, "BRIEF-TIP-01(P2-9): unverified/empty boss returns 0 lines (EMPTY_BRIEFING)")
    local srcOnlyLines = ns.Domain.BossBriefingModel.BuildChatLines({ name = "반달라", tip = "Wowhead Forever · WoW Forever DB 공개 전리품 자료" }, "all", 3)
    assertEq(#srcOnlyLines, 0, "BRIEF-TIP-01(P2-9): source-only disclaimer tip filtered to 0 lines")

    local hyjalBosses = ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, hyjal)

    -- P2-10: Hyjal npcID=0 bosses expand ONLY the selected bossKey and support manual kill toggle!
    local zeroNpcBosses = {}
    for _, b in ipairs(hyjalBosses) do
        if (tonumber(b.npcID) or 0) == 0 then zeroNpcBosses[#zeroNpcBosses + 1] = b end
    end
    assertTrue(#zeroNpcBosses >= 2, "T1-KEY-01: Hyjal has multiple npcID=0 bosses")
    local key1 = ns.Domain.DungeonChecklistModel.GetBossKey(zeroNpcBosses[1], "hyjal_summit")
    local vm = ns.Domain.DungeonChecklistModel.BuildChecklistViewModel(hyjal, hyjalBosses, {}, nil, { selectedBossKey = key1 })
    local expandedCount = 0
    for _, row in ipairs(vm.rows) do
        if row.kind == "boss" and row.expanded then expandedCount = expandedCount + 1 end
    end
    assertEq(expandedCount, 1, "T1-KEY-01(P2-10): selecting 1 npcID=0 boss expands ONLY 1 row")
    assertEq(DBP:ToggleBossManualKilled(zeroNpcBosses[1]), true, "T1-KEY-01(P2-10): manual kill toggle works for npcID=0 boss")
    assertEq(ns.Domain.DungeonChecklistModel.IsBossKilled(zeroNpcBosses[1], DBP.activeRun), true, "T1-KEY-01(P2-10): toggled npcID=0 boss marked killed")
    assertEq(ns.Domain.DungeonChecklistModel.IsBossKilled(zeroNpcBosses[2], DBP.activeRun), false, "T1-KEY-01(P2-10): other npcID=0 boss stays unkilled")

    -- P2-12: DataHub:Get("dungeons", 36) returns Deadmines (instance=36), NOT array index 36 (Dire Maul)!
    local d36, src36 = ns.Api.DataHub:Get("dungeons", 36)
    assertEq(src36, "STATIC", "DATARESOLVER-01(P2-12): resolved from STATIC pack")
    assertTrue(type(d36) == "table" and d36.instance == 36, "DATARESOLVER-01(P2-12): key=36 returns instance=36 (Deadmines), NOT array row 36")
end

------------------------------------------------------------------------
-- 12. P2-11 (EasyCast Driver Guard), P3-1 (ItemLink Parser), P3-2 (PlayNotificationSound)
------------------------------------------------------------------------
do
    -- P2-11: Missing RegisterStateDriver refuses EasyCast arming
    local FCB = ns.Secure.FishingCastButton
    local origBtn, origRSD = FCB.button, _G.RegisterStateDriver
    FCB.button = nil
    FCB.enabled = true
    _G.RegisterStateDriver = nil
    local okNoDrv, rNoDrv = FCB:OnWorldRightClick()
    assertEq(okNoDrv, false, "EASYCAST-01(P2-11): refuses EasyCast when combat state driver unavailable")
    assertEq(rNoDrv, "COMBAT_DRIVER_UNAVAILABLE", "EASYCAST-01(P2-11): reason COMBAT_DRIVER_UNAVAILABLE")
    FCB.button, _G.RegisterStateDriver = origBtn, origRSD
    FCB.enabled = false

    -- P3-1: Item hyperlink with spaces preserves threshold and display name
    local id, nm, tail = ns.Domain.MerchantModel.ParseItemArgWithTail("|cffffffff|Hitem:13446:0|h[일급 치유 물약]|h|r 10")
    assertEq(id, 13446, "LINKPARSE-01(P3-1): extracted itemID 13446")
    assertEq(nm, "일급 치유 물약", "LINKPARSE-01(P3-1): extracted full name with spaces")
    assertEq(tail, "10", "LINKPARSE-01(P3-1): preserved threshold '10' after hyperlink")

    assertEq(ns.Features.BagWatchHud:HandleCommand("add |Hitem:13446:0|h[일급 치유 물약]|h|r 10"), true, "LINKPARSE-01(P3-1): BagWatchHud add with spaced link succeeds")
    local wl = ns.Api.ProfileStore:GetState("bagWatchItemsV1")
    local items = (type(wl) == "table" and type(wl.items) == "table") and wl.items or {}
    local foundW = nil
    for _, it in ipairs(items) do
        if it.itemID == 13446 then foundW = it end
    end
    assertTrue(foundW ~= nil and foundW.threshold == 10 and foundW.name == "일급 치유 물약", "LINKPARSE-01(P3-1): BagWatchHud stored threshold=10 & clean name")

    -- P3-2: FishingPoolRadar calls PlayNotificationSound (not undefined PlayAlertSound)
    local origSound = ns.Api.GameAdapters.PlayNotificationSound
    local soundCalls = 0
    ns.Api.GameAdapters.PlayNotificationSound = function(idArg)
        if idArg == 8959 then soundCalls = soundCalls + 1 end
        return true
    end
    ns.Api.ProfileStore:Set("profession", "fishingPoolHoverAlert", true)
    ns.Features.FishingPoolRadar.lastAlertAt = 0
    ns.Features.FishingPoolRadar:OnWorldTooltipTitle("불지느러미 통돔 떼")
    assertEq(soundCalls, 1, "SOUND-01(P3-2): hover pool alert invokes PlayNotificationSound(8959)")
    ns.Api.GameAdapters.PlayNotificationSound = origSound
end

print("PASS: 81_v712_astra_deep_audit_hardening (all P1/P2/P3 regression gates verified)")
