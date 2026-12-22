-- Module: Features/Boot/Events.lua
-- Responsibility: Wires lifecycle & feature EventBus subscriptions (extracted from Bootstrap.lua via Strangler Fig).
-- Layer: Features
local _, ns = ...
ns.Features = ns.Features or {}
ns.Features.Boot = ns.Features.Boot or {}

local type = type
local pcall = pcall

local function ReportStepError(err)
    local getter = _G.geterrorhandler
    if type(getter) == "function" then
        local okGet, handler = pcall(getter)
        if okGet and type(handler) == "function" then
            pcall(handler, err)
        end
    end
end

local function SafeStep(fn, ...)
    if type(fn) ~= "function" then return end
    local ok, err = pcall(fn, ...)
    if not ok then
        ReportStepError(err)
    end
end

local function RefreshHomeIfVisible()
    if ns.UI and ns.UI.CommandHub and ns.UI.CommandHub.activePageId == "home"
        and ns.UI.CommandHub.window and type(ns.UI.CommandHub.window.IsShown) == "function"
        and ns.UI.CommandHub.window:IsShown()
        and ns.Features.HomePage and type(ns.Features.HomePage.OnShow) == "function"
    then
        ns.Features.HomePage:OnShow()
    end
end

function ns.Features.Boot.WireEvents(ctx)
    local ApplyTrackerModeSafely = ctx.applyTrackerMode
    local RecordTaintEvent = ctx.recordTaint
    local SyncDirectorState = ctx.syncDirector
    local SetDialogueFlag = ctx.setDialogue

    local RAID_COEX_ADDONS = {
        DandersFrames = true,
        BetterBlizzFrames = true,
        Grid2 = true,
        VuhDo = true,
        Cell = true,
        InvenRaidFrames3 = true,
        InvenUnitFrames = true,
        ElvUI = true,
        BigWigs = true,
        ["DBM-Core"] = true,
    }
    ns.Api.EventBus:OnEvent("v2:addonLoaded", "ADDON_LOADED", function(_, addonName)
        if ns.Bridges and ns.Bridges.BridgeHost and type(addonName) == "string" then
            ns.Bridges.BridgeHost:OnAddonLoaded(addonName)
        end
        if type(addonName) == "string" and RAID_COEX_ADDONS[addonName] then
            if ns.Features.RaidFrameSuite and type(ns.Features.RaidFrameSuite.RefreshAll) == "function" then
                ns.Features.RaidFrameSuite:RefreshAll()
            end
            if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.SyncLayout) == "function" then
                ns.Features.PartyGridHud:SyncLayout()
            end
        end
        if addonName == "FarmHud" and ns.Features.FishingPoolRadar and ns.Features.FishingPoolRadar.farmHudActive then
            ns.Features.FishingPoolRadar:RestoreFarmHudOverlay(true)
        end
        if (addonName == "Clique" or addonName == "Clicked" or addonName == "Cell")
            and ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.SyncClickCastBindings) == "function"
        then
            ns.Features.PartyGridHud:SyncClickCastBindings()
        end
        ns.Blizzard.WorldMapAdapter:Init()
        ApplyTrackerModeSafely(ns.Api.ProfileStore:Get("quest", "defaultTrackerMode") or "hide")
    end)

    ns.Api.EventBus:OnEvent("v2:enterWorld", "PLAYER_ENTERING_WORLD", function()
        if ns.Api.Compat121 then SafeStep(ns.Api.Compat121.Reset, ns.Api.Compat121) end
        if ns.Api.GameAdapters then SafeStep(ns.Api.GameAdapters.ResetHealPredictionCapability) end
        if ns.Features.TooltipEnhanceModule then SafeStep(ns.Features.TooltipEnhanceModule.InvalidateEquippedGearCache, ns.Features.TooltipEnhanceModule) end
        SafeStep(function()
            ApplyTrackerModeSafely(ns.Api.ProfileStore:Get("quest", "defaultTrackerMode") or "hide")
        end)
        if ns.Features.EncounterTimerHud then SafeStep(ns.Features.EncounterTimerHud.OnZoneOrInstanceChanged, ns.Features.EncounterTimerHud) end
        if ns.Features.RaidFrameSuite then SafeStep(ns.Features.RaidFrameSuite.OnEnterWorld, ns.Features.RaidFrameSuite) end
        if ns.Features.PartyStatusHud then SafeStep(ns.Features.PartyStatusHud.Refresh, ns.Features.PartyStatusHud) end
        if ns.Features.PartyGridHud then SafeStep(ns.Features.PartyGridHud.SyncLayout, ns.Features.PartyGridHud) end
        if ns.Features.QuickDockHud then SafeStep(ns.Features.QuickDockHud.SyncPartyAvoidance, ns.Features.QuickDockHud) end
        if ns.Features.DungeonBrowserPage then SafeStep(ns.Features.DungeonBrowserPage.OnInstanceChanged, ns.Features.DungeonBrowserPage) end
        if ns.Features.InstanceTrackerModule then SafeStep(ns.Features.InstanceTrackerModule.OnZoneChanged, ns.Features.InstanceTrackerModule) end
        if ns.Features.ConsumablesBarHud then SafeStep(ns.Features.ConsumablesBarHud.Refresh, ns.Features.ConsumablesBarHud) end
        if ns.Features.ThreatMeterHud then SafeStep(ns.Features.ThreatMeterHud.Refresh, ns.Features.ThreatMeterHud) end
        if ns.Features.QoLModule then SafeStep(ns.Features.QoLModule.SyncSessionXP, ns.Features.QoLModule) end
        if ns.Features.AutoGreetingModule then SafeStep(ns.Features.AutoGreetingModule.OnEnterWorld, ns.Features.AutoGreetingModule) end
        if ns.Features.CharacterAssistModule then SafeStep(ns.Features.CharacterAssistModule.CheckTalents, ns.Features.CharacterAssistModule, false) end
        if ns.Features.UtilitiesPage then SafeStep(ns.Features.UtilitiesPage.RecordCurrentCharacter, ns.Features.UtilitiesPage) end
        if ns.Features.ProfessionPage then SafeStep(ns.Features.ProfessionPage.SyncAltCooldowns, ns.Features.ProfessionPage, true) end
        if ns.Features.TrackingSwitcher then
            SafeStep(ns.Features.TrackingSwitcher.CheckMissingTrackingAlert, ns.Features.TrackingSwitcher, false)
            SafeStep(ns.Features.TrackingSwitcher.SyncAutoCycle, ns.Features.TrackingSwitcher)
        end
        if ns.Features.NavigationHud then SafeStep(ns.Features.NavigationHud.SyncSuperTrackedQuest, ns.Features.NavigationHud, false) end
        if ns.Features.QuestExtraModule then SafeStep(ns.Features.QuestExtraModule.CheckQuestStarterDrops, ns.Features.QuestExtraModule) end
        SafeStep(SetDialogueFlag, false)
        SafeStep(SyncDirectorState, nil, true)
        SafeStep(RefreshHomeIfVisible)
    end)
    ns.Api.EventBus:OnEvent("v2:questWatchChanged", "QUEST_WATCH_LIST_CHANGED", function()
        ApplyTrackerModeSafely(ns.Api.ProfileStore:Get("quest", "defaultTrackerMode") or "hide")
    end)
    ns.Api.EventBus:OnEvent("v2:levelUpTracker", "PLAYER_LEVEL_UP", function()
        ns.Features.QuestTrackerView:RefreshLive()
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.InvalidatePinCache) == "function" then
            ns.Features.WorldMapOverlay:InvalidatePinCache()
        end
        RefreshHomeIfVisible()
    end)
    ns.Api.EventBus:OnEvent("v2:groupRoster", "GROUP_ROSTER_UPDATE", function()
        ns.Features.AutoGreetingModule:OnGroupRosterUpdate()
        if ns.Features.QuestAnnounceModule and type(ns.Features.QuestAnnounceModule.OnGroupRosterUpdate) == "function" then
            ns.Features.QuestAnnounceModule:OnGroupRosterUpdate()
        end
        if ns.Features.QuestExtraModule and type(ns.Features.QuestExtraModule.PrunePartyProgress) == "function" then
            ns.Features.QuestExtraModule:PrunePartyProgress()
        end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnGroupRosterUpdate()
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnGroupRosterUpdate()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:OnGroupRosterUpdate()
        end
        if ns.Features.QuickDockHud and type(ns.Features.QuickDockHud.SyncPartyAvoidance) == "function" then
            ns.Features.QuickDockHud:SyncPartyAvoidance()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:charPoints", "CHARACTER_POINTS_CHANGED", function()
        ns.Features.CharacterAssistModule:CheckTalents(false)
    end)
    ns.Api.EventBus:OnEvent("v2:questLog", "QUEST_LOG_UPDATE", function()
        ns.Features.QuestTrackerView:RefreshLive()
        ns.Features.QuestAnnounceModule:OnQuestLogUpdate()
        ns.Features.QuestExtraModule:CheckCollectionAlerts()
        ns.Features.QuestExtraModule:BroadcastPartyQuestSync(false)
        ns.Features.QuestExtraModule:SyncProximityTicker()
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.InvalidatePinCache) == "function" then
            ns.Features.WorldMapOverlay:InvalidatePinCache()
        end
        ns.Features.NavigationHud:OnQuestLogUpdate()
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.RefreshTargetQuestPill) == "function" then
            ns.Features.TooltipEnhanceModule:RefreshTargetQuestPill()
        end
    end)
    ns.Api.EventBus:OnEvent("v6:questWatchUpdate", "QUEST_WATCH_UPDATE", function()
        ns.Features.QuestTrackerView:RefreshLive()
        ns.Features.QuestAnnounceModule:OnQuestLogUpdate()
        ns.Features.QuestExtraModule:CheckCollectionAlerts()
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.RefreshTargetQuestPill) == "function" then
            ns.Features.TooltipEnhanceModule:RefreshTargetQuestPill()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:superTrack", "SUPER_TRACKING_CHANGED", function()
        ns.Features.QuestTrackerView:RefreshLive()
        ns.Features.NavigationHud:SyncSuperTrackedQuest(false)
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.InvalidatePinCache) == "function" then
            ns.Features.WorldMapOverlay:InvalidatePinCache()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:bags", "BAG_UPDATE_DELAYED", function()
        ns.Features.StatusPillHud:RefreshLive()
        ns.Features.ProfessionPage:RecordBagBankMaterials(false)
        ns.Features.QuestAnnounceModule:OnQuestLogUpdate()
        ns.Features.QuestExtraModule:CheckCollectionAlerts()
        if type(ns.Features.QuestExtraModule.CheckQuestStarterDrops) == "function" then
            ns.Features.QuestExtraModule:CheckQuestStarterDrops()
        end
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.RefreshTargetQuestPill) == "function" then
            ns.Features.TooltipEnhanceModule:RefreshTargetQuestPill()
        end
        if ns.Features.FishingCardHud and ns.Features.FishingCardHud.visible then
            ns.Features.FishingCardHud:Refresh()
        end
        if ns.Features.ConsumablesBarHud and type(ns.Features.ConsumablesBarHud.Refresh) == "function" then
            ns.Features.ConsumablesBarHud:Refresh()
        end
        if ns.Features.BagWatchHud and type(ns.Features.BagWatchHud.Refresh) == "function" then
            ns.Features.BagWatchHud:Refresh()
        end
    end)
    ns.Api.EventBus:OnEvent("v6:fishLoot", "CHAT_MSG_LOOT", function(_, msg)
        if ns.Api.SafeAPI.IsSecret(msg) then return end
        if ns.Features.TradeLogModule and type(ns.Features.TradeLogModule.OnLootMessage) == "function" then
            ns.Features.TradeLogModule:OnLootMessage(msg)
        end
        if ns.Features.LedgerPage and type(ns.Features.LedgerPage.OnLootChatMessage) == "function" then
            ns.Features.LedgerPage:OnLootChatMessage(msg)
        end
        if ns.Features.FishingCardHud and ns.Features.FishingCardHud.visible then
            ns.Features.FishingCardHud:OnLootMessage(msg)
        end
        if ns.Features.GearWishlistModule and type(ns.Features.GearWishlistModule.OnChatMsgLoot) == "function" then
            ns.Features.GearWishlistModule:OnChatMsgLoot(msg)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:fishCastSent", "UNIT_SPELLCAST_SENT", function(_, unit, _, castGUID, spellID)
        if ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.OnSpellCastSent) == "function" then
            ns.Features.FishingPoolRadar:OnSpellCastSent(unit, castGUID, spellID)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:fishChannelStart", "UNIT_SPELLCAST_CHANNEL_START", function(_, unit, castGUID, spellID)
        if ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.OnSpellChannelStart) == "function" then
            ns.Features.FishingPoolRadar:OnSpellChannelStart(unit, castGUID, spellID)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:logoutCleanup", "PLAYER_LOGOUT", function()
        if ns.Features.ProfessionPage then
            SafeStep(ns.Features.ProfessionPage.SyncAltCooldowns, ns.Features.ProfessionPage, false, true)
        end
        if ns.Secure and ns.Secure.FishingCastButton then
            SafeStep(ns.Secure.FishingCastButton.DisarmNow, ns.Secure.FishingCastButton)
            SafeStep(ns.Secure.FishingCastButton.SetInteractKeyOverride, ns.Secure.FishingCastButton, false)
        end
        if ns.Features.FishingCardHud then
            if ns.Features.FishingCardHud.soundBoost then
                SafeStep(ns.Features.FishingCardHud.ToggleSoundBoost, ns.Features.FishingCardHud, false)
            end
            if ns.Features.FishingCardHud.oneKeyInteract then
                SafeStep(ns.Features.FishingCardHud.ToggleOneKeyInteract, ns.Features.FishingCardHud, false)
            end
            if ns.Features.FishingCardHud.clickMoveGuarded then
                SafeStep(ns.Features.FishingCardHud.SyncClickMoveGuard, ns.Features.FishingCardHud, false)
            end
        end
        if ns.Features.FishingPoolRadar then
            SafeStep(ns.Features.FishingPoolRadar.RestoreFarmHudOverlay, ns.Features.FishingPoolRadar, true)
        end
        if ns.Features.ChatToolsModule then
            SafeStep(ns.Features.ChatToolsModule.SaveArchive, ns.Features.ChatToolsModule)
        end
    end)
    ns.Api.EventBus:OnEvent("v4:bankOpen", "BANKFRAME_OPENED", function()
        ns.Features.ProfessionPage:RecordBagBankMaterials(true)
    end)
    ns.Api.EventBus:OnEvent("v4:lootRoll", "START_LOOT_ROLL", function(_, rollID)
        ns.Features.DungeonBrowserPage:OnStartLootRoll(rollID)
    end)
    ns.Api.EventBus:OnEvent("v4:spellCd", "SPELL_UPDATE_COOLDOWN", function()
        ns.Features.ProcCooldownHud:RefreshCooldowns()
        ns.Features.ProfessionPage:SyncAltCooldowns(false)
    end)
    ns.Api.EventBus:OnEvent("v6175:playerCastSucceeded", "UNIT_SPELLCAST_SUCCEEDED", function(_, unit, _, spellID)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" and ns.Features.ProcCooldownHud
            and type(ns.Features.ProcCooldownHud.OnPlayerSpellCastSucceeded) == "function"
        then
            ns.Features.ProcCooldownHud:OnPlayerSpellCastSucceeded(spellID)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:bagCd", "BAG_UPDATE_COOLDOWN", function()
        ns.Features.ProfessionPage:SyncAltCooldowns(false)
    end)
    ns.Api.EventBus:OnEvent("v2:durability", "UPDATE_INVENTORY_DURABILITY", function()
        ns.Features.StatusPillHud:RefreshLive()
        ns.Features.MerchantModule:ResolvePendingGuildRepair("event")
    end)
    ns.Api.EventBus:OnEvent("v2:money", "PLAYER_MONEY", function()
        ns.Features.StatusPillHud:RefreshLive()
        ns.Features.LedgerPage:SyncFromPlayerMoney()
        ns.Features.UtilitiesPage:RecordCurrentCharacter()
    end)
    ns.Api.EventBus:OnEvent("v2:merchantShow", "MERCHANT_SHOW", function()
        ns.Features.MerchantModule:OnMerchantShow()
    end)
    ns.Api.EventBus:OnEvent("v2:merchantClose", "MERCHANT_CLOSED", function()
        ns.Features.MerchantModule:OnMerchantClosed()
    end)
    ns.Api.EventBus:OnEvent("v6:mailShow", "MAIL_SHOW", function()
        if ns.Features.MailboxModule then ns.Features.MailboxModule:OnMailShow() end
    end)
    ns.Api.EventBus:OnEvent("v6:mailUpdate", "MAIL_INBOX_UPDATE", function()
        if ns.Features.MailboxModule then ns.Features.MailboxModule:OnMailInboxUpdate() end
    end)
    ns.Api.EventBus:OnEvent("v6:mailClosed", "MAIL_CLOSED", function()
        if ns.Features.MailboxModule then ns.Features.MailboxModule:OnMailClosed() end
    end)
    ns.Api.EventBus:OnEvent("v6:mailInteractHide", "PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(_, interactionType)
        if ns.Features.MailboxModule and type(ns.Features.MailboxModule.OnInteractionHide) == "function" then
            ns.Features.MailboxModule:OnInteractionHide(interactionType)
        end
        if ns.Features.MerchantModule and type(ns.Features.MerchantModule.OnInteractionHide) == "function" then
            ns.Features.MerchantModule:OnInteractionHide(interactionType)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:userWaypoint", "USER_WAYPOINT_UPDATED", function()
        if ns.Features.NavigationHud and type(ns.Features.NavigationHud.OnUserWaypointUpdated) == "function" then
            ns.Features.NavigationHud:OnUserWaypointUpdated()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:qDetail", "QUEST_DETAIL", function()
        ns.Features.QuestAutomation:OnQuestDetail()
        SetDialogueFlag(true)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v6:gossipShow", "GOSSIP_SHOW", function()
        SetDialogueFlag(true)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v6:gossipClosed", "GOSSIP_CLOSED", function()
        SetDialogueFlag(false)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v6:qFinished", "QUEST_FINISHED", function()
        SetDialogueFlag(false)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v6:mountChanged", "PLAYER_MOUNT_DISPLAY_CHANGED", function()
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:qProgress", "QUEST_PROGRESS", function()
        ns.Features.QuestAutomation:OnQuestProgress()
        SetDialogueFlag(true)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:qComplete", "QUEST_COMPLETE", function()
        ns.Features.QuestAutomation:OnQuestComplete()
        SetDialogueFlag(true)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v6:qTurnedIn", "QUEST_TURNED_IN", function(_, questID)
        if ns.Api.SafeAPI.IsSecret(questID) then return end
        ns.Features.QuestExtraModule:OnQuestTurnedIn(questID)
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.ClearFocusIfMatch) == "function" then
            ns.Features.WorldMapOverlay:ClearFocusIfMatch(questID)
        end
    end)
    ns.Api.EventBus:OnEvent("v7:qRemoved", "QUEST_REMOVED", function(_, questID)
        if ns.Api.SafeAPI.IsSecret(questID) then return end
        if ns.Features.WorldMapOverlay and type(ns.Features.WorldMapOverlay.ClearFocusIfMatch) == "function" then
            ns.Features.WorldMapOverlay:ClearFocusIfMatch(questID)
        end
    end)
    ns.Api.EventBus:OnEvent("v6:qGreeting", "QUEST_GREETING", function()
        SetDialogueFlag(true)
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:qAccepted", "QUEST_ACCEPTED", function(_, a1, a2)
        if ns.Api.SafeAPI.IsSecret(a1) or ns.Api.SafeAPI.IsSecret(a2) then return end
        local qid = (type(a2) == "number") and a2 or a1
        if type(qid) == "number" and qid > 0 then
            ns.Features.QuestAutomation:OnQuestAccepted(qid)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:lootReady", "LOOT_READY", function()
        ns.Features.QoLModule:OnLootReady()
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnLootReadyScan) == "function" then
            ns.Features.DungeonBrowserPage:OnLootReadyScan()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:playerDead", "PLAYER_DEAD", function()
        ns.Features.EncounterTimerHud:OnPlayerDead()
        ns.Features.QoLModule:OnPlayerDead()
        ns.Features.CorpseGuideModule:OnPlayerDead()
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:playerAlive", "PLAYER_ALIVE", function()
        ns.Features.EncounterTimerHud:OnZoneOrInstanceChanged()
        ns.Features.CorpseGuideModule:Refresh()
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:playerUnghost", "PLAYER_UNGHOST", function()
        ns.Features.EncounterTimerHud:OnZoneOrInstanceChanged()
        ns.Features.CorpseGuideModule:OnPlayerRevived()
        SyncDirectorState(nil, false)
    end)
    ns.Api.EventBus:OnEvent("v2:resRequest", "RESURRECT_REQUEST", function(_, casterName)
        ns.Features.QoLModule:OnResurrectRequest(casterName)
    end)
    ns.Api.EventBus:OnEvent("v2:partyInvite", "PARTY_INVITE_REQUEST", function(_, inviterName)
        ns.Features.QoLModule:OnPartyInviteRequest(inviterName)
    end)
    ns.Api.EventBus:OnEvent("v2:xpUpdate", "PLAYER_XP_UPDATE", function()
        ns.Features.QoLModule:SyncSessionXP()
    end)
    ns.Api.EventBus:OnEvent("v2:levelUp", "PLAYER_LEVEL_UP", function(_, newLevel)
        ns.Features.QoLModule:SyncSessionXP()
        ns.Features.CharacterAssistModule:CheckTalents(true)
        ns.Features.UtilitiesPage:RecordCurrentCharacter()
        ns.Features.QuestExtraModule:CheckGrowthMilestone(newLevel)
        if ns.Features.SpellRankAuditModule and type(ns.Features.SpellRankAuditModule.OnPlayerLevelUp) == "function" then
            ns.Features.SpellRankAuditModule:OnPlayerLevelUp(newLevel)
        end
        if ns.Features.ConsumablesBarHud and type(ns.Features.ConsumablesBarHud.Refresh) == "function" then
            ns.Features.ConsumablesBarHud:Refresh()
        end
    end)
    ns.Api.EventBus:OnEvent("v7:worldBuffYell", "CHAT_MSG_MONSTER_YELL", function(_, msg, speaker)
        if ns.Features.WorldBuffModule and type(ns.Features.WorldBuffModule.OnMonsterYell) == "function" then
            ns.Features.WorldBuffModule:OnMonsterYell(msg, speaker)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:encStart", "ENCOUNTER_START", function(_, _, encounterName)
        ns.Features.EncounterTimerHud:OnEncounterStart(encounterName)
    end)
    ns.Api.EventBus:OnEvent("v2:encEnd", "ENCOUNTER_END", function(_, encounterID, encounterName, _, _, success)
        ns.Features.EncounterTimerHud:OnEncounterEnd(encounterName, success)
        ns.Features.DungeonBrowserPage:OnBossKilled(encounterName, success)
        if type(ns.Features.DungeonBrowserPage.OnEncounterEnded) == "function" then
            ns.Features.DungeonBrowserPage:OnEncounterEnded(encounterID, encounterName, success)
        end
    end)
    ns.Api.EventBus:OnEvent("v610:bossKill", "BOSS_KILL", function(_, encounterID, encounterName)
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnBossKillEvent) == "function" then
            ns.Features.DungeonBrowserPage:OnBossKillEvent(encounterID, encounterName)
        end
    end)
    ns.Api.EventBus:OnEvent("v610:instInfo", "UPDATE_INSTANCE_INFO", function()
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.SyncSavedLockoutKills) == "function" then
            ns.Features.DungeonBrowserPage:SyncSavedLockoutKills()
        end
    end)
    ns.Api.EventBus:OnEvent("v610:sysReset", "CHAT_MSG_SYSTEM", function(_, msg)
        if ns.Api.SafeAPI.IsSecret(msg) then return end
        if ns.Features.DungeonBrowserPage then
            SafeStep(ns.Features.DungeonBrowserPage.OnSystemMessage, ns.Features.DungeonBrowserPage, msg)
        end
        if ns.Features.InstanceTrackerModule then
            SafeStep(ns.Features.InstanceTrackerModule.OnSystemMessage, ns.Features.InstanceTrackerModule, msg)
        end
    end)
    ns.Api.EventBus:OnEvent("v610:mouseoverDead", "UPDATE_MOUSEOVER_UNIT", function()
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnUnitMayHaveDied) == "function" then
            ns.Features.DungeonBrowserPage:OnUnitMayHaveDied("mouseover")
        end
    end)
    ns.Api.EventBus:OnEvent("v2:aura", "UNIT_AURA", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" then
            ns.Features.CombatAssistHud:Refresh()
            ns.Features.CombatHudPack:RefreshShortBuffs()
            ns.Features.ProcCooldownHud:RefreshProcs()
            ns.Features.AutoGreetingModule:OnPlayerAuraChanged()
            ns.Features.QuestExtraModule:CheckXpBuffExpiry()
            if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.RefreshXpBuffBadgeIfChanged) == "function" then
                ns.Features.QuestTrackerView:RefreshXpBuffBadgeIfChanged()
            end
            if ns.Features.ConsumablesBarHud and type(ns.Features.ConsumablesBarHud.Refresh) == "function" then
                ns.Features.ConsumablesBarHud:Refresh()
            end
        end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitAura(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit, true)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:power", "UNIT_POWER_UPDATE", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" then ns.Features.CombatHudPack:RefreshCombo() end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitPower(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v698:maxPower", "UNIT_MAXPOWER", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitPower(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v698:displayPower", "UNIT_DISPLAYPOWER", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitPower(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:targetChanged", "PLAYER_TARGET_CHANGED", function()
        ns.Features.CombatHudPack:RefreshCombo()
        ns.Features.CombatHudPack:RefreshRange()
        if ns.Api.SafeAPI.InCombat() and ns.Features.ThreatMeterHud then
            ns.Features.ThreatMeterHud:Refresh(true)
        end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnTargetOrFocusChanged()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.RefreshTargetQuestPill) == "function" then
            ns.Features.TooltipEnhanceModule:RefreshTargetQuestPill()
        end
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnUnitMayHaveDied) == "function" then
            ns.Features.DungeonBrowserPage:OnUnitMayHaveDied("target")
        end
    end)
    ns.Api.EventBus:OnEvent("v614:raidTarget", "RAID_TARGET_UPDATE", function()
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    ns.Api.EventBus:OnEvent("v69:focusChanged", "PLAYER_FOCUS_CHANGED", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnTargetOrFocusChanged()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    ns.Api.EventBus:OnEvent("v69:unitFlags", "UNIT_FLAGS", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if (unit == "target" or unit == "focus") and ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnTargetOrFocusChanged()
        elseif ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitStatus(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnUnitMayHaveDied) == "function" then
            ns.Features.DungeonBrowserPage:OnUnitMayHaveDied(unit, true)
        end
    end)
    ns.Api.EventBus:OnEvent("v698:unitConn", "UNIT_CONNECTION", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitStatus(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v698:incomingRez", "INCOMING_RESURRECT_CHANGED", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitStatus(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v698:spellsChanged", "SPELLS_CHANGED", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnSpellsChanged()
        end
    end)
    ns.Api.EventBus:OnEvent("v698:rolesAssigned", "PLAYER_ROLES_ASSIGNED", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnGroupRosterUpdate()
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnGroupRosterUpdate()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:OnGroupRosterUpdate()
        end
    end)
    ns.Api.EventBus:OnEvent("v698:leaderChanged", "PARTY_LEADER_CHANGED", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnGroupRosterUpdate()
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnGroupRosterUpdate()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:OnGroupRosterUpdate()
        end
    end)
    ns.Api.EventBus:OnEvent("v69:unitThreat", "UNIT_THREAT_SITUATION_UPDATE", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnThreatUpdate()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    local function HandleDisplayOrScaleChanged()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnScaleChanged()
        end
        if ns.UI and ns.UI.CommandHub and ns.UI.CommandHub.window then
            ns.UI.CommandHub:FitScaleToViewport(ns.UI.CommandHub.window)
        end
        if ns.UI and ns.UI.HudLayout then
            if type(ns.UI.HudLayout.ApplyAll) == "function" then
                ns.UI.HudLayout:ApplyAll()
            end
            if ns.UI.HudLayout:IsUnlocked() then
                ns.UI.HudLayout:RefreshEditUI()
            end
        end
        if ns.Features.ChatToolsModule and type(ns.Features.ChatToolsModule.RefreshChannelBar) == "function" then
            ns.Features.ChatToolsModule:RefreshChannelBar()
        end
        -- Sync PartyGridHud BEFORE QuickDockHud avoidance so QuickDock reads fresh party coordinates
        if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.SyncLayout) == "function" then
            ns.Features.PartyGridHud:SyncLayout()
        end
        if ns.Features.QuickDockHud and type(ns.Features.QuickDockHud.SyncPartyAvoidance) == "function" then
            ns.Features.QuickDockHud:SyncPartyAvoidance()
        end
        if ns.Features.QuestTrackerView then
            if type(ns.Features.QuestTrackerView.SyncDockAnchor) == "function" then
                ns.Features.QuestTrackerView:SyncDockAnchor()
            end
            if type(ns.Features.QuestTrackerView.RefreshLive) == "function" then
                ns.Features.QuestTrackerView:RefreshLive()
            end
        end
    end
    ns.Api.EventBus:OnEvent("v69:uiScale", "UI_SCALE_CHANGED", HandleDisplayOrScaleChanged)
    ns.Api.EventBus:OnEvent("v69:displaySize", "DISPLAY_SIZE_CHANGED", HandleDisplayOrScaleChanged)
    local castEvents = {
        "UNIT_SPELLCAST_START",
        "UNIT_SPELLCAST_CHANNEL_START",
        "UNIT_SPELLCAST_STOP",
        "UNIT_SPELLCAST_CHANNEL_STOP",
        "UNIT_SPELLCAST_INTERRUPTED",
        "UNIT_SPELLCAST_FAILED",
        "UNIT_TARGET",
        "NAME_PLATE_UNIT_REMOVED",
    }
    for i = 1, #castEvents do
        local evName = castEvents[i]
        ns.Api.EventBus:OnEvent("v69:cast:" .. evName, evName, function(ev, unit)
            if ns.Features.RaidFrameSuite then
                ns.Features.RaidFrameSuite:OnEnemyCastEvent(ev, unit)
            end
        end)
    end
    ns.Api.EventBus:OnEvent("v2:tradeShow", "TRADE_SHOW", function()
        ns.Features.TradeLogModule:OnTradeShow()
    end)
    ns.Api.EventBus:OnEvent("v2:tradeMoney", "TRADE_MONEY_CHANGED", function()
        ns.Features.TradeLogModule:OnTradeUpdated()
    end)
    ns.Api.EventBus:OnEvent("v2:tradePItem", "TRADE_PLAYER_ITEM_CHANGED", function()
        ns.Features.TradeLogModule:OnTradeUpdated()
    end)
    ns.Api.EventBus:OnEvent("v2:tradeTItem", "TRADE_TARGET_ITEM_CHANGED", function()
        ns.Features.TradeLogModule:OnTradeUpdated()
    end)
    ns.Api.EventBus:OnEvent("v2:tradeAccept", "TRADE_ACCEPT_UPDATE", function(_, pAcc, tAcc)
        ns.Features.TradeLogModule:OnTradeAcceptUpdate(pAcc, tAcc)
    end)
    ns.Api.EventBus:OnEvent("v2:tradeInfo", "UI_INFO_MESSAGE", function(_, _, msg)
        if ns.Api.SafeAPI.IsSecret(msg) then return end
        ns.Features.TradeLogModule:OnInfoMessage(msg)
    end)
    ns.Api.EventBus:OnEvent("v2:tradeClosed", "TRADE_CLOSED", function()
        ns.Features.TradeLogModule:OnTradeClosed()
    end)
    ns.Api.EventBus:OnEvent("v2:hp", "UNIT_HEALTH", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" then ns.Features.CombatAssistHud:Refresh() end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitHealth(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnUnitMayHaveDied) == "function" then
            ns.Features.DungeonBrowserPage:OnUnitMayHaveDied(unit, true)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:maxhp", "UNIT_MAXHEALTH", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnUnitHealth(unit)
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnUnitUpdate(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v614:unitName", "UNIT_NAME_UPDATE", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshUnit(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v616:healPred", "UNIT_HEAL_PREDICTION", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.OnUnitHealPrediction) == "function" then
            ns.Features.PartyGridHud:OnUnitHealPrediction(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v616:absorbChanged", "UNIT_ABSORB_AMOUNT_CHANGED", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if ns.Features.PartyGridHud and type(ns.Features.PartyGridHud.OnUnitHealPrediction) == "function" then
            ns.Features.PartyGridHud:OnUnitHealPrediction(unit)
        end
    end)
    ns.Api.EventBus:OnEvent("v614:roleChanged", "ROLE_CHANGED_INFORM", function()
        if ns.Features.RaidFrameSuite then
            ns.Features.RaidFrameSuite:OnGroupRosterUpdate()
        end
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnGroupRosterUpdate()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:enchant", "WEAPON_ENCHANT_CHANGED", function()
        ns.Features.CombatAssistHud:Refresh()
        if ns.Features.ProcCooldownHud and type(ns.Features.ProcCooldownHud.RefreshProcs) == "function" then
            ns.Features.ProcCooldownHud:RefreshProcs()
        end
    end)
    ns.Api.EventBus:OnEvent("v617:petHap", "UNIT_HAPPINESS", function()
        if ns.Features.CombatAssistHud then
            ns.Features.CombatAssistHud:Refresh()
        end
    end)
    ns.Api.EventBus:OnEvent("v617:unitPet", "UNIT_PET", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" and ns.Features.CombatAssistHud then
            ns.Features.CombatAssistHud:Refresh()
        end
    end)
    ns.Api.EventBus:OnEvent("v617:totemUpd", "PLAYER_TOTEM_UPDATE", function()
        if ns.Features.CombatAssistHud then
            ns.Features.CombatAssistHud:Refresh()
        end
    end)
    ns.Api.EventBus:OnEvent("v6171:equipChanged", "PLAYER_EQUIPMENT_CHANGED", function()
        if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.InvalidateEquippedGearCache) == "function" then
            ns.Features.TooltipEnhanceModule:InvalidateEquippedGearCache()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:equip", "UNIT_INVENTORY_CHANGED", function(_, unit)
        if ns.Api.SafeAPI.IsSecret(unit) then return end
        if unit == "player" then
            if ns.Features.TooltipEnhanceModule and type(ns.Features.TooltipEnhanceModule.InvalidateEquippedGearCache) == "function" then
                ns.Features.TooltipEnhanceModule:InvalidateEquippedGearCache()
            end
            ns.Features.FishingCardHud:Refresh()
            if ns.Features.TrackingSwitcher and type(ns.Features.TrackingSwitcher.SyncFishingTracker) == "function" then
                local poleNow = ns.Api.GameAdapters.IsFishingPoleEquipped and ns.Api.GameAdapters.IsFishingPoleEquipped() == true
                ns.Features.TrackingSwitcher:SyncFishingTracker(poleNow)
            end
            SyncDirectorState(nil, false)
            if ns.Features.BiSBrowserPage and ns.Features.BiSBrowserPage.host
                and type(ns.Features.BiSBrowserPage.host.IsVisible) == "function"
                and ns.Features.BiSBrowserPage.host:IsVisible()
            then
                ns.Features.BiSBrowserPage:Render(ns.Features.BiSBrowserPage.lastQuery)
            end
            if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.RefreshQuickLootHud) == "function" then
                ns.Features.DungeonBrowserPage:RefreshQuickLootHud(false)
            end
        end
    end)
    local itemInfoPending = false
    ns.Api.EventBus:OnEvent("v2:itemInfo", "GET_ITEM_INFO_RECEIVED", function(_, itemID, okFlag)
        if ns.Api.SafeAPI.IsSecret(itemID) or ns.Api.SafeAPI.IsSecret(okFlag) or okFlag == false then return end
        if itemInfoPending then return end
        local bisVis = ns.Features.BiSBrowserPage and ns.Features.BiSBrowserPage.host
            and type(ns.Features.BiSBrowserPage.host.IsVisible) == "function"
            and ns.Features.BiSBrowserPage.host:IsVisible()
        local dungVis = ns.Features.DungeonBrowserPage and ns.Features.DungeonBrowserPage.host
            and type(ns.Features.DungeonBrowserPage.host.IsVisible) == "function"
            and ns.Features.DungeonBrowserPage.host:IsVisible()
        if not (bisVis or dungVis) then return end
        itemInfoPending = true
        local function flush()
            itemInfoPending = false
            if ns.Features.BiSBrowserPage and ns.Features.BiSBrowserPage.host
                and type(ns.Features.BiSBrowserPage.host.IsVisible) == "function"
                and ns.Features.BiSBrowserPage.host:IsVisible()
            then
                ns.Features.BiSBrowserPage:Render(ns.Features.BiSBrowserPage.lastQuery)
            end
            if ns.Features.DungeonBrowserPage and ns.Features.DungeonBrowserPage.host
                and type(ns.Features.DungeonBrowserPage.host.IsVisible) == "function"
                and ns.Features.DungeonBrowserPage.host:IsVisible()
            then
                ns.Features.DungeonBrowserPage:RenderRight()
            end
        end
        if not ns.Api.GameAdapters.RunAfter(0.25, flush) then
            flush()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:zone", "ZONE_CHANGED_NEW_AREA", function()
        if ns.Features.QuestTrackerView and type(ns.Features.QuestTrackerView.ClearTurnInCache) == "function" then
            ns.Features.QuestTrackerView:ClearTurnInCache(true)
        end
        ns.Features.QuestTrackerView:RefreshLive()
        ns.Features.FishingCardHud:Refresh()
        if ns.Features.FishingPoolRadar and type(ns.Features.FishingPoolRadar.OnZoneChanged) == "function" then
            ns.Features.FishingPoolRadar:OnZoneChanged()
        end
        ns.Features.NavigationHud:Refresh()
        ns.Features.EncounterTimerHud:OnZoneOrInstanceChanged()
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnInstanceChanged) == "function" then
            ns.Features.DungeonBrowserPage:OnInstanceChanged()
        end
        if ns.Features.InstanceTrackerModule and type(ns.Features.InstanceTrackerModule.OnZoneChanged) == "function" then
            ns.Features.InstanceTrackerModule:OnZoneChanged()
        end
        ns.Features.QuestExtraModule:CheckProximityAlerts()
        ns.Features.QuestExtraModule:SyncProximityTicker()
        ns.Features.TrackingSwitcher:CheckMissingTrackingAlert(false)
        RefreshHomeIfVisible()
    end)
    ns.Api.EventBus:OnEvent("v2:zoneSub", "ZONE_CHANGED", function()
        ns.Features.QuestTrackerView:RefreshLive()
        if ns.Features.DungeonBrowserPage and ns.Features.DungeonBrowserPage.activeRun then
            ns.Features.DungeonBrowserPage:OnInstanceChanged()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:zoneIndoors", "ZONE_CHANGED_INDOORS", function()
        ns.Features.QuestTrackerView:RefreshLive()
        if ns.Features.DungeonBrowserPage and ns.Features.DungeonBrowserPage.activeRun then
            ns.Features.DungeonBrowserPage:OnInstanceChanged()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:combatStart", "PLAYER_REGEN_DISABLED", function()
        if ns.UI and ns.UI.Widgets then SafeStep(ns.UI.Widgets.ClearAllEditBoxFocus) end
        if ns.Features.CommandPalette then SafeStep(ns.Features.CommandPalette.Hide, ns.Features.CommandPalette) end
        if ns.UI and ns.UI.CommandHub then SafeStep(ns.UI.CommandHub.CloseSearchPalette, ns.UI.CommandHub) end
        if _G.ForeverSuiteV3CopyPasteModal then SafeStep(_G.ForeverSuiteV3CopyPasteModal.Hide, _G.ForeverSuiteV3CopyPasteModal) end
        if ns.Features.DungeonBrowserPage and type(ns.Features.DungeonBrowserPage.OnCombatChanged) == "function" then
            SafeStep(ns.Features.DungeonBrowserPage.OnCombatChanged, ns.Features.DungeonBrowserPage, true)
        elseif ns.Features.DungeonBrowserPage and ns.Features.DungeonBrowserPage.quickLootPopup then
            SafeStep(ns.Features.DungeonBrowserPage.quickLootPopup.Hide, ns.Features.DungeonBrowserPage.quickLootPopup)
        end
        if ns.Features.QuestTrackerView and ns.Features.QuestTrackerView.detailCard then
            SafeStep(ns.Features.QuestTrackerView.detailCard.Hide, ns.Features.QuestTrackerView.detailCard)
        end
        if ns.Features.SetupWizard and ns.Features.SetupWizard.frame then
            SafeStep(ns.Features.SetupWizard.frame.Hide, ns.Features.SetupWizard.frame)
        end
        if ns.UI and ns.UI.Motion then SafeStep(ns.UI.Motion.SnapAllForCombat) end
        SafeStep(function()
            if ns.UI and ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then
                ns.UI.HudLayout:SetUnlocked(false)
            end
        end)
        if ns.Secure and ns.Secure.FishingCastButton then
            SafeStep(ns.Secure.FishingCastButton.OnCombatEntered, ns.Secure.FishingCastButton)
        end
        if ns.Features.FishingCardHud then
            SafeStep(ns.Features.FishingCardHud.OnCombatEntered, ns.Features.FishingCardHud)
        end
        if ns.Features.FishingPoolRadar then
            SafeStep(ns.Features.FishingPoolRadar.RestoreFarmHudOverlay, ns.Features.FishingPoolRadar, false)
        end
        if ns.Features.QuestTrackerView then SafeStep(ns.Features.QuestTrackerView.UpdateCombatVisuals, ns.Features.QuestTrackerView, true) end
        if ns.Features.CombatAssistHud then SafeStep(ns.Features.CombatAssistHud.Refresh, ns.Features.CombatAssistHud, true) end
        if ns.Features.CombatHudPack then
            SafeStep(ns.Features.CombatHudPack.RefreshRange, ns.Features.CombatHudPack, true)
            SafeStep(ns.Features.CombatHudPack.RefreshShortBuffs, ns.Features.CombatHudPack)
        end
        if ns.Features.ProcCooldownHud then SafeStep(ns.Features.ProcCooldownHud.RefreshCooldowns, ns.Features.ProcCooldownHud) end
        if ns.Features.ThreatMeterHud then SafeStep(ns.Features.ThreatMeterHud.OnCombatStart, ns.Features.ThreatMeterHud) end
        if ns.Features.CursorTrailHud then SafeStep(ns.Features.CursorTrailHud.ApplyVisibility, ns.Features.CursorTrailHud, true) end
        if ns.Features.EncounterTimerHud then SafeStep(ns.Features.EncounterTimerHud.OnCombatStart, ns.Features.EncounterTimerHud) end
        if ns.Features.QuestExtraModule then SafeStep(ns.Features.QuestExtraModule.SyncProximityTicker, ns.Features.QuestExtraModule, true) end
        if ns.Features.TrackingSwitcher then SafeStep(ns.Features.TrackingSwitcher.StopAutoCycle, ns.Features.TrackingSwitcher) end
        if ns.Features.SpellRankAuditModule then SafeStep(ns.Features.SpellRankAuditModule.OnCombatStart, ns.Features.SpellRankAuditModule) end
        if ns.Features.ChatToolsModule then SafeStep(ns.Features.ChatToolsModule.OnCombatEnter, ns.Features.ChatToolsModule) end
        if ns.Features.RaidFrameSuite then SafeStep(ns.Features.RaidFrameSuite.OnCombatStart, ns.Features.RaidFrameSuite) end
        if ns.Features.PartyStatusHud then SafeStep(ns.Features.PartyStatusHud.OnCombatStart, ns.Features.PartyStatusHud) end
        if ns.Features.PartyGridHud then SafeStep(ns.Features.PartyGridHud.OnCombatStart, ns.Features.PartyGridHud) end
        if ns.Features.RaidPrepHud then SafeStep(ns.Features.RaidPrepHud.Hide, ns.Features.RaidPrepHud) end
        SafeStep(SyncDirectorState, true, true)
    end)
    ns.Api.EventBus:OnEvent("v67:actionBarSlotChanged", "ACTIONBAR_SLOT_CHANGED", function(_, slot)
        if ns.Features.SpellRankAuditModule and type(ns.Features.SpellRankAuditModule.OnActionBarSlotChanged) == "function" then
            ns.Features.SpellRankAuditModule:OnActionBarSlotChanged(slot)
        end
    end)
    ns.Api.EventBus:OnEvent("v2:combatEnd", "PLAYER_REGEN_ENABLED", function()
        if ns.Secure and ns.Secure.CombatQueue then SafeStep(ns.Secure.CombatQueue.Flush, ns.Secure.CombatQueue) end
        if ns.Api and ns.Api.NavPort then SafeStep(ns.Api.NavPort.FlushIfSafe) end
        if ns.Features.NavigationHud then SafeStep(ns.Features.NavigationHud.SyncSuperTrackedQuest, ns.Features.NavigationHud, false) end
        if ns.Features.FishingCardHud then SafeStep(ns.Features.FishingCardHud.ReconcileSpokenAudio, ns.Features.FishingCardHud) end
        if ns.Features.WorldMapOverlay then SafeStep(ns.Features.WorldMapOverlay.InvalidatePinCache, ns.Features.WorldMapOverlay) end
        if ns.Features.FontsPage and (ns.Features.FontsPage.pendingApply or (not ns.Features.FontsPage.lastAppliedPreset)) then
            SafeStep(ns.Features.FontsPage.ApplySavedFonts, ns.Features.FontsPage)
        end
        if ns.Features.QuestTrackerView then
            SafeStep(ns.Features.QuestTrackerView.UpdateCombatVisuals, ns.Features.QuestTrackerView, false)
            SafeStep(ns.Features.QuestTrackerView.ReRenderLast, ns.Features.QuestTrackerView)
        end
        if ns.Features.CombatAssistHud then SafeStep(ns.Features.CombatAssistHud.Refresh, ns.Features.CombatAssistHud, false) end
        if ns.Features.CombatHudPack then
            SafeStep(ns.Features.CombatHudPack.RefreshRange, ns.Features.CombatHudPack, false)
            SafeStep(ns.Features.CombatHudPack.RefreshShortBuffs, ns.Features.CombatHudPack)
        end
        if ns.Features.ProcCooldownHud then SafeStep(ns.Features.ProcCooldownHud.RefreshCooldowns, ns.Features.ProcCooldownHud) end
        if ns.Features.ThreatMeterHud then SafeStep(ns.Features.ThreatMeterHud.OnCombatEnd, ns.Features.ThreatMeterHud) end
        if ns.Features.CursorTrailHud then SafeStep(ns.Features.CursorTrailHud.ApplyVisibility, ns.Features.CursorTrailHud, false) end
        if ns.Features.EncounterTimerHud then SafeStep(ns.Features.EncounterTimerHud.OnCombatEnd, ns.Features.EncounterTimerHud) end
        if ns.Features.QoLModule then SafeStep(ns.Features.QoLModule.ApplyCameraZoomIfEnabled, ns.Features.QoLModule) end
        if ns.Features.QuestExtraModule then SafeStep(ns.Features.QuestExtraModule.SyncProximityTicker, ns.Features.QuestExtraModule, false) end
        if ns.Features.TrackingSwitcher then SafeStep(ns.Features.TrackingSwitcher.SyncAutoCycle, ns.Features.TrackingSwitcher) end
        if ns.Features.FishingCardHud and ns.Features.FishingCardHud.visible then
            SafeStep(ns.Features.FishingCardHud.Refresh, ns.Features.FishingCardHud)
        end
        if ns.Features.ChatToolsModule then SafeStep(ns.Features.ChatToolsModule.OnCombatLeave, ns.Features.ChatToolsModule) end
        if ns.Features.RaidFrameSuite then SafeStep(ns.Features.RaidFrameSuite.OnCombatEnd, ns.Features.RaidFrameSuite) end
        if ns.Features.PartyStatusHud then SafeStep(ns.Features.PartyStatusHud.OnCombatEnd, ns.Features.PartyStatusHud) end
        if ns.Features.PartyGridHud then SafeStep(ns.Features.PartyGridHud.OnCombatEnd, ns.Features.PartyGridHud) end
        if ns.Features.QuickDockHud then SafeStep(ns.Features.QuickDockHud.SyncPartyAvoidance, ns.Features.QuickDockHud) end
        if ns.Features.QuestAnnounceModule then SafeStep(ns.Features.QuestAnnounceModule.OnCombatEnd, ns.Features.QuestAnnounceModule) end
        if ns.Features.DungeonBrowserPage then SafeStep(ns.Features.DungeonBrowserPage.OnCombatChanged, ns.Features.DungeonBrowserPage, false) end
        if ns.Features.ConsumablesBarHud then SafeStep(ns.Features.ConsumablesBarHud.Refresh, ns.Features.ConsumablesBarHud) end
        if ns.Features.SpellRankAuditModule then SafeStep(ns.Features.SpellRankAuditModule.FlushPendingLevelUp, ns.Features.SpellRankAuditModule) end
        SafeStep(SyncDirectorState, false, false)
    end)

    ns.Api.EventBus:OnEvent("v611:readyStart", "READY_CHECK", function()
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnReadyCheckStart()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
        if ns.Features.RaidPrepHud and type(ns.Features.RaidPrepHud.OnReadyCheck) == "function" then
            ns.Features.RaidPrepHud:OnReadyCheck()
        end
    end)
    ns.Api.EventBus:OnEvent("v71:loreBookRead", "ITEM_TEXT_BEGIN", function()
        if ns.Features.LoreBooksModule and type(ns.Features.LoreBooksModule.OnItemTextBegin) == "function" then
            ns.Features.LoreBooksModule:OnItemTextBegin()
        end
    end)
    ns.Api.EventBus:OnEvent("v71:mailSendSuccess", "MAIL_SEND_SUCCESS", function()
        if ns.Features.MailboxModule and type(ns.Features.MailboxModule.OnMailSendResult) == "function" then
            ns.Features.MailboxModule:OnMailSendResult()
        end
    end)
    ns.Api.EventBus:OnEvent("v71:mailSendFailed", "MAIL_FAILED", function()
        if ns.Features.MailboxModule and type(ns.Features.MailboxModule.OnMailSendResult) == "function" then
            ns.Features.MailboxModule:OnMailSendResult()
        end
    end)
    ns.Api.EventBus:OnEvent("v611:readyConfirm", "READY_CHECK_CONFIRM", function()
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnReadyCheckConfirm()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    ns.Api.EventBus:OnEvent("v611:readyFinish", "READY_CHECK_FINISHED", function()
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:OnReadyCheckFinish()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:RefreshVisuals()
        end
    end)
    ns.Api.EventBus:OnEvent("v611:partyZone", "ZONE_CHANGED_NEW_AREA", function()
        if ns.Features.PartyStatusHud then
            ns.Features.PartyStatusHud:Refresh()
        end
        if ns.Features.PartyGridHud then
            ns.Features.PartyGridHud:SyncLayout()
        end
    end)
    ns.Api.EventBus:OnEvent("v2:taintBlocked", "ADDON_ACTION_BLOCKED", function(_, addonName, funcName)
        RecordTaintEvent("BLOCKED", addonName, funcName)
    end)
    ns.Api.EventBus:OnEvent("v2:taintForbidden", "ADDON_ACTION_FORBIDDEN", function(_, addonName, funcName)
        RecordTaintEvent("FORBIDDEN", addonName, funcName)
    end)
    return true
end
