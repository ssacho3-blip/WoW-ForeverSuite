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

-- Known long-duration/passive buff patterns excluded when combat duration is Secret (C_Secrets).
local LONG_BUFF_NAME_PATTERNS = {
    "신의 권능: 인내", "인내의 기원", "내면의 열정", "천상의 정신", "정신의 기원", "어둠의 보호", "어둠의 형상",
    "신비한 지능", "신비한 총명함", "마법사 갑옷", "얼음 갑옷", "냉기 갑옷", "마력 증폭", "마법 감쇠",
    "야생의 징표", "야생의 선물", "가시", "악마의 갑옷", "악마의 피부",
    "힘의 축복", "지혜의 축복", "왕의 축복", "구원의 축복", "성역의 축복", "빛의 축복",
    "기원의 오라", "응보의 오라", "집중의 오라", "성전사의 오라", "저항의 오라",
    "번개 보호막", "물 보호막", "포만감", "충분한 휴식", "야호!", "영약", "비약",
    "power word: fortitude", "prayer of fortitude", "inner fire", "divine spirit", "shadow protection", "shadowform",
    "arcane intellect", "arcane brilliance", "mark of the wild", "gift of the wild", "thorns",
    "blessing of", "greater blessing of", "well fed", "well rested", "flask of", "elixir of",
}

function CombatHudModel.IsLikelyLongBuff(spellId, auraName)
    if type(auraName) == "string" and auraName ~= "" then
        local low = string.lower(auraName)
        for i = 1, #LONG_BUFF_NAME_PATTERNS do
            if string.find(low, LONG_BUFF_NAME_PATTERNS[i], 1, true) ~= nil then
                return true
            end
        end
    end
    return false
end

-- Filters & sorts short-duration helpful buffs expiring within maxRemSec (default 30s).
-- Optional 5th arg `opts`: { allowSecretDuration = bool, knownShortIds = map, knownLongIds = map }
-- so WoW 12.1 combat Secret-duration short buffs stay visible via native C_DurationUtil binding.
function CombatHudModel.FilterShortBuffs(auras, now, maxRemSec, limit, opts)
    local out = {}
    if type(auras) ~= "table" then
        return out
    end
    local hasNow = (type(now) == "number" and now == now)
    local capSec = (type(maxRemSec) == "number" and maxRemSec > 0) and maxRemSec or 30
    local maxRows = (type(limit) == "number" and limit > 0) and limit or 5
    local allowSecret = (type(opts) == "table" and opts.allowSecretDuration == true)
    local knownShort = (type(opts) == "table" and type(opts.knownShortIds) == "table") and opts.knownShortIds or nil
    local knownLong = (type(opts) == "table" and type(opts.knownLongIds) == "table") and opts.knownLongIds or nil

    if (not hasNow) and (not allowSecret) then
        return out
    end

    for _, a in ipairs(auras) do
        if type(a) == "table" then
            if hasNow and a.durationSecret ~= true
                and type(a.name) == "string" and a.name ~= ""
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
                        durationSecret = false,
                    })
                end
            elseif allowSecret and a.durationSecret == true and a.auraInstanceID ~= nil then
                local instId = a.auraInstanceID
                local isKnownLong = (knownLong and knownLong[instId] == true) or false
                local cachedShort = knownShort and knownShort[instId] or nil
                local resolvedName = (type(a.name) == "string" and a.name ~= "") and a.name
                    or (cachedShort and type(cachedShort.name) == "string" and cachedShort.name ~= "" and cachedShort.name)
                    or nil
                if not isKnownLong then
                    local include = false
                    if cachedShort ~= nil then
                        include = true
                    elseif a.hasDuration == true and not CombatHudModel.IsLikelyLongBuff(a.spellId, resolvedName) then
                        include = true
                    end
                    if include then
                        table_insert(out, {
                            name = resolvedName or (a.spellId and ("버프 #" .. tostring(a.spellId)) or "단기 버프"),
                            spellId = a.spellId,
                            auraInstanceID = instId,
                            remaining = nil,
                            duration = cachedShort and cachedShort.duration or nil,
                            urgent = false,
                            durationSecret = true,
                        })
                    end
                end
            end
        end
    end
    table_sort(out, function(x, y)
        local xr = (type(x.remaining) == "number") and x.remaining or 1e9
        local yr = (type(y.remaining) == "number") and y.remaining or 1e9
        if xr ~= yr then return xr < yr end
        return tostring(x.name or "") < tostring(y.name or "")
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
