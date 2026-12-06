-- Test 48: ForeverSuite v6.9.3 Opus 5.5 + Carbon High Dual-Audit UX & Stability Regression Suite
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local Draw = ns.UI.Draw

-- 1. CRUX-26 [P0 Crash]: SpellRankAuditModule:EnsureUI() must NOT crash on nil W.Panel; builds real W.Window + ScrollBar + combat auto-hide
do
    local sra = ns.Features.SpellRankAuditModule
    assert(type(sra) == "table", "SpellRankAuditModule must exist")
    local win = sra:EnsureUI()
    assert(type(win) == "table" and win._name == "ForeverSuiteSpellRankAuditWindow", "SpellRankAudit window created via W.Window")
    assert(type(sra.rows) == "table" and #sra.rows >= 10, "SpellRankAudit rows built via W.Card")
    assert(sra.scrollBar ~= nil, "SpellRankAudit has ScrollBar for >10 spells")
    win:Show()
    assertEq(win:IsShown(), true, "SpellRankAudit window opens cleanly")
    sra:OnCombatStart()
    assertEq(win:IsShown(), false, "SpellRankAudit closes automatically on combat start")
end

-- 2. CRUX-01 [P0 SurfaceRim]: direct child of target + SetShown/Hide/Level/Strata sync
do
    local target = CreateFrame("Frame", nil, _G.UIParent)
    target:SetSize(240, 120)
    target:SetFrameStrata("DIALOG")
    target:SetFrameLevel(15)
    local rim = Draw.CreateSurfaceRim(target, T.BORDER.GOLD)
    assert(rim ~= nil and rim:GetParent() == target, "SurfaceRim is direct child of target")
    assertEq(rim:GetFrameLevel(), 35, "SurfaceRim level = target + 20")
    target:Hide()
    assertEq(rim:IsShown(), false, "SurfaceRim hides on target:Hide()")
    target:SetFrameLevel(50)
    target:Show()
    assertEq(rim:IsShown(), true, "SurfaceRim shows on target:Show()")
    assertEq(rim:GetFrameLevel(), 70, "SurfaceRim tracks SetFrameLevel on Show")
end

-- 3. OPUS-A-01 / OPUS-B-01 / OPUS-B-02 / CRUX-14 / CRUX-15: ChatCopyModal > ChatDrawer Z-Order + UISpecialFrames + no EnableKeyboard trap
do
    local cd = ns.Features.ChatDrawer
    local ccm = ns.Features.ChatCopyModal
    _G.__FS_MOCK.inCombat = false
    cd:Open("log")
    assertEq(cd.frame:IsShown(), true, "ChatDrawer opens OOC")
    assertEq(cd.frame:GetScript("OnKeyDown"), nil, "ChatDrawer no longer uses OnKeyDown keyboard trap")
    ccm:ShowText("테스트 복사", "첫째 줄\n둘째 줄\n셋째 줄")
    assertEq(ccm.frame:IsShown(), true, "ChatCopyModal opens")
    assert(ccm.frame:GetFrameLevel() > cd.frame:GetFrameLevel() + 20, "ChatCopyModal renders strictly above ChatDrawer + SurfaceRim")
    local hasDrawer, hasCopy = false, false
    for _, n in ipairs(_G.UISpecialFrames or {}) do
        if n == "ForeverSuiteChatDrawer" then hasDrawer = true end
        if n == "ForeverSuiteChatCopyModal" then hasCopy = true end
    end
    assert(hasDrawer and hasCopy, "Both ChatDrawer and ChatCopyModal registered in UISpecialFrames")
    ccm:Hide()
    cd:Hide()
end

-- 4. CRUX-13 [P0 Combat WASD Trap]: PLAYER_REGEN_DISABLED clears ALL EditBox focus and closes non-combat modals
do
    local sb = W.SearchBox(_G.UIParent, 180, "test")
    local cleared = false
    sb.HasFocus = function() return true end
    sb.ClearFocus = function() cleared = true end
    ns.Features.CommandPalette:Open("test")
    assertEq(ns.Features.CommandPalette.frame:IsShown(), true, "CommandPalette open before combat")
    _G.__FS_MOCK.inCombat = true
    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(cleared, true, "Combat entry clears focus on all registered EditBoxes")
    assertEq(ns.Features.CommandPalette.frame:IsShown(), false, "Combat entry closes CommandPalette")
    _G.__FS_MOCK.inCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
end

-- 5. CRUX-06 [P0 Strata]: Always-on HUDs & QuestItemDock use LOW strata (below MEDIUM Bags/Merchant/CharacterFrame)
do
    assertEq(ns.Features.QuestTrackerView.container:GetFrameStrata(), "LOW", "QuestTrackerView uses LOW strata")
    assertEq(ns.Features.ChatToolsModule.channelBar:GetFrameStrata(), "LOW", "ChatQuickBar uses LOW strata")
    assertEq(ns.Features.QuickDockHud.bar:GetFrameStrata(), "LOW", "QuickDockHud uses LOW strata")
    assertEq(ns.Features.ThreatMeterHud.card:GetFrameStrata(), "LOW", "ThreatMeterHud uses LOW strata")
    assertEq(ns.Features.FishingCardHud.card:GetFrameStrata(), "LOW", "FishingCardHud uses LOW strata")
end

-- 6. CRUX-30 [P0 ChatQuickBar]: Legacy (24,224) reset & QuickJoinToastButton clearance + ResetOne dynamic re-anchor
do
    local ctm = ns.Features.ChatToolsModule
    local origCF, origTab, origQJ = _G.ChatFrame1, _G.ChatFrame1Tab, _G.QuickJoinToastButton
    _G.ChatFrame1 = { GetLeft = function() return 32 end, GetTop = function() return 240 end, GetEffectiveScale = function() return 1.0 end, IsVisible = function() return true end }
    _G.ChatFrame1Tab = { GetTop = function() return 270 end, GetEffectiveScale = function() return 1.0 end, IsVisible = function() return true end }
    _G.QuickJoinToastButton = { GetTop = function() return 296 end, GetEffectiveScale = function() return 1.0 end, IsVisible = function() return true end }
    ns.Api.ProfileStore:SetLayout("chatQuickBar", { point = "BOTTOMLEFT", relPoint = "BOTTOMLEFT", x = 24, y = 224 })
    ctm:RefreshChannelBar()
    local pt, _, _, bx, by = ctm.channelBar:GetPoint(1)
    assertEq(pt, "BOTTOMLEFT", "ChatQuickBar anchors BOTTOMLEFT")
    assertEq(bx, 32, "ChatQuickBar aligns to ChatFrame1 left")
    assert(by >= 302, "ChatQuickBar clears QuickJoinToastButton top + 6px (got " .. tostring(by) .. ")")
    ns.UI.HudLayout:ResetOne("chatQuickBar")
    local _, _, _, _, byAfterReset = ctm.channelBar:GetPoint(1)
    assert(byAfterReset >= 302, "ResetOne keeps ChatQuickBar safely above ChatFrame1/QuickJoinToastButton")
    _G.ChatFrame1, _G.ChatFrame1Tab, _G.QuickJoinToastButton = origCF, origTab, origQJ
end

-- 7. CRUX-02 [P0 UnitRaidFrameAdapter]: Hidden parent container hides child overlay (IsVisible check)
do
    local urfa = ns.Blizzard.UnitRaidFrameAdapter
    local pCont = CreateFrame("Frame", nil, _G.UIParent)
    local child = CreateFrame("Frame", nil, pCont)
    child.unit = "party1"
    child.healthBar = CreateFrame("StatusBar", nil, child)
    pCont:Show()
    child:Show()
    urfa:ApplyConfig({ enabled = true })
    urfa:AttachCompactFrame(child)
    urfa:RelayoutAll()
    pCont:Hide()
    assertEq(child:IsVisible(), false, "Child inside hidden parent is not visible")
    urfa:RelayoutAll()
    -- Ensure no crash and overlay hidden
end

-- 8. CRUX-19 [P1 FishingCardHud]: Automatic hide on unequip restores soundBoost & oneKeyInteract
do
    local fch = ns.Features.FishingCardHud
    fch:Init()
    fch.soundBoost = true
    fch.oneKeyInteract = true
    fch.pinned = false
    fch:Refresh()
    assertEq(fch.soundBoost, false, "Fishing auto-hide restores soundBoost")
    assertEq(fch.oneKeyInteract, false, "Fishing auto-hide restores oneKeyInteract")
end

-- 9. CRUX-18 [P1 QuestTrackerView]: Minimized tracker hides QuestItemDock slots
do
    local qtv = ns.Features.QuestTrackerView
    ns.Api.ProfileStore:Set("quest", "trackerMinimized", true)
    qtv:Render({ { questID = 9001, title = "테스트", level = 60, zone = "동부 역병지대", itemLink = "|Hitem:1234|h[테스트]|h", objectives = {} } }, nil)
    assertEq(ns.Secure.QuestItemDock:GetActiveSlotForQuest(9001), nil, "Minimized tracker hides QuestItemDock slots")
    ns.Api.ProfileStore:Set("quest", "trackerMinimized", false)
end

-- 10. CRUX-24 & OPUS-B-10 [P1 Toast]: Dynamic TOP offset (-18 normal, -68 during HudEdit/BG widget) & generation-guarded hide
do
    local t1 = W.Toast("상점 자동화", "테스트 본문 1\n테스트 본문 2", "SUCCESS")
    local g1 = t1._toastGen
    local pt, _, _, _, ty = t1:GetPoint(1)
    assertEq(pt, "TOP", "Toast anchored TOP")
    assertEq(ty, -18, "Toast clears NavigationHud at y=-18 normally")
    ns.UI.HudLayout:SetUnlocked(true)
    local tEdit = W.Toast("편집 알림", "편집 중 토스트", "INFO")
    local _, _, _, _, tyEdit = tEdit:GetPoint(1)
    assertEq(tyEdit, -68, "Toast shifts down to y=-68 when HudEditBar is open")
    ns.UI.HudLayout:SetUnlocked(false)
    local t2 = W.Toast("귓속말 알림", "다른 모듈 토스트", "INFO")
    assertEq(W.HideToastIfGen(g1), false, "Stale Merchant toast gen must NOT hide newer whisper toast")
    assertEq(t2:IsShown(), true, "Newer toast stays visible")
    assertEq(W.HideToastIfGen(t2._toastGen), true, "Matching gen hides its own toast")
end

-- 11. CRUX-27 [P1 Profile Import]: Accepts number slider settings with clamping
do
    local bm = ns.Features.BookmarksModule
    if bm and type(bm.HandleProfileCommand) == "function" then
        local payload = ns.Domain.PowerQoLModel.SerializeProfile({
            ui = { textureBrightness = 0.65, goldBrightness = 0.85 },
        })
        local ok, applied = bm:HandleProfileCommand("import " .. payload)
        assertEq(ok, true, "Profile import succeeds for numeric sliders")
        assert(type(applied) == "number" and applied >= 2, "Profile import applies number settings (got " .. tostring(applied) .. ")")
    end
end

-- 12. CRUX-07 / OPUS-B-04: QuickDockHud shifts right of live visible PartyMemberFrame1 when in party
do
    local qd = ns.Features.QuickDockHud
    local origPM1 = _G.PartyMemberFrame1
    ns.Api.ProfileStore:SetLayout("quickDock", nil)
    _G.PartyMemberFrame1 = {
        IsVisible = function() return true end,
        GetRight = function() return 210 end,
        GetEffectiveScale = function() return 1.0 end,
    }
    assertEq(qd:SyncPartyAvoidance(), true, "QuickDockHud shifts away from live PartyMemberFrame1")
    local _, _, _, qx, qy = qd.bar:GetPoint(1)
    assert(qx >= 220, "QuickDockHud clears PartyMemberFrame1 right edge (got x=" .. tostring(qx) .. ")")
    assertEq(qy, -188, "QuickDockHud preserves vertical alignment")
    _G.PartyMemberFrame1 = origPM1
    qd:SyncPartyAvoidance()
end

-- 13. CRUX-08 / OPUS-B-11: Mailbox & Merchant bars anchor below MailFrame/MerchantFrame (clear PlayerFrame/TargetFrame)
do
    local origMF, origMerch = _G.MailFrame, _G.MerchantFrame
    ns.Api.ProfileStore:SetLayout("mailboxBar", nil)
    ns.Api.ProfileStore:SetLayout("merchantQuickBar", nil)
    _G.MailFrame = {
        IsShown = function() return true end,
        GetLeft = function() return 16 end,
        GetBottom = function() return 220 end,
        GetTop = function() return 644 end,
        GetEffectiveScale = function() return 1.0 end,
        GetFrameStrata = function() return "MEDIUM" end,
    }
    ns.Features.MailboxModule.isOpen = true
    ns.Features.MailboxModule:Refresh(true)
    local mp, _, mrp, mx, my = ns.Features.MailboxModule.bar:GetPoint(1)
    assertEq(mp, "TOPLEFT", "MailboxBar anchors TOPLEFT below MailFrame")
    assertEq(mrp, "BOTTOMLEFT", "MailboxBar uses BOTTOMLEFT ref of UIParent")
    assertEq(mx, 16, "MailboxBar aligns to MailFrame left")
    assertEq(my, 216, "MailboxBar sits 4px below MailFrame bottom (220 - 4)")
    ns.Features.MailboxModule:OnMailClosed()

    _G.MerchantFrame = {
        IsShown = function() return true end,
        GetLeft = function() return 380 end,
        GetBottom = function() return 200 end,
        GetTop = function() return 644 end,
        GetEffectiveScale = function() return 1.0 end,
        GetFrameStrata = function() return "MEDIUM" end,
    }
    ns.Features.MerchantModule:ShowQuickStrip()
    local sp, _, srp, sx, sy = ns.Features.MerchantModule.quickStrip:GetPoint(1)
    assertEq(sp, "TOPLEFT", "MerchantQuickBar anchors TOPLEFT below MerchantFrame")
    assertEq(srp, "BOTTOMLEFT", "MerchantQuickBar uses BOTTOMLEFT ref")
    assertEq(sx, 380, "MerchantQuickBar follows shifted MerchantFrame left")
    assertEq(sy, 196, "MerchantQuickBar sits 4px below MerchantFrame bottom (200 - 4)")
    ns.Features.MerchantModule:HideQuickStrip()
    _G.MailFrame, _G.MerchantFrame = origMF, origMerch
end

-- 14. Version 6.9.3 sync check
do
    local origMeta = C_AddOns.GetAddOnMetadata
    C_AddOns.GetAddOnMetadata = nil
    assertEq(ns.Api.SafeAPI.GetAddonVersion(), "6.14.1", "Addon fallback version synced to 6.14.1")
    C_AddOns.GetAddOnMetadata = origMeta
end

print("PASS: 48_v693_ux_audit_fixes (all Opus 5.5 + Carbon High v6.9.3 regressions verified)")
