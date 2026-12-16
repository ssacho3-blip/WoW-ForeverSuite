-- Module: Domain/GearWishlistModel.lua
-- Responsibility: Pure Lua 5.1 personal BiS/Dungeon gear-hunt wishlist CRUD, loot-link matcher,
--                 and QuestTrackerView / TooltipEnhanceModule summary builder.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tonumber = tonumber
local tostring = tostring
local math_floor = math.floor
local string_match = string.match
local table_remove = table.remove

local MAX_WISHLIST_ITEMS = 20

local GearWishlistModel = {
    MAX_ITEMS = MAX_WISHLIST_ITEMS,
}
ns.Domain.GearWishlistModel = GearWishlistModel

local function NormalizeItemID(raw)
    if type(raw) == "number" and raw == raw and raw > 0 and raw == math_floor(raw) then
        return raw
    end
    if type(raw) == "string" then
        local fromLink = string_match(raw, "item:(%d+)")
        if fromLink then
            local n = tonumber(fromLink)
            if n and n > 0 then return math_floor(n) end
        end
        local pure = string_match(raw, "^%s*(%d+)%s*$")
        if pure then
            local n = tonumber(pure)
            if n and n > 0 then return math_floor(n) end
        end
    end
    return nil
end

function GearWishlistModel.FindIndex(list, itemID)
    local id = NormalizeItemID(itemID)
    if type(list) ~= "table" or not id then return nil end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" and rec.itemID == id then
            return i
        end
    end
    return nil
end

function GearWishlistModel.HasItem(list, itemID)
    return GearWishlistModel.FindIndex(list, itemID) ~= nil
end

function GearWishlistModel.AddItem(list, entry)
    if type(list) ~= "table" or type(entry) ~= "table" then
        return false, "INVALID_INPUT"
    end
    local id = NormalizeItemID(entry.itemID)
    if not id then
        return false, "INVALID_ITEM_ID"
    end
    if GearWishlistModel.FindIndex(list, id) ~= nil then
        return false, "DUPLICATE"
    end
    if #list >= MAX_WISHLIST_ITEMS then
        return false, "CAPACITY_FULL"
    end
    local name = (type(entry.name) == "string" and entry.name ~= "") and entry.name or ("아이템 #" .. tostring(id))
    local source = (type(entry.source) == "string" and entry.source ~= "") and entry.source or ""
    local slot = (type(entry.slot) == "string" and entry.slot ~= "") and entry.slot or ""
    list[#list + 1] = {
        itemID = id,
        name = name,
        source = source,
        slot = slot,
        obtained = false,
        obtainedAt = nil,
    }
    return true, "ADDED"
end

function GearWishlistModel.RemoveItem(list, itemID)
    local idx = GearWishlistModel.FindIndex(list, itemID)
    if not idx then
        return false, "NOT_FOUND"
    end
    table_remove(list, idx)
    return true, "REMOVED"
end

function GearWishlistModel.ToggleItem(list, entry)
    if type(list) ~= "table" or type(entry) ~= "table" then
        return false, "INVALID_INPUT"
    end
    local id = NormalizeItemID(entry.itemID)
    if not id then return false, "INVALID_ITEM_ID" end
    if GearWishlistModel.HasItem(list, id) then
        local ok, st = GearWishlistModel.RemoveItem(list, id)
        return false, ok and st or "REMOVE_FAILED"
    end
    local ok, st = GearWishlistModel.AddItem(list, entry)
    return ok == true, st
end

function GearWishlistModel.MarkObtained(list, itemID, seenAt)
    local idx = GearWishlistModel.FindIndex(list, itemID)
    if not idx then return false, "NOT_FOUND" end
    local rec = list[idx]
    if rec.obtained == true then
        return false, "ALREADY_OBTAINED"
    end
    rec.obtained = true
    rec.obtainedAt = (type(seenAt) == "number" and seenAt == seenAt) and math_floor(seenAt) or 0
    return true, "OBTAINED"
end

function GearWishlistModel.FilterActive(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" and type(rec.itemID) == "number" and rec.obtained ~= true then
            out[#out + 1] = rec
        end
    end
    return out
end

-- Strict self-loot filter: ignores party/raid teammates' loot ("님이", "receives loot") and roll choices ("입찰", "차비", "Need", "Greed").
local function IsSelfLootMessage(msg)
    if type(msg) ~= "string" or msg == "" then return false end
    if msg:find("님이", 1, true) or msg:find("입찰", 1, true) or msg:find("차비", 1, true)
        or msg:find("주사위", 1, true) or msg:find("selected Need", 1, true)
        or msg:find("selected Greed", 1, true) or msg:find("receives loot", 1, true)
    then
        return false
    end
    if msg:find("획득했습니다", 1, true) or msg:find("받았습니다", 1, true)
        or msg:find("You receive loot", 1, true) or msg:find("You receive item", 1, true)
    then
        return true
    end
    return false
end

-- Matches item link inside self CHAT_MSG_LOOT against active wishlist entries.
function GearWishlistModel.MatchLootMessage(list, msg)
    if type(list) ~= "table" or not IsSelfLootMessage(msg) then
        return nil
    end
    local idStr = string_match(msg, "|Hitem:(%d+):") or string_match(msg, "item:(%d+)")
    local id = idStr and tonumber(idStr) or nil
    if not id or id <= 0 then return nil end
    local idx = GearWishlistModel.FindIndex(list, id)
    if not idx then return nil end
    local rec = list[idx]
    if rec.obtained == true then return nil end
    return rec
end
