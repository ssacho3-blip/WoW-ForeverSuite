-- Module: Api/Adapters/Fishing.lua
-- Responsibility: Strangler Fig adapter slice (Fishing) attached to ns.Api.GameAdapters.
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

local KNOWN_FISHING_POLE_IDS = {
    [6256] = true,  -- 낚싯대 (Fishing Pole)
    [6365] = true,  -- 튼튼한 낚싯대 (Strong Fishing Pole)
    [6366] = true,  -- 검은나무 낚싯대 (Darkwood Fishing Pole)
    [6367] = true,  -- 커다란 철제 낚싯대 (Big Iron Fishing Pole)
    [12225] = true, -- 블럼프 가문의 낚싯대 (Blump Family Fishing Pole)
    [19022] = true, -- 내트 페이글의 최고급 낚싯대 FC-5000 (Nat Pagle's Extreme Angler FC-5000)
    [19970] = true, -- 아케이나이트 낚싯대 (Arcanite Fishing Pole)
    [25978] = true, -- 세스의 흑연 낚싯대 (Seth's Graphite Fishing Pole)
    [44050] = true, -- 칼루아크 명품 낚싯대 (Mastercraft Kalu'ak Fishing Pole)
    [45858] = true, -- 내트의 행운 낚싯대 (Nat's Lucky Fishing Pole)
}

local function IsFishingPoleItemID(itemID)
    if type(itemID) ~= "number" or itemID <= 0 then
        return false
    end
    if KNOWN_FISHING_POLE_IDS[itemID] then
        return true
    end
    if C_Item and type(C_Item.GetItemInfo) == "function" then
        local ok, _, _, _, _, _, _, itemSubType, _, _, _, _, classID, subClassID = pcall(C_Item.GetItemInfo, itemID)
        if ok then
            if (not SafeAPI.IsSecret(classID)) and (not SafeAPI.IsSecret(subClassID))
                and classID == 2 and subClassID == 20
            then
                return true
            end
            if (not SafeAPI.IsSecret(itemSubType)) and type(itemSubType) == "string" then
                local low = string.lower(itemSubType)
                if string.find(low, "fishing", 1, true) or string.find(itemSubType, "낚싯대", 1, true) then
                    return true
                end
            end
        end
    end
    return false
end

function GameAdapters.IsFishingPoleEquipped()
    if type(_G.GetInventoryItemID) ~= "function" then
        return false
    end
    local itemID = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", 16)
    if itemID == UNAVAILABLE or type(itemID) ~= "number" then
        return false
    end
    return IsFishingPoleItemID(itemID)
end

-- F2: Fishing skill level & main-hand lure duration reader
function GameAdapters.GetFishingStatusSafe()
    local hasLure, lureMs = false, 0
    if type(_G.GetWeaponEnchantInfo) == "function" then
        local ok, mh, mhExp = pcall(_G.GetWeaponEnchantInfo)
        if ok and (not SafeAPI.IsSecret(mh)) and IsTruthy(mh) then
            hasLure = true
            if (not SafeAPI.IsSecret(mhExp)) and type(mhExp) == "number" and mhExp > 0 then
                lureMs = mhExp
            end
        end
    end
    local skill, maxSkill = nil, nil
    if type(_G.GetNumSkillLines) == "function" and type(_G.GetSkillLineInfo) == "function" then
        local n = SafeAPI.SafeRead(_G.GetNumSkillLines)
        if n ~= UNAVAILABLE and type(n) == "number" then
            for i = 1, n do
                local ok, sName, isHdr, _, sRank, _, _, sMax = pcall(_G.GetSkillLineInfo, i)
                if ok and (not SafeAPI.IsSecret(sName)) and (not SafeAPI.IsSecret(isHdr)) and not isHdr
                    and (sName == "낚시" or sName == "Fishing")
                then
                    if not SafeAPI.IsSecret(sRank) and type(sRank) == "number" then skill = sRank end
                    if not SafeAPI.IsSecret(sMax) and type(sMax) == "number" then maxSkill = sMax end
                    break
                end
            end
        end
    end
    return {
        hasLure = hasLure,
        lureSec = math.floor(lureMs / 1000),
        skill = skill,
        maxSkill = maxSkill,
    }
end

GameAdapters.FISHING_LURES = {
    { itemID = 6533, bonus = 100, fallbackName = "아쿠아다이내믹 물고기 유인기" },
    { itemID = 7307, bonus = 75,  fallbackName = "살덩이 벌레" },
    { itemID = 6532, bonus = 75,  fallbackName = "빛나는 미끼" },
    { itemID = 6811, bonus = 50,  fallbackName = "아쿠아다이내믹 물고기 렌즈" },
    { itemID = 6530, bonus = 50,  fallbackName = "밤벌레" },
    { itemID = 6529, bonus = 25,  fallbackName = "반짝이는 미끼" },
}

function GameAdapters.FindBestFishingLureInBags()
    local items = GameAdapters.ScanBagItems()
    local byID = {}
    for i = 1, #items do
        local it = items[i]
        if type(it.itemID) == "number" and not it.isLocked then
            local rec = byID[it.itemID]
            if not rec then
                byID[it.itemID] = {
                    itemID = it.itemID,
                    name = it.name,
                    count = it.stackCount or 1,
                    bag = it.bag,
                    slot = it.slot,
                }
            else
                rec.count = rec.count + (it.stackCount or 1)
            end
        end
    end
    for i = 1, #GameAdapters.FISHING_LURES do
        local spec = GameAdapters.FISHING_LURES[i]
        local found = byID[spec.itemID]
        if found then
            return {
                itemID = spec.itemID,
                bonus = spec.bonus,
                name = (found.name and found.name ~= ("#" .. tostring(spec.itemID))) and found.name or spec.fallbackName,
                count = found.count,
                bag = found.bag,
                slot = found.slot,
            }
        end
    end
    return nil
end

function GameAdapters.FindFishingPoleInBags()
    local items = GameAdapters.ScanBagItems()
    for i = 1, #items do
        local it = items[i]
        if type(it.itemID) == "number" and not it.isLocked and IsFishingPoleItemID(it.itemID) then
            return { itemID = it.itemID, name = it.name, bag = it.bag, slot = it.slot }
        end
    end
    return nil
end

function GameAdapters.GetEquippedWeaponsSafe()
    if type(_G.GetInventoryItemID) ~= "function" then
        return nil, nil
    end
    local mh = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", 16)
    local oh = SafeAPI.SafeRead(_G.GetInventoryItemID, "player", 17)
    mh = (mh ~= UNAVAILABLE and type(mh) == "number" and mh > 0) and mh or nil
    oh = (oh ~= UNAVAILABLE and type(oh) == "number" and oh > 0) and oh or nil
    return mh, oh
end

function GameAdapters.EquipItemByIDSafe(itemID)
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if type(itemID) ~= "number" or itemID <= 0 then
        return false, "INVALID_ITEM"
    end
    local items = GameAdapters.ScanBagItems()
    local bagMatch = nil
    for i = 1, #items do
        local it = items[i]
        if it.itemID == itemID and not it.isLocked then
            bagMatch = it
            break
        end
    end
    if type(_G.EquipItemByName) == "function" then
        if (not bagMatch) and C_Item and type(C_Item.GetItemCount) == "function" then
            local cnt = SafeAPI.SafeRead(C_Item.GetItemCount, itemID, false)
            if cnt ~= UNAVAILABLE and type(cnt) == "number" and cnt <= 0 then
                return false, "NOT_FOUND"
            end
        end
        local ok = pcall(_G.EquipItemByName, itemID)
        if ok then return true, "EQUIPPED" end
    end
    if bagMatch and C_Container and type(C_Container.UseContainerItem) == "function" then
        local ok = pcall(C_Container.UseContainerItem, bagMatch.bag, bagMatch.slot)
        if ok then return true, "USED_BAG_ITEM" end
    end
    return false, "NOT_FOUND"
end

local FISHING_AUDIO_CVARS = {
    { name = "Sound_SFXVolume", target = "1.0" },
    { name = "Sound_AmbienceVolume", target = "0.15" },
    { name = "Sound_MusicVolume", target = "0.15" },
}

-- P1-7: Shared per-feature CVar ownership registry so overlapping presets (oneKeyInteract / softTargetPreset)
-- never restore or clear journal entries still held by another active feature, and NEVER mutate CVars without a confirmed journal!
local cvarOwners = {}
GameAdapters._cvarOwners = cvarOwners

local function HasOtherCvarOwner(cvarName, ownerId)
    local owners = cvarOwners[cvarName]
    if type(owners) ~= "table" then return false end
    for k, active in pairs(owners) do
        if active and k ~= ownerId then
            return true
        end
    end
    return false
end

local function ApplyJournaledCvarGroup(ownerId, specs, enable, sharedKeepActive)
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local ps = ns.Api and ns.Api.ProfileStore
    if enable then
        if not (ps and type(ps.CanWrite) == "function" and ps:CanWrite() and type(ps.RecordCvarJournal) == "function") then
            return false, "NO_JOURNAL_STORE"
        end
        local journal = (type(ps.GetState) == "function" and ps:GetState("cvarRestoreJournal"))
            or (ps.db and ps.db.v2 and ps.db.v2.state and ps.db.v2.state.cvarRestoreJournal)
        local applied = 0
        local failed = 0
        for i = 1, #specs do
            local spec = specs[i]
            local targetVal = spec.target or spec.val
            local cur = GameAdapters.GetCVarRaw(spec.name)
            if cur == nil then
                failed = failed + 1
            else
                local alreadyJournaled = (type(journal) == "table" and journal[spec.name] ~= nil)
                local okRec = true
                if not alreadyJournaled then
                    okRec = ps:RecordCvarJournal(spec.name, tostring(cur)) == true
                end
                if not okRec then
                    failed = failed + 1
                else
                    local okSet = GameAdapters.SetCVarSafe(spec.name, targetVal)
                    local verify = okSet and GameAdapters.GetCVarRaw(spec.name) or nil
                    if okSet and (verify == nil or tostring(verify) == tostring(targetVal) or tonumber(verify) == tonumber(targetVal)) then
                        cvarOwners[spec.name] = cvarOwners[spec.name] or {}
                        cvarOwners[spec.name][ownerId] = true
                        applied = applied + 1
                    else
                        if (not alreadyJournaled) and type(ps.ClearCvarJournal) == "function" and (not HasOtherCvarOwner(spec.name, ownerId)) then
                            ps:ClearCvarJournal(spec.name)
                        end
                        failed = failed + 1
                    end
                end
            end
        end
        if applied == 0 then
            return false, "CVAR_APPLY_FAILED"
        end
        return true, (failed > 0) and "PARTIAL" or "OK"
    else
        local journal = (ps and type(ps.GetState) == "function" and ps:GetState("cvarRestoreJournal"))
            or (ps and ps.db and ps.db.v2 and ps.db.v2.state and ps.db.v2.state.cvarRestoreJournal)
        local anyFailed = false
        local heldByOther = false
        for i = 1, #specs do
            local name = specs[i].name
            if cvarOwners[name] then
                cvarOwners[name][ownerId] = nil
            end
            if sharedKeepActive == true or HasOtherCvarOwner(name, ownerId) then
                heldByOther = true
            else
                local orig = (type(journal) == "table") and journal[name] or nil
                if orig ~= nil then
                    if GameAdapters.SetCVarSafe(name, orig) then
                        if ps and type(ps.ClearCvarJournal) == "function" then
                            ps:ClearCvarJournal(name)
                        end
                    else
                        anyFailed = true
                    end
                end
            end
        end
        if anyFailed then
            return false, "RESTORE_FAILED"
        end
        return true, heldByOther and "HELD_BY_OTHER" or "RESTORED"
    end
end

function GameAdapters.SetFishingSoundBoostSafe(enable)
    local ok, reason = ApplyJournaledCvarGroup("soundBoost", FISHING_AUDIO_CVARS, enable, false)
    if not ok then return false, reason end
    return true, enable and "BOOST_ON" or "BOOST_OFF"
end

local FISHING_INTERACT_CVARS = {
    { name = "SoftTargetInteract", target = "3" },
    { name = "SoftTargetInteractArc", target = "2" },
    { name = "SoftTargetInteractRange", target = "30" },
    { name = "SoftTargetIconGameObject", target = "1" },
}

function GameAdapters.SetFishingOneKeyInteractSafe(enable)
    local ok, reason = ApplyJournaledCvarGroup("oneKey", FISHING_INTERACT_CVARS, enable, false)
    if not ok then return false, reason end
    return true, enable and "INTERACT_ON" or "INTERACT_OFF"
end

function GameAdapters.GetFishingSpellNameSafe()
    local ids = { 33095, 18248, 7732, 7731, 7620 }
    local isKnownFn = type(_G.IsPlayerSpell) == "function" and _G.IsPlayerSpell
        or (type(_G.IsSpellKnown) == "function" and _G.IsSpellKnown or nil)
    if isKnownFn then
        for i = 1, #ids do
            local okK, known = pcall(isKnownFn, ids[i])
            if okK and (not SafeAPI.IsSecret(known)) and IsTruthy(known) then
                local name = GameAdapters.GetSpellName(ids[i])
                if type(name) == "string" and name ~= "" then
                    return name
                end
            end
        end
    end
    for i = #ids, 1, -1 do
        local name = GameAdapters.GetSpellName(ids[i])
        if type(name) == "string" and name ~= "" then
            return name
        end
    end
    return "낚시"
end

function GameAdapters.IsPlayerChannelingFishing()
    if type(_G.UnitChannelInfo) ~= "function" then
        return false
    end
    local ok, spellName = pcall(_G.UnitChannelInfo, "player")
    if (not ok) or SafeAPI.IsSecret(spellName) or type(spellName) ~= "string" or spellName == "" then
        return false
    end
    local fishName = GameAdapters.GetFishingSpellNameSafe()
    return spellName == fishName or spellName == "낚시" or spellName == "Fishing"
end

function GameAdapters.IsLeftMouseButtonDownSafe()
    if type(_G.IsMouseButtonDown) ~= "function" then
        return false
    end
    local ok, v = pcall(_G.IsMouseButtonDown, "LeftButton")
    if (not ok) or SafeAPI.IsSecret(v) then
        return false
    end
    return IsTruthy(v)
end

function GameAdapters.IsPlayerSwimmingSafe()
    if type(_G.IsSwimming) ~= "function" then
        return false
    end
    local ok, v = pcall(_G.IsSwimming)
    if (not ok) or SafeAPI.IsSecret(v) then
        return false
    end
    return IsTruthy(v)
end

function GameAdapters.IsLootFrameOpenSafe()
    if _G.LootFrame and type(_G.LootFrame.IsShown) == "function" then
        local ok, shown = pcall(_G.LootFrame.IsShown, _G.LootFrame)
        if ok and (not SafeAPI.IsSecret(shown)) and IsTruthy(shown) then
            return true
        end
    end
    if type(_G.GetNumLootItems) == "function" then
        local ok, n = pcall(_G.GetNumLootItems)
        if ok and (not SafeAPI.IsSecret(n)) and type(n) == "number" and n > 0 then
            return true
        end
    end
    return false
end

function GameAdapters.SetFishingSafeClickMoveGuard(enable)
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    local ps = ns.Api and ns.Api.ProfileStore
    local journal = ps and ps.db and ps.db.v2 and ps.db.v2.state and ps.db.v2.state.cvarRestoreJournal
    if enable then
        local cur = GameAdapters.GetCVarRaw("autoInteract")
        if cur ~= nil and (tostring(cur) == "1" or cur == true) then
            if not (ps and type(ps.RecordCvarJournal) == "function" and type(ps.CanWrite) == "function" and ps:CanWrite()) then
                return false, "NO_JOURNAL_STORE"
            end
            local origVal = (cur == true) and "1" or tostring(cur)
            ps:RecordCvarJournal("autoInteract", origVal)
            local okSet = GameAdapters.SetCVarSafe("autoInteract", "0")
            if not okSet then
                if type(ps.ClearCvarJournal) == "function" then
                    ps:ClearCvarJournal("autoInteract")
                end
                return false, "SET_CVAR_FAILED"
            end
            return true, "GUARD_ON"
        end
        return true, "ALREADY_SAFE"
    else
        local orig = type(journal) == "table" and journal["autoInteract"] or nil
        if orig ~= nil then
            if GameAdapters.SetCVarSafe("autoInteract", orig) and ps and type(ps.ClearCvarJournal) == "function" then
                ps:ClearCvarJournal("autoInteract")
                return true, "GUARD_RESTORED"
            end
            return false, "RESTORE_FAILED"
        end
        return true, "GUARD_NONE"
    end
end

function GameAdapters.GetFishingInteractKeySafe()
    if type(_G.GetBindingKey) ~= "function" then
        return nil
    end
    local actions = { "INTERACTTARGET", "INTERACTMOUSEOVER" }
    for i = 1, #actions do
        local ok, k1, k2 = pcall(_G.GetBindingKey, actions[i])
        if ok then
            local key = (not SafeAPI.IsSecret(k1) and type(k1) == "string" and k1 ~= "") and k1
                or ((not SafeAPI.IsSecret(k2) and type(k2) == "string" and k2 ~= "") and k2)
                or nil
            if key then
                return key
            end
        end
    end
    return nil
end

-- S4: Secret-safe server clock reader for FishingCycleModel (Nightfin / Sunscale / Winter Squid).
-- Zero Fabricated Status: NEVER fabricates server hour/minute from local OS clock if GetGameTime() is unavailable.
function GameAdapters.GetServerClockSafe()
    local hour, minute, month, day = nil, nil, nil, nil
    if type(_G.GetGameTime) == "function" then
        local ok, h, m = pcall(_G.GetGameTime)
        if ok and (not SafeAPI.IsSecret(h)) and (not SafeAPI.IsSecret(m))
            and type(h) == "number" and type(m) == "number"
        then
            hour, minute = h, m
        end
    end
    if hour == nil or minute == nil then
        return nil
    end
    if type(_G.date) == "function" then
        local okD, dt = pcall(_G.date, "*t")
        if okD and type(dt) == "table" then
            if type(dt.month) == "number" then month = dt.month end
            if type(dt.day) == "number" then day = dt.day end
        end
    end
    return { hour = hour, minute = minute, month = month, day = day }
end

-- S4: Crash-safe SoftTargetInteract CVar preset for higher bobber detection reliability (journaled in ProfileStore).
-- Shares CVar ownership safely with oneKeyInteract via sharedKeepActive flag and rolls back journal on SetCVarSafe failure.
local SOFT_TARGET_FISHING_CVARS = {
    { name = "SoftTargetInteract",      val = "3" },
    { name = "SoftTargetInteractArc",   val = "2" },
    { name = "SoftTargetInteractRange", val = "30" },
}

function GameAdapters.ApplySoftTargetFishingPreset(enable, sharedKeepActive)
    local ok, reason = ApplyJournaledCvarGroup("softTargetPreset", SOFT_TARGET_FISHING_CVARS, enable, sharedKeepActive == true)
    if not ok then
        return false, (reason == "CVAR_APPLY_FAILED") and "CVAR_UNAVAILABLE" or reason
    end
    if enable then
        return true, "PRESET_APPLIED"
    end
    if reason == "HELD_BY_OTHER" then
        return true, "HELD_BY_ONEKEY"
    end
    return true, "PRESET_RESTORED"
end
