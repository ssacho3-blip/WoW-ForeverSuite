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
    lastTrainingSummary = nil,
    pendingSlots = {},
    slotStates = {},
    _pendingSeq = 0,
    abortedByCombat = false,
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
    return outdated, ignored, known
end

function SpellRankAuditModule:RegisterPendingVerify(entry)
    if type(entry) ~= "table" or type(entry.slot) ~= "number" then return nil end
    local slot = entry.slot
    self._pendingSeq = (self._pendingSeq or 0) + 1
    local token = self._pendingSeq
    self.pendingSlots[slot] = {
        slot = slot,
        token = token,
        name = entry.name,
        currentRank = entry.currentRank,
        maxRank = entry.maxRank,
        targetSpellID = entry.maxSpellID,
        status = "PENDING",
    }
    self.slotStates[slot] = "PENDING"
    if ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
        ns.Api.GameAdapters.RunAfter(1.0, function()
            return SpellRankAuditModule:CheckPendingTimeout(slot, token)
        end)
    end
    return token
end

function SpellRankAuditModule:OnActionBarSlotChanged(slot)
    if ns.Api.SafeAPI.IsSecret(slot) or type(slot) ~= "number" then return false end
    local pend = self.pendingSlots[slot]
    if not pend then return false end
    local liveID = ns.Api.GameAdapters.GetActionSlotSpellID(slot)
    if liveID == pend.targetSpellID then
        self.pendingSlots[slot] = nil
        self.slotStates[slot] = "VERIFIED"
        ns.Api.SafeAPI.Print(
            tostring(pend.name) .. " (" .. tostring(pend.currentRank) .. "→" .. tostring(pend.maxRank) .. "등급) 서버 반영 확인 완료!"
        )
        if self.win and self.win:IsShown() then
            self:Refresh()
        end
        return true, "VERIFIED"
    end
    return false, "PENDING"
end

function SpellRankAuditModule:CheckPendingTimeout(slot, expectedToken)
    local pend = self.pendingSlots[slot]
    if not pend then return nil end
    if expectedToken ~= nil and pend.token ~= expectedToken then
        return "STALE_TOKEN"
    end
    local liveID = ns.Api.GameAdapters.GetActionSlotSpellID(slot)
    if liveID == pend.targetSpellID then
        self.pendingSlots[slot] = nil
        self.slotStates[slot] = "VERIFIED"
        if self.win and self.win:IsShown() then self:Refresh() end
        return "VERIFIED"
    end
    self.pendingSlots[slot] = nil
    self.slotStates[slot] = "VERIFY_TIMEOUT"
    ns.Api.SafeAPI.Print(
        tostring(pend.name) .. " 서버 반영 확인 시간 초과 - /fs ranks에서 상태를 다시 확인해 주세요."
    )
    if self.win and self.win:IsShown() then self:Refresh() end
    return "VERIFY_TIMEOUT"
end

function SpellRankAuditModule:ClearPendingSlot(slot)
    if type(slot) == "number" then
        self.pendingSlots[slot] = nil
    end
end

function SpellRankAuditModule:OnCombatStart()
    self.abortedByCombat = true
    if self.win and type(self.win.IsShown) == "function" and self.win:IsShown() then
        self.win:Hide()
    end
    local hadPending = false
    for slot in pairs(self.pendingSlots) do
        self.pendingSlots[slot] = nil
        self.slotStates[slot] = "COMBAT_ABORTED"
        hadPending = true
    end
    -- Do NOT call ClearCursor() here: PlaceAction already cleared our cursor immediately after placing,
    -- so clearing here would wrongly cancel an item/spell the player picked up afterwards.
    return hadPending
end

function SpellRankAuditModule:ComputeTrainingCostSummary(knownOverride)
    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Atlas")
    end
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.training_prices
    if type(pack) ~= "table" or type(pack.entries) ~= "table" or #pack.entries == 0 then
        self.lastTrainingSummary = nil
        return nil
    end
    local cls = ns.Api.GameAdapters.GetPlayerClass()
    local lv = ns.Api.GameAdapters.GetPlayerLevel()
    local knownList = (type(knownOverride) == "table") and knownOverride or ns.Api.GameAdapters.ScanKnownSpellBookSpells()
    local knownSet = {}
    for _, sp in ipairs(knownList or {}) do
        if type(sp.spellID) == "number" and sp.spellID > 0 then
            knownSet[sp.spellID] = true
        end
    end
    local summary = ns.Domain.SpellRankModel.SummarizeTrainingCosts(pack.entries, cls, lv, knownSet)
    self.lastTrainingSummary = summary
    return summary
end

function SpellRankAuditModule:OnPlayerLevelUp(newLevel)
    local lv = (type(newLevel) == "number" and newLevel > 0) and newLevel or ns.Api.GameAdapters.GetPlayerLevel()
    if type(lv) ~= "number" or lv < 1 then return nil end
    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Atlas")
    end
    local pack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.training_prices
    if type(pack) ~= "table" or type(pack.entries) ~= "table" or #pack.entries == 0 then
        if ns.Api.SafeAPI.InCombat() then
            self._pendingLevelUp = lv
        end
        return nil
    end
    self._pendingLevelUp = nil
    local cls = ns.Api.GameAdapters.GetPlayerClass()
    local knownList = ns.Api.GameAdapters.ScanKnownSpellBookSpells()
    local knownSet = {}
    for _, sp in ipairs(knownList or {}) do
        if type(sp.spellID) == "number" and sp.spellID > 0 then
            knownSet[sp.spellID] = true
        end
    end
    local unlockInfo = ns.Domain.SpellRankModel.GetNewlyUnlockedAtLevel(pack.entries, cls, lv, knownSet)
    self.lastLevelUpUnlock = unlockInfo
    if type(unlockInfo) == "table" and unlockInfo.count > 0 then
        local msg = ns.Domain.SpellRankModel.FormatLevelUpMessage(unlockInfo, function(spellID)
            if ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetSpellNameSafe) == "function" then
                return ns.Api.GameAdapters.GetSpellNameSafe(spellID)
            end
            return nil
        end)
        if msg then
            ns.Api.SafeAPI.Print(msg)
        end
    end
    return unlockInfo
end

function SpellRankAuditModule:FlushPendingLevelUp()
    if type(self._pendingLevelUp) == "number" and self._pendingLevelUp > 0 and not ns.Api.SafeAPI.InCombat() then
        local lv = self._pendingLevelUp
        self._pendingLevelUp = nil
        return self:OnPlayerLevelUp(lv)
    end
    return nil
end

function SpellRankAuditModule:UpgradeSlot(entry)
    if type(entry) ~= "table" then return false, "INVALID_ARGS" end
    self.abortedByCombat = false
    -- Invalidate any stale pending timer for this slot before starting a fresh attempt
    self:ClearPendingSlot(entry.slot)
    local ok, reason = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(entry.slot, entry.currentSpellID, entry.maxSpellID)
    if ok and reason == "PENDING_VERIFY" then
        self:RegisterPendingVerify(entry)
        ns.Api.SafeAPI.Print(
            tostring(entry.name) .. " 교체 요청 전송 (서버 반영 확인 대기 중...)"
        )
    elseif ok then
        self:ClearPendingSlot(entry.slot)
        self.slotStates[entry.slot] = "VERIFIED"
        ns.Api.SafeAPI.Print(
            tostring(entry.name) .. " (" .. tostring(entry.currentRank) .. "→" .. tostring(entry.maxRank) .. "등급) 교체 완료!"
        )
        self:Refresh()
    else
        self:ClearPendingSlot(entry.slot)
        self.slotStates[entry.slot] = "FAILED"
        ns.Api.SafeAPI.Print("주문 등급 교체 실패 (" .. tostring(reason) .. ") - 비전투 상태·빈 커서에서 다시 시도하세요.")
    end
    return ok, reason
end

function SpellRankAuditModule:UpgradeAll()
    if ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.Print("전투 중에는 단축바 주문을 교체할 수 없습니다.")
        return 0, "IN_COMBAT", {}, 0
    end
    self.abortedByCombat = false
    local outdated = self:Scan()
    local upgraded, pending, failed = 0, 0, 0
    local results = {}
    local combatStopped = false
    for _, entry in ipairs(outdated) do
        if combatStopped or self.abortedByCombat or ns.Api.SafeAPI.InCombat() then
            combatStopped = true
            self:ClearPendingSlot(entry.slot)
            failed = failed + 1
            self.slotStates[entry.slot] = "COMBAT_ABORTED"
            results[#results + 1] = { slot = entry.slot, name = entry.name, ok = false, reason = "IN_COMBAT" }
        else
            self:ClearPendingSlot(entry.slot)
            local ok, reason = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(entry.slot, entry.currentSpellID, entry.maxSpellID)
            results[#results + 1] = { slot = entry.slot, name = entry.name, ok = ok, reason = reason }
            if ok and reason == "PENDING_VERIFY" then
                pending = pending + 1
                self:RegisterPendingVerify(entry)
            elseif ok then
                upgraded = upgraded + 1
                self.slotStates[entry.slot] = "VERIFIED"
            else
                failed = failed + 1
                self.slotStates[entry.slot] = "FAILED"
            end
        end
    end
    local batchStatus = ns.Domain.SpellRankModel.ClassifyUpgradeBatchStatus(upgraded, pending, failed, #outdated)
    if batchStatus == "NOOP" then
        ns.Api.SafeAPI.Print("교체할 낮은 등급 주문이 없습니다.")
    else
        ns.Api.SafeAPI.Print(
            "주문 등급 일괄 교체: 완료 " .. tostring(upgraded) .. "건"
            .. (pending > 0 and (" · 확인대기 " .. tostring(pending) .. "건") or "")
            .. (failed > 0 and (" · 보류/실패 " .. tostring(failed) .. "건") or "")
        )
    end
    self:Refresh()
    return upgraded, batchStatus, results, pending
end

function SpellRankAuditModule:EnsureUI()
    if self.win then return self.win end
    local win = W.Window("ForeverSuiteSpellRankAuditWindow", 500, 396, "★ 낮은 등급 주문 점검 · 최고 등급 교체")
    win:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
    win:SetFrameStrata((T.ELEVATION and T.ELEVATION.L3_OVERLAY) or "DIALOG")
    win:SetFrameLevel(320)
    W.MakeDraggable(win, "spellRankAudit", { point = "CENTER", relPoint = "CENTER", x = 0, y = 30 })

    local statusLbl = W.Label(win, "스캔 준비 중...", "caption", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    statusLbl:SetPoint("TOPLEFT", win, "TOPLEFT", 16, -48)
    statusLbl:SetPoint("TOPRIGHT", win, "TOPRIGHT", -16, -48)
    self.statusLbl = statusLbl

    local upgradeAllBtn = W.Button(win, "전체 일괄 교체", 118, 24, function()
        SpellRankAuditModule:UpgradeAll()
    end, true)
    upgradeAllBtn:SetPoint("TOPLEFT", statusLbl, "BOTTOMLEFT", 0, -8)

    local rescanBtn = W.Button(win, "다시 스캔", 84, 24, function()
        SpellRankAuditModule:Refresh()
    end)
    rescanBtn:SetPoint("LEFT", upgradeAllBtn, "RIGHT", 6, 0)

    local resetIgnBtn = W.Button(win, "제외 초기화", 88, 24, function()
        SpellRankAuditModule:ClearIgnored()
    end)
    resetIgnBtn:SetPoint("LEFT", rescanBtn, "RIGHT", 6, 0)

    local listWrap = W.Card(win, 468, 286)
    listWrap:SetPoint("TOPLEFT", upgradeAllBtn, "BOTTOMLEFT", 0, -10)
    listWrap:SetPoint("BOTTOMRIGHT", win, "BOTTOMRIGHT", -16, 14)
    if type(listWrap.EnableMouseWheel) == "function" then
        listWrap:EnableMouseWheel(true)
        listWrap:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            SpellRankAuditModule.scrollOffset = (SpellRankAuditModule.scrollOffset or 0) + (delta > 0 and -2 or 2)
            SpellRankAuditModule:RenderRows()
        end)
    end

    self.rows = {}
    self.scrollOffset = 0
    self._lastOutdated = {}
    for i = 1, MAX_ROWS do
        local row = W.Card(listWrap, 452, 26)
        row:SetPoint("TOPLEFT", listWrap, "TOPLEFT", 0, -((i - 1) * 28))
        row:SetPoint("TOPRIGHT", listWrap, "TOPRIGHT", -14, -((i - 1) * 28))
        local txt = W.Label(row, "", "body", T.TEXT.PRIMARY, { justifyH = "LEFT", wordWrap = false })
        txt:SetPoint("LEFT", row, "LEFT", 8, 0)
        txt:SetPoint("RIGHT", row, "RIGHT", -112, 0)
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

    local sb = W.ScrollBar(listWrap, 276, function(newOff)
        SpellRankAuditModule.scrollOffset = newOff
        SpellRankAuditModule:RenderRows()
    end)
    sb:SetPoint("TOPRIGHT", listWrap, "TOPRIGHT", -2, 0)
    sb:SetPoint("BOTTOMRIGHT", listWrap, "BOTTOMRIGHT", -2, 0)
    self.scrollBar = sb

    win:Hide()
    self.win = win
    return win
end

function SpellRankAuditModule:RenderRows()
    if not self.win or type(self.rows) ~= "table" then return end
    local outdated = self._lastOutdated or {}
    local maxOff = (#outdated > MAX_ROWS) and (#outdated - MAX_ROWS) or 0
    local off = self.scrollOffset or 0
    if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
    self.scrollOffset = off
    for i = 1, MAX_ROWS do
        local row = self.rows[i]
        local e = outdated[off + i]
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
    if self.scrollBar then
        self.scrollBar:SetMetrics(off, MAX_ROWS, #outdated)
    end
end

function SpellRankAuditModule:Refresh()
    local outdated, ignored, known = self:Scan()
    self._lastOutdated = outdated or {}
    if not self.win then return outdated, ignored end
    local trainSum = self:ComputeTrainingCostSummary(known)
    local trainNote = ""
    if type(trainSum) == "table" and trainSum.unlearnedCount > 0 and type(trainSum.totalFormatted) == "string" then
        trainNote = " · 미습득 예상 " .. tostring(trainSum.unlearnedCount) .. "건 (약 " .. trainSum.totalFormatted .. ")"
    end
    if #outdated == 0 then
        self.statusLbl:SetText("모든 단축바 주문이 최신 등급입니다! (제외: " .. tostring(ignored) .. "건)" .. trainNote)
    else
        self.statusLbl:SetText("구형 등급 주문 " .. tostring(#outdated) .. "건 (제외: " .. tostring(ignored) .. "건)" .. trainNote)
    end
    self:RenderRows()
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
