-- Module: Secure/FishingCastButton.lua
-- Responsibility: F2 Zero-Taint SecureActionButtonTemplate + SecureHandlerStateTemplate for safe OOC double-right-click Fishing cast.
--                 Parent is strictly _G.UIParent. Uses Blizzard's restricted [combat] state driver (`self:ClearBindings()`)
--                 plus transient double-click arming (0.35s) so BUTTON2 is NEVER stuck during combat lockdown.
-- Layer: Secure
local _, ns = ...
ns.Secure = ns.Secure or {}

local FishingCastButton = {
    button = nil,
    interactFrame = nil,
    interactBoundKey = nil,
    dockCastBtn = nil,
    dockLureBtn = nil,
    dockExtraBtn = nil,
    dockVisible = false,
    dockAnchor = nil,
    lastLure = nil,
    lastExtraOpen = nil,
    enabled = false,
    bound = false,
    armedUntil = 0,
    lastDownAt = 0,
    lastDownX = nil,
    lastDownY = nil,
    suppressNextUp = false,
    lastSuppressAt = 0,
    worldHooked = false,
    clearTimerGen = 0,
    resyncTimerGen = 0,
}
ns.Secure.FishingCastButton = FishingCastButton

local function StyleDockSecureButton(btn, labelText, accentGold)
    if not btn then return end
    local bg = btn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints(btn)
    if accentGold then
        bg:SetColorTexture(0.24, 0.19, 0.07, 0.92)
    else
        bg:SetColorTexture(0.11, 0.13, 0.18, 0.90)
    end
    local hl = btn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints(btn)
    hl:SetColorTexture(0.84, 0.69, 0.28, 0.24)
    local topLine = btn:CreateTexture(nil, "BORDER")
    topLine:SetHeight(1)
    topLine:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0)
    topLine:SetPoint("TOPRIGHT", btn, "TOPRIGHT", 0, 0)
    topLine:SetColorTexture(0.84, 0.69, 0.28, accentGold and 0.85 or 0.45)
    local botLine = btn:CreateTexture(nil, "BORDER")
    botLine:SetHeight(1)
    botLine:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 0)
    botLine:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0)
    botLine:SetColorTexture(0.84, 0.69, 0.28, accentGold and 0.65 or 0.35)
    local lbl = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    lbl:SetPoint("CENTER", btn, "CENTER", 0, 0)
    lbl:SetText(labelText or "")
    if accentGold then
        lbl:SetTextColor(0.98, 0.86, 0.44, 1)
    else
        lbl:SetTextColor(0.88, 0.91, 0.96, 1)
    end
    btn._fsBg = bg
    btn._fsLabel = lbl
end

local function ResolveFishingSpellName()
    if ns.Api and ns.Api.GameAdapters then
        if type(ns.Api.GameAdapters.GetFishingSpellNameSafe) == "function" then
            return ns.Api.GameAdapters.GetFishingSpellNameSafe()
        end
        if type(ns.Api.GameAdapters.GetSpellName) == "function" then
            local n = ns.Api.GameAdapters.GetSpellName(7620)
            if type(n) == "string" and n ~= "" then return n end
        end
    end
    return "낚시"
end

function FishingCastButton:EnsureDockButtons()
    if self.dockCastBtn and self.dockLureBtn then
        return self.dockCastBtn, self.dockLureBtn
    end
    if type(_G.CreateFrame) ~= "function" then
        return nil, nil
    end
    local spellName = ResolveFishingSpellName()

    if not self.dockCastBtn then
        local cbtn = CreateFrame("Button", "ForeverSuiteFishingDockCastBtn", _G.UIParent, "SecureActionButtonTemplate,SecureHandlerStateTemplate")
        if cbtn then
            cbtn:SetSize(134, 24)
            if type(cbtn.SetClampedToScreen) == "function" then
                pcall(cbtn.SetClampedToScreen, cbtn, true)
            end
            if type(cbtn.RegisterForClicks) == "function" then
                pcall(cbtn.RegisterForClicks, cbtn, "LeftButtonUp", "RightButtonUp", "LeftButtonDown", "RightButtonDown")
            end
            if type(cbtn.SetAttribute) == "function" then
                -- CRITICAL for WoW 1.60.1 (ActionButtonUseKeyDown=1 default): register Down+Up & pin useOnKeyDown=false!
                pcall(cbtn.SetAttribute, cbtn, "useOnKeyDown", false)
                pcall(cbtn.SetAttribute, cbtn, "type", "spell")
                pcall(cbtn.SetAttribute, cbtn, "spell", spellName)
                pcall(cbtn.SetAttribute, cbtn, "type1", "spell")
                pcall(cbtn.SetAttribute, cbtn, "spell1", spellName)
                pcall(cbtn.SetAttribute, cbtn, "*type1", "spell")
                pcall(cbtn.SetAttribute, cbtn, "*spell1", spellName)
                pcall(cbtn.SetAttribute, cbtn, "type2", "macro")
                pcall(cbtn.SetAttribute, cbtn, "macrotext2", "")
                pcall(cbtn.SetAttribute, cbtn, "*type2", "macro")
                pcall(cbtn.SetAttribute, cbtn, "*macrotext2", "")
                pcall(cbtn.SetAttribute, cbtn, "fsVisible", false)
                pcall(cbtn.SetAttribute, cbtn, "_onstate-combat", "if newstate == 1 or newstate == '1' then self:Hide() elseif self:GetAttribute('fsVisible') then self:Show() end")
            end
            if type(_G.RegisterStateDriver) == "function" then
                pcall(_G.RegisterStateDriver, cbtn, "combat", "[combat] 1; 0")
            end
            StyleDockSecureButton(cbtn, "★ 낚시 시전", true)
            if type(cbtn.SetScript) == "function" then
                pcall(cbtn.SetScript, cbtn, "OnEnter", function(selfBtn)
                    if _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
                        _G.GameTooltip:SetOwner(selfBtn, "ANCHOR_TOP")
                        _G.GameTooltip:SetText("★ 원클릭 낚시 시전", 0.98, 0.86, 0.44)
                        _G.GameTooltip:AddLine("좌클릭: 즉시 낚시 시전", 0.92, 0.94, 0.96, true)
                        _G.GameTooltip:AddLine("우클릭: 가방 최고 미끼 자동 적용", 0.56, 0.94, 0.66, true)
                        _G.GameTooltip:AddLine("팁: 물 위 빈 곳 더블 우클릭으로도 자동 시전!", 0.72, 0.84, 0.98, true)
                        _G.GameTooltip:Show()
                    end
                end)
                pcall(cbtn.SetScript, cbtn, "OnLeave", function()
                    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then _G.GameTooltip:Hide() end
                end)
            end
            if type(cbtn.Hide) == "function" then cbtn:Hide() end
        end
        self.dockCastBtn = cbtn
    end

    if not self.dockLureBtn then
        local lbtn = CreateFrame("Button", "ForeverSuiteFishingDockLureBtn", _G.UIParent, "SecureActionButtonTemplate,SecureHandlerStateTemplate")
        if lbtn then
            lbtn:SetSize(134, 24)
            if type(lbtn.SetClampedToScreen) == "function" then
                pcall(lbtn.SetClampedToScreen, lbtn, true)
            end
            if type(lbtn.RegisterForClicks) == "function" then
                pcall(lbtn.RegisterForClicks, lbtn, "LeftButtonUp", "RightButtonUp", "LeftButtonDown", "RightButtonDown")
            end
            if type(lbtn.SetAttribute) == "function" then
                pcall(lbtn.SetAttribute, lbtn, "useOnKeyDown", false)
                pcall(lbtn.SetAttribute, lbtn, "type", "macro")
                pcall(lbtn.SetAttribute, lbtn, "macrotext", "")
                pcall(lbtn.SetAttribute, lbtn, "fsVisible", false)
                pcall(lbtn.SetAttribute, lbtn, "_onstate-combat", "if newstate == 1 or newstate == '1' then self:Hide() elseif self:GetAttribute('fsVisible') then self:Show() end")
            end
            if type(_G.RegisterStateDriver) == "function" then
                pcall(_G.RegisterStateDriver, lbtn, "combat", "[combat] 1; 0")
            end
            StyleDockSecureButton(lbtn, "미끼 없음", false)
            if type(lbtn.SetScript) == "function" then
                pcall(lbtn.SetScript, lbtn, "OnEnter", function(selfBtn)
                    if _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
                        _G.GameTooltip:SetOwner(selfBtn, "ANCHOR_TOP")
                        local lure = FishingCastButton.lastLure
                        if type(lure) == "table" and type(lure.itemID) == "number" then
                            _G.GameTooltip:SetText("원클릭 미끼 적용: " .. tostring(lure.name or ("미끼 +" .. tostring(lure.bonus or 0))), 0.56, 0.94, 0.66)
                            _G.GameTooltip:AddLine("클릭: 가방 최고 미끼를 장착된 낚싯대(16번 슬롯)에 적용", 0.92, 0.94, 0.96, true)
                        else
                            _G.GameTooltip:SetText("가방에 사용 가능한 미끼 없음", 0.85, 0.72, 0.44)
                            _G.GameTooltip:AddLine("반짝이는 미끼 / 밤벌레 / 빛나는 미끼 / 유인기를 보유하면 1클릭 적용됩니다.", 0.80, 0.83, 0.88, true)
                        end
                        _G.GameTooltip:Show()
                    end
                end)
                pcall(lbtn.SetScript, lbtn, "OnLeave", function()
                    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then _G.GameTooltip:Hide() end
                end)
            end
            if type(lbtn.Hide) == "function" then lbtn:Hide() end
        end
        self.dockLureBtn = lbtn
    end

    return self.dockCastBtn, self.dockLureBtn
end

function FishingCastButton:SyncDock(anchorFrame, visible, lureInfo, isResync)
    self.dockAnchor = anchorFrame or self.dockAnchor
    self.dockVisible = visible == true
    self.lastLure = lureInfo
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("fishing:syncDock", function()
                FishingCastButton:SyncDock(FishingCastButton.dockAnchor, FishingCastButton.dockVisible, FishingCastButton.lastLure)
            end)
        end
        return false, "DEFERRED_COMBAT"
    end
    local cbtn, lbtn = self:EnsureDockButtons()
    if not (cbtn and lbtn) then
        return false, "UNSUPPORTED"
    end
    if (not self.dockVisible) or (not self.dockAnchor) then
        self.resyncTimerGen = (self.resyncTimerGen or 0) + 1
        if type(cbtn.SetAttribute) == "function" then pcall(cbtn.SetAttribute, cbtn, "fsVisible", false) end
        if type(lbtn.SetAttribute) == "function" then pcall(lbtn.SetAttribute, lbtn, "fsVisible", false) end
        if type(cbtn.Hide) == "function" then cbtn:Hide() end
        if type(lbtn.Hide) == "function" then lbtn:Hide() end
        return true, "HIDDEN"
    end

    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local function SafeNum(fn, obj)
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, obj)
        if ok and (not (isSec and isSec(v))) and type(v) == "number" and v == v and v < 1e12 and v > -1e12 then
            return v
        end
        return nil
    end

    local spellName = ResolveFishingSpellName()
    local strata = "LOW"
    if type(self.dockAnchor.GetFrameStrata) == "function" then
        local okS, st = pcall(self.dockAnchor.GetFrameStrata, self.dockAnchor)
        if okS and (not (isSec and isSec(st))) and type(st) == "string" and st ~= "" then
            strata = st
        end
    end
    local rawLvl = SafeNum(self.dockAnchor.GetFrameLevel, self.dockAnchor)
    local lvl = (rawLvl or 10) + 15
    local lureMacro = (type(lureInfo) == "table" and type(lureInfo.itemID) == "number")
        and ("/use item:" .. tostring(lureInfo.itemID) .. "\n/use 16") or ""

    -- Resolve dockAnchor geometry into UIParent coordinates so protected SecureActionButtons
    -- NEVER anchor directly to an insecure frame (prevents WoW anchor-family combat lockdown propagation!).
    local uiScale = (_G.UIParent and SafeNum(_G.UIParent.GetEffectiveScale, _G.UIParent)) or 1.0
    if uiScale <= 0 then uiScale = 1.0 end
    local aScale = SafeNum(self.dockAnchor.GetEffectiveScale, self.dockAnchor) or uiScale
    if aScale <= 0 then aScale = uiScale end
    local ratio = aScale / uiScale
    local aLeft = SafeNum(self.dockAnchor.GetLeft, self.dockAnchor)
    local aRight = SafeNum(self.dockAnchor.GetRight, self.dockAnchor)
    local aBottom = SafeNum(self.dockAnchor.GetBottom, self.dockAnchor)
    local uiLeft, uiRight, uiBottom
    local usedFallbackRect = false
    if aLeft and aRight and aBottom and aRight > aLeft then
        uiLeft, uiRight, uiBottom = aLeft * ratio, aRight * ratio, aBottom * ratio
    else
        usedFallbackRect = true
        local eff = (ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.GetEffectiveAnchor) == "function")
            and ns.UI.HudLayout:GetEffectiveAnchor("fishingCard") or nil
        if type(eff) ~= "table" or type(eff.x) ~= "number" or type(eff.y) ~= "number" then
            if type(cbtn.SetAttribute) == "function" then pcall(cbtn.SetAttribute, cbtn, "fsVisible", false) end
            if type(lbtn.SetAttribute) == "function" then pcall(lbtn.SetAttribute, lbtn, "fsVisible", false) end
            if type(cbtn.Hide) == "function" then pcall(cbtn.Hide, cbtn) end
            if type(lbtn.Hide) == "function" then pcall(lbtn.Hide, lbtn) end
            return false, "GEOMETRY_UNAVAILABLE"
        end
        local fScale = (type(self.dockAnchor._fsHudScale) == "number" and self.dockAnchor._fsHudScale > 0)
            and self.dockAnchor._fsHudScale or (eff.scale or 1.0)
        local uiW = (_G.UIParent and SafeNum(_G.UIParent.GetWidth, _G.UIParent)) or 1366
        local uiH = (_G.UIParent and SafeNum(_G.UIParent.GetHeight, _G.UIParent)) or 768
        if uiW <= 0 then uiW = 1366 end
        if uiH <= 0 then uiH = 768 end
        local rawW = SafeNum(self.dockAnchor.GetWidth, self.dockAnchor)
        local rawH = SafeNum(self.dockAnchor.GetHeight, self.dockAnchor)
        local w = ((rawW and rawW > 0) and rawW or 292) * fScale
        local h = ((rawH and rawH > 0) and rawH or 174) * fScale
        local relPt = type(eff.relPoint) == "string" and eff.relPoint or (type(eff.point) == "string" and eff.point or "BOTTOMLEFT")
        local pt = type(eff.point) == "string" and eff.point or "BOTTOMLEFT"
        local rx = string.find(relPt, "LEFT", 1, true) and 0 or (string.find(relPt, "RIGHT", 1, true) and uiW or (uiW * 0.5))
        local ry = string.find(relPt, "BOTTOM", 1, true) and 0 or (string.find(relPt, "TOP", 1, true) and uiH or (uiH * 0.5))
        local px = rx + eff.x * fScale
        local py = ry + eff.y * fScale
        uiLeft = string.find(pt, "LEFT", 1, true) and px or (string.find(pt, "RIGHT", 1, true) and (px - w) or (px - w * 0.5))
        uiBottom = string.find(pt, "BOTTOM", 1, true) and py or (string.find(pt, "TOP", 1, true) and (py - h) or (py - h * 0.5))
        if uiLeft < 0 then uiLeft = 0 elseif uiLeft > (uiW - w) and uiW > w then uiLeft = uiW - w end
        if uiBottom < 0 then uiBottom = 0 elseif uiBottom > (uiH - h) and uiH > h then uiBottom = uiH - h end
        uiRight = uiLeft + w
    end
    local btnScale = (type(self.dockAnchor._fsHudScale) == "number" and self.dockAnchor._fsHudScale > 0)
        and self.dockAnchor._fsHudScale or ratio
    if type(btnScale) ~= "number" or btnScale <= 0 then btnScale = 1.0 end
    if type(cbtn.SetScale) == "function" then pcall(cbtn.SetScale, cbtn, btnScale) end
    if type(lbtn.SetScale) == "function" then pcall(lbtn.SetScale, lbtn, btnScale) end

    cbtn:ClearAllPoints()
    cbtn:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", (uiLeft / btnScale) + 8, (uiBottom / btnScale) + 8)
    if type(cbtn.SetFrameStrata) == "function" then cbtn:SetFrameStrata(strata) end
    if type(cbtn.SetFrameLevel) == "function" then cbtn:SetFrameLevel(lvl) end
    if type(cbtn.SetAttribute) == "function" then
        pcall(cbtn.SetAttribute, cbtn, "useOnKeyDown", false)
        pcall(cbtn.SetAttribute, cbtn, "type", "spell")
        pcall(cbtn.SetAttribute, cbtn, "spell", spellName)
        pcall(cbtn.SetAttribute, cbtn, "type1", "spell")
        pcall(cbtn.SetAttribute, cbtn, "spell1", spellName)
        pcall(cbtn.SetAttribute, cbtn, "*type1", "spell")
        pcall(cbtn.SetAttribute, cbtn, "*spell1", spellName)
        pcall(cbtn.SetAttribute, cbtn, "type2", "macro")
        pcall(cbtn.SetAttribute, cbtn, "macrotext2", lureMacro)
        pcall(cbtn.SetAttribute, cbtn, "*type2", "macro")
        pcall(cbtn.SetAttribute, cbtn, "*macrotext2", lureMacro)
        pcall(cbtn.SetAttribute, cbtn, "fsVisible", true)
    end
    cbtn:Show()

    lbtn:ClearAllPoints()
    -- Placed in the middle row right side (next to Fishing Pole <-> Combat Weapon swap button)
    lbtn:SetPoint("BOTTOMRIGHT", _G.UIParent, "BOTTOMLEFT", (uiRight / btnScale) - 8, (uiBottom / btnScale) + 40)
    if type(lbtn.SetFrameStrata) == "function" then lbtn:SetFrameStrata(strata) end
    if type(lbtn.SetFrameLevel) == "function" then lbtn:SetFrameLevel(lvl) end
    if type(lbtn.SetAttribute) == "function" then
        pcall(lbtn.SetAttribute, lbtn, "useOnKeyDown", false)
        pcall(lbtn.SetAttribute, lbtn, "fsVisible", true)
    end
    if lureMacro ~= "" then
        if type(lbtn.SetAttribute) == "function" then
            pcall(lbtn.SetAttribute, lbtn, "type", "macro")
            pcall(lbtn.SetAttribute, lbtn, "macrotext", lureMacro)
        end
        if lbtn._fsLabel then
            lbtn._fsLabel:SetText("미끼 +" .. tostring(lureInfo.bonus or 0) .. " (" .. tostring(lureInfo.count or 1) .. ")")
            lbtn._fsLabel:SetTextColor(0.56, 0.94, 0.66, 1)
        end
    else
        if type(lbtn.SetAttribute) == "function" then
            pcall(lbtn.SetAttribute, lbtn, "type", "macro")
            pcall(lbtn.SetAttribute, lbtn, "macrotext", "")
        end
        if lbtn._fsLabel then
            lbtn._fsLabel:SetText("미끼 없음")
            lbtn._fsLabel:SetTextColor(0.60, 0.63, 0.68, 1)
        end
    end
    lbtn:Show()
    -- If dockAnchor had not completed its first layout pass yet, schedule at most ONE short resync to snap to exact live rect.
    if usedFallbackRect and (not isResync) and ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
        self.resyncTimerGen = (self.resyncTimerGen or 0) + 1
        local gen = self.resyncTimerGen
        ns.Api.GameAdapters.RunAfter(0.05, function()
            if FishingCastButton.resyncTimerGen == gen and FishingCastButton.dockVisible and FishingCastButton.dockAnchor then
                FishingCastButton:SyncDock(FishingCastButton.dockAnchor, true, FishingCastButton.lastLure, true)
                if FishingCastButton.lastExtraOpen then
                    FishingCastButton:SyncExtraOpenButton(FishingCastButton.dockAnchor, true, FishingCastButton.lastExtraOpen)
                end
            end
        end)
    end
    return true, "SHOWN"
end

local function ShouldSuppressEasyCastArming()
    local ga = ns.Api and ns.Api.GameAdapters
    if not ga then return false end
    if type(ga.IsPlayerChannelingFishing) == "function" and ga.IsPlayerChannelingFishing() then
        return true, "CHANNELING_FISHING"
    end
    if type(ga.IsLootFrameOpenSafe) == "function" and ga.IsLootFrameOpenSafe() then
        return true, "LOOT_OPEN"
    end
    if type(ga.IsLeftMouseButtonDownSafe) == "function" and ga.IsLeftMouseButtonDownSafe() then
        return true, "LEFT_BUTTON_HELD"
    end
    if type(ga.IsPlayerSwimmingSafe) == "function" and ga.IsPlayerSwimmingSafe() then
        return true, "SWIMMING"
    end
    if type(ga.IsPlayerMounted) == "function" and ga.IsPlayerMounted() then
        return true, "MOUNTED"
    end
    return false, nil
end

function FishingCastButton:OnWorldMouseDown(mouseBtn)
    if mouseBtn ~= "RightButton" or not self.enabled then
        return
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local now = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
    if self.bound then
        -- Already armed: let override click handle this 2nd right-click without resetting arm state
        self.suppressNextUp = true
        self.lastDownAt = 0
        return
    end
    local suppress = ShouldSuppressEasyCastArming()
    if suppress then
        -- Clicking the bobber while fishing, looting, swimming, or steering with LMB+RMB must NEVER arm BUTTON2!
        self.suppressNextUp = true
        self.lastSuppressAt = now
        self.lastDownAt, self.lastDownX, self.lastDownY = 0, nil, nil
        return
    end
    if self.lastSuppressAt > 0 and now >= self.lastSuppressAt and (now - self.lastSuppressAt) < 0.25 then
        self.suppressNextUp = true
        self.lastDownAt, self.lastDownX, self.lastDownY = 0, nil, nil
        return
    end
    self.suppressNextUp = false
    self.lastDownAt = now
    if ga and type(ga.GetCursorScreenPosition) == "function" then
        self.lastDownX, self.lastDownY = ga.GetCursorScreenPosition()
    else
        self.lastDownX, self.lastDownY = nil, nil
    end
end

function FishingCastButton:OnWorldMouseUp(mouseBtn)
    if mouseBtn ~= "RightButton" or not self.enabled then return false, "IGNORED" end
    if self.suppressNextUp then
        self.suppressNextUp = false
        self.lastDownAt, self.lastDownX, self.lastDownY = 0, nil, nil
        return false, "SUPPRESSED"
    end
    local suppress, supReason = ShouldSuppressEasyCastArming()
    if suppress then
        local ga = ns.Api and ns.Api.GameAdapters
        self.lastSuppressAt = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
        self.lastDownAt, self.lastDownX, self.lastDownY = 0, nil, nil
        return false, supReason or "SUPPRESSED"
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local now = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
    local downAt, dx0, dy0 = self.lastDownAt, self.lastDownX, self.lastDownY
    self.lastDownAt, self.lastDownX, self.lastDownY = 0, nil, nil
    if downAt <= 0 or (now - downAt) > 0.40 then
        return false, "HELD_OR_SLOW"
    end
    if type(dx0) == "number" and type(dy0) == "number"
        and ga and type(ga.GetCursorScreenPosition) == "function"
    then
        local ux, uy = ga.GetCursorScreenPosition()
        if type(ux) == "number" and type(uy) == "number" then
            -- Normalize raw physical cursor pixels by UIParent effective scale so 4K/Retina micro-jitter never cancels EasyCast!
            local uiScale = 1.0
            if _G.UIParent and type(_G.UIParent.GetEffectiveScale) == "function" then
                local okS, s = pcall(_G.UIParent.GetEffectiveScale, _G.UIParent)
                local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
                if okS and (not (isSec and isSec(s))) and type(s) == "number" and s > 0 then
                    uiScale = s
                end
            end
            local maxDriftPx = math.max(12, 12 * uiScale)
            if math.abs(ux - dx0) > maxDriftPx or math.abs(uy - dy0) > maxDriftPx then
                return false, "DRAGGED"
            end
        end
    end
    return self:OnWorldRightClick()
end

function FishingCastButton:EnsureButton()
    if self.button then return self.button end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then return nil end
    if type(_G.CreateFrame) ~= "function" then return nil end
    local btn = CreateFrame("Button", "ForeverSuiteSecureFishingBtn", _G.UIParent, "SecureActionButtonTemplate,SecureHandlerStateTemplate")
    if btn then
        local spellName = ResolveFishingSpellName()
        -- Keep offscreen, mouse-disabled, and Shown so SetOverrideBindingClick NEVER silently drops on hidden frames in WoW 1.60.1!
        if type(btn.SetSize) == "function" then pcall(btn.SetSize, btn, 1, 1) end
        if type(btn.ClearAllPoints) == "function" then pcall(btn.ClearAllPoints, btn) end
        if type(btn.SetPoint) == "function" then pcall(btn.SetPoint, btn, "TOPLEFT", _G.UIParent, "TOPLEFT", -100, 100) end
        if type(btn.EnableMouse) == "function" then pcall(btn.EnableMouse, btn, false) end
        if type(btn.RegisterForClicks) == "function" then
            -- Register AnyUp+AnyDown with useOnKeyDown=false so override clicks fire reliably regardless of ActionButtonUseKeyDown CVar
            pcall(btn.RegisterForClicks, btn, "AnyUp", "AnyDown")
        end
        if type(btn.SetAttribute) == "function" then
            pcall(btn.SetAttribute, btn, "useOnKeyDown", false)
            pcall(btn.SetAttribute, btn, "type", "spell")
            pcall(btn.SetAttribute, btn, "spell", spellName)
            pcall(btn.SetAttribute, btn, "type1", "spell")
            pcall(btn.SetAttribute, btn, "spell1", spellName)
            pcall(btn.SetAttribute, btn, "*type1", "spell")
            pcall(btn.SetAttribute, btn, "*spell1", spellName)
            -- Restricted Blizzard combat state driver: clears override bindings atomically BEFORE combat lockdown!
            local okAttr = pcall(btn.SetAttribute, btn, "_onstate-combat", "if newstate == 1 or newstate == '1' then self:ClearBindings() end")
            local okDriver = false
            if okAttr and type(_G.RegisterStateDriver) == "function" then
                okDriver = pcall(_G.RegisterStateDriver, btn, "combat", "[combat] 1; 0") == true
            end
            btn._fsCombatDriverWired = (okAttr == true and okDriver == true)
        end
        if type(btn.SetScript) == "function" then
            pcall(btn.SetScript, btn, "PostClick", function(_, _, down)
                -- Disarm only on release (down == false or nil) so key-down never strips the binding before release casts!
                if not down then
                    FishingCastButton:DisarmNow()
                end
            end)
        end
        if type(btn.Show) == "function" then pcall(btn.Show, btn) end
    end
    self.button = btn

    -- Arm ONLY on stationary quick right-click release (<=0.22s and <=6px cursor movement), so camera drags NEVER arm!
    if (not self.worldHooked) and type(_G.WorldFrame) == "table" and type(_G.WorldFrame.HookScript) == "function" then
        self.worldHooked = true
        pcall(_G.WorldFrame.HookScript, _G.WorldFrame, "OnMouseDown", function(_, mouseBtn)
            FishingCastButton:OnWorldMouseDown(mouseBtn)
        end)
        pcall(_G.WorldFrame.HookScript, _G.WorldFrame, "OnMouseUp", function(_, mouseBtn)
            FishingCastButton:OnWorldMouseUp(mouseBtn)
        end)
    end
    return btn
end

function FishingCastButton:DisarmNow()
    self.armedUntil = 0
    if not self.bound then return true, "ALREADY_CLEAR" end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        -- P2-11: Only claim CLEARED_BY_STATE_DRIVER when the restricted combat driver was actually verified wired!
        if self.button and self.button._fsCombatDriverWired then
            self.bound = false
            return true, "CLEARED_BY_STATE_DRIVER"
        end
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("fishingCast:disarm", function()
                FishingCastButton:DisarmNow()
            end)
        end
        return false, "DEFERRED_DISARM"
    end
    if self.button and type(_G.ClearOverrideBindings) == "function" then
        pcall(_G.ClearOverrideBindings, self.button)
    end
    self.bound = false
    return true, "CLEARED"
end

-- One-Key Fishing Interact override frame: temporarily binds a key (e.g. F/G/V/MOUSEWHEELDOWN)
-- to Blizzard's native INTERACTTARGET while FishingCardHud One-Key mode is active,
-- and clears atomically via restricted [combat] state driver on combat lockdown!
function FishingCastButton:EnsureInteractFrame()
    if self.interactFrame then return self.interactFrame end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then return nil end
    if type(_G.CreateFrame) ~= "function" then return nil end
    if type(_G.RegisterStateDriver) ~= "function" then return nil end
    local f = _G.ForeverSuiteFishingInteractKeyFrame
        or CreateFrame("Frame", "ForeverSuiteFishingInteractKeyFrame", _G.UIParent, "SecureHandlerStateTemplate")
    if not f or type(f.SetAttribute) ~= "function" then
        return nil
    end
    local okAttr = pcall(f.SetAttribute, f, "_onstate-combat", "if newstate == 1 or newstate == '1' then self:ClearBindings() end")
    local okDriver = okAttr and pcall(_G.RegisterStateDriver, f, "combat", "[combat] 1; 0")
    if not (okAttr and okDriver) then
        return nil
    end
    f._fsCombatDriverWired = true
    self.interactFrame = f
    return f
end

function FishingCastButton:SetInteractKeyOverride(enabled, key)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if not enabled then
        if self.interactFrame and type(_G.ClearOverrideBindings) == "function" then
            pcall(_G.ClearOverrideBindings, self.interactFrame)
        end
        self.interactBoundKey = nil
        return true, "CLEARED"
    end
    if type(key) ~= "string" or key == "" then
        return false, "INVALID_KEY"
    end
    local f = self:EnsureInteractFrame()
    if not (f and f._fsCombatDriverWired) or type(_G.SetOverrideBinding) ~= "function" then
        return false, "COMBAT_DRIVER_UNAVAILABLE"
    end
    if type(_G.ClearOverrideBindings) == "function" then
        pcall(_G.ClearOverrideBindings, f)
    end
    local ok = pcall(_G.SetOverrideBinding, f, true, key, "INTERACTTARGET")
    if not ok then
        self.interactBoundKey = nil
        return false, "BIND_FAILED"
    end
    self.interactBoundKey = key
    return true, "BOUND"
end

-- Called on PLAYER_REGEN_DISABLED: reflects restricted state driver clear without calling protected ClearOverrideBindings in lockdown
function FishingCastButton:OnCombatEntered()
    self.armedUntil = 0
    -- Safe no-op on live WoW (restricted _onstate-combat state driver owns ClearBindings); invoked in mock harness for EasyCast button
    if self.button and self.button._fsCombatDriverWired then
        if type(self.button.ClearBindings) == "function" then
            pcall(self.button.ClearBindings, self.button)
        end
        self.bound = false
    elseif self.bound and ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
        ns.Secure.CombatQueue:RunOrDefer("fishingCast:disarm", function()
            FishingCastButton:DisarmNow()
        end)
    end
    self.interactBoundKey = nil
    return true, (self.button and self.button._fsCombatDriverWired) and "CLEARED_BY_STATE_DRIVER" or "DEFERRED_DISARM"
end

function FishingCastButton:OnWorldRightClick()
    if not self.enabled then return false, "DISABLED" end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then return false, "IN_COMBAT" end
    local btn = self:EnsureButton()
    if not btn then return false, "UNSUPPORTED" end
    -- P2-11: Refuse EasyCast override binding if combat state driver failed to register!
    if not btn._fsCombatDriverWired then
        return false, "COMBAT_DRIVER_UNAVAILABLE"
    end
    local spellName = ResolveFishingSpellName()
    if type(btn.SetAttribute) == "function" then
        pcall(btn.SetAttribute, btn, "type", "spell")
        pcall(btn.SetAttribute, btn, "spell", spellName)
        pcall(btn.SetAttribute, btn, "type1", "spell")
        pcall(btn.SetAttribute, btn, "spell1", spellName)
        pcall(btn.SetAttribute, btn, "*type1", "spell")
        pcall(btn.SetAttribute, btn, "*spell1", spellName)
    end
    if type(btn.Show) == "function" then
        pcall(btn.Show, btn)
    end
    local ga = ns.Api and ns.Api.GameAdapters
    local now = (ga and type(ga.GetMonotonicTime) == "function" and ga.GetMonotonicTime()) or 0
    if type(_G.SetOverrideBindingClick) == "function" then
        local ok = pcall(_G.SetOverrideBindingClick, btn, true, "BUTTON2", "ForeverSuiteSecureFishingBtn")
        if not ok then
            self.bound = false
            return false, "BIND_FAILED"
        end
        self.bound = true
    else
        return false, "UNSUPPORTED"
    end
    self.armedUntil = now + 0.75
    self.clearTimerGen = self.clearTimerGen + 1
    local gen = self.clearTimerGen
    local timerOk = false
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
        timerOk = ns.Api.GameAdapters.RunAfter(0.78, function()
            if FishingCastButton.clearTimerGen == gen then
                FishingCastButton:DisarmNow()
            end
        end) == true
    end
    if not timerOk then
        -- Fail-Closed: if disarm timer could not be scheduled, clear override immediately OOC so BUTTON2 never stays stuck!
        self:DisarmNow()
        return false, "TIMER_UNAVAILABLE"
    end
    return true, "ARMED"
end

function FishingCastButton:SetActive(enabled)
    local want = enabled == true
    if not want then
        self.enabled = false
        return self:DisarmNow()
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local btn = self:EnsureButton()
    if not btn then return false, "UNSUPPORTED" end
    self.enabled = true
    -- Never hold a persistent BUTTON2 override; arm transiently only on hardware right-click!
    return true, "READY"
end

-- S4: Angleur-style 1-click OOC SecureActionButton for openable fishing containers (clams / wreckage trunks).
-- Strictly direct child of _G.UIParent with restricted [combat] state driver hiding.
function FishingCastButton:EnsureExtraOpenButton()
    if self.dockExtraBtn then
        return self.dockExtraBtn
    end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return nil
    end
    if type(_G.CreateFrame) ~= "function" then
        return nil
    end
    local ebtn = CreateFrame("Button", "ForeverSuiteFishingDockExtraBtn", _G.UIParent, "SecureActionButtonTemplate,SecureHandlerStateTemplate")
    if ebtn then
        ebtn:SetSize(134, 22)
        if type(ebtn.SetClampedToScreen) == "function" then
            pcall(ebtn.SetClampedToScreen, ebtn, true)
        end
        if type(ebtn.RegisterForClicks) == "function" then
            pcall(ebtn.RegisterForClicks, ebtn, "LeftButtonUp", "LeftButtonDown")
        end
        if type(ebtn.SetAttribute) == "function" then
            pcall(ebtn.SetAttribute, ebtn, "useOnKeyDown", false)
            pcall(ebtn.SetAttribute, ebtn, "type", "item")
            pcall(ebtn.SetAttribute, ebtn, "item", "")
            pcall(ebtn.SetAttribute, ebtn, "fsVisible", false)
            pcall(ebtn.SetAttribute, ebtn, "_onstate-combat", "if newstate == 1 or newstate == '1' then self:Hide() elseif self:GetAttribute('fsVisible') then self:Show() end")
        end
        if type(_G.RegisterStateDriver) == "function" then
            pcall(_G.RegisterStateDriver, ebtn, "combat", "[combat] 1; 0")
        end
        StyleDockSecureButton(ebtn, "조개/상자 열기", false)
        if type(ebtn.Hide) == "function" then
            ebtn:Hide()
        end
    end
    self.dockExtraBtn = ebtn
    return ebtn
end

function FishingCastButton:SyncExtraOpenButton(anchorFrame, visible, openableInfo)
    self.lastExtraOpen = visible and openableInfo or nil
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("fishing:syncExtraOpen", function()
                FishingCastButton:SyncExtraOpenButton(anchorFrame, FishingCastButton.lastExtraOpen ~= nil, FishingCastButton.lastExtraOpen)
            end)
        end
        return false, "DEFERRED_COMBAT"
    end
    local ebtn = self:EnsureExtraOpenButton()
    if not ebtn then return false, "UNSUPPORTED" end
    if (not visible) or type(openableInfo) ~= "table" or type(openableInfo.itemID) ~= "number" or (not anchorFrame) then
        if type(ebtn.SetAttribute) == "function" then pcall(ebtn.SetAttribute, ebtn, "fsVisible", false) end
        if type(ebtn.Hide) == "function" then ebtn:Hide() end
        return true, "HIDDEN"
    end
    local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
    local function SafeNum(fn, obj)
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, obj)
        if ok and (not (isSec and isSec(v))) and type(v) == "number" and v == v and v < 1e12 and v > -1e12 then
            return v
        end
        return nil
    end
    local strata = "LOW"
    if type(anchorFrame.GetFrameStrata) == "function" then
        local okS, st = pcall(anchorFrame.GetFrameStrata, anchorFrame)
        if okS and (not (isSec and isSec(st))) and type(st) == "string" and st ~= "" then
            strata = st
        end
    end
    local lvl = (SafeNum(anchorFrame.GetFrameLevel, anchorFrame) or 10) + 15
    local uiScale = (_G.UIParent and SafeNum(_G.UIParent.GetEffectiveScale, _G.UIParent)) or 1.0
    if uiScale <= 0 then uiScale = 1.0 end
    local aScale = SafeNum(anchorFrame.GetEffectiveScale, anchorFrame) or uiScale
    if aScale <= 0 then aScale = uiScale end
    local ratio = aScale / uiScale
    local aLeft = SafeNum(anchorFrame.GetLeft, anchorFrame)
    local aBottom = SafeNum(anchorFrame.GetBottom, anchorFrame)
    if not (aLeft and aBottom) then
        if type(ebtn.SetAttribute) == "function" then pcall(ebtn.SetAttribute, ebtn, "fsVisible", false) end
        if type(ebtn.Hide) == "function" then ebtn:Hide() end
        return false, "GEOMETRY_UNAVAILABLE"
    end
    local btnScale = (type(anchorFrame._fsHudScale) == "number" and anchorFrame._fsHudScale > 0)
        and anchorFrame._fsHudScale or ratio
    if type(btnScale) ~= "number" or btnScale <= 0 then btnScale = 1.0 end
    if type(ebtn.SetScale) == "function" then pcall(ebtn.SetScale, ebtn, btnScale) end
    if type(ebtn.SetFrameStrata) == "function" then pcall(ebtn.SetFrameStrata, ebtn, strata) end
    if type(ebtn.SetFrameLevel) == "function" then pcall(ebtn.SetFrameLevel, ebtn, lvl) end

    local itemExpr = "item:" .. tostring(openableInfo.itemID)
    if type(ebtn.SetAttribute) == "function" then
        pcall(ebtn.SetAttribute, ebtn, "useOnKeyDown", false)
        pcall(ebtn.SetAttribute, ebtn, "type", "item")
        pcall(ebtn.SetAttribute, ebtn, "item", itemExpr)
        pcall(ebtn.SetAttribute, ebtn, "type1", "item")
        pcall(ebtn.SetAttribute, ebtn, "item1", itemExpr)
        pcall(ebtn.SetAttribute, ebtn, "*type1", "item")
        pcall(ebtn.SetAttribute, ebtn, "*item1", itemExpr)
        pcall(ebtn.SetAttribute, ebtn, "fsVisible", true)
    end
    if ebtn._fsLabel then
        ebtn._fsLabel:SetText("열기: " .. tostring(openableInfo.name or "상자") .. " (" .. tostring(openableInfo.count or 1) .. ")")
        ebtn._fsLabel:SetTextColor(0.98, 0.86, 0.44, 1)
    end
    local uiLeft = aLeft * ratio
    local uiBottom = aBottom * ratio
    ebtn:ClearAllPoints()
    ebtn:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", (uiLeft / btnScale) + 8, (uiBottom / btnScale) - 26)
    ebtn:Show()
    return true, "SHOWN"
end
