-- Module: Domain/MarketRankModel.lua
-- Responsibility: Pure Lua 5.1 AH market ranking domain model for profitable fishing & gathering materials:
--                 canonical Classic/Forever fish itemID resolver (handling KO spacing/spelling variants),
--                 AH price-descending fish & material rankings (Zero Fabricated Price: nil on miss, never 0c),
--                 mount gold goal progress & units/stacks calculator, and zone fish priority sorter.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_floor = math.floor
local math_ceil = math.ceil
local string_find = string.find
local string_lower = string.lower
local string_gsub = string.gsub
local table_sort = table.sort

local MarketRankModel = {}
ns.Domain.MarketRankModel = MarketRankModel

MarketRankModel.MOUNT_GOALS = {
    mount40      = { id = "mount40",      label = "40레벨 말 (100g)",         shortLabel = "40말 100g",  copper = 1000000 },
    mount40_disc = { id = "mount40_disc", label = "40레벨 말 할인 (90g)",     shortLabel = "40말 90g",   copper = 900000 },
    mount60      = { id = "mount60",      label = "60레벨 빠른 말 (1,000g)",  shortLabel = "60말 1000g", copper = 10000000 },
    mount60_disc = { id = "mount60_disc", label = "60레벨 말 할인 (900g)",    shortLabel = "60말 900g",  copper = 9000000 },
}

MarketRankModel.MOUNT_GOAL_ORDER = { "mount40", "mount60", "mount40_disc", "mount60_disc" }

MarketRankModel.KIND_LABELS = {
    fish    = "물고기",
    herb    = "약초",
    ore     = "광석",
    bar     = "주괴",
    stone   = "암석",
    leather = "가죽",
    scale   = "비늘",
    cloth   = "옷감",
    element = "원소",
    enchant = "마부",
    gem     = "보석",
    food    = "요리",
    reagent = "시약",
}

local KIND_GROUP_MATCH = {
    all     = nil,
    fish    = { fish = true },
    herb    = { herb = true },
    ore     = { ore = true, bar = true, stone = true },
    leather = { leather = true, scale = true },
    cloth   = { cloth = true },
    element = { element = true },
    enchant = { enchant = true },
    gem     = { gem = true },
    food    = { food = true },
    reagent = { reagent = true },
}

-- Canonical Classic Era & WoW Forever fish/aquatic catch itemID rules.
-- Specific/longer patterns precede shorter patterns to avoid partial-name collisions.
local FISH_ITEM_RULES = {
    { pattern = "돌비늘 뱀장어",     itemID = 13422 },
    { pattern = "심해 뱀장어",       itemID = 13422 },
    { pattern = "힘줄 뱀장어",       itemID = 13422 },
    { pattern = "밤비늘 퉁돔",       itemID = 13759 },
    { pattern = "밤비늘 통돔",       itemID = 13759 },
    { pattern = "밤비늘 도미",       itemID = 13759 },
    { pattern = "겨울오징어",        itemID = 13755 },
    { pattern = "겨울 오징어",       itemID = 13755 },
    { pattern = "돌연변이 물고기",   itemID = 6522  },
    { pattern = "기름기 많은 아귀",  itemID = 6358  },
    { pattern = "기름진 검은아귀",   itemID = 6358  },
    { pattern = "검은아귀",          itemID = 6358  },
    { pattern = "불지느러미 퉁돔",   itemID = 6359  },
    { pattern = "불지느러미 통돔",   itemID = 6359  },
    { pattern = "상급 총명어",       itemID = 21153 },
    { pattern = "총명어",            itemID = 21071 },
    { pattern = "원소의 물",         itemID = 7070  },
    { pattern = "여름 농어",         itemID = 13756 },
    { pattern = "해비늘 연어",       itemID = 13760 },
    { pattern = "하얀비늘 연어",     itemID = 13889 },
    { pattern = "흰비늘 연어",       itemID = 13889 },
    { pattern = "강력한 연어",       itemID = 13888 },
    { pattern = "큰 붉은아귀 송어",  itemID = 6362  },
    { pattern = "큰 붉은아귀 돔",    itemID = 13758 },
    { pattern = "붉은아귀 돔",       itemID = 13758 },
    { pattern = "붉은 아가미",       itemID = 13758 },
    { pattern = "광택나는 작은물고기", itemID = 13754 },
    { pattern = "점박이 노랑꼬리",   itemID = 4603  },
    { pattern = "점박이 붉은퉁돔",   itemID = 4603  },
    { pattern = "번쩍이는 비늘 송어", itemID = 13757 },
    { pattern = "미스릴 송어",       itemID = 8365  },
    { pattern = "민물 표범송어",     itemID = 6361  },
    { pattern = "무지개날개 다랑어", itemID = 6308  },
    { pattern = "긴주둥이 진흙퉁돔", itemID = 6289  },
    { pattern = "빛깔좋은 망둥어",   itemID = 6291  },
    { pattern = "비단잉어",          itemID = 6303  },
    { pattern = "작은 갯가재",       itemID = 6299  },
    { pattern = "거대 조개",         itemID = 7973  },
    { pattern = "엉뚱지느러미",      itemID = 251524 },
    { pattern = "점박이맛치",        itemID = 19807 },
    { pattern = "유령 버섯",         itemID = 8845  },
}

local function IsPositivePrice(v)
    return type(v) == "number" and v == v and v > 0 and v < 1e15
end

local function IsValidSkill(v)
    return type(v) == "number" and v == v and v >= 0
end

local function NormalizeAge(v)
    if type(v) == "number" and v == v and v >= 0 and v <= 365 then
        return math_floor(v)
    end
    return nil
end

function MarketRankModel.NormalizeSearchText(s)
    if type(s) ~= "string" or s == "" then
        return ""
    end
    local out = string_lower(s)
    out = string_gsub(out, "%s+", "")
    out = string_gsub(out, "통돔", "퉁돔")
    out = string_gsub(out, "흰비늘", "하얀비늘")
    return out
end

function MarketRankModel.GetKindLabel(kind)
    if type(kind) ~= "string" or kind == "" then
        return "재료"
    end
    return MarketRankModel.KIND_LABELS[kind] or kind
end

function MarketRankModel.MatchesKindFilter(kind, kindFilter)
    if type(kindFilter) ~= "string" or kindFilter == "" or kindFilter == "all" then
        return true
    end
    local group = KIND_GROUP_MATCH[kindFilter]
    if group then
        return group[kind] == true
    end
    return kind == kindFilter
end

function MarketRankModel.ResolveFishItemID(entry)
    if type(entry) ~= "table" then
        return nil
    end
    if type(entry.itemID) == "number" and entry.itemID > 0 and entry.itemID == entry.itemID then
        return math_floor(entry.itemID)
    end
    local label = entry.title or entry.name
    if type(label) ~= "string" or label == "" then
        return nil
    end
    for i = 1, #FISH_ITEM_RULES do
        if string_find(label, FISH_ITEM_RULES[i].pattern, 1, true) then
            return FISH_ITEM_RULES[i].itemID
        end
    end
    return nil
end

function MarketRankModel.FormatAgeTag(ageDays)
    if type(ageDays) ~= "number" or ageDays ~= ageDays or ageDays < 0 then
        return nil
    end
    local d = math_floor(ageDays)
    if d == 0 then
        return "오늘 스캔"
    end
    return tostring(d) .. "일 전"
end

-- Computes mount gold goal progress & how many units/stacks of an item are needed to close the remaining gap.
-- Zero fabricated status: returns nil progress fields when currentCopper is unavailable (nil/NaN),
-- and returns unitsNeeded=nil, stacksNeeded=nil when unitCopper is missing or <= 0.
function MarketRankModel.ComputeMountGoalProgress(currentCopper, goalCopper, unitCopper)
    local goal = (type(goalCopper) == "number" and goalCopper == goalCopper and goalCopper > 0)
        and math_floor(goalCopper) or MarketRankModel.MOUNT_GOALS.mount40.copper
    if type(currentCopper) ~= "number" or currentCopper ~= currentCopper or currentCopper < 0 then
        return {
            currentCopper = nil,
            goalCopper = goal,
            remainingCopper = nil,
            percent = nil,
            achieved = false,
            unitsNeeded = nil,
            stacksNeeded = nil,
        }
    end
    local cur = math_floor(currentCopper)
    local remaining = goal - cur
    if remaining < 0 then remaining = 0 end
    local achieved = (remaining == 0)
    local pct = achieved and 100 or math_floor((cur * 100) / goal)
    if pct > 100 then pct = 100 end
    if pct < 0 then pct = 0 end

    local unitsNeeded = nil
    local stacksNeeded = nil
    if achieved then
        unitsNeeded = 0
        stacksNeeded = 0
    elseif IsPositivePrice(unitCopper) then
        unitsNeeded = math_ceil(remaining / unitCopper)
        stacksNeeded = math_ceil(unitsNeeded / 20)
    end

    return {
        currentCopper = cur,
        goalCopper = goal,
        remainingCopper = remaining,
        percent = pct,
        achieved = achieved,
        unitsNeeded = unitsNeeded,
        stacksNeeded = stacksNeeded,
    }
end

-- Builds deduplicated, AH-priced fish ranking rows from Pack_fishing + Pack_fishing_pools.
-- Never fabricates 0c: items without live AH data keep unitCopper = nil and sort below priced items.
function MarketRankModel.BuildFishRankings(fishingEntries, poolEntries, getPriceFn, getAgeFn, opts)
    opts = type(opts) == "table" and opts or {}
    local sortMode = opts.sortMode or "price_desc"
    local maxSkill = IsValidSkill(opts.maxSkill) and opts.maxSkill or nil
    local pricedOnly = (opts.pricedOnly == true)
    local qRaw = string_lower(tostring(opts.query or ""))
    local qNorm = MarketRankModel.NormalizeSearchText(opts.query)

    local merged = {}
    local seenByItem = {}
    local seq = 0

    local function ingest(e, isPool)
        if type(e) ~= "table" then return end
        local itemID = MarketRankModel.ResolveFishItemID(e)
        local title = tostring(e.title or e.name or "물고기")
        local zone = tostring(e.zone or "")
        local minSkill = IsValidSkill(e.minSkill) and e.minSkill or 0

        if itemID and seenByItem[itemID] then
            local ex = seenByItem[itemID]
            -- Enrich coordinates/minSkill if primary record lacked them
            if (not ex.mapID) and type(e.mapID) == "number" and type(e.x) == "number" and type(e.y) == "number" then
                ex.mapID, ex.x, ex.y = e.mapID, e.x, e.y
            end
            if ex.zone == "" and zone ~= "" then
                ex.zone = zone
            elseif zone ~= "" and not string_find(ex.zone, zone, 1, true) then
                ex.zone = ex.zone .. " · " .. zone
            end
            if ex.minSkill == 0 and minSkill > 0 then
                ex.minSkill = minSkill
            end
            return
        end

        if maxSkill and minSkill > maxSkill then
            return
        end

        local unitCopper = nil
        local ageDays = nil
        if itemID then
            if type(getPriceFn) == "function" then
                local p = getPriceFn(itemID)
                if IsPositivePrice(p) then
                    unitCopper = math_floor(p)
                end
            end
            if type(getAgeFn) == "function" then
                ageDays = NormalizeAge(getAgeFn(itemID))
            end
        end

        if pricedOnly and not unitCopper then
            return
        end

        if qRaw ~= "" then
            local hayRaw = string_lower(title .. " " .. zone .. " " .. tostring(itemID or ""))
            local hayNorm = MarketRankModel.NormalizeSearchText(title .. " " .. zone)
            if (not string_find(hayRaw, qRaw, 1, true)) and (qNorm == "" or not string_find(hayNorm, qNorm, 1, true)) then
                return
            end
        end

        seq = seq + 1
        local row = {
            itemID = itemID,
            title = title,
            zone = zone,
            minSkill = minSkill,
            mapID = e.mapID,
            x = e.x,
            y = e.y,
            unitCopper = unitCopper,
            stack20Copper = unitCopper and (unitCopper * 20) or nil,
            hasPrice = (unitCopper ~= nil),
            ageDays = ageDays,
            isPool = isPool == true,
            entry = e,
            _seq = seq,
        }
        merged[#merged + 1] = row
        if itemID then
            seenByItem[itemID] = row
        end
    end

    for _, e in ipairs(fishingEntries or {}) do
        ingest(e, false)
    end
    for _, p in ipairs(poolEntries or {}) do
        ingest(p, true)
    end

    table_sort(merged, function(a, b)
        if sortMode == "skill_asc" then
            if a.minSkill ~= b.minSkill then
                return a.minSkill < b.minSkill
            end
            if a.hasPrice ~= b.hasPrice then
                return a.hasPrice
            end
            if a.hasPrice and b.hasPrice and a.unitCopper ~= b.unitCopper then
                return a.unitCopper > b.unitCopper
            end
            return a._seq < b._seq
        elseif sortMode == "zone" then
            if a.zone ~= b.zone then
                return a.zone < b.zone
            end
            if a.hasPrice ~= b.hasPrice then
                return a.hasPrice
            end
            if a.hasPrice and b.hasPrice and a.unitCopper ~= b.unitCopper then
                return a.unitCopper > b.unitCopper
            end
            return a._seq < b._seq
        else
            -- price_desc (default)
            if a.hasPrice ~= b.hasPrice then
                return a.hasPrice
            end
            if a.hasPrice and b.hasPrice and a.unitCopper ~= b.unitCopper then
                return a.unitCopper > b.unitCopper
            end
            if a.minSkill ~= b.minSkill then
                return a.minSkill < b.minSkill
            end
            return a._seq < b._seq
        end
    end)

    local pricedCount = 0
    local topCopper = nil
    for i = 1, #merged do
        local r = merged[i]
        if r.hasPrice then
            pricedCount = pricedCount + 1
            if (not topCopper) or r.unitCopper > topCopper then
                topCopper = r.unitCopper
            end
        end
    end

    return merged, {
        totalCount = #merged,
        pricedCount = pricedCount,
        unpricedCount = #merged - pricedCount,
        topCopper = topCopper,
    }
end

-- Builds AH-priced material ranking rows from Pack_prof_materials.
-- Never fabricates 0c: items without live AH data keep unitCopper = nil and sort below priced items.
function MarketRankModel.BuildMaterialRankings(materialEntries, getPriceFn, getAgeFn, getNameFn, getOwnedFn, opts)
    opts = type(opts) == "table" and opts or {}
    local sortMode = opts.sortMode or "price_desc"
    local kindFilter = opts.kindFilter or "all"
    local pricedOnly = (opts.pricedOnly == true)
    local ownedOnly = (opts.ownedOnly == true)
    local qRaw = string_lower(tostring(opts.query or ""))
    local qNorm = MarketRankModel.NormalizeSearchText(opts.query)

    local rows = {}
    local seen = {}
    local seq = 0

    for _, m in ipairs(materialEntries or {}) do
        if type(m) == "table" and type(m.itemID) == "number" and m.itemID > 0 then
            local itemID = math_floor(m.itemID)
            if not seen[itemID] then
                seen[itemID] = true
                local kind = (type(m.kind) == "string" and m.kind ~= "") and m.kind or "reagent"
                if MarketRankModel.MatchesKindFilter(kind, kindFilter) then
                    local owned = 0
                    if type(getOwnedFn) == "function" then
                        local o = getOwnedFn(itemID)
                        if type(o) == "number" and o > 0 then
                            owned = math_floor(o)
                        end
                    end
                    if (not ownedOnly) or owned > 0 then
                        local unitCopper = nil
                        if type(getPriceFn) == "function" then
                            local p = getPriceFn(itemID)
                            if IsPositivePrice(p) then
                                unitCopper = math_floor(p)
                            end
                        end
                        if (not pricedOnly) or unitCopper ~= nil then
                            local ageDays = (type(getAgeFn) == "function") and NormalizeAge(getAgeFn(itemID)) or nil
                            local rawName = (type(getNameFn) == "function") and getNameFn(itemID) or nil
                            local title = (type(rawName) == "string" and rawName ~= "") and rawName or ("재료 #" .. tostring(itemID))
                            local kindLabel = MarketRankModel.GetKindLabel(kind)
                            local matched = true
                            if qRaw ~= "" then
                                local hayRaw = string_lower(title .. " " .. kind .. " " .. kindLabel .. " " .. tostring(itemID))
                                local hayNorm = MarketRankModel.NormalizeSearchText(title .. " " .. kindLabel)
                                matched = (string_find(hayRaw, qRaw, 1, true) ~= nil)
                                    or (qNorm ~= "" and string_find(hayNorm, qNorm, 1, true) ~= nil)
                            end
                            if matched then
                                seq = seq + 1
                                rows[#rows + 1] = {
                                    itemID = itemID,
                                    kind = kind,
                                    kindLabel = kindLabel,
                                    title = title,
                                    owned = owned,
                                    unitCopper = unitCopper,
                                    stack20Copper = unitCopper and (unitCopper * 20) or nil,
                                    ownedTotalCopper = (unitCopper and owned > 0) and (unitCopper * owned) or nil,
                                    hasPrice = (unitCopper ~= nil),
                                    ageDays = ageDays,
                                    entry = m,
                                    _seq = seq,
                                }
                            end
                        end
                    end
                end
            end
        end
    end

    if sortMode ~= "default" then
        table_sort(rows, function(a, b)
            if sortMode == "owned_value_desc" then
                local av = a.ownedTotalCopper or -1
                local bv = b.ownedTotalCopper or -1
                if av ~= bv then
                    return av > bv
                end
            end
            if a.hasPrice ~= b.hasPrice then
                return a.hasPrice
            end
            if a.hasPrice and b.hasPrice and a.unitCopper ~= b.unitCopper then
                return a.unitCopper > b.unitCopper
            end
            return a._seq < b._seq
        end)
    end

    local pricedCount = 0
    local topCopper = nil
    local totalOwnedValueCopper = 0
    for i = 1, #rows do
        local r = rows[i]
        if r.hasPrice then
            pricedCount = pricedCount + 1
            if (not topCopper) or r.unitCopper > topCopper then
                topCopper = r.unitCopper
            end
        end
        if type(r.ownedTotalCopper) == "number" and r.ownedTotalCopper > 0 then
            totalOwnedValueCopper = totalOwnedValueCopper + r.ownedTotalCopper
        end
    end

    return rows, {
        totalCount = #rows,
        pricedCount = pricedCount,
        unpricedCount = #rows - pricedCount,
        topCopper = topCopper,
        totalOwnedValueCopper = totalOwnedValueCopper,
    }
end

-- Sorts current-zone fishing entries for FishingCardHud: active quest fish first, then highest AH price first,
-- preserving original order for ties or unpriced entries.
function MarketRankModel.SortZoneFishEntries(entries, getPriceFn, isQuestFn)
    local wrapped = {}
    for i, e in ipairs(entries or {}) do
        if type(e) == "table" then
            local iid = MarketRankModel.ResolveFishItemID(e)
            local price = nil
            if iid and type(getPriceFn) == "function" then
                local p = getPriceFn(iid)
                if IsPositivePrice(p) then
                    price = math_floor(p)
                end
            end
            local isQ = (type(isQuestFn) == "function") and (isQuestFn(e) == true) or false
            wrapped[#wrapped + 1] = {
                entry = e,
                itemID = iid,
                unitCopper = price,
                isQuest = isQ,
                _seq = i,
            }
        end
    end

    table_sort(wrapped, function(a, b)
        if a.isQuest ~= b.isQuest then
            return a.isQuest
        end
        local ap = a.unitCopper ~= nil
        local bp = b.unitCopper ~= nil
        if ap ~= bp then
            return ap
        end
        if ap and bp and a.unitCopper ~= b.unitCopper then
            return a.unitCopper > b.unitCopper
        end
        return a._seq < b._seq
    end)

    local out = {}
    local seenItem = {}
    for i = 1, #wrapped do
        local w = wrapped[i]
        if (not w.itemID) or (not seenItem[w.itemID]) then
            if w.itemID then
                seenItem[w.itemID] = true
            end
            out[#out + 1] = w.entry
        end
    end
    return out, wrapped
end
