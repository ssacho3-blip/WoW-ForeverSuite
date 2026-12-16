-- Module: Api/Adapters/Item.lua
-- Responsibility: Strangler Fig adapter slice (Item) attached to ns.Api.GameAdapters.
-- Layer: Api
local _, ns = ...
local SafeAPI = ns.Api.SafeAPI
local UNAVAILABLE = SafeAPI.UNAVAILABLE
local GameAdapters = ns.Api.GameAdapters
local IsTruthy = GameAdapters._IsTruthy
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local tostring = tostring
local string_match = string.match

function GameAdapters.GetNumBuybackItems()
    if type(_G.GetNumBuybackItems) ~= "function" then
        return nil
    end
    local n = SafeAPI.SafeRead(_G.GetNumBuybackItems)
    if n == UNAVAILABLE or type(n) ~= "number" or n < 0 then
        return nil
    end
    return n
end

function GameAdapters.ScanBagItems()
    if not (C_Container and type(C_Container.GetContainerNumSlots) == "function" and type(C_Container.GetContainerItemInfo) == "function") then
        return {}
    end
    local out = {}
    for bag = 0, 4 do
        local numSlots = SafeAPI.SafeRead(C_Container.GetContainerNumSlots, bag)
        if numSlots ~= UNAVAILABLE and type(numSlots) == "number" and numSlots > 0 then
            for slot = 1, numSlots do
                local info = SafeAPI.SafeRead(C_Container.GetContainerItemInfo, bag, slot)
                if info ~= UNAVAILABLE and type(info) == "table" then
                    local itemID = (not SafeAPI.IsSecret(info.itemID)) and info.itemID or nil
                    local quality = (not SafeAPI.IsSecret(info.quality)) and info.quality or nil
                    local stackCount = (not SafeAPI.IsSecret(info.stackCount)) and info.stackCount or 1
                    -- Fail-closed on secret isLocked: treat secret lock state as locked (true)
                    local isLocked = SafeAPI.IsSecret(info.isLocked) or (info.isLocked == true)
                    -- Fail-closed on bound state: secret or unknown isBound defaults to true (never mails soulbound/unknown)
                    local isBound = true
                    if (not SafeAPI.IsSecret(info.isBound)) and type(info.isBound) == "boolean" then
                        isBound = info.isBound
                    end
                    local itemName = (not SafeAPI.IsSecret(info.itemName)) and info.itemName or nil
                    local unitPrice = 0
                    local classID, subClassID = nil, nil
                    if type(itemID) == "number" and C_Item and type(C_Item.GetItemInfo) == "function" then
                        local okI, iName, _, _, _, _, _, _, _, _, _, sellPrice, cID, scID = pcall(C_Item.GetItemInfo, itemID)
                        if okI then
                            if (not itemName) and (not SafeAPI.IsSecret(iName)) and type(iName) == "string" then
                                itemName = iName
                            end
                            if (not SafeAPI.IsSecret(sellPrice)) and type(sellPrice) == "number" then
                                unitPrice = sellPrice
                            end
                            if (not SafeAPI.IsSecret(cID)) and type(cID) == "number" then classID = cID end
                            if (not SafeAPI.IsSecret(scID)) and type(scID) == "number" then subClassID = scID end
                        end
                    end
                    if classID == nil and type(itemID) == "number" and C_Item and type(C_Item.GetItemInfoInstant) == "function" then
                        local okInst, _, _, _, _, _, cID, scID = pcall(C_Item.GetItemInfoInstant, itemID)
                        if okInst then
                            if (not SafeAPI.IsSecret(cID)) and type(cID) == "number" then classID = cID end
                            if (not SafeAPI.IsSecret(scID)) and type(scID) == "number" then subClassID = scID end
                        end
                    end
                    -- Enum.ItemClass.Questitem == 12 (verified 1.60.1 classID)
                    local isQuestItem = (classID == 12)
                    local inEquipSet = false
                    if type(itemID) == "number" then
                        out[#out + 1] = {
                            bag = bag,
                            slot = slot,
                            itemID = itemID,
                            quality = quality,
                            stackCount = (type(stackCount) == "number" and stackCount > 0) and stackCount or 1,
                            isLocked = isLocked,
                            isBound = isBound,
                            isQuestItem = isQuestItem,
                            inEquipSet = inEquipSet,
                            classID = classID,
                            subClassID = subClassID,
                            name = itemName or ("#" .. tostring(itemID)),
                            unitPrice = unitPrice,
                        }
                    end
                end
            end
        end
    end
    return out
end

function GameAdapters.SellContainerItem(bag, slot)
    if SafeAPI.InCombat() then
        return false
    end
    if not (C_Container and type(C_Container.UseContainerItem) == "function") then
        return false
    end
    local ok = pcall(C_Container.UseContainerItem, bag, slot)
    return ok and true or false
end

function GameAdapters.GetRepairInfo()
    local canRepairRaw = SafeAPI.SafeRead(_G.CanMerchantRepair)
    if canRepairRaw == UNAVAILABLE or not IsTruthy(canRepairRaw) then
        return false, 0, false, nil, nil, false
    end
    if type(_G.GetRepairAllCost) ~= "function" then
        return false, 0, false, nil, nil, false
    end
    local ok, c, n = pcall(_G.GetRepairAllCost)
    if (not ok) or SafeAPI.IsSecret(c) or SafeAPI.IsSecret(n) or type(c) ~= "number" or c < 0 then
        return false, 0, false, nil, nil, false
    end
    local cost = c
    -- Needs repair strictly when cost > 0 AND 2nd return (canRepair) is truthy; when cost == 0,
    -- repair is complete regardless of whether the client keeps canRepair true or sets it false/nil.
    local needsRepair = (cost > 0) and IsTruthy(n)
    local canGuildRaw = SafeAPI.SafeRead(_G.CanGuildBankRepair)
    local canGuild = canGuildRaw ~= UNAVAILABLE and IsTruthy(canGuildRaw)
    local guildWithdraw = SafeAPI.SafeRead(_G.GetGuildBankWithdrawMoney)
    if guildWithdraw == UNAVAILABLE or type(guildWithdraw) ~= "number" then
        guildWithdraw = nil
    end
    local guildMoney = SafeAPI.SafeRead(_G.GetGuildBankMoney)
    if guildMoney == UNAVAILABLE or type(guildMoney) ~= "number" then
        guildMoney = nil
    end
    return needsRepair, cost, canGuild, guildWithdraw, guildMoney, true
end

function GameAdapters.RepairAll(useGuild)
    if SafeAPI.InCombat() or type(_G.RepairAllItems) ~= "function" then
        return false
    end
    local ok = pcall(_G.RepairAllItems, useGuild and true or false)
    return ok and true or false
end

function GameAdapters.GetDurabilitySlots()
    if type(_G.GetInventoryItemDurability) ~= "function" then
        return nil
    end
    local slots = {}
    for slotId = 1, 18 do
        local ok, cur, maxV = pcall(_G.GetInventoryItemDurability, slotId)
        if ok and (not SafeAPI.IsSecret(cur)) and (not SafeAPI.IsSecret(maxV))
            and type(cur) == "number" and type(maxV) == "number" and maxV > 0
        then
            slots[#slots + 1] = { cur = cur, max = maxV }
        end
    end
    return (#slots > 0) and slots or nil
end

function GameAdapters.FastLootAll()
    if type(_G.GetNumLootItems) ~= "function" or type(_G.LootSlot) ~= "function" then
        return 0
    end
    local count = SafeAPI.SafeRead(_G.GetNumLootItems)
    if count == UNAVAILABLE or type(count) ~= "number" or count <= 0 then
        return 0
    end
    local looted = 0
    for slot = count, 1, -1 do
        local ok = pcall(_G.LootSlot, slot)
        if ok then
            looted = looted + 1
        end
    end
    return looted
end

function GameAdapters.GetItemSellPrice(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    if not (C_Item and type(C_Item.GetItemInfo) == "function") then
        return nil
    end
    local ok, _, _, _, _, _, _, _, _, _, _, sellPrice = pcall(C_Item.GetItemInfo, itemID)
    if ok and (not SafeAPI.IsSecret(sellPrice)) and type(sellPrice) == "number" and sellPrice > 0 then
        return sellPrice
    end
    return nil
end

function GameAdapters.GetItemLevel(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    if C_Item and type(C_Item.GetDetailedItemLevelInfo) == "function" then
        local ilvl = SafeAPI.SafeRead(C_Item.GetDetailedItemLevelInfo, itemID)
        if ilvl ~= UNAVAILABLE and type(ilvl) == "number" and ilvl > 0 then
            return ilvl
        end
    end
    return nil
end

-- Returns map { [slotId] = iLvl } for equipped items (slots 1..18); omits unreadable/empty slots (KPI-2 zero fabrication).
function GameAdapters.GetEquippedItemLevelMap()
    local map = {}
    if type(_G.GetInventoryItemID) ~= "function" then
        return map
    end
    for slotId = 1, 18 do
        local itemID = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", slotId)
        if itemID ~= UNAVAILABLE and type(itemID) == "number" and itemID > 0 then
            local ilvl = GameAdapters.GetItemLevel(itemID)
            if type(ilvl) == "number" and ilvl > 0 then
                -- For paired slots (ring 11/12, trinket 13/14), track lowest equipped iLvl so upgrade check is honest
                local key = (slotId == 12) and 11 or ((slotId == 14) and 13 or slotId)
                if not map[key] or ilvl < map[key] then
                    map[key] = ilvl
                end
            end
        end
    end
    return map
end

-- KPI-12: Read-only active trade snapshot (zero auto-trade taint)
function GameAdapters.GetTradeSnapshot()
    local partner, pSt = GameAdapters.GetUnitNameSafe("npc")
    if pSt == "OK" and type(partner) == "string" and not string.find(partner, "-", 1, true)
        and type(_G.UnitName) == "function"
    then
        local okN, _, realm = pcall(_G.UnitName, "npc")
        if okN and (not SafeAPI.IsSecret(realm)) and type(realm) == "string" and realm ~= "" then
            partner = partner .. "-" .. realm
        end
    end
    local givenCopper = 0
    if type(_G.GetPlayerTradeMoney) == "function" then
        local v = SafeAPI.SafeRead(_G.GetPlayerTradeMoney)
        if v ~= UNAVAILABLE and type(v) == "number" and v >= 0 then givenCopper = v end
    end
    local recvCopper = 0
    if type(_G.GetTargetTradeMoney) == "function" then
        local v = SafeAPI.SafeRead(_G.GetTargetTradeMoney)
        if v ~= UNAVAILABLE and type(v) == "number" and v >= 0 then recvCopper = v end
    end
    local gItems, rItems = {}, {}
    if type(_G.GetTradePlayerItemInfo) == "function" then
        for i = 1, 6 do
            local ok, name, _, qty = pcall(_G.GetTradePlayerItemInfo, i)
            if ok and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
                local q = (not SafeAPI.IsSecret(qty) and type(qty) == "number" and qty > 1) and ("x" .. tostring(qty)) or ""
                gItems[#gItems + 1] = name .. q
            end
        end
    end
    if type(_G.GetTradeTargetItemInfo) == "function" then
        for i = 1, 6 do
            local ok, name, _, qty = pcall(_G.GetTradeTargetItemInfo, i)
            if ok and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
                local q = (not SafeAPI.IsSecret(qty) and type(qty) == "number" and qty > 1) and ("x" .. tostring(qty)) or ""
                rItems[#rItems + 1] = name .. q
            end
        end
    end
    return {
        partner = (pSt == "OK" and partner) or "상대방",
        givenCopper = givenCopper,
        receivedCopper = recvCopper,
        givenItems = table.concat(gItems, ", "),
        receivedItems = table.concat(rItems, ", "),
    }
end

-- v3.0/v6.5.8: Built-in WoW icon & safe whisper/link helpers (0-KB asset strategy; secret-safe input checks first)
-- Uses verified WoW 1.60.1 C_Item.GetItemInfoInstant -> C_Item.GetItemInfo -> optional compiledIcon fallback
function GameAdapters.GetItemIconSafe(itemID, compiledIcon)
    if SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then
        if (not SafeAPI.IsSecret(compiledIcon)) and ((type(compiledIcon) == "number" and compiledIcon > 0) or (type(compiledIcon) == "string" and compiledIcon ~= "")) then
            return compiledIcon
        end
        return nil
    end
    if C_Item and type(C_Item.GetItemInfoInstant) == "function" then
        local ok, _, _, _, _, icon = pcall(C_Item.GetItemInfoInstant, itemID)
        if ok and (not SafeAPI.IsSecret(icon)) and ((type(icon) == "number" and icon > 0) or (type(icon) == "string" and icon ~= "")) then
            return icon
        end
    end
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, _, _, _, _, _, _, _, _, _, icon = pcall(C_Item.GetItemInfo, itemID)
        if ok and (not SafeAPI.IsSecret(icon)) and ((type(icon) == "number" and icon > 0) or (type(icon) == "string" and icon ~= "")) then
            return icon
        end
    end
    if (not SafeAPI.IsSecret(compiledIcon)) and ((type(compiledIcon) == "number" and compiledIcon > 0) or (type(compiledIcon) == "string" and compiledIcon ~= "")) then
        return compiledIcon
    end
    return nil
end

function GameAdapters.GetItemLinkSafe(itemID)
    if SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, _, link = pcall(C_Item.GetItemInfo, itemID)
        if ok and (not SafeAPI.IsSecret(link)) and type(link) == "string" and link ~= "" then
            return link
        end
    end
    if C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
        pcall(C_Item.RequestLoadItemDataByID, itemID)
    end
    return nil
end

function GameAdapters.InsertItemChatLink(itemID)
    local link = GameAdapters.GetItemLinkSafe(itemID)
    if not link then return false end
    if type(_G.ChatEdit_InsertLink) == "function" then
        local ok, res = pcall(_G.ChatEdit_InsertLink, link)
        if ok and res ~= false then return true end
    end
    local edit = (type(_G.ChatEdit_GetActiveWindow) == "function") and SafeAPI.SafeRead(_G.ChatEdit_GetActiveWindow) or nil
    if edit and edit ~= UNAVAILABLE and type(edit.Insert) == "function" then
        return pcall(edit.Insert, edit, link) and true or false
    end
    return false
end

-- Returns detailed equipped item info map { [slotId] = { itemID, name, ilvl, icon, quality } } for BiS 2-pane comparison.
-- Resolves effective item level from full equipped item link (preserving instance modifiers) before falling back to itemID.
function GameAdapters.GetEquippedItemInfoMap()
    local map = {}
    if type(_G.GetInventoryItemID) ~= "function" then
        return map
    end
    for slotId = 1, 18 do
        local itemID = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", slotId)
        if (not SafeAPI.IsSecret(itemID)) and itemID ~= UNAVAILABLE and type(itemID) == "number" and itemID > 0 then
            local link = nil
            if type(_G.GetInventoryItemLink) == "function" then
                local rawLink = SafeAPI.SafeRead(_G.GetInventoryItemLink, "player", slotId)
                if (not SafeAPI.IsSecret(rawLink)) and rawLink ~= UNAVAILABLE and type(rawLink) == "string" and rawLink ~= "" then
                    link = rawLink
                end
            end
            local ilvl = nil
            if link and C_Item and type(C_Item.GetDetailedItemLevelInfo) == "function" then
                local v = SafeAPI.SafeRead(C_Item.GetDetailedItemLevelInfo, link)
                if (not SafeAPI.IsSecret(v)) and v ~= UNAVAILABLE and type(v) == "number" and v > 0 then
                    ilvl = v
                end
            end
            if ilvl == nil then
                ilvl = GameAdapters.GetItemLevel(itemID)
            end
            local icon = GameAdapters.GetItemIconSafe(itemID)
            local name, quality = nil, nil
            local queryRef = link or itemID
            if C_Item and type(C_Item.GetItemInfo) == "function" then
                local ok, n, _, q = pcall(C_Item.GetItemInfo, queryRef)
                if ok then
                    if not SafeAPI.IsSecret(n) and type(n) == "string" then name = n end
                    if not SafeAPI.IsSecret(q) and type(q) == "number" then quality = q end
                end
            end
            local key = (slotId == 12) and 11 or ((slotId == 14) and 13 or slotId)
            local cur = map[key]
            local shouldReplace = false
            if not cur then
                shouldReplace = true
            elseif cur.ilvl == nil and type(ilvl) == "number" then
                shouldReplace = true
            elseif type(cur.ilvl) == "number" and type(ilvl) == "number" and ilvl < cur.ilvl then
                shouldReplace = true
            end
            if shouldReplace then
                map[key] = {
                    itemID = itemID,
                    name = name or ("#" .. tostring(itemID)),
                    ilvl = ilvl,
                    icon = icon,
                    quality = quality,
                }
            end
        end
    end
    return map
end

-- B7: Secret-safe loot roll item inspector for Roll Preview
function GameAdapters.GetLootRollItemSafe(rollID)
    if SafeAPI.IsSecret(rollID) or type(rollID) ~= "number" or rollID <= 0 then
        return nil
    end
    local link = (type(_G.GetLootRollItemLink) == "function") and SafeAPI.SafeRead(_G.GetLootRollItemLink, rollID) or UNAVAILABLE
    if link == UNAVAILABLE or type(link) ~= "string" or link == "" then
        return nil
    end
    local idStr = string_match(link, "item:(%d+)")
    local itemID = idStr and tonumber(idStr) or nil
    if not itemID or itemID <= 0 then return nil end
    local name, quality, icon, equipLoc
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, n, _, q, _, _, _, _, _, eq, ic = pcall(C_Item.GetItemInfo, link)
        if ok then
            if not SafeAPI.IsSecret(n) and type(n) == "string" then name = n end
            if not SafeAPI.IsSecret(q) and type(q) == "number" then quality = q end
            if not SafeAPI.IsSecret(eq) and type(eq) == "string" then equipLoc = eq end
            if not SafeAPI.IsSecret(ic) then icon = ic end
        end
    end
    local ilvl = GameAdapters.GetItemLevel(itemID)
    return {
        rollID = rollID,
        itemID = itemID,
        link = link,
        name = name or ("#" .. tostring(itemID)),
        quality = quality,
        itemLevel = ilvl,
        equipLoc = equipLoc,
        icon = icon or GameAdapters.GetItemIconSafe(itemID),
    }
end

-- C2/C7: Dependency-inverted audio ducking predicate (wired by Composition Root to Bridges/Spoken)
GameAdapters.audioDuckPredicate = nil

-- F5: Read-only Bag + Bank item count scan (zero bag UI conflict with Baganator/Syndicator!)
-- Returns (counts, completeOk): skips unreadable stack counts rather than fabricating 1.
function GameAdapters.ScanBagsAndBankCounts(includeBank)
    local counts = {}
    if not (C_Container and type(C_Container.GetContainerNumSlots) == "function" and type(C_Container.GetContainerItemInfo) == "function") then
        return counts, false
    end
    local completeOk = true
    local function ScanBag(bag)
        local n = SafeAPI.SafeRead(C_Container.GetContainerNumSlots, bag)
        if n == UNAVAILABLE then
            completeOk = false
            return
        end
        if type(n) ~= "number" or n <= 0 then return end
        for slot = 1, n do
            local info = SafeAPI.SafeRead(C_Container.GetContainerItemInfo, bag, slot)
            if info == UNAVAILABLE then
                completeOk = false
            elseif type(info) == "table" and not SafeAPI.IsSecret(info.itemID) and type(info.itemID) == "number" and info.itemID > 0 then
                if SafeAPI.IsSecret(info.stackCount) or (info.stackCount ~= nil and type(info.stackCount) ~= "number") then
                    completeOk = false
                else
                    local qty = (type(info.stackCount) == "number" and info.stackCount > 0) and info.stackCount or 1
                    counts[info.itemID] = (counts[info.itemID] or 0) + qty
                end
            end
        end
    end
    for bag = 0, 4 do ScanBag(bag) end
    if includeBank then
        ScanBag(-1)
        for bag = 5, 11 do ScanBag(bag) end
    end
    return counts, completeOk
end

-- Read-only Bank-only item count scan (main bank -1 and bank bags 5..11).
-- Returns (counts, completeOk): completeOk is false if bank container API or main bank (-1) is unavailable/closed.
function GameAdapters.ScanBankOnlyCounts()
    local counts = {}
    if not (C_Container and type(C_Container.GetContainerNumSlots) == "function" and type(C_Container.GetContainerItemInfo) == "function") then
        return counts, false
    end
    local mainSlots = SafeAPI.SafeRead(C_Container.GetContainerNumSlots, -1)
    if mainSlots == UNAVAILABLE or type(mainSlots) ~= "number" or mainSlots <= 0 then
        return counts, false
    end
    local completeOk = true
    local function ScanBag(bag)
        local n = SafeAPI.SafeRead(C_Container.GetContainerNumSlots, bag)
        if n == UNAVAILABLE then
            completeOk = false
            return
        end
        if type(n) ~= "number" or n <= 0 then return end
        for slot = 1, n do
            local info = SafeAPI.SafeRead(C_Container.GetContainerItemInfo, bag, slot)
            if info == UNAVAILABLE then
                completeOk = false
            elseif type(info) == "table" and not SafeAPI.IsSecret(info.itemID) and type(info.itemID) == "number" and info.itemID > 0 then
                if SafeAPI.IsSecret(info.stackCount) or (info.stackCount ~= nil and type(info.stackCount) ~= "number") then
                    completeOk = false
                else
                    local qty = (type(info.stackCount) == "number" and info.stackCount > 0) and info.stackCount or 1
                    counts[info.itemID] = (counts[info.itemID] or 0) + qty
                end
            end
        end
    end
    ScanBag(-1)
    for bag = 5, 11 do ScanBag(bag) end
    return counts, completeOk
end

function GameAdapters.GetItemCooldownSafe(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then return nil end
    if type(_G.GetItemCooldown) ~= "function" then return nil end
    local ok, startTime, duration, enabled = pcall(_G.GetItemCooldown, itemID)
    if ok and (not SafeAPI.IsSecret(startTime)) and (not SafeAPI.IsSecret(duration))
        and type(startTime) == "number" and type(duration) == "number"
    then
        local isEnabled = nil
        if not SafeAPI.IsSecret(enabled) then
            isEnabled = IsTruthy(enabled)
        end
        return startTime, duration, isEnabled
    end
    return nil
end

function GameAdapters.HasItemInBagsSafe(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then return false end
    local fn = (C_Item and type(C_Item.GetItemCount) == "function" and C_Item.GetItemCount)
        or (type(_G.GetItemCount) == "function" and _G.GetItemCount)
        or nil
    if not fn then return false end
    local ok, cnt = pcall(fn, itemID, false, false, false)
    return ok and (not SafeAPI.IsSecret(cnt)) and type(cnt) == "number" and cnt > 0
end

local LIVE_ITEM_NAME_CACHE = {}
local ITEM_LOAD_REQUESTED = {}

function GameAdapters.GetItemNameSafe(itemID)
    if SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then return nil end
    local cached = LIVE_ITEM_NAME_CACHE[itemID]
    if cached ~= nil then return cached end
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, name = pcall(C_Item.GetItemInfo, itemID)
        if ok and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
            LIVE_ITEM_NAME_CACHE[itemID] = name
            return name
        end
    end
    if type(_G.GetItemInfo) == "function" then
        local ok, name = pcall(_G.GetItemInfo, itemID)
        if ok and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
            LIVE_ITEM_NAME_CACHE[itemID] = name
            return name
        end
    end
    if (not ITEM_LOAD_REQUESTED[itemID]) and C_Item and type(C_Item.RequestLoadItemDataByID) == "function" then
        ITEM_LOAD_REQUESTED[itemID] = true
        pcall(C_Item.RequestLoadItemDataByID, itemID)
    end
    return nil
end

-- v6.5.8: Live Korean client title fallback for English-only or placeholder compiled item titles (Zero-Taint, C_Secrets safe)
-- Checks UTF-8 Korean Hangul syllables (U+AC00..U+D7AF) before falling back to memoized live client name lookup.
function GameAdapters.ResolveItemDisplayName(itemID, compiledTitle)
    local hasCompiled = (type(compiledTitle) == "string" and compiledTitle ~= "")
    if hasCompiled and (string.find(compiledTitle, "[\234-\237][\128-\191][\128-\191]") ~= nil) and (string.match(compiledTitle, "^아이템 #%d+$") == nil) then
        return compiledTitle
    end
    if (not SafeAPI.IsSecret(itemID)) and type(itemID) == "number" and itemID > 0 then
        local liveName = GameAdapters.GetItemNameSafe(itemID)
        if type(liveName) == "string" and liveName ~= "" then
            return liveName
        end
    end
    if hasCompiled then
        return compiledTitle
    end
    if (not SafeAPI.IsSecret(itemID)) and type(itemID) == "number" and itemID > 0 then
        return "아이템 #" .. tostring(itemID)
    end
    return "항목"
end

-- ============================================================================
-- v6.10.0 Dungeon Boss Checklist: Loot source corpse npcIDs, instant DBC equip meta & empty-slot snapshot
-- ============================================================================

local ITEM_EQUIP_META_CACHE = {}
local ITEM_EQUIP_META_COUNT = 0
local ITEM_EQUIP_META_CAP = 2000

function GameAdapters.GetItemEquipMetaSafe(itemID)
    if SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    local cached = ITEM_EQUIP_META_CACHE[itemID]
    if cached ~= nil then
        return cached
    end
    local fn = (C_Item and type(C_Item.GetItemInfoInstant) == "function" and C_Item.GetItemInfoInstant)
        or (type(_G.GetItemInfoInstant) == "function" and _G.GetItemInfoInstant)
        or nil
    if not fn then
        return nil
    end
    local ok, resolvedId, _, _, equipLoc, icon, classID, subclassID = pcall(fn, itemID)
    if (not ok) or SafeAPI.IsSecret(resolvedId) or type(resolvedId) ~= "number" or resolvedId <= 0 then
        return nil
    end
    if ITEM_EQUIP_META_COUNT >= ITEM_EQUIP_META_CAP then
        for k in pairs(ITEM_EQUIP_META_CACHE) do
            ITEM_EQUIP_META_CACHE[k] = nil
        end
        ITEM_EQUIP_META_COUNT = 0
    end
    local meta = {
        icon = (not SafeAPI.IsSecret(icon)) and icon or nil,
        equipLoc = (not SafeAPI.IsSecret(equipLoc) and type(equipLoc) == "string") and equipLoc or nil,
        classID = (not SafeAPI.IsSecret(classID) and type(classID) == "number") and classID or nil,
        subclassID = (not SafeAPI.IsSecret(subclassID) and type(subclassID) == "number") and subclassID or nil,
    }
    ITEM_EQUIP_META_CACHE[itemID] = meta
    ITEM_EQUIP_META_COUNT = ITEM_EQUIP_META_COUNT + 1
    return meta
end

function GameAdapters.ClearItemEquipMetaCache()
    for k in pairs(ITEM_EQUIP_META_CACHE) do
        ITEM_EQUIP_META_CACHE[k] = nil
    end
    ITEM_EQUIP_META_COUNT = 0
end

-- Returns { ilvlBySlot, slotOccupied, physicalSlots, readable }.
-- Preserves exact per-physical-slot readability & occupancy (rings 11/12, trinkets 13/14) so empty second slots are never masked.
function GameAdapters.GetEquippedGearSnapshot()
    local ilvlBySlot = {}
    local slotOccupied = {}
    local physicalSlots = {}
    if type(_G.GetInventoryItemID) ~= "function" then
        return { ilvlBySlot = ilvlBySlot, slotOccupied = slotOccupied, physicalSlots = physicalSlots, readable = false }
    end
    local anyRead = false
    for slotId = 1, 18 do
        local key = (slotId == 12) and 11 or ((slotId == 14) and 13 or slotId)
        local itemID = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", slotId)
        if itemID ~= UNAVAILABLE then
            anyRead = true
            if type(itemID) == "number" and itemID > 0 then
                local ilvl = GameAdapters.GetItemLevel(itemID)
                physicalSlots[slotId] = { readable = true, occupied = true, ilvl = ilvl, itemID = itemID }
                slotOccupied[key] = true
                if type(ilvl) == "number" and ilvl > 0 then
                    if not ilvlBySlot[key] or ilvl < ilvlBySlot[key] then
                        ilvlBySlot[key] = ilvl
                    end
                end
            else
                physicalSlots[slotId] = { readable = true, occupied = false, ilvl = nil }
                if slotOccupied[key] == nil then
                    slotOccupied[key] = false
                end
            end
        else
            physicalSlots[slotId] = { readable = false, occupied = nil, ilvl = nil }
        end
    end
    return {
        ilvlBySlot = ilvlBySlot,
        slotOccupied = slotOccupied,
        physicalSlots = physicalSlots,
        readable = anyRead,
    }
end

-- Extracts all unique { guid, npcID } creature sources from active loot window slots via full GetLootSourceInfo(slot) varargs.
-- Returns (sources, apiAvailable): apiAvailable is false when GetLootSourceInfo is absent.
function GameAdapters.GetLootSourceNpcIdsSafe()
    local out = {}
    local seenGuid = {}
    local function AddGuid(guid)
        if SafeAPI.IsSecret(guid) or type(guid) ~= "string" or seenGuid[guid] then
            return
        end
        local nid = GameAdapters.ParseCreatureNpcIdFromGUID and GameAdapters.ParseCreatureNpcIdFromGUID(guid) or nil
        if nid then
            seenGuid[guid] = true
            out[#out + 1] = { guid = guid, npcID = nid }
        end
    end
    if type(_G.GetNumLootItems) ~= "function" or type(_G.GetLootSourceInfo) ~= "function" then
        return out, false
    end
    local count = SafeAPI.SafeRead(_G.GetNumLootItems)
    if count ~= UNAVAILABLE and type(count) == "number" and count > 0 then
        local cap = (count > 100) and 100 or count
        for slot = 1, cap do
            local ok, sources = pcall(function()
                return { _G.GetLootSourceInfo(slot) }
            end)
            if ok and type(sources) == "table" then
                for i = 1, #sources, 2 do
                    if sources[i] ~= nil then
                        AddGuid(sources[i])
                    end
                end
            end
        end
    end
    return out, true
end

-- Memoized Secret-safe item bindType lookup (0=None, 1=BoP, 2=BoE, 3=BoU, 4=Quest; nil if uncached/unavailable).
-- Never caches nil/secret as a valid bindType, but caps repeated misses per itemID to prevent cold-cache API churn.
local ITEM_BIND_CACHE = {}
local ITEM_BIND_MISS_COUNT = {}
local MAX_BIND_LOOKUP_RETRIES = 3
function GameAdapters.GetItemBindTypeSafe(itemID)
    if SafeAPI.IsSecret(itemID) or type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    local cached = ITEM_BIND_CACHE[itemID]
    if cached ~= nil then
        return cached
    end
    if (ITEM_BIND_MISS_COUNT[itemID] or 0) >= MAX_BIND_LOOKUP_RETRIES then
        return nil
    end
    local fn = (C_Item and type(C_Item.GetItemInfo) == "function") and C_Item.GetItemInfo
        or (type(_G.GetItemInfo) == "function" and _G.GetItemInfo or nil)
    if not fn then
        return nil
    end
    local ok, _, _, _, _, _, _, _, _, _, _, _, _, _, bindType = pcall(fn, itemID)
    if ok and (not SafeAPI.IsSecret(bindType)) and type(bindType) == "number" and bindType == bindType and bindType >= 0 then
        ITEM_BIND_CACHE[itemID] = bindType
        ITEM_BIND_MISS_COUNT[itemID] = nil
        return bindType
    end
    ITEM_BIND_MISS_COUNT[itemID] = (ITEM_BIND_MISS_COUNT[itemID] or 0) + 1
    return nil
end
