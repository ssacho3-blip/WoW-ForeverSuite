-- Module: Features/ProcCooldownHud.lua
-- Responsibility: I6/I7 Full Parity - Event-driven Combat Proc Alerts HUD (Nightfall, Missile Barrage, Clearcasting, etc.)
--                 & Major Skill Cooldown Tracker HUD (0% idle CPU when inactive, C_Secrets safe, /fs move movable).
-- Layer: Features (uses UI/Widgets + Api/SafeAPI/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local string_format = string.format

-- Forever 1.60.1 signature combat procs (aura spellID -> banner)
local WATCHED_PROCS = {
    [17941]   = { name = "일몰 발동!", desc = "어둠의 화살 즉시 시전", icon = T.ICON.CUSTOM.procTwilight },
    [400589]  = { name = "화살 탄막 발동!", desc = "신비한 화살 강화", icon = T.ICON.CUSTOM.procArcane },
    [1326083] = { name = "화살 탄막 발동!", desc = "신비한 화살 강화", icon = T.ICON.CUSTOM.procArcane },
    [12536]   = { name = "정신 집중 발동!", desc = "다음 주문 마나 소모 0", icon = T.ICON.CUSTOM.procMana },
    [16870]   = { name = "청명의 전조 발동!", desc = "다음 기술 자원 소모 0", icon = T.ICON.CUSTOM.procCrystal },
    [14201]   = { name = "격노 발동!", desc = "공격력 증가", icon = T.ICON.CUSTOM.procFrenzy },
    [20216]   = { name = "신의 은총 발동!", desc = "다음 치유 극대화", icon = T.ICON.CUSTOM.procHoly },
}

-- v6.17.0 (F5): Built-in Fixed 3-Schema rules (aura / weapon_enchant / spell_proc; zero arbitrary Lua)
local BUILTIN_FIXED_PROC_RULES = {
    { id = "edward_ko", kind = "aura", auraName = "에드워드의 통찰", label = "외팔이 에드워드 집중!", desc = "다음 주문 즉시 시전 (4초)", icon = T.ICON.CUSTOM.procArcane },
    { id = "edward_en", kind = "aura", auraName = "Insight of the Odd", label = "외팔이 에드워드 집중!", desc = "다음 주문 즉시 시전 (4초)", icon = T.ICON.CUSTOM.procArcane },
}
local MAX_CUSTOM_FIXED_PROCS = 12

-- Key major cooldown spell IDs per class (only shown when known & currently on cooldown > 2s)
local CLASS_COOLDOWNS = {
    WARRIOR = { { id = 871, name = "방패의 벽" }, { id = 1719, name = "무모한 희생" }, { id = 12292, name = "죽음의 소원" }, { id = 12975, name = "최후의 저항" } },
    MAGE    = { { id = 12042, name = "신비의 마법 강화" }, { id = 12043, name = "냉정" }, { id = 11958, name = "매서운 한파" }, { id = 12051, name = "환기" } },
    ROGUE   = { { id = 13750, name = "아드레날린 촉진" }, { id = 13877, name = "폭풍의 칼날" }, { id = 1856, name = "소멸" }, { id = 5277, name = "회피" } },
    HUNTER  = { { id = 3045, name = "속사" }, { id = 19574, name = "야수의 격노" }, { id = 23989, name = "만반의 준비" }, { id = 5384, name = "죽은척하기" } },
    PRIEST  = { { id = 10060, name = "마력 주입" }, { id = 14751, name = "내면의 집중력" }, { id = 8122, name = "영혼의 절규" } },
    WARLOCK = { { id = 18288, name = "저주 증폭" }, { id = 18708, name = "지옥의 지배" }, { id = 5484, name = "공포의 울부짖음" } },
    PALADIN = { { id = 642, name = "천상의 보호막" }, { id = 633, name = "신의 축복" }, { id = 1022, name = "보호의 축복" } },
    SHAMAN  = { { id = 16166, name = "정기의 깨달음" }, { id = 16188, name = "자연의 신속함" }, { id = 20608, name = "윤회" } },
    DRUID   = { { id = 29166, name = "정신 자극" }, { id = 17116, name = "자연의 신속함" }, { id = 22812, name = "나무 껍질" } },
}

local ProcCooldownHud = {
    WATCHED_PROCS = WATCHED_PROCS,
    CLASS_COOLDOWNS = CLASS_COOLDOWNS,
    procCard = nil,
    procIcon = nil,
    procTitle = nil,
    procSub = nil,
    activeProcId = nil,
    cdCard = nil,
    cdRows = {},
    cdTicker = nil,
    cdBindings = {},
    knownActiveCdIds = {},
    combatCastCdIds = {},
    initialized = false,
}
ns.Features.ProcCooldownHud = ProcCooldownHud

function ProcCooldownHud:Init()
    if self.initialized then return true end
    self.initialized = true

    -- 1. Proc Alert Banner (WeakAuras-style borderless floating gold gradient ribbon + radial glow + 32px IconRing!)
    local pc = W.HudFloating(_G.UIParent, 244, 44, "ForeverSuiteProcAlertHud", T.ELEVATION.L0_HUD)
    pc:SetRadialScrim(0.46, 0.34, 0.24, 0.05)
    pc:SetRibbon({ 0.28, 0.20, 0.05 }, 0.78, 0, 0)
    pc:EnableMouse(false)
    local ico = W.IconFrame(pc, 32)
    ico:SetPoint("LEFT", pc, "LEFT", 12, 0)
    local pt = W.Label(pc, "", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    pt:SetPoint("TOPLEFT", pc, "TOPLEFT", 50, -6)
    pt:SetPoint("TOPRIGHT", pc, "TOPRIGHT", -10, -6)
    local ps = W.Label(pc, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    ps:SetPoint("BOTTOMLEFT", pc, "BOTTOMLEFT", 50, 6)
    ps:SetPoint("BOTTOMRIGHT", pc, "BOTTOMRIGHT", -10, 6)
    pc:Hide()
    self.procCard = pc
    self.procIcon = ico
    self.procTitle = pt
    self.procSub = ps
    ns.UI.HudLayout:Register("procAlertHud", pc, {
        point = "CENTER",
        relPoint = "CENTER",
        x = 0,
        y = 112,
    }, "전투 발동(Proc) 경보 HUD")

    -- 2. Skill Cooldown Tracker HUD (v5.0 Borderless floating countdown bars + subtle radial scrim)
    local cc = W.HudFloating(_G.UIParent, 212, 92, "ForeverSuiteCooldownHud", T.ELEVATION.L0_HUD)
    cc:SetRadialScrim(0.32, 0.03, 0.03, 0.04)
    cc:EnableMouse(false)
    self.cdBars = {}
    self.cdTimeRows = {}
    for i = 1, 4 do
        local track = W.StatusBarTrack(cc, 196, 16)
        track:SetPoint("TOPLEFT", cc, "TOPLEFT", 8, -(8 + (i - 1) * 20))
        track:Hide()
        self.cdBars[i] = track
        local tLbl = W.Label(cc, "", "small", T.TEXT.GOLD, { justifyH = "RIGHT", wordWrap = false, outline = "OUTLINE" })
        tLbl:SetPoint("TOPRIGHT", cc, "TOPRIGHT", -10, -(9 + (i - 1) * 20))
        tLbl:SetWidth(52)
        self.cdTimeRows[i] = tLbl
        local lbl = W.Label(cc, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
        lbl:SetPoint("TOPLEFT", cc, "TOPLEFT", 12, -(9 + (i - 1) * 20))
        lbl:SetPoint("TOPRIGHT", tLbl, "TOPLEFT", -4, 0)
        self.cdRows[i] = lbl
    end
    cc:Hide()
    self.cdCard = cc
    ns.UI.HudLayout:Register("skillCooldownHud", cc, {
        point = "CENTER",
        relPoint = "CENTER",
        x = -210,
        y = -84,
    }, "주요 쿨다운 추적 HUD")

    return true
end

function ProcCooldownHud:RefreshProcs()
    if not self.procCard then return false end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return false end
    if ns.Api.ProfileStore:Get("combat", "showProcAlerts") == false then
        self.activeProcId = nil
        self.procCard:Hide()
        return false
    end
    local auras = ns.Api.GameAdapters.GetPlayerHelpfulAuras()
    local foundId, foundSpec = nil, nil
    for _, a in ipairs(auras) do
        local spec = a.spellId and WATCHED_PROCS[a.spellId] or nil
        if spec then
            foundId, foundSpec = a.spellId, spec
            break
        end
    end
    -- v6.17.0 (F5): Evaluate built-in + validated user fixed 3-schema proc rules (0% CLEU)
    if (not foundSpec) and ns.Domain and ns.Domain.CombatHudModel
        and type(ns.Domain.CombatHudModel.EvaluateFixedProcRules) == "function"
    then
        local rules = {}
        for i = 1, #BUILTIN_FIXED_PROC_RULES do rules[#rules + 1] = BUILTIN_FIXED_PROC_RULES[i] end
        local custom = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("fixedProcRules")
        if type(custom) == "table" then
            for i = 1, #custom do rules[#rules + 1] = custom[i] end
        end
        local ench = {}
        if type(_G.GetWeaponEnchantInfo) == "function" then
            local okE, hasMH, mhExp, _, _, hasOH, ohExp = pcall(_G.GetWeaponEnchantInfo)
            if okE then
                if type(hasMH) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(hasMH)) and hasMH then
                    local mhSafe = type(mhExp) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(mhExp)) and type(mhExp) == "number"
                    ench[16] = { active = true, remSec = mhSafe and (mhExp / 1000) or 0 }
                end
                if type(hasOH) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(hasOH)) and hasOH then
                    local ohSafe = type(ohExp) ~= "nil" and (not ns.Api.SafeAPI.IsSecret(ohExp)) and type(ohExp) == "number"
                    ench[17] = { active = true, remSec = ohSafe and (ohExp / 1000) or 0 }
                end
            end
        end
        local hit = ns.Domain.CombatHudModel.EvaluateFixedProcRules(rules, auras, ench)
        if hit then
            foundId = hit.id
            foundSpec = { name = hit.name, desc = hit.desc or "", icon = hit.icon or T.ICON.CUSTOM.procArcane }
        end
    end
    if foundSpec then
        local newlyTriggered = (self.activeProcId ~= foundId)
        self.activeProcId = foundId
        self.procIcon:SetIcon(foundSpec.icon, T.BORDER.GOLD, "★")
        self.procTitle:SetText(foundSpec.name)
        self.procSub:SetText(foundSpec.desc)
        self.procCard:Show()
        if newlyTriggered then
            local snd = ns.Api.ProfileStore:Get("ui", "alertSoundKey") or "dingdong"
            if snd ~= "none" then
                ns.Api.GameAdapters.PlayNotificationSound(snd, 75, "SFX")
            end
        end
        return true, foundId
    end
    self.activeProcId = nil
    self.procCard:Hide()
    return false
end

local function ClearCdBinding(bindings, slotIdx)
    if type(bindings) ~= "table" then return end
    local rec = bindings[slotIdx]
    if type(rec) == "table" and type(rec.binding) == "table" then
        if type(rec.binding.Cancel) == "function" then
            pcall(rec.binding.Cancel, rec.binding)
        elseif type(rec.binding.Unbind) == "function" then
            pcall(rec.binding.Unbind, rec.binding)
        end
    end
    bindings[slotIdx] = nil
end

function ProcCooldownHud:ClearAllCdBindings()
    if type(self.cdBindings) ~= "table" then
        self.cdBindings = {}
        return
    end
    for i = 1, 4 do
        ClearCdBinding(self.cdBindings, i)
    end
end

function ProcCooldownHud:StopCdTicker()
    if self.cdTicker then
        ns.Api.GameAdapters.CancelTicker(self.cdTicker)
        self.cdTicker = nil
    end
end

function ProcCooldownHud:CollectTrackedCooldowns()
    local cls = ns.Api.GameAdapters.GetPlayerClass()
    local baseList = (cls and CLASS_COOLDOWNS[cls]) or {}
    local list = {}
    local seen = {}
    for _, sp in ipairs(baseList) do
        list[#list + 1] = sp
        seen[sp.id] = true
    end
    local custom = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("customCooldownSpells")
    if type(custom) == "table" then
        for _, sp in ipairs(custom) do
            if type(sp) == "table" and type(sp.id) == "number" and not seen[sp.id] then
                list[#list + 1] = { id = sp.id, name = tostring(sp.name or ("#" .. tostring(sp.id))) }
                seen[sp.id] = true
            end
        end
    end
    return list, seen
end

function ProcCooldownHud:OnPlayerSpellCastSucceeded(spellID)
    if (ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(spellID)) or type(spellID) ~= "number" or spellID <= 0 then
        return false
    end
    local _, seen = self:CollectTrackedCooldowns()
    if not seen[spellID] then
        return false
    end
    self.combatCastCdIds = self.combatCastCdIds or {}
    self.combatCastCdIds[spellID] = true
    self:RefreshCooldowns()
    return true
end

function ProcCooldownHud:AddCustomCooldown(spellID)
    local id = tonumber(spellID)
    if not (id and id > 0) then return false end
    local custom = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("customCooldownSpells")
    if type(custom) ~= "table" then custom = {} end
    local name = ns.Api.GameAdapters.GetSpellName(id) or ("주문 #" .. tostring(id))
    for _, c in ipairs(custom) do
        if c.id == id then return true end
    end
    custom[#custom + 1] = { id = id, name = name }
    if ns.Api.ProfileStore then ns.Api.ProfileStore:SetState("customCooldownSpells", custom) end
    ns.Api.SafeAPI.Print("사용자 지정 쿨다운 추적 추가: " .. name .. " (#" .. tostring(id) .. ")")
    self:RefreshCooldowns()
    return true
end

function ProcCooldownHud:ClearCustomCooldowns()
    if ns.Api.ProfileStore then ns.Api.ProfileStore:SetState("customCooldownSpells", {}) end
    ns.Api.SafeAPI.Print("사용자 지정 쿨다운 추적 목록을 초기화했습니다.")
    self:RefreshCooldowns()
    return true
end

function ProcCooldownHud:AddFixedProcRule(rule)
    local model = ns.Domain and ns.Domain.CombatHudModel
    if not (model and type(model.ValidateFixedProcRule) == "function") then
        return false, "MODEL_UNAVAILABLE"
    end
    local ok, norm = model.ValidateFixedProcRule(rule)
    if not ok then
        return false, norm
    end
    local list = (ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("fixedProcRules")) or {}
    local copy = {}
    for i = 1, #list do
        if type(list[i]) == "table" and list[i].id ~= norm.id then
            copy[#copy + 1] = list[i]
        end
    end
    copy[#copy + 1] = norm
    while #copy > MAX_CUSTOM_FIXED_PROCS do
        table.remove(copy, 1)
    end
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetState("fixedProcRules", copy)
    end
    self:RefreshProcs()
    return true, norm
end

function ProcCooldownHud:ListFixedProcRules()
    local custom = (ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("fixedProcRules")) or {}
    local out = {}
    if type(custom) == "table" then
        for i = 1, #custom do
            if type(custom[i]) == "table" then
                out[#out + 1] = custom[i]
            end
        end
    end
    return out
end

function ProcCooldownHud:RemoveFixedProcRule(key)
    local target = (type(key) == "string") and key or tostring(key or "")
    if target == "" then
        return false, "EMPTY_KEY"
    end
    local numKey = tonumber(target)
    local lowKey = string.lower(target)
    local list = (ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("fixedProcRules")) or {}
    local kept = {}
    local removed = 0
    for i = 1, #list do
        local r = list[i]
        local match = false
        if type(r) == "table" then
            if r.id == target or (numKey and r.spellId == numKey)
                or (type(r.auraName) == "string" and string.lower(r.auraName) == lowKey)
                or (type(r.label) == "string" and string.lower(r.label) == lowKey)
            then
                match = true
            end
        end
        if match then
            removed = removed + 1
        elseif type(r) == "table" then
            kept[#kept + 1] = r
        end
    end
    if removed == 0 then
        return false, "NOT_FOUND"
    end
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetState("fixedProcRules", kept)
    end
    self:RefreshProcs()
    return true, removed
end

function ProcCooldownHud:ClearFixedProcRules()
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetState("fixedProcRules", {})
    end
    self:RefreshProcs()
    return true
end

function ProcCooldownHud:RefreshCooldowns()
    if not self.cdCard then return 0 end
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return 0 end
    if ns.Api.ProfileStore:Get("combat", "showSkillCooldowns") == false then
        self:StopCdTicker()
        self:ClearAllCdBindings()
        self.cdCard:Hide()
        return 0
    end
    local list = self:CollectTrackedCooldowns()
    local now = ns.Api.GameAdapters.GetMonotonicTime()
    local hasNow = (type(now) == "number" and now == now)
    self.cdBindings = self.cdBindings or {}
    self.knownActiveCdIds = self.knownActiveCdIds or {}
    self.combatCastCdIds = self.combatCastCdIds or {}

    local durAdapter = ns.Api and ns.Api.Adapters and ns.Api.Adapters.Duration
    local active = {}
    for _, sp in ipairs(list) do
        local st, dur, _, isSecret, activeHint = ns.Api.GameAdapters.GetSpellCooldownSafe(sp.id)
        if isSecret == true then
            if activeHint == false then
                self.knownActiveCdIds[sp.id] = nil
                self.combatCastCdIds[sp.id] = nil
            elseif activeHint == true or self.knownActiveCdIds[sp.id] or self.combatCastCdIds[sp.id] then
                active[#active + 1] = { id = sp.id, name = sp.name, remaining = nil, duration = nil, isSecret = true }
            end
        elseif hasNow then
            local validStart = type(st) == "number" and ((st > 0) or (st < 0 and now < 0))
            if validStart and type(dur) == "number" and dur > 2.0 then
                local rem = (st + dur) - now
                if rem > 0.2 and rem <= dur + 1.0 then
                    self.knownActiveCdIds[sp.id] = true
                    active[#active + 1] = { id = sp.id, name = sp.name, remaining = rem, duration = dur, isSecret = false }
                else
                    self.knownActiveCdIds[sp.id] = nil
                    self.combatCastCdIds[sp.id] = nil
                end
            else
                self.knownActiveCdIds[sp.id] = nil
                self.combatCastCdIds[sp.id] = nil
            end
        end
    end
    if #active == 0 then
        self:StopCdTicker()
        self:ClearAllCdBindings()
        self.cdCard:Hide()
        return 0
    end
    table.sort(active, function(a, b)
        local ar = (type(a.remaining) == "number") and a.remaining or 1e9
        local br = (type(b.remaining) == "number") and b.remaining or 1e9
        if ar ~= br then return ar < br end
        return tostring(a.name or "") < tostring(b.name or "")
    end)
    local shown = (#active > 4) and 4 or #active
    local needsNumericTicker = false
    for i = 1, 4 do
        local r = active[i]
        local lbl = self.cdRows[i]
        local tLbl = self.cdTimeRows and self.cdTimeRows[i]
        local bar = self.cdBars and self.cdBars[i]
        if r and i <= shown then
            local hasRem = (type(r.remaining) == "number")
            if hasRem then
                needsNumericTicker = true
            end
            local col = (hasRem and r.remaining <= 5.0) and T.SEMANTIC.SUCCESS or T.TEXT.GOLD
            local boundNative = false
            local existing = self.cdBindings[i]
            if tLbl and durAdapter and type(durAdapter.BindSpellCooldown) == "function" and type(r.id) == "number" then
                if existing and existing.spellId == r.id then
                    boundNative = true
                else
                    ClearCdBinding(self.cdBindings, i)
                    local okBind, binding = durAdapter.BindSpellCooldown(r.id, tLbl)
                    if okBind == true then
                        boundNative = true
                        self.cdBindings[i] = { spellId = r.id, binding = binding }
                    end
                end
            else
                ClearCdBinding(self.cdBindings, i)
            end
            if tLbl then
                lbl:SetText(tostring(r.name))
                if not boundNative then
                    if hasRem then
                        tLbl:SetText(string_format("%.1fs", r.remaining))
                    else
                        tLbl:SetText("쿨다운")
                    end
                end
                tLbl:SetTextColor(col[1], col[2], col[3], 1)
                tLbl:Show()
            else
                if hasRem then
                    lbl:SetText(string_format("%s  %.1fs", r.name, r.remaining))
                else
                    lbl:SetText(tostring(r.name))
                end
            end
            lbl:SetTextColor(col[1], col[2], col[3], 1)
            lbl:Show()
            if bar then
                local progress = 1.0
                if hasRem then
                    local dur = (type(r.duration) == "number" and r.duration > 0) and r.duration or 60
                    progress = math.min(1, math.max(0.04, r.remaining / dur))
                end
                bar:SetProgress(progress, { col[1], col[2], col[3], 0.42 }, 196)
                bar:Show()
            end
        else
            ClearCdBinding(self.cdBindings, i)
            lbl:SetText("")
            lbl:Hide()
            if tLbl then tLbl:SetText(""); tLbl:Hide() end
            if bar then bar:Hide() end
        end
    end
    self.cdCard:SetHeight(16 + shown * 20)
    self.cdCard:Show()
    if needsNumericTicker then
        if not self.cdTicker then
            self.cdTicker = ns.Api.GameAdapters.StartTicker(0.25, function()
                ProcCooldownHud:RefreshCooldowns()
            end)
        end
    else
        self:StopCdTicker()
    end
    return shown
end
