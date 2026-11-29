-- Module: UI/Widgets/Arrow3D.lua
-- Responsibility: Strangler Fig UI primitive slice (Arrow3D) attached to ns.UI.Widgets.
-- Layer: UI
local _, ns = ...
local T = ns.UI.Tokens
local NS = ns.UI.NineSlice
local Draw = ns.UI.Draw
local Motion = ns.UI.Motion
local Widgets = ns.UI.Widgets
local ApplyGradientSafe = Widgets._ApplyGradientSafe
local PaintGradientBg = Widgets._PaintGradientBg
local PaintBox = Widgets._PaintBox
local ipairs = ipairs
local pairs = pairs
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

-- Legacy fallback 3-layer procedural rotating 360° arrow (kept for gold_classic style & backwards compatibility)
function Widgets.GoldArrow(parent, size)
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(size or 30, size or 30)
    local parts = {}
    local scale = (size or 30) / 64
    local segments = {
        { 0,  -7, 9, 38, 0 },
        { -9, 12, 9, 30, -math_pi / 4 },
        { 9,  12, 9, 30,  math_pi / 4 },
    }
    for layer = 1, 3 do
        local pad = (layer == 1 and 7) or (layer == 2 and 4) or 0
        for _, p in ipairs(segments) do
            local t = holder:CreateTexture(nil, "ARTWORK", nil, layer - 1)
            t:SetTexture("Interface\\Buttons\\WHITE8X8")
            t:SetSize((p[3] + pad) * scale, (p[4] + pad) * scale)
            parts[#parts + 1] = {
                texture = t,
                x = p[1] * scale,
                y = p[2] * scale,
                rotation = p[5],
                layer = layer,
            }
        end
    end
    holder._parts = parts
    holder._angle = 0

    function holder:SetDirection(angle)
        local a = (type(angle) == "number") and angle or 0
        self._angle = a
        local ca, sa = math_cos(a), math_sin(a)
        for _, p in ipairs(self._parts) do
            local tx = p.x * ca - p.y * sa
            local ty = p.x * sa + p.y * ca
            p.texture:ClearAllPoints()
            p.texture:SetPoint("CENTER", self, "CENTER", tx, ty)
            if type(p.texture.SetRotation) == "function" then
                pcall(p.texture.SetRotation, p.texture, p.rotation + a)
            end
        end
    end

    function holder:SetFillColor(r, g, b)
        for _, p in ipairs(self._parts) do
            if type(p.texture.SetVertexColor) == "function" then
                if p.layer == 1 then
                    p.texture:SetVertexColor(0.035, 0.028, 0.018, 1)
                elseif p.layer == 2 then
                    p.texture:SetVertexColor(0.831, 0.686, 0.216, 1)
                else
                    p.texture:SetVertexColor(r or 0.20, g or 0.96, b or 0.25, 1)
                end
            end
        end
    end

    holder:SetFillColor(0.20, 0.96, 0.25)
    holder:SetDirection(0)
    holder:Hide()
    return holder
end

-- 12-Layer 3D Extruded Satin Rounded418 Navigation Arrow (GodJohnson RoundedArrowArt418 algorithm, zero taint)
local ARROW_418_DIR = ((_G.ForeverSuiteMedia and type(_G.ForeverSuiteMedia.mediaRoot) == "string" and _G.ForeverSuiteMedia.mediaRoot)
    or "Interface\\AddOns\\ForeverSuite_Media_Assets\\") .. "Arrows\\Rounded418\\"
local ARROW_418_DESIGNS = {
    roundedClassic = true,
    roundedWedge   = true,
    roundedCompass = true,
}
local ARROW_418_CORNERS = {
    { -0.5,  0.5 },
    { -0.5, -0.5 },
    {  0.5,  0.5 },
    {  0.5, -0.5 },
}
local ARROW_418_ORIGINS = {
    { -1,  1 },
    { -1, -1 },
    {  1,  1 },
    {  1, -1 },
}

function Widgets.Rounded3DArrow(parent, size)
    local sz = size or 74
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetSize(sz, sz)
    holder._size = sz
    holder._design = "roundedClassic"
    holder._angle = 0
    holder._r, holder._g, holder._b = 0.22, 0.96, 0.34
    holder._tilt = 0.52
    holder._depthRatio = 0.055
    holder._layers = {}

    local function AddLayer(part, z, scale, shade, sublevel, drawLayer)
        local tex = holder:CreateTexture(nil, drawLayer or "ARTWORK", nil, sublevel)
        tex:SetSize(sz, sz)
        tex:SetPoint("CENTER", holder, "CENTER", 0, 0)
        holder._layers[#holder._layers + 1] = {
            tex   = tex,
            part  = part,
            z     = z,
            scale = scale,
            shade = shade,
        }
    end

    -- 10 depth-extruded side slices (bottom -> top)
    for k = 0, 9 do
        local t = k / 10
        local scale = 0.986 + 0.014 * math_sin(t * math_pi * 0.73)
        local shade = 0.29 + 0.18 * (t ^ 0.8)
        AddLayer("side", -1 + t, scale, shade, k - 5, "ARTWORK")
    end
    -- Layer 11: Satin face
    AddLayer("face", 0, 1.0, 1.0, 6, "ARTWORK")
    -- Layer 12: Specular shine highlight
    AddLayer("shine", 0, 1.0, 1.0, 7, "OVERLAY")

    function holder:SetDesign(designKey)
        local key = ARROW_418_DESIGNS[designKey] and designKey or "roundedClassic"
        self._design = key
        for i = 1, #self._layers do
            local L = self._layers[i]
            local path = ARROW_418_DIR .. key .. "-" .. L.part .. ".tga"
            if type(L.tex.SetTexture) == "function" then
                pcall(L.tex.SetTexture, L.tex, path)
            end
        end
        return key
    end

    function holder:SetColor(r, g, b)
        self._r = r or 0.22
        self._g = g or 0.96
        self._b = b or 0.34
        for i = 1, #self._layers do
            local L = self._layers[i]
            if type(L.tex.SetVertexColor) == "function" then
                if L.part == "shine" then
                    pcall(L.tex.SetVertexColor, L.tex, 0.95, 0.99, 0.99, 0.92)
                else
                    local s = L.shade or 1
                    pcall(L.tex.SetVertexColor, L.tex, self._r * s, self._g * s, self._b * s, 1)
                end
            end
        end
    end

    function holder:SetDirection(angle)
        local a = (type(angle) == "number") and angle or 0
        self._angle = a
        local ca, sa = math_cos(a), math_sin(a)
        local curSz = self._size or 74
        local tilt = self._tilt or 0.52
        local depth = curSz * (self._depthRatio or 0.055)
        for i = 1, #self._layers do
            local L = self._layers[i]
            local tex = L.tex
            local half = curSz * 0.5 * (L.scale or 1)
            local zOff = depth * (L.z or 0)
            if type(tex.SetVertexOffset) == "function" then
                for j = 1, 4 do
                    local c = ARROW_418_CORNERS[j]
                    local o = ARROW_418_ORIGINS[j]
                    local x = c[1] * curSz * (L.scale or 1)
                    local y = c[2] * curSz * (L.scale or 1)
                    local rx = x * ca - y * sa
                    local ry = (x * sa + y * ca) * tilt + zOff
                    pcall(tex.SetVertexOffset, tex, j, rx - (o[1] * curSz * 0.5), ry - (o[2] * curSz * 0.5))
                end
            else
                -- Graceful planar fallback for headless mocks / engines without SetVertexOffset
                tex:ClearAllPoints()
                tex:SetSize(half * 2, half * 2)
                tex:SetPoint("CENTER", self, "CENTER", 0, zOff)
                if type(tex.SetRotation) == "function" then
                    pcall(tex.SetRotation, tex, a)
                end
            end
        end
    end

    function holder:Render(angle, r, g, b)
        if r and g and b then
            self:SetColor(r, g, b)
        end
        self:SetDirection(angle)
    end

    holder:SetDesign("roundedClassic")
    holder:SetColor(0.22, 0.96, 0.34)
    holder:SetDirection(0)
    holder:Hide()
    return holder
end
