-- Module: Features/LedgerPage.lua
-- Responsibility: Gold Ledger page inside L2 /fs2 Command Hub (PLAYER_MONEY single writer, sign-matched attribution queue, MERCHANT_CLOSED expiry).
-- Layer: Features (zero raw CreateFrame; uses UI/Widgets + Domain/LedgerModel).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local tostring = tostring
local table_insert = table.insert
local table_remove = table.remove

local MAX_LEDGER_ENTRIES = 100
local MAX_VISIBLE_ROWS = 12

local LedgerPage = {
    id = "ledger",
    label = "골드 원장",
    group = "life",
    host = nil,
    summaryLbl = nil,
    gphLbl = nil,
    gphResetBtn = nil,
    scrollLbl = nil,
    scrollBar = nil,
    emptyState = nil,
    scrollOffset = 0,
    lastQuery = "",
    rowPool = {},
    visibleRows = 0,
    lastMoney = nil,
    pendingQueue = {},
    sessionIncome = 0,
    sessionExpense = 0,
    sessionCount = 0,
    gphStartedAt = nil,
    gphCoinBaseline = nil,
    gphLootCopper = 0,
    gphGatherCopper = 0,
    gphUsedAuctionPrice = false,
    gphUsedVendorFallback = false,
}
ns.Features.LedgerPage = LedgerPage

function LedgerPage:EnqueueAttribution(category, expectedDelta, note)
    local entry = {
        category = category,
        expectedDelta = expectedDelta, -- exact signed copper delta (e.g. -4200 repair, +500 sell)
        note = note,
    }
    table_insert(self.pendingQueue, entry)
    return entry
end

function LedgerPage:CancelAttribution(entry)
    if not entry then
        return
    end
    for i = #self.pendingQueue, 1, -1 do
        if self.pendingQueue[i] == entry then
            table_remove(self.pendingQueue, i)
            return
        end
    end
end

function LedgerPage:ClearPendingAttributions()
    self.pendingQueue = {}
end

local function ConsumeMatchingAttribution(queue, delta)
    for i = 1, #queue do
        if queue[i].expectedDelta == delta then
            local hit = queue[i]
            table_remove(queue, i)
            return hit.category, hit.note
        end
    end
    return nil, nil
end

-- Trade Goods (classID=7) gathering/farming material subclasses:
-- 6=Leather, 7=Metal & Stone, 8=Cooking/Meat, 9=Herb, 10=Elemental (excludes 5=Cloth mob drops)
local GATHER_TRADE_SUBCLASSES = {
    [6] = true,
    [7] = true,
    [8] = true,
    [9] = true,
    [10] = true,
}

function LedgerPage:EnsureGphStarted()
    if type(self.gphStartedAt) ~= "number" or self.gphStartedAt <= 0 then
        local now = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
            and ns.Api.GameAdapters.GetMonotonicTime() or 0
        if type(now) == "number" and now > 0 then
            self.gphStartedAt = now
        end
    end
    if self.gphCoinBaseline == nil then
        self.gphCoinBaseline = (self.sessionIncome or 0) - (self.sessionExpense or 0)
    end
    return self.gphStartedAt
end

-- v6.16.1 (F3): Track looted/gathered item market value (Auctionator priority -> Vendor fallback, never fabricated 0c)
function LedgerPage:RecordLootValuation(itemID, count, kind)
    if ns.Api.SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    self:EnsureGphStarted()
    local aucPrice = nil
    if ns.Bridges and ns.Bridges.Auctionator and type(ns.Bridges.Auctionator.GetAuctionPrice) == "function" then
        aucPrice = ns.Bridges.Auctionator:GetAuctionPrice(itemID)
    end
    local vendorPrice = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetItemSellPrice) == "function"
        and ns.Api.GameAdapters.GetItemSellPrice(itemID) or nil
    local val = ns.Domain.LedgerModel.EvaluateItemValuation(itemID, count, aucPrice, vendorPrice)
    if not val then
        return nil
    end
    if kind == "gather" then
        self.gphGatherCopper = (self.gphGatherCopper or 0) + val.copper
    else
        self.gphLootCopper = (self.gphLootCopper or 0) + val.copper
    end
    if val.source == "auctionator" then
        self.gphUsedAuctionPrice = true
    else
        self.gphUsedVendorFallback = true
    end
    if self.host and self.host:IsShown() then
        self:RefreshView()
    end
    return val
end

function LedgerPage:OnLootChatMessage(msg)
    if ns.Api.SafeAPI.IsSecret(msg) or type(msg) ~= "string" or msg == "" then
        return nil
    end
    -- Only attribute player's own loot/pushed-item lines (koKR + enUS)
    local isOwnLoot = (string.find(msg, "획득했습니다", 1, true) ~= nil)
        or (string.find(msg, "받았습니다", 1, true) ~= nil)
        or (string.find(msg, "You receive loot", 1, true) ~= nil)
        or (string.find(msg, "You receive item", 1, true) ~= nil)
    if not isOwnLoot then
        return nil
    end
    local idStr = string.match(msg, "|Hitem:(%d+):")
    local itemID = idStr and tonumber(idStr) or nil
    if not itemID or itemID <= 0 then
        return nil
    end
    local qtyStr = string.match(msg, "|h|r%s*x(%d+)") or string.match(msg, "x(%d+)%s*%.?%s*$")
    local qty = qtyStr and tonumber(qtyStr) or 1
    local eqMeta = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetItemEquipMetaSafe) == "function"
        and ns.Api.GameAdapters.GetItemEquipMetaSafe(itemID) or nil
    -- Gathering Trade Goods (Herb/Ore/Leather/Meat/Elemental) count as gather; mob Cloth/Gear counts as loot
    local isGather = (type(eqMeta) == "table" and eqMeta.classID == 7
        and (eqMeta.subclassID == nil or GATHER_TRADE_SUBCLASSES[eqMeta.subclassID] == true))
    local kind = isGather and "gather" or "loot"
    return self:RecordLootValuation(itemID, qty, kind)
end

function LedgerPage:GetLiveGphBreakdown(nowOverride)
    self:EnsureGphStarted()
    local now = (type(nowOverride) == "number") and nowOverride
        or ((ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
            and ns.Api.GameAdapters.GetMonotonicTime() or 0)
    local curNet = (self.sessionIncome or 0) - (self.sessionExpense or 0)
    local rawCoin = curNet - (self.gphCoinBaseline or 0)
    return ns.Domain.LedgerModel.ComputeGphBreakdown({
        startedAt = self.gphStartedAt,
        rawCoinCopper = rawCoin,
        lootMarketCopper = self.gphLootCopper or 0,
        gatherMarketCopper = self.gphGatherCopper or 0,
        usedAuctionPrice = self.gphUsedAuctionPrice == true,
        usedVendorFallback = self.gphUsedVendorFallback == true,
    }, now)
end

function LedgerPage:ResetGphSession(nowOverride)
    local cur = self:GetLiveGphBreakdown(nowOverride)
    if cur and ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        local prevHist = ns.Api.ProfileStore:GetState("gphHistory")
        local ts = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetEpochTimestamp) == "function")
            and ns.Api.GameAdapters.GetEpochTimestamp() or nil
        local nextHist = ns.Domain.LedgerModel.AppendGphHistory(prevHist, {
            ts = ts,
            elapsedSec = cur.elapsedSec,
            totalCopper = cur.totalCopper,
            totalGph = cur.totalGph,
            priceTag = cur.priceTag,
        }, ns.Domain.LedgerModel.MAX_GPH_SESSIONS)
        ns.Api.ProfileStore:SetState("gphHistory", nextHist)
    end
    local now = (type(nowOverride) == "number") and nowOverride
        or ((ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
            and ns.Api.GameAdapters.GetMonotonicTime() or 0)
    self.gphStartedAt = (type(now) == "number" and now > 0) and now or nil
    self.gphCoinBaseline = (self.sessionIncome or 0) - (self.sessionExpense or 0)
    self.gphLootCopper = 0
    self.gphGatherCopper = 0
    self.gphUsedAuctionPrice = false
    self.gphUsedVendorFallback = false
    if self.host and self.host:IsShown() then
        self:RefreshView()
    end
    return cur
end

function LedgerPage:RecordEntry(category, deltaCopper, note)
    if type(deltaCopper) ~= "number" or deltaCopper == 0 then
        return false
    end
    self:EnsureGphStarted()
    self.sessionCount = self.sessionCount + 1
    if deltaCopper > 0 then
        self.sessionIncome = self.sessionIncome + deltaCopper
    else
        self.sessionExpense = self.sessionExpense + (-deltaCopper)
    end
    if ns.Api.ProfileStore:CanWrite() then
        local list = ns.Api.ProfileStore.db.v2.ledger
        local ts = ns.Api.GameAdapters.GetEpochTimestamp()
        table_insert(list, {
            category = category or "other",
            delta = deltaCopper,
            note = tostring(note or category or "기타"),
            ts = (ts and ts > 0) and ts or nil,
        })
        while #list > MAX_LEDGER_ENTRIES do
            table_remove(list, 1)
        end
    end
    if self.host and self.host:IsShown() then
        self:RefreshView()
    end
    return true
end

function LedgerPage:SyncFromPlayerMoney()
    local cur = ns.Api.SafeAPI.GetPlayerMoney()
    if type(cur) ~= "number" then
        return nil
    end
    if self.lastMoney == nil then
        self.lastMoney = cur
        return 0
    end
    local delta = cur - self.lastMoney
    self.lastMoney = cur
    if delta ~= 0 then
        local cat, note = ConsumeMatchingAttribution(self.pendingQueue, delta)
        if not cat then
            local inMerchant = ns.Features.MerchantModule and ns.Features.MerchantModule.merchantOpen
            cat = inMerchant and "merchant" or "other"
            note = inMerchant and "상점 거래" or "골드 변동"
        end
        self:RecordEntry(cat, delta, note)
    end
    return delta
end

function LedgerPage:EnsureRow(idx)
    if self.rowPool[idx] then
        return self.rowPool[idx]
    end
    local row = W.ListRow(self.host, 24)
    self.rowPool[idx] = row
    return row
end

function LedgerPage:Build(parent)
    self.host = parent
    if type(parent.EnableMouseWheel) == "function" then
        parent:EnableMouseWheel(true)
        local prevWheel = type(parent.GetScript) == "function" and parent:GetScript("OnMouseWheel") or nil
        parent:SetScript("OnMouseWheel", function(f, delta)
            if type(prevWheel) == "function" then pcall(prevWheel, f, delta) end
            if not delta or delta == 0 then return end
            LedgerPage.scrollOffset = LedgerPage.scrollOffset + (delta > 0 and -3 or 3)
            LedgerPage:RefreshView()
        end)
    end

    local hdr = W.SectionHeader(parent, "세션 & 최근 100건 골드 원장")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    local card = W.Card(parent, 640, 56)
    card:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -32)
    card:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -32)
    local lbl = W.Label(card, "", "mono", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    lbl:SetPoint("TOPLEFT", card, "TOPLEFT", 12, -10)
    lbl:SetPoint("TOPRIGHT", card, "TOPRIGHT", -86, -10)
    self.summaryLbl = lbl

    local gphLbl = W.Label(card, "GPH 집계 대기 중 (10초 이상 플레이 후 자동 계산)", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    gphLbl:SetPoint("BOTTOMLEFT", card, "BOTTOMLEFT", 12, 9)
    gphLbl:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -86, 9)
    self.gphLbl = gphLbl

    local resetBtn = W.MiniButton(card, "GPH 초기화", 72, 22, function()
        LedgerPage:ResetGphSession()
        ns.Api.SafeAPI.Print("실시간 GPH 파밍 세션을 저장 후 초기화했습니다.")
    end, "현재 파밍 세션을 30회 히스토리에 기록하고 GPH 타이머를 초기화합니다")
    resetBtn:SetPoint("RIGHT", card, "RIGHT", -8, 0)
    self.gphResetBtn = resetBtn

    local sb = W.ScrollBar(parent, 320, function(newOff)
        LedgerPage.scrollOffset = newOff
        LedgerPage:RefreshView()
    end)
    sb:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -2, -98)
    sb:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -2, 24)
    self.scrollBar = sb

    local empty = W.EmptyState(parent, {
        icon = T.ICON.CUSTOM.coinGold,
        title = "기록된 골드 변동이 없습니다",
        desc = "상점 수리·잡템 판매·루팅·퀘스트 보상 등으로 골드가 변동되면 자동으로 여기에 기록됩니다.",
    })
    empty:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -98)
    empty:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 24)
    self.emptyState = empty

    local sLbl = W.Label(parent, "", "small", T.TEXT.MUTED)
    sLbl:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 4)
    self.scrollLbl = sLbl

    self:RefreshView()
end

function LedgerPage:RefreshView()
    if not self.host then
        return
    end
    for i = 1, #self.rowPool do
        self.rowPool[i]:Hide()
    end
    self.visibleRows = 0

    local rawList = (ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2 and ns.Api.ProfileStore.db.v2.ledger) or {}
    local recent = ns.Domain.LedgerModel.Summarize(rawList)
    local sessionNet = self.sessionIncome - self.sessionExpense
    if self.summaryLbl then
        self.summaryLbl:SetText(
            "세션 " .. ns.Domain.LedgerModel.FormatCopper(sessionNet) ..
            " (+" .. ns.Domain.LedgerModel.FormatCopper(self.sessionIncome) ..
            " / -" .. ns.Domain.LedgerModel.FormatCopper(self.sessionExpense) ..
            ")  |  최근 " .. tostring(recent.count) .. "건 순수익 " .. ns.Domain.LedgerModel.FormatCopper(recent.net)
        )
    end
    if self.gphLbl then
        local gph = self:GetLiveGphBreakdown()
        if gph then
            self.gphLbl:SetText(
                "시간당 수익(GPH): " .. ns.Domain.LedgerModel.FormatCopper(gph.totalGph) .. "/h"
                .. "  [현금 " .. ns.Domain.LedgerModel.FormatCopper(gph.rawCoinGph)
                .. " · 루팅 " .. ns.Domain.LedgerModel.FormatCopper(gph.lootMarketGph)
                .. " · 채집 " .. ns.Domain.LedgerModel.FormatCopper(gph.gatherMarketGph)
                .. " | " .. tostring(gph.priceTag) .. "]"
            )
            self.gphLbl:SetTextColor(T.SEMANTIC.SUCCESS[1], T.SEMANTIC.SUCCESS[2], T.SEMANTIC.SUCCESS[3], 1)
        else
            self.gphLbl:SetText("시간당 수익(GPH): 10초 이상 활동 시 자동 집계 (경매장 미설치 시 상점가 기준)")
            self.gphLbl:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
        end
    end

    local q = string.lower(tostring(self.lastQuery or ""))
    local list = {}
    for i = 1, #rawList do
        local e = rawList[i]
        if q == "" then
            list[#list + 1] = e
        else
            local hay = string.lower(tostring(e.category or "") .. " " .. tostring(e.note or ""))
            if string.find(hay, q, 1, true) then
                list[#list + 1] = e
            end
        end
    end

    if #list == 0 then
        if self.emptyState then self.emptyState:Show() end
        if self.scrollBar then self.scrollBar:SetMetrics(0, MAX_VISIBLE_ROWS, 0) end
        if self.scrollLbl then
            self.scrollLbl:SetText(q ~= "" and "검색 조건과 일치하는 원장 항목이 없습니다." or "기록된 골드 변동: 0 / 100건")
        end
        return
    end
    if self.emptyState then self.emptyState:Hide() end

    local maxOff = (#list > MAX_VISIBLE_ROWS) and (#list - MAX_VISIBLE_ROWS) or 0
    if self.scrollOffset < 0 then self.scrollOffset = 0 end
    if self.scrollOffset > maxOff then self.scrollOffset = maxOff end

    local rightMargin = (#list > MAX_VISIBLE_ROWS) and -14 or 0
    local y = 98
    local shown = 0
    local startIdx = #list - self.scrollOffset
    for i = startIdx, 1, -1 do
        local e = list[i]
        shown = shown + 1
        local row = self:EnsureRow(shown)
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", self.host, "TOPLEFT", 0, -y)
        row:SetPoint("TOPRIGHT", self.host, "TOPRIGHT", rightMargin, -y)
        row._left:SetText("[" .. tostring(e.category) .. "] " .. tostring(e.note))
        local col = (e.delta >= 0) and T.SEMANTIC.SUCCESS or T.SEMANTIC.DANGER
        row._right:SetText((e.delta >= 0 and "+" or "") .. ns.Domain.LedgerModel.FormatCopper(e.delta))
        row._right:SetTextColor(col[1], col[2], col[3], 1)
        row:SetRowStyle(nil, col, 0, 2, T.BORDER.SUBTLE, 8)
        row:Show()
        y = y + 26
        if shown >= MAX_VISIBLE_ROWS then
            break
        end
    end
    self.visibleRows = shown
    if self.scrollBar then
        self.scrollBar:SetMetrics(self.scrollOffset, MAX_VISIBLE_ROWS, #list)
    end
    if self.scrollLbl then
        if #list > MAX_VISIBLE_ROWS then
            local fromN = self.scrollOffset + 1
            local toN = self.scrollOffset + shown
            self.scrollLbl:SetText("스크롤: 최근 " .. tostring(fromN) .. "-" .. tostring(toN) .. " / " .. tostring(#list) .. "건")
        else
            self.scrollLbl:SetText("기록된 골드 변동: " .. tostring(#list) .. " / 100건")
        end
    end
end

function LedgerPage:OnShow()
    self.lastQuery = ""
    self:RefreshView()
end

function LedgerPage:OnSearch(query)
    self.lastQuery = query or ""
    self.scrollOffset = 0
    self:RefreshView()
end
