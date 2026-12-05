-- Module: Domain/RaidFrameModel.lua
-- Responsibility: Pure domain rules for ForeverSuite v6.9 Unit/Raid Frame Suite:
--                 12.1 ColorCurve point builders (low-HP crimson alert & full-HP fade),
--                 9-class Forever friendly range spell resolver, dispel palette,
--                 bounded personal targeted enemy cast evaluator, and raid coexistence readiness summary.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_floor = math.floor
local string_find = string.find
local string_lower = string.lower
local table_sort = table.sort

local RaidFrameModel = {}
ns.Domain.RaidFrameModel = RaidFrameModel

RaidFrameModel.DISPEL_TYPES = {
    { name = "Magic",   label = "마법", color = { 0.20, 0.60, 1.00, 0.92 } },
    { name = "Curse",   label = "저주", color = { 0.60, 0.20, 1.00, 0.92 } },
    { name = "Disease", label = "질병", color = { 0.68, 0.45, 0.12, 0.92 } },
    { name = "Poison",  label = "독",   color = { 0.12, 0.72, 0.22, 0.92 } },
    { name = "Bleed",   label = "출혈", color = { 0.88, 0.18, 0.18, 0.92 } },
}

local DISPEL_META_BY_NAME = {}
for i = 1, #RaidFrameModel.DISPEL_TYPES do
    local d = RaidFrameModel.DISPEL_TYPES[i]
    DISPEL_META_BY_NAME[d.name] = { name = d.name, label = d.label, color = d.color, priority = i }
end

-- v6.9.8 Cell-Lite: Canonical Classic/Forever party buffs per casting class (spellID primary + name fallback).
RaidFrameModel.CLASS_PARTY_BUFFS = {
    MAGE = {
        label = "지능",
        icon = "Interface\\Icons\\Spell_Holy_MagicalSentry",
        requiresMana = true,
        spellIds = { 1459, 1460, 1461, 10156, 10157, 23028, 27126, 27127 },
        names = { "신비한 지능", "신비한 총명함", "arcane intellect", "arcane brilliance" },
    },
    PRIEST = {
        label = "인내",
        icon = "Interface\\Icons\\Spell_Holy_WordFortitude",
        requiresMana = false,
        spellIds = { 1243, 1244, 1245, 2791, 10937, 10938, 21562, 21564, 25389, 25392 },
        names = { "신의 권능: 인내", "인내의 기원", "power word: fortitude", "prayer of fortitude" },
    },
    DRUID = {
        label = "야생",
        icon = "Interface\\Icons\\Spell_Nature_Regeneration",
        requiresMana = false,
        spellIds = { 1126, 5232, 6756, 5234, 8907, 9884, 9885, 21849, 21850, 26990, 26991 },
        names = { "야생의 징표", "야생의 선물", "mark of the wild", "gift of the wild" },
    },
    PALADIN = {
        label = "축복",
        icon = "Interface\\Icons\\Spell_Holy_FistOfJustice",
        requiresMana = false,
        spellIds = {
            19740, 19834, 19835, 19836, 19837, 19838, 25291, 25782,
            19742, 19850, 19852, 19853, 19854, 25290, 25894,
            20217, 25898, 1038, 25895, 19977, 19978, 19979, 25890,
            20911, 20912, 20913, 20914, 25899,
        },
        names = {
            "힘의 축복", "지혜의 축복", "왕의 축복", "구원의 축복", "빛의 축복", "성역의 축복",
            "blessing of", "greater blessing of",
        },
    },
}

-- v6.9.8 Cell-Lite: Player class dispel capabilities in Classic/Forever.
RaidFrameModel.CLASS_DISPEL_CAPS = {
    MAGE = {
        { dispelType = "Curse", spellIds = { 475 } },
    },
    PRIEST = {
        { dispelType = "Magic",   spellIds = { 527, 988 } },
        { dispelType = "Disease", spellIds = { 528, 552 } },
    },
    PALADIN = {
        { dispelType = "Poison",  spellIds = { 1152, 4987 } },
        { dispelType = "Disease", spellIds = { 1152, 4987 } },
        { dispelType = "Magic",   spellIds = { 4987 } },
    },
    DRUID = {
        { dispelType = "Curse",  spellIds = { 2782 } },
        { dispelType = "Poison", spellIds = { 8946, 2893 } },
    },
    SHAMAN = {
        { dispelType = "Poison",  spellIds = { 526 } },
        { dispelType = "Disease", spellIds = { 2870 } },
    },
}

-- v6.9.8 Cell-Lite: Curated key defensives, shields, and HoTs for corner micro-indicators (max 3).
RaidFrameModel.CORNER_WATCH_AURAS = {
    -- Priority 1: Major defensives / externals
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Spell_Holy_SealOfProtection", spellIds = { 1022, 5599, 10278 }, names = { "보호의 축복", "blessing of protection" } },
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Spell_Holy_DivineIntervention", spellIds = { 642, 1020, 498, 5573 }, names = { "신의 보호막", "신의 가호", "divine shield", "divine protection" } },
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Spell_Frost_Frost", spellIds = { 11958, 45438 }, names = { "얼음 방패", "ice block" } },
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Ability_Warrior_ShieldWall", spellIds = { 871, 12975 }, names = { "방패의 벽", "최후의 저항", "shield wall", "last stand" } },
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Spell_Nature_Lightning", spellIds = { 29166 }, names = { "정신 자극", "innervate" } },
    { priority = 1, kind = "defensive", icon = "Interface\\Icons\\Spell_Holy_SealOfValor", spellIds = { 1044, 6940, 20729 }, names = { "자유의 축복", "희생의 축복", "blessing of freedom", "blessing of sacrifice" } },
    -- Priority 2: Shields & HoTs
    { priority = 2, kind = "shield", icon = "Interface\\Icons\\Spell_Holy_PowerWordShield", spellIds = { 17, 592, 600, 3747, 6065, 6066, 10898, 10899, 10900, 10901 }, names = { "신의 권능: 보호막", "power word: shield" } },
    { priority = 2, kind = "hot", icon = "Interface\\Icons\\Spell_Holy_Renew", spellIds = { 139, 6074, 6075, 6076, 6077, 6078, 10927, 10928, 10929, 25315 }, names = { "소생", "renew" } },
    { priority = 2, kind = "hot", icon = "Interface\\Icons\\Spell_Nature_Rejuvenation", spellIds = { 774, 1058, 1430, 2090, 2091, 3627, 8910, 9839, 9840, 9841, 25299 }, names = { "회복", "rejuvenation" } },
    { priority = 2, kind = "hot", icon = "Interface\\Icons\\Spell_Nature_ResistNature", spellIds = { 8936, 8938, 8939, 8940, 8941, 9750, 9856, 9857, 9858 }, names = { "재생", "regrowth" } },
}

local CORNER_BY_SPELL_ID = {}
for i = 1, #RaidFrameModel.CORNER_WATCH_AURAS do
    local entry = RaidFrameModel.CORNER_WATCH_AURAS[i]
    entry.specIndex = i
    for j = 1, #entry.spellIds do
        CORNER_BY_SPELL_ID[entry.spellIds[j]] = entry
    end
end

-- WoW Forever 1.60.1 (9-class) friendly range probe spells for C_Spell.IsSpellInRange (plain boolean).
-- Ordered by canonical 40yd/30yd healing/buff availability; classes without friendly ranged spells return nil (UnitInRange fallback).
RaidFrameModel.CLASS_FRIENDLY_RANGE_SPELLS = {
    DRUID   = { 774, 8936, 5185, 1126 },  -- Rejuvenation, Regrowth, Healing Touch, Mark of the Wild
    PRIEST  = { 2050, 2061, 139, 17 },    -- Lesser Heal, Flash Heal, Renew, Power Word: Shield
    PALADIN = { 635, 19750, 1022, 19740 },-- Holy Light, Flash of Light, Blessing of Protection, Blessing of Might
    SHAMAN  = { 331, 8004, 1064, 526 },   -- Healing Wave, Lesser Healing Wave, Chain Heal, Cure Poison
    MAGE    = { 1459, 475 },              -- Arcane Intellect, Remove Lesser Curse
    WARLOCK = { 5697 },                   -- Unending Breath (30yd friendly)
    WARRIOR = {},
    ROGUE   = {},
    HUNTER  = {},
}

local RAID_FRAME_POLICY_LABELS = {
    { id = "danders_frames",      label = "DandersFrames" },
    { id = "better_blizz_frames", label = "BetterBlizzFrames" },
    { id = "grid2",               label = "Grid2" },
    { id = "vuhdo",               label = "VuhDo" },
    { id = "cell",                label = "Cell" },
    { id = "inven_raid_frames_3", label = "InvenRaidFrames3" },
    { id = "inven_unit_frames",   label = "InvenUnitFrames" },
    { id = "elvui",               label = "ElvUI" },
}

local BOSS_MOD_POLICY_LABELS = {
    { id = "bigwigs",  label = "BigWigs" },
    { id = "dbm_core", label = "DBM" },
}

local function Clamp(v, lo, hi)
    if type(v) ~= "number" then return lo end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- Builds deterministic step ColorCurve control points ({ x, r, g, b, a }) for WoW 12.1 C_CurveUtil.CreateColorCurve().
-- mode == "low_alert": overlay alpha is `belowAlpha` (default 0.95) for HP <= thresholdPct, and 0.0 above thresholdPct.
-- mode == "full_fade": frame alpha is `belowAlpha` (default 1.0) below thresholdPct, and `aboveAlpha` (default 0.45) at/above thresholdPct.
function RaidFrameModel.BuildHealthCurveSpec(mode, thresholdPct, belowAlpha, aboveAlpha)
    if mode ~= "low_alert" and mode ~= "full_fade" then
        return nil
    end
    local thr = Clamp(thresholdPct or (mode == "low_alert" and 35 or 99), 10, 100)
    local pos = thr / 100.0

    local r, g, b = 1.0, 1.0, 1.0
    local loA, hiA
    if mode == "low_alert" then
        r, g, b = 0.94, 0.22, 0.22
        loA = Clamp(belowAlpha or 0.95, 0.15, 1.0)
        hiA = Clamp(aboveAlpha or 0.0, 0.0, 1.0)
    else
        loA = Clamp(belowAlpha or 1.0, 0.15, 1.0)
        hiA = Clamp(aboveAlpha or 0.45, 0.15, 1.0)
    end

    local pts = {
        { x = 0.0, r = r, g = g, b = b, a = loA },
    }
    if pos > 0.002 and pos < 0.998 then
        pts[#pts + 1] = { x = pos - 0.001, r = r, g = g, b = b, a = loA }
        pts[#pts + 1] = { x = pos + 0.001, r = r, g = g, b = b, a = hiA }
    elseif pos >= 0.998 then
        -- 100% threshold: keep below full HP bright, fade at exactly 1.0
        pts[#pts + 1] = { x = 0.995, r = r, g = g, b = b, a = loA }
    else
        pts[#pts + 1] = { x = 0.005, r = r, g = g, b = b, a = hiA }
    end
    pts[#pts + 1] = { x = 1.0, r = r, g = g, b = b, a = hiA }
    return pts
end

-- Resolves the first known friendly range spell ID for the player's class (nil if none).
function RaidFrameModel.ResolveFriendlyRangeSpell(classFile, isKnownFn)
    if type(classFile) ~= "string" or type(isKnownFn) ~= "function" then
        return nil
    end
    local list = RaidFrameModel.CLASS_FRIENDLY_RANGE_SPELLS[classFile]
    if type(list) ~= "table" then
        return nil
    end
    for i = 1, #list do
        local sid = list[i]
        if isKnownFn(sid) == true then
            return sid
        end
    end
    return nil
end

-- Pure bounded personal targeted enemy cast evaluator (max 4 visible, important casts first, drops expired).
-- activeCasts: map [casterUnit] = { caster, spellId, name, icon, important, endTime, isChannel }
function RaidFrameModel.EvaluateTargetedCasts(activeCasts, now, maxVisible)
    local cap = (type(maxVisible) == "number" and maxVisible >= 1) and maxVisible or 4
    local curNow = (type(now) == "number") and now or 0
    local out = {}
    if type(activeCasts) ~= "table" then
        return out
    end
    for caster, rec in pairs(activeCasts) do
        if type(rec) == "table" and type(rec.spellId) == "number" and rec.spellId > 0 then
            local endT = rec.endTime
            local expired = (type(endT) == "number" and endT > 0 and curNow > 0 and endT < curNow)
            if not expired then
                local rem = (type(endT) == "number" and endT > curNow and curNow > 0) and (endT - curNow) or 0
                out[#out + 1] = {
                    caster = rec.caster or caster,
                    spellId = rec.spellId,
                    name = (type(rec.name) == "string" and rec.name ~= "") and rec.name or "적 주문 시전",
                    icon = rec.icon,
                    important = rec.important == true,
                    remaining = rem,
                    isChannel = rec.isChannel == true,
                }
            end
        end
    end
    table_sort(out, function(a, b)
        if a.important ~= b.important then
            return a.important == true
        end
        if a.remaining ~= b.remaining then
            return a.remaining < b.remaining
        end
        return tostring(a.caster) < tostring(b.caster)
    end)
    if #out > cap then
        for i = #out, cap + 1, -1 do
            out[i] = nil
        end
    end
    return out
end

-- Produces concise human-readable readiness status for DiagnosticsPage.
function RaidFrameModel.EvaluateRaidReadiness(coexStates, nativeEnabled)
    local activeFrames = {}
    local activeBossMods = {}
    if type(coexStates) == "table" then
        for i = 1, #RAID_FRAME_POLICY_LABELS do
            local def = RAID_FRAME_POLICY_LABELS[i]
            local st = coexStates[def.id]
            if st == "YIELDED" or st == "BRIDGE_ONLY" then
                activeFrames[#activeFrames + 1] = def.label
            end
        end
        for i = 1, #BOSS_MOD_POLICY_LABELS do
            local def = BOSS_MOD_POLICY_LABELS[i]
            local st = coexStates[def.id]
            if st == "YIELDED" or st == "BRIDGE_ONLY" then
                activeBossMods[#activeBossMods + 1] = def.label
            end
        end
    end
    local frameSummary
    if #activeFrames > 0 then
        frameSummary = table.concat(activeFrames, ", ") .. " (자동 양보)"
    elseif nativeEnabled == false then
        frameSummary = "기본 프레임 (보강 꺼짐)"
    else
        frameSummary = "ForeverSuite v6.9 네이티브 보강 활성"
    end
    local bossSummary = (#activeBossMods > 0)
        and (table.concat(activeBossMods, ", ") .. " 활성")
        or "Blizzard 타임라인 + FS 타이머"
    return {
        activeFrames = activeFrames,
        activeBossMods = activeBossMods,
        frameSummary = frameSummary,
        bossSummary = bossSummary,
    }
end

-- ============================================================================
-- v6.9.8 Cell-Lite Zero-Taint Pure Party/Raid Evaluators
-- ============================================================================

-- Resolves the player's known class party buff spec (nil if class has none or player hasn't learned any rank yet).
function RaidFrameModel.ResolvePlayerPartyBuffSpec(classFile, isKnownFn)
    if type(classFile) ~= "string" or type(isKnownFn) ~= "function" then
        return nil
    end
    local spec = RaidFrameModel.CLASS_PARTY_BUFFS[classFile]
    if type(spec) ~= "table" or type(spec.spellIds) ~= "table" then
        return nil
    end
    for i = 1, #spec.spellIds do
        if isKnownFn(spec.spellIds[i]) == true then
            return spec
        end
    end
    return nil
end

-- Resolves the set of dispel types (e.g. { Curse = true }) the player currently knows how to dispel.
function RaidFrameModel.ResolvePlayerDispelSet(classFile, isKnownFn)
    local out = {}
    if type(classFile) ~= "string" or type(isKnownFn) ~= "function" then
        return out
    end
    local caps = RaidFrameModel.CLASS_DISPEL_CAPS[classFile]
    if type(caps) ~= "table" then
        return out
    end
    for i = 1, #caps do
        local cap = caps[i]
        for j = 1, #cap.spellIds do
            if isKnownFn(cap.spellIds[j]) == true then
                out[cap.dispelType] = true
                break
            end
        end
    end
    return out
end

local function AuraMatchesBuffSpec(aura, spec)
    if type(aura) ~= "table" or type(spec) ~= "table" then
        return false
    end
    local sid = aura.spellId
    if type(sid) == "number" and sid > 0 and type(spec.spellIds) == "table" then
        for i = 1, #spec.spellIds do
            if spec.spellIds[i] == sid then
                return true
            end
        end
    end
    local nm = aura.name
    if type(nm) == "string" and nm ~= "" and type(spec.names) == "table" then
        local low = string_lower(nm)
        for i = 1, #spec.names do
            if string_find(low, spec.names[i], 1, true) then
                return true
            end
        end
    end
    return false
end

-- Tri-state Fail-Closed missing party buff check:
-- Returns { icon, label } ONLY when `aurasReadable == true`, unit is alive & connected,
-- mana requirement is satisfied (e.g. skip Arcane Intellect on Warrior/Rogue), and buff is absent.
function RaidFrameModel.EvaluateMissingPartyBuff(buffSpec, helpfulAuras, aurasReadable, unitMeta)
    if type(buffSpec) ~= "table" or aurasReadable ~= true then
        return nil
    end
    if type(unitMeta) ~= "table" or unitMeta.connected ~= true or unitMeta.alive ~= true then
        return nil
    end
    if buffSpec.requiresMana == true and unitMeta.usesMana ~= true then
        return nil
    end
    if type(helpfulAuras) == "table" then
        for i = 1, #helpfulAuras do
            if AuraMatchesBuffSpec(helpfulAuras[i], buffSpec) then
                return nil
            end
        end
    end
    return {
        icon = buffSpec.icon,
        label = buffSpec.label,
    }
end

-- Selects highest-priority dispellable harmful aura matching the player's known dispel capabilities.
function RaidFrameModel.EvaluateDispellableDebuff(harmfulAuras, dispelSet)
    if type(harmfulAuras) ~= "table" or type(dispelSet) ~= "table" then
        return nil
    end
    local best = nil
    for i = 1, #harmfulAuras do
        local a = harmfulAuras[i]
        local dt = type(a) == "table" and a.dispelName or nil
        if type(dt) == "string" and dispelSet[dt] == true then
            local meta = DISPEL_META_BY_NAME[dt]
            if meta and ((not best) or meta.priority < best.priority) then
                best = {
                    dispelType = meta.name,
                    label = meta.label,
                    color = meta.color,
                    priority = meta.priority,
                    icon = a.icon,
                    name = a.name,
                }
            end
        end
    end
    return best
end

-- Matches up to `maxSlots` (default 3) curated defensives, shields, and HoTs for corner micro-icons.
function RaidFrameModel.EvaluateCornerAuras(helpfulAuras, maxSlots)
    local cap = (type(maxSlots) == "number" and maxSlots >= 1) and math_floor(maxSlots) or 3
    local out = {}
    if type(helpfulAuras) ~= "table" then
        return out
    end
    local seenSpec = {}
    for i = 1, #helpfulAuras do
        local a = helpfulAuras[i]
        if type(a) == "table" then
            local spec = (type(a.spellId) == "number") and CORNER_BY_SPELL_ID[a.spellId] or nil
            if (not spec) and type(a.name) == "string" and a.name ~= "" then
                local low = string_lower(a.name)
                for sIdx = 1, #RaidFrameModel.CORNER_WATCH_AURAS do
                    local cand = RaidFrameModel.CORNER_WATCH_AURAS[sIdx]
                    for nIdx = 1, #cand.names do
                        if string_find(low, cand.names[nIdx], 1, true) then
                            spec = cand
                            break
                        end
                    end
                    if spec then break end
                end
            end
            if spec and not seenSpec[spec] then
                seenSpec[spec] = true
                out[#out + 1] = {
                    priority = spec.priority,
                    specIndex = spec.specIndex or 999,
                    kind = spec.kind,
                    icon = a.icon or spec.icon,
                    duration = (type(a.duration) == "number" and a.duration > 0) and a.duration or nil,
                    expirationTime = (type(a.expirationTime) == "number" and a.expirationTime > 0) and a.expirationTime or nil,
                    spellId = a.spellId,
                }
            end
        end
    end
    table_sort(out, function(a, b)
        if a.priority ~= b.priority then
            return a.priority < b.priority
        end
        local ea = a.expirationTime or 1e12
        local eb = b.expirationTime or 1e12
        if ea ~= eb then
            return ea < eb
        end
        return (a.specIndex or 999) < (b.specIndex or 999)
    end)
    if #out > cap then
        for i = #out, cap + 1, -1 do
            out[i] = nil
        end
    end
    return out
end

-- Evaluates priority-ordered unit status tag (오프 > 부활 > 유령 > 사망 > 전투 dot) and role/leader micro-tag (탱/힐/장).
function RaidFrameModel.EvaluateUnitStatus(meta)
    if type(meta) ~= "table" then
        return { tag = nil, color = nil, dim = false, combatDot = false, roleTag = nil, roleColor = nil }
    end
    local tag, color, dim = nil, nil, false
    if meta.connected == false then
        tag = "오프"
        color = { 0.62, 0.66, 0.72, 1.0 }
        dim = true
    elseif meta.incomingRez == true then
        tag = "부활"
        color = { 0.32, 0.92, 0.52, 1.0 }
        dim = false
    elseif meta.ghost == true then
        tag = "유령"
        color = { 0.72, 0.80, 0.96, 1.0 }
        dim = true
    elseif meta.dead == true then
        tag = "사망"
        color = { 0.94, 0.30, 0.30, 1.0 }
        dim = true
    end

    local roleTag, roleColor = nil, nil
    if meta.role == "TANK" then
        roleTag = "탱"
        roleColor = { 0.42, 0.74, 1.00, 1.0 }
    elseif meta.role == "HEALER" then
        roleTag = "힐"
        roleColor = { 0.34, 0.92, 0.56, 1.0 }
    elseif meta.isLeader == true then
        roleTag = "장"
        roleColor = { 1.00, 0.82, 0.28, 1.0 }
    end

    local combatDot = (tag == nil) and (meta.inCombat == true)
    return {
        tag = tag,
        color = color,
        dim = dim,
        combatDot = combatDot,
        roleTag = roleTag,
        roleColor = roleColor,
    }
end

-- Evaluates low-mana warning with hysteresis (enters <= 20%, clears >= 26%) to prevent boundary flicker.
-- Fail-Closed on non-mana classes, dead/offline units, zero/non-finite maxPower, or missing/secret power.
function RaidFrameModel.EvaluateLowMana(powerType, cur, maxP, wasLow, alive, connected)
    if powerType ~= 0 or alive ~= true or connected ~= true then
        return { low = false, pct = nil }
    end
    if type(cur) ~= "number" or cur ~= cur or cur < 0 or cur >= 1e12 then
        return { low = false, pct = nil }
    end
    if type(maxP) ~= "number" or maxP ~= maxP or maxP <= 0 or maxP >= 1e12 then
        return { low = false, pct = nil }
    end
    local pct = math_floor((cur / maxP) * 100 + 0.5)
    if pct > 100 then pct = 100 end
    if pct < 0 then pct = 0 end
    local low
    if wasLow == true then
        low = (pct < 26)
    else
        low = (pct <= 20)
    end
    return { low = low, pct = pct }
end

-- ============================================================================
-- v6.10.4 Cell-Lite Always-On Class Accent, Secret-Safe HP%, and Grid CVar Preset
-- ============================================================================

RaidFrameModel.CLASS_META = {
    WARRIOR = { tag = "전", color = { 0.78, 0.61, 0.43 } },
    MAGE    = { tag = "법", color = { 0.25, 0.78, 0.92 } },
    PRIEST  = { tag = "사", color = { 1.00, 1.00, 1.00 } },
    ROGUE   = { tag = "도", color = { 1.00, 0.96, 0.41 } },
    DRUID   = { tag = "드", color = { 1.00, 0.49, 0.04 } },
    HUNTER  = { tag = "냥", color = { 0.67, 0.83, 0.45 } },
    WARLOCK = { tag = "흑", color = { 0.53, 0.53, 0.93 } },
    PALADIN = { tag = "성", color = { 0.96, 0.55, 0.73 } },
    SHAMAN  = { tag = "술", color = { 0.00, 0.44, 0.87 } },
}

-- Verified WoW Classic Forever 1.60.1 (12.1 C++ engine) CVars for Cell-style rectangular party/raid frames.
RaidFrameModel.CELL_GRID_CVARS = {
    { name = "useCompactPartyFrames", value = "1", optional = true },
    { name = "raidFramesDisplayClassColor", value = "1" },
    { name = "raidFramesDisplayPowerBars", value = "1" },
    { name = "raidFramesDisplayOnlyHealerPowerBars", value = "0" },
    { name = "raidFramesDisplayAggroHighlight", value = "1" },
    { name = "raidFramesDisplayIncomingHeals", value = "1" },
    { name = "raidFramesDisplayDebuffs", value = "1" },
    { name = "raidFramesDisplayOnlyDispellableDebuffs", value = "0" },
    { name = "raidFramesDispelIndicatorType", value = "2" },
    { name = "raidFramesDispelIndicatorOverlay", value = "1" },
    { name = "raidFramesCenterBigDefensive", value = "1" },
    { name = "raidFramesHealthText", value = "perc" },
    { name = "raidFramesHealthBarColorBG", value = "ff141414" },
}

function RaidFrameModel.GetClassMeta(classFile)
    if type(classFile) ~= "string" then
        return nil
    end
    return RaidFrameModel.CLASS_META[classFile]
end

-- Pure Fail-Closed unit health percentage evaluator (returns nil when dead, offline, or non-finite/secret).
function RaidFrameModel.EvaluateUnitHealthPct(hpCur, hpMax, alive, connected)
    if alive ~= true or connected ~= true then
        return nil
    end
    if type(hpCur) ~= "number" or hpCur ~= hpCur or hpCur < 0 or hpCur >= 1e12 then
        return nil
    end
    if type(hpMax) ~= "number" or hpMax ~= hpMax or hpMax <= 0 or hpMax >= 1e12 then
        return nil
    end
    local pct = math_floor((hpCur / hpMax) * 100 + 0.5)
    if pct > 100 then pct = 100 end
    if pct < 0 then pct = 0 end
    return {
        pct = pct,
        text = tostring(pct) .. "%",
        low = (pct <= 35),
        injured = (pct < 100),
    }
end
