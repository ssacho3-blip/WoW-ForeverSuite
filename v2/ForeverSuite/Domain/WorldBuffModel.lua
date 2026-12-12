-- Module: Domain/WorldBuffModel.lua
-- Responsibility: Pure Classic / WoW Forever World Buff drop detection & cooldown timer model
--                 (Onyxia 6h, Nefarian 8h, Warchief's Blessing 3h, Spirit of Zandalar).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, Zero Fabricated Status).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local table_concat = table.concat

local WorldBuffModel = {}
ns.Domain.WorldBuffModel = WorldBuffModel

WorldBuffModel.BUFFS = {
    {
        id = "onyxia",
        label = "오닉시아",
        shortLabel = "오닉",
        cooldownSec = 21600, -- 6 hours
        patterns = { "오닉시아", "용살자", "onyxia", "dragonslayer", "스톰윈드의 백성들이여", "오그리마의 주민들이여" },
    },
    {
        id = "nefarian",
        label = "네파리안",
        shortLabel = "네파",
        cooldownSec = 28800, -- 8 hours
        patterns = { "네파리안", "검은날개", "nefarian", "blackwing" },
    },
    {
        id = "warchief",
        label = "대족장의 축복",
        shortLabel = "대족장",
        cooldownSec = 10800, -- 3 hours
        patterns = { "대족장의 축복", "렌드 블랙핸드", "warchief", "rend blackhand" },
    },
    {
        id = "zandalar",
        label = "잔달라 영혼",
        shortLabel = "잔달라",
        cooldownSec = 0, -- No fixed server cooldown
        patterns = { "잔달라", "학카르", "zandalar", "hakkar" },
    },
}

local BUFF_BY_ID = {}
for _, b in ipairs(WorldBuffModel.BUFFS) do
    BUFF_BY_ID[b.id] = b
end

function WorldBuffModel.MatchBossYell(msg, speaker)
    if type(msg) ~= "string" or msg == "" then
        return nil
    end
    local hay = string_lower(msg .. " " .. tostring(speaker or ""))
    for _, b in ipairs(WorldBuffModel.BUFFS) do
        for _, pat in ipairs(b.patterns) do
            if string_find(hay, string_lower(pat), 1, true) then
                return b
            end
        end
    end
    return nil
end

function WorldBuffModel.RecordDrop(store, buffId, nowSec, faction, speaker)
    if type(store) ~= "table" or type(buffId) ~= "string" or not BUFF_BY_ID[buffId] then
        return false
    end
    if type(nowSec) ~= "number" or nowSec ~= nowSec or nowSec <= 0 then
        return false
    end
    store[buffId] = {
        id = buffId,
        lastDropAt = math_floor(nowSec),
        faction = (type(faction) == "string" and faction ~= "") and faction or nil,
        speaker = (type(speaker) == "string" and speaker ~= "") and speaker or nil,
    }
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
function WorldBuffModel.GetCooldownStates(store, nowSec)
    local out = {}
    local validNow = (type(nowSec) == "number" and nowSec == nowSec and nowSec > 0) and math_floor(nowSec) or nil
    for _, b in ipairs(WorldBuffModel.BUFFS) do
        local rec = (type(store) == "table" and type(store[b.id]) == "table") and store[b.id] or nil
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
            if st.ready == true then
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
