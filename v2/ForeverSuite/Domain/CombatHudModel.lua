-- Module: Domain/CombatHudModel.lua
-- Responsibility: Pure KPI-10 Combat HUD evaluators (Combo Points, Target Range brackets, Short Buff expiry sort,
--                 and On-Screen Clock formatter).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local math_floor = math.floor
local string_format = string.format
local table_insert = table.insert
local table_sort = table.sort

local CombatHudModel = {}
ns.Domain.CombatHudModel = CombatHudModel

-- Evaluates combo points into bounded pip state table ({ active, count, max, isFull }).
function CombatHudModel.EvaluateComboPoints(points, maxPoints)
    if type(points) ~= "number" or points ~= points or points <= 0 then
        return { active = false, count = 0, max = 5, isFull = false }
    end
    local maxP = (type(maxPoints) == "number" and maxPoints >= 1 and maxPoints <= 10) and math_floor(maxPoints) or 5
    local cnt = math_floor(points)
    if cnt > maxP then cnt = maxP end
    return {
        active = cnt > 0,
        count = cnt,
        max = maxP,
        isFull = cnt >= maxP,
    }
end

-- Classifies target interaction range flags (CheckInteractDistance 3=Duel~10y, 2=Trade~11y, 1=Inspect~28y, 4=Follow~28y).
-- Returns nil when target does not exist or all flags are unreadable.
function CombatHudModel.ClassifyTargetRange(hasTarget, inDuel10, inTrade11, inInspect28, inFollow28)
    if hasTarget ~= true then
        return nil
    end
    if inDuel10 == true then
        return { label = "근접 (≤10m)", tone = "SUCCESS", close = true }
    end
    if inTrade11 == true then
        return { label = "근거리 (≤11m)", tone = "SUCCESS", close = true }
    end
    if inInspect28 == true or inFollow28 == true then
        return { label = "중거리 (12~28m)", tone = "GOLD", close = false }
    end
    -- B1: Only assert >28m when at least one 28m check explicitly returned false (Zero Fabricated Status)
    if inInspect28 == false or inFollow28 == false then
        return { label = "원거리 (>28m)", tone = "WARN", close = false }
    end
    return nil
end

-- Filters & sorts short-duration helpful buffs expiring within maxRemSec (default 30s).
function CombatHudModel.FilterShortBuffs(auras, now, maxRemSec, limit)
    local out = {}
    if type(auras) ~= "table" or type(now) ~= "number" or now ~= now then
        return out
    end
    local capSec = (type(maxRemSec) == "number" and maxRemSec > 0) and maxRemSec or 30
    local maxRows = (type(limit) == "number" and limit > 0) and limit or 5
    for _, a in ipairs(auras) do
        if type(a) == "table" and type(a.name) == "string" and a.name ~= ""
            and type(a.expirationTime) == "number" and a.expirationTime > now
            and type(a.duration) == "number" and a.duration > 0
        then
            local rem = a.expirationTime - now
            if rem > 0 and rem <= capSec then
                table_insert(out, {
                    name = a.name,
                    spellId = a.spellId,
                    auraInstanceID = a.auraInstanceID,
                    remaining = rem,
                    duration = a.duration,
                    urgent = (rem <= 5),
                })
            end
        end
    end
    table_sort(out, function(x, y)
        if x.remaining ~= y.remaining then return x.remaining < y.remaining end
        return x.name < y.name
    end)
    while #out > maxRows do
        out[#out] = nil
    end
    return out
end

function CombatHudModel.FormatClockText(localH, localM, srvH, srvM)
    local locTxt = (type(localH) == "number" and type(localM) == "number")
        and string_format("%02d:%02d", math_floor(localH), math_floor(localM))
        or "-:-"
    if type(srvH) == "number" and type(srvM) == "number" then
        return "로컬 " .. locTxt .. " · 서버 " .. string_format("%02d:%02d", math_floor(srvH), math_floor(srvM))
    end
    return "시각 " .. locTxt
end

-- v6.17.0 (F5): Fixed 3-Schema Declarative Proc Tracker (ZERO arbitrary Lua scripts / anti-WeakAuras bloat)
CombatHudModel.ALLOWED_PROC_KINDS = {
    aura = true,
    weapon_enchant = true,
    spell_proc = true,
}

local FORBIDDEN_SCRIPT_KEYS = { "script", "code", "fn", "func", "eval", "customTrigger", "loadstring" }

function CombatHudModel.ValidateFixedProcRule(rule)
    if type(rule) ~= "table" then
        return false, "INVALID_RULE"
    end
    for i = 1, #FORBIDDEN_SCRIPT_KEYS do
        if rule[FORBIDDEN_SCRIPT_KEYS[i]] ~= nil then
            return false, "FORBIDDEN_SCRIPT_FIELD"
        end
    end
    local kind = rule.kind
    if type(kind) ~= "string" or CombatHudModel.ALLOWED_PROC_KINDS[kind] ~= true then
        return false, "UNSUPPORTED_KIND"
    end
    local label = (type(rule.label) == "string" and rule.label ~= "") and rule.label or nil
    local desc = (type(rule.desc) == "string") and rule.desc or ""
    if kind == "weapon_enchant" then
        local slot = rule.slot
        if slot ~= 16 and slot ~= 17 then
            return false, "INVALID_WEAPON_SLOT"
        end
        return true, {
            id = tostring(rule.id or ("we:" .. tostring(slot))),
            kind = kind,
            slot = slot,
            label = label or (slot == 16 and "주무기 부여 활성" or "보조무기 부여 활성"),
            desc = desc,
            icon = rule.icon,
        }
    end
    -- aura or spell_proc
    local sid = (type(rule.spellId) == "number" and rule.spellId > 0) and math_floor(rule.spellId) or nil
    local aName = (type(rule.auraName) == "string" and rule.auraName ~= "") and rule.auraName or nil
    if (not sid) and (not aName) then
        return false, "MISSING_AURA_KEY"
    end
    return true, {
        id = tostring(rule.id or (kind .. ":" .. tostring(sid or aName))),
        kind = kind,
        spellId = sid,
        auraName = aName,
        label = label or (aName or ("발동 #" .. tostring(sid))) .. " 발동!",
        desc = desc,
        icon = rule.icon,
    }
end

function CombatHudModel.EvaluateFixedProcRules(rules, playerAuras, weaponEnchants)
    if type(rules) ~= "table" or #rules == 0 then
        return nil
    end
    local auras = type(playerAuras) == "table" and playerAuras or {}
    local ench = type(weaponEnchants) == "table" and weaponEnchants or {}

    for i = 1, #rules do
        local ok, r = CombatHudModel.ValidateFixedProcRule(rules[i])
        if ok and r then
            if r.kind == "weapon_enchant" then
                local slotInfo = ench[r.slot]
                if type(slotInfo) == "table" and slotInfo.active == true then
                    return {
                        id = r.id,
                        kind = r.kind,
                        name = r.label,
                        desc = r.desc,
                        icon = r.icon,
                    }
                end
            else
                local targetLow = r.auraName and string.lower(r.auraName) or nil
                for j = 1, #auras do
                    local a = auras[j]
                    if type(a) == "table" then
                        local hitId = (r.spellId ~= nil and type(a.spellId) == "number" and a.spellId == r.spellId)
                        local hitName = (targetLow ~= nil and type(a.name) == "string" and string.lower(a.name) == targetLow)
                        if hitId or hitName then
                            return {
                                id = r.id,
                                kind = r.kind,
                                spellId = a.spellId,
                                name = r.label,
                                desc = r.desc,
                                icon = r.icon or a.icon,
                            }
                        end
                    end
                end
            end
        end
    end
    return nil
end
