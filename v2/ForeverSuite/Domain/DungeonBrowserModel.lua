-- Module: Domain/DungeonBrowserModel.lua
-- Responsibility: Pure 2-pane Dungeon Browser model (dungeon filter, boss->drop join, quest readiness checklist,
--                 and dungeon run report summary).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local string_gmatch = string.gmatch
local string_format = string.format
local table_insert = table.insert
local table_sort = table.sort

local DungeonBrowserModel = {}
ns.Domain.DungeonBrowserModel = DungeonBrowserModel

function DungeonBrowserModel.ParseIdCsv(csv)
    local out = {}
    if type(csv) ~= "string" or csv == "" then
        return out
    end
    for tok in string_gmatch(csv, "%d+") do
        local n = tonumber(tok)
        if n and n > 0 then
            table_insert(out, n)
        end
    end
    return out
end

function DungeonBrowserModel.FilterDungeons(dungeons, query, raidFilter)
    local out = {}
    if type(dungeons) ~= "table" then return out end
    local q = string_lower(tostring(query or ""))
    for _, d in ipairs(dungeons) do
        if type(d) == "table" and type(d.title) == "string" then
            local modeOk = true
            if raidFilter == "dungeon" then
                modeOk = (d.isRaid ~= true)
            elseif raidFilter == "raid" then
                modeOk = (d.isRaid == true)
            elseif raidFilter == "raid10" then
                modeOk = (d.isRaid == true and d.partySize == 10)
            elseif raidFilter == "raid20" then
                modeOk = (d.isRaid == true and d.partySize == 20)
            end
            if modeOk then
                if q == "" then
                    table_insert(out, d)
                else
                    local hay = string_lower(d.title .. " " .. tostring(d.zone or "") .. " " .. tostring(d.levels or ""))
                    if string_find(hay, q, 1, true) then
                        table_insert(out, d)
                    end
                end
            end
        end
    end
    return out
end

function DungeonBrowserModel.GetBossesForDungeon(allBosses, dungeon)
    local out = {}
    if type(dungeon) ~= "table" then
        return out
    end
    local dKey = tostring(dungeon.id or "")
    local dName = tostring(dungeon.title or "")
    local dInst = (type(dungeon.instance) == "number" and dungeon.instance > 0) and dungeon.instance or nil
    for _, b in ipairs(allBosses or {}) do
        if type(b) == "table" then
            local match = (dInst and b.instance == dInst)
                or (dKey ~= "" and b.dungeonKey == dKey)
                or (dName ~= "" and b.dungeonName == dName)
            if match then
                table_insert(out, b)
            end
        end
    end
    return out
end

function DungeonBrowserModel.IndexLootByItemID(allLoot)
    local idx = {}
    for _, it in ipairs(allLoot or {}) do
        if type(it) == "table" and type(it.itemID) == "number" and it.itemID > 0 then
            idx[it.itemID] = it
        end
    end
    return idx
end

function DungeonBrowserModel.GetDropsForBoss(boss, lootByID)
    local out = {}
    if type(boss) ~= "table" then
        return out
    end
    local ids = DungeonBrowserModel.ParseIdCsv(boss.itemsCsv)
    local map = type(lootByID) == "table" and lootByID or {}
    for _, iid in ipairs(ids) do
        local it = map[iid]
        if it then
            table_insert(out, it)
        else
            table_insert(out, {
                itemID = iid,
                title = "아이템 #" .. tostring(iid),
                quality = nil,
                placeholder = true,
                itemLevel = 0,
                slot = "",
                zone = boss.title or "보스 드랍",
            })
        end
    end
    return out
end

-- Evaluates live quest preparation checklist for a dungeon (supports Horde/Alliance/All faction filter).
-- statusMap: { completed = { [qid]=true|false|nil }, inLog = { [qid]=true } }
function DungeonBrowserModel.MatchesQuestFaction(qFaction, factionFilter)
    if not factionFilter or factionFilter == "All" or factionFilter == "Both" or factionFilter == "" then
        return true
    end
    if not qFaction or qFaction == "Both" or qFaction == "" then
        return true
    end
    return qFaction == factionFilter
end

function DungeonBrowserModel.BuildQuestReadiness(allQuests, dungeon, statusMap, factionFilter)
    local rows = {}
    local counts = { total = 0, completed = 0, inLog = 0, available = 0, prereq = 0 }
    if type(dungeon) ~= "table" then
        return rows, counts
    end
    local dKey = tostring(dungeon.id or "")
    local dName = tostring(dungeon.title or "")
    local st = type(statusMap) == "table" and statusMap or {}
    local comp = type(st.completed) == "table" and st.completed or {}
    local inLog = type(st.inLog) == "table" and st.inLog or {}

    for _, q in ipairs(allQuests or {}) do
        if type(q) == "table" and (q.dungeonKey == dKey or q.dungeonName == dName)
            and DungeonBrowserModel.MatchesQuestFaction(q.faction, factionFilter)
        then
            local qid = q.questID
            local state = "AVAILABLE"
            if comp[qid] == true then
                state = "COMPLETED"
                counts.completed = counts.completed + 1
            elseif inLog[qid] == true then
                state = "IN_LOG"
                counts.inLog = counts.inLog + 1
            elseif type(q.prereqID) == "number" and q.prereqID > 0 and comp[q.prereqID] == false then
                state = "PREREQ_NEEDED"
                counts.prereq = counts.prereq + 1
            else
                counts.available = counts.available + 1
            end
            counts.total = counts.total + 1
            table_insert(rows, {
                quest = q,
                state = state,
            })
        end
    end
    return rows, counts
end

function DungeonBrowserModel.FormatDuration(sec)
    if type(sec) ~= "number" or sec < 0 or sec ~= sec then
        return "00:00"
    end
    local s = math_floor(sec)
    local m = math_floor(s / 60)
    local r = s - m * 60
    return string_format("%02d:%02d", m, r)
end

-- B5: Resolve interior map pages & boss pins for a dungeon (from dungeon_map_meta pack)
function DungeonBrowserModel.GetMapPagesForDungeon(metaRows, dungeon)
    local pages, notes = {}, {}
    if type(dungeon) ~= "table" or type(metaRows) ~= "table" then
        return pages, notes
    end
    local dInst = (type(dungeon.instance) == "number" and dungeon.instance > 0) and dungeon.instance or nil
    local dName = tostring(dungeon.title or "")
    for _, m in ipairs(metaRows) do
        if type(m) == "table" then
            local instMatch = dInst and m.instance == dInst
            local nameMatch = (not instMatch) and dName ~= "" and type(m.title) == "string" and string_find(m.title, dName, 1, true)
            if instMatch or nameMatch then
                if m.pageIndex == 99 then
                    table_insert(notes, m)
                elseif type(m.texture) == "string" and m.texture ~= "" then
                    table_insert(pages, m)
                end
            end
        end
    end
    return pages, notes
end

-- B5: Parse "1:280:38|2:252:22|C:254:157" into pixel pin list on 512x512 artwork
function DungeonBrowserModel.ParseBossPins(csv)
    local pins = {}
    if type(csv) ~= "string" or csv == "" then return pins end
    for entry in string_gmatch(csv, "[^|]+") do
        local label, xs, ys = string.match(entry, "^([^:]+):([%d%.%-]+):([%d%.%-]+)$")
        local x, y = tonumber(xs), tonumber(ys)
        if label and x and y then
            table_insert(pins, {
                label = label,
                px = x,
                py = y,
                nx = x / 512.0,
                ny = y / 512.0,
            })
        end
    end
    return pins
end

function DungeonBrowserModel.ResolveMapTexturePath(page)
    if type(page) ~= "table" or type(page.texture) ~= "string" or page.texture == "" then
        return nil
    end
    local tex = page.texture
    local ext = (type(page.extension) == "string" and page.extension ~= "") and page.extension or "tga"
    if string_find(tex, "^Dungeon%d+$") then
        return "Interface\\AddOns\\ForeverSuite_Media_Assets\\Dungeon4130\\" .. tex .. "." .. ext
    end
    return "Interface\\AddOns\\ForeverSuite_Media_Assets\\Maps\\" .. tex .. "." .. ext
end

-- B6: Filter verified step-by-step dungeon quest checklists for a dungeon (faction-safe, exclusive-deduped, chain-ordered)
function DungeonBrowserModel.FilterStepsForDungeon(stepRows, dungeon, dungeonQuestSet, completedSet, factionFilter)
    local out = {}
    if type(stepRows) ~= "table" or type(dungeon) ~= "table" then return out end
    local dName = tostring(dungeon.title or "")
    local qSet = type(dungeonQuestSet) == "table" and dungeonQuestSet or {}
    local comp = type(completedSet) == "table" and completedSet or {}
    local matched = {}
    local matchedById = {}
    for idx, st in ipairs(stepRows) do
        if type(st) == "table" and type(st.questID) == "number" then
            local match = qSet[st.questID] == true
                or (dName ~= "" and type(st.dungeon) == "string" and st.dungeon == dName)
                or (dName ~= "" and type(st.source) == "string" and string_find(st.source, dName, 1, true) ~= nil)
            if match and DungeonBrowserModel.MatchesQuestFaction(st.faction, factionFilter) then
                if not matchedById[st.questID] then
                    local rec = { step = st, done = (comp[st.questID] == true), origIdx = idx }
                    matched[#matched + 1] = rec
                    matchedById[st.questID] = rec
                end
            end
        end
    end

    -- Symmetric exclusive-group conflict resolution:
    -- Treat an exclusiveCsv edge declared on either row as undirected, then retain in deterministic priority order:
    -- completed quests first (lowest questID first), then pending quests (lowest questID first).
    local conflicts = {}
    local function addConflict(a, b)
        if a == b or not (matchedById[a] and matchedById[b]) then return end
        conflicts[a] = conflicts[a] or {}
        conflicts[a][b] = true
        conflicts[b] = conflicts[b] or {}
        conflicts[b][a] = true
    end
    for _, rec in ipairs(matched) do
        local qid = rec.step.questID
        local exclIds = DungeonBrowserModel.ParseIdCsv(rec.step.exclusiveCsv)
        for _, otherId in ipairs(exclIds) do
            addConflict(qid, otherId)
        end
    end
    local prio = {}
    for _, rec in ipairs(matched) do prio[#prio + 1] = rec end
    table_sort(prio, function(a, b)
        if a.done ~= b.done then return a.done == true end
        if a.step.questID ~= b.step.questID then return a.step.questID < b.step.questID end
        return a.origIdx < b.origIdx
    end)
    local keptById, visible = {}, {}
    for _, rec in ipairs(prio) do
        local qid = rec.step.questID
        local blocked = false
        local nbrs = conflicts[qid]
        if nbrs then
            for otherId in pairs(nbrs) do
                if keptById[otherId] then
                    blocked = true
                    break
                end
            end
        end
        if not blocked then
            keptById[qid] = rec
            visible[#visible + 1] = rec
        end
    end

    -- Iterative Kahn topological sort over ONLY visible steps (zero recursion depth limit, cycle-safe, deterministic)
    local function stepLess(a, b)
        local al = (type(a.step.questLevel) == "number" and a.step.questLevel > 0) and a.step.questLevel or 999
        local bl = (type(b.step.questLevel) == "number" and b.step.questLevel > 0) and b.step.questLevel or 999
        if al ~= bl then return al < bl end
        if a.step.questID ~= b.step.questID then return a.step.questID < b.step.questID end
        return a.origIdx < b.origIdx
    end
    local indeg, dependents = {}, {}
    for _, rec in ipairs(visible) do
        local qid = rec.step.questID
        indeg[qid] = 0
        dependents[qid] = {}
    end
    for _, rec in ipairs(visible) do
        local qid = rec.step.questID
        local seenReq = {}
        local reqs = DungeonBrowserModel.ParseIdCsv(rec.step.requiresCsv)
        for _, rid in ipairs(reqs) do
            if rid ~= qid and keptById[rid] and not seenReq[rid] then
                seenReq[rid] = true
                indeg[qid] = indeg[qid] + 1
                dependents[rid][#dependents[rid] + 1] = qid
            end
        end
    end
    local ready = {}
    for _, rec in ipairs(visible) do
        if indeg[rec.step.questID] == 0 then
            ready[#ready + 1] = rec
        end
    end
    table_sort(ready, stepLess)
    local emitted = {}
    while #ready > 0 do
        local cur = ready[1]
        for i = 1, #ready - 1 do ready[i] = ready[i + 1] end
        ready[#ready] = nil
        local qid = cur.step.questID
        emitted[qid] = true
        table_insert(out, cur)
        local added = false
        for _, depId in ipairs(dependents[qid]) do
            indeg[depId] = indeg[depId] - 1
            if indeg[depId] == 0 then
                ready[#ready + 1] = keptById[depId]
                added = true
            end
        end
        if added then
            table_sort(ready, stepLess)
        end
    end
    -- Append any cyclic remainder in deterministic (questLevel, questID, origIdx) order
    local cyclic = {}
    for _, rec in ipairs(visible) do
        if not emitted[rec.step.questID] then
            cyclic[#cyclic + 1] = rec
        end
    end
    if #cyclic > 0 then
        table_sort(cyclic, stepLess)
        for _, rec in ipairs(cyclic) do
            table_insert(out, rec)
        end
    end
    return out
end

-- B6: Lookup creature portrait displayID / fileDataID by npcID
function DungeonBrowserModel.IndexPortraitsByNpcID(rows)
    local map = {}
    for _, r in ipairs(rows or {}) do
        if type(r) == "table" and type(r.npcID) == "number" and r.npcID > 0 then
            map[r.npcID] = r
        end
    end
    return map
end

-- B4: Compute dungeon XP/hour (nil if elapsed < 10s or xp <= 0 - zero fabrication)
function DungeonBrowserModel.ComputeXpPerHour(xpGained, elapsedSec)
    if type(xpGained) ~= "number" or xpGained <= 0 or type(elapsedSec) ~= "number" or elapsedSec < 10 then
        return nil
    end
    return math_floor((xpGained * 3600) / elapsedSec + 0.5)
end

-- B7: Evaluate loot roll item vs equipped slot & BiS catalog
function DungeonBrowserModel.EvaluateRollItem(itemID, itemLevel, equipSlot, equippedMap, bisSet)
    if type(itemID) ~= "number" or itemID <= 0 then return nil end
    local isBiS = (type(bisSet) == "table" and bisSet[itemID] == true)
    local eqIlvl = (type(equippedMap) == "table" and type(equipSlot) == "number" and equipSlot > 0) and equippedMap[equipSlot] or nil
    local delta = (type(itemLevel) == "number" and itemLevel > 0 and type(eqIlvl) == "number" and eqIlvl > 0)
        and (math_floor(itemLevel) - math_floor(eqIlvl)) or nil
    local verdict = "참고"
    local tone = "SECONDARY"
    if isBiS then
        verdict = (delta and delta > 0) and ("★ BiS (+" .. tostring(delta) .. ")") or "★ BiS 추천"
        tone = "GOLD"
    elseif delta and delta > 0 then
        verdict = "+" .. tostring(delta) .. " 업그레이드"
        tone = "SUCCESS"
    elseif delta and delta == 0 then
        verdict = "동급"
        tone = "SECONDARY"
    elseif delta and delta < 0 then
        verdict = tostring(delta) .. " 하위"
        tone = "DANGER"
    end
    return {
        itemID = itemID,
        isBiS = isBiS,
        delta = delta,
        verdict = verdict,
        tone = tone,
    }
end

-- v6.16.0: Pure shallow-copy + hotswap override helper (override > base; never mutates source pack tables)
local function CloneWithPatch(row, patch)
    local copy = {}
    if type(row) == "table" then
        for k, v in pairs(row) do
            copy[k] = v
        end
    end
    if type(patch) == "table" then
        for k, v in pairs(patch) do
            if k ~= "target" then
                copy[k] = v
            end
        end
    end
    return copy
end

-- v6.16.0 / v7.1.1: Merge base compiled dungeons with Forever Tier 1 Raid pack + single-file hotswap overrides.
function DungeonBrowserModel.MergeDungeons(baseDungeons, t1Dungeons, overrides)
    local out = {}
    local idxById = {}
    local ovById = {}
    for _, ov in ipairs(overrides or {}) do
        if type(ov) == "table" and ov.target == "dungeon" and type(ov.id) == "string" and ov.id ~= "" then
            ovById[ov.id] = ov
        end
    end
    local function pushList(list, isOverlay)
        for _, d in ipairs(list or {}) do
            if type(d) == "table" and type(d.id) == "string" and d.id ~= "" then
                local existingIdx = idxById[d.id]
                local baseRow = d
                if isOverlay and existingIdx then
                    local prev = out[existingIdx]
                    baseRow = CloneWithPatch(prev, d)
                    if (type(baseRow.instance) ~= "number" or baseRow.instance == 0)
                        and type(prev.instance) == "number" and prev.instance > 0
                    then
                        baseRow.instance = prev.instance
                    end
                    if type(prev.bossCount) == "number" and prev.bossCount > (baseRow.bossCount or 0) then
                        baseRow.bossCount = prev.bossCount
                    end
                end
                local merged = ovById[d.id] and CloneWithPatch(baseRow, ovById[d.id]) or baseRow
                if existingIdx then
                    out[existingIdx] = merged
                else
                    out[#out + 1] = merged
                    idxById[d.id] = #out
                end
            end
        end
    end
    pushList(baseDungeons, false)
    pushList(t1Dungeons, true)
    return out
end

-- v6.16.0 / v6.17.1 / v7.1.1: Merge base compiled bosses with Forever Tier 1 Raid bosses + single-file hotswap overrides.
function DungeonBrowserModel.MergeBosses(baseBosses, t1Bosses, overrides)
    local out = {}
    local ovByBossKey = {}
    local ovByDungeonOrder = {}
    for _, ov in ipairs(overrides or {}) do
        if type(ov) == "table" and ov.target == "boss" then
            if type(ov.bossKey) == "string" and ov.bossKey ~= "" then
                ovByBossKey[ov.bossKey] = ov
            end
            if type(ov.dungeonKey) == "string" and ov.dungeonKey ~= "" and type(ov.order) == "number" then
                ovByDungeonOrder[ov.dungeonKey .. "#" .. tostring(ov.order)] = ov
            end
        end
    end
    local seenKey = {}
    local function pushList(list, isOverlay)
        for _, b in ipairs(list or {}) do
            if type(b) == "table" then
                local ordKey = (type(b.dungeonKey) == "string" and b.dungeonKey ~= "" and type(b.order) == "number")
                    and (b.dungeonKey .. "#" .. tostring(b.order)) or nil
                local dedupKey = ordKey
                    or ((type(b.bossKey) == "string" and b.bossKey ~= "") and b.bossKey or nil)
                local baseRow = b
                local matchedSlot = (dedupKey and seenKey[dedupKey]) or nil
                if isOverlay and matchedSlot then
                    local prev = out[matchedSlot]
                    -- B3: Never merge two distinct non-empty bossKeys that happen to share an order number
                    local distinctKeys = type(prev.bossKey) == "string" and prev.bossKey ~= ""
                        and type(b.bossKey) == "string" and b.bossKey ~= ""
                        and prev.bossKey ~= b.bossKey
                    if distinctKeys then
                        dedupKey = b.bossKey
                        matchedSlot = seenKey[dedupKey]
                    else
                        local hasLiveBase = (type(prev.instance) == "number" and prev.instance > 0)
                            or (type(prev.npcID) == "number" and prev.npcID > 0)
                            or (type(prev.itemCount) == "number" and prev.itemCount > 0)
                        if hasLiveBase then
                            baseRow = CloneWithPatch(b, prev)
                            baseRow.status = "verified"
                            -- H4: Preserve rich curated tactical tip when live base only carries generic source boilerplate
                            if type(b.tip) == "string" and b.tip ~= ""
                                and (type(prev.tip) ~= "string" or prev.tip == ""
                                    or string_find(prev.tip, "공개 전리품 자료", 1, true) ~= nil
                                    or string_find(prev.tip, "공개 자료에 등록된", 1, true) ~= nil)
                            then
                                baseRow.tip = b.tip
                            end
                        else
                            baseRow = CloneWithPatch(prev, b)
                        end
                    end
                end
                local patch = (type(baseRow.bossKey) == "string" and ovByBossKey[baseRow.bossKey])
                    or (ordKey and ovByDungeonOrder[ordKey])
                    or nil
                local row = patch and CloneWithPatch(baseRow, patch) or baseRow
                if dedupKey then
                    if matchedSlot then
                        out[matchedSlot] = row
                    else
                        out[#out + 1] = row
                        seenKey[dedupKey] = #out
                    end
                else
                    out[#out + 1] = row
                end
            end
        end
    end
    pushList(baseBosses, false)
    pushList(t1Bosses, true)
    return out
end

-- v6.16.0 / v6.17.1: Merge base dungeon entrances with Forever Tier 1 Raid multi-entrance records + overrides.
function DungeonBrowserModel.MergeEntrances(baseEntrances, t1Entrances, overrides)
    local out = {}
    local idxByKey = {}
    local ovByComposite = {}
    local ovByKey = {}
    for _, ov in ipairs(overrides or {}) do
        if type(ov) == "table" and ov.target == "entrance" and type(ov.key) == "string" and ov.key ~= "" then
            if type(ov.dungeon) == "string" and ov.dungeon ~= "" then
                ovByComposite[ov.dungeon .. ":" .. ov.key] = ov
            else
                ovByKey[ov.key] = ov
            end
        end
    end
    local function pushList(list)
        for _, e in ipairs(list or {}) do
            if type(e) == "table" then
                local k = tostring(e.dungeon or "") .. ":" .. tostring(e.key or "")
                local patch = (k ~= ":" and ovByComposite[k])
                    or (type(e.key) == "string" and ovByKey[e.key])
                    or nil
                local row = patch and CloneWithPatch(e, patch) or e
                if k ~= ":" and idxByKey[k] then
                    out[idxByKey[k]] = row
                else
                    out[#out + 1] = row
                    if k ~= ":" then idxByKey[k] = #out end
                end
            end
        end
    end
    pushList(baseEntrances)
    pushList(t1Entrances)
    return out
end

-- v6.16.0: Read verified 1.60.1 balance & dungeon quest XP hotfix metadata (Fail-Closed nil if pack unloaded).
function DungeonBrowserModel.GetBalanceHotfixMeta(entries)
    if type(entries) ~= "table" or #entries == 0 then
        return nil
    end
    for _, r in ipairs(entries) do
        if type(r) == "table" and r.id == "forever_1601_hotfix" then
            return r
        end
    end
    return type(entries[1]) == "table" and entries[1] or nil
end
