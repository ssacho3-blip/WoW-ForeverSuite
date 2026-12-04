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
    if type(_G.GetInboxHeaderInfo) ~= "function" then
        return true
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
    local liveMoney = (not ns.Api.SafeAPI.IsSecret(money) and type(money) == "number") and money or 0
    local liveItems = (not ns.Api.SafeAPI.IsSecret(hasItem) and type(hasItem) == "number") and hasItem or 0
    return (liveMoney > 0 or liveItems > 0)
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
    local takenMoney = 0
    local takenMails = 0
    local skippedChanged = 0
    -- Iterate in reverse order so inbox index shifts do not skip entries; re-verify each slot before looting (FS-SEC-12)
    local okLoop = pcall(function()
        for idx = #summary.lootableIndices, 1, -1 do
            local entry = summary.lootableIndices[idx]
            if VerifyMailSlotStillSafe(entry) then
                local tookAny = false
                if entry.money > 0 and type(_G.TakeInboxMoney) == "function" then
                    local okM = pcall(_G.TakeInboxMoney, entry.index)
                    if okM then
                        takenMoney = takenMoney + entry.money
                        tookAny = true
                    end
                end
                if entry.hasItem > 0 and type(_G.AutoLootMailItem) == "function" then
                    local okI = pcall(_G.AutoLootMailItem, entry.index)
                    if okI then tookAny = true end
                elseif entry.hasItem > 0 and type(_G.TakeInboxItem) == "function" then
                    for att = 1, entry.hasItem do
                        local okA = pcall(_G.TakeInboxItem, entry.index, att)
                        if okA then tookAny = true end
                    end
                end
                if tookAny then
                    takenMails = takenMails + 1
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
    local moneyTxt = (takenMoney > 0 and ns.Domain.LedgerModel)
        and (" · 골드 " .. ns.Domain.LedgerModel.FormatCopper(takenMoney)) or ""
    local codTxt = (summary.codCount > 0) and (" · COD " .. tostring(summary.codCount) .. "건 안전 제외") or ""
    ns.Api.SafeAPI.Print("[우편 안전 수령] " .. tostring(takenMails) .. "건 처리" .. moneyTxt .. codTxt)
    self:Refresh()
    return true, { takenMails = takenMails, takenMoney = takenMoney, skippedCod = summary.codCount, skippedChanged = skippedChanged }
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
    StopWatchTicker()
    if self.bar then
        self.bar:Hide()
    end
end

function MailboxModule:OnInteractionHide(interactionType)
    if not self.isOpen then return end
    local mailType = (_G.Enum and _G.Enum.PlayerInteractionType and _G.Enum.PlayerInteractionType.MailInfo) or 17
    if (not ns.Api.SafeAPI.IsSecret(interactionType) and interactionType == mailType) or IsBlizzMailFrameHidden() then
        self:OnMailClosed()
    end
end
