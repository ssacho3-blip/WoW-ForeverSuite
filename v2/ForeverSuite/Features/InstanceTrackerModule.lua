-- Module: Features/InstanceTrackerModule.lua
-- Responsibility: Nova Instance Tracker-style 5/hr & 30/24h dungeon lockout counter and per-run gold/XP/duration logger.
-- Layer: Features (uses Domain/InstanceLogModel + Api/SafeAPI/GameAdapters/ProfileStore).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local ipairs = ipairs
local tostring = tostring

local InstanceTrackerModule = {
    activeRun = nil,
    lastCompletedRun = nil,
}
ns.Features.InstanceTrackerModule = InstanceTrackerModule

local function GetWallNow()
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetEpochTimestamp) == "function" then
        local t = ns.Api.GameAdapters.GetEpochTimestamp()
        if type(t) == "number" and t == t and t > 0 then
            return t
        end
    end
    if type(_G.time) == "function" then
        local ok, t = pcall(_G.time)
        if ok and type(t) == "number" and t == t and t > 0 then
            return t
        end
    end
    return 0
end

local function GetCharRunKey()
    local name = (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerName) == "function")
        and ns.Api.GameAdapters.GetPlayerName() or ""
    local realm = (ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetCanonicalRealm) == "function")
        and ns.Api.SafeAPI.GetCanonicalRealm() or ""
    if type(name) ~= "string" or name == "" then
        return ""
    end
    if type(realm) == "string" and realm ~= "" then
        return name .. "-" .. realm
    end
    return name
end

local function ReadStoredState(charKey)
    local raw = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("instanceLogV1")
    if type(raw) == "table" then
        local runs = type(raw.runs) == "table" and raw.runs or {}
        local byChar = type(raw.activeRunsByChar) == "table" and raw.activeRunsByChar or nil
        local active = nil
        if byChar and type(charKey) == "string" and charKey ~= "" and type(byChar[charKey]) == "table" then
            active = byChar[charKey]
        elseif type(raw.activeRun) == "table" then
            active = raw.activeRun
        end
        local lastResetAt = type(raw.lastResetAt) == "number" and raw.lastResetAt or 0
        return runs, active, byChar, lastResetAt
    end
    return {}, nil, nil, 0
end

local function ReadStoredRuns()
    local runs = ReadStoredState(nil)
    return runs
end

local function WriteStoredState(runs, activeRun, charKey, prevByChar, lastResetAt)
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false
    end
    local byChar = {}
    if type(prevByChar) == "table" then
        for k, v in pairs(prevByChar) do
            byChar[k] = v
        end
    end
    if type(charKey) == "string" and charKey ~= "" then
        byChar[charKey] = activeRun
    end
    ns.Api.ProfileStore:SetState("instanceLogV1", {
        schema = 1,
        runs = runs,
        activeRun = activeRun,
        activeRunsByChar = byChar,
        lastResetAt = type(lastResetAt) == "number" and lastResetAt or 0,
    })
    return true
end

-- P2-7: Tri-state instance query ("INSIDE" | "OUTSIDE" | "UNKNOWN") so transient API errors/Secrets NEVER fabricate an exit!
local function GetCurrentInstanceSafe()
    if type(_G.GetInstanceInfo) ~= "function" then
        return "UNKNOWN", nil, "unknown", 0, 0
    end
    local ok, name, instType, difficultyID, _, _, _, _, instID = pcall(_G.GetInstanceInfo)
    if not ok
        or ns.Api.SafeAPI.IsSecret(name)
        or ns.Api.SafeAPI.IsSecret(instType)
        or ns.Api.SafeAPI.IsSecret(difficultyID)
        or ns.Api.SafeAPI.IsSecret(instID)
    then
        return "UNKNOWN", nil, "unknown", 0, 0
    end
    local tStr = (type(instType) == "string" and instType ~= "") and instType or "none"
    local idNum = (type(instID) == "number") and instID or 0
    local diffNum = (type(difficultyID) == "number" and difficultyID >= 0) and difficultyID or 0
    local cleanName = (type(name) == "string" and name ~= "") and name or nil
    if (tStr == "party" or tStr == "raid") and cleanName ~= nil then
        return "INSIDE", cleanName, tStr, idNum, diffNum
    end
    return "OUTSIDE", cleanName, tStr, idNum, diffNum
end

function InstanceTrackerModule:OnSystemMessage(msg)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(msg) then
        return false
    end
    if not ns.Domain.InstanceLogModel.IsInstanceResetMessage(msg) then
        return false
    end
    local nowSec = GetWallNow()
    if type(nowSec) ~= "number" or nowSec <= 0 then
        return false
    end
    self.lastResetAt = nowSec
    local charKey = GetCharRunKey()
    local runs, savedActive, prevByChar = ReadStoredState(charKey)
    WriteStoredState(runs, self.activeRun or savedActive, charKey, prevByChar, nowSec)
    return true
end

function InstanceTrackerModule:OnZoneChanged()
    local instState, instName, instType, instID, instDiffID = GetCurrentInstanceSafe()
    if instState == "UNKNOWN" then
        -- Fail-Closed: preserve existing activeRun during transient API failure or Secret return
        return self:GetLockoutStatus()
    end
    local isDungeonOrRaid = (instState == "INSIDE")
    local nowSec = GetWallNow()
    if type(nowSec) ~= "number" or nowSec <= 0 then
        return self:GetLockoutStatus()
    end
    -- P2-6: Resolve curChar & charKey BEFORE checking savedActive so /reload restores in-progress run accurately!
    local curChar = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerName) == "function"
        and ns.Api.GameAdapters.GetPlayerName()) or ""
    local charKey = GetCharRunKey()
    local canonicalChar = (charKey ~= "") and charKey or curChar
    local runs, savedActive, prevByChar, storedResetAt = ReadStoredState(charKey)
    local effectiveResetAt = math.max(self.lastResetAt or 0, storedResetAt or 0)
    if (not self.activeRun) and savedActive then
        local age = (type(savedActive.enteredAt) == "number") and (nowSec - savedActive.enteredAt) or -1
        local savedChar = savedActive.character or ""
        local matchesCharBounded = (savedChar == "" or savedChar == curChar or savedChar == charKey)
        local matchesCanonicalChar = (charKey ~= "" and charKey ~= curChar and savedChar == charKey)
        local resetAfterEntry = (effectiveResetAt > 0 and type(savedActive.enteredAt) == "number" and effectiveResetAt >= savedActive.enteredAt)
        local insideSameInstance = isDungeonOrRaid
            and matchesCanonicalChar
            and instID > 0
            and savedActive.instanceID == instID
            and savedActive.instanceName == instName
            and (savedActive.instanceType or "party") == instType
            and (savedActive.difficultyID or 0) == instDiffID
            and (not resetAfterEntry)
        if age >= 0 and (insideSameInstance or (matchesCharBounded and age <= 7200 and not resetAfterEntry)) then
            self.activeRun = savedActive
        end
    end
    local isSec = ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local rawGold = (ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function") and ns.Api.SafeAPI.GetPlayerMoney() or nil
    local curGold = ((not (isSec and isSec(rawGold))) and type(rawGold) == "number" and rawGold >= 0) and rawGold or nil
    local xpSnap = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerXPSnapshot) == "function") and ns.Api.GameAdapters.GetPlayerXPSnapshot() or nil
    local curXP = (type(xpSnap) == "table" and (not (isSec and isSec(xpSnap.xp))) and type(xpSnap.xp) == "number") and xpSnap.xp or nil
    local curLv = ns.Api.GameAdapters.GetPlayerLevel()
    local isDeadOrGhost = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.IsPlayerDeadOrGhost) == "function")
        and (ns.Api.GameAdapters.IsPlayerDeadOrGhost() == true) or false

    -- P1-3: Ghost corpse-run back to graveyard MUST hold activeRun instead of splitting 1 run into 2 lockout counts!
    if self.activeRun and (not isDungeonOrRaid) and isDeadOrGhost then
        return self:GetLockoutStatus()
    end

    local stateDirty = false
    if self.activeRun and ((not isDungeonOrRaid)
        or (self.activeRun.instanceID ~= instID
            or self.activeRun.instanceName ~= instName
            or (self.activeRun.difficultyID or 0) ~= instDiffID))
    then
        local completed = ns.Domain.InstanceLogModel.CompleteRun(self.activeRun, {
            nowSec = nowSec,
            gold = curGold,
            xp = curXP,
            level = curLv,
        })
        self.activeRun = nil
        stateDirty = true
        if completed then
            self.lastCompletedRun = completed
            runs = ns.Domain.InstanceLogModel.AppendRunBounded(runs, completed)
            local status = ns.Domain.InstanceLogModel.PruneAndCountLockouts(runs, nowSec)
            if status and (status.count1h >= 4 or status.count24h >= 25) and ns.Api.SafeAPI and type(ns.Api.SafeAPI.Print) == "function" then
                ns.Api.SafeAPI.Print("[인던 제한 경고] " .. ns.Domain.InstanceLogModel.FormatLockoutBadge(status) .. " · " .. ns.Domain.InstanceLogModel.FormatRunSummary(completed))
            end
        end
    end

    if isDungeonOrRaid and not self.activeRun then
        local entryCtx = {
            instanceName = instName,
            instanceID = instID,
            instanceType = instType,
            difficultyID = instDiffID,
            character = canonicalChar,
            nowSec = nowSec,
            gold = curGold,
            xp = curXP,
            level = curLv,
        }
        local mergedRun, remainingRuns = ns.Domain.InstanceLogModel.TryMergeReentry(
            runs,
            entryCtx,
            ns.Domain.InstanceLogModel.REENTRY_MERGE_WINDOW_SEC,
            effectiveResetAt
        )
        if mergedRun then
            runs = remainingRuns
            self.activeRun = mergedRun
            stateDirty = true
        else
            self.activeRun = ns.Domain.InstanceLogModel.BeginRun(entryCtx)
            stateDirty = true
            local liveSt = self:GetLockoutStatus()
            if liveSt and (liveSt.count1h >= 4 or liveSt.count24h >= 25) and ns.Api.SafeAPI and type(ns.Api.SafeAPI.Print) == "function" then
                ns.Api.SafeAPI.Print("[인던 입장 경고] " .. ns.Domain.InstanceLogModel.FormatLockoutBadge(liveSt))
            end
        end
    end

    if stateDirty then
        WriteStoredState(runs, self.activeRun, charKey, prevByChar, effectiveResetAt)
    end
    return self:GetLockoutStatus()
end

function InstanceTrackerModule:GetLockoutStatus()
    local runs = ReadStoredRuns()
    -- Include active in-progress party run in live 1h/24h lockout estimate so the counter updates immediately on entry
    local merged = {}
    for _, r in ipairs(runs) do merged[#merged + 1] = r end
    if self.activeRun and self.activeRun.instanceType == "party" then
        merged[#merged + 1] = self.activeRun
    end
    return ns.Domain.InstanceLogModel.PruneAndCountLockouts(merged, GetWallNow())
end

function InstanceTrackerModule:GetLockoutBadgeText()
    return ns.Domain.InstanceLogModel.FormatLockoutBadge(self:GetLockoutStatus())
end

function InstanceTrackerModule:PrintStatus()
    local st = self:GetLockoutStatus()
    ns.Api.SafeAPI.Print("=== " .. ns.Domain.InstanceLogModel.FormatLockoutBadge(st) .. " ===")
    local runs = ReadStoredRuns()
    local startIdx = (#runs > 5) and (#runs - 4) or 1
    for i = #runs, startIdx, -1 do
        ns.Api.SafeAPI.Print("  · " .. ns.Domain.InstanceLogModel.FormatRunSummary(runs[i]))
    end
    return st
end
