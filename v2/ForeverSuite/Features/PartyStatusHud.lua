-- Module: Features/PartyStatusHud.lua
-- Responsibility: ForeverSuite v6.11.0 Party Status Overview HUD & Integrated Quick Toolbar
--                 (NRC + MRT Raid Check + Cell Raid Tools benchmark; Zero-Taint, 12.1 Secret-Safe,
--                 0.00ms idle CPU when solo, auto-expands on READY_CHECK, optional combat auto-collapse).
-- Layer: Features (uses UI/Widgets + Domain/PartyStatusModel + Api/GameAdapters; zero raw CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local type = type
local ipairs = ipairs
local tostring = tostring
local string_format = string.format
local table_concat = table.concat

local PILL_W = 160
local PILL_H = 24
local PANEL_W = 436
local PANEL_H = 226
local MAX_ROWS = 5
local REPORT_COOLDOWN_SEC = 15

local PartyStatusHud = {
    pill = nil,
    pillLabel = nil,
    panel = nil,
    titleLbl = nil,
    readyLbl = nil,
    summaryLbl = nil,
    rows = {},
    markBtns = {},
    actionBtns = {},
    panelOpen = false,
    reopenAfterCombat = false,
    readyCheckActive = false,
    lastReportAt = -999,
    lastOverview = nil,
}
ns.Features.PartyStatusHud = PartyStatusHud

local function TruncateUtf8(str, maxChars)
    local s = tostring(str or "")
    local limit = maxChars or 6
    if #s <= limit then return s end
    local i, count, len = 1, 0, #s
    while i <= len and count < limit do
        local b = string.byte(s, i)
        local step = 1
        if b >= 240 then step = 4
        elseif b >= 224 then step = 3
        elseif b >= 192 then step = 2
        end
        if (i + step - 1) > len then
            break
        end
        i = i + step
        count = count + 1
    end
    return string.sub(s, 1, i - 1)
end

local function IsEnabled()
    if ns.UI and ns.UI.HudLayout then
        if type(ns.UI.HudLayout.IsAllHudsEnabled) == "function" and (not ns.UI.HudLayout:IsAllHudsEnabled()) then
            return false
        end
        if type(ns.UI.HudLayout.IsHudHidden) == "function" and ns.UI.HudLayout:IsHudHidden("partyStatusHud") then
            return false
        end
    end
    return ns.Api.ProfileStore:Get("social", "showPartyStatusHud") ~= false
end

local function FormatBuffSummary(buffs)
    if type(buffs) ~= "table" or #buffs == 0 then
        return "-", T.TEXT.MUTED
    end
    local parts = {}
    local hasMissing = false
    local hasUnknown = false
    for i = 1, #buffs do
        local b = buffs[i]
        if b.state == "ok" then
            parts[#parts + 1] = "|cff5ce091" .. b.label .. "|r"
        elseif b.state == "missing" then
            hasMissing = true
            parts[#parts + 1] = "|cffff7878" .. b.label .. "X|r"
        elseif b.state == "unknown" then
            hasUnknown = true
            parts[#parts + 1] = "|cff92a0b8" .. b.label .. "?|r"
        end
    end
    if #parts == 0 then
        return "-", T.TEXT.MUTED
    end
    local tone = hasMissing and T.SEMANTIC.DANGER or (hasUnknown and T.TEXT.MUTED or T.SEMANTIC.SUCCESS)
    return table_concat(parts, " "), tone
end

function PartyStatusHud:EnsurePanel()
    if self.panel then
        return self.panel
    end
    local panel = W.PopupCard(_G.UIParent, PANEL_W, PANEL_H, "ForeverSuiteV611PartyStatusPanel", T.ELEVATION.L1_PANEL, {
        specialFrame = false,
    })
    panel:SetClampedToScreen(true)
    panel:EnableMouse(true)
    if self.pill then
        panel:SetPoint("TOPLEFT", self.pill, "BOTTOMLEFT", 0, -4)
    else
        panel:SetPoint("TOPLEFT", _G.UIParent, "TOPLEFT", 24, -132)
    end
    W.MakeDraggable(panel, "partyStatusPanel", {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 24,
        y = -132,
    })

    local titleLbl = W.Label(panel, "★ 파티 전체 현황", "body", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    titleLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -9)
    titleLbl:SetWidth(244)
    self.titleLbl = titleLbl

    local readyLbl = W.Label(panel, "비전투 · 대기", "small", T.TEXT.MUTED, { justifyH = "RIGHT", wordWrap = false })
    readyLbl:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -38, -10)
    readyLbl:SetWidth(124)
    self.readyLbl = readyLbl

    local closeBtn = W.MiniButton(panel, "-", 20, 18, function()
        PartyStatusHud:ClosePanel()
    end, "파티 전체 현황판 접기 (상단 바 클릭으로 다시 열기)")
    closeBtn:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -10, -8)

    local summaryLbl = W.Label(panel, "생존 0/0 · 같은지역 0/0", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    summaryLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -30)
    summaryLbl:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, -30)
    self.summaryLbl = summaryLbl

    -- Column headers (strictly non-overlapping x ranges with 4px gutters)
    local cols = {
        { x = 12,  w = 96, text = "파티원",    align = "LEFT" },
        { x = 112, w = 76, text = "체력/자원", align = "LEFT" },
        { x = 192, w = 94, text = "직업 버프", align = "LEFT" },
        { x = 290, w = 42, text = "도핑",      align = "CENTER" },
        { x = 336, w = 56, text = "위치",      align = "LEFT" },
        { x = 396, w = 30, text = "준비",      align = "CENTER" },
    }
    for i = 1, #cols do
        local c = cols[i]
        local h = W.Label(panel, c.text, "small", T.TEXT.MUTED, { justifyH = c.align, wordWrap = false })
        h:SetPoint("TOPLEFT", panel, "TOPLEFT", c.x, -48)
        h:SetWidth(c.w)
    end

    -- 5 pooled member rows
    self.rows = {}
    for rIdx = 1, MAX_ROWS do
        local y = -64 - (rIdx - 1) * 20
        local nameLbl = W.Label(panel, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
        nameLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, y)
        nameLbl:SetWidth(96)

        local hpLbl = W.Label(panel, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
        hpLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 112, y)
        hpLbl:SetWidth(76)

        local buffLbl = W.Label(panel, "", "small", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
        buffLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 192, y)
        buffLbl:SetWidth(94)

        local dopeLbl = W.Label(panel, "", "small", T.TEXT.MUTED, { justifyH = "CENTER", wordWrap = false })
        dopeLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 290, y)
        dopeLbl:SetWidth(42)

        local zoneLbl = W.Label(panel, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
        zoneLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 336, y)
        zoneLbl:SetWidth(56)

        local rcLbl = W.Label(panel, "-", "small", T.TEXT.MUTED, { justifyH = "CENTER", wordWrap = false })
        rcLbl:SetPoint("TOPLEFT", panel, "TOPLEFT", 396, y)
        rcLbl:SetWidth(30)

        self.rows[rIdx] = {
            name = nameLbl,
            hp = hpLbl,
            buff = buffLbl,
            dope = dopeLbl,
            zone = zoneLbl,
            rc = rcLbl,
        }
    end

    -- Integrated PartyToolsBar Row A: 8 Raid Target Marks + Clear + 1-click Missing Buff Report
    local markTitle = W.Label(panel, "징표", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    markTitle:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -172)
    markTitle:SetWidth(28)

    local marks = (ns.Domain and ns.Domain.PartyStatusModel and ns.Domain.PartyStatusModel.RAID_MARKS) or {}
    self.markBtns = {}
    for mIdx = 1, #marks do
        local m = marks[mIdx]
        local tip = (m.index == 0) and "현재 대상의 징표 해제" or ("현재 대상에 [" .. m.name .. "] 징표 지정")
        local btn = W.MiniButton(panel, m.short, 26, 20, function()
            PartyStatusHud:ApplyTargetMark(m.index, m.name)
        end, tip)
        btn:SetPoint("TOPLEFT", panel, "TOPLEFT", 44 + (mIdx - 1) * 30, -169)
        if btn._label and type(m.color) == "table" then
            btn._label:SetTextColor(m.color[1], m.color[2], m.color[3], 1)
        end
        self.markBtns[mIdx] = btn
    end

    local reportBtn = W.Button(panel, "버프 보고", 104, 20, function()
        PartyStatusHud:ReportMissingBuffs()
    end, true)
    reportBtn:SetPoint("TOPRIGHT", panel, "TOPRIGHT", -12, -169)

    -- Integrated PartyToolsBar Row B: Ready Check / Pull 10s / Share Quests / Reset Instances
    local readyBtn = W.Button(panel, "전투 준비", 98, 22, function()
        PartyStatusHud:TriggerReadyCheck()
    end)
    readyBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -195)

    local pullBtn = W.Button(panel, "풀링 10초", 98, 22, function()
        PartyStatusHud:TriggerPullTimer()
    end)
    pullBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", 116, -195)

    local shareBtn = W.Button(panel, "퀘스트 공유", 98, 22, function()
        PartyStatusHud:TriggerQuestShare()
    end)
    shareBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", 220, -195)

    local resetBtn = W.Button(panel, "인던 리셋", 98, 22, function()
        PartyStatusHud:TriggerResetInstances()
    end)
    resetBtn:SetPoint("TOPLEFT", panel, "TOPLEFT", 324, -195)

    self.actionBtns = {
        report = reportBtn,
        ready = readyBtn,
        pull = pullBtn,
        share = shareBtn,
        reset = resetBtn,
    }

    panel:Hide()
    self.panel = panel
    return panel
end

function PartyStatusHud:Init()
    if self.pill then
        return self.pill
    end
    local pill = W.HudFloating(_G.UIParent, PILL_W, PILL_H, "ForeverSuiteV611PartyStatusPill", T.ELEVATION.L0_HUD)
    pill:SetRibbon({ 0.06, 0.07, 0.10 }, 0.84, 0, 0)
    pill:EnableMouse(true)

    local lbl = W.Label(pill, "파티 현황", "small", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false, outline = "OUTLINE" })
    lbl:SetPoint("LEFT", pill, "LEFT", 6, 0)
    lbl:SetPoint("RIGHT", pill, "RIGHT", -6, 0)
    self.pillLabel = lbl

    if type(pill.SetScript) == "function" then
        pill:SetScript("OnMouseUp", function(_, button)
            if button == "LeftButton" and not (ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()) then
                PartyStatusHud:TogglePanel()
            end
        end)
    end

    ns.UI.HudLayout:Register("partyStatusHud", pill, {
        point = "TOPLEFT",
        relPoint = "TOPLEFT",
        x = 24,
        y = -104,
    }, "파티 전체 현황판")
    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("partyStatusHud", pill, { requireShift = true })
    end

    pill:Hide()
    self.pill = pill
    self:EnsurePanel()
    return pill
end

function PartyStatusHud:ApplyTargetMark(markIndex, markName)
    local ok, reason = ns.Api.GameAdapters.SetTargetRaidMarkSafe(markIndex)
    if ok then
        local txt = (markIndex == 0) and "대상의 징표를 해제했습니다." or ("대상에 [" .. tostring(markName) .. "] 징표를 지정했습니다.")
        ns.Api.SafeAPI.Print(txt)
    elseif reason == "NO_TARGET" then
        ns.Api.SafeAPI.Print("징표를 지정할 대상을 먼저 선택하세요.")
    elseif reason == "NOT_LEADER" then
        ns.Api.SafeAPI.Print("공격대 징표는 공대장 또는 부공대장만 지정할 수 있습니다.")
    else
        ns.Api.SafeAPI.Print("징표 지정 불가 (" .. tostring(reason) .. ")")
    end
    return ok, reason
end

function PartyStatusHud:ReportMissingBuffs()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 파티창 버프 보고를 보낼 수 없습니다.")
        return false, "IN_COMBAT"
    end
    if not ns.Api.GameAdapters.IsInGroupSafe() then
        ns.Api.SafeAPI.Print("파티 또는 공격대에 속해 있을 때만 보고할 수 있습니다.")
        return false, "NOT_IN_GROUP"
    end
    local now = (ns.Api.GameAdapters.GetMonotonicTime and ns.Api.GameAdapters.GetMonotonicTime()) or 0
    if now > 0 and self.lastReportAt > 0 and (now - self.lastReportAt) < REPORT_COOLDOWN_SEC then
        ns.Api.SafeAPI.Print("누락 버프 보고는 15초마다 보낼 수 있습니다.")
        return false, "COOLDOWN"
    end
    self:Refresh()
    local ov = self.lastOverview
    if not (ov and type(ov.reportText) == "string" and ov.reportText ~= "") then
        ns.Api.SafeAPI.Print("현재 확인된 누락 직업 버프·도핑이 없습니다.")
        return false, "ALL_BUFFED"
    end
    local ch = ns.Api.GameAdapters.IsInRaidSafe() and "RAID" or "PARTY"
    local ok, status = ns.Api.GameAdapters.SendChatSafe(ov.reportText, ch)
    if ok then
        self.lastReportAt = now
        return true, "SENT"
    end
    ns.Api.SafeAPI.Print("누락 버프 보고 실패 (" .. tostring(status) .. ")")
    return false, status
end

function PartyStatusHud:TriggerReadyCheck()
    local ok, reason = ns.Api.GameAdapters.DoReadyCheckSafe()
    if ok then
        self:OnReadyCheckStart()
    elseif reason == "NOT_LEADER" then
        ns.Api.SafeAPI.Print("전투 준비 확인은 파티장 또는 부공대장만 실행할 수 있습니다.")
    elseif reason == "IN_COMBAT" then
        ns.Api.SafeAPI.Print("전투 중에는 전투 준비 확인을 실행할 수 없습니다.")
    else
        ns.Api.SafeAPI.Print("전투 준비 확인 불가 (" .. tostring(reason) .. ")")
    end
    return ok, reason
end

function PartyStatusHud:TriggerPullTimer()
    if ns.Features.EncounterTimerHud and type(ns.Features.EncounterTimerHud.HandlePullCommand) == "function" then
        ns.Features.EncounterTimerHud:HandlePullCommand("10")
        return true, "OK"
    end
    return false, "UNAVAILABLE"
end

function PartyStatusHud:TriggerQuestShare()
    local ok, count, reason = ns.Api.GameAdapters.ShareActiveQuestsSafe()
    if ok then
        ns.Api.SafeAPI.Print("공유 가능한 퀘스트 " .. tostring(count) .. "건을 파티원에게 공유했습니다.")
    elseif reason == "NONE_PUSHABLE" then
        ns.Api.SafeAPI.Print("현재 공유 가능한 퀘스트가 없습니다.")
    elseif reason == "IN_COMBAT" then
        ns.Api.SafeAPI.Print("전투 중에는 퀘스트를 공유할 수 없습니다.")
    else
        ns.Api.SafeAPI.Print("퀘스트 공유 불가 (" .. tostring(reason) .. ")")
    end
    return ok, count, reason
end

function PartyStatusHud:TriggerResetInstances()
    local ok, reason = ns.Api.GameAdapters.ResetInstancesSafe()
    if ok then
        ns.Api.SafeAPI.Print("모든 인스턴스 던전을 초기화했습니다.")
    elseif reason == "IN_INSTANCE" then
        ns.Api.SafeAPI.Print("인스턴스 던전 밖으로 나온 뒤 초기화할 수 있습니다.")
    elseif reason == "NOT_LEADER" then
        ns.Api.SafeAPI.Print("던전 초기화는 파티장만 실행할 수 있습니다.")
    elseif reason == "IN_COMBAT" then
        ns.Api.SafeAPI.Print("전투 중에는 던전을 초기화할 수 없습니다.")
    else
        ns.Api.SafeAPI.Print("던전 초기화 불가 (" .. tostring(reason) .. ")")
    end
    return ok, reason
end

function PartyStatusHud:OpenPanel()
    self:Init()
    self.panelOpen = true
    self.reopenAfterCombat = false
    self:Refresh()
    if self.panel then
        self.panel:Show()
    end
    return true
end

function PartyStatusHud:ClosePanel()
    self.panelOpen = false
    self.reopenAfterCombat = false
    if self.panel then
        self.panel:Hide()
    end
    return true
end

function PartyStatusHud:TogglePanel()
    if self.panelOpen and self.panel and self.panel:IsShown() then
        return self:ClosePanel()
    end
    return self:OpenPanel()
end

function PartyStatusHud:Refresh()
    self:Init()
    local unlocked = ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() == true
    if not IsEnabled() then
        self.lastOverview = nil
        if not unlocked then
            self.pill:Hide()
        end
        if self.panel then self.panel:Hide() end
        return nil
    end

    local inGroup = ns.Api.GameAdapters.IsInGroupSafe() == true
    if not inGroup then
        self.lastOverview = nil
        self.readyCheckActive = false
        self.reopenAfterCombat = false
        if unlocked then
            self.pillLabel:SetText("파티 현황 (솔로)")
            self.pill:Show()
        else
            self.pill:Hide()
        end
        if self.panel then self.panel:Hide() end
        return nil
    end

    local members, playerZone = ns.Api.GameAdapters.CollectPartyStatusMembers()
    local ov = ns.Domain.PartyStatusModel.EvaluatePartyOverview(members, playerZone, self.readyCheckActive)
    self.lastOverview = ov

    self.pillLabel:SetText(ov.pillText)
    local pillCol = self.readyCheckActive and T.SEMANTIC.WARN
        or ((ov.missingBuffCount > 0) and T.TEXT.GOLD or T.SEMANTIC.SUCCESS)
    self.pillLabel:SetTextColor(pillCol[1], pillCol[2], pillCol[3], 1)
    self.pill:Show()

    if self.panel and self.panelOpen then
        local zTitle = (type(playerZone) == "string" and playerZone ~= "") and TruncateUtf8(playerZone, 12) or "파티"
        self.titleLbl:SetText("★ 파티 현황 · " .. zTitle .. " (" .. tostring(ov.totalCount) .. "명)")
        if self.readyCheckActive then
            self.readyLbl:SetText("전투준비 " .. tostring(ov.readyCount) .. "/" .. tostring(ov.totalCount))
            self.readyLbl:SetTextColor(T.SEMANTIC.WARN[1], T.SEMANTIC.WARN[2], T.SEMANTIC.WARN[3], 1)
        elseif ns.Api.SafeAPI.InCombat() then
            self.readyLbl:SetText("전투 중 (비밀 보호)")
            self.readyLbl:SetTextColor(T.SEMANTIC.DANGER[1], T.SEMANTIC.DANGER[2], T.SEMANTIC.DANGER[3], 1)
        else
            self.readyLbl:SetText("비전투 · 대기")
            self.readyLbl:SetTextColor(T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3], 1)
        end
        self.summaryLbl:SetText(ov.summaryText)

        for i = 1, MAX_ROWS do
            local r = self.rows[i]
            local row = ov.rows[i]
            if r and row then
                local rolePrefix = (row.roleTag ~= "") and ("[" .. row.roleTag .. "] ") or ""
                r.name:SetText(rolePrefix .. TruncateUtf8(row.name, 6))
                r.name:SetTextColor(row.classColor[1], row.classColor[2], row.classColor[3], 1)

                local hpTxt = (row.hpPct ~= nil) and (tostring(row.hpPct) .. "%") or (row.dead and "사망" or (not row.connected and "오프" or "-"))
                r.hp:SetText(hpTxt .. " / " .. tostring(row.powerTag))
                local hpCol = (row.dead or not row.connected) and T.SEMANTIC.DANGER
                    or ((row.hpPct ~= nil and row.hpPct <= 35) and T.SEMANTIC.DANGER or T.TEXT.PRIMARY)
                r.hp:SetTextColor(hpCol[1], hpCol[2], hpCol[3], 1)

                local bTxt, bCol = FormatBuffSummary(row.buffs)
                r.buff:SetText(bTxt)
                r.buff:SetTextColor(bCol[1], bCol[2], bCol[3], 1)

                r.dope:SetText(row.dopingLabel)
                local dCol = (row.dopingState == "ok") and T.SEMANTIC.SUCCESS
                    or ((row.dopingState == "missing") and T.SEMANTIC.WARN or T.TEXT.MUTED)
                r.dope:SetTextColor(dCol[1], dCol[2], dCol[3], 1)

                r.zone:SetText(TruncateUtf8(row.zone, 5))
                local zCol = (row.sameZone == true) and T.SEMANTIC.SUCCESS
                    or ((row.sameZone == false) and T.SEMANTIC.WARN or T.TEXT.MUTED)
                r.zone:SetTextColor(zCol[1], zCol[2], zCol[3], 1)

                r.rc:SetText(row.readyLabel)
                local rcCol = (row.readyState == "ready") and T.SEMANTIC.SUCCESS
                    or ((row.readyState == "notready") and T.SEMANTIC.DANGER
                    or ((row.readyState == "waiting") and T.SEMANTIC.WARN or T.TEXT.MUTED))
                r.rc:SetTextColor(rcCol[1], rcCol[2], rcCol[3], 1)

                r.name:Show(); r.hp:Show(); r.buff:Show(); r.dope:Show(); r.zone:Show(); r.rc:Show()
            elseif r then
                r.name:Hide(); r.hp:Hide(); r.buff:Hide(); r.dope:Hide(); r.zone:Hide(); r.rc:Hide()
            end
        end
        self.panel:Show()
    elseif self.panel then
        self.panel:Hide()
    end
    return ov
end

function PartyStatusHud:OnReadyCheckStart()
    self.readyCheckActive = true
    if IsEnabled() and ns.Api.GameAdapters.IsInGroupSafe() then
        self:OpenPanel()
    end
end

function PartyStatusHud:OnReadyCheckConfirm()
    if self.readyCheckActive then
        self:Refresh()
    end
end

function PartyStatusHud:OnReadyCheckFinish()
    self.readyCheckActive = false
    self:Refresh()
end

function PartyStatusHud:OnCombatStart()
    local autoCollapse = ns.Api.ProfileStore:Get("social", "partyStatusCombatCollapse") ~= false
    if autoCollapse and self.panelOpen and self.panel and self.panel:IsShown() then
        self.reopenAfterCombat = true
        self.panelOpen = false
        self.panel:Hide()
    end
    self:Refresh()
end

function PartyStatusHud:OnCombatEnd()
    if self.reopenAfterCombat then
        self.reopenAfterCombat = false
        if IsEnabled() and ns.Api.GameAdapters.IsInGroupSafe() then
            self.panelOpen = true
        end
    end
    self:Refresh()
end

function PartyStatusHud:OnGroupRosterUpdate()
    self:Refresh()
end

function PartyStatusHud:OnUnitUpdate(unit)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(unit) then
        return
    end
    if (not IsEnabled()) or not (self.pill and self.pill:IsShown()) then
        return
    end
    if type(unit) ~= "string" or unit == "" then
        return
    end
    if unit == "player" or string.match(unit, "^party%d+$") or string.match(unit, "^raid%d+$") then
        if self._pendingUnitRefresh then
            return
        end
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
            self._pendingUnitRefresh = true
            ns.Api.GameAdapters.RunAfter(0.20, function()
                PartyStatusHud._pendingUnitRefresh = false
                if IsEnabled() and PartyStatusHud.pill and PartyStatusHud.pill:IsShown() then
                    PartyStatusHud:Refresh()
                end
            end)
        else
            self:Refresh()
        end
    end
end

-- A1 ("어디?"): Prints party/raid members' current location, distance, and ETA to target entrance (or player).
function PartyStatusHud:PrintMemberWhereSummary(targetEntrance)
    local ga = ns.Api and ns.Api.GameAdapters
    if not (ga and type(ga.CollectRaidPrepRoster) == "function") then
        return {}
    end
    local members = ga.CollectRaidPrepRoster()
    if type(members) ~= "table" or #members == 0 then
        ns.Api.SafeAPI.Print("현재 파티/공대원이 없습니다.")
        return {}
    end
    local target = targetEntrance
    if type(target) ~= "table" then
        local pPos = type(ga.GetPlayerPosition) == "function" and ga.GetPlayerPosition() or nil
        if type(pPos) == "table" and type(pPos.mapID) == "number" then
            target = { mapID = pPos.mapID, x = pPos.x, y = pPos.y, dungeonName = "내 위치" }
        end
    end
    local wW, wH = nil, nil
    if type(target) == "table" and type(target.mapID) == "number" and type(ga.GetMapWorldSize) == "function" then
        wW, wH = ga.GetMapWorldSize(target.mapID)
    end
    local results = {}
    ns.Api.SafeAPI.Print("★ [어디?] 파티원 위치 · 도착 예상시간 (" .. tostring(target and target.dungeonName or "현재 지역") .. "):")
    for i = 1, #members do
        local m = members[i]
        local pos = (type(ga.GetUnitMapPositionSafe) == "function") and ga.GetUnitMapPositionSafe(m.unit) or { zone = m.zone, online = true }
        local ev = ns.Domain.PartyStatusModel.EvaluateMemberDistanceEta(pos, target, wW, wH, 11.2)
        results[#results + 1] = { name = m.name, eval = ev }
        ns.Api.SafeAPI.Print("  · " .. tostring(m.name) .. ": " .. tostring(ev.label))
    end
    return results
end
