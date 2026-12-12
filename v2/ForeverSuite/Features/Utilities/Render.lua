-- Module: Features/Utilities/Render.lua
-- Responsibility: Strangler Fig slice (Render) attached to ns.Features.UtilitiesPage.
-- Layer: Features
local _, ns = ...
local W = ns.UI.Widgets
local T = ns.UI.Tokens
local UtilitiesPage = ns.Features.UtilitiesPage
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local type = type
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local VISIBLE_ROWS = 10

function UtilitiesPage:SelectSubTab(sub)
    if sub == "stats" then sub = "character" end
    self.activeSub = sub
    self.scrollOffset = 0
    if self.subBar and type(self.subBar.SetValue) == "function" then
        self.subBar:SetValue(sub, true)
    end
    self:Render(self.lastQuery)
end

function UtilitiesPage:EnsureRow(idx)
    if self.rowPool[idx] then
        return self.rowPool[idx]
    end
    local row = W.IconRow(self.host, 32, function(btn, mouseBtn)
        if mouseBtn == "RightButton" and type(btn._onRightClick) == "function" then
            btn._onRightClick()
            return
        end
        if type(btn._onActivate) == "function" then
            btn._onActivate()
        end
    end)
    self.rowPool[idx] = row
    return row
end

function UtilitiesPage:SyncSubPanels()
    for k, panel in pairs(self.subPanels) do
        if k == self.activeSub then
            panel:Show()
        else
            panel:Hide()
        end
    end
    if self.activeSub == "gdkp" and self.gdkpMeta then
        local split = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
        self.gdkpMeta.memLbl:SetText(tostring(self.gdkpMembers) .. "명")
        self.gdkpMeta.cutLbl:SetText("진행 " .. tostring(self.gdkpCutPct) .. "%")
        if split then
            self.gdkpMeta.potLbl:SetText(
                "총액 " .. ns.Domain.LedgerModel.FormatCopper(split.totalPot)
                .. "  |  1인당 " .. ns.Domain.LedgerModel.FormatCopper(split.perMember)
            )
        end
        if self.activeAuction and self.activeAuction.status == "OPEN" then
            local auc = self.activeAuction
            local bidTxt = auc.highBidder
                and (auc.highBidder .. " · " .. ns.Domain.LedgerModel.FormatCopper(auc.highBidCopper))
                or ("시작가 " .. ns.Domain.LedgerModel.FormatCopper(auc.startCopper))
            self.gdkpMeta.bannerLbl:SetText("★ 경매중: " .. tostring(auc.item) .. "  (" .. bidTxt .. ")")
            self.gdkpMeta.banner:Show()
        else
            self.gdkpMeta.banner:Hide()
        end
    elseif self.gdkpMeta and self.gdkpMeta.banner then
        self.gdkpMeta.banner:Hide()
    end
end

function UtilitiesPage:Render(query)
    if not self.host then return end
    self.lastQuery = query or ""
    self:SyncSubPanels()

    local lines = {}
    local summary = ""
    local q = string.lower(tostring(self.lastQuery))
    local emptyTitle, emptyDesc = "표시할 항목이 없습니다", ""

    if self.activeSub == "chat" then
        local hist = (ns.Features.ChatToolsModule and ns.Features.ChatToolsModule.history) or {}
        for i = #hist, 1, -1 do
            local h = hist[i]
            local left = "[" .. h.channel .. "] " .. h.sender .. ": " .. h.text
            local hasUrl = #(h.urls or {}) > 0
            local right = hasUrl and "URL 복사 ↗" or (h.matchedKeyword and ("★ " .. h.matchedKeyword) or "")
            if q == "" or string.find(string.lower(left), q, 1, true) then
                lines[#lines + 1] = {
                    title = left,
                    right = right,
                    color = h.matchedKeyword and T.SEMANTIC.WARN or T.TEXT.PRIMARY,
                    rightCol = hasUrl and T.TEXT.GOLD or T.SEMANTIC.WARN,
                    icon = hasUrl and "Interface\\Icons\\INV_Misc_Note_01" or T.ICON.CUSTOM.chat,
                    glyph = hasUrl and "↗" or "말",
                    onClick = hasUrl and function()
                        W.CopyPasteModal():OpenExport(
                            "채팅 URL 복사",
                            "채팅에서 감지된 링크입니다. Ctrl+C (Cmd+C) 로 복사하세요.",
                            tostring(h.urls[1])
                        )
                    end or nil,
                }
            end
        end
        local kw = ns.Api.ProfileStore:GetState("chatAlertKeywords") or "미설정"
        summary = "최근 채팅 " .. tostring(#hist) .. "/100건 · 현재 알림 키워드: " .. tostring(kw)
        emptyTitle = "수집된 채팅 내역이 없습니다"
        emptyDesc = "위 입력창에 알림 키워드를 쉼표(,)로 등록하면 해당 단어가 채팅에 뜰 때 토스트로 알려줍니다."

    elseif self.activeSub == "alts" then
        self:RecordCurrentCharacter()
        local store = ns.Api.ProfileStore:GetState("altLedger") or {}
        local sum = ns.Domain.AltInventoryModel.Summarize(store, q)
        local nowSec = ns.Api.GameAdapters.GetEpochTimestamp()
        for _, r in ipairs(sum.rows) do
            local lvTxt = (type(r.level) == "number") and ("Lv." .. tostring(r.level)) or "Lv.-"
            local clsTxt = (type(r.class) == "string" and r.class ~= "") and r.class or "-"
            local goldTxt = (type(r.gold) == "number") and ns.Domain.LedgerModel.FormatCopper(r.gold) or "-"
            local subParts = { tostring(r.zone or "") }
            local restEst = ns.Domain.AltInventoryModel.EstimateCurrentRestedPct(r, nowSec)
            if type(restEst) == "number" then
                subParts[#subParts + 1] = "휴식 " .. tostring(restEst) .. "%"
            elseif type(r.level) == "number" and r.level >= 60 then
                subParts[#subParts + 1] = "만렙"
            end
            if r.hasNewMail == true then
                subParts[#subParts + 1] = "새 우편"
            end
            if type(r.bagFree) == "number" then
                subParts[#subParts + 1] = "가방여유 " .. tostring(r.bagFree)
            end
            local hay = string.lower(tostring(r.name or "") .. " " .. clsTxt .. " " .. tostring(r.zone or ""))
            if q == "" or string.find(hay, q, 1, true) then
                lines[#lines + 1] = {
                    title = r.name .. " (" .. lvTxt .. " " .. clsTxt .. ")",
                    subtitle = table.concat(subParts, " · "),
                    right = goldTxt,
                    color = (r.class and T.CLASS_COLORS[r.class]) or T.TEXT.PRIMARY,
                    rightCol = T.TEXT.GOLD,
                    icon = r.class and T.ICON.CLASS_TEX[r.class] or nil,
                    borderCol = (r.class and T.CLASS_COLORS[r.class]) or T.BORDER.HAIRLINE,
                }
            end
        end
        summary = "등록 캐릭터 " .. tostring(sum.charCount) .. "명 · 통합 골드 합계 " .. ns.Domain.LedgerModel.FormatCopper(sum.totalGold)
        emptyTitle = "기록된 부캐릭터가 없습니다"
        emptyDesc = "각 캐릭터로 한 번씩 접속하면 렐름 내 레벨·휴식경험치·우편·골드가 자동으로 통합됩니다."

    elseif self.activeSub == "gdkp" then
        local split = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
        for i = #self.gdkpSales, 1, -1 do
            local s = self.gdkpSales[i]
            local hay = string.lower(tostring(s.item or "") .. " " .. tostring(s.buyer or ""))
            if q == "" or string.find(hay, q, 1, true) then
                local capturedSale = s
                lines[#lines + 1] = {
                    title = (s.paid and "[V입금] " or "[미수] ") .. tostring(s.item or ""),
                    subtitle = "낙찰자: " .. tostring(s.buyer or "미상") .. " (클릭하여 입금 토글 · 거래 시 자동 체크)",
                    right = ns.Domain.LedgerModel.FormatCopper(s.copper),
                    color = s.paid and T.SEMANTIC.SUCCESS or T.TEXT.GOLD,
                    rightCol = s.paid and T.SEMANTIC.SUCCESS or T.SEMANTIC.WARN,
                    icon = T.ICON.CUSTOM.coinPot,
                    borderCol = s.paid and T.SEMANTIC.SUCCESS or T.BORDER.GOLD_SOFT,
                    onClick = function()
                        capturedSale.paid = not capturedSale.paid
                        UtilitiesPage:SaveGdkp()
                        UtilitiesPage:Render(UtilitiesPage.lastQuery)
                    end,
                }
            end
        end
        local paidMemCount = 0
        for mName, pRec in pairs(self.gdkpPayouts or {}) do
            if type(pRec) == "table" and pRec.paid then
                paidMemCount = paidMemCount + 1
                lines[#lines + 1] = {
                    title = "[V분배] " .. tostring(mName),
                    subtitle = "분배금 지급 완료",
                    right = ns.Domain.LedgerModel.FormatCopper(pRec.copper or 0),
                    color = T.SEMANTIC.SUCCESS,
                    rightCol = T.SEMANTIC.SUCCESS,
                    glyph = "V",
                }
            end
        end
        for _, ar in ipairs(self.lootArchive or {}) do
            lines[#lines + 1] = {
                title = "[아카이브] " .. tostring(ar.label or "골팟 기록"),
                subtitle = tostring(ar.saleCount or 0) .. "건 · " .. tostring(ar.memberCount or 1) .. "인 분배",
                right = ns.Domain.LedgerModel.FormatCopper(ar.totalPot or 0),
                color = T.TEXT.SECONDARY,
                rightCol = T.TEXT.GOLD,
                glyph = "▣",
            }
        end
        if split then
            summary = "총액 " .. ns.Domain.LedgerModel.FormatCopper(split.totalPot)
                .. " · " .. tostring(split.memberCount) .. "명 1인당 " .. ns.Domain.LedgerModel.FormatCopper(split.perMember)
                .. " (진행 " .. tostring(split.organizerCutPct) .. "%, 잔여 " .. ns.Domain.LedgerModel.FormatCopper(split.remainder) .. ")"
        end
        emptyTitle = "등록된 골드팟 낙찰 내역이 없습니다"
        emptyDesc = "위 입력창에 아이템명과 시작골드를 입력해 경매를 시작하거나 수동 등록하세요."

    elseif self.activeSub == "character" then
        local pts = ns.Api.GameAdapters.GetUnspentTalentPoints()
        local stats = ns.Api.GameAdapters.GetExtendedCharacterStats()
        for _, sl in ipairs(ns.Domain.PowerQoLModel.FormatExtendedStatsLines(stats)) do
            local hay = string.lower(tostring(sl.left or "") .. " " .. tostring(sl.right or ""))
            if q == "" or string.find(hay, q, 1, true) then
                lines[#lines + 1] = {
                    title = sl.left,
                    right = sl.right,
                    color = T.TEXT.GOLD,
                    rightCol = T.TEXT.PRIMARY,
                    glyph = "★",
                    borderCol = T.BORDER.GOLD_SOFT,
                }
            end
        end
        local assist = ns.Features and ns.Features.CharacterAssistModule
        local learnable, st = {}, "UNAVAILABLE"
        if assist and type(assist.GetLearnableSpells) == "function" then
            learnable, st = assist:GetLearnableSpells()
        end
        if st == "OK" then
            for _, sp in ipairs(learnable) do
                if q == "" or string.find(string.lower(tostring(sp.name or "")), q, 1, true) then
                    lines[#lines + 1] = {
                        title = tostring(sp.name) .. " (Lv." .. tostring(sp.level) .. ")",
                        right = (sp.cost and sp.cost > 0) and ns.Domain.LedgerModel.FormatCopper(sp.cost) or "상급자 확인",
                        color = T.TEXT.PRIMARY,
                        icon = sp.spellID and ns.Api.GameAdapters.GetSpellIconSafe(sp.spellID) or "Interface\\Icons\\INV_Misc_Book_07",
                    }
                end
            end
        end
        summary = "미사용 특성: " .. (pts ~= nil and (tostring(pts) .. "점") or "확인 불가")
            .. " · 습득 가능 스킬: " .. (st == "OK" and (tostring(#learnable) .. "개") or tostring(st))

    elseif self.activeSub == "trade" then
        local tlog = (ns.Features.TradeLogModule and ns.Features.TradeLogModule.log) or {}
        for _, r in ipairs(tlog) do
            local itemNote = (r.givenItems ~= "" or r.receivedItems ~= "")
                and ("[" .. tostring(r.givenItems) .. " <-> " .. tostring(r.receivedItems) .. "]")
                or "골드 거래"
            local hay = string.lower(tostring(r.partner or "") .. " " .. itemNote)
            if q == "" or string.find(hay, q, 1, true) then
                lines[#lines + 1] = {
                    title = tostring(r.partner),
                    subtitle = itemNote,
                    right = "-" .. ns.Domain.LedgerModel.FormatCopper(r.givenCopper) .. " / +" .. ns.Domain.LedgerModel.FormatCopper(r.receivedCopper),
                    color = T.TEXT.PRIMARY,
                    rightCol = T.TEXT.GOLD,
                    icon = T.ICON.CUSTOM.trade,
                }
            end
        end
        local farm = ns.Features.TradeLogModule and ns.Features.TradeLogModule:GetFarmSummary()
        local gphTxt = (farm and farm.gph) and (ns.Domain.LedgerModel.FormatCopper(farm.gph) .. "/h") or "측정 대기"
        if farm and farm.lootValueCopper and farm.lootValueCopper > 0 and farm.totalGph then
            gphTxt = ns.Domain.LedgerModel.FormatCopper(farm.totalGph) .. "/h (순골드 " .. ns.Domain.LedgerModel.FormatCopper(farm.gph or 0) .. "/h · 경매품 " .. ns.Domain.LedgerModel.FormatCopper(farm.lootValueCopper) .. ")"
        end
        summary = "거래 기록 " .. tostring(#tlog) .. "/50건 · 현재 파밍 시급(GPH): " .. gphTxt
        emptyTitle = "완료된 거래 기록이 없습니다"
        emptyDesc = "플레이어와 거래를 완료하면 상대방·아이템·골드가 자동으로 여기에 기록됩니다."

    elseif self.activeSub == "bookmarks" then
        for idx, b in ipairs(self.bookmarks) do
            if q == "" or string.find(string.lower(tostring(b.label or "")), q, 1, true) then
                local capturedIdx = idx
                lines[#lines + 1] = {
                    title = "#" .. tostring(idx) .. " " .. tostring(b.label),
                    subtitle = "좌클릭: /way 길안내  ·  우클릭: 삭제",
                    right = ns.Domain.WorldMapModel.FormatCoordPair(b.x, b.y) .. " · /way",
                    color = T.TEXT.GOLD,
                    rightCol = T.SEMANTIC.INFO,
                    icon = "Interface\\Icons\\INV_Misc_Map_01",
                    borderCol = T.BORDER.GOLD_SOFT,
                    onClick = function()
                        if ns.Features.NavigationHud then
                            ns.Features.NavigationHud:SetTarget(b.mapID, b.x, b.y, b.label)
                        end
                        ns.Api.SafeAPI.Print("즐겨찾기 안내: " .. tostring(b.label))
                    end,
                    onRightClick = function()
                        UtilitiesPage:HandleFavCommand("del " .. tostring(capturedIdx))
                    end,
                }
            end
        end
        summary = "즐겨찾기 " .. tostring(#self.bookmarks) .. "/30개 (좌클릭 길안내 · 우클릭 삭제)"
        emptyTitle = "저장된 위치 북마크가 없습니다"
        emptyDesc = "위 입력창에 장소 이름을 입력하고 [현재 위치 저장]을 눌러 나만의 웨이포인트를 저장하세요."

    elseif self.activeSub == "protect" then
        local prot = ns.Api.ProfileStore and ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
            and ns.Api.ProfileStore.db.v2.protectedItems or {}
        local ids = {}
        for id, flag in pairs(prot) do
            if flag == true and type(id) == "number" and id > 0 then
                ids[#ids + 1] = id
            end
        end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local capturedId = id
            local link = ns.Api.GameAdapters.GetItemLinkSafe(id)
            local label = (type(link) == "string" and link ~= "") and link or ("보호 아이템 #" .. tostring(id))
            local hay = string.lower(label .. " " .. tostring(id))
            if q == "" or string.find(hay, q, 1, true) then
                lines[#lines + 1] = {
                    title = label,
                    subtitle = "아이템 ID #" .. tostring(id) .. " · 상점 잡템 자동 판매에서 제외됨",
                    right = "우클릭 해제",
                    color = T.TEXT.GOLD,
                    rightCol = T.SEMANTIC.DANGER,
                    icon = ns.Api.GameAdapters.GetItemIconSafe(id) or "Interface\\Icons\\INV_Misc_Bag_08",
                    borderCol = T.BORDER.GOLD_SOFT,
                    onRightClick = function()
                        if ns.Features.MerchantModule then
                            ns.Features.MerchantModule:ToggleProtectItem(tostring(capturedId))
                            UtilitiesPage:Render(UtilitiesPage.lastQuery)
                        end
                    end,
                }
            end
        end
        summary = "판매 보호 아이템 " .. tostring(#ids) .. "개 (우클릭 또는 /fs protect <ID> 로 해제)"
        emptyTitle = "등록된 판매 보호 아이템이 없습니다"
        emptyDesc = "위 입력창에 아이템 ID 또는 아이템 링크를 입력해 상점 자동 판매에서 제외할 아이템을 보호하세요."
    end

    -- Top offset depends on active subpanel height
    local listTopY = (self.activeSub == "gdkp") and ((self.activeAuction and self.activeAuction.status == "OPEN") and 190 or 154) or 106
    local rowH = 34
    local maxRows = (self.activeSub == "gdkp") and ((self.activeAuction and self.activeAuction.status == "OPEN") and 8 or 9) or VISIBLE_ROWS
    local total = #lines
    local maxOff = math_max(0, total - maxRows)
    self.scrollOffset = math_max(0, math_min(maxOff, self.scrollOffset))

    for i = 1, #self.rowPool do
        self.rowPool[i]:Hide()
    end

    if total == 0 then
        if self.emptyState then
            self.emptyState:ClearAllPoints()
            self.emptyState:SetPoint("TOPLEFT", self.host, "TOPLEFT", 0, -listTopY)
            self.emptyState:SetPoint("BOTTOMRIGHT", self.host, "BOTTOMRIGHT", 0, 26)
            self.emptyState:SetMessage(emptyTitle, emptyDesc)
            self.emptyState:Show()
        end
        if self.scrollBar then self.scrollBar:SetMetrics(0, maxRows, 0) end
    else
        if self.emptyState then self.emptyState:Hide() end
        local rightMargin = (total > maxRows) and -14 or 0
        for i = 1, maxRows do
            local item = lines[self.scrollOffset + i]
            local row = self:EnsureRow(i)
            if item then
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", self.host, "TOPLEFT", 0, -(listTopY + (i - 1) * rowH))
                row:SetPoint("TOPRIGHT", self.host, "TOPRIGHT", rightMargin, -(listTopY + (i - 1) * rowH))
                row:SetData({
                    icon = item.icon,
                    fallbackGlyph = item.glyph,
                    borderCol = item.borderCol,
                    title = item.title,
                    subtitle = item.subtitle,
                    titleCol = item.color,
                    rightText = item.right,
                    rightCol = item.rightCol or T.TEXT.SECONDARY,
                    sepCol = T.BORDER.SUBTLE,
                })
                row._onActivate = item.onClick
                row._onRightClick = item.onRightClick
                row:Show()
            else
                row:Hide()
            end
        end
        if self.scrollBar then
            self.scrollBar:ClearAllPoints()
            self.scrollBar:SetPoint("TOPRIGHT", self.host, "TOPRIGHT", -2, -listTopY)
            self.scrollBar:SetPoint("BOTTOMRIGHT", self.host, "BOTTOMRIGHT", -2, 26)
            self.scrollBar:SetMetrics(self.scrollOffset, maxRows, total)
        end
    end

    if self.summaryLbl then
        self.summaryLbl:SetText(summary)
    end
end
