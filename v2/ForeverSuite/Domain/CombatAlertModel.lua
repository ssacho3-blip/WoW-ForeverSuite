-- Module: Domain/CombatAlertModel.lua
-- Responsibility: Pure 9-class out-of-combat buff reminder rules (including group buffs & known-enchant gates) and Secret-safe low-HP evaluator.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs

local CLASS_BUFF_SPELLS = {
    MAGE = {
        name = "신비한 지능",
        spells = { 1459, 1460, 1461, 10156, 10157, 23028 },
        secondaryName = "마법사 갑옷",
        secondarySpells = { 168, 7300, 7301, 7302, 7320, 10219, 10220, 6117, 22782, 22783 },
    },
    PRIEST = {
        name = "신의 권능: 인내",
        spells = { 1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564 },
        secondaryName = "내면의 열정",
        secondarySpells = { 588, 7128, 602, 1006, 10951, 10952 },
    },
    DRUID = {
        name = "야생의 징표",
        spells = { 1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850 },
        secondaryName = "가시",
        secondarySpells = { 467, 782, 1075, 8914, 9756, 9910 },
    },
    WARLOCK = { name = "악마의 갑옷", spells = { 687, 696, 706, 1086, 11733, 11734, 11735 } },
    PALADIN = {
        name = "축복",
        spells = { 19740, 19834, 19835, 19836, 19837, 19838, 25291, 19742, 19850, 19852, 19853, 19854, 25290, 20217, 25782, 25894, 25898 },
        secondaryName = "성기사 오라",
        secondarySpells = { 465, 10290, 643, 10291, 1032, 10292, 10293, 7294, 10298, 10299, 10300, 10301, 19746 },
    },
    WARRIOR = { name = "전투의 외침", spells = { 6673, 5242, 6192, 11549, 11550, 11551, 25289 } },
    HUNTER = { name = "상(Aspect)", spells = { 13165, 14318, 14319, 14320, 14321, 14322, 25296, 13163, 5118, 13159, 20043 } },
    SHAMAN = {
        name = "번개 보호막",
        spells = { 324, 325, 905, 945, 8134, 10431, 10432 },
        enchantSpells = { 8017, 8018, 8019, 10399, 8024, 8027, 8030, 16339, 16341, 16342, 8232, 8235, 10486, 16362 },
    },
    ROGUE = {
        name = "독 바르기",
        spells = {},
        enchantSpells = { 2842 },
    },
}

local CombatAlertModel = {
    CLASS_BUFF_SPELLS = CLASS_BUFF_SPELLS,
}
ns.Domain.CombatAlertModel = CombatAlertModel

function CombatAlertModel.CollectAllSpellIDsForClass(engClass)
    local cfg = CLASS_BUFF_SPELLS[engClass]
    if not cfg then
        return {}
    end
    local out = {}
    for _, sid in ipairs(cfg.spells or {}) do out[#out + 1] = sid end
    for _, sid in ipairs(cfg.secondarySpells or {}) do out[#out + 1] = sid end
    for _, sid in ipairs(cfg.enchantSpells or {}) do out[#out + 1] = sid end
    return out
end

function CombatAlertModel.EvaluateMissingBuffs(engClass, knownSet, activeAuraSet, hasMainHandEnchant, inCombat, isDeadOrGhost, allowInCombat)
    if (inCombat and allowInCombat ~= true) or isDeadOrGhost then
        return {}
    end
    local cfg = CLASS_BUFF_SPELLS[engClass]
    if not cfg then
        return {}
    end
    local missing = {}
    local knowsAny = false
    local hasActive = false
    for _, sid in ipairs(cfg.spells or {}) do
        if knownSet and knownSet[sid] then knowsAny = true end
        if activeAuraSet and activeAuraSet[sid] then hasActive = true end
    end
    if knowsAny and not hasActive then
        missing[#missing + 1] = cfg.name
    end

    if cfg.secondarySpells and cfg.secondaryName then
        local knowsSec, hasSec = false, false
        for _, sid in ipairs(cfg.secondarySpells) do
            if knownSet and knownSet[sid] then knowsSec = true end
            if activeAuraSet and activeAuraSet[sid] then hasSec = true end
        end
        if knowsSec and not hasSec then
            missing[#missing + 1] = cfg.secondaryName
        end
    end

    if cfg.enchantSpells and hasMainHandEnchant == false then
        local knowsEnchant = false
        for _, sid in ipairs(cfg.enchantSpells) do
            if knownSet and knownSet[sid] then
                knowsEnchant = true
                break
            end
        end
        if knowsEnchant then
            missing[#missing + 1] = (engClass == "SHAMAN") and "무기 마법부여" or "주무기 독"
        end
    end
    return missing
end

-- WoW 12.1 C_CurveUtil ColorCurve points for Secret-safe <=30% Low Health visibility
-- (alpha=1.0 when HP <= 30%, alpha=0.0 when HP > 30%; evaluated entirely C-side)
CombatAlertModel.LOW_HEALTH_CURVE_POINTS = {
    { x = 0.00,  r = 1.0, g = 0.25, b = 0.25, a = 1.0 },
    { x = 0.30,  r = 1.0, g = 0.25, b = 0.25, a = 1.0 },
    { x = 0.305, r = 1.0, g = 0.25, b = 0.25, a = 0.0 },
    { x = 1.00,  r = 1.0, g = 0.25, b = 0.25, a = 0.0 },
}

function CombatAlertModel.EvaluateLowHealth(hp, hpMax, threshold, isDeadOrGhost)
    if isDeadOrGhost then
        return nil
    end
    if type(hp) ~= "number" or type(hpMax) ~= "number" or hpMax <= 0 then
        return nil
    end
    local ratio = hp / hpMax
    local limit = (type(threshold) == "number" and threshold > 0 and threshold < 1) and threshold or 0.30
    return {
        ratio = ratio,
        pct = math.floor(ratio * 100 + 0.5),
        isLow = (ratio > 0 and ratio <= limit),
    }
end

-- Lv<60 XP Buff Expiry Detection (WoW Forever 1.60.1 food "포만감", sleeping bag "충분한 휴식", Darkmoon "야호!", etc.)
CombatAlertModel.XP_BUFF_SPELL_IDS = {
    [433106] = true, -- 아늑한 침낭 (충분한 휴식 / Well Rested +1~3% XP)
    [433107] = true, -- 아늑한 침낭 보조 ID
    [46668]  = true, -- 다크문 회전목마 (야호! +10% XP)
    [24705]  = true, -- 할로윈 밀짚인형 (+10% XP)
}

CombatAlertModel.XP_BUFF_PATTERNS = {
    "포만감",
    "충분한 휴식",
    "침낭",
    "달콤한 휴식",
    "편안한 휴식",
    "경험치",
    "야호!",
    "밀짚인형",
    "well fed",
    "well rested",
    "sleeping bag",
    "whee!",
    "experience",
}

function CombatAlertModel.IsXpBuffAura(spellId, auraName)
    if type(spellId) == "number" and CombatAlertModel.XP_BUFF_SPELL_IDS[spellId] == true then
        return true
    end
    if type(auraName) ~= "string" or auraName == "" then
        return false
    end
    local low = string.lower(auraName)
    for i = 1, #CombatAlertModel.XP_BUFF_PATTERNS do
        if string.find(low, CombatAlertModel.XP_BUFF_PATTERNS[i], 1, true) ~= nil then
            return true
        end
    end
    return false
end

-- Pure diff of active XP buffs before Lv.60.
-- Returns (expiredList, nextActiveMap). Silent on Lv>=60, dead/ghost, or initial nil baseline.
function CombatAlertModel.DiffExpiredXpBuffs(prevMap, currentMap, playerLevel, isDeadOrGhost)
    local nextMap = {}
    if type(currentMap) == "table" then
        for k, v in pairs(currentMap) do
            if v then nextMap[k] = true end
        end
    end
    if type(playerLevel) ~= "number" or playerLevel < 1 or playerLevel >= 60 then
        return {}, nextMap
    end
    if isDeadOrGhost == true then
        return {}, nextMap
    end
    if type(prevMap) ~= "table" then
        return {}, nextMap
    end
    local expired = {}
    for name, wasOn in pairs(prevMap) do
        if wasOn and not nextMap[name] then
            expired[#expired + 1] = name
        end
    end
    table.sort(expired)
    return expired, nextMap
end

-- v6.16.1 (F4 · Snuggies BM): Pure Sleeping Bag / Campfire / XP Buff 1-line Badge Evaluator
local SLEEPING_BAG_IDS = {
    [433106] = true,
    [433107] = true,
}

local function IsSleepingBagAura(spellId, auraName)
    if type(spellId) == "number" and SLEEPING_BAG_IDS[spellId] == true then
        return true
    end
    if type(auraName) ~= "string" or auraName == "" then
        return false
    end
    local low = string.lower(auraName)
    return string.find(low, "충분한 휴식", 1, true) ~= nil
        or string.find(low, "침낭", 1, true) ~= nil
        or string.find(low, "well rested", 1, true) ~= nil
        or string.find(low, "sleeping bag", 1, true) ~= nil
end

local function FormatBadgeRemaining(sec)
    if type(sec) ~= "number" or sec ~= sec or sec <= 0 then
        return nil
    end
    local totalMin = math.floor(sec / 60)
    if totalMin >= 60 then
        local h = math.floor(totalMin / 60)
        local m = totalMin - h * 60
        return tostring(h) .. "시간 " .. tostring(m) .. "분"
    elseif totalMin >= 1 then
        return tostring(totalMin) .. "분"
    end
    return tostring(math.floor(sec)) .. "초"
end

function CombatAlertModel.EvaluateXpBuffBadge(auras, nowSec, playerLevel)
    if type(playerLevel) == "number" and playerLevel >= 60 then
        return nil
    end
    if type(auras) ~= "table" or #auras == 0 then
        return nil
    end
    local now = (type(nowSec) == "number" and nowSec == nowSec and nowSec > 0) and nowSec or nil
    local bagMatch = nil
    local otherMatch = nil

    for i = 1, #auras do
        local a = auras[i]
        if type(a) == "table" and CombatAlertModel.IsXpBuffAura(a.spellId, a.name) then
            local rem = nil
            if now and type(a.expirationTime) == "number" and a.expirationTime == a.expirationTime and a.expirationTime > now then
                rem = a.expirationTime - now
            end
            local stacks = (type(a.applications) == "number" and a.applications > 0) and math.floor(a.applications)
                or ((type(a.stacks) == "number" and a.stacks > 0) and math.floor(a.stacks) or nil)
            local rec = {
                name = tostring(a.name or "XP 버프"),
                spellId = a.spellId,
                stacks = stacks,
                remainingSec = rem,
                remText = FormatBadgeRemaining(rem),
                isSleepingBag = IsSleepingBagAura(a.spellId, a.name),
            }
            if rec.isSleepingBag then
                bagMatch = rec
                break
            elseif not otherMatch then
                otherMatch = rec
            end
        end
    end

    local best = bagMatch or otherMatch
    if not best then
        return nil
    end

    local text, shortText
    if best.isSleepingBag then
        local stackPart = best.stacks and (" " .. tostring(best.stacks) .. "중첩") or ""
        local remPart = best.remText and (" · " .. best.remText) or ""
        text = "침낭 XP" .. stackPart .. remPart
        shortText = "침낭" .. (best.stacks and ("x" .. tostring(best.stacks)) or "") .. (best.remText and (" " .. best.remText) or "")
    else
        local remPart = best.remText and (" · " .. best.remText) or ""
        text = "XP버프: " .. best.name .. remPart
        shortText = "XP " .. (best.remText or best.name)
    end
    best.text = text
    best.shortText = shortText
    return best
end

-- v6.17.0 (F1 Phase 2 · DandersFrames v6.1 BM): Pure Hunter Pet Happiness & Loyalty Warning Evaluator
function CombatAlertModel.EvaluatePetHappiness(happiness, damagePct, loyaltyRate, playerClass, hasPet)
    if playerClass ~= "HUNTER" or hasPet ~= true then
        return nil
    end
    if type(happiness) ~= "number" or happiness ~= happiness or happiness < 1 or happiness > 3 then
        return nil
    end
    local lvl = math.floor(happiness)
    local loy = (type(loyaltyRate) == "number" and loyaltyRate == loyaltyRate) and loyaltyRate or 0
    local falling = (loy < 0)
    local dmg = (type(damagePct) == "number" and damagePct > 0) and math.floor(damagePct)
        or ((lvl == 3) and 125 or ((lvl == 2) and 100 or 75))

    if lvl == 1 then
        return {
            level = 1,
            state = "unhappy",
            damagePct = dmg,
            loyaltyFalling = falling,
            needsAlert = true,
            pierceFade = true,
            tone = "DANGER",
            text = falling and ("펫 불행 · 충성도 하락! (" .. tostring(dmg) .. "%)") or ("펫 불행 · 먹이 필요 (" .. tostring(dmg) .. "%)"),
        }
    elseif lvl == 2 then
        return {
            level = 2,
            state = "content",
            damagePct = dmg,
            loyaltyFalling = falling,
            needsAlert = true,
            pierceFade = falling,
            tone = "WARN",
            text = falling and ("펫 보통 · 충성도 하락 (" .. tostring(dmg) .. "%)") or ("펫 보통 (" .. tostring(dmg) .. "%)"),
        }
    end
    return {
        level = 3,
        state = "happy",
        damagePct = dmg,
        loyaltyFalling = falling,
        needsAlert = falling,
        pierceFade = falling,
        tone = falling and "WARN" or "OK",
        text = falling and "펫 충성도 하락 주의!" or ("펫 행복 (" .. tostring(dmg) .. "%)"),
    }
end

-- v6.17.0 (F5): Lightweight Read-Only Shaman Totem Bar Evaluator (Yields cleanly to ForeverTotems)
local TOTEM_SLOT_LABELS = { [1] = "불", [2] = "대지", [3] = "물", [4] = "바람" }

function CombatAlertModel.EvaluateShamanTotems(totems, nowSec, playerClass, yieldedByForeverTotems)
    if playerClass ~= "SHAMAN" or yieldedByForeverTotems == true then
        return nil
    end
    if type(totems) ~= "table" or #totems == 0 then
        return nil
    end
    local hasNow = (type(nowSec) == "number" and nowSec == nowSec and nowSec > 0)
    local active = {}
    local parts = {}
    local hasNumericTimer = false
    for i = 1, #totems do
        local t = totems[i]
        if type(t) == "table" and type(t.slot) == "number" then
            local tag = TOTEM_SLOT_LABELS[t.slot] or ("슬롯" .. tostring(t.slot))
            if hasNow and t.durationSecret ~= true
                and type(t.startTime) == "number" and type(t.duration) == "number" and t.duration > 0
            then
                local rem = (t.startTime + t.duration) - nowSec
                if rem > 0 then
                    local sec = math.floor(rem + 0.5)
                    hasNumericTimer = true
                    active[#active + 1] = {
                        slot = t.slot,
                        tag = tag,
                        name = tostring(t.name or ""),
                        remaining = sec,
                        urgent = (sec <= 10),
                        durationSecret = false,
                    }
                    parts[#parts + 1] = tag .. " " .. tostring(sec) .. "s"
                end
            elseif t.durationSecret == true then
                active[#active + 1] = {
                    slot = t.slot,
                    tag = tag,
                    name = tostring(t.name or ""),
                    remaining = nil,
                    urgent = false,
                    durationSecret = true,
                }
                parts[#parts + 1] = tag .. " 활성"
            end
        end
    end
    if #active == 0 then
        return nil
    end
    return {
        count = #active,
        active = active,
        hasNumericTimer = hasNumericTimer,
        text = "토템: " .. table.concat(parts, " · "),
    }
end
