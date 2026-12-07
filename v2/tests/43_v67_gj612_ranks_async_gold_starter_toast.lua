-- Test 43: v6.7.0 GodJohnson 6.12 DB Packs (training_prices 1,401 + dungeon_quest_rewards 222),
--          /fs ranks Async ACTIONBAR_SLOT_CHANGED State Machine & Expected Training Gold,
--          Quest-Starter Loot Toast (login-primed, session-deduped), and Dungeon Quest Rewards UI.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local SRM = ns.Domain.SpellRankModel
local SRA = ns.Features.SpellRankAuditModule
local QEM = ns.Features.QuestExtraModule

------------------------------------------------------------------------
-- 1. Manifest & GJ 6.12 New Packs (training_prices + dungeon_quest_rewards)
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Atlas")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_Dungeon")
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_QuestExtra")

assertEq(_G.ForeverSuiteData.version, "6.17.5", "Manifest version synced to 6.17.5")
-- Regression (Opus Major #1): worldMapPreset schema uses 'enum' so SettingsPage renders it
local presetSchema = ns.Api.ProfileStore.schemaByKey["ui.worldMapPreset"]
assert(presetSchema ~= nil and presetSchema.type == "enum", "ui.worldMapPreset schema must use type='enum' for SettingsPage rendering")
assertEq(_G.ForeverSuiteData.manifest.upstreamSource, "GodJohnson-6.12", "Manifest upstreamSource synced to GodJohnson-6.12")
assert(_G.ForeverSuiteData.manifest.packs.training_prices ~= nil, "training_prices registered in manifest")
assert(_G.ForeverSuiteData.manifest.packs.dungeon_quest_rewards ~= nil, "dungeon_quest_rewards registered in manifest")

local tpEntries = _G.ForeverSuiteData.packs.training_prices and _G.ForeverSuiteData.packs.training_prices.entries or {}
local dqrEntries = _G.ForeverSuiteData.packs.dungeon_quest_rewards and _G.ForeverSuiteData.packs.dungeon_quest_rewards.entries or {}
assert(#tpEntries >= 1300, "training_prices pack loaded >=1,300 rows (got=" .. tostring(#tpEntries) .. ")")
assert(#dqrEntries >= 200, "dungeon_quest_rewards pack loaded >=200 rows (got=" .. tostring(#dqrEntries) .. ")")

------------------------------------------------------------------------
-- 2. Pure Domain: FormatCopper, SummarizeTrainingCosts & Batch Classifier
------------------------------------------------------------------------
assertEq(SRM.FormatCopper(nil), nil, "FormatCopper never fabricates 0g on nil")
assertEq(SRM.FormatCopper(0), nil, "FormatCopper never fabricates 0g on 0")
assertEq(SRM.FormatCopper(50), "50동", "FormatCopper formats copper-only")
assertEq(SRM.FormatCopper(1450), "14실 50동", "FormatCopper formats silver + copper")
assertEq(SRM.FormatCopper(34500), "3골 45실", "FormatCopper formats gold + silver")

local sampleTP = {
    { class = "DRUID", spellID = 1126, level = 1, costCopper = 10 },
    { class = "DRUID", spellID = 774,  level = 4, costCopper = 100 },
    { class = "DRUID", spellID = 8921, level = 4, costCopper = 100 },
    { class = "DRUID", spellID = 467,  level = 6, costCopper = 200 },
    { class = "MAGE",  spellID = 133,  level = 1, costCopper = 10 },
}
local sum = SRM.SummarizeTrainingCosts(sampleTP, "DRUID", 4, { [1126] = true })
assertEq(sum.unlearnedCount, 2, "Excludes known spell 1126 and counts 2 unlearned Lv<=4 DRUID spells")
assertEq(sum.totalCopper, 200, "Sums 200 copper for unlearned Lv<=4 DRUID spells")
assertEq(sum.totalFormatted, "2실", "Formats 200 copper as '2실'")
assertEq(sum.upcomingCount, 1, "Counts 1 upcoming Lv 6 DRUID spell (Lv+2)")
assertEq(sum.upcomingCopper, 200, "Sums upcoming Lv 6 spell cost")
assertEq(SRM.SummarizeTrainingCosts({}, "DRUID", 10, {}), nil, "Empty training rows returns nil (Zero Fabricated Status)")

assertEq(SRM.ClassifyUpgradeBatchStatus(0, 0, 0, 0), "NOOP", "0 outdated -> NOOP")
assertEq(SRM.ClassifyUpgradeBatchStatus(2, 0, 0, 2), "SUCCESS", "All upgraded -> SUCCESS")
assertEq(SRM.ClassifyUpgradeBatchStatus(0, 2, 0, 2), "PENDING", "All pending -> PENDING")
assertEq(SRM.ClassifyUpgradeBatchStatus(1, 1, 0, 2), "PENDING", "Mixed upgraded + pending with 0 failed -> PENDING (not premature SUCCESS)")
assertEq(SRM.ClassifyUpgradeBatchStatus(1, 0, 1, 2), "PARTIAL", "Mixed -> PARTIAL")
assertEq(SRM.ClassifyUpgradeBatchStatus(0, 0, 2, 2), "FAILED", "All failed -> FAILED")

-- Live integration against compiled 1,401-row training_prices pack
local origGetClass = ns.Api.GameAdapters.GetPlayerClass
local origGetLv = ns.Api.GameAdapters.GetPlayerLevel
local origScanKnown = ns.Api.GameAdapters.ScanKnownSpellBookSpells
ns.Api.GameAdapters.GetPlayerClass = function() return "DRUID" end
ns.Api.GameAdapters.GetPlayerLevel = function() return 14 end
ns.Api.GameAdapters.ScanKnownSpellBookSpells = function() return { { spellID = 1126, name = "야생의 징표", subtext = "1 레벨" } } end
local liveTrainSum = SRA:ComputeTrainingCostSummary()
assert(liveTrainSum ~= nil and liveTrainSum.unlearnedCount >= 10 and liveTrainSum.totalCopper > 0, "ComputeTrainingCostSummary works against real training_prices pack")
ns.Api.GameAdapters.GetPlayerClass = origGetClass
ns.Api.GameAdapters.GetPlayerLevel = origGetLv
ns.Api.GameAdapters.ScanKnownSpellBookSpells = origScanKnown

------------------------------------------------------------------------
-- 3. /fs ranks Async Verification State Machine (PENDING -> VERIFIED / TIMEOUT / COMBAT)
------------------------------------------------------------------------
local savedGetAction = _G.GetActionInfo
local savedGetCursor = _G.GetCursorInfo
local savedClearCursor = _G.ClearCursor
local savedPlaceAction = _G.PlaceAction
local savedCSpell = _G.C_Spell
local savedRunAfter = ns.Api.GameAdapters.RunAfter

local mockSlotSpell = 1001
local cursorSpell = nil
local clearCalls = 0
local deferredCb = nil

_G.GetActionInfo = function(slot)
    if slot == 5 then return "spell", mockSlotSpell end
    return nil
end
_G.GetCursorInfo = function()
    if cursorSpell then return "spell", 1, "spell", cursorSpell end
    return nil
end
_G.ClearCursor = function()
    clearCalls = clearCalls + 1
    cursorSpell = nil
end
_G.C_Spell = {
    IsSpellKnown = function() return true end,
    PickupSpell = function(sid) cursorSpell = sid end,
}
ns.Api.GameAdapters.RunAfter = function(_, fn) deferredCb = fn end

-- 3A. Pickup mismatch (4th return arg wrong spellID) & secret cursor values -> Fail-Closed
_G.C_Spell.PickupSpell = function() cursorSpell = 9999 end
_G.PlaceAction = function() error("PlaceAction must NOT run on pickup mismatch") end
local okMis, rMis = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(5, 1001, 2002)
assertEq(okMis, false, "Wrong 4th-return cursor spellID blocks PlaceAction")
assertEq(rMis, "PICKUP_MISMATCH", "Returns PICKUP_MISMATCH fail-closed reason")

local savedIsSec = _G.issecretvalue
local secVal = {}
_G.issecretvalue = function(v) return v == secVal end
_G.C_Spell.PickupSpell = function() cursorSpell = secVal end
local okSec, rSec = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(5, 1001, 2002)
assertEq(okSec, false, "Secret cursor spellID blocks PlaceAction fail-closed")
assertEq(rSec, "PICKUP_UNCONFIRMED", "Secret cursor spellID returns PICKUP_UNCONFIRMED")
_G.issecretvalue = savedIsSec

local savedCurFn = _G.GetCursorInfo
_G.C_Spell.PickupSpell = function() cursorSpell = 2002 end
_G.GetCursorInfo = function()
    if cursorSpell then return "spell", nil, "spell", nil end
    return nil
end
local okNilId, rNilId = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(5, 1001, 2002)
assertEq(okNilId, false, "Missing cursor spellID blocks PlaceAction fail-closed")
assertEq(rNilId, "PICKUP_UNCONFIRMED", "Missing cursor spellID returns PICKUP_UNCONFIRMED")
_G.GetCursorInfo = savedCurFn

-- 3B. Server async latency (PlaceAction succeeds, slot still 1001 until ACTIONBAR_SLOT_CHANGED)
_G.C_Spell.PickupSpell = function(sid) cursorSpell = sid end
_G.PlaceAction = function() end -- simulates async server delay (mockSlotSpell stays 1001 initially)
local okPend, rPend = SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
assertEq(okPend, true, "Async delayed PlaceAction returns true (not false VERIFY_FAILED)")
assertEq(rPend, "PENDING_VERIFY", "Returns PENDING_VERIFY awaiting ACTIONBAR_SLOT_CHANGED")
assertEq(SRA.slotStates[5], "PENDING", "Slot state transitions to PENDING")

-- Server replicates slot -> ACTIONBAR_SLOT_CHANGED fires -> VERIFIED!
mockSlotSpell = 2002
__FS_FIRE_EVENT("ACTIONBAR_SLOT_CHANGED", 5)
assertEq(SRA.slotStates[5], "VERIFIED", "ACTIONBAR_SLOT_CHANGED transitions slot to VERIFIED")
assertEq(SRA.pendingSlots[5], nil, "Verified slot cleared from pendingSlots")

-- 3C. ABA generation token protection: stale timer from old attempt must NOT expire newer attempt!
mockSlotSpell = 1001
SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
local staleCb = deferredCb
SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
local activeCb = deferredCb
assertEq(staleCb(), "STALE_TOKEN", "Old timer callback ignored cleanly via generation token (ABA-safe)")
assertEq(SRA.slotStates[5], "PENDING", "Newer pending slot unaffected by stale timer")
assertEq(activeCb(), "VERIFY_TIMEOUT", "Current timer transitions unchanged slot to VERIFY_TIMEOUT")

-- 3D. Subsequent sync upgrade clears old pending timer; combat abort does NOT wipe player cursor
mockSlotSpell = 1001
SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
local oldTimerBeforeSync = deferredCb
_G.PlaceAction = function() mockSlotSpell = 2002 end
local okSync, rSync = SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
assertEq(okSync, true, "Subsequent sync upgrade succeeds")
assertEq(rSync, "UPGRADED", "Subsequent sync upgrade returns UPGRADED")
assertEq(SRA.pendingSlots[5], nil, "Sync upgrade clears prior pendingSlots entry")
assertEq(oldTimerBeforeSync(), nil, "Old timer after sync upgrade is a clean no-op")
assertEq(SRA.slotStates[5], "VERIFIED", "Old timer must NEVER overwrite VERIFIED with VERIFY_TIMEOUT")

mockSlotSpell = 1001
_G.PlaceAction = function() end
SRA:UpgradeSlot({ slot = 5, name = "화염구", currentRank = 1, maxRank = 2, currentSpellID = 1001, maxSpellID = 2002 })
local preClear = clearCalls
__FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
assertEq(SRA.slotStates[5], "COMBAT_ABORTED", "PLAYER_REGEN_DISABLED aborts pending upgrades")
assertEq(clearCalls, preClear, "Async pending abort on combat entry must NOT wipe player's unrelated cursor")

_G.GetActionInfo = savedGetAction
_G.GetCursorInfo = savedGetCursor
_G.ClearCursor = savedClearCursor
_G.PlaceAction = savedPlaceAction
_G.C_Spell = savedCSpell
ns.Api.GameAdapters.RunAfter = savedRunAfter

------------------------------------------------------------------------
-- 4. Quest-Starter Loot Toast (Login-Primed, Faction/Completion-Filtered, Session-Deduped)
------------------------------------------------------------------------
local savedScanBags = ns.Api.GameAdapters.ScanBagsAndBankCounts
local savedGetFac = ns.Api.GameAdapters.GetPlayerFaction
local savedIsComp = ns.Api.GameAdapters.IsQuestCompleted
local savedInLog = ns.Api.SafeAPI.IsQuestInLog
local savedItemName = ns.Api.GameAdapters.GetItemNameSafe

local mockBags = { [1357] = 1 } -- Already in bag at login!
ns.Api.GameAdapters.ScanBagsAndBankCounts = function() return mockBags end
ns.Api.GameAdapters.GetPlayerFaction = function() return "Alliance" end
ns.Api.GameAdapters.IsQuestCompleted = function() return false end
ns.Api.SafeAPI.IsQuestInLog = function() return false end
ns.Api.GameAdapters.GetItemNameSafe = function(id) return (id == 1307) and "보안관의 쪽지" or nil end

QEM.starterBagsPrimed = false
QEM.prevStarterBagCounts = {}
QEM.notifiedStarterItems = {}
QEM.loginAt = (ns.Api.GameAdapters.GetMonotonicTime() or 10) - 5.0

local t0, st0 = QEM:CheckQuestStarterDrops()
assertEq(st0, "PRIMED", "First bag scan primes silently without login spam")
assertEq(t0, 0, "Zero alerts fired during initial priming")

-- New Alliance starter item #1307 drops -> triggers 1 toast!
mockBags[1307] = 1
local t1, st1 = QEM:CheckQuestStarterDrops()
assertEq(st1, "OK", "Second bag scan detects new starter drop")
assertEq(t1, 1, "New quest-starter drop triggers exactly 1 alert")

-- Same item count increases again in same session -> deduped (0 spam)
mockBags[1307] = 2
local t2 = QEM:CheckQuestStarterDrops()
assertEq(t2, 0, "Session dedupe suppresses repeat alert for same starter item")

-- Wrong-faction (Horde-only #2839) starter item -> suppressed for Alliance
mockBags[2839] = 1
local t3 = QEM:CheckQuestStarterDrops()
assertEq(t3, 0, "Wrong-faction quest-starter item is suppressed")

ns.Api.GameAdapters.ScanBagsAndBankCounts = savedScanBags
ns.Api.GameAdapters.GetPlayerFaction = savedGetFac
ns.Api.GameAdapters.IsQuestCompleted = savedIsComp
ns.Api.SafeAPI.IsQuestInLog = savedInLog
ns.Api.GameAdapters.GetItemNameSafe = savedItemName

------------------------------------------------------------------------
-- 5. DungeonBrowserPage Quests Tab Renders GJ 6.12 Quest Rewards
------------------------------------------------------------------------
local hub = ns.UI.CommandHub
hub:EnsureWindow()
hub:SelectPage("dungeons")
local dbp = ns.Features.DungeonBrowserPage
dbp:OnShow()
dbp.activeTab = "quests"
dbp.questFaction = "All"
dbp:RenderRight()
assert(type(dbp._dqrByQuestID) == "table" and dbp._dqrByQuestID[1394] ~= nil, "DungeonBrowserPage indexes dungeon_quest_rewards by questID")
assert(string.find(dbp._dqrByQuestID[1394].rewardSummary or "", "[선택]", 1, true) ~= nil, "Choice reward tag '[선택]' preserved in DungeonBrowserPage index")

print("OK: 43_v67_gj612_ranks_async_gold_starter_toast")
