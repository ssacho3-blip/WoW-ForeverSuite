-- Module: Features/BiSBrowserPage.lua
-- Responsibility: ForeverSuite v3.0 2-Pane BiS & Live 1:1 Equipped Gear Comparison Browser
--                 (unified W.FlowPillGroup fixing dual-PillBar highlight bug, W.IconRow w/ real built-in icons,
--                  W.ScrollBar, and Right 2-Pane Comparison Card: Equipped vs Selected BiS + Chat Link CTA).
-- Layer: Features (uses UI/Widgets + CompositeWidgets + Domain/BiSBrowserModel + Api/SafeAPI/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local type = type
local math_max = math.max
local math_min = math.min

local VISIBLE_ROWS = 12

local BiSBrowserPage = {
    id = "bis",
    label = "BiS · 비교",
    group = "combat",
    host = nil,
    slotFilter = "all",
    sourceFilter = "all",
    selectedSpecId = nil,
    selectedSpecRole = nil,
    upgradeOnly = false,
    classOnly = true,
    levelOnly = true,
    scrollOffset = 0,
    lastQuery = "",
    slotPillGroup = nil,
    specPillBar = nil,
    sourcePillBar = nil,
    classToggle = nil,
    levelToggle = nil,
    upgradeToggle = nil,
    rows = {},
    virtualList = nil,
    scrollBar = nil,
    emptyState = nil,
    selectedRec = nil,
    detailPanel = nil,
    equippedIcon = nil,
    equippedNameLbl = nil,
    equippedSubLbl = nil,
    linkBtn = nil,
    dungeonBtn = nil,
    ahShopBtn = nil,
    matchedDungeonQuery = nil,
    statusLbl = nil,
}
ns.Features.BiSBrowserPage = BiSBrowserPage

local function QualityColor(q)
    return (type(q) == "number" and T.QUALITY[q]) or T.TEXT.PRIMARY
end

local function ToneColor(tone)
    if tone == "SUCCESS" then return T.SEMANTIC.SUCCESS end
    if tone == "GOLD" then return T.TEXT.GOLD end
    if tone == "DANGER" then return T.SEMANTIC.DANGER end
    if tone == "SECONDARY" then return T.TEXT.SECONDARY end
    return T.TEXT.MUTED
end

local function FormatCopperSafe(copper)
    if type(copper) ~= "number" or copper <= 0 then return nil end
    if ns.Domain and ns.Domain.LedgerModel and type(ns.Domain.LedgerModel.FormatCopper) == "function" then
        return ns.Domain.LedgerModel.FormatCopper(copper)
    end
    return tostring(copper) .. "c"
end

local function BuildRowPresentation(rec)
    local it = rec.item
    local sm = rec.sourceMeta or ns.Domain.BiSBrowserModel.ClassifySourceAndAuction(it, nil, nil)
    local dispName = ns.Api.GameAdapters.ResolveItemDisplayName(it.itemID, it.title)
    local titleStr = tostring(sm.sourceTag or "") .. " " .. tostring(dispName)

    local slotTag = tostring(it.slot or "장비")
    if type(rec.levelBadge) == "string" and rec.levelBadge ~= "" then
        slotTag = slotTag .. "·" .. rec.levelBadge
    elseif type(it.reqLevel) == "number" and it.reqLevel > 0 then
        slotTag = slotTag .. "·Lv" .. tostring(it.reqLevel)
    elseif type(it.itemLevel) == "number" and it.itemLevel > 0 then
        slotTag = slotTag .. "·i" .. tostring(it.itemLevel)
    end

    local ahStr
    if sm.ahStatus == "YES" then
        local pTxt = FormatCopperSafe(sm.ahPrice)
        ahStr = pTxt and ("★경매 O(" .. pTxt .. ")") or "★경매 O"
    elseif sm.ahStatus == "NO" then
        ahStr = "경매 X"
    else
        ahStr = "경매 ?"
    end

    local subParts = { "[" .. slotTag .. "]", ahStr }
    if type(sm.cleanAcq) == "string" and sm.cleanAcq ~= "" then
        subParts[#subParts + 1] = sm.cleanAcq
    end
    return titleStr, table.concat(subParts, " · "), sm
end

local function ShowBiSTooltip(btn)
    local rec = btn and btn._rec
    if type(rec) ~= "table" or not (_G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function") then return end
    local it = rec.item
    local sm = rec.sourceMeta or ns.Domain.BiSBrowserModel.ClassifySourceAndAuction(it, nil, nil)
    pcall(function()
        _G.GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        _G.GameTooltip:ClearLines()
        if type(it.itemID) == "number" and it.itemID > 0 and type(_G.GameTooltip.SetHyperlink) == "function" then
            pcall(_G.GameTooltip.SetHyperlink, _G.GameTooltip, "item:" .. tostring(it.itemID))
        end
        local col = QualityColor(it.quality)
        _G.GameTooltip:AddLine(tostring(sm.sourceTag) .. " " .. tostring(it.title), col[1], col[2], col[3])
        local ahCol = (sm.ahStatus == "YES") and T.SEMANTIC.SUCCESS or ((sm.ahStatus == "NO") and T.SEMANTIC.DANGER or T.TEXT.MUTED)
        local priceSuffix = FormatCopperSafe(sm.ahPrice)
        _G.GameTooltip:AddLine("경매장: " .. tostring(sm.ahDetail) .. (priceSuffix and (" (" .. priceSuffix .. ")") or ""), ahCol[1], ahCol[2], ahCol[3])
        if rec.equippedIlvl then
            _G.GameTooltip:AddLine("착용 장비 비교: 내 iLvl " .. tostring(rec.equippedIlvl) .. " → " .. tostring(rec.badge), T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
        end
        if type(it.note) == "string" and it.note ~= "" then
            _G.GameTooltip:AddLine("능력치: " .. it.note, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], true)
        end
        if type(sm.cleanAcq) == "string" and sm.cleanAcq ~= "" then
            _G.GameTooltip:AddLine("획득처: " .. sm.cleanAcq, T.SEMANTIC.INFO[1], T.SEMANTIC.INFO[2], T.SEMANTIC.INFO[3], true)
        end
        _G.GameTooltip:Show()
    end)
end

local function HideBiSTooltip()
    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
        pcall(_G.GameTooltip.Hide, _G.GameTooltip)
    end
end

function BiSBrowserPage:RenderDetail(equippedInfoMap)
    if not self.detailPanel then return end
    local rec = self.selectedRec
    if not rec or not rec.item then
        self.detailPanel:SetHeader("BiS 장비 비교 카드", "좌측 목록에서 아이템을 선택하세요", T.ICON.FALLBACK, T.BORDER.HAIRLINE)
        self.detailPanel:SetBodyText("아이템을 클릭하면 현재 착용 중인 동일 부위 장비와 아이템 레벨(iLvl), 능력치, 획득처를 나란히 비교합니다.")
        if self.equippedIcon then self.equippedIcon:SetIcon(T.ICON.FALLBACK, T.BORDER.SUBTLE) end
        if self.equippedNameLbl then self.equippedNameLbl:SetText("착용 장비 미선택") end
        if self.equippedSubLbl then self.equippedSubLbl:SetText("좌측 BiS 후보를 클릭하세요") end
        if self.linkBtn then self.linkBtn:Hide() end
        self.matchedDungeonQuery = nil
        if self.dungeonBtn then self.dungeonBtn:Hide() end
        if self.ahShopBtn then self.ahShopBtn:Hide() end
        return
    end

    local it = rec.item
    local sm = rec.sourceMeta or ns.Domain.BiSBrowserModel.ClassifySourceAndAuction(it, nil, nil)
    local qCol = QualityColor(it.quality)
    local iconTex = (type(it.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(it.itemID, it.icon) or nil
    local displayTitle = ns.Api.GameAdapters.ResolveItemDisplayName(it.itemID, it.title)
    local ahHdrTag = (sm.ahStatus == "YES") and "경매 O" or ((sm.ahStatus == "NO") and "경매 X" or "경매 ?")
    local subTxt = tostring(sm.sourceTag) .. " [" .. tostring(it.slot or "장비") .. "] · " .. ahHdrTag .. " · " .. tostring(rec.badge or "")
    self.detailPanel:SetHeader(displayTitle, subTxt, iconTex, qCol, "★")

    -- Compare against currently equipped slot item (normalize paired ring 12->11 and trinket 14->13)
    local eqInfo = nil
    local slotNum = ns.Domain.BiSBrowserModel.ResolveEquipSlot(it)
    if type(equippedInfoMap) == "table" and type(slotNum) == "number" then
        eqInfo = equippedInfoMap[slotNum]
    end
    if self.equippedIcon then
        if eqInfo then
            self.equippedIcon:SetIcon(eqInfo.icon, QualityColor(eqInfo.quality), "V")
            self.equippedNameLbl:SetText("현재 착용: " .. tostring(eqInfo.name))
            local eqCol = QualityColor(eqInfo.quality)
            self.equippedNameLbl:SetTextColor(eqCol[1], eqCol[2], eqCol[3], 1)
            local ilvlStr = (type(eqInfo.ilvl) == "number") and ("iLvl " .. tostring(eqInfo.ilvl)) or "iLvl 미집계"
            self.equippedSubLbl:SetText(ilvlStr .. "  →  " .. tostring(rec.badge or ""))
        elseif type(rec.equippedIlvl) == "number" then
            self.equippedIcon:SetIcon(T.ICON.FALLBACK, T.BORDER.GOLD_SOFT, "V")
            self.equippedNameLbl:SetText("현재 착용 슬롯 (iLvl " .. tostring(rec.equippedIlvl) .. ")")
            self.equippedNameLbl:SetTextColor(T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
            self.equippedSubLbl:SetText("비교 결과: " .. tostring(rec.badge or ""))
        else
            self.equippedIcon:SetIcon(T.ICON.FALLBACK, T.BORDER.SUBTLE, "-")
            self.equippedNameLbl:SetText("현재 착용 장비 미집계 / 비어 있음")
            self.equippedNameLbl:SetTextColor(T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3], 1)
            self.equippedSubLbl:SetText("비교 대상 iLvl 정보 없음")
        end
    end

    local lines = {}
    lines[#lines + 1] = "■ 획득 방식: " .. tostring(sm.sourceTag) .. " " .. tostring(sm.sourceLabel)
    local ahMark = (sm.ahStatus == "YES") and "[O]" or ((sm.ahStatus == "NO") and "[X]" or "[?]")
    local priceStr = FormatCopperSafe(sm.ahPrice)
    lines[#lines + 1] = "■ 경매장 구매: " .. ahMark .. " " .. tostring(sm.ahDetail)
        .. (priceStr and (" · 현재 시세 " .. priceStr) or "")
    if type(sm.cleanAcq) == "string" and sm.cleanAcq ~= "" then
        lines[#lines + 1] = "■ 획득처: " .. sm.cleanAcq
    end
    local infoParts = {}
    infoParts[#infoParts + 1] = "iLvl " .. ((type(it.itemLevel) == "number" and it.itemLevel > 0) and tostring(it.itemLevel) or "-")
    if type(it.reqLevel) == "number" and it.reqLevel > 0 then
        infoParts[#infoParts + 1] = "요구 Lv." .. tostring(it.reqLevel)
    end
    if type(it.itemType) == "string" and it.itemType ~= "" then
        infoParts[#infoParts + 1] = it.itemType
    end
    if type(rec.specScore) == "number" and rec.specScore > 0 then
        infoParts[#infoParts + 1] = "[" .. tostring(rec.specGrade or "C") .. "등급 · " .. tostring(rec.specScore) .. "점]"
    end
    if type(it.itemID) == "number" and it.itemID > 0 then
        infoParts[#infoParts + 1] = "#" .. tostring(it.itemID)
    end
    lines[#lines + 1] = "■ 기본 정보: " .. table.concat(infoParts, " · ")
    if type(it.note) == "string" and it.note ~= "" then
        local formattedStats = ns.Domain.BiSBrowserModel.FormatStatsMultiline(it.note)
        lines[#lines + 1] = "\n■ 핵심 능력치\n" .. (formattedStats ~= "" and formattedStats or it.note)
    end
    local evPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.bis_evidence
    local cls = ns.Api.GameAdapters.GetPlayerClass()
    if type(evPack) == "table" and type(evPack.entries) == "table" and cls then
        local ev = ns.Domain.BiSBrowserModel.FindEvidence(evPack.entries, cls, self.selectedSpecId)
        if ev then
            lines[#lines + 1] = "\n■ 전문화 우선순위 (" .. tostring(ev.title or "") .. ")\n" .. tostring(ev.summary or "")
            if type(ev.priorities) == "string" and ev.priorities ~= "" then
                lines[#lines + 1] = "우선 확인: " .. ev.priorities
            end
        end
    end
    local balPack = _G.ForeverSuiteData and (_G.ForeverSuiteData.balance1601 or (_G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.balance_1601))
    if type(balPack) == "table" and type(balPack.entries) == "table"
        and ns.Domain and ns.Domain.DungeonBrowserModel and type(ns.Domain.DungeonBrowserModel.GetBalanceHotfixMeta) == "function"
    then
        local balMeta = ns.Domain.DungeonBrowserModel.GetBalanceHotfixMeta(balPack.entries)
        if balMeta and type(balMeta.bisNote) == "string" and balMeta.bisNote ~= "" then
            lines[#lines + 1] = "\n■ 1.60.1 밸런스 · 생존 참고\n" .. balMeta.bisNote
        end
    end
    self.detailPanel:SetBodyText(table.concat(lines, "\n"))
    if self.linkBtn then
        if type(it.itemID) == "number" and it.itemID > 0 then
            self.linkBtn:Show()
        else
            self.linkBtn:Hide()
        end
    end
    self.matchedDungeonQuery = nil
    if self.dungeonBtn then
        local acqText = tostring(it.acq or "")
        local matched = nil
        if acqText ~= "" then
            local dPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.dungeons
            if type(dPack) == "table" and type(dPack.entries) == "table" then
                for _, d in ipairs(dPack.entries) do
                    if type(d.title) == "string" and d.title ~= "" and string.find(acqText, d.title, 1, true) then
                        matched = d.title
                        break
                    end
                end
            end
            if not matched then
                local known = { "화산 심장부", "검은날개 둥지", "오닉시아", "안퀴라즈", "낙스라마스", "줄구룹", "스트라솔름", "스칼로맨스", "검은바위 나락", "검은바위 첨탑", "혈투의 전장", "마라우돈", "줄파락", "가라앉은 사원" }
                for _, kw in ipairs(known) do
                    if string.find(acqText, kw, 1, true) then
                        matched = kw
                        break
                    end
                end
            end
        end
        if matched then
            self.matchedDungeonQuery = matched
            self.dungeonBtn:Show()
        else
            self.dungeonBtn:Hide()
        end
    end
    if self.ahShopBtn then
        if sm.ahStatus == "YES" then
            self.ahShopBtn:ClearAllPoints()
            local anchorTo = (self.dungeonBtn and type(self.dungeonBtn.IsShown) == "function" and self.dungeonBtn:IsShown())
                and self.dungeonBtn or self.linkBtn
            if anchorTo then
                self.ahShopBtn:SetPoint("LEFT", anchorTo, "RIGHT", 6, 0)
            end
            self.ahShopBtn:Show()
        else
            self.ahShopBtn:Hide()
        end
    end
end

function BiSBrowserPage:Render(query)
    if not (self.host and (self.rows[1] or self.virtualList)) then return end
    self.lastQuery = query or ""
    self._lastRenderErr = nil
    local ok, st = ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_BiS")
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.bis
    if not (ok and type(pack) == "table" and type(pack.entries) == "table") then
        if self.virtualList then
            self.virtualList:SetData({})
        else
            for i = 1, VISIBLE_ROWS do
                self.rows[i]._rec = nil
                self.rows[i]:Hide()
            end
            if self.scrollBar then self.scrollBar:SetMetrics(0, VISIBLE_ROWS, 0) end
        end
        self.selectedRec = nil
        self:RenderDetail(nil)
        if self.emptyState then
            self.emptyState:SetMessage("BiS 데이터팩 미로드", "상태: " .. tostring(st))
            self.emptyState:Show()
        end
        if self.statusLbl then self.statusLbl:SetText("BiS 데이터팩을 불러오지 못했습니다 (" .. tostring(st) .. ").") end
        return
    end

    -- Single normalized snapshot for BOTH badge delta & right-hand detail card
    local equippedInfo = ns.Api.GameAdapters.GetEquippedItemInfoMap()
    local equippedLevels = {}
    for slotKey, info in pairs(equippedInfo) do
        if type(info.ilvl) == "number" and info.ilvl > 0 then
            equippedLevels[slotKey] = info.ilvl
        end
    end
    local auc = ns.Bridges and ns.Bridges.Auctionator
    local playerClass = ns.Api.GameAdapters.GetPlayerClass()
    local playerLevel = ns.Api.GameAdapters.GetPlayerLevel()
    local list = ns.Domain.BiSBrowserModel.FilterAndCompare(pack.entries, {
        slotFilter = self.slotFilter,
        sourceFilter = self.sourceFilter,
        upgradeOnly = self.upgradeOnly,
        classOnly = self.classOnly,
        levelOnly = self.levelOnly,
        playerClass = playerClass,
        playerLevel = playerLevel,
        specRole = self.selectedSpecRole,
        query = self.lastQuery,
        equippedBySlot = equippedLevels,
        getBindTypeFn = ns.Api.GameAdapters.GetItemBindTypeSafe,
        getEquipMetaFn = ns.Api.GameAdapters.GetItemEquipMetaSafe,
        getAhPriceFn = function(iid)
            return (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
        end,
    })

    local total = #list
    local maxOff = math_max(0, total - VISIBLE_ROWS)
    self.scrollOffset = math_max(0, math_min(maxOff, self.scrollOffset))

    if total == 0 then
        if self.virtualList then
            self.virtualList:SetData({})
        else
            for i = 1, VISIBLE_ROWS do
                self.rows[i]._rec = nil
                self.rows[i]:Hide()
            end
            if self.scrollBar then self.scrollBar:SetMetrics(0, VISIBLE_ROWS, 0) end
        end
        if self.emptyState then
            local emptyTitle, emptyDesc = ns.Domain.BiSBrowserModel.GetEmptyStateMessage(self.sourceFilter, self.levelOnly, playerLevel)
            self.emptyState:SetMessage(emptyTitle, emptyDesc)
            self.emptyState:Show()
        end
        self.selectedRec = nil
        self:RenderDetail(equippedInfo)
    else
        if self.emptyState then self.emptyState:Hide() end
        -- Always re-resolve selectedRec against the fresh filtered list so filtered-out or stale deltas are never retained
        local resolved = nil
        if self.selectedRec and self.selectedRec.item then
            local prevID = self.selectedRec.item.itemID
            local prevTitle = self.selectedRec.item.title
            local prevSlot = self.selectedRec.item.slot
            for _, rec in ipairs(list) do
                if prevID ~= nil then
                    if rec.item.itemID == prevID then
                        resolved = rec
                        break
                    end
                elseif rec.item.title == prevTitle and rec.item.slot == prevSlot then
                    resolved = rec
                    break
                end
            end
        end
        self.selectedRec = resolved or list[1]
        self._lastRenderErr = nil
        if self.virtualList then
            -- Single source of truth via public VirtualList API (surfaces native ScrollBox errors honestly)
            local _, setErr = self.virtualList:SetData(list, { offset = self.scrollOffset })
            if setErr then
                self._lastRenderErr = tostring(setErr)
                if self.emptyState then
                    self.emptyState:SetMessage("BiS 목록 렌더링 오류", self._lastRenderErr)
                    self.emptyState:Show()
                end
            end
            self.scrollOffset = self.virtualList:GetScrollOffset()
        else
            for i = 1, VISIBLE_ROWS do
                local row = self.rows[i]
                local rec = list[self.scrollOffset + i]
                if rec then
                    local it = rec.item
                    row._rec = rec
                    local qCol = QualityColor(it.quality)
                    local bCol = ToneColor(rec.tone)
                    local iconTex = (type(it.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(it.itemID, it.icon) or nil
                    local isSel = (self.selectedRec and self.selectedRec.item == it)
                    local rowTitle, rowSub = BuildRowPresentation(rec)
                    row:SetData({
                        icon = iconTex,
                        borderCol = qCol,
                        title = rowTitle,
                        subtitle = rowSub,
                        titleCol = qCol,
                        rightText = (rec.specGrade and ("[" .. rec.specGrade .. "] ") or "") .. tostring(rec.badge or ""),
                        rightCol = bCol,
                        selected = isSel,
                        sepCol = T.BORDER.SUBTLE,
                    })
                    row:Show()
                else
                    row._rec = nil
                    row:Hide()
                end
            end
            if self.scrollBar then
                self.scrollBar:SetMetrics(self.scrollOffset, VISIBLE_ROWS, total)
            end
        end
        self:RenderDetail(equippedInfo)
    end

    if self.statusLbl then
        if self._lastRenderErr then
            self.statusLbl:SetText("BiS 목록 갱신 실패: " .. tostring(self._lastRenderErr))
        else
            self.statusLbl:SetText(ns.Domain.BiSBrowserModel.FormatStatusText(total, {
                classOnly = self.classOnly,
                levelOnly = self.levelOnly,
                playerClass = playerClass,
                playerLevel = playerLevel,
                slotFilter = self.slotFilter,
                sourceFilter = self.sourceFilter,
                upgradeOnly = self.upgradeOnly,
            }))
        end
    end
end

function BiSBrowserPage:Build(parent)
    self.host = parent
    local hdr = W.SectionHeader(parent, "BiS 추천 장비 · 착용 장비 2-Pane 실시간 비교")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    -- Bug #4 Fix: Single unified W.FlowPillGroup (never leaves dual gold pills active!)
    local slotGroup = W.FlowPillGroup(parent, ns.Domain.BiSBrowserModel.SLOT_FILTERS, self.slotFilter, 550, function(v)
        BiSBrowserPage.slotFilter = v
        BiSBrowserPage.scrollOffset = 0
        BiSBrowserPage.selectedRec = nil
        BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
    end)
    slotGroup:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -28)
    self.slotPillGroup = slotGroup

    local clsToggle = W.Toggle(parent, "내 직업 맞춤", self.classOnly, function(v)
        BiSBrowserPage:SetClassOnly(v)
        return true
    end)
    clsToggle:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -2, -26)
    clsToggle:SetWidth(190)
    self.classToggle = clsToggle

    local lvlToggle = W.Toggle(parent, "내 레벨 맞춤", self.levelOnly, function(v)
        BiSBrowserPage:SetLevelOnly(v)
        return true
    end)
    lvlToggle:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -2, -52)
    lvlToggle:SetWidth(190)
    self.levelToggle = lvlToggle

    local specs = ns.Domain.BiSBrowserModel.GetSpecsForClass(ns.Api.GameAdapters.GetPlayerClass())
    local specOpts = { { value = "all", label = "기본(iLvl)", width = 76 } }
    for _, sp in ipairs(specs) do
        specOpts[#specOpts + 1] = { value = sp.id, label = sp.label, width = 58 }
    end
    local specBar = W.PillBar(parent, specOpts, self.selectedSpecId or "all", function(v)
        if v == "all" then
            BiSBrowserPage.selectedSpecId = nil
            BiSBrowserPage.selectedSpecRole = nil
        else
            BiSBrowserPage.selectedSpecId = v
            for _, sp in ipairs(specs) do
                if sp.id == v then BiSBrowserPage.selectedSpecRole = sp.role; break end
            end
        end
        BiSBrowserPage.scrollOffset = 0
        BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
    end)
    local specY = 28 + (slotGroup._totalHeight or 50) + 6
    specBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -specY)
    specBar:SetWidth(282)
    self.specPillBar = specBar

    local sourceBar = W.PillBar(parent, ns.Domain.BiSBrowserModel.SOURCE_FILTERS, self.sourceFilter, function(v)
        BiSBrowserPage:SetSourceFilter(v)
    end)
    sourceBar:SetPoint("LEFT", specBar, "RIGHT", 10, 0)
    sourceBar:SetWidth(306)
    self.sourcePillBar = sourceBar

    local upgToggle = W.Toggle(parent, "업그레이드만", self.upgradeOnly, function(v)
        BiSBrowserPage.upgradeOnly = v
        BiSBrowserPage.scrollOffset = 0
        BiSBrowserPage.selectedRec = nil
        BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
        return true
    end)
    upgToggle:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -2, -specY)
    upgToggle:SetWidth(160)
    self.upgradeToggle = upgToggle

    local listTopY = specY + 30
    local leftPane = W.Card(parent, 424, 419)
    leftPane:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -listTopY)
    leftPane:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 24)

    -- Wave 3: VirtualList (1.60.1 native ScrollBox pilot with zero-taint pool fallback)
    local VL = ns.UI.VirtualList
    if VL and type(VL.Create) == "function" then
        self.virtualList = VL.Create(leftPane, {
            rowHeight = 32,
            rowGap = 2,
            visibleCount = VISIBLE_ROWS,
            padLeft = 4,
            padRight = 14,
            padTop = 6,
            padBottom = 6,
            onScroll = function(newOff)
                BiSBrowserPage.scrollOffset = newOff
            end,
            createRow = function(host)
                local row = W.IconRow(host, 32, function(btn)
                    local rec = btn._rec
                    if not (rec and rec.item) then return end
                    if ns.Api.GameAdapters.IsShiftDown() and type(rec.item.itemID) == "number" then
                        ns.Api.GameAdapters.InsertItemChatLink(rec.item.itemID, rec.item.title)
                        return
                    end
                    BiSBrowserPage.selectedRec = rec
                    BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
                end)
                row:SetTooltipHandler(ShowBiSTooltip, HideBiSTooltip)
                return row
            end,
            bindRow = function(row, rec)
                if not rec or not rec.item then return end
                local it = rec.item
                row._rec = rec
                local qCol = QualityColor(it.quality)
                local bCol = ToneColor(rec.tone)
                local iconTex = (type(it.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(it.itemID, it.icon) or nil
                local isSel = (BiSBrowserPage.selectedRec and BiSBrowserPage.selectedRec.item == it)
                local rowTitle, rowSub = BuildRowPresentation(rec)
                row:SetData({
                    icon = iconTex,
                    borderCol = qCol,
                    title = rowTitle,
                    subtitle = rowSub,
                    titleCol = qCol,
                    rightText = (rec.specGrade and ("[" .. rec.specGrade .. "] ") or "") .. tostring(rec.badge or ""),
                    rightCol = bCol,
                    selected = isSel,
                    sepCol = T.BORDER.SUBTLE,
                })
                row:SetTooltipHandler(ShowBiSTooltip, HideBiSTooltip)
            end,
            resetRow = function(row)
                row._rec = nil
                row._payload = nil
                row._onTooltipEnter = nil
                row._onTooltipLeave = nil
            end,
        })
        self.rows = self.virtualList._rows
        self.scrollBar = self.virtualList._scrollBar
    end
    if not self.virtualList then
        if type(leftPane.EnableMouseWheel) == "function" then
            leftPane:EnableMouseWheel(true)
            leftPane:SetScript("OnMouseWheel", function(_, delta)
                if not delta or delta == 0 then return end
                BiSBrowserPage.scrollOffset = BiSBrowserPage.scrollOffset + (delta > 0 and -3 or 3)
                BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
            end)
        end
        for i = 1, VISIBLE_ROWS do
            local row = W.IconRow(leftPane, 32, function(btn)
                local rec = btn._rec
                if not (rec and rec.item) then return end
                if ns.Api.GameAdapters.IsShiftDown() and type(rec.item.itemID) == "number" then
                    ns.Api.GameAdapters.InsertItemChatLink(rec.item.itemID, rec.item.title)
                    return
                end
                BiSBrowserPage.selectedRec = rec
                BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
            end)
            row:SetTooltipHandler(ShowBiSTooltip, HideBiSTooltip)
            row:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -(6 + (i - 1) * 34))
            row:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -14, -(6 + (i - 1) * 34))
            self.rows[i] = row
        end
        local sb = W.ScrollBar(leftPane, 404, function(newOff)
            BiSBrowserPage.scrollOffset = newOff
            BiSBrowserPage:Render(BiSBrowserPage.lastQuery)
        end)
        sb:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -3, -6)
        sb:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", -3, 6)
        self.scrollBar = sb
    end

    local empty = W.EmptyState(leftPane, { title = "BiS 장비 없음", desc = "" })
    empty:SetAllPoints(leftPane)
    self.emptyState = empty

    -- Right Pane: Top Equipped Comparison Banner (54px) + DetailPanel below
    local eqCard = W.Card(parent, 334, 54)
    eqCard:SetPoint("TOPLEFT", leftPane, "TOPRIGHT", 10, 0)
    eqCard:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -listTopY)
    W.SetBorderColor(eqCard, T.BORDER.GOLD_SOFT)

    local eqIcon = W.IconFrame(eqCard, T.ICON.MD)
    eqIcon:SetPoint("LEFT", eqCard, "LEFT", 10, 0)
    local eqName = W.Label(eqCard, "현재 착용 장비", "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
    eqName:SetPoint("TOPLEFT", eqCard, "TOPLEFT", 10 + T.ICON.MD + 8, -9)
    eqName:SetPoint("TOPRIGHT", eqCard, "TOPRIGHT", -8, -9)
    local eqSub = W.Label(eqCard, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    eqSub:SetPoint("TOPLEFT", eqCard, "TOPLEFT", 10 + T.ICON.MD + 8, -29)
    eqSub:SetPoint("TOPRIGHT", eqCard, "TOPRIGHT", -8, -29)
    self.equippedIcon = eqIcon
    self.equippedNameLbl = eqName
    self.equippedSubLbl = eqSub

    local detail = W.DetailPanel(parent, 334, 357, { hasFooter = true })
    detail:SetPoint("TOPLEFT", eqCard, "BOTTOMLEFT", 0, -8)
    detail:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 24)
    self.detailPanel = detail

    local linkBtn = W.Button(detail._footer, "채팅 링크", 104, 24, function()
        local rec = BiSBrowserPage.selectedRec
        if rec and rec.item and type(rec.item.itemID) == "number" then
            if not ns.Api.GameAdapters.InsertItemChatLink(rec.item.itemID, rec.item.title) then
                ns.Api.SafeAPI.Print("[BiS] " .. tostring(rec.item.title) .. " (#" .. tostring(rec.item.itemID) .. ")")
            end
        end
    end, true)
    linkBtn:SetPoint("LEFT", detail._footer, "LEFT", 0, 0)
    linkBtn:Hide()
    self.linkBtn = linkBtn

    local dungBtn = W.Button(detail._footer, "던전 보스", 96, 24, function()
        if BiSBrowserPage.matchedDungeonQuery then
            ns.UI.CommandHub:JumpTo("dungeons", { searchQuery = BiSBrowserPage.matchedDungeonQuery })
        end
    end)
    dungBtn:SetPoint("LEFT", linkBtn, "RIGHT", 6, 0)
    dungBtn:Hide()
    self.dungeonBtn = dungBtn

    local ahShopBtn = W.Button(detail._footer, "경매 검색", 96, 24, function()
        BiSBrowserPage:SendSelectedToAuctionator()
    end)
    ahShopBtn:SetPoint("LEFT", dungBtn, "RIGHT", 6, 0)
    ahShopBtn:Hide()
    self.ahShopBtn = ahShopBtn

    self.statusLbl = W.Label(parent, "", "small", T.TEXT.MUTED)
    self.statusLbl:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 4)
end

function BiSBrowserPage:SendSelectedToAuctionator()
    local rec = self.selectedRec
    if not (rec and rec.item) then
        return false, "NO_SELECTION"
    end
    local cpm = ns.Domain and ns.Domain.CraftingProfitModel
    if not cpm then return false, "MODEL_UNAVAILABLE" end
    local payload, err = cpm.BuildBiSShoppingQuery(rec.item, rec.sourceMeta)
    if not payload then
        ns.Api.SafeAPI.Print("[BiS] 경매장 구매 가능 장비가 아닙니다 (" .. tostring(err) .. ").")
        return false, err
    end
    local auc = ns.Bridges and ns.Bridges.Auctionator
    if not (auc and type(auc.CreateShoppingList) == "function") then
        ns.Api.SafeAPI.Print("[BiS] Auctionator 애드온이 활성화되지 않았습니다.")
        return false, "API_UNAVAILABLE"
    end
    local ok, apiErr = auc:CreateShoppingList(payload.listName, payload.searchTerms)
    if ok then
        ns.Api.SafeAPI.Print("[BiS] Auctionator 쇼핑 리스트 등록 완료: " .. tostring(rec.item.title))
        return true, nil
    end
    ns.Api.SafeAPI.Print("[BiS] Auctionator 쇼핑 리스트 등록 실패 (" .. tostring(apiErr) .. ")")
    return false, apiErr
end

function BiSBrowserPage:SetClassOnly(enabled)
    self.classOnly = enabled and true or false
    self.scrollOffset = 0
    self.selectedRec = nil
    if self.classToggle and type(self.classToggle.SetChecked) == "function" then
        self.classToggle:SetChecked(self.classOnly)
    end
    self:Render(self.lastQuery)
    return self.classOnly
end

function BiSBrowserPage:SetLevelOnly(enabled)
    self.levelOnly = enabled and true or false
    self.scrollOffset = 0
    self.selectedRec = nil
    if self.levelToggle and type(self.levelToggle.SetChecked) == "function" then
        self.levelToggle:SetChecked(self.levelOnly)
    end
    self:Render(self.lastQuery)
    return self.levelOnly
end

function BiSBrowserPage:SetSourceFilter(filterId)
    if filterId ~= "all" and filterId ~= "quest" and filterId ~= "drop" and filterId ~= "craft" and filterId ~= "ah" then
        return false
    end
    self.sourceFilter = filterId
    self.scrollOffset = 0
    self.selectedRec = nil
    if self.sourcePillBar and type(self.sourcePillBar.SetValue) == "function" then
        self.sourcePillBar:SetValue(filterId, true)
    end
    self:Render(self.lastQuery)
    return true
end

function BiSBrowserPage:OnShow()
    self:Render("")
    ns.UI.CommandHub:RefreshStatusBar()
end

function BiSBrowserPage:OnSearch(query)
    self.scrollOffset = 0
    self:Render(query)
end
