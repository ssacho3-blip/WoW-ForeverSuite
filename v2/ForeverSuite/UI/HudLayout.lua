-- Module: UI/HudLayout.lua
-- Responsibility: Unified L0/L1 HUD anchor registry, /fs move drag-overlay unlock, 4px grid snap,
--                 per-HUD selection, 4-way nudge, per-HUD scale (70%-150%), live overlap detection,
--                 and 1-click Auto-Separate Overlaps.
-- Layer: UI
local _, ns = ...
ns.UI = ns.UI or {}

local T = ns.UI.Tokens
local pairs = pairs
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local math_max = math.max
local math_min = math.min

local GRID_STEP = 4
local SCALE_MIN = 0.60
local SCALE_MAX = 1.50
local GLOBAL_SCALE_MIN = 0.60
local GLOBAL_SCALE_MAX = 1.50
local EFFECTIVE_SCALE_MIN = 0.50
local EFFECTIVE_SCALE_MAX = 1.80

local HudLayout = {
    unlocked = false,
    registry = {},
    selectedId = nil,
    overlapMap = {},
    controlBar = nil,
}
ns.UI.HudLayout = HudLayout

local function Snap(v)
    return math_floor(((v or 0) / GRID_STEP) + 0.5) * GRID_STEP
end

local function ClampScale(s)
    local n = tonumber(s) or 1.0
    if n < SCALE_MIN then n = SCALE_MIN end
    if n > SCALE_MAX then n = SCALE_MAX end
    return math_floor(n * 100 + 0.5) / 100
end

local function ClampGlobalScale(s)
    local n = tonumber(s) or 1.0
    if n < GLOBAL_SCALE_MIN then n = GLOBAL_SCALE_MIN end
    if n > GLOBAL_SCALE_MAX then n = GLOBAL_SCALE_MAX end
    return math_floor(n * 100 + 0.5) / 100
end

local function ClampEffectiveScale(s)
    local n = tonumber(s) or 1.0
    if n < EFFECTIVE_SCALE_MIN then n = EFFECTIVE_SCALE_MIN end
    if n > EFFECTIVE_SCALE_MAX then n = EFFECTIVE_SCALE_MAX end
    return math_floor(n * 100 + 0.5) / 100
end

function HudLayout:GetGlobalScale()
    local raw = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "hudScale")
    return ClampGlobalScale(raw or 1.0)
end

local function GetEffectiveScaleForAnchor(anchor)
    local perHud = (type(anchor) == "table" and tonumber(anchor.scale)) or 1.0
    return ClampEffectiveScale(ClampScale(perHud) * HudLayout:GetGlobalScale())
end

function HudLayout:IsAllHudsEnabled()
    if ns.Api and ns.Api.ProfileStore then
        return ns.Api.ProfileStore:Get("ui", "showHuds") ~= false
    end
    return true
end

function HudLayout:IsHudHidden(id)
    if self.unlocked then
        return false
    end
    if not self:IsAllHudsEnabled() then
        return true
    end
    local a = self:GetEffectiveAnchor(id)
    return (a and a.hidden == true) and true or false
end

function HudLayout:IsHudIndividuallyHidden(id)
    local a = self:GetEffectiveAnchor(id)
    return (a and a.hidden == true) and true or false
end

local function GetViewportSize()
    local w = (_G.UIParent and type(_G.UIParent.GetWidth) == "function") and _G.UIParent:GetWidth() or 1366
    local h = (_G.UIParent and type(_G.UIParent.GetHeight) == "function") and _G.UIParent:GetHeight() or 768
    if type(w) ~= "number" or w <= 0 then w = 1366 end
    if type(h) ~= "number" or h <= 0 then h = 768 end
    return w, h
end

local function GetScaleRatioToUIParent(frame)
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local uiScale = 1.0
    if _G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function" then
        local okU, u = pcall(_G.UIParent.GetEffectiveScale, _G.UIParent)
        if okU and (not (isSec and isSec(u))) and type(u) == "number" and u > 0 then
            uiScale = u
        end
    end
    local fScale = nil
    if frame and type(frame.GetEffectiveScale) == "function" then
        local okF, s = pcall(frame.GetEffectiveScale, frame)
        if okF and (not (isSec and isSec(s))) and type(s) == "number" and s > 0 then
            fScale = s
        end
    end
    if type(uiScale) == "number" and uiScale > 0 and type(fScale) == "number" and fScale > 0 then
        local ratio = fScale / uiScale
        -- In headless mock where GetEffectiveScale always returns 1.0, respect applied _fsHudScale
        if ratio == 1.0 and type(frame._fsHudScale) == "number" and frame._fsHudScale > 0 then
            return frame._fsHudScale
        end
        return ratio
    end
    return (frame and type(frame._fsHudScale) == "number" and frame._fsHudScale > 0) and frame._fsHudScale or 1.0
end

local function ResolveAnchorRect(frame, anchor, useFallbackOnly)
    local liveScale = GetScaleRatioToUIParent(frame)
    if (not useFallbackOnly) and type(frame.GetLeft) == "function" and type(frame.GetRight) == "function"
        and type(frame.GetBottom) == "function" and type(frame.GetTop) == "function"
    then
        local l, r, b, t = frame:GetLeft(), frame:GetRight(), frame:GetBottom(), frame:GetTop()
        if type(l) == "number" and type(r) == "number" and type(b) == "number" and type(t) == "number" and r > l and t > b then
            return { left = l * liveScale, right = r * liveScale, bottom = b * liveScale, top = t * liveScale }
        end
    end
    local scale = GetEffectiveScaleForAnchor(anchor)
    local sw, sh = GetViewportSize()
    local w = ((type(frame.GetWidth) == "function" and frame:GetWidth()) or 120) * scale
    local h = ((type(frame.GetHeight) == "function" and frame:GetHeight()) or 26) * scale
    local pt = (type(anchor) == "table" and anchor.point) or "CENTER"
    local rp = (type(anchor) == "table" and anchor.relPoint) or pt
    local ox = ((type(anchor) == "table" and tonumber(anchor.x)) or 0) * scale
    local oy = ((type(anchor) == "table" and tonumber(anchor.y)) or 0) * scale
    local ax, ay = sw * 0.5, sh * 0.5
    if rp == "TOPLEFT" then ax, ay = 0, sh
    elseif rp == "TOP" then ax, ay = sw * 0.5, sh
    elseif rp == "TOPRIGHT" then ax, ay = sw, sh
    elseif rp == "LEFT" then ax, ay = 0, sh * 0.5
    elseif rp == "RIGHT" then ax, ay = sw, sh * 0.5
    elseif rp == "BOTTOMLEFT" then ax, ay = 0, 0
    elseif rp == "BOTTOM" then ax, ay = sw * 0.5, 0
    elseif rp == "BOTTOMRIGHT" then ax, ay = sw, 0
    end
    local tx, ty = ax + ox, ay + oy
    local left, right, bottom, top
    if pt == "TOPLEFT" then left, top = tx, ty; right, bottom = tx + w, ty - h
    elseif pt == "TOP" then left, right, top, bottom = tx - w * 0.5, tx + w * 0.5, ty, ty - h
    elseif pt == "TOPRIGHT" then right, top = tx, ty; left, bottom = tx - w, ty - h
    elseif pt == "LEFT" then left, right, bottom, top = tx, tx + w, ty - h * 0.5, ty + h * 0.5
    elseif pt == "RIGHT" then left, right, bottom, top = tx - w, tx, ty - h * 0.5, ty + h * 0.5
    elseif pt == "BOTTOMLEFT" then left, bottom = tx, ty; right, top = tx + w, ty + h
    elseif pt == "BOTTOM" then left, right, bottom, top = tx - w * 0.5, tx + w * 0.5, ty, ty + h
    elseif pt == "BOTTOMRIGHT" then right, bottom = tx, ty; left, top = tx - w, ty + h
    else left, right, bottom, top = tx - w * 0.5, tx + w * 0.5, ty - h * 0.5, ty + h * 0.5
    end
    -- Clamp simulated rect to viewport bounds matching SetClampedToScreen(true)
    if left < 0 then right = right - left; left = 0 end
    if right > sw then left = left - (right - sw); right = sw end
    if bottom < 0 then top = top - bottom; bottom = 0 end
    if top > sh then bottom = bottom - (top - sh); top = sh end
    return { left = left, right = right, bottom = bottom, top = top }
end

local VALID_ANCHOR_POINTS = {
    TOPLEFT = true, TOP = true, TOPRIGHT = true,
    LEFT = true, CENTER = true, RIGHT = true,
    BOTTOMLEFT = true, BOTTOM = true, BOTTOMRIGHT = true,
}

local function SanitizeAnchorPoint(pt, fallback)
    if type(pt) == "string" and VALID_ANCHOR_POINTS[pt] then
        return pt
    end
    return (type(fallback) == "string" and VALID_ANCHOR_POINTS[fallback]) and fallback or "CENTER"
end

function HudLayout:GetEffectiveAnchor(id)
    local rec = self.registry[id]
    if not rec then return nil end
    local saved = ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout(id)
    local src = (type(saved) == "table" and type(saved.point) == "string" and VALID_ANCHOR_POINTS[saved.point])
        and saved or rec.defaultAnchor
    local defPt = SanitizeAnchorPoint(rec.defaultAnchor and rec.defaultAnchor.point, "CENTER")
    local pt = SanitizeAnchorPoint(src and src.point, defPt)
    local relPt = SanitizeAnchorPoint(src and src.relPoint, pt)
    local rawX = (type(src.x) == "number" and src.x == src.x and math.abs(src.x) ~= math.huge) and src.x or 0
    local rawY = (type(src.y) == "number" and src.y == src.y and math.abs(src.y) ~= math.huge) and src.y or 0
    return {
        point = pt,
        relPoint = relPt,
        x = Snap(rawX),
        y = Snap(rawY),
        scale = ClampScale(src.scale or 1.0),
        hidden = (type(src) == "table" and src.hidden == true) and true or false,
    }
end

local function ReadLiveBlizzRect(frame)
    if type(frame) ~= "table" or type(frame.GetLeft) ~= "function" or type(frame.GetRight) ~= "function"
        or type(frame.GetBottom) ~= "function" or type(frame.GetTop) ~= "function"
    then
        return nil
    end
    local okL, l = pcall(frame.GetLeft, frame)
    local okR, r = pcall(frame.GetRight, frame)
    local okB, b = pcall(frame.GetBottom, frame)
    local okT, t = pcall(frame.GetTop, frame)
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local valid = okL and okR and okB and okT
        and type(l) == "number" and type(r) == "number" and type(b) == "number" and type(t) == "number"
        and (not (isSec and (isSec(l) or isSec(r) or isSec(b) or isSec(t))))
        and r > l and t > b
    if not valid then
        return nil
    end
    local scale = GetScaleRatioToUIParent(frame)
    return { left = l * scale, right = r * scale, bottom = b * scale, top = t * scale }
end

local function GetBlizzardProtectedRects()
    local sw, sh = GetViewportSize()
    local out = {}
    local mmRect = ReadLiveBlizzRect(_G.MinimapCluster or _G.Minimap)
        or { left = sw - 256, right = sw, bottom = sh - 212, top = sh }
    out[#out + 1] = { id = "BlizzMinimap", rect = mmRect }
    local liveBuff = ReadLiveBlizzRect(_G.BuffFrame)
    local buffRect = (liveBuff and (liveBuff.right - liveBuff.left) >= 40 and (liveBuff.top - liveBuff.bottom) >= 32)
        and liveBuff
        or { left = math_max(sw * 0.5 + 130, sw - 560), right = sw - 256, bottom = sh - 136, top = sh }
    out[#out + 1] = { id = "BlizzBuffFrame", rect = buffRect }
    local liveDebuff = ReadLiveBlizzRect(_G.DebuffFrame)
    if liveDebuff and (liveDebuff.right - liveDebuff.left) >= 32 and (liveDebuff.top - liveDebuff.bottom) >= 28 then
        out[#out + 1] = { id = "BlizzDebuffFrame", rect = liveDebuff }
    end
    local pfRect = ReadLiveBlizzRect(_G.PlayerFrame)
        or { left = 0, right = 220, bottom = sh - 94, top = sh }
    out[#out + 1] = { id = "BlizzPlayerFrame", rect = pfRect }
    local tfRect = ReadLiveBlizzRect(_G.TargetFrame)
        or { left = 230, right = (sw <= 1024) and 386 or 464, bottom = sh - 94, top = sh }
    out[#out + 1] = { id = "BlizzTargetFrame", rect = tfRect }
    local liveExtras = {
        { id = "BlizzChatFrame1",       frame = _G.ChatFrame1 },
        { id = "BlizzChatFrame1Tab",    frame = _G.ChatFrame1Tab },
        { id = "BlizzQuickJoinToast",   frame = _G.QuickJoinToastButton },
        { id = "BlizzMainMenuBar",      frame = _G.MainMenuBar },
        { id = "BlizzMultiBarBL",       frame = _G.MultiBarBottomLeft },
        { id = "BlizzMultiBarBR",       frame = _G.MultiBarBottomRight },
        { id = "BlizzMultiBarRight",    frame = _G.MultiBarRight },
        { id = "BlizzMultiBarLeft",     frame = _G.MultiBarLeft },
        { id = "BlizzPartyFrame",       frame = _G.PartyFrame or _G.PartyMemberFrame1 },
        { id = "BlizzCompactParty",     frame = _G.CompactPartyFrame },
        { id = "BlizzObjectiveTracker", frame = _G.ObjectiveTrackerFrame or _G.QuestWatchFrame },
    }
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    for i = 1, #liveExtras do
        local ex = liveExtras[i]
        local f = ex.frame
        local vis = true
        if type(f) == "table" and type(f.IsVisible) == "function" then
            local okV, v = pcall(f.IsVisible, f)
            if okV and (not (isSec and isSec(v))) and v == false then vis = false end
        end
        if vis then
            local lr = ReadLiveBlizzRect(f)
            if lr then
                out[#out + 1] = { id = ex.id, rect = lr }
            end
        end
    end
    return out
end

function HudLayout:FindOverlaps()
    local items = {}
    for id, rec in pairs(self.registry) do
        local a = self:GetEffectiveAnchor(id)
        local r = ResolveAnchorRect(rec.frame, a)
        items[#items + 1] = { id = id, rect = r }
    end
    table.sort(items, function(a, b) return a.id < b.id end)
    local blizzProtected = GetBlizzardProtectedRects()
    local pairsOut = {}
    local map = {}
    for i = 1, #items do
        local a = items[i]
        for k = 1, #blizzProtected do
            local bz = blizzProtected[k]
            local ox = math_min(a.rect.right, bz.rect.right) - math_max(a.rect.left, bz.rect.left)
            local oy = math_min(a.rect.top, bz.rect.top) - math_max(a.rect.bottom, bz.rect.bottom)
            if ox > 1.5 and oy > 1.5 then
                pairsOut[#pairsOut + 1] = { a = a.id, b = bz.id, ox = ox, oy = oy }
                map[a.id] = true
            end
        end
        for j = i + 1, #items do
            local b = items[j]
            local ox = math_min(a.rect.right, b.rect.right) - math_max(a.rect.left, b.rect.left)
            local oy = math_min(a.rect.top, b.rect.top) - math_max(a.rect.bottom, b.rect.bottom)
            if ox > 1.5 and oy > 1.5 then
                pairsOut[#pairsOut + 1] = { a = a.id, b = b.id, ox = ox, oy = oy }
                map[a.id] = true
                map[b.id] = true
            end
        end
    end
    self.overlapMap = map
    return pairsOut
end

local function CountOverlapsWithOverride(overrideId, overrideAnchor)
    local items = {}
    for id, rec in pairs(HudLayout.registry) do
        local a = (id == overrideId and overrideAnchor) or HudLayout:GetEffectiveAnchor(id)
        local r = ResolveAnchorRect(rec.frame, a, id == overrideId)
        items[#items + 1] = { id = id, rect = r }
    end
    local blizzProtected = GetBlizzardProtectedRects()
    local count = 0
    local area = 0
    for i = 1, #items do
        local a = items[i]
        for k = 1, #blizzProtected do
            local bz = blizzProtected[k]
            local ox = math_min(a.rect.right, bz.rect.right) - math_max(a.rect.left, bz.rect.left)
            local oy = math_min(a.rect.top, bz.rect.top) - math_max(a.rect.bottom, bz.rect.bottom)
            if ox > 1.5 and oy > 1.5 then
                count = count + 1
                area = area + (ox * oy)
            end
        end
        for j = i + 1, #items do
            local b = items[j]
            local ox = math_min(a.rect.right, b.rect.right) - math_max(a.rect.left, b.rect.left)
            local oy = math_min(a.rect.top, b.rect.top) - math_max(a.rect.bottom, b.rect.bottom)
            if ox > 1.5 and oy > 1.5 then
                count = count + 1
                area = area + (ox * oy)
            end
        end
    end
    return count, area
end

function HudLayout:ResolveOverlaps()
    local moved = 0
    local sw, sh = GetViewportSize()
    for _ = 1, 16 do
        local overlaps = self:FindOverlaps()
        if #overlaps == 0 then break end
        local pair = overlaps[1]
        local curCount, curArea = CountOverlapsWithOverride(nil, nil)
        local bestId, bestAnchor, bestCount, bestArea = nil, nil, curCount, curArea
        local stepY = math_max(8, Snap(pair.oy + 8))
        local stepX = math_max(8, Snap(pair.ox + 8))

        -- Also look up the blocking rect so a small HUD fully enclosed inside a large Blizzard zone (e.g. Minimap) can jump cleanly outside it
        local blockerRect = nil
        for _, bz in ipairs(GetBlizzardProtectedRects()) do
            if bz.id == pair.b or bz.id == pair.a then
                blockerRect = bz.rect
                break
            end
        end

        for _, candId in ipairs({ pair.b, pair.a }) do
            local rec = self.registry[candId]
            if rec then
                local a = self:GetEffectiveAnchor(candId)
                local preferUp = (a.point == "BOTTOM" or a.point == "BOTTOMLEFT" or a.point == "BOTTOMRIGHT")
                local dirs = preferUp
                    and { { 0, stepY }, { 0, -stepY }, { -stepX, 0 }, { stepX, 0 } }
                    or { { 0, -stepY }, { 0, stepY }, { -stepX, 0 }, { stepX, 0 } }
                if blockerRect then
                    local curR = ResolveAnchorRect(rec.frame, a)
                    dirs[#dirs + 1] = { 0, -math_max(stepY, Snap(curR.top - blockerRect.bottom + 8)) }
                    dirs[#dirs + 1] = { 0, math_max(stepY, Snap(blockerRect.top - curR.bottom + 8)) }
                    dirs[#dirs + 1] = { -math_max(stepX, Snap(curR.right - blockerRect.left + 8)), 0 }
                    dirs[#dirs + 1] = { math_max(stepX, Snap(blockerRect.right - curR.left + 8)), 0 }
                end
                for _, d in ipairs(dirs) do
                    local perScale = (a.scale and a.scale > 0) and a.scale or 1.0
                    local effScale = GetEffectiveScaleForAnchor(a)
                    local cand = {
                        point = a.point,
                        relPoint = a.relPoint,
                        x = Snap((a.x or 0) + (d[1] / effScale)),
                        y = Snap((a.y or 0) + (d[2] / effScale)),
                        scale = perScale,
                        hidden = a.hidden == true,
                    }
                    -- Reject candidates that would push raw anchor outside screen bounds
                    local ax, ay = sw * 0.5, sh * 0.5
                    if cand.relPoint == "TOPLEFT" then ax, ay = 0, sh
                    elseif cand.relPoint == "TOP" then ax, ay = sw * 0.5, sh
                    elseif cand.relPoint == "TOPRIGHT" then ax, ay = sw, sh
                    elseif cand.relPoint == "LEFT" then ax, ay = 0, sh * 0.5
                    elseif cand.relPoint == "RIGHT" then ax, ay = sw, sh * 0.5
                    elseif cand.relPoint == "BOTTOMLEFT" then ax, ay = 0, 0
                    elseif cand.relPoint == "BOTTOM" then ax, ay = sw * 0.5, 0
                    elseif cand.relPoint == "BOTTOMRIGHT" then ax, ay = sw, 0
                    end
                    local tx, ty = ax + cand.x * effScale, ay + cand.y * effScale
                    local inBounds = (tx >= 0 and tx <= sw and ty >= 0 and ty <= sh)
                    if inBounds then
                        local cCount, cArea = CountOverlapsWithOverride(candId, cand)
                        if cCount < bestCount or (cCount == bestCount and cArea < bestArea - 1.0) then
                            bestId, bestAnchor, bestCount, bestArea = candId, cand, cCount, cArea
                        end
                    end
                end
            end
        end

        if not (bestId and bestAnchor) then
            break
        end
        if ns.Api.ProfileStore then
            if ns.Api.ProfileStore:SetLayout(bestId, bestAnchor) == false then
                break
            end
        end
        self:ApplySavedAnchor(bestId)
        moved = moved + 1
    end
    local remaining = self:FindOverlaps()
    self:RefreshEditUI()
    return moved, #remaining
end

local function UpdateOverlayStyle(rec)
    if not rec or not rec.overlay then return end
    local isHidden = HudLayout:IsHudIndividuallyHidden(rec.id)
    local isOver = HudLayout.overlapMap[rec.id] == true
    local isSel = (HudLayout.selectedId == rec.id)
    local bg = isHidden and { 0.14, 0.16, 0.22, 0.78 }
        or (isOver and { 0.55, 0.10, 0.10, 0.72 }
        or (isSel and { 0.34, 0.27, 0.08, 0.75 } or { T.SURFACE.GOLD_TINT[1], T.SURFACE.GOLD_TINT[2], T.SURFACE.GOLD_TINT[3], 0.55 }))
    local tc = isHidden and T.TEXT.MUTED
        or (isOver and T.SEMANTIC.DANGER or (isSel and T.TEXT.PRIMARY or T.TEXT.GOLD))
    if rec.overlay._bg then
        rec.overlay._bg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
    end
    if rec.overlay._lbl then
        local prefix = isHidden and "[숨김] " or (isOver and "[!] 겹침: " or (isSel and "★ " or "이동: "))
        rec.overlay._lbl:SetText(prefix .. rec.label)
        rec.overlay._lbl:SetTextColor(tc[1], tc[2], tc[3], 1)
    end
end

function HudLayout:RefreshEditUI()
    local overlaps = self:FindOverlaps()
    for _, rec in pairs(self.registry) do
        UpdateOverlayStyle(rec)
    end
    local bar = self.controlBar
    if not bar then return end
    local allOn = self:IsAllHudsEnabled()
    if bar._allHudBtn and type(bar._allHudBtn.SetLabel) == "function" then
        bar._allHudBtn:SetLabel(allOn and "HUD 전체 끄기" or "HUD 전체 켜기")
    end
    local sel = self.selectedId and self.registry[self.selectedId] or nil
    if sel then
        local a = self:GetEffectiveAnchor(sel.id)
        local gScale = self:GetGlobalScale()
        local pct = math_floor(((a and a.scale or 1.0) * 100) + 0.5)
        local effPct = math_floor((GetEffectiveScaleForAnchor(a) * 100) + 0.5)
        local scaleTag = (math.abs(gScale - 1.0) > 0.001)
            and (tostring(pct) .. "%/실효" .. tostring(effPct) .. "%")
            or (tostring(pct) .. "%")
        local hideTag = (a and a.hidden == true) and " · 숨김" or ""
        bar._selLbl:SetText(
            "선택: " .. sel.label .. " (" .. tostring(a.x) .. ", " .. tostring(a.y) .. " · " .. scaleTag .. hideTag .. ")"
        )
        bar._scaleLbl:SetText(tostring(pct) .. "%")
        if bar._toggleHideBtn and type(bar._toggleHideBtn.SetLabel) == "function" then
            bar._toggleHideBtn:SetLabel((a and a.hidden == true) and "표시" or "숨기기")
        end
    else
        bar._selLbl:SetText("HUD 클릭 선택 · 드래그 이동 · 휠/모서리 크기 조절")
        bar._scaleLbl:SetText("100%")
        if bar._toggleHideBtn and type(bar._toggleHideBtn.SetLabel) == "function" then
            bar._toggleHideBtn:SetLabel("숨기기")
        end
    end
    if not allOn then
        bar._label:SetText("[OFF] 전체 HUD 숨김 상태 · 저장 시 모든 HUD가 숨겨집니다")
        bar._label:SetTextColor(T.SEMANTIC.WARN[1], T.SEMANTIC.WARN[2], T.SEMANTIC.WARN[3], 1)
    elseif #overlaps > 0 then
        bar._label:SetText("[!] HUD 겹침 " .. tostring(#overlaps) .. "건 감지 · 드래그 또는 [겹침 자동정렬]")
        bar._label:SetTextColor(T.SEMANTIC.DANGER[1], T.SEMANTIC.DANGER[2], T.SEMANTIC.DANGER[3], 1)
    else
        bar._label:SetText("★ HUD 편집 모드 · 겹침 0건 · 휠·모서리로 크기 조절")
        bar._label:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
    end
end

function HudLayout:Select(id)
    if id and self.registry[id] then
        self.selectedId = id
    else
        self.selectedId = nil
    end
    self:RefreshEditUI()
    return self.selectedId
end

local function EnsureControlBar()
    if HudLayout.controlBar then
        return HudLayout.controlBar
    end
    local W = ns.UI.Widgets
    local bar = W.Card(_G.UIParent, 740, 72, "ForeverSuiteV3HudEditBar", T.ELEVATION.L3_OVERLAY)
    bar:SetPoint("TOP", _G.UIParent, "TOP", 0, -14)
    W.SetBorderColor(bar, T.BORDER.GOLD)
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(bar, function(self)
            if self._fsRoundedFill then
                self._fsRoundedFill:SetColor(T.SURFACE.CARD)
            elseif self._fsBg then
                self._fsBg:SetColorTexture(T.SURFACE.CARD[1], T.SURFACE.CARD[2], T.SURFACE.CARD[3], T.SURFACE.CARD[4] or 1)
            end
            W.SetBorderColor(self, T.BORDER.GOLD)
        end)
    end
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(bar, "hudEditBar", { point = "TOP", relPoint = "TOP", x = 0, y = -14 })
    end

    -- Row 1: status + Master HUD Toggle + Auto-Separate + Reset All + Save & Lock
    local lbl = W.Label(bar, "★ HUD 편집 모드 · 겹침 0건 · 휠·모서리로 크기 조절", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    lbl:SetPoint("TOPLEFT", bar, "TOPLEFT", 12, -10)
    lbl:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -406, -10)

    local doneBtn = W.Button(bar, "V 저장 및 잠금", 96, 22, function()
        HudLayout:SetUnlocked(false)
        ns.Api.SafeAPI.Print("HUD 위치와 크기, 표시 설정을 저장하고 잠갔습니다.")
    end, true)
    doneBtn:SetPoint("TOPRIGHT", bar, "TOPRIGHT", -8, -6)

    local resetBtn = W.Button(bar, "전체 초기화", 82, 22, function()
        HudLayout:ResetAll()
        ns.Api.SafeAPI.Print("모든 HUD 위치를 4K/Blizzard 안전 기본 그리드로 초기화했습니다.")
    end)
    resetBtn:SetPoint("RIGHT", doneBtn, "LEFT", -6, 0)

    local sepBtn = W.Button(bar, "겹침 자동정렬", 90, 22, function()
        local moved, rem = HudLayout:ResolveOverlaps()
        if moved > 0 then
            ns.Api.SafeAPI.Print("HUD 겹침 자동 정렬 완료 (" .. tostring(moved) .. "회 보정 · 잔여 겹침 " .. tostring(rem) .. "건)")
        else
            ns.Api.SafeAPI.Print("현재 겹치는 HUD가 없습니다.")
        end
    end)
    sepBtn:SetPoint("RIGHT", resetBtn, "LEFT", -6, 0)

    local allHudBtn = W.Button(bar, "HUD 전체 끄기", 104, 22, function()
        local nextOn = not HudLayout:IsAllHudsEnabled()
        HudLayout:SetAllHudsEnabled(nextOn)
        HudLayout:RefreshEditUI()
        ns.Api.SafeAPI.Print(nextOn and "ForeverSuite 전체 HUD 표시 ON" or "ForeverSuite 전체 HUD 숨김 OFF (저장 시 모두 숨김)")
    end)
    allHudBtn:SetPoint("RIGHT", sepBtn, "LEFT", -6, 0)

    -- Row 2: Selected HUD indicator + 4-way nudge + per-HUD scale + hide/show + individual reset
    local selLbl = W.Label(bar, "HUD 클릭 선택 · 드래그 이동 · 휠/모서리 크기 조절", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    selLbl:SetPoint("BOTTOMLEFT", bar, "BOTTOMLEFT", 12, 12)
    selLbl:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -330, 12)

    local function NudgeStep()
        return (ns.Api.GameAdapters and ns.Api.GameAdapters.IsShiftDown()) and 20 or GRID_STEP
    end

    local resetOneBtn = W.MiniButton(bar, "개별복원", 58, 20, function()
        if HudLayout.selectedId then
            HudLayout:ResetOne(HudLayout.selectedId)
        end
    end, "선택한 HUD만 기본 위치/크기/표시로 복원")
    resetOneBtn:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", -8, 8)

    local toggleHideBtn = W.MiniButton(bar, "숨기기", 52, 20, function()
        if HudLayout.selectedId then
            local ok, isHid = HudLayout:ToggleHidden(HudLayout.selectedId)
            if ok then
                local rec = HudLayout.registry[HudLayout.selectedId]
                ns.Api.SafeAPI.Print((rec and rec.label or HudLayout.selectedId) .. (isHid and " 숨김 설정 (저장 시 숨겨짐)" or " 표시 설정"))
            end
        end
    end, "선택한 HUD만 숨기거나 다시 표시")
    toggleHideBtn:SetPoint("RIGHT", resetOneBtn, "LEFT", -6, 0)

    local scalePlusBtn = W.MiniButton(bar, "+", 22, 20, function()
        if HudLayout.selectedId then
            local a = HudLayout:GetEffectiveAnchor(HudLayout.selectedId)
            HudLayout:SetScale(HudLayout.selectedId, (a and a.scale or 1.0) + 0.10)
        end
    end, "선택 HUD 크기 +10%")
    scalePlusBtn:SetPoint("RIGHT", toggleHideBtn, "LEFT", -6, 0)

    local scaleLbl = W.MiniButton(bar, "100%", 42, 20, function()
        if HudLayout.selectedId then
            HudLayout:SetScale(HudLayout.selectedId, 1.0)
        end
    end, "클릭하여 선택 HUD 크기 100% 초기화")
    scaleLbl:SetPoint("RIGHT", scalePlusBtn, "LEFT", -2, 0)

    local scaleMinusBtn = W.MiniButton(bar, "-", 22, 20, function()
        if HudLayout.selectedId then
            local a = HudLayout:GetEffectiveAnchor(HudLayout.selectedId)
            HudLayout:SetScale(HudLayout.selectedId, (a and a.scale or 1.0) - 0.10)
        end
    end, "선택 HUD 크기 -10%")
    scaleMinusBtn:SetPoint("RIGHT", scaleLbl, "LEFT", -2, 0)

    local rightBtn = W.MiniButton(bar, "▶", 22, 20, function()
        if HudLayout.selectedId then HudLayout:Nudge(HudLayout.selectedId, NudgeStep(), 0) end
    end, "오른쪽으로 이동 (4px / Shift 20px)")
    rightBtn:SetPoint("RIGHT", scaleMinusBtn, "LEFT", -8, 0)

    local downBtn = W.MiniButton(bar, "▼", 22, 20, function()
        if HudLayout.selectedId then HudLayout:Nudge(HudLayout.selectedId, 0, -NudgeStep()) end
    end, "아래로 이동 (4px / Shift 20px)")
    downBtn:SetPoint("RIGHT", rightBtn, "LEFT", -2, 0)

    local upBtn = W.MiniButton(bar, "▲", 22, 20, function()
        if HudLayout.selectedId then HudLayout:Nudge(HudLayout.selectedId, 0, NudgeStep()) end
    end, "위로 이동 (4px / Shift 20px)")
    upBtn:SetPoint("RIGHT", downBtn, "LEFT", -2, 0)

    local leftBtn = W.MiniButton(bar, "◀", 22, 20, function()
        if HudLayout.selectedId then HudLayout:Nudge(HudLayout.selectedId, -NudgeStep(), 0) end
    end, "왼쪽으로 이동 (4px / Shift 20px)")
    leftBtn:SetPoint("RIGHT", upBtn, "LEFT", -2, 0)

    bar._label = lbl
    bar._selLbl = selLbl
    bar._scaleLbl = scaleLbl._label
    bar._doneBtn = doneBtn
    bar._resetBtn = resetBtn
    bar._sepBtn = sepBtn
    bar._allHudBtn = allHudBtn
    bar._toggleHideBtn = toggleHideBtn
    bar._nudgeBtns = { left = leftBtn, up = upBtn, down = downBtn, right = rightBtn }
    bar._scaleBtns = { minus = scaleMinusBtn, reset = scaleLbl, plus = scalePlusBtn }
    bar._resetOneBtn = resetOneBtn
    bar:Hide()
    if type(bar.HookScript) == "function" then
        bar:HookScript("OnHide", function(self)
            -- Guard against Alt+Z / cutscene hiding UIParent while bar itself remains shown
            if self and type(self.IsShown) == "function" and self:IsShown() then
                return
            end
            if HudLayout.unlocked then
                HudLayout:SetUnlocked(false)
            end
        end)
    end
    if type(_G.UISpecialFrames) == "table" then
        local found = false
        for i = 1, #_G.UISpecialFrames do
            if _G.UISpecialFrames[i] == "ForeverSuiteV3HudEditBar" then
                found = true
                break
            end
        end
        if not found then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "ForeverSuiteV3HudEditBar"
        end
    end
    HudLayout.controlBar = bar
    return bar
end

local function EnsureDragOverlay(rec)
    if rec.overlay then
        return rec.overlay
    end
    local ov = CreateFrame("Frame", nil, rec.frame)
    ov:SetAllPoints(rec.frame)
    ov:SetFrameStrata("HIGH")
    local bg = ov:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(ov)
    bg:SetColorTexture(T.SURFACE.GOLD_TINT[1], T.SURFACE.GOLD_TINT[2], T.SURFACE.GOLD_TINT[3], 0.55)
    local lbl = ov:CreateFontString(nil, "OVERLAY", T.GetFont("small"))
    lbl:SetPoint("LEFT", ov, "LEFT", 4, 0)
    lbl:SetPoint("RIGHT", ov, "RIGHT", -16, 0)
    if type(lbl.SetJustifyH) == "function" then lbl:SetJustifyH("CENTER") end
    if type(lbl.SetWordWrap) == "function" then lbl:SetWordWrap(false) end
    lbl:SetText("이동: " .. rec.label)
    lbl:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
    ov._bg = bg
    ov._lbl = lbl

    ov:EnableMouse(true)
    if type(ov.EnableMouseWheel) == "function" then
        ov:EnableMouseWheel(true)
        ov:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            HudLayout:Select(rec.id)
            local a = HudLayout:GetEffectiveAnchor(rec.id)
            local cur = (a and a.scale) or 1.0
            local step = (delta > 0) and 0.05 or -0.05
            HudLayout:SetScale(rec.id, cur + step)
        end)
    end
    ov:RegisterForDrag("LeftButton")
    ov:SetScript("OnMouseDown", function()
        HudLayout:Select(rec.id)
    end)
    ov:SetScript("OnDragStart", function()
        HudLayout:Select(rec.id)
        ov._isDragging = true
        rec.frame:StartMoving()
    end)
    ov:SetScript("OnDragStop", function()
        ov._isDragging = false
        rec.frame:StopMovingOrSizing()
        HudLayout:SaveCurrentPosition(rec.id)
        HudLayout:RefreshEditUI()
    end)

    -- Bottom-right corner resize grip (drag right/down to scale up, left/up to scale down)
    local grip = CreateFrame("Frame", nil, ov)
    grip:SetSize(14, 14)
    grip:SetPoint("BOTTOMRIGHT", ov, "BOTTOMRIGHT", 0, 0)
    grip:EnableMouse(true)
    local barH = grip:CreateTexture(nil, "OVERLAY")
    barH:SetSize(10, 2)
    barH:SetPoint("BOTTOMRIGHT", grip, "BOTTOMRIGHT", -2, 2)
    barH:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.95)
    local barV = grip:CreateTexture(nil, "OVERLAY")
    barV:SetSize(2, 10)
    barV:SetPoint("BOTTOMRIGHT", grip, "BOTTOMRIGHT", -2, 2)
    barV:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 0.95)
    grip:SetScript("OnMouseDown", function(g)
        HudLayout:Select(rec.id)
        if type(_G.GetCursorPosition) ~= "function" then return end
        local okC, sx, sy = pcall(_G.GetCursorPosition)
        if not (okC and type(sx) == "number" and type(sy) == "number") then return end
        local a = HudLayout:GetEffectiveAnchor(rec.id)
        g._resizing = true
        g._startX = sx
        g._startY = sy
        g._startScale = (a and a.scale) or 1.0
        g._lastScale = g._startScale
        g:SetScript("OnUpdate", function(selfG)
            if not selfG._resizing then
                selfG:SetScript("OnUpdate", nil)
                return
            end
            local okN, cx, cy = pcall(_G.GetCursorPosition)
            if not (okN and type(cx) == "number" and type(cy) == "number") then return end
            local uiScale = (_G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function" and _G.UIParent:GetEffectiveScale()) or 1.0
            if type(uiScale) ~= "number" or uiScale <= 0 then uiScale = 1.0 end
            local deltaPx = ((cx - selfG._startX) - (cy - selfG._startY)) / (2 * uiScale)
            local rawScale = selfG._startScale + (deltaPx / 120.0)
            local stepped = ClampScale(math_floor((rawScale / 0.05) + 0.5) * 0.05)
            if math.abs(stepped - (selfG._lastScale or 1.0)) >= 0.01 then
                selfG._lastScale = stepped
                HudLayout:SetScale(rec.id, stepped)
            end
        end)
    end)
    local function stopResize(g)
        g._resizing = false
        g:SetScript("OnUpdate", nil)
    end
    grip:SetScript("OnMouseUp", stopResize)
    if type(grip.HookScript) == "function" then
        pcall(grip.HookScript, grip, "OnHide", stopResize)
    else
        grip:SetScript("OnHide", stopResize)
    end
    ov._resizeGrip = grip
    if type(ov.HookScript) == "function" then
        pcall(ov.HookScript, ov, "OnHide", function()
            if ov._isDragging then
                ov._isDragging = false
                if type(rec.frame.StopMovingOrSizing) == "function" then
                    pcall(rec.frame.StopMovingOrSizing, rec.frame)
                end
                HudLayout:SaveCurrentPosition(rec.id)
            end
        end)
    end
    ov:Hide()
    rec.overlay = ov
    return ov
end

local function IsTopPinnedAnchor(a)
    if type(a) ~= "table" then return false end
    local pt = a.point
    local rp = a.relPoint or pt
    return (pt == "TOPLEFT" or pt == "TOP" or pt == "TOPRIGHT") and (rp == pt)
end

local function NormalizeAnchorToTop(rec, rawAnchor, preferLiveRect)
    if not (rec and rec.pinTop == true and type(rawAnchor) == "table") then
        return rawAnchor
    end
    if IsTopPinnedAnchor(rawAnchor) then
        return rawAnchor
    end
    local sw, sh = GetViewportSize()
    local perScale = ClampScale(rawAnchor.scale or 1.0)
    local effScale = GetEffectiveScaleForAnchor(rawAnchor)
    local rect = ResolveAnchorRect(rec.frame, rawAnchor, not preferLiveRect)
    local cx = (rect.left + rect.right) * 0.5
    local topY = math_min(0, Snap((rect.top - sh) / effScale))
    if cx >= sw * 0.5 then
        local rightX = math_min(0, Snap((rect.right - sw) / effScale))
        return {
            point = "TOPRIGHT",
            relPoint = "TOPRIGHT",
            x = rightX,
            y = topY,
            scale = perScale,
            hidden = rawAnchor.hidden == true,
        }
    end
    local leftX = math_max(0, Snap(rect.left / effScale))
    return {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = leftX,
        y = topY,
        scale = perScale,
        hidden = rawAnchor.hidden == true,
    }
end

function HudLayout:Register(id, frame, defaultAnchor, label, onMoved, opts)
    if not (id and frame and defaultAnchor) then
        return false
    end
    if type(onMoved) == "table" and opts == nil then
        opts = onMoved
        onMoved = nil
    end
    if type(frame.SetClampedToScreen) == "function" then
        frame:SetClampedToScreen(true)
    end
    local rec = {
        id = id,
        frame = frame,
        defaultAnchor = defaultAnchor,
        label = label or id,
        onMoved = onMoved,
        onReset = (type(opts) == "table" and type(opts.onReset) == "function") and opts.onReset or nil,
        overlay = nil,
        directDrag = false,
        pinTop = (type(opts) == "table" and opts.pinTop == true) and true or false,
    }
    self.registry[id] = rec
    if not frame._fsHudVisHooked and type(frame.HookScript) == "function" then
        frame._fsHudVisHooked = true
        pcall(frame.HookScript, frame, "OnShow", function()
            if (not HudLayout.unlocked) and HudLayout:IsHudHidden(id) then
                HudLayout:ApplyVisibilityOverride(id)
            end
        end)
    end
    self:ApplySavedAnchor(id)
    self:ApplyVisibilityOverride(id)
    return true
end

function HudLayout:SetDirectDragFlag(id, flag)
    local rec = self.registry[id]
    if not rec then return false end
    rec.directDrag = flag == true
    if rec.directDrag and rec.frame and type(rec.frame.SetMovable) == "function" then
        rec.frame:SetMovable(true)
    end
    return true
end

function HudLayout:EnableDirectDrag(id, handleFrame, opts)
    local rec = self.registry[id]
    if not rec then return false end
    opts = opts or {}
    local target = opts.moveTarget or rec.frame
    local handle = handleFrame or target
    if not (target and handle) then return false end
    local requireShift = (opts.requireShift ~= false)
    local allowInCombat = (opts.allowInCombat == true)
    rec.directDrag = true
    if allowInCombat then
        rec.allowInCombat = true
    end
    if type(target.SetMovable) == "function" then target:SetMovable(true) end
    if type(target.SetClampedToScreen) == "function" then target:SetClampedToScreen(true) end
    if type(handle.EnableMouse) == "function" then handle:EnableMouse(true) end
    if type(handle.RegisterForDrag) == "function" then handle:RegisterForDrag("LeftButton") end

    local function OnStart()
        if HudLayout:IsUnlocked() then return end
        local inCombat = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat()
        if inCombat and not allowInCombat then return end
        local needShift = requireShift or inCombat
        if needShift and not (ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.IsShiftDown()) then
            return
        end
        if type(opts.canDrag) == "function" and not opts.canDrag() then return end
        target._fsDirectDragging = true
        if type(target.SetMovable) == "function" then target:SetMovable(true) end
        if type(target.StartMoving) == "function" then target:StartMoving() end
    end
    local function OnStop()
        if not target._fsDirectDragging then return end
        target._fsDirectDragging = false
        target._fsJustDragged = true
        if type(target.StopMovingOrSizing) == "function" then target:StopMovingOrSizing() end
        HudLayout:SaveCurrentPosition(id)
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
            ns.Api.GameAdapters.RunAfter(0.15, function()
                target._fsJustDragged = false
            end)
        end
    end
    local function OnHideClean()
        if target._fsDirectDragging then
            target._fsDirectDragging = false
            if type(target.StopMovingOrSizing) == "function" then target:StopMovingOrSizing() end
        end
    end

    if type(handle.HookScript) == "function" and type(handle.GetScript) == "function" then
        if handle:GetScript("OnDragStart") then
            handle:HookScript("OnDragStart", OnStart)
        else
            handle:SetScript("OnDragStart", OnStart)
        end
        if handle:GetScript("OnDragStop") then
            handle:HookScript("OnDragStop", OnStop)
        else
            handle:SetScript("OnDragStop", OnStop)
        end
        handle:HookScript("OnHide", OnHideClean)
    elseif type(handle.SetScript) == "function" then
        handle:SetScript("OnDragStart", OnStart)
        handle:SetScript("OnDragStop", OnStop)
    end
    return true
end

function HudLayout:ApplySavedAnchor(id)
    local rec = self.registry[id]
    if not rec then
        return false
    end
    local inCombat = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat()
    local isProtected = type(rec.frame.IsProtected) == "function" and rec.frame:IsProtected()
    if inCombat and (isProtected or rec.allowInCombat ~= true) then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("hudlayout:anchor:" .. tostring(id), function()
                HudLayout:ApplySavedAnchor(id)
            end)
        end
        return false
    end
    local snapped = self:GetEffectiveAnchor(id)
    if rec.pinTop == true and not IsTopPinnedAnchor(snapped) then
        snapped = NormalizeAnchorToTop(rec, snapped, false)
        if ns.Api and ns.Api.ProfileStore and type(ns.Api.ProfileStore:GetLayout(id)) == "table" then
            ns.Api.ProfileStore:SetLayout(id, snapped)
        end
    end
    rec.frame:ClearAllPoints()
    rec.frame:SetPoint(snapped.point, _G.UIParent, snapped.relPoint, snapped.x, snapped.y)
    local effScale = ClampEffectiveScale((snapped.scale or 1.0) * self:GetGlobalScale())
    local scaleApplied = true
    if type(rec.frame.SetScale) == "function" then
        if inCombat then
            scaleApplied = false
            if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
                ns.Secure.CombatQueue:RunOrDefer("hudlayout:scale:" .. tostring(id), function()
                    HudLayout:ApplySavedAnchor(id)
                end)
            end
        else
            local ok = pcall(rec.frame.SetScale, rec.frame, effScale)
            scaleApplied = (ok == true)
        end
    end
    if scaleApplied then
        rec.frame._fsHudScale = effScale
    end
    if type(rec.onMoved) == "function" then
        rec.onMoved(snapped)
    end
    return scaleApplied
end

function HudLayout:ApplyVisibilityOverride(id)
    local rec = self.registry[id]
    if not (rec and rec.frame) then
        return false
    end
    if self.unlocked then
        return true
    end
    if self:IsHudHidden(id) then
        local f = rec.frame
        if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() and type(f.IsProtected) == "function" and f:IsProtected() then
            if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
                ns.Secure.CombatQueue:RunOrDefer("hudHide:" .. tostring(id), function()
                    HudLayout:ApplyVisibilityOverride(id)
                end)
            end
            return false, "IN_COMBAT"
        end
        if type(f.Hide) == "function" then
            pcall(f.Hide, f)
        end
        if id == "questTracker" and ns.Secure and ns.Secure.QuestItemDock and type(ns.Secure.QuestItemDock.ApplySlots) == "function" then
            ns.Secure.QuestItemDock:ApplySlots({})
        elseif id == "fishingCard" and ns.Secure and ns.Secure.FishingCastButton and type(ns.Secure.FishingCastButton.SyncDock) == "function" then
            ns.Secure.FishingCastButton:SyncDock(nil, false, nil)
        end
    end
    return true
end

function HudLayout:ApplyAll()
    local ok, reason = self:ApplyAllScales()
    self:ApplyAllVisibilityOverrides()
    return ok, reason
end

function HudLayout:ApplyAllVisibilityOverrides()
    for id in pairs(self.registry) do
        self:ApplyVisibilityOverride(id)
    end
    if ns.Features and ns.Features.CursorTrailHud and type(ns.Features.CursorTrailHud.ApplyVisibility) == "function" then
        ns.Features.CursorTrailHud:ApplyVisibility()
    end
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true
end

function HudLayout:ApplyAllScales()
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("hudGlobalScale", function()
                HudLayout:ApplyAllScales()
            end)
        end
        return false, "IN_COMBAT"
    end
    for id in pairs(self.registry) do
        self:ApplySavedAnchor(id)
    end
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true
end

function HudLayout:SetHidden(id, hidden)
    local rec = self.registry[id]
    if not rec then
        return false, "NOT_FOUND"
    end
    local saved = self:GetEffectiveAnchor(id)
    saved.hidden = (hidden == true)
    if ns.Api.ProfileStore then
        local wrote = ns.Api.ProfileStore:SetLayout(id, saved)
        if wrote == false then
            return false, "READ_ONLY"
        end
    end
    if saved.hidden then
        self:ApplyVisibilityOverride(id)
    elseif (not self.unlocked) and self:IsAllHudsEnabled() then
        if ns.Api and ns.Api.EventBus then
            ns.Api.EventBus:Publish("hud:visibility_changed", id, false)
        end
    end
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true, saved.hidden
end

function HudLayout:ToggleHidden(id)
    local rec = self.registry[id]
    if not rec then
        return false, "NOT_FOUND"
    end
    local a = self:GetEffectiveAnchor(id)
    return self:SetHidden(id, not (a and a.hidden == true))
end

function HudLayout:SetAllHudsEnabled(flag)
    local nextVal = (flag == true)
    if ns.Api and ns.Api.ProfileStore then
        local ok, reason = ns.Api.ProfileStore:Set("ui", "showHuds", nextVal)
        if not ok then
            return false, reason
        end
    end
    return true, nextVal
end

function HudLayout:SaveCurrentPosition(id)
    local rec = self.registry[id]
    if not (rec and type(rec.frame.GetPoint) == "function") then
        return false
    end
    local prev = self:GetEffectiveAnchor(id)
    local point, _, relPoint, x, y = rec.frame:GetPoint(1)
    local anchor = {
        point = point or rec.defaultAnchor.point,
        relPoint = relPoint or rec.defaultAnchor.relPoint,
        x = Snap(x),
        y = Snap(y),
        scale = prev and prev.scale or 1.0,
        hidden = (prev and prev.hidden == true) and true or false,
    }
    if rec.pinTop == true then
        anchor = NormalizeAnchorToTop(rec, anchor, true)
    end
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetLayout(id, anchor)
    end
    self:ApplySavedAnchor(id)
    return true
end

function HudLayout:Nudge(id, dx, dy)
    local rec = self.registry[id]
    if not rec then
        return false
    end
    local saved = self:GetEffectiveAnchor(id)
    local perScale = (type(saved.scale) == "number" and saved.scale > 0) and saved.scale or 1.0
    local effScale = GetEffectiveScaleForAnchor(saved)
    local sw, sh = GetViewportSize()
    local nextX = Snap((saved.x or 0) + ((dx or 0) / effScale))
    local nextY = Snap((saved.y or 0) + ((dy or 0) / effScale))
    local maxX = math_floor((sw / effScale) + 0.5)
    local maxY = math_floor((sh / effScale) + 0.5)
    if nextX < -maxX then nextX = -maxX elseif nextX > maxX then nextX = maxX end
    if nextY < -maxY then nextY = -maxY elseif nextY > maxY then nextY = maxY end
    local nextAnchor = {
        point = saved.point or rec.defaultAnchor.point,
        relPoint = saved.relPoint or rec.defaultAnchor.relPoint,
        x = nextX,
        y = nextY,
        scale = perScale,
        hidden = saved.hidden == true,
    }
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetLayout(id, nextAnchor)
    end
    self:ApplySavedAnchor(id)
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true
end

function HudLayout:SetScale(id, scale)
    local rec = self.registry[id]
    if not rec then
        return false, "NOT_FOUND"
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local saved = self:GetEffectiveAnchor(id)
    saved.scale = ClampScale(scale)
    if ns.Api.ProfileStore then
        local wrote = ns.Api.ProfileStore:SetLayout(id, saved)
        if wrote == false then
            return false, "READ_ONLY"
        end
    end
    local applied = self:ApplySavedAnchor(id)
    if not applied then
        return false, "APPLY_FAILED"
    end
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true, saved.scale
end

function HudLayout:ResetOne(id)
    local rec = self.registry[id]
    if not rec then return false end
    if type(rec.onReset) == "function" then
        if ns.Api.ProfileStore then
            local saved = self:GetEffectiveAnchor(id)
            if type(saved) == "table" and saved.hidden == true then
                saved.hidden = false
                ns.Api.ProfileStore:SetLayout(id, saved)
            end
        end
        pcall(rec.onReset)
        if (not self.unlocked) and self:IsAllHudsEnabled() and ns.Api and ns.Api.EventBus then
            ns.Api.EventBus:Publish("hud:visibility_changed", id, false)
        end
        if self.unlocked then self:RefreshEditUI() end
        return true
    end
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetLayout(id, {
            point = rec.defaultAnchor.point,
            relPoint = rec.defaultAnchor.relPoint,
            x = rec.defaultAnchor.x,
            y = rec.defaultAnchor.y,
            scale = 1.0,
            hidden = false,
        })
    end
    self:ApplySavedAnchor(id)
    if (not self.unlocked) and self:IsAllHudsEnabled() and ns.Api and ns.Api.EventBus then
        ns.Api.EventBus:Publish("hud:visibility_changed", id, false)
    end
    if self.unlocked then
        self:RefreshEditUI()
    end
    return true
end

function HudLayout:IsUnlocked()
    return self.unlocked == true
end

function HudLayout:SetUnlocked(flag)
    local nextState = flag and true or false
    if nextState and ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local wasUnlocked = self.unlocked
    self.unlocked = nextState
    local bar = EnsureControlBar()
    if self.unlocked then
        bar:Show()
    else
        bar:Hide()
    end
    for _, rec in pairs(self.registry) do
        local f = rec.frame
        if f.SetMovable then f:SetMovable(self.unlocked or rec.directDrag == true) end
        local ov = EnsureDragOverlay(rec)
        if self.unlocked then
            if not wasUnlocked then
                rec._wasShownBeforeUnlock = (type(f.IsShown) == "function" and f:IsShown()) and true or false
            end
            if type(f.IsShown) == "function" and not f:IsShown() then
                f:Show()
            end
            ov:Show()
        else
            if type(f.StopMovingOrSizing) == "function" then f:StopMovingOrSizing() end
            ov:Hide()
            if self:IsHudHidden(rec.id) then
                self:ApplyVisibilityOverride(rec.id)
            elseif wasUnlocked and rec._wasShownBeforeUnlock == false then
                if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() and type(f.IsProtected) == "function" and f:IsProtected() then
                    if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
                        local hideId = rec.id
                        ns.Secure.CombatQueue:RunOrDefer("hudUnlockRestoreHide:" .. tostring(hideId), function()
                            local r = HudLayout.registry[hideId]
                            if r and r.frame and (not HudLayout.unlocked) and type(r.frame.Hide) == "function" then
                                pcall(r.frame.Hide, r.frame)
                            end
                        end)
                    end
                else
                    pcall(f.Hide, f)
                end
            end
            rec._wasShownBeforeUnlock = nil
        end
    end
    if self.unlocked then
        self:RefreshEditUI()
        if (not wasUnlocked) and ns.Api and ns.Api.EventBus then
            ns.Api.EventBus:Publish("hud:layout_unlocked")
        end
    end
    if wasUnlocked and (not self.unlocked) and ns.Api and ns.Api.EventBus then
        ns.Api.EventBus:Publish("hud:layout_locked")
    end
    if ns.UI and ns.UI.Director and type(ns.UI.Director.SyncFromProvider) == "function" then
        ns.UI.Director:SyncFromProvider(true)
    end
    return self.unlocked
end

function HudLayout:ToggleUnlock()
    return self:SetUnlocked(not self.unlocked)
end

function HudLayout:ResetAll()
    for id, rec in pairs(self.registry) do
        if type(rec.onReset) == "function" then
            if ns.Api.ProfileStore then
                local saved = self:GetEffectiveAnchor(id)
                if type(saved) == "table" and saved.hidden == true then
                    saved.hidden = false
                    ns.Api.ProfileStore:SetLayout(id, saved)
                end
            end
            pcall(rec.onReset)
        else
            if ns.Api.ProfileStore then
                ns.Api.ProfileStore:SetLayout(id, {
                    point = rec.defaultAnchor.point,
                    relPoint = rec.defaultAnchor.relPoint,
                    x = rec.defaultAnchor.x,
                    y = rec.defaultAnchor.y,
                    scale = 1.0,
                    hidden = false,
                })
            end
            self:ApplySavedAnchor(id)
        end
    end
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:Set("ui", "showHuds", true)
        ns.Api.ProfileStore:Set("ui", "hudScale", 1.0)
        ns.Api.ProfileStore:SetLayout("hudEditBar", { point = "TOP", relPoint = "TOP", x = 0, y = -14 })
    end
    if self.controlBar then
        self.controlBar:ClearAllPoints()
        self.controlBar:SetPoint("TOP", _G.UIParent, "TOP", 0, -14)
    end
    self.selectedId = nil
    self:SetUnlocked(false)
    return true
end
