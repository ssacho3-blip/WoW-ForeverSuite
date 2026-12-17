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

-- P1-8: Unified Fail-Closed donation/cost guard shared by BOTH CompleteQuestSafe and TurnInQuestSafe
-- (checks required gold, required items, AND required currencies via GetNumQuestCurrencies / C_QuestOffer).
local function CheckQuestRequiredCostsSafe()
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
    if type(_G.GetNumQuestCurrencies) == "function" then
        local reqCur = SafeAPI.SafeRead(_G.GetNumQuestCurrencies)
        if reqCur == UNAVAILABLE or (type(reqCur) == "number" and reqCur > 0) then
            return false, "CURRENCY_DONATION_CONFIRM_REQUIRED"
        end
    end
    if _G.C_QuestOffer and type(_G.C_QuestOffer.GetQuestRequiredCurrencyInfo) == "function" then
        local reqCurInfo = SafeAPI.SafeRead(_G.C_QuestOffer.GetQuestRequiredCurrencyInfo, 1)
        if reqCurInfo == UNAVAILABLE or reqCurInfo ~= nil then
            return false, "CURRENCY_DONATION_CONFIRM_REQUIRED"
        end
    end
    return true, nil
end

function GameAdapters.CompleteQuestSafe()
    local okCost, costReason = CheckQuestRequiredCostsSafe()
    if not okCost then
        return false, costReason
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
    local okCost, costReason = CheckQuestRequiredCostsSafe()
    if not okCost then
        return false, costReason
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

function GameAdapters.GetSpellSubtextSafe(spellID)
    if SafeAPI.IsSecret(spellID) or type(spellID) ~= "number" or spellID <= 0 then
        return nil
    end
    if C_Spell and type(C_Spell.GetSpellSubtext) == "function" then
        local st = SafeAPI.SafeRead(C_Spell.GetSpellSubtext, spellID)
        if st ~= UNAVAILABLE and type(st) == "string" and not SafeAPI.IsSecret(st) and st ~= "" then
            return st
        end
    end
    return nil
end

-- Read-only scan of player's known spellbook spells with rank subtext (WoW 1.60.1 C_SpellBook APIs).
function GameAdapters.ScanKnownSpellBookSpells()
    local out = {}
    if not (C_SpellBook and type(C_SpellBook.GetNumSpellBookSkillLines) == "function"
        and type(C_SpellBook.GetSpellBookSkillLineInfo) == "function"
        and type(C_SpellBook.GetSpellBookItemInfo) == "function")
    then
        return out
    end
    local numLines = SafeAPI.SafeRead(C_SpellBook.GetNumSpellBookSkillLines)
    if numLines == UNAVAILABLE or type(numLines) ~= "number" or numLines <= 0 then
        return out
    end
    local playerBank = (_G.Enum and _G.Enum.SpellBookSpellBank and _G.Enum.SpellBookSpellBank.Player) or 0
    local spellType = (_G.Enum and _G.Enum.SpellBookItemType and _G.Enum.SpellBookItemType.Spell) or 1
    local seen = {}
    for lineIdx = 1, numLines do
        local line = SafeAPI.SafeRead(C_SpellBook.GetSpellBookSkillLineInfo, lineIdx)
        if line ~= UNAVAILABLE and type(line) == "table" and (not SafeAPI.IsSecret(line.shouldHide)) and not line.shouldHide then
            local offset = ((not SafeAPI.IsSecret(line.itemIndexOffset)) and tonumber(line.itemIndexOffset)) or 0
            local count = ((not SafeAPI.IsSecret(line.numSpellBookItems)) and tonumber(line.numSpellBookItems)) or 0
            for i = 1, count do
                local idx = offset + i
                local info = SafeAPI.SafeRead(C_SpellBook.GetSpellBookItemInfo, idx, playerBank)
                if info ~= UNAVAILABLE and type(info) == "table" and (not SafeAPI.IsSecret(info.isPassive)) and not info.isPassive then
                    local rawSid = (not SafeAPI.IsSecret(info.spellID)) and info.spellID or nil
                    local rawAid = (not SafeAPI.IsSecret(info.actionID)) and info.actionID or nil
                    local sid = tonumber(rawSid) or tonumber(rawAid)
                    local itemType = (not SafeAPI.IsSecret(info.itemType)) and info.itemType or nil
                    local isSpell = (itemType == spellType) or (itemType == "SPELL") or (itemType == nil)
                    if isSpell and sid and sid > 0 and not seen[sid] then
                        seen[sid] = true
                        local sName = GameAdapters.GetSpellName(sid)
                        local sSub = GameAdapters.GetSpellSubtextSafe(sid)
                        if (not sName or sName == "" or not sSub or sSub == "") and type(C_SpellBook.GetSpellBookItemName) == "function" then
                            local okN, bn, bsub = pcall(C_SpellBook.GetSpellBookItemName, idx, playerBank)
                            if okN then
                                if (not sName or sName == "") and type(bn) == "string" and not SafeAPI.IsSecret(bn) then sName = bn end
                                if (not sSub or sSub == "") and type(bsub) == "string" and not SafeAPI.IsSecret(bsub) then sSub = bsub end
                            end
                        end
                        if type(sName) == "string" and sName ~= "" then
                            out[#out + 1] = {
                                spellID = sid,
                                name = sName,
                                subtext = sSub or "",
                                skillLine = (type(line.name) == "string" and not SafeAPI.IsSecret(line.name)) and line.name or "",
                            }
                        end
                    end
                end
            end
        end
    end
    return out
end

-- Read-only scan of action bar slots 1..120 for spell actions.
function GameAdapters.ScanActionBarSpellSlots()
    local out = {}
    if type(_G.GetActionInfo) ~= "function" then
        return out
    end
    for slot = 1, 120 do
        local ok, actType, actID = pcall(_G.GetActionInfo, slot)
        if ok and not SafeAPI.IsSecret(actType) and not SafeAPI.IsSecret(actID)
            and actType == "spell" and type(actID) == "number" and actID > 0
        then
            local sName = GameAdapters.GetSpellName(actID)
            if type(sName) == "string" and sName ~= "" then
                out[#out + 1] = {
                    slot = slot,
                    spellID = actID,
                    name = sName,
                    subtext = GameAdapters.GetSpellSubtextSafe(actID) or "",
                }
            end
        end
    end
    return out
end

local function IsIntegralPositive(v)
    return type(v) == "number" and v == v and v >= 1 and math.floor(v) == v
end

-- Read-only secret-safe live action slot spellID reader (for ACTIONBAR_SLOT_CHANGED async verification).
function GameAdapters.GetActionSlotSpellID(slot)
    if not IsIntegralPositive(slot) or slot > 120 or type(_G.GetActionInfo) ~= "function" then
        return nil
    end
    local ok, actType, actID = pcall(_G.GetActionInfo, slot)
    if ok and (not SafeAPI.IsSecret(actType)) and (not SafeAPI.IsSecret(actID))
        and actType == "spell" and type(actID) == "number" and actID > 0
    then
        return actID
    end
    return nil
end

function GameAdapters.ClearCursorSafe()
    if type(_G.ClearCursor) == "function" then
        pcall(_G.ClearCursor)
        return true
    end
    return false
end

-- Out-of-combat Fail-Closed replacement of an action bar slot with a known higher-rank spell.
-- Revalidates live slot ownership (expectedCurrentSpellID), empty cursor, pickup confirmation (+ 4th-arg spellID check),
-- and returns UPGRADED (immediate) or PENDING_VERIFY (server async latency awaiting ACTIONBAR_SLOT_CHANGED).
function GameAdapters.UpgradeActionSlotSpellSafe(slot, expectedCurrentSpellID, targetSpellID)
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if not IsIntegralPositive(slot) or slot > 120 or not IsIntegralPositive(expectedCurrentSpellID) or not IsIntegralPositive(targetSpellID) then
        return false, "INVALID_ARGS"
    end
    if expectedCurrentSpellID == targetSpellID then
        return false, "ALREADY_CURRENT"
    end
    if not (C_Spell and type(C_Spell.PickupSpell) == "function" and type(_G.PlaceAction) == "function"
        and type(_G.GetActionInfo) == "function" and type(_G.GetCursorInfo) == "function")
    then
        return false, "API_UNAVAILABLE"
    end
    -- Revalidate live action bar slot still holds expectedCurrentSpellID (prevents stale overwrite!)
    local okCur, curType, curID = pcall(_G.GetActionInfo, slot)
    if (not okCur) or SafeAPI.IsSecret(curType) or SafeAPI.IsSecret(curID) or curType ~= "spell" or curID ~= expectedCurrentSpellID then
        return false, "SLOT_CHANGED"
    end
    -- Fail-closed if player is currently holding something on cursor
    if type(_G.GetCursorInfo) == "function" then
        local okC, cursorType = pcall(_G.GetCursorInfo)
        if (not okC) or SafeAPI.IsSecret(cursorType) or (cursorType ~= nil) then
            return false, "CURSOR_BUSY"
        end
    end
    if type(C_Spell.IsSpellKnown) == "function" then
        local known = SafeAPI.SafeRead(C_Spell.IsSpellKnown, targetSpellID)
        if known == UNAVAILABLE or not IsTruthy(known) then
            return false, "SPELL_NOT_KNOWN"
        end
    end
    local okPick = pcall(C_Spell.PickupSpell, targetSpellID)
    if not okPick then
        GameAdapters.ClearCursorSafe()
        return false, "PICKUP_FAILED"
    end
    if type(_G.GetCursorInfo) == "function" then
        local okP, pType, pSlotIdx, _, pSpellID = pcall(_G.GetCursorInfo)
        if (not okP) or SafeAPI.IsSecret(pType) or pType ~= "spell" then
            GameAdapters.ClearCursorSafe()
            return false, "PICKUP_UNCONFIRMED"
        end
        if SafeAPI.IsSecret(pSpellID) or SafeAPI.IsSecret(pSlotIdx) then
            GameAdapters.ClearCursorSafe()
            return false, "PICKUP_UNCONFIRMED"
        end
        local resolvedCursorSpellID = (type(pSpellID) == "number" and pSpellID > 0) and pSpellID or nil
        if (not resolvedCursorSpellID) and type(pSlotIdx) == "number" and pSlotIdx > 0
            and C_SpellBook and type(C_SpellBook.GetSpellBookItemInfo) == "function"
        then
            local playerBank = (_G.Enum and _G.Enum.SpellBookSpellBank and _G.Enum.SpellBookSpellBank.Player) or 0
            local sbInfo = SafeAPI.SafeRead(C_SpellBook.GetSpellBookItemInfo, pSlotIdx, playerBank)
            if sbInfo ~= UNAVAILABLE and type(sbInfo) == "table" then
                local rawSid = (not SafeAPI.IsSecret(sbInfo.spellID)) and tonumber(sbInfo.spellID) or nil
                local rawAid = (not SafeAPI.IsSecret(sbInfo.actionID)) and tonumber(sbInfo.actionID) or nil
                local sid = rawSid or rawAid
                if sid and sid > 0 then resolvedCursorSpellID = sid end
            end
        end
        if not resolvedCursorSpellID then
            GameAdapters.ClearCursorSafe()
            return false, "PICKUP_UNCONFIRMED"
        end
        if resolvedCursorSpellID ~= targetSpellID then
            GameAdapters.ClearCursorSafe()
            return false, "PICKUP_MISMATCH"
        end
    end
    local okPlace = pcall(_G.PlaceAction, slot)
    GameAdapters.ClearCursorSafe()
    if not okPlace then
        return false, "PLACE_FAILED"
    end
    -- Verify final slot state: immediate UPGRADED, async PENDING_VERIFY (unchanged due to server latency), or hard VERIFY_FAILED
    local okPost, postType, postID = pcall(_G.GetActionInfo, slot)
    if (not okPost) or SafeAPI.IsSecret(postType) or SafeAPI.IsSecret(postID) then
        return false, "VERIFY_FAILED"
    end
    if postType == "spell" and postID == targetSpellID then
        return true, "UPGRADED"
    end
    if postType == "spell" and postID == expectedCurrentSpellID then
        return true, "PENDING_VERIFY"
    end
    return false, "VERIFY_FAILED"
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
-- Preserves nil when the target is invalid for the spell or the spell is unknown (never coerces nil to false).
function GameAdapters.IsSpellInRangeSafe(spellID, unit)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.IsSpellInRange) == "function" then
        local v = SafeAPI.SafeRead(C_Spell.IsSpellInRange, spellID, unit or "target")
        if v == UNAVAILABLE or v == nil then return nil end
        return IsTruthy(v)
    end
    return nil
end

-- I6: Spell cooldown reader (C_Spell.GetSpellCooldown, secret-safe).
-- Returns (startTime, duration, isEnabled, isSecret, isActiveHint):
--   - Plain cooldown: (number, number, bool|nil, false, nil) — 100% backward compatible for 3-value callers.
--   - 12.1 Combat Secret cooldown: (nil, nil, bool|nil, true, bool|nil) so ProcCooldownHud keeps active cooldowns via C_DurationUtil.
function GameAdapters.GetSpellCooldownSafe(spellID)
    if type(spellID) ~= "number" or spellID <= 0 then return nil end
    if C_Spell and type(C_Spell.GetSpellCooldown) == "function" then
        local cd = SafeAPI.SafeRead(C_Spell.GetSpellCooldown, spellID)
        if cd ~= UNAVAILABLE and type(cd) == "table" then
            local isEnabled = nil
            if not SafeAPI.IsSecret(cd.isEnabled) then
                isEnabled = IsTruthy(cd.isEnabled)
            end
            local stSec = SafeAPI.IsSecret(cd.startTime)
            local durSec = SafeAPI.IsSecret(cd.duration)
            if (not stSec) and (not durSec) and type(cd.startTime) == "number" and type(cd.duration) == "number" then
                return cd.startTime, cd.duration, isEnabled, false, nil
            end
            if stSec or durSec then
                local activeHint = nil
                if cd.isActive ~= nil and not SafeAPI.IsSecret(cd.isActive) and type(cd.isActive) == "boolean" then
                    activeHint = cd.isActive
                elseif type(C_Spell.GetSpellCooldownDuration) == "function" then
                    local okD, durObj = pcall(C_Spell.GetSpellCooldownDuration, spellID)
                    if okD and durObj == nil then
                        activeHint = false
                    end
                end
                return nil, nil, isEnabled, true, activeHint
            end
        end
    end
    return nil
end
