-- Module: Features/CombatAssistHud.lua
-- Responsibility: L0 9-class out-of-combat buff reminder strip and C_Secrets-safe low-health survival badge (ghost-safe, explicit combat override).
-- Layer: Features (uses UI/Widgets + Domain/CombatAlertModel + Api/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens

local PET_HAPPINESS_TEX = "Interface\\PetPaperDollFrame\\UI-PetHappiness"
local PET_FACE_COORDS = {
    unhappy = { 0.375, 0.5625, 0.0, 0.359375 },
    content = { 0.1875, 0.375, 0.0, 0.359375 },
    happy   = { 0.0, 0.1875, 0.0, 0.359375 },
}

local CombatAssistHud = {
    strip = nil,
    label = nil,
    petIcon = nil,
    lowHpSecretWrap = nil,
    lowHpSecretLabel = nil,
    lowHpCurve = nil,
    totemTicker = nil,
    lastMissing = {},
    lastPetState = nil,
    lastTotemView = nil,
    isLowHealth = false,
}
ns.Features.CombatAssistHud = CombatAssistHud

function CombatAssistHud:StopTotemTicker()
    if self.totemTicker then
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.CancelTicker) == "function" then
            ns.Api.GameAdapters.CancelTicker(self.totemTicker)
        end
        self.totemTicker = nil
    end
end

function CombatAssistHud:SetLabelOffset(xOff)
    if not (self.label and self.strip) then return end
    if type(self.label.ClearAllPoints) == "function" then
        self.label:ClearAllPoints()
    end
    self.label:SetPoint("CENTER", self.strip, "CENTER", xOff or 0, 0)
end

function CombatAssistHud:Init()
    if self.strip then
        return self.strip
    end
    local card = W.HudFloating(nil, 268, 26, "ForeverSuiteV2CombatAssist", T.ELEVATION.L0_HUD)
    card:SetRibbon({ 0.24, 0.16, 0.04 }, 0.68, 0, 0)
    local petIcon = card:CreateTexture(nil, "OVERLAY")
    petIcon:SetSize(18, 18)
    petIcon:SetPoint("LEFT", card, "LEFT", 8, 0)
    if type(petIcon.SetTexture) == "function" then
        pcall(petIcon.SetTexture, petIcon, PET_HAPPINESS_TEX)
    end
    petIcon:Hide()
    local lbl = W.Label(card, "", "body", T.SEMANTIC.WARN, { outline = "OUTLINE" })
    lbl:SetPoint("CENTER", card, "CENTER", 0, 0)

    -- WoW 12.1 C_Secrets fallback overlay: alpha is driven purely C-side via UnitHealthPercent + ColorCurve
    -- so combat <=30% survival alerts still appear when UnitHealth("player") returns a Secret Value.
    local secretWrap = W.HudFloating(card, 268, 26, nil, T.ELEVATION.L0_HUD)
    if type(secretWrap.ClearAllPoints) == "function" then secretWrap:ClearAllPoints() end
    secretWrap:SetAllPoints(card)
    if type(secretWrap.SetFrameLevel) == "function" and type(card.GetFrameLevel) == "function" then
        pcall(secretWrap.SetFrameLevel, secretWrap, (card:GetFrameLevel() or 0) + 4)
    end
    if type(secretWrap.EnableMouse) == "function" then secretWrap:EnableMouse(false) end
    secretWrap:SetRibbon({ 0.38, 0.06, 0.06 }, 0.78, 0, 0)
    local secretLbl = W.Label(secretWrap, "[위험] 생명력 ≤30%", "body", T.SEMANTIC.DANGER, { outline = "OUTLINE" })
    secretLbl:SetPoint("CENTER", secretWrap, "CENTER", 0, 0)
    secretWrap:Hide()

    self.strip = card
    self.label = lbl
    self.petIcon = petIcon
    self.lowHpSecretWrap = secretWrap
    self.lowHpSecretLabel = secretLbl

    ns.UI.HudLayout:Register("combatAssist", card, {
        point = "CENTER",
        relPoint = "CENTER",
        x = 0,
        y = 156,
    }, "전투·버프 보조 바")

    card:Hide()
    return card
end

function CombatAssistHud:Refresh(inCombatOverride)
    self:Init()
    local inCombat
    if inCombatOverride ~= nil then
        inCombat = (inCombatOverride == true)
    else
        inCombat = ns.Api.SafeAPI.InCombat()
    end
    local isDeadOrGhost = ns.Api.GameAdapters.IsPlayerDeadOrGhost()

    if self.petIcon then
        self.petIcon:Hide()
    end
    if self.lowHpSecretWrap then
        self.lowHpSecretWrap:Hide()
    end
    self:SetLabelOffset(0)
    self.lastPetState = nil
    self.lastTotemView = nil

    local lowHpSecretActive = false
    if ns.Api.ProfileStore:Get("combat", "lowHealthAlert") ~= false then
        local hp, hpMax = ns.Api.GameAdapters.GetPlayerHealth()
        local eval = ns.Domain.CombatAlertModel.EvaluateLowHealth(hp, hpMax, 0.30, isDeadOrGhost)
        self.isLowHealth = (eval ~= nil and eval.isLow == true)
        if self.isLowHealth then
            self:StopTotemTicker()
            self.label:SetText("[위험] 생명력 " .. tostring(eval.pct) .. "%")
            self.label:SetTextColor(T.SEMANTIC.DANGER[1], T.SEMANTIC.DANGER[2], T.SEMANTIC.DANGER[3], 1)
            if type(self.strip.SetRibbon) == "function" then
                self.strip:SetRibbon({ 0.38, 0.06, 0.06 }, 0.78, 0, 0)
            end
            if type(self.strip.SetAlpha) == "function" then pcall(self.strip.SetAlpha, self.strip, 1.0) end
            self.strip:Show()
            return "LOW_HP"
        elseif (hp == nil or hpMax == nil) and (not isDeadOrGhost) and self.lowHpSecretWrap
            and type(ns.Api.GameAdapters.BuildColorCurve) == "function"
            and type(ns.Api.GameAdapters.ApplyHealthCurveAlphaOpaque) == "function"
        then
            if not self.lowHpCurve then
                self.lowHpCurve = ns.Api.GameAdapters.BuildColorCurve(ns.Domain.CombatAlertModel.LOW_HEALTH_CURVE_POINTS)
            end
            if self.lowHpCurve and ns.Api.GameAdapters.ApplyHealthCurveAlphaOpaque("player", self.lowHpSecretWrap, self.lowHpCurve) then
                self.lowHpSecretWrap:Show()
                lowHpSecretActive = true
            end
        end
    else
        self.isLowHealth = false
    end

    local engClass = ns.Api.GameAdapters.GetPlayerClass()
    local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true

    -- v6.17.0 (F1 Phase 2): Hunter Pet Happiness / Loyalty Warning (pierces fade when unhappy or loyalty falling!)
    if (not isDeadOrGhost) and engClass == "HUNTER"
        and ns.Api.ProfileStore:Get("combat", "petHappinessAlert") ~= false
        and type(ns.Api.GameAdapters.GetPetHappinessSafe) == "function"
    then
        local petInfo = ns.Api.GameAdapters.GetPetHappinessSafe()
        if type(petInfo) == "table" then
            local petEval = ns.Domain.CombatAlertModel.EvaluatePetHappiness(
                petInfo.happiness, petInfo.damagePct, petInfo.loyaltyRate, engClass, true
            )
            self.lastPetState = petEval
            if petEval and petEval.needsAlert then
                self:StopTotemTicker()
                local col = (petEval.tone == "DANGER") and T.SEMANTIC.DANGER or T.SEMANTIC.WARN
                self.label:SetText(petEval.text)
                self.label:SetTextColor(col[1], col[2], col[3], 1)
                if self.petIcon then
                    local tc = PET_FACE_COORDS[petEval.state]
                    if tc and type(self.petIcon.SetTexCoord) == "function" then
                        pcall(self.petIcon.SetTexCoord, self.petIcon, tc[1], tc[2], tc[3], tc[4])
                    end
                    self.petIcon:Show()
                    self:SetLabelOffset(10)
                end
                if type(self.strip.SetRibbon) == "function" then
                    self.strip:SetRibbon((petEval.tone == "DANGER") and { 0.38, 0.06, 0.06 } or { 0.28, 0.18, 0.04 }, 0.76, 0, 0)
                end
                if petEval.pierceFade and type(self.strip.SetAlpha) == "function" then
                    pcall(self.strip.SetAlpha, self.strip, 1.0)
                end
                self.strip:Show()
                return "PET_HAPPINESS"
            end
        end
    end

    local allowCombatBuff = (ns.Api.ProfileStore:Get("combat", "buffReminderInCombat") == true)
    if ((not inCombat) or allowCombatBuff) and (not isDeadOrGhost) and ns.Api.ProfileStore:Get("combat", "buffReminder") ~= false then
        if engClass == "SHAMAN" and ns.Bridges and ns.Bridges.BridgeHost
            and ns.Bridges.BridgeHost:IsFeatureYielded("shaman_assist")
        then
            self:StopTotemTicker()
            self.lastMissing = {}
            if lowHpSecretActive then
                self.label:SetText("")
                if type(self.strip.SetRibbon) == "function" then self.strip:SetRibbon(nil, 0) end
                self.strip:Show()
                return "LOW_HP_SECRET"
            end
            if not unlocked then self.strip:Hide() end
            return "YIELDED_SHAMAN"
        end
        local allSpells = ns.Domain.CombatAlertModel.CollectAllSpellIDsForClass(engClass)
        local cls, known, active, mhEnchant, auraReadable = ns.Api.GameAdapters.GetPlayerClassAndBuffs(allSpells)
        if not auraReadable then
            self:StopTotemTicker()
            self.lastMissing = {}
            if lowHpSecretActive then
                self.label:SetText("")
                if type(self.strip.SetRibbon) == "function" then self.strip:SetRibbon(nil, 0) end
                self.strip:Show()
                return "LOW_HP_SECRET"
            end
            if not unlocked then self.strip:Hide() end
            return "AURA_UNAVAILABLE"
        end
        local missing = ns.Domain.CombatAlertModel.EvaluateMissingBuffs(cls, known, active, mhEnchant, inCombat, isDeadOrGhost, allowCombatBuff)
        self.lastMissing = missing
        if #missing > 0 then
            self:StopTotemTicker()
            self.label:SetText("버프 누락: " .. table.concat(missing, " · "))
            self.label:SetTextColor(T.SEMANTIC.WARN[1], T.SEMANTIC.WARN[2], T.SEMANTIC.WARN[3], 1)
            if type(self.strip.SetRibbon) == "function" then
                self.strip:SetRibbon({ 0.24, 0.16, 0.04 }, 0.68, 0, 0)
            end
            self.strip:Show()
            return "MISSING_BUFF"
        end
    else
        self.lastMissing = {}
    end

    -- v6.17.0 (F5): Lightweight Read-Only Shaman Totem Display (automatically yields to ForeverTotems!)
    if (not isDeadOrGhost) and engClass == "SHAMAN"
        and ns.Api.ProfileStore:Get("combat", "shamanTotemBar") ~= false
        and type(ns.Api.GameAdapters.GetShamanTotemsSafe) == "function"
    then
        local yieldedShaman = (ns.Bridges and ns.Bridges.BridgeHost
            and ns.Bridges.BridgeHost:IsFeatureYielded("shaman_assist") == true) or false
        local totems = ns.Api.GameAdapters.GetShamanTotemsSafe()
        local now = ns.Api.GameAdapters.GetMonotonicTime and ns.Api.GameAdapters.GetMonotonicTime() or 0
        local tView = ns.Domain.CombatAlertModel.EvaluateShamanTotems(totems, now, engClass, yieldedShaman)
        self.lastTotemView = tView
        if tView and tView.text then
            self.label:SetText(tView.text)
            self.label:SetTextColor(T.SEMANTIC.INFO[1], T.SEMANTIC.INFO[2], T.SEMANTIC.INFO[3], 1)
            if type(self.strip.SetRibbon) == "function" then
                self.strip:SetRibbon({ 0.05, 0.14, 0.28 }, 0.72, 0, 0)
            end
            self.strip:Show()
            -- v6.17.1: Active-only 1.0s countdown ticker (only when numeric timers exist; 0% idle CPU on Secret-only totems)
            if tView.hasNumericTimer then
                if (not self.totemTicker) and ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.StartTicker) == "function" then
                    self.totemTicker = ns.Api.GameAdapters.StartTicker(1.0, function()
                        CombatAssistHud:Refresh()
                    end)
                end
            else
                self:StopTotemTicker()
            end
            return "SHAMAN_TOTEMS"
        end
    end

    self:StopTotemTicker()
    if lowHpSecretActive then
        self.label:SetText("")
        if type(self.strip.SetRibbon) == "function" then
            self.strip:SetRibbon(nil, 0)
        end
        self.strip:Show()
        return "LOW_HP_SECRET"
    end
    if not unlocked then
        self.strip:Hide()
    end
    return "CLEAR"
end
