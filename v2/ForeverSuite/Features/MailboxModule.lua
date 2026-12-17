-- Module: Features/MailboxModule.lua
-- Responsibility: Lightweight Zero-Taint Mailbox QoL bar (UIParent-owned, never mutates MailFrame fields,
--                 yields cleanly if Postal is loaded, strictly skips COD mails on batch collect).
-- Layer: Features (uses UI/Widgets + Domain/MailboxModel + Api/SafeAPI/GameAdapters/AddonProbe).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local tostring = tostring
local type = type
local pcall = pcall

local MailboxModule = {
    bar = nil,
    infoLbl = nil,
    collectBtn = nil,
    closeBtn = nil,
    watchTicker = nil,
    showSeq = 0,
    isOpen = false,
    _inCollectLoop = false,
    _collectingLock = false,
    _collectLockAt = 0,
}
ns.Features.MailboxModule = MailboxModule

local function IsBlizzMailFrameHidden()
    local mf = _G.MailFrame
    if mf and type(mf.IsShown) == "function" then
        local ok, shown = pcall(mf.IsShown, mf)
        local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
        if ok and (not (isSec and isSec(shown))) and shown == false then
            return true
        end
    end
    return false
end

local function StopWatchTicker()
    if MailboxModule.watchTicker then
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.CancelTicker) == "function" then
            ns.Api.GameAdapters.CancelTicker(MailboxModule.watchTicker)
        end
        MailboxModule.watchTicker = nil
    end
end

local function SyncMailboxBarAnchor(bar)
    if not bar then return end
    local savedMailPos = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("mailboxBar")
    if type(savedMailPos) == "table" and type(savedMailPos.point) == "string" then
        return
    end
    local mf = _G.MailFrame
    local anchored = false
    if type(mf) == "table" and type(mf.GetLeft) == "function" then
        local okL, ml = pcall(mf.GetLeft, mf)
        local okB, mb = false, nil
        if type(mf.GetBottom) == "function" then
            okB, mb = pcall(mf.GetBottom, mf)
        end
        local okT, mt = false, nil
        if type(mf.GetTop) == "function" then
            okT, mt = pcall(mf.GetTop, mf)
        end
        if type(mf.GetFrameStrata) == "function" and type(bar.SetFrameStrata) == "function" then
            local okS, st = pcall(mf.GetFrameStrata, mf)
            if okS and type(st) == "string" and (not ns.Api.SafeAPI.IsSecret(st)) and st ~= "" then
                pcall(bar.SetFrameStrata, bar, st)
            end
        end
        if okL and type(ml) == "number" and (not ns.Api.SafeAPI.IsSecret(ml)) and ml >= 0 then
            local uiScale = (_G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function") and _G.UIParent:GetEffectiveScale() or 1.0
            local mfScale = (type(mf.GetEffectiveScale) == "function") and mf:GetEffectiveScale() or uiScale
            local scalesSafe = (not ns.Api.SafeAPI.IsSecret(uiScale)) and (not ns.Api.SafeAPI.IsSecret(mfScale))
                and type(uiScale) == "number" and uiScale > 0 and type(mfScale) == "number" and mfScale > 0
            local ratio = scalesSafe and (mfScale / uiScale) or 1.0
            if okB and type(mb) == "number" and (not ns.Api.SafeAPI.IsSecret(mb)) and (mb * ratio) >= 52 then
                bar:ClearAllPoints()
                bar:SetPoint("TOPLEFT", _G.UIParent, "BOTTOMLEFT", ml * ratio, mb * ratio - 4)
                anchored = true
            elseif okT and type(mt) == "number" and (not ns.Api.SafeAPI.IsSecret(mt)) and mt > 0 then
                bar:ClearAllPoints()
                bar:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", ml * ratio, mt * ratio + 4)
                anchored = true
            end
        end
    end
    if not anchored then
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", _G.UIParent, "TOPLEFT", 24, -108)
    end
end

local function StartWatchTicker()
    if MailboxModule.watchTicker then return end
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.StartTicker) == "function" then
        MailboxModule.watchTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
            if (not MailboxModule.isOpen) or IsBlizzMailFrameHidden() then
                MailboxModule:OnMailClosed()
            elseif MailboxModule.bar then
                SyncMailboxBarAnchor(MailboxModule.bar)
            end
        end)
    end
end

function MailboxModule:ShouldYieldToPostal()
    if ns.Api and ns.Api.AddonProbe and type(ns.Api.AddonProbe.IsLoaded) == "function" then
        return ns.Api.AddonProbe.IsLoaded("Postal") == true
    end
    return false
end

function MailboxModule:ScanInbox()
    local items = {}
    if type(_G.GetInboxNumItems) ~= "function" or type(_G.GetInboxHeaderInfo) ~= "function" then
        return items
    end
    local okN, numItems = pcall(_G.GetInboxNumItems)
    if not okN or ns.Api.SafeAPI.IsSecret(numItems) or type(numItems) ~= "number" or numItems <= 0 then
        return items
    end
    for i = 1, numItems do
        local okH, _, _, sender, subject, money, cod, _, hasItem = pcall(_G.GetInboxHeaderInfo, i)
        if okH then
            -- Fail-closed COD & identity check: secret or non-number CODAmount is treated as unknown COD and skipped;
            -- unreadable sender/subject marks identity unknown so batch collect refuses TOCTOU-unsafe slots.
            local codUnknown = ns.Api.SafeAPI.IsSecret(cod) or (type(cod) ~= "number")
            local senderKnown = (not ns.Api.SafeAPI.IsSecret(sender)) and (type(sender) == "string")
            local subjectKnown = (not ns.Api.SafeAPI.IsSecret(subject)) and (type(subject) == "string")
            items[#items + 1] = {
                index = i,
                sender = senderKnown and sender or "",
                subject = subjectKnown and subject or "",
                senderKnown = senderKnown,
                subjectKnown = subjectKnown,
                money = (not ns.Api.SafeAPI.IsSecret(money) and type(money) == "number") and money or 0,
                cod = (not codUnknown) and cod or 0,
                codUnknown = codUnknown,
                hasItem = (not ns.Api.SafeAPI.IsSecret(hasItem) and type(hasItem) == "number") and hasItem or 0,
            }
        else
            items[#items + 1] = {
                index = i,
                sender = "",
                subject = "",
                senderKnown = false,
                subjectKnown = false,
                money = 0,
                cod = 0,
                codUnknown = true,
                hasItem = 0,
            }
        end
    end
    return items
end

local function EnsureBar()
    if MailboxModule.bar then return MailboxModule.bar end
    local bar = W.PopupCard(_G.UIParent, 392, 42, "ForeverSuiteMailboxBar", T.ELEVATION.L1_CARD)
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(bar, "mailboxBar", nil)
    end
    local savedPos = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("mailboxBar")
    if not (type(savedPos) == "table" and type(savedPos.point) == "string") then
        bar:ClearAllPoints()
        bar:SetPoint("TOPLEFT", _G.UIParent, "TOPLEFT", 24, -108)
    end

    local lbl = W.Label(bar, "우편함 대기 중", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    lbl:SetPoint("LEFT", bar, "LEFT", 12, 0)

    local closeBtn = W.MiniButton(bar, "×", 20, 20, function()
        MailboxModule:OnMailClosed()
    end, "우편함 정리 바 닫기", { ghost = true })
    closeBtn:SetPoint("RIGHT", bar, "RIGHT", -8, 0)

    local btn = W.Button(bar, "안전 일괄 수령 (COD 제외)", 158, 24, function()
        MailboxModule:CollectAllSafe()
    end, true)
    btn:SetPoint("RIGHT", closeBtn, "LEFT", -6, 0)
    lbl:SetPoint("RIGHT", btn, "LEFT", -8, 0)

    bar:Hide()
    if type(bar.HookScript) == "function" then
        bar:HookScript("OnHide", function(self)
            -- Guard against parent-only hide (e.g. Alt+Z or cutscene hiding UIParent while bar remains shown)
            if self and type(self.IsShown) == "function" and self:IsShown() then
                return
            end
            MailboxModule.isOpen = false
            StopWatchTicker()
        end)
    end
    if type(_G.UISpecialFrames) == "table" then
        local found = false
        for i = 1, #_G.UISpecialFrames do
            if _G.UISpecialFrames[i] == "ForeverSuiteMailboxBar" then
                found = true
                break
            end
        end
        if not found then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "ForeverSuiteMailboxBar"
        end
    end

    MailboxModule.bar = bar
    MailboxModule.infoLbl = lbl
    MailboxModule.collectBtn = btn
    MailboxModule.closeBtn = closeBtn
    return bar
end

function MailboxModule:Refresh(isInitialShow)
    if not self.isOpen then
        self:OnMailClosed()
        return nil
    end
    if (not isInitialShow) and IsBlizzMailFrameHidden() then
        self:OnMailClosed()
        return nil
    end
    if self:ShouldYieldToPostal() then
        self:OnMailClosed()
        return nil, "YIELDED_POSTAL"
    end
    if ns.Api.ProfileStore and ns.Api.ProfileStore:Get("qol", "mailboxSafeOpen") == false then
        self:OnMailClosed()
        return nil, "DISABLED"
    end
    EnsureBar()
    SyncMailboxBarAnchor(self.bar)
    local summary = ns.Domain.MailboxModel.SummarizeInbox(self:ScanInbox())
    local goldTxt = (summary.totalCopper > 0 and ns.Domain.LedgerModel)
        and (" · " .. ns.Domain.LedgerModel.FormatCopper(summary.totalCopper)) or ""
    local codTxt = (summary.codCount > 0) and (" · COD " .. tostring(summary.codCount) .. "건 보호") or ""
    self.infoLbl:SetText("우편 " .. tostring(summary.total) .. "건 (수령 가능 " .. tostring(summary.lootableCount) .. "건)" .. goldTxt .. codTxt)
    self.bar:Show()
    StartWatchTicker()
    if isInitialShow and IsBlizzMailFrameHidden() then
        -- MAIL_SHOW can occasionally fire before Blizzard's MailFrame:Show() on the same frame.
        -- Defer one frame before auto-closing so valid mailbox opens never flicker shut.
        self.showSeq = self.showSeq + 1
        local seq = self.showSeq
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
            ns.Api.GameAdapters.RunAfter(0, function()
                if MailboxModule.isOpen and MailboxModule.showSeq == seq and IsBlizzMailFrameHidden() then
                    MailboxModule:OnMailClosed()
                end
            end)
        end
    end
    return summary, "OK"
end

local function VerifyMailSlotStillSafe(entry)
    -- Fail-Closed: if GetInboxHeaderInfo is missing, NEVER blindly assume the slot is COD-safe
    if type(_G.GetInboxHeaderInfo) ~= "function" then
        return false
    end
    local okH, _, _, sender, subject, money, cod, _, hasItem = pcall(_G.GetInboxHeaderInfo, entry.index)
    if not okH then
        return false
    end
    if ns.Api.SafeAPI.IsSecret(cod) or type(cod) ~= "number" or cod ~= 0 then
        return false
    end
    if entry.senderKnown ~= true or entry.subjectKnown ~= true then
        return false
    end
    if ns.Api.SafeAPI.IsSecret(sender) or type(sender) ~= "string" then
        return false
    end
    if ns.Api.SafeAPI.IsSecret(subject) or type(subject) ~= "string" then
        return false
    end
    if type(entry.sender) ~= "string" or type(entry.subject) ~= "string" then
        return false
    end
    if sender ~= entry.sender then
        return false
    end
    if subject ~= entry.subject then
        return false
    end
    if ns.Api.SafeAPI.IsSecret(money) or ns.Api.SafeAPI.IsSecret(hasItem) then
        return false
    end
    local liveMoney = (type(money) == "number") and money or 0
    local liveItems = (type(hasItem) == "number") and hasItem or 0
    if liveMoney ~= (entry.money or 0) or liveItems ~= (entry.hasItem or 0) then
        return false
    end
    return (liveMoney > 0 or liveItems > 0)
end

-- Post-take inbox slot verifier (Zero Fabricated Status):
-- Distinguishes CONFIRMED (all requested money & attachments cleared on this mail), PARTIAL (e.g. gold looted but
-- attachment still remains due to bag full), PENDING (unchanged async wait), and UNVERIFIED (header API error/secret/shift).
local function InspectMailSlotAfterTake(entry, reqMoney, reqItems, preInboxCount)
    if type(_G.GetInboxHeaderInfo) ~= "function" then
        return "UNVERIFIED", 0
    end
    local ok, _, _, sender, subject, money, cod, _, hasItem = pcall(_G.GetInboxHeaderInfo, entry.index)
    if not ok then
        return "UNVERIFIED", 0
    end
    if ns.Api.SafeAPI.IsSecret(sender) or ns.Api.SafeAPI.IsSecret(subject)
        or ns.Api.SafeAPI.IsSecret(money) or ns.Api.SafeAPI.IsSecret(cod) or ns.Api.SafeAPI.IsSecret(hasItem)
    then
        return "UNVERIFIED", 0
    end
    -- Mail completely removed from this index (empty slot)
    if sender == nil and subject == nil and money == nil and hasItem == nil then
        return "CONFIRMED", (reqMoney and (entry.money or 0) or 0)
    end
    -- If total inbox count changed while this index is still occupied, another mail shifted into this index (even with same sender/subject) -> UNVERIFIED
    if type(preInboxCount) == "number" and type(_G.GetInboxNumItems) == "function" then
        local okN, postN = pcall(_G.GetInboxNumItems)
        if (not okN) or ns.Api.SafeAPI.IsSecret(postN) or (type(postN) == "number" and postN ~= preInboxCount) then
            return "UNVERIFIED", 0
        end
    end
    -- Verify the slot still refers to the same mail; Fail-Closed as UNVERIFIED if index shifted to another mail
    if entry.senderKnown and sender ~= entry.sender then
        return "UNVERIFIED", 0
    end
    if entry.subjectKnown and subject ~= entry.subject then
        return "UNVERIFIED", 0
    end
    if type(cod) == "number" and cod > 0 then
        return "UNVERIFIED", 0
    end
    local liveMoney = (type(money) == "number" and money > 0) and money or 0
    local liveItems = (type(hasItem) == "number" and hasItem > 0) and hasItem or 0
    local origMoney = entry.money or 0
    local origItems = entry.hasItem or 0
    -- Strict: check against origMoney/origItems (not reqMoney/reqItems) so failed/error item-loot calls can NEVER mark a mail CONFIRMED while attachments remain!
    local goldDone = (origMoney == 0) or (liveMoney == 0)
    local itemsDone = (origItems == 0) or (liveItems == 0)
    local gainedMoney = (reqMoney and liveMoney < origMoney) and (origMoney - liveMoney) or 0
    if goldDone and itemsDone then
        return "CONFIRMED", gainedMoney
    end
    if gainedMoney > 0 or (reqItems and liveItems < origItems) then
        return "PARTIAL", gainedMoney
    end
    return "PENDING", 0
end

function MailboxModule:CollectAllSafe()
    if self:ShouldYieldToPostal() then
        ns.Api.SafeAPI.Print("Postal 애드온이 활성화되어 있어 우편 일괄 수령을 Postal에 양보합니다.")
        return false, "YIELDED_POSTAL"
    end
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 우편을 일괄 수령할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if not self.isOpen then
        return false, "NOT_OPEN"
    end
    local now = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function"
        and ns.Api.GameAdapters.GetMonotonicTime()) or 0
    if self._inCollectLoop or (self._collectingLock and (now - (self._collectLockAt or 0)) < 0.5) then
        return false, "COLLECT_LOCKED"
    end
    local summary = ns.Domain.MailboxModel.SummarizeInbox(self:ScanInbox())
    if summary.lootableCount == 0 then
        ns.Api.SafeAPI.Print("수령 가능한 일반 우편이 없습니다 (COD 우편은 안전을 위해 제외됨).")
        return false, "EMPTY"
    end
    self._inCollectLoop = true
    self._collectingLock = true
    self._collectLockAt = now
    local confirmedMoney = 0
    local confirmedMails = 0
    local requestedMoney = 0
    local requestedMails = 0
    local pendingMails = 0
    local failedMails = 0
    local skippedChanged = 0
    -- Iterate in reverse order so inbox index shifts do not skip entries; re-verify each slot before looting (FS-SEC-12)
    -- Honest async reporting (P2-3 / Zero Fabricated Status): WoW TakeInboxMoney/AutoLootMailItem return nil on both
    -- queued acceptance and silent rejection (e.g. bag full). Only count confirmedMails/confirmedMoney when the live
    -- inbox slot actually changed; otherwise report pending server requests without fabricating looted gold totals.
    local okLoop = pcall(function()
        for idx = #summary.lootableIndices, 1, -1 do
            local entry = summary.lootableIndices[idx]
            if VerifyMailSlotStillSafe(entry) then
                local preInboxCount = nil
                if type(_G.GetInboxNumItems) == "function" then
                    local okPre, preN = pcall(_G.GetInboxNumItems)
                    if okPre and (not ns.Api.SafeAPI.IsSecret(preN)) and type(preN) == "number" then
                        preInboxCount = preN
                    end
                end
                local reqAny = false
                local reqMoney = false
                local reqItems = false
                local reqGold = 0
                if entry.money > 0 and type(_G.TakeInboxMoney) == "function" then
                    local okM, resM = pcall(_G.TakeInboxMoney, entry.index)
                    if okM and resM ~= false then
                        reqAny = true
                        reqMoney = true
                        reqGold = entry.money
                    end
                end
                if entry.hasItem > 0 and type(_G.AutoLootMailItem) == "function" then
                    local okI, resI = pcall(_G.AutoLootMailItem, entry.index)
                    if okI and resI ~= false then
                        reqAny = true
                        reqItems = true
                    end
                elseif entry.hasItem > 0 and type(_G.TakeInboxItem) == "function" then
                    for att = 1, entry.hasItem do
                        local okA, resA = pcall(_G.TakeInboxItem, entry.index, att)
                        if okA and resA ~= false then
                            reqAny = true
                            reqItems = true
                        end
                    end
                end
                if reqAny then
                    requestedMails = requestedMails + 1
                    requestedMoney = requestedMoney + reqGold
                    local status, gained = InspectMailSlotAfterTake(entry, reqMoney, reqItems, preInboxCount)
                    if status == "CONFIRMED" then
                        confirmedMoney = confirmedMoney + gained
                        confirmedMails = confirmedMails + 1
                    else
                        if status == "PARTIAL" and gained > 0 then
                            confirmedMoney = confirmedMoney + gained
                        end
                        pendingMails = pendingMails + 1
                    end
                else
                    failedMails = failedMails + 1
                end
            else
                skippedChanged = skippedChanged + 1
            end
        end
    end)
    self._inCollectLoop = false
    if not okLoop then
        self._collectingLock = false
        return false, "COLLECT_ERROR"
    end
    local codTxt = (summary.codCount > 0) and (" · COD " .. tostring(summary.codCount) .. "건 안전 제외") or ""
    if confirmedMails > 0 and pendingMails == 0 and failedMails == 0 and skippedChanged == 0 then
        local moneyTxt = (confirmedMoney > 0 and ns.Domain.LedgerModel)
            and (" · 골드 " .. ns.Domain.LedgerModel.FormatCopper(confirmedMoney)) or ""
        ns.Api.SafeAPI.Print("[우편 안전 수령 완료] " .. tostring(confirmedMails) .. "건 확인" .. moneyTxt .. codTxt)
    elseif requestedMails > 0 then
        local confTxt = (confirmedMails > 0) and (" (즉시 확인 " .. tostring(confirmedMails) .. "건)") or ""
        local failTxt = (failedMails > 0) and (" · 실패 " .. tostring(failedMails) .. "건") or ""
        ns.Api.SafeAPI.Print("[우편 안전 수령 요청] " .. tostring(requestedMails) .. "건 서버 요청 전송" .. confTxt .. failTxt .. " · 실제 수령 여부는 우편함 갱신 후 확인" .. codTxt)
    else
        ns.Api.SafeAPI.Print("[우편 안전 수령] 수령 요청을 보낸 우편이 없습니다 (상태 변경 또는 거부)" .. codTxt)
    end
    self:Refresh()
    return true, {
        takenMails = confirmedMails,
        takenMoney = confirmedMoney,
        confirmedMails = confirmedMails,
        confirmedMoney = confirmedMoney,
        requestedMails = requestedMails,
        requestedMoney = requestedMoney,
        pendingMails = pendingMails,
        failedMails = failedMails,
        skippedCod = summary.codCount,
        skippedChanged = skippedChanged,
    }
end

function MailboxModule:OnMailShow()
    self.isOpen = true
    self._inCollectLoop = false
    self._collectingLock = false
    return self:Refresh(true)
end

function MailboxModule:OnMailInboxUpdate()
    if self._inCollectLoop then
        return nil
    end
    self._collectingLock = false
    if self.isOpen then
        return self:Refresh()
    end
end

function MailboxModule:OnMailClosed()
    self.isOpen = false
    self._inCollectLoop = false
    self._collectingLock = false
    self._mailSendInFlight = false
    StopWatchTicker()
    if self.bar then
        self.bar:Hide()
    end
end

function MailboxModule:OnMailSendResult()
    self._mailSendInFlight = false
    self._mailSendInFlightAt = 0
end

function MailboxModule:OnInteractionHide(interactionType)
    if not self.isOpen then return end
    local mailType = (_G.Enum and _G.Enum.PlayerInteractionType and _G.Enum.PlayerInteractionType.MailInfo) or 17
    if (not ns.Api.SafeAPI.IsSecret(interactionType) and interactionType == mailType) or IsBlizzMailFrameHidden() then
        self:OnMailClosed()
    end
end

-- A2: Smart Alt Mail Auto-Router (WOWEngine benchmark; 1 batch per hardware click, realm+faction scoped, strictly Fail-Closed).
local function GetCurrentMailScope()
    -- Strict Fail-Closed: NEVER fall back to "ForeverKR" when live realm APIs fail (MAIL-REALM-01)
    local realm = (ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetVerifiedRealm) == "function")
        and ns.Api.SafeAPI.GetVerifiedRealm() or nil
    local faction = (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerFaction) == "function")
        and ns.Api.GameAdapters.GetPlayerFaction() or nil
    if type(faction) ~= "string" or faction == "" then
        faction = "unknown"
    end
    local key = ns.Domain.MailboxModel.BuildScopeKey(realm, faction)
    return key, realm, faction
end

local function ReadMailRoutes()
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then return {} end
    local scopeKey = GetCurrentMailScope()
    local copy = {}
    local scopedAll = ps:GetState("smartMailRoutesV2")
    if scopeKey and type(scopedAll) == "table" and type(scopedAll[scopeKey]) == "table" then
        for k, v in pairs(scopedAll[scopeKey]) do
            if type(k) == "string" then
                if type(v) == "table" and type(v.target) == "string" and v.target ~= "" then
                    copy[k] = { target = v.target, realm = v.realm, faction = v.faction }
                elseif type(v) == "string" and v ~= "" then
                    copy[k] = v
                end
            end
        end
    end
    return copy
end

local function WriteMailRoutes(rulesForScope)
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and ps:CanWrite() and type(ps.GetState) == "function" and type(ps.SetState) == "function") then
        return false
    end
    local scopeKey = GetCurrentMailScope()
    if not scopeKey then return false end
    local all = ps:GetState("smartMailRoutesV2")
    local nextAll = {}
    if type(all) == "table" then
        for sk, sv in pairs(all) do
            nextAll[sk] = sv
        end
    end
    nextAll[scopeKey] = rulesForScope
    ps:SetState("smartMailRoutesV2", nextAll)
    return true
end

local function BuildRawMaterialKindIndex()
    local idx = {}
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    local pm = packs and packs.prof_materials and packs.prof_materials.entries
    if type(pm) == "table" then
        for i = 1, #pm do
            local r = pm[i]
            if type(r) == "table" and type(r.itemID) == "number" and type(r.kind) == "string" then
                idx[r.itemID] = string.lower(r.kind)
            end
        end
    end
    return idx
end

local function ResolveMailRouteCategory(it, rawKindIdx)
    if type(it.category) == "string" and ns.Domain.MailboxModel.ROUTE_CATEGORIES[string.lower(it.category)] then
        return string.lower(it.category)
    end
    if type(it.itemID) == "number" and rawKindIdx[it.itemID] then
        local rk = rawKindIdx[it.itemID]
        if ns.Domain.MailboxModel.ROUTE_CATEGORIES[rk] then return rk end
        if rk == "gem" then return "ore" end
        if rk == "food" then return "consumable" end
    end
    local cID, scID = it.classID, it.subClassID
    if cID == 0 then return "consumable" end
    if cID == 7 then
        if scID == 5 then return "cloth" end
        if scID == 6 then return "leather" end
        if scID == 7 then return "ore" end
        if scID == 8 then return "fish" end
        if scID == 9 then return "herb" end
        if scID == 12 then return "enchant" end
    end
    return nil
end

function MailboxModule:PlanAltMailBatches()
    local rules = ReadMailRoutes()
    local items = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.ScanBagItems) == "function")
        and ns.Api.GameAdapters.ScanBagItems() or {}
    local rawKindIdx = BuildRawMaterialKindIndex()
    local enriched = {}
    for i = 1, #items do
        local it = items[i]
        if type(it) == "table" then
            enriched[#enriched + 1] = {
                bag = it.bag,
                slot = it.slot,
                itemID = it.itemID,
                name = it.name,
                category = ResolveMailRouteCategory(it, rawKindIdx),
                count = it.stackCount or it.count or 1,
                isBound = it.isBound,
                isLocked = it.isLocked,
                isQuestItem = it.isQuestItem == true,
                inEquipSet = it.inEquipSet == true,
            }
        end
    end
    local v2Root = ns.Api.ProfileStore and ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
    local prot = (type(v2Root) == "table" and type(v2Root.protectedItems) == "table") and v2Root.protectedItems or {}
    local protCorrupted = (type(v2Root) == "table" and v2Root._protectedItemsCorrupted == true)
    local pName = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerName) == "function")
        and ns.Api.GameAdapters.GetPlayerName() or nil
    local _, curRealm, curFaction = GetCurrentMailScope()
    return ns.Domain.MailboxModel.PlanAltMailBatches(enriched, rules, {
        playerName = pName,
        protectedSet = prot,
        protectedCorrupted = protCorrupted,
        currentRealm = curRealm,
        currentFaction = curFaction,
        requireRealmMatch = true,
    })
end

local function AreSendSlotsConfirmedEmpty()
    if type(_G.GetSendMailItem) ~= "function" then
        return false
    end
    for s = 1, 12 do
        local okS, sName = pcall(_G.GetSendMailItem, s)
        if (not okS) or ns.Api.SafeAPI.IsSecret(sName) or (type(sName) == "string" and sName ~= "") then
            return false
        end
    end
    return true
end

local function NotifyLegacyV1RoutesOnce(self)
    if self._notifiedLegacyMailRoutes then return end
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then return end
    local legacy = ps:GetState("smartMailRoutesV1")
    if type(legacy) == "table" and next(legacy) ~= nil then
        self._notifiedLegacyMailRoutes = true
        ns.Api.SafeAPI.Print("[안내] v7.1.2부터 부캐 우편 규칙이 서버·진영별로 격리 저장됩니다. 기존 규칙을 `/fs mail route <분류> <캐릭터명>`으로 재등록하세요.")
    end
end

function MailboxModule:SendNextAltBatch()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 우편 자동 발송을 실행할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if type(self.ShouldYieldToPostal) == "function" and self:ShouldYieldToPostal() then
        ns.Api.SafeAPI.Print("Postal 애드온 활성 감지 - 우편 자동 발송을 양보했습니다.")
        return false, "YIELDED_POSTAL"
    end
    if self._mailSendInFlight then
        local now = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
            and ns.Api.GameAdapters.GetMonotonicTime() or 0
        if (now - (self._mailSendInFlightAt or 0)) < 5 or (not AreSendSlotsConfirmedEmpty()) then
            ns.Api.SafeAPI.Print("이전 우편 발송 처리 중입니다. 완료 후 다시 시도하세요.")
            return false, "IN_FLIGHT"
        end
        self._mailSendInFlight = false
    end
    if not self.isOpen then
        ns.Api.SafeAPI.Print("우체통을 먼저 열어 주세요.")
        return false, "MAIL_CLOSED"
    end
    local plan = self:PlanAltMailBatches()
    if plan.error == "PROTECTED_ITEMS_CORRUPTED" then
        ns.Api.SafeAPI.Print("[안전 차단] 보호 아이템 목록이 손상되어 자동 발송을 중단했습니다.")
        return false, "PROTECTED_ITEMS_CORRUPTED"
    end
    if plan.error == "PLAYER_NAME_UNKNOWN" then
        ns.Api.SafeAPI.Print("캐릭터명을 확인할 수 없어 안전상 부캐 발송을 중단했습니다.")
        return false, "PLAYER_NAME_UNKNOWN"
    end
    if #plan.batches == 0 then
        if (plan.skippedRealmMismatch or 0) > 0 then
            ns.Api.SafeAPI.Print("[안전 차단] 현재 서버·진영이 일치하지 않는 부캐 규칙이 제외되었습니다. (/fs mail route 로 재등록)")
            return false, "REALM_MISMATCH"
        end
        NotifyLegacyV1RoutesOnce(self)
        ns.Api.SafeAPI.Print("부캐 자동 발송 대상 아이템이 없습니다. (/fs mail route <분류> <캐릭터명>)")
        return false, "NO_BATCHES"
    end
    local batch = plan.batches[1]
    self._mailSendInFlight = true
    self._mailSendInFlightAt = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
        and ns.Api.GameAdapters.GetMonotonicTime() or 0
    local ok, res = ns.Api.GameAdapters.SendAltMailBatchSafe(batch)
    if ok then
        ns.Api.SafeAPI.Print("★ [부캐 발송] " .. tostring(batch.recipient) .. "에게 " .. tostring(res) .. "개 발송 요청 (남은 배치 " .. tostring(#plan.batches - 1) .. "건)")
    else
        self._mailSendInFlight = false
        if res == "SEND_TAB_REQUIRED" then
            ns.Api.SafeAPI.Print("[안전 차단] 우체통 '우편 보내기' 탭을 먼저 연 상태에서 실행하세요.")
        else
            ns.Api.SafeAPI.Print("부캐 발송 실패: " .. tostring(res))
        end
    end
    return ok, res
end

function MailboxModule:HandleRouteCommand(rest)
    local trimmed = (rest or ""):match("^%s*(.-)%s*$") or ""
    local sub, a1, a2 = trimmed:match("^(%S+)%s*(%S*)%s*(.*)$")
    sub = sub and string.lower(sub) or "list"
    a2 = (type(a2) == "string") and (a2:match("^%s*(.-)%s*$") or "") or ""
    if sub == "send" then
        return self:SendNextAltBatch()
    elseif sub == "clear" then
        if WriteMailRoutes({}) then
            ns.Api.SafeAPI.Print("현재 서버·진영의 부캐 우편 라우팅 규칙을 초기화했습니다.")
            return true
        end
        return false
    elseif sub == "list" or a1 == "" then
        local rules = ReadMailRoutes()
        local _, curRealm, curFaction = GetCurrentMailScope()
        local cnt = 0
        for k, v in pairs(rules) do
            cnt = cnt + 1
            local disp = type(v) == "table" and (tostring(v.target) .. " [" .. tostring(v.realm or curRealm) .. "]") or tostring(v)
            ns.Api.SafeAPI.Print("  · " .. tostring(k) .. " -> " .. disp)
        end
        if cnt == 0 then
            NotifyLegacyV1RoutesOnce(self)
            ns.Api.SafeAPI.Print("등록된 부캐 우편 규칙이 없습니다 (" .. tostring(curRealm or "?") .. "/" .. tostring(curFaction or "?") .. "). 예: /fs mail route herb 연금부캐")
        end
        return true
    else
        if a2 ~= "" then
            ns.Api.SafeAPI.Print("사용법 오류: 캐릭터명에 공백을 넣을 수 없습니다. 예: /fs mail route herb 연금부캐")
            return false
        end
        local cat = sub
        local target = a1
        if not ns.Domain.MailboxModel.ROUTE_CATEGORIES[cat] then
            ns.Api.SafeAPI.Print("지원 분류: herb | ore | cloth | leather | enchant | fish | consumable")
            return false
        end
        local _, curRealm, curFaction = GetCurrentMailScope()
        if type(curRealm) ~= "string" or curRealm == "" then
            ns.Api.SafeAPI.Print("[안전 차단] 현재 서버명을 확인할 수 없어 부캐 규칙을 저장하지 않았습니다.")
            return false
        end
        local targetRealmNorm = ns.Domain.MailboxModel.ExtractRealmLower(target)
        local curRealmNorm = ns.Domain.MailboxModel.NormalizeRealmOnly(curRealm)
        if targetRealmNorm and targetRealmNorm ~= curRealmNorm then
            ns.Api.SafeAPI.Print("[안전 차단] 다른 서버 캐릭터(" .. target .. ")는 부캐 자동 우편 대상으로 등록할 수 없습니다. 현재 서버(" .. tostring(curRealm) .. ") 캐릭터만 등록하세요.")
            return false, "CROSS_REALM_REJECTED"
        end
        local rules = ReadMailRoutes()
        rules[cat] = {
            target = target,
            realm = curRealm,
            faction = curFaction,
        }
        if WriteMailRoutes(rules) then
            ns.Api.SafeAPI.Print("부캐 우편 규칙 등록 [" .. tostring(curRealm) .. "/" .. tostring(curFaction) .. "]: [" .. cat .. "] -> " .. target)
            return true
        end
        return false
    end
end
