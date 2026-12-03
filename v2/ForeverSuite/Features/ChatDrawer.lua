-- Module: Features/ChatDrawer.lua
-- Responsibility: Non-invasive L3_OVERLAY 3-tab on-demand chat drawer (/fs chat):
--                 (1) Whisper threads + honest delivery status + reply draft,
--                 (2) Persistent channel log keyword search + range copy,
--                 (3) Soft Quarantine spam review + 1-click restore.
--                 Auto-hides on COMBAT (AC-6) and handles ESC via own OnKeyDown (zero UISpecialFrames write).
-- Layer: Features (uses UI/Widgets + UI/Tokens + Domain/ChatArchiveModel + Domain/ChatFilterModel).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local CAM = ns.Domain.ChatArchiveModel
local type = type
local pcall = pcall
local tostring = tostring
local math_min = math.min
local table_concat = table.concat

local MAX_VISIBLE_ROWS = 10

local ChatDrawer = {
    frame = nil,
    activeTab = "whisper",
    selectedThread = nil,
    searchQuery = "",
    tabBtns = {},
    rows = {},
    listOffset = 0,
    leftScrollBar = nil,
    detailLbl = nil,
    searchBox = nil,
    replyBtn = nil,
    copyRangeBtn = nil,
    restoreBtn = nil,
    selectedQuarantineId = nil,
}
ns.Features.ChatDrawer = ChatDrawer

local STATUS_LABELS = {
    PENDING = "[대기]",
    DELIVERED = "[전달됨]",
    FAILED = "[실패]",
}

local function FormatClock(ts)
    if type(ts) ~= "number" or ts <= 0 then
        return "--:--"
    end
    if type(_G.date) == "function" then
        local ok, s = pcall(_G.date, "%H:%M", ts)
        if ok and type(s) == "string" then
            return s
        end
    end
    return tostring(ts)
end

function ChatDrawer:EnsureFrame()
    if self.frame then
        return self.frame
    end
    local f = W.PopupCard(_G.UIParent, 620, 410, "ForeverSuiteChatDrawer", T.ELEVATION.L3_OVERLAY)
    f:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 10)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(selfFrame) selfFrame:StartMoving() end)
    f:SetScript("OnDragStop", function(selfFrame) selfFrame:StopMovingOrSizing() end)
    f:HookScript("OnShow", function(selfFrame)
        if not ns.Api.SafeAPI.InCombat() then
            if type(selfFrame.SetPropagateKeyboardInput) == "function" then
                pcall(selfFrame.SetPropagateKeyboardInput, selfFrame, true)
            end
            if type(selfFrame.EnableKeyboard) == "function" then
                pcall(selfFrame.EnableKeyboard, selfFrame, true)
            end
        end
    end)
    f:HookScript("OnHide", function(selfFrame)
        if type(selfFrame.EnableKeyboard) == "function" then pcall(selfFrame.EnableKeyboard, selfFrame, false) end
        if selfFrame._fsSurfaceRim and type(selfFrame._fsSurfaceRim.Hide) == "function" then
            pcall(selfFrame._fsSurfaceRim.Hide, selfFrame._fsSurfaceRim)
        end
    end)
    f:SetScript("OnKeyDown", function(selfFrame, key)
        local inCombat = ns.Api.SafeAPI.InCombat()
        if key == "ESCAPE" then
            if (not inCombat) and type(selfFrame.SetPropagateKeyboardInput) == "function" then
                pcall(selfFrame.SetPropagateKeyboardInput, selfFrame, false)
            end
            selfFrame:Hide()
        elseif (not inCombat) and type(selfFrame.SetPropagateKeyboardInput) == "function" then
            pcall(selfFrame.SetPropagateKeyboardInput, selfFrame, true)
        end
    end)

    local title = W.Label(f, "ForeverSuite 통합 채팅 서랍 (/fs chat)", "title", T.TEXT.GOLD, { outline = "OUTLINE" })
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -12)

    local closeBtn = W.MiniButton(f, "×", 24, 20, function()
        f:Hide()
    end, "닫기 (ESC)")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -10)

    local tabs = {
        { id = "whisper", label = "귓속말" },
        { id = "log", label = "영구 로그" },
        { id = "spam", label = "스팸 격리" },
    }
    local tx = 14
    for i = 1, #tabs do
        local tabSpec = tabs[i]
        local b = W.MiniButton(f, tabSpec.label, 88, 22, function()
            ChatDrawer:Open(tabSpec.id)
        end, tabSpec.label .. " 탭 보기")
        b:SetPoint("TOPLEFT", f, "TOPLEFT", tx, -38)
        self.tabBtns[tabSpec.id] = b
        tx = tx + 94
    end

    local searchBox = W.SearchBox(f, 210, "로그 검색...", function(txt)
        ChatDrawer.searchQuery = type(txt) == "string" and txt or ""
        if ChatDrawer.activeTab == "log" then
            ChatDrawer:Refresh()
        end
    end)
    searchBox:SetPoint("TOPRIGHT", f, "TOPRIGHT", -14, -38)
    self.searchBox = searchBox

    local leftPane = W.Card(f, 220, 294, nil, T.ELEVATION.L3_OVERLAY)
    leftPane:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -68)
    if type(leftPane.EnableMouseWheel) == "function" then
        leftPane:EnableMouseWheel(true)
        leftPane:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            ChatDrawer.listOffset = (ChatDrawer.listOffset or 0) + (delta > 0 and -2 or 2)
            ChatDrawer:Refresh()
        end)
    end

    local rightPane = W.Card(f, 364, 294, nil, T.ELEVATION.L3_OVERLAY)
    rightPane:SetPoint("TOPLEFT", leftPane, "TOPRIGHT", 8, 0)

    for i = 1, MAX_VISIBLE_ROWS do
        local idx = i
        local r = W.ListRow(leftPane, 26, function()
            ChatDrawer:OnRowClicked((ChatDrawer.listOffset or 0) + idx)
        end)
        r:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 6, -6 - (i - 1) * 28)
        r:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -16, -6 - (i - 1) * 28)
        r:Hide()
        self.rows[i] = r
    end
    local lsb = W.ScrollBar(leftPane, 282, function(newOff)
        ChatDrawer.listOffset = newOff
        ChatDrawer:Refresh()
    end)
    lsb:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -3, -6)
    lsb:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", -3, 6)
    self.leftScrollBar = lsb

    local detail = W.ScrollText(rightPane, 348, 278, { lineHeight = 16, plain = true })
    detail:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 8, -8)
    detail:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -8, 8)
    self.detailLbl = detail

    local replyBtn = W.MiniButton(f, "답장 열기", 86, 22, function()
        if ChatDrawer.selectedThread then
            ns.Api.GameAdapters.OpenWhisperDraftSafe(ChatDrawer.selectedThread, "")
        end
    end, "선택한 귓속말 상대에게 입력창 열기")
    replyBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -14, 14)
    self.replyBtn = replyBtn

    local copyBtn = W.MiniButton(f, "내용 복사", 86, 22, function()
        local txt = ChatDrawer._lastDetailText or ""
        if txt ~= "" and ns.Features.ChatCopyModal then
            ns.Features.ChatCopyModal:ShowText("서랍 내용 복사 (Ctrl+C)", txt)
        end
    end, "현재 표시된 내용을 복사 창으로 열기")
    copyBtn:SetPoint("RIGHT", replyBtn, "LEFT", -8, 0)
    self.copyRangeBtn = copyBtn

    local restoreBtn = W.MiniButton(f, "스팸 복구", 86, 22, function()
        if ChatDrawer.selectedQuarantineId and ns.Features.ChatToolsModule then
            ns.Features.ChatToolsModule:RestoreQuarantinedMessage(ChatDrawer.selectedQuarantineId)
            ChatDrawer.selectedQuarantineId = nil
            ChatDrawer:Refresh()
        end
    end, "격리된 메시지를 복구하고 발신자를 신뢰 목록에 추가")
    restoreBtn:SetPoint("RIGHT", copyBtn, "LEFT", -8, 0)
    restoreBtn:Hide()
    self.restoreBtn = restoreBtn

    f:Hide()
    self.frame = f
    return f
end

function ChatDrawer:OnRowClicked(idx)
    local rowData = self._rowData and self._rowData[idx]
    if not rowData then
        return
    end
    if self.activeTab == "whisper" then
        self.selectedThread = rowData.key
        local mod = ns.Features.ChatToolsModule
        if mod and mod.archive then
            CAM.MarkThreadRead(mod.archive, rowData.key)
            mod:UpdateQuickBarBadges()
        end
        self:Refresh()
    elseif self.activeTab == "spam" then
        self.selectedQuarantineId = rowData.id
        self:Refresh()
    elseif self.activeTab == "log" then
        self._lastDetailText = rowData.fullText
        if self.detailLbl then
            self.detailLbl:SetText(rowData.fullText)
        end
    end
end

function ChatDrawer:_renderWhisperTab(mod)
    local arc = mod and mod.archive
    local list = {}
    if arc and type(arc.threadOrder) == "table" then
        for i = #arc.threadOrder, 1, -1 do
            local key = arc.threadOrder[i]
            local th = arc.threads[key]
            if th then
                list[#list + 1] = { key = key, thread = th }
            end
        end
    end
    self._rowData = list
    if (not self.selectedThread) and list[1] then
        self.selectedThread = list[1].key
    end
    local maxOff = (#list > MAX_VISIBLE_ROWS) and (#list - MAX_VISIBLE_ROWS) or 0
    local off = self.listOffset or 0
    if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
    self.listOffset = off
    for i = 1, MAX_VISIBLE_ROWS do
        local row = self.rows[i]
        local item = list[off + i]
        if item then
            local badge = (item.thread.unread and item.thread.unread > 0) and ("(" .. tostring(item.thread.unread) .. ")") or ""
            row._left:SetText(tostring(item.thread.displayName or item.key))
            row._right:SetText(badge ~= "" and badge or FormatClock(item.thread.lastTs))
            row:Show()
        else
            row:Hide()
        end
    end
    if self.leftScrollBar then
        self.leftScrollBar:SetMetrics(off, MAX_VISIBLE_ROWS, #list)
    end

    local th = arc and self.selectedThread and arc.threads[self.selectedThread] or nil
    local lines = {}
    if th and th.messages then
        local startIdx = (#th.messages > 12) and (#th.messages - 11) or 1
        for i = startIdx, #th.messages do
            local m = th.messages[i]
            local st = (m.dir == "OUT" and m.status and STATUS_LABELS[m.status]) and (" " .. STATUS_LABELS[m.status]) or ""
            lines[#lines + 1] = "[" .. FormatClock(m.timestamp) .. "] " .. tostring(m.sender) .. ": " .. tostring(m.text) .. st
        end
    else
        lines[1] = "기록된 귓속말 스레드가 없습니다."
    end
    local body = table_concat(lines, "\n")
    self._lastDetailText = body
    if self.detailLbl then self.detailLbl:SetText(body) end
    if self.replyBtn then self.replyBtn:Show() end
    if self.restoreBtn then self.restoreBtn:Hide() end
end

function ChatDrawer:_renderLogTab(mod)
    local arc = mod and mod.archive
    local results = arc and CAM.SearchChannelLogs(arc, self.searchQuery, "ALL", 50) or {}
    local rowData = {}
    local lines = {}
    for i = 1, #results do
        local r = results[i]
        local line = "[" .. FormatClock(r.timestamp) .. "][" .. tostring(r.channel) .. "] " .. tostring(r.sender) .. ": " .. tostring(r.text)
        lines[#lines + 1] = line
        rowData[i] = { fullText = line, rec = r }
    end
    self._rowData = rowData
    local maxOff = (#rowData > MAX_VISIBLE_ROWS) and (#rowData - MAX_VISIBLE_ROWS) or 0
    local off = self.listOffset or 0
    if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
    self.listOffset = off
    for i = 1, MAX_VISIBLE_ROWS do
        local row = self.rows[i]
        local item = rowData[off + i]
        if item then
            row._left:SetText("[" .. tostring(item.rec.channel) .. "] " .. tostring(item.rec.sender))
            row._right:SetText(FormatClock(item.rec.timestamp))
            row:Show()
        else
            row:Hide()
        end
    end
    if self.leftScrollBar then
        self.leftScrollBar:SetMetrics(off, MAX_VISIBLE_ROWS, #rowData)
    end
    local body = (#lines > 0) and table_concat(lines, "\n") or "일치하는 영구 로그가 없습니다."
    self._lastDetailText = body
    if self.detailLbl then self.detailLbl:SetText(body) end
    if self.replyBtn then self.replyBtn:Hide() end
    if self.restoreBtn then self.restoreBtn:Hide() end
end

function ChatDrawer:_renderSpamTab(mod)
    local q = mod and mod.filterState and mod.filterState.quarantine or {}
    local rowData = {}
    for i = 1, #q do
        rowData[i] = q[#q - i + 1]
    end
    self._rowData = rowData
    if (not self.selectedQuarantineId) and rowData[1] then
        self.selectedQuarantineId = rowData[1].id
    end
    local maxOff = (#rowData > MAX_VISIBLE_ROWS) and (#rowData - MAX_VISIBLE_ROWS) or 0
    local off = self.listOffset or 0
    if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
    self.listOffset = off
    for i = 1, MAX_VISIBLE_ROWS do
        local row = self.rows[i]
        local item = rowData[off + i]
        if item then
            row._left:SetText(tostring(item.sender))
            row._right:SetText(tostring(item.reason))
            row:Show()
        else
            row:Hide()
        end
    end
    if self.leftScrollBar then
        self.leftScrollBar:SetMetrics(off, MAX_VISIBLE_ROWS, #rowData)
    end
    local selected = nil
    for i = 1, #q do
        if q[i].id == self.selectedQuarantineId then
            selected = q[i]
            break
        end
    end
    local body
    if selected then
        body = "발신자: " .. tostring(selected.sender)
            .. "\n사유: " .. tostring(selected.reason)
            .. "\n시각: " .. FormatClock(selected.timestamp)
            .. "\n\n내용:\n" .. tostring(selected.text)
        if self.restoreBtn then self.restoreBtn:Show() end
    else
        body = "격리된 스팸 메시지가 없습니다."
        if self.restoreBtn then self.restoreBtn:Hide() end
    end
    self._lastDetailText = body
    if self.detailLbl then self.detailLbl:SetText(body) end
    if self.replyBtn then self.replyBtn:Hide() end
end

function ChatDrawer:Refresh()
    if not self.frame then
        return
    end
    for id, btn in pairs(self.tabBtns) do
        if btn and type(btn.SetActive) == "function" then
            btn:SetActive(id == self.activeTab)
        end
    end
    local mod = ns.Features.ChatToolsModule
    if self.activeTab == "whisper" then
        self:_renderWhisperTab(mod)
    elseif self.activeTab == "log" then
        self:_renderLogTab(mod)
    else
        self:_renderSpamTab(mod)
    end
end

function ChatDrawer:RefreshIfShown()
    if self.frame and type(self.frame.IsShown) == "function" and self.frame:IsShown() then
        self:Refresh()
        return true
    end
    return false
end

function ChatDrawer:Open(tabId, threadKey)
    if ns.Api.SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local f = self:EnsureFrame()
    if type(tabId) == "string" and (tabId == "whisper" or tabId == "log" or tabId == "spam") then
        if self.activeTab ~= tabId then
            self.listOffset = 0
        end
        self.activeTab = tabId
    end
    if type(threadKey) == "string" and threadKey ~= "" then
        self.selectedThread = threadKey
    end
    self:Refresh()
    f:Show()
    return true
end

function ChatDrawer:Toggle(tabId)
    if self.frame and type(self.frame.IsShown) == "function" and self.frame:IsShown() then
        if (not tabId) or tabId == self.activeTab then
            self:Hide()
            return false
        end
        return self:Open(tabId)
    end
    return self:Open(tabId or self.activeTab)
end

function ChatDrawer:Hide()
    if self.frame then
        self.frame:Hide()
    end
end

function ChatDrawer:OnCombatEnter()
    self:Hide()
end
