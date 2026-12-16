-- Module: Features/RaidPrepHud.lua
-- Responsibility: S1 OOC Raid/Party Prep & Doping Checker HUD (10/20/40-man flasks incl. Natural Flask,
--                 food, active class buffs, Soulstone count, READY_CHECK opt-in popup, 1-click throttled report).
-- Layer: Features (uses UI/Widgets + Domain/RaidPrepModel + Api/GameAdapters; zero raw CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI and ns.UI.Widgets
local T = ns.UI and ns.UI.Tokens
local tostring = tostring
local type = type

local REPORT_COOLDOWN_SEC = 5

local RaidPrepHud = {
    frame = nil,
    summaryLbl = nil,
    detailLbl = nil,
    lastSummary = nil,
    lastIsRaid = false,
    lastReportAt = -999,
    visible = false,
}
ns.Features.RaidPrepHud = RaidPrepHud

local function GetNow()
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function" then
        local t = ns.Api.GameAdapters.GetMonotonicTime()
        if type(t) == "number" and t == t then return t end
    end
    return 0
end

function RaidPrepHud:EnsureFrame()
    if self.frame then return self.frame end
    W = ns.UI and ns.UI.Widgets
    T = ns.UI and ns.UI.Tokens
    if not (W and T and type(W.HudGlass) == "function") then
        return nil
    end
    local f = W.HudGlass(_G.UIParent, 340, 126, "ForeverSuiteRaidPrepHud", T.ELEVATION.L2_MODAL, {
        bg = { 0.055, 0.052, 0.068, 0.94 },
        border = T.BORDER.GOLD_SOFT,
    })
    f:SetPoint("TOP", _G.UIParent, "TOP", 0, -110)
    if type(W.MakeDraggable) == "function" then
        W.MakeDraggable(f, "raidPrepHud", nil)
    end

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -8)
    title:SetText("★ 공대 도핑·버프 일괄 점검 (OOC)")
    title:SetTextColor(0.98, 0.86, 0.44, 1)

    local closeBtn = W.MiniButton(f, "X", 22, 18, function()
        RaidPrepHud:Hide()
    end, "닫기")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, -6)

    local summaryLbl = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    summaryLbl:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -30)
    summaryLbl:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -30)
    summaryLbl:SetJustifyH("LEFT")
    summaryLbl:SetText("대기 중...")

    local detailLbl = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    detailLbl:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -52)
    detailLbl:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -52)
    detailLbl:SetJustifyH("LEFT")
    detailLbl:SetText("")

    local scanBtn = W.MiniButton(f, "재스캔", 64, 22, function()
        RaidPrepHud:ScanNow(true)
    end, "공대원 영약·음식·버프 다시 스캔")
    scanBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 10, 8)

    local reportBtn = W.MiniButton(f, "공대 요약 전송", 112, 22, function()
        RaidPrepHud:BroadcastReport()
    end, "누락 도핑/버프를 공대(/ra) 또는 파티(/p) 채팅으로 요약 전송")
    reportBtn:SetPoint("LEFT", scanBtn, "RIGHT", 6, 0)

    f:Hide()
    self.frame = f
    self.summaryLbl = summaryLbl
    self.detailLbl = detailLbl
    return f
end

function RaidPrepHud:ScanNow(showHud)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        local s = ns.Domain.RaidPrepModel.EvaluateRaidPrep({}, { inCombat = true })
        self.lastSummary = s
        if showHud then
            ns.Api.SafeAPI.Print("전투 중에는 도핑 일괄 점검을 실행할 수 없습니다 (OOC 전용).")
        end
        return s
    end
    local roster, isRaid = {}, false
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.CollectRaidPrepRoster) == "function" then
        roster, isRaid = ns.Api.GameAdapters.CollectRaidPrepRoster()
    end
    local summary = ns.Domain.RaidPrepModel.EvaluateRaidPrep(roster, { inCombat = false })
    self.lastSummary = summary
    self.lastIsRaid = isRaid == true

    if showHud then
        local f = self:EnsureFrame()
        if f then
            local headline = "인원 " .. tostring(summary.totalChecked)
                .. "명 · 영약 " .. tostring(summary.flaskOk) .. "/" .. tostring(summary.readableCount)
                .. " · 음식 " .. tostring(summary.foodOk) .. "/" .. tostring(summary.readableCount)
            if summary.hasWarlock then
                headline = headline .. " · 영혼석 " .. tostring(summary.soulstoneCount)
            end
            if (summary.unknownCount or 0) > 0 then
                headline = headline .. " (미확인 " .. tostring(summary.unknownCount) .. ")"
            end
            if self.summaryLbl then self.summaryLbl:SetText(headline) end
            if self.detailLbl then
                self.detailLbl:SetText(ns.Domain.RaidPrepModel.FormatMissingPrepReport(summary, 180))
            end
            f:Show()
            self.visible = true
        end
    end
    return summary
end

function RaidPrepHud:BroadcastReport()
    local now = GetNow()
    if (now - self.lastReportAt) < REPORT_COOLDOWN_SEC then
        ns.Api.SafeAPI.Print("도핑 리포트 재전송 대기 중 (" .. tostring(REPORT_COOLDOWN_SEC) .. "초 쿨다운).")
        return false, "COOLDOWN"
    end
    local summary = self:ScanNow(false)
    if not summary or summary.status == "IN_COMBAT" or summary.status == "EMPTY" then
        return false, summary and summary.status or "EMPTY"
    end
    local msg = ns.Domain.RaidPrepModel.FormatMissingPrepReport(summary, 240)
    self.lastReportAt = now
    local chan = self.lastIsRaid and "RAID" or "PARTY"
    if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.SendChatSafe) == "function"
        and (summary.totalChecked or 0) > 1
    then
        ns.Api.GameAdapters.SendChatSafe(msg, chan)
    else
        ns.Api.SafeAPI.Print(msg)
    end
    return true, msg
end

function RaidPrepHud:OnReadyCheck()
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat() then
        return false
    end
    if ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("social", "prepAutoOnReadyCheck") == true then
        self:ScanNow(true)
        return true
    end
    return false
end

function RaidPrepHud:Hide()
    if self.frame then self.frame:Hide() end
    self.visible = false
end

function RaidPrepHud:Toggle()
    if self.visible then
        self:Hide()
    else
        self:ScanNow(true)
    end
end

function RaidPrepHud:HandleCommand(rest)
    local sub = string.lower((rest or ""):match("^(%S+)") or "")
    if sub == "report" or sub == "send" then
        return self:BroadcastReport()
    elseif sub == "hide" or sub == "close" then
        self:Hide()
        return true
    elseif sub == "scan" or sub == "check" then
        local s = self:ScanNow(true)
        ns.Api.SafeAPI.Print(ns.Domain.RaidPrepModel.FormatMissingPrepReport(s, 240))
        return true
    end
    self:Toggle()
    return true
end
