-- Test 51: ForeverSuite v6.9.6 Dual-Audit Wave 1 + Wave 2 Regression Suite
-- Covers: FishingCastButton UIParent anchoring (C-01), /fs hud off->on restoration for QuestTracker & NavigationHud
--         + secure dock hiding (GPT-LUA-01/04), HudLayout:ApplyAll() & combat deferral (FS-P1-01/05),
--         QuestItemDock:SetScale() (FS-P1-05), NavigationHud idle OnUpdate stop & nil facing (C-07),
--         MailboxModel sender/subject TOCTOU guard (FS-P1-03), AltCooldownModel 32-bit GetTime wraparound (FS-P1-04),
--         ProfessionPage bags/bank separation (FS-P1-08), Gdkp reset & cross-realm guard (C-06 / GPT-LUA-03),
--         TooltipEnhanceModule terminal NOT_INSTALLED cache & OK tone (FS-P2-04 / FS-P3-03),
--         ChatArchive/ChatFilter |cn & |T strip (FS-P2-08), ObjectiveTrackerAdapter Hide->Coexist Show() (GPT-LUA-05),
--         Director:GetCurrentAlpha() (GPT-LUA-17), EventBus failed RegisterEvent (C-08), GlobalSearchModel class_quests (FS-P3-02).
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. C-01 / GPT-LUA-02: FishingCastButton strictly anchors to _G.UIParent
------------------------------------------------------------------------
do
    local fch = ns.Features.FishingCardHud
    local fcb = ns.Secure.FishingCastButton
    fch:Init()
    fch:Open()
    fcb:SyncDock(fch.card, true, 12345)
    local _, relCast = fcb.dockCastBtn:GetPoint(1)
    assertEq(relCast, _G.UIParent, "FishingCastButton.dockCastBtn MUST anchor strictly to _G.UIParent (Zero-Taint)")
    if fcb.dockLureBtn then
        local _, relLure = fcb.dockLureBtn:GetPoint(1)
        assertEq(relLure, _G.UIParent, "FishingCastButton.dockLureBtn MUST anchor strictly to _G.UIParent (Zero-Taint)")
    end
    fch:Close()
end

------------------------------------------------------------------------
-- 2. GPT-LUA-01 / GPT-LUA-04 / FS-P1-05: /fs hud off->on restores QuestTracker, NavigationHud & hides secure docks
------------------------------------------------------------------------
do
    local HL = ns.UI.HudLayout
    local qt = ns.Features.QuestTrackerView
    local qd = ns.Secure.QuestItemDock
    local nav = ns.Features.NavigationHud
    local fch = ns.Features.FishingCardHud
    local fcb = ns.Secure.FishingCastButton

    -- Activate FishingCard + QuestTracker + QuestItemDock + NavigationHud
    fch:Open()
    fcb:SyncDock(fch.card, true, nil)
    qt:Render()
    qd:ApplySlots({ { questID = 201, itemLink = "item:1111", itemIcon = 134400 } })
    nav:SetTarget({ mapID = 1429, x = 0.55, y = 0.55, title = "테스트 목적지" })
    nav:Refresh()
    assertEq(qt.container:IsShown(), true, "QuestTracker visible before /fs hud off")
    assertEq(qd.buttons[1]:IsShown(), true, "QuestItemDock button visible before /fs hud off")
    assertEq(fcb.dockCastBtn:IsShown(), true, "FishingCastButton visible before /fs hud off")
    assertEq(nav.card:IsShown(), true, "NavigationHud visible before /fs hud off")

    -- /fs hud off must hide ALL HUDs including secure docks
    _G.SlashCmdList["FOREVERSUITE"]("hud off")
    assertEq(qt.container:IsShown(), false, "QuestTracker hidden on /fs hud off")
    assertEq(qd.buttons[1]:IsShown(), false, "QuestItemDock button hidden on /fs hud off")
    assertEq(fcb.dockCastBtn:IsShown(), false, "FishingCastButton hidden on /fs hud off")
    assertEq(nav.card:IsShown(), false, "NavigationHud hidden on /fs hud off")

    -- /fs hud on must restore QuestTracker and active NavigationHud!
    _G.SlashCmdList["FOREVERSUITE"]("hud on")
    assertEq(qt.container:IsShown(), true, "QuestTracker restored on /fs hud on")
    assertEq(nav.card:IsShown(), true, "Active NavigationHud restored on /fs hud on")

    -- HudLayout:ApplyAll() exists and QuestItemDock:SetScale() works OOC
    assert(type(HL.ApplyAll) == "function", "HudLayout:ApplyAll() must exist")
    assertEq(HL:ApplyAll(), true, "HudLayout:ApplyAll() succeeds OOC")
    assertEq(qd:SetScale(1.2), true, "QuestItemDock:SetScale() succeeds OOC")
    assertEq(qd.scale, 1.2, "QuestItemDock records effective scale")
    qd:SetScale(1.0)
    qd:ApplySlots({})
    nav:Clear()
    fch:Close()
end

------------------------------------------------------------------------
-- 3. FS-P1-01: HudLayout:ApplySavedAnchor defers protected/non-combat frames in combat
------------------------------------------------------------------------
do
    local HL = ns.UI.HudLayout
    _G.__FS_MOCK.inCombat = true
    local applied = HL:ApplySavedAnchor("statusPill")
    assertEq(applied, false, "HudLayout:ApplySavedAnchor defers non-combat HUD during combat")
    _G.__FS_MOCK.inCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
end

------------------------------------------------------------------------
-- 4. C-07 / GPT-LUA-07: NavigationHud stops idle smooth OnUpdate & handles nil facing
------------------------------------------------------------------------
do
    local nav = ns.Features.NavigationHud
    nav:Init()
    nav:SetTarget({ mapID = 1429, x = 0.60, y = 0.60, title = "방위 테스트" })
    nav:Refresh()
    -- Simulate nil facing (secret/unavailable) -> stops smooth updater, hides 3D arrow, shows neutral dot
    local savedFacing = ns.Api.GameAdapters.GetPlayerFacing
    ns.Api.GameAdapters.GetPlayerFacing = function() return nil end
    nav:Refresh()
    assertEq(nav._smoothActive, false, "NavigationHud stops smooth updater when facing is unavailable")
    assertEq(nav.card:GetScript("OnUpdate"), nil, "NavigationHud clears OnUpdate script when stopped")
    assertEq(nav.rounded3D:IsShown(), false, "NavigationHud hides 3D arrow when facing is nil")
    assertEq(nav.arrowLbl:IsShown(), true, "NavigationHud displays neutral dot label when facing is nil")
    ns.Api.GameAdapters.GetPlayerFacing = savedFacing
    nav:Clear()
end

------------------------------------------------------------------------
-- 5. FS-P1-03: MailboxModel preserves sender & subject for TOCTOU guard
------------------------------------------------------------------------
do
    local MM = ns.Domain.MailboxModel
    local summary = MM.SummarizeInbox({
        { index = 1, sender = "보낸이A", subject = "경매 정산", money = 5000, cod = 0, hasItem = 0 },
        { index = 2, sender = "사기꾼", subject = "대금청구", money = 0, cod = 999999, hasItem = 1 },
    })
    assertEq(summary.lootableCount, 1, "SummarizeInbox skips COD mail")
    assertEq(summary.lootableIndices[1].sender, "보낸이A", "SummarizeInbox preserves sender for TOCTOU check")
    assertEq(summary.lootableIndices[1].subject, "경매 정산", "SummarizeInbox preserves subject for TOCTOU check")
end

------------------------------------------------------------------------
-- 6. FS-P1-04 & FS-P1-08: 32-bit GetTime wraparound + ProfessionPage bags/bank separation
------------------------------------------------------------------------
do
    local ACM = ns.Domain.AltCooldownModel
    -- Simulate GetTime() wraparound: cooldown started at 4294960.0s (7s before 4294967.296 wrap), now mono=100.0s, dur=172800 (48h)
    local rem = ACM.ComputeRemainingFromCooldown(4294960.0, 172800, 100.0, 172800)
    assert(type(rem) == "number" and rem > 172650 and rem <= 172800,
        "ComputeRemainingFromCooldown handles 32-bit GetTime wraparound accurately (got=" .. tostring(rem) .. ")")
    -- RecordRemaining clamps impossible overflow values to spec.durationSec
    local store = {}
    local ok, readyAt = ACM.RecordRemaining(store, "Tester-Realm", "transmute", 9999999, 1000000)
    assertEq(ok, true, "RecordRemaining succeeds with clamped remaining")
    assertEq(readyAt, 1000000 + ACM.RECIPES.transmute.durationSec, "RecordRemaining clamps rem to recipe durationSec")

    -- ProfessionPage bags/bank separation: consumed bag items drop cleanly while preserving bank items!
    local PP = ns.Features.ProfessionPage
    local savedBagsFn = ns.Api.GameAdapters.ScanBagsAndBankCounts
    local savedBankFn = ns.Api.GameAdapters.ScanBankOnlyCounts
    local savedPlayerFn = ns.Api.GameAdapters.GetPlayerName
    ns.Api.GameAdapters.GetPlayerName = function() return "BankTester" end
    ns.Api.GameAdapters.ScanBagsAndBankCounts = function() return { [7077] = 5 } end
    ns.Api.GameAdapters.ScanBankOnlyCounts = function() return { [7077] = 10, [13468] = 3 } end
    assertEq(PP:RecordBagBankMaterials(true), true, "RecordBagBankMaterials(true) stores bags and bank separately")
    local tot1 = PP:GetOwnedCountSummary(7077)
    assertEq(tot1, 15, "Owned count sums bags(5) + bank(10) = 15")
    -- Now bag item 7077 is consumed (0 in bags), bank still closed (includeBank=false)
    ns.Api.GameAdapters.ScanBagsAndBankCounts = function() return {} end
    assertEq(PP:RecordBagBankMaterials(false), true, "RecordBagBankMaterials(false) updates bags without wiping bank")
    local tot2 = PP:GetOwnedCountSummary(7077)
    local totHerb = PP:GetOwnedCountSummary(13468)
    assertEq(tot2, 10, "Consumed bag item drops from 15 to bank-only 10")
    assertEq(totHerb, 3, "Bank-only item preserved when bags rescanned")
    ns.Api.GameAdapters.ScanBagsAndBankCounts = savedBagsFn
    ns.Api.GameAdapters.ScanBankOnlyCounts = savedBankFn
    ns.Api.GameAdapters.GetPlayerName = savedPlayerFn
end

------------------------------------------------------------------------
-- 7. C-06 / GPT-LUA-03 / FS-P2-07: GDKP cross-realm guard + /fs gdkp reset clears payouts
------------------------------------------------------------------------
do
    local GM = ns.Domain.GdkpModel
    local sales = {}
    GM.AddSale(sales, "불사조의 발톱", "전사-로크홀라", 100000)
    local cntWrong = GM.MatchBuyerTradePayment(sales, "전사-얼음피", 100000)
    assertEq(cntWrong, 0, "Cross-realm trade partner with same base name MUST NOT settle wrong realm buyer")
    local cntRight = GM.MatchBuyerTradePayment(sales, "전사-로크홀라", 100000)
    assertEq(cntRight, 1, "Exact realm match settles GDKP sale")

    local UP = ns.Features.UtilitiesPage
    UP.gdkpPayouts = { ["힐러"] = { paid = true, copper = 50000 } }
    UP:SaveGdkp(UP.gdkpSales, UP.gdkpMembers, UP.gdkpCutPct, UP.gdkpPayouts)
    assertEq(UP:HandleGdkpCommand("reset"), true, "/fs gdkp reset succeeds")
    assertEq(next(UP.gdkpPayouts), nil, "/fs gdkp reset clears in-memory gdkpPayouts")
    local saved = ns.Api.ProfileStore:GetState("gdkpLedger")
    assertEq(next(saved.payouts or {}), nil, "/fs gdkp reset persists empty payouts table")
end

------------------------------------------------------------------------
-- 8. FS-P2-04 / FS-P2-08 / GPT-LUA-05 / GPT-LUA-17 / C-08 / FS-P3-02
------------------------------------------------------------------------
do
    -- ChatArchiveModel & ChatFilterModel strip 1.60.1 |cn named colors and |T textures
    local CAM = ns.Domain.ChatArchiveModel
    local CFM = ns.Domain.ChatFilterModel
    local arc = CAM.NewArchive()
    assertEq(CAM.AppendChannelLog(arc, "SAY", {
        sender = "|cnCLASS_COLOR:테스터|r",
        text = "|TInterface\\Icons\\INV_Misc_Coin_01:14|t |cnITEM_EPIC_COLOR:축복받은 검|r 판매",
        timestamp = 1700000000,
    }), true, "AppendChannelLog stores sanitized text")
    local rec = arc.channels.SAY[1]
    assertEq(rec.sender, "테스터", "ChatArchiveModel strips |cn named colors from sender")
    assertEq(rec.text, " 축복받은 검 판매", "ChatArchiveModel strips |T textures and |cn named colors from text")
    local norm = CFM.NormalizeForDedup("|cnGOLD:골드|r |Ttex:0|t 판매")
    assertEq(norm, "골드판매", "ChatFilterModel.NormalizeForDedup strips |cn and |T escapes")

    -- ObjectiveTrackerAdapter: Hide -> Coexist restores Show()
    local OTA = ns.Blizzard.ObjectiveTrackerAdapter
    local mockTracker = CreateFrame("Frame", "ObjectiveTrackerFrame", _G.UIParent)
    mockTracker:Show()
    OTA:ApplyMode("hide")
    assertEq(mockTracker:IsShown(), false, "ObjectiveTrackerAdapter hide mode hides tracker")
    OTA:ApplyMode("coexist")
    assertEq(mockTracker:IsShown(), true, "ObjectiveTrackerAdapter hide->coexist restores Show()")
    assertEq(mockTracker:GetAlpha(), 1.0, "ObjectiveTrackerAdapter hide->coexist restores alpha=1.0")

    -- Director:GetCurrentAlpha returns active target alpha
    local Dir = ns.UI.Director
    assert(type(Dir.GetCurrentAlpha) == "function", "Director:GetCurrentAlpha must exist")
    Dir:ApplySignals({ inCombat = false, isDialogueShown = false, hasFishingPole = true }, true)
    local fishAlpha = Dir:GetCurrentAlpha("questTracker")
    assertEq(fishAlpha, 0.95, "Director:GetCurrentAlpha reflects bright FISHING opacity (0.95)")
    Dir:ApplySignals({ inCombat = false, isDialogueShown = false, hasFishingPole = false }, true)

    -- EventBus:OnEvent returns false and does not leak handler when RegisterEvent fails
    local EB = ns.Api.EventBus
    local origReg = EB.frame.RegisterEvent
    EB.frame.RegisterEvent = function() error("unknown event") end
    local regOk = EB:OnEvent("test:badEvent", "NON_EXISTENT_EVENT_XYZ", function() end)
    EB.frame.RegisterEvent = origReg
    assertEq(regOk, false, "EventBus:OnEvent returns false when RegisterEvent fails")
    assertEq(EB.wowHandlers["NON_EXISTENT_EVENT_XYZ"], nil, "EventBus does not store handler for failed event")

    -- GlobalSearchModel maps class_quests to questguide + subTab="class"
    local GSM = ns.Domain.GlobalSearchModel
    local res = GSM.Search("성기사", {}, {
        class_quests = {
            title = "직업 퀘스트",
            entries = { { title = "성기사 군마", zone = "스톰윈드" } },
        },
    })
    assertEq(#res.codex, 1, "GlobalSearchModel indexes class_quests pack")
    assertEq(res.codex[1].pageId, "questguide", "class_quests routes to questguide page")
    assertEq(res.codex[1].subTab, "class", "class_quests sets subTab='class'")

    -- TooltipEnhanceModule caches terminal NOT_INSTALLED pack load results instead of thrashing
    local TEM = ns.Features.TooltipEnhanceModule
    local savedLoad = ns.Api.SafeAPI.LoadDataPack
    local calls = 0
    ns.Api.SafeAPI.LoadDataPack = function()
        calls = calls + 1
        return false, "NOT_INSTALLED"
    end
    TEM.triedPacksLoad = false
    TEM._loadedPackAddons = {}
    TEM._warmingInFlight = false
    TEM:EnsureIndexes()
    local afterFirst = calls
    TEM:EnsureIndexes()
    assertEq(calls, afterFirst, "TooltipEnhanceModule caches terminal NOT_INSTALLED pack loads")
    ns.Api.SafeAPI.LoadDataPack = savedLoad
end

print("Test 51 PASS: v6.9.6 Dual-Audit Wave 1+2 regression checks verified.")
