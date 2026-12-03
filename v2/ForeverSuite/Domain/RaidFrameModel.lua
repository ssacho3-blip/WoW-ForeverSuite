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
