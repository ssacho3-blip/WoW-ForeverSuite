-- Module: Domain/ConsumablesModel.lua
-- Responsibility: Pure Classic/Forever 1.60.1 level/role consumable recommendations & duplicate-eat prevention evaluator.
--                 Zero Fabricated Status: unknown remaining durations never trigger fake expiring alerts.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_find = string.find
local string_lower = string.lower
local table_insert = table.insert
local table_sort = table.sort

local DEFAULT_WARN_SEC = 300 -- 5 minutes before buff expiration

local CLASS_DEFAULT_ROLE = {
    WARRIOR = "melee",
    ROGUE   = "melee",
    HUNTER  = "ranged",
    MAGE    = "caster",
    WARLOCK = "caster",
    PRIEST  = "healer",
    PALADIN = "healer",
    SHAMAN  = "caster",
    DRUID   = "healer",
}

-- Verified Classic / Forever 1.60.1 consumables (Food +25% buff aware, Elixirs, Flasks, Oils/Stones, Potions).
local CATALOG = {
    -- Food (음식)
    { itemID = 13928, name = "오징어 구이", category = "food", minLevel = 35, roles = { melee = true, ranged = true }, buffTokens = { "포만감", "well fed" } },
    { itemID = 13931, name = "밤비늘 수프", category = "food", minLevel = 35, roles = { caster = true, healer = true }, buffTokens = { "포만감", "well fed", "마나 회복" } },
    { itemID = 13935, name = "데친 해비늘 연어", category = "food", minLevel = 45, roles = { tank = true, melee = true, healer = true, caster = true }, buffTokens = { "포만감", "well fed" } },
    { itemID = 12218, name = "괴물 오믈렛", category = "food", minLevel = 35, roles = { tank = true, melee = true }, buffTokens = { "포만감", "well fed" } },
    { itemID = 13851, name = "매콤한 늑대 갈비", category = "food", minLevel = 25, roles = { all = true }, buffTokens = { "포만감", "well fed" } },
    { itemID = 3726,  name = "거대한 곰 스테이크", category = "food", minLevel = 15, roles = { all = true }, buffTokens = { "포만감", "well fed" } },
    { itemID = 2680,  name = "양념 늑대 고기", category = "food", minLevel = 1,  roles = { all = true }, buffTokens = { "포만감", "well fed" } },
    -- Elixir (비약)
    { itemID = 13452, name = "살쾡이의 비약", category = "elixir", minLevel = 46, roles = { melee = true, ranged = true, tank = true }, buffTokens = { "살쾡이", "mongoose" } },
    { itemID = 13454, name = "상급 비전 비약", category = "elixir", minLevel = 47, roles = { caster = true }, buffTokens = { "상급 비전", "greater arcane" } },
    { itemID = 13445, name = "최상급 방어의 비약", category = "elixir", minLevel = 43, roles = { tank = true }, buffTokens = { "최상급 방어", "superior defense" } },
    { itemID = 9206,  name = "거인의 비약", category = "elixir", minLevel = 38, roles = { melee = true, tank = true }, buffTokens = { "거인의 비약", "giants" } },
    { itemID = 8949,  name = "민첩의 비약", category = "elixir", minLevel = 27, roles = { melee = true, ranged = true }, buffTokens = { "민첩", "agility" } },
    { itemID = 9179,  name = "상급 지능의 비약", category = "elixir", minLevel = 37, roles = { caster = true, healer = true }, buffTokens = { "지능", "intellect" } },
    { itemID = 2454,  name = "사자의 힘 비약", category = "elixir", minLevel = 1,  roles = { melee = true, tank = true }, buffTokens = { "사자의 힘", "lion's strength" } },
    -- Flask (영약 · WoW Forever 1.60.1 Tier 1 검증 자연의 영약 274273..274276 포함)
    { itemID = 274273, name = "자연의 정확성 영약", category = "flask", minLevel = 60, roles = { ranged = true, melee = true }, buffTokens = { "자연의 정확성", "natural accuracy", "자연의 영약", "natural flask" } },
    { itemID = 274274, name = "자연의 공격성 영약", category = "flask", minLevel = 60, roles = { melee = true, tank = true }, buffTokens = { "자연의 공격성", "natural aggression", "자연의 영약", "natural flask" } },
    { itemID = 274275, name = "자연의 정밀함 영약", category = "flask", minLevel = 60, roles = { caster = true }, buffTokens = { "자연의 정밀함", "natural precision", "자연의 영약", "natural flask" } },
    { itemID = 274276, name = "자연의 신속함 영약", category = "flask", minLevel = 60, roles = { healer = true, caster = true }, buffTokens = { "자연의 신속함", "natural swiftness", "자연의 영약", "natural flask" } },
    { itemID = 13510, name = "티탄의 영약", category = "flask", minLevel = 50, roles = { tank = true, melee = true, ranged = true }, buffTokens = { "티탄", "titans" } },
    { itemID = 13512, name = "강력한 마력의 영약", category = "flask", minLevel = 50, roles = { caster = true }, buffTokens = { "강력한 마력", "supreme power" } },
    { itemID = 13511, name = "순수한 지혜의 영약", category = "flask", minLevel = 50, roles = { healer = true }, buffTokens = { "순수한 지혜", "distilled wisdom" } },
    -- Weapon Oil / Stone (무기 부여)
    { itemID = 20749, name = "반짝이는 마술사 오일", category = "oil", minLevel = 45, roles = { caster = true }, buffTokens = { "마술사 오일", "wizard oil" } },
    { itemID = 20748, name = "반짝이는 마나 오일", category = "oil", minLevel = 45, roles = { healer = true }, buffTokens = { "마나 오일", "mana oil" } },
    { itemID = 12404, name = "견고한 숫돌", category = "oil", minLevel = 35, roles = { melee = true, tank = true }, buffTokens = { "숫돌", "sharpening" } },
    -- Potion (생존·마나 물약)
    { itemID = 13446, name = "일급 치유 물약", category = "potion", minLevel = 45, roles = { melee = true, ranged = true, tank = true }, buffTokens = {} },
    { itemID = 13444, name = "일급 마나 물약", category = "potion", minLevel = 49, roles = { caster = true, healer = true }, buffTokens = {} },
    { itemID = 3928,  name = "최상급 치유 물약", category = "potion", minLevel = 35, roles = { all = true }, buffTokens = {} },
    { itemID = 1710,  name = "상급 치유 물약", category = "potion", minLevel = 21, roles = { all = true }, buffTokens = {} },
    { itemID = 858,   name = "하급 치유 물약", category = "potion", minLevel = 3,  roles = { all = true }, buffTokens = {} },
    -- Utility (유틸)
    { itemID = 5634,  name = "자유 행동의 물약", category = "utility", minLevel = 20, roles = { all = true }, buffTokens = { "자유 행동", "free action" } },
    { itemID = 13457, name = "상급 화염 보호 물약", category = "utility", minLevel = 48, roles = { all = true }, buffTokens = { "화염 보호", "fire protection" } },
}

local SLOT_CATEGORIES = { "food", "elixir", "flask", "oil", "potion", "utility" }

local ConsumablesModel = {
    CATALOG = CATALOG,
    SLOT_CATEGORIES = SLOT_CATEGORIES,
    DEFAULT_WARN_SEC = DEFAULT_WARN_SEC,
}
ns.Domain.ConsumablesModel = ConsumablesModel

local function MatchesRole(rolesTbl, role)
    if type(rolesTbl) ~= "table" then return false end
    return rolesTbl.all == true or (role ~= nil and rolesTbl[role] == true)
end

-- Returns up to 6 best consumables (1 per category) appropriate for (playerClass, playerLevel, specRole).
function ConsumablesModel.GetRecommendedConsumables(playerClass, playerLevel, specRole, bagCounts)
    local lv = (type(playerLevel) == "number" and playerLevel == playerLevel and playerLevel > 0) and math_floor(playerLevel) or 60
    local role = (type(specRole) == "string" and specRole ~= "") and specRole or (CLASS_DEFAULT_ROLE[playerClass] or "melee")
    local bags = type(bagCounts) == "table" and bagCounts or nil

    local out = {}
    for _, cat in ipairs(SLOT_CATEGORIES) do
        local best = nil
        local bestOwned = false
        for _, item in ipairs(CATALOG) do
            if item.category == cat and item.minLevel <= lv and MatchesRole(item.roles, role) then
                local owned = bags and ((bags[item.itemID] or 0) > 0) or false
                if not best then
                    best = item
                    bestOwned = owned
                elseif owned and not bestOwned then
                    best = item
                    bestOwned = true
                elseif owned == bestOwned and item.minLevel > best.minLevel then
                    best = item
                end
            end
        end
        if best then
            table_insert(out, best)
        end
    end
    return out
end

local function MatchActiveBuff(item, activeBuffs)
    if type(item.buffTokens) ~= "table" or #item.buffTokens == 0 or type(activeBuffs) ~= "table" then
        return false, nil
    end
    for _, b in ipairs(activeBuffs) do
        if type(b) == "table" and type(b.name) == "string" and b.name ~= "" then
            local lname = string_lower(b.name)
            for _, tok in ipairs(item.buffTokens) do
                if string_find(lname, string_lower(tok), 1, true) then
                    local rem = (type(b.remainingSec) == "number" and b.remainingSec == b.remainingSec and b.remainingSec >= 0)
                        and math_floor(b.remainingSec) or nil
                    return true, rem
                end
            end
        end
    end
    return false, nil
end

-- Evaluates slot states to prevent accidental duplicate consumption:
--   ACTIVE_LOCKED: buff active with > warnThresholdSec remaining (dimmed + green checkmark)
--   EXPIRING:      buff active with <= warnThresholdSec remaining (re-enabled alert)
--   READY:         owned in bags and buff not active (clickable)
--   MISSING:       not in bags
function ConsumablesModel.EvaluateBarSlots(recs, bagCounts, activeBuffs, warnThresholdSec, aurasReadable)
    local warnSec = (type(warnThresholdSec) == "number" and warnThresholdSec > 0) and math_floor(warnThresholdSec) or DEFAULT_WARN_SEC
    local bags = type(bagCounts) == "table" and bagCounts or {}
    local readable = (aurasReadable ~= false)
    local out = {}

    for _, item in ipairs(recs or {}) do
        if type(item) == "table" and type(item.itemID) == "number" then
            local count = (type(bags[item.itemID]) == "number" and bags[item.itemID] > 0) and math_floor(bags[item.itemID]) or 0
            local active, rem = MatchActiveBuff(item, activeBuffs)
            local state
            local clickAllowed
            if active then
                if rem ~= nil and rem <= warnSec then
                    state = "EXPIRING"
                    clickAllowed = (count > 0)
                else
                    state = "ACTIVE_LOCKED"
                    clickAllowed = false
                end
            elseif (not readable) and count > 0 and type(item.buffTokens) == "table" and #item.buffTokens > 0 then
                -- Fail-Closed duplicate-eat guard: when player buffs are Secret/unreadable, lock consumable click!
                state = "UNVERIFIED_LOCKED"
                clickAllowed = false
            elseif count > 0 then
                state = "READY"
                clickAllowed = true
            else
                state = "MISSING"
                clickAllowed = false
            end
            table_insert(out, {
                item = item,
                count = count,
                active = active,
                remainingSec = rem,
                state = state,
                clickAllowed = clickAllowed,
            })
        end
    end

    return out
end
