-- Module: Domain/TooltipModel.lua
-- Responsibility: Pure Lua 5.1 Item/Spell Tooltip metadata formatter (ID, vendor unit/stack price, sell-protection badge).
-- Layer: Domain (ZERO _G / WoW API access; verified by fsx check).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local tostring = tostring
local ipairs = ipairs
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local string_gsub = string.gsub
local string_match = string.match
local string_sub = string.sub
local string_byte = string.byte

local TooltipModel = {}
ns.Domain.TooltipModel = TooltipModel

local function FormatCopperSafe(copper)
    if ns.Domain and ns.Domain.LedgerModel and type(ns.Domain.LedgerModel.FormatCopper) == "function" then
        return ns.Domain.LedgerModel.FormatCopper(copper)
    end
    return tostring(math_floor(copper)) .. "c"
end

-- Returns array of { left = string, right = string, tone = "MUTED"|"GOLD"|"WARN" }
-- Never fabricates price when sellPrice is nil/<=0.
function TooltipModel.BuildItemLines(itemID, sellPrice, stackCount, protectedSet, opts)
    local lines = {}
    if type(itemID) ~= "number" or itemID <= 0 then
        return lines
    end
    local showID = (type(opts) ~= "table") or (opts.showItemID ~= false)
    local showPrice = (type(opts) ~= "table") or (opts.showVendorPrice ~= false)
    local itemLevel = (type(opts) == "table" and type(opts.itemLevel) == "number" and opts.itemLevel > 0)
        and math_floor(opts.itemLevel) or nil

    local idPart = showID and ("#" .. tostring(math_floor(itemID))) or nil
    local pricePart = nil
    if showPrice and type(sellPrice) == "number" and sellPrice > 0 then
        local count = (type(stackCount) == "number" and stackCount > 1) and math_floor(stackCount) or 1
        if count > 1 then
            pricePart = FormatCopperSafe(sellPrice * count) .. " (x" .. tostring(count) .. ")"
        else
            pricePart = FormatCopperSafe(sellPrice)
        end
    end

    if itemLevel then
        lines[#lines + 1] = {
            left = "아이템 레벨",
            right = "iLvl " .. tostring(itemLevel),
            tone = "GOLD",
        }
    end

    if idPart or pricePart then
        lines[#lines + 1] = {
            left = idPart and ("ForeverSuite ID: " .. idPart) or "ForeverSuite 상점가",
            right = pricePart or "",
            tone = pricePart and "GOLD" or "MUTED",
        }
    end

    if type(protectedSet) == "table" and protectedSet[math_floor(itemID)] == true then
        lines[#lines + 1] = {
            left = "[판매 보호 목록 등록됨]",
            right = "/fs protect",
            tone = "WARN",
        }
    end

    if type(opts) == "table" then
        if type(opts.koTranslation) == "string" and opts.koTranslation ~= "" then
            lines[#lines + 1] = {
                left = "한글명",
                right = opts.koTranslation,
                tone = "GOLD",
            }
        end
        if type(opts.dropSource) == "string" and opts.dropSource ~= "" then
            lines[#lines + 1] = {
                left = "획득처",
                right = opts.dropSource,
                tone = "GOLD",
            }
        end
        if opts.isBiS == true then
            lines[#lines + 1] = {
                left = "★ BiS 추천 장비",
                right = tostring(opts.bisNote or "ForeverSuite BiS"),
                tone = "GOLD",
            }
        end
        if type(opts.profMaterialTag) == "string" and opts.profMaterialTag ~= "" then
            lines[#lines + 1] = {
                left = "전문기술 재료",
                right = opts.profMaterialTag,
                tone = "MUTED",
            }
        end
        if type(opts.questStarterHint) == "string" and opts.questStarterHint ~= "" then
            lines[#lines + 1] = {
                left = "! 퀘스트 시작 아이템",
                right = opts.questStarterHint,
                tone = "GOLD",
            }
        end
        if type(opts.bagQuestHint) == "string" and opts.bagQuestHint ~= "" then
            lines[#lines + 1] = {
                left = "반납·퀘스트 용도",
                right = opts.bagQuestHint,
                tone = "GOLD",
            }
        end
        if type(opts.completedQuestCleanup) == "string" and opts.completedQuestCleanup ~= "" then
            lines[#lines + 1] = {
                left = "★ 완료된 퀘스트 아이템",
                right = opts.completedQuestCleanup,
                tone = "OK",
            }
        end
        if type(opts.altOwnedText) == "string" and opts.altOwnedText ~= "" then
            lines[#lines + 1] = {
                left = "부캐 보유 (Syndicator)",
                right = opts.altOwnedText,
                tone = "GOLD",
            }
        end
    end

    return lines
end

function TooltipModel.BuildTranslationLookup(entries)
    local byItem, byClause = {}, {}
    for _, r in ipairs(entries or {}) do
        if type(r) == "table" then
            if r.kind == "item" and type(r.itemID) == "number" and type(r.ko) == "string" then
                byItem[r.itemID] = r.ko
            elseif r.kind == "clause" and type(r.en) == "string" and type(r.ko) == "string" then
                byClause[r.en] = r.ko
            end
        end
    end
    return byItem, byClause
end

function TooltipModel.TranslateClause(text, byClause)
    if type(text) ~= "string" or type(byClause) ~= "table" then return nil end
    return byClause[text]
end

function TooltipModel.BuildSpellLines(spellID, showSpellID)
    local lines = {}
    if showSpellID == false or type(spellID) ~= "number" or spellID <= 0 then
        return lines
    end
    lines[#lines + 1] = {
        left = "ForeverSuite 주문 ID",
        right = "#" .. tostring(math_floor(spellID)),
        tone = "MUTED",
    }
    return lines
end

local MOB_PREFIXES = {
    "새끼", "어린", "큰", "거대한", "성난", "사나운", "늙은", "야생", "타락한", "미친",
    "광포한", "굶주린", "병든", "흉포한", "날렵한", "강인한", "우두머리",
    "young ", "elder ", "great ", "greater ", "lesser ", "rabid ", "starving ", "mangled ", "diseased ", "wild ",
}

local function CleanUnitText(s)
    if type(s) ~= "string" then return "" end
    local c = string_gsub(s, "|c%x%x%x%x%x%x%x%x", "")
    c = string_gsub(c, "|r", "")
    c = string_match(c, "^%s*(.-)%s*$") or ""
    return c
end

local function CompactKey(s)
    local c = string_lower(CleanUnitText(s))
    -- N6: Normalize fullwidth colon to ASCII before stripping counters (never place multibyte UTF-8 inside Lua [...])
    c = string_gsub(c, "：", ":")
    c = string_gsub(c, "%s*:?%s*%d+%s*/%s*%d+.*$", "")
    c = string_gsub(c, "^%s*%d+%s*/%s*%d+%s*:?%s*", "")
    c = string_gsub(c, "%s*처치$", "")
    c = string_gsub(c, "%s*slain$", "")
    c = string_gsub(c, "%s*defeated$", "")
    c = string_gsub(c, "[%s%p]+", "")
    return c
end

local function EndsWith(str, suffix)
    if type(str) ~= "string" or type(suffix) ~= "string" or #suffix == 0 or #str < #suffix then
        return false
    end
    return string_sub(str, #str - #suffix + 1) == suffix
end

local MOB_ROLE_SUFFIXES = {
    "약탈자", "강도", "밀수업자", "도적", "마법사", "사냥꾼",
    "보초", "감시자", "정찰병", "전사", "일꾼", "광부", "주술사", "경비병",
}

local BARE_SPECIES = {
    ["돼지"] = true,
    ["늑대"] = true,
    ["거미"] = true,
    ["곰"] = true,
}

local function NormalizeKoreanSpecies(compactStr)
    if type(compactStr) ~= "string" or compactStr == "" then return "" end
    local s = string_gsub(compactStr, "멧돼지", "돼지")
    s = string_gsub(s, "검은늑대", "늑대")
    s = string_gsub(s, "잿빛늑대", "늑대")
    s = string_gsub(s, "붉은늑대", "늑대")
    s = string_gsub(s, "눈늑대", "늑대")
    s = string_gsub(s, "독거미", "거미")
    s = string_gsub(s, "동굴거미", "거미")
    s = string_gsub(s, "숲거미", "거미")
    s = string_gsub(s, "불곰", "곰")
    s = string_gsub(s, "회색곰", "곰")
    s = string_gsub(s, "흑곰", "곰")
    return s
end

local function BuildUnitSearchStems(unitName)
    local stems = {}
    local roleRoots = {}
    local seen = {}
    local seenRole = {}
    local function add(st)
        -- Require >= 6 bytes (~2 Hangul chars or >=6 ASCII chars) to avoid short false matches
        if type(st) == "string" and #st >= 6 and not seen[st] then
            seen[st] = true
            stems[#stems + 1] = st
            local norm = NormalizeKoreanSpecies(st)
            -- Only add normalized compound species when a distinctive prefix remains (never bare "돼지"/"늑대"/"거미"/"곰"!)
            if norm ~= st and #norm >= 6 and (not BARE_SPECIES[norm]) and not seen[norm] then
                seen[norm] = true
                stems[#stems + 1] = norm
            end
        end
    end
    local raw = CleanUnitText(unitName)
    if raw == "" then return stems, nil, roleRoots end
    local full = CompactKey(raw)
    add(full)
    -- Strip leading Korean/English adjective/size prefixes (e.g. "새끼 뿔엄니멧돼지" -> "뿔엄니멧돼지" & "뿔엄니돼지")
    local lowRaw = string_lower(raw)
    for _, pre in ipairs(MOB_PREFIXES) do
        if string_find(lowRaw, pre, 1, true) == 1 then
            local stripped = string_match(lowRaw, "^" .. pre .. "%s*(.+)$")
            if stripped then
                add(CompactKey(stripped))
            end
        end
    end
    -- Keep faction root separate from general stems; only matches generic "<faction> 처치" objectives (exact equality),
    -- never cross-matching "데피아즈단 도적" onto "데피아즈단 약탈자 처치"!
    for _, suf in ipairs(MOB_ROLE_SUFFIXES) do
        if EndsWith(full, suf) then
            local root = string_sub(full, 1, #full - #suf)
            if #root >= 9 and not seenRole[root] then
                seenRole[root] = true
                roleRoots[#roleRoots + 1] = root
            end
        end
    end
    -- B2: Keep last whitespace word separately; only used when Blizzard confirms UnitIsRelatedToActiveQuest==true
    local lastWord = string_match(lowRaw, "(%S+)$")
    local blizzLastWord = lastWord and CompactKey(lastWord) or nil
    if blizzLastWord and #blizzLastWord < 6 then
        blizzLastWord = nil
    end
    return stems, blizzLastWord, roleRoots
end

local function Utf8Tail(s, maxChars)
    if type(s) ~= "string" or s == "" or maxChars <= 0 then return nil end
    local starts = {}
    local i, len = 1, #s
    while i <= len do
        local b = string_byte(s, i)
        starts[#starts + 1] = i
        if b >= 240 then i = i + 4
        elseif b >= 224 then i = i + 3
        elseif b >= 192 then i = i + 2
        else i = i + 1 end
    end
    if #starts < maxChars then return nil end
    return string_sub(s, starts[#starts - maxChars + 1])
end

-- Matches a hovered or targeted mob/NPC against active quest log objectives (kill & item-drop objectives).
-- Returns array of { questID, title, objectiveText, finished, isComplete, alreadyOnTooltip } (max 4).
function TooltipModel.MatchUnitQuestObjectives(unitName, activeQuests, opts)
    local matches = {}
    if type(activeQuests) ~= "table" or #activeQuests == 0 then
        return matches
    end
    local isBlizzRelated = (type(opts) == "table" and opts.isBlizzRelated == true)
    local includeCompleted = (type(opts) == "table" and opts.includeCompleted == true)
    local existingLines = (type(opts) == "table" and type(opts.existingLines) == "table") and opts.existingLines or nil
    local tooltipQuestLines = (type(opts) == "table" and type(opts.tooltipQuestLines) == "table") and opts.tooltipQuestLines or nil

    local existingCompact = {}
    if existingLines then
        for _, ln in ipairs(existingLines) do
            local ck = CompactKey(ln)
            if ck ~= "" then
                existingCompact[ck] = true
                local nk = NormalizeKoreanSpecies(ck)
                if nk ~= "" and (not BARE_SPECIES[nk]) then existingCompact[nk] = true end
            end
        end
    end

    -- Server-authoritative tooltip lines (skip line 1 which is always the unit's own name, never a quest header)
    local serverCompact = {}
    local unitNameCompact = CompactKey(unitName)
    local function indexServerLines(list)
        if type(list) ~= "table" then return end
        for idx, ln in ipairs(list) do
            if idx >= 2 then
                local ck = CompactKey(ln)
                if ck ~= "" and ck ~= unitNameCompact then
                    serverCompact[ck] = true
                    local nk = NormalizeKoreanSpecies(ck)
                    if nk ~= "" and (not BARE_SPECIES[nk]) then serverCompact[nk] = true end
                end
            end
        end
    end
    indexServerLines(tooltipQuestLines)
    indexServerLines(existingLines)

    local stems, blizzLastWord, roleRoots = BuildUnitSearchStems(unitName)
    -- When Blizzard's server explicitly flags UnitIsRelatedToActiveQuest(unit)==true, also extract trailing
    -- species suffix ("멧돼지" / normalized "돼지") so "서부 몰락지대 멧돼지" matches "뿔엄니 돼지 간"
    local blizzTailStem, blizzNormTail2 = nil, nil
    if isBlizzRelated and #stems > 0 then
        local tail3 = Utf8Tail(stems[1], 3)
        if tail3 and #tail3 >= 6 then
            blizzTailStem = tail3
        end
        local normFirst = NormalizeKoreanSpecies(stems[1])
        local tail2 = Utf8Tail(normFirst, 2)
        if tail2 and #tail2 >= 6 then
            blizzNormTail2 = tail2
        end
    end

    local seenKey = {}
    for _, q in ipairs(activeQuests) do
        if type(q) == "table" and type(q.questID) == "number" and q.questID > 0 and type(q.title) == "string" then
            local titleCompact = CompactKey(q.title)
            local titleNorm = NormalizeKoreanSpecies(titleCompact)
            local objs = q.objectives or {}
            local unfinishedTotal = 0
            for _, oo in ipairs(objs) do
                if type(oo) == "table" and type(oo.text) == "string" and oo.text ~= "" and oo.finished ~= true then
                    unfinishedTotal = unfinishedTotal + 1
                end
            end
            local serverTitleMatched = (#titleCompact >= 6) and (serverCompact[titleCompact] == true or serverCompact[titleNorm] == true)
            for _, o in ipairs(objs) do
                if type(o) == "table" and type(o.text) == "string" and o.text ~= "" then
                    local fin = (o.finished == true)
                    if includeCompleted or not fin then
                        local objCompact = CompactKey(o.text)
                        local objNorm = NormalizeKoreanSpecies(objCompact)
                        local objNormUsable = (objNorm ~= "") and (not BARE_SPECIES[objNorm])
                        local matched = false
                        if objCompact ~= "" then
                            -- Priority 1: Server-authoritative C_TooltipInfo / GameTooltip quest line exact match
                            if serverCompact[objCompact] == true or (objNormUsable and serverCompact[objNorm] == true) then
                                matched = true
                            elseif serverTitleMatched and (unfinishedTotal == 1 or #objs == 1) then
                                matched = true
                            end
                            -- Priority 2: Mob name stems & Korean compound-species normalized stems
                            if not matched then
                                for _, st in ipairs(stems) do
                                    -- B2: Forward match (e.g. "뿔엄니돼지간" contains "뿔엄니돼지")
                                    -- OR strict suffix reverse match (mob name ends with >=6-byte non-bare objective)
                                    if string_find(objCompact, st, 1, true)
                                        or (objNormUsable and string_find(objNorm, st, 1, true))
                                        or (#objCompact >= 6 and EndsWith(st, objCompact))
                                        or (objNormUsable and #objNorm >= 6 and EndsWith(st, objNorm))
                                    then
                                        matched = true
                                        break
                                    end
                                end
                            end
                            -- Priority 2b: Exact generic faction objective match (e.g. "데피아즈단 약탈자" -> "데피아즈단 처치: 7/15",
                            -- NEVER matching "데피아즈단 도적" onto "데피아즈단 약탈자 처치")
                            if (not matched) and #roleRoots > 0 then
                                for _, rr in ipairs(roleRoots) do
                                    if objCompact == rr then
                                        matched = true
                                        break
                                    end
                                end
                            end
                            -- Priority 3: Fallback ONLY when Blizzard server confirmed UnitIsRelatedToActiveQuest==true
                            if (not matched) and isBlizzRelated then
                                local blizzLastNorm = blizzLastWord and NormalizeKoreanSpecies(blizzLastWord) or nil
                                if blizzLastWord and (string_find(objCompact, blizzLastWord, 1, true) or string_find(titleCompact, blizzLastWord, 1, true)
                                    or (blizzLastNorm and (string_find(objNorm, blizzLastNorm, 1, true) or string_find(titleNorm, blizzLastNorm, 1, true)))) then
                                    matched = true
                                elseif blizzTailStem and (string_find(objCompact, blizzTailStem, 1, true) or string_find(titleCompact, blizzTailStem, 1, true)) then
                                    matched = true
                                elseif blizzNormTail2 and (string_find(objNorm, blizzNormTail2, 1, true) or string_find(titleNorm, blizzNormTail2, 1, true)) then
                                    matched = true
                                end
                            end
                        end
                        if matched then
                            local dedup = tostring(q.questID) .. ":" .. objCompact
                            if not seenKey[dedup] then
                                seenKey[dedup] = true
                                matches[#matches + 1] = {
                                    questID = q.questID,
                                    title = q.title,
                                    objectiveText = CleanUnitText(o.text),
                                    finished = fin,
                                    isComplete = (q.isComplete == true),
                                    alreadyOnTooltip = existingCompact[objCompact] == true or (objNormUsable and existingCompact[objNorm] == true),
                                }
                                if #matches >= 4 then
                                    return matches
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return matches
end
