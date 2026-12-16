-- Module: Features/LoreBooksModule.lua
-- Responsibility: B1 WoW Forever Collectible Lore Books tracker (uses verified ForeverSuite_Data_Atlas
--                 special_guides 40 books + IsQuestCompleted sync, auto-mark read on ITEM_TEXT_BEGIN,
--                 /fs books progress & /way navigation, opt-in map pins with RareScanner auto-yield).
-- Layer: Features (delegates pure logic to Domain/LoreBooksModel; zero direct WoW API).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local pairs = pairs
local tostring = tostring
local string_lower = string.lower
local string_match = string.match

local STATE_KEY = "loreBooksReadV1"

local LoreBooksModule = {}
ns.Features.LoreBooksModule = LoreBooksModule

local function ReadSet()
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then return {} end
    local raw = ps:GetState(STATE_KEY)
    local copy = {}
    if type(raw) == "table" then
        for k, v in pairs(raw) do
            if v == true then copy[k] = true end
        end
    end
    return copy
end

local function WriteSet(rs)
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.CanWrite) == "function" and ps:CanWrite()) then return false end
    ps:SetState(STATE_KEY, rs)
    return true
end

local function GetActiveCatalog()
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    local sg = packs and packs.special_guides and packs.special_guides.entries
    if type(sg) == "table" and #sg > 0 then
        return ns.Domain.LoreBooksModel.BuildCatalogFromSpecialGuides(sg)
    end
    return ns.Domain.LoreBooksModel.CATALOG
end

local function CollectCompletedBookQuests(cat)
    local done = {}
    local isComp = ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.IsQuestCompleted
    if type(isComp) ~= "function" then return done end
    for i = 1, #cat do
        local qid = cat[i].questID
        if type(qid) == "number" and qid > 0 and isComp(qid) == true then
            done[qid] = true
        end
    end
    return done
end

function LoreBooksModule:IsYieldedToRareScanner()
    return ns.Bridges and ns.Bridges.RareScanner and type(ns.Bridges.RareScanner.ShouldYieldRarePins) == "function"
        and ns.Bridges.RareScanner:ShouldYieldRarePins() == true
end

function LoreBooksModule:GetReadSignature()
    local rs = ReadSet()
    local cnt = 0
    for _ in pairs(rs) do cnt = cnt + 1 end
    return cnt
end

function LoreBooksModule:GetProgress(zoneFilter)
    local cat = GetActiveCatalog()
    return ns.Domain.LoreBooksModel.GetBookProgress(ReadSet(), zoneFilter, cat, CollectCompletedBookQuests(cat))
end

function LoreBooksModule:MarkRead(bookId)
    local cat = GetActiveCatalog()
    local rs = ReadSet()
    local changed = ns.Domain.LoreBooksModel.MarkRead(rs, bookId, cat)
    if changed then
        WriteSet(rs)
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.InvalidatePinCache) == "function" then
            ns.Features.WorldMapOverlay:InvalidatePinCache()
        end
    end
    return changed
end

function LoreBooksModule:OnItemTextBegin()
    local title = ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetOpenBookTitleSafe) == "function"
        and ns.Api.GameAdapters.GetOpenBookTitleSafe() or nil
    if not title then return false end
    local cat = GetActiveCatalog()
    local book = ns.Domain.LoreBooksModel.FindBookByTitle(title, cat)
    if not book then return false end
    if self:MarkRead(book.id) then
        local p = self:GetProgress()
        ns.Api.SafeAPI.Print("★ 수집 도서 완독 기록: " .. tostring(book.title) .. " (" .. tostring(p.readCount) .. "/" .. tostring(p.totalCount) .. ")")
        return true
    end
    return false
end

function LoreBooksModule:GetPinsForMap(mapID)
    if self:IsYieldedToRareScanner() then
        return {}
    end
    if ns.Api and ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "showLoreBookPins") ~= true then
        return {}
    end
    local cat = GetActiveCatalog()
    return ns.Domain.LoreBooksModel.FindBooksForMap(mapID, ReadSet(), true, cat, CollectCompletedBookQuests(cat))
end

function LoreBooksModule:HandleCommand(rest)
    local sub, arg = string_match(rest or "", "^(%S+)%s*(.*)$")
    sub = sub and string_lower(sub) or "list"
    local trimmedArg = (arg or ""):match("^%s*(.-)%s*$") or ""
    if sub == "mark" and trimmedArg ~= "" then
        local cat = GetActiveCatalog()
        local book = ns.Domain.LoreBooksModel.FindBookByTitle(trimmedArg, cat)
        local targetId = book and book.id or trimmedArg
        local ok = self:MarkRead(targetId)
        ns.Api.SafeAPI.Print(ok and ("도서 완독 처리: " .. tostring(book and book.title or targetId)) or ("이미 완독했거나 없는 도서: " .. trimmedArg))
        return ok
    elseif sub == "way" and trimmedArg ~= "" then
        local cat = GetActiveCatalog()
        local target = ns.Domain.LoreBooksModel.FindBookByTitle(trimmedArg, cat)
        if target and type(target.mapID) == "number" and type(target.x) == "number" and type(target.y) == "number"
            and ns.Features.NavigationHud and type(ns.Features.NavigationHud.SetTarget) == "function"
        then
            ns.Features.NavigationHud:SetTarget(target.mapID, target.x, target.y, "도서: " .. target.title, { source = "lore_book" })
            ns.Api.SafeAPI.Print("도서 웨이포인트 설정: " .. target.title .. " (" .. target.zone .. ")")
            return true
        end
        ns.Api.SafeAPI.Print("좌표가 확인된 도서를 찾을 수 없습니다: " .. tostring(trimmedArg))
        return false
    else
        local zoneFilter = (sub ~= "list" and sub ~= "unread") and sub or (trimmedArg ~= "" and trimmedArg or nil)
        local p = self:GetProgress(zoneFilter)
        ns.Api.SafeAPI.Print("수집 도서 진행도: " .. tostring(p.readCount) .. "/" .. tostring(p.totalCount) .. " (" .. tostring(p.pct) .. "%) · 미독 " .. tostring(p.unreadCount) .. "권")
        local cap = (#p.unread < 5) and #p.unread or 5
        for i = 1, cap do
            local b = p.unread[i]
            ns.Api.SafeAPI.Print("  - [" .. b.zone .. "] " .. b.title .. " (/fs books way " .. b.id .. ")")
        end
        return true
    end
end
