-- Module: Domain/ChatFilterModel.lua
-- Responsibility: Pure Soft Quarantine spam defense (Known-Contact whitelist, lineId/fallback multi-frame memoization,
--                 20-line sliding duplicate throttle, 1-click restore with re-entry prevention).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero time() calls).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local tostring = tostring
local math_floor = math.floor
local string_byte = string.byte
local string_find = string.find
local string_gmatch = string.gmatch
local string_gsub = string.gsub
local string_lower = string.lower
local table_remove = table.remove

local MAX_QUARANTINE = 100
local MAX_DEDUP_WINDOW = 20
local MAX_MEMO_KEYS = 64

local PUBLIC_THROTTLE_EVENTS = {
    CHAT_MSG_CHANNEL = true,
    CHAT_MSG_YELL = true,
    CHAT_MSG_SAY = true,
}

local MAX_NOT_SPAM = 200

local ChatFilterModel = {
    MAX_QUARANTINE = MAX_QUARANTINE,
    MAX_DEDUP_WINDOW = MAX_DEDUP_WINDOW,
    MAX_NOT_SPAM = MAX_NOT_SPAM,
}
ns.Domain.ChatFilterModel = ChatFilterModel

local function AddNotSpamBounded(state, sender)
    if type(state) ~= "table" or type(sender) ~= "string" or sender == "" then
        return false
    end
    if type(state.notSpam) ~= "table" then state.notSpam = {} end
    if type(state.notSpamOrder) ~= "table" then state.notSpamOrder = {} end
    if not state.notSpam[sender] then
        state.notSpam[sender] = true
        state.notSpamOrder[#state.notSpamOrder + 1] = sender
        while #state.notSpamOrder > MAX_NOT_SPAM do
            local evicted = table_remove(state.notSpamOrder, 1)
            if evicted ~= nil then
                state.notSpam[evicted] = nil
            end
        end
    end
    return true
end

function ChatFilterModel.NewState()
    return {
        quarantine = {},
        nextId = 1,
        notSpam = {},
        notSpamOrder = {},
        recentLines = {},
        recentGuids = {},
        memo = {},
        memoOrder = {},
    }
end

function ChatFilterModel.ParseFilterWords(rawCsv)
    local out = {}
    if type(rawCsv) ~= "string" or rawCsv == "" then
        return out
    end
    for tok in string_gmatch(rawCsv, "[^,\n]+") do
        local trimmed = string_gsub(tok, "^%s*(.-)%s*$", "%1")
        if trimmed ~= "" then
            out[#out + 1] = string_lower(trimmed)
        end
    end
    return out
end

function ChatFilterModel.NormalizeForDedup(raw)
    if type(raw) ~= "string" or raw == "" then
        return ""
    end
    local s = string_gsub(raw, "|c%x%x%x%x%x%x%x%x", "")
    s = string_gsub(s, "|cn[^:]+:", "")
    s = string_gsub(s, "|T.-|t", "")
    s = string_gsub(s, "|r", "")
    s = string_gsub(s, "|H[^|]*|h([^|]*)|h", "%1")
    s = string_lower(s)
    s = string_gsub(s, "[@,%.%/\\=%s]+", "")
    return s
end

local function SimpleHash(str)
    local h = 5381
    for i = 1, #str do
        h = (h * 33 + string_byte(str, i)) % 2147483647
    end
    return h
end

local function BuildMemoKey(info)
    if type(info.lineId) == "number" and info.lineId > 0 then
        return "L:" .. tostring(math_floor(info.lineId))
    end
    local ev = tostring(info.event or "")
    local snd = tostring(info.sender or "")
    local txt = tostring(info.text or "")
    local tick = math_floor(type(info.now) == "number" and info.now or 0)
    return "F:" .. ev .. ":" .. snd .. ":" .. tostring(SimpleHash(txt)) .. ":" .. tostring(tick)
end

local function StoreMemo(state, key, decision)
    if state.memo[key] == nil then
        state.memoOrder[#state.memoOrder + 1] = key
        if #state.memoOrder > MAX_MEMO_KEYS then
            local oldest = table_remove(state.memoOrder, 1)
            if oldest then
                state.memo[oldest] = nil
            end
        end
    end
    state.memo[key] = decision
end

local function MatchFilterWord(text, filterWords)
    if type(filterWords) ~= "table" or #filterWords == 0 or type(text) ~= "string" or text == "" then
        return nil
    end
    local lower = string_lower(text)
    for i = 1, #filterWords do
        local w = filterWords[i]
        if type(w) == "string" and w ~= "" and string_find(lower, w, 1, true) then
            return w
        end
    end
    return nil
end

local function CheckAndPushDedup(state, guid, normText)
    if type(guid) ~= "string" or guid == "" or normText == "" then
        return false
    end
    for i = 1, #state.recentLines do
        if state.recentLines[i] == normText and state.recentGuids[i] == guid then
            return true
        end
    end
    if #state.recentLines >= MAX_DEDUP_WINDOW then
        table_remove(state.recentLines, 1)
        table_remove(state.recentGuids, 1)
    end
    state.recentLines[#state.recentLines + 1] = normText
    state.recentGuids[#state.recentGuids + 1] = guid
    return false
end

local function RecordQuarantine(state, info, reason, matchedWord)
    local id = state.nextId
    state.nextId = id + 1
    local rec = {
        id = id,
        event = tostring(info.event or ""),
        sender = tostring(info.sender or ""),
        guid = type(info.guid) == "string" and info.guid or "",
        text = tostring(info.text or ""),
        reason = reason,
        matchedWord = matchedWord,
        timestamp = math_floor(type(info.now) == "number" and info.now or 0),
    }
    state.quarantine[#state.quarantine + 1] = rec
    if #state.quarantine > MAX_QUARANTINE then
        table_remove(state.quarantine, 1)
    end
    return rec
end

-- Evaluates an incoming non-secret chat message with multi-frame memoization.
-- Returns { action = "ALLOW"|"QUARANTINE", reason = "...", quarantineId = number|nil }.
function ChatFilterModel.EvaluateMessage(state, info, filterWords)
    if type(state) ~= "table" or type(info) ~= "table" then
        return { action = "ALLOW", reason = "INVALID_INPUT" }
    end
    local memoKey = BuildMemoKey(info)
    local cached = state.memo[memoKey]
    if cached ~= nil then
        return cached
    end

    local sender = type(info.sender) == "string" and info.sender or ""
    if info.isFriendly == true or (sender ~= "" and state.notSpam[sender] == true) then
        local dec = { action = "ALLOW", reason = "KNOWN_CONTACT" }
        StoreMemo(state, memoKey, dec)
        return dec
    end

    local text = type(info.text) == "string" and info.text or ""
    local matchedWord = MatchFilterWord(text, filterWords)
    if matchedWord then
        local rec = RecordQuarantine(state, info, "KEYWORD", matchedWord)
        local dec = { action = "QUARANTINE", reason = "KEYWORD", matchedWord = matchedWord, quarantineId = rec.id }
        StoreMemo(state, memoKey, dec)
        return dec
    end

    if PUBLIC_THROTTLE_EVENTS[info.event] then
        local norm = ChatFilterModel.NormalizeForDedup(text)
        if CheckAndPushDedup(state, info.guid, norm) then
            local rec = RecordQuarantine(state, info, "DUPLICATE_THROTTLE", nil)
            local dec = { action = "QUARANTINE", reason = "DUPLICATE_THROTTLE", quarantineId = rec.id }
            StoreMemo(state, memoKey, dec)
            return dec
        end
    end

    local dec = { action = "ALLOW", reason = "CLEAN" }
    StoreMemo(state, memoKey, dec)
    return dec
end

-- Restores a quarantined entry in 1 click, whitelisting the sender against future false positives.
function ChatFilterModel.RestoreQuarantined(state, id)
    if type(state) ~= "table" or type(id) ~= "number" then
        return nil
    end
    for i = 1, #state.quarantine do
        local rec = state.quarantine[i]
        if rec and rec.id == id then
            table_remove(state.quarantine, i)
            if type(rec.sender) == "string" and rec.sender ~= "" then
                AddNotSpamBounded(state, rec.sender)
            end
            return rec
        end
    end
    return nil
end

function ChatFilterModel.MarkKnownSender(state, sender)
    return AddNotSpamBounded(state, sender)
end

function ChatFilterModel.QuarantineCount(state)
    return (type(state) == "table" and type(state.quarantine) == "table") and #state.quarantine or 0
end
