-- Module: Features/SetupWizard.lua
-- Responsibility: ForeverSuite v7.0.0 Idempotent 3-Step /fs setup wizard with Playstyle Presets,
--                 rich Stepper Header (1/3 · 2/3 · 3/3), structured visual info cards (zero raw \n dump),
--                 5-minute Quick-Start hints, and fixed footer [이전]/[실행]/[다음]/[닫기].
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local Motion = ns.UI.Motion
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local tostring = tostring
local type = type
local string_gsub = string.gsub
local string_lower = string.lower
local string_match = string.match
local table_concat = table.concat

local SetupWizard = {
    frame = nil,
    stepperBadges = nil,
    stepTitleLbl = nil,
    presetButtons = nil,
    infoCards = nil,
    prevBtn = nil,
    actionBtn = nil,
    nextBtn = nil,
    closeBtn = nil,
    step = 1,
    selectedPresetId = "leveling",
    optImportExternal = false,
    lastStep2Result = nil,
}
ns.Features.SetupWizard = SetupWizard

local function GetPresetModel()
    return ns.Domain and ns.Domain.SetupPresetModel or nil
end

local function SnapshotForUndo(extraKeys)
    local cur = ns.Api.ProfileStore:GetState("_setupUndoSnapshot")
    local snap
    if type(cur) == "table" then
        snap = cur
    else
        snap = {
            uiTheme = ns.Api.ProfileStore:Get("ui", "uiTheme") or "gold",
            fontPreset = ns.Api.ProfileStore:Get("ui", "fontPreset") or "default_kr",
            deviceKey = ns.Api.ProfileStore:GetDeviceKey(),
            touched = {},
            presetValues = {},
        }
    end
    if type(snap.touched) ~= "table" then
        snap.touched = {}
    end
    if type(snap.presetValues) ~= "table" then
        snap.presetValues = {}
    end
    if type(extraKeys) == "table" then
        for _, entry in ipairs(extraKeys) do
            if type(entry) == "table" and type(entry.section) == "string" and type(entry.key) == "string" then
                local ck = entry.section .. "." .. entry.key
                if not snap.touched[ck] then
                    snap.touched[ck] = true
                    local prevVal = ns.Api.ProfileStore:Get(entry.section, entry.key)
                    if prevVal == nil and type(ns.Api.ProfileStore.schemaByKey) == "table" then
                        local sc = ns.Api.ProfileStore.schemaByKey[ck]
                        if type(sc) == "table" then
                            prevVal = sc.default
                        end
                    end
                    if prevVal ~= nil then
                        snap.presetValues[ck] = {
                            section = entry.section,
                            key = entry.key,
                            value = prevVal,
                        }
                    end
                end
            end
        end
    end
    ns.Api.ProfileStore:SetState("_setupUndoSnapshot", snap)
    return snap
end

function SetupWizard:SelectPreset(presetId)
    local model = GetPresetModel()
    if not model then return false, "UNAVAILABLE" end
    local norm = model.NormalizePresetId(presetId)
    if not norm then return false, "UNKNOWN_PRESET" end
    self.selectedPresetId = norm
    if self.frame and self.frame:IsShown() and self.step == 2 then
        self:Open(2)
    end
    return true, norm
end

function SetupWizard:ApplyPreset(presetId)
    local model = GetPresetModel()
    if not model then return false, "UNAVAILABLE" end
    local norm = model.NormalizePresetId(presetId)
    if not norm then return false, "UNKNOWN_PRESET" end
    return self:ApplyStep2({ presetId = norm })
end

function SetupWizard:ApplyStep2(opts)
    if ns.Api.SafeAPI.InCombat() then
        self.lastStep2Result = { ok = false, lsmCount = 0, appliedSettings = 0, reason = "IN_COMBAT" }
        return false, "IN_COMBAT"
    end
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        self.lastStep2Result = { ok = false, lsmCount = 0, appliedSettings = 0, reason = "READ_ONLY" }
        return false, "READ_ONLY"
    end
    opts = type(opts) == "table" and opts or {}

    local model = GetPresetModel()
    local preset = nil
    local requestedPreset = opts.presetId
    if requestedPreset ~= nil then
        if not model then
            self.lastStep2Result = { ok = false, lsmCount = 0, appliedSettings = 0, reason = "UNAVAILABLE" }
            return false, "UNAVAILABLE"
        end
        preset = model.GetPreset(requestedPreset)
        if not preset then
            self.lastStep2Result = { ok = false, lsmCount = 0, appliedSettings = 0, reason = "UNKNOWN_PRESET" }
            return false, "UNKNOWN_PRESET"
        end
    elseif opts.applySelectedPreset == true and model then
        preset = model.GetPreset(self.selectedPresetId)
    end

    -- Preflight: verify every preset key exists in registered schema before mutating any state
    if preset and type(ns.Api.ProfileStore.schemaByKey) == "table" then
        for _, item in ipairs(preset.settings) do
            if ns.Api.ProfileStore.schemaByKey[item.section .. "." .. item.key] == nil then
                self.lastStep2Result = {
                    ok = false,
                    lsmCount = 0,
                    appliedSettings = 0,
                    presetId = preset.id,
                    reason = "INVALID_PRESET_KEY",
                }
                return false, "INVALID_PRESET_KEY"
            end
        end
    end

    local undoKeys = (preset and model) and model.BuildUndoKeys(preset.id) or nil
    SnapshotForUndo(undoKeys)

    local appliedSettings = 0
    if preset then
        for _, item in ipairs(preset.settings) do
            if ns.Api.ProfileStore:Set(item.section, item.key, item.value) == false then
                self.lastStep2Result = {
                    ok = false,
                    lsmCount = 0,
                    appliedSettings = appliedSettings,
                    presetId = preset.id,
                    reason = "WRITE_FAILED",
                }
                ns.Api.SafeAPI.Print("/fs setup 프리셋 적용 중 쓰기 실패 : /fs setup undo 로 원복하세요.")
                return false, "WRITE_FAILED"
            end
            appliedSettings = appliedSettings + 1
        end
        self.selectedPresetId = preset.id
    end

    local lsmCount = 0
    local hasFontAssets = (ns.Api.AddonProbe and type(ns.Api.AddonProbe.Exists) == "function"
        and (ns.Api.AddonProbe.Exists("ForeverSuite_Media_Assets") or ns.Api.AddonProbe.Exists("ForeverSuite_Media"))) and true or false
    if hasFontAssets and ns.Bridges and ns.Bridges.Platynator then
        local fontBase = T.ResolveMediaPath("Interface\\AddOns\\ForeverSuite_Media_Assets\\Fonts\\")
        local okReg, cnt = ns.Bridges.Platynator:RegisterSharedFonts({
            { name = "ForeverSuite Gmarket Bold", path = fontBase .. "GmarketSansTTFBold.ttf" },
            { name = "ForeverSuite Gothic A1", path = fontBase .. "GothicA1-Black.ttf" },
        })
        if okReg and type(cnt) == "number" then
            lsmCount = cnt
        end
    end

    local allowExt = (opts.importExternal == true) or (self.optImportExternal == true)
    if allowExt and type(opts.baganatorPreset) == "string" and ns.Bridges and ns.Bridges.Baganator then
        ns.Bridges.Baganator:ImportPreset(opts.baganatorPreset)
    end
    if allowExt and type(opts.platynatorPreset) == "string" and ns.Bridges and ns.Bridges.Platynator then
        ns.Bridges.Platynator:ImportPreset(opts.platynatorPreset)
    end

    if type(opts.uiTheme) == "string" then
        ns.Api.ProfileStore:Set("ui", "uiTheme", opts.uiTheme)
    end
    self.lastStep2Result = {
        ok = true,
        lsmCount = lsmCount,
        appliedSettings = appliedSettings,
        presetId = preset and preset.id or nil,
        reason = "APPLIED",
        hasFontAssets = hasFontAssets,
    }
    return true, "APPLIED"
end

function SetupWizard:Undo()
    if ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        ns.Api.SafeAPI.Print("/fs setup 복원 실패 (프로필 쓰기 제한 상태).")
        return false, "READ_ONLY"
    end
    local snap = ns.Api.ProfileStore:GetState("_setupUndoSnapshot")
    if type(snap) ~= "table" then
        ns.Api.SafeAPI.Print("복원할 /fs setup 스냅샷이 없습니다.")
        return false, "NO_SNAPSHOT"
    end
    local ok1 = ns.Api.ProfileStore:Set("ui", "uiTheme", snap.uiTheme)
    local ok2 = ns.Api.ProfileStore:Set("ui", "fontPreset", snap.fontPreset)
    if ok1 == false or ok2 == false then
        ns.Api.SafeAPI.Print("/fs setup 복원 실패 (프로필 쓰기 제한 상태).")
        return false, "WRITE_FAILED"
    end
    if type(snap.presetValues) == "table" then
        for _, rec in pairs(snap.presetValues) do
            if type(rec) == "table" and type(rec.section) == "string" and type(rec.key) == "string" then
                if ns.Api.ProfileStore:Set(rec.section, rec.key, rec.value) == false then
                    ns.Api.SafeAPI.Print("/fs setup 프리셋 복원 실패 (프로필 쓰기 제한 상태).")
                    return false, "WRITE_FAILED"
                end
            end
        end
    end
    ns.Api.ProfileStore:SetState("_setupUndoSnapshot", nil)
    self.lastStep2Result = nil
    if self.frame and self.frame:IsShown() and self.step == 2 then
        self:Open(2)
    end
    ns.Api.SafeAPI.Print("/fs setup 변경 사항을 이전 상태로 1클릭 복원했습니다.")
    return true, "UNDONE"
end

local function EnsureWizardUI()
    if SetupWizard.frame then return SetupWizard.frame end

    local win = W.PopupCard(_G.UIParent, 440, 332, "ForeverSuiteSetupWizard", T.ELEVATION.L3_OVERLAY)
    win:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 40)
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(win, "setupWizard", { point = "CENTER", relPoint = "CENTER", x = 0, y = 40 })
    end

    local ver = (ns.Api and ns.Api.SafeAPI and type(ns.Api.SafeAPI.GetAddonVersion) == "function" and ns.Api.SafeAPI.GetAddonVersion()) or "7.0.0"
    local title = W.Label(win, "★ ForeverSuite v" .. tostring(ver) .. " 초기 연출 마법사", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    title:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -14)
    title:SetPoint("TOPRIGHT", win, "TOPRIGHT", -178, -14)

    local topCloseBtn = W.MiniButton(win, "×", 20, 20, function()
        SetupWizard:Close()
    end, "마법사 닫기 (ESC)", { ghost = true })
    topCloseBtn:SetPoint("TOPRIGHT", win, "TOPRIGHT", -10, -12)

    -- 3-Step Stepper Badges (1/3 · 2/3 · 3/3)
    local badges = {}
    local stepTags = { "1/3", "2/3", "3/3" }
    for i = 1, 3 do
        local b = W.Badge(win, stepTags[i], "INFO")
        b:SetSize(42, 20)
        b:SetPoint("TOPRIGHT", win, "TOPRIGHT", -(36 + (3 - i) * 46), -12)
        badges[i] = b
    end
    SetupWizard.stepperBadges = badges
    SetupWizard.topCloseBtn = topCloseBtn

    local stepTitle = W.Label(win, "", "body", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    stepTitle:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -44)
    stepTitle:SetPoint("TOPRIGHT", win, "TOPRIGHT", -16, -44)
    SetupWizard.stepTitleLbl = stepTitle

    -- 4-Chip Playstyle Preset Selector (Step 2 only, 4*96 + 3*8 = 408px exact grid alignment)
    local presetButtons = {}
    local model = GetPresetModel()
    local presets = model and model.GetPresets() or {}
    for i, p in ipairs(presets) do
        local pid = p.id
        local btn = W.BasaltButton(win, p.shortLabel, 96, 24, function()
            SetupWizard:SelectPreset(pid)
        end, { variant = "toggle", checked = (pid == SetupWizard.selectedPresetId) })
        btn:SetPoint("TOPLEFT", win, "TOPLEFT", 16 + (i - 1) * 104, -66)
        btn._presetId = pid
        btn:Hide()
        presetButtons[i] = btn
    end
    SetupWizard.presetButtons = presetButtons

    -- 3 Structured Info Cards (zero raw \n text dump!)
    local infoCards = {}
    for i = 1, 3 do
        local c = W.Card(win, 408, 52)
        c:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -(72 + (i - 1) * 58))
        local cap = W.Label(c, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
        cap:SetPoint("TOPLEFT", c, "TOPLEFT", 10, -8)
        cap:SetPoint("TOPRIGHT", c, "TOPRIGHT", -10, -8)
        local val = W.Label(c, "", "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
        val:SetPoint("BOTTOMLEFT", c, "BOTTOMLEFT", 10, 8)
        val:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -10, 8)
        c._cap = cap
        c._val = val
        infoCards[i] = c
    end
    SetupWizard.infoCards = infoCards

    -- Fixed Footer Bar (anchors NEVER change across steps)
    local bPrev = W.Button(win, "이전", 72, 26, function()
        if SetupWizard.step > 1 then
            SetupWizard:Open(SetupWizard.step - 1)
        end
    end)
    bPrev:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 16, 14)

    local bAction = W.BasaltButton(win, "프리셋·폰트 적용", 148, 26, function()
        if SetupWizard.step == 2 then
            SetupWizard:ApplyStep2({ applySelectedPreset = true })
            SetupWizard:Open(2)
        elseif SetupWizard.step == 3 then
            if ns.UI and ns.UI.Director then
                ns.UI.Director:RunSetupPreview()
            end
        else
            SetupWizard:Open(2)
        end
    end, { variant = "priority" })
    bAction:SetPoint("LEFT", bPrev, "RIGHT", 8, 0)

    local bNext = W.Button(win, "다음", 72, 26, function()
        if SetupWizard.step < 3 then
            SetupWizard:Open(SetupWizard.step + 1)
        else
            if Motion and type(Motion.InstantHide) == "function" then
                Motion.InstantHide(win)
            else
                win:Hide()
            end
        end
    end, true)
    bNext:SetPoint("LEFT", bAction, "RIGHT", 8, 0)

    local bClose = W.Button(win, "닫기", 64, 26, function()
        SetupWizard:Close()
    end)
    bClose:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -16, 14)

    SetupWizard.prevBtn = bPrev
    SetupWizard.actionBtn = bAction
    SetupWizard.nextBtn = bNext
    SetupWizard.closeBtn = bClose
    SetupWizard.frame = win
    if type(_G.UISpecialFrames) == "table" then
        local found = false
        for i = 1, #_G.UISpecialFrames do
            if _G.UISpecialFrames[i] == "ForeverSuiteSetupWizard" then
                found = true
                break
            end
        end
        if not found then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "ForeverSuiteSetupWizard"
        end
    end
    return win
end

function SetupWizard:Close()
    if not self.frame then return false end
    if Motion and type(Motion.InstantHide) == "function" then
        Motion.InstantHide(self.frame)
    else
        self.frame:Hide()
    end
    return true
end

function SetupWizard:Open(stepNum)
    local s = tonumber(stepNum) or 1
    if s < 1 then s = 1 end
    if s > 3 then s = 3 end
    self.step = s
    EnsureWizardUI()

    for i = 1, 3 do
        local b = self.stepperBadges[i]
        local isAct = (i == self.step)
        W.SetBorderColor(b, isAct and T.BORDER.GOLD or T.BORDER.SUBTLE)
        if b._label then
            local tc = isAct and T.TEXT.GOLD or T.TEXT.MUTED
            b._label:SetTextColor(tc[1], tc[2], tc[3], 1)
        end
    end

    if type(self.prevBtn.SetEnabled) == "function" then
        self.prevBtn:SetEnabled(self.step > 1)
    end
    self.prevBtn:SetAlpha((self.step > 1) and 1.0 or 0.45)

    local isStep2 = (self.step == 2)
    if type(self.presetButtons) == "table" then
        for _, btn in ipairs(self.presetButtons) do
            if isStep2 then
                if type(btn.SetChecked) == "function" then
                    btn:SetChecked(btn._presetId == self.selectedPresetId)
                end
                btn:Show()
            else
                btn:Hide()
            end
        end
    end
    local cardTopBase = isStep2 and 98 or 72
    for i = 1, 3 do
        local c = self.infoCards[i]
        if c then
            if type(c.ClearAllPoints) == "function" then
                c:ClearAllPoints()
            end
            c:SetPoint("TOPLEFT", self.frame, "TOPLEFT", 16, -(cardTopBase + (i - 1) * 58))
        end
    end

    local devKey = ns.Api.ProfileStore:GetDeviceKey()
    local tier = ns.UI.PixelUtil and ns.UI.PixelUtil.GetDisplayTier() or "FHD"
    local model = GetPresetModel()
    local summaryText

    if self.step == 1 then
        local summary = (ns.Bridges and ns.Bridges.BridgeHost) and ns.Bridges.BridgeHost:GetSummary() or {}
        local active = {}
        for i = 1, #summary do
            if summary[i].state ~= "SELF" then
                active[#active + 1] = summary[i].target .. "(" .. summary[i].state .. ")"
            end
        end
        local extStr = (#active > 0) and table_concat(active, ", ") or "단독 기동 모드"
        self.stepTitleLbl:SetText("[Step 1/3] 기기 해상도 및 외부 공존 자동 감지")
        self.infoCards[1]._cap:SetText("감지된 기기 격리 키 (3-Tier SavedVariables)")
        self.infoCards[1]._val:SetText(tostring(devKey))
        self.infoCards[2]._cap:SetText("디스플레이 해상도 티어")
        self.infoCards[2]._val:SetText(tostring(tier) .. " · 4px 격자 & 물리 1px 스냅 활성")
        self.infoCards[3]._cap:SetText("감지된 외부 전문 앱 브리지")
        self.infoCards[3]._val:SetText(extStr)
        self.actionBtn._label:SetText("2단계로 이동")
        self.nextBtn._label:SetText("다음")
        summaryText = "[Step 1/3] 기기: " .. tostring(devKey) .. " | 티어: " .. tostring(tier) .. " | 외부 앱: " .. extStr
    elseif self.step == 2 then
        local r = self.lastStep2Result
        local selectedPreset = model and model.GetPreset(self.selectedPresetId) or nil
        local presetCap = selectedPreset
            and ("선택 프리셋: " .. selectedPreset.label .. " (" .. tostring(#selectedPreset.settings) .. "항목)")
            or "플레이스타일 프리셋 선택"
        local presetVal = selectedPreset and selectedPreset.summary or "프리셋을 선택한 뒤 아래 적용 버튼을 누르세요"
        local statusLine
        if type(r) == "table" and r.ok == false then
            statusLine = "적용 보류 (" .. tostring(r.reason) .. " · 전투 종료 후 실행)"
        elseif type(r) == "table" and r.ok == true then
            local pTag = (r.presetId and model) and model.FormatPresetSummary(r.presetId) or "테마·폰트 정렬"
            if type(r.lsmCount) == "number" and r.lsmCount > 0 then
                statusLine = pTag .. " + LSM 폰트 " .. tostring(r.lsmCount) .. "종 완료"
            else
                statusLine = pTag .. " 적용 완료 (외부 프리셋 덮어쓰기 OFF)"
            end
        else
            statusLine = "외부 Baganator/Platynator 프리셋 기본 보호(비파괴)"
        end
        local snapLine = (type(ns.Api.ProfileStore:GetState("_setupUndoSnapshot")) == "table")
            and "원복 스냅샷 저장됨 (/fs setup undo 로 1클릭 복원)"
            or "적용 클릭 시 원복 스냅샷을 자동 생성합니다"
        self.stepTitleLbl:SetText("[Step 2/3] 플레이스타일 프리셋 & LSM 한글 폰트 정렬")
        self.infoCards[1]._cap:SetText(presetCap)
        self.infoCards[1]._val:SetText(presetVal)
        self.infoCards[2]._cap:SetText("적용 상태 · 외부 애드온 프리셋 보호")
        self.infoCards[2]._val:SetText(statusLine)
        self.infoCards[3]._cap:SetText("1클릭 롤백 스냅샷")
        self.infoCards[3]._val:SetText(snapLine)
        self.actionBtn._label:SetText("프리셋·폰트 적용")
        self.nextBtn._label:SetText("다음")
        summaryText = "[Step 2/3] " .. statusLine .. " | " .. snapLine
    else
        local quickLine = model and model.FormatQuickStartLine() or "/fs 허브 · /fs k 검색 · /fs bis 장비 · /fs gold 골드 · /fs move 이동"
        self.stepTitleLbl:SetText("[Step 3/3] 5분 빠른 시작 & Director 연출 시연 (4.5초)")
        self.infoCards[1]._cap:SetText("핵심 5개 명령어 (이것만 기억하면 됩니다)")
        self.infoCards[1]._val:SetText(quickLine)
        self.infoCards[2]._cap:SetText("실시간 5-State 연출 시연 & 기기 격리")
        self.infoCards[2]._val:SetText("EXPLORATION -> FISHING -> COMBAT (" .. tostring(devKey) .. ")")
        self.infoCards[3]._cap:SetText("모션 & 접근성 · 1클릭 원복")
        self.infoCards[3]._val:SetText("전투 중 0ms 스냅 · 문제 시 /fs setup undo 즉시 복원")
        self.actionBtn._label:SetText("4.5초 연출 시연")
        self.nextBtn._label:SetText("완료")
        summaryText = "[Step 3/3] Director 5-State 라이브 연출 시연 (" .. tostring(devKey) .. ")"
    end

    if Motion and type(Motion.FadeIn) == "function" then
        Motion.FadeIn(self.frame, 0.15)
    else
        self.frame:Show()
    end
    return summaryText
end

function SetupWizard:ExportPortableProfile()
    local settings = ns.Api.ProfileStore and ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
        and ns.Api.ProfileStore.db.v2.settings or {}
    if ns.Domain and ns.Domain.PowerQoLModel and type(ns.Domain.PowerQoLModel.SerializeProfile) == "function" then
        local body = ns.Domain.PowerQoLModel.SerializeProfile(settings)
        if type(body) == "string" and body ~= "" then
            -- Portable format omits device-specific identifiers for safe cross-machine sharing
            return "FS6|" .. body, "PORTABLE_FS6"
        end
    end
    return nil, "UNAVAILABLE"
end

function SetupWizard:HandleCommand(arg)
    local raw = string_gsub(string_lower(tostring(arg or "")), "^%s*(.-)%s*$", "%1")
    if raw == "undo" then
        return self:Undo()
    elseif raw == "export" then
        local str, mode = self:ExportPortableProfile()
        if str then
            ns.Api.SafeAPI.Print("3기기 프로필 내보내기 완료 (" .. tostring(mode) .. ", " .. tostring(#str) .. "B): " .. string.sub(str, 1, 64) .. "...")
            return true, str
        end
        return false, mode
    elseif raw == "preset" or string_match(raw, "^preset%s+") then
        local pid = string_match(raw, "^preset%s+(%S+)")
        if not pid then
            ns.Api.SafeAPI.Print("사용 가능한 프리셋: /fs setup preset <leveling|dungeon|economy|minimal>")
            return self:Open(2)
        end
        local ok, reason = self:ApplyPreset(pid)
        if ok then
            if self.frame and self.frame:IsShown() and self.step == 2 then
                self:Open(2)
            end
            local model = GetPresetModel()
            local label = model and model.FormatPresetSummary(pid) or pid
            ns.Api.SafeAPI.Print("플레이스타일 프리셋 적용 완료: " .. label .. " (복원: /fs setup undo)")
        else
            ns.Api.SafeAPI.Print("프리셋 적용 실패 (" .. tostring(reason) .. ") : leveling | dungeon | economy | minimal 중 선택하세요.")
        end
        return ok, reason
    end
    return self:Open(1)
end
