-- Module: Features/ChatToolsModule.lua
-- Responsibility: ForeverSuite v6.8 ChatSuite orchestrator: Zero-Taint Chat History ring buffer,
--                 UTF-8 safe |Haddon:fsurl:|h URL links, hyperlink-preserving channel shortening,
--                 Soft Quarantine spam defense + 20-line throttle + lineId memoization,
--                 bounded persistent archive (12ch/300 lines/50 LRU threads/14d TTL/160KB),
--                 honest whisper delivery tracking, arg11(lineID) deferred secret recovery,
--                 compact quick-channel bar + mini badges ([귓 N] [로그] [격리 N]), and
--                 1-conversation-1-toast coalescing (suppressed in COMBAT).
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local CTM = ns.Domain.ChatToolsModel
local CFM = ns.Domain.ChatFilterModel
local CAM = ns.Domain.ChatArchiveModel
local ipairs = ipairs
local pairs = pairs
local pcall = pcall
local select = select
local tonumber = tonumber
local tostring = tostring
local type = type

local CHAT_EVENTS = {
    CHAT_MSG_SAY = "일반",
    CHAT_MSG_YELL = "외치기",
    CHAT_MSG_PARTY = "파티",
    CHAT_MSG_PARTY_LEADER = "파티",
    CHAT_MSG_RAID = "공격대",
    CHAT_MSG_RAID_LEADER = "공격대",
    CHAT_MSG_GUILD = "길드",
    CHAT_MSG_WHISPER = "귓속말",
    CHAT_MSG_BN_WHISPER = "배틀넷",
    CHAT_MSG_CHANNEL = "채널",
}

local FILTER_EVENTS = {
    "CHAT_MSG_SAY",
    "CHAT_MSG_YELL",
    "CHAT_MSG_PARTY",
    "CHAT_MSG_PARTY_LEADER",
    "CHAT_MSG_RAID",
    "CHAT_MSG_RAID_LEADER",
    "CHAT_MSG_GUILD",
    "CHAT_MSG_OFFICER",
    "CHAT_MSG_WHISPER",
    "CHAT_MSG_BN_WHISPER",
    "CHAT_MSG_CHANNEL",
}

local QUICK_CHANNELS = {
    { label = "일반", prefix = "/s " },
    { label = "파티", prefix = "/p " },
    { label = "공대", prefix = "/ra " },
    { label = "길드", prefix = "/g " },
    { label = "파찾", join = "파티찾기", prefix = "/4 " },
}

local ChatToolsModule = {
    history = {},
    alertsTriggered = 0,
    whisperToastsShown = 0,
    channelBar = nil,
    whisperBadgeBtn = nil,
    logBadgeBtn = nil,
    spamBadgeBtn = nil,
    filterState = nil,
    archive = nil,
    combatPendingWhispers = {},
    yielded = {},
    filtersRegistered = false,
    hyperlinkRegistered = false,
    _restoringMessage = false,
    initialized = false,
}
ns.Features.ChatToolsModule = ChatToolsModule

local function IsYielded(featureId)
    if ns.Bridges and ns.Bridges.BridgeHost and type(ns.Bridges.BridgeHost.IsFeatureYielded) == "function" then
        return ns.Bridges.BridgeHost:IsFeatureYielded(featureId) == true
    end
    return false
end

function ChatToolsModule:LockCoexistenceYields()
    self.yielded = {
        frameSkin = IsYielded("chat_frame_skin"),
        textFilter = IsYielded("chat_text_filter"),
        urlLink = IsYielded("chat_url_link"),
        wheel = IsYielded("chat_wheel_scroll"),
        tabCopy = IsYielded("chat_tab_copy"),
        editBorder = IsYielded("chat_editbox_style"),
        whisperDrawer = IsYielded("whisper_drawer"),
        whisperToast = IsYielded("whisper_toast"),
    }
    return self.yielded
end

function ChatToolsModule:EnsureState()
    if not self.filterState then
        self.filterState = CFM.NewState()
    end
    if not self.archive then
        local now = ns.Api.GameAdapters.GetEpochTimestamp()
        local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("chatArchiveV1")
        if type(saved) == "table" and ns.Api.ProfileStore:Get("social", "chatPersistLogs") ~= false then
            self.archive = CAM.ImportSnapshot(saved, now)
        else
            self.archive = CAM.NewArchive()
        end
    end
end

local function ReadSafeFrameEdge(frame, methodName)
    if type(frame) ~= "table" or type(frame[methodName]) ~= "function" then
        return nil
    end
    local ok, v = pcall(frame[methodName], frame)
    if (not ok) or ns.Api.SafeAPI.IsSecret(v) or type(v) ~= "number" or v ~= v then
        return nil
    end
    return v
end

local function ReadSafeScaledTop(frame, uiScale)
    local top = ReadSafeFrameEdge(frame, "GetTop")
    if not (top and top > 0) then
        return nil
    end
    if type(frame.IsVisible) == "function" then
        local okV, vis = pcall(frame.IsVisible, frame)
        if okV and (not ns.Api.SafeAPI.IsSecret(vis)) and vis == false then
            return nil
        end
    end
    local fScale = ReadSafeFrameEdge(frame, "GetEffectiveScale") or uiScale
    if fScale <= 0 then fScale = uiScale end
    return top * (fScale / uiScale)
end

local function ComputeSafeChatBarAnchor()
    local cf = _G.ChatFrame1
    local left = ReadSafeFrameEdge(cf, "GetLeft")
    local top = ReadSafeFrameEdge(cf, "GetTop")
    if not (left and top and left >= 0 and top > 0) then
        return nil
    end
    local uiScale = ReadSafeFrameEdge(_G.UIParent, "GetEffectiveScale") or 1.0
    if uiScale <= 0 then uiScale = 1.0 end
    local cfScale = ReadSafeFrameEdge(cf, "GetEffectiveScale") or uiScale
    if cfScale <= 0 then cfScale = uiScale end
    local ratio = cfScale / uiScale
    local topEdge = top * ratio
    local headerTop = topEdge + 30
    local candidates = {
        _G.ChatFrame1Tab,
        _G.GeneralDockManager,
        _G.QuickJoinToastButton,
    }
    for i = 1, #candidates do
        local cTop = ReadSafeScaledTop(candidates[i], uiScale)
        if cTop and (cTop + 6) > headerTop then
            headerTop = cTop + 6
        end
    end
    local ebTop = ReadSafeScaledTop(_G.ChatFrame1EditBox, uiScale)
    if ebTop and ebTop >= topEdge and (ebTop + 6) > headerTop then
        headerTop = ebTop + 6
    end
    return math.floor(left * ratio + 0.5), math.floor(headerTop + 0.5)
end

function ChatToolsModule:EnsureChannelBar()
    if self.channelBar then return self.channelBar end
    local bar = W.Card(_G.UIParent, 384, 26, "ForeverSuiteChatQuickBar", T.ELEVATION.L0_HUD)
    W.SetBorderColor(bar, T.BORDER.GOLD_SOFT)
    local barBtns = {}

    -- Plain Left-Drag handle (no Shift needed) so users can effortlessly reposition the bar
    local dragBtn = W.MiniButton(bar, "::", 16, 20, function() end, "드래그하여 채팅 바 위치 이동")
    dragBtn:SetPoint("LEFT", bar, "LEFT", 4, 0)
    self.dragHandleBtn = dragBtn

    local x = 22
    for _, spec in ipairs(QUICK_CHANNELS) do
        local captured = spec
        local b = W.MiniButton(bar, spec.label, 38, 20, function()
            if bar._fsJustDragged then bar._fsJustDragged = false; return end
            local prefix = captured.prefix
            if captured.join then
                local dynIdx = ns.Api.GameAdapters.GetChannelIndexByNameSafe(captured.join)
                if not dynIdx then
                    ns.Api.GameAdapters.JoinChannelSafe(captured.join)
                    dynIdx = ns.Api.GameAdapters.GetChannelIndexByNameSafe(captured.join)
                end
                if dynIdx then
                    prefix = "/" .. tostring(dynIdx) .. " "
                else
                    ns.Api.SafeAPI.Print("'" .. tostring(captured.join) .. "' 채널 참여 중입니다. 잠시 후 다시 눌러주세요.")
                    return
                end
            end
            if type(_G.ChatFrame_OpenChat) == "function" then
                pcall(_G.ChatFrame_OpenChat, prefix)
            end
        end, captured.label .. " 채널 바로 열기 (" .. captured.prefix .. " · 좌측 :: 드래그 이동)")
        b:SetPoint("LEFT", bar, "LEFT", x, 0)
        barBtns[#barBtns + 1] = b
        x = x + 40
    end

    local sep = bar:CreateTexture(nil, "ARTWORK")
    sep:SetSize(1, 14)
    sep:SetPoint("LEFT", bar, "LEFT", x + 1, 0)
    sep:SetColorTexture(T.BORDER.GOLD_SOFT[1], T.BORDER.GOLD_SOFT[2], T.BORDER.GOLD_SOFT[3], 0.55)
    x = x + 5

    local wBtn = W.MiniButton(bar, "귓", 42, 20, function()
        if bar._fsJustDragged then bar._fsJustDragged = false; return end
        if ns.Features.ChatDrawer then
            ns.Features.ChatDrawer:Toggle("whisper")
        end
    end, "귓속말 스레드 서랍 열기 (/fs chat)")
    wBtn:SetPoint("LEFT", bar, "LEFT", x, 0)
    self.whisperBadgeBtn = wBtn
    barBtns[#barBtns + 1] = wBtn
    x = x + 45

    local lBtn = W.MiniButton(bar, "로그", 38, 20, function()
        if bar._fsJustDragged then bar._fsJustDragged = false; return end
        if ns.Features.ChatDrawer then
            ns.Features.ChatDrawer:Toggle("log")
        end
    end, "영구 채팅 로그 검색 서랍 열기")
    lBtn:SetPoint("LEFT", bar, "LEFT", x, 0)
    self.logBadgeBtn = lBtn
    barBtns[#barBtns + 1] = lBtn
    x = x + 41

    local sBtn = W.MiniButton(bar, "격리", 44, 20, function()
        if bar._fsJustDragged then bar._fsJustDragged = false; return end
        if ns.Features.ChatDrawer then
            ns.Features.ChatDrawer:Toggle("spam")
        end
    end, "스팸 격리함 확인 및 1클릭 복구")
    sBtn:SetPoint("LEFT", bar, "LEFT", x, 0)
    self.spamBadgeBtn = sBtn
    barBtns[#barBtns + 1] = sBtn
    x = x + 47

    local hideBtn = W.MiniButton(bar, "×", 20, 20, function()
        if bar._fsJustDragged then bar._fsJustDragged = false; return end
        if ns.Api.ProfileStore then
            ns.Api.ProfileStore:Set("social", "showChatButtons", false)
        end
        bar:Hide()
        ns.Api.SafeAPI.Print("채팅 빠른 바를 숨겼습니다. (/fs 설정 -> 소셜에서 다시 켤 수 있습니다)")
    end, "채팅 빠른 바 숨기기")
    hideBtn:SetPoint("LEFT", bar, "LEFT", x, 0)
    self.hideBarBtn = hideBtn

    ns.UI.HudLayout:Register("chatQuickBar", bar, {
        point = "BOTTOMLEFT",
        relPoint = "BOTTOMLEFT",
        x = 24,
        y = 224,
    }, "채팅 빠른 채널 바", {
        onReset = function()
            if ns.Api and ns.Api.ProfileStore then
                ns.Api.ProfileStore:SetLayout("chatQuickBar", nil)
            end
            ChatToolsModule:RefreshChannelBar()
        end,
    })
    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("chatQuickBar", dragBtn, { requireShift = false, moveTarget = bar })
        ns.UI.HudLayout:EnableDirectDrag("chatQuickBar", bar, { requireShift = true })
        for i = 1, #barBtns do
            ns.UI.HudLayout:EnableDirectDrag("chatQuickBar", barBtns[i], { requireShift = true, moveTarget = bar })
        end
    end
    bar:Hide()
    self.channelBar = bar
    return bar
end

function ChatToolsModule:UpdateQuickBarBadges()
    self:EnsureState()
    if self.whisperBadgeBtn and self.whisperBadgeBtn._label then
        local unread = CAM.TotalUnreadWhispers(self.archive)
        self.whisperBadgeBtn._label:SetText(unread > 0 and ("귓 " .. tostring(unread)) or "귓")
    end
    if self.spamBadgeBtn and self.spamBadgeBtn._label then
        local qCnt = CFM.QuarantineCount(self.filterState)
        self.spamBadgeBtn._label:SetText(qCnt > 0 and ("격리 " .. tostring(qCnt)) or "격리")
    end
end

function ChatToolsModule:RefreshChannelBar()
    local bar = self:EnsureChannelBar()
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then return end
    local savedPos = ns.Api.ProfileStore and ns.Api.ProfileStore:GetLayout("chatQuickBar")
    local isLegacyDefault = type(savedPos) == "table"
        and savedPos.point == "BOTTOMLEFT"
        and savedPos.x == 24
        and savedPos.y == 224
    if isLegacyDefault and ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetLayout("chatQuickBar", nil)
        savedPos = nil
    end
    if not (type(savedPos) == "table" and type(savedPos.point) == "string") then
        local safeX, safeY = ComputeSafeChatBarAnchor()
        if safeX and safeY then
            local barScale = 1.0
            local isSec = ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret
            if type(bar.GetScale) == "function" then
                local okBS, bs = pcall(bar.GetScale, bar)
                if okBS and (not (isSec and isSec(bs))) and type(bs) == "number" and bs > 0 then
                    barScale = bs
                end
            end
            if barScale == 1.0 and type(bar._fsHudScale) == "number" and bar._fsHudScale > 0 then
                barScale = bar._fsHudScale
            end
            bar:ClearAllPoints()
            bar:SetPoint("BOTTOMLEFT", _G.UIParent, "BOTTOMLEFT", safeX / barScale, safeY / barScale)
        end
    end
    if ns.Api.ProfileStore:Get("social", "showChatButtons") == true then
        bar:Show()
    else
        bar:Hide()
    end
    self:UpdateQuickBarBadges()
end

-- G4: Apply chat window font size OOC
function ChatToolsModule:ApplyChatFontSize(size)
    local sz = tonumber(size) or (ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("chatFontSize"))
    if type(sz) == "number" and sz >= 10 and sz <= 24 then
        return ns.Api.GameAdapters.SetChatFontSizeSafe(sz)
    end
    return false, "UNSET"
end

-- G5: Join custom channel safely
function ChatToolsModule:JoinChannel(name)
    local ok = ns.Api.GameAdapters.JoinChannelSafe(name)
    if ok then
        ns.Api.SafeAPI.Print("채널 참여 요청: " .. tostring(name))
    end
    return ok
end

-- G5: Format current party members with class-colored hex strings (zero enemy nameplate touch)
function ChatToolsModule:GetPartyClassColoredNames()
    local units, ok = ns.Api.GameAdapters.GetRosterUnitTokens()
    if not ok then return {} end
    local out = {}
    for _, u in ipairs(units) do
        local name, st = ns.Api.GameAdapters.GetUnitNameSafe(u)
        if st == "OK" and name then
            local cls = (u == "player") and ns.Api.GameAdapters.GetPlayerClass() or nil
            if (not cls) and type(_G.UnitClass) == "function" then
                local okC, _, eng = pcall(_G.UnitClass, u)
                if okC and (not ns.Api.SafeAPI.IsSecret(eng)) and type(eng) == "string" then cls = eng end
            end
            local col = (cls and T.CLASS_COLORS[cls]) or T.TEXT.PRIMARY
            local hex = string.format("%02x%02x%02x", math.floor(col[1] * 255), math.floor(col[2] * 255), math.floor(col[3] * 255))
            out[#out + 1] = {
                unit = u,
                name = name,
                class = cls,
                colored = "|cff" .. hex .. name .. "|r",
            }
        end
    end
    return out
end

function ChatToolsModule:PrintPartyClassRoster()
    local list = self:GetPartyClassColoredNames()
    if #list == 0 then
        ns.Api.SafeAPI.Print("현재 파티/공격대 구성원이 없습니다.")
        return false
    end
    local names = {}
    for _, m in ipairs(list) do
        names[#names + 1] = m.colored
    end
    ns.Api.SafeAPI.Print("파티원 직업 현황 (" .. tostring(#names) .. "명): " .. table.concat(names, ", "))
    return true
end

-- Message event filter (AC-1 Secret passthrough, AC-2 UTF-8 URL/shorten, AC-5 lineId memo, AC-8 re-entry guard)
function ChatToolsModule:FilterChatMessage(_, eventName, msg, sender, ...)
    if self._restoringMessage == true then
        return false
    end
    -- AC-1: First-line Secret check (0 string ops on secret values; preserve passthrough)
    local lineId = select(9, ...)
    local guid = select(10, ...)
    local flag = select(4, ...)
    if ns.Api.SafeAPI.IsSecret(msg) or ns.Api.SafeAPI.IsSecret(sender) then
        if (not ns.Api.SafeAPI.IsSecret(lineId)) and type(lineId) == "number" and lineId > 0 then
            self:EnsureState()
            CAM.HoldDeferredLine(self.archive, {
                event = eventName,
                lineId = lineId,
                arrivedAt = ns.Api.GameAdapters.GetEpochTimestamp(),
            })
        end
        return false
    end
    if type(msg) ~= "string" or msg == "" then
        return false
    end

    self:EnsureState()
    if ns.Api.ProfileStore:Get("social", "chatSpamQuarantine") ~= false then
        local safeLineId = (not ns.Api.SafeAPI.IsSecret(lineId) and type(lineId) == "number") and lineId or 0
        local safeGuid = (not ns.Api.SafeAPI.IsSecret(guid) and type(guid) == "string") and guid or ""
        local isFriendly = ns.Api.GameAdapters.IsFriendlyGuidSafe(safeGuid, flag)
        local spamRaw = ns.Api.ProfileStore:GetState("chatSpamKeywords") or ""
        local spamWords = CFM.ParseFilterWords(spamRaw)
        local dec = CFM.EvaluateMessage(self.filterState, {
            event = eventName,
            text = msg,
            sender = sender,
            guid = safeGuid,
            lineId = safeLineId,
            isFriendly = isFriendly,
            now = ns.Api.GameAdapters.GetEpochTimestamp(),
        }, spamWords)
        if dec.action == "QUARANTINE" then
            self:UpdateQuickBarBadges()
            if ns.Features.ChatDrawer and type(ns.Features.ChatDrawer.RefreshIfShown) == "function" then
                ns.Features.ChatDrawer:RefreshIfShown()
            end
            return true
        end
    end

    local modified = msg
    local changed = false
    if ns.Api.ProfileStore:Get("social", "chatShortenChannels") ~= false then
        local shortened = CTM.ShortenChannelTags(modified, { stripRealm = true })
        if shortened ~= modified then
            modified = shortened
            changed = true
        end
    end
    if (not self.yielded.urlLink) and ns.Api.ProfileStore:Get("social", "chatLinkUrls") ~= false then
        local wrapped, urlCnt = CTM.ScanAndWrapUrls(modified, CTM.MAX_CHAT_LINE_BYTES)
        if urlCnt > 0 and wrapped ~= modified then
            modified = wrapped
            changed = true
        end
    end
    if changed then
        return false, modified, sender, ...
    end
    return false
end

function ChatToolsModule:EmitWhisperToast(sender, body, count)
    if self.yielded.whisperToast == true then
        return false
    end
    local safeSender = CTM.SanitizeText(sender)
    local safeBody = CTM.SanitizeText(body)
    local suffix = (type(count) == "number" and count > 1) and (" (" .. tostring(count) .. "건)") or ""
    W.Toast("귓속말 [" .. safeSender .. "]" .. suffix, safeBody, "INFO")
    self.whisperToastsShown = (self.whisperToastsShown or 0) + 1
    return true
end

local MAX_COMBAT_PENDING_SENDERS = 20

function ChatToolsModule:FlushCombatWhisperToasts()
    local senders = {}
    local totalMsgs = self.combatPendingOverflowMsgs or 0
    local overflowSenders = self.combatPendingOverflowSenders or 0
    for sender, rec in pairs(self.combatPendingWhispers) do
        senders[#senders + 1] = { sender = sender, rec = rec }
        totalMsgs = totalMsgs + (rec and rec.count or 1)
        self.combatPendingWhispers[sender] = nil
    end
    self.combatPendingOverflowSenders = 0
    self.combatPendingOverflowMsgs = 0
    local totalSenders = #senders + overflowSenders
    if totalSenders == 0 then
        return 0
    end
    if totalSenders > 3 then
        if self.yielded.whisperToast ~= true then
            W.Toast(
                "전투 중 귓속말 요약",
                "전투 중 " .. tostring(totalSenders) .. "명으로부터 총 " .. tostring(totalMsgs) .. "건의 귓속말을 받았습니다.",
                "INFO"
            )
            self.whisperToastsShown = (self.whisperToastsShown or 0) + 1
        end
        return totalSenders
    end
    local flushed = 0
    for i = 1, #senders do
        local item = senders[i]
        self:EmitWhisperToast(item.sender, item.rec.lastBody, item.rec.count)
        flushed = flushed + 1
    end
    return flushed
end

function ChatToolsModule:DrainDeferredLines()
    self:EnsureState()
    if #self.archive.deferred == 0 or ns.Api.GameAdapters.IsChatMessagingLocked() then
        return 0
    end
    local now = ns.Api.GameAdapters.GetEpochTimestamp()
    local released = CAM.DrainDeferred(
        self.archive,
        now,
        ns.Api.GameAdapters.GetChatLineByIDSafe,
        ns.Api.GameAdapters.IsValidChatLineSafe
    )
    for i = 1, #released do
        local r = released[i]
        if r.event == "CHAT_MSG_WHISPER" or r.event == "CHAT_MSG_BN_WHISPER" then
            CAM.AppendWhisper(self.archive, r.sender, {
                dir = "IN",
                sender = r.sender,
                displayName = r.sender,
                text = r.text,
                timestamp = r.timestamp,
            })
        else
            CAM.AppendChannelLog(self.archive, CHAT_EVENTS[r.event] or "채팅", {
                sender = r.sender,
                text = r.text,
                timestamp = r.timestamp,
            })
        end
    end
    if #released > 0 then
        self:UpdateQuickBarBadges()
    end
    return #released
end

function ChatToolsModule:OnCombatEnter()
    if ns.Features.ChatDrawer then
        ns.Features.ChatDrawer:OnCombatEnter()
    end
    if ns.Features.ChatCopyModal then
        ns.Features.ChatCopyModal:Hide()
    end
end

function ChatToolsModule:OnCombatLeave()
    self:FlushCombatWhisperToasts()
    self:DrainDeferredLines()
    if self.archive then
        CAM.SweepPendingTimeouts(self.archive, ns.Api.GameAdapters.GetEpochTimestamp(), 12)
    end
end

function ChatToolsModule:OnWhisperInform(msg, target)
    if ns.Api.SafeAPI.IsSecret(msg) or ns.Api.SafeAPI.IsSecret(target) then
        return false
    end
    if type(msg) ~= "string" or type(target) ~= "string" or target == "" then
        return false
    end
    self:EnsureState()
    CFM.MarkKnownSender(self.filterState, target)
    return CAM.ResolveWhisperEcho(self.archive, target, msg, ns.Api.GameAdapters.GetEpochTimestamp())
end

function ChatToolsModule:OnSystemMessage(msg)
    if ns.Api.SafeAPI.IsSecret(msg) or type(msg) ~= "string" or msg == "" then
        return false
    end
    self:EnsureState()
    local tmpl = ns.Api.GameAdapters.GetPlayerNotFoundTemplateSafe()
    return CAM.FailWhisperByError(self.archive, msg, tmpl)
end

function ChatToolsModule:RestoreQuarantinedMessage(id)
    self:EnsureState()
    local rec = CFM.RestoreQuarantined(self.filterState, id)
    if not rec then
        return nil
    end
    self._restoringMessage = true
    pcall(ns.Api.SafeAPI.Print, "[복원] " .. tostring(rec.sender) .. ": " .. CTM.SanitizeText(rec.text))
    self._restoringMessage = false
    self:UpdateQuickBarBadges()
    return rec
end

function ChatToolsModule:SaveArchive()
    if not self.archive then
        return false
    end
    if ns.Api.ProfileStore:Get("social", "chatPersistLogs") == false then
        return false
    end
    local snap = CAM.ExportSnapshot(self.archive, ns.Api.GameAdapters.GetEpochTimestamp())
    return ns.Api.ProfileStore:SetState("chatArchiveV1", snap)
end

function ChatToolsModule:OnChatEvent(eventName, msg, sender, ...)
    local specialFlags = select(4, ...)
    local languageID = select(8, ...)
    local lineId = select(9, ...)
    local guid = select(10, ...)
    if ns.Api.SafeAPI.IsSecret(msg) or ns.Api.SafeAPI.IsSecret(sender)
        or ns.Api.SafeAPI.IsSecret(languageID) or ns.Api.SafeAPI.IsSecret(guid)
    then
        if (not ns.Api.SafeAPI.IsSecret(lineId)) and type(lineId) == "number" and lineId > 0 then
            self:EnsureState()
            CAM.HoldDeferredLine(self.archive, {
                event = eventName,
                lineId = lineId,
                arrivedAt = ns.Api.GameAdapters.GetEpochTimestamp(),
            })
        end
        return false, "SECRET"
    end
    if type(msg) ~= "string" or msg == "" then
        return false, "EMPTY"
    end

    self:EnsureState()
    local now = ns.Api.GameAdapters.GetEpochTimestamp()

    -- B-1 fix: Enforce the exact same memoized Soft Quarantine gate before archiving or toasting
    if (not self._restoringMessage) and ns.Api.ProfileStore:Get("social", "chatSpamQuarantine") ~= false then
        local safeLineId = (not ns.Api.SafeAPI.IsSecret(lineId) and type(lineId) == "number") and lineId or 0
        local safeGuid = (not ns.Api.SafeAPI.IsSecret(guid) and type(guid) == "string") and guid or ""
        local isFriendly = ns.Api.GameAdapters.IsFriendlyGuidSafe(safeGuid, specialFlags)
        local spamRaw = ns.Api.ProfileStore:GetState("chatSpamKeywords") or ""
        local spamWords = CFM.ParseFilterWords(spamRaw)
        local dec = CFM.EvaluateMessage(self.filterState, {
            event = eventName,
            text = msg,
            sender = sender,
            guid = safeGuid,
            lineId = safeLineId,
            isFriendly = isFriendly,
            now = now,
        }, spamWords)
        if dec.action == "QUARANTINE" then
            self:UpdateQuickBarBadges()
            if ns.Features.ChatDrawer and type(ns.Features.ChatDrawer.RefreshIfShown) == "function" then
                ns.Features.ChatDrawer:RefreshIfShown()
            end
            return false, "QUARANTINED"
        end
    end
    local kwRaw = ns.Api.ProfileStore:GetState("chatAlertKeywords") or ""
    local keywords = CTM.ParseKeywords(kwRaw)
    local matched = nil
    if ns.Api.ProfileStore:Get("social", "chatKeywordAlerts") ~= false and #keywords > 0 then
        matched = CTM.MatchKeyword(msg, keywords)
    end

    local chan = CHAT_EVENTS[eventName] or "채팅"
    local safeSenderStr = type(sender) == "string" and sender or "익명"
    local ok = CTM.AppendHistory(self.history, {
        timestamp = now,
        channel = chan,
        sender = safeSenderStr,
        text = msg,
        matchedKeyword = matched,
    })

    local censored = (not ns.Api.SafeAPI.IsSecret(lineId) and type(lineId) == "number")
        and ns.Api.GameAdapters.IsChatLineCensoredSafe(lineId) or false

    if eventName == "CHAT_MSG_WHISPER" or eventName == "CHAT_MSG_BN_WHISPER" then
        CAM.AppendWhisper(self.archive, safeSenderStr, {
            dir = "IN",
            sender = safeSenderStr,
            displayName = safeSenderStr,
            text = msg,
            timestamp = now,
            censored = censored,
        })
        self:UpdateQuickBarBadges()
        if not self.yielded.whisperToast then
            local inCombat = ns.Api.SafeAPI.InCombat()
            local suppressCombat = ns.Api.ProfileStore:Get("social", "chatCombatSuppressToast") ~= false
            if inCombat and suppressCombat then
                local existing = self.combatPendingWhispers[safeSenderStr]
                if existing then
                    existing.lastBody = msg
                    existing.count = (existing.count or 0) + 1
                else
                    local pendingCount = 0
                    for _ in pairs(self.combatPendingWhispers) do pendingCount = pendingCount + 1 end
                    if pendingCount < MAX_COMBAT_PENDING_SENDERS then
                        self.combatPendingWhispers[safeSenderStr] = {
                            lastBody = msg,
                            count = 1,
                        }
                    else
                        self.combatPendingOverflowSenders = (self.combatPendingOverflowSenders or 0) + 1
                        self.combatPendingOverflowMsgs = (self.combatPendingOverflowMsgs or 0) + 1
                    end
                end
            else
                self:EmitWhisperToast(safeSenderStr, msg, 1)
            end
        end
    else
        CAM.AppendChannelLog(self.archive, chan, {
            sender = safeSenderStr,
            text = msg,
            timestamp = now,
            censored = censored,
        })
    end
    if ns.Features.ChatDrawer and type(ns.Features.ChatDrawer.RefreshIfShown) == "function" then
        ns.Features.ChatDrawer:RefreshIfShown()
    end

    if ns.Features.PartyFinderPage and (eventName == "CHAT_MSG_CHANNEL" or eventName == "CHAT_MSG_SAY" or eventName == "CHAT_MSG_YELL") then
        ns.Features.PartyFinderPage:IngestChatMessage(CTM.SanitizeText(msg), CTM.SanitizeText(safeSenderStr), chan)
    end
    if ns.Features.UtilitiesPage and (eventName == "CHAT_MSG_RAID" or eventName == "CHAT_MSG_RAID_LEADER" or eventName == "CHAT_MSG_PARTY" or eventName == "CHAT_MSG_PARTY_LEADER" or eventName == "CHAT_MSG_WHISPER") then
        ns.Features.UtilitiesPage:OnIncomingChatBid(msg, safeSenderStr, eventName, guid)
    end

    if matched then
        self.alertsTriggered = self.alertsTriggered + 1
        local safeSender = CTM.SanitizeText(type(sender) == "string" and sender or "")
        local safeMatch = CTM.SanitizeText(matched)
        local safeBody = CTM.SanitizeText(msg)
        W.Toast("채팅 키워드 알림 [" .. safeMatch .. "]", "[" .. chan .. "] " .. safeSender .. ": " .. safeBody, "WARN")
        local snd = ns.Api.ProfileStore:Get("ui", "alertSoundKey") or "dingdong"
        if snd ~= "none" then
            ns.Api.GameAdapters.PlayNotificationSound(snd, 75, "SFX")
        end
    end
    return ok, matched
end

function ChatToolsModule:SetKeywords(rawCsv)
    if ns.Api.ProfileStore:SetState("chatAlertKeywords", tostring(rawCsv or "")) then
        ns.Api.SafeAPI.Print("채팅 키워드 알림 설정됨: " .. tostring(rawCsv or "(없음)"))
        return true
    end
    return false
end

function ChatToolsModule:SetSpamKeywords(rawCsv)
    if ns.Api.ProfileStore:SetState("chatSpamKeywords", tostring(rawCsv or "")) then
        ns.Api.SafeAPI.Print("스팸 격리 키워드 설정됨: " .. tostring(rawCsv or "(없음)"))
        return true
    end
    return false
end

function ChatToolsModule:HandleChatCommand(rawArg)
    local sub = tostring(rawArg or "")
    if sub == "log" or sub == "logs" then
        return ns.Features.ChatDrawer and ns.Features.ChatDrawer:Open("log") or false
    elseif sub == "spam" or sub == "quarantine" then
        return ns.Features.ChatDrawer and ns.Features.ChatDrawer:Open("spam") or false
    elseif sub == "copy" then
        local cf = _G.DEFAULT_CHAT_FRAME or _G.ChatFrame1
        local lines = ns.Blizzard.ChatFrameAdapter and ns.Blizzard.ChatFrameAdapter.GetChatFrameLinesSafe(cf) or {}
        if #lines > 0 and ns.Features.ChatCopyModal then
            return ns.Features.ChatCopyModal:ShowLines("채팅창 전체 복사 (Ctrl+C)", lines)
        end
        return false
    end
    return ns.Features.ChatDrawer and ns.Features.ChatDrawer:Toggle("whisper") or false
end

function ChatToolsModule:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    self:EnsureState()
    self:LockCoexistenceYields()
    if ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("chatQuickBarV68Defaulted") ~= true then
        if ns.Api.ProfileStore:Get("social", "showChatButtons") == false then
            ns.Api.ProfileStore:Set("social", "showChatButtons", true)
        end
        ns.Api.ProfileStore:SetState("chatQuickBarV68Defaulted", true)
    end
    self:RefreshChannelBar()
    if ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
        ns.Api.GameAdapters.RunAfter(0.5, function()
            ChatToolsModule:RefreshChannelBar()
        end)
    end
    if type(_G.hooksecurefunc) == "function" then
        if type(_G.FCF_SavePositionAndDimensions) == "function" then
            pcall(_G.hooksecurefunc, "FCF_SavePositionAndDimensions", function()
                ChatToolsModule:RefreshChannelBar()
            end)
        end
    end
    if ns.Api and ns.Api.EventBus and type(ns.Api.EventBus.OnEvent) == "function" then
        ns.Api.EventBus:OnEvent("v693:chatWinUpdate", "UPDATE_CHAT_WINDOWS", function()
            ChatToolsModule:RefreshChannelBar()
        end)
    end

    -- Wire Blizzard/ChatFrameAdapter (0 hooks when Chattynator yields, AC-4)
    if ns.Blizzard and ns.Blizzard.ChatFrameAdapter and ns.Api.ProfileStore:Get("social", "chatEnhanceFrame") ~= false then
        ns.Blizzard.ChatFrameAdapter:SetScheduler(ns.Api.GameAdapters.RunAfter)
        local fullyYielded = self.yielded.frameSkin and self.yielded.wheel and self.yielded.tabCopy
        ns.Blizzard.ChatFrameAdapter:InitAll({
            yielded = fullyYielded,
            enableWheel = not self.yielded.wheel,
            enableCopy = not self.yielded.tabCopy,
            enableBackdrop = not self.yielded.frameSkin,
            enableEditBorder = not self.yielded.editBorder,
            enableFormatHook = not self.yielded.textFilter,
            onTabShiftCopy = function(cf)
                local lines = ns.Blizzard.ChatFrameAdapter.GetChatFrameLinesSafe(cf)
                if #lines > 0 and ns.Features.ChatCopyModal then
                    ns.Features.ChatCopyModal:ShowLines("채팅 탭 전체 복사 (Ctrl+C)", lines)
                end
            end,
            onFormatDisplayLine = function(displayLine)
                if ns.Api.ProfileStore:Get("social", "chatShortenChannels") ~= false then
                    return CTM.ShortenChannelTags(displayLine, { stripRealm = true })
                end
                return displayLine
            end,
        })
        if not self.yielded.editBorder then
            ns.Api.GameAdapters.SetEditBoxAltArrowsSafe(true)
        end
    end

    -- Register message filters (0 filters when Chattynator/Prat yields, AC-4)
    if (not self.filtersRegistered) and (not self.yielded.textFilter) then
        self.filtersRegistered = true
        for i = 1, #FILTER_EVENTS do
            local ev = FILTER_EVENTS[i]
            if ns.Api.GameAdapters.IsEventValidSafe(ev) then
                ns.Api.GameAdapters.AddChatEventFilterSafe(ev, function(frame, e, msg, snd, ...)
                    return ChatToolsModule:FilterChatMessage(frame, e, msg, snd, ...)
                end)
            end
        end
    end

    -- Register Zero-Taint |Haddon:fsurl:|h hyperlink callback
    if (not self.hyperlinkRegistered) and (not self.yielded.urlLink) then
        self.hyperlinkRegistered = ns.Api.GameAdapters.RegisterAddonHyperlinkSafe("fsurl", function(url)
            if not CTM.IsSafeHttpUrl(url) then
                return
            end
            if ns.Features.ChatCopyModal then
                ns.Features.ChatCopyModal:ShowUrl(url)
            end
        end)
    end

    for ev in pairs(CHAT_EVENTS) do
        if ns.Api.GameAdapters.IsEventValidSafe(ev) then
            ns.Api.EventBus:OnEvent("v2:chat:" .. ev, ev, function(_, ...)
                ChatToolsModule:OnChatEvent(ev, ...)
            end)
        end
    end
    if ns.Api.GameAdapters.IsEventValidSafe("CHAT_MSG_WHISPER_INFORM") then
        ns.Api.EventBus:OnEvent("v68:chat:whisperInform", "CHAT_MSG_WHISPER_INFORM", function(_, msg, target)
            ChatToolsModule:OnWhisperInform(msg, target)
        end)
    end
    if ns.Api.GameAdapters.IsEventValidSafe("CHAT_MSG_SYSTEM") then
        ns.Api.EventBus:OnEvent("v68:chat:sysErr", "CHAT_MSG_SYSTEM", function(_, msg)
            ChatToolsModule:OnSystemMessage(msg)
        end)
    end
end
