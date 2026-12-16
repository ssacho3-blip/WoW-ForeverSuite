-- Module: Domain/PartyStatusModel.lua
-- Responsibility: Pure domain evaluators for ForeverSuite v6.11.0 Party Status Overview HUD & Quick Toolbar:
--                 smart active-class buff matrix (INT/FORT/MOTW/BLESS), food/elixir doping check,
--                 Secret-safe Fail-Closed HP%/MP%/aura tri-state evaluation, ready-check aggregation,
--                 and concise Korean /p missing-buff report formatter.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_find = string.find
local string_lower = string.lower
local table_concat = table.concat

local PartyStatusModel = {}
ns.Domain.PartyStatusModel = PartyStatusModel

-- Canonical Classic/Forever 4 party buff groups (checked ONLY when corresponding class is in party).
PartyStatusModel.BUFF_GROUPS = {
    {
        id = "FORT",
        label = "인내",
        castingClass = "PRIEST",
        requiresMana = false,
        spellIds = { 1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564, 25389, 25392 },
        names = { "신의 권능: 인내", "인내의 기원", "power word: fortitude", "prayer of fortitude" },
    },
    {
        id = "MOTW",
        label = "야생",
        castingClass = "DRUID",
        requiresMana = false,
        spellIds = { 1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850, 26990, 26991 },
        names = { "야생의 징표", "야생의 선물", "mark of the wild", "gift of the wild" },
    },
    {
        id = "INT",
        label = "지능",
        castingClass = "MAGE",
        requiresMana = true,
        spellIds = { 1459, 1460, 1461, 10156, 10157, 23028, 27126, 27127 },
        names = { "신비한 지능", "신비한 총명함", "arcane intellect", "arcane brilliance" },
    },
    {
        id = "BLESS",
        label = "축복",
        castingClass = "PALADIN",
        requiresMana = false,
        spellIds = {
            19740, 19834, 19835, 19836, 19837, 19838, 25291, 25782,
            19742, 19850, 19852, 19853, 19854, 25290, 25894,
            20217, 25898, 1038, 25895, 19977, 19978, 19979, 25890,
            20911, 20912, 20913, 20914, 25899,
        },
        names = {
            "힘의 축복", "지혜의 축복", "왕의 축복", "구원의 축복", "빛의 축복", "성역의 축복",
            "blessing of", "greater blessing of",
        },
    },
}

PartyStatusModel.FOOD_NAMES = {
    "포만감", "well fed", "기운 회복", "체력 및 정신력 증가",
}

PartyStatusModel.ELIXIR_NAMES = {
    "영약", "비약", "flask", "elixir", "살쾡이", "마도사의 피", "거인의 힘", "강화된 정신", "화염 강화", "냉기 강화", "암흑 강화",
}

-- Canonical 8 WoW raid target icons + clear (0). Strictly KS X 1001 2002.TTF safe labels.
PartyStatusModel.RAID_MARKS = {
    { index = 8, short = "해", name = "해골",     color = { 0.96, 0.96, 0.96 } },
    { index = 7, short = "X",  name = "엑스",     color = { 0.96, 0.34, 0.34 } },
    { index = 6, short = "네", name = "네모",     color = { 0.30, 0.72, 1.00 } },
    { index = 5, short = "달", name = "달",       color = { 0.78, 0.86, 0.96 } },
    { index = 4, short = "세", name = "세모",     color = { 0.30, 0.88, 0.48 } },
    { index = 3, short = "다", name = "다이아",   color = { 0.84, 0.46, 1.00 } },
    { index = 2, short = "동", name = "동그라미", color = { 1.00, 0.62, 0.24 } },
    { index = 1, short = "별", name = "별",       color = { 1.00, 0.88, 0.32 } },
    { index = 0, short = "0",  name = "해제",     color = { 0.62, 0.68, 0.78 } },
}

local CLASS_META = {
    WARRIOR = { tag = "전", color = { 0.78, 0.61, 0.43 } },
    MAGE    = { tag = "법", color = { 0.25, 0.78, 0.92 } },
    PRIEST  = { tag = "사", color = { 1.00, 1.00, 1.00 } },
    ROGUE   = { tag = "도", color = { 1.00, 0.96, 0.41 } },
    DRUID   = { tag = "드", color = { 1.00, 0.49, 0.04 } },
    HUNTER  = { tag = "냥", color = { 0.67, 0.83, 0.45 } },
    WARLOCK = { tag = "흑", color = { 0.53, 0.53, 0.93 } },
    PALADIN = { tag = "성", color = { 0.96, 0.55, 0.73 } },
    SHAMAN  = { tag = "술", color = { 0.00, 0.44, 0.87 } },
}

local function SafePct(cur, maxV)
    if type(cur) ~= "number" or cur ~= cur or cur < 0 or cur >= 1e12 then return nil end
    if type(maxV) ~= "number" or maxV ~= maxV or maxV <= 0 or maxV >= 1e12 then return nil end
    local p = math_floor((cur / maxV) * 100 + 0.5)
    if p > 100 then p = 100 end
    if p < 0 then p = 0 end
    return p
end

local function HasAnyAuraMatch(auras, spellIds, namePatterns)
    if type(auras) ~= "table" then return false end
    for i = 1, #auras do
        local a = auras[i]
        if type(a) == "table" then
            local sid = a.spellId
            if type(sid) == "number" and sid > 0 and type(spellIds) == "table" then
                for j = 1, #spellIds do
                    if spellIds[j] == sid then
                        return true
                    end
                end
            end
            local nm = a.name
            if type(nm) == "string" and nm ~= "" and type(namePatterns) == "table" then
                local low = string_lower(nm)
                for j = 1, #namePatterns do
                    if string_find(low, namePatterns[j], 1, true) then
                        return true
                    end
                end
            end
        end
    end
    return false
end

-- Returns only the party buff groups whose casting class exists in the current party roster.
function PartyStatusModel.DetectActiveBuffGroups(members)
    local presentClasses = {}
    if type(members) == "table" then
        for i = 1, #members do
            local m = members[i]
            if type(m) == "table" and type(m.classFile) == "string" then
                presentClasses[m.classFile] = true
            end
        end
    end
    local active = {}
    for i = 1, #PartyStatusModel.BUFF_GROUPS do
        local g = PartyStatusModel.BUFF_GROUPS[i]
        if presentClasses[g.castingClass] then
            active[#active + 1] = g
        end
    end
    return active
end

-- Pure Fail-Closed member row evaluator (Secret-safe tri-state aura check: never claims missing when aurasReadable ~= true).
function PartyStatusModel.EvaluateMemberRow(member, activeGroups, playerZone)
    if type(member) ~= "table" then return nil end
    local snap = type(member.snap) == "table" and member.snap or {}
    local cls = member.classFile or snap.classFile
    local meta = (type(cls) == "string") and CLASS_META[cls] or nil
    local connected = (snap.connected ~= false)
    local alive = (snap.alive == true) and connected
    local dead = (snap.dead == true) or (snap.ghost == true)

    local roleTag = nil
    if snap.role == "TANK" then
        roleTag = "탱"
    elseif snap.role == "HEALER" then
        roleTag = "힐"
    elseif snap.isLeader == true then
        roleTag = "장"
    elseif meta then
        roleTag = meta.tag
    end

    local hpPct = alive and SafePct(snap.hpCur, snap.hpMax) or nil
    local mpPct = (alive and snap.powerType == 0) and SafePct(snap.powerCur, snap.powerMax) or nil
    local powerTag = nil
    if not connected then
        powerTag = "오프"
    elseif dead then
        powerTag = (snap.incomingRez == true) and "부활" or "사망"
    elseif mpPct ~= nil then
        powerTag = tostring(mpPct) .. "%"
    elseif snap.powerType == 1 then
        powerTag = "분노"
    elseif snap.powerType == 3 then
        powerTag = "기력"
    else
        powerTag = "-"
    end

    local zone = (type(member.zone) == "string" and member.zone ~= "") and member.zone or nil
    local sameZone = nil
    if not connected then
        sameZone = false
    elseif zone and type(playerZone) == "string" and playerZone ~= "" then
        sameZone = (zone == playerZone)
    end

    local readable = (member.aurasReadable == true)
    local helpful = member.helpfulAuras
    local buffs = {}
    local missingBuffLabels = {}
    if type(activeGroups) == "table" then
        for i = 1, #activeGroups do
            local g = activeGroups[i]
            local state
            if (not alive) or (g.requiresMana == true and snap.usesMana == false) then
                state = "na"
            elseif not readable then
                state = "unknown"
            elseif HasAnyAuraMatch(helpful, g.spellIds, g.names) then
                state = "ok"
            else
                state = "missing"
                missingBuffLabels[#missingBuffLabels + 1] = g.label
            end
            buffs[#buffs + 1] = { id = g.id, label = g.label, state = state }
        end
    end

    local dopingState = "unknown"
    local dopingLabel = "?"
    if not alive then
        dopingState = "na"
        dopingLabel = "-"
    elseif readable then
        local hasFood = HasAnyAuraMatch(helpful, nil, PartyStatusModel.FOOD_NAMES)
        local hasElixir = HasAnyAuraMatch(helpful, nil, PartyStatusModel.ELIXIR_NAMES)
        if hasFood and hasElixir then
            dopingState = "ok"
            dopingLabel = "풀도핑"
        elseif hasElixir then
            dopingState = "ok"
            dopingLabel = "비약"
        elseif hasFood then
            dopingState = "ok"
            dopingLabel = "음식"
        else
            dopingState = "missing"
            dopingLabel = "없음"
        end
    end

    local rc = member.readyStatus
    local readyLabel, readyState = "-", "none"
    if rc == "ready" then
        readyLabel, readyState = "준비", "ready"
    elseif rc == "notready" then
        readyLabel, readyState = "대기", "notready"
    elseif rc == "waiting" then
        readyLabel, readyState = "...", "waiting"
    end

    return {
        unit = member.unit or "",
        name = (type(member.name) == "string" and member.name ~= "") and member.name or tostring(member.unit or "?"),
        classFile = cls,
        classColor = meta and meta.color or { 0.84, 0.88, 0.94 },
        roleTag = roleTag or "",
        isHealer = (snap.role == "HEALER") or (cls == "PRIEST" and snap.powerType == 0),
        connected = connected,
        alive = alive,
        dead = dead,
        hpPct = hpPct,
        mpPct = mpPct,
        powerTag = powerTag,
        zone = zone or (connected and "-" or "오프"),
        sameZone = sameZone,
        buffs = buffs,
        missingBuffLabels = missingBuffLabels,
        dopingState = dopingState,
        dopingLabel = dopingLabel,
        readyState = readyState,
        readyLabel = readyLabel,
    }
end

-- Aggregates full Party Status Overview view-model + ready-to-send Korean /p missing-buff report.
function PartyStatusModel.EvaluatePartyOverview(members, playerZone, readyCheckActive)
    local activeGroups = PartyStatusModel.DetectActiveBuffGroups(members)
    local rows = {}
    local totalCount = 0
    local aliveCount = 0
    local sameZoneCount = 0
    local healerManaSum, healerManaCnt = 0, 0
    local missingBuffCount = 0
    local missingFoodCount = 0
    local readyCount, notReadyCount, waitingCount = 0, 0, 0

    local missingByGroup = {}
    local missingGroupOrder = {}
    local missingFoodNames = {}

    if type(members) == "table" then
        for i = 1, #members do
            local row = PartyStatusModel.EvaluateMemberRow(members[i], activeGroups, playerZone)
            if row then
                rows[#rows + 1] = row
                totalCount = totalCount + 1
                if row.alive then aliveCount = aliveCount + 1 end
                if row.sameZone == true then sameZoneCount = sameZoneCount + 1 end
                if row.isHealer and row.mpPct ~= nil then
                    healerManaSum = healerManaSum + row.mpPct
                    healerManaCnt = healerManaCnt + 1
                end
                for b = 1, #row.buffs do
                    local bf = row.buffs[b]
                    if bf.state == "missing" then
                        missingBuffCount = missingBuffCount + 1
                        if not missingByGroup[bf.label] then
                            missingByGroup[bf.label] = {}
                            missingGroupOrder[#missingGroupOrder + 1] = bf.label
                        end
                        local list = missingByGroup[bf.label]
                        list[#list + 1] = row.name
                    end
                end
                if row.dopingState == "missing" then
                    missingFoodCount = missingFoodCount + 1
                    missingFoodNames[#missingFoodNames + 1] = row.name
                end
                if row.readyState == "ready" then
                    readyCount = readyCount + 1
                elseif row.readyState == "notready" then
                    notReadyCount = notReadyCount + 1
                elseif row.readyState == "waiting" then
                    waitingCount = waitingCount + 1
                end
            end
        end
    end

    local healerManaAvgPct = (healerManaCnt > 0) and math_floor((healerManaSum / healerManaCnt) + 0.5) or nil

    local pillText
    if readyCheckActive == true then
        pillText = "전투준비 " .. tostring(readyCount) .. "/" .. tostring(totalCount)
    elseif missingBuffCount > 0 then
        pillText = "파티 " .. tostring(aliveCount) .. "/" .. tostring(totalCount) .. " · 누락 " .. tostring(missingBuffCount)
    else
        pillText = "파티 " .. tostring(aliveCount) .. "/" .. tostring(totalCount) .. " · 양호"
    end

    local summaryParts = {
        "생존 " .. tostring(aliveCount) .. "/" .. tostring(totalCount),
        "같은지역 " .. tostring(sameZoneCount) .. "/" .. tostring(totalCount),
    }
    if healerManaAvgPct ~= nil then
        summaryParts[#summaryParts + 1] = "힐마나 " .. tostring(healerManaAvgPct) .. "%"
    end
    summaryParts[#summaryParts + 1] = "누락버프 " .. tostring(missingBuffCount)
    summaryParts[#summaryParts + 1] = "도핑 " .. tostring(totalCount - missingFoodCount) .. "/" .. tostring(totalCount)

    local reportParts = {}
    for i = 1, #missingGroupOrder do
        local lbl = missingGroupOrder[i]
        reportParts[#reportParts + 1] = lbl .. "(" .. table_concat(missingByGroup[lbl], ",") .. ")"
    end
    if #missingFoodNames > 0 then
        reportParts[#reportParts + 1] = "도핑없음(" .. table_concat(missingFoodNames, ",") .. ")"
    end
    local reportText = (#reportParts > 0)
        and ("[ForeverSuite] 누락 버프/도핑: " .. table_concat(reportParts, " · "))
        or nil

    return {
        totalCount = totalCount,
        aliveCount = aliveCount,
        sameZoneCount = sameZoneCount,
        healerManaAvgPct = healerManaAvgPct,
        missingBuffCount = missingBuffCount,
        missingFoodCount = missingFoodCount,
        readyCount = readyCount,
        notReadyCount = notReadyCount,
        waitingCount = waitingCount,
        activeGroups = activeGroups,
        rows = rows,
        pillText = pillText,
        summaryText = table_concat(summaryParts, " · "),
        reportText = reportText,
    }
end

-- A1 ("어디?"): Pure member distance & ETA evaluator to a target dungeon entrance (or rally point).
-- Zero Fabricated Status: returns etaSec = nil when member is on a different mapID or world size is missing.
function PartyStatusModel.EvaluateMemberDistanceEta(memberPos, targetEntrance, worldW, worldH, speedYardsPerSec)
    if type(memberPos) ~= "table" then
        return { status = "UNKNOWN", label = "위치 미확인", yards = nil, etaSec = nil }
    end
    if memberPos.online == false then
        return { status = "OFFLINE", label = "오프라인", yards = nil, etaSec = nil }
    end
    if memberPos.inInstance == true then
        return { status = "IN_INSTANCE", label = "인던 내부 V", yards = 0, etaSec = 0 }
    end
    local zoneName = (type(memberPos.zone) == "string" and memberPos.zone ~= "") and memberPos.zone or "미확인 지역"
    if type(targetEntrance) ~= "table" or type(targetEntrance.mapID) ~= "number" or targetEntrance.mapID <= 0 then
        return { status = "ZONE_ONLY", label = zoneName, yards = nil, etaSec = nil }
    end
    if type(memberPos.mapID) ~= "number" or memberPos.mapID ~= targetEntrance.mapID then
        return { status = "OTHER_ZONE", label = "이동중: " .. zoneName, yards = nil, etaSec = nil }
    end
    local mx, my = memberPos.x, memberPos.y
    local tx, ty = targetEntrance.x, targetEntrance.y
    if type(mx) ~= "number" or type(my) ~= "number" or type(tx) ~= "number" or type(ty) ~= "number"
        or type(worldW) ~= "number" or type(worldH) ~= "number" or worldW <= 0 or worldH <= 0
    then
        return { status = "SAME_ZONE", label = zoneName .. " (거리 미확인)", yards = nil, etaSec = nil }
    end
    local dx = (mx - tx) * worldW
    local dy = (my - ty) * worldH
    local dist = math_floor((dx * dx + dy * dy) ^ 0.5 + 0.5)
    if dist <= 40 then
        return { status = "ARRIVED", label = "입구 도착 V", yards = dist, etaSec = 0 }
    end
    local spd = (type(speedYardsPerSec) == "number" and speedYardsPerSec > 0) and speedYardsPerSec or 11.2
    local etaSec = math_floor((dist / spd) + 0.5)
    local etaStr
    if etaSec >= 60 then
        etaStr = tostring(math_floor(etaSec / 60)) .. "분 " .. tostring(etaSec % 60) .. "초"
    else
        etaStr = tostring(etaSec) .. "초"
    end
    return {
        status = "APPROACHING",
        label = zoneName .. " · " .. tostring(dist) .. "m (~" .. etaStr .. ")",
        yards = dist,
        etaSec = etaSec,
    }
end
