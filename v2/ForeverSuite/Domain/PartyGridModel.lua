-- Module: Domain/PartyGridModel.lua
-- Responsibility: Pure domain rules for ForeverSuite v6.14.0 Cell / DandersFrames-grade Independent Party Grid HUD:
--                 5-slot (player, party1..4) compact 128x56 vertical / 124x58 horizontal grid with 2px tight spacing,
--                 3px slim power bar, darkened class-color health-loss track, hide-if-100% clean typography,
--                 border priority (dispel > aggro > lowHP <=35% > target > default),
--                 real graphical indicator states (role, leader, raidTargetIndex, readyCheck, incomingRez, dispel, missingBuff, HoTs),
--                 Secret-safe unknown fallback, and realistic 5-man solo preview snapshots.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local tostring = tostring

local PartyGridModel = {}
ns.Domain.PartyGridModel = PartyGridModel

PartyGridModel.SLOTS = { "player", "party1", "party2", "party3", "party4" }

PartyGridModel.DEFAULT_LAYOUT = {
    orientation = "vertical", -- "vertical" | "horizontal"
    cellWidth = 128,
    cellHeight = 56,
    horizontalCellWidth = 124,
    horizontalCellHeight = 58,
    gap = 2,
    powerBarHeight = 3,
    toolbarHeight = 16,
    toolbarGap = 4,
    lowHpThresholdPct = 35,
    lowManaThresholdPct = 20,
}

-- Vivid WoW Class Colors (matches Cell / DandersFrames satin bars)
PartyGridModel.CLASS_COLORS = {
    WARRIOR = { 0.78, 0.61, 0.43 },
    PALADIN = { 0.96, 0.55, 0.73 },
    HUNTER  = { 0.67, 0.83, 0.45 },
    ROGUE   = { 1.00, 0.96, 0.41 },
    PRIEST  = { 0.92, 0.94, 0.98 },
    SHAMAN  = { 0.00, 0.44, 0.87 },
    MAGE    = { 0.25, 0.78, 0.92 },
    WARLOCK = { 0.53, 0.53, 0.93 },
    DRUID   = { 1.00, 0.49, 0.04 },
}

PartyGridModel.POWER_COLORS = {
    [0] = { 0.14, 0.54, 0.98 }, -- Mana
    [1] = { 0.90, 0.22, 0.22 }, -- Rage
    [2] = { 0.98, 0.56, 0.18 }, -- Focus
    [3] = { 0.98, 0.86, 0.22 }, -- Energy
}

-- v6.16.0: Hybrid classes whose bottom 3px power bar can stay locked to Mana during shapeshift/form changes
PartyGridModel.MANA_LOCK_CLASSES = {
    DRUID  = true,
    PRIEST = true,
    SHAMAN = true,
}

PartyGridModel.BORDER_COLORS = {
    default = { 0.00, 0.00, 0.00, 1.00 }, -- Crisp 1px pure black outer border (Cell / DandersFrames)
    target  = { 1.00, 0.96, 0.82, 1.00 }, -- Bright champagne-white target selection border
    low_hp  = { 0.96, 0.22, 0.22, 1.00 }, -- Crimson critical health border
    aggro   = { 1.00, 0.20, 0.14, 1.00 }, -- Vivid aggro crimson border
}

PartyGridModel.ROLE_META = {
    TANK    = { tag = "T", color = { 0.45, 0.76, 1.00 } },
    HEALER  = { tag = "H", color = { 0.36, 0.92, 0.56 } },
    DAMAGER = { tag = "D", color = { 0.96, 0.48, 0.44 } },
}

local function ClampNumber(v, lo, hi, fallback)
    if type(v) ~= "number" or v ~= v then
        return fallback
    end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function ComputePct(cur, maxVal)
    if type(cur) ~= "number" or type(maxVal) ~= "number" then
        return nil
    end
    if cur ~= cur or maxVal ~= maxVal or maxVal <= 0 then
        return nil
    end
    local pct = math_floor((cur / maxVal) * 100 + 0.5)
    if pct < 0 then pct = 0 end
    if pct > 100 then pct = 100 end
    return pct
end

function PartyGridModel.GetClassColor(classFile)
    local c = (type(classFile) == "string") and PartyGridModel.CLASS_COLORS[classFile] or nil
    if c then
        return { c[1], c[2], c[3] }
    end
    return { 0.32, 0.56, 0.82 }
end

-- Cell-style class_color_dark health loss background (22% brightness of class color, rich contrast)
function PartyGridModel.GetLossColor(baseColor)
    if type(baseColor) == "table" then
        return {
            math_max(0.05, (baseColor[1] or 0.2) * 0.22),
            math_max(0.05, (baseColor[2] or 0.2) * 0.22),
            math_max(0.06, (baseColor[3] or 0.2) * 0.22),
        }
    end
    return { 0.08, 0.09, 0.11 }
end

function PartyGridModel.GetPowerColor(powerType, usesMana)
    if type(powerType) == "number" and PartyGridModel.POWER_COLORS[powerType] then
        local c = PartyGridModel.POWER_COLORS[powerType]
        return { c[1], c[2], c[3] }
    end
    if usesMana then
        return { 0.14, 0.54, 0.98 }
    end
    return { 0.48, 0.54, 0.64 }
end

function PartyGridModel.ComputeGridGeometry(opts)
    opts = (type(opts) == "table") and opts or {}
    local def = PartyGridModel.DEFAULT_LAYOUT
    local orientation = (opts.orientation == "horizontal") and "horizontal" or "vertical"
    local defaultW = (orientation == "horizontal") and def.horizontalCellWidth or def.cellWidth
    local defaultH = (orientation == "horizontal") and def.horizontalCellHeight or def.cellHeight
    local cellW = math_floor(ClampNumber(opts.cellWidth, 88, 220, defaultW))
    local cellH = math_floor(ClampNumber(opts.cellHeight, 36, 88, defaultH))
    local gap = math_floor(ClampNumber(opts.gap, 1, 12, def.gap))
    local toolbarH = math_floor(ClampNumber(opts.toolbarHeight, 0, 28, def.toolbarHeight))
    local toolbarGap = (toolbarH > 0) and math_floor(ClampNumber(opts.toolbarGap, 0, 8, def.toolbarGap)) or 0
    local startY = -(toolbarH + toolbarGap)

    local slots = {}
    for i = 1, #PartyGridModel.SLOTS do
        local idx = i - 1
        local dx, dy
        if orientation == "horizontal" then
            dx = idx * (cellW + gap)
            dy = startY
        else
            dx = 0
            dy = startY - idx * (cellH + gap)
        end
        slots[i] = {
            index = i,
            unit = PartyGridModel.SLOTS[i],
            dx = dx,
            dy = dy,
            w = cellW,
            h = cellH,
        }
    end

    local gridW, gridH
    if orientation == "horizontal" then
        gridW = (#slots * cellW) + ((#slots - 1) * gap)
        gridH = cellH
    else
        gridW = cellW
        gridH = (#slots * cellH) + ((#slots - 1) * gap)
    end

    return {
        orientation = orientation,
        cellWidth = cellW,
        cellHeight = cellH,
        gap = gap,
        powerBarHeight = def.powerBarHeight,
        toolbarHeight = toolbarH,
        toolbarGap = toolbarGap,
        toolbarWidth = cellW, -- Exact match to cell width: zero ugly protrusion!
        gridWidth = gridW,
        gridHeight = gridH,
        totalWidth = gridW,
        totalHeight = toolbarH + toolbarGap + gridH,
        slots = slots,
    }
end

function PartyGridModel.EvaluateUnitVisual(snap, playerCtx, opts)
    if type(snap) ~= "table" or snap.exists == false then
        return {
            visible = false,
            unit = (type(snap) == "table" and snap.unit) or nil,
        }
    end

    local lockManaOpt = (type(opts) ~= "table") or (opts.lockMana ~= false)
    local showHealPredictOpt = (type(opts) ~= "table") or (opts.showHealPredict ~= false)
    local rfm = ns.Domain and ns.Domain.RaidFrameModel
    local connected = (snap.connected ~= false)
    local isGhost = (snap.ghost == true)
    local isDead = (snap.dead == true) or (snap.alive == false)
    local hasRes = (snap.hasIncomingRes == true)
    local inRange = (snap.inRange ~= false)
    local isAliveOnline = connected and (not isDead) and (not isGhost)

    local hpPct = nil
    if isAliveOnline then
        if type(snap.hpPct) == "number" and snap.hpPct == snap.hpPct then
            hpPct = math_floor(ClampNumber(snap.hpPct, 0, 100, 100) + 0.5)
        else
            hpPct = ComputePct(snap.hpCur, snap.hpMax)
        end
    else
        hpPct = 0
    end

    -- v6.16.0: Shapeshift Mana Bar Lock for Druid / Priest / Shaman
    local isManaLockClass = (type(snap.classFile) == "string") and (PartyGridModel.MANA_LOCK_CLASSES[snap.classFile] == true)
    local hasManaData = (type(snap.manaMax) == "number" and snap.manaMax > 0) or (snap.hasRawMana == true)
    local powerLockedToMana = lockManaOpt and isAliveOnline and isManaLockClass and (snap.powerType ~= 0) and hasManaData

    local powerPct
    if powerLockedToMana then
        powerPct = ComputePct(snap.manaCur, snap.manaMax)
    else
        powerPct = ComputePct(snap.powerCur, snap.powerMax)
    end
    local hpRatio = (type(hpPct) == "number") and (hpPct / 100) or 1.0
    local powerRatio = (type(powerPct) == "number") and (powerPct / 100) or 0.0

    -- v6.16.0: Pure non-secret incoming heal & absorb ratios (preview / non-secret fallback)
    local healPredictRatio = 0.0
    local absorbRatio = 0.0
    if showHealPredictOpt and isAliveOnline and type(snap.hpMax) == "number" and snap.hpMax > 0 then
        if type(snap.inHeal) == "number" and snap.inHeal == snap.inHeal and snap.inHeal > 0 then
            healPredictRatio = ClampNumber(snap.inHeal / snap.hpMax, 0, 1, 0)
        end
        if type(snap.absorb) == "number" and snap.absorb == snap.absorb and snap.absorb > 0 then
            absorbRatio = ClampNumber(snap.absorb / snap.hpMax, 0, 1, 0)
        end
    end

    local hpColor = PartyGridModel.GetClassColor(snap.classFile)
    local hpLossColor = PartyGridModel.GetLossColor(hpColor)
    local effectivePowerType = powerLockedToMana and 0 or snap.powerType
    local effectiveUsesMana = powerLockedToMana or (snap.usesMana == true)
    local powerColor = PartyGridModel.GetPowerColor(effectivePowerType, effectiveUsesMana)
    local powerLossColor = PartyGridModel.GetLossColor(powerColor)
    if not isAliveOnline then
        hpColor = { 0.22, 0.23, 0.27 }
        hpLossColor = { 0.10, 0.11, 0.14 }
        powerRatio = 0
        powerColor = { 0.16, 0.17, 0.20 }
        powerLossColor = { 0.08, 0.09, 0.11 }
    end

    -- Aura evaluations (strictly fail-closed when aurasReadable ~= true)
    local missingBuff = nil
    local dispel = nil
    local cornerAuras = {}
    local aurasReadable = (snap.aurasReadable == true)
    if aurasReadable and rfm then
        if connected and (not isDead) and (not isGhost) and type(rfm.EvaluateMissingPartyBuff) == "function" then
            local spec = (type(playerCtx) == "table") and playerCtx.partyBuffSpec or nil
            if spec then
                local isMissing = rfm.EvaluateMissingPartyBuff(
                    spec,
                    snap.helpfulAuras,
                    true,
                    { connected = connected, alive = not isDead, usesMana = snap.usesMana == true }
                )
                if isMissing == true then
                    missingBuff = {
                        label = spec.label or "버프",
                        icon = spec.icon,
                    }
                end
            end
        end
        if connected and (not isDead) and (not isGhost) and type(rfm.EvaluateDispellableDebuff) == "function" then
            local dispelSet = (type(playerCtx) == "table") and playerCtx.dispelSet or nil
            if dispelSet then
                local best = rfm.EvaluateDispellableDebuff(snap.harmfulAuras, dispelSet)
                if type(best) == "table" and best.dispelType then
                    dispel = {
                        type = best.dispelType,
                        label = best.label or best.dispelType,
                        color = best.color or { 0.20, 0.60, 1.00, 0.96 },
                        icon = best.icon,
                    }
                end
            end
        end
        if type(rfm.EvaluateCornerAuras) == "function" then
            cornerAuras = rfm.EvaluateCornerAuras(snap.helpfulAuras, 3) or {}
        end
    end

    -- Status tag precedence (Cell / DandersFrames clean look: hide 100% HP text so full-HP cells show crisp name only!)
    local statusText
    local statusKind = "hp"
    if not connected then
        statusText = "오프라인"
        statusKind = "offline"
    elseif isGhost then
        statusText = "유령"
        statusKind = "ghost"
    elseif isDead then
        statusText = hasRes and "부활중" or "사망"
        statusKind = hasRes and "rez" or "dead"
    elseif type(hpPct) == "number" then
        if hpPct >= 100 then
            statusText = ""
            statusKind = "full"
        else
            statusText = tostring(hpPct) .. "%"
            statusKind = (hpPct <= PartyGridModel.DEFAULT_LAYOUT.lowHpThresholdPct) and "low_hp" or "hp"
        end
    else
        statusText = ""
        statusKind = "unknown"
    end

    -- Border priority: Dispel > Aggro > LowHP (<=35%) > Target > Default (1px pure black)
    local threatStatus = (type(snap.threatStatus) == "number") and snap.threatStatus or 0
    local hasAggro = (threatStatus >= 2 and connected and (not isDead) and (not isGhost))
    local isLowHp = (connected and (not isDead) and (not isGhost) and type(hpPct) == "number"
        and hpPct <= PartyGridModel.DEFAULT_LAYOUT.lowHpThresholdPct)
    local borderKind = "default"
    local borderColor = PartyGridModel.BORDER_COLORS.default
    if dispel ~= nil then
        borderKind = "dispel"
        borderColor = dispel.color
    elseif hasAggro then
        borderKind = "aggro"
        borderColor = PartyGridModel.BORDER_COLORS.aggro
    elseif isLowHp then
        borderKind = "low_hp"
        borderColor = PartyGridModel.BORDER_COLORS.low_hp
    elseif snap.isTarget == true then
        borderKind = "target"
        borderColor = PartyGridModel.BORDER_COLORS.target
    end

    -- Low mana flag (healer / mana user <= 20%, including shapeshifted mana-locked hybrids)
    local lowMana = (isAliveOnline and effectiveUsesMana
        and type(powerPct) == "number" and powerPct <= PartyGridModel.DEFAULT_LAYOUT.lowManaThresholdPct)

    -- Opacity (Cell standard outOfRangeAlpha = 0.45)
    local alpha = 1.0
    if not connected then
        alpha = 0.45
    elseif isDead or isGhost then
        alpha = 0.58
    elseif not inRange then
        alpha = 0.45
    end

    local role = (type(snap.role) == "string" and PartyGridModel.ROLE_META[snap.role]) and snap.role or nil
    local roleInfo = role and PartyGridModel.ROLE_META[role] or nil

    local readyStatus = nil
    local readyMark = nil
    if snap.readyStatus == "ready" then
        readyStatus = "ready"
        readyMark = { text = "OK", color = { 0.36, 0.92, 0.56 } }
    elseif snap.readyStatus == "notready" then
        readyStatus = "notready"
        readyMark = { text = "X", color = { 0.96, 0.34, 0.34 } }
    elseif snap.readyStatus == "waiting" then
        readyStatus = "waiting"
        readyMark = { text = "?", color = { 0.96, 0.82, 0.32 } }
    end

    local raidTargetIndex = (type(snap.raidTargetIndex) == "number" and snap.raidTargetIndex >= 1 and snap.raidTargetIndex <= 8)
        and math_floor(snap.raidTargetIndex) or nil

    return {
        visible = true,
        unit = snap.unit,
        name = (type(snap.name) == "string" and snap.name ~= "") and snap.name or tostring(snap.unit or ""),
        classFile = snap.classFile,
        isLeader = snap.isLeader == true,
        role = role,
        roleTag = roleInfo and roleInfo.tag or nil,
        roleColor = roleInfo and roleInfo.color or nil,
        raidTargetIndex = raidTargetIndex,
        hasAggro = hasAggro,
        hasIncomingRes = hasRes,
        hpPct = hpPct,
        hpRatio = hpRatio,
        hpColor = hpColor,
        hpLossColor = hpLossColor,
        showHealPredict = showHealPredictOpt,
        healPredictRatio = healPredictRatio,
        absorbRatio = absorbRatio,
        powerLockedToMana = powerLockedToMana,
        powerPct = powerPct,
        powerRatio = powerRatio,
        powerColor = powerColor,
        powerLossColor = powerLossColor,
        lowMana = lowMana,
        statusText = statusText,
        statusKind = statusKind,
        borderKind = borderKind,
        borderColor = borderColor,
        missingBuff = missingBuff,
        dispel = dispel,
        cornerAuras = cornerAuras,
        readyStatus = readyStatus,
        readyMark = readyMark,
        alpha = alpha,
    }
end

function PartyGridModel.BuildPreviewSnapshots()
    return {
        {
            exists = true, unit = "player", name = "철벽전사", classFile = "WARRIOR", role = "TANK",
            isLeader = true, raidTargetIndex = 6, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 10000, hpMax = 10000, absorb = 2400, inHeal = 0, powerType = 1, usesMana = false, powerCur = 72, powerMax = 100,
            isTarget = false, threatStatus = 3, readyStatus = nil,
            helpfulAuras = {
                { spellId = 17, name = "신의 권능: 보호막", icon = "Interface\\Icons\\Spell_Holy_PowerWordShield" },
                { spellId = 139, name = "소생", icon = "Interface\\Icons\\Spell_Holy_Renew" },
            },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party1", name = "빛의사제", classFile = "PRIEST", role = "HEALER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 6400, hpMax = 8000, inHeal = 1400, absorb = 0, powerType = 0, usesMana = true, powerCur = 5800, powerMax = 8000,
            manaCur = 5800, manaMax = 8000,
            isTarget = true, threatStatus = 0, readyStatus = nil,
            helpfulAuras = { { spellId = 1243, name = "신의 권능: 인내", icon = "Interface\\Icons\\Spell_Holy_WordFortitude" } },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party2", name = "냉기법사", classFile = "MAGE", role = "DAMAGER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 2500, hpMax = 7500, inHeal = 2200, absorb = 1500, powerType = 0, usesMana = true, powerCur = 1200, powerMax = 8000,
            isTarget = false, threatStatus = 0, readyStatus = nil,
            helpfulAuras = {},
            harmfulAuras = { { dispelName = "Magic", name = "변이", icon = "Interface\\Icons\\Spell_Nature_Polymorph" } },
            aurasReadable = true,
        },
        {
            exists = true, unit = "party3", name = "암살도적", classFile = "ROGUE", role = "DAMAGER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = false,
            hpCur = 7200, hpMax = 7200, powerType = 3, usesMana = false, powerCur = 85, powerMax = 100,
            isTarget = false, threatStatus = 0, readyStatus = nil,
            helpfulAuras = { { spellId = 774, name = "회복", icon = "Interface\\Icons\\Spell_Nature_Rejuvenation" } },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party4", name = "야수냥꾼", classFile = "HUNTER", role = "DAMAGER",
            isLeader = false, connected = true, alive = false, dead = true, ghost = false, inRange = true,
            hasIncomingRes = true,
            hpCur = 0, hpMax = 7800, powerType = 0, usesMana = true, powerCur = 0, powerMax = 5000,
            isTarget = false, threatStatus = 0, readyStatus = nil,
            helpfulAuras = {}, harmfulAuras = {}, aurasReadable = true,
        },
    }
end

-- v7.0.0 (A10): Pure Party Click-Casting binding validator & class defaults
-- Invariant: NEVER allows overriding plain Left-Click ("1" with empty modifier) so targeting stays intact.
local VALID_CLICK_MODS = { [""] = true, shift = true, ctrl = true, alt = true }
local VALID_CLICK_BTNS = { ["1"] = true, ["2"] = true, ["3"] = true, ["4"] = true, ["5"] = true }
local VALID_CLICK_TYPES = { spell = true, macro = true }

PartyGridModel.DEFAULT_CLASS_CLICK_CAST = {
    PRIEST = {
        { button = "2", modifier = "",      actionType = "spell", value = "소생" },
        { button = "2", modifier = "shift", actionType = "spell", value = "신의 권능: 보호막" },
        { button = "2", modifier = "ctrl",  actionType = "spell", value = "마법 무효화" },
    },
    PALADIN = {
        { button = "2", modifier = "",      actionType = "spell", value = "빛의 섬광" },
        { button = "2", modifier = "shift", actionType = "spell", value = "정화" },
        { button = "2", modifier = "ctrl",  actionType = "spell", value = "보호의 축복" },
    },
    DRUID = {
        { button = "2", modifier = "",      actionType = "spell", value = "회복" },
        { button = "2", modifier = "shift", actionType = "spell", value = "재생" },
        { button = "2", modifier = "ctrl",  actionType = "spell", value = "독 해제" },
    },
    SHAMAN = {
        { button = "2", modifier = "",      actionType = "spell", value = "하급 치유의 물결" },
        { button = "2", modifier = "shift", actionType = "spell", value = "연쇄 치유" },
        { button = "2", modifier = "ctrl",  actionType = "spell", value = "독 정화" },
    },
    MAGE = {
        { button = "2", modifier = "shift", actionType = "spell", value = "저주 해제" },
    },
}

function PartyGridModel.ValidateClickCastBindings(bindings)
    local out = {}
    if type(bindings) ~= "table" then
        return out
    end
    local seenKey = {}
    for i = 1, #bindings do
        local b = bindings[i]
        if type(b) == "table" then
            local btn = tostring(b.button or "")
            local mod = tostring(b.modifier or "")
            local act = tostring(b.actionType or "spell")
            local val = (type(b.value) == "string") and b.value or ""
            if VALID_CLICK_BTNS[btn] and VALID_CLICK_MODS[mod] and VALID_CLICK_TYPES[act]
                and not (btn == "1" and mod == "")
                and val ~= "" and not string.find(val, "[\r\n]")
            then
                local prefix = (mod ~= "") and (mod .. "-") or ""
                local attrTypeKey = prefix .. "type" .. btn
                local attrValKey = prefix .. ((act == "macro") and ("macrotext" .. btn) or ("spell" .. btn))
                if not seenKey[attrTypeKey] then
                    seenKey[attrTypeKey] = true
                    out[#out + 1] = {
                        button = btn,
                        modifier = mod,
                        actionType = act,
                        value = val,
                        attrTypeKey = attrTypeKey,
                        attrValKey = attrValKey,
                    }
                end
            end
        end
    end
    return out
end

function PartyGridModel.GetDefaultClassClickCast(playerClass)
    if type(playerClass) ~= "string" then
        return {}
    end
    local raw = PartyGridModel.DEFAULT_CLASS_CLICK_CAST[playerClass]
    if type(raw) ~= "table" then
        return {}
    end
    return PartyGridModel.ValidateClickCastBindings(raw)
end
