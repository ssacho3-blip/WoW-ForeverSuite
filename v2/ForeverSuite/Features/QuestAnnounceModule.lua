-- Module: Features/QuestAnnounceModule.lua
-- Responsibility: v6.10.5 Party Quest Completion Announcer (primes silently on login; announces full quest
--                 completions only to PARTY; queues completions finished in combat and flushes immediately
--                 on PLAYER_REGEN_ENABLED; clears queue on party leave/raid conversion; zero RAID/SAY spam).
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local table_remove = table.remove

local MAX_PENDING_QUEUE = 5
local MAX_FLUSH_BURST = 5
local PENDING_TTL_SECONDS = 120

local QuestAnnounceModule = {
    prevState = nil,
    pendingQueue = {},
    sentCount = 0,
}
ns.Features.QuestAnnounceModule = QuestAnnounceModule

local function GetNow()
    local ga = ns.Api and ns.Api.GameAdapters
    if ga and type(ga.GetMonotonicTime) == "function" then
        local t = ga.GetMonotonicTime()
        if type(t) == "number" and t == t and t >= 0 then
            return t
        end
    end
    return 0
end

local function CanAnnounceToParty()
    if ns.Api.ProfileStore:Get("social", "questAnnounceParty") == false then
        return false
    end
    if not ns.Api.GameAdapters.IsInGroupSafe() or ns.Api.GameAdapters.IsInRaidSafe() then
        return false
    end
    return true
end

function QuestAnnounceModule:ClearPending()
    self.pendingQueue = {}
end

function QuestAnnounceModule:EnqueuePending(msg, now)
    if type(msg) ~= "string" or msg == "" then
        return false
    end
    for i = 1, #self.pendingQueue do
        if self.pendingQueue[i] and self.pendingQueue[i].msg == msg then
            return false
        end
    end
    while #self.pendingQueue >= MAX_PENDING_QUEUE do
        table_remove(self.pendingQueue, 1)
    end
    self.pendingQueue[#self.pendingQueue + 1] = {
        msg = msg,
        queuedAt = (type(now) == "number" and now > 0) and now or 0,
    }
    return true
end

function QuestAnnounceModule:FlushPending()
    if #self.pendingQueue == 0 then
        return 0
    end
    if not CanAnnounceToParty() then
        self:ClearPending()
        return 0
    end
    if ns.Api.SafeAPI.InCombat() or ns.Api.GameAdapters.IsChatMessagingLocked() then
        return 0
    end

    local now = GetNow()
    local sent = 0
    local kept = {}
    local lockedMidFlush = false

    for i = 1, #self.pendingQueue do
        local entry = self.pendingQueue[i]
        if type(entry) == "table" and type(entry.msg) == "string" and entry.msg ~= "" then
            local hasStamp = (type(entry.queuedAt) == "number" and entry.queuedAt > 0)
            local stale = (now > 0) and ((not hasStamp) or ((now - entry.queuedAt) > PENDING_TTL_SECONDS))
            if not stale then
                if lockedMidFlush or sent >= MAX_FLUSH_BURST then
                    kept[#kept + 1] = entry
                else
                    local ok, status = ns.Api.GameAdapters.SendChatSafe(entry.msg, "PARTY")
                    if ok then
                        sent = sent + 1
                        self.sentCount = self.sentCount + 1
                    elseif status == "LOCKED" then
                        lockedMidFlush = true
                        kept[#kept + 1] = entry
                    else
                        kept[#kept + 1] = entry
                    end
                end
            end
        end
    end

    self.pendingQueue = kept
    return sent
end

function QuestAnnounceModule:OnQuestLogUpdate()
    local rawQuests = ns.Api.SafeAPI.CollectQuestLog()
    local msgs, nextState = ns.Domain.TravelQuestModel.DiffQuestProgress(self.prevState, rawQuests, { completeOnly = true })
    self.prevState = nextState

    if not CanAnnounceToParty() then
        if #self.pendingQueue > 0 then
            self:ClearPending()
        end
        return 0
    end

    if #msgs > 0 then
        local now = GetNow()
        local cap = (#msgs > MAX_PENDING_QUEUE) and MAX_PENDING_QUEUE or #msgs
        for i = 1, cap do
            self:EnqueuePending(msgs[i], now)
        end
    end

    if #self.pendingQueue == 0 then
        return 0
    end
    return self:FlushPending()
end

function QuestAnnounceModule:OnCombatEnd()
    return self:FlushPending()
end

function QuestAnnounceModule:OnGroupRosterUpdate()
    if not CanAnnounceToParty() then
        self:ClearPending()
    end
end
