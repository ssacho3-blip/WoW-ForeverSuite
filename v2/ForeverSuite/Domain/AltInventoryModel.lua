-- Module: Domain/AltInventoryModel.lua
-- Responsibility: Pure Cross-Character (Alt) summary model (Gold, Level, Class, Zone, Professions;
--                 Contract C3: complements Syndicator/Baganator without duplicating bag indexing).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local pairs = pairs
local tostring = tostring
local math_floor = math.floor
local math_min = math.min
local math_max = math.max
local string_lower = string.lower
local string_find = string.find
local table_insert = table.insert
local table_sort = table.sort
local table_concat = table.concat

local AltInventoryModel = {}
ns.Domain.AltInventoryModel = AltInventoryModel

local MAX_TRACKED_ITEMS_PER_ALT = 200
local RESTED_MAX_PCT = 150
local RESTED_RATE_RESTING_PER_SEC = 5 / 28800   -- Classic: 5% per 8 hours in inn/city
local RESTED_RATE_OUTSIDE_PER_SEC = 5 / 115200  -- Classic: 5% per 32 hours outside

local function SanitizeItemCounts(raw)
    if type(raw) ~= "table" then return nil end
    local out = {}
    local n = 0
    for k, v in pairs(raw) do
        if n >= MAX_TRACKED_ITEMS_PER_ALT then break end
        if type(k) == "number" and k > 0 and k == math_floor(k)
            and type(v) == "number" and v > 0 and v == v
        then
            out[k] = math_floor(v)
            n = n + 1
        end
    end
    return (n > 0) and out or nil
end

function AltInventoryModel.MakeCharKey(name, realm)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local r = (type(realm) == "string" and realm ~= "") and realm or "ForeverKR"
    return name .. "-" .. r
end

function AltInventoryModel.RecordSnapshot(store, snap)
    if type(store) ~= "table" or type(snap) ~= "table" then
        return false
    end
    local key = AltInventoryModel.MakeCharKey(snap.name, snap.realm)
    if not key then
        return false
    end
    local prev = type(store[key]) == "table" and store[key] or {}
    local restedPct = prev.restedPct
    if type(snap.restedPct) == "number" and snap.restedPct == snap.restedPct and snap.restedPct >= 0 then
        restedPct = math_min(RESTED_MAX_PCT, math_floor(snap.restedPct + 0.5))
    elseif type(snap.restedXP) == "number" and type(snap.xpMax) == "number" and snap.xpMax > 0 and snap.restedXP >= 0 then
        restedPct = math_min(RESTED_MAX_PCT, math_floor((snap.restedXP / snap.xpMax) * 100 + 0.5))
    end
    local hasNewMail = prev.hasNewMail
    if type(snap.hasNewMail) == "boolean" then
        hasNewMail = snap.hasNewMail
    end
    local isResting = prev.isResting
    if type(snap.isResting) == "boolean" then
        isResting = snap.isResting
    end
    local itemCounts = (snap.itemCounts ~= nil) and SanitizeItemCounts(snap.itemCounts) or prev.itemCounts

    store[key] = {
        key = key,
        name = snap.name,
        realm = snap.realm or prev.realm or "ForeverKR",
        class = (type(snap.class) == "string" and snap.class ~= "") and snap.class or prev.class,
        level = (type(snap.level) == "number" and snap.level > 0) and math_floor(snap.level) or prev.level,
        gold = (type(snap.gold) == "number" and snap.gold >= 0) and math_floor(snap.gold) or prev.gold,
        zone = (type(snap.zone) == "string" and snap.zone ~= "") and snap.zone or prev.zone,
        updatedAt = (type(snap.updatedAt) == "number") and math_floor(snap.updatedAt) or (prev.updatedAt or 0),
        bagFree = (type(snap.bagFree) == "number") and math_floor(snap.bagFree) or prev.bagFree,
        restedPct = restedPct,
        isResting = isResting,
        hasNewMail = hasNewMail,
        itemCounts = itemCounts,
    }
    return true
end

-- v7.0.0 (A7): Estimates current Classic rested XP % (0..150) for offline alts.
-- Returns nil for Lv.60+ or when restedPct was never recorded (Zero Fabricated Status).
function AltInventoryModel.EstimateCurrentRestedPct(rec, nowSec)
    if type(rec) ~= "table" then return nil end
    if type(rec.level) == "number" and rec.level >= 60 then
        return nil
    end
    if type(rec.restedPct) ~= "number" or rec.restedPct ~= rec.restedPct then
        return nil
    end
    local basePct = math_max(0, math_min(RESTED_MAX_PCT, math_floor(rec.restedPct + 0.5)))
    if type(rec.updatedAt) ~= "number" or rec.updatedAt ~= rec.updatedAt or rec.updatedAt <= 0 then
        return basePct
    end
    if type(nowSec) ~= "number" or nowSec ~= nowSec or nowSec <= rec.updatedAt then
        return basePct
    end
    local elapsed = nowSec - rec.updatedAt
    local rate = (rec.isResting == true) and RESTED_RATE_RESTING_PER_SEC or RESTED_RATE_OUTSIDE_PER_SEC
    local gained = elapsed * rate
    return math_min(RESTED_MAX_PCT, math_floor(basePct + gained + 0.5))
end

function AltInventoryModel.FindItemAcrossAlts(store, itemID, opts)
    if type(store) ~= "table" or type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    local id = math_floor(itemID)
    local currentKey = (type(opts) == "table" and type(opts.currentCharKey) == "string") and opts.currentCharKey or nil
    local requireOtherAlt = (type(opts) == "table" and opts.requireOtherAlt == true)
    local holders = {}
    local total = 0
    local otherAltCount = 0
    for _, rec in pairs(store) do
        if type(rec) == "table" and type(rec.itemCounts) == "table" then
            local c = rec.itemCounts[id]
            if type(c) == "number" and c > 0 then
                local qty = math_floor(c)
                total = total + qty
                if (not currentKey) or rec.key ~= currentKey then
                    otherAltCount = otherAltCount + 1
                end
                table_insert(holders, { name = tostring(rec.name or rec.key or "?"), count = qty, key = rec.key })
            end
        end
    end
    if total <= 0 or (requireOtherAlt and otherAltCount == 0) then
        return nil
    end
    table_sort(holders, function(a, b)
        if a.count ~= b.count then return a.count > b.count end
        return a.name < b.name
    end)
    return { total = total, holders = holders, otherAltCount = otherAltCount }
end

function AltInventoryModel.FormatAltHoldersLine(res)
    if type(res) ~= "table" or type(res.total) ~= "number" or res.total <= 0 then
        return nil
    end
    local parts = {}
    local holders = type(res.holders) == "table" and res.holders or {}
    local maxShow = 3
    for i = 1, math_min(#holders, maxShow) do
        local h = holders[i]
        parts[#parts + 1] = tostring(h.name) .. " " .. tostring(h.count)
    end
    local extra = (#holders > maxShow) and (" 외 " .. tostring(#holders - maxShow) .. "명") or ""
    if #parts == 0 then
        return "총 " .. tostring(res.total) .. "개"
    end
    return "총 " .. tostring(res.total) .. "개 (" .. table_concat(parts, ", ") .. extra .. ")"
end

function AltInventoryModel.Summarize(store, query)
    local rows = {}
    local totalGold = 0
    local q = string_lower(tostring(query or ""))
    for _, rec in pairs(store or {}) do
        if type(rec) == "table" and type(rec.name) == "string" then
            local hay = string_lower(rec.name .. " " .. tostring(rec.realm or "") .. " " .. tostring(rec.class or "") .. " " .. tostring(rec.zone or ""))
            if q == "" or string_find(hay, q, 1, true) then
                table_insert(rows, rec)
                totalGold = totalGold + ((type(rec.gold) == "number" and rec.gold > 0) and math_floor(rec.gold) or 0)
            end
        end
    end
    table_sort(rows, function(a, b)
        if (a.gold or 0) ~= (b.gold or 0) then
            return (a.gold or 0) > (b.gold or 0)
        end
        return tostring(a.key) < tostring(b.key)
    end)
    return {
        rows = rows,
        charCount = #rows,
        totalGold = totalGold,
    }
end
