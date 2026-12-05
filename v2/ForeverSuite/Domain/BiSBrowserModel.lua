-- Module: Domain/BiSBrowserModel.lua
-- Responsibility: Pure BiS gear browser filter & live 1:1 equipped-item iLvl comparison model (zero fabrication).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local table_insert = table.insert
local table_sort = table.sort

local BiSBrowserModel = {
    SLOT_FILTERS = {
        { value = "all", label = "전체", width = 46 },
        { value = "머리", label = "머리", width = 46 },
        { value = "목", label = "목", width = 38 },
        { value = "어깨", label = "어깨", width = 46 },
        { value = "등", label = "등", width = 38 },
        { value = "가슴", label = "가슴", width = 46 },
        { value = "손목", label = "손목", width = 46 },
        { value = "손", label = "손", width = 38 },
        { value = "허리", label = "허리", width = 46 },
        { value = "다리", label = "다리", width = 46 },
        { value = "발", label = "발", width = 38 },
        { value = "손가락", label = "반지", width = 46 },
        { value = "장신구", label = "장신구", width = 54 },
        { value = "무기", label = "무기", width = 46 },
    },
}
ns.Domain.BiSBrowserModel = BiSBrowserModel

local function MatchesSlotFilter(itemSlot, filterVal)
    if not filterVal or filterVal == "all" then
        return true
    end
    local s = tostring(itemSlot or "")
    if filterVal == "무기" then
        return s == "주장비" or s == "한손" or s == "양손" or s == "보조장비" or s == "방패" or s == "원거리" or s == "마법봉"
    end
    if filterVal == "등" then
        return s == "등" or s == "망토"
    end
    return s == filterVal
end

-- Computes exact iLvl delta against currently equipped item in that slot (nil if either side unknown - zero fabrication).
function BiSBrowserModel.CompareWithEquipped(itemIlvl, equippedIlvl)
    if type(itemIlvl) ~= "number" or itemIlvl <= 0 then
        return nil, "-", "MUTED"
    end
    if type(equippedIlvl) ~= "number" or equippedIlvl <= 0 then
        return nil, "iLvl " .. tostring(math_floor(itemIlvl)), "SECONDARY"
    end
    local delta = math_floor(itemIlvl) - math_floor(equippedIlvl)
    if delta > 0 then
        return delta, "+" .. tostring(delta) .. " 업글", "SUCCESS"
    elseif delta == 0 then
        return 0, "동급", "GOLD"
    else
        return delta, tostring(delta) .. " 하위", "DANGER"
    end
end

local SLOT_TO_INV = {
    ["머리"] = 1, ["목"] = 2, ["어깨"] = 3, ["가슴"] = 5, ["허리"] = 6,
    ["다리"] = 7, ["발"] = 8, ["손목"] = 9, ["손"] = 10, ["손가락"] = 11,
    ["장신구"] = 13, ["등"] = 15, ["망토"] = 15, ["주장비"] = 16, ["한손"] = 16,
    ["한손 장비"] = 16, ["양손"] = 16, ["양손 장비"] = 16, ["보조장비"] = 17,
    ["방패"] = 17, ["원거리"] = 18, ["원거리 장비"] = 18, ["마법봉"] = 18,
    ["투척"] = 18, ["성물"] = 18, ["성서"] = 18,
}

local ARMOR_TYPES = { ["천"] = true, ["가죽"] = true, ["사슬"] = true, ["판금"] = true, ["방패"] = true }
local CLASS_ARMOR_ALLOW = {
    WARRIOR = { ["천"] = true, ["가죽"] = true, ["사슬"] = true, ["판금"] = true, ["방패"] = true },
    PALADIN = { ["천"] = true, ["가죽"] = true, ["사슬"] = true, ["판금"] = true, ["방패"] = true },
    HUNTER  = { ["천"] = true, ["가죽"] = true, ["사슬"] = true },
    SHAMAN  = { ["천"] = true, ["가죽"] = true, ["사슬"] = true, ["방패"] = true },
    ROGUE   = { ["천"] = true, ["가죽"] = true },
    DRUID   = { ["천"] = true, ["가죽"] = true },
    PRIEST  = { ["천"] = true },
    MAGE    = { ["천"] = true },
    WARLOCK = { ["천"] = true },
}

-- Classic / Forever 1.60.1 class proficiency tables for weapons, shields, and relics.
-- Armor subclassID (classID == 4): 1=Cloth, 2=Leather, 3=Mail, 4=Plate, 6=Shield, 7=Libram, 8=Idol, 9=Totem
local CLASS_ARMOR_SUBCLASS = {
    WARRIOR = { [1] = true, [2] = true, [3] = true, [4] = true, [6] = true },
    PALADIN = { [1] = true, [2] = true, [3] = true, [4] = true, [6] = true, [7] = true },
    HUNTER  = { [1] = true, [2] = true, [3] = true },
    SHAMAN  = { [1] = true, [2] = true, [3] = true, [6] = true, [9] = true },
    ROGUE   = { [1] = true, [2] = true },
    DRUID   = { [1] = true, [2] = true, [8] = true },
    PRIEST  = { [1] = true },
    MAGE    = { [1] = true },
    WARLOCK = { [1] = true },
}

-- Weapon subclassID (classID == 2):
-- 0=1H Axe, 1=2H Axe, 2=Bow, 3=Gun, 4=1H Mace, 5=2H Mace, 6=Polearm, 7=1H Sword, 8=2H Sword,
-- 10=Staff, 13=Fist, 15=Dagger, 16=Thrown, 18=Crossbow, 19=Wand
local CLASS_WEAPON_SUBCLASS = {
    WARRIOR = { [0]=true, [1]=true, [2]=true, [3]=true, [4]=true, [5]=true, [6]=true, [7]=true, [8]=true, [10]=true, [13]=true, [15]=true, [16]=true, [18]=true },
    PALADIN = { [0]=true, [1]=true, [4]=true, [5]=true, [6]=true, [7]=true, [8]=true },
    HUNTER  = { [0]=true, [1]=true, [2]=true, [3]=true, [6]=true, [7]=true, [8]=true, [10]=true, [13]=true, [15]=true, [16]=true, [18]=true },
    ROGUE   = { [2]=true, [3]=true, [4]=true, [7]=true, [13]=true, [15]=true, [16]=true, [18]=true },
    PRIEST  = { [4]=true, [10]=true, [15]=true, [19]=true },
    SHAMAN  = { [0]=true, [1]=true, [4]=true, [5]=true, [10]=true, [13]=true, [15]=true },
    MAGE    = { [7]=true, [10]=true, [15]=true, [19]=true },
    WARLOCK = { [7]=true, [10]=true, [15]=true, [19]=true },
    DRUID   = { [4]=true, [5]=true, [6]=true, [10]=true, [13]=true, [15]=true },
}

local ARMOR_TEXT_TO_SUBCLASS = {
    ["천"] = 1,
    ["가죽"] = 2,
    ["사슬"] = 3,
    ["판금"] = 4,
    ["방패"] = 6,
    ["성서"] = 7,
    ["우상"] = 8,
    ["토템"] = 9,
}

local function ResolveWeaponSubclassFromKorean(itemType, slotText)
    if type(itemType) ~= "string" or itemType == "" then return nil end
    local isTwoHand = (type(slotText) == "string" and (slotText == "양손" or slotText == "양손 장비"))
    if itemType == "도끼" then return isTwoHand and 1 or 0 end
    if itemType == "한손 도끼" then return 0 end
    if itemType == "양손 도끼" then return 1 end
    if itemType == "활" then return 2 end
    if itemType == "총" or itemType == "총기" or itemType == "총기류" then return 3 end
    if itemType == "둔기" then return isTwoHand and 5 or 4 end
    if itemType == "한손 둔기" then return 4 end
    if itemType == "양손 둔기" then return 5 end
    if itemType == "장창" then return 6 end
    if itemType == "도검" or itemType == "검" then return isTwoHand and 8 or 7 end
    if itemType == "한손 도검" or itemType == "한손 검" then return 7 end
    if itemType == "양손 도검" or itemType == "양손 검" then return 8 end
    if itemType == "지팡이" then return 10 end
    if itemType == "장착 무기" then return 13 end
    if itemType == "단검" then return 15 end
    if itemType == "투척" or itemType == "투척 무기" then return 16 end
    if itemType == "석궁" then return 18 end
    if itemType == "마법봉" then return 19 end
    return nil
end

function BiSBrowserModel.ResolveEquipSlot(item)
    if type(item) ~= "table" then return nil end
    local s = (type(item.equipSlot) == "number" and item.equipSlot > 0) and item.equipSlot
        or ((type(item.invSlot) == "number" and item.invSlot > 0) and item.invSlot or nil)
    if not s and type(item.slot) == "string" and item.slot ~= "" then
        s = SLOT_TO_INV[item.slot]
    end
    if s == 12 then s = 11 elseif s == 14 then s = 13 end
    return s
end

function BiSBrowserModel.CanClassUseItem(playerClass, itemType)
    if type(playerClass) ~= "string" or playerClass == "" then return true end
    if type(itemType) ~= "string" or itemType == "" then return true end
    if not ARMOR_TYPES[itemType] then return true end
    local allow = CLASS_ARMOR_ALLOW[playerClass]
    if not allow then return true end
    return allow[itemType] == true
end

-- Extended 9-class equipment usability evaluator (armor, cloak exception, shields, relics, 1H/2H weapons).
-- Combines static pack metadata with live C_Item.GetItemInfoInstant(classID, subclassID, equipLoc) when available.
-- Fail-Open (returns true) when item metadata is unknown so valid drops are never falsely hidden.
function BiSBrowserModel.CanClassUseEquipment(playerClass, item, liveMeta)
    if type(playerClass) ~= "string" or playerClass == "" then return true end
    local armorAllow = CLASS_ARMOR_SUBCLASS[playerClass]
    local weaponAllow = CLASS_WEAPON_SUBCLASS[playerClass]
    if not armorAllow or not weaponAllow then return true end
    if type(item) ~= "table" then return true end

    local slotNum = BiSBrowserModel.ResolveEquipSlot(item)
    local liveLoc = (type(liveMeta) == "table" and type(liveMeta.equipLoc) == "string") and liveMeta.equipLoc or nil
    -- Cloaks (slot 15 / INVTYPE_CLOAK), necks (2), rings (11), trinkets (13), held-in-offhand frills are universal
    if slotNum == 15 or liveLoc == "INVTYPE_CLOAK" or slotNum == 2 or slotNum == 11 or slotNum == 13 or liveLoc == "INVTYPE_HOLDABLE" then
        return true
    end

    -- 1. Live DBC metadata (C_Item.GetItemInfoInstant) is authoritative when present
    if type(liveMeta) == "table" and type(liveMeta.classID) == "number" and type(liveMeta.subclassID) == "number" then
        if liveMeta.classID == 4 then
            -- Armor (0 = Misc/Jewelry/Trinket/Offhand frill -> universal)
            if liveMeta.subclassID == 0 then return true end
            if liveMeta.subclassID >= 1 and liveMeta.subclassID <= 9 then
                return armorAllow[liveMeta.subclassID] == true
            end
            return true
        elseif liveMeta.classID == 2 then
            -- Weapon (14 = Miscellaneous, 20 = Fishing Pole -> universal)
            if liveMeta.subclassID == 14 or liveMeta.subclassID == 20 then return true end
            return weaponAllow[liveMeta.subclassID] == true
        end
        -- Non-equipment (recipe, quest item, consumable, mount, bag, etc.) -> usable/relevant
        return true
    end

    -- 2. Static pack itemType / slot fallback
    local itype = (type(item.itemType) == "string") and item.itemType or ""
    local stext = (type(item.slot) == "string") and item.slot or ""
    if itype ~= "" then
        local aSub = ARMOR_TEXT_TO_SUBCLASS[itype]
        if aSub then
            return armorAllow[aSub] == true
        end
        local wSub = ResolveWeaponSubclassFromKorean(itype, stext)
        if wSub ~= nil then
            return weaponAllow[wSub] == true
        end
    end
    if stext == "방패" then return armorAllow[6] == true end
    if stext == "마법봉" then return weaponAllow[19] == true end
    if stext == "성서" then return armorAllow[7] == true end
    if stext == "우상" then return armorAllow[8] == true end
    if stext == "토템" then return armorAllow[9] == true end

    -- 3. Unknown metadata -> Fail-Open so valid drops are never hidden
    return true
end

local tonumber = tonumber
local string_gmatch = string.gmatch

local CLASS_SPECS = {
    WARRIOR = { { id = "arms", label = "무기", role = "melee" }, { id = "fury", label = "분노", role = "melee" }, { id = "protection", label = "방어", role = "tank" } },
    PALADIN = { { id = "holy", label = "신성", role = "healer" }, { id = "protection", label = "보호", role = "tank" }, { id = "retribution", label = "징벌", role = "melee" } },
    HUNTER  = { { id = "beastmastery", label = "야수", role = "ranged" }, { id = "marksmanship", label = "사격", role = "ranged" }, { id = "survival", label = "생존", role = "ranged" } },
    ROGUE   = { { id = "assassination", label = "암살", role = "melee" }, { id = "combat", label = "전투", role = "melee" }, { id = "subtlety", label = "잠행", role = "melee" } },
    PRIEST  = { { id = "discipline", label = "수양", role = "healer" }, { id = "holy", label = "신성", role = "healer" }, { id = "shadow", label = "암흑", role = "caster" } },
    SHAMAN  = { { id = "elemental", label = "정기", role = "caster" }, { id = "enhancement", label = "고양", role = "melee" }, { id = "restoration", label = "복원", role = "healer" } },
    MAGE    = { { id = "arcane", label = "비전", role = "caster" }, { id = "fire", label = "화염", role = "caster" }, { id = "frost", label = "냉기", role = "caster" } },
    WARLOCK = { { id = "affliction", label = "고통", role = "caster" }, { id = "demonology", label = "악마", role = "caster" }, { id = "destruction", label = "파괴", role = "caster" } },
    DRUID   = { { id = "balance", label = "조화", role = "caster" }, { id = "feral", label = "야성", role = "melee" }, { id = "restoration", label = "회복", role = "healer" } },
}
BiSBrowserModel.CLASS_SPECS = CLASS_SPECS

local ROLE_STAT_WEIGHTS = {
    melee  = { ["힘"] = 2.0, ["민첩"] = 1.7, ["체력"] = 0.6, ["전투력"] = 1.0, ["치명타"] = 16, ["적중"] = 18, ["가속"] = 10 },
    ranged = { ["민첩"] = 2.2, ["지능"] = 0.7, ["체력"] = 0.5, ["전투력"] = 1.0, ["치명타"] = 16, ["적중"] = 18, ["원거리"] = 1.0 },
    tank   = { ["체력"] = 2.2, ["힘"] = 1.2, ["민첩"] = 1.1, ["방어"] = 2.4, ["방어도"] = 0.08, ["회피"] = 14, ["무기 막기"] = 14, ["방패"] = 10, ["적중"] = 12 },
    caster = { ["지능"] = 1.5, ["정신력"] = 0.6, ["체력"] = 0.5, ["주문력"] = 2.4, ["주문 피해"] = 2.4, ["주문 극대화"] = 16, ["치명타"] = 14, ["적중"] = 18, ["마나"] = 1.4 },
    healer = { ["지능"] = 1.6, ["정신력"] = 1.5, ["체력"] = 0.5, ["치유"] = 2.5, ["주문력"] = 1.4, ["마나"] = 2.2, ["극대화"] = 10 },
}

function BiSBrowserModel.GetSpecsForClass(playerClass)
    return CLASS_SPECS[playerClass] or CLASS_SPECS.WARRIOR
end

function BiSBrowserModel.ScoreItemForSpec(item, role)
    if type(item) ~= "table" then return 0, "C" end
    local w = ROLE_STAT_WEIGHTS[role] or ROLE_STAT_WEIGHTS.melee
    local note = tostring(item.note or "")
    local score = (type(item.itemLevel) == "number" and item.itemLevel > 0) and (item.itemLevel * 0.6) or 0
    if note ~= "" then
        for statName, weight in pairs(w) do
            local pos = string_find(note, statName, 1, true)
            if pos then
                local tail = string.sub(note, pos, pos + 24)
                local num = tonumber(string.match(tail, "(%d+)"))
                if num and num > 0 then
                    score = score + (num * weight)
                end
            end
        end
    end
    score = math_floor(score + 0.5)
    local grade = "C"
    if score >= 95 then grade = "S"
    elseif score >= 65 then grade = "A"
    elseif score >= 40 then grade = "B"
    end
    return score, grade
end

function BiSBrowserModel.FindEvidence(evidenceRows, playerClass, specId)
    if type(evidenceRows) ~= "table" then return nil end
    for _, ev in ipairs(evidenceRows) do
        if type(ev) == "table" and ev.class == playerClass and (not specId or ev.spec == specId) then
            return ev
        end
    end
    return nil
end

function BiSBrowserModel.FilterAndCompare(items, opts)
    opts = type(opts) == "table" and opts or {}
    local slotFilter = opts.slotFilter or "all"
    local upgradeOnly = opts.upgradeOnly == true
    local classOnly = opts.classOnly == true
    local playerClass = opts.playerClass
    local specRole = opts.specRole
    local q = string_lower(tostring(opts.query or ""))
    local equippedMap = type(opts.equippedBySlot) == "table" and opts.equippedBySlot or {}

    local out = {}
    for _, it in ipairs(items or {}) do
        if type(it) == "table" and type(it.title) == "string" then
            local classOk = (not classOnly) or BiSBrowserModel.CanClassUseItem(playerClass, it.itemType)
            if classOk and MatchesSlotFilter(it.slot, slotFilter) then
                local hay = string_lower(
                    it.title .. " " .. tostring(it.altName or "") .. " "
                    .. tostring(it.slot or "") .. " " .. tostring(it.note or "") .. " "
                    .. tostring(it.acq or "")
                )
                if q == "" or string_find(hay, q, 1, true) then
                    local slotNum = BiSBrowserModel.ResolveEquipSlot(it)
                    local eqIlvl = (type(slotNum) == "number" and slotNum > 0) and equippedMap[slotNum] or nil
                    local delta, badge, tone = BiSBrowserModel.CompareWithEquipped(it.itemLevel, eqIlvl)
                    local specScore, specGrade = BiSBrowserModel.ScoreItemForSpec(it, specRole)
                    if (not upgradeOnly) or (type(delta) == "number" and delta > 0) then
                        table_insert(out, {
                            item = it,
                            equippedIlvl = eqIlvl,
                            delta = delta,
                            badge = badge,
                            tone = tone,
                            specScore = specScore,
                            specGrade = specGrade,
                        })
                    end
                end
            end
        end
    end

    table_sort(out, function(a, b)
        local ad = (type(a.delta) == "number") and a.delta or -9999
        local bd = (type(b.delta) == "number") and b.delta or -9999
        if ad ~= bd then
            return ad > bd
        end
        if specRole and a.specScore ~= b.specScore then
            return (a.specScore or 0) > (b.specScore or 0)
        end
        local ai = (type(a.item.itemLevel) == "number") and a.item.itemLevel or 0
        local bi = (type(b.item.itemLevel) == "number") and b.item.itemLevel or 0
        if ai ~= bi then
            return ai > bi
        end
        return tostring(a.item.title) < tostring(b.item.title)
    end)

    return out
end
