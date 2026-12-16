-- Module: Features/Bootstrap.lua
-- Responsibility: Wires v2 declarative schemas, L2 Command Hub (4 pages), Phase 2A modules, lifecycle events, and /fs2 + /way2 commands.
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}

local pairs = pairs
local string_match = string.match
local string_lower = string.lower

local MAX_TAINT_KEYS = 200

-- Strangler Fig: declarative schemas extracted to Features/Boot/Schemas.lua
local DEFAULT_SCHEMAS = (ns.Features.Boot and ns.Features.Boot.DEFAULT_SCHEMAS) or {}

local Bootstrap = {
    initialized = false,
}
ns.Features.Bootstrap = Bootstrap

local function ApplyTrackerModeSafely(requestedMode)
    ns.Blizzard.ObjectiveTrackerAdapter:ApplyMode(requestedMode or "hide")
end

local function RecordTaintEvent(kind, addonName, funcName)
    if not ns.Api.ProfileStore:CanWrite() then
        return
    end
    local diag = ns.Api.ProfileStore.db.v2.diagnostics
    local a = ns.Api.SafeAPI.IsSecret(addonName) and "SECRET" or tostring(addonName or "UNKNOWN")
    local f = ns.Api.SafeAPI.IsSecret(funcName) and "SECRET" or tostring(funcName or "UNKNOWN")
    local k = kind .. ":" .. a .. ":" .. f
    diag.taintTotal = (diag.taintTotal or 0) + 1
    if diag.taintCounts[k] ~= nil then
        diag.taintCounts[k] = diag.taintCounts[k] + 1
    else
        local keyCount = 0
        for _ in pairs(diag.taintCounts) do
            keyCount = keyCount + 1
        end
        if keyCount < MAX_TAINT_KEYS then
            diag.taintCounts[k] = 1
        end
    end
end

function Bootstrap:Init()
    if self.initialized then
        return
    end

    ns.Api.ProfileStore:RegisterSchema(DEFAULT_SCHEMAS)
    ns.Api.ProfileStore:Init()
    -- v6.10.5: One-time default migration enabling party quest completion announce.
    -- Upgrades legacy default (false) to true without clobbering Raid/Minimal silence profiles;
    -- burns migration flag ONLY after Set succeeds.
    if ns.Api.ProfileStore:CanWrite() and ns.Api.ProfileStore:GetState("v6105QuestAnnounceDefaultMigrated") ~= true then
        local cur = ns.Api.ProfileStore:Get("social", "questAnnounceParty")
        local isSilentPreset = (cur == false)
            and (ns.Api.ProfileStore:Get("ui", "showWorldMapPins") == false)
            and (ns.Api.ProfileStore:Get("profession", "showFishingCard") == false)
        local ok = true
        if (cur == nil) or (cur == false and not isSilentPreset) then
            ok = ns.Api.ProfileStore:Set("social", "questAnnounceParty", true)
        end
        if ok then
            ns.Api.ProfileStore:SetState("v6105QuestAnnounceDefaultMigrated", true)
        end
    end
    -- v6.13.0: One-time migration switching default from text PartyStatusHud table to independent Cell/IRF3 PartyGridHud
    if ns.Api.ProfileStore:CanWrite() and ns.Api.ProfileStore:GetState("v6130PartyGridDefaultMigrated") ~= true then
        local ok1 = ns.Api.ProfileStore:Set("social", "showPartyStatusHud", false)
        local ok2 = ns.Api.ProfileStore:Set("combat", "showPartyGrid", true)
        if ok1 and ok2 then
            ns.Api.ProfileStore:SetState("v6130PartyGridDefaultMigrated", true)
        end
    end
    -- v6.13.1: One-time migration keeping Quest Tracker at full 100% brightness in combat by default
    if ns.Api.ProfileStore:CanWrite() and ns.Api.ProfileStore:GetState("v6131QuestBrightnessMigrated") ~= true then
        if ns.Api.ProfileStore:Set("quest", "combatFade", false) then
            ns.Api.ProfileStore:SetState("v6131QuestBrightnessMigrated", true)
        end
    end
    -- v6.13.2: One-time migration moving PartyGridHud from old y=-134 (collided with QuickDock) to clean y=-236
    if ns.Api.ProfileStore:CanWrite() and ns.Api.ProfileStore:GetState("v6132PartyGridAnchorMigrated") ~= true then
        local savedPg = ns.Api.ProfileStore:GetLayout("partyGridHud")
        if type(savedPg) == "table" and savedPg.point == "TOPLEFT" and savedPg.x == 24 and savedPg.y == -134 then
            ns.Api.ProfileStore:SetLayout("partyGridHud", nil)
        end
        ns.Api.ProfileStore:SetState("v6132PartyGridAnchorMigrated", true)
    end
    -- Phase 1 (C7): Recover any crash-interrupted CVar mutations before mounting features
    ns.Api.ProfileStore:RestoreCvarJournal(function(k, fn)
        return ns.Secure.CombatQueue:RunOrDefer(k, fn)
    end)

    -- Phase 4 (Coexistence Resolve - must precede Secure/UI/Feature mount)
    if ns.Bridges and ns.Bridges.BridgeHost then
        if ns.Bridges.Baganator then
            ns.Bridges.Baganator:SetProviders({
                badge = function(itemID)
                    if ns.Features.TooltipEnhanceModule then
                        if ns.Features.TooltipEnhanceModule.bisIndex and ns.Features.TooltipEnhanceModule.bisIndex[itemID] then
                            return { text = "BiS", r = 0.33, g = 0.83, b = 0.42 }
                        end
                        if ns.Features.TooltipEnhanceModule.profMatIndex and ns.Features.TooltipEnhanceModule.profMatIndex[itemID] then
                            return { text = "재료", r = 0.90, g = 0.76, b = 0.36 }
                        end
                    end
                    return nil
                end,
                cheapAction = function()
                    if ns.Features.MerchantModule then
                        ns.Features.MerchantModule:PrintCheapestItems()
                    end
                end,
            })
        end
        if ns.Bridges.DialogueUI then
            ns.Bridges.DialogueUI:SetProviders({
                evaluator = function(itemLink)
                    local itemID = tonumber(string_match(itemLink or "", "item:(%d+)"))
                    if itemID and ns.Features.TooltipEnhanceModule and ns.Features.TooltipEnhanceModule.bisIndex then
                        local bis = ns.Features.TooltipEnhanceModule.bisIndex[itemID]
                        if bis then
                            return true, "ForeverSuite BiS: " .. tostring(bis)
                        end
                    end
                    return false, nil
                end,
                translator = function(questID)
                    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
                    local qt = packs and packs.quest_tips and packs.quest_tips.entries
                    if type(qt) == "table" then
                        for i = 1, #qt do
                            local rec = qt[i]
                            if rec and rec.questID == questID and type(rec.title) == "string" and rec.title ~= "" then
                                return { title = rec.title, description = rec.note }
                            end
                        end
                    end
                    return nil
                end,
            })
        end
        if ns.Bridges.Spoken and ns.Api.GameAdapters and type(ns.Api.GameAdapters.SetAudioDuckPredicate) == "function" then
            ns.Api.GameAdapters.SetAudioDuckPredicate(function(isSurvivalAlert)
                return ns.Bridges.Spoken:ShouldDuckAudio(isSurvivalAlert)
            end)
        end
        local bridgeOverrides = ns.Api.ProfileStore:GetState("bridgeOverrides")
        ns.Bridges.BridgeHost:SetScheduler(ns.Api.GameAdapters.RunAfter)
        ns.Bridges.BridgeHost:ResolveAll(bridgeOverrides, {
            playerClass = ns.Api.GameAdapters.GetPlayerClass(),
        })
    end

    if ns.UI and ns.UI.Tokens and type(ns.UI.Tokens.SetTheme) == "function" then
        ns.UI.Tokens.SetTheme(ns.Api.ProfileStore:Get("ui", "uiTheme") or "gold")
        if type(ns.UI.Tokens.SetBrightness) == "function" then
            ns.UI.Tokens.SetBrightness(
                ns.Api.ProfileStore:Get("ui", "textureBrightness"),
                ns.Api.ProfileStore:Get("ui", "goldBrightness")
            )
        end
    end
    if ns.UI and ns.UI.Motion and type(ns.UI.Motion.SetReducedMotion) == "function" then
        ns.UI.Motion.SetReducedMotion(ns.Api.ProfileStore:Get("ui", "reducedMotion") == true)
    end

    -- Register L2 Command Hub workspace pages (v3.0 4-Group Unified Hub; Home is default landing)
    ns.UI.CommandHub:RegisterPage(ns.Features.HomePage)
    ns.UI.CommandHub:RegisterPage(ns.Features.PartyFinderPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.QuestGuidePage)
    ns.UI.CommandHub:RegisterPage(ns.Features.DungeonBrowserPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.BiSBrowserPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.CodexPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.ProfessionPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.GoldGuidePage)
    ns.UI.CommandHub:RegisterPage(ns.Features.UtilitiesPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.LedgerPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.SettingsPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.FontsPage)
    ns.UI.CommandHub:RegisterPage(ns.Features.DiagnosticsPage)

    ns.Blizzard.WorldMapAdapter:Init()

    local mode = ns.Api.ProfileStore:Get("quest", "defaultTrackerMode") or "hide"
    ApplyTrackerModeSafely(mode)

    local function RefreshAllHuds()
        ns.Features.QuestTrackerView:RefreshLive()
        ns.Features.CombatHudPack:RefreshAll()
        ns.Features.ThreatMeterHud:Refresh()
        ns.Features.FishingCardHud:Refresh()
        ns.Features.NavigationHud:Refresh()
        ns.Features.CombatAssistHud:Refresh()
        ns.Features.EncounterTimerHud:Refresh()
        ns.Features.StatusPillHud:ApplyVisibility()
        if ns.Features.CursorTrailHud then
            ns.Features.CursorTrailHud:ApplyVisibility()
        end
        if ns.Features.ProcCooldownHud then
            ns.Features.ProcCooldownHud:RefreshProcs()
            ns.Features.ProcCooldownHud:RefreshCooldowns()
        end
        if ns.Features.QuickDockHud and type(ns.Features.QuickDockHud.ApplyVisibility) == "function" then
            ns.Features.QuickDockHud:ApplyVisibility()
        end
        if ns.Features.ChatToolsModule and type(ns.Features.ChatToolsModule.RefreshChannelBar) == "function" then
            ns.Features.ChatToolsModule:RefreshChannelBar()
        end
        if ns.Features.RaidFrameSuite and type(ns.Features.RaidFrameSuite.RenderTargetedCasts) == "function" then
            ns.Features.RaidFrameSuite:RenderTargetedCasts()
        end
        if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.SyncLayout) == "function" then
            ns.Features.PartyGridHud:SyncLayout()
        end
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnInstanceChanged) == "function" then
            ns.Features.DungeonBrowserPage:OnInstanceChanged()
        end
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.SyncTargetQuestPillAnchor) == "function" then
            ns.Features.TooltipEnhanceModule:SyncTargetQuestPillAnchor()
        end
        if ns.Features.BagWatchHud and type(ns.Features.BagWatchHud.Refresh) == "function" then
            ns.Features.BagWatchHud:Refresh()
        end
        ns.UI.HudLayout:ApplyAllVisibilityOverrides()
    end

    ns.Api.EventBus:Subscribe("hud:layout_locked", RefreshAllHuds)
    ns.Api.EventBus:Subscribe("hud:visibility_changed", RefreshAllHuds)

    ns.Api.EventBus:Subscribe("hud:layout_unlocked", function()
        if ns.Secure and ns.Secure.FishingCastButton and type(ns.Secure.FishingCastButton.SyncDock) == "function" then
            ns.Secure.FishingCastButton:SyncDock(ns.Features.FishingCardHud and ns.Features.FishingCardHud.card, false, nil)
        end
        if ns.Secure and ns.Secure.FishingCastButton and type(ns.Secure.FishingCastButton.SyncExtraOpenButton) == "function" then
            ns.Secure.FishingCastButton:SyncExtraOpenButton(ns.Features.FishingCardHud and ns.Features.FishingCardHud.card, false, nil)
        end
    end)
    ns.Api.EventBus:Subscribe("setting:changed", function(sec, key, val)
        if sec == "quest" and key == "defaultTrackerMode" then
            ns.Api.ProfileStore:SetState("userExplicitTrackerMode", true)
            ApplyTrackerModeSafely(val)
        elseif sec == "quest" and (key == "groupMode" or key == "zoneSortMode" or key == "questSortMode" or key == "currentZoneOnly" or key == "trackerMinimized" or key == "trackerLocked" or key == "compactMode") then
            ns.Features.QuestTrackerView:RefreshLive()
        elseif sec == "quest" and key == "combatFade" then
            ns.Features.QuestTrackerView:UpdateCombatVisuals()
            if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.ApplyQuickLootPinStyle) == "function" then
                ns.Features.DungeonBrowserPage:ApplyQuickLootPinStyle()
            end
        elseif sec == "quest" and key == "proximityAlerts" then
            ns.Features.QuestExtraModule:SyncProximityTicker()
        elseif sec == "ui" and key == "uiTheme" then
            if ns.UI and ns.UI.Tokens and type(ns.UI.Tokens.SetTheme) == "function" then
                ns.UI.Tokens.SetTheme(val)
            end
        elseif sec == "ui" and (key == "textureBrightness" or key == "goldBrightness") then
            if ns.UI and ns.UI.Tokens and type(ns.UI.Tokens.SetBrightness) == "function" then
                ns.UI.Tokens.SetBrightness(
                    ns.Api.ProfileStore:Get("ui", "textureBrightness"),
                    ns.Api.ProfileStore:Get("ui", "goldBrightness")
                )
            end
        elseif sec == "ui" and key == "reducedMotion" then
            if ns.UI and ns.UI.Motion and type(ns.UI.Motion.SetReducedMotion) == "function" then
                ns.UI.Motion.SetReducedMotion(val == true)
            end
        elseif sec == "ui" and key == "showHuds" then
            if val == false then
                ns.UI.HudLayout:ApplyAllVisibilityOverrides()
            else
                RefreshAllHuds()
            end
        elseif sec == "ui" and key == "hudScale" then
            ns.UI.HudLayout:ApplyAllScales()
        elseif sec == "ui" and key == "hubScale" then
            if ns.UI and ns.UI.CommandHub then
                ns.Api.ProfileStore:SetState("hubScale", val)
                ns.UI.CommandHub:FitScaleToViewport(ns.UI.CommandHub.window)
            end
        elseif sec == "ui" and key == "showStatusPill" then
            ns.Features.StatusPillHud:ApplyVisibility()
        elseif sec == "ui" and key == "showQuickDock" then
            ns.Features.QuickDockHud:ApplyVisibility()
        elseif sec == "ui" and (key == "showWorldMapOverlay" or key == "showWorldMapPins" or key == "worldMapPreset" or key == "worldMapQuestLevelFilter" or key == "worldMapClickNav" or key == "worldMapReveal" or key == "worldMapHeatmap" or key == "worldMapPetHeatmap" or key == "worldMapFishingPools" or key == "showLoreBookPins") then
            ns.Features.WorldMapOverlay:InvalidatePinCache()
            ns.Features.WorldMapOverlay:SyncHeaderHint()
            ns.Features.WorldMapOverlay:ApplyVisibility()
        elseif sec == "ui" and key == "showBagWatchHud" then
            if ns.Features.BagWatchHud and type(ns.Features.BagWatchHud.Refresh) == "function" then
                ns.Features.BagWatchHud:Refresh()
            end
        elseif sec == "ui" and key == "enhanceTooltips" then
            if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.RefreshTargetQuestPill) == "function" then
                ns.Features.TooltipEnhanceModule:RefreshTargetQuestPill()
            end
        elseif sec == "ui" and key == "showDungeonQuickLoot" then
            if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnInstanceChanged) == "function" then
                ns.Features.DungeonBrowserPage:OnInstanceChanged()
            end
        elseif sec == "ui" and key == "dungeonLootFilterMode" then
            if ns.Features.DungeonBrowserPage then
                ns.Features.DungeonBrowserPage.quickLootDropFilter = val
                if type(ns.Features.DungeonBrowserPage.RefreshQuickLootHud) == "function" then
                    ns.Features.DungeonBrowserPage:RefreshQuickLootHud(false)
                end
            end
        elseif sec == "ui" and key == "showMinimapButton" then
            ns.Features.MinimapButton:ApplyVisibility()
        elseif sec == "ui" and (key == "showCursorRing" or key == "cursorStyle" or key == "cursorCombatOnly" or key == "cursorColor" or key == "cursorSize" or key == "cursorAlpha") then
            ns.Features.CursorTrailHud:ApplyVisibility()
        elseif sec == "ui" and (key == "navArrowStyle" or key == "navDistanceUnit") then
            ns.Features.NavigationHud:Refresh()
        elseif sec == "ui" and key == "showScreenClock" then
            ns.Features.CombatHudPack:RefreshClock()
        elseif sec == "ui" and (key == "fontPreset" or key == "fontOutline") then
            ns.Features.FontsPage:ApplySavedFonts()
        elseif sec == "social" and key == "showChatButtons" then
            ns.Features.ChatToolsModule:RefreshChannelBar()
        elseif sec == "social" and (key == "showPartyStatusHud" or key == "partyStatusCombatCollapse") then
            if ns.Features.PartyStatusHud then
                ns.Features.PartyStatusHud:Refresh()
            end
        elseif sec == "combat" and key == "showThreatMeter" then
            ns.Features.ThreatMeterHud:Refresh()
        elseif sec == "combat" and key == "showEncounterTimer" then
            ns.Features.EncounterTimerHud:Refresh()
        elseif sec == "combat" and (key == "showProcAlerts" or key == "showSkillCooldowns") then
            ns.Features.ProcCooldownHud:RefreshProcs()
            ns.Features.ProcCooldownHud:RefreshCooldowns()
        elseif sec == "combat" and (key == "showComboHud" or key == "showRangeHud" or key == "showShortBuffHud") then
            ns.Features.CombatHudPack:RefreshAll()
        elseif sec == "combat" and (key == "showPartyGrid" or key == "partyGridOrientation"
            or key == "partyGridHideBlizzard" or key == "partyGridShowToolbar")
        then
            if ns.Features.PartyGridHud then
                ns.Features.PartyGridHud:SyncLayout()
            end
        elseif sec == "combat" and (key == "partyGridShowHealPredict" or key == "partyGridLockMana") then
            if ns.Features.PartyGridHud then
                ns.Features.PartyGridHud:RefreshVisuals(false)
            end
        elseif sec == "combat" and key == "partyGridClickCast" then
            if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.SyncClickCastBindings) == "function" then
                ns.Features.PartyGridHud:SyncClickCastBindings()
            end
        elseif sec == "combat" and key == "showConsumablesBar" then
            if ns.Features.ConsumablesBarHud and type(ns.Features.ConsumablesBarHud.Refresh) == "function" then
                ns.Features.ConsumablesBarHud:Refresh()
            end
        elseif sec == "combat" and (key == "enhanceUnitRaidFrames" or key == "raidLowHealthGlow" or key == "raidFullHpFade"
            or key == "raidRangeFade" or key == "playerDispelGlow" or key == "targetCombatIcon" or key == "personalTargetedCastAlert"
            or key == "raidPartyBuffMissing" or key == "raidPartyDispelAlert" or key == "raidPartyStatusTags" or key == "raidPartyCornerAuras"
            or key == "raidPartyClassAccent" or key == "raidPartyHealthPct")
        then
            if ns.Features.RaidFrameSuite then
                ns.Features.RaidFrameSuite:RefreshAll()
            end
        elseif sec == "combat" then
            ns.Features.CombatAssistHud:Refresh()
        elseif sec == "profession" and (key == "showFishingCard" or key == "fishingDoubleClick" or key == "fishingInteractKey") then
            ns.Features.FishingCardHud:Refresh()
        elseif sec == "profession" and key == "gatheringTrackAlert" then
            ns.Features.TrackingSwitcher:CheckMissingTrackingAlert(false)
        elseif sec == "profession" and key == "autoCycleTracking" then
            ns.Features.TrackingSwitcher:SyncAutoCycle()
        elseif sec == "qol" and key == "captureLuaErrors" then
            ns.Features.DiagnosticsPage:InstallErrorCaptureIfEnabled()
        elseif sec == "qol" and key == "corpseGuide" then
            ns.Features.CorpseGuideModule:Refresh()
        elseif sec == "qol" and key == "maxCameraZoom" then
            ns.Features.QoLModule:ApplyCameraZoomIfEnabled()
        elseif sec == "qol" and key == "mailboxSafeOpen" then
            if ns.Features.MailboxModule then ns.Features.MailboxModule:Refresh() end
        end
    end)

    -- Initialize L0/L1 HUDs & Zero-Taint adapters
    ns.Features.QuestTrackerView:Init()
    ns.Features.QuestTrackerView:RefreshLive()
    ns.Features.WorldMapOverlay:Init()
    ns.Features.StatusPillHud:Init()
    ns.Features.NavigationHud:Init()
    ns.Features.NavigationHud:SyncSuperTrackedQuest(false)
    ns.Features.CombatAssistHud:Init()
    ns.Features.CombatAssistHud:Refresh()
    ns.Features.ThreatMeterHud:Init()
    ns.Features.CursorTrailHud:Init()
    ns.Features.CombatHudPack:Init()
    if ns.Features.RaidFrameSuite then
        ns.Features.RaidFrameSuite:Init()
    end
    if ns.Features.PartyStatusHud then
        ns.Features.PartyStatusHud:Init()
        ns.Features.PartyStatusHud:Refresh()
    end
    if ns.Features.PartyGridHud then
        ns.Features.PartyGridHud:Init()
        ns.Features.PartyGridHud:SyncLayout()
        if type(ns.Features.PartyGridHud.SyncClickCastBindings) == "function" then
            ns.Features.PartyGridHud:SyncClickCastBindings()
        end
    end
    if ns.Features.ConsumablesBarHud and type(ns.Features.ConsumablesBarHud.Init) == "function" then
        ns.Features.ConsumablesBarHud:Init()
    end
    if ns.Features.WorldBuffModule and type(ns.Features.WorldBuffModule.Init) == "function" then
        ns.Features.WorldBuffModule:Init()
    end
    ns.Features.ProcCooldownHud:Init()
    ns.Features.EncounterTimerHud:Init()
    ns.Features.EncounterTimerHud:OnZoneOrInstanceChanged()
    ns.Features.FishingCardHud:Init()
    ns.Features.FishingCardHud:Refresh()
    if ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.Init) == "function" then
        ns.Features.FishingPoolRadar:Init()
    end
    if ns.Bridges and ns.Bridges.Spoken and type(ns.Bridges.Spoken.OnPlaybackChange) == "function" then
        ns.Bridges.Spoken:OnPlaybackChange(function(isPlaying)
            if ns.Features.FishingCardHud and type(ns.Features.FishingCardHud.OnSpokenPlaybackChanged) == "function" then
                ns.Features.FishingCardHud:OnSpokenPlaybackChanged(isPlaying)
            end
        end)
    end
    ns.Features.QuickDockHud:Init()
    ns.Features.MinimapButton:Init()
    ns.Features.TooltipEnhanceModule:Init()
    ns.Features.ChatToolsModule:Init()
    ns.Features.QuestExtraModule:Init()
    ns.Features.DiagnosticsPage:InstallErrorCaptureIfEnabled()
    ns.Features.AutoGreetingModule:OnEnterWorld()
    ns.Features.FontsPage:ApplySavedFonts()
    ns.Features.LedgerPage:SyncFromPlayerMoney()
    ns.Features.UtilitiesPage:LoadSavedGdkp()
    ns.Features.UtilitiesPage:LoadSavedBookmarks()
    ns.Features.UtilitiesPage:RecordCurrentCharacter()
    ns.Features.TradeLogModule:LoadSaved()
    ns.Features.TradeLogModule:ResetFarm()
    ns.Features.QuestAnnounceModule:OnQuestLogUpdate()
    ns.Features.DungeonBrowserPage:OnInstanceChanged()
    ns.Features.QoLModule:ResetSessionXP()
    ns.Features.QoLModule:ApplyCameraZoomIfEnabled()
    ns.Features.CharacterDockPanel:Init()

    -- Phase 3: Wire Director 5-State Morphing non-secure HUD channels, scheduler & live signal sync
    local directorInDialogue = false
    local function CollectDirectorSignals(combatOverride)
        local inCombat
        if combatOverride == nil then
            inCombat = ns.Api.SafeAPI.InCombat() and true or false
        else
            inCombat = combatOverride == true
        end
        return {
            isEditOverride  = (ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()) and true or false,
            inCombat        = inCombat,
            isDeadOrGhost   = ns.Api.GameAdapters.IsPlayerDeadOrGhost() == true,
            isFeignDeath    = (ns.Api.GameAdapters.IsPlayerFeignDeath and ns.Api.GameAdapters.IsPlayerFeignDeath()) and true or false,
            hasFishingPole  = (
                (ns.Api.GameAdapters.IsFishingPoleEquipped and ns.Api.GameAdapters.IsFishingPoleEquipped())
                or (ns.Features.FishingCardHud and ns.Features.FishingCardHud.pinned == true)
            ) and true or false,
            isFishingPinned = (ns.Features.FishingCardHud and ns.Features.FishingCardHud.pinned == true) and true or false,
            isMounted       = (ns.Api.GameAdapters.IsPlayerMounted and ns.Api.GameAdapters.IsPlayerMounted()) and true or false,
            isDialogueShown = directorInDialogue == true,
        }
    end
    local function SyncDirectorState(combatOverride, forceImmediate)
        if not (ns.UI and ns.UI.Director) then return end
        ns.UI.Director:ApplySignals(CollectDirectorSignals(combatOverride), forceImmediate)
    end
    if ns.UI and ns.UI.Director then
        ns.UI.Director:SetScheduler(ns.Api.GameAdapters.RunAfter)
        ns.UI.Director:SetSignalProvider(function() return CollectDirectorSignals(nil) end)
        if ns.Features.QuestTrackerView.container then ns.UI.Director:RegisterChannel("questTracker", ns.Features.QuestTrackerView.container) end
        if ns.Features.NavigationHud.card then ns.UI.Director:RegisterChannel("navArrow", ns.Features.NavigationHud.card) end
        if ns.Features.FishingCardHud.card then ns.UI.Director:RegisterChannel("fishingCard", ns.Features.FishingCardHud.card) end
        if ns.Features.StatusPillHud.card then ns.UI.Director:RegisterChannel("statusPill", ns.Features.StatusPillHud.card) end
        if ns.Features.CombatAssistHud.strip then ns.UI.Director:RegisterChannel("combatAssist", ns.Features.CombatAssistHud.strip) end
        if ns.Features.ChatToolsModule and ns.Features.ChatToolsModule.channelBar then
            ns.UI.Director:RegisterChannel("chatQuickBar", ns.Features.ChatToolsModule.channelBar)
        end
        if ns.Blizzard and ns.Blizzard.ChatFrameAdapter and ns.Blizzard.ChatFrameAdapter.primaryBackdrop then
            ns.UI.Director:RegisterChannel("chatBackdrop", ns.Blizzard.ChatFrameAdapter.primaryBackdrop)
        end
        SyncDirectorState(nil, true)
    end

    -- Lifecycle & Feature event wiring (Strangler Fig: Features/Boot/Events.lua)
    if ns.Features.Boot and type(ns.Features.Boot.WireEvents) == "function" then
        ns.Features.Boot.WireEvents({
            applyTrackerMode = ApplyTrackerModeSafely,
            recordTaint = RecordTaintEvent,
            syncDirector = SyncDirectorState,
            setDialogue = function(flag) directorInDialogue = flag == true end,
        })
    end

    -- Slash command registration (Strangler Fig: Features/Boot/Slash.lua)
    if ns.Features.Boot and type(ns.Features.Boot.RegisterSlashCommands) == "function" then
        ns.Features.Boot.RegisterSlashCommands(SyncDirectorState)
    end

    self.initialized = true
end

_G.ForeverSuite = ns
_G.ForeverSuiteV2 = ns

ns.Api.EventBus:OnEvent("v2:boot", "PLAYER_LOGIN", function()
    Bootstrap:Init()
end)
