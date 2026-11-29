-- Module: Api/Adapters/Spell.lua
-- Responsibility: Strangler Fig adapter slice (Spell) attached to ns.Api.GameAdapters.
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

function GameAdapters.AcceptQuestSafe()
    if type(_G.QuestFlagsPVP) ~= "function" then
        return false, "PVP_CHECK_UNAVAILABLE"
    end
    local isPvp = SafeAPI.SafeRead(_G.QuestFlagsPVP)
    if isPvp == UNAVAILABLE or IsTruthy(isPvp) then
        return false, "PVP_FLAG_CONFIRM_REQUIRED"
    end
    if type(_G.AcceptQuest) == "function" then
        local ok = pcall(_G.AcceptQuest)
        return ok and true or false, ok and "ACCEPTED" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

function GameAdapters.CompleteQuestSafe()
    if type(_G.GetQuestMoneyToGet) == "function" then
        local reqMoney = SafeAPI.SafeRead(_G.GetQuestMoneyToGet)
        if reqMoney == UNAVAILABLE or (type(reqMoney) == "number" and reqMoney > 0) then
            return false, "MONEY_CONFIRM_REQUIRED"
        end
    end
    if type(_G.GetNumQuestItems) == "function" then
        local reqItems = SafeAPI.SafeRead(_G.GetNumQuestItems)
        if reqItems == UNAVAILABLE or (type(reqItems) == "number" and reqItems > 0) then
            return false, "ITEM_DONATION_CONFIRM_REQUIRED"
        end
    end
    if type(_G.IsQuestCompletable) == "function" then
        local completable = SafeAPI.SafeRead(_G.IsQuestCompletable)
        if completable == UNAVAILABLE or not IsTruthy(completable) then
            return false, "NOT_COMPLETABLE"
        end
    end
    if type(_G.CompleteQuest) == "function" then
        local ok = pcall(_G.CompleteQuest)
        return ok and true or false, ok and "COMPLETED" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

function GameAdapters.TurnInQuestSafe()
    if type(_G.GetQuestMoneyToGet) == "function" then
        local reqMoney = SafeAPI.SafeRead(_G.GetQuestMoneyToGet)
        if reqMoney == UNAVAILABLE or (type(reqMoney) == "number" and reqMoney > 0) then
            return false, "MONEY_CONFIRM_REQUIRED"
        end
    end
    -- Fail-closed on GetNumQuestChoices: must be a readable number <= 1
    if type(_G.GetNumQuestChoices) ~= "function" then
        return false, "CHOICES_UNAVAILABLE"
    end
    local choices = SafeAPI.SafeRead(_G.GetNumQuestChoices)
    if choices == UNAVAILABLE or type(choices) ~= "number" then
        return false, "CHOICES_UNAVAILABLE"
    end
    if choices > 1 then
        return false, "MULTIPLE_CHOICES"
    end
    if type(_G.GetQuestReward) == "function" then
        local ok = pcall(_G.GetQuestReward, 1)
        return ok and true or false, ok and "TURNED_IN" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

function GameAdapters.ToggleQuestWatchSafe(questID, currentlyWatched)
    if SafeAPI.InCombat() or type(questID) ~= "number" or questID <= 0 or not C_QuestLog then
        return false
    end
    if currentlyWatched then
        if type(C_QuestLog.RemoveQuestWatch) == "function" then
            return pcall(C_QuestLog.RemoveQuestWatch, questID) and true or false
        end
    else
        if type(C_QuestLog.AddQuestWatch) == "function" then
            return pcall(C_QuestLog.AddQuestWatch, questID) and true or false
        end
    end
    return false
end

function GameAdapters.InsertQuestChatLink(questID)
    if type(questID) ~= "number" or questID <= 0 or type(_G.GetQuestLink) ~= "function" then
        return false
    end
    local link = SafeAPI.SafeRead(_G.GetQuestLink, questID)
    if link == UNAVAILABLE or type(link) ~= "string" or link == "" then
        return false
    end
    if type(_G.ChatEdit_InsertLink) == "function" then
        local ok, res = pcall(_G.ChatEdit_InsertLink, link)
        if ok and res ~= false then return true end
    end
    local edit = (type(_G.ChatEdit_GetActiveWindow) == "function") and SafeAPI.SafeRead(_G.ChatEdit_GetActiveWindow) or nil
    if edit and edit ~= UNAVAILABLE and type(edit.Insert) == "function" then
        return pcall(edit.Insert, edit, link) and true or false
    end
    return false
end

-- Tri-state quest completion check: true (completed), false (not completed), nil (unavailable/secret).
function GameAdapters.IsQuestCompleted(questID)
    if type(questID) ~= "number" or questID <= 0 then return nil end
    if C_QuestLog and type(C_QuestLog.IsQuestFlaggedCompleted) == "function" then
        local v = SafeAPI.SafeRead(C_QuestLog.IsQuestFlaggedCompleted, questID)
        if v == UNAVAILABLE then return nil end
        return IsTruthy(v)
    end
    return nil
end

function GameAdapters.GetKnownSpellSet(spellIDs)
    local set = {}
    for _, sid in ipairs(spellIDs or {}) do
        if type(sid) == "number" and sid > 0 then
            local k = UNAVAILABLE
            if C_Spell and type(C_Spell.IsSpellKnown) == "function" then
                k = SafeAPI.SafeRead(C_Spell.IsSpellKnown, sid)
            elseif type(_G.IsPlayerSpell) == "function" then
                k = SafeAPI.SafeRead(_G.IsPlayerSpell, sid)
            end
            if k ~= UNAVAILABLE and IsTruthy(k) then
                set[sid] = true
            end
        end
    end
    return set
end

function GameAdapters.GetSpellName(spellID)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Spell.GetSpellInfo, spellID)
        if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.name) and type(info.name) == "string" then
            return info.name
        end
    end
    return nil
end

function GameAdapters.GetSpellIconSafe(spellID)
    if SafeAPI.IsSecret(spellID) or type(spellID) ~= "number" or spellID <= 0 then
        return nil
    end
    if C_Spell and type(C_Spell.GetSpellInfo) == "function" then
        local info = SafeAPI.SafeRead(C_Spell.GetSpellInfo, spellID)
        if info ~= UNAVAILABLE and type(info) == "table" and not SafeAPI.IsSecret(info.iconID) then
            if type(info.iconID) == "number" or (type(info.iconID) == "string" and info.iconID ~= "") then
                return info.iconID
            end
        end
    end
    return nil
end

-- I3: Spell-based target range check (C_Spell.IsSpellInRange)
function GameAdapters.IsSpellInRangeSafe(spellID, unit)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.IsSpellInRange) == "function" then
        local v = SafeAPI.SafeRead(C_Spell.IsSpellInRange, spellID, unit or "target")
        if v == UNAVAILABLE then return nil end
        return IsTruthy(v)
    end
    return nil
end

-- I6: Spell cooldown reader (C_Spell.GetSpellCooldown, secret-safe)
function GameAdapters.GetSpellCooldownSafe(spellID)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.GetSpellCooldown) == "function" then
        local cd = SafeAPI.SafeRead(C_Spell.GetSpellCooldown, spellID)
        if cd ~= UNAVAILABLE and type(cd) == "table"
            and (not SafeAPI.IsSecret(cd.startTime)) and (not SafeAPI.IsSecret(cd.duration))
            and type(cd.startTime) == "number" and type(cd.duration) == "number"
        then
            local isEnabled = nil
            if not SafeAPI.IsSecret(cd.isEnabled) then
                isEnabled = IsTruthy(cd.isEnabled)
            end
            return cd.startTime, cd.duration, isEnabled
        end
    end
    return nil
end
