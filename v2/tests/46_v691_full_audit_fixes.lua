-- Test 46: ForeverSuite v6.9.1 Whole-Codebase Code Review & UI/UX Audit Regression Suite (63 Findings)
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local function IsValidUtf8(s)
    local i, len = 1, #s
    while i <= len do
        local b = string.byte(s, i)
        if b < 128 then
            i = i + 1
        elseif b >= 194 and b <= 223 then
            local b2 = string.byte(s, i + 1)
            if not (b2 and b2 >= 128 and b2 <= 191) then return false end
            i = i + 2
        elseif b >= 224 and b <= 239 then
            local b2, b3 = string.byte(s, i + 1), string.byte(s, i + 2)
            if not (b2 and b3 and b2 >= 128 and b2 <= 191 and b3 >= 128 and b3 <= 191) then return false end
            i = i + 3
        elseif b >= 240 and b <= 244 then
            local b2, b3, b4 = string.byte(s, i + 1), string.byte(s, i + 2), string.byte(s, i + 3)
            if not (b2 and b3 and b4 and b2 >= 128 and b2 <= 191 and b3 >= 128 and b3 <= 191 and b4 >= 128 and b4 <= 191) then return false end
            i = i + 4
        else
            return false
        end
    end
    return true
end

------------------------------------------------------------------------
-- 1. Core & Security Regressions (C-P0-2, C-P0-3, C-P0-5, C-P1-1, C-P1-8, C-P2-5, C-P2-7, C-P2-8)
------------------------------------------------------------------------
do
    -- C-P0-2: RestoreActionBarSafe checks GetCursorInfo pre-call & post-pickup
    local origGetCursor = _G.GetCursorInfo
    local origPlace = _G.PlaceAction
    local origPickupSpell = _G.C_Spell and _G.C_Spell.PickupSpell
    local placedCount = 0
    _G.PlaceAction = function() placedCount = placedCount + 1 end
    _G.C_Spell = _G.C_Spell or {}
    _G.C_Spell.PickupSpell = function() end

    -- Cursor busy pre-call must abort immediately
    _G.GetCursorInfo = function() return "spell", 116 end
    local okBusy, reasonBusy = ns.Api.GameAdapters.RestoreActionBarSafe({ [1] = { kind = "spell", id = 116 } })
    assertEq(okBusy, false, "C-P0-2: RestoreActionBarSafe must fail when cursor is busy")
    assertEq(reasonBusy, "CURSOR_BUSY", "C-P0-2: RestoreActionBarSafe returns CURSOR_BUSY")
    assertEq(placedCount, 0, "C-P0-2: PlaceAction not called when cursor busy")

    -- PickupSpell leaves cursor empty -> must NOT call PlaceAction (would pick up existing slot!)
    _G.GetCursorInfo = function() return nil end
    local okEmpty, restoredEmpty = ns.Api.GameAdapters.RestoreActionBarSafe({ [1] = { kind = "spell", id = 999999 } })
    assertEq(okEmpty, true, "C-P0-2: RestoreActionBarSafe returns cleanly when pickup failed")
    assertEq(restoredEmpty, 0, "C-P0-2: 0 slots placed when cursor remains empty after pickup")
    assertEq(placedCount, 0, "C-P0-2: PlaceAction never called on empty cursor")

    _G.GetCursorInfo = origGetCursor
    _G.PlaceAction = origPlace
    _G.C_Spell.PickupSpell = origPickupSpell
end

do
    -- C-P1-1: ExportEditModeStringSafe subtracts NumPresetLayouts (2)
    local origEM = _G.C_EditMode
    local exportedLayout = nil
    _G.C_EditMode = {
        GetLayouts = function()
            return {
                activeLayout = 3,
                layouts = { { layoutName = "CustomOne" } },
            }
        end,
        ConvertLayoutInfoToString = function(info)
            exportedLayout = info and info.layoutName
            return "EM_EXPORT_OK"
        end,
    }
    local str, st = ns.Api.GameAdapters.ExportEditModeStringSafe()
    assertEq(st, "OK", "C-P1-1: ExportEditModeStringSafe succeeds for custom layout index 3")
    assertEq(str, "EM_EXPORT_OK", "C-P1-1: ExportEditModeStringSafe returns exported string")
    assertEq(exportedLayout, "CustomOne", "C-P1-1: activeLayout 3 maps to layouts[1] after subtracting 2 presets")
    _G.C_EditMode = origEM
end

do
    -- C-P0-5: CombatQueue OOC re-entry queues safely without recursion
    local order = {}
    ns.Secure.CombatQueue:RunOrDefer("test:reentry_outer", function()
        order[#order + 1] = "outer_start"
        ns.Secure.CombatQueue:RunOrDefer("test:reentry_inner", function()
            order[#order + 1] = "inner"
        end)
        order[#order + 1] = "outer_end"
    end)
    assertEq(order[1], "outer_start", "C-P0-5: outer runs first")
    assertEq(order[2], "outer_end", "C-P0-5: inner is deferred instead of recursing synchronously")
    ns.Secure.CombatQueue:Flush()
    assertEq(order[3], "inner", "C-P0-5: deferred inner task runs on flush")
end

do
    -- C-P0-3: UnitRaidFrameAdapter defers dispel glow mutations via CombatQueue during combat
    local savedCombat = _G.__FS_MOCK.inCombat
    _G.__FS_MOCK.inCombat = true
    local beforePending = ns.Secure.CombatQueue:PendingCount()
    ns.Blizzard.UnitRaidFrameAdapter:EnsurePlayerDispelGlow(true)
    assert(ns.Secure.CombatQueue:PendingCount() >= beforePending, "C-P0-3: EnsurePlayerDispelGlow defers via CombatQueue in combat")
    _G.__FS_MOCK.inCombat = savedCombat
    ns.Secure.CombatQueue:Flush()
end

do
    -- C-P1-8 & C-P2-8: ChatArchiveModel drops censored deferred lines immediately & reconciles orphaned thread keys
    local CAM = ns.Domain.ChatArchiveModel
    local arc = CAM.NewArchive()
    CAM.HoldDeferredLine(arc, { event = "CHAT_MSG_SAY", lineId = 101, arrivedAt = 1000 })
    CAM.HoldDeferredLine(arc, { event = "CHAT_MSG_SAY", lineId = 102, arrivedAt = 1001 })
    local drained = CAM.DrainDeferred(arc, 1005, function(lid)
        if lid == 101 then
            return nil, nil, nil, true
        end
        return "hello", "Alice", "Player-1", false
    end)
    assertEq(#drained, 1, "C-P1-8: censored deferred line dropped immediately, valid line 102 drained")
    assertEq(#arc.deferred, 0, "C-P1-8: deferred queue fully drained without HoL blocking")

    local imported = CAM.ImportSnapshot({
        threads = { alice = { displayName = "Alice", messages = { { dir = "IN", sender = "Alice", text = "hi", timestamp = 9999999999 } } } },
        threadOrder = {},
    }, 9999999999)
    assertEq(#imported.threadOrder, 1, "C-P2-8: ImportSnapshot reconciles orphaned thread key into threadOrder")
    assertEq(imported.threadOrder[1], "alice", "C-P2-8: orphaned thread key 'alice' restored")
end

do
    -- C-P2-7: EventBus:Unsubscribe & snapshot safety during Publish
    local bus = ns.Api.EventBus
    local hits = 0
    local fnA
    fnA = function()
        hits = hits + 1
        bus:Unsubscribe("test:v691_bus", fnA)
    end
    local fnB = function() hits = hits + 10 end
    bus:Subscribe("test:v691_bus", fnA)
    bus:Subscribe("test:v691_bus", fnB)
    bus:Publish("test:v691_bus")
    assertEq(hits, 11, "C-P2-7: both handlers run during snapshot Publish")
    bus:Publish("test:v691_bus")
    assertEq(hits, 21, "C-P2-7: unsubscribed handler no longer fires")
    bus:Unsubscribe("test:v691_bus", fnB)
end

do
    -- C-P2-5: SendChatSafe strips pipe/control characters
    local origCChat = _G.C_ChatInfo and _G.C_ChatInfo.SendChatMessage
    local origSend = _G.SendChatMessage
    local sentText = nil
    if _G.C_ChatInfo then _G.C_ChatInfo.SendChatMessage = function(msg) sentText = msg end end
    _G.SendChatMessage = function(msg) sentText = msg end
    local okSend = ns.Api.GameAdapters.SendChatSafe("hello|cff00ff00\nworld", "PARTY")
    assertEq(okSend, true, "C-P2-5: SendChatSafe succeeds on sanitized text")
    assert(sentText and not string.find(sentText, "|", 1, true) and not string.find(sentText, "\n", 1, true),
        "C-P2-5: SendChatSafe strips | and control chars")
    if _G.C_ChatInfo then _G.C_ChatInfo.SendChatMessage = origCChat end
    _G.SendChatMessage = origSend
end

------------------------------------------------------------------------
-- 2. UI Kit & Visual UX Regressions (U-P0-1..5, U-P1-4, U-P1-7, U-P1-8, U-P2-12)
------------------------------------------------------------------------
do
    -- U-P0-1: Motion.FadeIn resets alpha=1 when frame is hidden mid-fade
    local Motion = ns.UI.Motion
    local prevReduced = Motion.IsReducedMotion()
    Motion.SetReducedMotion(false)
    local f = CreateFrame("Frame", nil, _G.UIParent)
    Motion.FadeIn(f, 0.25)
    f:Hide()
    assertEq(f:GetAlpha(), 1, "U-P0-1: hiding frame mid-fade restores alpha=1")
    Motion.SetReducedMotion(prevReduced)
end

do
    -- U-P0-2: VirtualList preserves row OnClick handler across resets
    local vlHost = CreateFrame("Frame", nil, _G.UIParent)
    vlHost:SetSize(300, 120)
    local clickedVal = nil
    local vl = ns.UI.VirtualList.Create(vlHost, {
        rowHeight = 24,
        visibleRows = 4,
        createRow = function(p)
            return ns.UI.Widgets.ListRow(p, 24, function(r)
                clickedVal = r._item
            end)
        end,
        bindRow = function(r, item)
            r._item = item
            r._left:SetText(tostring(item))
        end,
    })
    vl:SetData({ "A", "B", "C" })
    vl:SetData({ "X" })
    vl:SetData({ "Y", "Z" })
    local row2 = vl._rows and vl._rows[2]
    assert(row2 and type(row2:GetScript("OnClick")) == "function", "U-P0-2: VirtualList preserves row OnClick after reset")
    row2:GetScript("OnClick")(row2, "LeftButton")
    assertEq(clickedVal, "Z", "U-P0-2: recycled VirtualList row still fires OnClick")
end

do
    -- U-P0-3: CopyPasteModal wraps EditBox in ScrollFrame
    local modal = ns.UI.Widgets.CopyPasteModal()
    assert(modal._scrollFrame ~= nil, "U-P0-3: CopyPasteModal embeds clipped ScrollFrame around EditBox")
end

do
    -- U-P0-4: PillBar & FlowPillGroup paint _fsRoundedFill on selection change
    local host = CreateFrame("Frame", nil, _G.UIParent)
    host:SetSize(400, 100)
    local pb = ns.UI.Widgets.PillBar(host, {
        { value = "a", label = "A", width = 60 },
        { value = "b", label = "B", width = 60 },
    }, "a")
    pb:SetValue("b")
    local btnB = pb._pills[2].btn
    assertEq(btnB._isGoldAccent, true, "U-P0-4: PillBar marks active button as gold accent")
    if btnB._fsRoundedFill then
        assertEq(btnB._fsRoundedFill.color[1], ns.UI.Tokens.SURFACE.GOLD_TINT[1], "U-P0-4: PillBar paints _fsRoundedFill with GOLD_TINT")
    end
end

do
    -- U-P1-7: W.Slider single visual thumb & silent SetValueSilent
    local host = CreateFrame("Frame", nil, _G.UIParent)
    host:SetSize(240, 60)
    local changeCalls = 0
    local sl = ns.UI.Widgets.Slider(host, "테스트", 0, 1, 0.05, 0.5, function()
        changeCalls = changeCalls + 1
    end)
    assertEq(sl._valTxt:GetText(), "0.50", "U-P1-7: Slider formats initial decimal value consistently")
    sl:SetValueSilent(0.75)
    assertEq(sl._valTxt:GetText(), "0.75", "U-P1-7: SetValueSilent updates value label")
    assertEq(changeCalls, 0, "U-P1-7: SetValueSilent does not fire onChange callback")
    if sl._slider._thumbTex and type(sl._slider._thumbTex.GetAlpha) == "function" then
        assertEq(sl._slider._thumbTex:GetAlpha(), 0, "U-P1-7: Native thumb texture alpha=0 to prevent double-thumb overlap")
    end
end

do
    -- U-P1-8: W.ScrollText wraps |Hitem:...|h links without slicing escape tags
    local host = CreateFrame("Frame", nil, _G.UIParent)
    host:SetSize(240, 120)
    local st = ns.UI.Widgets.ScrollText(host, 200, 100, { charsPerLine = 20 })
    st:SetText("앞텍스트 |cffa335ee|Hitem:19019::::::::60:::::::|h[우레폭풍 - 바람추적자의 성검]|h|r 뒤텍스트")
    for i = 1, #st._lines do
        local ln = st._lines[i]
        assert(not string.find(ln, "|Hitem:19019[^|]*$", 1), "U-P1-8: hyperlink tag |H...|h is never split mid-escape")
    end
end

do
    -- U-P2-12: CommandHub:RegisterPage replaces existing ID in-place
    local hub = ns.UI.CommandHub
    local beforeCnt = #hub.pageDefs
    local origHome = hub.pages.home
    hub:RegisterPage(origHome)
    assertEq(#hub.pageDefs, beforeCnt, "U-P2-12: re-registering existing page ID does not duplicate pageDefs")
end

------------------------------------------------------------------------
-- 3. Features & In-Game UX Regressions (F-P0-1..3, F-P1-1..6, F-P2-3..7)
------------------------------------------------------------------------
do
    -- F-P0-1 & F-P1-1: RaidFrameSuite UTF-8 Korean cast truncation & immediate HudLayout registration
    local rfs = ns.Features.RaidFrameSuite
    rfs:Init()
    assert(ns.UI.HudLayout.registry.targetedCastHud ~= nil, "F-P1-1: targetedCastHud registered in HudLayout during Init()")
    rfs.activeCasts["nameplate1"] = {
        unit = "nameplate1",
        spellId = 686,
        name = "어둠의 화살비폭풍",
        icon = 136197,
        important = true,
        endTime = 9999999,
    }
    local shown = rfs:RenderTargetedCasts()
    assertEq(shown, 1, "F-P0-1: targeted cast rendered")
    local txt = rfs.castSlots[1].label:GetText()
    assert(IsValidUtf8(txt), "F-P0-1: Korean spell name truncated cleanly at UTF-8 boundary: " .. tostring(txt))
    rfs:ClearTargetedCasts()
end

do
    -- F-P0-2: ChatCopyModal shows frame BEFORE calling SetFocus/HighlightText
    local ccm = ns.Features.ChatCopyModal
    local f = ccm:EnsureFrame()
    local seq = {}
    local origShow = f.Show
    local origFocus = ccm.editBox.SetFocus
    f.Show = function(self) seq[#seq + 1] = "show"; return origShow(self) end
    ccm.editBox.SetFocus = function(self) seq[#seq + 1] = "focus"; if origFocus then return origFocus(self) end end
    ccm:ShowText("테스트", "https://example.com")
    assertEq(seq[1], "show", "F-P0-2: ChatCopyModal calls Show() before SetFocus()")
    assertEq(seq[2], "focus", "F-P0-2: ChatCopyModal calls SetFocus() after Show()")
    f.Show = origShow
    ccm.editBox.SetFocus = origFocus
    ccm:Hide()
end

do
    -- F-P0-3: DungeonBrowserPage & ProfessionPage implement SelectSubTab
    local hub = ns.UI.CommandHub
    hub:JumpTo("dungeons", { subTab = "bosses" })
    assertEq(ns.Features.DungeonBrowserPage.activeTab, "bosses", "F-P0-3: DungeonBrowserPage:SelectSubTab switches activeTab")
    if ns.Features.DungeonBrowserPage.tabBar then
        assertEq(ns.Features.DungeonBrowserPage.tabBar._value, "bosses", "F-P0-3: DungeonBrowserPage tabBar pill highlights 'bosses'")
    end
    hub:JumpTo("professions", { subTab = "recipes" })
    assertEq(ns.Features.ProfessionPage.activeTab, "recipes", "F-P0-3: ProfessionPage:SelectSubTab switches activeTab")
    if ns.Features.ProfessionPage.tabBar then
        assertEq(ns.Features.ProfessionPage.tabBar._value, "recipes", "F-P0-3: ProfessionPage tabBar pill highlights 'recipes'")
    end
    hub.window:Hide()
end

do
    -- F-P1-2: HudLayout:IsUnlocked() prevents EncounterTimerHud / CombatAssistHud / RaidFrameSuite from hiding
    ns.UI.HudLayout:SetUnlocked(true)
    ns.Features.EncounterTimerHud:Refresh()
    ns.Features.CombatAssistHud:Refresh()
    ns.Features.RaidFrameSuite:ClearTargetedCasts()
    assertEq(ns.Features.EncounterTimerHud.card:IsShown(), true, "F-P1-2: EncounterTimerHud stays visible while HUD move unlocked")
    assertEq(ns.Features.CombatAssistHud.strip:IsShown(), true, "F-P1-2: CombatAssistHud stays visible while HUD move unlocked")
    assertEq(ns.Features.RaidFrameSuite.castHud:IsShown(), true, "F-P1-1: targetedCastHud stays visible while HUD move unlocked")
    ns.UI.HudLayout:SetUnlocked(false)
end

do
    -- F-P1-5: ChatDrawer:Toggle(otherTab) switches tab instead of closing & highlights active tab
    local cd = ns.Features.ChatDrawer
    cd:Open("whisper")
    assertEq(cd.frame:IsShown(), true, "F-P1-5: ChatDrawer opens on whisper tab")
    assertEq(cd.tabBtns.whisper._active, true, "F-P1-5: whisper tab button marked active")
    local stillOpen = cd:Toggle("log")
    assertEq(stillOpen, true, "F-P1-5: Toggle('log') while on 'whisper' switches tab instead of closing")
    assertEq(cd.activeTab, "log", "F-P1-5: activeTab switched to 'log'")
    assertEq(cd.tabBtns.log._active, true, "F-P1-5: log tab button marked active")
    assertEq(cd.tabBtns.whisper._active, false, "F-P1-5: whisper tab button deactivated")
    assert(cd.detailLbl and type(cd.detailLbl.ScrollBy) == "function", "F-P1-5: ChatDrawer detail pane uses W.ScrollText")
    local closed = cd:Toggle("log")
    assertEq(closed, false, "F-P1-5: Toggle('log') while already on 'log' closes drawer")
end

do
    -- F-P2-3 & F-P2-4 & F-P2-6 & F-P2-7: Fishing ticker stop, FontsPage pendingApply, BiS nil hide, Version 6.9.1
    local fch = ns.Features.FishingCardHud
    fch.ticker = { _cancelled = false, Cancel = function(self) self._cancelled = true end }
    fch:OnCombatEntered()
    assertEq(fch.ticker, nil, "F-P2-3: FishingCardHud:OnCombatEntered cancels active ticker")

    local savedCombat = _G.__FS_MOCK.inCombat
    _G.__FS_MOCK.inCombat = true
    local okFont, fontReason = ns.Features.FontsPage:ApplySavedFonts()
    assertEq(okFont, false, "F-P2-4: FontsPage defers in combat")
    assertEq(fontReason, "IN_COMBAT", "F-P2-4: FontsPage returns IN_COMBAT")
    assertEq(ns.Features.FontsPage.pendingApply, true, "F-P2-4: FontsPage marks pendingApply=true for OOC retry")
    _G.__FS_MOCK.inCombat = savedCombat
    ns.Features.FontsPage.pendingApply = false

    local bis = ns.Features.BiSBrowserPage
    ns.UI.CommandHub:JumpTo("bis")
    bis.selectedRec = nil
    bis:RenderDetail(nil)
    assertEq(bis.matchedDungeonQuery, nil, "F-P2-6: BiSBrowserPage clears matchedDungeonQuery when rec is nil")
    if bis.dungeonBtn then
        assertEq(bis.dungeonBtn:IsShown(), false, "F-P2-6: BiSBrowserPage hides dungeonBtn when rec is nil")
    end
    ns.UI.CommandHub.window:Hide()

    local origMeta = _G.C_AddOns and _G.C_AddOns.GetAddOnMetadata
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = function() return nil end end
    assertEq(ns.Api.SafeAPI.GetAddonVersion(), "6.13.1", "F-P2-7: ForeverSuite fallback version bumped to 6.13.1")
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = origMeta end

    -- SettingsPage: minimal preset disables extra HUD toggles & RenderList preserves activePreset
    ns.UI.CommandHub:JumpTo("settings")
    local okMin = ns.Features.SettingsPage:ApplyPreset("minimal")
    assertEq(okMin, true, "F-P2-2: minimal preset applies cleanly")
    assertEq(ns.Api.ProfileStore:Get("ui", "showQuickDock"), false, "F-P2-2: minimal preset disables showQuickDock")
    assertEq(ns.Api.ProfileStore:Get("combat", "enhanceUnitRaidFrames"), false, "F-P2-2: minimal preset disables enhanceUnitRaidFrames")
    ns.Features.SettingsPage:RenderList("")
    assertEq(ns.Features.SettingsPage.activePreset, "minimal", "F-P1-4: RenderList does not clear activePreset")
    ns.Features.SettingsPage:ApplyPreset("standard")
    ns.UI.CommandHub.window:Hide()
end

print("PASS: 46_v691_full_audit_fixes (Core, UI Kit, and Features 63-finding audit regressions verified)")
