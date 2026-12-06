-- Module: Blizzard/TooltipAdapter.lua
-- Responsibility: Zero-Taint read-only Item/Spell tooltip post-call hook (TooltipDataProcessor or HookScript fallback; guards IsForbidden & C_Secrets).
-- Layer: Blizzard (NEVER calls SetScript, NEVER writes fields on Blizzard frames).
local _, ns = ...
ns.Blizzard = ns.Blizzard or {}

local pcall = pcall
local type = type
local tonumber = tonumber
local string_match = string.match

local TooltipAdapter = {
    hooked = false,
    cursorHooked = false,
    worldTitleHooked = false,
    cursorAnchorPredicate = nil,
    onItemCallback = nil,
    onSpellCallback = nil,
    onUnitCallback = nil,
    onWorldTitleCallback = nil,
}
ns.Blizzard.TooltipAdapter = TooltipAdapter

local function IsTooltipForbidden(tt)
    if type(tt) ~= "table" then
        return true
    end
    if type(tt.IsForbidden) == "function" then
        local ok, forb = pcall(tt.IsForbidden, tt)
        if (not ok) or (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(forb)) or forb == true then
            return true
        end
    end
    return false
end

function TooltipAdapter:InitCursorAnchor(predicateFn)
    self.cursorAnchorPredicate = predicateFn
    if self.cursorHooked then
        return true
    end
    if type(_G.hooksecurefunc) == "function" and type(_G.GameTooltip_SetDefaultAnchor) == "function" then
        local ok = pcall(_G.hooksecurefunc, "GameTooltip_SetDefaultAnchor", function(tt, parent)
            if type(TooltipAdapter.cursorAnchorPredicate) ~= "function" then return end
            local okP, res = pcall(TooltipAdapter.cursorAnchorPredicate)
            if (not okP) or (not res) or res == "default" then return end
            if IsTooltipForbidden(tt) then return end
            if type(res) == "table" and res.mode == "anchor" and type(res.frame) == "table" then
                if type(tt.ClearAllPoints) == "function" and type(tt.SetPoint) == "function" then
                    pcall(tt.ClearAllPoints, tt)
                    pcall(tt.SetPoint, tt, "BOTTOMLEFT", res.frame, "BOTTOMLEFT", 0, 0)
                end
                return
            end
            if res == true or res == "cursor" or (type(res) == "table" and res.mode == "cursor") then
                if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
                    local fb = type(res) == "table" and res.fallbackFrame or nil
                    if type(fb) == "table" and type(tt.ClearAllPoints) == "function" and type(tt.SetPoint) == "function" then
                        pcall(tt.ClearAllPoints, tt)
                        pcall(tt.SetPoint, tt, "BOTTOMLEFT", fb, "BOTTOMLEFT", 0, 0)
                    end
                    return
                end
                if type(tt.SetOwner) == "function" and parent then
                    pcall(tt.SetOwner, tt, parent, "ANCHOR_CURSOR")
                end
            end
        end)
        self.cursorHooked = ok and true or false
        return self.cursorHooked
    end
    return false
end

-- Zero-Taint read-only clause translation pass over visible GameTooltip lines (never mutates Blizzard frames directly).
function TooltipAdapter.TranslateVisibleLines(tt, translateFn)
    if IsTooltipForbidden(tt) or type(translateFn) ~= "function" then
        return 0
    end
    local numLines = 0
    if type(tt.NumLines) == "function" then
        local okN, n = pcall(tt.NumLines, tt)
        if okN and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(n)) and type(n) == "number" and n > 0 then
            numLines = (n > 16) and 16 or n
        end
    end
    if numLines == 0 then return 0 end
    local okName, ttName = false, nil
    if type(tt.GetName) == "function" then
        okName, ttName = pcall(tt.GetName, tt)
    end
    if (not okName) or (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(ttName)) or type(ttName) ~= "string" or ttName == "" then
        return 0
    end
    local translated = {}
    local seen = {}
    for i = 2, numLines do
        local fs = _G[ttName .. "TextLeft" .. tostring(i)]
        if type(fs) == "table" and type(fs.GetText) == "function" then
            local okT, raw = pcall(fs.GetText, fs)
            if okT and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(raw)) and type(raw) == "string" and raw ~= "" then
                local ko = translateFn(raw)
                if type(ko) == "string" and ko ~= "" and ko ~= raw and not seen[ko] then
                    seen[ko] = true
                    translated[#translated + 1] = ko
                    if #translated >= 4 then break end
                end
            end
        end
    end
    for i = 1, #translated do
        TooltipAdapter.AddLine(tt, "한글 설명", translated[i], { 0.72, 0.88, 1.0 })
    end
    return #translated
end

function TooltipAdapter.AddLine(tt, leftText, rightText, color)
    if IsTooltipForbidden(tt) then
        return false
    end
    local r = (color and color[1]) or 0.85
    local g = (color and color[2]) or 0.85
    local b = (color and color[3]) or 0.85
    if rightText and rightText ~= "" and type(tt.AddDoubleLine) == "function" then
        local ok = pcall(tt.AddDoubleLine, tt, leftText, rightText, r, g, b, r, g, b)
        return ok and true or false
    end
    if type(tt.AddLine) == "function" then
        local ok = pcall(tt.AddLine, tt, leftText, r, g, b)
        return ok and true or false
    end
    return false
end

local function DispatchItem(tt, rawID)
    if not TooltipAdapter.onItemCallback or IsTooltipForbidden(tt) then
        return
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(rawID) then
        return
    end
    local id = tonumber(rawID)
    if id and id > 0 then
        pcall(TooltipAdapter.onItemCallback, tt, id)
    end
end

local function DispatchSpell(tt, rawID)
    if not TooltipAdapter.onSpellCallback or IsTooltipForbidden(tt) then
        return
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(rawID) then
        return
    end
    local id = tonumber(rawID)
    if id and id > 0 then
        pcall(TooltipAdapter.onSpellCallback, tt, id)
    end
end

local function ReadVisibleTooltipLines(tt)
    local out = {}
    if IsTooltipForbidden(tt) then return out end
    local numLines = 0
    if type(tt.NumLines) == "function" then
        local okN, n = pcall(tt.NumLines, tt)
        if okN and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(n)) and type(n) == "number" and n > 0 then
            numLines = (n > 24) and 24 or n
        end
    end
    if numLines == 0 then return out end
    local okName, ttName = false, nil
    if type(tt.GetName) == "function" then
        okName, ttName = pcall(tt.GetName, tt)
    end
    if (not okName) or (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(ttName)) or type(ttName) ~= "string" or ttName == "" then
        return out
    end
    for i = 1, numLines do
        local fs = _G[ttName .. "TextLeft" .. tostring(i)]
        if type(fs) == "table" and type(fs.GetText) == "function" then
            local okT, raw = pcall(fs.GetText, fs)
            if okT and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(raw)) and type(raw) == "string" and raw ~= "" then
                out[#out + 1] = raw
            end
        end
    end
    return out
end

local function ReadDataLines(data)
    local out = {}
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    if (isSec and isSec(data)) or type(data) ~= "table" then
        return out
    end
    local rawLines = data.lines
    if (isSec and isSec(rawLines)) or type(rawLines) ~= "table" then
        return out
    end
    local maxLines = (#rawLines > 24) and 24 or #rawLines
    for i = 1, maxLines do
        local ln = rawLines[i]
        if (not (isSec and isSec(ln))) and type(ln) == "table" then
            local txt = ln.leftText
            if (not (isSec and isSec(txt))) and type(txt) == "string" and txt ~= "" then
                out[#out + 1] = txt
            end
        end
    end
    return out
end

local function ResolveTooltipUnitToken(tt, data)
    if type(tt.GetUnit) == "function" then
        local okU, _, unit = pcall(tt.GetUnit, tt)
        if okU and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(unit)) and type(unit) == "string" and unit ~= "" then
            return unit
        end
    end
    if type(data) == "table" and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(data.guid)) and type(data.guid) == "string" and data.guid ~= "" then
        if type(_G.UnitGUID) == "function" then
            local okM, mg = pcall(_G.UnitGUID, "mouseover")
            if okM and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(mg)) and mg == data.guid then
                return "mouseover"
            end
            local okT, tg = pcall(_G.UnitGUID, "target")
            if okT and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(tg)) and tg == data.guid then
                return "target"
            end
            local okF, fg = pcall(_G.UnitGUID, "focus")
            if okF and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(fg)) and fg == data.guid then
                return "focus"
            end
        end
    end
    return nil
end

local function DispatchUnit(tt, data)
    if not TooltipAdapter.onUnitCallback or IsTooltipForbidden(tt) then
        return
    end
    local unit = ResolveTooltipUnitToken(tt, data)
    if not unit then
        return
    end
    local lines = ReadVisibleTooltipLines(tt)
    local dataLines = ReadDataLines(data)
    if #dataLines > 0 then
        local seen = {}
        for i = 1, #lines do seen[lines[i]] = true end
        for i = 1, #dataLines do
            if not seen[dataLines[i]] then
                seen[dataLines[i]] = true
                lines[#lines + 1] = dataLines[i]
            end
        end
    end
    pcall(TooltipAdapter.onUnitCallback, tt, unit, lines)
end

function TooltipAdapter:Init(onItem, onSpell, onUnit)
    self.onItemCallback = onItem
    self.onSpellCallback = onSpell
    self.onUnitCallback = onUnit
    if self.hooked then
        return true
    end

    local hookedItem = false
    local hookedSpell = false
    local hookedUnit = false
    local tdp = _G.TooltipDataProcessor
    local enumTypes = _G.Enum and _G.Enum.TooltipDataType
    if type(tdp) == "table" and type(tdp.AddTooltipPostCall) == "function" and type(enumTypes) == "table" then
        if enumTypes.Item ~= nil then
            hookedItem = pcall(tdp.AddTooltipPostCall, enumTypes.Item, function(tt, data)
                if type(data) == "table" then
                    DispatchItem(tt, data.id)
                end
            end) == true
        end
        if enumTypes.Spell ~= nil then
            hookedSpell = pcall(tdp.AddTooltipPostCall, enumTypes.Spell, function(tt, data)
                if type(data) == "table" then
                    DispatchSpell(tt, data.id)
                end
            end) == true
        end
        if enumTypes.Unit ~= nil then
            hookedUnit = pcall(tdp.AddTooltipPostCall, enumTypes.Unit, function(tt, data)
                DispatchUnit(tt, data)
            end) == true
        end
        if hookedItem and hookedSpell and hookedUnit then
            self.hooked = true
            return true
        end
    end

    -- Fallback for clients using HookScript on GameTooltip (only for types not already hooked via TDP)
    local gt = _G.GameTooltip
    if type(gt) == "table" and type(gt.HookScript) == "function" then
        local ok1 = hookedItem
        if not hookedItem then
            ok1 = pcall(gt.HookScript, gt, "OnTooltipSetItem", function(tt)
                if type(tt.GetItem) == "function" then
                    local okG, _, link = pcall(tt.GetItem, tt)
                    if okG and type(link) == "string" and not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(link)) then
                        local id = string_match(link, "item:(%d+)")
                        DispatchItem(tt, id)
                    end
                end
            end) == true
        end
        local ok2 = hookedSpell
        if not hookedSpell then
            ok2 = pcall(gt.HookScript, gt, "OnTooltipSetSpell", function(tt)
                if type(tt.GetSpell) == "function" then
                    local okG, _, spellID = pcall(tt.GetSpell, tt)
                    if okG then
                        DispatchSpell(tt, spellID)
                    end
                end
            end) == true
        end
        local ok3 = hookedUnit
        if not hookedUnit then
            ok3 = pcall(gt.HookScript, gt, "OnTooltipSetUnit", function(tt)
                DispatchUnit(tt, nil)
            end) == true
        end
        if ok1 or ok2 or ok3 then
            self.hooked = true
            return true
        end
    end
    if hookedItem or hookedSpell or hookedUnit then
        self.hooked = true
        return true
    end
    return false
end

-- Zero-Taint read-only world-object tooltip title observer (never mutates GameTooltip; guards IsForbidden & C_Secrets).
function TooltipAdapter:InitWorldTooltipHook(callback)
    self.onWorldTitleCallback = callback
    if self.worldTitleHooked then
        return true
    end
    local gt = _G.GameTooltip
    if type(gt) == "table" and type(gt.HookScript) == "function" then
        local ok = pcall(gt.HookScript, gt, "OnShow", function(tt)
            if type(TooltipAdapter.onWorldTitleCallback) ~= "function" then return end
            if IsTooltipForbidden(tt) then return end
            -- Strictly ignore Item / Spell / Unit tooltips so bag fish or NPCs never trigger world pool alerts
            if type(tt.GetItem) == "function" then
                local okI, itemName = pcall(tt.GetItem, tt)
                if okI and (not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(itemName))) and itemName ~= nil then
                    return
                end
            end
            if type(tt.GetSpell) == "function" then
                local okS, spellName = pcall(tt.GetSpell, tt)
                if okS and (not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(spellName))) and spellName ~= nil then
                    return
                end
            end
            if type(tt.GetUnit) == "function" then
                local okU, unitName = pcall(tt.GetUnit, tt)
                if okU and (not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(unitName))) and unitName ~= nil then
                    return
                end
            end
            local okName, ttName = pcall(tt.GetName, tt)
            if (not okName) or (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(ttName)) or type(ttName) ~= "string" or ttName == "" then
                return
            end
            local fs = _G[ttName .. "TextLeft1"]
            if type(fs) == "table" and type(fs.GetText) == "function" then
                local okT, title = pcall(fs.GetText, fs)
                if okT and (not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(title))) and type(title) == "string" and title ~= "" then
                    pcall(TooltipAdapter.onWorldTitleCallback, title)
                end
            end
        end)
        self.worldTitleHooked = ok == true
        return self.worldTitleHooked
    end
    return false
end
