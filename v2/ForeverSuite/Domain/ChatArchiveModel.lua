-- Module: Domain/ChatArchiveModel.lua
-- Responsibility: Pure bounded persistent chat archive (12ch x 300 lines, 50 LRU whisper threads x 200 msgs,
--                 14-day TTL, 160KB byte budget, 10% TRIM_SLACK single-pass compaction), honest whisper delivery
--                 state machine (PENDING->DELIVERED on echo / FAILED on error or timeout), and C_Secrets
--                 arg11(lineID) deferred recovery queue (0 fabricated text).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero time() calls).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local pairs = pairs
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local math_max = math.max
local string_find = string.find
local string_gsub = string.gsub
local string_lower = string.lower
local string_match = string.match
local table_remove = table.remove

local MAX_CHANNELS = 12
local MAX_LINES_PER_CHANNEL = 300
local MAX_THREADS = 50
local MAX_MSGS_PER_THREAD = 200
local TTL_SECONDS = 14 * 86400
local MAX_TOTAL_BYTES = 160 * 1024
local TRIM_SLACK = 0.10
local MAX_DEFERRED = 200
local DEFERRED_MAX_ATTEMPTS = 40
local DEFERRED_TIMEOUT_SEC = 30
local DEFAULT_PENDING_TIMEOUT = 12

local ChatArchiveModel = {
    MAX_CHANNELS = MAX_CHANNELS,
    MAX_LINES_PER_CHANNEL = MAX_LINES_PER_CHANNEL,
    MAX_THREADS = MAX_THREADS,
    MAX_MSGS_PER_THREAD = MAX_MSGS_PER_THREAD,
    TTL_SECONDS = TTL_SECONDS,
    MAX_TOTAL_BYTES = MAX_TOTAL_BYTES,
    MAX_DEFERRED = MAX_DEFERRED,
}
ns.Domain.ChatArchiveModel = ChatArchiveModel

function ChatArchiveModel.NewArchive()
    return {
        channels = {},
        channelOrder = {},
        threads = {},
        threadOrder = {},
        pending = {},
        deferred = {},
        deferredSeen = {},
        bnKeyCache = {},
        totalBytes = 0,
    }
end

local function StripColorsForStorage(raw)
    if type(raw) ~= "string" then
        return ""
    end
    local s = string_gsub(raw, "|c%x%x%x%x%x%x%x%x", "")
    s = string_gsub(s, "|cn[^:]+:", "")
    s = string_gsub(s, "|T.-|t", "")
    s = string_gsub(s, "|r", "")
    return s
end

local function EstimateEntryBytes(entry)
    if type(entry) ~= "table" then
        return 0
    end
    local sLen = type(entry.sender) == "string" and #entry.sender or 0
    local tLen = type(entry.text) == "string" and #entry.text or 0
    local stLen = type(entry.status) == "string" and #entry.status or 0
    return 32 + sLen + tLen + stLen
end

-- Single-pass amortized compaction (avoids O(N^2) table.remove(t, 1) on every append).
local function CompactListIfNeeded(list, limit, forceExact)
    local n = #list
    local ceiling = forceExact and limit or (limit + math_max(16, math_floor(limit * TRIM_SLACK)))
    if n <= ceiling then
        return 0
    end
    local drop = n - limit
    local removedBytes = 0
    for i = 1, drop do
        removedBytes = removedBytes + EstimateEntryBytes(list[i])
    end
    for i = 1, limit do
        list[i] = list[i + drop]
    end
    for i = limit + 1, n do
        list[i] = nil
    end
    return removedBytes
end

local function TouchOrder(orderList, key)
    for i = 1, #orderList do
        if orderList[i] == key then
            if i < #orderList then
                table_remove(orderList, i)
                orderList[#orderList + 1] = key
            end
            return
        end
    end
    orderList[#orderList + 1] = key
end

function ChatArchiveModel.AppendChannelLog(arc, channel, entry)
    if type(arc) ~= "table" or type(channel) ~= "string" or channel == "" or type(entry) ~= "table" then
        return false
    end
    if entry.censored == true then
        return false
    end
    local cleanText = StripColorsForStorage(entry.text)
    if cleanText == "" then
        return false
    end
    local cleanSender = StripColorsForStorage(entry.sender)
    local rec = {
        sender = cleanSender,
        text = cleanText,
        timestamp = math_floor(type(entry.timestamp) == "number" and entry.timestamp or 0),
    }
    local list = arc.channels[channel]
    if not list then
        list = {}
        arc.channels[channel] = list
    end
    TouchOrder(arc.channelOrder, channel)
    while #arc.channelOrder > MAX_CHANNELS do
        local evictCh = table_remove(arc.channelOrder, 1)
        if evictCh and arc.channels[evictCh] then
            for i = 1, #arc.channels[evictCh] do
                arc.totalBytes = math_max(0, (arc.totalBytes or 0) - EstimateEntryBytes(arc.channels[evictCh][i]))
            end
            arc.channels[evictCh] = nil
        end
    end
    list[#list + 1] = rec
    arc.totalBytes = (arc.totalBytes or 0) + EstimateEntryBytes(rec)
    local freed = CompactListIfNeeded(list, MAX_LINES_PER_CHANNEL, false)
    if freed > 0 then
        arc.totalBytes = math_max(0, arc.totalBytes - freed)
    end
    return true
end

function ChatArchiveModel.SearchChannelLogs(arc, query, channelFilter, limit)
    local out = {}
    if type(arc) ~= "table" or type(arc.channels) ~= "table" then
        return out
    end
    local q = (type(query) == "string" and query ~= "") and string_lower(query) or nil
    local cap = (type(limit) == "number" and limit >= 1) and math_floor(limit) or 60
    local chanList = {}
    if type(channelFilter) == "string" and channelFilter ~= "" and channelFilter ~= "ALL" then
        if arc.channels[channelFilter] then
            chanList[1] = channelFilter
        end
    else
        for i = #arc.channelOrder, 1, -1 do
            chanList[#chanList + 1] = arc.channelOrder[i]
        end
    end
    for c = 1, #chanList do
        local chName = chanList[c]
        local list = arc.channels[chName] or {}
        for i = #list, 1, -1 do
            local rec = list[i]
            local match = true
            if q then
                local lText = string_lower(rec.text or "")
                local lSnd = string_lower(rec.sender or "")
                match = (string_find(lText, q, 1, true) ~= nil) or (string_find(lSnd, q, 1, true) ~= nil)
            end
            if match then
                out[#out + 1] = {
                    channel = chName,
                    sender = rec.sender,
                    text = rec.text,
                    timestamp = rec.timestamp,
                }
                if #out >= cap then
                    return out
                end
            end
        end
    end
    return out
end

function ChatArchiveModel.BindBattleTagKey(arc, accountId, battleTag)
    if type(arc) ~= "table" or accountId == nil or type(battleTag) ~= "string" or battleTag == "" then
        return false
    end
    arc.bnKeyCache[tostring(accountId)] = "BN:" .. battleTag
    return true
end

function ChatArchiveModel.ResolveBattleTagKey(arc, accountId)
    if type(arc) ~= "table" or accountId == nil then
        return nil
    end
    return arc.bnKeyCache[tostring(accountId)]
end

function ChatArchiveModel.AppendWhisper(arc, threadKey, entry)
    if type(arc) ~= "table" or type(threadKey) ~= "string" or threadKey == "" or type(entry) ~= "table" then
        return nil
    end
    if entry.censored == true then
        return nil
    end
    local cleanText = StripColorsForStorage(entry.text)
    if cleanText == "" then
        return nil
    end
    local thread = arc.threads[threadKey]
    if not thread then
        thread = {
            key = threadKey,
            displayName = tostring(entry.displayName or entry.sender or threadKey),
            unread = 0,
            lastTs = 0,
            messages = {},
        }
        arc.threads[threadKey] = thread
    end
    TouchOrder(arc.threadOrder, threadKey)
    while #arc.threadOrder > MAX_THREADS do
        local evictKey = table_remove(arc.threadOrder, 1)
        if evictKey and arc.threads[evictKey] then
            local msgs = arc.threads[evictKey].messages or {}
            for i = 1, #msgs do
                arc.totalBytes = math_max(0, (arc.totalBytes or 0) - EstimateEntryBytes(msgs[i]))
            end
            arc.threads[evictKey] = nil
        end
    end

    local ts = math_floor(type(entry.timestamp) == "number" and entry.timestamp or 0)
    local msg = {
        dir = (entry.dir == "OUT") and "OUT" or "IN",
        sender = StripColorsForStorage(entry.sender or thread.displayName),
        text = cleanText,
        timestamp = ts,
        status = entry.status,
    }
    thread.messages[#thread.messages + 1] = msg
    if ts >= (thread.lastTs or 0) then
        thread.lastTs = ts
    end
    if msg.dir == "IN" and entry.markRead ~= true then
        thread.unread = (thread.unread or 0) + 1
    end
    arc.totalBytes = (arc.totalBytes or 0) + EstimateEntryBytes(msg)
    local freed = CompactListIfNeeded(thread.messages, MAX_MSGS_PER_THREAD, false)
    if freed > 0 then
        arc.totalBytes = math_max(0, arc.totalBytes - freed)
    end
    return msg
end

function ChatArchiveModel.MarkThreadRead(arc, threadKey)
    if type(arc) ~= "table" or type(arc.threads[threadKey]) ~= "table" then
        return false
    end
    arc.threads[threadKey].unread = 0
    return true
end

function ChatArchiveModel.TotalUnreadWhispers(arc)
    if type(arc) ~= "table" or type(arc.threads) ~= "table" then
        return 0
    end
    local sum = 0
    for _, th in pairs(arc.threads) do
        sum = sum + (th.unread or 0)
    end
    return sum
end

-- Honest delivery state machine: PENDING -> DELIVERED ONLY on verified echo; timeout/error -> FAILED.
function ChatArchiveModel.RegisterPendingWhisper(arc, targetKey, text, now)
    if type(arc) ~= "table" or type(targetKey) ~= "string" or targetKey == "" or type(text) ~= "string" or text == "" then
        return nil
    end
    local ts = math_floor(type(now) == "number" and now or 0)
    local msg = ChatArchiveModel.AppendWhisper(arc, targetKey, {
        dir = "OUT",
        sender = "나",
        displayName = targetKey,
        text = text,
        timestamp = ts,
        status = "PENDING",
    })
    if not msg then
        return nil
    end
    arc.pending[#arc.pending + 1] = {
        targetKey = targetKey,
        text = msg.text,
        createdAt = ts,
        msg = msg,
    }
    return msg
end

function ChatArchiveModel.ResolveWhisperEcho(arc, targetKey, text, now)
    if type(arc) ~= "table" or type(targetKey) ~= "string" or type(text) ~= "string" then
        return false
    end
    local clean = StripColorsForStorage(text)
    for i = 1, #arc.pending do
        local p = arc.pending[i]
        if p and p.targetKey == targetKey and p.text == clean and p.msg and p.msg.status == "PENDING" then
            p.msg.status = "DELIVERED"
            table_remove(arc.pending, i)
            return true
        end
    end
    -- Echo of a whisper typed directly in default ChatFrame (not originated from Drawer)
    ChatArchiveModel.AppendWhisper(arc, targetKey, {
        dir = "OUT",
        sender = "나",
        displayName = targetKey,
        text = clean,
        timestamp = math_floor(type(now) == "number" and now or 0),
        status = "DELIVERED",
    })
    return true
end

local function EscapeLuaPattern(s)
    return (string_gsub(s, "([%(%)%.%%%+%-%*%?%[%]%^%$])", "%%%1"))
end

function ChatArchiveModel.FailWhisperByError(arc, errMsg, errTemplate)
    if type(arc) ~= "table" or type(errMsg) ~= "string" or errMsg == "" then
        return false
    end
    local tmpl = (type(errTemplate) == "string" and errTemplate ~= "") and errTemplate or "'%s'"
    local escaped = EscapeLuaPattern(tmpl)
    local pat = "^" .. string_gsub(escaped, "%%%%s", "(.-)") .. "$"
    local target = string_match(errMsg, pat)
    if type(target) ~= "string" or target == "" then
        return false
    end
    local matched = false
    for i = #arc.pending, 1, -1 do
        local p = arc.pending[i]
        if p and p.targetKey == target and p.msg and p.msg.status == "PENDING" then
            p.msg.status = "FAILED"
            table_remove(arc.pending, i)
            matched = true
        end
    end
    return matched
end

function ChatArchiveModel.SweepPendingTimeouts(arc, now, timeoutSec)
    if type(arc) ~= "table" then
        return 0
    end
    local ts = math_floor(type(now) == "number" and now or 0)
    local limit = (type(timeoutSec) == "number" and timeoutSec > 0) and timeoutSec or DEFAULT_PENDING_TIMEOUT
    local failed = 0
    for i = #arc.pending, 1, -1 do
        local p = arc.pending[i]
        if p and (ts - (p.createdAt or 0)) >= limit then
            if p.msg and p.msg.status == "PENDING" then
                p.msg.status = "FAILED"
                failed = failed + 1
            end
            table_remove(arc.pending, i)
        end
    end
    return failed
end

-- C_Secrets arg11(lineID) deferred recovery queue (zero fabricated text; deduplicated per lineId).
function ChatArchiveModel.HoldDeferredLine(arc, item)
    if type(arc) ~= "table" or type(item) ~= "table" then
        return false
    end
    if type(item.lineId) ~= "number" or item.lineId <= 0 then
        return false
    end
    local lid = math_floor(item.lineId)
    arc.deferredSeen = arc.deferredSeen or {}
    if arc.deferredSeen[lid] then
        return false
    end
    if #arc.deferred >= MAX_DEFERRED then
        local evicted = table_remove(arc.deferred, 1)
        if evicted and evicted.lineId then
            arc.deferredSeen[evicted.lineId] = nil
        end
    end
    arc.deferredSeen[lid] = true
    arc.deferred[#arc.deferred + 1] = {
        event = tostring(item.event or "CHAT_MSG_WHISPER"),
        lineId = lid,
        arrivedAt = math_floor(type(item.arrivedAt) == "number" and item.arrivedAt or 0),
        attempts = 0,
        firstTry = nil,
    }
    return true
end

function ChatArchiveModel.DrainDeferred(arc, now, resolverFn, isValidFn)
    local released = {}
    if type(arc) ~= "table" or #arc.deferred == 0 or type(resolverFn) ~= "function" then
        return released
    end
    arc.deferredSeen = arc.deferredSeen or {}
    local ts = math_floor(type(now) == "number" and now or 0)
    while #arc.deferred > 0 do
        local head = arc.deferred[1]
        head.attempts = (head.attempts or 0) + 1
        head.firstTry = head.firstTry or ts

        local text, sender, guid, censored = resolverFn(head.lineId)
        if censored == true then
            table_remove(arc.deferred, 1)
            arc.deferredSeen[head.lineId] = nil
        elseif type(text) == "string" and text ~= "" and type(sender) == "string" and sender ~= "" then
            table_remove(arc.deferred, 1)
            arc.deferredSeen[head.lineId] = nil
            released[#released + 1] = {
                event = head.event,
                lineId = head.lineId,
                text = text,
                sender = sender,
                guid = guid,
                timestamp = head.arrivedAt,
            }
        else
            local valid = (type(isValidFn) == "function") and isValidFn(head.lineId) or nil
            local expired = (valid == false)
                or (head.attempts >= DEFERRED_MAX_ATTEMPTS)
                or ((ts - head.firstTry) >= DEFERRED_TIMEOUT_SEC)
            if expired then
                table_remove(arc.deferred, 1)
                arc.deferredSeen[head.lineId] = nil
            else
                -- Preserve FIFO order: wait for head before advancing
                break
            end
        end
    end
    return released
end

-- Enforces 14-day TTL, exact per-channel/per-thread caps, and 160KB total SV byte budget.
function ChatArchiveModel.PruneArchive(arc, now)
    if type(arc) ~= "table" then
        return 0
    end
    local ts = math_floor(type(now) == "number" and now or 0)
    local cutoff = (ts > TTL_SECONDS) and (ts - TTL_SECONDS) or 0
    local removed = 0
    local totalBytes = 0

    for c = #arc.channelOrder, 1, -1 do
        local chName = arc.channelOrder[c]
        local list = arc.channels[chName]
        if type(list) == "table" then
            local kept = {}
            for i = 1, #list do
                local rec = list[i]
                if rec and (cutoff == 0 or (rec.timestamp or 0) >= cutoff) then
                    kept[#kept + 1] = rec
                else
                    removed = removed + 1
                end
            end
            CompactListIfNeeded(kept, MAX_LINES_PER_CHANNEL, true)
            if #kept == 0 then
                arc.channels[chName] = nil
                table_remove(arc.channelOrder, c)
            else
                arc.channels[chName] = kept
                for i = 1, #kept do
                    totalBytes = totalBytes + EstimateEntryBytes(kept[i])
                end
            end
        end
    end

    for t = #arc.threadOrder, 1, -1 do
        local key = arc.threadOrder[t]
        local th = arc.threads[key]
        if type(th) == "table" and type(th.messages) == "table" then
            local kept = {}
            for i = 1, #th.messages do
                local m = th.messages[i]
                if m and (cutoff == 0 or (m.timestamp or 0) >= cutoff) then
                    kept[#kept + 1] = m
                else
                    removed = removed + 1
                end
            end
            CompactListIfNeeded(kept, MAX_MSGS_PER_THREAD, true)
            if #kept == 0 then
                arc.threads[key] = nil
                table_remove(arc.threadOrder, t)
            else
                th.messages = kept
                for i = 1, #kept do
                    totalBytes = totalBytes + EstimateEntryBytes(kept[i])
                end
            end
        end
    end

    -- Enforce total byte budget (160KB) by dropping oldest channel entries first, then oldest threads
    while totalBytes > MAX_TOTAL_BYTES and #arc.channelOrder > 0 do
        local oldestCh = arc.channelOrder[1]
        local list = arc.channels[oldestCh]
        if list and #list > 0 then
            local rec = table_remove(list, 1)
            totalBytes = math_max(0, totalBytes - EstimateEntryBytes(rec))
            removed = removed + 1
            if #list == 0 then
                arc.channels[oldestCh] = nil
                table_remove(arc.channelOrder, 1)
            end
        else
            table_remove(arc.channelOrder, 1)
        end
    end
    while totalBytes > MAX_TOTAL_BYTES and #arc.threadOrder > 0 do
        local oldestKey = arc.threadOrder[1]
        local th = arc.threads[oldestKey]
        if th and th.messages and #th.messages > 0 then
            local m = table_remove(th.messages, 1)
            totalBytes = math_max(0, totalBytes - EstimateEntryBytes(m))
            removed = removed + 1
            if #th.messages == 0 then
                arc.threads[oldestKey] = nil
                table_remove(arc.threadOrder, 1)
            end
        else
            table_remove(arc.threadOrder, 1)
        end
    end

    arc.totalBytes = totalBytes
    return removed
end

-- Returns a clean, bounded SV-serializable snapshot (no pending closures/refs, no deferred runtime handles).
function ChatArchiveModel.ExportSnapshot(arc, now)
    if type(arc) ~= "table" then
        return nil
    end
    ChatArchiveModel.PruneArchive(arc, now)
    return {
        channels = arc.channels,
        channelOrder = arc.channelOrder,
        threads = arc.threads,
        threadOrder = arc.threadOrder,
        totalBytes = arc.totalBytes,
    }
end

local function SanitizeImportedEntries(rawList)
    local out = {}
    if type(rawList) ~= "table" then
        return out
    end
    for i = 1, #rawList do
        local e = rawList[i]
        if type(e) == "table" and type(e.text) == "string" and type(e.sender) == "string" then
            out[#out + 1] = e
        end
    end
    return out
end

function ChatArchiveModel.ImportSnapshot(snap, now)
    local arc = ChatArchiveModel.NewArchive()
    if type(snap) ~= "table" then
        return arc
    end
    if type(snap.channels) == "table" and type(snap.channelOrder) == "table" then
        local inOrder = {}
        for i = 1, #snap.channelOrder do
            local k = snap.channelOrder[i]
            if type(k) == "string" and type(snap.channels[k]) == "table" and not inOrder[k] then
                inOrder[k] = true
                arc.channelOrder[#arc.channelOrder + 1] = k
                arc.channels[k] = SanitizeImportedEntries(snap.channels[k])
            end
        end
        for k, v in pairs(snap.channels) do
            if type(k) == "string" and type(v) == "table" and not inOrder[k] then
                inOrder[k] = true
                arc.channelOrder[#arc.channelOrder + 1] = k
                arc.channels[k] = SanitizeImportedEntries(v)
            end
        end
    end
    if type(snap.threads) == "table" and type(snap.threadOrder) == "table" then
        local inOrder = {}
        for i = 1, #snap.threadOrder do
            local k = snap.threadOrder[i]
            if type(k) == "string" and type(snap.threads[k]) == "table" and not inOrder[k] then
                inOrder[k] = true
                arc.threadOrder[#arc.threadOrder + 1] = k
                local th = snap.threads[k]
                local ts = (type(th.lastTs) == "number" and th.lastTs)
                    or (type(th.lastAt) == "number" and th.lastAt) or 0
                arc.threads[k] = {
                    key = k,
                    displayName = type(th.displayName) == "string" and th.displayName or k,
                    unread = type(th.unread) == "number" and th.unread or 0,
                    lastTs = ts,
                    messages = SanitizeImportedEntries(th.messages),
                }
            end
        end
        for k, v in pairs(snap.threads) do
            if type(k) == "string" and type(v) == "table" and not inOrder[k] then
                inOrder[k] = true
                arc.threadOrder[#arc.threadOrder + 1] = k
                local ts = (type(v.lastTs) == "number" and v.lastTs)
                    or (type(v.lastAt) == "number" and v.lastAt) or 0
                arc.threads[k] = {
                    key = k,
                    displayName = type(v.displayName) == "string" and v.displayName or k,
                    unread = type(v.unread) == "number" and v.unread or 0,
                    lastTs = ts,
                    messages = SanitizeImportedEntries(v.messages),
                }
            end
        end
    end
    ChatArchiveModel.PruneArchive(arc, now)
    return arc
end
