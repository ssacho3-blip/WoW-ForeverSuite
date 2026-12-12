-- Module: Features/GoldGuidePage.lua
-- Responsibility: Dedicated Life/Economy CommandHub page ("골드 파밍") providing:
--                 (1) Level-aware fast gold farming guide auto-tailored to player level + live AH prices + 1-click /way,
--                 (2) Live AH most-expensive fish rankings with mount gold goal counter & /way,
--                 (3) Live AH most-expensive gathering/profession material rankings with 11 category filters & owned totals.
-- Layer: Features (uses UI/Widgets + Domain/GoldGuideModel + Domain/MarketRankModel + Bridges/Auctionator).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local type = type
local math_max = math.max
local math_min = math.min

local MAX_ROWS = 10

local GoldGuidePage = {
    id = "goldguide",
    label = "골드 파밍",
    group = "life",
    host = nil,
    activeTab = "recommend", -- recommend | fish | materials
    bracketId = "auto",
    tagFilter = "all",       -- all | fishing | gather | mob
    kindFilter = "all",
    pricedOnly = false,
    mySkillOnly = false,
    ownedOnly = false,
    mountGoalId = nil,       -- nil = auto by player level (<40 => mount40, >=40 => mount60)
    scrollOffset = 0,
    lastQuery = "",
    rows = {},
    scrollBar = nil,
    bannerCard = nil,
    goalBannerLbl = nil,
    mountGoalBtn = nil,
    mainTabBar = nil,
    tagFilterBar = nil,
    pricedOnlyBtn = nil,
    subFilterBtn = nil,
    bracketBar = nil,
    kindBar = nil,
    fishHintLbl = nil,
    listCard = nil,
    emptyLbl = nil,
    statusLbl = nil,
}
ns.Features.GoldGuidePage = GoldGuidePage

local function FormatCopperShort(copper)
    if type(copper) ~= "number" or copper <= 0 then
        return nil
    end
    if ns.Domain and ns.Domain.LedgerModel and type(ns.Domain.LedgerModel.FormatCopper) == "function" then
        return ns.Domain.LedgerModel.FormatCopper(copper)
    end
    return tostring(copper) .. "c"
end

local function CategoryIcon(cat)
    if cat == "fishing" then
        return "Interface\\Icons\\Trade_Fishing"
    elseif cat == "gather" then
        return "Interface\\Icons\\Trade_Herbalism"
    elseif cat == "mob" then
        return "Interface\\Icons\\INV_Misc_Coin_02"
    end
    return "Interface\\Icons\\INV_Misc_Coin_02"
end

function GoldGuidePage:GetEffectiveMountGoalSpec()
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local ggm = ns.Domain and ns.Domain.GoldGuideModel
    local gid = self.mountGoalId
    if not gid then
        local lvl = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerLevel) == "function"
            and ns.Api.GameAdapters.GetPlayerLevel() or nil
        gid = (ggm and ggm.GetDefaultMountGoalForLevel(lvl)) or "mount40"
    end
    if mrm and mrm.MOUNT_GOALS then
        return mrm.MOUNT_GOALS[gid] or mrm.MOUNT_GOALS.mount40
    end
    return { id = "mount40", label = "40레벨 말 (100g)", shortLabel = "40말 100g", copper = 1000000 }
end

function GoldGuidePage:CycleMountGoal()
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local order = (mrm and mrm.MOUNT_GOAL_ORDER) or { "mount40", "mount60" }
    local curId = self:GetEffectiveMountGoalSpec().id
    local nextIdx = 1
    for i = 1, #order do
        if order[i] == curId then
            nextIdx = (i % #order) + 1
            break
        end
    end
    self.mountGoalId = order[nextIdx]
    self:Render()
    return self.mountGoalId
end

function GoldGuidePage:SelectSubTab(tabId)
    if tabId ~= "recommend" and tabId ~= "fish" and tabId ~= "materials" then
        return false
    end
    self.activeTab = tabId
    self.scrollOffset = 0
    if self.mainTabBar and type(self.mainTabBar.SetValue) == "function" then
        self.mainTabBar:SetValue(tabId, true)
    end
    self:Render()
    return true
end

function GoldGuidePage:OpenGuide(tabId, kindFilter)
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 골드 파밍 가이드 창을 열 수 없습니다. 비전투 후 다시 시도하세요.")
        return false, "IN_COMBAT"
    end
    if type(kindFilter) == "string" and kindFilter ~= "" then
        self.kindFilter = kindFilter
        if self.kindBar and type(self.kindBar.SetValue) == "function" then
            self.kindBar:SetValue(kindFilter, true)
        end
    end
    local targetTab = (tabId == "fish" or tabId == "materials" or tabId == "recommend") and tabId or "recommend"
    if ns.UI and ns.UI.CommandHub then
        local win = ns.UI.CommandHub:EnsureWindow()
        if win and type(win.Show) == "function" then
            win:Show()
        end
        ns.UI.CommandHub:SelectPage("goldguide", true)
    end
    return self:SelectSubTab(targetTab)
end

local function ShowGoldGuideTooltip(rowBtn)
    local d = rowBtn and rowBtn._rowData
    if type(d) ~= "table" or not (_G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function") then
        return
    end
    pcall(function()
        _G.GameTooltip:SetOwner(rowBtn, "ANCHOR_RIGHT")
        _G.GameTooltip:ClearLines()
        if type(d.itemID) == "number" and d.itemID > 0 and type(_G.GameTooltip.SetHyperlink) == "function" then
            pcall(_G.GameTooltip.SetHyperlink, _G.GameTooltip, "item:" .. tostring(d.itemID))
        end
        _G.GameTooltip:AddLine(tostring(d.rawTitle or d.title or "골드 파밍"), T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
        if type(d.zone) == "string" and d.zone ~= "" then
            _G.GameTooltip:AddLine("추천 지역: " .. d.zone, T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3])
        end
        if type(d.reqSkill) == "string" and d.reqSkill ~= "" then
            _G.GameTooltip:AddLine("권장 조건: " .. d.reqSkill, T.SEMANTIC.INFO[1], T.SEMANTIC.INFO[2], T.SEMANTIC.INFO[3])
        end
        if type(d.why) == "string" and d.why ~= "" then
            _G.GameTooltip:AddLine(d.why, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], true)
        end
        local auc = ns.Bridges and ns.Bridges.Auctionator
        if type(d.itemIDs) == "table" and #d.itemIDs > 0 then
            _G.GameTooltip:AddLine("핵심 수익 품목 (실시간 Auctionator 시세):", T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
            for i = 1, #d.itemIDs do
                local iid = d.itemIDs[i]
                local iname = (ns.Api.GameAdapters.GetItemNameSafe and ns.Api.GameAdapters.GetItemNameSafe(iid)) or ("아이템 #" .. tostring(iid))
                local p = (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
                local pTxt = (type(p) == "number" and p > 0) and (tostring(FormatCopperShort(p)) .. " (20묶 " .. tostring(FormatCopperShort(p * 20)) .. ")") or "시세 없음"
                _G.GameTooltip:AddLine("  - " .. tostring(iname) .. ": " .. pTxt, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3])
            end
        elseif type(d.unitCopper) == "number" and d.unitCopper > 0 then
            _G.GameTooltip:AddLine("경매 시세: " .. tostring(FormatCopperShort(d.unitCopper))
                .. " (20개 묶음 " .. tostring(FormatCopperShort(d.unitCopper * 20)) .. ")", T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
        end
        if type(d.entry) == "table" and type(d.entry.mapID) == "number" and type(d.entry.x) == "number" and type(d.entry.y) == "number" then
            _G.GameTooltip:AddLine("클릭: /way 3D 화살표 길안내 시작 · Shift+클릭: 아이템 링크", T.SEMANTIC.SUCCESS[1], T.SEMANTIC.SUCCESS[2], T.SEMANTIC.SUCCESS[3])
        elseif type(d.itemID) == "number" and d.itemID > 0 then
            _G.GameTooltip:AddLine("Shift+클릭: 채팅창에 아이템 링크 삽입", T.SEMANTIC.SUCCESS[1], T.SEMANTIC.SUCCESS[2], T.SEMANTIC.SUCCESS[3])
        end
        _G.GameTooltip:Show()
    end)
end

local function HideGoldGuideTooltip()
    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
        pcall(_G.GameTooltip.Hide, _G.GameTooltip)
    end
end

function GoldGuidePage:SyncControlsVisibility()
    local isRec = (self.activeTab == "recommend")
    local isFish = (self.activeTab == "fish")
    local isMat = (self.activeTab == "materials")
    if self.tagFilterBar then
        if isRec then self.tagFilterBar:Show() else self.tagFilterBar:Hide() end
    end
    if self.pricedOnlyBtn then
        if isFish or isMat then self.pricedOnlyBtn:Show() else self.pricedOnlyBtn:Hide() end
    end
    if self.subFilterBtn then
        if isFish or isMat then self.subFilterBtn:Show() else self.subFilterBtn:Hide() end
    end
    if self.bracketBar then
        if isRec then self.bracketBar:Show() else self.bracketBar:Hide() end
    end
    if self.kindBar then
        if isMat then self.kindBar:Show() else self.kindBar:Hide() end
    end
    if self.fishHintLbl then
        if isFish then self.fishHintLbl:Show() else self.fishHintLbl:Hide() end
    end
end

function GoldGuidePage:Render()
    if not self.host then return end
    self:SyncControlsVisibility()

    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Profession")
    elseif ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
        ns.Secure.CombatQueue:RunOrDefer("goldguide:postCombatRender", function()
            if GoldGuidePage.host and ns.UI and ns.UI.CommandHub and ns.UI.CommandHub.activePageId == "goldguide" then
                GoldGuidePage:Render()
            end
        end)
    end

    local ggm = ns.Domain and ns.Domain.GoldGuideModel
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local auc = ns.Bridges and ns.Bridges.Auctionator
    local getPrice = function(iid)
        return (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
    end
    local getAge = function(iid)
        return (auc and type(auc.GetAuctionAge) == "function") and auc:GetAuctionAge(iid) or nil
    end

    local pLevel = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerLevel) == "function"
        and ns.Api.GameAdapters.GetPlayerLevel() or nil
    local pFaction = ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerFaction) == "function"
        and ns.Api.GameAdapters.GetPlayerFaction() or nil
    local curMoney = (ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function")
        and ns.Api.SafeAPI.GetPlayerMoney() or nil
    local goalSpec = self:GetEffectiveMountGoalSpec()
    local baseGoal = mrm and mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, nil) or nil

    if self.mountGoalBtn and self.mountGoalBtn._label then
        self.mountGoalBtn._label:SetText(goalSpec.shortLabel)
    end
    if self.goalBannerLbl then
        local lvlTxt = (type(pLevel) == "number" and pLevel > 0) and ("Lv." .. tostring(pLevel)) or "레벨 확인 중"
        local goldTxt
        if not baseGoal or baseGoal.currentCopper == nil then
            goldTxt = "보유 골드 확인 불가"
        elseif baseGoal.achieved then
            goldTxt = "보유 " .. tostring(FormatCopperShort(baseGoal.currentCopper) or "0c") .. " · " .. goalSpec.shortLabel .. " 목표 달성!"
        else
            local curStr = (baseGoal.currentCopper == 0) and "0c" or (FormatCopperShort(baseGoal.currentCopper) or "0c")
            goldTxt = "보유 " .. curStr .. " (" .. tostring(baseGoal.percent) .. "%) · " .. goalSpec.shortLabel
                .. "까지 " .. tostring(FormatCopperShort(baseGoal.remainingCopper) or "-") .. " 남음"
        end
        self.goalBannerLbl:SetText("★ 현재 " .. lvlTxt .. " 골드 파밍 가이드 · " .. goldTxt)
    end

    if self.pricedOnlyBtn and self.pricedOnlyBtn._label then
        self.pricedOnlyBtn._label:SetText(self.pricedOnly and "시세만*" or "시세만")
    end
    if self.subFilterBtn and self.subFilterBtn._label then
        if self.activeTab == "fish" then
            self.subFilterBtn._label:SetText(self.mySkillOnly and "내 숙련만*" or "내 숙련만")
        else
            self.subFilterBtn._label:SetText(self.ownedOnly and "보유만*" or "보유만")
        end
    end

    local items = {}
    local statusMsg = ""
    local root = _G.ForeverSuiteData or {}
    local packs = root.packs or {}

    if self.activeTab == "recommend" and ggm then
        local recs, meta = ggm.BuildLevelRecommendations({
            level = pLevel,
            bracketId = self.bracketId,
            faction = pFaction,
            tagFilter = self.tagFilter,
            query = self.lastQuery,
            getPriceFn = getPrice,
            currentCopper = curMoney,
            goalCopper = goalSpec.copper,
        })
        for rankIdx, r in ipairs(recs) do
            local rightStr
            if r.hasPrice then
                local pStr = tostring(FormatCopperShort(r.bestPriceCopper))
                local needTxt = ""
                if r.mountAchieved then
                    needTxt = " · 말 달성"
                elseif type(r.mountUnitsNeeded) == "number" and r.mountUnitsNeeded > 0 then
                    local cntStr = (ggm and type(ggm.FormatCount) == "function" and ggm.FormatCount(r.mountUnitsNeeded)) or tostring(r.mountUnitsNeeded)
                    needTxt = " · 말 " .. cntStr .. "개"
                end
                rightStr = "경매 " .. pStr .. needTxt
            else
                rightStr = tostring(r.reqSkill or "추천 루트") .. " · 클릭 /way"
            end
            local iconTex = (type(r.bestItemID) == "number" and ns.Api.GameAdapters.GetItemIconSafe(r.bestItemID))
                or CategoryIcon(r.category)
            items[#items + 1] = {
                title = tostring(rankIdx) .. ". [" .. tostring(r.tag) .. "] " .. tostring(r.title),
                rawTitle = r.title,
                subtitle = tostring(r.zone) .. " · " .. tostring(r.why),
                right = rightStr,
                icon = iconTex,
                itemID = r.bestItemID,
                itemIDs = r.itemIDs,
                unitCopper = r.bestPriceCopper,
                zone = r.zone,
                reqSkill = r.reqSkill,
                why = r.why,
                entry = r,
            }
        end
        local bLabel = (meta.bracketSpec and meta.bracketSpec.label) or meta.effectiveBracket
        local modeTxt = (self.bracketId == "auto") and ("자동 맞춤 (" .. bLabel .. ")") or (bLabel .. " 구간")
        local aucNote = (meta.pricedCount == 0)
            and "Auctionator [전체 검색] 1회 실행 시 실시간 시세 연동"
            or ("실시간 시세 " .. tostring(meta.pricedCount) .. "/" .. tostring(meta.totalCount) .. "건 반영")
        statusMsg = modeTxt .. " · " .. tostring(meta.totalCount) .. "개 추천 루트 · " .. aucNote .. " · 클릭 시 /way 3D 화살표 안내"

    elseif self.activeTab == "fish" and mrm then
        local fStat = ns.Api.GameAdapters.GetFishingStatusSafe and ns.Api.GameAdapters.GetFishingStatusSafe() or nil
        local mySkill = (self.mySkillOnly and fStat and type(fStat.skill) == "number" and fStat.skill > 0) and fStat.skill or nil
        local fishEntries = packs.fishing and packs.fishing.entries or {}
        local poolEntries = root.fishingPools and root.fishingPools.entries or {}
        local ranked, stats = mrm.BuildFishRankings(fishEntries, poolEntries, getPrice, getAge, {
            sortMode = "price_desc",
            maxSkill = mySkill,
            pricedOnly = self.pricedOnly,
            query = self.lastQuery,
        })
        if self.fishHintLbl then
            if stats.totalCount == 0 and (self.pricedOnly or self.mySkillOnly or self.lastQuery ~= "") then
                self.fishHintLbl:SetText("※ 필터/검색 조건에 맞는 어종이 없습니다 (시세만·내 숙련만 또는 검색어 확인)")
            elseif stats.pricedCount == 0 then
                self.fishHintLbl:SetText("※ Auctionator 시세 없음: 경매장에서 [전체 검색] 1회 실행 후 비싼 순 자동 정렬 (클릭: /way 낚시터)")
            else
                self.fishHintLbl:SetText("클릭: /way 낚시터 3D 화살표 안내 · Shift+클릭: 채팅 링크 · Auctionator 경매가 내림차순")
            end
        end
        for rankIdx, r in ipairs(ranked) do
            local rightStr = r.hasPrice and tostring(FormatCopperShort(r.unitCopper)) or "시세 없음"
            if r.hasPrice then
                local stackTxt = r.stack20Copper and (" (20묶 " .. tostring(FormatCopperShort(r.stack20Copper)) .. ")") or ""
                local gp = mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, r.unitCopper)
                local cntStr = (gp.unitsNeeded and ggm and type(ggm.FormatCount) == "function" and ggm.FormatCount(gp.unitsNeeded)) or (gp.unitsNeeded and tostring(gp.unitsNeeded))
                local needTxt = gp.achieved and " · 말 달성" or (cntStr and (" · 말 " .. cntStr .. "마리") or "")
                rightStr = rightStr .. stackTxt .. needTxt
            end
            local ageTag = mrm.FormatAgeTag(r.ageDays)
            local subParts = { "숙련 " .. tostring(r.minSkill or 0) }
            if r.zone ~= "" then subParts[#subParts + 1] = r.zone end
            if ageTag then subParts[#subParts + 1] = ageTag end
            items[#items + 1] = {
                title = tostring(rankIdx) .. ". " .. tostring(r.title),
                rawTitle = r.title,
                subtitle = table.concat(subParts, " · "),
                right = rightStr,
                icon = (type(r.itemID) == "number" and ns.Api.GameAdapters.GetItemIconSafe(r.itemID)) or "Interface\\Icons\\Trade_Fishing",
                itemID = r.itemID,
                unitCopper = r.unitCopper,
                zone = r.zone,
                reqSkill = "낚시 " .. tostring(r.minSkill or 0),
                entry = r,
            }
        end
        statusMsg = "비싼 물고기 랭킹 · 시세 확인 " .. tostring(stats.pricedCount) .. "/" .. tostring(stats.totalCount) .. "종 · 클릭 시 /way 낚시터 안내"

    elseif self.activeTab == "materials" and mrm then
        local mats = packs.prof_materials and packs.prof_materials.entries or {}
        local fishByItem = {}
        local fishEntries = packs.fishing and packs.fishing.entries or {}
        for _, fe in ipairs(fishEntries) do
            local fid = mrm.ResolveFishItemID(fe)
            if fid and not fishByItem[fid] then
                fishByItem[fid] = fe
            end
        end
        local ranked, stats = mrm.BuildMaterialRankings(
            mats,
            getPrice,
            getAge,
            function(iid)
                local link = ns.Api.GameAdapters.GetItemLinkSafe and ns.Api.GameAdapters.GetItemLinkSafe(iid) or nil
                if type(link) == "string" and link ~= "" then return link end
                return ns.Api.GameAdapters.GetItemNameSafe and ns.Api.GameAdapters.GetItemNameSafe(iid) or nil
            end,
            function(iid)
                if ns.Features.ProfessionPage and type(ns.Features.ProfessionPage.GetOwnedCountSummary) == "function" then
                    local owned = ns.Features.ProfessionPage:GetOwnedCountSummary(iid)
                    return owned
                end
                return 0
            end,
            {
                sortMode = "price_desc",
                kindFilter = self.kindFilter,
                pricedOnly = self.pricedOnly,
                ownedOnly = self.ownedOnly,
                query = self.lastQuery,
            }
        )
        for rankIdx, r in ipairs(ranked) do
            local rightStr = r.hasPrice and tostring(FormatCopperShort(r.unitCopper)) or "시세 없음"
            if r.hasPrice then
                local gp = mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, r.unitCopper)
                local cntStr = (gp.unitsNeeded and ggm and type(ggm.FormatCount) == "function" and ggm.FormatCount(gp.unitsNeeded)) or (gp.unitsNeeded and tostring(gp.unitsNeeded))
                local needTxt = gp.achieved and " · 말 달성" or (cntStr and (" · 말 " .. cntStr .. "개") or "")
                rightStr = rightStr .. needTxt
            end
            local ageTag = mrm.FormatAgeTag(r.ageDays)
            local subParts = { "분류: " .. tostring(r.kindLabel) }
            if r.owned > 0 then
                local ownVal = r.ownedTotalCopper and (" (총 " .. tostring(FormatCopperShort(r.ownedTotalCopper)) .. ")") or ""
                subParts[#subParts + 1] = "보유 " .. tostring(r.owned) .. "개" .. ownVal
            end
            if ageTag then subParts[#subParts + 1] = ageTag end
            local fishLink = fishByItem[r.itemID]
            if fishLink and type(fishLink.mapID) == "number" then
                subParts[#subParts + 1] = "클릭 /way"
            end
            items[#items + 1] = {
                title = tostring(rankIdx) .. ". " .. tostring(r.title) .. " [" .. tostring(r.kindLabel) .. "]",
                rawTitle = r.title,
                subtitle = table.concat(subParts, " · "),
                right = rightStr,
                icon = ns.Api.GameAdapters.GetItemIconSafe(r.itemID) or "Interface\\Icons\\INV_Misc_Coin_02",
                itemID = r.itemID,
                unitCopper = r.unitCopper,
                entry = fishLink,
            }
        end
        local ownSummary = (type(stats.totalOwnedValueCopper) == "number" and stats.totalOwnedValueCopper > 0)
            and (" · 보유 재료 추정가 " .. tostring(FormatCopperShort(stats.totalOwnedValueCopper))) or ""
        statusMsg = "비싼 재료 랭킹 · 시세 확인 " .. tostring(stats.pricedCount) .. "/" .. tostring(stats.totalCount) .. "종" .. ownSummary
    end

    local total = #items
    local maxOff = math_max(0, total - MAX_ROWS)
    self.scrollOffset = math_max(0, math_min(maxOff, self.scrollOffset))

    for i = 1, MAX_ROWS do
        local row = self.rows[i]
        local d = items[self.scrollOffset + i]
        if d then
            row:SetData({
                icon = d.icon,
                borderCol = T.BORDER.GOLD_SOFT,
                title = d.title,
                subtitle = d.subtitle,
                rightText = d.right,
                rightCol = T.TEXT.GOLD,
                sepCol = T.BORDER.SUBTLE,
            })
            row._entry = d.entry
            row._itemID = d.itemID
            row._title = d.rawTitle or d.title
            row._rowData = d
            row:Show()
        else
            row._entry = nil
            row._itemID = nil
            row._rowData = nil
            row:Hide()
        end
    end

    if self.emptyLbl then
        if total == 0 then
            self.emptyLbl:SetText("표시할 항목이 없습니다. 필터(시세만·내 숙련만·보유만)나 검색어를 확인하세요.")
            self.emptyLbl:Show()
        else
            self.emptyLbl:Hide()
        end
    end
    if self.scrollBar then
        self.scrollBar:SetMetrics(self.scrollOffset, MAX_ROWS, total)
    end
    if self.statusLbl then
        self.statusLbl:SetText(statusMsg)
    end
end

function GoldGuidePage:Build(parent)
    self.host = parent

    local hdr = W.SectionHeader(parent, "레벨별 빠른 골드 파밍 가이드 · 경매가 비싼 물고기·재료 시세 랭킹")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    local bannerCard = W.Card(parent, 760, 30)
    bannerCard:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -28)
    bannerCard:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -28)
    self.bannerCard = bannerCard

    local mountGoalBtn = W.MiniButton(bannerCard, "40말 100g", 90, 22, function()
        GoldGuidePage:CycleMountGoal()
    end, "탈것(말) 골드 목표 순환 (40말 100g / 60말 1000g / 10%할인)")
    mountGoalBtn:SetPoint("RIGHT", bannerCard, "RIGHT", -8, 0)
    self.mountGoalBtn = mountGoalBtn

    local goalBannerLbl = W.Label(bannerCard, "", "body", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    goalBannerLbl:SetPoint("LEFT", bannerCard, "LEFT", 10, 0)
    goalBannerLbl:SetPoint("RIGHT", mountGoalBtn, "LEFT", -8, 0)
    self.goalBannerLbl = goalBannerLbl

    local mainTabBar = W.PillBar(parent, {
        { value = "recommend", label = "내 레벨 추천 ★", width = 104 },
        { value = "fish",      label = "비싼 물고기 ★",  width = 96 },
        { value = "materials", label = "비싼 재료 ★",    width = 88 },
    }, self.activeTab, function(v)
        GoldGuidePage:SelectSubTab(v)
    end)
    mainTabBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -64)
    mainTabBar:SetWidth(304)
    self.mainTabBar = mainTabBar

    local tagFilterBar = W.PillBar(parent, {
        { value = "all",     label = "전체",      width = 46 },
        { value = "fishing", label = "낚시·어군", width = 70 },
        { value = "gather",  label = "채집",      width = 46 },
        { value = "mob",     label = "사냥·드랍", width = 70 },
    }, self.tagFilter, function(v)
        GoldGuidePage.tagFilter = v
        GoldGuidePage.scrollOffset = 0
        GoldGuidePage:Render()
    end)
    tagFilterBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 314, -64)
    tagFilterBar:SetWidth(256)
    self.tagFilterBar = tagFilterBar

    local pricedOnlyBtn = W.MiniButton(parent, "시세만", 58, 22, function()
        GoldGuidePage.pricedOnly = not GoldGuidePage.pricedOnly
        GoldGuidePage.scrollOffset = 0
        GoldGuidePage:Render()
    end, "Auctionator 경매 시세가 확인된 항목만 표시")
    pricedOnlyBtn:SetPoint("TOPLEFT", parent, "TOPLEFT", 314, -64)
    pricedOnlyBtn:Hide()
    self.pricedOnlyBtn = pricedOnlyBtn

    local subFilterBtn = W.MiniButton(parent, "내 숙련만", 76, 22, function()
        if GoldGuidePage.activeTab == "fish" then
            GoldGuidePage.mySkillOnly = not GoldGuidePage.mySkillOnly
        else
            GoldGuidePage.ownedOnly = not GoldGuidePage.ownedOnly
        end
        GoldGuidePage.scrollOffset = 0
        GoldGuidePage:Render()
    end, "물고기: 내 현재 숙련 이하만 / 재료: 보유 중인 재료만")
    subFilterBtn:SetPoint("LEFT", pricedOnlyBtn, "RIGHT", 6, 0)
    subFilterBtn:Hide()
    self.subFilterBtn = subFilterBtn

    local bracketBar = W.PillBar(parent, {
        { value = "auto",    label = "내 레벨(자동)", width = 94 },
        { value = "lv1_20",  label = "Lv 1~20",      width = 62 },
        { value = "lv21_35", label = "Lv 21~35",     width = 68 },
        { value = "lv36_45", label = "Lv 36~45",     width = 68 },
        { value = "lv46_55", label = "Lv 46~55",     width = 68 },
        { value = "lv56_60", label = "Lv 56~60",     width = 68 },
    }, self.bracketId, function(v)
        GoldGuidePage.bracketId = v
        GoldGuidePage.scrollOffset = 0
        GoldGuidePage:Render()
    end)
    bracketBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -94)
    bracketBar:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -94)
    self.bracketBar = bracketBar

    local kindBar = W.PillBar(parent, {
        { value = "all",     label = "전체",   width = 44 },
        { value = "fish",    label = "물고기", width = 52 },
        { value = "herb",    label = "약초",   width = 44 },
        { value = "ore",     label = "광석",   width = 44 },
        { value = "leather", label = "가죽",   width = 44 },
        { value = "cloth",   label = "옷감",   width = 44 },
        { value = "element", label = "원소",   width = 44 },
        { value = "enchant", label = "마부",   width = 44 },
        { value = "gem",     label = "보석",   width = 44 },
        { value = "food",    label = "요리",   width = 44 },
        { value = "reagent", label = "시약",   width = 44 },
    }, self.kindFilter, function(v)
        GoldGuidePage.kindFilter = v
        GoldGuidePage.scrollOffset = 0
        GoldGuidePage:Render()
    end)
    kindBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -94)
    kindBar:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -94)
    kindBar:Hide()
    self.kindBar = kindBar

    local fishHintLbl = W.Label(parent, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    fishHintLbl:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, -98)
    fishHintLbl:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -4, -98)
    fishHintLbl:Hide()
    self.fishHintLbl = fishHintLbl

    local listCard = W.Card(parent, 760, 408)
    listCard:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -124)
    listCard:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 24)
    if type(listCard.EnableMouseWheel) == "function" then
        listCard:EnableMouseWheel(true)
        listCard:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            GoldGuidePage.scrollOffset = GoldGuidePage.scrollOffset + (delta > 0 and -3 or 3)
            GoldGuidePage:Render()
        end)
    end
    self.listCard = listCard

    for i = 1, MAX_ROWS do
        local row = W.IconRow(listCard, 36, function(btn)
            if type(btn._itemID) == "number" and ns.Api.GameAdapters.IsShiftDown() then
                ns.Api.GameAdapters.InsertItemChatLink(btn._itemID, btn._title)
                return
            end
            local e = btn._entry
            if type(e) == "table" and type(e.mapID) == "number" and type(e.x) == "number" and type(e.y) == "number" then
                local zoneTxt = (type(e.zone) == "string" and e.zone ~= "") and (" - " .. e.zone) or ""
                if ns.Features.NavigationHud and type(ns.Features.NavigationHud.SetTarget) == "function" then
                    local okNav, statusNav = ns.Features.NavigationHud:SetTarget(e.mapID, e.x, e.y, e.title)
                    if okNav == false then
                        ns.Api.SafeAPI.Print("골드 파밍 길안내 실패 (" .. tostring(statusNav or "UNAVAILABLE") .. "): " .. tostring(e.title))
                    else
                        ns.Api.SafeAPI.Print("골드 파밍 길안내: " .. tostring(e.title) .. zoneTxt)
                    end
                else
                    ns.Api.SafeAPI.Print("내비게이션 HUD가 비활성 상태입니다: " .. tostring(e.title) .. zoneTxt)
                end
            end
        end)
        row:SetTooltipHandler(ShowGoldGuideTooltip, HideGoldGuideTooltip)
        row:SetPoint("TOPLEFT", listCard, "TOPLEFT", 6, -(8 + (i - 1) * 38))
        row:SetPoint("TOPRIGHT", listCard, "TOPRIGHT", -16, -(8 + (i - 1) * 38))
        row:Hide()
        self.rows[i] = row
    end

    local emptyLbl = W.Label(listCard, "", "body", T.TEXT.MUTED, { justifyH = "CENTER", wordWrap = true })
    emptyLbl:SetPoint("CENTER", listCard, "CENTER", 0, 0)
    emptyLbl:SetWidth(520)
    emptyLbl:Hide()
    self.emptyLbl = emptyLbl

    local sb = W.ScrollBar(listCard, 380, function(newOff)
        GoldGuidePage.scrollOffset = newOff
        GoldGuidePage:Render()
    end)
    sb:SetPoint("TOPRIGHT", listCard, "TOPRIGHT", -3, -8)
    sb:SetPoint("BOTTOMRIGHT", listCard, "BOTTOMRIGHT", -3, 8)
    self.scrollBar = sb

    local st = W.Label(parent, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    st:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 2, 4)
    st:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -2, 4)
    self.statusLbl = st
end

function GoldGuidePage:OnShow()
    self:Render()
    ns.UI.CommandHub:RefreshStatusBar()
end

function GoldGuidePage:OnSearch(query)
    self.lastQuery = query or ""
    self.scrollOffset = 0
    self:Render()
end
