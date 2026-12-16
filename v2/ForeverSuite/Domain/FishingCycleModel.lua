-- Module: Domain/FishingCycleModel.lua
-- Responsibility: Pure Lua 5.1 real-time server-clock cycle fish evaluator (Nightfin Snapper, Sunscale Salmon,
--                 Winter Squid, Summer Bass) & Angleur-style openable fishing container (clams/trunks) selector.
--                 Zero Fabricated Status: returns nil if server clock inputs are missing/invalid.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local math_floor = math.floor
local string_format = string.format

local FishingCycleModel = {}
ns.Domain.FishingCycleModel = FishingCycleModel

-- Openable fishing items ordered by priority (wreckage trunks > high-tier clams > low-tier clams)
FishingCycleModel.OPENABLE_FISHING_ITEMS = {
    { itemID = 21113, name = "방수 트렁크",      priority = 100 },
    { itemID = 21228, name = "미스릴 테두리 상자", priority = 95 },
    { itemID = 21150, name = "철제 테두리 상자",  priority = 90 },
    { itemID = 6357,  name = "밀봉된 궤짝",      priority = 85 },
    { itemID = 6356,  name = "잠긴 궤짝",        priority = 80 },
    { itemID = 7973,  name = "큰 입 조개",       priority = 60 },
    { itemID = 15874, name = "부드러운 껍질 조개", priority = 55 },
    { itemID = 5524,  name = "두꺼운 껍질 조개",  priority = 50 },
    { itemID = 5523,  name = "작은 따개비 조개",  priority = 45 },
}

local OPENABLE_BY_ID = {}
for i = 1, #FishingCycleModel.OPENABLE_FISHING_ITEMS do
    local it = FishingCycleModel.OPENABLE_FISHING_ITEMS[i]
    OPENABLE_BY_ID[it.itemID] = it
end

local function IsValidInt(v, minV, maxV)
    return type(v) == "number" and v == v and v == math_floor(v) and v >= minV and v <= maxV
end

local function IsWinterSquidSeason(month, day)
    if not (IsValidInt(month, 1, 12) and IsValidInt(day, 1, 31)) then
        return nil
    end
    -- Classic / Forever seasonal window: Sep 23 .. Mar 20
    if month == 10 or month == 11 or month == 12 or month == 1 or month == 2 then
        return true
    end
    if month == 9 and day >= 23 then return true end
    if month == 3 and day <= 20 then return true end
    return false
end

local function MinutesUntil(curMinOfDay, targetHour)
    local targetMin = targetHour * 60
    local diff = targetMin - curMinOfDay
    if diff <= 0 then
        diff = diff + 1440
    end
    return diff
end

function FishingCycleModel.FormatDurationMin(mins)
    if type(mins) ~= "number" or mins ~= mins or mins < 0 then return "?" end
    local m = math_floor(mins)
    local h = math_floor(m / 60)
    local r = m % 60
    if h > 0 then
        return string_format("%d시간 %02d분", h, r)
    end
    return string_format("%d분", r)
end

-- Evaluates real-time server clock (hour 0..23, minute 0..59, optional month 1..12, day 1..31).
function FishingCycleModel.EvaluateCycleFish(hour, minute, month, day)
    if not (IsValidInt(hour, 0, 23) and IsValidInt(minute, 0, 59)) then
        return nil
    end
    local curMin = hour * 60 + minute
    local winterSeason = IsWinterSquidSeason(month, day)
    local winterPeak = (winterSeason == true) and (hour >= 12 and hour < 18)

    local primary
    if hour >= 0 and hour < 6 then
        primary = {
            itemID = 13759,
            name = "밤비늘 도미",
            window = "00:00~06:00 피크",
            remainingMin = MinutesUntil(curMin, 6),
            isPeak = true,
        }
    elseif winterPeak then
        primary = {
            itemID = 13755,
            name = "겨울 오징어",
            window = "12:00~18:00 피크",
            remainingMin = MinutesUntil(curMin, 18),
            isPeak = true,
        }
    elseif hour >= 6 and hour < 18 then
        if winterSeason == false then
            primary = {
                itemID = 13756,
                name = "여름 농어 · 햇살비늘 연어",
                window = "06:00~18:00 피크",
                remainingMin = MinutesUntil(curMin, 18),
                isPeak = true,
            }
        else
            primary = {
                itemID = 13760,
                name = "햇살비늘 연어",
                window = "06:00~18:00 피크",
                remainingMin = MinutesUntil(curMin, 18),
                isPeak = true,
            }
        end
    else
        -- 18:00..23:59 transition window before midnight Nightfin peak
        primary = {
            itemID = 13759,
            name = "밤비늘 도미(저비율)",
            window = "00:00 피크 대기",
            remainingMin = MinutesUntil(curMin, 24),
            isPeak = false,
        }
    end

    local nextNightfinMin = (hour >= 0 and hour < 6) and 0 or MinutesUntil(curMin, 24)
    local banner = primary.name .. " · " .. (primary.isPeak and ("피크 " .. FishingCycleModel.FormatDurationMin(primary.remainingMin) .. " 남음") or ("피크까지 " .. FishingCycleModel.FormatDurationMin(primary.remainingMin)))
    if winterSeason == true and primary.itemID ~= 13755 then
        banner = banner .. " | 겨울오징어 시즌"
    end

    return {
        hour = hour,
        minute = minute,
        primary = primary,
        winterSquidSeason = winterSeason,
        winterSquidPeak = winterPeak,
        nextNightfinMin = nextNightfinMin,
        banner = banner,
    }
end

-- Finds the highest-priority unlocked openable fishing container (trunk/clam) in bag items.
function FishingCycleModel.FindBestOpenableInBags(bagItems)
    if type(bagItems) ~= "table" then return nil end
    local counts = {}
    for i = 1, #bagItems do
        local it = bagItems[i]
        if type(it) == "table" and type(it.itemID) == "number" and it.isLocked ~= true then
            local def = OPENABLE_BY_ID[it.itemID]
            if def then
                local c = (type(it.count) == "number" and it.count > 0) and math_floor(it.count)
                    or ((type(it.stackCount) == "number" and it.stackCount > 0) and math_floor(it.stackCount) or 1)
                counts[it.itemID] = (counts[it.itemID] or 0) + c
            end
        end
    end
    local bestDef = nil
    for i = 1, #FishingCycleModel.OPENABLE_FISHING_ITEMS do
        local def = FishingCycleModel.OPENABLE_FISHING_ITEMS[i]
        if (counts[def.itemID] or 0) > 0 then
            bestDef = def
            break
        end
    end
    if not bestDef then return nil end
    return {
        itemID = bestDef.itemID,
        name = bestDef.name,
        count = counts[bestDef.itemID],
        priority = bestDef.priority,
    }
end
