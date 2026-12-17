-- Module: Api/Adapters/Unit.lua
-- Responsibility: Strangler Fig adapter slice (Unit) attached to ns.Api.GameAdapters.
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

function GameAdapters.IsPlayerDeadOrGhostState()
    if type(_G.UnitIsDeadOrGhost) ~= "function" then
        return nil
    end
    local v = SafeAPI.SafeRead(_G.UnitIsDeadOrGhost, "player")
    if v == UNAVAILABLE then
        return nil
    end
    return IsTruthy(v)
end

function GameAdapters.IsPlayerDeadOrGhost()
    return GameAdapters.IsPlayerDeadOrGhostState() == true
end

function GameAdapters.GetUnitQuestContext(unit)
    local tok = (type(unit) == "string" and unit ~= "") and unit or "target"
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, tok)
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return nil
        end
    end
    local isPlayer = false
    if type(_G.UnitIsPlayer) == "function" then
        local ip = SafeAPI.SafeRead(_G.UnitIsPlayer, tok)
        if ip ~= UNAVAILABLE and IsTruthy(ip) then
            isPlayer = true
        end
    end
    local name = nil
    if type(_G.UnitName) == "function" then
        local okN, rawName = pcall(_G.UnitName, tok)
        if okN and (not SafeAPI.IsSecret(rawName)) and type(rawName) == "string" and rawName ~= "" then
            name = rawName
        end
    end
    local isRelated = false
    if C_QuestLog and type(C_QuestLog.UnitIsRelatedToActiveQuest) == "function" then
        local rel = SafeAPI.SafeRead(C_QuestLog.UnitIsRelatedToActiveQuest, tok)
        if rel ~= UNAVAILABLE and IsTruthy(rel) then
            isRelated = true
        end
    elseif type(_G.UnitIsRelatedToActiveQuest) == "function" then
        local rel = SafeAPI.SafeRead(_G.UnitIsRelatedToActiveQuest, tok)
        if rel ~= UNAVAILABLE and IsTruthy(rel) then
            isRelated = true
        end
    end
    local tooltipQuestLines = {}
    if C_TooltipInfo and type(C_TooltipInfo.GetUnit) == "function" then
        local data = SafeAPI.SafeRead(C_TooltipInfo.GetUnit, tok)
        if data ~= UNAVAILABLE and type(data) == "table" then
            local rawLines = data.lines
            if (not SafeAPI.IsSecret(rawLines)) and type(rawLines) == "table" then
                local maxLines = (#rawLines > 24) and 24 or #rawLines
                for i = 1, maxLines do
                    local ln = rawLines[i]
                    if (not SafeAPI.IsSecret(ln)) and type(ln) == "table" then
                        local txt = ln.leftText
                        if (not SafeAPI.IsSecret(txt)) and type(txt) == "string" and txt ~= "" then
                            tooltipQuestLines[#tooltipQuestLines + 1] = txt
                        end
                    end
                end
            end
        end
    end
    local npcID = GameAdapters.GetUnitNpcIdSafe and GameAdapters.GetUnitNpcIdSafe(tok) or nil
    if not name and not isRelated and #tooltipQuestLines == 0 and not npcID then
        return nil
    end
    return {
        unit = tok,
        name = name or "",
        npcID = npcID,
        isPlayer = isPlayer,
        isBlizzRelated = isRelated,
        tooltipQuestLines = tooltipQuestLines,
    }
end

function GameAdapters.GetPlayerClass()
    if type(_G.UnitClass) == "function" then
        local ok, _, cls = pcall(_G.UnitClass, "player")
        if ok and (not SafeAPI.IsSecret(cls)) and type(cls) == "string" then
            return cls
        end
    end
    return nil
end

function GameAdapters.GetPlayerClassAndBuffs(spellList)
    local engClass = GameAdapters.GetPlayerClass()
    local knownSet = {}
    local activeSet = {}
    local auraReadable = (C_UnitAuras and type(C_UnitAuras.GetPlayerAuraBySpellID) == "function") and true or false
    for _, sid in ipairs(spellList or {}) do
        local isKnown = false
        if C_Spell and type(C_Spell.IsSpellKnown) == "function" then
            local k = SafeAPI.SafeRead(C_Spell.IsSpellKnown, sid)
            if k ~= UNAVAILABLE and IsTruthy(k) then isKnown = true end
        elseif type(_G.IsPlayerSpell) == "function" then
            local k = SafeAPI.SafeRead(_G.IsPlayerSpell, sid)
            if k ~= UNAVAILABLE and IsTruthy(k) then isKnown = true end
        end
        if isKnown then knownSet[sid] = true end

        if auraReadable then
            local a = SafeAPI.SafeRead(C_UnitAuras.GetPlayerAuraBySpellID, sid)
            if a == UNAVAILABLE then
                auraReadable = false
            elseif type(a) == "table" then
                activeSet[sid] = true
            end
        end
    end
    local hasMainHandEnchant = nil
    if type(_G.GetWeaponEnchantInfo) == "function" then
        local okW, mh = pcall(_G.GetWeaponEnchantInfo)
        if okW and not SafeAPI.IsSecret(mh) then
            hasMainHandEnchant = IsTruthy(mh)
        end
    end
    return engClass, knownSet, activeSet, hasMainHandEnchant, auraReadable
end

function GameAdapters.GetPlayerHealth()
    if type(_G.UnitHealth) ~= "function" or type(_G.UnitHealthMax) ~= "function" then
        return nil, nil
    end
    local hp = SafeAPI.SafeRead(_G.UnitHealth, "player")
    local hpMax = SafeAPI.SafeRead(_G.UnitHealthMax, "player")
    if hp == UNAVAILABLE or hpMax == UNAVAILABLE or type(hp) ~= "number" or type(hpMax) ~= "number" then
        return nil, nil
    end
    return hp, hpMax
end

function GameAdapters.GetPlayerXPInfo()
    if type(_G.UnitXP) ~= "function" or type(_G.UnitXPMax) ~= "function" or type(_G.UnitLevel) ~= "function" then
        return nil, nil, nil, nil, 0, false
    end
    local okX, xp = pcall(_G.UnitXP, "player")
    local okM, maxXP = pcall(_G.UnitXPMax, "player")
    local okL, lvl = pcall(_G.UnitLevel, "player")
    if not (okX and okM and okL) then
        return nil, nil, nil, nil, 0, false
    end
    if SafeAPI.IsSecret(xp) or SafeAPI.IsSecret(maxXP) or SafeAPI.IsSecret(lvl)
        or type(xp) ~= "number" or xp < 0
        or type(maxXP) ~= "number" or maxXP < 0
        or type(lvl) ~= "number" or lvl < 1
    then
        return nil, nil, nil, nil, 0, false
    end
    local maxLvl = nil
    if type(_G.GetMaxPlayerLevel) == "function" then
        local ml = SafeAPI.SafeRead(_G.GetMaxPlayerLevel)
        if ml ~= UNAVAILABLE and type(ml) == "number" and ml > 0 then
            maxLvl = ml
        end
    end
    local rested = 0
    if type(_G.GetXPExhaustion) == "function" then
        local r = SafeAPI.SafeRead(_G.GetXPExhaustion)
        if r ~= UNAVAILABLE and type(r) == "number" and r > 0 then
            rested = r
        end
    end
    return math.floor(xp), math.floor(maxXP), math.floor(lvl), maxLvl, math.floor(rested), true
end

function GameAdapters.GetPlayerName()
    if type(_G.UnitName) ~= "function" then return nil end
    local ok, name = pcall(_G.UnitName, "player")
    if ok and (not SafeAPI.IsSecret(name)) and type(name) == "string" and name ~= "" then
        return name
    end
    return nil
end

function GameAdapters.GetPlayerClassLocalized()
    if type(_G.UnitClass) ~= "function" then return nil, nil end
    local ok, loc, eng = pcall(_G.UnitClass, "player")
    if ok and (not SafeAPI.IsSecret(loc)) and (not SafeAPI.IsSecret(eng)) and type(eng) == "string" then
        return (type(loc) == "string" and loc or eng), eng
    end
    return nil, nil
end

function GameAdapters.GetPlayerLevel()
    if type(_G.UnitLevel) ~= "function" then return nil end
    local lvl = SafeAPI.SafeRead(_G.UnitLevel, "player")
    if lvl ~= UNAVAILABLE and type(lvl) == "number" and lvl >= 1 then
        return math.floor(lvl)
    end
    return nil
end

function GameAdapters.GetUnspentTalentPoints()
    if type(_G.UnitCharacterPoints) == "function" then
        local pts = SafeAPI.SafeRead(_G.UnitCharacterPoints, "player")
        if pts ~= UNAVAILABLE and type(pts) == "number" and pts >= 0 then
            return math.floor(pts)
        end
    end
    if type(_G.GetUnspentTalentPoints) == "function" then
        local pts = SafeAPI.SafeRead(_G.GetUnspentTalentPoints)
        if pts ~= UNAVAILABLE and type(pts) == "number" and pts >= 0 then
            return math.floor(pts)
        end
    end
    return nil
end

-- Returns (units, ok): ok=false when group size is unreadable while in group (Fail-Closed for F3).
function GameAdapters.GetRosterUnitTokens()
    local units = { "player" }
    local inGroup = GameAdapters.IsInGroupState()
    local isRaid = GameAdapters.IsInRaidState()
    if inGroup == nil or isRaid == nil then
        return units, false
    end
    if not inGroup then
        return units, true
    end
    if type(_G.GetNumGroupMembers) ~= "function" then
        return units, false
    end
    local n = SafeAPI.SafeRead(_G.GetNumGroupMembers)
    if n == UNAVAILABLE or type(n) ~= "number" or n <= 0 then
        return units, false
    end
    local num = math.floor(n)
    if isRaid then
        units = {}
        local cap = (num > 40) and 40 or num
        for i = 1, cap do
            units[#units + 1] = "raid" .. tostring(i)
        end
    elseif num > 1 then
        local cap = (num - 1 > 4) and 4 or (num - 1)
        for i = 1, cap do
            units[#units + 1] = "party" .. tostring(i)
        end
    end
    return units, true
end

-- Invariant I1: Checks SafeAPI.IsSecret FIRST on all 5 returns of UnitDetailedThreatSituation before any op.
function GameAdapters.GetUnitThreatSample(unit, targetUnit)
    if type(_G.UnitDetailedThreatSituation) ~= "function" then
        return nil
    end
    local target = targetUnit or "target"
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, target)
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return nil
        end
    end
    local ok, isTanking, status, scaledPct, rawPct, threatValue = pcall(_G.UnitDetailedThreatSituation, unit, target)
    if not ok then
        return nil
    end
    local name = unit
    if type(_G.UnitName) == "function" then
        local okN, rawName = pcall(_G.UnitName, unit)
        if okN and (not SafeAPI.IsSecret(rawName)) and type(rawName) == "string" and rawName ~= "" then
            name = rawName
        end
    end
    local cls = nil
    if type(_G.UnitClass) == "function" then
        local okC, _, eng = pcall(_G.UnitClass, unit)
        if okC and (not SafeAPI.IsSecret(eng)) and type(eng) == "string" then
            cls = eng
        end
    end
    if SafeAPI.IsSecret(isTanking) or SafeAPI.IsSecret(status)
        or SafeAPI.IsSecret(scaledPct) or SafeAPI.IsSecret(rawPct) or SafeAPI.IsSecret(threatValue)
    then
        return { unit = unit, name = name, class = cls, isSecret = true }
    end
    if scaledPct == nil and threatValue == nil then
        return nil
    end
    return {
        unit = unit,
        name = name,
        class = cls,
        isPlayer = GameAdapters.IsUnitPlayer(unit),
        isSecret = false,
        isTanking = IsTruthy(isTanking),
        status = (type(status) == "number") and status or 0,
        scaledPct = (type(scaledPct) == "number") and scaledPct or nil,
        rawPct = (type(rawPct) == "number") and rawPct or nil,
        threatValue = (type(threatValue) == "number") and threatValue or nil,
    }
end

function GameAdapters.GetPlayerFaction()
    if type(_G.UnitFactionGroup) ~= "function" then return nil end
    local ok, eng = pcall(_G.UnitFactionGroup, "player")
    if ok and (not SafeAPI.IsSecret(eng)) and type(eng) == "string" and eng ~= "" then
        return eng
    end
    return nil
end

function GameAdapters.GetPlayerRaceLocalized()
    if type(_G.UnitRace) ~= "function" then return nil, nil end
    local ok, loc, eng = pcall(_G.UnitRace, "player")
    if ok then
        loc = (not SafeAPI.IsSecret(loc) and type(loc) == "string" and loc ~= "") and loc or nil
        eng = (not SafeAPI.IsSecret(eng) and type(eng) == "string" and eng ~= "") and eng or nil
        return loc, eng
    end
    return nil, nil
end

-- KPI-10: Secret-safe Combo Points reader (Rogue / Feral Druid)
function GameAdapters.GetComboPointsSafe()
    if type(_G.UnitPower) == "function" then
        local pts = SafeAPI.SafeRead(_G.UnitPower, "player", 4)
        local maxP = (type(_G.UnitPowerMax) == "function") and SafeAPI.SafeRead(_G.UnitPowerMax, "player", 4) or 5
        if pts ~= UNAVAILABLE and type(pts) == "number" then
            return pts, (maxP ~= UNAVAILABLE and type(maxP) == "number" and maxP > 0) and maxP or 5
        end
    end
    if type(_G.GetComboPoints) == "function" then
        local pts = SafeAPI.SafeRead(_G.GetComboPoints, "player", "target")
        if pts ~= UNAVAILABLE and type(pts) == "number" then
            return pts, 5
        end
    end
    return 0, 5
end

-- Secret-safe target hostility classifier: returns true (hostile), false (friendly/non-hostile), or nil (no target/unreadable).
function GameAdapters.IsTargetHostileSafe()
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, "target")
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return nil
        end
    end
    if type(_G.UnitCanAttack) == "function" then
        local atk = SafeAPI.SafeRead(_G.UnitCanAttack, "player", "target")
        if atk ~= UNAVAILABLE then
            return IsTruthy(atk)
        end
    end
    return nil
end

-- KPI-10: Secret-safe & combat-safe Target Range check using CheckInteractDistance (B2: skipped in combat to avoid ADDON_ACTION_BLOCKED)
function GameAdapters.GetTargetRangeFlags()
    if SafeAPI.InCombat() then
        return true, nil, nil, nil, nil
    end
    if type(_G.UnitExists) ~= "function" then return false end
    local ex = SafeAPI.SafeRead(_G.UnitExists, "target")
    if ex == UNAVAILABLE or not IsTruthy(ex) then
        return false
    end
    if type(_G.CheckInteractDistance) ~= "function" then
        return true, nil, nil, nil, nil
    end
    local function CheckDist(idx)
        local v = SafeAPI.SafeRead(_G.CheckInteractDistance, "target", idx)
        if v == UNAVAILABLE then return nil end
        return IsTruthy(v)
    end
    return true, CheckDist(3), CheckDist(2), CheckDist(1), CheckDist(4)
end

-- KPI-12: Extended Character Stats (nil-safe, zero fabricated zeros)
function GameAdapters.GetExtendedCharacterStats()
    local st = {}
    if type(_G.UnitAttackPower) == "function" then
        local ok, base, pos, neg = pcall(_G.UnitAttackPower, "player")
        if ok and (not SafeAPI.IsSecret(base)) and type(base) == "number" then
            local p = (not SafeAPI.IsSecret(pos) and type(pos) == "number") and pos or 0
            local n = (not SafeAPI.IsSecret(neg) and type(neg) == "number") and neg or 0
            st.attackPower = base + p + n
        end
    end
    if type(_G.GetCritChance) == "function" then
        local v = SafeAPI.SafeRead(_G.GetCritChance)
        if v ~= UNAVAILABLE and type(v) == "number" then st.meleeCrit = v end
    end
    if type(_G.GetSpellCritChance) == "function" then
        local best = nil
        for school = 2, 7 do
            local v = SafeAPI.SafeRead(_G.GetSpellCritChance, school)
            if v ~= UNAVAILABLE and type(v) == "number" and (not best or v > best) then best = v end
        end
        st.spellCrit = best
    end
    if type(_G.GetSpellBonusDamage) == "function" then
        local best = nil
        for school = 2, 7 do
            local v = SafeAPI.SafeRead(_G.GetSpellBonusDamage, school)
            if v ~= UNAVAILABLE and type(v) == "number" and (not best or v > best) then best = v end
        end
        st.spellPower = best
    end
    if type(_G.UnitArmor) == "function" then
        local ok, _, eff = pcall(_G.UnitArmor, "player")
        if ok and (not SafeAPI.IsSecret(eff)) and type(eff) == "number" then st.armor = eff end
    end
    if type(_G.GetDodgeChance) == "function" then
        local v = SafeAPI.SafeRead(_G.GetDodgeChance)
        if v ~= UNAVAILABLE and type(v) == "number" then st.dodge = v end
    end
    if type(_G.GetParryChance) == "function" then
        local v = SafeAPI.SafeRead(_G.GetParryChance)
        if v ~= UNAVAILABLE and type(v) == "number" then st.parry = v end
    end
    if type(_G.GetBlockChance) == "function" then
        local v = SafeAPI.SafeRead(_G.GetBlockChance)
        if v ~= UNAVAILABLE and type(v) == "number" then st.block = v end
    end
    if type(_G.GetUnitSpeed) == "function" then
        local ok, curSpd, runSpd = pcall(_G.GetUnitSpeed, "player")
        local eff = (ok and not SafeAPI.IsSecret(runSpd) and type(runSpd) == "number" and runSpd > 0) and runSpd
            or ((ok and not SafeAPI.IsSecret(curSpd) and type(curSpd) == "number" and curSpd >= 0) and curSpd or nil)
        if eff ~= nil then
            st.moveSpeedPct = math.floor((eff / 7.0) * 100 + 0.5)
        end
    end
    -- Phase 3 v6 extended stats (Carbon audit: Healing, Ranged AP, MP5 cast/base, Melee/Spell Hit%)
    st.meleeAP = st.attackPower
    st.speedPct = st.moveSpeedPct
    if type(_G.GetSpellBonusHealing) == "function" then
        local h = SafeAPI.SafeRead(_G.GetSpellBonusHealing)
        if h ~= UNAVAILABLE and type(h) == "number" then st.healingPower = h end
    end
    if type(_G.UnitRangedAttackPower) == "function" then
        local ok, base, pos, neg = pcall(_G.UnitRangedAttackPower, "player")
        if ok and (not SafeAPI.IsSecret(base)) and type(base) == "number" then
            local p = (not SafeAPI.IsSecret(pos) and type(pos) == "number") and pos or 0
            local n = (not SafeAPI.IsSecret(neg) and type(neg) == "number") and neg or 0
            st.rangedAP = base + p + n
        end
    end
    if type(_G.GetManaRegen) == "function" then
        local ok, base, casting = pcall(_G.GetManaRegen)
        if ok and (not SafeAPI.IsSecret(base)) and type(base) == "number" then
            st.mp5Base = math.floor(base * 5 + 0.5)
            st.mp5Cast = ((not SafeAPI.IsSecret(casting)) and type(casting) == "number") and math.floor(casting * 5 + 0.5) or nil
        end
    end
    if type(_G.GetHitModifier) == "function" then
        local mh = SafeAPI.SafeRead(_G.GetHitModifier)
        if mh ~= UNAVAILABLE and type(mh) == "number" then st.meleeHitPct = mh end
    end
    if type(_G.GetSpellHitModifier) == "function" then
        local sh = SafeAPI.SafeRead(_G.GetSpellHitModifier)
        if sh ~= UNAVAILABLE and type(sh) == "number" then st.spellHitPct = sh end
    end
    return st
end

function GameAdapters.GetPlayerXPSnapshot()
    local cur = (type(_G.UnitXP) == "function") and SafeAPI.SafeRead(_G.UnitXP, "player") or UNAVAILABLE
    local maxV = (type(_G.UnitXPMax) == "function") and SafeAPI.SafeRead(_G.UnitXPMax, "player") or UNAVAILABLE
    if cur == UNAVAILABLE or maxV == UNAVAILABLE or type(cur) ~= "number" or type(maxV) ~= "number" or maxV <= 0 then
        return nil
    end
    local rest = (type(_G.GetXPExhaustion) == "function") and SafeAPI.SafeRead(_G.GetXPExhaustion) or UNAVAILABLE
    local restNum = (rest ~= UNAVAILABLE and type(rest) == "number" and rest > 0) and rest or 0
    return {
        xp = cur,
        xpMax = maxV,
        xpPct = math.floor((cur / maxV) * 100 + 0.5),
        restedPct = math.floor((restNum / maxV) * 100 + 0.5),
    }
end

function GameAdapters.IsPlayerFeignDeath()
    if type(_G.UnitIsFeignDeath) == "function" then
        local v = SafeAPI.SafeRead(_G.UnitIsFeignDeath, "player")
        return v ~= SafeAPI.UNAVAILABLE and v == true
    end
    return false
end

function GameAdapters.IsPlayerMounted()
    if type(_G.IsMounted) == "function" then
        local v = SafeAPI.SafeRead(_G.IsMounted)
        return v ~= SafeAPI.UNAVAILABLE and v == true
    end
    return false
end

function GameAdapters.IsPlayerResting()
    if type(_G.IsResting) == "function" then
        local v = SafeAPI.SafeRead(_G.IsResting)
        if v ~= SafeAPI.UNAVAILABLE then
            return v == true
        end
    end
    return nil
end

function GameAdapters.HasNewMailSafe()
    if type(_G.HasNewMail) == "function" then
        local v = SafeAPI.SafeRead(_G.HasNewMail)
        if v ~= SafeAPI.UNAVAILABLE then
            return v == true
        end
    end
    return nil
end

function GameAdapters.GetBagItemCountsSnapshot(maxUnique)
    local cap = (type(maxUnique) == "number" and maxUnique > 0) and math.floor(maxUnique) or 200
    if type(_G.C_Container) ~= "table" or type(_G.C_Container.GetContainerNumSlots) ~= "function" then
        return nil, false
    end
    local getNumSlots = _G.C_Container.GetContainerNumSlots
    local getItemInfo = (type(_G.C_Container.GetContainerItemInfo) == "function") and _G.C_Container.GetContainerItemInfo or nil
    local getItemID = (type(_G.C_Container.GetContainerItemID) == "function") and _G.C_Container.GetContainerItemID or nil
    local counts = {}
    local unique = 0
    local truncated = false
    for bag = 0, 4 do
        local slots = SafeAPI.SafeRead(getNumSlots, bag)
        if slots ~= UNAVAILABLE and type(slots) == "number" and slots > 0 then
            for slot = 1, slots do
                local itemID, stackCount
                if getItemInfo then
                    local info = SafeAPI.SafeRead(getItemInfo, bag, slot)
                    if info ~= UNAVAILABLE and type(info) == "table" then
                        local rawID = info.itemID
                        local rawStack = info.stackCount
                        if not SafeAPI.IsSecret(rawID) then itemID = rawID end
                        if not SafeAPI.IsSecret(rawStack) then stackCount = rawStack end
                    end
                end
                if itemID == nil and getItemID then
                    local id = SafeAPI.SafeRead(getItemID, bag, slot)
                    if id ~= UNAVAILABLE and not SafeAPI.IsSecret(id) then
                        itemID = id
                        stackCount = 1
                    end
                end
                if type(itemID) == "number" and itemID > 0 then
                    local qty = (type(stackCount) == "number" and stackCount > 0) and math.floor(stackCount) or 1
                    if counts[itemID] then
                        counts[itemID] = counts[itemID] + qty
                    elseif unique < cap then
                        counts[itemID] = qty
                        unique = unique + 1
                    else
                        truncated = true
                    end
                end
            end
        end
    end
    return (unique > 0) and counts or nil, truncated
end

function GameAdapters.GetPlayerCharKeySafe()
    local name = GameAdapters.GetPlayerName()
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local realm = SafeAPI.GetCanonicalRealm()
    if realm == nil or realm == UNAVAILABLE or type(realm) ~= "string" or realm == "" then
        return nil
    end
    return name .. "-" .. realm
end

-- ============================================================================
-- v6.9 Unit/Raid Frame 1.60.1 (12.1 Engine) Secret-Safe C++ Bridge Helpers
-- ============================================================================

-- Builds a WoW 12.1 ColorCurve from pure Domain point specs ({ x, r, g, b, a }).
-- Returns nil cleanly on older/mock environments where C_CurveUtil or CreateColor is absent.
function GameAdapters.BuildColorCurve(points)
    if type(points) ~= "table" or #points < 2 then
        return nil
    end
    if not (C_CurveUtil and type(C_CurveUtil.CreateColorCurve) == "function" and type(_G.CreateColor) == "function") then
        return nil
    end
    local ok, curve = pcall(C_CurveUtil.CreateColorCurve)
    if not ok or type(curve) ~= "table" then
        return nil
    end
    if type(curve.SetType) == "function" and _G.Enum and _G.Enum.LuaCurveType and _G.Enum.LuaCurveType.Linear then
        pcall(curve.SetType, curve, _G.Enum.LuaCurveType.Linear)
    end
    if type(curve.AddPoint) ~= "function" then
        return nil
    end
    for i = 1, #points do
        local p = points[i]
        local okC, col = pcall(_G.CreateColor, p.r, p.g, p.b, p.a)
        if okC and col ~= nil then
            pcall(curve.AddPoint, curve, p.x, col)
        end
    end
    return curve
end

-- Evaluates UnitHealthPercent(unit, true, curve) and feeds the opaque alpha directly into targetFrame:SetAlpha().
-- ZERO Lua comparisons or boolean tests ever touch the secret alpha value.
function GameAdapters.ApplyHealthCurveAlphaOpaque(unit, targetFrame, curve)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" or type(targetFrame) ~= "table" or type(targetFrame.SetAlpha) ~= "function" then
        return false
    end
    if curve == nil or type(_G.UnitHealthPercent) ~= "function" then
        return false
    end
    local ok, color = pcall(_G.UnitHealthPercent, unit, true, curve)
    if not ok or type(color) ~= "table" or type(color.GetRGBA) ~= "function" then
        return false
    end
    local okR, _, _, _, alphaVal = pcall(color.GetRGBA, color)
    if not okR then
        return false
    end
    local okA = pcall(targetFrame.SetAlpha, targetFrame, alphaVal)
    return okA == true
end

-- Applies opaque class color from UnitClassBase -> C_ClassColor.GetClassColor directly onto a StatusBar or Texture.
-- Even when UnitClassBase returns a secret value (e.g. PvP/Arena), C_ClassColor.GetClassColor resolves it C-side.
function GameAdapters.ApplyClassColorOpaque(unit, region, alpha)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" or type(region) ~= "table" then
        return false
    end
    if type(_G.UnitClassBase) ~= "function" or not (C_ClassColor and type(C_ClassColor.GetClassColor) == "function") then
        return false
    end
    local okU, cls = pcall(_G.UnitClassBase, unit)
    if not okU or cls == nil then
        return false
    end
    local okC, col = pcall(C_ClassColor.GetClassColor, cls)
    if not okC or type(col) ~= "table" or type(col.GetRGB) ~= "function" then
        return false
    end
    local okRGB, r, g, b = pcall(col.GetRGB, col)
    if not okRGB then
        return false
    end
    local a = (type(alpha) == "number") and alpha or 1.0
    if type(region.SetStatusBarColor) == "function" then
        return pcall(region.SetStatusBarColor, region, r, g, b, a) == true
    elseif type(region.SetVertexColor) == "function" then
        return pcall(region.SetVertexColor, region, r, g, b, a) == true
    elseif type(region.SetColorTexture) == "function" then
        return pcall(region.SetColorTexture, region, r, g, b, a) == true
    end
    return false
end

-- Secret-safe friendly range check: prefers C_Spell.IsSpellInRange (plain boolean in 12.1),
-- returns (inRangeOrNil, isSecretBool, rawSecretBool).
function GameAdapters.CheckFriendlyUnitRange(unit, friendlySpellId)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return true, false, nil
    end
    if type(_G.UnitIsUnit) == "function" then
        local okSelf, isSelf = pcall(_G.UnitIsUnit, unit, "player")
        if okSelf and (not SafeAPI.IsSecret(isSelf)) and isSelf == true then
            return true, false, nil
        end
    end
    if type(friendlySpellId) == "number" and friendlySpellId > 0 and C_Spell and type(C_Spell.IsSpellInRange) == "function" then
        local okS, res = pcall(C_Spell.IsSpellInRange, friendlySpellId, unit)
        if okS and (not SafeAPI.IsSecret(res)) and type(res) == "boolean" then
            return res, false, nil
        end
    end
    if type(_G.UnitInRange) == "function" then
        local okR, inRange, checked = pcall(_G.UnitInRange, unit)
        if okR then
            if SafeAPI.IsSecret(inRange) then
                return nil, true, inRange
            end
            if (not SafeAPI.IsSecret(checked)) and checked == false then
                return true, false, nil
            end
            if type(inRange) == "boolean" then
                return inRange, false, nil
            end
        end
    end
    return true, false, nil
end

-- Secret-safe UnitAffectingCombat(unit) check (returns true / false / nil).
function GameAdapters.IsUnitInCombatSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" or type(_G.UnitAffectingCombat) ~= "function" then
        return nil
    end
    local v = SafeAPI.SafeRead(_G.UnitAffectingCombat, unit)
    if v == UNAVAILABLE then
        return nil
    end
    return IsTruthy(v)
end

-- Secret-safe UnitThreatSituation(unit) check (returns 0..3 or nil).
function GameAdapters.GetUnitThreatSituationSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" or type(_G.UnitThreatSituation) ~= "function" then
        return nil
    end
    local v = SafeAPI.SafeRead(_G.UnitThreatSituation, unit)
    if v == UNAVAILABLE or type(v) ~= "number" then
        return nil
    end
    return v
end

-- Secret-safe personal targeted enemy cast reader (12.1 verified: UnitIsUnit(caster.."target", "player") is allowed).
-- Returns table { caster, spellId, name, icon, important, endTime, isChannel } or nil.
function GameAdapters.ReadEnemyCastTargetingPlayer(casterUnit)
    if SafeAPI.IsSecret(casterUnit) or type(casterUnit) ~= "string" or casterUnit == "" then
        return nil
    end
    if type(_G.UnitExists) ~= "function" or type(_G.UnitCanAttack) ~= "function" or type(_G.UnitIsUnit) ~= "function" then
        return nil
    end
    local ex = SafeAPI.SafeRead(_G.UnitExists, casterUnit)
    if ex == UNAVAILABLE or not IsTruthy(ex) then
        return nil
    end
    local hostile = SafeAPI.SafeRead(_G.UnitCanAttack, "player", casterUnit)
    if hostile == UNAVAILABLE or not IsTruthy(hostile) then
        return nil
    end
    local targetingMe = SafeAPI.SafeRead(_G.UnitIsUnit, casterUnit .. "target", "player")
    if targetingMe == UNAVAILABLE or not IsTruthy(targetingMe) then
        return nil
    end

    local isChannel = false
    local name, icon, endTimeMs, spellId
    if type(_G.UnitCastingInfo) == "function" then
        local okC, cName, _, cTex, _, cEnd, _, _, _, cSpellId = pcall(_G.UnitCastingInfo, casterUnit)
        if okC and (not SafeAPI.IsSecret(cName)) and type(cName) == "string" and cName ~= "" then
            name = cName
            icon = (not SafeAPI.IsSecret(cTex)) and cTex or nil
            endTimeMs = (not SafeAPI.IsSecret(cEnd)) and type(cEnd) == "number" and cEnd or nil
            spellId = (not SafeAPI.IsSecret(cSpellId)) and type(cSpellId) == "number" and cSpellId or nil
        end
    end
    if not name and type(_G.UnitChannelInfo) == "function" then
        local okCh, chName, _, chTex, _, chEnd, _, _, chSpellId = pcall(_G.UnitChannelInfo, casterUnit)
        if okCh and (not SafeAPI.IsSecret(chName)) and type(chName) == "string" and chName ~= "" then
            isChannel = true
            name = chName
            icon = (not SafeAPI.IsSecret(chTex)) and chTex or nil
            endTimeMs = (not SafeAPI.IsSecret(chEnd)) and type(chEnd) == "number" and chEnd or nil
            spellId = (not SafeAPI.IsSecret(chSpellId)) and type(chSpellId) == "number" and chSpellId or nil
        end
    end
    if not name then
        return nil
    end
    local resolvedSpellId = (type(spellId) == "number" and spellId > 0) and spellId or 1
    local important = false
    if type(spellId) == "number" and spellId > 0 and C_Spell and type(C_Spell.IsSpellImportant) == "function" then
        local imp = SafeAPI.SafeRead(C_Spell.IsSpellImportant, spellId)
        if imp ~= UNAVAILABLE and IsTruthy(imp) then
            important = true
        end
    end
    return {
        caster = casterUnit,
        spellId = resolvedSpellId,
        name = name,
        icon = icon,
        important = important,
        endTime = (type(endTimeMs) == "number" and endTimeMs > 0) and (endTimeMs / 1000.0) or 0,
        isChannel = isChannel,
    }
end

-- OOC-safe Blizzard native Click Casting window toggle.
function GameAdapters.OpenBlizzardClickCast()
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if type(_G.ToggleClickBindingFrame) == "function" then
        local ok = pcall(_G.ToggleClickBindingFrame)
        return ok == true, ok and "OK" or "FAILED"
    end
    return false, "UNAVAILABLE"
end

-- v6.10.4: Secret-safe unit health reader for party/raid HP% overlay (returns nil, nil on Secret values).
function GameAdapters.GetUnitHealthSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil, nil
    end
    if type(_G.UnitHealth) ~= "function" or type(_G.UnitHealthMax) ~= "function" then
        return nil, nil
    end
    local cur = SafeAPI.SafeRead(_G.UnitHealth, unit)
    local maxH = SafeAPI.SafeRead(_G.UnitHealthMax, unit)
    if cur == UNAVAILABLE or maxH == UNAVAILABLE
        or type(cur) ~= "number" or cur ~= cur
        or type(maxH) ~= "number" or maxH ~= maxH or maxH <= 0
    then
        return nil, nil
    end
    return cur, maxH
end

-- v6.9.8 Cell-Lite: Secret-safe party/raid unit status, role, class, health, and mana snapshot (Fail-Closed on missing/secret APIs).
function GameAdapters.GetRaidUnitSnapshot(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil
    end
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, unit)
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return nil
        end
    end
    local classFile = nil
    if type(_G.UnitClass) == "function" then
        local okC, _, eng = pcall(_G.UnitClass, unit)
        if okC and (not SafeAPI.IsSecret(eng)) and type(eng) == "string" and eng ~= "" then
            classFile = eng
        end
    elseif type(_G.UnitClassBase) == "function" then
        local okC, eng = pcall(_G.UnitClassBase, unit)
        if okC and (not SafeAPI.IsSecret(eng)) and type(eng) == "string" and eng ~= "" then
            classFile = eng
        end
    end
    local connected = nil
    if type(_G.UnitIsConnected) == "function" then
        local c = SafeAPI.SafeRead(_G.UnitIsConnected, unit)
        if c == UNAVAILABLE then
            connected = nil
        else
            connected = IsTruthy(c)
        end
    end
    local dead = nil
    if type(_G.UnitIsDead) == "function" then
        local d = SafeAPI.SafeRead(_G.UnitIsDead, unit)
        if d == UNAVAILABLE then
            dead = nil
        else
            dead = IsTruthy(d)
        end
    end
    local ghost = nil
    if type(_G.UnitIsGhost) == "function" then
        local g = SafeAPI.SafeRead(_G.UnitIsGhost, unit)
        if g == UNAVAILABLE then
            ghost = nil
        else
            ghost = IsTruthy(g)
        end
    end
    local guid = nil
    if type(_G.UnitGUID) == "function" then
        local gId = SafeAPI.SafeRead(_G.UnitGUID, unit)
        if gId ~= UNAVAILABLE and type(gId) == "string" and gId ~= "" then
            guid = gId
        end
    end
    local incomingRez = false
    if type(_G.UnitHasIncomingResurrection) == "function" then
        local r = SafeAPI.SafeRead(_G.UnitHasIncomingResurrection, unit)
        if r ~= UNAVAILABLE then
            incomingRez = IsTruthy(r)
        end
    end
    local inCombat = GameAdapters.IsUnitInCombatSafe(unit) == true
    local role = nil
    if type(_G.UnitGroupRolesAssigned) == "function" then
        local rl = SafeAPI.SafeRead(_G.UnitGroupRolesAssigned, unit)
        if rl ~= UNAVAILABLE and type(rl) == "string" and rl ~= "" and rl ~= "NONE" then
            role = rl
        end
    end
    local isLeader = false
    if type(_G.UnitIsGroupLeader) == "function" then
        local ld = SafeAPI.SafeRead(_G.UnitIsGroupLeader, unit)
        if ld ~= UNAVAILABLE then
            isLeader = IsTruthy(ld)
        end
    end
    local hpCur, hpMax = GameAdapters.GetUnitHealthSafe(unit)
    local powerType, powerCur, powerMax = nil, nil, nil
    if type(_G.UnitPowerType) == "function" then
        local okPT, pt = pcall(_G.UnitPowerType, unit)
        if okPT and (not SafeAPI.IsSecret(pt)) and type(pt) == "number" then
            powerType = pt
        end
    end
    local manaCur, manaMax = nil, nil
    local wantMana = (powerType == 0)
        or (classFile == "DRUID" or classFile == "PRIEST" or classFile == "SHAMAN")
    if wantMana and type(_G.UnitPower) == "function" and type(_G.UnitPowerMax) == "function" then
        local cur = SafeAPI.SafeRead(_G.UnitPower, unit, 0)
        local maxP = SafeAPI.SafeRead(_G.UnitPowerMax, unit, 0)
        if cur ~= UNAVAILABLE and maxP ~= UNAVAILABLE
            and type(cur) == "number" and cur == cur
            and type(maxP) == "number" and maxP == maxP and maxP > 0
        then
            manaCur = cur
            manaMax = maxP
            if powerType == 0 then
                powerCur = cur
                powerMax = maxP
            end
        end
    end
    local usesMana = nil
    if powerType ~= nil then
        usesMana = (powerType == 0)
    end
    return {
        guid = guid,
        classFile = classFile,
        connected = connected,
        dead = dead,
        ghost = ghost,
        alive = (dead == false) and (ghost == false),
        incomingRez = incomingRez,
        inCombat = inCombat,
        role = role,
        isLeader = isLeader,
        hpCur = hpCur,
        hpMax = hpMax,
        powerType = powerType,
        usesMana = usesMana,
        powerCur = powerCur,
        powerMax = powerMax,
        manaCur = manaCur,
        manaMax = manaMax,
    }
end

-- ============================================================================
-- v6.16.0 Party/Raid 12.1 Secret-Safe Heal Prediction Calculator & Mana Bar Lock
-- ============================================================================
local _healPredMode = nil -- nil (unprobed) | "calculator" | "legacy" | "none"
local _healPredCalc = nil
local _healPredCalcFails = 0

function GameAdapters.ResetHealPredictionCapability()
    _healPredMode = nil
    _healPredCalc = nil
    _healPredCalcFails = 0
end

local function EnsureHealPredictionMode()
    if _healPredMode ~= nil then
        return _healPredMode
    end
    if type(_G.CreateUnitHealPredictionCalculator) == "function"
        and type(_G.UnitGetDetailedHealPrediction) == "function"
        and _healPredCalcFails < 3
    then
        local ok, calc = pcall(_G.CreateUnitHealPredictionCalculator)
        if ok and calc ~= nil and (type(calc) == "table" or type(calc) == "userdata") then
            _healPredCalc = calc
            _healPredMode = "calculator"
            _healPredCalcFails = 0
            return _healPredMode
        end
        _healPredCalcFails = _healPredCalcFails + 1
        -- Transient creation failure: fall back to legacy API if available for this call without permanently locking out calculator until 3 consecutive failures
        if _healPredCalcFails < 3 then
            if type(_G.UnitGetIncomingHeals) == "function" or type(_G.UnitGetTotalAbsorbs) == "function" then
                return "legacy"
            end
            return "none"
        end
    end
    if type(_G.UnitGetIncomingHeals) == "function" or type(_G.UnitGetTotalAbsorbs) == "function" then
        _healPredMode = "legacy"
        return _healPredMode
    end
    _healPredMode = "none"
    return _healPredMode
end

-- Secret-safe opaque incoming heal & absorb reader:
-- Uses 12.1 UnitHealPredictionCalculator (zero per-tick allocations) with legacy fallback and Fail-Closed nil.
-- NEVER compares Secret Values with `~= nil` or arithmetic; uses `type(v) ~= "nil"` exclusively.
function GameAdapters.CollectRawHealPrediction(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil
    end
    local mode = EnsureHealPredictionMode()
    if mode == "calculator" and _healPredCalc ~= nil and type(_G.UnitGetDetailedHealPrediction) == "function" then
        -- Reset reusable calculator before each unit evaluation to prevent cross-unit field bleed
        if type(_healPredCalc.Reset) == "function" then
            pcall(_healPredCalc.Reset, _healPredCalc)
        end
        local ok = pcall(_G.UnitGetDetailedHealPrediction, unit, "player", _healPredCalc)
        if not ok then
            return nil
        end
        local inHeal = nil
        local absorb = nil
        if type(_healPredCalc.GetIncomingHeals) == "function" then
            local okH, totalH = pcall(_healPredCalc.GetIncomingHeals, _healPredCalc)
            if okH and type(totalH) ~= "nil" then
                inHeal = totalH
            end
        end
        if type(_healPredCalc.GetDamageAbsorbs) == "function" then
            local okA, totalA = pcall(_healPredCalc.GetDamageAbsorbs, _healPredCalc)
            if okA and type(totalA) ~= "nil" then
                absorb = totalA
            end
        elseif type(_healPredCalc.GetTotalAbsorbs) == "function" then
            local okA, totalA = pcall(_healPredCalc.GetTotalAbsorbs, _healPredCalc)
            if okA and type(totalA) ~= "nil" then
                absorb = totalA
            end
        end
        return {
            inHeal = inHeal,
            absorb = absorb,
            source = "calculator",
        }
    elseif mode == "legacy" then
        local inHeal = nil
        local absorb = nil
        if type(_G.UnitGetIncomingHeals) == "function" then
            local okH, h = pcall(_G.UnitGetIncomingHeals, unit)
            if okH and type(h) ~= "nil" then
                inHeal = h
            end
        end
        if type(_G.UnitGetTotalAbsorbs) == "function" then
            local okA, a = pcall(_G.UnitGetTotalAbsorbs, unit)
            if okA and type(a) ~= "nil" then
                absorb = a
            end
        end
        return {
            inHeal = inHeal,
            absorb = absorb,
            source = "legacy",
        }
    end
    return nil
end

-- Secret-safe opaque Mana (powerType 0) reader for Druid/Priest/Shaman shapeshift mana-lock.
function GameAdapters.CollectRawUnitMana(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil, nil
    end
    if type(_G.UnitPower) ~= "function" or type(_G.UnitPowerMax) ~= "function" then
        return nil, nil
    end
    local okC, mc = pcall(_G.UnitPower, unit, 0)
    local okM, mm = pcall(_G.UnitPowerMax, unit, 0)
    if okC and okM and type(mc) ~= "nil" and type(mm) ~= "nil" then
        return mc, mm
    end
    return nil, nil
end

-- v6.17.0 (F1 Phase 2 · DandersFrames v6.1 BM): Secret-safe Hunter Pet Happiness & Loyalty reader (Fail-Closed nil).
function GameAdapters.GetPetHappinessSafe()
    if type(_G.UnitExists) == "function" then
        local ex = SafeAPI.SafeRead(_G.UnitExists, "pet")
        if ex == UNAVAILABLE or not IsTruthy(ex) then
            return nil
        end
    end
    if type(_G.GetPetHappiness) ~= "function" then
        return nil
    end
    local ok, hap, dmgPct, loyRate = pcall(_G.GetPetHappiness)
    if (not ok) or SafeAPI.IsSecret(hap) or type(hap) ~= "number" or hap < 1 or hap > 3 then
        return nil
    end
    local safeDmg = ((not SafeAPI.IsSecret(dmgPct)) and type(dmgPct) == "number") and dmgPct or nil
    local safeLoy = ((not SafeAPI.IsSecret(loyRate)) and type(loyRate) == "number") and loyRate or 0
    return {
        happiness = hap,
        damagePct = safeDmg,
        loyaltyRate = safeLoy,
    }
end

-- v6.17.0 (F5): Read-only Shaman active totem slots (1=Fire, 2=Earth, 3=Water, 4=Air; Fail-Closed empty table).
-- v6.17.5: Preserves active slots when combat GetTotemInfo startTime/duration become 12.1 Secret Values.
function GameAdapters.GetShamanTotemsSafe()
    local out = {}
    if type(_G.GetTotemInfo) ~= "function" then
        return out
    end
    for slot = 1, 4 do
        local ok, have, name, startTime, duration, icon = pcall(_G.GetTotemInfo, slot)
        if ok and (not SafeAPI.IsSecret(have)) and IsTruthy(have) then
            local stSec = SafeAPI.IsSecret(startTime)
            local durSec = SafeAPI.IsSecret(duration)
            local safeName = ((not SafeAPI.IsSecret(name)) and type(name) == "string") and name or ""
            local safeIcon = (not SafeAPI.IsSecret(icon)) and icon or nil
            if (not stSec) and (not durSec) and type(startTime) == "number" and type(duration) == "number" and duration > 0 then
                out[#out + 1] = {
                    slot = slot,
                    name = safeName,
                    startTime = startTime,
                    duration = duration,
                    icon = safeIcon,
                    durationSecret = false,
                }
            elseif stSec or durSec then
                out[#out + 1] = {
                    slot = slot,
                    name = safeName,
                    startTime = nil,
                    duration = nil,
                    icon = safeIcon,
                    durationSecret = true,
                }
            end
        end
    end
    return out
end

-- ============================================================================
-- v6.10.0 Dungeon Boss Checklist & Tooltip: Secret-safe NPC ID & dead creature observers
-- ============================================================================

function GameAdapters.ParseCreatureNpcIdFromGUID(guid)
    if SafeAPI.IsSecret(guid) or type(guid) ~= "string" or guid == "" then
        return nil
    end
    local idStr = string_match(guid, "^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
        or string_match(guid, "^Vehicle%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
    if not idStr then
        return nil
    end
    local n = tonumber(idStr)
    if type(n) == "number" and n > 0 then
        return n
    end
    return nil
end

function GameAdapters.GetUnitNpcIdSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil
    end
    if type(_G.UnitGUID) ~= "function" then
        return nil
    end
    local guid = SafeAPI.SafeRead(_G.UnitGUID, unit)
    if guid == UNAVAILABLE then
        return nil
    end
    return GameAdapters.ParseCreatureNpcIdFromGUID(guid)
end

local ALLOWED_DEAD_UNITS = {
    target = true,
    mouseover = true,
    focus = true,
}

-- Strict allowlist + zero-allocation hot-path observer:
-- returns (npcID, name) ONLY when unit is a positively validated dead non-player Creature/Vehicle.
function GameAdapters.GetDeadCreatureIdentity(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil, nil
    end
    if not ALLOWED_DEAD_UNITS[unit] then
        local b1 = string.byte(unit, 1)
        local isBossTok = (b1 == 98 and string.sub(unit, 1, 4) == "boss")
        local isPlateTok = (b1 == 110 and string.sub(unit, 1, 9) == "nameplate")
        if not (isBossTok or isPlateTok) then
            return nil, nil
        end
    end
    if type(_G.UnitIsDead) ~= "function" then
        return nil, nil
    end
    local dead = SafeAPI.SafeRead(_G.UnitIsDead, unit)
    if dead == UNAVAILABLE or dead ~= true then
        return nil, nil
    end
    if type(_G.UnitIsPlayer) ~= "function" then
        return nil, nil
    end
    local ip = SafeAPI.SafeRead(_G.UnitIsPlayer, unit)
    if ip == UNAVAILABLE or ip ~= false then
        return nil, nil
    end
    if type(_G.UnitGUID) ~= "function" then
        return nil, nil, nil
    end
    local guid = SafeAPI.SafeRead(_G.UnitGUID, unit)
    if guid == UNAVAILABLE then
        return nil, nil, nil
    end
    local npcID = GameAdapters.ParseCreatureNpcIdFromGUID(guid)
    if not npcID then
        return nil, nil, nil
    end
    local name = nil
    if type(_G.UnitName) == "function" then
        local okN, rawName = pcall(_G.UnitName, unit)
        if okN and (not SafeAPI.IsSecret(rawName)) and type(rawName) == "string" and rawName ~= "" then
            name = rawName
        end
    end
    return npcID, name, guid
end

-- ============================================================================
-- v6.11.0 Party Status Overview HUD: Secret-Safe Zone, ReadyCheck & Roster Collector
-- ============================================================================

function GameAdapters.GetUnitZoneNameSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return nil
    end
    if unit == "player" then
        if type(_G.GetRealZoneText) == "function" then
            local z = SafeAPI.SafeRead(_G.GetRealZoneText)
            if z ~= UNAVAILABLE and type(z) == "string" and z ~= "" then
                return z
            end
        end
        if type(_G.GetZoneText) == "function" then
            local z = SafeAPI.SafeRead(_G.GetZoneText)
            if z ~= UNAVAILABLE and type(z) == "string" and z ~= "" then
                return z
            end
        end
    end
    if C_Map and type(C_Map.GetBestMapForUnit) == "function" and type(C_Map.GetMapInfo) == "function" then
        local mapID = SafeAPI.SafeRead(C_Map.GetBestMapForUnit, unit)
        if mapID ~= UNAVAILABLE and type(mapID) == "number" and mapID > 0 then
            local info = SafeAPI.SafeRead(C_Map.GetMapInfo, mapID)
            if info ~= UNAVAILABLE and type(info) == "table" and (not SafeAPI.IsSecret(info.name)) and type(info.name) == "string" and info.name ~= "" then
                return info.name
            end
        end
    end
    if type(_G.GetRaidRosterInfo) == "function" then
        local idx = tonumber(string_match(unit, "^raid(%d+)$"))
        if idx and idx >= 1 then
            local okR, _, _, _, _, _, _, zone = pcall(_G.GetRaidRosterInfo, idx)
            if okR and (not SafeAPI.IsSecret(zone)) and type(zone) == "string" and zone ~= "" then
                return zone
            end
        end
    end
    return nil
end

function GameAdapters.GetReadyCheckStatusSafe(unit)
    if SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" or type(_G.GetReadyCheckStatus) ~= "function" then
        return nil
    end
    local st = SafeAPI.SafeRead(_G.GetReadyCheckStatus, unit)
    if st == UNAVAILABLE or type(st) ~= "string" or st == "" then
        return nil
    end
    return st
end

-- Collects up to 5 members (player + party1..4 in 5-man party, or player's own raid subgroup in raid)
-- with Secret-safe snapshots & auras.
function GameAdapters.CollectPartyStatusMembers()
    local inGroup = GameAdapters.IsInGroupState()
    if inGroup ~= true then
        return {}, GameAdapters.GetUnitZoneNameSafe("player"), false
    end
    local isRaid = GameAdapters.IsInRaidState() == true
    local playerZone = GameAdapters.GetUnitZoneNameSafe("player")
    local tokens = {}
    if isRaid then
        local n = (type(_G.GetNumGroupMembers) == "function") and SafeAPI.SafeRead(_G.GetNumGroupMembers) or 0
        local total = (type(n) == "number" and n > 0) and ((n > 40) and 40 or math.floor(n)) or 0
        local mySubgroup = nil
        if type(_G.UnitIsUnit) == "function" and type(_G.GetRaidRosterInfo) == "function" then
            for i = 1, total do
                local okU, isMe = pcall(_G.UnitIsUnit, "raid" .. tostring(i), "player")
                if okU and (not SafeAPI.IsSecret(isMe)) and isMe == true then
                    local okR, _, _, subgrp = pcall(_G.GetRaidRosterInfo, i)
                    if okR and (not SafeAPI.IsSecret(subgrp)) and type(subgrp) == "number" and subgrp >= 1 then
                        mySubgroup = subgrp
                    end
                    break
                end
            end
        end
        if mySubgroup ~= nil and type(_G.GetRaidRosterInfo) == "function" then
            for i = 1, total do
                local okR, _, _, subgrp = pcall(_G.GetRaidRosterInfo, i)
                if okR and (not SafeAPI.IsSecret(subgrp)) and subgrp == mySubgroup then
                    tokens[#tokens + 1] = "raid" .. tostring(i)
                    if #tokens >= 5 then break end
                end
            end
        end
        if #tokens == 0 then
            local cap = (total > 5) and 5 or total
            for i = 1, cap do
                tokens[#tokens + 1] = "raid" .. tostring(i)
            end
        end
    else
        tokens[1] = "player"
        for i = 1, 4 do
            local u = "party" .. tostring(i)
            local ex = (type(_G.UnitExists) == "function") and SafeAPI.SafeRead(_G.UnitExists, u) or UNAVAILABLE
            if ex ~= UNAVAILABLE and IsTruthy(ex) then
                tokens[#tokens + 1] = u
            end
        end
    end

    local members = {}
    for i = 1, #tokens do
        local u = tokens[i]
        local snap = GameAdapters.GetRaidUnitSnapshot(u)
        if type(snap) == "table" then
            local name = u
            if type(_G.UnitName) == "function" then
                local okN, rawN = pcall(_G.UnitName, u)
                if okN and (not SafeAPI.IsSecret(rawN)) and type(rawN) == "string" and rawN ~= "" then
                    name = rawN
                end
            end
            local helpful, readable = {}, false
            if type(GameAdapters.ScanUnitAurasForRaidFrame) == "function" then
                helpful, readable = GameAdapters.ScanUnitAurasForRaidFrame(u, "HELPFUL")
            end
            members[#members + 1] = {
                unit = u,
                name = name,
                classFile = snap.classFile,
                snap = snap,
                zone = GameAdapters.GetUnitZoneNameSafe(u),
                readyStatus = GameAdapters.GetReadyCheckStatusSafe(u),
                helpfulAuras = helpful,
                aurasReadable = readable == true,
            }
        end
    end
    return members, playerZone, isRaid
end

-- S1: Collects full OOC raid/party roster (up to 40 raid members or 5 party members) for RaidPrepModel.
function GameAdapters.CollectRaidPrepRoster()
    if SafeAPI.InCombat() then
        return {}, false, true
    end
    local isRaid = (type(_G.IsInRaid) == "function") and IsTruthy(SafeAPI.SafeRead(_G.IsInRaid)) or false
    local tokens = {}
    if isRaid then
        local num = (type(_G.GetNumGroupMembers) == "function") and SafeAPI.SafeRead(_G.GetNumGroupMembers) or 0
        if type(num) ~= "number" or num < 1 then num = 0 end
        if num > 40 then num = 40 end
        for i = 1, num do
            tokens[#tokens + 1] = "raid" .. tostring(i)
        end
    else
        tokens[1] = "player"
        for i = 1, 4 do
            local u = "party" .. tostring(i)
            local ex = (type(_G.UnitExists) == "function") and SafeAPI.SafeRead(_G.UnitExists, u) or UNAVAILABLE
            if ex ~= UNAVAILABLE and IsTruthy(ex) then
                tokens[#tokens + 1] = u
            end
        end
    end
    local roster = {}
    for i = 1, #tokens do
        local u = tokens[i]
        local snap = GameAdapters.GetRaidUnitSnapshot(u)
        if type(snap) == "table" then
            local name = u
            if type(_G.UnitName) == "function" then
                local okN, rawN = pcall(_G.UnitName, u)
                if okN and (not SafeAPI.IsSecret(rawN)) and type(rawN) == "string" and rawN ~= "" then
                    name = rawN
                end
            end
            local isVisible = (u == "player")
            if (not isVisible) and type(_G.UnitIsVisible) == "function" then
                local vis = SafeAPI.SafeRead(_G.UnitIsVisible, u)
                isVisible = (vis ~= UNAVAILABLE) and IsTruthy(vis)
            end
            local connKnown = (type(snap.connected) == "boolean")
            local deadKnown = (type(snap.dead) == "boolean")
            local isDeadOrGhost = (snap.dead == true) or (snap.ghost == true)
            local helpful, readable = {}, false
            if connKnown and snap.connected == true and deadKnown and (not isDeadOrGhost) and isVisible
                and type(GameAdapters.ScanUnitAurasForRaidFrame) == "function"
            then
                helpful, readable = GameAdapters.ScanUnitAurasForRaidFrame(u, "HELPFUL")
            end
            -- P2-4: NEVER use `connKnown and snap.connected or true` in Lua (turns false into true!).
            local onlineVal = nil
            if connKnown then
                onlineVal = (snap.connected == true)
            end
            roster[#roster + 1] = {
                unit = u,
                name = name,
                classFile = snap.classFile,
                online = onlineVal,
                dead = isDeadOrGhost,
                aurasReadable = (readable == true) and connKnown and (snap.connected == true) and deadKnown and isVisible,
                auras = helpful,
            }
        end
    end
    return roster, isRaid, false
end
