-- Module: Features/SpellRankAuditModule.lua
-- Responsibility: Zero-Taint OOC Action Bar Low-Rank Spell Audit & 1-Click Max-Rank Upgrade Window (/fs ranks).
-- Layer: Features (uses UI/Widgets + Domain/SpellRankModel + Api/SafeAPI/GameAdapters/ProfileStore).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local type = type

local MAX_ROWS = 10

local SpellRankAuditModule = {
    win = nil,
    statusLbl = nil,
    rows = {},
    lastOutdated = {},
    lastIgnored = 0,
}
ns.Features.SpellRankAuditModule = SpellRankAuditModule

local function GetIgnoredMap()
    local st = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("ignoredRankSpells")
    if type(st) ~= "table" then return {} end
    return st
end

function SpellRankAuditModule:ToggleIgnoreSpell(spellName)
    if type(spellName) ~= "string" or spellName == "" then return false end
    local map = {}
    for k, v in pairs(GetIgnoredMap()) do
        if v == true then map[k] = true end
    end
    if map[spellName] then
        map[spellName] = nil
    else
        map[spellName] = true
    end
    if ns.Api.ProfileStore and type(ns.Api.ProfileStore.SetState) == "function" then
        ns.Api.ProfileStore:SetState("ignoredRankSpells", map)
    end
    self:Refresh()
    return true
end

function SpellRankAuditModule:ClearIgnored()
    if ns.Api.ProfileStore and type(ns.Api.ProfileStore.SetState) == "function" then
        ns.Api.ProfileStore:SetState("ignoredRankSpells", {})
    end
    self:Refresh()
    return true
end

function SpellRankAuditModule:Scan()
    local known = ns.Api.GameAdapters.ScanKnownSpellBookSpells()
    local slots = ns.Api.GameAdapters.ScanActionBarSpellSlots()
    local maxMap = ns.Domain.SpellRankModel.BuildMaxRankMap(known)
    local outdated, ignored = ns.Domain.SpellRankModel.AuditActionSlots(slots, maxMap, GetIgnoredMap())
    self.lastOutdated = outdated
    self.lastIgnored = ignored
    return outdated, ignored
end

function SpellRankAuditModule:UpgradeSlot(entry)
    if type(entry) ~= "table" then return false, "INVALID_ARGS" end
    local ok, reason = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(entry.slot, entry.currentSpellID, entry.maxSpellID)
    if ok then
        ns.Api.SafeAPI.Print(
            tostring(entry.name) .. " (" .. tostring(entry.currentRank) .. "→" .. tostring(entry.maxRank) .. "등급) 교체 완료!"
        )
        self:Refresh()
    else
        ns.Api.SafeAPI.Print("주문 등급 교체 실패 (" .. tostring(reason) .. ") - 비전투 상태·빈 커서에서 다시 시도하세요.")
    end
    return ok, reason
end

function SpellRankAuditModule:UpgradeAll()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 단축바 주문을 교체할 수 없습니다.")
        return 0, "IN_COMBAT", {}
    end
    local outdated = self:Scan()
    local upgraded, failed = 0, 0
    local results = {}
    for _, entry in ipairs(outdated) do
        local ok, reason = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(entry.slot, entry.currentSpellID, entry.maxSpellID)
        results[#results + 1] = { slot = entry.slot, name = entry.name, ok = ok, reason = reason }
        if ok then
            upgraded = upgraded + 1
        else
            failed = failed + 1
        end
    end
    if upgraded > 0 or failed > 0 then
        ns.Api.SafeAPI.Print(
            "주문 등급 일괄 교체 완료: 성공 " .. tostring(upgraded) .. "건"
            .. (failed > 0 and (" · 보류/실패 " .. tostring(failed) .. "건") or "")
        )
    else
        ns.Api.SafeAPI.Print("교체할 낮은 등급 주문이 없습니다.")
    end
    self:Refresh()
    return upgraded, (failed > 0 and "PARTIAL" or "OK"), results
end

function SpellRankAuditModule:EnsureUI()
    if self.win then return self.win end
    local win = W.Panel(UIParent, 500, 380, "ForeverSuiteSpellRankAuditWindow")
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    win:SetFrameStrata(T.LAYER and T.LAYER.L3_OVERLAY or "DIALOG")
    win:SetFrameLevel(320)
    W.MakeDraggable(win, "spellRankAudit", { point = "CENTER", relPoint = "CENTER", x = 0, y = 30 })
    if type(_G.UISpecialFrames) == "table" then
        local exists = false
        for _, n in ipairs(_G.UISpecialFrames) do
            if n == "ForeverSuiteSpellRankAuditWindow" then exists = true break end
        end
        if not exists then
            _G.UISpecialFrames[#_G.UISpecialFrames + 1] = "ForeverSuiteSpellRankAuditWindow"
        end
    end

    local title = W.Label(win, "★ 낮은 등급 주문 점검 · 최고 등급 교체", "heading", T.TEXT.GOLD, { justifyH = "LEFT" })
    title:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -14)

    local closeBtn = W.MiniButton(win, "×", 24, 22, function() win:Hide() end)
    closeBtn:SetPoint("TOPRIGHT", win, "TOPRIGHT", -12, -12)

    local statusLbl = W.Label(win, "스캔 준비 중...", "caption", T.TEXT.MUTED, { justifyH = "LEFT" })
    statusLbl:SetPoint("TOPLEFT", title, "BOTTOMLEFT", 0, -4)
    self.statusLbl = statusLbl

    local upgradeAllBtn = W.Button(win, "전체 일괄 교체", 118, 24, function()
        SpellRankAuditModule:UpgradeAll()
    end, { primary = true })
    upgradeAllBtn:SetPoint("TOPLEFT", statusLbl, "BOTTOMLEFT", 0, -8)

    local rescanBtn = W.Button(win, "다시 스캔", 84, 24, function()
        SpellRankAuditModule:Refresh()
    end)
    rescanBtn:SetPoint("LEFT", upgradeAllBtn, "RIGHT", 6, 0)

    local resetIgnBtn = W.Button(win, "제외 초기화", 88, 24, function()
        SpellRankAuditModule:ClearIgnored()
    end)
    resetIgnBtn:SetPoint("LEFT", rescanBtn, "RIGHT", 6, 0)

    self.rows = {}
    for i = 1, MAX_ROWS do
        local row = W.Panel(win, 468, 26)
        row:SetPoint("TOPLEFT", upgradeAllBtn, "BOTTOMLEFT", 0, -10 - (i - 1) * 28)
        local txt = W.Label(row, "", "body", T.TEXT.PRIMARY, { justifyH = "LEFT" })
        txt:SetPoint("LEFT", row, "LEFT", 8, 0)
        txt:SetWidth(330)
        local upBtn = W.MiniButton(row, "교체", 48, 20, function()
            if row._entry then SpellRankAuditModule:UpgradeSlot(row._entry) end
        end)
        upBtn:SetPoint("RIGHT", row, "RIGHT", -56, 0)
        local ignBtn = W.MiniButton(row, "제외", 46, 20, function()
            if row._entry then SpellRankAuditModule:ToggleIgnoreSpell(row._entry.familyKey or row._entry.name) end
        end)
        ignBtn:SetPoint("RIGHT", row, "RIGHT", -6, 0)
        row._txt = txt
        row._upBtn = upBtn
        row._ignBtn = ignBtn
        row:Hide()
        self.rows[i] = row
    end

    win:Hide()
    self.win = win
    return win
end

function SpellRankAuditModule:Refresh()
    local outdated, ignored = self:Scan()
    if not self.win then return outdated, ignored end
    if #outdated == 0 then
        self.statusLbl:SetText("모든 단축바 주문이 최신 등급입니다! (제외된 주문: " .. tostring(ignored) .. "건)")
    else
        self.statusLbl:SetText("구형 등급 주문 " .. tostring(#outdated) .. "건 감지 (제외: " .. tostring(ignored) .. "건) · 비전투 시 원클릭 교체")
    end
    for i = 1, MAX_ROWS do
        local row = self.rows[i]
        local e = outdated[i]
        if e then
            row._entry = e
            local slotLbl = ns.Domain.SpellRankModel.FormatSlotLabel(e.slot)
            row._txt:SetText(slotLbl .. " · " .. tostring(e.name) .. " (" .. tostring(e.currentRank) .. "→" .. tostring(e.maxRank) .. "등급)")
            row:Show()
        else
            row._entry = nil
            row:Hide()
        end
    end
    return outdated, ignored
end

function SpellRankAuditModule:Toggle()
    local win = self:EnsureUI()
    if win:IsShown() then
        win:Hide()
        return false
    end
    self:Refresh()
    win:Show()
    return true
end

function SpellRankAuditModule:HandleCommand(arg)
    local sub = tostring(arg or "")
    if sub == "all" or sub == "upgrade" then
        self:UpgradeAll()
    elseif sub == "reset" then
        self:ClearIgnored()
        ns.Api.SafeAPI.Print("낮은 등급 주문 제외 목록을 초기화했습니다.")
    else
        self:Toggle()
    end
end
