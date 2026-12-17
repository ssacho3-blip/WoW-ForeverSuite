-- Module: Features/MerchantModule.lua
-- Responsibility: Async AWAIT_GUILD repair fallback, buyback-budgeted junk sell, /fs2 protect (links), /fs2 cheap.
-- Layer: Features (PLAYER_MONEY is sole ledger writer via sign-matched FIFO attribution queue).
local _, ns = ...
ns.Features = ns.Features or {}

local ipairs = ipairs
local tostring = tostring

local MerchantModule = {
    merchantOpen = false,
    awaitingGuildRepair = nil, -- { expectedCost = number, seq = number }
    repairSeq = 0,
    lastToast = nil,
    quickStrip = nil,
    watchTicker = nil,
}
ns.Features.MerchantModule = MerchantModule

local function IsBlizzMerchantFrameHidden()
    local mf = _G.MerchantFrame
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
    if MerchantModule.watchTicker then
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.CancelTicker) == "function" then
            ns.Api.GameAdapters.CancelTicker(MerchantModule.watchTicker)
        end
        MerchantModule.watchTicker = nil
    end
end

local function SyncMerchantStripAnchor(bar)
    if not bar then return end
    local savedPos = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("merchantQuickBar")
    if type(savedPos) == "table" and type(savedPos.point) == "string" then
        return
    end
    local mf = _G.MerchantFrame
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
            local uiScale = 1.0
            if _G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function" then
                local okU, u = pcall(_G.UIParent.GetEffectiveScale, _G.UIParent)
                if okU and (not ns.Api.SafeAPI.IsSecret(u)) and type(u) == "number" and u > 0 then
                    uiScale = u
                end
            end
            local mfScale = uiScale
            if type(mf.GetEffectiveScale) == "function" then
                local okM, ms = pcall(mf.GetEffectiveScale, mf)
                if okM and (not ns.Api.SafeAPI.IsSecret(ms)) and type(ms) == "number" and ms > 0 then
                    mfScale = ms
                end
            end
            local ratio = mfScale / uiScale
            if okB and type(mb) == "number" and (not ns.Api.SafeAPI.IsSecret(mb)) and (mb * ratio) >= 38 then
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
    if MerchantModule.watchTicker then return end
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.StartTicker) == "function" then
        MerchantModule.watchTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
            if (not MerchantModule.merchantOpen) or IsBlizzMerchantFrameHidden() then
                MerchantModule:OnMerchantClosed()
            elseif MerchantModule.quickStrip then
                SyncMerchantStripAnchor(MerchantModule.quickStrip)
            end
        end)
    end
end

function MerchantModule:EnsureQuickStrip()
    if self.quickStrip then
        return self.quickStrip
    end
    local W = ns.UI and ns.UI.Widgets
    local T = ns.UI and ns.UI.Tokens
    if not (W and T and type(W.HudGlass) == "function") then
        return nil
    end
    local bar = W.HudGlass(_G.UIParent, 404, 28, "ForeverSuiteMerchantQuickBar", T.ELEVATION.L1_CARD, {
        bg = { 0.055, 0.048, 0.060, 0.90 },
        border = T.BORDER.GOLD_SOFT,
    })
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(bar, "merchantQuickBar", nil)
    end

    local sellBtn = W.MiniButton(bar, "잡템 판매", 72, 20, function()
        MerchantModule:ManualSellJunk()
    end, "재구매 안전 한도(12칸) 내 잡템 수동 판매")
    sellBtn:SetPoint("LEFT", bar, "LEFT", 6, 0)

    local repairBtn = W.MiniButton(bar, "수리", 54, 20, function()
        MerchantModule:ManualRepair()
    end, "길드/개인 수리 즉시 실행")
    repairBtn:SetPoint("LEFT", sellBtn, "RIGHT", 4, 0)

    local cheapBtn = W.MiniButton(bar, "싼템 Top5", 76, 20, function()
        MerchantModule:PrintCheapestItems()
    end, "가방 최저가 정리 추천 Top 5 출력")
    cheapBtn:SetPoint("LEFT", repairBtn, "RIGHT", 4, 0)

    local affordBtn = W.MiniButton(bar, "구매확인", 68, 20, function()
        local list = MerchantModule:GetAffordabilitySummary()
        local unAff = 0
        for i = 1, #list do
            if list[i].canAfford == false then unAff = unAff + 1 end
        end
        ns.Api.SafeAPI.Print("[상점 화폐 확인] 총 " .. tostring(#list) .. "종 중 구매 불가(골드/화폐 부족) " .. tostring(unAff) .. "종")
    end, "현재 보유 골드·화폐로 구매 불가 품목 수 요약")
    affordBtn:SetPoint("LEFT", cheapBtn, "RIGHT", 4, 0)

    local protBtn = W.MiniButton(bar, "보호 관리", 76, 20, function()
        if ns.UI and ns.UI.CommandHub then
            ns.UI.CommandHub:JumpTo("utilities", { subTab = "protect" })
        end
    end, "판매 보호 아이템 목록 관리 열기")
    protBtn:SetPoint("LEFT", affordBtn, "RIGHT", 4, 0)

    local closeBtn = W.MiniButton(bar, "×", 20, 20, function()
        MerchantModule:HideQuickStrip()
    end, "상점 퀵바 닫기", { ghost = true })
    closeBtn:SetPoint("RIGHT", bar, "RIGHT", -6, 0)

    bar._sellBtn = sellBtn
    bar._repairBtn = repairBtn
    bar._cheapBtn = cheapBtn
    bar._protBtn = protBtn
    bar._closeBtn = closeBtn
    bar:Hide()
    if type(bar.HookScript) == "function" then
        bar:HookScript("OnHide", function(self)
            -- Guard against parent-only hide (Alt+Z / cutscene hiding UIParent while bar remains shown)
            if self and type(self.IsShown) == "function" and self:IsShown() then
                return
            end
            StopWatchTicker()
        end)
    end
    if type(_G.UISpecialFrames) == "table" then
        local found = false
        for i = 1, #_G.UISpecialFrames do
            if _G.UISpecialFrames[i] == "ForeverSuiteMerchantQuickBar" then
                found = true
                break
            end
        end
        if not found then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "ForeverSuiteMerchantQuickBar"
        end
    end
    self.quickStrip = bar
    return bar
end

function MerchantModule:HideQuickStrip()
    StopWatchTicker()
    if self.quickStrip then
        self.quickStrip:Hide()
    end
end

function MerchantModule:ShowQuickStrip()
    local bar = self:EnsureQuickStrip()
    if not bar then return false end
    SyncMerchantStripAnchor(bar)
    bar:Show()
    StartWatchTicker()
    return true
end

function MerchantModule:ManualRepair()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 수동 수리를 실행할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if not self.merchantOpen then
        ns.Api.SafeAPI.Print("상점 창이 열려 있을 때만 수리할 수 있습니다.")
        return false, "MERCHANT_CLOSED"
    end
    local needsRepair, cost, canGuild, guildWithdraw, guildMoney, readable = ns.Api.GameAdapters.GetRepairInfo()
    if not readable then
        ns.Api.SafeAPI.Print("이 상인은 장비 수리를 지원하지 않습니다.")
        return false, "CANNOT_REPAIR"
    end
    if not needsRepair then
        ns.Api.SafeAPI.Print("수리가 필요한 장비가 없습니다.")
        return false, "NO_REPAIR_NEEDED"
    end
    local useGuild = ns.Api.ProfileStore:Get("merchant", "useGuildRepair")
    local money = ns.Api.SafeAPI.GetPlayerMoney()
    local decision = ns.Domain.MerchantModel.DecideRepair(
        cost, true, canGuild, useGuild, money, guildWithdraw, guildMoney
    )
    if decision == "GUILD" then
        if ns.Api.GameAdapters.RepairAll(true) then
            self.repairSeq = self.repairSeq + 1
            local seq = self.repairSeq
            local scheduled = ns.Api.GameAdapters.RunAfter(0.6, function()
                if MerchantModule.awaitingGuildRepair and MerchantModule.awaitingGuildRepair.seq == seq then
                    MerchantModule:ResolvePendingGuildRepair("timer")
                end
            end)
            if scheduled then
                self.awaitingGuildRepair = { expectedCost = cost, seq = seq }
            end
            return true, "GUILD_REQUESTED"
        end
        ns.Api.SafeAPI.Print("길드 수리 요청이 차단되었거나 실패했습니다.")
        return false, "GUILD_FAILED"
    elseif decision == "PERSONAL" then
        local attr = ns.Features.LedgerPage and ns.Features.LedgerPage:EnqueueAttribution("repair", -cost, "개인 수리") or nil
        if ns.Api.GameAdapters.RepairAll(false) then
            local msg = "개인 수리 요청 -" .. ns.Domain.LedgerModel.FormatCopper(cost)
            ns.Api.SafeAPI.Print("상점 수동 수리: " .. msg)
            return true, "PERSONAL_REQUESTED"
        elseif attr and ns.Features.LedgerPage then
            ns.Features.LedgerPage:CancelAttribution(attr)
        end
        return false, "PERSONAL_FAILED"
    elseif decision == "INSUFFICIENT_FUNDS" then
        ns.Api.SafeAPI.Print("수리 골드 부족: 필요 " .. ns.Domain.LedgerModel.FormatCopper(cost))
        return false, "INSUFFICIENT_FUNDS"
    end
    return false, decision
end

function MerchantModule:ManualSellJunk()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 잡템 판매를 실행할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if not self.merchantOpen then
        ns.Api.SafeAPI.Print("상점 창이 열려 있을 때만 잡템을 판매할 수 있습니다.")
        return false, "MERCHANT_CLOSED"
    end
    local protected = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2 and ns.Api.ProfileStore.db.v2.protectedItems
    local existingBuyback = ns.Api.GameAdapters.GetNumBuybackItems()
    if type(protected) ~= "table" or type(existingBuyback) ~= "number" then
        ns.Api.SafeAPI.Print("보호 목록 또는 재구매 상태를 읽을 수 없어 판매를 중단했습니다.")
        return false, "UNREADABLE"
    end
    local items = ns.Api.GameAdapters.ScanBagItems()
    local batch, _, residual = ns.Domain.MerchantModel.SelectJunkToSell(items, protected, 12, existingBuyback)
    if #batch == 0 then
        if residual > 0 then
            ns.Api.SafeAPI.Print("재구매 창(12칸)이 가득 차 잡템 " .. tostring(residual) .. "개 판매를 보류했습니다.")
            return false, "BUYBACK_FULL"
        end
        ns.Api.SafeAPI.Print("판매할 잡템(회색)이 없습니다.")
        return false, "NO_JUNK"
    end
    local soldCount = 0
    local soldCopper = 0
    for _, it in ipairs(batch) do
        local attr = ns.Features.LedgerPage and ns.Features.LedgerPage:EnqueueAttribution("vendorSell", it.totalPrice, "잡템 판매") or nil
        if ns.Api.GameAdapters.SellContainerItem(it.bag, it.slot) then
            soldCount = soldCount + 1
            soldCopper = soldCopper + it.totalPrice
        elseif attr and ns.Features.LedgerPage then
            ns.Features.LedgerPage:CancelAttribution(attr)
        end
    end
    if soldCount > 0 then
        local msg = "잡템 " .. tostring(soldCount) .. "개 판매 요청 (~" .. ns.Domain.LedgerModel.FormatCopper(soldCopper) .. ")"
        if residual > 0 then
            msg = msg .. " (잔여 " .. tostring(residual) .. "개)"
        end
        ns.Api.SafeAPI.Print("상점 원클릭: " .. msg)
        return true, "SOLD"
    end
    return false, "SELL_FAILED"
end

function MerchantModule:ResolvePendingGuildRepair(source)
    local pending = self.awaitingGuildRepair
    if not pending then
        return "NO_PENDING"
    end

    if not self.merchantOpen then
        self.awaitingGuildRepair = nil
        return "MERCHANT_CLOSED"
    end

    local stillNeeds, remainingCost, _, _, _, readable = ns.Api.GameAdapters.GetRepairInfo()
    if not readable then
        if source == "event" then
            return "STILL_WAITING"
        end
        self.awaitingGuildRepair = nil
        ns.Api.SafeAPI.Print("길드 수리 결과 확인 불가(API 읽기 불가) - 이중 수리 방지를 위해 중단했습니다.")
        return "UNREADABLE"
    end

    -- When readable == true (CanMerchantRepair() confirmed) and remainingCost == 0, guild repair succeeded
    -- regardless of whether GetRepairAllCost's 2nd return stays true (capability flag) or becomes false/nil.
    if remainingCost == 0 then
        self.awaitingGuildRepair = nil
        local msg = "길드 수리 완료 -" .. ns.Domain.LedgerModel.FormatCopper(pending.expectedCost)
        ns.Api.SafeAPI.Print("상점 자동화: " .. msg)
        self.lastToast = ns.UI.Widgets.Toast("길드 수리 완료", msg, "SUCCESS")
        return "GUILD_OK"
    end

    -- On durability event with cost still > 0, keep waiting! Only the timeout timer may decide failure.
    if source == "event" then
        return "STILL_WAITING"
    end

    self.awaitingGuildRepair = nil

    -- Timeout confirmed remainingCost > 0 -> fall back safely to personal repair if affordable
    if not stillNeeds or remainingCost <= 0 then
        ns.Api.SafeAPI.Print("길드 수리 미완료(상태 불일치) - 수동 수리를 확인해 주세요.")
        return "FAILED"
    end
    local curMoney = ns.Api.SafeAPI.GetPlayerMoney()
    if type(curMoney) ~= "number" then
        ns.Api.SafeAPI.Print("길드 수리 미확인 및 개인 골드 조회 불가 - 수동 확인이 필요합니다.")
        return "FAILED"
    end
    if curMoney >= remainingCost then
        local attr = ns.Features.LedgerPage and ns.Features.LedgerPage:EnqueueAttribution("repair", -remainingCost, "개인 수리(폴백)") or nil
        if ns.Api.GameAdapters.RepairAll(false) then
            local msg = "개인 수리 요청(길드 폴백) -" .. ns.Domain.LedgerModel.FormatCopper(remainingCost)
            ns.Api.SafeAPI.Print("상점 자동화: " .. msg)
            self.lastToast = ns.UI.Widgets.Toast("개인 수리 요청", msg, "INFO")
            return "PERSONAL_FALLBACK"
        elseif attr and ns.Features.LedgerPage then
            ns.Features.LedgerPage:CancelAttribution(attr)
        end
        ns.Api.SafeAPI.Print("개인 수리 폴백 요청이 차단되었거나 실패했습니다.")
    else
        ns.Api.SafeAPI.Print("길드 수리 불가 및 개인 골드 부족: 필요 " .. ns.Domain.LedgerModel.FormatCopper(remainingCost))
    end
    return "FAILED"
end

function MerchantModule:OnMerchantShow()
    self.merchantOpen = true
    self.awaitingGuildRepair = nil
    if ns.Api.SafeAPI.IsV1Loaded() then
        return false, "YIELDED_TO_V1"
    end
    self:ShowQuickStrip()
    if ns.Api.GameAdapters.IsShiftDown() then
        return false, "SHIFT_BYPASS"
    end

    local summaryParts = {}

    -- 1. Auto-repair (async AWAIT_GUILD verification: event confirms success only; 0.6s timer decides fallback)
    if ns.Api.ProfileStore:Get("merchant", "autoRepair") then
        local needsRepair, cost, canGuild, guildWithdraw, guildMoney, readable = ns.Api.GameAdapters.GetRepairInfo()
        if readable and needsRepair then
            local useGuild = ns.Api.ProfileStore:Get("merchant", "useGuildRepair")
            local money = ns.Api.SafeAPI.GetPlayerMoney()
            local decision = ns.Domain.MerchantModel.DecideRepair(
                cost, true, canGuild, useGuild, money, guildWithdraw, guildMoney
            )
            if decision == "GUILD" then
                if ns.Api.GameAdapters.RepairAll(true) then
                    self.repairSeq = self.repairSeq + 1
                    local seq = self.repairSeq
                    local scheduled = ns.Api.GameAdapters.RunAfter(0.6, function()
                        if MerchantModule.awaitingGuildRepair and MerchantModule.awaitingGuildRepair.seq == seq then
                            MerchantModule:ResolvePendingGuildRepair("timer")
                        end
                    end)
                    if scheduled then
                        self.awaitingGuildRepair = { expectedCost = cost, seq = seq }
                    else
                        ns.Api.SafeAPI.Print("길드 수리 요청 전송(타이머 불가로 자동 폴백 생략)")
                    end
                else
                    ns.Api.SafeAPI.Print("길드 수리 요청이 차단되었거나 실패했습니다.")
                end
            elseif decision == "PERSONAL" then
                local attr = ns.Features.LedgerPage and ns.Features.LedgerPage:EnqueueAttribution("repair", -cost, "개인 수리") or nil
                if ns.Api.GameAdapters.RepairAll(false) then
                    summaryParts[#summaryParts + 1] = "개인 수리 요청 -" .. ns.Domain.LedgerModel.FormatCopper(cost)
                elseif attr and ns.Features.LedgerPage then
                    ns.Features.LedgerPage:CancelAttribution(attr)
                end
            elseif decision == "INSUFFICIENT_FUNDS" then
                ns.Api.SafeAPI.Print("수리 골드 부족: 필요 " .. ns.Domain.LedgerModel.FormatCopper(cost))
            end
        end
    end

    -- 2. Buyback-budgeted junk auto-sell (fail-closed if protectedItems is corrupted/unreadable or buybackCount unreadable)
    if ns.Api.ProfileStore:Get("merchant", "autoSellJunk") then
        local v2Root = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
        local protected = v2Root and (v2Root._protectedItemsCorrupted ~= true) and v2Root.protectedItems or nil
        local existingBuyback = ns.Api.GameAdapters.GetNumBuybackItems()
        if type(protected) == "table" and type(existingBuyback) == "number" then
            local items = ns.Api.GameAdapters.ScanBagItems()
            local batch, _, residual = ns.Domain.MerchantModel.SelectJunkToSell(items, protected, 12, existingBuyback)
            local soldCount = 0
            local soldCopper = 0
            for _, it in ipairs(batch) do
                local attr = ns.Features.LedgerPage and ns.Features.LedgerPage:EnqueueAttribution("vendorSell", it.totalPrice, "잡템 판매") or nil
                if ns.Api.GameAdapters.SellContainerItem(it.bag, it.slot) then
                    soldCount = soldCount + 1
                    soldCopper = soldCopper + it.totalPrice
                elseif attr and ns.Features.LedgerPage then
                    ns.Features.LedgerPage:CancelAttribution(attr)
                end
            end
            if soldCount > 0 then
                local msg = "잡템 " .. tostring(soldCount) .. "개 요청 (~" .. ns.Domain.LedgerModel.FormatCopper(soldCopper) .. ")"
                if residual > 0 then
                    msg = msg .. " (잔여 " .. tostring(residual) .. "개)"
                end
                summaryParts[#summaryParts + 1] = msg
            elseif #batch == 0 and residual > 0 then
                ns.Api.SafeAPI.Print("재구매 창(12칸)이 가득 차 잡템 " .. tostring(residual) .. "개 자동 판매를 보류했습니다.")
            elseif #batch > 0 and soldCount == 0 then
                ns.Api.SafeAPI.Print("잡템 자동 판매 요청이 차단되었거나 실패했습니다.")
            end
        end
    end

    if #summaryParts > 0 then
        local body = table.concat(summaryParts, "  ·  ")
        ns.Api.SafeAPI.Print("상점 자동화: " .. body)
        self.lastToast = ns.UI.Widgets.Toast("상점 자동화", body, "SUCCESS")
        self.lastToastGen = self.lastToast and self.lastToast._toastGen or nil
    end
    return true, "DONE"
end

function MerchantModule:OnMerchantClosed()
    self.merchantOpen = false
    self.awaitingGuildRepair = nil
    StopWatchTicker()
    if self.quickStrip then
        self.quickStrip:Hide()
    end
    if ns.Features.LedgerPage then
        ns.Features.LedgerPage:ClearPendingAttributions()
    end
    if self.lastToastGen and ns.UI and ns.UI.Widgets and type(ns.UI.Widgets.HideToastIfGen) == "function" then
        ns.UI.Widgets.HideToastIfGen(self.lastToastGen)
    end
    self.lastToastGen = nil
end

function MerchantModule:OnInteractionHide(interactionType)
    if not self.merchantOpen then return end
    local merchantType = (_G.Enum and _G.Enum.PlayerInteractionType and _G.Enum.PlayerInteractionType.Merchant) or 5
    if (not ns.Api.SafeAPI.IsSecret(interactionType) and interactionType == merchantType) or IsBlizzMerchantFrameHidden() then
        self:OnMerchantClosed()
    end
end

function MerchantModule:ToggleProtectItem(rawArg)
    local itemID = ns.Domain.MerchantModel.ParseItemIDArg(tostring(rawArg or ""))
    if not itemID or itemID <= 0 then
        ns.Api.SafeAPI.Print("사용법: /fs protect <아이템ID 또는 아이템링크>")
        return false
    end
    if not ns.Api.ProfileStore:CanWrite() then
        ns.Api.SafeAPI.Print("읽기 전용 프로필에서는 보호 목록을 변경할 수 없습니다.")
        return false
    end
    local prot = ns.Api.ProfileStore.db.v2.protectedItems
    if prot[itemID] then
        prot[itemID] = nil
        ns.Api.SafeAPI.Print("아이템 보호 해제: #" .. tostring(itemID))
    else
        prot[itemID] = true
        ns.Api.SafeAPI.Print("아이템 판매 보호 등록: #" .. tostring(itemID))
    end
    return true
end

function MerchantModule:PrintCheapestItems()
    local protected = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2 and ns.Api.ProfileStore.db.v2.protectedItems
    if type(protected) ~= "table" then
        return {}
    end
    local items = ns.Api.GameAdapters.ScanBagItems()
    local cheapest = ns.Domain.MerchantModel.SelectCheapestItems(items, protected, 5)
    if #cheapest == 0 then
        ns.Api.SafeAPI.Print("정리 추천 가능한 저가 아이템이 없습니다.")
        return cheapest
    end
    ns.Api.SafeAPI.Print("가방 정리 추천 최저가 아이템 Top " .. tostring(#cheapest) .. ":")
    for i, it in ipairs(cheapest) do
        ns.Api.SafeAPI.Print("  " .. tostring(i) .. ". " .. it.name .. " (" .. ns.Domain.LedgerModel.FormatCopper(it.totalPrice) .. ")")
    end
    return cheapest
end

-- B2: Read-only merchant affordability summary (gold + alternate currencies, Zero-Taint, Fail-Closed).
function MerchantModule:GetAffordabilitySummary()
    local ga = ns.Api and ns.Api.GameAdapters
    if not (ga and type(ga.ScanMerchantItemsSafe) == "function") then
        return {}
    end
    local items = ga.ScanMerchantItemsSafe()
    local copper = (ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function")
        and ns.Api.SafeAPI.GetPlayerMoney() or nil
    local bagCounts = {}
    if type(ga.ScanBagItems) == "function" then
        local scanned = ga.ScanBagItems()
        for i = 1, #scanned do
            local b = scanned[i]
            if type(b) == "table" and type(b.itemID) == "number" then
                bagCounts[b.itemID] = (bagCounts[b.itemID] or 0) + (b.stackCount or b.count or 1)
            end
        end
    end
    local ownedCurrencies = (type(ga.BuildMerchantOwnedCurrencyMap) == "function")
        and ga.BuildMerchantOwnedCurrencyMap(items, bagCounts) or bagCounts
    return ns.Domain.MerchantModel.EvaluateMerchantAffordability(items, copper, ownedCurrencies)
end
