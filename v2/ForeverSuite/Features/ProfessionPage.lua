-- Module: Features/ProfessionPage.lua
-- Responsibility: ForeverSuite v3.0 13-Profession Guide Page (13 built-in WoW profession icons,
--                 W.ScrollText full leveling guides without truncation, W.IconRow recipes & trainers + W.ScrollBar).
-- Layer: Features (uses UI/Widgets + CompositeWidgets + Domain/ProfessionBrowserModel + Api/SafeAPI/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local type = type
local math_max = math.max
local math_min = math.min

local LEFT_ROWS = 13
local RIGHT_ROWS = 12
local MARKET_ROWS = 10

local ProfessionPage = {
    id = "professions",
    label = "전문기술",
    group = "life",
    host = nil,
    activeTab = "guide", -- guide | market | recipes | trainers | materials | picks | specs
    selectedProf = nil,
    rightOffset = 0,
    lastQuery = "",
    leftRows = {},
    rightRows = {},
    rightScrollBar = nil,
    shopListBtn = nil,
    matSortBtn = nil,
    mountGoalBtn = nil,
    marketModeBar = nil,
    marketPricedBtn = nil,
    marketSubFilterBtn = nil,
    marketSummaryLbl = nil,
    marketKindBar = nil,
    marketFishHintLbl = nil,
    materialsSortByPrice = true,
    marketMode = "fish", -- fish | materials
    marketKindFilter = "all",
    marketPricedOnly = false,
    marketMySkillOnly = false,
    marketOwnedOnly = false,
    mountGoalId = "mount40",
    lastFilteredMaterials = {},
    lastCooldownSyncAt = 0,
    announcedReadyAlts = false,
}
ns.Features.ProfessionPage = ProfessionPage

-- F5: Read-only bag & bank material cross-character ledger (zero Baganator/Syndicator UI conflict!)
-- Stores separate { bags = { [itemID]=qty }, bank = { [itemID]=qty } } buckets so consumed bag items drop cleanly
-- without overwriting known bank inventory, preserves legacy flat snapshots until a complete split scan succeeds,
-- and refuses to overwrite a bucket when a scan is partial/unavailable.
function ProfessionPage:RecordBagBankMaterials(includeBank)
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then return false end
    local pName = ns.Api.GameAdapters.GetPlayerName()
    if not pName then return false end
    local store = ns.Api.ProfileStore:GetState("altMaterials")
    if type(store) ~= "table" then store = {} end
    local prev = type(store[pName]) == "table" and store[pName] or {}
    local charRec
    if type(prev.bags) == "table" or type(prev.bank) == "table" or type(prev.legacy) == "table" then
        charRec = {
            bags = type(prev.bags) == "table" and prev.bags or {},
            bank = type(prev.bank) == "table" and prev.bank or {},
            legacy = type(prev.legacy) == "table" and prev.legacy or nil,
        }
    else
        local legacyCopy = {}
        local hasLegacy = false
        for k, v in pairs(prev) do
            if type(k) == "number" and type(v) == "number" and v > 0 then
                legacyCopy[k] = v
                hasLegacy = true
            end
        end
        charRec = {
            bags = {},
            bank = {},
            legacy = hasLegacy and legacyCopy or nil,
        }
    end
    local bagCounts, bagOk = ns.Api.GameAdapters.ScanBagsAndBankCounts(false)
    local updatedAny = false
    if type(bagCounts) == "table" and bagOk ~= false then
        charRec.bags = bagCounts
        updatedAny = true
    end
    if includeBank == true then
        if type(ns.Api.GameAdapters.ScanBankOnlyCounts) == "function" then
            local bankCounts, bankOk = ns.Api.GameAdapters.ScanBankOnlyCounts()
            if type(bankCounts) == "table" and bankOk ~= false then
                charRec.bank = bankCounts
                charRec.legacy = nil
                updatedAny = true
            end
        else
            local combined, combOk = ns.Api.GameAdapters.ScanBagsAndBankCounts(true)
            if type(combined) == "table" and combOk ~= false and bagOk ~= false then
                local bankOnly = {}
                for iid, tot in pairs(combined) do
                    local bq = (type(charRec.bags[iid]) == "number") and charRec.bags[iid] or 0
                    if type(tot) == "number" and tot > bq then
                        bankOnly[iid] = tot - bq
                    end
                end
                charRec.bank = bankOnly
                charRec.legacy = nil
                updatedAny = true
            end
        end
    end
    if not updatedAny then
        return false
    end
    store[pName] = charRec
    return ns.Api.ProfileStore:SetState("altMaterials", store) == true
end

function ProfessionPage:GetOwnedCountSummary(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then return 0, "" end
    -- Prefer official Syndicator cross-alt inventory when ready (zero duplicate scan!)
    local syn = ns.Bridges and ns.Bridges.Syndicator
    if syn and type(syn.GetItemInventory) == "function" then
        local info, status = syn:GetItemInventory(itemID)
        if status == "OK" and type(info) == "table" then
            local total = 0
            local parts = {}
            if type(info.characters) == "table" then
                for i = 1, #info.characters do
                    local c = info.characters[i]
                    if type(c) == "table" then
                        local q = (c.bags or 0) + (c.bank or 0) + (c.mail or 0) + (c.equipped or 0)
                        if q > 0 then
                            total = total + q
                            local cname = (type(c.character) == "string" and c.character ~= "") and c.character or ("캐릭" .. tostring(i))
                            parts[#parts + 1] = cname .. ":" .. tostring(q)
                        end
                    end
                end
            end
            if type(info.warband) == "number" and info.warband > 0 then
                total = total + info.warband
                parts[#parts + 1] = "전투부대:" .. tostring(info.warband)
            elseif type(info.warband) == "table" then
                local wb = 0
                for i = 1, #info.warband do
                    local w = info.warband[i]
                    if type(w) == "number" then wb = wb + w
                    elseif type(w) == "table" then wb = wb + (w.bank or 0) end
                end
                if wb > 0 then
                    total = total + wb
                    parts[#parts + 1] = "전투부대:" .. tostring(wb)
                end
            end
            return total, table.concat(parts, ", "), "SYNDICATOR"
        end
    end
    local store = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("altMaterials")
    if type(store) ~= "table" then return 0, "", "LOCAL" end
    local total = 0
    local parts = {}
    for charName, bagMap in pairs(store) do
        if type(bagMap) == "table" then
            local qty = 0
            if type(bagMap.bags) == "table" or type(bagMap.bank) == "table" or type(bagMap.legacy) == "table" then
                local bq = (type(bagMap.bags) == "table" and type(bagMap.bags[itemID]) == "number") and bagMap.bags[itemID] or 0
                local bk = (type(bagMap.bank) == "table" and type(bagMap.bank[itemID]) == "number") and bagMap.bank[itemID] or 0
                qty = bq + bk
                if type(bagMap.legacy) == "table" and type(bagMap.legacy[itemID]) == "number" and bagMap.legacy[itemID] > qty then
                    qty = bagMap.legacy[itemID]
                end
            elseif type(bagMap[itemID]) == "number" then
                qty = bagMap[itemID]
            end
            if qty > 0 then
                total = total + qty
                parts[#parts + 1] = tostring(charName) .. ":" .. tostring(qty)
            end
        end
    end
    return total, table.concat(parts, ", "), "LOCAL"
end

function ProfessionPage:CreateMissingShoppingList()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 경매장 쇼핑리스트를 생성할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    local auc = ns.Bridges and ns.Bridges.Auctionator
    if not (auc and type(auc.CreateShoppingList) == "function") then
        ns.Api.SafeAPI.Print("Auctionator 브리지가 비활성 상태입니다.")
        return false, "API_UNAVAILABLE"
    end
    local rows = self.lastFilteredMaterials
    if type(rows) ~= "table" or #rows == 0 then
        local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
        rows = packs.prof_materials and packs.prof_materials.entries or {}
    end
    local built = ns.Domain.ProfessionBrowserModel.BuildShoppingEntries(
        rows,
        function(iid)
            local owned = ProfessionPage:GetOwnedCountSummary(iid)
            return owned
        end,
        function(iid)
            return type(auc.GetAuctionPrice) == "function" and auc:GetAuctionPrice(iid) or nil
        end,
        function(iid)
            return ns.Api.GameAdapters.GetItemNameSafe and ns.Api.GameAdapters.GetItemNameSafe(iid) or nil
        end,
        40
    )
    if type(built) ~= "table" or type(built.searchStrings) ~= "table" or #built.searchStrings == 0 then
        ns.Api.SafeAPI.Print("부족한 재료 항목이 없거나 아이템 이름이 아직 캐시되지 않았습니다.")
        return false, "EMPTY"
    end
    local rawTitle = self.selectedProf and self.selectedProf.title
    local profLabel = (type(rawTitle) == "string" and rawTitle ~= "") and rawTitle or "전문기술"
    local listName = "ForeverSuite: " .. profLabel
    local ok, err = auc:CreateShoppingList(listName, built.searchStrings)
    if not ok then
        ns.Api.SafeAPI.Print("Auctionator 쇼핑리스트 생성 실패 (" .. tostring(err or "UNAVAILABLE") .. "). Auctionator 설치 여부를 확인하세요.")
        return false, err
    end
    local estTxt = (type(built.pricedCount) == "number" and built.pricedCount > 0
        and type(built.estimatedCopper) == "number" and built.estimatedCopper > 0
        and ns.Domain and ns.Domain.LedgerModel)
        and (" · 예상 경매가 " .. ns.Domain.LedgerModel.FormatCopper(built.estimatedCopper))
        or ""
    ns.Api.SafeAPI.Print("Auctionator 쇼핑리스트 생성 완료: [" .. listName .. "] (" .. tostring(#built.searchStrings) .. "종" .. estTxt .. ")")
    return true, built
end

-- Auto-record multi-day crafting cooldowns (Transmute 48h, Salt Shaker 72h, Mooncloth 96h).
-- Fail-closed: never overwrites existing timestamps on nil/secret/NaN/mono-unavailable reads.
-- Debounced (5s) & OOC-gated on spell/bag cooldown bursts; force-bypassed on PEW (announceReady=true) & PLAYER_LOGOUT (forceFlush=true).
function ProfessionPage:SyncAltCooldowns(announceReady, forceFlush)
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false, "READ_ONLY"
    end
    if (not announceReady) and (not forceFlush) and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local cdModel = ns.Domain and ns.Domain.AltCooldownModel
    if not cdModel then return false, "NO_MODEL" end
    local ga = ns.Api.GameAdapters
    local mono = ga.GetMonotonicTime and ga.GetMonotonicTime() or nil
    if type(mono) ~= "number" or mono ~= mono then
        return false, "UNAVAILABLE"
    end
    if (not announceReady) and (not forceFlush) and (mono - (self.lastCooldownSyncAt or 0)) < 5.0 then
        return false, "THROTTLED"
    end
    local nowUnix = ga.GetServerTimeSafe and ga.GetServerTimeSafe() or nil
    local charKey = ga.GetPlayerCharKeySafe and ga.GetPlayerCharKeySafe() or nil
    if not (nowUnix and charKey) then
        return false, "UNAVAILABLE"
    end
    self.lastCooldownSyncAt = mono

    local store = ns.Api.ProfileStore:GetState("altCooldowns")
    if type(store) ~= "table" then store = {} end
    local updated = false

    -- 1. Check known Transmute & Mooncloth spells (fail-closed: skip on nil/secret/disabled read)
    local spellIds = {}
    for sid in pairs(cdModel.SPELL_RECIPE_MAP or {}) do
        spellIds[#spellIds + 1] = sid
    end
    local known = ga.GetKnownSpellSet and ga.GetKnownSpellSet(spellIds) or {}
    local recipeRemaining = {}
    for sid, recipeId in pairs(cdModel.SPELL_RECIPE_MAP or {}) do
        if known[sid] then
            local st, dur, en
            if ga.GetSpellCooldownSafe then
                st, dur, en = ga.GetSpellCooldownSafe(sid)
            end
            local readOk = (type(st) == "number" and st == st and type(dur) == "number" and dur == dur)
            if readOk and en ~= false then
                local spec = cdModel.RECIPES and cdModel.RECIPES[recipeId]
                local maxDur = spec and spec.durationSec or nil
                local rem = cdModel.ComputeRemainingFromCooldown(st, dur, mono, maxDur)
                if rem ~= nil then
                    if recipeRemaining[recipeId] == nil or rem > recipeRemaining[recipeId] then
                        recipeRemaining[recipeId] = rem
                    end
                end
            end
        end
    end
    for recipeId, rem in pairs(recipeRemaining) do
        if cdModel.RecordRemaining(store, charKey, recipeId, rem, nowUnix) then
            updated = true
        end
    end

    -- 2. Check Salt Shaker (itemID 15846) if carried in bags (fail-closed: skip on nil/secret/disabled read)
    local shakerID = cdModel.SALT_SHAKER_ITEM_ID
    if type(shakerID) == "number" and ga.HasItemInBagsSafe and ga.HasItemInBagsSafe(shakerID) then
        local st, dur, en
        if ga.GetItemCooldownSafe then
            st, dur, en = ga.GetItemCooldownSafe(shakerID)
        end
        local readOk = (type(st) == "number" and st == st and type(dur) == "number" and dur == dur)
        if readOk and en ~= false then
            local spec = cdModel.RECIPES and cdModel.RECIPES.salt_shaker
            local maxDur = spec and spec.durationSec or nil
            local rem = cdModel.ComputeRemainingFromCooldown(st, dur, mono, maxDur)
            if rem ~= nil and cdModel.RecordRemaining(store, charKey, "salt_shaker", rem, nowUnix) then
                updated = true
            end
        end
    end

    if updated then
        ns.Api.ProfileStore:SetState("altCooldowns", store)
    end

    -- 3. Notify once per session if any OTHER alt has a multi-day crafting cooldown ready
    if announceReady and not self.announcedReadyAlts then
        local _, _, readyList = cdModel.CountReady(store, nowUnix)
        local otherReady = {}
        for i = 1, #(readyList or {}) do
            local r = readyList[i]
            if r.charKey ~= charKey then
                otherReady[#otherReady + 1] = tostring(r.charKey) .. "(" .. tostring(r.label) .. ")"
            end
        end
        if #otherReady > 0 then
            self.announcedReadyAlts = true
            ns.Api.SafeAPI.Print("[부캐 전문기술 쿨다운 완료] " .. table.concat(otherReady, ", "))
        end
    end

    return updated, store
end

local function ResolveProfIcon(title)
    if type(title) == "string" and T.ICON and T.ICON.PROF_TEX and T.ICON.PROF_TEX[title] then
        return T.ICON.PROF_TEX[title]
    end
    return "Interface\\Icons\\Trade_BlackSmithing"
end

local function FormatCopperShort(copper)
    if type(copper) ~= "number" or copper <= 0 then
        return nil
    end
    if ns.Domain and ns.Domain.LedgerModel and type(ns.Domain.LedgerModel.FormatCopper) == "function" then
        return ns.Domain.LedgerModel.FormatCopper(copper)
    end
    return tostring(copper) .. "c"
end

function ProfessionPage:GetMountGoalSpec()
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    if not mrm then
        return { id = "mount40", label = "40레벨 말 (100g)", shortLabel = "40말 100g", copper = 1000000 }
    end
    return mrm.MOUNT_GOALS[self.mountGoalId] or mrm.MOUNT_GOALS.mount40
end

function ProfessionPage:CycleMountGoal()
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local order = (mrm and mrm.MOUNT_GOAL_ORDER) or { "mount40", "mount60" }
    local nextIdx = 1
    for i = 1, #order do
        if order[i] == self.mountGoalId then
            nextIdx = (i % #order) + 1
            break
        end
    end
    self.mountGoalId = order[nextIdx]
    self:RenderRight()
    return self.mountGoalId
end

function ProfessionPage:SetMaterialsSortByPrice(enabled)
    self.materialsSortByPrice = (enabled == true)
    self.rightOffset = 0
    self:RenderRight()
    return self.materialsSortByPrice
end

function ProfessionPage:OpenMarketRank(mode, kindFilter)
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 경매 시세 랭킹 창을 열 수 없습니다. 비전투 후 다시 시도하세요.")
        return false, "IN_COMBAT"
    end
    if mode == "materials" or mode == "mat" or mode == "mats" then
        self.marketMode = "materials"
    elseif mode == "fish" then
        self.marketMode = "fish"
    end
    if type(kindFilter) == "string" and kindFilter ~= "" then
        self.marketKindFilter = kindFilter
        if self.marketKindBar and type(self.marketKindBar.SetValue) == "function" then
            self.marketKindBar:SetValue(kindFilter, true)
        end
    end
    if self.marketModeBar and type(self.marketModeBar.SetValue) == "function" then
        self.marketModeBar:SetValue(self.marketMode, true)
    end
    if ns.UI and ns.UI.CommandHub then
        local win = ns.UI.CommandHub:EnsureWindow()
        if win and type(win.Show) == "function" then
            win:Show()
        end
        ns.UI.CommandHub:SelectPage("professions", true)
    end
    return self:SelectSubTab("market")
end

function ProfessionPage:PrintTopMarketSummary(mode)
    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local auc = ns.Bridges and ns.Bridges.Auctionator
    if not mrm then return false end
    local targetMode = (mode == "materials" or mode == "mat") and "materials" or "fish"
    local curMoney = (ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function") and ns.Api.SafeAPI.GetPlayerMoney() or nil
    local goalSpec = self:GetMountGoalSpec()
    local getPrice = function(iid)
        return (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
    end

    if targetMode == "fish" then
        if not ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
        end
        local root = _G.ForeverSuiteData
        local fishEntries = root and root.packs and root.packs.fishing and root.packs.fishing.entries or {}
        local poolEntries = root and root.fishingPools and root.fishingPools.entries or {}
        local rows, stats = mrm.BuildFishRankings(fishEntries, poolEntries, getPrice, nil, {
            sortMode = "price_desc",
            pricedOnly = true,
        })
        if #rows == 0 then
            ns.Api.SafeAPI.Print("[시세 랭킹] Auctionator 물고기 시세가 없습니다. 경매장에서 Auctionator [전체 검색]을 1회 실행하세요.")
            return false
        end
        local parts = {}
        local lim = math_min(5, #rows)
        for i = 1, lim do
            local r = rows[i]
            local gp = mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, r.unitCopper)
            local needTxt = gp.achieved and "달성" or (gp.unitsNeeded and ("말 " .. tostring(gp.unitsNeeded) .. "마리") or "")
            parts[#parts + 1] = tostring(i) .. ") " .. tostring(r.title) .. " " .. tostring(FormatCopperShort(r.unitCopper))
                .. (needTxt ~= "" and ("(" .. needTxt .. ")") or "")
        end
        ns.Api.SafeAPI.Print("[비싼 물고기 Top " .. tostring(lim) .. " / " .. goalSpec.shortLabel .. "] " .. table.concat(parts, " | ")
            .. " (시세 " .. tostring(stats.pricedCount) .. "종)")
        return true
    else
        if not ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Profession")
        end
        local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
        local mats = packs.prof_materials and packs.prof_materials.entries or {}
        local rows, stats = mrm.BuildMaterialRankings(mats, getPrice, nil, function(iid)
            return ns.Api.GameAdapters.GetItemNameSafe and ns.Api.GameAdapters.GetItemNameSafe(iid) or nil
        end, nil, {
            sortMode = "price_desc",
            pricedOnly = true,
        })
        if #rows == 0 then
            ns.Api.SafeAPI.Print("[시세 랭킹] Auctionator 재료 시세가 없습니다. 경매장에서 Auctionator [전체 검색]을 1회 실행하세요.")
            return false
        end
        local parts = {}
        local lim = math_min(5, #rows)
        for i = 1, lim do
            local r = rows[i]
            parts[#parts + 1] = tostring(i) .. ") " .. tostring(r.title) .. "[" .. tostring(r.kindLabel) .. "] " .. tostring(FormatCopperShort(r.unitCopper))
        end
        ns.Api.SafeAPI.Print("[비싼 재료 Top " .. tostring(lim) .. "] " .. table.concat(parts, " | ")
            .. " (시세 " .. tostring(stats.pricedCount) .. "종)")
        return true
    end
end

function ProfessionPage:LayoutRightRows(topY, maxRows)
    local y0 = topY or 36
    for i = 1, RIGHT_ROWS do
        local row = self.rightRows[i]
        if row then
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", self.rightPane, "TOPLEFT", 6, -(y0 + (i - 1) * 35))
            row:SetPoint("TOPRIGHT", self.rightPane, "TOPRIGHT", -16, -(y0 + (i - 1) * 35))
            if i > (maxRows or RIGHT_ROWS) then
                row:Hide()
            end
        end
    end
    if self.rightScrollBar and self.rightPane then
        self.rightScrollBar:ClearAllPoints()
        self.rightScrollBar:SetPoint("TOPRIGHT", self.rightPane, "TOPRIGHT", -3, -y0)
        self.rightScrollBar:SetPoint("BOTTOMRIGHT", self.rightPane, "BOTTOMRIGHT", -3, 10)
    end
end

function ProfessionPage:SetMarketControlsVisible(showMarket)
    local isMatMode = (self.marketMode == "materials")
    if self.mountGoalBtn then
        if showMarket then self.mountGoalBtn:Show() else self.mountGoalBtn:Hide() end
    end
    if self.marketModeBar then
        if showMarket then self.marketModeBar:Show() else self.marketModeBar:Hide() end
    end
    if self.marketPricedBtn then
        if showMarket then self.marketPricedBtn:Show() else self.marketPricedBtn:Hide() end
    end
    if self.marketSubFilterBtn then
        if showMarket then self.marketSubFilterBtn:Show() else self.marketSubFilterBtn:Hide() end
    end
    if self.marketSummaryLbl then
        if showMarket then self.marketSummaryLbl:Show() else self.marketSummaryLbl:Hide() end
    end
    if self.marketKindBar then
        if showMarket and isMatMode then self.marketKindBar:Show() else self.marketKindBar:Hide() end
    end
    if self.marketFishHintLbl then
        if showMarket and (not isMatMode) then self.marketFishHintLbl:Show() else self.marketFishHintLbl:Hide() end
    end
end

function ProfessionPage:RenderRight()
    if not (self.host and self.guideBody and self.rightTitle) then return end
    for i = 1, RIGHT_ROWS do
        if self.rightRows[i] then self.rightRows[i]:Hide() end
    end
    self.guideBody:Hide()

    local isMarket = (self.activeTab == "market")
    local isMaterials = (self.activeTab == "materials")
    self:SetMarketControlsVisible(isMarket)

    if self.shopListBtn then
        if isMaterials then
            self.shopListBtn:Show()
        else
            self.shopListBtn:Hide()
        end
    end
    if self.matSortBtn then
        if isMaterials then
            self.matSortBtn:Show()
            if self.matSortBtn._label then
                self.matSortBtn._label:SetText(self.materialsSortByPrice and "비싼 순*" or "비싼 순")
            end
        else
            self.matSortBtn:Hide()
        end
    end

    if self.rightTitle and self.rightPane then
        self.rightTitle:ClearAllPoints()
        self.rightTitle:SetPoint("TOPLEFT", self.rightPane, "TOPLEFT", 12, -10)
        if isMaterials and self.matSortBtn then
            self.rightTitle:SetPoint("TOPRIGHT", self.matSortBtn, "TOPLEFT", -6, -3)
        elseif isMaterials and self.shopListBtn then
            self.rightTitle:SetPoint("TOPRIGHT", self.shopListBtn, "TOPLEFT", -8, -3)
        elseif isMarket and self.mountGoalBtn then
            self.rightTitle:SetPoint("TOPRIGHT", self.mountGoalBtn, "TOPLEFT", -8, -3)
        else
            self.rightTitle:SetPoint("TOPRIGHT", self.rightPane, "TOPRIGHT", -10, -10)
        end
    end

    local visibleCap = isMarket and MARKET_ROWS or RIGHT_ROWS
    self:LayoutRightRows(isMarket and 88 or 36, visibleCap)
    if self.rightScrollBar then self.rightScrollBar:SetMetrics(0, visibleCap, 0) end

    local p = self.selectedProf
    if (not isMarket) and (not p) then
        self.rightTitle:SetText("좌측에서 전문기술을 선택하세요")
        return
    end

    if not isMarket then
        self.rightTitle:SetText("★ " .. tostring(p.title) .. " (제조법 " .. tostring(p.recipeCount or 0) .. " · 교관 " .. tostring(p.npcCount or 0) .. ")")
    end

    if self.activeTab == "guide" then
        local parts = {}
        if type(p.summary) == "string" and p.summary ~= "" then parts[#parts + 1] = "■ 개요\n" .. p.summary end
        if type(p.startGuide) == "string" and p.startGuide ~= "" then parts[#parts + 1] = "\n■ 시작 방법\n" .. p.startGuide end
        if type(p.routesText) == "string" and p.routesText ~= "" then parts[#parts + 1] = "\n■ 숙련 구간별 육성 루트\n" .. p.routesText end
        if type(p.masterGuide) == "string" and p.masterGuide ~= "" then parts[#parts + 1] = "\n■ 대가(300) 안내\n" .. p.masterGuide end
        if type(p.tips) == "string" and p.tips ~= "" then parts[#parts + 1] = "\n■ 실전 팁\n" .. p.tips end
        self.guideBody:SetText(#parts > 0 and table.concat(parts, "\n") or "상단 탭에서 제조법과 교관 위치를 확인하세요.")
        self.guideBody:Show()
        return
    end

    local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
    local items = {}

    if isMarket then
        if not ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
            ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Profession")
        end
        local root = _G.ForeverSuiteData or {}
        packs = root.packs or {}
        local mrm = ns.Domain and ns.Domain.MarketRankModel
        local auc = ns.Bridges and ns.Bridges.Auctionator
        local getPrice = function(iid)
            return (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
        end
        local getAge = function(iid)
            return (auc and type(auc.GetAuctionAge) == "function") and auc:GetAuctionAge(iid) or nil
        end
        local curMoney = (ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function") and ns.Api.SafeAPI.GetPlayerMoney() or nil
        local goalSpec = self:GetMountGoalSpec()
        local baseGoal = mrm and mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, nil) or nil

        if self.mountGoalBtn and self.mountGoalBtn._label then
            self.mountGoalBtn._label:SetText(goalSpec.shortLabel)
        end
        if self.marketPricedBtn and self.marketPricedBtn._label then
            self.marketPricedBtn._label:SetText(self.marketPricedOnly and "시세만*" or "시세만")
        end
        if self.marketSubFilterBtn and self.marketSubFilterBtn._label then
            if self.marketMode == "fish" then
                self.marketSubFilterBtn._label:SetText(self.marketMySkillOnly and "내 숙련만*" or "내 숙련만")
            elseif self.marketMode == "craft" then
                self.marketSubFilterBtn._label:SetText("5%수수료")
            else
                self.marketSubFilterBtn._label:SetText(self.marketOwnedOnly and "보유만*" or "보유만")
            end
        end
        if self.marketSummaryLbl and baseGoal then
            if baseGoal.currentCopper == nil then
                self.marketSummaryLbl:SetText("보유 골드 확인 불가")
            else
                local curTxt = (baseGoal.currentCopper == 0) and "0c" or (FormatCopperShort(baseGoal.currentCopper) or "0c")
                local remTxt = baseGoal.achieved and "목표 달성!" or ("남음 " .. tostring(FormatCopperShort(baseGoal.remainingCopper) or "-"))
                self.marketSummaryLbl:SetText("보유 " .. curTxt
                    .. " (" .. tostring(baseGoal.percent) .. "%) · " .. remTxt)
            end
        end

        if self.marketMode == "fish" and mrm then
            local fStat = ns.Api.GameAdapters.GetFishingStatusSafe and ns.Api.GameAdapters.GetFishingStatusSafe() or nil
            local mySkill = (self.marketMySkillOnly and fStat and type(fStat.skill) == "number" and fStat.skill > 0) and fStat.skill or nil
            local fishEntries = packs.fishing and packs.fishing.entries or {}
            local poolEntries = root.fishingPools and root.fishingPools.entries or {}
            local ranked, stats = mrm.BuildFishRankings(fishEntries, poolEntries, getPrice, getAge, {
                sortMode = "price_desc",
                maxSkill = mySkill,
                pricedOnly = self.marketPricedOnly,
                query = self.lastQuery,
            })
            self.rightTitle:SetText("★ 경매 시세 랭킹 · 비싼 물고기 순 (" .. tostring(stats.pricedCount) .. "/" .. tostring(stats.totalCount) .. "종 시세 확인)")
            if self.marketFishHintLbl then
                if stats.totalCount == 0 and (self.marketPricedOnly or self.marketMySkillOnly or self.lastQuery ~= "") then
                    self.marketFishHintLbl:SetText("※ 현재 필터/검색 조건에 맞는 물고기가 없습니다 (시세만·내 숙련만 또는 검색어 확인)")
                elseif stats.pricedCount == 0 then
                    self.marketFishHintLbl:SetText("※ Auctionator 시세 없음: 경매장에서 [전체 검색] 1회 실행 후 자동 정렬 (클릭: /way 낚시터)")
                else
                    self.marketFishHintLbl:SetText("클릭: /way 낚시터 3D 화살표 즉시 안내 · Shift+클릭: 채팅 링크 · Auctionator 실시간 경매가 내림차순")
                end
            end
            for rankIdx, r in ipairs(ranked) do
                local priceStr = r.hasPrice and FormatCopperShort(r.unitCopper) or "시세 없음"
                local rightStr = priceStr
                if r.hasPrice then
                    local stackTxt = r.stack20Copper and (" (20묶 " .. tostring(FormatCopperShort(r.stack20Copper)) .. ")") or ""
                    local gp = mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, r.unitCopper)
                    local needTxt = ""
                    if gp.achieved then
                        needTxt = " · 말 달성"
                    elseif type(gp.unitsNeeded) == "number" and gp.unitsNeeded > 0 then
                        needTxt = " · 말 " .. tostring(gp.unitsNeeded) .. "마리"
                    end
                    rightStr = priceStr .. stackTxt .. needTxt
                end
                local ageTag = mrm.FormatAgeTag(r.ageDays)
                local subParts = { "숙련 " .. tostring(r.minSkill or 0) }
                if r.zone ~= "" then subParts[#subParts + 1] = r.zone end
                if ageTag then subParts[#subParts + 1] = ageTag end
                if type(r.mapID) == "number" and type(r.x) == "number" and type(r.y) == "number" then
                    subParts[#subParts + 1] = "클릭 /way"
                end
                items[#items + 1] = {
                    title = tostring(rankIdx) .. ". " .. tostring(r.title),
                    subtitle = table.concat(subParts, " · "),
                    right = rightStr,
                    icon = (type(r.itemID) == "number" and ns.Api.GameAdapters.GetItemIconSafe(r.itemID)) or "Interface\\Icons\\Trade_Fishing",
                    itemID = r.itemID,
                    entry = r,
                }
            end
        elseif self.marketMode == "craft" and ns.Domain and ns.Domain.CraftingProfitModel then
            local cpm = ns.Domain.CraftingProfitModel
            local safeGetPrice = nil
            if hasPriceSource and type(getPrice) == "function" then
                safeGetPrice = function(id)
                    local v = getPrice(id)
                    if ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(v) then return nil end
                    if type(v) ~= "number" or v ~= v or v <= 0 then return nil end
                    return v
                end
            end
            local ranked = cpm.RankProfitableRecipes(nil, safeGetPrice, {
                pricedOnly = self.marketPricedOnly,
                query = self.lastQuery,
            })
            local okCount = 0
            for _, entry in ipairs(ranked) do
                if entry.eval.status == "OK" then okCount = okCount + 1 end
            end
            self.rightTitle:SetText("★ 제작 수익률 랭킹 · 순이익 순 (" .. tostring(okCount) .. "/" .. tostring(#ranked) .. "건 시세 계산)")
            if self.marketFishHintLbl then
                if okCount == 0 then
                    self.marketFishHintLbl:SetText("※ Auctionator 시세 스캔 후 완제품·재료 원가(5% 수수료 차감) 순이익이 자동 계산됩니다")
                else
                    self.marketFishHintLbl:SetText("경매장 5% 수수료 반영 순이익 내림차순 · 미스캔 재료는 원가 날조 없이 시세 미확인 표기")
                end
            end
            for rankIdx, rowRec in ipairs(ranked) do
                local r = rowRec.recipe
                local ev = rowRec.eval
                local rightStr
                local subStr
                if ev.status == "OK" then
                    local sign = (ev.netProfit >= 0) and "+" or "-"
                    local absP = (ev.netProfit >= 0) and ev.netProfit or (-ev.netProfit)
                    local profTxt = (absP == 0) and "0c" or (FormatCopperShort(absP) or tostring(absP) .. "c")
                    local pctTxt = (type(ev.marginPct) == "number") and (" (" .. tostring(ev.marginPct) .. "%)") or ""
                    rightStr = sign .. profTxt .. pctTxt
                    subStr = tostring(r.prof) .. " " .. tostring(r.skill or 0)
                        .. " · 원가 " .. tostring(FormatCopperShort(ev.materialCost) or "-")
                        .. " → 판매 " .. tostring(FormatCopperShort(ev.outputPrice) or "-")
                else
                    rightStr = "시세 미확인"
                    local miss = (type(ev.missingItems) == "table" and #ev.missingItems > 0) and (" · 누락: " .. table.concat(ev.missingItems, ", ")) or ""
                    subStr = tostring(r.prof) .. " " .. tostring(r.skill or 0) .. " · 경매장 시세 스캔 필요" .. miss
                end
                items[#items + 1] = {
                    title = tostring(rankIdx) .. ". " .. tostring(r.title),
                    subtitle = subStr,
                    right = rightStr,
                    icon = ns.Api.GameAdapters.GetItemIconSafe(r.outputItemID),
                    itemID = r.outputItemID,
                    entry = r,
                }
            end
        elseif mrm then
            local mats = packs.prof_materials and packs.prof_materials.entries or {}
            -- Build fish coordinate lookup so fish items inside materials mode also support 1-click /way!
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
                    local owned = ProfessionPage:GetOwnedCountSummary(iid)
                    return owned
                end,
                {
                    sortMode = "price_desc",
                    kindFilter = self.marketKindFilter,
                    pricedOnly = self.marketPricedOnly,
                    ownedOnly = self.marketOwnedOnly,
                    query = self.lastQuery,
                }
            )
            self.rightTitle:SetText("★ 경매 시세 랭킹 · 비싼 재료 순 (" .. tostring(stats.pricedCount) .. "/" .. tostring(stats.totalCount) .. "종 시세 확인)")
            for rankIdx, r in ipairs(ranked) do
                local priceStr = r.hasPrice and FormatCopperShort(r.unitCopper) or "시세 없음"
                local rightStr = priceStr
                if r.hasPrice then
                    local gp = mrm.ComputeMountGoalProgress(curMoney, goalSpec.copper, r.unitCopper)
                    local needTxt = ""
                    if gp.achieved then
                        needTxt = " · 말 달성"
                    elseif type(gp.unitsNeeded) == "number" and gp.unitsNeeded > 0 then
                        needTxt = " · 말 " .. tostring(gp.unitsNeeded) .. "개"
                    end
                    rightStr = priceStr .. needTxt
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
                    subtitle = table.concat(subParts, " · "),
                    right = rightStr,
                    icon = ns.Api.GameAdapters.GetItemIconSafe(r.itemID) or ResolveProfIcon(p and p.title),
                    itemID = r.itemID,
                    entry = fishLink,
                }
            end
        end
    elseif self.activeTab == "recipes" then
        local list = ns.Domain.ProfessionBrowserModel.FilterRecipes(
            packs.professions and packs.professions.entries or {}, p, self.lastQuery
        )
        for _, r in ipairs(list) do
            items[#items + 1] = {
                title = tostring(r.title),
                subtitle = (r.note and r.note ~= "") and r.note or nil,
                right = (type(r.skill) == "number" and r.skill > 0) and ("숙련 " .. tostring(r.skill)) or "-",
                icon = (type(r.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(r.itemID) or ResolveProfIcon(p.title),
                itemID = r.itemID,
            }
        end
    elseif self.activeTab == "trainers" then
        local list = ns.Domain.ProfessionBrowserModel.FilterTrainers(
            packs.prof_trainers and packs.prof_trainers.entries or {}, p, self.lastQuery
        )
        for _, t in ipairs(list) do
            items[#items + 1] = {
                title = tostring(t.title),
                subtitle = (t.note and t.note ~= "") and t.note or "클릭하여 /way 교관 길안내",
                right = tostring(t.zone or ""),
                icon = "Interface\\Icons\\INV_Misc_Map_01",
                entry = t,
            }
        end
    elseif self.activeTab == "materials" then
        local mats = packs.prof_materials and packs.prof_materials.entries or {}
        local q = string.lower(tostring(self.lastQuery or ""))
        local auc = ns.Bridges and ns.Bridges.Auctionator
        local filteredMats = {}
        for _, m in ipairs(mats) do
            if type(m.itemID) == "number" and m.itemID > 0 then
                local totalOwned, whoStr, srcTag = self:GetOwnedCountSummary(m.itemID)
                local link = ns.Api.GameAdapters.GetItemLinkSafe(m.itemID)
                local label = (type(link) == "string" and link ~= "") and link or ("재료 #" .. tostring(m.itemID))
                local hay = string.lower(label .. " " .. tostring(m.kind or "") .. " " .. tostring(m.itemID))
                if q == "" or string.find(hay, q, 1, true) then
                    filteredMats[#filteredMats + 1] = m
                    local ahPrice = (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(m.itemID) or nil
                    local priceTxt = (type(ahPrice) == "number" and ahPrice > 0 and ns.Domain and ns.Domain.LedgerModel)
                        and (" · 경매 " .. ns.Domain.LedgerModel.FormatCopper(ahPrice)) or ""
                    local srcNote = (srcTag == "SYNDICATOR") and "Syndicator 부캐 합산" or "가방·은행·부캐"
                    items[#items + 1] = {
                        title = label,
                        subtitle = (whoStr ~= "" and ("보유 내역(" .. srcNote .. "): " .. whoStr)) or ("분류: " .. tostring(m.kind or "재료")),
                        right = ((totalOwned > 0) and ("보유 " .. tostring(totalOwned) .. "개") or "미보유") .. priceTxt,
                        icon = ns.Api.GameAdapters.GetItemIconSafe(m.itemID) or ResolveProfIcon(p.title),
                        itemID = m.itemID,
                        _rawMat = m,
                        _ahPrice = (type(ahPrice) == "number" and ahPrice > 0) and ahPrice or nil,
                        _seq = #items + 1,
                    }
                end
            end
        end
        if self.materialsSortByPrice then
            table.sort(items, function(a, b)
                local ap = a._ahPrice ~= nil
                local bp = b._ahPrice ~= nil
                if ap ~= bp then return ap end
                if ap and bp and a._ahPrice ~= b._ahPrice then
                    return a._ahPrice > b._ahPrice
                end
                return (a._seq or 0) < (b._seq or 0)
            end)
            local sortedMats = {}
            for i = 1, #items do
                if items[i]._rawMat then
                    sortedMats[#sortedMats + 1] = items[i]._rawMat
                end
            end
            filteredMats = sortedMats
        end
        self.lastFilteredMaterials = filteredMats
    elseif self.activeTab == "picks" then
        local picks = packs.prof_recommendations and packs.prof_recommendations.entries or {}
        local q = string.lower(tostring(self.lastQuery or ""))
        for _, pk in ipairs(picks) do
            local link = (type(pk.itemID) == "number") and ns.Api.GameAdapters.GetItemLinkSafe(pk.itemID) or nil
            local title = (type(link) == "string" and link ~= "") and link or ("추천 품목 #" .. tostring(pk.itemID or 0))
            local hay = string.lower(title .. " " .. tostring(pk.label or "") .. " " .. tostring(pk.reason or ""))
            if q == "" or string.find(hay, q, 1, true) then
                items[#items + 1] = {
                    title = "[" .. tostring(pk.label or "추천") .. "] " .. title,
                    subtitle = tostring(pk.reason or ""),
                    right = "Shift+클릭 링크",
                    icon = (type(pk.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(pk.itemID) or ResolveProfIcon(p.title),
                    itemID = pk.itemID,
                }
            end
        end
    elseif self.activeTab == "specs" then
        local specs = packs.prof_specializations and packs.prof_specializations.entries or {}
        local q = string.lower(tostring(self.lastQuery or ""))
        local matchedAny = false
        for _, sp in ipairs(specs) do
            if type(sp) == "table" and (not p or sp.profID == p.profID or sp.profName == p.title) then
                matchedAny = true
                break
            end
        end
        for _, sp in ipairs(specs) do
            if type(sp) == "table" and ((not matchedAny) or (not p) or sp.profID == p.profID or sp.profName == p.title) then
                local hay = string.lower(tostring(sp.title or "") .. " " .. tostring(sp.short or "") .. " " .. tostring(sp.note or ""))
                if q == "" or string.find(hay, q, 1, true) then
                    items[#items + 1] = {
                        title = tostring(sp.title or "전문화"),
                        subtitle = tostring(sp.short or sp.zone or ""),
                        right = "Lv." .. tostring(sp.level or 35) .. " · 숙련 " .. tostring(sp.skill or 200) .. (sp.mapID and " · /way" or ""),
                        icon = ResolveProfIcon(sp.profName or (p and p.title)),
                        entry = sp,
                    }
                end
            end
        end
    end

    local total = #items
    local maxOff = math_max(0, total - visibleCap)
    self.rightOffset = math_max(0, math_min(maxOff, self.rightOffset))
    for i = 1, visibleCap do
        local row = self.rightRows[i]
        local d = items[self.rightOffset + i]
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
            row._title = d.title
            row:Show()
        else
            row._entry = nil
            row._itemID = nil
            row:Hide()
        end
    end
    if self.rightScrollBar then
        self.rightScrollBar:SetMetrics(self.rightOffset, visibleCap, total)
    end
end

function ProfessionPage:RenderLeft()
    if not self.host then return end
    local ok = ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Profession")
    local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
    local guides = (ok and packs.prof_guides and packs.prof_guides.entries) or {}
    if (not self.selectedProf) and guides[1] then
        self.selectedProf = guides[1]
    end
    for i = 1, LEFT_ROWS do
        local row = self.leftRows[i]
        local p = guides[i]
        if p then
            local sel = (self.selectedProf and self.selectedProf.title == p.title)
            row._prof = p
            row:SetData({
                icon = ResolveProfIcon(p.title),
                borderCol = sel and T.BORDER.GOLD or T.BORDER.HAIRLINE,
                title = tostring(p.title),
                titleCol = sel and T.TEXT.GOLD or T.TEXT.PRIMARY,
                rightText = tostring(p.recipeCount or 0),
                rightCol = T.TEXT.MUTED,
                selected = sel,
            })
            row:Show()
        else
            row._prof = nil
            row:Hide()
        end
    end
    self:RenderRight()
end

function ProfessionPage:Build(parent)
    self.host = parent
    local hdr = W.SectionHeader(parent, "13대 전문기술 전용 가이드 (아이콘 목록 · 스크롤 육성 루트 · 제조법 · 교관)")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    local tabBar = W.PillBar(parent, {
        { value = "guide",     label = "육성 가이드", width = 76 },
        { value = "market",    label = "시세 랭킹",   width = 68 },
        { value = "recipes",   label = "제조법",      width = 54 },
        { value = "materials", label = "재료·은행",   width = 66 },
        { value = "picks",     label = "추천 품목",   width = 66 },
        { value = "trainers",  label = "교관·길안내", width = 76 },
        { value = "specs",     label = "전문화",      width = 52 },
    }, self.activeTab, function(v)
        ProfessionPage.activeTab = v
        ProfessionPage.rightOffset = 0
        ProfessionPage:RenderRight()
    end)
    tabBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 224, -28)
    tabBar:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -28)
    self.tabBar = tabBar

    local leftPane = W.Card(parent, 214, 470)
    leftPane:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    leftPane:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 14)
    for i = 1, LEFT_ROWS do
        local row = W.IconRow(leftPane, 34, function(btn)
            if btn._prof then
                ProfessionPage.selectedProf = btn._prof
                ProfessionPage.rightOffset = 0
                ProfessionPage:RenderLeft()
            end
        end)
        row:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -(6 + (i - 1) * 35))
        row:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -4, -(6 + (i - 1) * 35))
        self.leftRows[i] = row
    end

    local rightPane = W.Card(parent, 544, 470)
    self.rightPane = rightPane
    rightPane:SetPoint("TOPLEFT", leftPane, "TOPRIGHT", 10, 0)
    rightPane:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 14)
    if type(rightPane.EnableMouseWheel) == "function" then
        rightPane:EnableMouseWheel(true)
        rightPane:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            ProfessionPage.rightOffset = ProfessionPage.rightOffset + (delta > 0 and -3 or 3)
            ProfessionPage:RenderRight()
        end)
    end

    local shopListBtn = W.Button(rightPane, "부족 재료 쇼핑리스트", 136, 22, function()
        ProfessionPage:CreateMissingShoppingList()
    end, true)
    shopListBtn:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -10, -7)
    shopListBtn:Hide()
    self.shopListBtn = shopListBtn

    local matSortBtn = W.MiniButton(rightPane, "비싼 순*", 66, 22, function()
        ProfessionPage:SetMaterialsSortByPrice(not ProfessionPage.materialsSortByPrice)
    end, "경매가 비싼 순으로 정렬 전환")
    matSortBtn:SetPoint("RIGHT", shopListBtn, "LEFT", -6, 0)
    matSortBtn:Hide()
    self.matSortBtn = matSortBtn

    local mountGoalBtn = W.MiniButton(rightPane, "40말 100g", 88, 22, function()
        ProfessionPage:CycleMountGoal()
    end, "탈것(말) 골드 목표 순환 (40말 100g / 60말 1000g / 10%할인)")
    mountGoalBtn:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -10, -7)
    mountGoalBtn:Hide()
    self.mountGoalBtn = mountGoalBtn

    local marketModeBar = W.PillBar(rightPane, {
        { value = "fish",      label = "물고기",   width = 56 },
        { value = "materials", label = "재료",     width = 46 },
        { value = "craft",     label = "제작수익", width = 66 },
    }, self.marketMode, function(v)
        ProfessionPage.marketMode = v
        ProfessionPage.rightOffset = 0
        ProfessionPage:RenderRight()
    end)
    marketModeBar:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -34)
    marketModeBar:SetWidth(186)
    marketModeBar:Hide()
    self.marketModeBar = marketModeBar

    local marketPricedBtn = W.MiniButton(rightPane, "시세만", 52, 20, function()
        ProfessionPage.marketPricedOnly = not ProfessionPage.marketPricedOnly
        ProfessionPage.rightOffset = 0
        ProfessionPage:RenderRight()
    end, "Auctionator 경매 시세가 확인된 항목만 표시")
    marketPricedBtn:SetPoint("LEFT", marketModeBar, "RIGHT", 6, 0)
    marketPricedBtn:Hide()
    self.marketPricedBtn = marketPricedBtn

    local marketSubFilterBtn = W.MiniButton(rightPane, "내 숙련만", 72, 20, function()
        if ProfessionPage.marketMode == "fish" then
            ProfessionPage.marketMySkillOnly = not ProfessionPage.marketMySkillOnly
        else
            ProfessionPage.marketOwnedOnly = not ProfessionPage.marketOwnedOnly
        end
        ProfessionPage.rightOffset = 0
        ProfessionPage:RenderRight()
    end, "물고기: 내 현재 숙련 이하만 / 재료: 보유 중인 재료만")
    marketSubFilterBtn:SetPoint("LEFT", marketPricedBtn, "RIGHT", 4, 0)
    marketSubFilterBtn:Hide()
    self.marketSubFilterBtn = marketSubFilterBtn

    local marketSummaryLbl = W.Label(rightPane, "", "small", T.SEMANTIC.INFO, { justifyH = "RIGHT", wordWrap = false })
    marketSummaryLbl:SetPoint("LEFT", marketSubFilterBtn, "RIGHT", 6, 0)
    marketSummaryLbl:SetPoint("RIGHT", rightPane, "RIGHT", -10, 0)
    marketSummaryLbl:Hide()
    self.marketSummaryLbl = marketSummaryLbl

    local marketKindBar = W.PillBar(rightPane, {
        { value = "all",     label = "전체",   width = 40 },
        { value = "fish",    label = "물고기", width = 48 },
        { value = "herb",    label = "약초",   width = 38 },
        { value = "ore",     label = "광석",   width = 38 },
        { value = "leather", label = "가죽",   width = 38 },
        { value = "cloth",   label = "옷감",   width = 38 },
        { value = "element", label = "원소",   width = 38 },
        { value = "enchant", label = "마부",   width = 38 },
        { value = "gem",     label = "보석",   width = 38 },
        { value = "food",    label = "요리",   width = 38 },
        { value = "reagent", label = "시약",   width = 38 },
    }, self.marketKindFilter, function(v)
        ProfessionPage.marketKindFilter = v
        ProfessionPage.rightOffset = 0
        ProfessionPage:RenderRight()
    end)
    marketKindBar:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -60)
    marketKindBar:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -10, -60)
    marketKindBar:Hide()
    self.marketKindBar = marketKindBar

    local marketFishHintLbl = W.Label(rightPane, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    marketFishHintLbl:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 12, -64)
    marketFishHintLbl:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -12, -64)
    marketFishHintLbl:Hide()
    self.marketFishHintLbl = marketFishHintLbl

    self.rightTitle = W.Label(rightPane, "", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    self.rightTitle:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 12, -10)
    self.rightTitle:SetPoint("TOPRIGHT", shopListBtn, "TOPLEFT", -8, -3)

    self.guideBody = W.ScrollText(rightPane, 520, 420, { lineHeight = 18 })
    self.guideBody:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -36)
    self.guideBody:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -10, 10)

    for i = 1, RIGHT_ROWS do
        local row = W.IconRow(rightPane, 34, function(btn)
            if type(btn._itemID) == "number" and ns.Api.GameAdapters.IsShiftDown() then
                ns.Api.GameAdapters.InsertItemChatLink(btn._itemID, btn._title)
                return
            end
            local e = btn._entry
            if type(e) == "table" and type(e.mapID) == "number" and type(e.x) == "number" and type(e.y) == "number" then
                if ns.Features.NavigationHud then
                    ns.Features.NavigationHud:SetTarget(e.mapID, e.x, e.y, e.title)
                end
                local msgPrefix = (ProfessionPage.activeTab == "market") and "낚시터 위치 안내: " or "교관 위치 안내: "
                local extra = (e.zone and e.zone ~= "" and (" - " .. e.zone)) or (e.note and e.note ~= "" and (" - " .. e.note)) or ""
                ns.Api.SafeAPI.Print(msgPrefix .. tostring(e.title) .. extra)
                return
            end
        end)
        row:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 6, -(36 + (i - 1) * 35))
        row:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -16, -(36 + (i - 1) * 35))
        row:Hide()
        self.rightRows[i] = row
    end

    local rsb = W.ScrollBar(rightPane, 420, function(newOff)
        ProfessionPage.rightOffset = newOff
        ProfessionPage:RenderRight()
    end)
    rsb:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -3, -36)
    rsb:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -3, 10)
    self.rightScrollBar = rsb
end

function ProfessionPage:SelectSubTab(tabId)
    if type(tabId) ~= "string" or tabId == "" then return false end
    self.activeTab = tabId
    self.rightOffset = 0
    if self.tabBar and type(self.tabBar.SetValue) == "function" then
        self.tabBar:SetValue(tabId, true)
    end
    self:RenderRight()
    return true
end

function ProfessionPage:OnShow()
    self:RenderLeft()
    ns.UI.CommandHub:RefreshStatusBar()
end

function ProfessionPage:OnSearch(query)
    self.lastQuery = query or ""
    self.rightOffset = 0
    self:RenderRight()
end
