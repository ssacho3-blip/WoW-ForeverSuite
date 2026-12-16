-- Module: Domain/LoreBooksModel.lua
-- Responsibility: Pure Lua 5.1 WoW Forever collectible Lore Books catalog & progress tracker.
--                 Uses verified ForeverSuite_Data_Atlas (special_guides kind=="book") when loaded,
--                 with 100% verified 0-Pack fallback entries (exact Forever 1.60.1 itemID/questID/mapID/coords).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local string_lower = string.lower
local string_find = string.find
local string_gsub = string.gsub

local LoreBooksModel = {}
ns.Domain.LoreBooksModel = LoreBooksModel

-- Verified 0-Pack fallback subset directly matching ForeverSuite_Data_Atlas/Pack_special_guides_01.lua (0 fabricated coords).
LoreBooksModel.CATALOG = {
    { id = "book_228138", itemID = 228138, questID = 84400, title = "기사와 숙녀", altTitle = "The Knight and the Lady", zone = "동부 역병지대", mapID = 1423, x = 0.4730, y = 0.4230 },
    { id = "book_228141", itemID = 228141, questID = 84402, title = "강령술 기초", altTitle = "Necromancy 101", zone = "서부 역병지대", mapID = 1422, x = 0.6918, y = 0.7227 },
    { id = "book_215816", itemID = 215816, questID = 79949, title = "거짓의 그물: 신화와 전설의 실체", altTitle = "A Web of Lies: Debunking Myths and Legends", zone = "아라시 고원", mapID = 1417, x = 0.7360, y = 0.6520 },
    { id = "book_209848", itemID = 209848, questID = 78146, title = "고아즈 두루마리", altTitle = "Goaz Scrolls", zone = "저습지", mapID = 1437, x = 0.3360, y = 0.4790 },
    { id = "book_220352", itemID = 220352, questID = 81955, title = "금속 정신", altTitle = "A Mind of Metal", zone = "이글거리는 협곡", mapID = 1427, x = 0.3810, y = 0.4980 },
    { id = "book_209846", itemID = 209846, questID = 78143, title = "꿈꾸는 자의 비밀", altTitle = "Secrets of the Dreamers", zone = "불모의 땅", mapID = 1413, x = 0.4600, y = 0.3650 },
    { id = "book_209843", itemID = 209843, questID = 78124, title = "나르탈라스 연감 74권", altTitle = "Nar'thalas Almanac, Vol. 74", zone = "어둠의 해안", mapID = 1439, x = 0.5960, y = 0.2220 },
    { id = "book_203754", itemID = 203754, questID = 79091, title = "대마법사 안토니다스: 자서전 원본", altTitle = "Archmage Antonidas: The Unabridged Autobiography", zone = "아이언포지", mapID = 1455, x = 0.7570, y = 0.1050 },
    { id = "book_203755", itemID = 203755, questID = 79092, title = "대마법사 테오크리투스의 연구 일지", altTitle = "Archmage Theocritus' Research Journal", zone = "엘윈 숲", mapID = 1429, x = 0.6540, y = 0.7010 },
    { id = "book_228135", itemID = 228135, questID = 84398, title = "빛의 연구", altTitle = "A Study of the Light", zone = "동부 역병지대", mapID = 1423, x = 0.7180, y = 0.4820 },
    { id = "book_228136", itemID = 228136, questID = 84399, title = "콰쾅!", altTitle = "Ka-Boom!", zone = "여명의 설원", mapID = 1452, x = 0.6080, y = 0.3770 },
    { id = "book_207972", itemID = 207972, questID = 79094, title = "타조의 가르침", altTitle = "The Lessons of Ta'zo", zone = "오그리마", mapID = 1454, x = 0.3860, y = 0.7840 },
}

local function CleanBookTitle(raw)
    if type(raw) ~= "string" then return "" end
    local stripped = string_gsub(raw, "^%[도서관 책%]%s*", "")
    return stripped:match("^%s*(.-)%s*$") or stripped
end

-- Normalizes raw special_guides pack entries (kind=="book") into LoreBooksModel records; falls back to CATALOG.
function LoreBooksModel.BuildCatalogFromSpecialGuides(packEntries)
    if type(packEntries) ~= "table" or #packEntries == 0 then
        return LoreBooksModel.CATALOG
    end
    local out = {}
    for i = 1, #packEntries do
        local e = packEntries[i]
        if type(e) == "table" and e.kind == "book" then
            local id = (type(e.itemID) == "number" and e.itemID > 0) and ("book_" .. tostring(e.itemID))
                or ((type(e.questID) == "number" and e.questID > 0) and ("book_q" .. tostring(e.questID)) or ("book_" .. tostring(i)))
            out[#out + 1] = {
                id = id,
                itemID = e.itemID,
                questID = e.questID,
                title = CleanBookTitle(e.title or ""),
                altTitle = type(e.altName) == "string" and e.altName or nil,
                zone = type(e.zone) == "string" and e.zone or "",
                mapID = type(e.mapID) == "number" and e.mapID or nil,
                x = type(e.x) == "number" and e.x or nil,
                y = type(e.y) == "number" and e.y or nil,
                note = type(e.note) == "string" and e.note or nil,
            }
        end
    end
    return (#out > 0) and out or LoreBooksModel.CATALOG
end

local function IsBookRead(book, readSet, completedQuests)
    if type(readSet) == "table" and readSet[book.id] == true then
        return true
    end
    if type(completedQuests) == "table" and type(book.questID) == "number" and book.questID > 0
        and completedQuests[book.questID] == true
    then
        return true
    end
    return false
end

function LoreBooksModel.MarkRead(readSet, bookId, catalog)
    local cat = (type(catalog) == "table" and #catalog > 0) and catalog or LoreBooksModel.CATALOG
    if type(readSet) ~= "table" or type(bookId) ~= "string" or bookId == "" then
        return false
    end
    for i = 1, #cat do
        if cat[i].id == bookId then
            local wasRead = readSet[bookId] == true
            readSet[bookId] = true
            return not wasRead
        end
    end
    return false
end

function LoreBooksModel.FindBookByTitle(rawTitle, catalog)
    local cat = (type(catalog) == "table" and #catalog > 0) and catalog or LoreBooksModel.CATALOG
    if type(rawTitle) ~= "string" then return nil end
    local cleaned = CleanBookTitle(rawTitle)
    if cleaned == "" then return nil end
    local low = string_lower(cleaned)
    for i = 1, #cat do
        local b = cat[i]
        local bt = string_lower(b.title or "")
        local alt = type(b.altTitle) == "string" and string_lower(b.altTitle) or nil
        if b.id == cleaned or bt == low or (alt and alt == low)
            or (bt ~= "" and string_find(low, bt, 1, true))
        then
            return b
        end
    end
    return nil
end

function LoreBooksModel.GetBookProgress(readSet, zoneFilter, catalog, completedQuests)
    local cat = (type(catalog) == "table" and #catalog > 0) and catalog or LoreBooksModel.CATALOG
    local rs = type(readSet) == "table" and readSet or {}
    local zf = (type(zoneFilter) == "string" and zoneFilter ~= "") and string_lower(zoneFilter) or nil
    local total = 0
    local readCount = 0
    local unread = {}

    for i = 1, #cat do
        local b = cat[i]
        local matchZone = (not zf) or (type(b.zone) == "string" and string_find(string_lower(b.zone), zf, 1, true) ~= nil)
        if matchZone then
            total = total + 1
            if IsBookRead(b, rs, completedQuests) then
                readCount = readCount + 1
            else
                unread[#unread + 1] = b
            end
        end
    end
    local pct = (total > 0) and math_floor((readCount / total) * 100 + 0.5) or 0
    return {
        totalCount = total,
        readCount = readCount,
        unreadCount = #unread,
        pct = pct,
        unread = unread,
    }
end

function LoreBooksModel.FindBooksForMap(mapID, readSet, unreadOnly, catalog, completedQuests)
    local cat = (type(catalog) == "table" and #catalog > 0) and catalog or LoreBooksModel.CATALOG
    if type(mapID) ~= "number" or mapID <= 0 then return {} end
    local rs = type(readSet) == "table" and readSet or {}
    local out = {}
    for i = 1, #cat do
        local b = cat[i]
        if b.mapID == mapID and type(b.x) == "number" and type(b.y) == "number" then
            local isRead = IsBookRead(b, rs, completedQuests)
            if (unreadOnly ~= true) or (not isRead) then
                out[#out + 1] = {
                    id = b.id,
                    title = b.title,
                    zone = b.zone,
                    mapID = b.mapID,
                    x = b.x,
                    y = b.y,
                    read = isRead,
                }
            end
        end
    end
    return out
end
