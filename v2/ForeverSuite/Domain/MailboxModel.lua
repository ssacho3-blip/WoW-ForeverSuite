-- Module: Domain/MailboxModel.lua
-- Responsibility: Pure Lua 5.1 Mailbox inbox analyzer (totals, COD safety filter, lootable indices).
-- Layer: Domain (ZERO _G / WoW API access; verified by fsx check).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local math_floor = math.floor

local MailboxModel = {}
ns.Domain.MailboxModel = MailboxModel

-- Analyze inbox entries ({ index, money, cod, codUnknown, hasItem, isGM, sender, subject }).
-- Fail-closed: strictly excludes COD > 0 OR unknown/non-numeric COD from lootableIndices
-- so batch open NEVER pays COD by accident, and rejects non-integer mail indices.
function MailboxModel.SummarizeInbox(items)
    local total = 0
    local codCount = 0
    local totalCopper = 0
    local lootableIndices = {}
    local itemCount = 0

    for idx, it in ipairs(items or {}) do
        if type(it) == "table" then
            total = total + 1
            local validIndex = true
            local mailIdx = idx
            if it.index ~= nil then
                if type(it.index) == "number" and it.index >= 1 and it.index == math_floor(it.index) then
                    mailIdx = it.index
                else
                    validIndex = false
                end
            end
            local isCodOrUnknown = (it.codUnknown == true) or (type(it.cod) ~= "number") or (it.cod > 0)
            local money = (type(it.money) == "number" and it.money > 0) and math_floor(it.money) or 0
            local attach = (type(it.hasItem) == "number" and it.hasItem > 0) and math_floor(it.hasItem) or 0
            if isCodOrUnknown then
                codCount = codCount + 1
            elseif validIndex then
                if money > 0 then
                    totalCopper = totalCopper + money
                end
                if attach > 0 then
                    itemCount = itemCount + attach
                end
                if money > 0 or attach > 0 then
                    local senderKnown = (it.senderKnown ~= false) and (type(it.sender) == "string")
                    local subjectKnown = (it.subjectKnown ~= false) and (type(it.subject) == "string")
                    lootableIndices[#lootableIndices + 1] = {
                        index = mailIdx,
                        money = money,
                        hasItem = attach,
                        sender = senderKnown and it.sender or nil,
                        subject = subjectKnown and it.subject or nil,
                        senderKnown = senderKnown,
                        subjectKnown = subjectKnown,
                    }
                end
            end
        end
    end

    return {
        total = total,
        codCount = codCount,
        lootableCount = #lootableIndices,
        totalCopper = totalCopper,
        itemCount = itemCount,
        lootableIndices = lootableIndices,
    }
end

local MAX_MAIL_ATTACHMENTS = 12

local VALID_ROUTE_CATEGORIES = {
    herb = "약초",
    ore = "광석/주괴",
    cloth = "천",
    leather = "가죽",
    enchant = "마부/착귀",
    fish = "물고기",
    consumable = "소모품",
}

MailboxModel.ROUTE_CATEGORIES = VALID_ROUTE_CATEGORIES
MailboxModel.MAX_MAIL_ATTACHMENTS = MAX_MAIL_ATTACHMENTS

local function NormalizeRecipient(raw)
    if type(raw) ~= "string" then return nil end
    local trimmed = raw:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" then return nil end
    return trimmed
end

local function StripRealmLower(raw)
    local norm = NormalizeRecipient(raw)
    if not norm then return nil end
    local base = norm:match("^([^%-]+)") or norm
    return string.lower(base)
end

local function ExtractRealmLower(raw)
    local norm = NormalizeRecipient(raw)
    if not norm then return nil end
    local realm = norm:match("^[^%-]+%-(.+)$")
    if not realm or realm == "" then return nil end
    return string.lower(realm:gsub("%s+", ""))
end

local function NormalizeRealmOnly(raw)
    if type(raw) ~= "string" then return nil end
    local trimmed = raw:match("^%s*(.-)%s*$")
    if not trimmed or trimmed == "" then return nil end
    return string.lower(trimmed:gsub("%s+", ""))
end

MailboxModel.ExtractRealmLower = ExtractRealmLower
MailboxModel.NormalizeRealmOnly = NormalizeRealmOnly

function MailboxModel.BuildScopeKey(realm, faction)
    local r = NormalizeRealmOnly(realm)
    if not r then return nil end
    local f = (type(faction) == "string" and faction ~= "") and string.lower(faction) or "unknown"
    return r .. ":" .. f
end

-- Plans TOS-safe alt mail batches (<= 12 attachments per mail) with strict Fail-Closed guards:
-- NEVER routes bound/unknown-bound (requires isBound == false), locked, protected, quest, equip-set,
-- cross-realm/cross-faction mismatched, or self-addressed items (strips -Realm; Fail-Closed when playerName is missing).
function MailboxModel.PlanAltMailBatches(bagItems, rules, opts)
    opts = type(opts) == "table" and opts or {}
    local protectedSet = type(opts.protectedSet) == "table" and opts.protectedSet or {}
    local selfBase = StripRealmLower(opts.playerName)
    local curRealmNorm = NormalizeRealmOnly(opts.currentRealm)
    local curFactionNorm = (type(opts.currentFaction) == "string" and opts.currentFaction ~= "")
        and string.lower(opts.currentFaction) or nil
    local requireRealmMatch = opts.requireRealmMatch == true
    local byRecipient = {}
    local recipientOrder = {}

    local skippedBound = 0
    local skippedProtected = 0
    local skippedLocked = 0
    local skippedSelf = 0
    local skippedRealmMismatch = 0
    local skippedUnmatched = 0

    if opts.protectedCorrupted == true then
        return {
            batches = {},
            totalItems = 0,
            skippedBound = 0,
            skippedProtected = #(bagItems or {}),
            skippedLocked = 0,
            skippedSelf = 0,
            skippedRealmMismatch = 0,
            skippedUnmatched = 0,
            error = "PROTECTED_ITEMS_CORRUPTED",
        }
    end

    if type(rules) ~= "table" or not selfBase then
        return {
            batches = {},
            totalItems = 0,
            skippedBound = 0,
            skippedProtected = 0,
            skippedLocked = 0,
            skippedSelf = 0,
            skippedRealmMismatch = 0,
            skippedUnmatched = #(bagItems or {}),
            error = (not selfBase) and "PLAYER_NAME_UNKNOWN" or nil,
        }
    end

    for _, it in ipairs(bagItems or {}) do
        if type(it) == "table" and type(it.itemID) == "number" and it.itemID > 0 then
            local cat = type(it.category) == "string" and string.lower(it.category) or nil
            local rawRule = cat and rules[cat] or nil
            local recipient = nil
            local recipientRealmNorm = nil
            local ruleRealmNorm = nil
            local ruleFactionNorm = nil
            if type(rawRule) == "table" then
                recipient = NormalizeRecipient(rawRule.target or rawRule.recipient)
                recipientRealmNorm = ExtractRealmLower(recipient)
                ruleRealmNorm = NormalizeRealmOnly(rawRule.realm)
                ruleFactionNorm = (type(rawRule.faction) == "string" and rawRule.faction ~= "")
                    and string.lower(rawRule.faction) or nil
            elseif type(rawRule) == "string" then
                recipient = NormalizeRecipient(rawRule)
                recipientRealmNorm = ExtractRealmLower(recipient)
            end

            local realmMismatch = false
            if recipient then
                -- Explicit -Realm suffix on recipient ALWAYS takes precedence over stored rawRule.realm (prevents Connected Realms bypass!)
                if recipientRealmNorm then
                    if (curRealmNorm and recipientRealmNorm ~= curRealmNorm)
                        or (requireRealmMatch and (not curRealmNorm))
                    then
                        realmMismatch = true
                    end
                end
                local effectiveRealmNorm = recipientRealmNorm or ruleRealmNorm
                if not realmMismatch then
                    if requireRealmMatch then
                        if (not curRealmNorm) or (not effectiveRealmNorm) or (effectiveRealmNorm ~= curRealmNorm) then
                            realmMismatch = true
                        elseif curFactionNorm and ruleFactionNorm and ruleFactionNorm ~= curFactionNorm then
                            realmMismatch = true
                        end
                    elseif curRealmNorm and effectiveRealmNorm and effectiveRealmNorm ~= curRealmNorm then
                        realmMismatch = true
                    elseif curFactionNorm and ruleFactionNorm and ruleFactionNorm ~= curFactionNorm then
                        realmMismatch = true
                    end
                end
            end

            if not recipient then
                skippedUnmatched = skippedUnmatched + 1
            elseif realmMismatch then
                skippedRealmMismatch = skippedRealmMismatch + 1
            elseif StripRealmLower(recipient) == selfBase then
                skippedSelf = skippedSelf + 1
            elseif it.isBound ~= false or it.isQuestItem == true or it.inEquipSet == true then
                skippedBound = skippedBound + 1
            elseif it.isLocked ~= false then
                skippedLocked = skippedLocked + 1
            elseif protectedSet[it.itemID] == true then
                skippedProtected = skippedProtected + 1
            elseif type(it.bag) == "number" and type(it.slot) == "number" then
                if not byRecipient[recipient] then
                    byRecipient[recipient] = {}
                    recipientOrder[#recipientOrder + 1] = recipient
                end
                local bucket = byRecipient[recipient]
                bucket[#bucket + 1] = {
                    bag = it.bag,
                    slot = it.slot,
                    itemID = it.itemID,
                    name = (type(it.name) == "string" and it.name ~= "") and it.name or ("#" .. tostring(it.itemID)),
                    category = cat,
                    count = (type(it.count) == "number" and it.count > 0) and math_floor(it.count) or 1,
                }
            end
        end
    end

    local batches = {}
    local totalItems = 0
    for rIdx = 1, #recipientOrder do
        local rec = recipientOrder[rIdx]
        local items = byRecipient[rec]
        local chunk = {}
        for i = 1, #items do
            chunk[#chunk + 1] = items[i]
            totalItems = totalItems + 1
            if #chunk >= MAX_MAIL_ATTACHMENTS or i == #items then
                batches[#batches + 1] = {
                    recipient = rec,
                    subject = "ForeverSuite 자동분류 (" .. tostring(#chunk) .. "종)",
                    items = chunk,
                }
                chunk = {}
            end
        end
    end

    return {
        batches = batches,
        totalItems = totalItems,
        skippedBound = skippedBound,
        skippedProtected = skippedProtected,
        skippedLocked = skippedLocked,
        skippedSelf = skippedSelf,
        skippedRealmMismatch = skippedRealmMismatch,
        skippedUnmatched = skippedUnmatched,
    }
end
