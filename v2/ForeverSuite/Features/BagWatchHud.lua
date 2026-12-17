-- Module: Features/BagWatchHud.lua
-- Responsibility: B2 Ultra-light watched consumables/reagents stock counter HUD (Plumber backpack tracker benchmark).
--                 OOC/Zero-Taint, 0% idle CPU (event-driven BAG_UPDATE_DELAYED only).
-- Layer: Features (uses UI/Widgets + Domain/MerchantModel + Api/GameAdapters; zero raw CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI and ns.UI.Widgets
local T = ns.UI and ns.UI.Tokens
local type = type
local tonumber = tonumber
local tostring = tostring
local string_lower = string.lower
local string_match = string.match
local table_concat = table.concat

local STATE_KEY = "bagWatchItemsV1"

local BagWatchHud = {
    frame = nil,
    label = nil,
    visible = false,
}
ns.Features.BagWatchHud = BagWatchHud

local function ReadWatchList()
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then return {} end
    local raw = ps:GetState(STATE_KEY)
    if type(raw) == "table" and raw.schema == 1 and type(raw.items) == "table" then
        local out = {}
        for i = 1, #raw.items do
            local w = raw.items[i]
            if type(w) == "table" and type(w.itemID) == "number" then
                out[#out + 1] = { itemID = w.itemID, name = w.name, threshold = w.threshold or 5 }
            end
        end
        return out
    end
    return {}
end

local function WriteWatchList(items)
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.CanWrite) == "function" and ps:CanWrite()) then return false end
    ps:SetState(STATE_KEY, { schema = 1, items = items })
    return true
end

function BagWatchHud:EnsureFrame()
    if self.frame then return self.frame end
    W = ns.UI and ns.UI.Widgets
    T = ns.UI and ns.UI.Tokens
    if not (W and T and type(W.HudGlass) == "function") then return nil end
    local f = W.HudGlass(_G.UIParent, 260, 26, "ForeverSuiteBagWatchHud", T.ELEVATION.L0_HUD, {
        bg = { 0.05, 0.05, 0.07, 0.86 },
        border = T.BORDER.GOLD_SOFT,
    })
    f:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", 24, 180)
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(f, "bagWatchHud", nil)
    end
    if ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.RegisterHud) == "function" then
        ns.UI.HudLayout:RegisterHud("bagWatchHud", f, "가방 재료 카운터")
    end
    local lbl = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lbl:SetPoint("LEFT", f, "LEFT", 8, 0)
    lbl:SetPoint("RIGHT", f, "RIGHT", -8, 0)
    lbl:SetJustifyH("LEFT")
    f:Hide()
    self.frame = f
    self.label = lbl
    return f
end

function BagWatchHud:Refresh()
    local watch = ReadWatchList()
    local hudAllowed = true
    if ns.UI and ns.UI.HudLayout then
        if type(ns.UI.HudLayout.IsAllHudsEnabled) == "function" and (not ns.UI.HudLayout:IsAllHudsEnabled()) then
            hudAllowed = false
        elseif type(ns.UI.HudLayout.IsHudHidden) == "function" and ns.UI.HudLayout:IsHudHidden("bagWatchHud") then
            hudAllowed = false
        end
    end
    if (not hudAllowed) or #watch == 0 or (ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "showBagWatchHud") ~= true) then
        if self.frame then self.frame:Hide() end
        self.visible = false
        return {}
    end
    local bagCounts = {}
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.ScanBagItems) == "function" then
        local scanned = ns.Api.GameAdapters.ScanBagItems()
        for i = 1, #scanned do
            local it = scanned[i]
            if type(it) == "table" and type(it.itemID) == "number" then
                bagCounts[it.itemID] = (bagCounts[it.itemID] or 0) + (it.stackCount or it.count or 1)
            end
        end
    end
    local eval = ns.Domain.MerchantModel.EvaluateBagWatch(watch, bagCounts)
    local f = self:EnsureFrame()
    if f and self.label then
        local parts = {}
        for i = 1, #eval do
            local r = eval[i]
            local col = r.low and "|cffff6b6b" or "|cff5ce091"
            parts[#parts + 1] = col .. r.name .. ":" .. tostring(r.count) .. "|r"
        end
        self.label:SetText(table_concat(parts, " · "))
        f:Show()
        self.visible = true
    end
    return eval
end

function BagWatchHud:HandleCommand(rest)
    local sub, arg = string_match(rest or "", "^(%S+)%s*(.*)$")
    sub = sub and string_lower(sub) or "list"
    if sub == "add" and arg ~= "" then
        local id, linkName, tail = ns.Domain.MerchantModel.ParseItemArgWithTail(arg)
        if not id then
            ns.Api.SafeAPI.Print("사용법: /fs watchbar add <아이템ID|링크> [경고수량] [이름]")
            return false
        end
        local thrTok, nameTok = string_match(tail or "", "^(%S*)%s*(.*)$")
        local thr = tonumber(thrTok)
        local customName = ""
        if thr then
            customName = (nameTok or ""):match("^%s*(.-)%s*$") or ""
        else
            thr = 5
            customName = (tail or ""):match("^%s*(.-)%s*$") or ""
        end
        local nm = (customName ~= "" and customName) or linkName or ("#" .. tostring(id))
        local list = ReadWatchList()
        for i = 1, #list do
            if list[i].itemID == id then
                list[i].threshold = thr
                if nm ~= ("#" .. tostring(id)) then list[i].name = nm end
                WriteWatchList(list)
                ns.Api.ProfileStore:Set("ui", "showBagWatchHud", true)
                self:Refresh()
                ns.Api.SafeAPI.Print("가방 재료 카운터 갱신: " .. list[i].name .. " (경고 <=" .. tostring(thr) .. ")")
                return true
            end
        end
        list[#list + 1] = { itemID = id, name = nm, threshold = thr }
        WriteWatchList(list)
        ns.Api.ProfileStore:Set("ui", "showBagWatchHud", true)
        self:Refresh()
        ns.Api.SafeAPI.Print("가방 재료 카운터 추가: " .. nm .. " (경고 <=" .. tostring(thr) .. ")")
        return true
    elseif (sub == "del" or sub == "remove") and arg ~= "" then
        local id = ns.Domain.MerchantModel.ParseItemIDArg(arg)
        local list = ReadWatchList()
        local nextList = {}
        local removed = false
        for i = 1, #list do
            if list[i].itemID == id then removed = true else nextList[#nextList + 1] = list[i] end
        end
        if removed then
            WriteWatchList(nextList)
            self:Refresh()
            ns.Api.SafeAPI.Print("가방 재료 카운터에서 삭제했습니다.")
        end
        return removed
    elseif sub == "toggle" then
        local cur = ns.Api.ProfileStore:Get("ui", "showBagWatchHud") == true
        ns.Api.ProfileStore:Set("ui", "showBagWatchHud", not cur)
        self:Refresh()
        ns.Api.SafeAPI.Print("가방 재료 카운터 HUD: " .. (not cur and "ON" or "OFF"))
        return true
    else
        local list = ReadWatchList()
        ns.Api.SafeAPI.Print("가방 재료 카운터 (" .. tostring(#list) .. "개) · /fs watchbar add <ID> [경고수량] [이름] | toggle")
        return true
    end
end
