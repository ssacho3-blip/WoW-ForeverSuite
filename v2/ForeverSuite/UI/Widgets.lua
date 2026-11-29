-- Module: UI/Widgets.lua
-- Responsibility: ForeverSuite v5.0 Unified Widget Factory ("Classic Gold RPG" & "Clean Dark Minimal").
--                 Zero raw CreateFrame styling in Features/; Surface Doctrine (L0 Floating HUD,
--                 L1 Quiet Card, L2 Sculpted 9-Slice Window/Popup); zero UI-Tooltip-Border smearing;
--                 12-layer 3D extruded Rounded418 satin arrow.
-- Layer: UI
local _, ns = ...
ns.UI = ns.UI or {}

local T = ns.UI.Tokens
local NS = ns.UI.NineSlice
local Draw = ns.UI.Draw
local Motion = ns.UI.Motion
local ipairs = ipairs
local tostring = tostring
local math_min = math.min
local math_max = math.max
local math_floor = math.floor
local math_cos = math.cos
local math_sin = math.sin
local math_pi = math.pi
local table_insert = table.insert
local pcall = pcall
local type = type

local Widgets = {}
ns.UI.Widgets = Widgets

local function ApplyGradientSafe(tex, orientation, minCol, maxCol)
    if not (tex and type(tex.SetGradient) == "function" and type(_G.CreateColor) == "function") then
        return false
    end
    local okC1, c1 = pcall(_G.CreateColor, minCol[1], minCol[2], minCol[3], minCol[4] or 1)
    local okC2, c2 = pcall(_G.CreateColor, maxCol[1], maxCol[2], maxCol[3], maxCol[4] or 1)
    if okC1 and okC2 and c1 and c2 then
        return pcall(tex.SetGradient, tex, orientation or "VERTICAL", c1, c2)
    end
    return false
end

-- Fixed B1: ALWAYS prime texture with pure white (1,1,1,1) before SetGradient so WoW does NOT square dark RGB values!
local function PaintGradientBg(tex, baseCol, loMult, hiMult)
    if not (tex and baseCol) then return false end
    local a = baseCol[4] or 1
    if a <= 0.02 then
        tex:SetColorTexture(baseCol[1], baseCol[2], baseCol[3], a)
        return false
    end
    local lo = loMult or 0.80
    local hi = hiMult or 1.24
    tex:SetColorTexture(1, 1, 1, 1)
    local ok = ApplyGradientSafe(tex, "VERTICAL",
        { baseCol[1] * lo, baseCol[2] * lo, baseCol[3] * lo, a },
        { math_min(1, baseCol[1] * hi), math_min(1, baseCol[2] * hi), math_min(1, baseCol[3] * hi), a }
    )
    if not ok then
        tex:SetColorTexture(baseCol[1], baseCol[2], baseCol[3], a)
    end
    return ok
end

local function PaintBox(frame, bgColor, borderColor, opts)
    opts = type(opts) == "table" and opts or {}
    if opts.radius and Draw and type(Draw.CreateRoundedFill) == "function" then
        local rf = Draw.CreateRoundedFill(frame, opts.radius, bgColor, { sublevel = opts.bgSublevel or -3 })
        frame._fsBg = rf and rf.midBand or frame:CreateTexture(nil, "BACKGROUND", nil, opts.bgSublevel or -2)
    else
        local bg = frame:CreateTexture(nil, "BACKGROUND", nil, opts.bgSublevel or -2)
        bg:SetAllPoints(frame)
        if opts.gradient and (bgColor[4] or 1) > 0.05 then
            PaintGradientBg(bg, bgColor, opts.loMult or 0.82, opts.hiMult or 1.22)
        else
            bg:SetColorTexture(bgColor[1], bgColor[2], bgColor[3], bgColor[4] or 1)
        end
        frame._fsBg = bg
    end

    if borderColor then
        if opts.radius and Draw and type(Draw.CreateRoundedBorder) == "function" then
            Draw.CreateRoundedBorder(frame, opts.radius, borderColor, { sublevel = (opts.bgSublevel or -3) - 1 })
        elseif Draw and type(Draw.CreateHairline) == "function" then
            Draw.CreateHairline(frame, borderColor)
        else
            local px = T.PixelSize(frame, 1)
            local bAlpha = borderColor[4] or 1
            local top = frame:CreateTexture(nil, "BORDER")
            top:SetHeight(px)
            top:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
            top:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
            top:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], bAlpha)

            local bottom = frame:CreateTexture(nil, "BORDER")
            bottom:SetHeight(px)
            bottom:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            bottom:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
            bottom:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], bAlpha)

            local left = frame:CreateTexture(nil, "BORDER")
            left:SetWidth(px)
            left:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
            left:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
            left:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], bAlpha)

            local right = frame:CreateTexture(nil, "BORDER")
            right:SetWidth(px)
            right:SetPoint("TOPRIGHT", frame, "TOPRIGHT", 0, 0)
            right:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", 0, 0)
            right:SetColorTexture(borderColor[1], borderColor[2], borderColor[3], bAlpha)

            frame._fsBorders = { top, bottom, left, right }
        end
    end
end


Widgets._ApplyGradientSafe = ApplyGradientSafe
Widgets._PaintGradientBg = PaintGradientBg
Widgets._PaintBox = PaintBox

function Widgets.SetBorderColor(frame, col)
    if not (frame and col) then
        return
    end
    if frame.__fsHairline and type(frame.__fsHairline.SetColor) == "function" then
        frame.__fsHairline:SetColor(col)
        return
    end
    if frame._fsBorders then
        local a = col[4] or 1
        for i = 1, #frame._fsBorders do
            frame._fsBorders[i]:SetColorTexture(col[1], col[2], col[3], a)
        end
    end
end

Widgets.ApplyGradient = ApplyGradientSafe
Widgets.PaintGradientBg = PaintGradientBg

-- Crisp double-bevel burnished gold corner trim (lightweight accent helper, zero SetBackdrop!)
function Widgets.ApplyGoldBorderChrome(frame, opts)
    if not frame or frame._fsGoldChrome then
        return frame
    end
    opts = type(opts) == "table" and opts or {}
    local cornerLen = opts.cornerSize or 7
    local gold = T.BORDER.GOLD
    local soft = T.BORDER.GOLD_SOFT
    local px = T.PixelSize(frame, 1)
    local px2 = T.PixelSize(frame, 2)

    Widgets.SetBorderColor(frame, { gold[1], gold[2], gold[3], opts.borderAlpha or 0.78 })

    local sheen = frame:CreateTexture(nil, "ARTWORK")
    sheen:SetHeight(px)
    sheen:SetPoint("TOPLEFT", frame, "TOPLEFT", px, -px)
    sheen:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -px, -px)
    sheen:SetColorTexture(1.0, 0.90, 0.56, 0.34)

    local innerB = frame:CreateTexture(nil, "ARTWORK")
    innerB:SetHeight(px)
    innerB:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", px, px)
    innerB:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -px, px)
    innerB:SetColorTexture(0.02, 0.02, 0.03, 0.70)

    local corners = {}
    local defs = {
        { "TOPLEFT",     cornerLen, px2, 0, 0 },
        { "TOPLEFT",     px2, cornerLen, 0, 0 },
        { "TOPRIGHT",    cornerLen, px2, 0, 0 },
        { "TOPRIGHT",    px2, cornerLen, 0, 0 },
        { "BOTTOMLEFT",  cornerLen, px2, 0, 0 },
        { "BOTTOMLEFT",  px2, cornerLen, 0, 0 },
        { "BOTTOMRIGHT", cornerLen, px2, 0, 0 },
        { "BOTTOMRIGHT", px2, cornerLen, 0, 0 },
    }
    for i = 1, #defs do
        local d = defs[i]
        local c = frame:CreateTexture(nil, "OVERLAY")
        c:SetSize(d[2], d[3])
        c:SetPoint(d[1], frame, d[1], d[4], d[5])
        c:SetColorTexture(gold[1], gold[2], gold[3], opts.cornerAlpha or 0.94)
        corners[i] = c
    end

    frame._fsGoldChrome = {
        sheen = sheen,
        innerB = innerB,
        corners = corners,
        soft = soft,
    }
    return frame
end

local _outlinedLabels = setmetatable({}, { __mode = "k" })

local function ResolveEffectiveOutline(baseFlags, minOutline)
    local bf = type(baseFlags) == "string" and baseFlags or ""
    if string.find(bf, "THICKOUTLINE", 1, true) then
        return bf
    end
    local target = (type(minOutline) == "string" and minOutline ~= "") and minOutline or "OUTLINE"
    if string.find(bf, target, 1, true) then
        return bf
    end
    if bf == "" then
        return target
    end
    return bf .. "," .. target
end

function Widgets.SyncLabelOutline(fs)
    if type(fs) ~= "table" or not fs._fsMinOutline or type(fs.SetFont) ~= "function" then
        return false
    end
    local roleObjName = T.GetFont(fs._fsFontRole or "body")
    local roleObj = roleObjName and _G[roleObjName]
    local path, sz, baseFlags
    if type(roleObj) == "table" and type(roleObj.GetFont) == "function" then
        local okR, rp, rs, rf = pcall(roleObj.GetFont, roleObj)
        if okR and type(rp) == "string" and type(rs) == "number" and rs > 0 then
            path, sz, baseFlags = rp, rs, rf
        end
    end
    if not path and type(fs.GetFont) == "function" then
        local okF, fp, fz, ff = pcall(fs.GetFont, fs)
        if okF and type(fp) == "string" and type(fz) == "number" and fz > 0 then
            path, sz, baseFlags = fp, fz, ff
        end
    end
    if path and sz then
        local effFlags = ResolveEffectiveOutline(baseFlags, fs._fsMinOutline)
        pcall(fs.SetFont, fs, path, fs._fsCustomSize or sz, effFlags)
        return true
    end
    return false
end

function Widgets.RefreshOutlinedLabels()
    local count = 0
    for fs in pairs(_outlinedLabels) do
        if Widgets.SyncLabelOutline(fs) then
            count = count + 1
        end
    end
    return count
end

function Widgets.Label(parent, text, role, color, opts)
    local fs = parent:CreateFontString(nil, "OVERLAY", T.GetFont(role or "body"))
    fs:SetText(tostring(text or ""))
    local c = color or T.TEXT.PRIMARY
    fs:SetTextColor(c[1], c[2], c[3], c[4] or 1)
    if type(fs.SetShadowColor) == "function" then
        fs:SetShadowColor(0, 0, 0, 0.95)
    end
    if type(fs.SetShadowOffset) == "function" then
        fs:SetShadowOffset(1, -1)
    end
    if type(fs.SetSpacing) == "function" then
        local isHeading = (role == "title" or role == "heading")
        local defaultSp = isHeading and ((T.SPACING and T.SPACING.TITLE) or 2) or ((T.SPACING and T.SPACING.BODY) or 3)
        local sp = (type(opts) == "table" and type(opts.spacing) == "number") and opts.spacing or defaultSp
        pcall(fs.SetSpacing, fs, sp)
    end
    if type(opts) == "table" then
        if opts.justifyH and type(fs.SetJustifyH) == "function" then
            fs:SetJustifyH(opts.justifyH)
        end
        if opts.wordWrap ~= nil and type(fs.SetWordWrap) == "function" then
            fs:SetWordWrap(opts.wordWrap)
        end
        if opts.outline and type(fs.SetFont) == "function" then
            fs._fsFontRole = role or "body"
            fs._fsMinOutline = type(opts.outline) == "string" and opts.outline or "OUTLINE"
            fs._fsCustomSize = opts.fontSize
            _outlinedLabels[fs] = true
            Widgets.SyncLabelOutline(fs)
        end
    end
    return fs
end

-- Explicit non-hooked Korean text shrink-to-fit (<= 4 iterations, min font floor, overflow flag; ZERO hooksecurefunc)
function Widgets.SetTextFit(fs, maxW, maxFont, minFont, maxIters)
    if not fs or fs._fsFitting then
        return maxFont or 13, 0, false
    end
    fs._fsFitting = true
    local capW = tonumber(maxW) or (type(fs.GetWidth) == "function" and fs:GetWidth()) or 160
    if capW <= 0 then capW = 160 end
    local hi = tonumber(maxFont) or 14
    local lo = tonumber(minFont) or 10
    if lo > hi then lo = hi end
    local limit = math_min(4, math_max(1, tonumber(maxIters) or 4))

    local path, _, flags = "Fonts\\2002.TTF", hi, ""
    if type(fs.GetFont) == "function" then
        local okF, p, _, fl = pcall(fs.GetFont, fs)
        if okF and type(p) == "string" and p ~= "" then
            path = p
            flags = fl or ""
        end
    end

    local curSz = hi
    local iters = 0
    local overflowed = false
    for i = 1, limit do
        iters = i
        if type(fs.SetFont) == "function" then
            pcall(fs.SetFont, fs, path, curSz, flags)
        end
        local sw = (type(fs.GetStringWidth) == "function" and fs:GetStringWidth()) or 0
        if sw <= capW then
            overflowed = false
            break
        end
        if curSz <= lo or i == limit then
            overflowed = (sw > capW)
            break
        end
        curSz = math_max(lo, curSz - 1)
    end
    fs._fsFitting = nil
    return curSz, iters, overflowed
end
