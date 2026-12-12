-- Module: Domain/WorldBuffModel.lua
-- Responsibility: Pure Classic / WoW Forever World Buff drop detection & cooldown timer model
--                 (Nefarian 8h, Onyxia 6h, Warchief's Blessing 3h, Spirit of Zandalar).
--                 Realm+Faction scoped storage; official herald speaker & canonical phrase matching.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, Zero Fabricated Status).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local table_concat = table.concat

local WorldBuffModel = {}
ns.Domain.WorldBuffModel = WorldBuffModel

-- Ordered deterministically: Nefarian checked BEFORE Onyxia because both confer Rallying Cry of the Dragonslayer.
WorldBuffModel.BUFFS = {
    {
        id = "nefarian",
        label = "네파리안",
        shortLabel = "네파",
        cooldownSec = 28800, -- 8 hours
        speakers = { "아프라시아비", "사울팽", "afrasiabi", "saurfang", "볼바르" },
        patterns = { "네파리안의 머리", "네파리안이 쓰러졌다", "네파리안", "검은날개의 군주", "lord of blackrock", "nefarian is slain", "nefarian" },
    },
    {
        id = "onyxia",
        label = "오닉시아",
        shortLabel = "오닉",
        cooldownSec = 21600, -- 6 hours
        speakers = { "매팅리", "룬탁", "볼바르", "mattingly", "runthak", "bolvar" },
        patterns = { "오닉시아의 머리", "오닉시아가 쓰러졌다", "오닉시아", "스톰윈드의 백성들이여", "오그리마의 주민들이여", "brood mother", "onyxia is slain", "onyxia" },
    },
    {
        id = "warchief",
        label = "대족장의 축복",
        shortLabel = "대족장",
        cooldownSec = 10800, -- 3 hours
        speakers = { "스랄", "전령", "thrall", "herald of thrall" },
        patterns = { "대족장의 축복", "렌드 블랙핸드", "warchief's blessing", "rend blackhand", "false warchief" },
    },
    {
        id = "zandalar",
        label = "잔달라 영혼",
        shortLabel = "잔달라",
        cooldownSec = 0, -- No fixed server cooldown
        speakers = { "몰소르", "molthor" },
        patterns = { "잔달라의 영혼", "잔달라", "학카르의 심장", "spirit of zandalar", "heart of hakkar" },
    },
}

local BUFF_BY_ID = {}
for _, b in ipairs(WorldBuffModel.BUFFS) do
    BUFF_BY_ID[b.id] = b
end

function WorldBuffModel.MakeScopeKey(realm, faction)
    local r = (type(realm) == "string" and realm ~= "") and realm or "ForeverKR"
    local f = (type(faction) == "string" and faction ~= "") and faction or "Neutral"
    return r .. ":" .. f
end

local function MatchesAnyToken(hay, list)
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if string_find(hay, string_lower(list[i]), 1, true) then
            return true
        end
    end
    return false
end

-- Matches official city herald speaker + buff phrase (prevents random open-world NPC false positives).
function WorldBuffModel.MatchBossYell(msg, speaker)
    if type(msg) ~= "string" or msg == "" then
        return nil
    end
    local lmsg = string_lower(msg)
    local lspk = (type(speaker) == "string" and speaker ~= "") and string_lower(speaker) or ""
    for i = 1, #WorldBuffModel.BUFFS do
        local b = WorldBuffModel.BUFFS[i]
        local speakerOk = (lspk ~= "") and MatchesAnyToken(lspk, b.speakers)
        local msgOk = MatchesAnyToken(lmsg, b.patterns)
        if speakerOk and msgOk then
            return b
        end
    end
    return nil
end

-- Immutable-safe scoped drop recorder: writes under store[scopeKey][buffId] (realm+faction isolated).
-- If scopeKey is omitted, writes directly to store[buffId] for unit-test backward compatibility.
function WorldBuffModel.RecordDrop(store, buffId, nowSec, faction, speaker, scopeKey)
    if type(store) ~= "table" or type(buffId) ~= "string" or not BUFF_BY_ID[buffId] then
        return false
    end
    if type(nowSec) ~= "number" or nowSec ~= nowSec or nowSec <= 0 then
        return false
    end
    local entry = {
        id = buffId,
        lastDropAt = math_floor(nowSec),
        faction = (type(faction) == "string" and faction ~= "") and faction or nil,
        speaker = (type(speaker) == "string" and speaker ~= "") and speaker or nil,
    }
    if type(scopeKey) == "string" and scopeKey ~= "" then
        local prevBucket = type(store[scopeKey]) == "table" and store[scopeKey] or {}
        local nextBucket = {}
        for k, v in pairs(prevBucket) do nextBucket[k] = v end
        nextBucket[buffId] = entry
        store[scopeKey] = nextBucket
    else
        store[buffId] = entry
    end
    return true
end

function WorldBuffModel.FormatRemaining(sec)
    if type(sec) ~= "number" or sec ~= sec or sec < 0 then
        return "-"
    end
    local s = math_floor(sec)
    if s <= 0 then
        return "드랍 가능"
    end
    local h = math_floor(s / 3600)
    local m = math_floor((s % 3600) / 60)
    if h > 0 then
        return tostring(h) .. "시간 " .. tostring(m) .. "분"
    end
    return tostring(m) .. "분"
end

-- Zero Fabricated Status: unobserved buffs keep lastDropAt=nil, remainingSec=nil, ready=nil.
function WorldBuffModel.GetCooldownStates(store, nowSec, scopeKey)
    local out = {}
    local validNow = (type(nowSec) == "number" and nowSec == nowSec and nowSec > 0) and math_floor(nowSec) or nil
    local bucket = store
    if type(scopeKey) == "string" and scopeKey ~= "" and type(store) == "table" then
        bucket = (type(store[scopeKey]) == "table") and store[scopeKey] or {}
    end
    for i = 1, #WorldBuffModel.BUFFS do
        local b = WorldBuffModel.BUFFS[i]
        local rec = (type(bucket) == "table" and type(bucket[b.id]) == "table") and bucket[b.id] or nil
        local lastAt = (rec and type(rec.lastDropAt) == "number" and rec.lastDropAt > 0) and math_floor(rec.lastDropAt) or nil
        local rem = nil
        local ready = nil
        if lastAt and validNow and validNow >= lastAt then
            if b.cooldownSec <= 0 then
                rem = 0
                ready = true
            else
                local elapsed = validNow - lastAt
                if elapsed >= b.cooldownSec then
                    rem = 0
                    ready = true
                else
                    rem = b.cooldownSec - elapsed
                    ready = false
                end
            end
        end
        out[#out + 1] = {
            id = b.id,
            label = b.label,
            shortLabel = b.shortLabel,
            cooldownSec = b.cooldownSec,
            lastDropAt = lastAt,
            remainingSec = rem,
            ready = ready,
            faction = rec and rec.faction or nil,
        }
    end
    return out
end

function WorldBuffModel.FormatSummaryLine(states)
    if type(states) ~= "table" or #states == 0 then
        return "월드버프 관측 기록 없음"
    end
    local parts = {}
    for _, st in ipairs(states) do
        if type(st.lastDropAt) == "number" then
            if st.cooldownSec == 0 then
                parts[#parts + 1] = tostring(st.shortLabel) .. " 관측됨"
            elseif st.ready == true then
                parts[#parts + 1] = tostring(st.shortLabel) .. " 가능"
            elseif type(st.remainingSec) == "number" then
                parts[#parts + 1] = tostring(st.shortLabel) .. " " .. WorldBuffModel.FormatRemaining(st.remainingSec)
            end
        end
    end
    if #parts == 0 then
        return "월드버프 관측 기록 없음"
    end
    return "월드버프: " .. table_concat(parts, " · ")
end
