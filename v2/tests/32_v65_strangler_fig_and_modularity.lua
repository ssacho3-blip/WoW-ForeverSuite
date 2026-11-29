-- Test 32: ForeverSuite v6.5.0 Strangler Fig Modularization & Zero-Regression Contract
-- Verifies that all extracted slices (Api/Adapters/*, UI/Widgets/*, Features/Utilities/*, Features/Boot/*)
-- preserve 100% of public APIs on GameAdapters, Widgets, UtilitiesPage, and Bootstrap.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertFn(tbl, name, label)
    assert(type(tbl) == "table" and type(tbl[name]) == "function",
        (label or "module") .. "." .. tostring(name) .. " must be a function")
end

-- 1. Api/GameAdapters + Api/Adapters/{Map,Item,Fishing,Unit,Aura,Spell,Social,Duration}
local GA = ns.Api.GameAdapters
local expectedGA = {
    -- Core / System
    "IsShiftDownState", "IsShiftDown", "GetEpochTimestamp", "StartTicker", "CancelTicker",
    "RunAfter", "GetMonotonicTime", "GetCVarRaw", "SetCVarSafe", "PlayNotificationSound",
    "RegisterAddonPrefixSafe", "SendAddonMessageSafe", "SnapshotActionBarSafe", "ExportEditModeStringSafe",
    -- Map
    "GetPlayerZoneText", "GetPlayerZoneContext", "GetPlayerPosition", "GetZoneLayerID",
    "GetInstanceContext", "GetMapName", "ResolveQuestWaypoint", "GetCorpsePosition",
    -- Item
    "ScanBagItems", "SellContainerItem", "GetRepairInfo", "RepairAll", "GetDurabilitySlots",
    "FastLootAll", "GetItemSellPrice", "GetItemLevel", "GetEquippedItemInfoMap",
    "GetTradeSnapshot", "GetLootRollItemSafe", "ScanBagsAndBankCounts", "GetItemCooldownSafe",
    -- Fishing
    "IsFishingPoleEquipped", "GetFishingStatusSafe", "FindBestFishingLureInBags",
    "FindFishingPoleInBags", "SetFishingSoundBoostSafe", "SetFishingOneKeyInteractSafe",
    -- Unit
    "IsPlayerDeadOrGhost", "GetPlayerClass", "GetPlayerHealth", "GetPlayerXPInfo",
    "GetExtendedCharacterStats", "GetRosterUnitTokens", "GetUnitThreatSample",
    "IsPlayerFeignDeath", "IsPlayerMounted", "GetPlayerCharKeySafe",
    -- Aura
    "ScanNewExternalBuff", "ScanPlayerHelpfulAuras", "GetPlayerHelpfulAuras",
    "GetGatheringTrackers", "SetTrackingSafe",
    -- Spell / Quest
    "AcceptQuestSafe", "CompleteQuestSafe", "TurnInQuestSafe", "IsQuestCompleted",
    "GetKnownSpellSet", "GetSpellName", "GetSpellCooldownSafe",
    -- Social
    "IsInRaidSafe", "IsInGroupSafe", "AcceptResurrectSafe", "IsTrustedInviter",
    "SendChatSafe", "DoEmoteSafe", "OpenWhisperDraftSafe", "JoinChannelSafe",
}
for i = 1, #expectedGA do
    assertFn(GA, expectedGA[i], "GameAdapters")
end
assert(type(GA.SOUNDKIT_CATALOG) == "table" and GA.SOUNDKIT_CATALOG.raid_warning == 8959,
    "GameAdapters.SOUNDKIT_CATALOG preserved")
assertFn(ns.Api.Adapters.Duration, "BindAuraDuration", "Adapters.Duration")
assertFn(ns.Api.Adapters.Duration, "BindSpellCooldown", "Adapters.Duration")

-- 2. UI/Widgets + UI/Widgets/{Arrow3D,Containers,Controls,Inputs,ListComposites,TextComposites} + CompositeWidgets
local W = ns.UI.Widgets
local expectedW = {
    "SetBorderColor", "ApplyGoldBorderChrome", "Label", "SetTextFit",
    "GoldArrow", "Rounded3DArrow",
    "Window", "PopupCard", "Card", "HudGlass", "HudFloating", "StatusBarTrack", "HudContainer", "SectionHeader",
    "BasaltButton", "HelpPill", "Button", "MiniButton", "Badge", "Toast", "MinimapButton", "MakeDraggable",
    "ListRow", "TabRail", "PillBar", "Toggle", "Slider", "SearchBox",
    "IconFrame", "IconRow", "ScrollBar",
    "ScrollText", "StatCard", "EmptyState", "FlowPillGroup", "DetailPanel",
    "GroupedTabRail", "ActionInputBar", "CopyPasteModal",
}
for i = 1, #expectedW do
    assertFn(W, expectedW[i], "Widgets")
end

-- 3. Features/UtilitiesPage + Features/Utilities/{Bookmarks,Gdkp,Render}
local UP = ns.Features.UtilitiesPage
local expectedUP = {
    "LoadSavedBookmarks", "SaveBookmarks", "QuickSaveCurrentLocation", "HandleFavCommand", "HandleProfileCommand",
    "LoadSavedGdkp", "SaveGdkp", "OnCompletedTradeForGdkp", "ArchiveCurrentGdkpRun", "OnIncomingChatBid",
    "RecordCurrentCharacter", "AddGdkpSaleDirect", "StartGdkpAuctionDirect", "HandleGdkpCommand",
    "SelectSubTab", "EnsureRow", "SyncSubPanels", "Render", "Build", "OnShow", "OnSearch",
}
for i = 1, #expectedUP do
    assertFn(UP, expectedUP[i], "UtilitiesPage")
end

-- 4. Features/Boot/{Schemas,Events,Slash} + Bootstrap
assert(type(ns.Features.Boot) == "table", "Features.Boot namespace exists")
assert(type(ns.Features.Boot.DEFAULT_SCHEMAS) == "table" and #ns.Features.Boot.DEFAULT_SCHEMAS >= 50,
    "Features.Boot.DEFAULT_SCHEMAS loaded")
assertFn(ns.Features.Boot, "WireEvents", "Features.Boot")
assertFn(ns.Features.Boot, "RegisterSlashCommands", "Features.Boot")
assert(type(_G.SlashCmdList["FOREVERSUITE"]) == "function", "/fs slash registered via Boot/Slash.lua")
assert(type(_G.SlashCmdList["FOREVERSUITEWAY"]) == "function", "/way slash registered via Boot/Slash.lua")
assert(type(_G.SlashCmdList["FOREVERSUITEDB"]) == "function", "/fsdb slash registered via Boot/Slash.lua")

-- 5. Live event closure verification (Boot/Events.lua -> directorInDialogue -> Director state)
assert(ns.UI.Director.state ~= "DIALOGUE", "Director starts outside DIALOGUE before GOSSIP_SHOW")
__FS_FIRE_EVENT("GOSSIP_SHOW")
assert(ns.UI.Director.state == "DIALOGUE", "GOSSIP_SHOW updates Boot closure and transitions Director to DIALOGUE (got=" .. tostring(ns.UI.Director.state) .. ")")
__FS_FIRE_EVENT("GOSSIP_CLOSED")
__FS_FIRE_EVENT("PLAYER_ENTERING_WORLD")
assert(ns.UI.Director.state == "EXPLORATION", "PLAYER_ENTERING_WORLD resets dialogue flag and restores EXPLORATION (got=" .. tostring(ns.UI.Director.state) .. ")")

print("OK: 32_v65_strangler_fig_and_modularity")
