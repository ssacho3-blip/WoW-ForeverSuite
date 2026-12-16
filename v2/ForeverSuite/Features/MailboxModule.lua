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

-- A2: Smart Alt Mail Auto-Router (WOWEngine benchmark; 1 batch per hardware click, strictly Fail-Closed).
local function ReadMailRoutes()
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then return {} end
    local raw = ps:GetState("smartMailRoutesV1")
    local copy = {}
    if type(raw) == "table" then
        for k, v in pairs(raw) do
            if type(k) == "string" and type(v) == "string" and v ~= "" then
                copy[k] = v
            end
        end
    end
    return copy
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
    local prot = ns.Api.ProfileStore and ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
        and ns.Api.ProfileStore.db.v2.protectedItems or {}
    local pName = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerName) == "function")
        and ns.Api.GameAdapters.GetPlayerName() or nil
    return ns.Domain.MailboxModel.PlanAltMailBatches(enriched, rules, {
        playerName = pName,
        protectedSet = prot,
    })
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
        if (now - (self._mailSendInFlightAt or 0)) < 5 then
            ns.Api.SafeAPI.Print("이전 우편 발송 처리 중입니다. 잠시 후 다시 시도하세요.")
            return false, "IN_FLIGHT"
        end
        self._mailSendInFlight = false
    end
    if not self.isOpen then
        ns.Api.SafeAPI.Print("우체통을 먼저 열어 주세요.")
        return false, "MAIL_CLOSED"
    end
    local plan = self:PlanAltMailBatches()
    if plan.error == "PLAYER_NAME_UNKNOWN" then
        ns.Api.SafeAPI.Print("캐릭터명을 확인할 수 없어 안전상 부캐 발송을 중단했습니다.")
        return false, "PLAYER_NAME_UNKNOWN"
    end
    if #plan.batches == 0 then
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
    local sub, a1, a2 = (rest or ""):match("^(%S+)%s*(%S*)%s*(.*)$")
    sub = sub and string.lower(sub) or "list"
    if sub == "send" then
        return self:SendNextAltBatch()
    elseif sub == "clear" then
        if ns.Api.ProfileStore:CanWrite() then
            ns.Api.ProfileStore:SetState("smartMailRoutesV1", {})
            ns.Api.SafeAPI.Print("부캐 우편 라우팅 규칙을 초기화했습니다.")
            return true
        end
        return false
    elseif sub == "list" or a1 == "" then
        local rules = ReadMailRoutes()
        local cnt = 0
        for k, v in pairs(rules) do
            cnt = cnt + 1
            ns.Api.SafeAPI.Print("  · " .. tostring(k) .. " -> " .. tostring(v))
        end
        if cnt == 0 then
            ns.Api.SafeAPI.Print("등록된 부캐 우편 규칙이 없습니다. 예: /fs mail route herb 연금부캐")
        end
        return true
    else
        local cat = sub
        local target = a1
        if not ns.Domain.MailboxModel.ROUTE_CATEGORIES[cat] then
            ns.Api.SafeAPI.Print("지원 분류: herb | ore | cloth | leather | enchant | fish | consumable")
            return false
        end
        local rules = ReadMailRoutes()
        rules[cat] = target
        if ns.Api.ProfileStore:CanWrite() then
            ns.Api.ProfileStore:SetState("smartMailRoutesV1", rules)
            ns.Api.SafeAPI.Print("부캐 우편 규칙 등록: [" .. cat .. "] -> " .. target)
            return true
        end
        return false
    end
end
