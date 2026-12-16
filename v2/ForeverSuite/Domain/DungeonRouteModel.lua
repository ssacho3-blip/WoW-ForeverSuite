-- Module: Domain/DungeonRouteModel.lua
-- Responsibility: Pure Lua 5.1 numbered boss kill-order route builder & auto-check progress evaluator
--                 (Barrow Deeps 10-man, Hyjal Summit 20-man, Onyxia, and all 5-man Classic/Forever dungeons).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find

local DungeonRouteModel = {}
ns.Domain.DungeonRouteModel = DungeonRouteModel

-- Curated kill-order notes for Forever Tier 1 raids where wing/key progression matters.
DungeonRouteModel.CURATED_ROUTE_NOTES = {
    barrow_deeps = "초반 개방 5보스 처치(부패한 조각 수집) → 감시관의 브로치 해금 → 보르다나르 감옥 후반 3보스",
    hyjal_summit = "반달라르 & 시간의 군단 → 장로 민데렐(화염 구간) → 북부/남부 날개 정리 → 최종 공포속박 니투스",
    onyxia = "직선 통로 정예 3무리 정리 → 오닉시아 둥지 (1페 브레스 · 2페 새끼용/깊은숨 · 3페 공포 해제)",
}

local function NormalizeKey(raw)
    if type(raw) ~= "string" then return "" end
    local s = string_lower(raw)
    if string_find(s, "barrow", 1, true) or string_find(s, "지하", 1, true) then
        return "barrow_deeps"
    end
    if string_find(s, "hyjal", 1, true) or string_find(s, "하이잘", 1, true) then
        return "hyjal_summit"
    end
    if string_find(s, "onyx", 1, true) or string_find(s, "오닉시아", 1, true) then
        return "onyxia"
    end
    return s
end

local function IsBossKilled(boss, killedSet)
    if type(killedSet) ~= "table" or type(boss) ~= "table" then return false end
    if type(boss.npcID) == "number" and killedSet[boss.npcID] == true then return true end
    if type(boss.encounterID) == "number" and killedSet[boss.encounterID] == true then return true end
    if type(boss.name) == "string" and boss.name ~= "" and killedSet[boss.name] == true then return true end
    if type(boss.title) == "string" and boss.title ~= "" and killedSet[boss.title] == true then return true end
    if type(boss.enName) == "string" and boss.enName ~= "" and killedSet[boss.enName] == true then return true end
    return false
end

function DungeonRouteModel.BuildRouteState(dungeonKey, bosses, killedSet)
    local normKey = NormalizeKey(dungeonKey)
    local steps = {}
    local killedCount = 0
    local nextStep = nil

    for idx, b in ipairs(bosses or {}) do
        if type(b) == "table" then
            local name = (type(b.name) == "string" and b.name ~= "") and b.name or (b.title or ("보스 #" .. tostring(idx)))
            local killed = IsBossKilled(b, killedSet)
            if killed then
                killedCount = killedCount + 1
            end
            local stepNum = #steps + 1
            local isNext = (not killed) and (nextStep == nil)
            local rec = {
                step = stepNum,
                name = name,
                npcID = b.npcID,
                encounterID = b.encounterID,
                wing = b.wing,
                killed = killed,
                isNext = isNext,
                badge = killed and ("[" .. tostring(stepNum) .. "V]") or (isNext and ("[" .. tostring(stepNum) .. ">]") or ("[" .. tostring(stepNum) .. "]")),
            }
            if isNext then
                nextStep = rec
            end
            steps[#steps + 1] = rec
        end
    end

    local total = #steps
    local pct = (total > 0) and math_floor((killedCount / total) * 100 + 0.5) or 0
    return {
        dungeonKey = normKey,
        routeNote = DungeonRouteModel.CURATED_ROUTE_NOTES[normKey] or nil,
        totalCount = total,
        killedCount = killedCount,
        completionPct = pct,
        nextBossName = nextStep and nextStep.name or nil,
        nextStepNum = nextStep and nextStep.step or nil,
        steps = steps,
    }
end

function DungeonRouteModel.FormatRouteSummary(state)
    if type(state) ~= "table" or (state.totalCount or 0) == 0 then
        return "등록된 보스 동선 없음"
    end
    if state.killedCount >= state.totalCount then
        return "동선 완료 (" .. tostring(state.killedCount) .. "/" .. tostring(state.totalCount) .. " · 100%)"
    end
    return "진행 " .. tostring(state.killedCount) .. "/" .. tostring(state.totalCount)
        .. " · 다음 [" .. tostring(state.nextStepNum or 1) .. "] " .. tostring(state.nextBossName or "?")
end
