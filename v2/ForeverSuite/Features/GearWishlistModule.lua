-- Module: Features/GearWishlistModule.lua
-- Responsibility: S2 Personal BiS & Dungeon Gear-Hunt Wishlist manager (ProfileStore persistence,
--                 CHAT_MSG_LOOT obtained celebration, Tooltip badge provider, QuestTracker summary lines, /fs wish).
-- Layer: Features (delegates pure rules to Domain/GearWishlistModel; zero direct WoW API).
local _, ns = ...
ns.Features = ns.Features or {}

local type = type
local tostring = tostring
local tonumber = tonumber
local string_lower = string.lower
local string_match = string.match

local STATE_KEY = "gearWishlistV1"

local GearWishlistModule = {}
ns.Features.GearWishlistModule = GearWishlistModule

local function ReadItems()
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.GetState) == "function") then
        return {}
    end
    local raw = ps:GetState(STATE_KEY)
    if type(raw) == "table" and raw.schema == 1 and type(raw.items) == "table" then
        local copy = {}
        for i = 1, #raw.items do
            local r = raw.items[i]
            if type(r) == "table" then
                copy[#copy + 1] = {
                    itemID = r.itemID,
                    name = r.name,
                    source = r.source,
                    slot = r.slot,
                    obtained = r.obtained == true,
                    obtainedAt = r.obtainedAt,
                }
            end
        end
        return copy
    end
    return {}
end

local function WriteItems(items)
    local ps = ns.Api and ns.Api.ProfileStore
    if not (ps and type(ps.CanWrite) == "function" and ps:CanWrite()) then
        return false
    end
    ps:SetState(STATE_KEY, {
        schema = 1,
        items = items,
    })
    return true
end

function GearWishlistModule:GetAll()
    return ReadItems()
end

function GearWishlistModule:GetActive()
    return ns.Domain.GearWishlistModel.FilterActive(ReadItems())
end

function GearWishlistModule:HasItem(itemID)
    return ns.Domain.GearWishlistModel.HasItem(ReadItems(), itemID)
end

function GearWishlistModule:GetActiveEntry(itemID)
    local items = ReadItems()
    local idx = ns.Domain.GearWishlistModel.FindIndex(items, itemID)
    if not idx then return nil end
    local rec = items[idx]
    if rec and rec.obtained ~= true then
        return rec
    end
    return nil
end

function GearWishlistModule:ToggleItem(entry)
    local items = ReadItems()
    local added, status = ns.Domain.GearWishlistModel.ToggleItem(items, entry)
    if status == "ADDED" or status == "REMOVED" then
        WriteItems(items)
        if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.RefreshLive) == "function" then
            ns.Features.QuestTrackerView:RefreshLive()
        end
    end
    return added, status
end

function GearWishlistModule:AddItem(entry)
    local items = ReadItems()
    local ok, status = ns.Domain.GearWishlistModel.AddItem(items, entry)
    if ok then
        WriteItems(items)
        if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.RefreshLive) == "function" then
            ns.Features.QuestTrackerView:RefreshLive()
        end
    end
    return ok, status
end

function GearWishlistModule:RemoveItem(itemID)
    local items = ReadItems()
    local ok, status = ns.Domain.GearWishlistModel.RemoveItem(items, itemID)
    if ok then
        WriteItems(items)
        if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.RefreshLive) == "function" then
            ns.Features.QuestTrackerView:RefreshLive()
        end
    end
    return ok, status
end

function GearWishlistModule:ClearAll()
    WriteItems({})
    return true
end

function GearWishlistModule:OnChatMsgLoot(msg)
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(msg) then
        return false
    end
    local items = ReadItems()
    if #items == 0 then return false end
    local matched = ns.Domain.GearWishlistModel.MatchLootMessage(items, msg)
    if not matched then return false end
    local now = (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
        and ns.Api.GameAdapters.GetMonotonicTime() or 0
    local ok = ns.Domain.GearWishlistModel.MarkObtained(items, matched.itemID, now)
    if ok then
        WriteItems(items)
        ns.Api.SafeAPI.Print("★ [장비 사냥 달성!] " .. tostring(matched.name) .. " 획득을 축하합니다!")
        if ns.Api.GameAdapters and type(ns.Api.GameAdapters.PlayNotificationSound) == "function" then
            ns.Api.GameAdapters.PlayNotificationSound(8959)
        end
        if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.RefreshLive) == "function" then
            ns.Features.QuestTrackerView:RefreshLive()
        end
        return true
    end
    return false
end

function GearWishlistModule:HandleCommand(rest)
    local sub, arg = string_match(rest or "", "^(%S+)%s*(.*)$")
    sub = sub and string_lower(sub) or "list"
    if sub == "add" and arg ~= "" then
        local idStr, nameRest = string_match(arg, "^(%S+)%s*(.*)$")
        local id = tonumber(idStr) or tonumber(string_match(arg, "item:(%d+)"))
        if not id then
            ns.Api.SafeAPI.Print("사용법: /fs wish add <아이템ID|링크> [이름]")
            return false
        end
        local nm = (nameRest and nameRest ~= "") and nameRest or ("아이템 #" .. tostring(id))
        local ok, st = self:AddItem({ itemID = id, name = nm })
        ns.Api.SafeAPI.Print(ok and ("★ 장비 사냥 등록: " .. nm) or ("장비 사냥 등록 실패: " .. tostring(st)))
        return ok
    elseif (sub == "del" or sub == "remove") and arg ~= "" then
        local ok, st = self:RemoveItem(arg)
        ns.Api.SafeAPI.Print(ok and "장비 사냥 목록에서 제거했습니다." or ("제거 실패: " .. tostring(st)))
        return ok
    elseif sub == "clear" then
        self:ClearAll()
        ns.Api.SafeAPI.Print("장비 사냥 위시리스트를 초기화했습니다.")
        return true
    else
        local all = self:GetAll()
        local active = self:GetActive()
        local doneCnt = #all - #active
        if #active == 0 then
            ns.Api.SafeAPI.Print("등록된 장비 사냥 목표가 없습니다 (달성 " .. tostring(doneCnt) .. "건 · /fs wish add <ID> <이름>).")
        else
            ns.Api.SafeAPI.Print("★ 장비 사냥 목표 (" .. tostring(#active) .. "개 진행 / " .. tostring(doneCnt) .. "개 달성):")
            for i = 1, #active do
                local it = active[i]
                local src = (type(it.source) == "string" and it.source ~= "") and (" - " .. it.source) or ""
                ns.Api.SafeAPI.Print("  " .. tostring(i) .. ") " .. tostring(it.name) .. " (#" .. tostring(it.itemID) .. ")" .. src)
            end
        end
        return true
    end
end
