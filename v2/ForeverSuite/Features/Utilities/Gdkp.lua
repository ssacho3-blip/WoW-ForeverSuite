-- Module: Features/Utilities/Gdkp.lua
-- Responsibility: Strangler Fig slice (Gdkp) attached to ns.Features.UtilitiesPage.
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

function UtilitiesPage:LoadSavedGdkp()
    local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("gdkpLedger")
    if type(saved) == "table" then
        if type(saved.sales) == "table" then
            local clean = {}
            for _, s in ipairs(saved.sales) do
                if type(s) == "table" and type(s.item) == "string" and s.item ~= ""
                    and type(s.copper) == "number" and s.copper > 0 and s.copper == math_floor(s.copper)
                then
                    clean[#clean + 1] = {
                        item = s.item,
                        buyer = (type(s.buyer) == "string" and s.buyer ~= "") and s.buyer or "미상",
                        copper = s.copper,
                        paid = s.paid == true,
                    }
                end
            end
            self.gdkpSales = clean
        end
        if type(saved.payouts) == "table" then
            self.gdkpPayouts = saved.payouts
        end
        if type(saved.members) == "number" and saved.members >= 1 and saved.members <= ns.Domain.GdkpModel.MAX_MEMBERS then
            self.gdkpMembers = math_floor(saved.members)
        end
        if type(saved.cutPct) == "number" and saved.cutPct >= 0 and saved.cutPct <= ns.Domain.GdkpModel.MAX_CUT_PCT then
            self.gdkpCutPct = math_floor(saved.cutPct)
        end
    end
    local arch = ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("lootArchive")
    if type(arch) == "table" then self.lootArchive = arch end
end

function UtilitiesPage:SaveGdkp(candidateSales, candidateMembers, candidateCutPct, candidatePayouts)
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        return ns.Api.ProfileStore:SetState("gdkpLedger", {
            sales = candidateSales or self.gdkpSales,
            payouts = candidatePayouts or self.gdkpPayouts,
            members = candidateMembers or self.gdkpMembers,
            cutPct = (candidateCutPct ~= nil) and candidateCutPct or self.gdkpCutPct,
        }) == true
    end
    return false
end

-- H2: Auto-match completed trades to GDKP buyer payments & raid member payouts
function UtilitiesPage:OnCompletedTradeForGdkp(partner, receivedCopper, givenCopper)
    if type(partner) ~= "string" or partner == "" then return false end
    local changed = false
    if type(receivedCopper) == "number" and receivedCopper > 0 then
        local cnt, copper = ns.Domain.GdkpModel.MatchBuyerTradePayment(self.gdkpSales, partner, receivedCopper)
        if cnt > 0 then
            changed = true
            ns.Api.SafeAPI.Print("[골팟 자동정산] " .. partner .. " 입금 확인 (" .. tostring(cnt) .. "건 · " .. ns.Domain.LedgerModel.FormatCopper(copper) .. ")")
            W.Toast("골팟 입금 자동 확인", partner .. " · " .. ns.Domain.LedgerModel.FormatCopper(copper), "SUCCESS", 4.0)
        end
    end
    if type(givenCopper) == "number" and givenCopper > 0 then
        local split = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
        local perMem = split and split.perMember or 0
        if perMem > 0 and ns.Domain.GdkpModel.MarkMemberPayout(self.gdkpPayouts, partner, givenCopper, perMem) then
            changed = true
            ns.Api.SafeAPI.Print("[골팟 분배 체크] " .. partner .. " 분배금 지급 완료 (" .. ns.Domain.LedgerModel.FormatCopper(givenCopper) .. ")")
        end
    end
    if changed then
        self:SaveGdkp()
        if self.host and self.host:IsShown() and self.activeSub == "gdkp" then
            self:Render(self.lastQuery)
        end
    end
    return changed
end

function UtilitiesPage:ArchiveCurrentGdkpRun(label)
    if #self.gdkpSales == 0 then return false, "EMPTY" end
    local split = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
    local rec = {
        label = (type(label) == "string" and label ~= "") and label or (ns.Api.GameAdapters.GetPlayerZoneText() ~= "" and ns.Api.GameAdapters.GetPlayerZoneText() or "골드팟 기록"),
        archivedAt = ns.Api.GameAdapters.GetEpochTimestamp(),
        totalPot = split and split.totalPot or 0,
        perMember = split and split.perMember or 0,
        memberCount = self.gdkpMembers,
        saleCount = #self.gdkpSales,
    }
    table.insert(self.lootArchive, 1, rec)
    if #self.lootArchive > 30 then table.remove(self.lootArchive) end
    if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
        ns.Api.ProfileStore:SetState("lootArchive", self.lootArchive)
    end
    ns.Api.SafeAPI.Print("골팟 전리품 장부 아카이브 저장: " .. rec.label .. " (" .. ns.Domain.LedgerModel.FormatCopper(rec.totalPot) .. ")")
    return true, rec
end

function UtilitiesPage:OnIncomingChatBid(cleanMsg, cleanSender, eventName, guid)
    if ns.Api.SafeAPI.IsSecret(cleanMsg) or ns.Api.SafeAPI.IsSecret(cleanSender) then
        return false, "SECRET"
    end
    if not (self.activeAuction and self.activeAuction.status == "OPEN") then
        return false
    end
    if eventName == "CHAT_MSG_WHISPER" then
        if not ns.Api.GameAdapters.IsSenderInGroupSafe(cleanSender, guid) then
            return false, "OUTSIDER_WHISPER"
        end
    end
    local copper = ns.Domain.GdkpModel.ParseChatBidCopper(cleanMsg)
    if not copper then
        return false
    end
    local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
    local ok, st = ns.Domain.GdkpModel.SubmitBid(self.activeAuction, cleanSender, copper, now)
    if ok then
        ns.Api.SafeAPI.Print(
            "[골팟 최고가] " .. tostring(self.activeAuction.item) .. " - "
            .. cleanSender .. " " .. ns.Domain.LedgerModel.FormatCopper(copper)
        )
        if self.host and self.host:IsShown() and self.activeSub == "gdkp" then
            self:Render(self.lastQuery)
        end
    end
    return ok, st
end

function UtilitiesPage:RecordCurrentCharacter()
    if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
        return false
    end
    local name = ns.Api.GameAdapters.GetPlayerName()
    if not name then
        return false
    end
    local store = ns.Api.ProfileStore:GetState("altLedger")
    if type(store) ~= "table" then
        store = {}
    end
    local hasSyndicator = ns.Api.SafeAPI.IsAddOnLoadedByName("Syndicator") or ns.Api.SafeAPI.IsAddOnLoadedByName("Baganator")
    local xpSnap = type(ns.Api.GameAdapters.GetPlayerXPSnapshot) == "function" and ns.Api.GameAdapters.GetPlayerXPSnapshot() or nil
    local isResting = type(ns.Api.GameAdapters.IsPlayerResting) == "function" and ns.Api.GameAdapters.IsPlayerResting() or nil
    local hasMail = type(ns.Api.GameAdapters.HasNewMailSafe) == "function" and ns.Api.GameAdapters.HasNewMailSafe() or nil
    local itemCounts = (not hasSyndicator and type(ns.Api.GameAdapters.GetBagItemCountsSnapshot) == "function")
        and ns.Api.GameAdapters.GetBagItemCountsSnapshot(200) or nil
    local snap = {
        name = name,
        realm = ns.Api.SafeAPI.GetCanonicalRealm(),
        class = ns.Api.GameAdapters.GetPlayerClass(),
        level = ns.Api.GameAdapters.GetPlayerLevel(),
        gold = ns.Api.SafeAPI.GetPlayerMoney(),
        zone = ns.Api.GameAdapters.GetPlayerZoneText(),
        updatedAt = ns.Api.GameAdapters.GetEpochTimestamp(),
        bagFree = (not hasSyndicator) and ns.Api.SafeAPI.GetBagFreeSlots() or nil,
        restedPct = (type(xpSnap) == "table") and xpSnap.restedPct or nil,
        isResting = isResting,
        hasNewMail = hasMail,
        itemCounts = itemCounts,
    }
    ns.Domain.AltInventoryModel.RecordSnapshot(store, snap)
    return ns.Api.ProfileStore:SetState("altLedger", store)
end

function UtilitiesPage:AddGdkpSaleDirect(item, buyer, goldInt)
    local cleanItem = string.match(tostring(item or ""), "^%s*(.-)%s*$") or ""
    local cleanBuyer = string.match(tostring(buyer or ""), "^%s*(.-)%s*$") or ""
    local g = tonumber(goldInt)
    if cleanItem == "" then
        ns.Api.SafeAPI.Print("아이템명을 입력하세요.")
        return false, "INVALID_ITEM"
    end
    if cleanBuyer == "" or string.find(cleanBuyer, "%s") then
        ns.Api.SafeAPI.Print("낙찰자 이름은 공백 없는 캐릭터명으로 입력하세요.")
        return false, "INVALID_BUYER"
    end
    if not (g and g > 0 and g == math_floor(g)) then
        ns.Api.SafeAPI.Print("골드는 양의 정수로 입력하세요.")
        return false, "INVALID_GOLD"
    end
    local candidate = {}
    for i = 1, #self.gdkpSales do candidate[i] = self.gdkpSales[i] end
    local ok, st = ns.Domain.GdkpModel.AddSale(candidate, cleanItem, cleanBuyer, g * 10000)
    if not ok then
        ns.Api.SafeAPI.Print("골팟 등록 실패: " .. tostring(st))
        return false, st
    end
    if not self:SaveGdkp(candidate) then
        ns.Api.SafeAPI.Print("골팟 등록 실패: 프로필이 읽기 전용입니다.")
        return false, "READ_ONLY"
    end
    self.gdkpSales = candidate
    ns.Api.SafeAPI.Print("골팟 등록: " .. cleanItem .. " (" .. cleanBuyer .. ", " .. tostring(g) .. "g)")
    self:Render(self.lastQuery)
    return true, st
end

function UtilitiesPage:StartGdkpAuctionDirect(item, startGold, incGold, durationSec)
    if self.activeAuction and self.activeAuction.status == "OPEN" then
        ns.Api.SafeAPI.Print("진행 중인 경매(" .. tostring(self.activeAuction.item) .. ")를 먼저 낙찰 마감하거나 유찰하세요.")
        return false, "AUCTION_OPEN"
    end
    local cleanItem = string.match(tostring(item or ""), "^%s*(.-)%s*$") or ""
    local sGold = tonumber(startGold)
    if cleanItem == "" or not (sGold and sGold > 0 and sGold == math_floor(sGold)) then
        ns.Api.SafeAPI.Print("아이템명과 시작가(양의 정수 골드)를 입력하세요.")
        return false, "INVALID_ARGS"
    end
    local now = ns.Api.GameAdapters.GetMonotonicTime()
    if type(now) ~= "number" then
        ns.Api.SafeAPI.Print("경매 시작 실패: 클라이언트 타이머를 읽을 수 없습니다.")
        return false, "CLOCK_UNAVAILABLE"
    end
    local iGold = tonumber(incGold) or 10
    local dur = tonumber(durationSec) or 20
    local auc, st = ns.Domain.GdkpModel.StartAuction(cleanItem, sGold, iGold, dur, now)
    if auc then
        self.activeAuction = auc
        local ch = ns.Api.GameAdapters.IsInRaidSafe() and "RAID" or (ns.Api.GameAdapters.IsInGroupSafe() and "PARTY" or nil)
        local msg = "[골팟 경매 시작] " .. cleanItem .. " · 시작가 " .. tostring(sGold) .. "g (최소 단위 " .. tostring(iGold) .. "g · " .. tostring(dur) .. "초)"
        if ch then ns.Api.GameAdapters.SendChatSafe(msg, ch) end
        ns.Api.SafeAPI.Print(msg)
        self:Render(self.lastQuery)
        return true, st
    end
    ns.Api.SafeAPI.Print("경매 시작 실패(" .. tostring(st) .. ")")
    return false, st
end

function UtilitiesPage:HandleGdkpCommand(raw)
    local sub, rest = string.match(tostring(raw or ""), "^(%S+)%s*(.*)$")
    sub = sub and string.lower(sub) or ""
    if sub == "start" then
        local trimmed = string.match(rest or "", "^%s*(.-)%s*$") or ""
        local item, startStr, incStr, durStr = string.match(trimmed, "^(.-)%s+(%d+)%s+(%d+)%s+(%d+)$")
        if not item then
            item, startStr, incStr = string.match(trimmed, "^(.-)%s+(%d+)%s+(%d+)$")
        end
        if not item then
            item, startStr = string.match(trimmed, "^(.-)%s+(%d+)$")
        end
        local ok = self:StartGdkpAuctionDirect(item, startStr, incStr, durStr)
        return ok
    elseif sub == "close" then
        if not self.activeAuction then
            ns.Api.SafeAPI.Print("진행 중인 경매가 없습니다.")
            return false
        end
        if not (ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite()) then
            ns.Api.SafeAPI.Print("골팟 낙찰 저장 실패: 프로필이 읽기 전용입니다. 공지를 취소했습니다.")
            return false
        end
        local auc = self.activeAuction
        local candidate = {}
        for i = 1, #self.gdkpSales do candidate[i] = self.gdkpSales[i] end
        local ok, st = ns.Domain.GdkpModel.CloseAuction(auc, candidate)
        if st ~= "SOLD" and st ~= "UNSOLD" then
            ns.Api.SafeAPI.Print("경매 마감 불가 상태: " .. tostring(st))
            return false
        end
        if st == "SOLD" then
            if not self:SaveGdkp(candidate) then
                ns.Api.SafeAPI.Print("골팟 낙찰 저장 실패: 공지를 취소했습니다.")
                return false
            end
            self.gdkpSales = candidate
        end
        self.activeAuction = nil
        local ch = ns.Api.GameAdapters.IsInRaidSafe() and "RAID" or (ns.Api.GameAdapters.IsInGroupSafe() and "PARTY" or nil)
        local msg = (st == "SOLD")
            and ("[골팟 낙찰] " .. auc.item .. " → " .. tostring(auc.highBidder) .. " (" .. ns.Domain.LedgerModel.FormatCopper(auc.highBidCopper) .. ")")
            or ("[골팟 유찰] " .. auc.item)
        if ch then ns.Api.GameAdapters.SendChatSafe(msg, ch) end
        ns.Api.SafeAPI.Print(msg)
        self:Render(self.lastQuery)
        return ok
    elseif sub == "cancel" then
        if not self.activeAuction then return false end
        local itemName = tostring(self.activeAuction.item or "")
        self.activeAuction = nil
        ns.Api.SafeAPI.Print("[골팟 유찰 취소] " .. itemName)
        self:Render(self.lastQuery)
        return true
    elseif sub == "announce" then
        local split = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
        if split then
            local msg = "[골팟 정산] 총액 " .. ns.Domain.LedgerModel.FormatCopper(split.totalPot)
                .. " · " .. tostring(split.memberCount) .. "명 1인당 " .. ns.Domain.LedgerModel.FormatCopper(split.perMember)
                .. " (진행 " .. tostring(split.organizerCutPct) .. "%, 잔여 " .. ns.Domain.LedgerModel.FormatCopper(split.remainder) .. ")"
            local ch = ns.Api.GameAdapters.IsInRaidSafe() and "RAID" or (ns.Api.GameAdapters.IsInGroupSafe() and "PARTY" or nil)
            if ch then ns.Api.GameAdapters.SendChatSafe(msg, ch) end
            ns.Api.SafeAPI.Print(msg)
            return true
        end
        return false
    elseif sub == "add" then
        local item, buyer, goldStr = string.match(rest or "", "^(.-)%s+(%S+)%s+(%d+)$")
        if item and buyer and goldStr then
            local ok = self:AddGdkpSaleDirect(item, buyer, tonumber(goldStr))
            return ok
        end
        ns.Api.SafeAPI.Print("사용법: /fs gdkp add <아이템명> <낙찰자> <골드정수>")
        return false
    elseif sub == "members" then
        local n = tonumber(rest)
        if n and n == math_floor(n) and n >= 1 and n <= ns.Domain.GdkpModel.MAX_MEMBERS then
            if not self:SaveGdkp(self.gdkpSales, n, self.gdkpCutPct) then
                ns.Api.SafeAPI.Print("분배 인원 저장 실패: 프로필이 읽기 전용입니다.")
                return false
            end
            self.gdkpMembers = n
            ns.Api.SafeAPI.Print("골팟 분배 인원: " .. tostring(self.gdkpMembers) .. "명")
            self:Render(self.lastQuery)
            return true
        end
        ns.Api.SafeAPI.Print("분배 인원은 1~40 사이 정수여야 합니다.")
        return false
    elseif sub == "cut" then
        local p = tonumber(rest)
        if p and p == math_floor(p) and p >= 0 and p <= ns.Domain.GdkpModel.MAX_CUT_PCT then
            if not self:SaveGdkp(self.gdkpSales, self.gdkpMembers, p) then
                ns.Api.SafeAPI.Print("진행 몫 저장 실패: 프로필이 읽기 전용입니다.")
                return false
            end
            self.gdkpCutPct = p
            ns.Api.SafeAPI.Print("골팟 공대장/진행 몫: " .. tostring(self.gdkpCutPct) .. "%")
            self:Render(self.lastQuery)
            return true
        end
        ns.Api.SafeAPI.Print("진행 몫은 0~50% 정수여야 합니다.")
        return false
    elseif sub == "archive" then
        local ok = self:ArchiveCurrentGdkpRun(rest)
        if not ok then
            ns.Api.SafeAPI.Print("보관할 골팟 판매 내역이 없습니다.")
        else
            self:Render(self.lastQuery)
        end
        return ok
    elseif sub == "reset" then
        if not self:SaveGdkp({}, self.gdkpMembers, self.gdkpCutPct, {}) then
            ns.Api.SafeAPI.Print("골팟 장부 초기화 실패: 프로필이 읽기 전용입니다.")
            return false
        end
        self.gdkpSales = {}
        self.gdkpPayouts = {}
        self.activeAuction = nil
        ns.Api.SafeAPI.Print("골팟 장부를 초기화했습니다.")
        self:Render(self.lastQuery)
        return true
    end
    local split, st = ns.Domain.GdkpModel.ComputeSplit(self.gdkpSales, self.gdkpMembers, self.gdkpCutPct)
    if split then
        ns.Api.SafeAPI.Print(
            "골팟 합계 " .. ns.Domain.LedgerModel.FormatCopper(split.totalPot)
            .. " · " .. tostring(split.memberCount) .. "명 1인당 "
            .. ns.Domain.LedgerModel.FormatCopper(split.perMember)
            .. " (잔여 " .. ns.Domain.LedgerModel.FormatCopper(split.remainder) .. ")"
        )
    else
        ns.Api.SafeAPI.Print("골팟 계산 불가: " .. tostring(st))
    end
    return split ~= nil
end
