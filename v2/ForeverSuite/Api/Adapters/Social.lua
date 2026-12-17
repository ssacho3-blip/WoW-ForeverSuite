-- Module: Api/Adapters/Social.lua
-- Responsibility: Strangler Fig adapter slice (Social) attached to ns.Api.GameAdapters.
-- Layer: Api
local _, ns = ...
local SafeAPI = ns.Api.SafeAPI
local UNAVAILABLE = SafeAPI.UNAVAILABLE
local GameAdapters = ns.Api.GameAdapters
local IsTruthy = GameAdapters._IsTruthy
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local tonumber = tonumber
local tostring = tostring
local string_match = string.match

function GameAdapters.HasSelfResOption()
    if type(_G.HasSoulstone) ~= "function" then
        return nil
    end
    local ok, res = pcall(_G.HasSoulstone)
    if (not ok) or SafeAPI.IsSecret(res) then
        return nil
    end
    if type(res) == "string" then
        return res ~= ""
    end
    return IsTruthy(res)
end

function GameAdapters.ReleaseSpiritSafe()
    if type(_G.RepopMe) ~= "function" then
        return false
    end
    local ok = pcall(_G.RepopMe)
    return ok and true or false
end

-- Fail-closed combat check for Resurrection: checks player combat, caster combat, active boss encounter,
-- IsEncounterInProgress, and refuses if UnitAffectingCombat is missing/errors/secret or casterName is unreadable.
function GameAdapters.IsResurrectInCombat(casterName, bossActive)
    if bossActive == true then
        return true
    end
    if SafeAPI.InCombat() then
        return true
    end
    if type(_G.IsEncounterInProgress) == "function" then
        local enc = SafeAPI.SafeRead(_G.IsEncounterInProgress)
        if enc == UNAVAILABLE or IsTruthy(enc) then
            return true
        end
    end
    if type(_G.UnitAffectingCombat) ~= "function" then
        return true
    end
    local okP, resP = pcall(_G.UnitAffectingCombat, "player")
    if (not okP) or SafeAPI.IsSecret(resP) or IsTruthy(resP) then
        return true
    end
    if SafeAPI.IsSecret(casterName) or type(casterName) ~= "string" or casterName == "" then
        return true
    end
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, casterName)
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return true
        end
    end
    local okC, resC = pcall(_G.UnitAffectingCombat, casterName)
    if (not okC) or SafeAPI.IsSecret(resC) or IsTruthy(resC) then
        return true
    end
    return false
end

function GameAdapters.HasActiveChatEditBox()
    if type(_G.ChatEdit_GetActiveWindow) ~= "function" then return false end
    local edit = SafeAPI.SafeRead(_G.ChatEdit_GetActiveWindow)
    return edit ~= nil and edit ~= UNAVAILABLE
end

function GameAdapters.AcceptResurrectSafe(casterName, bossActive)
    if GameAdapters.IsResurrectInCombat(casterName, bossActive) then
        return false, "IN_COMBAT"
    end
    if type(_G.AcceptResurrect) ~= "function" then
        return false, "UNSUPPORTED"
    end
    local ok = pcall(_G.AcceptResurrect)
    return ok and true or false, ok and "ACCEPTED" or "FAILED"
end

local function NormalizeRealmToken(rawRealm)
    if type(rawRealm) ~= "string" or rawRealm == "" then
        return nil
    end
    local cleaned = string.gsub(rawRealm, "[%s%-']", "")
    if cleaned == "" then
        return nil
    end
    return string.lower(cleaned)
end

-- Parses "Name-Realm" or "Name" (attaching ownRealmNorm ONLY when no '-' suffix is present).
local function NormalizeFullName(raw, ownRealmNorm)
    if type(raw) ~= "string" or raw == "" then
        return nil, nil
    end
    local base, realm = string_match(raw, "^([^%-]+)%-(.+)$")
    if base and realm then
        return string.lower(base), NormalizeRealmToken(realm)
    end
    if not ownRealmNorm then
        return nil, nil
    end
    return string.lower(raw), ownRealmNorm
end

local function NamesMatchSameRealm(targetBase, targetRealm, candidateRaw, ownRealmNorm)
    local cBase, cRealm = NormalizeFullName(candidateRaw, ownRealmNorm)
    return (cBase ~= nil) and (cRealm ~= nil) and (cBase == targetBase) and (cRealm == targetRealm)
end

function GameAdapters.IsTrustedInviter(inviterName)
    if SafeAPI.IsSecret(inviterName) or type(inviterName) ~= "string" or inviterName == "" then
        return false
    end
    local ownRealmNorm = NormalizeRealmToken(SafeAPI.GetCanonicalRealm())
    local targetBase, targetRealm = NormalizeFullName(inviterName, ownRealmNorm)
    if (not targetBase) or (not targetRealm) then
        return false
    end
    if C_FriendList and type(C_FriendList.GetNumFriends) == "function" and type(C_FriendList.GetFriendInfoByIndex) == "function" then
        local numF = SafeAPI.SafeRead(C_FriendList.GetNumFriends)
        if numF ~= UNAVAILABLE and type(numF) == "number" and numF > 0 then
            for i = 1, numF do
                local info = SafeAPI.SafeRead(C_FriendList.GetFriendInfoByIndex, i)
                if info ~= UNAVAILABLE and type(info) == "table" and (not SafeAPI.IsSecret(info.name)) then
                    if NamesMatchSameRealm(targetBase, targetRealm, info.name, ownRealmNorm) then
                        return true
                    end
                end
            end
        end
    elseif type(_G.GetNumFriends) == "function" and type(_G.GetFriendInfo) == "function" then
        local numF = SafeAPI.SafeRead(_G.GetNumFriends)
        if numF ~= UNAVAILABLE and type(numF) == "number" and numF > 0 then
            for i = 1, numF do
                local okF, fName = pcall(_G.GetFriendInfo, i)
                if okF and (not SafeAPI.IsSecret(fName)) and NamesMatchSameRealm(targetBase, targetRealm, fName, ownRealmNorm) then
                    return true
                end
            end
        end
    end
    if type(_G.GetNumGuildMembers) == "function" and type(_G.GetGuildRosterInfo) == "function" then
        local numG = SafeAPI.SafeRead(_G.GetNumGuildMembers)
        if numG ~= UNAVAILABLE and type(numG) == "number" and numG > 0 then
            for i = 1, numG do
                local okG, gName = pcall(_G.GetGuildRosterInfo, i)
                if okG and (not SafeAPI.IsSecret(gName)) and NamesMatchSameRealm(targetBase, targetRealm, gName, ownRealmNorm) then
                    return true
                end
            end
        end
    end
    return false
end

function GameAdapters.AcceptGroupInviteSafe()
    if type(_G.AcceptGroup) ~= "function" then
        return false
    end
    local ok = pcall(_G.AcceptGroup)
    return ok and true or false
end

function GameAdapters.IsInRaidState()
    if type(_G.IsInRaid) ~= "function" then return nil end
    local v = SafeAPI.SafeRead(_G.IsInRaid)
    if v == UNAVAILABLE then return nil end
    return IsTruthy(v)
end

function GameAdapters.IsInGroupState()
    if type(_G.IsInGroup) ~= "function" then return nil end
    local v = SafeAPI.SafeRead(_G.IsInGroup)
    if v == UNAVAILABLE then return nil end
    return IsTruthy(v)
end

function GameAdapters.IsInRaidSafe()
    return GameAdapters.IsInRaidState() == true
end

function GameAdapters.IsInGroupSafe()
    return GameAdapters.IsInGroupState() == true
end

function GameAdapters.GetGroupMemberNameSetSafe()
    local inGroup = GameAdapters.IsInGroupState()
    if inGroup == nil then
        return nil, nil
    end
    if not inGroup then
        return {}, false
    end
    local units, ok = GameAdapters.GetRosterUnitTokens()
    if not ok or type(units) ~= "table" then
        return nil, true
    end
    local set = {}
    for i = 1, #units do
        local u = units[i]
        if type(_G.UnitName) == "function" then
            local okN, name, realm = pcall(_G.UnitName, u)
            if okN and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
                local lowName = string.lower(name)
                set[lowName] = true
                local base = string_match(lowName, "^([^%-]+)")
                if base and base ~= "" then
                    set[base] = true
                end
                if (not SafeAPI.IsSecret(realm)) and type(realm) == "string" and realm ~= "" then
                    set[lowName .. "-" .. string.lower(realm)] = true
                end
            end
        end
    end
    return set, true
end

function GameAdapters.IsSenderInGroupSafe(senderName, guid)
    if SafeAPI.IsSecret(senderName) or type(senderName) ~= "string" or senderName == "" then
        return false
    end
    if C_PartyInfo and type(C_PartyInfo.IsGUIDInGroup) == "function"
        and (not SafeAPI.IsSecret(guid)) and type(guid) == "string" and guid ~= ""
    then
        local okG, inG = pcall(C_PartyInfo.IsGUIDInGroup, guid)
        if okG and (not SafeAPI.IsSecret(inG)) and type(inG) == "boolean" then
            return inG
        end
    end
    local set, inGroup = GameAdapters.GetGroupMemberNameSetSafe()
    if not inGroup or type(set) ~= "table" then
        return false
    end
    local low = string.lower(senderName)
    if set[low] then
        return true
    end
    local base = string_match(low, "^([^%-]+)")
    return (base ~= nil and set[base] == true) or false
end

-- Returns (name, status): status is "OK" | "SECRET" | "UNKNOWN" (rejects UNKNOWNOBJECT / unresolved names, F3)
function GameAdapters.GetUnitNameSafe(unit)
    if type(_G.UnitName) ~= "function" then return nil, "UNKNOWN" end
    local ok, raw = pcall(_G.UnitName, unit)
    if not ok then return nil, "UNKNOWN" end
    if SafeAPI.IsSecret(raw) then return nil, "SECRET" end
    if type(raw) ~= "string" or raw == "" then return nil, "UNKNOWN" end
    local unk = _G.UNKNOWNOBJECT
    if (type(unk) == "string" and raw == unk) or raw == "알 수 없음" or raw == "Unknown" then
        return nil, "UNKNOWN"
    end
    return raw, "OK"
end

function GameAdapters.IsUnitPlayer(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" then return false end
    if unit == "player" then return true end
    if type(_G.UnitIsUnit) == "function" then
        local v = SafeAPI.SafeRead(_G.UnitIsUnit, unit, "player")
        if v ~= UNAVAILABLE then
            return IsTruthy(v)
        end
    end
    return false
end

function GameAdapters.IsChatMessagingLocked()
    if C_ChatInfo and type(C_ChatInfo.InChatMessagingLockdown) == "function" then
        local v = SafeAPI.SafeRead(C_ChatInfo.InChatMessagingLockdown)
        if v == UNAVAILABLE then
            return true
        end
        return IsTruthy(v)
    end
    return false
end

local ALLOWED_CHAT_CHANNELS = {
    PARTY = true,
    RAID = true,
    RAID_WARNING = true,
    INSTANCE_CHAT = true,
    GUILD = true,
    OFFICER = true,
    WHISPER = true,
}

local function TruncateUtf8Bytes(s, maxBytes)
    if #s <= maxBytes then
        return s
    end
    local cut = maxBytes
    while cut > 0 do
        local b = string.byte(s, cut + 1)
        if not b or b < 128 or b >= 192 then
            break
        end
        cut = cut - 1
    end
    return string.sub(s, 1, cut)
end

function GameAdapters.SendChatSafe(msg, channel, target)
    if SafeAPI.InCombat() or GameAdapters.IsChatMessagingLocked() then
        return false, "LOCKED"
    end
    if SafeAPI.IsSecret(msg) or type(msg) ~= "string" or msg == "" then
        return false, "INVALID_MSG"
    end
    local clean = string.gsub(msg, "[|%c]", "")
    if clean == "" then
        return false, "INVALID_MSG"
    end
    if #clean > 255 then
        clean = TruncateUtf8Bytes(clean, 255)
    end
    local ch = (type(channel) == "string" and channel ~= "") and string.upper(channel) or "PARTY"
    if not ALLOWED_CHAT_CHANNELS[ch] then
        return false, "DISALLOWED_CHANNEL"
    end
    local safeTarget = target
    if ch == "WHISPER" then
        if SafeAPI.IsSecret(target) or type(target) ~= "string" or target == "" then
            return false, "INVALID_TARGET"
        end
        if string.find(target, "[|%c%s/]") then
            return false, "INVALID_TARGET"
        end
    elseif safeTarget ~= nil then
        if SafeAPI.IsSecret(safeTarget) or type(safeTarget) ~= "string" or string.find(safeTarget, "[|%c%s/]") then
            return false, "INVALID_TARGET"
        end
    end
    if C_ChatInfo and type(C_ChatInfo.SendChatMessage) == "function" then
        local ok = pcall(C_ChatInfo.SendChatMessage, clean, ch, nil, safeTarget)
        return ok and true or false, ok and "SENT" or "FAILED"
    end
    if type(_G.SendChatMessage) == "function" then
        local ok = pcall(_G.SendChatMessage, clean, ch, nil, safeTarget)
        return ok and true or false, ok and "SENT" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

function GameAdapters.DoEmoteSafe(token, target)
    if SafeAPI.InCombat() or GameAdapters.IsChatMessagingLocked() then
        return false, "LOCKED"
    end
    if SafeAPI.IsSecret(token) or type(token) ~= "string" or token == "" or not string_match(token, "^[A-Z0-9_]+$") then
        return false, "INVALID_TOKEN"
    end
    if target ~= nil then
        if SafeAPI.IsSecret(target) or type(target) ~= "string" or target == "" or string.find(target, "[|%c%s/]") then
            return false, "INVALID_TARGET"
        end
    end
    if type(_G.DoEmote) ~= "function" then
        return false, "UNSUPPORTED"
    end
    local ok = pcall(_G.DoEmote, token, target)
    return ok and true or false, ok and "SENT" or "FAILED"
end

-- ============================================================================
-- v6.11.0 Party Quick Toolbar Safe Action Adapters (Marks / ReadyCheck / Reset / Quest Share)
-- ============================================================================

function GameAdapters.CanLeadPartyTools()
    if type(_G.UnitIsGroupLeader) == "function" then
        local ld = SafeAPI.SafeRead(_G.UnitIsGroupLeader, "player")
        if ld ~= UNAVAILABLE and IsTruthy(ld) then
            return true
        end
    end
    if type(_G.UnitIsGroupAssistant) == "function" then
        local asst = SafeAPI.SafeRead(_G.UnitIsGroupAssistant, "player")
        if asst ~= UNAVAILABLE and IsTruthy(asst) then
            return true
        end
    end
    return false
end

function GameAdapters.SetTargetRaidMarkSafe(markIndex)
    if type(markIndex) ~= "number" or markIndex ~= markIndex or markIndex < 0 or markIndex > 8 or math.floor(markIndex) ~= markIndex then
        return false, "INVALID_MARK"
    end
    if type(_G.SetRaidTarget) ~= "function" then
        return false, "UNSUPPORTED"
    end
    if GameAdapters.IsInRaidSafe() and not GameAdapters.CanLeadPartyTools() then
        return false, "NOT_LEADER"
    end
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, "target")
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return false, "NO_TARGET"
        end
    end
    local ok = pcall(_G.SetRaidTarget, "target", markIndex)
    return ok == true, ok and "OK" or "FAILED"
end

function GameAdapters.DoReadyCheckSafe()
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if not GameAdapters.IsInGroupSafe() then
        return false, "NOT_IN_GROUP"
    end
    if not GameAdapters.CanLeadPartyTools() then
        return false, "NOT_LEADER"
    end
    if type(_G.DoReadyCheck) ~= "function" then
        return false, "UNSUPPORTED"
    end
    local ok = pcall(_G.DoReadyCheck)
    return ok == true, ok and "OK" or "FAILED"
end

function GameAdapters.ResetInstancesSafe()
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if type(_G.IsInInstance) == "function" then
        local okI, inInst = pcall(_G.IsInInstance)
        if okI and (not SafeAPI.IsSecret(inInst)) and inInst == true then
            return false, "IN_INSTANCE"
        end
    end
    if GameAdapters.IsInGroupSafe() and not GameAdapters.CanLeadPartyTools() then
        return false, "NOT_LEADER"
    end
    if type(_G.ResetInstances) ~= "function" then
        return false, "UNSUPPORTED"
    end
    local ok = pcall(_G.ResetInstances)
    return ok == true, ok and "OK" or "FAILED"
end

function GameAdapters.ShareActiveQuestsSafe()
    if SafeAPI.InCombat() then
        return false, 0, "IN_COMBAT"
    end
    if not GameAdapters.IsInGroupSafe() then
        return false, 0, "NOT_IN_GROUP"
    end
    if type(_G.SelectQuestLogEntry) ~= "function" or type(_G.GetQuestLogPushable) ~= "function" or type(_G.QuestLogPushQuest) ~= "function" then
        return false, 0, "UNSUPPORTED"
    end
    local num = nil
    if C_QuestLog and type(C_QuestLog.GetNumQuestLogEntries) == "function" then
        num = SafeAPI.SafeRead(C_QuestLog.GetNumQuestLogEntries)
    elseif type(_G.GetNumQuestLogEntries) == "function" then
        local okN, n = pcall(_G.GetNumQuestLogEntries)
        if okN and (not SafeAPI.IsSecret(n)) then num = n end
    end
    if num == nil or num == UNAVAILABLE or type(num) ~= "number" or num <= 0 then
        return false, 0, "EMPTY"
    end
    local prevSel = nil
    if type(_G.GetQuestLogSelection) == "function" then
        local ps = SafeAPI.SafeRead(_G.GetQuestLogSelection)
        if ps ~= UNAVAILABLE and type(ps) == "number" and ps > 0 then
            prevSel = ps
        end
    end
    local shared = 0
    local cap = (num > 40) and 40 or math.floor(num)
    for i = 1, cap do
        local isHeader = false
        if C_QuestLog and type(C_QuestLog.GetInfo) == "function" then
            local info = SafeAPI.SafeRead(C_QuestLog.GetInfo, i)
            if info == UNAVAILABLE or type(info) ~= "table" or ((not SafeAPI.IsSecret(info.isHeader)) and info.isHeader == true) then
                isHeader = true
            end
        end
        if not isHeader then
            local okSel = pcall(_G.SelectQuestLogEntry, i)
            if okSel then
                local pushable = SafeAPI.SafeRead(_G.GetQuestLogPushable)
                if pushable ~= UNAVAILABLE and IsTruthy(pushable) then
                    if pcall(_G.QuestLogPushQuest) then
                        shared = shared + 1
                        if shared >= 10 then
                            break
                        end
                    end
                end
            end
        end
    end
    if prevSel then
        pcall(_G.SelectQuestLogEntry, prevSel)
    end
    return shared > 0, shared, (shared > 0) and "OK" or "NONE_PUSHABLE"
end

-- Opens WoW chat input pre-filled with `/w <sender> <prefill>` without auto-sending (zero spam, zero taint).
-- Strictly verifies the active chat edit box received the exact draft (supporting both Blizzard FrameXML deferred
-- setText=1/text=draft and immediate GetText()==draft); fails closed so caller opens CopyPasteModal if unverified.
function GameAdapters.OpenWhisperDraftSafe(sender, prefillText)
    if SafeAPI.IsSecret(sender) or type(sender) ~= "string" or sender == "" then
        return false, "INVALID_SENDER"
    end
    if SafeAPI.IsSecret(prefillText) then
        return false, "SECRET_TEXT"
    end
    local cleanSender = string.gsub(sender, "[|%c]", "")
    if cleanSender == "" or string.find(cleanSender, "[%s/]") then
        return false, "INVALID_SENDER"
    end
    local msg = (type(prefillText) == "string" and prefillText ~= "") and string.gsub(prefillText, "[|%c]", "") or ""
    msg = string.gsub(msg, "^%s*/+", "")
    local draft = "/w " .. cleanSender .. " " .. msg
    if type(_G.ChatFrame_OpenChat) ~= "function" or type(_G.ChatEdit_GetActiveWindow) ~= "function" then
        return false, "UNSUPPORTED"
    end
    local ok = pcall(_G.ChatFrame_OpenChat, draft)
    if not ok then
        return false, "OPEN_FAILED"
    end
    local edit = SafeAPI.SafeRead(_G.ChatEdit_GetActiveWindow)
    if type(edit) ~= "table" or edit == UNAVAILABLE then
        return false, "NOT_OPENED"
    end
    if (not SafeAPI.IsSecret(edit.setText)) and edit.setText == 1
        and (not SafeAPI.IsSecret(edit.text)) and edit.text == draft
    then
        return true, "OPENED"
    end
    if type(edit.GetText) == "function" then
        local okT, txt = pcall(edit.GetText, edit)
        if okT and (not SafeAPI.IsSecret(txt)) and type(txt) == "string" and txt == draft then
            return true, "OPENED"
        end
    end
    return false, "DRAFT_MISMATCH"
end

-- G4/G5: Safe channel join, dynamic channel index lookup, & chat font size
function GameAdapters.GetChannelIndexByNameSafe(channelName)
    if type(channelName) ~= "string" or channelName == "" then return nil end
    if type(_G.GetChannelName) == "function" then
        local ok, idx = pcall(_G.GetChannelName, channelName)
        if ok and (not SafeAPI.IsSecret(idx)) and type(idx) == "number" and idx > 0 then
            return idx
        end
    end
    return nil
end

function GameAdapters.JoinChannelSafe(channelName)
    if SafeAPI.InCombat() or SafeAPI.IsSecret(channelName) or type(channelName) ~= "string" or channelName == "" then
        return false, "INVALID_CHANNEL"
    end
    local clean = string.gsub(channelName, "[|%c%s]", "")
    if clean == "" or #clean > 64 then
        return false, "INVALID_CHANNEL"
    end
    if type(_G.JoinPermanentChannel) == "function" then
        return pcall(_G.JoinPermanentChannel, clean) and true or false
    end
    if type(_G.JoinChannelByName) == "function" then
        return pcall(_G.JoinChannelByName, clean) and true or false
    end
    return false
end

function GameAdapters.SetChatFontSizeSafe(size)
    if SafeAPI.InCombat() then return false, "IN_COMBAT" end
    local sz = tonumber(size)
    if not sz or sz < 10 or sz > 24 then return false, "INVALID_SIZE" end
    local applied = 0
    local maxW = _G.NUM_CHAT_WINDOWS or 10
    for i = 1, maxW do
        local cf = _G["ChatFrame" .. tostring(i)]
        if cf then
            if type(_G.FCF_SetChatWindowFontSize) == "function" then
                if pcall(_G.FCF_SetChatWindowFontSize, nil, cf, sz) then applied = applied + 1 end
            elseif type(cf.SetFont) == "function" and type(cf.GetFont) == "function" then
                local ok, p, _, fl = pcall(cf.GetFont, cf)
                if ok and type(p) == "string" and pcall(cf.SetFont, cf, p, sz, fl or "") then
                    applied = applied + 1
                end
            end
        end
    end
    return applied > 0, applied
end

-- v6.8 ChatSuite Safe 1.60.1 Social / Chat APIs (Fail-Closed & Zero-Taint)
function GameAdapters.IsEventValidSafe(eventName)
    if type(eventName) ~= "string" or eventName == "" then
        return false
    end
    if C_EventUtils and type(C_EventUtils.IsEventValid) == "function" then
        local ok, valid = pcall(C_EventUtils.IsEventValid, eventName)
        if not ok or SafeAPI.IsSecret(valid) then
            return false
        end
        return valid == true
    end
    return true
end

function GameAdapters.AddChatEventFilterSafe(eventName, filterFn)
    if type(eventName) ~= "string" or eventName == "" or type(filterFn) ~= "function" then
        return false
    end
    local util = _G.ChatFrameUtil
    if type(util) == "table" and type(util.AddMessageEventFilter) == "function" then
        local ok = pcall(util.AddMessageEventFilter, eventName, filterFn)
        return ok and true or false
    end
    if type(_G.ChatFrame_AddMessageEventFilter) == "function" then
        local ok = pcall(_G.ChatFrame_AddMessageEventFilter, eventName, filterFn)
        return ok and true or false
    end
    return false
end

local registeredHyperlinks = {}

local function EscapeLuaPattern(s)
    return (string.gsub(s, "([%^%$%(%)%%%.%[%]%*%+%-%?])", "%%%1"))
end

function GameAdapters.RegisterAddonHyperlinkSafe(prefix, onClick)
    if SafeAPI.IsSecret(prefix) or type(prefix) ~= "string" or prefix == "" or type(onClick) ~= "function" then
        return false
    end
    if registeredHyperlinks[prefix] then
        registeredHyperlinks[prefix] = onClick
        return true
    end
    local reg = _G.EventRegistry
    if type(reg) == "table" and type(reg.RegisterCallback) == "function" then
        registeredHyperlinks[prefix] = onClick
        local needle = "^addon:" .. EscapeLuaPattern(prefix) .. ":(.*)$"
        local ownerKey = "ForeverSuite:Hyperlink:" .. prefix
        local ok = pcall(reg.RegisterCallback, reg, "SetItemRef", function(_, link)
            if SafeAPI.IsSecret(link) or type(link) ~= "string" then
                return
            end
            local payload = string_match(link, needle)
            local cb = registeredHyperlinks[prefix]
            if type(payload) == "string" and payload ~= "" and type(cb) == "function" then
                pcall(cb, payload)
            end
        end, ownerKey)
        if not ok then
            registeredHyperlinks[prefix] = nil
        end
        return ok and true or false
    end
    return false
end

function GameAdapters.IsValidChatLineSafe(lineID)
    if SafeAPI.IsSecret(lineID) or type(lineID) ~= "number" or lineID <= 0 then
        return false
    end
    if C_ChatInfo and type(C_ChatInfo.IsValidChatLine) == "function" then
        local ok, valid = pcall(C_ChatInfo.IsValidChatLine, lineID)
        if not ok or SafeAPI.IsSecret(valid) then
            return nil
        end
        return valid == true
    end
    return nil
end

function GameAdapters.IsChatLineCensoredSafe(lineID)
    if SafeAPI.IsSecret(lineID) or type(lineID) ~= "number" or lineID <= 0 then
        return false
    end
    if C_ChatInfo and type(C_ChatInfo.IsChatLineCensored) == "function" then
        local ok, cens = pcall(C_ChatInfo.IsChatLineCensored, lineID)
        if not ok or SafeAPI.IsSecret(cens) then
            return false
        end
        return cens == true
    end
    return false
end

function GameAdapters.GetChatLineByIDSafe(lineID)
    if SafeAPI.IsSecret(lineID) or type(lineID) ~= "number" or lineID <= 0 then
        return nil, nil, nil, false
    end
    if not C_ChatInfo then
        return nil, nil, nil, false
    end
    local function readField(fn)
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn, lineID)
        if (not ok) or SafeAPI.IsSecret(v) or type(v) ~= "string" or v == "" then
            return nil
        end
        return v
    end
    local text = readField(C_ChatInfo.GetChatLineText)
    local sender = readField(C_ChatInfo.GetChatLineSenderName)
    local guid = readField(C_ChatInfo.GetChatLineSenderGUID)
    local censored = GameAdapters.IsChatLineCensoredSafe(lineID)
    return text, sender, guid, censored
end

function GameAdapters.IsFriendlyGuidSafe(guid, flag)
    if (not SafeAPI.IsSecret(flag)) and (flag == "GM" or flag == "DEV") then
        return true
    end
    if SafeAPI.IsSecret(guid) or type(guid) ~= "string" or guid == "" then
        return false
    end
    if C_BattleNet and type(C_BattleNet.GetGameAccountInfoByGUID) == "function" then
        local ok, info = pcall(C_BattleNet.GetGameAccountInfoByGUID, guid)
        if ok and (not SafeAPI.IsSecret(info)) and info ~= nil then
            return true
        end
    end
    if C_FriendList and type(C_FriendList.IsFriend) == "function" then
        local ok, res = pcall(C_FriendList.IsFriend, guid)
        if ok and (not SafeAPI.IsSecret(res)) and IsTruthy(res) then
            return true
        end
    end
    if type(_G.IsGuildMember) == "function" then
        local ok, res = pcall(_G.IsGuildMember, guid)
        if ok and (not SafeAPI.IsSecret(res)) and IsTruthy(res) then
            return true
        end
    end
    if C_PartyInfo and type(C_PartyInfo.IsGUIDInGroup) == "function" then
        local ok, res = pcall(C_PartyInfo.IsGUIDInGroup, guid)
        if ok and (not SafeAPI.IsSecret(res)) and IsTruthy(res) then
            return true
        end
    end
    return false
end

function GameAdapters.SetEditBoxAltArrowsSafe(enableDirectArrows)
    if SafeAPI.InCombat() then
        return false
    end
    local maxW = _G.NUM_CHAT_WINDOWS or 10
    local applied = 0
    for i = 1, maxW do
        local eb = _G["ChatFrame" .. tostring(i) .. "EditBox"]
        if type(eb) == "table" and type(eb.SetAltArrowKeyMode) == "function" then
            if pcall(eb.SetAltArrowKeyMode, eb, not (enableDirectArrows == true)) then
                applied = applied + 1
            end
        end
    end
    return applied > 0
end

function GameAdapters.GetChatTypeColorSafe(chatType)
    if SafeAPI.IsSecret(chatType) or type(chatType) ~= "string" or chatType == "" then
        return nil
    end
    local tbl = _G.ChatTypeInfo
    local info = (type(tbl) == "table") and tbl[chatType] or nil
    if type(info) == "table" and type(info.r) == "number" and type(info.g) == "number" and type(info.b) == "number" then
        return { info.r, info.g, info.b }
    end
    return nil
end

function GameAdapters.GetPlayerNotFoundTemplateSafe()
    local tmpl = _G.ERR_CHAT_PLAYER_NOT_FOUND_S
    if (not SafeAPI.IsSecret(tmpl)) and type(tmpl) == "string" and tmpl ~= "" then
        return tmpl
    end
    return "'%s'"
end

-- A2: Sends ONE alt-mail batch (<= 12 items) via native SendMail (hardware-click OOC only, strictly Fail-Closed).
-- CRITICAL: Refuses unless SendMailFrame (Tab 2) is shown+visible, cursor is empty, and GetSendMailItem verifies exact (itemID, count) multiset!
function GameAdapters.SendAltMailBatchSafe(batch)
    if SafeAPI.InCombat() then return false, "IN_COMBAT" end
    if type(batch) ~= "table" or type(batch.recipient) ~= "string" or batch.recipient == ""
        or type(batch.items) ~= "table" or #batch.items == 0
    then
        return false, "INVALID_BATCH"
    end
    -- Defense-in-depth (MAIL-REALM-01): reject explicit cross-realm recipient (Name-OtherRealm).
    -- Uses GetVerifiedRealm() (NEVER falls back to hardcoded "ForeverKR" when realm APIs fail!).
    local recRealm = batch.recipient:match("^[^%-]+%-(.+)$")
    if recRealm and recRealm ~= "" then
        local curRealm = (type(SafeAPI.GetVerifiedRealm) == "function") and SafeAPI.GetVerifiedRealm() or nil
        if type(curRealm) ~= "string" or curRealm == "" then
            return false, "CROSS_REALM_REJECTED"
        end
        local recNorm = string.lower(recRealm:gsub("%s+", ""))
        local curNorm = string.lower(curRealm:gsub("%s+", ""))
        if recNorm ~= curNorm then
            return false, "CROSS_REALM_REJECTED"
        end
    end
    local smf = _G.SendMailFrame
    if not (type(smf) == "table" and type(smf.IsShown) == "function") then
        return false, "SEND_TAB_REQUIRED"
    end
    local isSendShown = SafeAPI.SafeRead(smf.IsShown, smf)
    if isSendShown == UNAVAILABLE or (not IsTruthy(isSendShown)) then
        return false, "SEND_TAB_REQUIRED"
    end
    if type(smf.IsVisible) == "function" then
        local isSendVisible = SafeAPI.SafeRead(smf.IsVisible, smf)
        if isSendVisible == UNAVAILABLE or (not IsTruthy(isSendVisible)) then
            return false, "SEND_TAB_REQUIRED"
        end
    end
    local mf = _G.MailFrame
    if type(mf) == "table" and type(mf.IsShown) == "function" then
        local mfShown = SafeAPI.SafeRead(mf.IsShown, mf)
        if mfShown == UNAVAILABLE or (not IsTruthy(mfShown)) then
            return false, "SEND_TAB_REQUIRED"
        end
    end
    -- Fail-Closed: require GetCursorInfo, GetSendMailItem, SendMail, and Container APIs
    if type(_G.GetCursorInfo) ~= "function" then
        return false, "CURSOR_API_UNAVAILABLE"
    end
    local cType = SafeAPI.SafeRead(_G.GetCursorInfo)
    if cType == UNAVAILABLE or cType ~= nil then
        return false, "CURSOR_BUSY"
    end
    if type(_G.SendMail) ~= "function" then
        return false, "MAIL_API_UNAVAILABLE"
    end
    if type(_G.GetSendMailItem) ~= "function" then
        return false, "MAIL_VERIFY_API_UNAVAILABLE"
    end
    local useItem = (_G.C_Container and type(_G.C_Container.UseContainerItem) == "function")
        and _G.C_Container.UseContainerItem or nil
    local getInfo = (_G.C_Container and type(_G.C_Container.GetContainerItemInfo) == "function")
        and _G.C_Container.GetContainerItemInfo or nil
    if type(useItem) ~= "function" or type(getInfo) ~= "function" then
        return false, "CONTAINER_API_UNAVAILABLE"
    end
    if type(_G.GetSendMailMoney) == "function" then
        local sm = SafeAPI.SafeRead(_G.GetSendMailMoney)
        if sm == UNAVAILABLE or (type(sm) == "number" and sm > 0) then
            return false, "SEND_MONEY_NOT_EMPTY"
        end
    end
    if type(_G.GetSendMailCOD) == "function" then
        local sc = SafeAPI.SafeRead(_G.GetSendMailCOD)
        if sc == UNAVAILABLE or (type(sc) == "number" and sc > 0) then
            return false, "SEND_COD_NOT_EMPTY"
        end
    end
    for s = 1, 12 do
        local okS, sName = pcall(_G.GetSendMailItem, s)
        if (not okS) or SafeAPI.IsSecret(sName) or (type(sName) == "string" and sName ~= "") then
            return false, "SEND_SLOTS_NOT_EMPTY"
        end
    end
    if type(_G.ClearSendMail) == "function" then
        pcall(_G.ClearSendMail)
    end
    local targetTotal = (#batch.items <= 12) and #batch.items or 12
    local expectedCounts = {} -- key = itemID .. ":" .. count -> remaining expected slots
    local attempted = 0
    for i = 1, targetTotal do
        local it = batch.items[i]
        if type(it) ~= "table" or type(it.bag) ~= "number" or type(it.slot) ~= "number" or type(it.itemID) ~= "number" then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "INVALID_BATCH_ITEM"
        end
        -- Live slot re-verification immediately before attaching (Fail-Closed on mismatch, locked, or bound)
        local live = SafeAPI.SafeRead(getInfo, it.bag, it.slot)
        if live == UNAVAILABLE or type(live) ~= "table"
            or SafeAPI.IsSecret(live.itemID) or live.itemID ~= it.itemID
            or SafeAPI.IsSecret(live.isLocked) or live.isLocked == true
            or SafeAPI.IsSecret(live.isBound) or live.isBound ~= false
        then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "SLOT_MISMATCH"
        end
        local liveCnt = (not SafeAPI.IsSecret(live.stackCount) and type(live.stackCount) == "number" and live.stackCount > 0)
            and live.stackCount or (it.count or 1)
        local ok = pcall(useItem, it.bag, it.slot)
        if not ok then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "ATTACH_CALL_FAILED"
        end
        attempted = attempted + 1
        local k = tostring(it.itemID) .. ":" .. tostring(liveCnt)
        expectedCounts[k] = (expectedCounts[k] or 0) + 1
    end
    if attempted ~= targetTotal or attempted <= 0 then
        if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
        return false, "PARTIAL_ATTACH_ABORTED"
    end
    -- Strict multiset verification of ALL 12 send mail slots against planned (itemID, stackCount)
    local actualCounts = {}
    local verifiedAttached = 0
    for s = 1, 12 do
        local okS, sName, sItemID, _, sCount = pcall(_G.GetSendMailItem, s)
        if not okS then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "ATTACH_VERIFY_FAILED"
        end
        if SafeAPI.IsSecret(sName) or SafeAPI.IsSecret(sItemID) or SafeAPI.IsSecret(sCount) then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "ATTACH_VERIFY_SECRET"
        end
        if type(sName) == "string" and sName ~= "" then
            if type(sItemID) ~= "number" or sItemID <= 0 or type(sCount) ~= "number" or sCount <= 0 then
                if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
                return false, "ATTACH_METADATA_MISMATCH"
            end
            verifiedAttached = verifiedAttached + 1
            local k = tostring(sItemID) .. ":" .. tostring(sCount)
            actualCounts[k] = (actualCounts[k] or 0) + 1
        end
    end
    if verifiedAttached ~= attempted then
        if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
        return false, "ATTACH_COUNT_MISMATCH"
    end
    for k, expN in pairs(expectedCounts) do
        if actualCounts[k] ~= expN then
            if type(_G.ClearSendMail) == "function" then pcall(_G.ClearSendMail) end
            return false, "ATTACH_ITEM_MISMATCH"
        end
    end
    local okSend = pcall(_G.SendMail, batch.recipient, batch.subject or "ForeverSuite", "")
    if not okSend then
        return false, "SEND_FAILED"
    end
    return true, verifiedAttached
end

-- B1: Secret-safe book title reader on ITEM_TEXT_BEGIN.
function GameAdapters.GetOpenBookTitleSafe()
    if type(_G.ItemTextGetItem) ~= "function" then return nil end
    local raw = SafeAPI.SafeRead(_G.ItemTextGetItem)
    if raw == UNAVAILABLE or type(raw) ~= "string" or raw == "" then
        return nil
    end
    return raw
end

-- B2: Secret-safe merchant item list reader for affordability shading (prefers C_MerchantFrame.GetItemInfo;
--     falls back to legacy GetMerchantItemInfo using the exact 8th return value extendedCost; Fail-Closed on unreadable fields).
function GameAdapters.ScanMerchantItemsSafe()
    local hasModern = _G.C_MerchantFrame and type(_G.C_MerchantFrame.GetItemInfo) == "function"
    local hasLegacy = type(_G.GetMerchantItemInfo) == "function"
    if type(_G.GetMerchantNumItems) ~= "function" or (not hasModern and not hasLegacy) then
        return {}
    end
    local n = SafeAPI.SafeRead(_G.GetMerchantNumItems)
    if n == UNAVAILABLE or type(n) ~= "number" or n <= 0 then
        return {}
    end
    local out = {}
    for i = 1, n do
        local ok, name, price, extendedCost = false, nil, nil, nil
        if hasModern then
            local info = SafeAPI.SafeRead(_G.C_MerchantFrame.GetItemInfo, i)
            if info ~= UNAVAILABLE and type(info) == "table" then
                ok = true
                name = info.name
                price = info.price
                extendedCost = info.hasExtendedCost
            end
        elseif hasLegacy then
            -- Legacy GetMerchantItemInfo(i) returns: name, texture, price, stackCount, numAvailable, isPurchasable, isUsable, extendedCost
            local okL, lName, _, lPrice, _, _, _, _, lExt = pcall(_G.GetMerchantItemInfo, i)
            if okL then
                ok = true
                name = lName
                price = lPrice
                extendedCost = lExt
            end
        end
        if ok and (not SafeAPI.IsSecret(name)) then
            local currencies = {}
            local priceUnknown = SafeAPI.IsSecret(price) or type(price) ~= "number"
            local hasExt = (not SafeAPI.IsSecret(extendedCost)) and IsTruthy(extendedCost)
            if priceUnknown or SafeAPI.IsSecret(extendedCost) then
                currencies[1] = { id = "__unknown__", need = 1 }
            elseif hasExt then
                local resolvedAny = false
                if type(_G.GetMerchantItemCostInfo) == "function" and type(_G.GetMerchantItemCostItem) == "function" then
                    local okC, itemCount = pcall(_G.GetMerchantItemCostInfo, i)
                    if okC and (not SafeAPI.IsSecret(itemCount)) and type(itemCount) == "number" and itemCount > 0 then
                        for cIdx = 1, itemCount do
                            local okCI, _, val, link = pcall(_G.GetMerchantItemCostItem, i, cIdx)
                            if okCI and (not SafeAPI.IsSecret(val)) and type(val) == "number" and val > 0 then
                                local cid = "__unknown__"
                                if (not SafeAPI.IsSecret(link)) and type(link) == "string" then
                                    local iid = tonumber(string_match(link, "item:(%d+)"))
                                    local curId = tonumber(string_match(link, "currency:(%d+)"))
                                    if iid then
                                        cid = iid
                                    elseif curId then
                                        cid = "cur:" .. tostring(curId)
                                    end
                                end
                                currencies[#currencies + 1] = { id = cid, need = val }
                                resolvedAny = true
                            else
                                currencies[#currencies + 1] = { id = "__unknown__", need = 1 }
                                resolvedAny = true
                            end
                        end
                    end
                end
                if not resolvedAny then
                    currencies[1] = { id = "__unknown__", need = 1 }
                end
            end
            out[#out + 1] = {
                index = i,
                name = type(name) == "string" and name or "",
                price = (not priceUnknown) and price or 0,
                currencies = currencies,
            }
        end
    end
    return out
end

function GameAdapters.BuildMerchantOwnedCurrencyMap(merchantItems, bagCounts)
    local owned = {}
    if type(bagCounts) == "table" then
        for k, v in pairs(bagCounts) do
            owned[k] = v
        end
    end
    for i = 1, #(merchantItems or {}) do
        local m = merchantItems[i]
        if type(m) == "table" and type(m.currencies) == "table" then
            for j = 1, #m.currencies do
                local cid = m.currencies[j].id
                if type(cid) == "number" and owned[cid] == nil then
                    owned[cid] = 0
                end
                -- Non-item cur:* tokens intentionally remain nil -> Fail-Closed UNKNOWN on 1.60.1
            end
        end
    end
    return owned
end
