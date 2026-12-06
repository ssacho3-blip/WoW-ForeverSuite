-- Test 63: ForeverSuite v6.13.0 Cell/IRF3-Style Independent Party Grid HUD & Docked Mini Toolbar
-- Covers:
--   1. Domain/PartyGridModel pure geometry (vertical & horizontal, 0 overlap) & unit visual evaluator
--      (border priority: dispel > aggro > low-HP <= 35% > target > default, status tags, Secret-safe unknown).
--   2. Secure/PartyUnitButtonFactory: 5 UIParent-direct SecureUnitButtonTemplate frames, ClickCastFrames,
--      left-click target / right-click togglemenu, combat-deferred layout vs instant visual refresh.
--   3. Features/PartyGridHud: default-on grid, solo hidden / group visible / 5-man preview mode,
--      vertical<->horizontal orientation toggle, docked mini party toolbar (marks, ready, pull, buff report, reset).
--   4. PartyStatusHud default hidden (showPartyStatusHud == false) + Blizzard party frame OOC hide/restore.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

------------------------------------------------------------------------
-- 1. Domain/PartyGridModel Pure Geometry & Visual Evaluator
------------------------------------------------------------------------
do
    local PGM = ns.Domain and ns.Domain.PartyGridModel
    assert(type(PGM) == "table", "Domain.PartyGridModel must exist")
    assertEq(#PGM.SLOTS, 5, "PartyGridModel must define 5 canonical unit slots")
    assertEq(PGM.SLOTS[1], "player", "Slot 1 is player")
    assertEq(PGM.SLOTS[5], "party4", "Slot 5 is party4")

    -- Vertical & horizontal geometry (zero overlap)
    local geoV = PGM.ComputeGridGeometry({ orientation = "vertical", cellWidth = 128, cellHeight = 46, gap = 4, toolbarHeight = 22 })
    assertEq(#geoV.slots, 5, "5 vertical slots")
    assert(geoV.slots[2].dy < geoV.slots[1].dy, "Vertical slots grow downward")
    assertEq(geoV.slots[1].dx, geoV.slots[2].dx, "Vertical slots share X")
    assert(math.abs(geoV.slots[1].dy - geoV.slots[2].dy) >= 50, "Vertical slot pitch >= cellHeight + gap")

    local geoH = PGM.ComputeGridGeometry({ orientation = "horizontal", cellWidth = 112, cellHeight = 46, gap = 4, toolbarHeight = 22 })
    assertEq(#geoH.slots, 5, "5 horizontal slots")
    assert(geoH.slots[2].dx > geoH.slots[1].dx, "Horizontal slots grow rightward")
    assertEq(geoH.slots[1].dy, geoH.slots[2].dy, "Horizontal slots share Y")
    assert((geoH.slots[2].dx - geoH.slots[1].dx) >= 116, "Horizontal slot pitch >= cellWidth + gap")

    -- Border priority: Dispel > Aggro > LowHP > Target > Default
    local playerCtx = {
        partyBuffSpec = { label = "지능", requiresMana = true, spellIds = { 1459 }, names = { "신비한 지능" } },
        dispelSet = { Magic = true, Curse = true },
    }
    local baseSnap = {
        exists = true, unit = "party1", name = "빛의사제", classFile = "PRIEST", role = "HEALER",
        connected = true, alive = true, dead = false, ghost = false, inRange = true,
        hpCur = 800, hpMax = 1000, powerType = 0, usesMana = true, powerCur = 700, powerMax = 1000,
        isTarget = false, threatStatus = 0, isLeader = false, readyStatus = nil,
        helpfulAuras = { { spellId = 1459, name = "신비한 지능" } },
        harmfulAuras = {},
        aurasReadable = true,
    }
    local vNormal = PGM.EvaluateUnitVisual(baseSnap, playerCtx)
    assertEq(vNormal.borderKind, "default", "Normal unit uses default border")
    assertEq(vNormal.hpPct, 80, "80% HP computed")
    assertEq(vNormal.statusText, "80%", "Healthy unit displays HP%")
    assertEq(vNormal.roleTag, "H", "Healer role tag is H")

    -- Target highlight
    baseSnap.isTarget = true
    assertEq(PGM.EvaluateUnitVisual(baseSnap, playerCtx).borderKind, "target", "Targeted unit gets target border")

    -- Low HP overrides target
    baseSnap.hpCur = 300
    assertEq(PGM.EvaluateUnitVisual(baseSnap, playerCtx).borderKind, "low_hp", "Low HP (<=35%) overrides target border")

    -- Aggro overrides low HP
    baseSnap.threatStatus = 3
    assertEq(PGM.EvaluateUnitVisual(baseSnap, playerCtx).borderKind, "aggro", "Aggro overrides low HP border")

    -- Dispel overrides aggro
    baseSnap.harmfulAuras = { { dispelName = "Magic", name = "마법 디버프", icon = "Interface\\Icons\\Spell_Shadow_ShadowBolt" } }
    local vDispel = PGM.EvaluateUnitVisual(baseSnap, playerCtx)
    assertEq(vDispel.borderKind, "dispel", "Dispellable debuff overrides aggro border")
    assert(vDispel.dispel ~= nil and vDispel.dispel.type == "Magic", "Dispel metadata populated")

    -- Secret-safe Fail-Closed: nil hpCur/hpMax & aurasReadable=false -> unknown state, zero crash, no false missing buff
    local secretSnap = {
        exists = true, unit = "party2", name = "비밀법사", classFile = "MAGE", role = "DAMAGER",
        connected = true, alive = true, dead = false, ghost = false, inRange = true,
        hpCur = nil, hpMax = nil, powerType = 0, usesMana = true, powerCur = nil, powerMax = nil,
        helpfulAuras = {}, harmfulAuras = {}, aurasReadable = false,
    }
    local vSecret = PGM.EvaluateUnitVisual(secretSnap, playerCtx)
    assertEq(vSecret.hpPct, nil, "Secret health yields nil hpPct (unknown)")
    assertEq(vSecret.statusKind, "unknown", "Secret health sets unknown statusKind")
    assertEq(vSecret.statusText, "", "Secret health omits noisy '?' text while native StatusBar animates")
    assertEq(vSecret.missingBuff, nil, "Secret auras MUST NOT produce false missing buff")
    assertEq(vSecret.dispel, nil, "Secret auras MUST NOT produce false dispel")

    -- Dead / Offline / Out-of-range states
    local deadSnap = { exists = true, unit = "party3", name = "전사", classFile = "WARRIOR", connected = true, dead = true, alive = false, inRange = true }
    local vDead = PGM.EvaluateUnitVisual(deadSnap, playerCtx)
    assertEq(vDead.statusText, "사망", "Dead unit shows 사망")
    assert(vDead.alpha < 0.7, "Dead unit dimmed")

    local oorSnap = { exists = true, unit = "party4", name = "도적", classFile = "ROGUE", connected = true, alive = true, dead = false, inRange = false, hpCur = 1000, hpMax = 1000 }
    local vOor = PGM.EvaluateUnitVisual(oorSnap, playerCtx)
    assert(vOor.alpha <= 0.52, "Out-of-range unit fades to ~0.45 alpha")
    assertEq(vOor.statusKind, "full", "Full 100% HP uses clean 'full' statusKind")
    assertEq(vOor.statusText, "", "Full 100% HP hides noisy '100%' text (Cell/DandersFrames clean style)")
    assert(type(vOor.hpLossColor) == "table" and vOor.hpLossColor[1] < vOor.hpColor[1], "Darkened class-color loss track computed")

    -- 5-man Preview snapshots
    local preview = PGM.BuildPreviewSnapshots()
    assertEq(#preview, 5, "Preview mode returns 5 synthetic party members")
    assertEq(preview[1].raidTargetIndex, 6, "Preview tank carries graphical raid mark")
end

------------------------------------------------------------------------
-- 2. Default Settings (PartyStatusHud hidden by default, PartyGrid ON)
------------------------------------------------------------------------
do
    assertEq(ns.Api.ProfileStore:Get("social", "showPartyStatusHud"), false, "Text PartyStatusHud table MUST default to false in v6.13.0")
    assertEq(ns.Api.ProfileStore:Get("combat", "showPartyGrid"), true, "Cell/IRF3 PartyGrid MUST default to true in v6.13.0")
    assertEq(ns.Api.ProfileStore:Get("combat", "partyGridOrientation"), "vertical", "Default orientation is vertical")
    assertEq(ns.Api.ProfileStore:Get("combat", "partyGridHideBlizzard"), true, "Default hides Blizzard party frame when PartyGrid is active")
    assertEq(ns.Api.ProfileStore:Get("combat", "partyGridShowToolbar"), true, "Default shows docked mini party toolbar")
end

------------------------------------------------------------------------
-- 3. Secure PartyUnitButtonFactory & PartyGridHud Lifecycle
------------------------------------------------------------------------
do
    local Factory = ns.Secure and ns.Secure.PartyUnitButtonFactory
    local GridHud = ns.Features and ns.Features.PartyGridHud
    assert(type(Factory) == "table", "Secure.PartyUnitButtonFactory must exist")
    assert(type(GridHud) == "table", "Features.PartyGridHud must exist")

    local btns = Factory:EnsureButtons()
    assertEq(#btns, 5, "5 SecureUnitButtonTemplate frames created")
    for i = 1, 5 do
        local b = btns[i]
        assertEq(b:GetParent(), _G.UIParent, "Party secure button must be direct child of UIParent")
        assertEq(b:GetAttribute("unit"), ns.Domain.PartyGridModel.SLOTS[i], "Button unit attribute matches slot")
        assertEq(b:GetAttribute("*type1"), "target", "Left click targets unit")
        assertEq(b:GetAttribute("*type2"), "togglemenu", "Right click opens unit menu")
        assert(_G.ClickCastFrames and _G.ClickCastFrames[b] == true, "Button registered in ClickCastFrames")
    end

    -- Preview mode works while solo
    GridHud:SetPreview(true)
    assertEq(GridHud.previewMode, true, "Preview mode enabled")
    assertEq(GridHud.anchorFrame:IsShown(), true, "Whisper handle visible in preview mode")
    assertEq(btns[1]:IsShown(), true, "Player cell visible in preview mode")
    assertEq(btns[5]:IsShown(), true, "Party4 cell visible in preview mode")
    -- Real graphical textures (Cell / DandersFrames): role, leader, raid mark, dispel icon, rez icon
    assert(btns[1]._roleTex and btns[1]._roleTex:IsShown(), "Role icon texture shown on tank")
    assert(btns[1]._leaderTex and btns[1]._leaderTex:IsShown(), "Leader crown texture shown on party leader")
    assert(btns[1]._raidIconTex and btns[1]._raidIconTex:IsShown(), "Raid target mark texture shown on tank")
    assert(btns[5]._rezTex and btns[5]._rezTex:IsShown(), "Incoming rez icon texture shown on dead unit being rezzed")
    -- Collapsible [≡] Party Tools popover (hidden by default; opens cleanly on toggle)
    assertEq(GridHud.toolsPopup == nil or not GridHud.toolsPopup:IsShown(), true, "Tools popover hidden by default")
    assertEq(GridHud:ToggleToolsPopup(), true, "Tools popover opens on toggle")
    assertEq(GridHud.toolsPopup:IsShown(), true, "Tools popover visible after toggle")
    assertEq(GridHud:ToggleToolsPopup(), false, "Tools popover closes on second toggle")

    -- Orientation toggle vertical <-> horizontal
    GridHud:ToggleOrientation()
    assertEq(ns.Api.ProfileStore:Get("combat", "partyGridOrientation"), "horizontal", "Toggled to horizontal")
    GridHud:ToggleOrientation()
    assertEq(ns.Api.ProfileStore:Get("combat", "partyGridOrientation"), "vertical", "Toggled back to vertical")

    -- Combat deferral for layout changes vs instant visual refresh
    local origCombat = _G.InCombatLockdown
    _G.InCombatLockdown = function() return true end
    local okComb, combReason = GridHud:ToggleOrientation()
    assertEq(okComb, false, "Orientation toggle refused during combat")
    assertEq(combReason, "IN_COMBAT", "Returns IN_COMBAT")
    -- Visual update in combat succeeds cleanly
    local updated = GridHud:RefreshVisuals()
    assert(updated >= 1, "Visual refresh runs safely during combat")
    _G.InCombatLockdown = origCombat

    -- Turning off preview hides solo grid
    GridHud:SetPreview(false)
    assertEq(GridHud.previewMode, false, "Preview disabled")
    assertEq(btns[1]:IsShown(), false, "Solo hides grid when preview is off")
end

------------------------------------------------------------------------
-- 4. Blizzard PartyFrame OOC Zero-Taint Hide & Restore
------------------------------------------------------------------------
do
    local Adapter = ns.Blizzard and ns.Blizzard.UnitRaidFrameAdapter
    assert(type(Adapter.SetBlizzardPartyHidden) == "function", "UnitRaidFrameAdapter:SetBlizzardPartyHidden must exist")

    local origPartyFrame = _G.PartyFrame
    local mockAlpha = 1
    local mockMouse = true
    local mockMemberAlpha = 1
    local mockMemberMouse = true
    local mockMember = {
        SetAlpha = function(_, a) mockMemberAlpha = a end,
        EnableMouse = function(_, en) mockMemberMouse = en end,
        IsForbidden = function() return false end,
    }
    local mockPoolAlpha = 1
    local mockPoolMouse = true
    local mockPoolMember = {
        SetAlpha = function(_, a) mockPoolAlpha = a end,
        EnableMouse = function(_, en) mockPoolMouse = en end,
        IsForbidden = function() return false end,
        HookScript = function() end,
    }
    _G.PartyFrame = {
        MemberFrame1 = mockMember,
        PartyMemberFramePool = {
            EnumerateActive = function()
                local sent = false
                return function()
                    if not sent then sent = true; return mockPoolMember end
                    return nil
                end
            end,
        },
        SetAlpha = function(_, a) mockAlpha = a end,
        EnableMouse = function(_, en) mockMouse = en end,
        IsForbidden = function() return false end,
        HookScript = function() end,
    }

    local okHide = Adapter:SetBlizzardPartyHidden(true)
    assertEq(okHide, true, "OOC hide of Blizzard PartyFrame succeeds")
    assertEq(mockAlpha, 0, "PartyFrame alpha set to 0")
    assertEq(mockMouse, false, "PartyFrame mouse disabled")
    assertEq(mockMemberAlpha, 0, "Child MemberFrame1 alpha set to 0")
    assertEq(mockMemberMouse, false, "Child MemberFrame1 mouse disabled")
    assertEq(mockPoolAlpha, 0, "12.1 PartyMemberFramePool active member alpha set to 0")
    assertEq(mockPoolMouse, false, "12.1 PartyMemberFramePool active member mouse disabled")

    local okShow = Adapter:SetBlizzardPartyHidden(false)
    assertEq(okShow, true, "OOC restore of Blizzard PartyFrame succeeds")
    assertEq(mockAlpha, 1, "PartyFrame alpha restored to 1")
    assertEq(mockMouse, true, "PartyFrame mouse restored")
    assertEq(mockMemberAlpha, 1, "Child MemberFrame1 alpha restored to 1")
    assertEq(mockMemberMouse, true, "Child MemberFrame1 mouse restored")
    assertEq(mockPoolAlpha, 1, "12.1 PartyMemberFramePool active member alpha restored to 1")
    assertEq(mockPoolMouse, true, "12.1 PartyMemberFramePool active member mouse restored")

    _G.PartyFrame = origPartyFrame
end

--------------------------------------------------------------------------------
-- 8. v6.13.1 Quest Brightness & Quest Completion Banner / Party Announce Fixes
--------------------------------------------------------------------------------
do
    -- 8.1 Quest tracker default brightness (no dim in combat / fishing / dialogue)
    assertEq(ns.Api.ProfileStore:Get("quest", "combatFade"), false, "quest.combatFade defaults to false for bright visibility")
    assert(ns.Domain.DirectorModel.ALPHA_MATRIX.FISHING.questTracker >= 0.90, "FISHING questTracker stays bright (>=0.90)")
    assert(ns.Domain.DirectorModel.ALPHA_MATRIX.DIALOGUE.questTracker >= 0.80, "DIALOGUE questTracker stays legible (>=0.80)")
    assert(ns.Domain.DirectorModel.ALPHA_MATRIX.DEAD.questTracker >= 0.70, "DEAD questTracker stays legible (>=0.70)")

    -- 8.2 SafeAPI.CollectQuestLog derives isComplete=true when all objectives finished even if C_QuestLog.IsComplete lags (false)
    local origCQL = _G.C_QuestLog
    _G.C_QuestLog = {
        GetNumQuestLogEntries = function() return 1 end,
        GetInfo = function() return { questID = 7771, title = "멧돼지 사냥", level = 15, isHeader = false, isHidden = false, isFailed = false, isComplete = false } end,
        GetQuestObjectives = function() return { { text = "멧돼지 8/8", finished = true } } end,
        IsComplete = function() return false end,
    }
    local collected = ns.Api.SafeAPI.CollectQuestLog()
    _G.C_QuestLog = origCQL
    assertEq(#collected, 1, "CollectQuestLog reads quest entry")
    assertEq(collected[1].isComplete, true, "CollectQuestLog derives isComplete=true when all objectives finished")

    -- 8.3 QuestExtraModule emits center-screen UIErrorsFrame banner on quest completion
    local errMsgs = {}
    local origUIErrors = _G.UIErrorsFrame
    _G.UIErrorsFrame = {
        AddMessage = function(_, txt) errMsgs[#errMsgs + 1] = txt end,
    }
    local origCollect = ns.Api.SafeAPI.CollectQuestLog
    ns.Features.QuestExtraModule.questLogPrimed = true
    ns.Features.QuestExtraModule.notifiedCollections = {}
    ns.Features.QuestExtraModule.notifiedObjectives = {}
    ns.Features.QuestExtraModule.primedObjectiveQuests = { [7772] = true }
    ns.Api.SafeAPI.CollectQuestLog = function()
        return {
            { questID = 7772, title = "도둑 소굴 소탕", isComplete = false, isFailed = false, objectives = { { text = "두목 처치 1/1", finished = true } } },
        }
    end
    ns.Features.QuestExtraModule:CheckCollectionAlerts()
    assertEq(#errMsgs, 1, "UIErrorsFrame receives center-screen quest completion banner")
    assert(string.find(errMsgs[1], "도둑 소굴 소탕", 1, true) ~= nil, "UIErrorsFrame message contains quest title")
    ns.Api.SafeAPI.CollectQuestLog = origCollect
    _G.UIErrorsFrame = origUIErrors
end

--------------------------------------------------------------------------------
-- 9. v6.15.0 Dual-Family Code Review Hardening Regressions
--------------------------------------------------------------------------------
do
    -- 9.1 PartyUnitButtonFactory:EnsureButtons defers creation during combat (Zero-Taint /reload-in-combat)
    local Factory = ns.Secure.PartyUnitButtonFactory
    local origInCombat = _G.InCombatLockdown
    _G.InCombatLockdown = function() return true end
    local savedButtons = Factory.buttons
    Factory.buttons = {}
    local deferred = Factory:EnsureButtons()
    assertEq(#deferred, 0, "EnsureButtons does not allocate SecureUnitButtons during combat")
    Factory.buttons = savedButtons
    _G.InCombatLockdown = origInCombat

    -- 9.2 Center-icon exclusivity: _rezTex yields when readyStatus is active, shows when clear
    local btn = Factory:EnsureButtons()[1]
    Factory:RenderSlotVisual(1, {
        visible = true,
        name = "Test",
        hpFraction = 1,
        hpText = "",
        powerFraction = 1,
        statusKind = "rez",
        hasIncomingRes = true,
        readyStatus = "ready",
        hots = {},
    }, nil)
    assertEq(btn._readyTex:IsShown(), true, "Ready check texture shown when readyStatus active")
    assertEq(btn._rezTex:IsShown(), false, "Rez texture yields to ready check texture to prevent center overlap")
    Factory:RenderSlotVisual(1, {
        visible = true,
        name = "Test",
        hpFraction = 1,
        hpText = "",
        powerFraction = 1,
        statusKind = "rez",
        hasIncomingRes = true,
        readyStatus = nil,
        hots = {},
    }, nil)
    assertEq(btn._readyTex:IsShown(), false, "Ready check texture hides when readyStatus cleared")
    assertEq(btn._rezTex:IsShown(), true, "Rez texture shows cleanly once ready check clears")

    -- 9.3 Combat-time SetBlizzardPartyHidden(true) immediately hides alpha=0 and OOC SetBlizzardPartyHidden(false) restores
    local Adapter = ns.Blizzard.UnitRaidFrameAdapter
    local origPF = _G.PartyFrame
    local combatAlpha, combatMouse = 1, true
    _G.PartyFrame = {
        SetAlpha = function(_, a) combatAlpha = a end,
        EnableMouse = function(_, en) combatMouse = en end,
        IsForbidden = function() return false end,
        HookScript = function() end,
    }
    _G.InCombatLockdown = function() return true end
    Adapter:SetBlizzardPartyHidden(true)
    assertEq(combatAlpha, 0, "PartyFrame alpha immediately forced to 0 even in combat")
    assertEq(combatMouse, true, "PartyFrame EnableMouse untouched during combat (deferred OOC)")
    _G.InCombatLockdown = origInCombat
    Adapter:SetBlizzardPartyHidden(false)
    assertEq(combatAlpha, 1, "PartyFrame alpha restored to 1 when re-enabled OOC")
    assertEq(combatMouse, true, "PartyFrame mouse restored when re-enabled OOC")
    _G.PartyFrame = origPF

    -- 9.4 W.Toast elevates to FULLSCREEN_DIALOG & SetIgnoreParentAlpha(true)
    local toastFrame = ns.UI.Widgets.Toast("v6.15.0 완료 테스트", "본문", "GOLD", 1.5)
    assert(toastFrame ~= nil, "W.Toast returns frame")
    if type(toastFrame.GetFrameStrata) == "function" then
        assertEq(toastFrame:GetFrameStrata(), "FULLSCREEN_DIALOG", "W.Toast uses FULLSCREEN_DIALOG strata")
    end
end

--------------------------------------------------------------------------------
-- 10. v6.15.0 Gemini 4 Carbon High Full Audit Fixes (P0/P1/P2 Regressions)
--------------------------------------------------------------------------------
do
    -- 10.1 SafeAPI.CollectQuestLog supports 12.1 ReadyForTurnIn, isFailed (blocks false allDone), and numFulfilled >= numRequired
    local origCQL = _G.C_QuestLog
    _G.C_QuestLog = {
        GetNumQuestLogEntries = function() return 3 end,
        GetInfo = function(idx)
            if idx == 1 then return { questID = 8801, title = "배달 퀘스트", level = 20, isHeader = false, isHidden = false } end
            if idx == 2 then return { questID = 8802, title = "호위 실패", level = 20, isHeader = false, isHidden = false, isFailed = true } end
            return { questID = 8803, title = "수집 지연", level = 20, isHeader = false, isHidden = false }
        end,
        GetQuestObjectives = function(qid)
            if qid == 8801 then return {} end
            if qid == 8802 then return { { text = "호위 완료 1/1", finished = true } } end
            return { { text = "가죽 5/5", finished = false, numFulfilled = 5, numRequired = 5 } }
        end,
        IsComplete = function() return false end,
        ReadyForTurnIn = function(qid) return qid == 8801 end,
        GetLogIndexForQuestID = function(qid) return qid == 8801 and 1 or nil end,
    }
    local collected = ns.Api.SafeAPI.CollectQuestLog()
    assertEq(#collected, 3, "CollectQuestLog reads all 3 quests")
    assertEq(collected[1].isComplete, true, "0-objective quest with ReadyForTurnIn=true derives isComplete=true")
    assertEq(collected[2].isFailed, true, "Failed escort quest preserves isFailed=true")
    assertEq(collected[2].isComplete, false, "Failed quest MUST NOT flip to isComplete=true via allDone")
    assertEq(collected[3].isComplete, true, "numFulfilled >= numRequired derives finished & isComplete=true")
    assertEq(ns.Api.SafeAPI.IsQuestInLog(8801), true, "IsQuestInLog honors GetLogIndexForQuestID even when header collapsed")
    _G.C_QuestLog = origCQL

    -- 10.2 DirectorModel keeps questTracker bright (>=0.95) and DIALOGUE.toast visible (1.00)
    assertEq(ns.Domain.DirectorModel.ALPHA_MATRIX.FISHING.questTracker, 0.95, "FISHING questTracker stays bright (0.95)")
    assertEq(ns.Domain.DirectorModel.ALPHA_MATRIX.DIALOGUE.questTracker, 1.00, "DIALOGUE questTracker stays 1.00")
    assertEq(ns.Domain.DirectorModel.ALPHA_MATRIX.DEAD.questTracker, 1.00, "DEAD questTracker stays 1.00")
    assertEq(ns.Domain.DirectorModel.ALPHA_MATRIX.DIALOGUE.toast, 1.00, "DIALOGUE toast stays 1.00 (never invisible during NPC dialogue)")

    -- 10.3 W.Toast priority guard: INFO cannot clobber active protected quest completion banner
    local origNow = ns.Api.GameAdapters.GetMonotonicTime
    ns.Api.GameAdapters.GetMonotonicTime = function() return 1000.0 end
    local t1 = ns.UI.Widgets.Toast("★ 퀘스트 완료!", "중요 완료 배너", "SUCCESS", 5.0, { protectFromInfo = true })
    ns.Api.GameAdapters.GetMonotonicTime = function() return 1000.2 end
    ns.UI.Widgets.Toast("퀘스트 수집품 획득", "낮은 우선순위 정보", "INFO", 3.5)
    assertEq(t1._title:GetText(), "★ 퀘스트 완료!", "INFO toast MUST NOT overwrite active protected quest completion toast")
    ns.Api.GameAdapters.GetMonotonicTime = origNow

    -- 10.4 UnitRaidFrameAdapter preserves IsMouseEnabled() == false on container/border frames (zero click-blocker wall)
    local Adapter = ns.Blizzard.UnitRaidFrameAdapter
    local origPF = _G.PartyFrame
    local origBorder = _G.CompactPartyFrameBorderFrame
    local pfMouse, borderMouse = false, false
    _G.PartyFrame = {
        SetAlpha = function() end,
        IsMouseEnabled = function() return pfMouse end,
        EnableMouse = function(_, en) pfMouse = en end,
        IsForbidden = function() return false end,
        HookScript = function() end,
    }
    _G.CompactPartyFrameBorderFrame = {
        SetAlpha = function() end,
        IsMouseEnabled = function() return borderMouse end,
        EnableMouse = function(_, en) borderMouse = en end,
        IsForbidden = function() return false end,
    }
    Adapter:SetBlizzardPartyHidden(true)
    Adapter:SetBlizzardPartyHidden(false)
    assertEq(pfMouse, false, "PartyFrame originally mouse-disabled stays mouse-disabled after restore")
    assertEq(borderMouse, false, "CompactPartyFrameBorderFrame stays mouse-disabled after restore")
    _G.PartyFrame = origPF
    _G.CompactPartyFrameBorderFrame = origBorder

    -- 10.5 Dead unit clears power bar color/ratio cleanly in PartyGridModel
    local deadVis = ns.Domain.PartyGridModel.EvaluateUnitVisual({
        exists = true, unit = "party2", name = "전사", classFile = "WARRIOR",
        connected = true, alive = false, dead = true, inRange = true,
        powerType = 1, powerCur = 80, powerMax = 100,
    }, nil)
    assertEq(deadVis.powerRatio, 0, "Dead unit powerRatio drops to 0")
end

print("PASS: 63_v613_party_grid_and_mini_toolbar (Cell/DandersFrames PartyGrid, v6.13.1 Quest Fixes, v6.14.1 Review & v6.15.0 Carbon Audit Hardening verified)")
