-- Module: Api/Adapters/Aura.lua
-- Responsibility: Strangler Fig adapter slice (Aura) attached to ns.Api.GameAdapters.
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

-- Scans player's helpful external auras for newly received or refreshed buffs (F5 runtime consumer, secret-safe).
-- Returns (casterName, buffName, status, sourceUnit, anonExternal) where status is "OK" | "UNREADABLE".
-- Fail-Closed: if ANY aura row or spellId/name is secret/unreadable, leaves seenAuraIDs untouched and returns "UNREADABLE".
-- Passive range auras / totems (duration == 0, expirationTime == 0, or secret/missing duration) are strictly ignored.
function GameAdapters.ScanNewExternalBuff(seenAuraIDs, isExcludedFn, seenAuraExp, isKnownExternalBuffFn)
    if not (C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function") then
        return nil, nil, "UNREADABLE"
    end
    seenAuraIDs = seenAuraIDs or {}
    local current = {}
    local currentExp = {}
    local foundCaster, foundBuff, foundSrc, foundAnon = nil, nil, nil, false
    for i = 1, 40 do
        local aura = SafeAPI.SafeRead(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if aura == UNAVAILABLE then
            return nil, nil, "UNREADABLE"
        end
        if type(aura) ~= "table" then
            break
        end
        if SafeAPI.IsSecret(aura.spellId) or SafeAPI.IsSecret(aura.name) then
            return nil, nil, "UNREADABLE"
        end
        local sid = aura.spellId
        local bName = aura.name
        local src = (not SafeAPI.IsSecret(aura.sourceUnit)) and aura.sourceUnit or nil
        local dur = (not SafeAPI.IsSecret(aura.duration)) and aura.duration or nil
        local exp = (not SafeAPI.IsSecret(aura.expirationTime)) and aura.expirationTime or nil
        local rawFromSelf = aura.isFromPlayerOrPlayerPet
        local fromSelfSecret = SafeAPI.IsSecret(rawFromSelf)
        local fromSelfOrPet = fromSelfSecret or (rawFromSelf == true) or (rawFromSelf == 1)
        if type(sid) == "number" and sid > 0 then
            current[sid] = true
            local durOk = (type(dur) == "number") and (dur == dur) and (dur >= 180) and (dur < 1e9)
            local expOk = (type(exp) == "number") and (exp == exp) and (exp > 0) and (exp < 1e12)
            if expOk then
                currentExp[sid] = exp
            end
            local prevExp = (type(seenAuraExp) == "table") and seenAuraExp[sid] or nil
            local refreshDelta = (durOk and (dur * 0.25 > 60)) and (dur * 0.25) or 60
            local isNewOrRefreshed = (not seenAuraIDs[sid])
                or (expOk and type(prevExp) == "number" and exp > (prevExp + refreshDelta))
            local excluded = (type(isExcludedFn) == "function") and (type(bName) == "string") and (isExcludedFn(bName) == true)
            if (not foundBuff) and isNewOrRefreshed and (not fromSelfOrPet) and (not excluded) and durOk and expOk then
                if type(src) == "string" and src ~= "" and not GameAdapters.IsUnitPlayer(src) then
                    local isPlayerCaster = false
                    if type(_G.UnitIsPlayer) == "function" then
                        local up = SafeAPI.SafeRead(_G.UnitIsPlayer, src)
                        if up ~= UNAVAILABLE and up == true then
                            isPlayerCaster = true
                        end
                    end
                    if isPlayerCaster then
                        local cName, st = GameAdapters.GetUnitNameSafe(src)
                        if st == "OK" and type(bName) == "string" and bName ~= "" then
                            foundCaster, foundBuff, foundSrc, foundAnon = cName, bName, src, false
                        end
                    end
                elseif (src == nil) and (not fromSelfSecret) and (rawFromSelf == false)
                    and type(isKnownExternalBuffFn) == "function" and type(bName) == "string" and bName ~= ""
                    and isKnownExternalBuffFn(bName) == true
                then
                    -- Open-world passerby or 12.1 masked-source canonical external class buff (strictly non-self)
                    foundCaster, foundBuff, foundSrc, foundAnon = nil, bName, nil, true
                end
            end
        end
    end
    for k in pairs(seenAuraIDs) do seenAuraIDs[k] = nil end
    for k, v in pairs(current) do seenAuraIDs[k] = v end
    if type(seenAuraExp) == "table" then
        for k in pairs(seenAuraExp) do seenAuraExp[k] = nil end
        for k, v in pairs(currentExp) do seenAuraExp[k] = v end
    end
    return foundCaster, foundBuff, "OK", foundSrc, foundAnon
end

-- Secret-safe scan of all current player HELPFUL auras (Fail-Closed: returns nil, false on ANY unreadable/Secret aura)
function GameAdapters.ScanPlayerHelpfulAuras()
    if not (C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function") then
        return nil, false
    end
    local out = {}
    for i = 1, 40 do
        local aura = SafeAPI.SafeRead(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if aura == UNAVAILABLE then
            return nil, false
        end
        if type(aura) ~= "table" then
            break
        end
        if SafeAPI.IsSecret(aura.spellId) or SafeAPI.IsSecret(aura.name) then
            return nil, false
        end
        local sid = aura.spellId
        local bName = aura.name
        if type(bName) == "string" and bName ~= "" then
            out[#out + 1] = {
                spellId = (type(sid) == "number") and sid or 0,
                name = bName,
            }
        end
    end
    return out, true
end

-- KPI-10: Secret-safe player helpful auras with expirationTime for Short Buff HUD & ProcCooldownHud.
-- Preserves 12.1 combat Secret-duration auras via auraInstanceID + C_UnitAuras.GetAuraDuration presence check
-- so Short Buff HUD never disappears on combat entry when duration/expirationTime become Secret Values.
function GameAdapters.GetPlayerHelpfulAuras()
    local out = {}
    if not (C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function") then
        return out
    end
    local hasDurApi = type(C_UnitAuras.GetAuraDuration) == "function"
    for i = 1, 40 do
        local a = SafeAPI.SafeRead(C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if a == nil then
            break
        end
        if a ~= UNAVAILABLE and type(a) == "table" then
            local nameSec = SafeAPI.IsSecret(a.name)
            local durSec = SafeAPI.IsSecret(a.duration)
            local expSec = SafeAPI.IsSecret(a.expirationTime)
            local sidSec = SafeAPI.IsSecret(a.spellId)
            local instSec = SafeAPI.IsSecret(a.auraInstanceID)

            local name = (not nameSec and type(a.name) == "string" and a.name ~= "") and a.name or nil
            local spellId = (not sidSec and type(a.spellId) == "number" and a.spellId > 0) and a.spellId or nil
            local instId = (not instSec) and a.auraInstanceID or nil
            local dur = (not durSec and type(a.duration) == "number" and a.duration == a.duration) and a.duration or nil
            local exp = (not expSec and type(a.expirationTime) == "number" and a.expirationTime == a.expirationTime) and a.expirationTime or nil

            if (not name) and spellId and C_Spell and type(C_Spell.GetSpellInfo) == "function" then
                local info = SafeAPI.SafeRead(C_Spell.GetSpellInfo, spellId)
                if info ~= UNAVAILABLE and type(info) == "table" and (not SafeAPI.IsSecret(info.name))
                    and type(info.name) == "string" and info.name ~= ""
                then
                    name = info.name
                end
            end

            local durationSecret = (durSec or expSec) == true
            if (not durationSecret) and name and dur ~= nil and exp ~= nil then
                out[#out + 1] = {
                    name = name,
                    spellId = spellId,
                    auraInstanceID = instId,
                    duration = dur,
                    expirationTime = exp,
                    durationSecret = false,
                    hasDuration = (dur > 0 and exp > 0),
                }
            elseif durationSecret and (instId ~= nil or spellId ~= nil or name ~= nil) then
                local hasDur = false
                if hasDurApi and instId ~= nil then
                    local okD, durObj = pcall(C_UnitAuras.GetAuraDuration, "player", instId)
                    if okD and durObj ~= nil then
                        hasDur = true
                    end
                end
                out[#out + 1] = {
                    name = name,
                    spellId = spellId,
                    auraInstanceID = instId,
                    duration = dur,
                    expirationTime = exp,
                    durationSecret = true,
                    hasDuration = hasDur,
                }
            end
        end
    end
    return out
end

-- v6.9.8 Cell-Lite: Tri-state secret-safe unit aura scanner for party/raid frames.
-- Returns (auras, allReadable):
--   - `allReadable == true` ONLY if the entire unit aura list contained ZERO secret/unreadable rows or spell/name fields.
--   - Missing-buff logic MUST require `allReadable == true` (Secret != Missing).
--   - Individual readable rows still expose non-secret fields (dispelName, icon, finite duration/expirationTime) for dispel & corner badges.
function GameAdapters.ScanUnitAurasForRaidFrame(unit, filter)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return {}, false
    end
    if not (C_UnitAuras and type(C_UnitAuras.GetAuraDataByIndex) == "function") then
        return {}, false
    end
    local f = (filter == "HARMFUL") and "HARMFUL" or "HELPFUL"
    local out = {}
    local allReadable = true
    local sawEnd = false
    for i = 1, 40 do
        local a = SafeAPI.SafeRead(C_UnitAuras.GetAuraDataByIndex, unit, i, f)
        if a == UNAVAILABLE then
            allReadable = false
            break
        end
        if a == nil then
            sawEnd = true
            break
        end
        if type(a) ~= "table" then
            allReadable = false
            break
        end
        local sidSecret = SafeAPI.IsSecret(a.spellId)
        local nameSecret = SafeAPI.IsSecret(a.name)
        if sidSecret or nameSecret then
            allReadable = false
        else
            local sid = (type(a.spellId) == "number" and a.spellId > 0) and a.spellId or nil
            local bName = (type(a.name) == "string" and a.name ~= "") and a.name or nil
            local icon = (not SafeAPI.IsSecret(a.icon)) and a.icon or nil
            local dispelName = (not SafeAPI.IsSecret(a.dispelName)) and type(a.dispelName) == "string" and a.dispelName or nil
            local dur = (not SafeAPI.IsSecret(a.duration)) and type(a.duration) == "number" and a.duration == a.duration and a.duration or nil
            local exp = (not SafeAPI.IsSecret(a.expirationTime)) and type(a.expirationTime) == "number" and a.expirationTime == a.expirationTime and a.expirationTime or nil
            local instId = (not SafeAPI.IsSecret(a.auraInstanceID)) and a.auraInstanceID or nil
            if sid or bName or dispelName then
                out[#out + 1] = {
                    spellId = sid,
                    name = bName,
                    icon = icon,
                    dispelName = dispelName,
                    duration = (dur and dur > 0 and dur < 1e9) and dur or nil,
                    expirationTime = (exp and exp > 0 and exp < 1e12) and exp or nil,
                    auraInstanceID = instId,
                }
            end
        end
    end
    if not sawEnd then
        allReadable = false
    end
    return out, allReadable
end

function GameAdapters.GetGatheringTrackers()
    local out = {}
    if not (C_Minimap and type(C_Minimap.GetNumTrackingTypes) == "function" and type(C_Minimap.GetTrackingInfo) == "function") then
        return out
    end
    local n = SafeAPI.SafeRead(C_Minimap.GetNumTrackingTypes)
    if n == SafeAPI.UNAVAILABLE or type(n) ~= "number" or n <= 0 then
        return out
    end
    for i = 1, n do
        local ok, infoOrName, _, active, category, _, spellIDArg = pcall(C_Minimap.GetTrackingInfo, i)
        if ok then
            local name, isActive, isSpell, spellID
            if type(infoOrName) == "table" then
                name = infoOrName.name
                isActive = infoOrName.active == true
                isSpell = infoOrName.type == "spell" or infoOrName.subType == 1
                spellID = infoOrName.spellID
            else
                name = infoOrName
                isActive = active == true
                isSpell = (category == "spell")
                spellID = spellIDArg
            end
            if SafeAPI.IsSecret(name) then name = nil end
            if SafeAPI.IsSecret(spellID) or type(spellID) ~= "number" then spellID = nil end
            if type(name) == "string" and name ~= "" and (isSpell or spellID == 43308) then
                if spellID == 43308
                    or string.find(name, "약초", 1, true) or string.find(name, "광맥", 1, true)
                    or string.find(name, "광물", 1, true) or string.find(name, "보물", 1, true)
                    or string.find(name, "물고기", 1, true)
                    or string.find(name, "Herb", 1, true) or string.find(name, "Mineral", 1, true)
                    or string.find(name, "Treasure", 1, true) or string.find(name, "Fish", 1, true)
                then
                    out[#out + 1] = { index = i, name = name, active = isActive, spellID = spellID }
                end
            end
        end
    end
    return out
end

function GameAdapters.SetTrackingSafe(trackingIndex, active)
    if SafeAPI.InCombat() or type(trackingIndex) ~= "number" or trackingIndex < 1 then
        return false
    end
    if C_Minimap and type(C_Minimap.SetTracking) == "function" then
        return pcall(C_Minimap.SetTracking, trackingIndex, active == true) and true or false
    end
    return false
end
