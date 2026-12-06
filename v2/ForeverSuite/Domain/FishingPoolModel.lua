-- Module: Domain/FishingPoolModel.lua
-- Responsibility: Pure Lua 5.1 FishRadar domain logic: KO/EN pool & wreckage tooltip parser,
--                 metric deduplicating observation merger, Nearest-Neighbor + 2-opt tour heuristic,
--                 fail-closed metric arrival checker, and 360-degree relative radar vector math.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_sqrt = math.sqrt
local math_sin = math.sin
local math_cos = math.cos
local string_find = string.find
local string_lower = string.lower
local string_gsub = string.gsub
local string_match = string.match
local table_remove = table.remove

local FishingPoolModel = {}
ns.Domain.FishingPoolModel = FishingPoolModel

local DEFAULT_MERGE_RADIUS_M = 28.0
local DEFAULT_ARRIVE_RADIUS_M = 30.0
local DEFAULT_FALLBACK_NORM_EPS = 0.008
local DEFAULT_MAX_PER_MAP = 80
local DEFAULT_MAX_TOTAL = 400
local MAX_TWOOPT_PASSES = 40

local function IsFiniteNum(v)
    return type(v) == "number" and v == v and v > -1e15 and v < 1e15
end

local function IsValidNormCoord(v)
    return IsFiniteNum(v) and v >= 0 and v <= 1
end

local function IsValidWorldSize(w, h)
    return IsFiniteNum(w) and IsFiniteNum(h) and w > 0 and h > 0
end

-- Strip WoW color/hyperlink/texture escape sequences and return trimmed first line only.
local function ExtractCleanTitleLine(rawText)
    if type(rawText) ~= "string" or rawText == "" then
        return nil
    end
    local firstLine = string_match(rawText, "^([^\r\n]+)") or rawText
    -- Strip |H...|h...|h keeping visible text, |cAARRGGBB, |r, |T...|t
    local s = firstLine
    s = string_gsub(s, "|T.-|t", "")
    s = string_gsub(s, "|H.-|h(.-)|h", "%1")
    s = string_gsub(s, "|c%x%x%x%x%x%x%x%x", "")
    s = string_gsub(s, "|r", "")
    s = string_match(s, "^%s*(.-)%s*$") or ""
    if s == "" then
        return nil
    end
    return s
end

-- Korean & English fishing wreckage patterns (checked before generic pool patterns)
local KO_WRECKAGE_PATTERNS = {
    "표류하는 잔해",
    "떠다니는 잔해",
    "수중 잔해",
    "잔해 상자",
    "난파선 잔해",
    "부유 잔해",
}

local EN_WRECKAGE_PATTERNS = {
    "floating wreckage",
    "floating debris",
    "shipwreck debris",
    "schooner wreckage",
    "bloodsail wreckage",
    "steam pump flotsam",
    "wreckage",
}

-- Korean fish-specific school / pool title patterns (avoid false positives like "도둑 떼", "독수리 떼")
local KO_POOL_EXACT_KEYWORDS = {
    "물고기 떼",
    "어군",
    "아귀 떼",
    "퉁돔 떼",
    "통돔 떼",
    "총명어 떼",
    "맛둥어 떼",
    "뱀장어 떼",
    "연어 떼",
    "다랑어 떼",
    "송어 떼",
    "망둥어 떼",
    "지느러미 떼",
    "정기 웅덩이",
    "오염된 물웅덩이",
}

local EN_POOL_KEYWORDS = {
    "school",
    "fish pool",
    "floating debris",
    "muddy churning waters",
    "oil spill",
    "pure water",
    "pool of fire",
    "highland mixed",
}

-- Pure title-line pool & wreckage parser. Never matches body text or non-fish mob packs.
function FishingPoolModel.ParsePoolTooltip(rawText)
    local title = ExtractCleanTitleLine(rawText)
    if not title then
        return nil
    end
    local low = string_lower(title)

    for i = 1, #KO_WRECKAGE_PATTERNS do
        if string_find(title, KO_WRECKAGE_PATTERNS[i], 1, true) then
            return { name = title, kind = "wreckage" }
        end
    end
    for i = 1, #EN_WRECKAGE_PATTERNS do
        if string_find(low, EN_WRECKAGE_PATTERNS[i], 1, true) then
            return { name = title, kind = "wreckage" }
        end
    end
    for i = 1, #KO_POOL_EXACT_KEYWORDS do
        if string_find(title, KO_POOL_EXACT_KEYWORDS[i], 1, true) then
            return { name = title, kind = "pool" }
        end
    end
    for i = 1, #EN_POOL_KEYWORDS do
        if string_find(low, EN_POOL_KEYWORDS[i], 1, true) then
            return { name = title, kind = "pool" }
        end
    end
    return nil
end

-- Computes metric distance (yards/meters) on the same map when worldWidth & worldHeight are valid.
function FishingPoolModel.ComputeMetricDistance(x1, y1, x2, y2, worldWidth, worldHeight)
    if not (IsValidNormCoord(x1) and IsValidNormCoord(y1) and IsValidNormCoord(x2) and IsValidNormCoord(y2)) then
        return nil
    end
    if not IsValidWorldSize(worldWidth, worldHeight) then
        return nil
    end
    local dx = (x2 - x1) * worldWidth
    local dy = (y2 - y1) * worldHeight
    return math_sqrt(dx * dx + dy * dy)
end

-- Fail-closed metric arrival checker: returns false, "NO_WORLD_SIZE" when map world size is unavailable.
function FishingPoolModel.CheckMetricArrival(px, py, tx, ty, worldWidth, worldHeight, radiusM)
    if not (IsValidNormCoord(px) and IsValidNormCoord(py) and IsValidNormCoord(tx) and IsValidNormCoord(ty)) then
        return false, "INVALID_COORD"
    end
    if not IsValidWorldSize(worldWidth, worldHeight) then
        return false, "NO_WORLD_SIZE"
    end
    local r = (IsFiniteNum(radiusM) and radiusM > 0) and radiusM or DEFAULT_ARRIVE_RADIUS_M
    local d = FishingPoolModel.ComputeMetricDistance(px, py, tx, ty, worldWidth, worldHeight)
    if not d then
        return false, "INVALID_COORD"
    end
    return (d <= r), d
end

local function PruneOldest(store, filterMapID, cap)
    while true do
        local count = 0
        local oldestIdx = nil
        local oldestTs = nil
        for i = 1, #store do
            local rec = store[i]
            if (not filterMapID) or rec.mapID == filterMapID then
                count = count + 1
                local ts = (type(rec.lastSeenAt) == "number") and rec.lastSeenAt or 0
                if (not oldestIdx) or ts < oldestTs then
                    oldestIdx = i
                    oldestTs = ts
                end
            end
        end
        if count <= cap or not oldestIdx then
            break
        end
        table_remove(store, oldestIdx)
    end
end

-- Deduplicating merger for personal pool observations (same mapID only, metric radius when world size is valid).
function FishingPoolModel.MergePoolRecord(store, rec, opts)
    if type(store) ~= "table" or type(rec) ~= "table" then
        return false, "INVALID_INPUT"
    end
    if type(rec.mapID) ~= "number" or rec.mapID <= 0 or rec.mapID ~= rec.mapID then
        return false, "INVALID_MAP"
    end
    if not (IsValidNormCoord(rec.x) and IsValidNormCoord(rec.y)) then
        return false, "INVALID_COORD"
    end
    opts = type(opts) == "table" and opts or {}
    local wW, wH = opts.worldWidth, opts.worldHeight
    local useMetric = IsValidWorldSize(wW, wH)
    local mergeM = (IsFiniteNum(opts.mergeRadiusM) and opts.mergeRadiusM > 0) and opts.mergeRadiusM or DEFAULT_MERGE_RADIUS_M
    local fallbackEps = (IsFiniteNum(opts.fallbackNormEps) and opts.fallbackNormEps > 0) and opts.fallbackNormEps or DEFAULT_FALLBACK_NORM_EPS
    local maxPerMap = (IsFiniteNum(opts.maxPerMap) and opts.maxPerMap >= 1) and opts.maxPerMap or DEFAULT_MAX_PER_MAP
    local maxTotal = (IsFiniteNum(opts.maxTotal) and opts.maxTotal >= 1) and opts.maxTotal or DEFAULT_MAX_TOTAL
    local seenAt = IsFiniteNum(rec.seenAt) and rec.seenAt or 0

    for i = 1, #store do
        local ex = store[i]
        if type(ex) == "table" and ex.mapID == rec.mapID and IsValidNormCoord(ex.x) and IsValidNormCoord(ex.y) then
            local isClose = false
            if useMetric then
                local dm = FishingPoolModel.ComputeMetricDistance(ex.x, ex.y, rec.x, rec.y, wW, wH)
                if dm and dm <= mergeM then
                    isClose = true
                end
            else
                local dx = ex.x - rec.x
                local dy = ex.y - rec.y
                if math_sqrt(dx * dx + dy * dy) <= fallbackEps then
                    isClose = true
                end
            end
            if isClose then
                ex.seenCount = (type(ex.seenCount) == "number" and ex.seenCount >= 1) and (ex.seenCount + 1) or 2
                if seenAt >= (type(ex.lastSeenAt) == "number" and ex.lastSeenAt or 0) then
                    ex.lastSeenAt = seenAt
                end
                if type(rec.name) == "string" and rec.name ~= "" then
                    ex.name = rec.name
                end
                if rec.kind == "wreckage" or rec.kind == "pool" then
                    ex.kind = rec.kind
                end
                return true, "MERGED", ex
            end
        end
    end

    local entry = {
        id = tostring(rec.mapID) .. ":u:" .. tostring(seenAt) .. ":" .. tostring(#store + 1),
        mapID = rec.mapID,
        x = rec.x,
        y = rec.y,
        name = (type(rec.name) == "string" and rec.name ~= "") and rec.name or "어군",
        kind = (rec.kind == "wreckage") and "wreckage" or "pool",
        source = (type(rec.source) == "string" and rec.source ~= "") and rec.source or "cast_player_pos",
        precision = (type(rec.precision) == "string" and rec.precision ~= "") and rec.precision or "player",
        seenCount = 1,
        lastSeenAt = seenAt,
    }
    store[#store + 1] = entry
    PruneOldest(store, rec.mapID, maxPerMap)
    PruneOldest(store, nil, maxTotal)
    return true, "INSERTED", entry
end

-- Merges read-only static pools and personal records for a single mapID without duplicating nearby pins.
function FishingPoolModel.CombineStaticAndPersonal(staticEntries, personalEntries, mapID, opts)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 then
        return out
    end
    opts = type(opts) == "table" and opts or {}
    local wW, wH = opts.worldWidth, opts.worldHeight
    local useMetric = IsValidWorldSize(wW, wH)
    local mergeM = (IsFiniteNum(opts.mergeRadiusM) and opts.mergeRadiusM > 0) and opts.mergeRadiusM or DEFAULT_MERGE_RADIUS_M
    local fallbackEps = (IsFiniteNum(opts.fallbackNormEps) and opts.fallbackNormEps > 0) and opts.fallbackNormEps or DEFAULT_FALLBACK_NORM_EPS

    local function isDuplicate(x, y)
        for i = 1, #out do
            local ex = out[i]
            if useMetric then
                local dm = FishingPoolModel.ComputeMetricDistance(ex.x, ex.y, x, y, wW, wH)
                if dm and dm <= mergeM then return true, ex end
            else
                local dx, dy = ex.x - x, ex.y - y
                if math_sqrt(dx * dx + dy * dy) <= fallbackEps then return true, ex end
            end
        end
        return false, nil
    end

    local dedupStatic = (opts.dedupStatic == true)
    if type(staticEntries) == "table" then
        for i = 1, #staticEntries do
            local e = staticEntries[i]
            if type(e) == "table" and e.mapID == mapID and IsValidNormCoord(e.x) and IsValidNormCoord(e.y) then
                local skip = false
                if dedupStatic then
                    local dup = isDuplicate(e.x, e.y)
                    if dup then skip = true end
                end
                if not skip then
                    out[#out + 1] = {
                        id = e.id or ("s:" .. tostring(i)),
                        mapID = mapID,
                        x = e.x,
                        y = e.y,
                        name = e.name or "어군",
                        kind = (e.kind == "wreckage") and "wreckage" or "pool",
                        minSkill = e.minSkill,
                        itemID = e.itemID,
                        zone = e.zone,
                        source = "static_verified",
                        seenCount = 0,
                    }
                end
            end
        end
    end

    if type(personalEntries) == "table" then
        for i = 1, #personalEntries do
            local p = personalEntries[i]
            if type(p) == "table" and p.mapID == mapID and IsValidNormCoord(p.x) and IsValidNormCoord(p.y) then
                local dup, existing = isDuplicate(p.x, p.y)
                if dup and existing then
                    existing.seenCount = (existing.seenCount or 0) + (type(p.seenCount) == "number" and p.seenCount or 1)
                    if type(p.lastSeenAt) == "number" and p.lastSeenAt > (type(existing.lastSeenAt) == "number" and existing.lastSeenAt or 0) then
                        existing.lastSeenAt = p.lastSeenAt
                    end
                else
                    out[#out + 1] = {
                        id = p.id or ("u:" .. tostring(i)),
                        mapID = mapID,
                        x = p.x,
                        y = p.y,
                        name = p.name or "관측 어군",
                        kind = (p.kind == "wreckage") and "wreckage" or "pool",
                        source = p.source or "cast_player_pos",
                        precision = p.precision or "player",
                        seenCount = type(p.seenCount) == "number" and p.seenCount or 1,
                        lastSeenAt = p.lastSeenAt,
                    }
                end
            end
        end
    end
    return out
end

local function PairDist(a, b, wW, wH)
    if IsValidWorldSize(wW, wH) then
        local dx = (b.x - a.x) * wW
        local dy = (b.y - a.y) * wH
        return math_sqrt(dx * dx + dy * dy)
    end
    local dx = b.x - a.x
    local dy = b.y - a.y
    return math_sqrt(dx * dx + dy * dy)
end

local function TieBreakBefore(a, b)
    if a.x ~= b.x then return a.x < b.x end
    if a.y ~= b.y then return a.y < b.y end
    return tostring(a.id or "") < tostring(b.id or "")
end

function FishingPoolModel.ComputeTourLength(ordered, worldWidth, worldHeight)
    if type(ordered) ~= "table" or #ordered < 2 then
        return 0
    end
    local total = 0
    for i = 1, #ordered - 1 do
        total = total + PairDist(ordered[i], ordered[i + 1], worldWidth, worldHeight)
    end
    return total
end

-- Deterministic Nearest-Neighbor + bounded 2-opt open tour starting at the pool nearest to (startX, startY).
-- Guarantees twoOptLength <= nnLength.
function FishingPoolModel.BuildOptimalTour(pools, startX, startY, opts)
    local valid = {}
    if type(pools) == "table" then
        for i = 1, #pools do
            local p = pools[i]
            if type(p) == "table" and IsValidNormCoord(p.x) and IsValidNormCoord(p.y) then
                valid[#valid + 1] = p
            end
        end
    end
    local n = #valid
    if n == 0 then
        return {}, { nnLength = 0, twoOptLength = 0, passes = 0 }
    end
    if n == 1 then
        return { valid[1] }, { nnLength = 0, twoOptLength = 0, passes = 0 }
    end

    opts = type(opts) == "table" and opts or {}
    local wW, wH = opts.worldWidth, opts.worldHeight
    local sx = IsValidNormCoord(startX) and startX or valid[1].x
    local sy = IsValidNormCoord(startY) and startY or valid[1].y
    local origin = { x = sx, y = sy }

    -- Pick deterministic nearest start node
    local firstIdx = 1
    local firstDist = PairDist(origin, valid[1], wW, wH)
    for i = 2, n do
        local d = PairDist(origin, valid[i], wW, wH)
        if d + 1e-9 < firstDist or (math_sqrt((d - firstDist) * (d - firstDist)) <= 1e-9 and TieBreakBefore(valid[i], valid[firstIdx])) then
            firstIdx = i
            firstDist = d
        end
    end

    -- Nearest-Neighbor open path
    local used = {}
    local order = { valid[firstIdx] }
    used[firstIdx] = true
    for _ = 2, n do
        local cur = order[#order]
        local bestIdx, bestDist = nil, nil
        for j = 1, n do
            if not used[j] then
                local d = PairDist(cur, valid[j], wW, wH)
                if (not bestIdx)
                    or (d + 1e-9 < bestDist)
                    or (math_sqrt((d - bestDist) * (d - bestDist)) <= 1e-9 and TieBreakBefore(valid[j], valid[bestIdx]))
                then
                    bestIdx = j
                    bestDist = d
                end
            end
        end
        used[bestIdx] = true
        order[#order + 1] = valid[bestIdx]
    end

    local nnLength = FishingPoolModel.ComputeTourLength(order, wW, wH)

    -- Bounded 2-opt (keeps index 1 fixed as starting stop)
    local passes = 0
    local improved = true
    while improved and passes < MAX_TWOOPT_PASSES do
        improved = false
        passes = passes + 1
        for i = 2, n - 1 do
            for k = i + 1, n do
                local a = order[i - 1]
                local b = order[i]
                local c = order[k]
                local dNext = order[k + 1]
                local oldCost = PairDist(a, b, wW, wH) + (dNext and PairDist(c, dNext, wW, wH) or 0)
                local newCost = PairDist(a, c, wW, wH) + (dNext and PairDist(b, dNext, wW, wH) or 0)
                if newCost + 1e-6 < oldCost then
                    local lo, hi = i, k
                    while lo < hi do
                        order[lo], order[hi] = order[hi], order[lo]
                        lo = lo + 1
                        hi = hi - 1
                    end
                    improved = true
                end
            end
        end
    end

    local twoOptLength = FishingPoolModel.ComputeTourLength(order, wW, wH)
    return order, { nnLength = nnLength, twoOptLength = twoOptLength, passes = passes }
end

-- Computes player-heading-relative radar vector (rx: right+, ry: forward+) and metric distance (distM).
-- WoW GetPlayerFacing(): 0 = North, pi/2 = West, pi = South, 3pi/2 = East (counter-clockwise).
function FishingPoolModel.ComputeRelativeVector(px, py, tx, ty, facingRad, worldWidth, worldHeight)
    if not (IsValidNormCoord(px) and IsValidNormCoord(py) and IsValidNormCoord(tx) and IsValidNormCoord(ty)) then
        return nil
    end
    if not IsValidWorldSize(worldWidth, worldHeight) then
        return nil
    end
    local f = IsFiniteNum(facingRad) and facingRad or 0
    -- East+ = (tx - px)*W, North+ = (py - ty)*H (WoW map y increases downward toward South)
    local dEast = (tx - px) * worldWidth
    local dNorth = (py - ty) * worldHeight
    local distM = math_sqrt(dEast * dEast + dNorth * dNorth)
    if distM <= 1e-9 then
        return { rx = 0, ry = 0, distM = 0 }
    end
    -- Forward unit vector for WoW facing f: (-sin(f), cos(f)) in (East, North)
    -- Right unit vector: (cos(f), sin(f)) in (East, North)
    local sf = math_sin(f)
    local cf = math_cos(f)
    local forward = (-dEast * sf) + (dNorth * cf)
    local right = (dEast * cf) + (dNorth * sf)
    return { rx = right, ry = forward, distM = distM }
end
