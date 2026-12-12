-- Module: Domain/BiSBrowserModel.lua
-- Responsibility: Pure BiS gear browser filter & live 1:1 equipped-item iLvl comparison model (zero fabrication).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_huge = math.huge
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
    SOURCE_FILTERS = {
        { value = "all",   label = "전체",     width = 44 },
        { value = "quest", label = "퀘스트",   width = 56 },
        { value = "drop",  label = "드랍",     width = 44 },
        { value = "craft", label = "제작",     width = 44 },
        { value = "ah",    label = "경매 O ★", width = 76 },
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

local CLASS_LABELS = {
    WARRIOR = "전사",
    PALADIN = "성기사",
    HUNTER  = "사냥꾼",
    ROGUE   = "도적",
    PRIEST  = "사제",
    SHAMAN  = "주술사",
    MAGE    = "마법사",
    WARLOCK = "흑마법사",
    DRUID   = "드루이드",
}

local PURE_PHYSICAL_NO_CLOTH = {
    WARRIOR = true,
    ROGUE   = true,
    HUNTER  = true,
}

local PURE_PHYSICAL_NO_MANA = {
    WARRIOR = true,
    ROGUE   = true,
}

local PURE_CASTER_CLASSES = {
    MAGE    = true,
    WARLOCK = true,
    PRIEST  = true,
}

function BiSBrowserModel.GetClassLabel(playerClass)
    if type(playerClass) ~= "string" or playerClass == "" then return "" end
    return CLASS_LABELS[playerClass] or playerClass
end

local function IsArmorUnlockedAtLevel(playerClass, armorSubclass, playerLevel)
    if type(playerLevel) ~= "number" or playerLevel ~= playerLevel or playerLevel <= 0 then
        return true
    end
    local lv = math_floor(playerLevel)
    -- Classic / Forever 1.60.1 Lv 40 armor training thresholds
    if lv < 40 then
        if (playerClass == "WARRIOR" or playerClass == "PALADIN") and armorSubclass == 4 then
            return false
        end
        if (playerClass == "HUNTER" or playerClass == "SHAMAN") and armorSubclass == 3 then
            return false
        end
    end
    return true
end

local function CanClassUseRelicItem(playerClass, item)
    local armorAllow = CLASS_ARMOR_SUBCLASS[playerClass]
    if not armorAllow then return true end
    local title = (type(item.title) == "string") and item.title or ""
    local alt = string_lower((type(item.altName) == "string") and item.altName or "")
    local stext = (type(item.slot) == "string") and item.slot or ""
    if string_find(title, "성서", 1, true) or string_find(title, "성기사", 1, true) or string_find(alt, "libram", 1, true) or stext == "성서" then
        return armorAllow[7] == true
    end
    if string_find(title, "우상", 1, true) or string_find(alt, "idol", 1, true) or stext == "우상" then
        return armorAllow[8] == true
    end
    if string_find(title, "토템", 1, true) or string_find(alt, "totem", 1, true) or stext == "토템" then
        return armorAllow[9] == true
    end
    -- Fail-closed on ambiguous static relics without live subclassID (prevents cross-class relic leakage)
    return false
end

-- Extended 9-class equipment usability evaluator (armor, Lv 40 Plate/Mail unlock, cloak exception, shields, relics, 1H/2H weapons).
-- Combines static pack metadata with live C_Item.GetItemInfoInstant(classID, subclassID, equipLoc) when available.
-- Fail-Open (returns true) when item metadata is unknown so valid drops are never falsely hidden.
function BiSBrowserModel.CanClassUseEquipment(playerClass, item, liveMeta, playerLevel)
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

    -- 1. Live DBC metadata (C_Item.GetItemInfoInstant) is authoritative when it reports Armor (4) or Weapon (2)
    if type(liveMeta) == "table" and type(liveMeta.classID) == "number" and type(liveMeta.subclassID) == "number" then
        if liveMeta.classID == 4 then
            if liveMeta.subclassID >= 1 and liveMeta.subclassID <= 9 then
                if armorAllow[liveMeta.subclassID] ~= true then return false end
                return IsArmorUnlockedAtLevel(playerClass, liveMeta.subclassID, playerLevel)
            end
            -- Armor subclass 0 (Misc/Jewelry/Trinket): fall through to static check if pack explicitly tags armor/weapon type
        elseif liveMeta.classID == 2 then
            -- Weapon (14 = Miscellaneous, 20 = Fishing Pole -> universal)
            if liveMeta.subclassID == 14 or liveMeta.subclassID == 20 then return true end
            return weaponAllow[liveMeta.subclassID] == true
        end
    end

    -- 2. Static pack itemType / slot fallback
    local itype = (type(item.itemType) == "string") and item.itemType or ""
    local stext = (type(item.slot) == "string") and item.slot or ""
    if itype ~= "" then
        local aSub = ARMOR_TEXT_TO_SUBCLASS[itype]
        if aSub then
            if armorAllow[aSub] ~= true then return false end
            return IsArmorUnlockedAtLevel(playerClass, aSub, playerLevel)
        end
        local wSub = ResolveWeaponSubclassFromKorean(itype, stext)
        if wSub ~= nil then
            return weaponAllow[wSub] == true
        end
    end
    if itype == "성물" or stext == "성물" then
        return CanClassUseRelicItem(playerClass, item)
    end
    if stext == "방패" then return armorAllow[6] == true end
    if stext == "마법봉" then return weaponAllow[19] == true end
    if stext == "성서" then return armorAllow[7] == true end
    if stext == "우상" then return armorAllow[8] == true end
    if stext == "토템" then return armorAllow[9] == true end

    -- 3. Unknown metadata -> Fail-Open so valid drops are never hidden
    return true
end

local function HasAnyKeyword(text, keywords)
    for i = 1, #keywords do
        if string_find(text, keywords[i], 1, true) then
            return true
        end
    end
    return false
end

local CASTER_ONLY_STATS = { "지능", "주문", "치유", "마나" }
local PHYSICAL_STATS    = { "힘", "민첩", "전투력", "치명타", "적중", "방어", "회피", "무기 막기", "방패", "가속" }
local MELEE_ONLY_STATS  = { "힘", "민첩", "전투력", "방어", "회피", "무기 막기", "원거리" }
local CASTER_STATS      = { "지능", "정신력", "주문", "치유", "마나" }

-- Class-fit recommendation filter: enforces full equipment/weapon/relic/Lv40 armor usability,
-- excludes irrelevant Cloth armor for pure physical classes, and excludes pure opposite-archetype stat items.
function BiSBrowserModel.IsRecommendedForClass(playerClass, item, liveMeta, playerLevel, specRole)
    if type(playerClass) ~= "string" or playerClass == "" then return true end
    if type(item) ~= "table" then return true end
    if not BiSBrowserModel.CanClassUseEquipment(playerClass, item, liveMeta, playerLevel) then
        return false
    end

    local slotNum = BiSBrowserModel.ResolveEquipSlot(item)
    local liveLoc = (type(liveMeta) == "table" and type(liveMeta.equipLoc) == "string") and liveMeta.equipLoc or nil
    local isUniversalSlot = (slotNum == 15 or liveLoc == "INVTYPE_CLOAK" or slotNum == 2 or slotNum == 11 or slotNum == 13 or liveLoc == "INVTYPE_HOLDABLE")
    if not isUniversalSlot then
        local isCloth = (type(liveMeta) == "table" and liveMeta.classID == 4 and liveMeta.subclassID == 1)
            or (item.itemType == "천")
        if isCloth then
            if PURE_PHYSICAL_NO_CLOTH[playerClass] then
                return false
            end
            if specRole == "melee" or specRole == "tank" then
                return false
            end
        end
    end

    local note = (type(item.note) == "string") and item.note or ""
    if note ~= "" then
        if PURE_PHYSICAL_NO_MANA[playerClass] then
            if HasAnyKeyword(note, CASTER_ONLY_STATS) and not HasAnyKeyword(note, PHYSICAL_STATS) then
                return false
            end
        elseif PURE_CASTER_CLASSES[playerClass] then
            if HasAnyKeyword(note, MELEE_ONLY_STATS) and not HasAnyKeyword(note, CASTER_STATS) then
                return false
            end
        end
    end

    return true
end

-- Resolves an item's effective equip level: exact reqLevel when > 0, else fallback Classic world-drop heuristic (itemLevel - 5, clamped 1..60).
-- Display badges (GetLevelBadge) always show raw reqLevel or raw iLvl, never fabricated levels.
function BiSBrowserModel.GetEffectiveLevel(item)
    if type(item) ~= "table" then return nil end
    if type(item.reqLevel) == "number" and item.reqLevel == item.reqLevel and item.reqLevel > 0 then
        return math_floor(item.reqLevel)
    end
    if type(item.itemLevel) == "number" and item.itemLevel == item.itemLevel and item.itemLevel > 0 then
        return math_max(1, math_min(60, math_floor(item.itemLevel) - 5))
    end
    return nil
end

-- Returns recommended [minLv, maxLv] window for the player's current level (Lv 60 -> endgame 50..60; Lv 1..59 -> [lv-10 .. lv+3]).
function BiSBrowserModel.GetLevelWindow(playerLevel)
    if type(playerLevel) ~= "number" or playerLevel ~= playerLevel or playerLevel <= 0 then
        return nil, nil
    end
    local lv = math_floor(playerLevel)
    if lv >= 60 then
        return 50, 60
    end
    return math_max(1, lv - 10), math_min(60, lv + 3)
end

function BiSBrowserModel.MatchesLevelFilter(item, playerLevel)
    local minLv, maxLv = BiSBrowserModel.GetLevelWindow(playerLevel)
    if not minLv or not maxLv then
        return true
    end
    if type(item) ~= "table" then return false end
    if type(item.reqLevel) == "number" and item.reqLevel == item.reqLevel and item.reqLevel > 0 and math_floor(item.reqLevel) > maxLv then
        return false
    end
    local effLv = BiSBrowserModel.GetEffectiveLevel(item)
    if not effLv then
        return true
    end
    return effLv >= minLv and effLv <= maxLv
end

function BiSBrowserModel.GetLevelBadge(item, playerLevel)
    if type(item) ~= "table" then return nil end
    local req = (type(item.reqLevel) == "number" and item.reqLevel > 0) and math_floor(item.reqLevel) or nil
    if req then
        if type(playerLevel) == "number" and playerLevel > 0 and req > math_floor(playerLevel) then
            local diff = req - math_floor(playerLevel)
            if diff <= 3 then
                return "Lv" .. tostring(req) .. "(곧착용)"
            end
            return "Lv" .. tostring(req) .. "(부족)"
        end
        return "Lv" .. tostring(req)
    end
    if type(item.itemLevel) == "number" and item.itemLevel > 0 then
        return "i" .. tostring(math_floor(item.itemLevel))
    end
    return nil
end

local tonumber = tonumber
local string_gmatch = string.gmatch
local string_gsub = string.gsub
local string_sub = string.sub
local table_concat = table.concat

local SLOT_PREFIX_NOISE = {
    ["머리"] = true, ["목"] = true, ["어깨"] = true, ["등"] = true, ["망토"] = true,
    ["가슴"] = true, ["손목"] = true, ["손"] = true, ["허리"] = true, ["다리"] = true,
    ["발"] = true, ["손가락"] = true, ["장신구"] = true, ["방패"] = true,
    ["한손"] = true, ["한손 장비"] = true, ["양손"] = true, ["양손 장비"] = true,
    ["주장비"] = true, ["보조장비"] = true, ["원거리"] = true, ["원거리 장비"] = true,
    ["마법봉"] = true, ["성물"] = true,
}

local function Trim(s)
    if type(s) ~= "string" then return "" end
    return (string_gsub(string_gsub(s, "^%s+", ""), "%s+$", ""))
end

-- Removes repeated " · " segments, leading bare slot names ("한손 장비 · ..."), and redundant trailing substrings.
function BiSBrowserModel.CleanAcquisitionText(acq)
    if type(acq) ~= "string" or acq == "" then
        return ""
    end
    local segs = {}
    local seen = {}
    local pos = 1
    while true do
        local p1, p2 = string_find(acq, " · ", pos, true)
        local raw = p1 and string_sub(acq, pos, p1 - 1) or string_sub(acq, pos)
        local t = Trim(raw)
        if t ~= "" and not seen[t] then
            -- Strip bare slot prefixes leaked from dungeon_loot.zone ("손가락 · 스톰윈드 지하감옥 · 일반 몹")
            if not (#segs == 0 and SLOT_PREFIX_NOISE[t]) then
                -- Skip redundant short tail (>= 4 bytes) already contained inside an earlier richer segment
                local redundant = false
                if #t >= 4 then
                    for i = 1, #segs do
                        if #t < #segs[i] and string_find(segs[i], t, 1, true) then
                            redundant = true
                            break
                        end
                    end
                end
                if not redundant then
                    seen[t] = true
                    segs[#segs + 1] = t
                end
            end
        end
        if not p1 then break end
        pos = p2 + 1
    end
    return table_concat(segs, " · ")
end

-- Formats "stat1 / stat2 / stat3" into readable bullet lines for the BiS detail panel.
function BiSBrowserModel.FormatStatsMultiline(note)
    if type(note) ~= "string" or note == "" then
        return ""
    end
    local lines = {}
    local pos = 1
    while true do
        local p1, p2 = string_find(note, " / ", pos, true)
        local seg = p1 and string_sub(note, pos, p1 - 1) or string_sub(note, pos)
        local t = Trim(seg)
        if t ~= "" then
            lines[#lines + 1] = "  · " .. t
        end
        if not p1 then break end
        pos = p2 + 1
    end
    return table_concat(lines, "\n")
end

local SOURCE_META = {
    quest   = { tag = "[퀘스트]",   label = "퀘스트 보상" },
    dungeon = { tag = "[드랍]",     label = "던전·레이드 드랍" },
    world   = { tag = "[월드드랍]", label = "월드 드랍" },
    craft   = { tag = "[제작]",     label = "전문기술 제작" },
    vendor  = { tag = "[상인]",     label = "상인·평판 교환" },
    unknown = { tag = "[미상]",     label = "획득처 미확인" },
}

-- Classifies a BiS item's acquisition source (quest / dungeon / world / craft / vendor / unknown)
-- and auction house buyability (YES / NO / UNKNOWN) using static DB + live bindType + live Auctionator price.
-- Zero Fabricated Status: returns ahStatus="UNKNOWN" when neither bindType nor AH price confirms tradeability.
function BiSBrowserModel.ClassifySourceAndAuction(item, liveBindType, ahPrice)
    if type(item) ~= "table" then
        return {
            sourceKind = "unknown",
            sourceTag = "[미상]",
            sourceLabel = "획득처 미확인",
            ahStatus = "UNKNOWN",
            ahTag = "경매 ?",
            ahDetail = "경매 여부 게임 툴팁 확인 필요",
            ahPrice = nil,
            cleanAcq = "",
        }
    end

    local cleanAcq = BiSBrowserModel.CleanAcquisitionText(item.acq)
    local sk = (type(item.sourceKind) == "string" and item.sourceKind ~= "") and item.sourceKind or nil
    if not sk then
        if string_find(cleanAcq, "제작", 1, true) then
            sk = "craft"
        elseif string_find(cleanAcq, "퀘스트", 1, true) then
            sk = "quest"
        elseif string_find(cleanAcq, "월드 드랍", 1, true) then
            sk = "world"
        elseif string_find(cleanAcq, "판매", 1, true) or string_find(cleanAcq, "교환", 1, true)
            or string_find(cleanAcq, "평판", 1, true) or string_find(cleanAcq, "명예", 1, true)
            or string_find(cleanAcq, "도서관 책", 1, true)
        then
            sk = "vendor"
        elseif cleanAcq ~= "" then
            sk = "dungeon"
        else
            sk = "unknown"
        end
    end

    local sm = SOURCE_META[sk] or SOURCE_META.unknown

    local validPrice = (type(ahPrice) == "number" and ahPrice == ahPrice and ahPrice < math_huge and ahPrice >= 1) and math_floor(ahPrice) or nil
    local staticBind = (type(item.bind) == "string") and item.bind or ""
    local ahStatus = "UNKNOWN"
    local ahTag = "경매 ?"
    local ahDetail = "경매 여부 게임 툴팁 확인 필요"
    local effectivePrice = validPrice

    -- Precedence: (1) authoritative live client bindType, (2) static BoP/quest guard,
    -- (3) live AH price or static BoE/non-bound metadata, (4) vendor fallback, else UNKNOWN (ZFS).
    if type(liveBindType) == "number" then
        if liveBindType == 1 or liveBindType == 4 then
            ahStatus = "NO"
            ahTag = "경매 X"
            ahDetail = (liveBindType == 4 or sk == "quest")
                and "경매 구매 불가 (퀘스트 보상 · 귀속)"
                or "경매 구매 불가 (획득 시 귀속 · BoP)"
            effectivePrice = nil
        elseif liveBindType == 0 or liveBindType == 2 or liveBindType == 3 then
            ahStatus = "YES"
            ahTag = "경매 O"
            if validPrice then
                ahDetail = "경매 구매 가능 (실시간 경매장 매물 확인)"
            elseif liveBindType == 0 then
                ahDetail = "경매 구매 가능 (귀속 없음 · 거래 가능)"
            elseif liveBindType == 3 then
                ahDetail = "경매 구매 가능 (사용 시 귀속 · BoU)"
            else
                ahDetail = "경매 구매 가능 (착용 시 귀속 · BoE)"
            end
        else
            -- Unknown/future liveBindType outside 0..4 stays UNKNOWN (Zero Fabricated Status)
            effectivePrice = nil
        end
    elseif staticBind == "pickup" or sk == "quest" then
        ahStatus = "NO"
        ahTag = "경매 X"
        ahDetail = (sk == "quest") and "경매 구매 불가 (퀘스트 보상 · 귀속)" or "경매 구매 불가 (획득 시 귀속 · BoP)"
        effectivePrice = nil
    elseif validPrice then
        ahStatus = "YES"
        ahTag = "경매 O"
        ahDetail = "경매 구매 가능 (실시간 경매장 매물 확인)"
    elseif staticBind == "equip" or staticBind == "none" then
        ahStatus = "YES"
        ahTag = "경매 O"
        ahDetail = (staticBind == "none") and "경매 구매 가능 (귀속 없음 · 거래 가능)" or "경매 구매 가능 (착용 시 귀속 · BoE)"
    elseif sk == "vendor" then
        ahStatus = "NO"
        ahTag = "경매 X"
        ahDetail = "경매 구매 불가 (상인·평판 교환)"
        effectivePrice = nil
    end

    return {
        sourceKind = sk,
        sourceTag = sm.tag,
        sourceLabel = sm.label,
        ahStatus = ahStatus,
        ahTag = ahTag,
        ahDetail = ahDetail,
        ahPrice = effectivePrice,
        cleanAcq = cleanAcq,
    }
end

-- Cross-referenced with tools/fsx/src/gj_compiler.rs cleanAcq schema markers.
local ACQ_MARKER_QUEST = "퀘스트 보상"
local ACQ_MARKER_DROP  = "드랍"
local ACQ_MARKER_MOB   = "일반 몹"
local ACQ_MARKER_CRAFT = "제작("

-- Primary sourceKind precedence is craft > quest > dungeon > world > vendor;
-- filter matching also inspects cleanAcq so dual-source items (e.g. craft + drop) are discoverable under both tabs.
local function MatchesSourceFilter(meta, sourceFilter)
    if not sourceFilter or sourceFilter == "all" then
        return true
    end
    local acq = (type(meta.cleanAcq) == "string") and meta.cleanAcq or ""
    if sourceFilter == "quest" then
        return meta.sourceKind == "quest" or (string_find(acq, ACQ_MARKER_QUEST, 1, true) ~= nil)
    elseif sourceFilter == "drop" then
        return meta.sourceKind == "dungeon" or meta.sourceKind == "world"
            or (string_find(acq, ACQ_MARKER_DROP, 1, true) ~= nil)
            or (string_find(acq, ACQ_MARKER_MOB, 1, true) ~= nil)
    elseif sourceFilter == "craft" then
        return meta.sourceKind == "craft" or (string_find(acq, ACQ_MARKER_CRAFT, 1, true) ~= nil)
    elseif sourceFilter == "ah" then
        return meta.ahStatus == "YES"
    end
    return true
end

function BiSBrowserModel.GetEmptyStateMessage(sourceFilter, levelOnly, playerLevel)
    if sourceFilter == "ah" then
        return "경매 구매 가능 BiS 장비가 없습니다", "Auctionator 경매장 스캔을 실행하거나 '내 레벨 맞춤'·획득처 필터를 해제해 보세요."
    end
    local minLv = levelOnly and BiSBrowserModel.GetLevelWindow(playerLevel) or nil
    if minLv then
        return "현재 레벨 조건에 맞는 BiS 장비가 없습니다", "'내 레벨 맞춤' 또는 부위·업그레이드 필터를 해제해 전체 장비를 확인해 보세요."
    end
    return "조건에 맞는 BiS 장비가 없습니다", "필터를 '전체'로 바꾸거나 업그레이드 전용 옵션을 해제해 보세요."
end

local SOURCE_FILTER_LABELS = {
    quest = "퀘스트",
    drop  = "드랍",
    craft = "제작",
    ah    = "경매 O",
}

function BiSBrowserModel.GetSourceFilterSuffix(sourceFilter)
    local lbl = SOURCE_FILTER_LABELS[sourceFilter]
    return lbl and (" · " .. lbl) or ""
end

function BiSBrowserModel.FormatStatusText(total, opts)
    opts = type(opts) == "table" and opts or {}
    local parts = {}
    if opts.classOnly then
        if type(opts.playerClass) == "string" and opts.playerClass ~= "" then
            parts[#parts + 1] = BiSBrowserModel.GetClassLabel(opts.playerClass)
        else
            parts[#parts + 1] = "직업 정보 미확인(전체)"
        end
    end
    if opts.levelOnly then
        local minLv, maxLv = BiSBrowserModel.GetLevelWindow(opts.playerLevel)
        if minLv and maxLv then
            parts[#parts + 1] = "Lv." .. tostring(math_floor(opts.playerLevel)) .. "(" .. tostring(minLv) .. "~" .. tostring(maxLv) .. ")"
        else
            parts[#parts + 1] = "레벨 정보 미확인(전체)"
        end
    end
    parts[#parts + 1] = "부위: " .. tostring(opts.slotFilter or "all")
    local srcLbl = SOURCE_FILTER_LABELS[opts.sourceFilter]
    if srcLbl then
        parts[#parts + 1] = srcLbl
    end
    if opts.upgradeOnly then
        parts[#parts + 1] = "업그레이드 전용"
    end
    parts[#parts + 1] = "Shift+클릭 채팅 링크"
    return "BiS 후보 " .. tostring(total or 0) .. "건 (" .. table_concat(parts, " · ") .. ")"
end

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

function BiSBrowserModel.GetDefaultRoleForClass(playerClass)
    local specs = CLASS_SPECS[playerClass]
    if type(specs) == "table" and specs[1] and specs[1].role then
        return specs[1].role
    end
    return nil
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

-- v7.0.0 (A6): Pure 27-Spec Tooltip Upgrade Evaluator (Pawn-style spec-weighted comparison).
-- Zero Fabricated Status: returns nil when candidate lacks valid stat note/iLvl or role cannot be determined.
function BiSBrowserModel.EvaluateSpecUpgradeForItem(candidateItem, equippedItem, playerClass, specRole)
    if type(candidateItem) ~= "table" then return nil end
    local hasExplicitRole = (type(specRole) == "string" and ROLE_STAT_WEIGHTS[specRole] ~= nil)
    local role = hasExplicitRole and specRole or BiSBrowserModel.GetDefaultRoleForClass(playerClass)
    if not role then return nil end
    local hasCandNote = (type(candidateItem.note) == "string" and candidateItem.note ~= "")
    local hasCandIlvl = (type(candidateItem.itemLevel) == "number" and candidateItem.itemLevel == candidateItem.itemLevel and candidateItem.itemLevel > 0)
    if not (hasCandNote or hasCandIlvl) then
        return nil
    end
    local candScore, candGrade = BiSBrowserModel.ScoreItemForSpec(candidateItem, role)
    if type(candScore) ~= "number" or candScore ~= candScore or candScore <= 0 then return nil end

    local eqScore = nil
    if type(equippedItem) == "table"
        and ((type(equippedItem.note) == "string" and equippedItem.note ~= "")
            or (type(equippedItem.itemLevel) == "number" and equippedItem.itemLevel == equippedItem.itemLevel and equippedItem.itemLevel > 0))
    then
        local sc = BiSBrowserModel.ScoreItemForSpec(equippedItem, role)
        if type(sc) == "number" and sc == sc and sc > 0 then
            eqScore = sc
        end
    end

    if eqScore then
        local deltaScore = candScore - eqScore
        local pctGain = math_floor((deltaScore / eqScore) * 100 + 0.5)
        local text, tone
        if deltaScore > 0 then
            text = "▲ 전문화 +" .. tostring(pctGain) .. "% (" .. tostring(candGrade) .. "등급)"
            tone = "OK"
        elseif deltaScore < 0 then
            text = "▼ 전문화 " .. tostring(pctGain) .. "% (" .. tostring(candGrade) .. "등급)"
            tone = "MUTED"
        else
            text = "= 전문화 동일 (" .. tostring(candGrade) .. "등급)"
            tone = "GOLD"
        end
        return {
            candScore = candScore,
            eqScore = eqScore,
            deltaScore = deltaScore,
            pctGain = pctGain,
            specGrade = candGrade,
            role = role,
            usedClassDefault = not hasExplicitRole,
            text = text,
            tone = tone,
        }
    end

    return {
        candScore = candScore,
        eqScore = nil,
        deltaScore = nil,
        pctGain = nil,
        specGrade = candGrade,
        role = role,
        usedClassDefault = not hasExplicitRole,
        text = "전문화 적합 " .. tostring(candGrade) .. "등급 (" .. tostring(candScore) .. "점)",
        tone = (candGrade == "S" or candGrade == "A") and "GOLD" or "MUTED",
    }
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
    local sourceFilter = opts.sourceFilter or "all"
    local upgradeOnly = opts.upgradeOnly == true
    local classOnly = opts.classOnly == true
    local levelOnly = opts.levelOnly == true
    local playerClass = opts.playerClass
    local playerLevel = (type(opts.playerLevel) == "number" and opts.playerLevel == opts.playerLevel and opts.playerLevel > 0) and math_floor(opts.playerLevel) or nil
    local specRole = opts.specRole
    local q = string_lower(tostring(opts.query or ""))
    local equippedMap = type(opts.equippedBySlot) == "table" and opts.equippedBySlot or {}
    local getBindTypeFn = (type(opts.getBindTypeFn) == "function") and opts.getBindTypeFn or nil
    local getAhPriceFn = (type(opts.getAhPriceFn) == "function") and opts.getAhPriceFn or nil
    local getEquipMetaFn = (type(opts.getEquipMetaFn) == "function") and opts.getEquipMetaFn or nil
    local armorLevelGate = levelOnly and playerLevel or nil

    local out = {}
    for _, it in ipairs(items or {}) do
        if type(it) == "table" and type(it.title) == "string" then
            local levelOk = (not levelOnly) or BiSBrowserModel.MatchesLevelFilter(it, playerLevel)
            if levelOk and MatchesSlotFilter(it.slot, slotFilter) then
                local liveEquipMeta = (classOnly and getEquipMetaFn and type(it.itemID) == "number") and getEquipMetaFn(it.itemID) or nil
                local classOk = (not classOnly) or BiSBrowserModel.IsRecommendedForClass(playerClass, it, liveEquipMeta, armorLevelGate, specRole)
                if classOk then
                    local liveBind = (getBindTypeFn and type(it.itemID) == "number") and getBindTypeFn(it.itemID) or nil
                    local ahPrice = (getAhPriceFn and type(it.itemID) == "number") and getAhPriceFn(it.itemID) or nil
                    local sMeta = BiSBrowserModel.ClassifySourceAndAuction(it, liveBind, ahPrice)
                    if MatchesSourceFilter(sMeta, sourceFilter) then
                        local hay = string_lower(
                            it.title .. " " .. tostring(it.altName or "") .. " "
                            .. tostring(it.slot or "") .. " " .. tostring(it.note or "") .. " "
                            .. tostring(sMeta.cleanAcq or "") .. " " .. tostring(sMeta.sourceTag or "") .. " "
                            .. tostring(sMeta.ahTag or "")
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
                                    sourceMeta = sMeta,
                                    effectiveLevel = BiSBrowserModel.GetEffectiveLevel(it),
                                    levelBadge = BiSBrowserModel.GetLevelBadge(it, playerLevel),
                                })
                            end
                        end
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
