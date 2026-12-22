-- Module: Domain/InstanceLogModel.lua
-- Responsibility: Pure Nova Instance Tracker-style 5/hr & 30/24h lockout sliding-window counter
--                 and bounded (50-run ring buffer) per-run gold/XP/duration logger (Zero Fabricated Status).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local math_max = math.max
local table_insert = table.insert

local MAX_RUNS_PER_HOUR = 5
local MAX_RUNS_PER_DAY = 30
local MAX_STORED_RUNS = 50
local HOUR_SEC = 3600
local DAY_SEC = 86400
local REENTRY_MERGE_WINDOW_SEC = 900

local InstanceLogModel = {
    MAX_RUNS_PER_HOUR = MAX_RUNS_PER_HOUR,
    MAX_RUNS_PER_DAY = MAX_RUNS_PER_DAY,
    MAX_STORED_RUNS = MAX_STORED_RUNS,
    REENTRY_MERGE_WINDOW_SEC = REENTRY_MERGE_WINDOW_SEC,
}
ns.Domain.InstanceLogModel = InstanceLogModel

local function ValidTime(t)
    return type(t) == "number" and t == t and t >= 0
end

function InstanceLogModel.BeginRun(ctx)
    if type(ctx) ~= "table" or type(ctx.instanceName) ~= "string" or ctx.instanceName == "" then
        return nil
    end
    local enteredAt = ValidTime(ctx.nowSec) and math_floor(ctx.nowSec) or 0
    return {
        instanceName = ctx.instanceName,
        instanceID = (type(ctx.instanceID) == "number" and ctx.instanceID > 0) and math_floor(ctx.instanceID) or 0,
        instanceType = tostring(ctx.instanceType or "party"),
        difficultyID = (type(ctx.difficultyID) == "number" and ctx.difficultyID >= 0) and math_floor(ctx.difficultyID) or 0,
        character = tostring(ctx.character or ""),
        enteredAt = enteredAt,
        startGold = (type(ctx.gold) == "number" and ctx.gold == ctx.gold and ctx.gold >= 0) and math_floor(ctx.gold) or nil,
        startXP = (type(ctx.xp) == "number" and ctx.xp == ctx.xp and ctx.xp >= 0) and math_floor(ctx.xp) or nil,
        startLevel = (type(ctx.level) == "number" and ctx.level > 0) and math_floor(ctx.level) or nil,
    }
end

function InstanceLogModel.CompleteRun(activeRun, exitCtx)
    if type(activeRun) ~= "table" or type(activeRun.instanceName) ~= "string" then
        return nil
    end
    exitCtx = type(exitCtx) == "table" and exitCtx or {}
    local exitedAt = ValidTime(exitCtx.nowSec) and math_floor(exitCtx.nowSec) or activeRun.enteredAt
    local durationSec = math_max(0, exitedAt - (activeRun.enteredAt or exitedAt))

    local goldDelta = nil
    if type(activeRun.startGold) == "number" and type(exitCtx.gold) == "number" and exitCtx.gold == exitCtx.gold and exitCtx.gold >= 0 then
        goldDelta = math_floor(exitCtx.gold) - activeRun.startGold
    end

    local xpDelta = nil
    if type(activeRun.startXP) == "number" and type(exitCtx.xp) == "number" and exitCtx.xp == exitCtx.xp and exitCtx.xp >= 0 then
        if activeRun.startLevel == nil or exitCtx.level == nil or exitCtx.level == activeRun.startLevel then
            xpDelta = math_max(0, math_floor(exitCtx.xp) - activeRun.startXP)
        end
    end

    return {
        instanceName = activeRun.instanceName,
        instanceID = activeRun.instanceID or 0,
        instanceType = activeRun.instanceType or "party",
        difficultyID = (type(activeRun.difficultyID) == "number" and activeRun.difficultyID >= 0) and math_floor(activeRun.difficultyID) or 0,
        character = activeRun.character or "",
        enteredAt = activeRun.enteredAt or exitedAt,
        exitedAt = exitedAt,
        durationSec = durationSec,
        goldDelta = goldDelta,
        xpDelta = xpDelta,
        startGold = activeRun.startGold,
        startXP = activeRun.startXP,
        startLevel = activeRun.startLevel,
    }
end

-- Detects WoW system messages emitted when instances are reset (EN + KR; excludes unrelated resets like talents).
function InstanceLogModel.IsInstanceResetMessage(msg)
    if type(msg) ~= "string" or msg == "" then
        return false
    end
    if (string.find(msg, "인스턴스가 초기화되었습니다", 1, true) ~= nil)
        or (string.find(msg, "모든 인스턴스가 초기화되었습니다", 1, true) ~= nil)
        or (string.find(msg, "All instances have been reset.", 1, true) ~= nil)
    then
        return true
    end
    -- WoW INSTANCE_RESET_SUCCESS: "%s has been reset." (singular; reject "Your ... has been reset.")
    if string.find(msg, " has been reset.", 1, true) ~= nil
        and string.sub(msg, 1, 5) ~= "Your "
    then
        return true
    end
    return false
end

-- Merges a short-window re-entry into the same dungeon (e.g., repair/vendor run) back into the
-- previous completed run instead of double-counting a lockout slot, unless an instance reset occurred.
function InstanceLogModel.TryMergeReentry(runs, ctx, mergeWindowSec, lastResetAt)
    if type(runs) ~= "table" or #runs == 0 or type(ctx) ~= "table" then
        return nil, runs
    end
    local now = ValidTime(ctx.nowSec) and math_floor(ctx.nowSec) or 0
    local window = (type(mergeWindowSec) == "number" and mergeWindowSec >= 0) and mergeWindowSec or REENTRY_MERGE_WINDOW_SEC
    local targetID = (type(ctx.instanceID) == "number" and ctx.instanceID > 0) and math_floor(ctx.instanceID) or 0
    local targetName = type(ctx.instanceName) == "string" and ctx.instanceName or ""
    local targetType = tostring(ctx.instanceType or "party")
    local targetDiff = (type(ctx.difficultyID) == "number" and ctx.difficultyID >= 0) and math_floor(ctx.difficultyID) or 0
    local targetChar = tostring(ctx.character or "")
    if targetID <= 0 or targetName == "" then
        return nil, runs
    end

    local matchIdx = nil
    for i = #runs, 1, -1 do
        local r = runs[i]
        if type(r) == "table" and ValidTime(r.exitedAt) then
            local gap = now - r.exitedAt
            if gap > window then
                break
            end
            local resetAfterExit = (type(lastResetAt) == "number" and lastResetAt >= r.exitedAt)
            local charOk = (r.character or "") == "" or targetChar == "" or r.character == targetChar
            local diffOk = ((type(r.difficultyID) == "number" and r.difficultyID >= 0) and math_floor(r.difficultyID) or 0) == targetDiff
            if (not resetAfterExit)
                and gap >= 0
                and charOk
                and diffOk
                and (r.instanceID or 0) == targetID
                and r.instanceName == targetName
                and (r.instanceType or "party") == targetType
            then
                matchIdx = i
                break
            end
        end
    end

    if not matchIdx then
        return nil, runs
    end

    local prev = runs[matchIdx]
    local remaining = {}
    for i = 1, #runs do
        if i ~= matchIdx then
            remaining[#remaining + 1] = runs[i]
        end
    end
    local resumed = {
        instanceName = prev.instanceName,
        instanceID = prev.instanceID or targetID,
        instanceType = prev.instanceType or targetType,
        difficultyID = (type(prev.difficultyID) == "number" and prev.difficultyID >= 0) and math_floor(prev.difficultyID) or targetDiff,
        character = (prev.character and prev.character ~= "") and prev.character or targetChar,
        enteredAt = prev.enteredAt or now,
        startGold = prev.startGold,
        startXP = prev.startXP,
        startLevel = prev.startLevel,
    }
    return resumed, remaining
end

function InstanceLogModel.AppendRunBounded(runs, completed, maxRuns)
    local cap = (type(maxRuns) == "number" and maxRuns >= 1) and math_floor(maxRuns) or MAX_STORED_RUNS
    local out = {}
    if type(runs) == "table" then
        for _, r in ipairs(runs) do
            if type(r) == "table" then
                out[#out + 1] = r
            end
        end
    end
    if type(completed) == "table" then
        out[#out + 1] = completed
    end
    if #out > cap then
        local trimmed = {}
        local startIdx = #out - cap + 1
        for i = startIdx, #out do
            trimmed[#trimmed + 1] = out[i]
        end
        return trimmed
    end
    return out
end

-- Sliding-window lockout counts across the last 1h (max 5) and 24h (max 30).
-- Counts unique dungeon entries (5-man party instances; raids do not consume the 5/hr cap).
function InstanceLogModel.PruneAndCountLockouts(runs, nowSec)
    local now = ValidTime(nowSec) and math_floor(nowSec) or 0
    local count1h, count24h = 0, 0
    local oldest1h, oldest24h = nil, nil

    for _, r in ipairs(type(runs) == "table" and runs or {}) do
        if type(r) == "table" and ValidTime(r.enteredAt) and r.instanceType ~= "raid" then
            local age = now - r.enteredAt
            if age >= 0 and age < DAY_SEC then
                count24h = count24h + 1
                if not oldest24h or r.enteredAt < oldest24h then
                    oldest24h = r.enteredAt
                end
                if age < HOUR_SEC then
                    count1h = count1h + 1
                    if not oldest1h or r.enteredAt < oldest1h then
                        oldest1h = r.enteredAt
                    end
                end
            end
        end
    end

    local nextFree1hSec = (count1h >= MAX_RUNS_PER_HOUR and oldest1h) and math_max(0, (oldest1h + HOUR_SEC) - now) or 0
    local nextFree24hSec = (count24h >= MAX_RUNS_PER_DAY and oldest24h) and math_max(0, (oldest24h + DAY_SEC) - now) or 0
    return {
        count1h = count1h,
        max1h = MAX_RUNS_PER_HOUR,
        count24h = count24h,
        max24h = MAX_RUNS_PER_DAY,
        locked1h = count1h >= MAX_RUNS_PER_HOUR,
        locked24h = count24h >= MAX_RUNS_PER_DAY,
        locked = (count1h >= MAX_RUNS_PER_HOUR) or (count24h >= MAX_RUNS_PER_DAY),
        nextFree1hSec = nextFree1hSec,
        nextFree24hSec = nextFree24hSec,
    }
end

function InstanceLogModel.FormatLockoutBadge(status)
    if type(status) ~= "table" then
        return "인던 0/5 (1시간) · 0/30 (24시간)"
    end
    local base = "인던 " .. tostring(status.count1h or 0) .. "/" .. tostring(status.max1h or MAX_RUNS_PER_HOUR)
        .. " (1h) · " .. tostring(status.count24h or 0) .. "/" .. tostring(status.max24h or MAX_RUNS_PER_DAY) .. " (24h)"
    if status.locked1h and type(status.nextFree1hSec) == "number" and status.nextFree1hSec > 0 then
        local mins = math_floor((status.nextFree1hSec + 59) / 60)
        return base .. " [잠금 · " .. tostring(mins) .. "분 후 해제]"
    elseif status.locked24h then
        return base .. " [24시간 상한]"
    end
    return base
end

function InstanceLogModel.FormatRunSummary(run)
    if type(run) ~= "table" then return "" end
    local dur = (type(run.durationSec) == "number" and run.durationSec >= 0) and math_floor(run.durationSec) or 0
    local m = math_floor(dur / 60)
    local s = dur % 60
    local parts = {
        tostring(run.instanceName or "인스턴스"),
        tostring(m) .. "분 " .. tostring(s) .. "초",
    }
    if type(run.goldDelta) == "number" then
        local sign = (run.goldDelta >= 0) and "+" or "-"
        local absC = (run.goldDelta >= 0) and run.goldDelta or (-run.goldDelta)
        local g = math_floor(absC / 10000)
        local sv = math_floor((absC % 10000) / 100)
        parts[#parts + 1] = "골드 " .. sign .. tostring(g) .. "g " .. tostring(sv) .. "s"
    end
    if type(run.xpDelta) == "number" and run.xpDelta > 0 then
        parts[#parts + 1] = "XP +" .. tostring(run.xpDelta)
    end
    return table.concat(parts, " · ")
end
