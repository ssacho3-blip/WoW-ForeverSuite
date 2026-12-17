-- Module: Secure/ConsumablesBarFactory.lua
-- Responsibility: UIParent-direct SecureActionButtonTemplate 6-slot consumables bar (OOC-only attribute writes,
--                 duplicate-eat prevention visual checkmark & dim lock).
-- Layer: Secure (CreateFrame with SecureActionButtonTemplate MUST parent to _G.UIParent; SetPoint relativeTo MUST be _G.UIParent or child->parent).
local _, ns = ...
ns.Secure = ns.Secure or {}

local type = type
local pcall = pcall
local tostring = tostring

local MAX_SLOTS = 6
local SLOT_SIZE = 32
local SLOT_GAP = 4
local DEFAULT_X = -260
local DEFAULT_Y = 128

local ConsumablesBarFactory = {
    buttons = {},
    visible = false,
}
ns.Secure.ConsumablesBarFactory = ConsumablesBarFactory

local function InCombat()
    if ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.InCombat) == "function" then
        return ns.Api.SafeAPI.InCombat()
    end
    if type(_G.InCombatLockdown) == "function" then
        local ok, res = pcall(_G.InCombatLockdown)
        if not ok then return true end
        return res == true
    end
    return false
end

function ConsumablesBarFactory:EnsurePool()
    if self.buttons[1] then
        return self.buttons
    end
    for i = 1, MAX_SLOTS do
        local btn = _G.CreateFrame("Button", "ForeverSuiteConsumableSlot" .. tostring(i), _G.UIParent, "SecureActionButtonTemplate")
        btn:SetSize(SLOT_SIZE, SLOT_SIZE)
        local xOff = DEFAULT_X + (i - 1) * (SLOT_SIZE + SLOT_GAP)
        btn:SetPoint("BOTTOM", _G.UIParent, "BOTTOM", xOff, DEFAULT_Y)
        btn:SetFrameStrata("MEDIUM")
        btn:SetFrameLevel(20)
        if type(btn.RegisterForClicks) == "function" then
            pcall(btn.RegisterForClicks, btn, "AnyUp", "AnyDown")
        end

        local bg = btn:CreateTexture(nil, "BACKGROUND")
        bg:SetAllPoints(btn)
        bg:SetColorTexture(0.08, 0.10, 0.14, 0.90)

        local icon = btn:CreateTexture(nil, "ARTWORK")
        icon:SetPoint("TOPLEFT", btn, "TOPLEFT", 2, -2)
        icon:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
        btn._icon = icon

        local check = btn:CreateTexture(nil, "OVERLAY")
        check:SetSize(16, 16)
        check:SetPoint("TOPRIGHT", btn, "TOPRIGHT", -1, -1)
        if type(check.SetTexture) == "function" then
            pcall(check.SetTexture, check, "Interface\\RaidFrame\\ReadyCheck-Ready")
        end
        check:Hide()
        btn._check = check

        local countLbl = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        countLbl:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 2)
        countLbl:SetText("")
        btn._countLbl = countLbl

        btn:Hide()
        self.buttons[i] = btn
    end
    return self.buttons
end

function ConsumablesBarFactory:ApplySlots(slotStates, showBar, resolveIconFn)
    if InCombat() then
        return false, "IN_COMBAT"
    end
    local pool = self:EnsurePool()
    self.visible = showBar == true
    for i = 1, MAX_SLOTS do
        local btn = pool[i]
        local st = (showBar == true and type(slotStates) == "table") and slotStates[i] or nil
        if st and type(st.item) == "table" and type(st.item.itemID) == "number" then
            if st.clickAllowed then
                btn:SetAttribute("type", "item")
                btn:SetAttribute("item", "item:" .. tostring(st.item.itemID))
            else
                -- Duplicate-eat guard: clear item action while buff is safely active or item missing
                btn:SetAttribute("type", nil)
                btn:SetAttribute("item", nil)
            end
            local tex = (type(resolveIconFn) == "function") and resolveIconFn(st.item.itemID) or nil
            if btn._icon and type(btn._icon.SetTexture) == "function" then
                pcall(btn._icon.SetTexture, btn._icon, tex)
            end
            if btn._icon and btn._check then
                if st.state == "ACTIVE_LOCKED" then
                    btn._icon:SetAlpha(0.45)
                    btn._check:Show()
                elseif st.state == "UNVERIFIED_LOCKED" then
                    btn._icon:SetAlpha(0.35)
                    btn._check:Hide()
                elseif st.state == "MISSING" then
                    btn._icon:SetAlpha(0.28)
                    btn._check:Hide()
                else
                    btn._icon:SetAlpha(1.0)
                    btn._check:Hide()
                end
            end
            local cnt = (type(st.count) == "number" and st.count > 0) and st.count or 0
            btn._countLbl:SetText(tostring(cnt))
            btn._slotState = st
            btn:Show()
        else
            btn:SetAttribute("type", nil)
            btn:SetAttribute("item", nil)
            if btn._icon and type(btn._icon.SetTexture) == "function" then
                pcall(btn._icon.SetTexture, btn._icon, nil)
            end
            btn._slotState = nil
            btn:Hide()
        end
    end
    return true, nil
end
