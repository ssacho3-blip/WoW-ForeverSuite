-- Module: Domain/PartyGridModel.lua
-- Responsibility: Pure domain rules for ForeverSuite v6.13.0 Cell/IRF3-style Independent Party Grid HUD:
--                 5-slot (player, party1..party4) vertical/horizontal grid geometry with docked mini toolbar,
--                 class-colored health/power visual model, border priority (dispel > aggro > lowHP > target > default),
--                 status tag precedence (offline > ghost > dead > rez > hp%), Secret-safe unknown fallback,
--                 and deterministic 5-man preview snapshots.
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
    cellHeight = 46,
    horizontalCellWidth = 112,
    gap = 4,
    powerBarHeight = 5,
    toolbarHeight = 22,
    toolbarGap = 4,
    lowHpThresholdPct = 35,
    lowManaThresholdPct = 20,
}

PartyGridModel.CLASS_COLORS = {
    WARRIOR = { 0.78, 0.61, 0.43 },
    PALADIN = { 0.96, 0.55, 0.73 },
    HUNTER  = { 0.67, 0.83, 0.45 },
    ROGUE   = { 1.00, 0.96, 0.41 },
    PRIEST  = { 0.95, 0.96, 0.98 },
    SHAMAN  = { 0.00, 0.44, 0.87 },
    MAGE    = { 0.25, 0.78, 0.92 },
    WARLOCK = { 0.53, 0.53, 0.93 },
    DRUID   = { 1.00, 0.49, 0.04 },
}

PartyGridModel.POWER_COLORS = {
    [0] = { 0.16, 0.52, 0.96 }, -- Mana
    [1] = { 0.86, 0.22, 0.22 }, -- Rage
    [2] = { 0.96, 0.54, 0.18 }, -- Focus
    [3] = { 0.96, 0.84, 0.22 }, -- Energy
}

PartyGridModel.BORDER_COLORS = {
    default = { 0.08, 0.09, 0.12, 0.96 },
    target  = { 0.98, 0.88, 0.46, 0.98 },
    low_hp  = { 0.94, 0.22, 0.22, 0.98 },
    aggro   = { 1.00, 0.34, 0.12, 1.00 },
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
    return { 0.32, 0.54, 0.78 }
end

function PartyGridModel.GetPowerColor(powerType, usesMana)
    if type(powerType) == "number" and PartyGridModel.POWER_COLORS[powerType] then
        local c = PartyGridModel.POWER_COLORS[powerType]
        return { c[1], c[2], c[3] }
    end
    if usesMana then
        return { 0.16, 0.52, 0.96 }
    end
    return { 0.48, 0.54, 0.64 }
end

function PartyGridModel.ComputeGridGeometry(opts)
    opts = (type(opts) == "table") and opts or {}
    local def = PartyGridModel.DEFAULT_LAYOUT
    local orientation = (opts.orientation == "horizontal") and "horizontal" or "vertical"
    local defaultW = (orientation == "horizontal") and def.horizontalCellWidth or def.cellWidth
    local cellW = math_floor(ClampNumber(opts.cellWidth, 84, 220, defaultW))
    local cellH = math_floor(ClampNumber(opts.cellHeight, 32, 84, def.cellHeight))
    local gap = math_floor(ClampNumber(opts.gap, 1, 16, def.gap))
    local toolbarH = math_floor(ClampNumber(opts.toolbarHeight, 0, 36, def.toolbarHeight))
    local toolbarGap = (toolbarH > 0) and math_floor(ClampNumber(opts.toolbarGap, 0, 12, def.toolbarGap)) or 0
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
        toolbarHeight = toolbarH,
        toolbarGap = toolbarGap,
        toolbarWidth = math_max(cellW, 152),
        gridWidth = gridW,
        gridHeight = gridH,
        totalWidth = math_max(gridW, 152),
        totalHeight = toolbarH + toolbarGap + gridH,
        slots = slots,
    }
end

function PartyGridModel.EvaluateUnitVisual(snap, playerCtx)
    if type(snap) ~= "table" or snap.exists == false then
        return {
            visible = false,
            unit = (type(snap) == "table" and snap.unit) or nil,
        }
    end

    local rfm = ns.Domain and ns.Domain.RaidFrameModel
    local connected = (snap.connected ~= false)
    local isGhost = (snap.ghost == true)
    local isDead = (snap.dead == true) or (snap.alive == false)
    local hasRes = (snap.hasIncomingRes == true)
    local inRange = (snap.inRange ~= false)

    local hpPct = nil
    if not isDead and not isGhost and connected then
        if type(snap.hpPct) == "number" and snap.hpPct == snap.hpPct then
            hpPct = math_floor(ClampNumber(snap.hpPct, 0, 100, 100) + 0.5)
        else
            hpPct = ComputePct(snap.hpCur, snap.hpMax)
        end
    else
        hpPct = 0
    end

    local powerPct = ComputePct(snap.powerCur, snap.powerMax)
    local hpRatio = (type(hpPct) == "number") and (hpPct / 100) or 1.0
    local powerRatio = (type(powerPct) == "number") and (powerPct / 100) or 0.0

    local hpColor = PartyGridModel.GetClassColor(snap.classFile)
    if (not connected) or isDead or isGhost then
        hpColor = { 0.24, 0.25, 0.29 }
    end
    local powerColor = PartyGridModel.GetPowerColor(snap.powerType, snap.usesMana == true)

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

    -- Status tag precedence: Offline > Ghost > Dead > Incoming Res > HP% > Unknown(?)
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
        statusText = tostring(hpPct) .. "%"
        statusKind = (hpPct <= PartyGridModel.DEFAULT_LAYOUT.lowHpThresholdPct) and "low_hp" or "hp"
    else
        statusText = "?"
        statusKind = "unknown"
    end

    -- Border priority: Dispel > Aggro > LowHP (<=35%) > Target > Default
    local threatStatus = (type(snap.threatStatus) == "number") and snap.threatStatus or 0
    local isLowHp = (connected and (not isDead) and (not isGhost) and type(hpPct) == "number"
        and hpPct <= PartyGridModel.DEFAULT_LAYOUT.lowHpThresholdPct)
    local borderKind = "default"
    local borderColor = PartyGridModel.BORDER_COLORS.default
    if dispel ~= nil then
        borderKind = "dispel"
        borderColor = dispel.color
    elseif threatStatus >= 2 and connected and (not isDead) then
        borderKind = "aggro"
        borderColor = PartyGridModel.BORDER_COLORS.aggro
    elseif isLowHp then
        borderKind = "low_hp"
        borderColor = PartyGridModel.BORDER_COLORS.low_hp
    elseif snap.isTarget == true then
        borderKind = "target"
        borderColor = PartyGridModel.BORDER_COLORS.target
    end

    -- Low mana flag (healer / mana user <= 20%)
    local lowMana = (connected and (not isDead) and (not isGhost) and snap.usesMana == true
        and type(powerPct) == "number" and powerPct <= PartyGridModel.DEFAULT_LAYOUT.lowManaThresholdPct)

    -- Opacity
    local alpha = 1.0
    if not connected then
        alpha = 0.45
    elseif isDead or isGhost then
        alpha = 0.55
    elseif not inRange then
        alpha = 0.48
    end

    local roleInfo = (type(snap.role) == "string") and PartyGridModel.ROLE_META[snap.role] or nil
    local readyMark = nil
    if snap.readyStatus == "ready" then
        readyMark = { text = "OK", color = { 0.36, 0.92, 0.56 } }
    elseif snap.readyStatus == "notready" then
        readyMark = { text = "X", color = { 0.96, 0.34, 0.34 } }
    elseif snap.readyStatus == "waiting" then
        readyMark = { text = "?", color = { 0.96, 0.82, 0.32 } }
    end

    return {
        visible = true,
        unit = snap.unit,
        name = (type(snap.name) == "string" and snap.name ~= "") and snap.name or tostring(snap.unit or ""),
        classFile = snap.classFile,
        isLeader = snap.isLeader == true,
        roleTag = roleInfo and roleInfo.tag or nil,
        roleColor = roleInfo and roleInfo.color or nil,
        hpPct = hpPct,
        hpRatio = hpRatio,
        hpColor = hpColor,
        powerPct = powerPct,
        powerRatio = powerRatio,
        powerColor = powerColor,
        lowMana = lowMana,
        statusText = statusText,
        statusKind = statusKind,
        borderKind = borderKind,
        borderColor = borderColor,
        missingBuff = missingBuff,
        dispel = dispel,
        cornerAuras = cornerAuras,
        readyMark = readyMark,
        alpha = alpha,
    }
end

function PartyGridModel.BuildPreviewSnapshots()
    return {
        {
            exists = true, unit = "player", name = "철벽전사", classFile = "WARRIOR", role = "TANK",
            isLeader = true, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 9200, hpMax = 10000, powerType = 1, usesMana = false, powerCur = 65, powerMax = 100,
            isTarget = false, threatStatus = 3, readyStatus = "ready",
            helpfulAuras = { { spellId = 17, name = "신의 권능: 보호막" }, { spellId = 139, name = "소생" } },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party1", name = "빛의사제", classFile = "PRIEST", role = "HEALER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 7400, hpMax = 8000, powerType = 0, usesMana = true, powerCur = 6400, powerMax = 8000,
            isTarget = true, threatStatus = 0, readyStatus = "ready",
            helpfulAuras = { { spellId = 1243, name = "신의 권능: 인내" } },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party2", name = "냉기법사", classFile = "MAGE", role = "DAMAGER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = true,
            hpCur = 2400, hpMax = 7500, powerType = 0, usesMana = true, powerCur = 1200, powerMax = 8000,
            isTarget = false, threatStatus = 0, readyStatus = "waiting",
            helpfulAuras = {},
            harmfulAuras = { { dispelName = "Magic", name = "변이", icon = "Interface\\Icons\\Spell_Nature_Polymorph" } },
            aurasReadable = true,
        },
        {
            exists = true, unit = "party3", name = "암살도적", classFile = "ROGUE", role = "DAMAGER",
            isLeader = false, connected = true, alive = true, dead = false, ghost = false, inRange = false,
            hpCur = 6800, hpMax = 7200, powerType = 3, usesMana = false, powerCur = 80, powerMax = 100,
            isTarget = false, threatStatus = 0, readyStatus = nil,
            helpfulAuras = { { spellId = 774, name = "회복" } },
            harmfulAuras = {}, aurasReadable = true,
        },
        {
            exists = true, unit = "party4", name = "야수냥꾼", classFile = "HUNTER", role = "DAMAGER",
            isLeader = false, connected = true, alive = false, dead = true, ghost = false, inRange = true,
            hpCur = 0, hpMax = 7800, powerType = 0, usesMana = true, powerCur = 0, powerMax = 5000,
            isTarget = false, threatStatus = 0, readyStatus = "notready",
            helpfulAuras = {}, harmfulAuras = {}, aurasReadable = true,
        },
    }
end
