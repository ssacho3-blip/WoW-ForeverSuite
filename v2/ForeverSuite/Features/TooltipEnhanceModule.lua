-- Module: Features/TooltipEnhanceModule.lua
-- Responsibility: Zero-Taint Item/Spell ID, iLvl, vendor price, sell-protection badge, EN->KR item/clause translation,
--                 inline dungeon/BiS/profession-material source lookup, and Cursor-Anchored Tooltip option.
-- Layer: Features (delegates hooking to Blizzard/TooltipAdapter and formatting to Domain/TooltipModel).
local _, ns = ...
ns.Features = ns.Features or {}

local T = ns.UI.Tokens
local ipairs = ipairs
local type = type
local tostring = tostring

local TooltipEnhanceModule = {
    initialized = false,
    triedPacksLoad = false,
    _builtEpoch = -1,
    sourceIndex = nil,
    bisIndex = nil,
    bisSet = nil,
    profMatIndex = nil,
    itemTransMap = nil,
    clauseTransMap = nil,
    bossIndex = nil,
    bossLootByID = nil,
    _inUnitTooltip = false,
    anchorFrame = nil,
    targetQuestPill = nil,
}
ns.Features.TooltipEnhanceModule = TooltipEnhanceModule

local function ToneColor(tone)
    if tone == "GOLD" then return T.TEXT.GOLD end
    if tone == "WARN" then return T.SEMANTIC.WARN end
    if tone == "OK" then return T.SEMANTIC.SUCCESS end
    return T.TEXT.MUTED
end

local PROF_KIND_LABELS = {
    herb = "약초채집 · 연금술",
    gem = "광석 · 보석",
    leather = "무두질 · 가죽세공",
    food = "요리 재료",
    reagent = "전문기술 재료",
    cloth = "재봉술 · 응급치료",
    ore = "채광 · 대장/기공",
}

function TooltipEnhanceModule:EnsureIndexes()
    -- A1: Lazily load LoD tooltip source/translation packs once OOC so tooltips work from first login!
    local wantSources = ns.Api.ProfileStore:Get("ui", "tooltipItemSources") ~= false
    local wantTrans = ns.Api.ProfileStore:Get("ui", "tooltipTranslation") ~= false
    local wantBossDrops = ns.Api.ProfileStore:Get("ui", "tooltipBossDrops") ~= false
    if self.triedPacksLoad == false then
        self._loadedPackAddons = {}
        self._warmingInFlight = false
        self._indexCacheSig = nil
    end
    self._loadedPackAddons = self._loadedPackAddons or {}
    if not ns.Api.SafeAPI.InCombat() and not self._warmingInFlight then
        local pending = {}
        local wanted = {}
        if wantSources or wantBossDrops then
            wanted[#wanted + 1] = "ForeverSuite_Data_Dungeon"
            wanted[#wanted + 1] = "ForeverSuite_Data_BiS"
        end
        if wantSources then
            wanted[#wanted + 1] = "ForeverSuite_Data_Profession"
            wanted[#wanted + 1] = "ForeverSuite_Data_QuestExtra"
        end
        if wantTrans then
            wanted[#wanted + 1] = "ForeverSuite_Data_Items"
        end
        for _, packAddon in ipairs(wanted) do
            if not self._loadedPackAddons[packAddon] then
                pending[#pending + 1] = packAddon
            end
        end
        -- v6.6.0: Stagger LoD DataPack loads across frames (0.00s..0.20s) with OOC retry on combat skip
        if #pending > 0 then
            self.triedPacksLoad = true
            self._warmingInFlight = true
            local remaining = #pending
            local function FinishWarmStep(addonName, okLoad, loadStatus)
                if okLoad then
                    self._loadedPackAddons[addonName] = true
                    self._indexCacheSig = nil
                elseif loadStatus == "NOT_INSTALLED" or loadStatus == "DISABLED" or loadStatus == "LOAD_FAILED" then
                    self._loadedPackAddons[addonName] = loadStatus
                end
                remaining = remaining - 1
                if remaining <= 0 then
                    self._warmingInFlight = false
                end
            end
            for idx, packAddon in ipairs(pending) do
                if idx == 1 or type(ns.Api.SafeAPI.RunAfter) ~= "function" then
                    local okLoad, loadStatus = ns.Api.SafeAPI.LoadDataPack(packAddon)
                    FinishWarmStep(packAddon, okLoad == true, loadStatus)
                else
                    ns.Api.SafeAPI.RunAfter((idx - 1) * 0.05, function()
                        if ns.Api.SafeAPI.InCombat() then
                            FinishWarmStep(packAddon, false, "IN_COMBAT")
                            return
                        end
                        local okLoad, loadStatus = ns.Api.SafeAPI.LoadDataPack(packAddon)
                        FinishWarmStep(packAddon, okLoad == true, loadStatus)
                    end)
                end
            end
        end
    end
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    if type(packs) ~= "table" then return end
    local curEpoch = (ns.Api.DataHub and ns.Api.DataHub:GetEpoch()) or 0
    local function PackLen(p)
        return (type(p) == "table" and type(p.entries) == "table") and #p.entries or 0
    end
    local cacheSig = tostring(curEpoch)
        .. "|" .. (wantSources and "1" or "0")
        .. "|" .. (wantTrans and "1" or "0")
        .. "|" .. (wantBossDrops and "1" or "0")
        .. "|" .. tostring(PackLen(packs.dungeon_loot))
        .. "|" .. tostring(PackLen(packs.dungeon_bosses))
        .. "|" .. tostring(PackLen(packs.bis))
        .. "|" .. tostring(PackLen(packs.prof_materials))
        .. "|" .. tostring(PackLen(packs.item_translations))
        .. "|" .. tostring(PackLen(packs.bag_quest_items))
        .. "|" .. tostring(PackLen(packs.completed_quest_items))
    -- v6.6.0: Cache strictly by epoch + active settings + loaded pack counts (zero per-hover rebuilds, instant invalidation on staggered arrival)
    if self._indexCacheSig == cacheSig then
        return
    end
    self._indexCacheSig = cacheSig
    self._builtEpoch = curEpoch
    self.sourceIndex = nil
    self.bisIndex = nil
    self.bisSet = nil
    self.profMatIndex = nil
    self.itemTransMap = nil
    self.clauseTransMap = nil
    self.bagQuestIndex = nil
    self.completedQuestItemIndex = nil
    self.bossIndex = nil
    self.bossLootByID = nil

    if (not self.sourceIndex) and type(packs.dungeon_loot) == "table" and type(packs.dungeon_loot.entries) == "table" then
        local idx = {}
        for _, it in ipairs(packs.dungeon_loot.entries) do
            if type(it.itemID) == "number" and it.itemID > 0 then
                local src = (type(it.dungeon) == "string" and it.dungeon ~= "")
                    and (it.dungeon .. ((type(it.boss) == "string" and it.boss ~= "") and (" · " .. it.boss) or ""))
                    or nil
                if src then idx[it.itemID] = src end
            end
        end
        self.sourceIndex = idx
    end

    if (not self.bisIndex) and type(packs.bis) == "table" and type(packs.bis.entries) == "table" then
        local idx = {}
        local set = {}
        local byID = {}
        for _, it in ipairs(packs.bis.entries) do
            if type(it.itemID) == "number" and it.itemID > 0 then
                idx[it.itemID] = (type(it.acq) == "string" and it.acq ~= "") and it.acq or tostring(it.slot or "BiS")
                set[it.itemID] = true
                if not byID[it.itemID] then
                    byID[it.itemID] = it
                end
            end
        end
        self.bisIndex = idx
        self.bisSet = set
        self.bisItemByID = byID
    end

    if (not self.profMatIndex) and type(packs.prof_materials) == "table" and type(packs.prof_materials.entries) == "table" then
        local idx = {}
        for _, m in ipairs(packs.prof_materials.entries) do
            if type(m.itemID) == "number" and m.itemID > 0 then
                idx[m.itemID] = PROF_KIND_LABELS[m.kind] or tostring(m.kind or "재료")
            end
        end
        self.profMatIndex = idx
    end

    if (not self.itemTransMap) and type(packs.item_translations) == "table" and type(packs.item_translations.entries) == "table" then
        self.itemTransMap, self.clauseTransMap = ns.Domain.TooltipModel.BuildTranslationLookup(packs.item_translations.entries)
    end

    if (not self.bagQuestIndex) and type(packs.bag_quest_items) == "table" and type(packs.bag_quest_items.entries) == "table" then
        local idx = {}
        for _, bq in ipairs(packs.bag_quest_items.entries) do
            if type(bq.itemID) == "number" and bq.itemID > 0 and not idx[bq.itemID] then
                local lbl = tostring(bq.title or "")
                local zn = (type(bq.zone) == "string" and bq.zone ~= "") and (" (" .. bq.zone .. ")") or ""
                if lbl ~= "" then idx[bq.itemID] = lbl .. zn end
            end
        end
        self.bagQuestIndex = idx
    end

    if (not self.completedQuestItemIndex) and type(packs.completed_quest_items) == "table" and type(packs.completed_quest_items.entries) == "table" then
        local idx = {}
        for _, cq in ipairs(packs.completed_quest_items.entries) do
            if type(cq.itemID) == "number" and cq.itemID > 0 and type(cq.questsCsv) == "string" and cq.questsCsv ~= "" then
                local qids = {}
                for qStr in string.gmatch(cq.questsCsv, "%d+") do
                    local qn = tonumber(qStr)
                    if qn and qn > 0 then qids[#qids + 1] = qn end
                end
                if #qids > 0 then
                    idx[cq.itemID] = { questIDs = qids, count = #qids, questNames = tostring(cq.questNames or "") }
                end
            end
        end
        self.completedQuestItemIndex = idx
    end

    if wantBossDrops and ns.Domain and ns.Domain.DungeonChecklistModel
        and type(packs.dungeon_bosses) == "table" and type(packs.dungeon_bosses.entries) == "table"
    then
        local mergedBosses = packs.dungeon_bosses.entries
        if ns.Domain.DungeonBrowserModel and type(ns.Domain.DungeonBrowserModel.MergeBosses) == "function" then
            mergedBosses = ns.Domain.DungeonBrowserModel.MergeBosses(
                packs.dungeon_bosses.entries,
                packs.raid_t1_bosses and packs.raid_t1_bosses.entries or nil,
                packs.raid_t1_overrides and packs.raid_t1_overrides.entries or nil
            )
        end
        self.bossIndex = ns.Domain.DungeonChecklistModel.BuildBossIndex(mergedBosses)
        if type(packs.dungeon_loot) == "table" and type(packs.dungeon_loot.entries) == "table" and ns.Domain.DungeonBrowserModel then
            self.bossLootByID = ns.Domain.DungeonBrowserModel.IndexLootByItemID(packs.dungeon_loot.entries)
        end
    end
end

function TooltipEnhanceModule:InvalidateEquippedGearCache()
    self._cachedEquippedSnap = nil
    self._cachedEquippedSnapFn = nil
end

function TooltipEnhanceModule:GetCachedEquippedGearSnapshot()
    local fn = ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.GetEquippedGearSnapshot
    if type(fn) ~= "function" then
        return nil
    end
    if self._cachedEquippedSnap and self._cachedEquippedSnapFn == fn then
        return self._cachedEquippedSnap
    end
    local snap = fn()
    if type(snap) == "table" and snap.readable == true then
        self._cachedEquippedSnap = snap
        self._cachedEquippedSnapFn = fn
    end
    return snap
end

function TooltipEnhanceModule:OnItemTooltip(tooltip, itemID)
    if ns.Api.ProfileStore:Get("ui", "enhanceTooltips") == false then
        return 0
    end
    self:EnsureIndexes()
    local sellPrice = ns.Api.GameAdapters.GetItemSellPrice(itemID)
    local itemLevel = ns.Api.GameAdapters.GetItemLevel(itemID)
    local protected = ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2 and ns.Api.ProfileStore.db.v2.protectedItems

    local wantSources = ns.Api.ProfileStore:Get("ui", "tooltipItemSources") ~= false
    local wantTrans = ns.Api.ProfileStore:Get("ui", "tooltipTranslation") ~= false

    local dropSource = wantSources and self.sourceIndex and self.sourceIndex[itemID] or nil
    local bisNote = wantSources and self.bisIndex and self.bisIndex[itemID] or nil
    local profMatTag = wantSources and self.profMatIndex and self.profMatIndex[itemID] or nil
    local koTrans = wantTrans and self.itemTransMap and self.itemTransMap[itemID] or nil
    local starterRec = (wantSources and ns.Features.QuestExtraModule) and ns.Features.QuestExtraModule:GetStarterHintForItem(itemID) or nil
    local starterHint = starterRec and ("퀘스트 #" .. tostring(starterRec.questsCsv or "") .. ((type(starterRec.minLevel) == "number" and starterRec.minLevel > 0) and (" · Lv." .. tostring(starterRec.minLevel) .. "+") or "")) or nil
    local bagQuestHint = wantSources and self.bagQuestIndex and self.bagQuestIndex[itemID] or nil
    local completedQuestCleanup = nil
    if wantSources and self.completedQuestItemIndex and self.completedQuestItemIndex[itemID] then
        local cqRec = self.completedQuestItemIndex[itemID]
        local cnt = (type(cqRec) == "table" and type(cqRec.count) == "number" and cqRec.count > 0) and cqRec.count or 0
        if cnt > 0 and type(cqRec.questIDs) == "table" then
            local allDone = true
            for i = 1, cnt do
                local qid = cqRec.questIDs[i]
                if type(qid) ~= "number" or qid ~= qid or qid < 1 or math.floor(qid) ~= qid or ns.Api.GameAdapters.IsQuestCompleted(qid) ~= true then
                    allDone = false
                    break
                end
            end
            if allDone then
                completedQuestCleanup = (cqRec.questNames ~= "" and (cqRec.questNames .. " · 정리 가능") or "안전하게 정리 가능")
            end
        end
    end

    local yieldVendorPrice = (ns.Bridges and ns.Bridges.BridgeHost
        and type(ns.Bridges.BridgeHost.IsFeatureYielded) == "function"
        and ns.Bridges.BridgeHost:IsFeatureYielded("tooltip_vendor_price"))
        or (ns.Bridges and ns.Bridges.Auctionator
            and type(ns.Bridges.Auctionator.ShouldYieldTooltipVendorPrice) == "function"
            and ns.Bridges.Auctionator:ShouldYieldTooltipVendorPrice())
        or false

    local altOwnedText = nil
    local altOwnedLabel = nil
    local syn = ns.Bridges and ns.Bridges.Syndicator
    if syn and type(syn.GetTotalItemCount) == "function" then
        local totalOwned, synStatus = syn:GetTotalItemCount(itemID)
        if synStatus == "OK" and type(totalOwned) == "number" and totalOwned > 0 then
            altOwnedText = "총 " .. tostring(totalOwned) .. "개"
            altOwnedLabel = "부캐 보유 (Syndicator)"
        end
    end
    if not altOwnedText and ns.Domain and ns.Domain.AltInventoryModel
        and type(ns.Domain.AltInventoryModel.FindItemAcrossAlts) == "function"
    then
        local store = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("altLedger")
        local curKey = ns.Domain.AltInventoryModel.MakeCharKey(
            ns.Api.GameAdapters.GetPlayerName and ns.Api.GameAdapters.GetPlayerName() or nil,
            ns.Api.SafeAPI.GetCanonicalRealm and ns.Api.SafeAPI.GetCanonicalRealm() or nil
        )
        local found = ns.Domain.AltInventoryModel.FindItemAcrossAlts(store, itemID, {
            currentCharKey = curKey,
            requireOtherAlt = true,
        })
        if found then
            altOwnedText = ns.Domain.AltInventoryModel.FormatAltHoldersLine(found)
            altOwnedLabel = "부캐 보유"
        end
    end

    local upgradeHint = nil
    local specUpgradeHint = nil
    local eqSnap = nil
    local pCls = ns.Api.GameAdapters.GetPlayerClass and ns.Api.GameAdapters.GetPlayerClass() or nil
    local pLvl = ns.Api.GameAdapters.GetPlayerLevel and ns.Api.GameAdapters.GetPlayerLevel() or nil
    if ns.Api.ProfileStore:Get("ui", "tooltipUpgradeArrow") ~= false
        and type(itemLevel) == "number" and itemLevel > 0
        and ns.Domain.TooltipModel and type(ns.Domain.TooltipModel.EvaluateItemUpgrade) == "function"
    then
        local eqMeta = ns.Api.GameAdapters.GetItemEquipMetaSafe and ns.Api.GameAdapters.GetItemEquipMetaSafe(itemID) or nil
        if type(eqMeta) == "table" and eqMeta.equipLoc and eqMeta.equipLoc ~= "" then
            eqSnap = self:GetCachedEquippedGearSnapshot()
            upgradeHint = ns.Domain.TooltipModel.EvaluateItemUpgrade(eqMeta, itemLevel, eqSnap, pCls, pLvl)
        end
    end

    -- v7.0.0 (A6): 27-Spec Tooltip Upgrade Evaluator (C_Secrets-safe, suppresses already-equipped items, compares weaker dual slot)
    if ns.Api.ProfileStore:Get("ui", "tooltipUpgradeArrow") ~= false
        and (not ns.Api.SafeAPI.IsSecret(itemID)) and type(itemID) == "number" and itemID > 0
        and self.bisItemByID and self.bisItemByID[itemID]
        and ns.Domain.BiSBrowserModel and type(ns.Domain.BiSBrowserModel.EvaluateSpecUpgradeForItem) == "function"
    then
        local candBis = self.bisItemByID[itemID]
        local eqBis = nil
        local alreadyEquipped = false
        local activeRole = nil
        if ns.Features.BiSBrowserPage and type(ns.Features.BiSBrowserPage.selectedRole) == "string" then
            activeRole = ns.Features.BiSBrowserPage.selectedRole
        end
        local slotNum = ns.Domain.BiSBrowserModel.ResolveEquipSlot(candBis)
        if type(slotNum) == "number" and slotNum > 0 then
            eqSnap = eqSnap or self:GetCachedEquippedGearSnapshot()
            local slotsToCheck = { slotNum }
            if slotNum == 11 then slotsToCheck = { 11, 12 }
            elseif slotNum == 13 then slotsToCheck = { 13, 14 } end
            local evalRole = activeRole or ns.Domain.BiSBrowserModel.GetDefaultRoleForClass(pCls)
            local weakestScore = nil
            for _, sId in ipairs(slotsToCheck) do
                local phys = eqSnap and eqSnap.physicalSlots and eqSnap.physicalSlots[sId]
                if type(phys) == "table" and type(phys.itemID) == "number" and phys.itemID > 0 then
                    if phys.itemID == itemID then
                        alreadyEquipped = true
                        break
                    end
                    local b = self.bisItemByID[phys.itemID]
                    if b and evalRole then
                        local sc = ns.Domain.BiSBrowserModel.ScoreItemForSpec(b, evalRole)
                        if weakestScore == nil or sc < weakestScore then
                            weakestScore = sc
                            eqBis = b
                        end
                    end
                end
            end
        end
        if not alreadyEquipped then
            specUpgradeHint = ns.Domain.BiSBrowserModel.EvaluateSpecUpgradeForItem(candBis, eqBis, pCls, activeRole)
        end
    end

    local lines = ns.Domain.TooltipModel.BuildItemLines(itemID, sellPrice, 1, protected, {
        showItemID = true,
        showVendorPrice = not yieldVendorPrice,
        itemLevel = itemLevel,
        upgradeHint = upgradeHint,
        specUpgradeHint = specUpgradeHint,
        showSpecialMeta = wantSources,
        dropSource = dropSource,
        isBiS = (bisNote ~= nil),
        bisNote = bisNote,
        profMaterialTag = profMatTag,
        koTranslation = koTrans,
        questStarterHint = starterHint,
        bagQuestHint = bagQuestHint,
        completedQuestCleanup = completedQuestCleanup,
        altOwnedText = altOwnedText,
        altOwnedLabel = altOwnedLabel,
    })
    local added = 0
    for _, ln in ipairs(lines) do
        if ns.Blizzard.TooltipAdapter.AddLine(tooltip, ln.left, ln.right, ToneColor(ln.tone)) then
            added = added + 1
        end
    end
    -- S2: Personal Gear-Hunt Wishlist gold badge on matching item tooltips
    if ns.Features.GearWishlistModule and type(ns.Features.GearWishlistModule.GetActiveEntry) == "function" then
        local wish = ns.Features.GearWishlistModule:GetActiveEntry(itemID)
        if wish then
            local srcSuffix = (type(wish.source) == "string" and wish.source ~= "") and (" (" .. wish.source .. ")") or ""
            if ns.Blizzard.TooltipAdapter.AddLine(tooltip, "★ 장비 사냥 목표 (Wishlist)" .. srcSuffix, nil, T.TEXT.GOLD) then
                added = added + 1
            end
        end
    end
    -- A4: Tier 1 Raid epic disenchant hint (Malleable Essence of Nature / 유연한 자연의 정수 #274030)
    local t1Quality = nil
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetItemEquipMetaSafe) == "function" then
        local eqMeta = ns.Api.GameAdapters.GetItemEquipMetaSafe(itemID)
        if type(eqMeta) == "table" and type(eqMeta.quality) == "number" then
            t1Quality = eqMeta.quality
        end
    end
    if type(t1Quality) == "number" and t1Quality == 4 and type(itemLevel) == "number" and itemLevel >= 65 then
        local srcTxt = tostring(dropSource or bisNote or "")
        if srcTxt:find("지하", 1, true) or srcTxt:find("하이잘", 1, true) or srcTxt:find("Barrow", 1, true) or srcTxt:find("Hyjal", 1, true) then
            if ns.Blizzard.TooltipAdapter.AddLine(tooltip, "마력 추출: 유연한 자연의 정수 (T1 제작 재료)", nil, T.SEMANTIC.SUCCESS) then
                added = added + 1
            end
        end
    end
    if wantTrans and self.clauseTransMap then
        added = added + ns.Blizzard.TooltipAdapter.TranslateVisibleLines(tooltip, function(rawLine)
            return TooltipEnhanceModule:TranslateClause(rawLine)
        end)
    end
    return added
end

function TooltipEnhanceModule:OnSpellTooltip(tooltip, spellID)
    if ns.Api.ProfileStore:Get("ui", "enhanceTooltips") == false then
        return 0
    end
    local lines = ns.Domain.TooltipModel.BuildSpellLines(spellID, true)
    local added = 0
    for _, ln in ipairs(lines) do
        if ns.Blizzard.TooltipAdapter.AddLine(tooltip, ln.left, ln.right, ToneColor(ln.tone)) then
            added = added + 1
        end
    end
    return added
end

function TooltipEnhanceModule:TranslateClause(enText)
    self:EnsureIndexes()
    return ns.Domain.TooltipModel.TranslateClause(enText, self.clauseTransMap)
end

function TooltipEnhanceModule:EnsureTooltipAnchor()
    if self.anchorFrame then
        return self.anchorFrame
    end
    local W = ns.UI and ns.UI.Widgets
    if not (W and type(W.HudContainer) == "function") then
        return nil
    end
    local frame = W.HudContainer("ForeverSuiteTooltipAnchor", 128, 36)
    if type(frame.SetFrameStrata) == "function" then
        frame:SetFrameStrata(T.ELEVATION.L0_HUD)
    end
    if type(frame.EnableMouse) == "function" then
        frame:EnableMouse(false)
    end
    frame:Hide()
    self.anchorFrame = frame
    -- Migrate untouched legacy center-blocking default (CENTER +80, +24) to lower-right-center sightline-safe default (BOTTOM +140, 212)
    local savedLayout = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("tooltipAnchor")
    if type(savedLayout) == "table"
        and savedLayout.point == "CENTER"
        and savedLayout.x == 80 and savedLayout.y == 24
        and (savedLayout.scale == nil or savedLayout.scale == 1.0)
    then
        ns.Api.ProfileStore:SetLayout("tooltipAnchor", {
            point = "BOTTOM",
            relPoint = "BOTTOM",
            x = 140,
            y = 212,
            scale = 1.0,
        })
    end
    if ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.Register) == "function" then
        ns.UI.HudLayout:Register("tooltipAnchor", frame, {
            point = "BOTTOM",
            relPoint = "BOTTOM",
            x = 140,
            y = 212,
        }, "대상·퀘스트 툴팁/박스")
    end
    return frame
end

function TooltipEnhanceModule:ResolveTooltipAnchor()
    local ps = ns.Api and ns.Api.ProfileStore
    if ps and ps:Get("ui", "cursorTooltip") == true then
        return { mode = "cursor", fallbackFrame = self:EnsureTooltipAnchor() }
    end
    local mode = (ps and ps:Get("ui", "tooltipAnchorMode")) or "anchor"
    if mode == "cursor" then
        return { mode = "cursor", fallbackFrame = self:EnsureTooltipAnchor() }
    elseif mode == "anchor" then
        return { mode = "anchor", frame = self:EnsureTooltipAnchor() }
    end
    return false
end

function TooltipEnhanceModule:OnUnitTooltip(tooltip, unit, existingLines)
    if self._inUnitTooltip then
        return 0
    end
    if ns.Api.ProfileStore:Get("ui", "enhanceTooltips") == false then
        return 0
    end
    self._inUnitTooltip = true
    local okRun, res = pcall(function()
        return self:_OnUnitTooltipInner(tooltip, unit, existingLines)
    end)
    self._inUnitTooltip = false
    return okRun and res or 0
end

function TooltipEnhanceModule:_OnUnitTooltipInner(tooltip, unit, existingLines)
    local ctx = ns.Api.GameAdapters.GetUnitQuestContext and ns.Api.GameAdapters.GetUnitQuestContext(unit) or nil
    if not ctx or ctx.isPlayer then
        return 0
    end
    local activeQuests = ns.Api.SafeAPI.CollectQuestLog()
    local matches = ns.Domain.TooltipModel.MatchUnitQuestObjectives(ctx.name, activeQuests, {
        existingLines = existingLines,
        tooltipQuestLines = ctx.tooltipQuestLines,
        isBlizzRelated = ctx.isBlizzRelated,
        includeCompleted = false,
    })
    local added = 0
    local shownTitles = {}
    for _, m in ipairs(matches) do
        if not m.alreadyOnTooltip then
            if not shownTitles[m.questID] then
                shownTitles[m.questID] = true
                if ns.Blizzard.TooltipAdapter.AddLine(tooltip, "★ 퀘스트: " .. m.title, nil, T.TEXT.GOLD) then
                    added = added + 1
                end
            end
            local col = m.finished and T.SEMANTIC.SUCCESS or T.TEXT.PRIMARY
            local rightTxt = m.finished and "완료" or nil
            if ns.Blizzard.TooltipAdapter.AddLine(tooltip, "  · " .. m.objectiveText, rightTxt, col) then
                added = added + 1
            end
        end
    end
    if added == 0 and #matches == 0 and ctx.isBlizzRelated then
        -- Blizzard server confirmed this mob belongs to an active quest, but native tooltip had no matching line
        local hasAnyBlizzQuestLine = false
        for _, ln in ipairs(existingLines or {}) do
            if type(ln) == "string" and string.find(ln, "%d+/%d+") then
                hasAnyBlizzQuestLine = true
                break
            end
        end
        if not hasAnyBlizzQuestLine then
            if ns.Blizzard.TooltipAdapter.AddLine(tooltip, "★ 진행 중인 퀘스트 관련 대상", nil, T.TEXT.GOLD) then
                added = added + 1
            end
        end
    end

    -- v6.10.0: Dungeon Boss Mouseover Tooltip (kill status + top class-relevant drops)
    if ns.Api.ProfileStore:Get("ui", "tooltipBossDrops") ~= false and ns.Domain and ns.Domain.DungeonChecklistModel then
        self:EnsureIndexes()
        local bIdx = self.bossIndex
        if type(bIdx) == "table" then
            local boss = (type(ctx.npcID) == "number" and ctx.npcID > 0) and bIdx.byNpcID[ctx.npcID] or nil
            if (not boss) and type(ctx.name) == "string" and ctx.name ~= "" then
                local comp = string.lower(string.gsub(string.gsub(ctx.name, "%s+", ""), "[%p]", ""))
                boss = bIdx.byName[comp]
            end
            if boss then
                local isKilled = false
                if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.IsBossKilledInActiveRun) == "function" then
                    isKilled = ns.Features.DungeonBrowserPage:IsBossKilledInActiveRun(boss.npcID, boss.title)
                end
                local drops = ns.Domain.DungeonBrowserModel.GetDropsForBoss(boss, self.bossLootByID)
                local gearSnap = ns.Api.GameAdapters.GetEquippedGearSnapshot()
                local liveMeta = {}
                if type(ns.Api.GameAdapters.GetItemEquipMetaSafe) == "function" then
                    for _, it in ipairs(drops) do
                        if type(it.itemID) == "number" and (type(it.itemType) ~= "string" or it.itemType == "") then
                            local m = ns.Api.GameAdapters.GetItemEquipMetaSafe(it.itemID)
                            if m then liveMeta[it.itemID] = m end
                        end
                    end
                end
                local bossLines = ns.Domain.DungeonChecklistModel.BuildBossTooltipLines(boss, drops, isKilled, {
                    playerClass = ns.Api.GameAdapters.GetPlayerClass(),
                    equippedIlvlBySlot = gearSnap.ilvlBySlot,
                    slotOccupied = gearSnap.slotOccupied,
                    physicalSlots = gearSnap.physicalSlots,
                    equippedReadable = gearSnap.readable,
                    bisSet = self.bisSet,
                    liveMetaByItemID = liveMeta,
                }, existingLines)
                for _, ln in ipairs(bossLines) do
                    if ns.Blizzard.TooltipAdapter.AddLine(tooltip, ln.left, ln.right, ToneColor(ln.tone)) then
                        added = added + 1
                    end
                end
            end
        end
    end

    return added
end

-- Anchor clicked-target quest badge directly to ForeverSuiteTooltipAnchor and mirror its HudLayout scale
function TooltipEnhanceModule:SyncTargetQuestPillAnchor()
    local pill = self.targetQuestPill
    if not pill then return end
    pill:ClearAllPoints()
    local anchor = self:EnsureTooltipAnchor()
    if anchor then
        if type(anchor.GetScale) == "function" and type(pill.SetScale) == "function" then
            local okS, sc = pcall(anchor.GetScale, anchor)
            if okS and type(sc) == "number" and sc > 0 then
                pcall(pill.SetScale, pill, sc)
            end
        end
        pill:SetPoint("TOP", anchor, "BOTTOM", 0, -4)
    else
        pill:SetPoint("BOTTOM", _G.UIParent, "BOTTOM", 80, 132)
    end
end

-- Multi-quest clicked-target quest badge anchored directly below ForeverSuiteTooltipAnchor (moves & scales automatically with /fs move!)
function TooltipEnhanceModule:EnsureTargetQuestPill()
    if self.targetQuestPill then
        return self.targetQuestPill
    end
    local W = ns.UI and ns.UI.Widgets
    if not (W and type(W.HudGlass) == "function") then
        return nil
    end
    self:EnsureTooltipAnchor()
    local pill = W.HudGlass(_G.UIParent, 286, 44, "ForeverSuiteTargetQuestPill", T.ELEVATION.L0_HUD, {
        bg = { 0.048, 0.042, 0.056, 0.90 },
        border = T.BORDER.GOLD,
        accentBar = true,
    })
    if type(pill.SetClampedToScreen) == "function" then
        pill:SetClampedToScreen(true)
    end
    if type(pill.SetFrameLevel) == "function" then
        pcall(pill.SetFrameLevel, pill, 50)
    end
    if type(pill.EnableMouse) == "function" then
        pill:EnableMouse(false)
    end
    local titleLbl = W.Label(pill, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    titleLbl:SetPoint("TOPLEFT", pill, "TOPLEFT", 10, -6)
    titleLbl:SetPoint("TOPRIGHT", pill, "TOPRIGHT", -8, -6)

    local objLbl = W.Label(pill, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    objLbl:SetPoint("TOPLEFT", pill, "TOPLEFT", 10, -23)
    objLbl:SetPoint("TOPRIGHT", pill, "TOPRIGHT", -8, -23)

    local extraLines = {}
    for i = 1, 2 do
        local ln = W.Label(pill, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
        ln:SetPoint("TOPLEFT", pill, "TOPLEFT", 10, -(23 + i * 16))
        ln:SetPoint("TOPRIGHT", pill, "TOPRIGHT", -8, -(23 + i * 16))
        ln:Hide()
        extraLines[i] = ln
    end

    pill._titleLbl = titleLbl
    pill._objLbl = objLbl
    pill._extraLines = extraLines
    pill:Hide()
    self.targetQuestPill = pill
    self:SyncTargetQuestPillAnchor()
    return pill
end

function TooltipEnhanceModule:RefreshTargetQuestPill()
    if ns.Api.ProfileStore:Get("ui", "enhanceTooltips") == false then
        if self.targetQuestPill then self.targetQuestPill:Hide() end
        return false, "DISABLED"
    end
    local ctx = ns.Api.GameAdapters.GetUnitQuestContext and ns.Api.GameAdapters.GetUnitQuestContext("target") or nil
    if not ctx or ctx.isPlayer then
        if self.targetQuestPill then self.targetQuestPill:Hide() end
        return false, "NO_TARGET"
    end
    local activeQuests = ns.Api.SafeAPI.CollectQuestLog()
    local matches = ns.Domain.TooltipModel.MatchUnitQuestObjectives(ctx.name, activeQuests, {
        tooltipQuestLines = ctx.tooltipQuestLines,
        isBlizzRelated = ctx.isBlizzRelated,
        includeCompleted = true,
    })
    -- Order unfinished objectives first, then completed objectives so all relevant quests on the mob surface cleanly
    local ordered = {}
    local unfinishedCount = 0
    for _, m in ipairs(matches) do
        if not m.finished then
            unfinishedCount = unfinishedCount + 1
            ordered[#ordered + 1] = m
        end
    end
    for _, m in ipairs(matches) do
        if m.finished then
            ordered[#ordered + 1] = m
        end
    end
    local chosen = ordered[1]
    if not chosen and not ctx.isBlizzRelated then
        if self.targetQuestPill then self.targetQuestPill:Hide() end
        return false, "NO_MATCH"
    end
    local pill = self:EnsureTargetQuestPill()
    if not pill then return false, "NO_UI" end
    self:SyncTargetQuestPillAnchor()
    if chosen then
        local countForExtra = (not chosen.finished) and unfinishedCount or #ordered
        local extra = (countForExtra > 1) and (" 외 " .. tostring(countForExtra - 1) .. "건") or ""
        pill._titleLbl:SetText("★ " .. chosen.title .. extra)
        local objSuffix = chosen.finished and " (완료!)" or ""
        pill._objLbl:SetText("· " .. chosen.objectiveText .. objSuffix)
        local col = chosen.finished and T.SEMANTIC.SUCCESS or T.TEXT.PRIMARY
        pill._objLbl:SetTextColor(col[1], col[2], col[3], 1)

        local extraShown = 0
        for i = 1, 2 do
            local lbl = pill._extraLines and pill._extraLines[i]
            local m2 = ordered[i + 1]
            if lbl and m2 then
                local suf2 = m2.finished and " (완료!)" or ""
                local prefix2 = (m2.questID ~= chosen.questID) and ("[" .. m2.title .. "] ") or ""
                lbl:SetText("· " .. prefix2 .. m2.objectiveText .. suf2)
                local col2 = m2.finished and T.SEMANTIC.SUCCESS or T.TEXT.SECONDARY
                lbl:SetTextColor(col2[1], col2[2], col2[3], 1)
                lbl:Show()
                extraShown = extraShown + 1
            elseif lbl then
                lbl:Hide()
            end
        end
        pill:SetHeight(44 + extraShown * 16)
    else
        pill._titleLbl:SetText("★ 퀘스트 관련 대상: " .. (ctx.name ~= "" and ctx.name or "대상"))
        pill._objLbl:SetText("· 진행 중인 퀘스트 목표와 연계된 몬스터")
        pill._objLbl:SetTextColor(T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], 1)
        for i = 1, 2 do
            if pill._extraLines and pill._extraLines[i] then
                pill._extraLines[i]:Hide()
            end
        end
        pill:SetHeight(44)
    end
    pill:Show()
    return true, chosen and chosen.objectiveText or "RELATED"
end

function TooltipEnhanceModule:Init()
    if self.initialized then
        return true
    end
    self:EnsureTooltipAnchor()
    local ok = ns.Blizzard.TooltipAdapter:Init(
        function(tt, itemID)
            TooltipEnhanceModule:OnItemTooltip(tt, itemID)
        end,
        function(tt, spellID)
            TooltipEnhanceModule:OnSpellTooltip(tt, spellID)
        end,
        function(tt, unit, existingLines)
            TooltipEnhanceModule:OnUnitTooltip(tt, unit, existingLines)
        end
    )
    ns.Blizzard.TooltipAdapter:InitCursorAnchor(function()
        return TooltipEnhanceModule:ResolveTooltipAnchor()
    end)
    self.initialized = ok
    return ok
end
