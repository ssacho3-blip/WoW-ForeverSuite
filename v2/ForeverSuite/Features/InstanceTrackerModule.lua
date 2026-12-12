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

local function ReadStoredRuns()
    local raw = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("instanceLogV1")
    if type(raw) == "table" and type(raw.runs) == "table" then
        return raw.runs
    end
    return {}
end

local function WriteStoredRuns(runs)
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false
    end
    ns.Api.ProfileStore:SetState("instanceLogV1", {
        schema = 1,
        runs = runs,
    })
    return true
end

local function GetCurrentInstanceSafe()
    if type(_G.GetInstanceInfo) ~= "function" then
        return nil, "none", 0
    end
    local ok, name, instType, _, _, _, _, _, instID = pcall(_G.GetInstanceInfo)
    if not ok or ns.Api.SafeAPI.IsSecret(name) or ns.Api.SafeAPI.IsSecret(instType) then
        return nil, "none", 0
    end
    local idNum = (not ns.Api.SafeAPI.IsSecret(instID) and type(instID) == "number") and instID or 0
    return (type(name) == "string" and name ~= "") and name or nil, tostring(instType or "none"), idNum
end

function InstanceTrackerModule:OnZoneChanged()
    local instName, instType, instID = GetCurrentInstanceSafe()
    local isDungeonOrRaid = (instType == "party" or instType == "raid") and (instName ~= nil)
    local nowSec = GetWallNow()
    local rawGold = (ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetPlayerMoney) == "function") and ns.Api.SafeAPI.GetPlayerMoney() or nil
    local curGold = (rawGold ~= nil and (not ns.Api.SafeAPI.IsSecret(rawGold)) and type(rawGold) == "number" and rawGold >= 0) and rawGold or nil
    local xpSnap = (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetPlayerXPSnapshot) == "function") and ns.Api.GameAdapters.GetPlayerXPSnapshot() or nil
    local curXP = (type(xpSnap) == "table" and type(xpSnap.xp) == "number" and not ns.Api.SafeAPI.IsSecret(xpSnap.xp)) and xpSnap.xp or nil
    local curLv = ns.Api.GameAdapters.GetPlayerLevel()
    local curChar = ns.Api.GameAdapters.GetPlayerName() or ""

    if self.activeRun and ((not isDungeonOrRaid) or (self.activeRun.instanceID ~= instID or self.activeRun.instanceName ~= instName)) then
        local completed = ns.Domain.InstanceLogModel.CompleteRun(self.activeRun, {
            nowSec = nowSec,
            gold = curGold,
            xp = curXP,
            level = curLv,
        })
        self.activeRun = nil
        if completed then
            self.lastCompletedRun = completed
            local updated = ns.Domain.InstanceLogModel.AppendRunBounded(ReadStoredRuns(), completed)
            WriteStoredRuns(updated)
            local status = ns.Domain.InstanceLogModel.PruneAndCountLockouts(updated, nowSec)
            if status and (status.count1h >= 4 or status.count24h >= 25) and ns.Api.SafeAPI and type(ns.Api.SafeAPI.Print) == "function" then
                ns.Api.SafeAPI.Print("[인던 제한 경고] " .. ns.Domain.InstanceLogModel.FormatLockoutBadge(status) .. " · " .. ns.Domain.InstanceLogModel.FormatRunSummary(completed))
            end
        end
    end

    if isDungeonOrRaid and not self.activeRun then
        self.activeRun = ns.Domain.InstanceLogModel.BeginRun({
            instanceName = instName,
            instanceID = instID,
            instanceType = instType,
            character = curChar,
            nowSec = nowSec,
            gold = curGold,
            xp = curXP,
            level = curLv,
        })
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
