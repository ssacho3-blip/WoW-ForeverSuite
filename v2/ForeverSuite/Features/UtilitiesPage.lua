-- Module: Features/UtilitiesPage.lua
-- Responsibility: ForeverSuite v3.0 Zero-Slash Utilities Suite (Chat/URL + CopyPasteModal, Alt Ledger w/ Class Icons,
--                 Full GUI GDKP Auction & Split Calculator, Extended Stats/Skills, Trade/Farm GPH, and /way Bookmarks).
--                 All 6 sub-tabs feature W.ScrollBar + mousewheel (zero 12-row truncation!).
-- Layer: Features (uses UI/Widgets + CompositeWidgets only; zero raw CreateFrame).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local tonumber = tonumber
local type = type
local math_max = math.max
local math_min = math.min
local math_floor = math.floor

local VISIBLE_ROWS = 10

local UtilitiesPage = {
    id = "utilities",
    label = "유틸 · 골드팟",
    group = "life",
    host = nil,
    activeSub = "gdkp",
    subBar = nil,
    rowPool = {},
    scrollBar = nil,
    scrollOffset = 0,
    emptyState = nil,
    summaryLbl = nil,
    subPanels = {},
    gdkpSales = {},
    gdkpPayouts = {},
    gdkpMembers = 10,
    gdkpCutPct = 0,
    activeAuction = nil,
    lootArchive = {},
    bookmarks = {},
    lastQuery = "",
}
ns.Features.UtilitiesPage = UtilitiesPage

function UtilitiesPage:Build(parent)
    self.host = parent
    if type(parent.EnableMouseWheel) == "function" then
        parent:EnableMouseWheel(true)
        parent:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            UtilitiesPage.scrollOffset = UtilitiesPage.scrollOffset + (delta > 0 and -2 or 2)
            UtilitiesPage:Render(UtilitiesPage.lastQuery)
        end)
    end

    local hdr = W.SectionHeader(parent, "유틸리티 · 골드팟(GDKP) · 북마크 · 부캐 · 거래 (Zero-Slash GUI)")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    local bar = W.FlowPillGroup(parent, {
        { value = "gdkp",      label = "골드팟 경매", width = 88 },
        { value = "bookmarks", label = "즐겨찾기",   width = 76 },
        { value = "protect",   label = "보호목록",   width = 76 },
        { value = "chat",      label = "채팅 · URL", width = 84 },
        { value = "alts",      label = "부캐 현황",  width = 78 },
        { value = "trade",     label = "거래 · 파밍", width = 84 },
        { value = "character", label = "스탯 · 스킬", width = 84 },
    }, self.activeSub, 750, function(v)
        UtilitiesPage.activeSub = v
        UtilitiesPage.scrollOffset = 0
        UtilitiesPage:Render(UtilitiesPage.lastQuery)
    end)
    bar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -30)
    self.subBar = bar

    self.subPanels = {}

    -- Sub-panel: GDKP (Zero-Slash member/cut steppers + live auction bar + active auction banner)
    local gdkpPanel = W.Card(parent, 760, 88)
    gdkpPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    gdkpPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)

    local memMinus = W.MiniButton(gdkpPanel, "-", 22, 22, function()
        UtilitiesPage:HandleGdkpCommand("members " .. tostring(math_max(1, UtilitiesPage.gdkpMembers - 1)))
    end, "분배 인원 -1")
    memMinus:SetPoint("TOPLEFT", gdkpPanel, "TOPLEFT", 8, -8)

    local memLbl = W.Label(gdkpPanel, "10명", "mono", T.TEXT.GOLD, { justifyH = "CENTER", wordWrap = false })
    memLbl:SetPoint("LEFT", memMinus, "RIGHT", 6, 0)
    memLbl:SetWidth(42)

    local memPlus = W.MiniButton(gdkpPanel, "+", 22, 22, function()
        UtilitiesPage:HandleGdkpCommand("members " .. tostring(math_min(40, UtilitiesPage.gdkpMembers + 1)))
    end, "분배 인원 +1")
    memPlus:SetPoint("LEFT", memLbl, "RIGHT", 6, 0)

    local syncRaidBtn = W.MiniButton(gdkpPanel, "인원동기화", 72, 22, function()
        local inGroup = ns.Api.GameAdapters.IsInRaidSafe() or ns.Api.GameAdapters.IsInGroupSafe()
        local units = ns.Api.GameAdapters.GetRosterUnitTokens()
        if (not inGroup) or type(units) ~= "table" or #units < 2 then
            ns.Api.SafeAPI.Print("현재 파티/공격대에 소속되어 있지 않아 인원을 변경하지 않았습니다.")
            return
        end
        local cnt = math_max(1, math_min(40, #units))
        UtilitiesPage:HandleGdkpCommand("members " .. tostring(cnt))
    end, "현재 파티/공대 인원 수로 자동 설정")
    syncRaidBtn:SetPoint("LEFT", memPlus, "RIGHT", 6, 0)

    local cutMinus = W.MiniButton(gdkpPanel, "-", 22, 22, function()
        UtilitiesPage:HandleGdkpCommand("cut " .. tostring(math_max(0, UtilitiesPage.gdkpCutPct - 5)))
    end, "진행 몫 -5%")
    cutMinus:SetPoint("LEFT", syncRaidBtn, "RIGHT", 12, 0)

    local cutLbl = W.Label(gdkpPanel, "진행 0%", "mono", T.TEXT.PRIMARY, { justifyH = "CENTER", wordWrap = false })
    cutLbl:SetPoint("LEFT", cutMinus, "RIGHT", 6, 0)
    cutLbl:SetWidth(60)

    local cutPlus = W.MiniButton(gdkpPanel, "+", 22, 22, function()
        UtilitiesPage:HandleGdkpCommand("cut " .. tostring(math_min(50, UtilitiesPage.gdkpCutPct + 5)))
    end, "진행 몫 +5%")
    cutPlus:SetPoint("LEFT", cutLbl, "RIGHT", 6, 0)

    local potLbl = W.Label(gdkpPanel, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    potLbl:SetPoint("LEFT", cutPlus, "RIGHT", 12, 0)

    local resetBtn
    resetBtn = W.MiniButton(gdkpPanel, "초기화", 68, 22, function()
        local now = ns.Api.GameAdapters.GetMonotonicTime()
        if type(now) ~= "number" or now <= 0 then
            UtilitiesPage._resetArmedUntil = nil
            resetBtn:SetLabel("초기화")
            resetBtn:SetActive(false)
            ns.Api.SafeAPI.Print("타이머를 확인할 수 없어 안전을 위해 초기화를 취소했습니다.")
            return
        end
        if UtilitiesPage._resetArmedUntil and now <= UtilitiesPage._resetArmedUntil then
            UtilitiesPage._resetArmedUntil = nil
            resetBtn:SetLabel("초기화")
            resetBtn:SetActive(false)
            UtilitiesPage:HandleGdkpCommand("reset")
            return
        end
        UtilitiesPage._resetArmedUntil = now + 5
        local armedUntil = UtilitiesPage._resetArmedUntil
        resetBtn:SetLabel("재클릭확인")
        resetBtn:SetActive(true)
        ns.Api.SafeAPI.Print("5초 내에 [재클릭확인]을 한 번 더 누르면 골드팟 장부가 초기화됩니다.")
        if ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
            local scheduled = ns.Api.GameAdapters.RunAfter(5.1, function()
                if UtilitiesPage._resetArmedUntil == armedUntil then
                    UtilitiesPage._resetArmedUntil = nil
                    resetBtn:SetLabel("초기화")
                    resetBtn:SetActive(false)
                end
            end)
            if not scheduled then
                UtilitiesPage._resetArmedUntil = nil
                resetBtn:SetLabel("초기화")
                resetBtn:SetActive(false)
            end
        end
    end, "골드팟 장부 초기화 (2회 클릭 확인)")
    resetBtn:SetPoint("TOPRIGHT", gdkpPanel, "TOPRIGHT", -8, -8)

    local annBtn = W.Button(gdkpPanel, "정산 공지", 74, 22, function()
        UtilitiesPage:HandleGdkpCommand("announce")
    end, true)
    annBtn:SetPoint("RIGHT", resetBtn, "LEFT", -6, 0)

    local archBtn = W.MiniButton(gdkpPanel, "장부보관", 62, 22, function()
        UtilitiesPage:HandleGdkpCommand("archive")
    end, "현재 골드팟 정산 내역을 영구 아카이브에 보관")
    archBtn:SetPoint("RIGHT", annBtn, "LEFT", -6, 0)
    potLbl:SetPoint("RIGHT", archBtn, "LEFT", -8, 0)

    local aucBar = W.ActionInputBar(gdkpPanel, {
        { key = "item",  width = 230, placeholder = "아이템명 입력" },
        { key = "gold",  width = 96,  placeholder = "시작가(g)" },
        { key = "buyer", width = 120, placeholder = "낙찰자 (수동등록용)" },
    }, "경매 시작", function(vals)
        local item = string.match(vals.item or "", "^%s*(.-)%s*$") or ""
        local g = tonumber(string.match(vals.gold or "", "^%s*(%d+)%s*$"))
        local buyer = string.match(vals.buyer or "", "^%s*(.-)%s*$") or ""
        if item == "" or not g then
            ns.Api.SafeAPI.Print("아이템명과 골드(정수)를 입력하세요.")
            return false
        end
        if buyer ~= "" then
            return UtilitiesPage:AddGdkpSaleDirect(item, buyer, g)
        end
        return UtilitiesPage:StartGdkpAuctionDirect(item, g)
    end)
    aucBar:SetPoint("TOPLEFT", gdkpPanel, "TOPLEFT", 8, -42)
    aucBar:SetPoint("TOPRIGHT", gdkpPanel, "TOPRIGHT", -8, -42)
    self.gdkpInputBar = aucBar

    -- Active Auction Banner (sibling of gdkpPanel inside parent so it never overflows gdkpPanel bounds)
    local banner = W.Card(parent, 760, 30)
    banner:SetPoint("TOPLEFT", gdkpPanel, "BOTTOMLEFT", 0, -4)
    banner:SetPoint("TOPRIGHT", gdkpPanel, "BOTTOMRIGHT", 0, -4)
    W.SetBorderColor(banner, T.SEMANTIC.WARN)
    local bannerLbl = W.Label(banner, "", "small", T.SEMANTIC.WARN, { justifyH = "LEFT", wordWrap = false })
    bannerLbl:SetPoint("LEFT", banner, "LEFT", 10, 0)
    local cancelAucBtn = W.MiniButton(banner, "× 유찰", 56, 20, function()
        UtilitiesPage:HandleGdkpCommand("cancel")
    end, "경매 취소/유찰")
    cancelAucBtn:SetPoint("RIGHT", banner, "RIGHT", -8, 0)
    local closeAucBtn = W.Button(banner, "V 낙찰 마감", 88, 20, function()
        UtilitiesPage:HandleGdkpCommand("close")
    end, true)
    closeAucBtn:SetPoint("RIGHT", cancelAucBtn, "LEFT", -6, 0)
    bannerLbl:SetPoint("RIGHT", closeAucBtn, "LEFT", -8, 0)
    banner:Hide()

    self.gdkpMeta = { memLbl = memLbl, cutLbl = cutLbl, potLbl = potLbl, banner = banner, bannerLbl = bannerLbl }
    self.subPanels.gdkp = gdkpPanel

    -- Sub-panel: Protect List (Zero-Slash GUI for /fs protect)
    local protPanel = W.Card(parent, 760, 40)
    protPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    protPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local protBar = W.ActionInputBar(protPanel, {
        { key = "item", width = 340, placeholder = "보호할 아이템 ID 또는 아이템 링크 입력 (예: 6948)" },
    }, "보호 등록/해제", function(vals)
        if ns.Features.MerchantModule then
            local ok = ns.Features.MerchantModule:ToggleProtectItem(vals.item or "")
            UtilitiesPage:Render(UtilitiesPage.lastQuery)
            return ok
        end
        return false
    end)
    protBar:SetPoint("LEFT", protPanel, "LEFT", 8, 0)
    protBar:SetPoint("RIGHT", protPanel, "RIGHT", -8, 0)
    self.protectInputBar = protBar
    self.subPanels.protect = protPanel

    -- Sub-panel: Bookmarks (Zero-Slash save current location)
    local bmPanel = W.Card(parent, 760, 40)
    bmPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    bmPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local bmBar = W.ActionInputBar(bmPanel, {
        { key = "label", width = 320, placeholder = "장소 별칭 (비워두면 현재 지역+좌표 자동 입력)" },
    }, "현재 위치 저장", function(vals)
        return UtilitiesPage:QuickSaveCurrentLocation(vals.label)
    end)
    bmBar:SetPoint("LEFT", bmPanel, "LEFT", 8, 0)
    bmBar:SetPoint("RIGHT", bmPanel, "RIGHT", -8, 0)
    self.bookmarkInputBar = bmBar
    self.subPanels.bookmarks = bmPanel

    -- Sub-panel: Chat / URL (Zero-Slash keyword editor)
    local chatPanel = W.Card(parent, 760, 40)
    chatPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    chatPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local kwBar = W.ActionInputBar(chatPanel, {
        { key = "kw", width = 360, placeholder = "알림 키워드 쉼표 구분 (예: 오닉,화심,마부)" },
    }, "키워드 저장", function(vals)
        if ns.Features.ChatToolsModule then
            ns.Features.ChatToolsModule:SetKeywords(vals.kw or "")
            UtilitiesPage:Render(UtilitiesPage.lastQuery)
        end
        return false
    end)
    kwBar:SetPoint("LEFT", chatPanel, "LEFT", 8, 0)
    kwBar:SetPoint("RIGHT", chatPanel, "RIGHT", -8, 0)
    self.keywordInputBar = kwBar
    self.subPanels.chat = chatPanel

    -- Sub-panel: Trade & Farm GPH
    local tradePanel = W.Card(parent, 760, 40)
    tradePanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    tradePanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local trLbl = W.Label(tradePanel, "거래 완료 시 자동 기록 · 파밍 GPH는 접속 이후 골드 변화율로 실시간 계산됩니다.", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    trLbl:SetPoint("LEFT", tradePanel, "LEFT", 12, 0)
    local farmResetBtn = W.Button(tradePanel, "파밍 측정 초기화", 124, 24, function()
        if ns.Features.TradeLogModule then
            ns.Features.TradeLogModule:HandleFarmCommand("reset")
            UtilitiesPage:Render(UtilitiesPage.lastQuery)
        end
    end, true)
    farmResetBtn:SetPoint("RIGHT", tradePanel, "RIGHT", -10, 0)
    trLbl:SetPoint("RIGHT", farmResetBtn, "LEFT", -8, 0)
    self.subPanels.trade = tradePanel

    -- Sub-panel: Alts
    local altPanel = W.Card(parent, 760, 40)
    altPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    altPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local altLbl = W.Label(altPanel, "동일 렐름 내 캐릭터 골드·레벨·위치를 자동 기록합니다 (가방 애드온 공존 시 비간섭).", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    altLbl:SetPoint("LEFT", altPanel, "LEFT", 12, 0)
    local altSyncBtn = W.Button(altPanel, "현재 캐릭터 갱신", 124, 24, function()
        UtilitiesPage:RecordCurrentCharacter()
        UtilitiesPage:Render(UtilitiesPage.lastQuery)
    end)
    altSyncBtn:SetPoint("RIGHT", altPanel, "RIGHT", -10, 0)
    altLbl:SetPoint("RIGHT", altSyncBtn, "LEFT", -8, 0)
    self.subPanels.alts = altPanel

    -- Sub-panel: Character Stats & Trainable Skills
    local charPanel = W.Card(parent, 760, 40)
    charPanel:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    charPanel:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -60)
    local charLbl = W.Label(charPanel, "확장 전투 스탯(전투력·치명타·주문력·방어도·이속) 및 미습득 직업 스킬 안내", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    charLbl:SetPoint("LEFT", charPanel, "LEFT", 12, 0)
    local shareBtn = W.Button(charPanel, "프로필 백업·복원", 124, 24, function()
        ns.UI.CommandHub:OpenProfileShareModal("export")
    end, true)
    shareBtn:SetPoint("RIGHT", charPanel, "RIGHT", -10, 0)
    charLbl:SetPoint("RIGHT", shareBtn, "LEFT", -8, 0)
    self.subPanels.character = charPanel

    self.scrollBar = W.ScrollBar(parent, 320, function(newOff)
        UtilitiesPage.scrollOffset = newOff
        UtilitiesPage:Render(UtilitiesPage.lastQuery)
    end)

    self.emptyState = W.EmptyState(parent, {
        title = "표시할 항목이 없습니다",
        desc = "",
    })

    local sum = W.Label(parent, "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
    sum:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 4)
    sum:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 4)
    self.summaryLbl = sum
end

function UtilitiesPage:OnShow()
    self:Render("")
end

function UtilitiesPage:OnSearch(query)
    self.scrollOffset = 0
    self:Render(query)
end
