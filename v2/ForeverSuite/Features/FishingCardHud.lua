-- Module: Features/FishingCardHud.lua
-- Responsibility: F2 Enhanced L1 1-Click Fishing Helper Window - visible OOC 1-click Fishing & Lure secure dock
--                 (delegated to Secure/FishingCastButton), 1-click Fishing Pole <-> Combat Weapon swap,
--                 double-right-click toggle, manual pin (/fs fish), crash-safe fishing sound boost,
--                 session catch counter, and clickable zone fish guide.
-- Layer: Features (uses UI/Widgets + Api/GameAdapters + Secure/FishingCastButton; zero SecureActionButtonTemplate here).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local string_find = string.find
local string_format = string.format
local string_lower = string.lower
local math_floor = math.floor

local MAX_FISH_ROWS = 3

local function ResolveFishItemID(entry)
    if ns.Domain and ns.Domain.MarketRankModel and type(ns.Domain.MarketRankModel.ResolveFishItemID) == "function" then
        return ns.Domain.MarketRankModel.ResolveFishItemID(entry)
    end
    if type(entry) == "table" and type(entry.itemID) == "number" and entry.itemID > 0 then
        return entry.itemID
    end
    return nil
end

local ONEKEY_KEY_CHOICES = {
    { value = "AUTO", label = "자동(F)", width = 62 },
    { value = "F", label = "F", width = 44 },
    { value = "G", label = "G", width = 44 },
    { value = "V", label = "V", width = 44 },
    { value = "MOUSEWHEELDOWN", label = "휠아래", width = 62 },
}

local function FormatInteractKeyShort(key)
    if type(key) ~= "string" or key == "" then return nil end
    if key == "MOUSEWHEELDOWN" then return "휠↓" end
    if key == "MOUSEWHEELUP" then return "휠↑" end
    local s = key
    s = s:gsub("^SHIFT%-", "S")
    s = s:gsub("^CTRL%-", "C")
    s = s:gsub("^ALT%-", "A")
    s = s:gsub("BUTTON(%d+)", "M%1")
    s = s:gsub("NUMPAD", "N")
    if #s > 4 then
        s = s:sub(1, 4)
    end
    return s
end

local function LookupFishAuctionPrice(entry)
    local auc = ns.Bridges and ns.Bridges.Auctionator
    if not (auc and type(auc.GetAuctionPrice) == "function") then return nil end
    local itemID = ResolveFishItemID(entry)
    if not itemID then return nil end
    return auc:GetAuctionPrice(itemID)
end

local FishingCardHud = {
    card = nil,
    headerBar = nil,
    titleLbl = nil,
    metaLbl = nil,
    bodyLbl = nil,
    fishRows = nil,
    pinBtn = nil,
    helpBtn = nil,
    oneKeyBtn = nil,
    soundBtn = nil,
    closeBtn = nil,
    swapBtn = nil,
    tourBtn = nil,
    nextPoolBtn = nil,
    dblBtn = nil,
    guideModal = nil,
    guideKeyBtns = nil,
    guideStatusLbl = nil,
    guideShownOnce = false,
    ticker = nil,
    visible = false,
    pinned = false,
    dismissedForPole = false,
    soundBoost = false,
    soundBoostPausedBySpoken = false,
    oneKeyInteract = false,
    clickMoveGuarded = false,
    clickMoveNotified = false,
    sessionCatches = 0,
    sessionLootValueCopper = 0,
    pulsePhase = false,
    lastRenderedZone = nil,
    lastRenderedPole = nil,
}
ns.Features.FishingCardHud = FishingCardHud

local function StopTicker()
    if FishingCardHud.ticker then
        ns.Api.GameAdapters.CancelTicker(FishingCardHud.ticker)
        FishingCardHud.ticker = nil
    end
end

local function SyncSecureDock(visible)
    if not (ns.Secure and ns.Secure.FishingCastButton and type(ns.Secure.FishingCastButton.SyncDock) == "function") then
        return
    end
    local lure = visible and ns.Api.GameAdapters.FindBestFishingLureInBags and ns.Api.GameAdapters.FindBestFishingLureInBags() or nil
    ns.Secure.FishingCastButton:SyncDock(FishingCardHud.card, visible, lure)
    -- S4: Sync Angleur-style 1-click openable clam/trunk secure button
    if type(ns.Secure.FishingCastButton.SyncExtraOpenButton) == "function" then
        local openable = nil
        if visible and ns.Domain and ns.Domain.FishingCycleModel and ns.Api.GameAdapters.ScanBagItems then
            openable = ns.Domain.FishingCycleModel.FindBestOpenableInBags(ns.Api.GameAdapters.ScanBagItems())
        end
        ns.Secure.FishingCastButton:SyncExtraOpenButton(FishingCardHud.card, visible and openable ~= nil, openable)
    end
end

function FishingCardHud:GetCycleFishBanner()
    if not (ns.Domain and ns.Domain.FishingCycleModel and ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetServerClockSafe) == "function") then
        return nil
    end
    local clk = ns.Api.GameAdapters.GetServerClockSafe()
    if type(clk) ~= "table" then return nil end
    local ev = ns.Domain.FishingCycleModel.EvaluateCycleFish(clk.hour, clk.minute, clk.month, clk.day)
    return ev and ev.banner or nil, ev
end

local function NotifyDirector()
    if ns.UI and ns.UI.Director and type(ns.UI.Director.SyncFromProvider) == "function" then
        ns.UI.Director:SyncFromProvider(true)
    end
end

function FishingCardHud:Init()
    if self.card then
        return self.card
    end
    local card = W.HudGlass(nil, 292, 174, "ForeverSuiteV2FishingCard", T.ELEVATION.L0_HUD, {
        bg = { 0.048, 0.043, 0.052, 0.84 },
        border = T.BORDER.GOLD_SOFT,
        accentBar = true,
    })

    local hdr = W.HudGlass(card, 290, 24, nil, T.ELEVATION.L0_HUD, {
        bg = { 0.11, 0.09, 0.06, 0.86 },
        border = { 0.65, 0.50, 0.20, 0.40 },
    })
    hdr:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1)
    hdr:SetPoint("TOPRIGHT", card, "TOPRIGHT", -1, -1)

    local closeBtn = W.MiniButton(hdr, "×", 20, 18, function()
        FishingCardHud:Close()
    end, "낚시 도우미 닫기", { ghost = true })
    closeBtn:SetPoint("RIGHT", hdr, "RIGHT", -4, 0)

    local helpBtn = W.MiniButton(hdr, "?", 20, 18, function()
        FishingCardHud:ToggleGuideModal()
    end, "원키 낚시 사용법 · 단축키 선택 · 우클릭 낚시 설정 창 열기", { ghost = true })
    helpBtn:SetPoint("RIGHT", closeBtn, "LEFT", -3, 0)

    local soundBtn = W.MiniButton(hdr, "음향", 34, 18, function()
        FishingCardHud:ToggleSoundBoost()
    end, "낚시 입질 효과음 강조 ON/OFF (비전투 안전 복원)", { ghost = true })
    soundBtn:SetPoint("RIGHT", helpBtn, "LEFT", -3, 0)

    local pinBtn = W.MiniButton(hdr, "고정", 34, 18, function()
        FishingCardHud:TogglePin()
    end, "낚싯대 미착용 시에도 낚시 창 항상 표시", { ghost = true })
    pinBtn:SetPoint("RIGHT", soundBtn, "LEFT", -3, 0)

    local rankBtn = W.MiniButton(hdr, "시세", 32, 18, function()
        if ns.Features.ProfessionPage and type(ns.Features.ProfessionPage.OpenMarketRank) == "function" then
            ns.Features.ProfessionPage:OpenMarketRank("fish")
        end
    end, "경매가 비싼 물고기·재료 시세 랭킹 열기 (/fs market)", { ghost = true })
    rankBtn:SetPoint("RIGHT", pinBtn, "LEFT", -3, 0)

    local title = W.Label(hdr, "★ 낚시 도우미", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    title:SetPoint("LEFT", hdr, "LEFT", 8, 0)
    title:SetPoint("RIGHT", rankBtn, "LEFT", -6, 0)

    local nextPoolBtn = W.MiniButton(card, "다음", 32, 16, function()
        if ns.Features.FishingPoolRadar then
            ns.Features.FishingPoolRadar:NextStop()
        end
    end, "다음 어군 포인트로 내비게이션 이동 (/fs fish next)", { ghost = true })
    nextPoolBtn:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -28)

    local tourBtn = W.MiniButton(card, "순회", 42, 16, function()
        if ns.Features.FishingPoolRadar then
            ns.Features.FishingPoolRadar:ToggleTour()
        end
    end, "현재 지역 어군 최단 해안 순회 시작/종료 (/fs fish tour)", { ghost = true })
    tourBtn:SetPoint("RIGHT", nextPoolBtn, "LEFT", -3, 0)

    local meta = W.Label(card, "", "small", T.SEMANTIC.INFO, { justifyH = "LEFT", wordWrap = false })
    meta:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -30)
    meta:SetPoint("RIGHT", tourBtn, "LEFT", -4, 0)

    local fishRows = {}
    for i = 1, MAX_FISH_ROWS do
        local row = W.ListRow(card, 18, function(btn)
            local entry = btn._fishEntry
            if not entry then return end
            if type(entry.x) == "number" and type(entry.y) == "number" and ns.Features.NavigationHud then
                local pos = ns.Api.GameAdapters.GetPlayerPosition()
                local isMultiZone = (type(entry.zone) == "string" and string_find(entry.zone, "·", 1, true) ~= nil)
                local sameMap = (not (pos and type(pos.mapID) == "number" and type(entry.mapID) == "number"))
                    or (entry.mapID == pos.mapID)
                if isMultiZone and not sameMap then
                    ns.Api.SafeAPI.Print("현재 지역 수면에서 낚을 수 있습니다: " .. tostring(entry.title or "?") .. " (권장 숙련 " .. tostring(entry.minSkill or "?") .. ")")
                    return
                end
                local mapID = (type(entry.mapID) == "number" and entry.mapID > 0) and entry.mapID or (pos and pos.mapID)
                if type(mapID) == "number" and mapID > 0 then
                    ns.Features.NavigationHud:SetTarget(mapID, entry.x, entry.y, entry.title or "낚시 포인트")
                else
                    ns.Api.SafeAPI.Print("낚시 포인트 지도 ID를 확인할 수 없습니다: " .. tostring(entry.title or "?"))
                end
            else
                ns.Api.SafeAPI.Print("낚시 대상어: " .. tostring(entry.title or "?") .. " · " .. tostring(entry.zone or "") .. " (숙련 " .. tostring(entry.minSkill or "?") .. ")")
            end
        end)
        row:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -(48 + (i - 1) * 20))
        row:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -(48 + (i - 1) * 20))
        row:Hide()
        fishRows[i] = row
    end

    local body = W.Label(card, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = true })
    body:SetPoint("TOPLEFT", card, "TOPLEFT", 10, -50)
    body:SetPoint("TOPRIGHT", card, "TOPRIGHT", -10, -50)
    body:SetHeight(56)

    -- Middle row left: Fishing Pole <-> Combat Weapon swap (Middle row right hosts Secure Lure button at BOTTOM +40)
    local swapBtn = W.Button(card, "낚싯대 장착", 134, 24, function()
        FishingCardHud:SwapFishingPole()
    end)
    swapBtn:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -110)

    -- Bottom row right: One-Key Reel-In toggle (Bottom row left hosts Secure Cast button)
    local oneKeyBtn = W.Button(card, "원키 낚기: OFF", 134, 24, function(_, mouseBtn)
        if mouseBtn == "RightButton" then
            FishingCardHud:ToggleGuideModal(true)
            return
        end
        FishingCardHud:ToggleOneKeyInteract()
    end)
    oneKeyBtn:SetPoint("BOTTOMRIGHT", card, "BOTTOMRIGHT", -8, 8)
    if type(oneKeyBtn.SetScript) == "function" then
        pcall(oneKeyBtn.SetScript, oneKeyBtn, "OnEnter", function(selfBtn)
            if _G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function" then
                _G.GameTooltip:SetOwner(selfBtn, "ANCHOR_TOP")
                _G.GameTooltip:SetText("★ 원키 낚기 (입질 시 키 1타로 낚아채기)", 0.98, 0.86, 0.44)
                if type(selfBtn._tooltipText) == "string" and selfBtn._tooltipText ~= "" then
                    _G.GameTooltip:AddLine(selfBtn._tooltipText, 0.92, 0.94, 0.96, true)
                end
                _G.GameTooltip:AddLine("좌클릭: 원키 낚기 ON/OFF · 우클릭: 사용법 및 키 선택 창", 0.56, 0.94, 0.66, true)
                _G.GameTooltip:Show()
            end
        end)
        pcall(oneKeyBtn.SetScript, oneKeyBtn, "OnLeave", function()
            if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then _G.GameTooltip:Hide() end
        end)
    end

    self.card = card
    self.headerBar = hdr
    self.titleLbl = title
    self.metaLbl = meta
    self.bodyLbl = body
    self.fishRows = fishRows
    self.pinBtn = pinBtn
    self.rankBtn = rankBtn
    self.helpBtn = helpBtn
    self.oneKeyBtn = oneKeyBtn
    self.soundBtn = soundBtn
    self.closeBtn = closeBtn
    self.swapBtn = swapBtn
    self.tourBtn = tourBtn
    self.nextPoolBtn = nextPoolBtn

    ns.UI.HudLayout:Register("fishingCard", card, {
        point = "BOTTOMLEFT",
        relPoint = "BOTTOMLEFT",
        x = 24,
        y = 356,
    }, "낚시 원클릭 도우미", function()
        SyncSecureDock(FishingCardHud.visible and not (ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()))
    end)

    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("fishingCard", hdr, { requireShift = false, moveTarget = card })
        ns.UI.HudLayout:EnableDirectDrag("fishingCard", card, { requireShift = true, moveTarget = card })
    end

    card:Hide()
    return card
end

function FishingCardHud:TogglePin(forceVal)
    if forceVal ~= nil then
        self.pinned = forceVal == true
    else
        self.pinned = not self.pinned
    end
    self:Refresh()
    NotifyDirector()
    return self.pinned
end

function FishingCardHud:Open()
    self.dismissedForPole = false
    self.pinned = true
    self:Refresh()
    NotifyDirector()
    return true
end

function FishingCardHud:SyncClickMoveGuard(want)
    local need = want == true
    if need == self.clickMoveGuarded then
        return true, "NOOP"
    end
    if not (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.SetFishingSafeClickMoveGuard) == "function") then
        return false, "UNSUPPORTED"
    end
    local ok, reason = ns.Api.GameAdapters.SetFishingSafeClickMoveGuard(need)
    if not ok then
        if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
            ns.Secure.CombatQueue:RunOrDefer("fishing:clickMoveGuard", function()
                local pole = ns.Api.GameAdapters.IsFishingPoleEquipped and ns.Api.GameAdapters.IsFishingPoleEquipped()
                local dbl = ns.Api.ProfileStore and ns.Api.ProfileStore:Get("profession", "fishingDoubleClick") == true
                FishingCardHud:SyncClickMoveGuard(pole and dbl)
            end)
        end
        return false, reason
    end
    self.clickMoveGuarded = need
    if need and reason == "GUARD_ON" and not self.clickMoveNotified then
        self.clickMoveNotified = true
        ns.Api.SafeAPI.Print("우클릭 낚시 중 물에 빠짐 방지를 위해 '마우스 클릭으로 이동'을 일시 해제했습니다 (낚시 종료 시 자동 복원).")
    end
    return true, reason
end

function FishingCardHud:RestoreSessionOverrides()
    local needsDefer = false
    if self.soundBoost then
        local ok = self:ToggleSoundBoost(false)
        if not ok then needsDefer = true end
    end
    if self.oneKeyInteract then
        local ok = self:ToggleOneKeyInteract(false)
        if not ok then needsDefer = true end
    end
    if self.clickMoveGuarded then
        local ok = self:SyncClickMoveGuard(false)
        if not ok then needsDefer = true end
    end
    if self._softTargetPresetOn then
        local ok = ns.Api.GameAdapters.ApplySoftTargetFishingPreset(false, self.oneKeyInteract == true)
        if ok then
            self._softTargetPresetOn = false
        else
            needsDefer = true
        end
    end
    if needsDefer and ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
        ns.Secure.CombatQueue:RunOrDefer("fishing:restoreOverrides", function()
            FishingCardHud:RestoreSessionOverrides()
        end)
    end
end

function FishingCardHud:ResolveOneKeyBinding()
    local pref = (ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("profession", "fishingInteractKey")) or "AUTO"
    local nativeKey = ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetFishingInteractKeySafe) == "function"
        and ns.Api.GameAdapters.GetFishingInteractKeySafe() or nil
    if pref == "AUTO" then
        if nativeKey then
            return nativeKey, false
        end
        return "F", true
    end
    return tostring(pref), true
end

function FishingCardHud:SyncOneKeyOverride()
    if not (ns.Secure and ns.Secure.FishingCastButton and type(ns.Secure.FishingCastButton.SetInteractKeyOverride) == "function") then
        return true, "UNSUPPORTED"
    end
    if not self.oneKeyInteract then
        return ns.Secure.FishingCastButton:SetInteractKeyOverride(false)
    end
    local key, needsOverride = self:ResolveOneKeyBinding()
    if needsOverride then
        return ns.Secure.FishingCastButton:SetInteractKeyOverride(true, key)
    end
    return ns.Secure.FishingCastButton:SetInteractKeyOverride(false)
end

function FishingCardHud:EnsureGuideModal()
    if self.guideModal then
        return self.guideModal
    end
    local win = W.PopupCard(_G.UIParent, 364, 294, "ForeverSuiteFishingGuideModal", T.ELEVATION.L3_OVERLAY, { specialFrame = true })
    win:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 40)

    local hdr = W.HudGlass(win, 362, 26, nil, T.ELEVATION.L3_OVERLAY, {
        bg = { 0.12, 0.10, 0.06, 0.94 },
        border = { 0.72, 0.56, 0.24, 0.50 },
    })
    hdr:SetPoint("TOPLEFT", win, "TOPLEFT", 1, -1)
    hdr:SetPoint("TOPRIGHT", win, "TOPRIGHT", -1, -1)

    local title = W.Label(hdr, "★ 낚시 도우미 · 원키 낚시 사용법", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    title:SetPoint("LEFT", hdr, "LEFT", 10, 0)

    local closeBtn = W.MiniButton(hdr, "×", 20, 18, function()
        win:Hide()
    end, "사용법 창 닫기", { ghost = true })
    closeBtn:SetPoint("RIGHT", hdr, "RIGHT", -5, 0)

    local stepsTxt = table.concat({
        "1. 준비: [낚싯대 장착] 후 필요하면 오른쪽 [미끼] 버튼을 클릭합니다.",
        "2. 시전: 하단 [★ 낚시 시전] 버튼을 눌러 찌를 던집니다.",
        "3. 낚기: [원키 낚기]를 켜고 풍덩! 입질 소리가 나면 아래 단축키 1타로 바로 낚습니다!",
    }, "\n")
    local stepsLbl = W.Label(win, stepsTxt, "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = true })
    stepsLbl:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -36)
    stepsLbl:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -36)

    local noteLbl = W.Label(
        win,
        "※ WoW 보안 정책상 UI 버튼 클릭으로 찌 낚기는 불가하며, 원키를 켜면 낚시 중에만 선택한 키가 찌 낚기에 자동 임시 연결됩니다 (창 닫기·전투 시 자동 복원).",
        "small",
        T.TEXT.SECONDARY,
        { justifyH = "LEFT", wordWrap = true }
    )
    noteLbl:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -98)
    noteLbl:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -98)

    local keyTitle = W.Label(win, "원키 낚기 단축키 선택 (클릭 즉시 적용):", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    keyTitle:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -152)

    local keyBtns = {}
    local curX = 14
    for i = 1, #ONEKEY_KEY_CHOICES do
        local ch = ONEKEY_KEY_CHOICES[i]
        local kb = W.MiniButton(win, ch.label, ch.width, 22, function()
            if ns.Api.SafeAPI.InCombat() then
                ns.Api.SafeAPI.Print("전투 중에는 원키 단축키를 변경할 수 없습니다.")
                return
            end
            ns.Api.ProfileStore:Set("profession", "fishingInteractKey", ch.value)
            if not FishingCardHud.oneKeyInteract then
                FishingCardHud:ToggleOneKeyInteract(true, true)
            else
                FishingCardHud:SyncOneKeyOverride()
                FishingCardHud:Refresh()
            end
            FishingCardHud:RefreshGuideModal()
        end, "입질 시 [" .. ch.label .. "] 키로 찌 낚아채기")
        kb:SetPoint("TOPLEFT", win, "TOPLEFT", curX, -172)
        kb._keyValue = ch.value
        keyBtns[i] = kb
        curX = curX + ch.width + 6
    end

    local statusLbl = W.Label(win, "", "small", T.SEMANTIC.SUCCESS, { justifyH = "LEFT", wordWrap = true })
    statusLbl:SetPoint("TOPLEFT", win, "TOPLEFT", 14, -202)
    statusLbl:SetPoint("TOPRIGHT", win, "TOPRIGHT", -14, -202)

    local dblBtn = W.Button(win, "우클릭 낚시: OFF (선택)", 196, 24, function()
        local cur = ns.Api.ProfileStore:Get("profession", "fishingDoubleClick") == true
        ns.Api.ProfileStore:Set("profession", "fishingDoubleClick", not cur)
        FishingCardHud:Refresh()
        FishingCardHud:RefreshGuideModal()
    end)
    dblBtn:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 14, 14)

    local okBtn = W.Button(win, "확인 (닫기)", 128, 24, function()
        win:Hide()
    end)
    okBtn:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -14, 14)

    self.guideModal = win
    self.guideKeyBtns = keyBtns
    self.guideStatusLbl = statusLbl
    self.dblBtn = dblBtn
    win:Hide()
    return win
end

function FishingCardHud:RefreshGuideModal()
    if not self.guideModal then return end
    local pref = (ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("profession", "fishingInteractKey")) or "AUTO"
    local activeKey, isOverride = self:ResolveOneKeyBinding()
    local shortKey = FormatInteractKeyShort(activeKey) or tostring(activeKey or "F")
    for i = 1, #(self.guideKeyBtns or {}) do
        local kb = self.guideKeyBtns[i]
        if kb and type(kb.SetActive) == "function" then
            kb:SetActive(kb._keyValue == pref)
        end
    end
    if self.guideStatusLbl then
        if self.oneKeyInteract then
            local modeTxt = isOverride and "임시 자동 연결 중" or "WoW 기본 단축키 사용 중"
            self.guideStatusLbl:SetText("현재 상태: [ON] 입질 시 [" .. shortKey .. "] 키 1타로 낚기 (" .. modeTxt .. ")")
            self.guideStatusLbl:SetTextColor(T.SEMANTIC.SUCCESS[1], T.SEMANTIC.SUCCESS[2], T.SEMANTIC.SUCCESS[3], 1)
        else
            self.guideStatusLbl:SetText("현재 상태: [OFF] 하단 [원키 낚기] 또는 위 단축키 버튼을 눌러 켜세요.")
            self.guideStatusLbl:SetTextColor(T.SEMANTIC.WARN[1], T.SEMANTIC.WARN[2], T.SEMANTIC.WARN[3], 1)
        end
    end
    if self.dblBtn and self.dblBtn._label then
        local doubleCast = ns.Api.ProfileStore:Get("profession", "fishingDoubleClick") == true
        local poleEquipped = ns.Api.GameAdapters.IsFishingPoleEquipped()
        if not doubleCast then
            self.dblBtn._label:SetText("우클릭 낚시: OFF (선택)")
        elseif poleEquipped then
            self.dblBtn._label:SetText("우클릭 낚시: ON")
        else
            self.dblBtn._label:SetText("우클릭: 낚싯대 필요")
        end
    end
end

function FishingCardHud:ToggleGuideModal(forceShow)
    if ns.Api.SafeAPI.InCombat() and forceShow ~= false then
        ns.Api.SafeAPI.Print("전투 중에는 낚시 사용법 창을 열 수 없습니다.")
        return false
    end
    local win = self:EnsureGuideModal()
    if not win then return false end
    local wantShow = (forceShow ~= nil) and (forceShow == true) or (not win:IsShown())
    if wantShow then
        self:RefreshGuideModal()
        win:Show()
    else
        win:Hide()
    end
    return wantShow
end

function FishingCardHud:Close()
    self.pinned = false
    self.dismissedForPole = ns.Api.GameAdapters.IsFishingPoleEquipped() == true
    self:RestoreSessionOverrides()
    StopTicker()
    self.visible = false
    if self.guideModal and type(self.guideModal.Hide) == "function" then
        pcall(self.guideModal.Hide, self.guideModal)
    end
    if self.card then
        self.card:Hide()
    end
    SyncSecureDock(false)
    NotifyDirector()
    return true
end

function FishingCardHud:Toggle()
    if self.visible and self.pinned then
        return self:Close()
    end
    return self:Open()
end

function FishingCardHud:ToggleOneKeyInteract(forceVal, suppressGuideAutoOpen)
    local want = (forceVal ~= nil) and (forceVal == true) or (not self.oneKeyInteract)
    local ok, reason = ns.Api.GameAdapters.SetFishingOneKeyInteractSafe(want)
    if not ok then
        ns.Api.SafeAPI.Print("전투 중에는 원키 상호작용 낚시를 전환할 수 없습니다 (" .. tostring(reason) .. ").")
        return false, reason
    end
    self.oneKeyInteract = want
    self:SyncOneKeyOverride()
    if want then
        local activeKey, isOverride = self:ResolveOneKeyBinding()
        local shortKey = FormatInteractKeyShort(activeKey) or tostring(activeKey or "F")
        ns.Api.SafeAPI.Print("원키 낚기 ON: 입질 시 [" .. shortKey .. "] 키 1타로 즉시 낚아챕니다" .. (isOverride and " (낚시 종료 시 자동 복원)" or "") .. ".")
        if (not suppressGuideAutoOpen) and (not self.guideShownOnce) and self.visible then
            self.guideShownOnce = true
            self:ToggleGuideModal(true)
        end
    else
        ns.Api.SafeAPI.Print("원키 낚기 OFF (원래 SoftTarget 및 단축키 복원)")
    end
    self:Refresh()
    self:RefreshGuideModal()
    return true, reason
end

function FishingCardHud:ToggleSoundBoost(forceVal)
    local want = (forceVal ~= nil) and (forceVal == true) or (not self.soundBoost)
    if (not want) and self.soundBoostPausedBySpoken then
        self.soundBoost = false
        self.soundBoostPausedBySpoken = false
        ns.Api.SafeAPI.Print("낚시 음향 강조 OFF (대기 해제)")
        self:Refresh()
        return true, "CANCELLED_DEFERRED"
    end
    if want and ns.Bridges and ns.Bridges.Spoken and type(ns.Bridges.Spoken.ShouldDuckAudio) == "function"
        and ns.Bridges.Spoken:ShouldDuckAudio(false)
    then
        self.soundBoost = true
        self.soundBoostPausedBySpoken = true
        ns.Api.SafeAPI.Print("Spoken 음성 재생 중이므로 낚시 음향 강조를 대기합니다 (음성 종료 시 자동 활성화).")
        self:Refresh()
        return true, "DEFERRED_SPOKEN"
    end
    local ok, reason = ns.Api.GameAdapters.SetFishingSoundBoostSafe(want)
    if not ok then
        ns.Api.SafeAPI.Print("전투 중에는 낚시 음향 강조를 전환할 수 없습니다 (" .. tostring(reason) .. ").")
        return false, reason
    end
    self.soundBoost = want
    self.soundBoostPausedBySpoken = false
    ns.Api.SafeAPI.Print(want and "낚시 음향 강조 ON (입질 효과음 100% · 배경음 축소)" or "낚시 음향 강조 OFF (원래 볼륨 복원)")
    self:Refresh()
    return true, reason
end

function FishingCardHud:OnSpokenPlaybackChanged(isPlaying)
    if not self.soundBoost then
        return false
    end
    if isPlaying then
        if not self.soundBoostPausedBySpoken and not ns.Api.SafeAPI.InCombat() then
            local ok = ns.Api.GameAdapters.SetFishingSoundBoostSafe(false)
            if ok then
                self.soundBoostPausedBySpoken = true
                return true, "PAUSED"
            end
        end
    else
        if self.soundBoostPausedBySpoken and not ns.Api.SafeAPI.InCombat() then
            local ok = ns.Api.GameAdapters.SetFishingSoundBoostSafe(true)
            if ok then
                self.soundBoostPausedBySpoken = false
                return true, "RESUMED"
            end
        end
    end
    return false
end

function FishingCardHud:ReconcileSpokenAudio()
    if not self.soundBoost or ns.Api.SafeAPI.InCombat() then
        return false
    end
    local spokenPlaying = ns.Bridges and ns.Bridges.Spoken
        and type(ns.Bridges.Spoken.ShouldDuckAudio) == "function"
        and ns.Bridges.Spoken:ShouldDuckAudio(false) or false
    return self:OnSpokenPlaybackChanged(spokenPlaying)
end

function FishingCardHud:SwapFishingPole()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 낚싯대를 교체할 수 없습니다.")
        return false, "IN_COMBAT"
    end
    local poleEquipped = ns.Api.GameAdapters.IsFishingPoleEquipped()
    if not poleEquipped then
        local pole = ns.Api.GameAdapters.FindFishingPoleInBags()
        if not pole then
            ns.Api.SafeAPI.Print("가방에서 낚싯대를 찾지 못했습니다.")
            return false, "NO_POLE"
        end
        local mh, oh = ns.Api.GameAdapters.GetEquippedWeaponsSafe()
        if mh and ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
            ns.Api.ProfileStore:SetState("fishingSavedWeapons", { mh = mh, oh = oh })
        end
        local ok, reason = ns.Api.GameAdapters.EquipItemByIDSafe(pole.itemID)
        if ok then
            ns.Api.SafeAPI.Print("낚싯대 장착: " .. tostring(pole.name))
            self:Refresh()
            NotifyDirector()
            return true, "EQUIPPED_POLE"
        end
        return false, reason
    else
        local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("fishingSavedWeapons")
        if type(saved) ~= "table" or type(saved.mh) ~= "number" then
            ns.Api.SafeAPI.Print("복원할 이전 무기 기록이 없습니다. 먼저 [낚싯대 장착]으로 전환하면 이전 무기를 자동 기억합니다.")
            return false, "NO_SAVED_WEAPONS"
        end
        local okMh, rMh = ns.Api.GameAdapters.EquipItemByIDSafe(saved.mh)
        if okMh and type(saved.oh) == "number" and saved.oh > 0 then
            ns.Api.GameAdapters.EquipItemByIDSafe(saved.oh)
        end
        if okMh then
            ns.Api.SafeAPI.Print("이전 전투 무기로 복원했습니다.")
            self:Refresh()
            NotifyDirector()
            return true, "RESTORED_WEAPONS"
        end
        return false, rMh
    end
end

function FishingCardHud:OnCombatEntered()
    -- Hide insecure card & guide modal immediately & stop 1s ticker so combat burns 0 CPU and never swallows mouse clicks
    StopTicker()
    if self.guideModal and type(self.guideModal.Hide) == "function" then
        pcall(self.guideModal.Hide, self.guideModal)
    end
    if self.card and type(self.card.Hide) == "function" then
        if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() and type(self.card.IsProtected) == "function" and self.card:IsProtected() then
            if type(self.card.SetAlpha) == "function" then pcall(self.card.SetAlpha, self.card, 0) end
        else
            pcall(self.card.Hide, self.card)
        end
    end
end

function FishingCardHud:OnLootMessage(msg)
    if not self.visible then return false end
    if type(msg) ~= "string" or msg == "" then return false end
    if not (ns.Api.GameAdapters.IsFishingPoleEquipped() or self.pinned) then
        return false
    end
    -- Filter strictly to player self-loot so party/raid loot never inflates fishing catch count
    local itemID, count
    if ns.Domain and ns.Domain.PowerQoLModel and type(ns.Domain.PowerQoLModel.ParseSelfLootItem) == "function" then
        itemID, count = ns.Domain.PowerQoLModel.ParseSelfLootItem(msg)
    end
    if itemID then
        local qty = (type(count) == "number" and count > 0) and count or 1
        self.sessionCatches = (self.sessionCatches or 0) + qty
        local auc = ns.Bridges and ns.Bridges.Auctionator
        if auc and type(auc.GetAuctionPrice) == "function" then
            local unitPrice = auc:GetAuctionPrice(itemID)
            if type(unitPrice) == "number" and unitPrice > 0 then
                self.sessionLootValueCopper = (self.sessionLootValueCopper or 0) + (unitPrice * qty)
            end
        end
        self:Refresh()
        return true
    end
    local isSelfLoot = (string_find(msg, "획득했습니다", 1, true) ~= nil and string_find(msg, "님이", 1, true) == nil)
        or string_find(msg, "You receive loot", 1, true) == 1
    if isSelfLoot and string_find(msg, "|Hitem:", 1, true) then
        self.sessionCatches = (self.sessionCatches or 0) + 1
        self:Refresh()
        return true
    end
    return false
end

function FishingCardHud:HandleCommand(raw)
    local arg = string_lower(tostring(raw or "")):match("^%s*(%S*)") or ""
    if arg == "on" or arg == "open" then
        self:Open()
        ns.Api.SafeAPI.Print("낚시 원클릭 도우미 창을 열었습니다.")
    elseif arg == "off" or arg == "close" then
        self:Close()
        ns.Api.SafeAPI.Print("낚시 원클릭 도우미 창을 닫았습니다.")
    elseif arg == "pin" then
        local p = self:TogglePin()
        ns.Api.SafeAPI.Print(p and "낚시 도우미 고정 ON" or "낚시 도우미 고정 OFF")
    elseif arg == "swap" or arg == "pole" then
        self:SwapFishingPole()
    elseif arg == "sound" then
        self:ToggleSoundBoost()
    elseif arg == "onekey" or arg == "interact" then
        self:ToggleOneKeyInteract()
    elseif arg == "help" or arg == "guide" then
        self:ToggleGuideModal()
    elseif arg == "tour" or arg == "radar" then
        if ns.Features.FishingPoolRadar then
            ns.Features.FishingPoolRadar:ToggleTour()
        end
    elseif arg == "next" then
        if ns.Features.FishingPoolRadar then
            ns.Features.FishingPoolRadar:NextStop()
        end
    elseif arg == "stop" then
        if ns.Features.FishingPoolRadar then
            ns.Features.FishingPoolRadar:StopTour()
        end
    elseif arg == "rank" or arg == "price" or arg == "market" then
        if ns.Features.ProfessionPage and type(ns.Features.ProfessionPage.OpenMarketRank) == "function" then
            ns.Features.ProfessionPage:OpenMarketRank("fish")
            ns.Features.ProfessionPage:PrintTopMarketSummary("fish")
        end
    elseif arg == "cycle" or arg == "time" then
        local banner = self:GetCycleFishBanner()
        ns.Api.SafeAPI.Print(banner and ("★ 시간대 황금 어종: " .. banner) or "서버 시계 정보를 확인할 수 없습니다.")
    elseif arg == "softtarget" or arg == "st" then
        local wantOn = not (self._softTargetPresetOn == true)
        local ok, st = ns.Api.GameAdapters.ApplySoftTargetFishingPreset(wantOn, (not wantOn) and (self.oneKeyInteract == true))
        if ok then
            self._softTargetPresetOn = wantOn
            ns.Api.SafeAPI.Print("찌 인식 Soft-Target 프리셋: " .. (wantOn and "ON" or "OFF"))
        else
            ns.Api.SafeAPI.Print("Soft-Target 프리셋 변경 불가: " .. tostring(st))
        end
    else
        self:Toggle()
    end
    return true
end

function FishingCardHud:UpdateMetaLine()
    if not self.metaLbl then return false end
    local fStat = ns.Api.GameAdapters.GetFishingStatusSafe()
    local skillTxt = (fStat and fStat.skill) and ("숙련 " .. tostring(fStat.skill) .. "/" .. tostring(fStat.maxSkill or 300)) or "숙련 -"
    local lureTxt
    if fStat and fStat.hasLure and type(fStat.lureSec) == "number" and fStat.lureSec > 0 then
        local totalSec = math_floor(fStat.lureSec)
        local m = math_floor(totalSec / 60)
        local s = totalSec - m * 60
        if totalSec < 60 then
            self.pulsePhase = not self.pulsePhase
            lureTxt = string_format("[!] 미끼 %02d:%02d", m, s)
            local pCol = self.pulsePhase and T.TEXT.GOLD or T.SEMANTIC.DANGER
            self.metaLbl:SetTextColor(pCol[1], pCol[2], pCol[3], 1)
        else
            lureTxt = string_format("미끼 %02d:%02d", m, s)
            self.metaLbl:SetTextColor(T.SEMANTIC.SUCCESS[1], T.SEMANTIC.SUCCESS[2], T.SEMANTIC.SUCCESS[3], 1)
        end
    else
        lureTxt = "[!] 미끼 없음"
        self.metaLbl:SetTextColor(T.SEMANTIC.WARN[1], T.SEMANTIC.WARN[2], T.SEMANTIC.WARN[3], 1)
    end
    local catchValTxt = ""
    if type(self.sessionLootValueCopper) == "number" and self.sessionLootValueCopper > 0 and ns.Domain and ns.Domain.LedgerModel then
        catchValTxt = " (" .. ns.Domain.LedgerModel.FormatCopper(self.sessionLootValueCopper) .. ")"
    end
    local cycleTxt = ""
    local cycleBanner = self:GetCycleFishBanner()
    if type(cycleBanner) == "string" and cycleBanner ~= "" then
        cycleTxt = " | " .. cycleBanner
    end
    self.metaLbl:SetText(skillTxt .. " | " .. lureTxt .. " | 어획 " .. tostring(self.sessionCatches or 0) .. catchValTxt .. cycleTxt)
    return true
end

function FishingCardHud:TickTimerOnly()
    if (not self.visible) or ns.Api.SafeAPI.InCombat() then
        return false
    end
    local zone = ns.Api.GameAdapters.GetPlayerZoneText()
    local pole = ns.Api.GameAdapters.IsFishingPoleEquipped() == true
    if zone ~= self.lastRenderedZone or pole ~= self.lastRenderedPole then
        return self:Refresh()
    end
    return self:UpdateMetaLine()
end

function FishingCardHud:Refresh()
    self:Init()
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then
        SyncSecureDock(false)
        return false
    end
    local enabled = ns.Api.ProfileStore:Get("profession", "showFishingCard")
    local poleEquipped = ns.Api.GameAdapters.IsFishingPoleEquipped()
    if not poleEquipped then
        self.dismissedForPole = false
    end
    local doubleCast = ns.Api.ProfileStore:Get("profession", "fishingDoubleClick") == true
    local wantEasyCast = poleEquipped and doubleCast
    if ns.Secure and ns.Secure.FishingCastButton then
        if wantEasyCast and not ns.Api.SafeAPI.InCombat() then
            ns.Secure.FishingCastButton:SetActive(true)
        else
            ns.Secure.FishingCastButton:SetActive(false)
        end
    end
    self:SyncClickMoveGuard(wantEasyCast)
    if self.oneKeyInteract and not ns.Api.SafeAPI.InCombat() then
        self:SyncOneKeyOverride()
    end

    local hudHidden = (ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.IsHudHidden) == "function" and ns.UI.HudLayout:IsHudHidden("fishingCard"))
    local shouldShow = (not hudHidden) and (self.pinned or (enabled ~= false and poleEquipped and not self.dismissedForPole))
    if not shouldShow then
        if not hudHidden then
            self:RestoreSessionOverrides()
        end
        StopTicker()
        self.visible = false
        if not (ns.Api.SafeAPI.InCombat() and type(self.card.IsProtected) == "function" and self.card:IsProtected()) then
            pcall(self.card.Hide, self.card)
        end
        SyncSecureDock(false)
        return false
    end
    if ns.Api.SafeAPI.InCombat() then
        StopTicker()
        self.visible = true
        if not (type(self.card.IsProtected) == "function" and self.card:IsProtected()) then
            pcall(self.card.Hide, self.card)
        elseif type(self.card.SetAlpha) == "function" then
            pcall(self.card.SetAlpha, self.card, 0)
        end
        return false
    end

    local loaded = ns.Api.SafeAPI.LoadDataPack()
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.fishing
    local zone = ns.Api.GameAdapters.GetPlayerZoneText()
    self.lastRenderedZone = zone
    self.lastRenderedPole = poleEquipped == true
    self.titleLbl:SetText("★ 낚시 도우미" .. (zone ~= "" and (" · " .. zone) or ""))
    self:UpdateMetaLine()

    if self.pinBtn and self.pinBtn._label then
        self.pinBtn._label:SetText(self.pinned and "고정*" or "고정")
    end
    if self.oneKeyBtn and self.oneKeyBtn._label then
        local activeKey, isOverride = self:ResolveOneKeyBinding()
        local shortKey = FormatInteractKeyShort(activeKey) or "F"
        if self.oneKeyInteract then
            self.oneKeyBtn._label:SetText("★ 원키 낚기: " .. shortKey)
            self.oneKeyBtn._tooltipText = "[ON] 풍덩! 입질 시 [" .. shortKey .. "] 키 1타로 즉시 낚기 (" .. (isOverride and "임시 자동 연결 · 종료 시 복원" or "WoW 기본 단축키") .. ")"
        else
            self.oneKeyBtn._label:SetText("원키 낚기: OFF")
            self.oneKeyBtn._tooltipText = "[OFF] 켜면 입질 시 [" .. shortKey .. "] 키 1타로 찌 낚기 자동 연결 (ESC 설정 불필요)"
        end
    end
    if self.soundBtn and self.soundBtn._label then
        self.soundBtn._label:SetText(self.soundBoost and "음향*" or "음향")
    end
    if self.swapBtn and self.swapBtn._label then
        self.swapBtn._label:SetText(poleEquipped and "전투 무기 복원" or "낚싯대 장착")
    end
    if self.tourBtn and self.tourBtn._label then
        local ts = ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.GetTourStatus) == "function"
            and ns.Features.FishingPoolRadar:GetTourStatus() or nil
        if ts and ts.active then
            self.tourBtn._label:SetText(tostring(ts.index) .. "/" .. tostring(ts.total))
        else
            self.tourBtn._label:SetText("순회")
        end
    end
    if self.guideModal and self.guideModal:IsShown() then
        self:RefreshGuideModal()
    elseif self.dblBtn and self.dblBtn._label then
        if not doubleCast then
            self.dblBtn._label:SetText("우클릭 낚시: OFF (선택)")
        elseif poleEquipped then
            self.dblBtn._label:SetText("우클릭 낚시: ON")
        else
            self.dblBtn._label:SetText("우클릭: 낚싯대 필요")
        end
    end

    local zoneCandidates = {}
    if loaded and type(pack) == "table" and zone ~= "" then
        for _, e in ipairs(pack.entries or {}) do
            if type(e.zone) == "string" and string_find(e.zone, zone, 1, true) then
                zoneCandidates[#zoneCandidates + 1] = e
            end
        end
    end

    local activeQuestBlob = ""
    if #zoneCandidates > 0 and ns.Api.SafeAPI and type(ns.Api.SafeAPI.CollectQuestLog) == "function" then
        local qLog = ns.Api.SafeAPI.CollectQuestLog()
        local qParts = {}
        for _, q in ipairs(qLog or {}) do
            if type(q) == "table" and not q.isComplete then
                if type(q.title) == "string" then qParts[#qParts + 1] = q.title end
                if type(q.objectives) == "table" then
                    for _, obj in ipairs(q.objectives) do
                        if type(obj) == "table" and not obj.finished and type(obj.text) == "string" then
                            qParts[#qParts + 1] = obj.text
                        end
                    end
                end
            end
        end
        activeQuestBlob = table.concat(qParts, " ")
    end

    local function IsQuestFish(e)
        if activeQuestBlob == "" or type(e) ~= "table" then return false end
        local baseName = tostring(e.title or ""):match("^([^%(]+)") or tostring(e.title or "")
        baseName = baseName:match("^%s*(.-)%s*$") or baseName
        return (baseName ~= "" and string_find(activeQuestBlob, baseName, 1, true) ~= nil)
    end

    local sortedCandidates = zoneCandidates
    if #zoneCandidates > 1 and ns.Domain and ns.Domain.MarketRankModel and type(ns.Domain.MarketRankModel.SortZoneFishEntries) == "function" then
        local auc = ns.Bridges and ns.Bridges.Auctionator
        sortedCandidates = ns.Domain.MarketRankModel.SortZoneFishEntries(
            zoneCandidates,
            function(iid)
                return (auc and type(auc.GetAuctionPrice) == "function") and auc:GetAuctionPrice(iid) or nil
            end,
            IsQuestFish
        )
    end

    local matches = {}
    for i = 1, #sortedCandidates do
        matches[#matches + 1] = sortedCandidates[i]
        if #matches >= MAX_FISH_ROWS then break end
    end

    if #matches > 0 then
        local summary = {}
        for i = 1, MAX_FISH_ROWS do
            local row = self.fishRows[i]
            local e = matches[i]
            if e then
                local ahPrice = LookupFishAuctionPrice(e)
                local priceSuffix = (type(ahPrice) == "number" and ahPrice > 0 and ns.Domain and ns.Domain.LedgerModel)
                    and (" · " .. ns.Domain.LedgerModel.FormatCopper(ahPrice)) or ""
                local isQuestFish = IsQuestFish(e)
                local prefix = isQuestFish and "★ [퀘] " or "· "
                summary[#summary + 1] = (isQuestFish and "★ " or "") .. tostring(e.title) .. " (숙련 " .. tostring(e.minSkill or "?") .. priceSuffix .. ")"
                row._fishEntry = e
                row._left:SetText(prefix .. tostring(e.title))
                if row._left and type(row._left.SetTextColor) == "function" then
                    local lc = isQuestFish and T.TEXT.GOLD or T.TEXT.PRIMARY
                    row._left:SetTextColor(lc[1], lc[2], lc[3], 1)
                end
                row._right:SetText("숙련 " .. tostring(e.minSkill or "?") .. priceSuffix)
                row:Show()
            else
                row._fishEntry = nil
                row:Hide()
            end
        end
        self.bodyLbl:SetText(table.concat(summary, " / "))
        self.bodyLbl:Hide()
    else
        for i = 1, MAX_FISH_ROWS do
            self.fishRows[i]._fishEntry = nil
            self.fishRows[i]:Hide()
        end
        self.bodyLbl:Show()
        if (not loaded) or type(pack) ~= "table" then
            self.bodyLbl:SetText("도감 데이터팩 미로드 (낚싯대·미끼 원클릭 사용 가능)")
        elseif zone == "" then
            self.bodyLbl:SetText("현재 지역 집계 없음 (드래그 이동 가능)")
        else
            self.bodyLbl:SetText("현재 지역 등록 대상어 없음 (Shift+드래그 또는 헤더 드래그 이동)")
        end
    end

    self.visible = true
    self.card:Show()
    SyncSecureDock(true)
    if not self.ticker then
        self.ticker = ns.Api.GameAdapters.StartTicker(1.0, function()
            FishingCardHud:TickTimerOnly()
        end)
    end
    return true
end
