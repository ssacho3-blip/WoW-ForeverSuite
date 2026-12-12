-- Module: Domain/WorldMapModel.lua
-- Responsibility: Pure WorldMap cursor/player coordinate math, formatter (zero-fabrication "-"), and Service NPC/Entrance POI filter.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local string_format = string.format
local string_lower = string.lower
local string_find = string.find
local table_insert = table.insert

local WorldMapModel = {}
ns.Domain.WorldMapModel = WorldMapModel

-- Built-in essential capital / dungeon entrance fallback POIs (augmented automatically by ForeverSuite_Data_Atlas when loaded)
WorldMapModel.CORE_POIS = {
    { mapID = 1453, x = 0.5160, y = 0.6940, name = "스톰윈드 지하감옥 입구", category = "dungeon", faction = "A" },
    { mapID = 1453, x = 0.4956, y = 0.8580, name = "제니아 캐논 (마법사 상급자)", category = "trainer", class = "MAGE", faction = "A" },
    { mapID = 1453, x = 0.4843, y = 0.5022, name = "그레이슨 섀도브레이커 (성기사 상급자)", category = "trainer", class = "PALADIN", faction = "A" },
    { mapID = 1453, x = 0.4953, y = 0.4460, name = "대여사제 로레나 (사제 상급자)", category = "trainer", class = "PRIEST", faction = "A" },
    { mapID = 1453, x = 0.6735, y = 0.3625, name = "아인리스 브라이트스피어 (사냥꾼 상급자)", category = "trainer", class = "HUNTER", faction = "A" },
    { mapID = 1453, x = 0.7820, y = 0.5320, name = "스테판 라이백 (요리 상급자)", category = "trainer", faction = "A" },
    { mapID = 1454, x = 0.5280, y = 0.4960, name = "성난불길 협곡 입구", category = "dungeon", faction = "H" },
    { mapID = 1454, x = 0.3835, y = 0.8556, name = "페프레도 (마법사 상급자)", category = "trainer", class = "MAGE", faction = "H" },
    { mapID = 1454, x = 0.6605, y = 0.1853, name = "오르막 그림샷 (사냥꾼 상급자)", category = "trainer", class = "HUNTER", faction = "H" },
    { mapID = 1454, x = 0.3601, y = 0.8773, name = "시예라 (사제 상급자)", category = "trainer", class = "PRIEST", faction = "H" },
    { mapID = 1454, x = 0.5750, y = 0.5390, name = "잠자 (요리 상급자)", category = "trainer", faction = "H" },
    { mapID = 1436, x = 0.4200, y = 0.7200, name = "죽음의 폐광 입구", category = "dungeon", faction = "AH" },
    { mapID = 1413, x = 0.4600, y = 0.3630, name = "통곡의 동굴 입구", category = "dungeon", faction = "AH" },
    { mapID = 1421, x = 0.4472, y = 0.6777, name = "그림자송곳니 성채 입구", category = "dungeon", faction = "AH" },
    { mapID = 1420, x = 0.8230, y = 0.3340, name = "붉은십자군 수도원 입구", category = "dungeon", faction = "AH" },
    { mapID = 1446, x = 0.3873, y = 0.2010, name = "줄파락 입구", category = "dungeon", faction = "AH" },
    { mapID = 1427, x = 0.3480, y = 0.8530, name = "검은바위 나락 입구", category = "dungeon", faction = "AH" },
    { mapID = 1422, x = 0.6970, y = 0.7320, name = "스칼로맨스 입구", category = "dungeon", faction = "AH" },
    { mapID = 1423, x = 0.2650, y = 0.1040, name = "스트라솔름 입구", category = "dungeon", faction = "AH" },
}

-- Computes normalized WoW map coordinates (0..1, top-left origin) from raw screen cursor position and canvas metrics.
-- Returns nil, nil when cursor is outside the canvas or any metric is invalid/NaN.
function WorldMapModel.ComputeCursorCoords(cursorX, cursorY, effScale, left, bottom, width, height)
    if type(cursorX) ~= "number" or type(cursorY) ~= "number"
        or type(effScale) ~= "number" or effScale <= 0
        or type(left) ~= "number" or type(bottom) ~= "number"
        or type(width) ~= "number" or width <= 0
        or type(height) ~= "number" or height <= 0
    then
        return nil, nil
    end
    if cursorX ~= cursorX or cursorY ~= cursorY or effScale ~= effScale then
        return nil, nil
    end
    local sx = cursorX / effScale
    local sy = cursorY / effScale
    local nx = (sx - left) / width
    local ny = 1 - ((sy - bottom) / height)
    if nx < 0 or nx > 1 or ny < 0 or ny > 1 then
        return nil, nil
    end
    return nx, ny
end

-- Formats normalized (0..1) coords as "42.5, 66.1". Never fabricates 0.0 on nil/invalid input.
function WorldMapModel.FormatCoordPair(x, y)
    if type(x) ~= "number" or type(y) ~= "number" or x ~= x or y ~= y then
        return "-"
    end
    if x < 0 or x > 1 or y < 0 or y > 1 then
        return "-"
    end
    return string_format("%.1f, %.1f", x * 100, y * 100)
end

-- Projects normalized map coordinates (0..1, top-left origin) to UIParent screen coordinates given read-only canvas metrics.
-- When metrics.clip is provided (ScrollContainer visible viewport), points outside the visible viewport return nil, nil
-- so zoomed/panned pins NEVER leak outside the WorldMap frame.
function WorldMapModel.ProjectMapToScreen(nx, ny, metrics)
    if type(nx) ~= "number" or type(ny) ~= "number" or type(metrics) ~= "table" then
        return nil, nil
    end
    if nx ~= nx or ny ~= ny or nx < 0 or nx > 1 or ny < 0 or ny > 1 then
        return nil, nil
    end
    if type(metrics.left) ~= "number" or metrics.left ~= metrics.left
        or type(metrics.bottom) ~= "number" or metrics.bottom ~= metrics.bottom
        or type(metrics.width) ~= "number" or metrics.width ~= metrics.width or metrics.width <= 0
        or type(metrics.height) ~= "number" or metrics.height ~= metrics.height or metrics.height <= 0
    then
        return nil, nil
    end
    local sx = metrics.left + (nx * metrics.width)
    local sy = metrics.bottom + ((1 - ny) * metrics.height)
    local clip = metrics.clip
    if type(clip) == "table" and type(clip.left) == "number" and type(clip.right) == "number"
        and type(clip.bottom) == "number" and type(clip.top) == "number"
    then
        if sx < clip.left or sx > clip.right or sy < clip.bottom or sy > clip.top then
            return nil, nil
        end
    end
    return sx, sy
end

-- Clips a UIParent-space rectangle (left, bottom, right, top) and its UV range (u1, u2, v1, v2) against metrics.clip.
-- Returns nil when completely outside the visible WorldMap viewport.
function WorldMapModel.ClipOverlayRect(left, bottom, right, top, u1, u2, v1, v2, clip)
    if type(left) ~= "number" or type(bottom) ~= "number" or type(right) ~= "number" or type(top) ~= "number" then
        return nil
    end
    if right <= left or top <= bottom then
        return nil
    end
    local cu1, cu2, cv1, cv2 = u1 or 0, u2 or 1, v1 or 0, v2 or 1
    if type(clip) ~= "table" or type(clip.left) ~= "number" or type(clip.right) ~= "number"
        or type(clip.bottom) ~= "number" or type(clip.top) ~= "number"
    then
        return left, bottom, right - left, top - bottom, cu1, cu2, cv1, cv2
    end
    local nl = (left > clip.left) and left or clip.left
    local nr = (right < clip.right) and right or clip.right
    local nb = (bottom > clip.bottom) and bottom or clip.bottom
    local nt = (top < clip.top) and top or clip.top
    if nr <= nl or nt <= nb then
        return nil
    end
    local w = right - left
    local h = top - bottom
    local du = cu2 - cu1
    local dv = cv2 - cv1
    local nu1 = cu1 + ((nl - left) / w) * du
    local nu2 = cu1 + ((nr - left) / w) * du
    -- WoW texture V=0 is TOP, V=1 is BOTTOM
    local nv1 = cv1 + ((top - nt) / h) * dv
    local nv2 = cv1 + ((top - nb) / h) * dv
    return nl, nb, nr - nl, nt - nb, nu1, nu2, nv1, nv2
end

local math_abs = math.abs
local math_floor = math.floor
local table_sort = table.sort

-- WoW Classic green-quest range below player level (SSOT: delegates to QuestTrackerModel.GetQuestGreenRange).
function WorldMapModel.GetClassicGreenRange(playerLevel)
    if ns.Domain and ns.Domain.QuestTrackerModel and type(ns.Domain.QuestTrackerModel.GetQuestGreenRange) == "function" then
        return ns.Domain.QuestTrackerModel.GetQuestGreenRange(playerLevel)
    end
    local lv = (type(playerLevel) == "number" and playerLevel > 0) and math_floor(playerLevel) or 1
    if lv <= 5 then return 4 end
    if lv <= 9 then return 5 end
    if lv <= 19 then return 6 end
    if lv <= 29 then return 7 end
    if lv <= 39 then return 8 end
    if lv <= 49 then return 9 end
    if lv <= 54 then return 10 end
    if lv <= 59 then return 11 end
    return 12
end

-- Pure level-appropriateness predicate for WorldMap `!` quest start pins.
-- Modes (opts.levelFilter):
--   "appropriate" (default): minLevel <= playerLevel AND (playerLevel - below) <= level <= (playerLevel + above)
--                            where below = (playerLevel >= 60 and 7 or 5), above = 3.
--   "available":             minLevel <= playerLevel AND level > (playerLevel - classicGreenRange) (excludes gray).
--   "all":                   no level filtering.
function WorldMapModel.IsQuestLevelAppropriate(questLevel, minLevel, playerLevel, opts)
    opts = type(opts) == "table" and opts or {}
    local mode = opts.levelFilter or "appropriate"
    if mode == "all" then
        return true
    end
    if type(playerLevel) ~= "number" or playerLevel <= 0 then
        return true
    end
    local pLv = math_floor(playerLevel)
    local mLv = (type(minLevel) == "number" and minLevel > 0) and math_floor(minLevel) or 0
    if mLv > 0 and pLv < mLv then
        return false
    end
    local qLv = (type(questLevel) == "number" and questLevel > 0) and math_floor(questLevel) or 0
    if qLv <= 0 then
        return true
    end
    if mode == "available" then
        local greenRange = WorldMapModel.GetClassicGreenRange(pLv)
        return qLv > (pLv - greenRange)
    end
    -- Default "appropriate": crisp leveling band (-5/+3, or Lv 53..60 at cap)
    local below = (type(opts.belowLevels) == "number" and opts.belowLevels >= 0)
        and math_floor(opts.belowLevels)
        or ((pLv >= 60) and 7 or 5)
    local above = (type(opts.aboveLevels) == "number" and opts.aboveLevels >= 0)
        and math_floor(opts.aboveLevels)
        or 3
    return qLv >= (pLv - below) and qLv <= (pLv + above)
end

-- Canonicalize faction vocabularies across all packs ("A"/"Alliance" -> "Alliance", "H"/"Horde" -> "Horde", "AH"/"Both"/"" -> "Both").
function WorldMapModel.NormalizeFaction(f)
    if type(f) ~= "string" or f == "" then
        return "Both"
    end
    if f == "A" or f == "Alliance" then
        return "Alliance"
    end
    if f == "H" or f == "Horde" then
        return "Horde"
    end
    return "Both"
end

-- Filters WorldMap `!` quest start pins for a viewed mapID (excludes completed, in-log, wrong-faction,
-- unmet prereqs, and out-of-level-band quests when opts.playerLevel is given).
function WorldMapModel.FilterQuestPins(allPins, mapID, opts)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 then
        return out
    end
    opts = type(opts) == "table" and opts or {}
    local faction = opts.faction and WorldMapModel.NormalizeFaction(opts.faction) or nil
    if faction == "Both" then faction = nil end
    local completedSet = type(opts.completedSet) == "table" and opts.completedSet or {}
    local inLogSet = type(opts.inLogSet) == "table" and opts.inLogSet or {}
    local cap = (type(opts.limit) == "number" and opts.limit > 0) and opts.limit or 36
    local playerLevel = (type(opts.playerLevel) == "number" and opts.playerLevel > 0) and math_floor(opts.playerLevel) or nil
    local dedupeCoords = (opts.dedupeCoords == true)

    local candidates = {}
    for _, p in ipairs(allPins or {}) do
        if type(p) == "table" and p.mapID == mapID and type(p.questID) == "number" then
            local pf = WorldMapModel.NormalizeFaction(p.faction)
            local fOk = (not faction) or pf == "Both" or pf == faction
            local notDone = (completedSet[p.questID] ~= true) and (inLogSet[p.questID] ~= true)
            local prereqOk = (type(p.prereqID) ~= "number") or (p.prereqID <= 0) or (completedSet[p.prereqID] ~= false)
            local lvOk = (playerLevel == nil) or WorldMapModel.IsQuestLevelAppropriate(p.level, p.minLevel, playerLevel, opts)
            if fOk and notDone and prereqOk and lvOk then
                table_insert(candidates, p)
            end
        end
    end

    if playerLevel then
        table_sort(candidates, function(a, b)
            local da = (type(a.level) == "number" and a.level > 0) and math_abs(a.level - playerLevel) or 999
            local db = (type(b.level) == "number" and b.level > 0) and math_abs(b.level - playerLevel) or 999
            if da ~= db then
                return da < db
            end
            return (a.questID or 0) < (b.questID or 0)
        end)
    end

    local byCoord = dedupeCoords and {} or nil
    for _, p in ipairs(candidates) do
        if byCoord and type(p.x) == "number" and type(p.y) == "number" then
            local ck = tostring(math_floor(p.x * 200 + 0.5)) .. ":" .. tostring(math_floor(p.y * 200 + 0.5))
            local existing = byCoord[ck]
            if existing then
                existing.extraCount = (existing.extraCount or 0) + 1
            elseif #out < cap then
                local copy = {
                    mapID = p.mapID,
                    x = p.x,
                    y = p.y,
                    questID = p.questID,
                    title = p.title,
                    level = p.level,
                    minLevel = p.minLevel,
                    npc = p.npc,
                    faction = p.faction,
                    prereqID = p.prereqID,
                    extraCount = 0,
                }
                byCoord[ck] = copy
                table_insert(out, copy)
            end
        else
            if #out >= cap then
                break
            end
            table_insert(out, p)
        end
    end
    return out
end

function WorldMapModel.FilterPOIs(pois, mapID, category, query, limit, faction)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 then
        return out
    end
    local q = string_lower(tostring(query or ""))
    local maxN = (type(limit) == "number" and limit > 0) and limit or 12
    local normPlayerFaction = faction and WorldMapModel.NormalizeFaction(faction) or nil
    if normPlayerFaction == "Both" then normPlayerFaction = nil end
    for _, p in ipairs(pois or {}) do
        if type(p) == "table" and p.mapID == mapID then
            local catOk = (not category) or category == "all" or p.category == category or p.kind == category
            local pf = WorldMapModel.NormalizeFaction(p.faction)
            local facOk = (not normPlayerFaction) or pf == "Both" or pf == normPlayerFaction
            if catOk and facOk then
                local name = tostring(p.name or "")
                local svc = tostring(p.service or "")
                local hay = string_lower(name .. " " .. svc)
                if q == "" or string_find(hay, q, 1, true) then
                    table_insert(out, p)
                    if #out >= maxN then
                        break
                    end
                end
            end
        end
    end
    return out
end

local tonumber = tonumber
local math_ceil = math.ceil
local math_min = math.min
local string_gmatch = string.gmatch

-- E6: Filter WorldMap Fog-of-War reveal tiles for a mapID
function WorldMapModel.FilterRevealTiles(revealRows, mapID)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 or type(revealRows) ~= "table" then return out end
    for _, r in ipairs(revealRows) do
        if type(r) == "table" and r.mapID == mapID and type(r.filesCsv) == "string" and r.filesCsv ~= "" then
            table_insert(out, r)
        end
    end
    return out
end

-- E6: Decompose multi-file WorldMapOverlay tile (e.g. 512x256 -> 2 x tileWidth x tileHeight sub-tiles) accurately
function WorldMapModel.ExpandRevealSubTiles(tile, exploredSet, tileW, tileH)
    local out = {}
    if type(tile) ~= "table" or type(tile.filesCsv) ~= "string" then return out end
    local ids = {}
    for tok in string_gmatch(tile.filesCsv, "%d+") do
        local fid = tonumber(tok)
        if fid and fid > 0 then ids[#ids + 1] = fid end
    end
    if #ids == 0 then return out end
    local exp = type(exploredSet) == "table" and exploredSet or {}
    local stepW = (type(tileW) == "number" and tileW > 0) and tileW or 256
    local stepH = (type(tileH) == "number" and tileH > 0) and tileH or 256
    local tw = (type(tile.w) == "number" and tile.w > 0) and tile.w or stepW
    local th = (type(tile.h) == "number" and tile.h > 0) and tile.h or stepH
    local ox = (type(tile.x) == "number") and tile.x or 0
    local oy = (type(tile.y) == "number") and tile.y or 0
    local cols = math_ceil(tw / stepW)
    if cols < 1 then cols = 1 end
    for idx, fid in ipairs(ids) do
        if not exp[fid] then
            local c = (idx - 1) % cols
            local r = (idx - 1 - c) / cols
            local sx = ox + c * stepW
            local sy = oy + r * stepH
            local sw = math_min(stepW, tw - c * stepW)
            local sh = math_min(stepH, th - r * stepH)
            if sw > 0 and sh > 0 then
                local fw, fh = 16, 16
                while fw < sw do fw = fw * 2 end
                while fh < sh do fh = fh * 2 end
                table_insert(out, {
                    fileID = fid,
                    x = sx,
                    y = sy,
                    w = sw,
                    h = sh,
                    u2 = sw / fw,
                    v2 = sh / fh,
                })
            end
        end
    end
    return out
end

-- E7: Filter Gather Heatmap sprites for a mapID
function WorldMapModel.FilterGatherHeatmaps(rows, mapID, limit)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 or type(rows) ~= "table" then return out end
    local cap = (type(limit) == "number" and limit > 0) and limit or 6
    for _, r in ipairs(rows) do
        if type(r) == "table" and r.mapID == mapID and type(r.file) == "string" and r.file ~= "" then
            table_insert(out, r)
            if #out >= cap then break end
        end
    end
    return out
end

-- E7: Filter Hunter Pet Density Heatmap sprites for a mapID (with exact source rect x0,x1,y0,y1)
function WorldMapModel.FilterPetHeatmaps(rows, mapID, limit)
    local out = {}
    if type(mapID) ~= "number" or mapID <= 0 or type(rows) ~= "table" then return out end
    local cap = (type(limit) == "number" and limit > 0) and limit or 12
    for _, r in ipairs(rows) do
        if type(r) == "table" and r.mapID == mapID and type(r.file) == "string" and r.file ~= "" then
            table_insert(out, r)
            if #out >= cap then break end
        end
    end
    return out
end

-- E3: Selectable Navigation Arrow Styles (GodJohnson Gold-Border 3-layer procedural + ForeverSuite_Media_Assets/Arrows/)
WorldMapModel.ARROW_STYLES = {
    { id = "gold_classic", label = "갓존스 황금 화살표", texture = nil, procedural = true },
    { id = "minimal", label = "심플 화살표",     texture = nil },
    { id = "classic", label = "클래식 라운드",   texture = "Interface\\AddOns\\ForeverSuite_Media_Assets\\Arrows\\Rounded418\\roundedClassic-face.tga" },
    { id = "compass", label = "나침반 링",       texture = "Interface\\AddOns\\ForeverSuite_Media_Assets\\Arrows\\CompassRim.tga" },
    { id = "wedge",   label = "쐐기 3D",         texture = "Interface\\AddOns\\ForeverSuite_Media_Assets\\Arrows\\Rounded418\\roundedWedge-face.tga" },
    { id = "crest",   label = "문장 장식",       texture = "Interface\\AddOns\\ForeverSuite_Media_Assets\\Arrows\\CrestRim.tga" },
    { id = "spear",   label = "창날 화살표",     texture = "Interface\\AddOns\\ForeverSuite_Media_Assets\\Arrows\\SpearRim.tga" },
}

function WorldMapModel.ResolveArrowTexture(styleId)
    for _, st in ipairs(WorldMapModel.ARROW_STYLES) do
        if st.id == styleId then return st.texture end
    end
    return nil
end

-- Clean World Map v2: 1-click preset taxonomy (MapTidy / The War Within / Questie benchmark)
WorldMapModel.MAP_PRESETS = {
    quest  = { id = "quest",  label = "퀘스트",   showQuests = true,  poiCategories = { dungeon = true } },
    travel = { id = "travel", label = "던전·교통", showQuests = false, poiCategories = { dungeon = true, transport = true } },
    npc    = { id = "npc",    label = "마을NPC",  showQuests = false, poiCategories = { dungeon = true, trainer = true, service = true, transport = true } },
    clean  = { id = "clean",  label = "핀숨김",   showQuests = false, poiCategories = {} },
}

function WorldMapModel.NormalizeMapPreset(preset)
    if type(preset) == "string" and WorldMapModel.MAP_PRESETS[preset] then
        return preset
    end
    return "quest"
end

function WorldMapModel.AllowsPinKindForPreset(kind, preset, activeCategory)
    local pId = WorldMapModel.NormalizeMapPreset(preset)
    if pId == "clean" then
        return false
    end
    local def = WorldMapModel.MAP_PRESETS[pId]
    if kind == "quest_turnin" or kind == "quest_active" or kind == "quest" then
        return def.showQuests == true
    end
    -- Intersect explicit category filter strictly within preset's allowed POI categories
    if not (def.poiCategories[kind] == true) then
        return false
    end
    if type(activeCategory) == "string" and activeCategory ~= "" and activeCategory ~= "all" then
        return kind == activeCategory
    end
    return true
end

-- Questie-style visual hierarchy + contextual focus fade + zoom scale
local PIN_VISUAL_BASE = {
    quest_turnin = { priority = 100, size = 20, alpha = 1.00, fadeAlpha = 1.00, trim = false },
    quest_active = { priority = 85,  size = 16, alpha = 0.94, fadeAlpha = 0.55, trim = true },
    quest        = { priority = 70,  size = 15, alpha = 0.86, fadeAlpha = 0.45, trim = false },
    dungeon      = { priority = 60,  size = 15, alpha = 0.84, fadeAlpha = 0.50, trim = true },
    fishing_pool = { priority = 58,  size = 14, alpha = 0.90, fadeAlpha = 0.48, trim = true },
    transport    = { priority = 55,  size = 14, alpha = 0.80, fadeAlpha = 0.48, trim = true },
    trainer      = { priority = 40,  size = 13, alpha = 0.74, fadeAlpha = 0.45, trim = true },
    service      = { priority = 40,  size = 13, alpha = 0.74, fadeAlpha = 0.45, trim = true },
}

function WorldMapModel.FilterPinsByFocus(pins, focusedQuestID)
    if type(pins) ~= "table" then return {} end
    if type(focusedQuestID) ~= "number" or focusedQuestID <= 0 then
        return pins
    end
    local out = {}
    for i = 1, #pins do
        local p = pins[i]
        if type(p) == "table" then
            local k = p.kind
            local isQuestPin = (k == "quest_active" or k == "quest_turnin" or k == "quest_avail")
            if (not isQuestPin) or p.questID == focusedQuestID then
                out[#out + 1] = p
            end
        end
    end
    return out
end

function WorldMapModel.GetPinVisualSpec(kind, opts)
    opts = type(opts) == "table" and opts or {}
    local base = PIN_VISUAL_BASE[kind] or PIN_VISUAL_BASE.service
    local priority = base.priority
    local size = base.size
    local alpha = base.alpha
    if opts.isHovered == true then
        priority = 100
        size = 22
        alpha = 1.00
    elseif kind == "quest_active" and opts.isSuperTracked == true then
        priority = 95
        size = 19
        alpha = 1.00
    elseif opts.hasSuperTrack == true and kind ~= "quest_turnin" then
        alpha = base.fadeAlpha
    end
    local z = (type(opts.zoomFactor) == "number" and opts.zoomFactor > 0) and opts.zoomFactor or 1.0
    local zMult = 1.0 + ((z - 1.0) * 0.15)
    if zMult < 0.85 then zMult = 0.85 elseif zMult > 1.15 then zMult = 1.15 end
    return {
        priority = priority,
        size = math_floor(size * zMult + 0.5),
        alpha = alpha,
        trim = base.trim,
    }
end

-- Google Maps / Questie screen-space radius clustering (replaces 7-way square fan-out clutter)
function WorldMapModel.ClusterScreenPins(projectedPins, radiusPx)
    local out = {}
    if type(projectedPins) ~= "table" or #projectedPins == 0 then
        return out
    end
    local r = (type(radiusPx) == "number" and radiusPx > 0) and radiusPx or 20
    local r2 = r * r

    local sorted = {}
    for i = 1, #projectedPins do
        sorted[i] = projectedPins[i]
    end
    table_sort(sorted, function(a, b)
        local pa = (a.spec and a.spec.priority) or 0
        local pb = (b.spec and b.spec.priority) or 0
        if pa ~= pb then return pa > pb end
        local qa = (a.item and a.item.questID) or 0
        local qb = (b.item and b.item.questID) or 0
        if qa ~= qb then return qa < qb end
        local la = tostring((a.item and a.item.label) or "")
        local lb = tostring((b.item and b.item.label) or "")
        if la ~= lb then return la < lb end
        if a.sx ~= b.sx then return (a.sx or 0) < (b.sx or 0) end
        return (a.sy or 0) < (b.sy or 0)
    end)

    for i = 1, #sorted do
        local entry = sorted[i]
        local sx, sy = entry.sx, entry.sy
        if type(sx) == "number" and type(sy) == "number" then
            local merged = nil
            for j = 1, #out do
                local c = out[j]
                local dx = sx - c.sx
                local dy = sy - c.sy
                if (dx * dx + dy * dy) <= r2 then
                    merged = c
                    break
                end
            end
            if merged then
                merged.count = merged.count + 1
                merged.items[#merged.items + 1] = entry.item
            else
                out[#out + 1] = {
                    rep = entry.item,
                    sx = sx,
                    sy = sy,
                    spec = entry.spec,
                    count = 1,
                    items = { entry.item },
                }
            end
        end
    end
    return out
end

function WorldMapModel.FormatClusterTooltip(cluster)
    if type(cluster) ~= "table" or type(cluster.rep) ~= "table" then
        return ""
    end
    local repLabel = tostring(cluster.rep.label or "목적지")
    local count = (type(cluster.count) == "number" and cluster.count) or 1
    if count <= 1 then
        return repLabel .. " · 클릭 /way"
    end
    local lines = { repLabel }
    local items = type(cluster.items) == "table" and cluster.items or {}
    local maxExtra = 5
    local shown = 0
    for i = 2, #items do
        if shown >= maxExtra then break end
        local it = items[i]
        if type(it) == "table" and type(it.label) == "string" and it.label ~= "" then
            shown = shown + 1
            lines[#lines + 1] = "- " .. it.label
        end
    end
    local rem = (count - 1) - shown
    if rem > 0 then
        lines[#lines + 1] = "- 외 " .. tostring(rem) .. "건 더..."
    end
    lines[#lines + 1] = "클릭: 최우선 목표 /way 안내"
    return table.concat(lines, "\n")
end
