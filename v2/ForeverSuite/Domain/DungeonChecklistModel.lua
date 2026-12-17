-- Module: Domain/DungeonChecklistModel.lua
-- Responsibility: Pure Dungeon Unkilled Boss Checklist & Class-Aware Drop ViewModel + Boss Tooltip builder.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local math_floor = math.floor
local string_find = string.find
local string_gsub = string.gsub
local string_lower = string.lower
local string_match = string.match
local table_insert = table.insert
local table_sort = table.sort

local DungeonChecklistModel = {}
ns.Domain.DungeonChecklistModel = DungeonChecklistModel

local function CompactName(s)
    if type(s) ~= "string" or s == "" then return "" end
    local c = string_gsub(s, "%s+", "")
    c = string_gsub(c, "[%p]", "")
    return string_lower(c)
end

-- Known Korean client name aliases vs dungeon pack titles (verified against Pack_dungeons_01 & Pack_dungeon_bosses_01)
local DUNGEON_NAME_ALIASES = {
    ["죽음의폐광"] = "dm",
    ["아탈학카르신전"] = "st",
    ["가라앉은사원"] = "st",
    ["붉은십자군수도원"] = "sm",
    ["혈투의전장"] = "diremaul",
    ["검은바위첨탑"] = "brs",
    ["검은바위나락"] = "brd",
    ["스톰윈드지하감옥"] = "stocks",
    ["지하감옥"] = "stocks",
    ["지하심굴"] = "barrow_deeps",
    ["thebarrowdeeps"] = "barrow_deeps",
    ["barrowdeeps"] = "barrow_deeps",
    ["하이잘정상"] = "hyjal_summit",
    ["hyjalsummit"] = "hyjal_summit",
}

local BOSS_NPC_ALIASES = {
    [11058] = { "프라스 샤비", "에즈라 그림" },
    [11487] = { "마법학자 칼렌드리스", "마술사 칼렌드리스" },
}

-- Verified multi-wing dungeon definitions (order ranges cross-checked against Pack_dungeon_bosses_01.lua)
local MULTI_WING_DEFS = {
    sm = {
        { key = "all",       label = "전체",   width = 42 },
        { key = "graveyard", label = "묘지",   width = 42, minOrder = 1, maxOrder = 2, subZones = { "묘지" } },
        { key = "library",   label = "도서관", width = 50, minOrder = 3, maxOrder = 4, subZones = { "도서관", "아테네움", "명예의 전당" } },
        { key = "armory",    label = "무기고", width = 50, minOrder = 5, maxOrder = 5, subZones = { "무기고", "병영", "훈련장" } },
        { key = "cathedral", label = "대성당", width = 50, minOrder = 6, maxOrder = 8, subZones = { "대성당", "예배당", "성소" } },
    },
    diremaul = {
        { key = "all",   label = "전체", width = 42 },
        { key = "east",  label = "동부", width = 46, minOrder = 1,  maxOrder = 6,  subZones = { "굽이나무", "온실", "동부", "폐허" } },
        { key = "west",  label = "서부", width = 46, minOrder = 7,  maxOrder = 14, subZones = { "수도 정원", "감옥", "서부", "아테네움" } },
        { key = "north", label = "북부", width = 46, minOrder = 15, maxOrder = 21, subZones = { "고르독", "북부", "광장" } },
    },
    brs = {
        { key = "all",   label = "전체", width = 42 },
        { key = "lower", label = "하층", width = 46, minOrder = 1,  maxOrder = 17, subZones = { "하층", "호드마르", "거미", "오우거" } },
        { key = "upper", label = "상층", width = 46, minOrder = 18, maxOrder = 26, subZones = { "상층", "검은바위 투기장", "부화장", "승천" } },
    },
    strat = {
        { key = "all",    label = "전체", width = 42 },
        { key = "live",   label = "정문", width = 46, minOrder = 1,  maxOrder = 12, extraOrders = { [22] = true }, subZones = { "붉은십자군", "시장", "광장", "수도원" } },
        { key = "undead", label = "후문", width = 46, minOrder = 13, maxOrder = 21, subZones = { "도살장", "지구라트", "공포의", "언데드", "시가지" } },
    },
    mara = {
        { key = "all",    label = "전체", width = 42 },
        { key = "orange", label = "주황", width = 44, minOrder = 1,  maxOrder = 3,  subZones = { "오염된 동굴", "주황" } },
        { key = "purple", label = "보라", width = 44, minOrder = 4,  maxOrder = 7,  subZones = { "사악한 동굴", "보라" } },
        { key = "inner",  label = "폭포", width = 44, minOrder = 8,  maxOrder = 11, subZones = { "대지노래", "폭포", "자이타르" } },
        { key = "outer",  label = "외부", width = 44, minOrder = 12, maxOrder = 15, subZones = { "마라우돈", "무덤" } },
    },
    brd = {
        { key = "all",     label = "전체",   width = 42 },
        { key = "prison",  label = "감옥",   width = 46, minOrder = 1,  maxOrder = 10, extraOrders = { [41] = true }, subZones = { "감옥", "투기장", "법의 전당" } },
        { key = "upper",   label = "도시",   width = 46, minOrder = 11, maxOrder = 28, subZones = { "금고", "선술집", "험상궂은", "어둠괴철로", "주조소" } },
        { key = "emperor", label = "황제",   width = 46, minOrder = 29, maxOrder = 40, subZones = { "리세움", "왕좌", "황제", "용암" } },
    },
    barrow_deeps = {
        { key = "all",   label = "전체",   width = 42 },
        { key = "outer", label = "외부",   width = 46, minOrder = 1, maxOrder = 5, subZones = { "심굴", "외부", "동굴" } },
        { key = "inner", label = "감옥",   width = 46, minOrder = 6, maxOrder = 8, subZones = { "감옥", "심층", "결계" } },
    },
    hyjal_summit = {
        { key = "all",      label = "전체",  width = 42 },
        { key = "entrance", label = "입구",  width = 44, minOrder = 1,  maxOrder = 1,  subZones = { "입구", "관문" } },
        { key = "branches", label = "3분기", width = 50, minOrder = 2,  maxOrder = 10, subZones = { "분기", "지하", "숲" } },
        { key = "sanctum",  label = "심층",  width = 46, minOrder = 11, maxOrder = 13, subZones = { "노르드랏실", "놀드랏실", "심층" } },
    },
}

local function BossInWing(boss, wing)
    if not wing or wing.key == "all" then return true end
    local ord = (type(boss) == "table" and type(boss.order) == "number") and boss.order or 0
    if wing.extraOrders and wing.extraOrders[ord] then
        return true
    end
    if type(wing.minOrder) == "number" and type(wing.maxOrder) == "number" then
        return ord >= wing.minOrder and ord <= wing.maxOrder
    end
    return true
end

function DungeonChecklistModel.GetWingsForDungeon(dungeonKey)
    if type(dungeonKey) ~= "string" then return nil end
    return MULTI_WING_DEFS[dungeonKey]
end

function DungeonChecklistModel.DetectWingFromContext(dungeonKey, subZone, bossOrder)
    local wings = MULTI_WING_DEFS[dungeonKey]
    if not wings then return "all" end
    if type(bossOrder) == "number" and bossOrder > 0 then
        for i = 2, #wings do
            local w = wings[i]
            if BossInWing({ order = bossOrder }, w) then
                return w.key
            end
        end
    end
    if type(subZone) == "string" and subZone ~= "" then
        for i = 2, #wings do
            local w = wings[i]
            for _, pat in ipairs(w.subZones or {}) do
                if string_find(subZone, pat, 1, true) then
                    return w.key
                end
            end
        end
    end
    return "all"
end

-- Resolves active dungeon record strictly: 1) numeric Map.dbc instanceID, 2) normalized exact/alias, 3) longest substring.
function DungeonChecklistModel.ResolveActiveDungeon(dungeons, instInfo)
    if type(dungeons) ~= "table" or type(instInfo) ~= "table" then return nil end
    local instID = (type(instInfo.instanceID) == "number" and instInfo.instanceID > 0) and instInfo.instanceID or nil
    if instID then
        for _, d in ipairs(dungeons) do
            if type(d) == "table" and d.instance == instID then
                return d
            end
        end
    end
    local rawName = (type(instInfo.name) == "string") and instInfo.name or ""
    if rawName == "" then return nil end
    local comp = CompactName(rawName)
    local aliasKey = DUNGEON_NAME_ALIASES[comp]
    if aliasKey then
        for _, d in ipairs(dungeons) do
            if type(d) == "table" and d.id == aliasKey then
                return d
            end
        end
    end
    local bestSub = nil
    local bestLen = 0
    for _, d in ipairs(dungeons) do
        if type(d) == "table" and type(d.title) == "string" and d.title ~= "" then
            local dc = CompactName(d.title)
            if dc == comp then
                return d
            end
            if dc ~= "" and (string_find(comp, dc, 1, true) or string_find(dc, comp, 1, true)) then
                if #dc > bestLen then
                    bestLen = #dc
                    bestSub = d
                end
            end
        end
    end
    return bestSub
end

-- Strips source disclaimer boilerplate from compiled boss tips and classifies rare/summon/council bosses.
local DISCLAIMER_PATTERNS = {
    "우두머리 도감 순서입니다%.?%s*",
    "확인된 드롭은 전리품 탭에서 볼 수 있습니다%.?%s*",
    "목록이 비어 있어도 드롭이 없다는 뜻은 아닙니다%.?%s*",
    "클래식 전리품 참고%s*·?%s*포에버의 실제 드랍과 능력치는 게임 정보를 우선합니다%.?%s*",
    "%d%d%d%d%-%d%d%-%d%d%s*공개 전리품 자료 보완%s*·?%s*실제 관측 및 전체 드랍 확률과는 구분됩니다%.?%s*",
}

function DungeonChecklistModel.ClassifyBoss(boss)
    local rawTip = (type(boss) == "table" and type(boss.tip) == "string") and boss.tip or ""
    local kind = "normal"
    local badge = ""
    local isOptional = false

    if string_find(rawTip, "희귀 몬스터", 1, true) then
        kind = "rare"
        badge = "[희귀]"
        isOptional = true
    elseif string_find(rawTip, "던전 세트 연계 소환", 1, true)
        or string_find(rawTip, "스컬지 침공", 1, true)
        or string_find(rawTip, "퀘스트 또는 특수", 1, true)
    then
        kind = "summon"
        badge = "[소환]"
        isOptional = true
    elseif string_find(rawTip, "공동 전리품", 1, true) then
        kind = "council"
        badge = "[공동]"
        isOptional = (type(boss) == "table" and (boss.itemCount or 0) == 0)
    end

    local cleaned = rawTip
    for i = 1, #DISCLAIMER_PATTERNS do
        cleaned = string_gsub(cleaned, DISCLAIMER_PATTERNS[i], "")
    end
    cleaned = string_gsub(cleaned, "\n+", " · ")
    cleaned = string_gsub(cleaned, "^%s+", "")
    cleaned = string_gsub(cleaned, "%s+$", "")
    cleaned = string_gsub(cleaned, "^·%s*", "")
    cleaned = string_gsub(cleaned, "%s*·$", "")

    local aliases = {}
    if type(boss) == "table" then
        if type(boss.title) == "string" and boss.title ~= "" then
            aliases[#aliases + 1] = boss.title
        end
        local extra = (type(boss.npcID) == "number") and BOSS_NPC_ALIASES[boss.npcID] or nil
        if extra then
            for i = 1, #extra do
                aliases[#aliases + 1] = extra[i]
            end
        end
    end

    return {
        kind = kind,
        badge = badge,
        isOptional = isOptional,
        cleanTip = cleaned,
        aliases = aliases,
    }
end

-- Builds O(1) lookup index over all 373 dungeon bosses (called once per DataHub epoch).
function DungeonChecklistModel.BuildBossIndex(allBosses)
    local byNpcID = {}
    local byInstance = {}
    local byName = {}
    for _, b in ipairs(allBosses or {}) do
        if type(b) == "table" then
            if type(b.npcID) == "number" and b.npcID > 0 then
                byNpcID[b.npcID] = b
            end
            if type(b.instance) == "number" and b.instance > 0 then
                local bucket = byInstance[b.instance]
                if not bucket then
                    bucket = {}
                    byInstance[b.instance] = bucket
                end
                bucket[#bucket + 1] = b
            end
            local cls = DungeonChecklistModel.ClassifyBoss(b)
            for i = 1, #cls.aliases do
                local key = CompactName(cls.aliases[i])
                if key ~= "" and not byName[key] then
                    byName[key] = b
                end
            end
        end
    end
    return {
        byNpcID = byNpcID,
        byInstance = byInstance,
        byName = byName,
    }
end

-- Matches a candidate ({ npcID?, name? }) against an active dungeon's boss list.
-- opts.exactOnly = true disables substring heuristics (required for persistent kill attribution).
function DungeonChecklistModel.MatchBossInList(bosses, candidate, opts)
    if type(bosses) ~= "table" or type(candidate) ~= "table" then return nil end
    local exactOnly = type(opts) == "table" and opts.exactOnly == true
    local npcID = (type(candidate.npcID) == "number" and candidate.npcID > 0) and candidate.npcID or nil
    if npcID then
        for _, b in ipairs(bosses) do
            if type(b) == "table" and b.npcID == npcID then
                return b
            end
        end
        -- Positive creature npcID not in this dungeon -> reject (never fall through to fuzzy name match)
        return nil
    end
    local rawName = (type(candidate.name) == "string") and candidate.name or ""
    if rawName == "" then return nil end
    local comp = CompactName(rawName)
    if comp == "" then return nil end
    -- Unique exact match against title or known Korean alias
    local exactMatch = nil
    local exactCount = 0
    for _, b in ipairs(bosses) do
        if type(b) == "table" then
            local cls = DungeonChecklistModel.ClassifyBoss(b)
            local hit = false
            for i = 1, #cls.aliases do
                if CompactName(cls.aliases[i]) == comp then
                    hit = true
                    break
                end
            end
            if hit then
                exactMatch = b
                exactCount = exactCount + 1
            end
        end
    end
    if exactCount == 1 then
        return exactMatch
    end
    if exactOnly or exactCount > 1 then
        return nil
    end
    -- Unique substring fallback for formal multi-boss encounter names (e.g. "사령관 모그레인 및 화이트메인")
    local best, bestLen, ties = nil, 0, 0
    for _, b in ipairs(bosses) do
        if type(b) == "table" and type(b.title) == "string" then
            local bc = CompactName(b.title)
            if #bc >= 2 and string_find(comp, bc, 1, true) then
                if #bc > bestLen then
                    bestLen = #bc
                    best = b
                    ties = 1
                elseif #bc == bestLen then
                    ties = ties + 1
                end
            end
        end
    end
    return (ties == 1) and best or nil
end

-- Evaluates a single loot item for the current player: class usability, +iLvl delta, empty-slot upgrade, and BiS status.
-- Preserves per-physical-slot readability & occupancy for paired slots (rings 11/12, trinkets 13/14).
function DungeonChecklistModel.EvaluateLootForPlayer(item, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local bisModel = ns.Domain.BiSBrowserModel
    local liveMeta = (type(ctx.liveMetaByItemID) == "table" and type(item.itemID) == "number")
        and ctx.liveMetaByItemID[item.itemID] or ctx.liveMeta
    local usable = true
    if bisModel and type(bisModel.CanClassUseEquipment) == "function" then
        usable = bisModel.CanClassUseEquipment(ctx.playerClass, item, liveMeta)
    elseif bisModel and type(bisModel.CanClassUseItem) == "function" then
        usable = bisModel.CanClassUseItem(ctx.playerClass, item.itemType)
    end

    local slotNum = nil
    if bisModel and type(bisModel.ResolveEquipSlot) == "function" then
        slotNum = bisModel.ResolveEquipSlot(item)
    elseif type(item.equipSlot) == "number" and item.equipSlot > 0 then
        slotNum = item.equipSlot
    end

    local isBiS = (type(ctx.bisSet) == "table" and type(item.itemID) == "number" and ctx.bisSet[item.itemID] == true)
    local eqMap = type(ctx.equippedIlvlBySlot) == "table" and ctx.equippedIlvlBySlot or {}
    local occMap = type(ctx.slotOccupied) == "table" and ctx.slotOccupied or nil
    local physSlots = type(ctx.physicalSlots) == "table" and ctx.physicalSlots or nil
    local ilvl = (type(item.itemLevel) == "number" and item.itemLevel > 0) and math_floor(item.itemLevel) or nil

    local delta = nil
    local isEmptySlotUpgrade = false
    local isUpgrade = false
    if usable and ilvl and type(slotNum) == "number" and slotNum > 0 then
        if physSlots then
            local checkIds = (slotNum == 11) and { 11, 12 } or ((slotNum == 13) and { 13, 14 } or { slotNum })
            local hasVerifiedEmpty = false
            local minOccupiedIlvl = nil
            local allOccupiedReadable = true
            for i = 1, #checkIds do
                local st = physSlots[checkIds[i]]
                if type(st) == "table" and st.readable == true then
                    if st.occupied == false then
                        hasVerifiedEmpty = true
                    elseif st.occupied == true then
                        if type(st.ilvl) == "number" and st.ilvl > 0 then
                            if (not minOccupiedIlvl) or st.ilvl < minOccupiedIlvl then
                                minOccupiedIlvl = st.ilvl
                            end
                        else
                            allOccupiedReadable = false
                        end
                    end
                else
                    allOccupiedReadable = false
                end
            end
            if hasVerifiedEmpty then
                isEmptySlotUpgrade = true
                isUpgrade = true
            elseif minOccupiedIlvl and (allOccupiedReadable or #checkIds == 1) then
                delta = ilvl - math_floor(minOccupiedIlvl)
                if delta > 0 then
                    isUpgrade = true
                end
            end
        else
            local eqIlvl = eqMap[slotNum]
            if type(eqIlvl) == "number" and eqIlvl > 0 then
                delta = ilvl - math_floor(eqIlvl)
                if delta > 0 then
                    isUpgrade = true
                end
            elseif ctx.equippedReadable == true and occMap and occMap[slotNum] == false then
                isEmptySlotUpgrade = true
                isUpgrade = true
            end
        end
    end

    local badge = ""
    local tone = "SECONDARY"
    if isBiS then
        if delta and delta > 0 then
            badge = "★BiS +" .. tostring(delta) .. "▲"
        elseif isEmptySlotUpgrade then
            badge = "★BiS [빈슬롯▲]"
        else
            badge = "★BiS"
        end
        tone = "GOLD"
    elseif delta and delta > 0 then
        badge = "+" .. tostring(delta) .. "▲"
        tone = "SUCCESS"
    elseif isEmptySlotUpgrade then
        badge = "[빈슬롯▲]"
        tone = "SUCCESS"
    elseif delta and delta == 0 then
        badge = "(=)"
        tone = "SECONDARY"
    end

    local score = (isBiS and 1000 or 0)
        + (isUpgrade and (200 + (delta or 20)) or 0)
        + ((type(item.quality) == "number") and (item.quality * 15) or 0)
        + (ilvl or 0)

    return {
        item = item,
        usable = usable,
        slotNum = slotNum,
        ilvl = ilvl,
        delta = delta,
        isBiS = isBiS,
        isUpgrade = isUpgrade,
        isEmptySlotUpgrade = isEmptySlotUpgrade,
        badge = badge,
        tone = tone,
        score = score,
    }
end

-- P2-10: Stable per-boss identity key that works even when npcID == 0 (e.g., 6 Mount Hyjal bosses).
function DungeonChecklistModel.GetBossKey(boss, dungeonKey)
    if type(boss) ~= "table" then return nil end
    if type(boss.bossKey) == "string" and boss.bossKey ~= "" then
        return boss.bossKey
    end
    local dk = (type(dungeonKey) == "string" and dungeonKey ~= "") and dungeonKey
        or (type(boss.dungeonKey) == "string" and boss.dungeonKey ~= "") and boss.dungeonKey
        or (type(boss.dungeon) == "string" and boss.dungeon ~= "") and boss.dungeon
        or ""
    local ord = (type(boss.order) == "number") and math_floor(boss.order) or 0
    local nm = (type(boss.title) == "string" and boss.title ~= "") and boss.title
        or (type(boss.name) == "string" and boss.name ~= "") and boss.name
        or tostring(boss.npcID or 0)
    return dk .. "#" .. tostring(ord) .. ":" .. nm
end

-- Resolves effective kill status for a boss (manualOverride takes precedence over automatic detection).
function DungeonChecklistModel.IsBossKilled(boss, runState)
    if type(boss) ~= "table" or type(runState) ~= "table" then return false, nil end
    local bKey = DungeonChecklistModel.GetBossKey(boss, runState.dungeonKey)
    if bKey and type(runState.manualOverride) == "table" and runState.manualOverride[bKey] ~= nil then
        return runState.manualOverride[bKey] == true, "manual"
    end
    local npcID = (type(boss.npcID) == "number" and boss.npcID > 0) and boss.npcID or nil
    if npcID and type(runState.manualOverride) == "table" and runState.manualOverride[npcID] ~= nil then
        return runState.manualOverride[npcID] == true, "manual"
    end
    if npcID and type(runState.killedByNpcID) == "table" and runState.killedByNpcID[npcID] then
        return true, runState.killedByNpcID[npcID]
    end
    local cls = DungeonChecklistModel.ClassifyBoss(boss)
    local killedByName = type(runState.killedByName) == "table" and runState.killedByName or nil
    if killedByName then
        for i = 1, #cls.aliases do
            local k = CompactName(cls.aliases[i])
            if k ~= "" and killedByName[k] then
                return true, killedByName[k]
            end
        end
    end
    return false, nil
end

-- Detects whether a boss is referenced in any currently accepted (IN_LOG) dungeon quest title/objective.
local function HasActiveQuestForBoss(boss, cls, activeQuestTexts)
    if type(activeQuestTexts) ~= "table" or #activeQuestTexts == 0 then return false end
    for i = 1, #cls.aliases do
        local alias = cls.aliases[i]
        if type(alias) == "string" and #alias >= 2 then
            for j = 1, #activeQuestTexts do
                if string_find(activeQuestTexts[j], alias, 1, true) then
                    return true
                end
            end
        end
    end
    return false
end

-- Builds full ViewModel for the Dungeon Boss Checklist & Drop HUD (and synced DungeonBrowser bosses tab).
function DungeonChecklistModel.BuildChecklistViewModel(dungeon, bosses, lootByID, runState, opts)
    opts = type(opts) == "table" and opts or {}
    local dropFilter = opts.dropFilter or "class" -- "class" | "upgrade" | "all"
    local hideKilled = opts.hideKilled == true
    local unkilledFirst = (opts.unkilledFirst ~= false)
    local selectedNpcID = opts.selectedBossNpcID
    local selectedBossKey = opts.selectedBossKey
    local dKey = (type(dungeon) == "table" and type(dungeon.id) == "string") and dungeon.id or ""
    local wings = MULTI_WING_DEFS[dKey]
    local wingKey = opts.wingKey or "all"
    local activeWing = nil
    if wings then
        for i = 1, #wings do
            if wings[i].key == wingKey then
                activeWing = wings[i]
                break
            end
        end
    end

    local evalCtx = {
        playerClass = opts.playerClass,
        equippedIlvlBySlot = opts.equippedIlvlBySlot,
        slotOccupied = opts.slotOccupied,
        physicalSlots = opts.physicalSlots,
        equippedReadable = opts.equippedReadable,
        bisSet = opts.bisSet,
        liveMetaByItemID = opts.liveMetaByItemID,
    }

    local dbModel = ns.Domain.DungeonBrowserModel
    local bossEntries = {}
    local requiredTotal, requiredKilled = 0, 0
    local optionalTotal, optionalKilled = 0, 0
    local totalDropsRemaining, totalUpgradesRemaining, totalBiSRemaining = 0, 0, 0

    for _, b in ipairs(bosses or {}) do
        if type(b) == "table" and BossInWing(b, activeWing) then
            local cls = DungeonChecklistModel.ClassifyBoss(b)
            local killed, killMeta = DungeonChecklistModel.IsBossKilled(b, runState)
            local hasQuest = HasActiveQuestForBoss(b, cls, opts.activeQuestTexts)

            if cls.isOptional then
                optionalTotal = optionalTotal + 1
                if killed then optionalKilled = optionalKilled + 1 end
            else
                requiredTotal = requiredTotal + 1
                if killed then requiredKilled = requiredKilled + 1 end
            end

            local rawDrops = (dbModel and type(dbModel.GetDropsForBoss) == "function")
                and dbModel.GetDropsForBoss(b, lootByID) or {}
            local filteredDrops = {}
            local usableCount, upgradeCount, bisCount = 0, 0, 0
            for _, it in ipairs(rawDrops) do
                if type(it) == "table" then
                    local ev = DungeonChecklistModel.EvaluateLootForPlayer(it, evalCtx)
                    if ev.usable then usableCount = usableCount + 1 end
                    if ev.isUpgrade then upgradeCount = upgradeCount + 1 end
                    if ev.isBiS and ev.usable then bisCount = bisCount + 1 end

                    local include = (dropFilter == "all")
                        or (dropFilter == "class" and ev.usable)
                        or (dropFilter == "upgrade" and ev.usable and (ev.isUpgrade or ev.isBiS))
                    if include then
                        filteredDrops[#filteredDrops + 1] = ev
                    end
                end
            end

            table_sort(filteredDrops, function(a, c)
                if a.score ~= c.score then return a.score > c.score end
                return tostring(a.item.title or "") < tostring(c.item.title or "")
            end)

            if not killed then
                totalDropsRemaining = totalDropsRemaining + usableCount
                totalUpgradesRemaining = totalUpgradesRemaining + upgradeCount
                totalBiSRemaining = totalBiSRemaining + bisCount
            end

            if (not hideKilled) or (not killed) then
                bossEntries[#bossEntries + 1] = {
                    boss = b,
                    bossKey = DungeonChecklistModel.GetBossKey(b, dKey),
                    npcID = b.npcID,
                    order = (type(b.order) == "number") and b.order or 999,
                    cls = cls,
                    killed = killed,
                    killMeta = killMeta,
                    hasQuest = hasQuest,
                    totalDrops = #rawDrops,
                    usableCount = usableCount,
                    upgradeCount = upgradeCount,
                    bisCount = bisCount,
                    drops = filteredDrops,
                }
            end
        end
    end

    table_sort(bossEntries, function(a, b)
        if unkilledFirst and a.killed ~= b.killed then
            return not a.killed
        end
        if a.order ~= b.order then
            return a.order < b.order
        end
        return tostring(a.boss.title or "") < tostring(b.boss.title or "")
    end)

    -- Flatten into virtual-scroll display rows (boss header + expanded drop rows)
    -- P2-10: Use stable bossKey when provided; only match positive npcID so npcID==0 bosses NEVER expand together!
    local rows = {}
    for _, be in ipairs(bossEntries) do
        local expanded = false
        if selectedBossKey ~= nil then
            expanded = (be.bossKey == selectedBossKey)
        elseif type(selectedNpcID) == "number" and selectedNpcID > 0 then
            expanded = (be.npcID == selectedNpcID)
        end
        rows[#rows + 1] = {
            kind = "boss",
            entry = be,
            expanded = expanded,
        }
        if expanded then
            if #be.drops == 0 then
                rows[#rows + 1] = {
                    kind = "empty_drop",
                    boss = be.boss,
                    text = (be.totalDrops > 0)
                        and ("현재 필터에 해당하는 드랍 없음 (전체 " .. tostring(be.totalDrops) .. "종)")
                        or ((be.cls.cleanTip ~= "" and be.cls.cleanTip) or "등록된 개별 드랍 없음"),
                }
            else
                for _, ev in ipairs(be.drops) do
                    rows[#rows + 1] = {
                        kind = "drop",
                        boss = be.boss,
                        eval = ev,
                    }
                end
            end
        end
    end

    local displayTotal = (requiredTotal > 0) and requiredTotal or (requiredTotal + optionalTotal)
    local displayKilled = (requiredTotal > 0) and requiredKilled or (requiredKilled + optionalKilled)
    local remaining = displayTotal - displayKilled
    if remaining < 0 then remaining = 0 end
    local isAllRequiredCleared = (displayTotal > 0 and remaining == 0)

    local shortTitle = (type(dungeon) == "table" and type(dungeon.title) == "string") and dungeon.title or "던전"
    local pillText
    if isAllRequiredCleared then
        pillText = "V " .. shortTitle .. " " .. tostring(displayKilled) .. "/" .. tostring(displayTotal) .. " 완료!"
    else
        local upgBit = (totalUpgradesRemaining > 0)
            and (" · 업글 " .. tostring(totalUpgradesRemaining))
            or ((totalDropsRemaining > 0) and (" · 드랍 " .. tostring(totalDropsRemaining)) or "")
        pillText = "★ " .. shortTitle .. " " .. tostring(displayKilled) .. "/" .. tostring(displayTotal) .. upgBit
    end

    local headerSummary
    if isAllRequiredCleared then
        headerSummary = "필수 클리어 완료 (" .. tostring(displayKilled) .. "/" .. tostring(displayTotal) .. ")"
            .. ((optionalTotal > 0) and (" · 선택 " .. tostring(optionalKilled) .. "/" .. tostring(optionalTotal)) or "")
    else
        headerSummary = "미처치 " .. tostring(remaining) .. " · 처치 " .. tostring(displayKilled) .. "/" .. tostring(displayTotal)
            .. ((optionalTotal > 0) and (" (선택 " .. tostring(optionalKilled) .. "/" .. tostring(optionalTotal) .. ")") or "")
            .. ((totalUpgradesRemaining > 0) and (" · 업글 " .. tostring(totalUpgradesRemaining)) or "")
            .. ((totalBiSRemaining > 0) and (" · BiS " .. tostring(totalBiSRemaining)) or "")
    end

    return {
        dungeon = dungeon,
        wings = wings,
        activeWingKey = activeWing and activeWing.key or "all",
        bossEntries = bossEntries,
        rows = rows,
        requiredTotal = requiredTotal,
        requiredKilled = requiredKilled,
        optionalTotal = optionalTotal,
        optionalKilled = optionalKilled,
        remainingCount = remaining,
        totalDropsRemaining = totalDropsRemaining,
        totalUpgradesRemaining = totalUpgradesRemaining,
        totalBiSRemaining = totalBiSRemaining,
        isAllRequiredCleared = isAllRequiredCleared,
        pillSummaryText = pillText,
        headerSummaryText = headerSummary,
    }
end

-- Builds Zero-Taint, duplicate-safe boss mouseover tooltip lines (KS X 1001 safe glyphs only).
function DungeonChecklistModel.BuildBossTooltipLines(boss, drops, isKilled, evalCtx, existingLines)
    local out = {}
    if type(boss) ~= "table" then return out end
    for _, ln in ipairs(existingLines or {}) do
        if type(ln) == "string" and string_find(ln, "★ 던전 보스", 1, true) then
            return out
        end
    end

    local cls = DungeonChecklistModel.ClassifyBoss(boss)
    local dName = (type(boss.dungeonName) == "string" and boss.dungeonName ~= "") and boss.dungeonName or "던전"
    local badgeBit = (cls.badge ~= "") and (" " .. cls.badge) or ""
    out[#out + 1] = {
        left = "★ 던전 보스 · " .. dName .. badgeBit,
        right = isKilled and "[처치 완료 V]" or "[미처치]",
        tone = isKilled and "OK" or "GOLD",
    }

    if cls.cleanTip ~= "" then
        out[#out + 1] = {
            left = "  · " .. cls.cleanTip,
            right = nil,
            tone = "MUTED",
        }
    end

    local usableEvals = {}
    local upgradeCount = 0
    local bisCount = 0
    for _, it in ipairs(drops or {}) do
        if type(it) == "table" and not it.placeholder then
            local ev = DungeonChecklistModel.EvaluateLootForPlayer(it, evalCtx)
            if ev.usable then
                usableEvals[#usableEvals + 1] = ev
                if ev.isUpgrade then upgradeCount = upgradeCount + 1 end
                if ev.isBiS then bisCount = bisCount + 1 end
            end
        end
    end

    table_sort(usableEvals, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        return tostring(a.item.title or "") < tostring(b.item.title or "")
    end)

    local totalDrops = #(drops or {})
    if #usableEvals > 0 then
        local maxShow = (#usableEvals > 3) and 3 or #usableEvals
        for i = 1, maxShow do
            local ev = usableEvals[i]
            local it = ev.item
            local title = tostring(it.title or ("아이템 #" .. tostring(it.itemID or "?")))
            local rightParts = {}
            if ev.ilvl then rightParts[#rightParts + 1] = "iLvl " .. tostring(ev.ilvl) end
            if ev.badge ~= "" then rightParts[#rightParts + 1] = ev.badge end
            local tone = (ev.tone == "GOLD") and "GOLD" or ((ev.tone == "SUCCESS") and "OK" or "MUTED")
            out[#out + 1] = {
                left = "  · " .. title,
                right = (#rightParts > 0) and table.concat(rightParts, " ") or nil,
                tone = tone,
            }
        end
        if totalDrops > maxShow then
            local summary = "  · 외 " .. tostring(totalDrops - maxShow) .. "종 (내 직업 " .. tostring(#usableEvals) .. "종"
            if upgradeCount > 0 then summary = summary .. " · 업글 " .. tostring(upgradeCount) end
            if bisCount > 0 then summary = summary .. " · BiS " .. tostring(bisCount) end
            summary = summary .. ")"
            out[#out + 1] = {
                left = summary,
                right = nil,
                tone = "MUTED",
            }
        end
    elseif totalDrops > 0 then
        out[#out + 1] = {
            left = "  · 전체 드랍 " .. tostring(totalDrops) .. "종 (내 직업 장비 없음)",
            right = nil,
            tone = "MUTED",
        }
    end

    return out
end

-- Parses WoW system chat messages to detect genuine instance resets ONLY (never talent/quest/arena resets).
-- Optionally verifies scope against activeDungeonName when provided.
function DungeonChecklistModel.IsInstanceResetMessage(msg, activeDungeonName)
    if type(msg) ~= "string" or msg == "" then return false end
    local isResetForm = (string_find(msg, "인스턴스가 초기화되었습니다", 1, true) ~= nil)
        or (string_find(msg, "모든 인스턴스가 초기화되었습니다", 1, true) ~= nil)
        or (string_find(msg, "has been reset.", 1, true) ~= nil)
        or (string_find(msg, "have been reset.", 1, true) ~= nil)
    if not isResetForm then
        return false
    end
    if type(activeDungeonName) == "string" and activeDungeonName ~= "" then
        -- "모든 인스턴스가 초기화되었습니다" applies globally; named reset must match active dungeon
        if string_find(msg, "모든 인스턴스", 1, true) ~= nil or string_find(msg, "All instances", 1, true) ~= nil then
            return true
        end
        return string_find(CompactName(msg), CompactName(activeDungeonName), 1, true) ~= nil
    end
    return true
end
