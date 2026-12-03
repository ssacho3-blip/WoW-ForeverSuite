-- Module: Features/Utilities/Bookmarks.lua
-- Responsibility: Strangler Fig slice (Bookmarks) attached to ns.Features.UtilitiesPage.
-- Layer: Features
local _, ns = ...
local W = ns.UI.Widgets
local T = ns.UI.Tokens
local UtilitiesPage = ns.Features.UtilitiesPage
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local type = type
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local VISIBLE_ROWS = 10

function UtilitiesPage:LoadSavedBookmarks()
    local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("wayBookmarks")
    if type(saved) == "table" then
        local clean = {}
        for _, b in ipairs(saved) do
            if type(b) == "table" and type(b.label) == "string" and b.label ~= ""
                and type(b.mapID) == "number" and type(b.x) == "number" and type(b.y) == "number"
            then
                clean[#clean + 1] = { label = b.label, mapID = b.mapID, x = b.x, y = b.y }
            end
        end
        self.bookmarks = clean
    end
end

function UtilitiesPage:SaveBookmarks(candidate)
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        return ns.Api.ProfileStore:SetState("wayBookmarks", candidate or self.bookmarks) == true
    end
    return false
end

function UtilitiesPage:QuickSaveCurrentLocation(customLabel)
    local pos = ns.Api.GameAdapters.GetPlayerPosition()
    if not pos then
        ns.Api.SafeAPI.Print("현재 위치 좌표를 읽을 수 없습니다.")
        return false
    end
    local label = string.match(tostring(customLabel or ""), "^%s*(.-)%s*$") or ""
    if label == "" then
        local zone = ns.Api.GameAdapters.GetPlayerZoneText()
        label = (zone ~= "" and zone or ("Map #" .. tostring(pos.mapID))) .. " " .. ns.Domain.WorldMapModel.FormatCoordPair(pos.x, pos.y)
    end
    local candidate = {}
    for i = 1, #self.bookmarks do candidate[i] = self.bookmarks[i] end
    local ok, st = ns.Domain.PowerQoLModel.AddBookmark(candidate, label, pos.mapID, pos.x, pos.y)
    if not ok then
        ns.Api.SafeAPI.Print("즐겨찾기 저장 실패: " .. tostring(st))
        return false
    end
    if not self:SaveBookmarks(candidate) then
        ns.Api.SafeAPI.Print("즐겨찾기 저장 실패: 프로필이 읽기 전용입니다.")
        return false
    end
    self.bookmarks = candidate
    ns.Api.SafeAPI.Print("즐겨찾기 저장: " .. label)
    W.Toast("북마크 저장 완료", label, "SUCCESS", 3.0)
    if self.host and self.host:IsShown() and self.activeSub == "bookmarks" then
        self:Render(self.lastQuery)
    end
    return true
end

function UtilitiesPage:HandleFavCommand(raw)
    local sub, rest = string.match(tostring(raw or ""), "^(%S+)%s*(.*)$")
    sub = sub and string.lower(sub) or ""
    if sub == "add" then
        local label = string.match(rest or "", "^%s*(.-)%s*$") or ""
        local pos = ns.Api.GameAdapters.GetPlayerPosition()
        if not pos then
            ns.Api.SafeAPI.Print("현재 위치 좌표를 읽을 수 없습니다.")
            return false
        end
        local candidate = {}
        for i = 1, #self.bookmarks do candidate[i] = self.bookmarks[i] end
        local ok, st = ns.Domain.PowerQoLModel.AddBookmark(candidate, label, pos.mapID, pos.x, pos.y)
        if not ok then
            ns.Api.SafeAPI.Print("즐겨찾기 저장 실패(" .. tostring(st) .. "): /fs fav add <이름>")
            return false
        end
        if not self:SaveBookmarks(candidate) then
            ns.Api.SafeAPI.Print("즐겨찾기 저장 실패: 프로필이 읽기 전용입니다.")
            return false
        end
        self.bookmarks = candidate
        ns.Api.SafeAPI.Print("즐겨찾기 저장: " .. label .. " (" .. ns.Domain.WorldMapModel.FormatCoordPair(pos.x, pos.y) .. ")")
        if self.host and self.host:IsShown() and self.activeSub == "bookmarks" then
            self:Render(self.lastQuery)
        end
        return true
    elseif sub == "del" then
        local idx = tonumber(rest)
        local candidate = {}
        for i = 1, #self.bookmarks do candidate[i] = self.bookmarks[i] end
        if idx and ns.Domain.PowerQoLModel.RemoveBookmark(candidate, idx) then
            if not self:SaveBookmarks(candidate) then
                ns.Api.SafeAPI.Print("즐겨찾기 삭제 실패: 프로필이 읽기 전용입니다.")
                return false
            end
            self.bookmarks = candidate
            ns.Api.SafeAPI.Print("즐겨찾기 #" .. tostring(math_floor(idx)) .. " 삭제됨")
            if self.host and self.host:IsShown() and self.activeSub == "bookmarks" then
                self:Render(self.lastQuery)
            end
            return true
        end
        ns.Api.SafeAPI.Print("사용법: /fs fav del <번호>")
        return false
    end
    ns.Api.SafeAPI.Print("즐겨찾기 " .. tostring(#self.bookmarks) .. "개 · /fs fav add <이름> · /fs fav del <번호>")
    return true
end

function UtilitiesPage:HandleProfileCommand(raw)
    local sub, rest = string.match(tostring(raw or ""), "^(%S+)%s*(.*)$")
    sub = sub and string.lower(sub) or ""
    if sub == "export" then
        local prof = ns.Api.ProfileStore and ns.Api.ProfileStore.db and ns.Api.ProfileStore.db.v2
            and ns.Api.ProfileStore.db.v2.settings
        local str = ns.Domain.PowerQoLModel.SerializeProfile(prof)
        ns.Api.SafeAPI.Print("프로필 내보내기: " .. str)
        return str
    elseif sub == "import" then
        local parsed, cntOrErr = ns.Domain.PowerQoLModel.DeserializeProfile(rest)
        if not parsed then
            ns.Api.SafeAPI.Print("프로필 불러오기 실패(" .. tostring(cntOrErr) .. "): FS2:... 형식이 아닙니다.")
            return false, cntOrErr
        end
        local schemaMap = {}
        for _, sc in ipairs((ns.Api.ProfileStore and ns.Api.ProfileStore.schemas) or {}) do
            schemaMap[sc.section .. "." .. sc.key] = sc
        end
        local applied = 0
        for sec, tbl in pairs(parsed) do
            for k, v in pairs(tbl) do
                local sc = schemaMap[sec .. "." .. k]
                if sc then
                    local okVal = false
                    local finalVal = v
                    if sc.type == "boolean" and type(v) == "boolean" then
                        okVal = true
                    elseif sc.type == "enum" and type(v) == "string" then
                        for _, opt in ipairs(sc.options or {}) do
                            if opt.value == v then okVal = true; break end
                        end
                    elseif sc.type == "number" and type(v) == "number" and v == v then
                        if ns.Domain and ns.Domain.SettingsSchemaModel and type(ns.Domain.SettingsSchemaModel.ClampSliderValue) == "function" then
                            local clamped = ns.Domain.SettingsSchemaModel.ClampSliderValue(sc, v)
                            if type(clamped) == "number" then
                                finalVal = clamped
                                okVal = true
                            end
                        else
                            okVal = true
                        end
                    end
                    if okVal and (sc.combatSafe or not ns.Api.SafeAPI.InCombat()) then
                        if ns.Api.ProfileStore:Set(sec, k, finalVal) then
                            applied = applied + 1
                        end
                    end
                end
            end
        end
        ns.Api.SafeAPI.Print("프로필 불러오기 완료: " .. tostring(applied) .. "개 설정 적용됨")
        return true, applied
    end
    ns.Api.SafeAPI.Print("사용법: /fs profile export | /fs profile import <FS2:...>")
    return false
end
