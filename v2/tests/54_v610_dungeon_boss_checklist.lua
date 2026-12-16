-- Test 54: v6.10.0 Dungeon Unkilled Boss Checklist & Class-Aware Drop HUD + Boss Mouseover Tooltip
-- Covers all 8 verification areas:
-- 1) Live LoD DB cross-verification (35 instances, 373 unique npcID bosses, rare/summon/council classification & tip cleaning)
-- 2) 9-class equipment usability (armor, cloak exception, 1H/2H weapons, shields, relics, GetItemInfoInstant + Fail-Open) & empty-slot upgrade
-- 3) Multi-wing auto-detection (SM / DM / BRD / Strat) & required vs optional kill counting
-- 4) 5-way kill detection pipeline (ENCOUNTER_END, BOSS_KILL, LOOT_READY GetLootSourceInfo, UNIT_HEALTH dead npcID, SavedInstance, right-click manual toggle)
-- 5) C_Secrets fuzzing Fail-Closed across all event & adapter inputs
-- 6) Wipe ghost-run 30-min session persistence + /reload restore + CHAT_MSG_SYSTEM reset
-- 7) Boss mouseover tooltip injection, duplicate-line guard, and ui.tooltipBossDrops=false suppression
-- 8) HUD pill summary, Pin mode (LOW strata + combat fade vs unpinned auto-hide), and Shift+click link

local function Assert(cond, msg)
    assert(cond, "TEST 54 FAILED: " .. tostring(msg))
end

local ns = _G.ForeverSuiteV2
Assert(type(ns) == "table", "ForeverSuiteV2 namespace loaded")

__FS_FIRE_EVENT("PLAYER_LOGIN")

local origLoad = C_AddOns.LoadAddOn
C_AddOns.LoadAddOn = function(name)
    if string.find(tostring(name), "^ForeverSuite_Data") then
        local loaded = __FS_LOAD_DATA_ADDON(name)
        _G.__FS_MOCK.loadedAddOns[name] = loaded
        return loaded, loaded and nil or "LOAD_FAILED"
    end
    return origLoad(name)
end

local DCM = ns.Domain.DungeonChecklistModel
local BiSM = ns.Domain.BiSBrowserModel
local DBM = ns.Domain.DungeonBrowserModel
local GA = ns.Api.GameAdapters
local DBP = ns.Features.DungeonBrowserPage
local TEM = ns.Features.TooltipEnhanceModule
local PS = ns.Api.ProfileStore

Assert(type(DCM) == "table", "DungeonChecklistModel loaded")
Assert(type(BiSM.CanClassUseEquipment) == "function", "BiSBrowserModel.CanClassUseEquipment exists")

-- ============================================================================
-- 1. Live LoD DB Cross-Verification (35 dungeons, 373 unique npcIDs)
-- ============================================================================
local okLoad = DBP:EnsureDataLoaded()
Assert(okLoad == true, "ForeverSuite_Data_Dungeon loads cleanly")
local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
Assert(type(packs) == "table" and type(packs.dungeons) == "table" and type(packs.dungeon_bosses) == "table", "dungeon packs present")

local dungeons = packs.dungeons.entries
local allBosses = packs.dungeon_bosses.entries
Assert(#dungeons >= 35, "at least 35 dungeons loaded (got " .. tostring(#dungeons) .. ")")
Assert(#allBosses >= 373, "at least 373 bosses loaded (got " .. tostring(#allBosses) .. ")")

local idx = DCM.BuildBossIndex(allBosses)
local uniqueNpcCount, positiveNpcCount = 0, 0
for _ in pairs(idx.byNpcID) do uniqueNpcCount = uniqueNpcCount + 1 end
for _, b in ipairs(allBosses) do
    if type(b.npcID) == "number" and b.npcID > 0 then positiveNpcCount = positiveNpcCount + 1 end
end
Assert(uniqueNpcCount == positiveNpcCount and uniqueNpcCount >= 388,
    "every positive boss npcID is unique and coverage >= 388 (" .. tostring(uniqueNpcCount) .. "/" .. tostring(positiveNpcCount) .. " of " .. tostring(#allBosses) .. ")")

-- Verify Korean alias resolution for npcID 11058 (에즈라 그림 / 프라스 샤비) and 11487 (마술사/마법학자 칼렌드리스)
Assert(idx.byNpcID[11058] ~= nil, "npcID 11058 indexed")
Assert(idx.byName["프라스샤비"] == idx.byNpcID[11058], "Korean alias 프라스 샤비 resolves to npcID 11058")
Assert(idx.byName["마법학자칼렌드리스"] == idx.byNpcID[11487], "Korean alias 마법학자 칼렌드리스 resolves to npcID 11487")

-- Verify classification & disclaimer boilerplate cleaning
local rareCount, summonCount, councilCount = 0, 0, 0
for _, b in ipairs(allBosses) do
    local c = DCM.ClassifyBoss(b)
    if c.kind == "rare" then rareCount = rareCount + 1
    elseif c.kind == "summon" then summonCount = summonCount + 1
    elseif c.kind == "council" then councilCount = councilCount + 1
    end
    Assert(not string.find(c.cleanTip, "우두머리 도감 순서입니다", 1, true), "boilerplate stripped: " .. tostring(b.title))
    Assert(not string.find(c.cleanTip, "공개 전리품 자료 보완", 1, true), "date boilerplate stripped: " .. tostring(b.title))
end
Assert(rareCount >= 15, "rare bosses classified (" .. tostring(rareCount) .. ")")
Assert(summonCount >= 10, "summon/special bosses classified (" .. tostring(summonCount) .. ")")
Assert(councilCount >= 20, "council bosses classified (" .. tostring(councilCount) .. ")")

-- Verify ResolveActiveDungeon: numeric instanceID takes precedence even with localized name difference ("아탈학카르 신전" -> instance 109 "가라앉은 사원")
local stByInst = DCM.ResolveActiveDungeon(dungeons, { instanceID = 109, name = "아탈학카르 신전" })
Assert(stByInst and stByInst.id == "st", "instanceID 109 resolves to st even when name differs")
local dmByAlias = DCM.ResolveActiveDungeon(dungeons, { instanceID = nil, name = "죽음의 폐광" })
Assert(dmByAlias and dmByAlias.id == "dm", "alias 죽음의 폐광 resolves to dm")

-- ============================================================================
-- 2. 9-Class Equipment Usability + GetItemInfoInstant + Empty-Slot Upgrade
-- ============================================================================
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "판금", slot = "가슴", equipSlot = 5 }) == false, "Mage cannot wear plate")
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "천", slot = "머리", equipSlot = 1 }) == true, "Mage can wear cloth")
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "천", slot = "등", equipSlot = 15 }) == true, "Mage can wear cloak")
Assert(BiSM.CanClassUseEquipment("WARRIOR", { itemType = "천", slot = "등", equipSlot = 15 }) == true, "Warrior can wear cloak")
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "마법봉", slot = "원거리", equipSlot = 18 }) == true, "Mage can use wand")
Assert(BiSM.CanClassUseEquipment("WARRIOR", { itemType = "마법봉", slot = "원거리", equipSlot = 18 }) == false, "Warrior cannot use wand")
Assert(BiSM.CanClassUseEquipment("WARRIOR", { itemType = "방패", slot = "보조장비", equipSlot = 17 }) == true, "Warrior can use shield")
Assert(BiSM.CanClassUseEquipment("ROGUE", { itemType = "방패", slot = "보조장비", equipSlot = 17 }) == false, "Rogue cannot use shield")
Assert(BiSM.CanClassUseEquipment("PALADIN", { itemType = "성서", slot = "성물", equipSlot = 18 }) == true, "Paladin can use libram")
Assert(BiSM.CanClassUseEquipment("PRIEST", { itemType = "성서", slot = "성물", equipSlot = 18 }) == false, "Priest cannot use libram")
Assert(BiSM.CanClassUseEquipment("HUNTER", { itemType = "활", slot = "원거리", equipSlot = 18 }) == true, "Hunter can use bow")
Assert(BiSM.CanClassUseEquipment("PRIEST", { itemType = "활", slot = "원거리", equipSlot = 18 }) == false, "Priest cannot use bow")
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "도검", slot = "한손", equipSlot = 16 }) == true, "Mage can use 1H sword")
Assert(BiSM.CanClassUseEquipment("MAGE", { itemType = "도검", slot = "양손", equipSlot = 16 }) == false, "Mage cannot use 2H sword")
-- Missing static itemType enriched by live DBC meta (e.g. 7718 Herod's Shoulder = Mail classID=4, subclassID=3)
Assert(BiSM.CanClassUseEquipment("MAGE", { itemID = 7718, slot = "어깨", equipSlot = 3 }, { classID = 4, subclassID = 3 }) == false, "Live DBC mail excluded for Mage")
Assert(BiSM.CanClassUseEquipment("WARRIOR", { itemID = 7718, slot = "어깨", equipSlot = 3 }, { classID = 4, subclassID = 3 }) == true, "Live DBC mail allowed for Warrior")
-- Unknown metadata Fail-Open
Assert(BiSM.CanClassUseEquipment("MAGE", { itemID = 999999, slot = "가슴", equipSlot = 5 }, nil) == true, "Unknown itemType fails open")

-- Empty-slot upgrade & BiS evaluation
local evEmpty = DCM.EvaluateLootForPlayer(
    { itemID = 7720, title = "화이트메인의 모자", itemLevel = 44, equipSlot = 1, itemType = "천", quality = 3 },
    { playerClass = "MAGE", equippedIlvlBySlot = {}, slotOccupied = { [1] = false }, equippedReadable = true, bisSet = { [7720] = true } }
)
Assert(evEmpty.usable == true and evEmpty.isEmptySlotUpgrade == true and evEmpty.isBiS == true, "Empty-slot + BiS upgrade detected")
Assert(string.find(evEmpty.badge, "★BiS", 1, true) and string.find(evEmpty.badge, "빈슬롯", 1, true), "Empty-slot BiS badge formatted")

local evDelta = DCM.EvaluateLootForPlayer(
    { itemID = 7720, title = "화이트메인의 모자", itemLevel = 44, equipSlot = 1, itemType = "천", quality = 3 },
    { playerClass = "MAGE", equippedIlvlBySlot = { [1] = 36 }, slotOccupied = { [1] = true }, equippedReadable = true, bisSet = {} }
)
Assert(evDelta.delta == 8 and evDelta.isUpgrade == true and evDelta.badge == "+8▲", "iLvl +8 upgrade delta computed")

-- ============================================================================
-- 3. Multi-Wing Detection & Required vs Optional Split
-- ============================================================================
Assert(DCM.DetectWingFromContext("sm", "붉은십자군 무기고", nil) == "armory", "SM subZone detects armory wing")
Assert(DCM.DetectWingFromContext("diremaul", "고르독 광장", nil) == "north", "DM subZone detects north wing")
Assert(DCM.DetectWingFromContext("strat", nil, 22) == "live", "Strat order 22 (Ezra/Fras) belongs to live wing")
Assert(DCM.DetectWingFromContext("brd", nil, 41) == "prison", "BRD order 41 (Theldren) belongs to prison/arena wing")

local smDungeon = DCM.ResolveActiveDungeon(dungeons, { instanceID = 189, name = "붉은십자군 수도원" })
local smBosses = DBM.GetBossesForDungeon(allBosses, smDungeon)
local smCathedralVM = DCM.BuildChecklistViewModel(smDungeon, smBosses, DBP.lootByID, {}, { wingKey = "cathedral", dropFilter = "all" })
Assert(#smCathedralVM.bossEntries == 3, "SM Cathedral wing has exactly 3 bosses (Fairbanks, Mograine, Whitemane)")

-- BRD required vs optional separation (rare Pyromancer Loregrain & summon Theldren are optional)
local brdDungeon = DCM.ResolveActiveDungeon(dungeons, { instanceID = 230, name = "검은바위 나락" })
local brdBosses = DBM.GetBossesForDungeon(allBosses, brdDungeon)
local brdVM = DCM.BuildChecklistViewModel(brdDungeon, brdBosses, DBP.lootByID, {}, { wingKey = "all", dropFilter = "all" })
Assert(brdVM.optionalTotal >= 10 and brdVM.requiredTotal > 0, "BRD separates optional (" .. tostring(brdVM.optionalTotal) .. ") vs required (" .. tostring(brdVM.requiredTotal) .. ")")

-- ============================================================================
-- 4. 5-Way Kill Detection Pipeline + Idempotency + Manual Right-Click Toggle
-- ============================================================================
local prevIsInInstance = _G.IsInInstance
local prevGetInstanceInfo = _G.GetInstanceInfo
local prevGetSubZoneText = _G.GetSubZoneText
local prevGetNumLootItems = _G.GetNumLootItems
local prevGetLootSourceInfo = _G.GetLootSourceInfo
local prevUnitIsDead = _G.UnitIsDead
local prevUnitIsPlayer = _G.UnitIsPlayer
local prevUnitGUID = _G.UnitGUID
local prevUnitName = _G.UnitName
local prevUnitExists = _G.UnitExists
local prevGetNumSaved = _G.GetNumSavedInstances
local prevGetSavedInfo = _G.GetSavedInstanceInfo
local prevGetSavedEnc = _G.GetSavedInstanceEncounterInfo
local prevTime = _G.time
local prevInCombat = _G.InCombatLockdown

local mockEpoch = 1700000000
_G.time = function() return mockEpoch end
_G.InCombatLockdown = function() return false end

-- Enter Stratholme (instanceID = 329)
_G.IsInInstance = function() return true, "party" end
_G.GetInstanceInfo = function() return "스트라솔름", "party", 1, "일반", 5, 0, false, 329 end
_G.GetSubZoneText = function() return "붉은십자군 광장" end
_G.GetNumSavedInstances = function() return 0 end

DBP.activeRun = nil
PS:SetActiveDungeonRun(nil)
DBP:OnInstanceChanged()
Assert(DBP.activeRun ~= nil and DBP.activeRun.instanceID == 329, "activeRun initialized for Stratholme (329)")
Assert(DBP.quickLootWing == "live", "Stratholme subZone auto-focused live wing")

-- Path 1a: ENCOUNTER_END ("잔혹한 티미", npcID=10808)
local ok1 = DBP:OnBossKilled("잔혹한 티미", 1)
Assert(ok1 == true, "Path 1a ENCOUNTER_END recorded Timmy")
Assert(DBP:IsBossKilledInActiveRun(10808, "잔혹한 티미") == true, "Timmy marked killed by npcID")
-- Idempotency check
local ok1Dup = DBP:OnBossKilled("잔혹한 티미", 1)
Assert(ok1Dup == false, "Duplicate ENCOUNTER_END is idempotent")
Assert(#DBP.activeRun.bossesKilled == 1, "Boss kill list has 1 entry after duplicate")

-- Path 1b: BOSS_KILL ("포병대장 윌리", npcID=10997)
local ok1b = DBP:OnBossKillEvent(473, "포병대장 윌리")
Assert(ok1b == true and DBP:IsBossKilledInActiveRun(10997, "포병대장 윌리") == true, "Path 1b BOSS_KILL recorded Cannon Master Willey")

-- Path 2: LOOT_READY + GetLootSourceInfo corpse GUID WITH positive death corroboration (npcID=10811 기록관 갈포드)
_G.GetNumLootItems = function() return 2 end
_G.GetLootSourceInfo = function(slot)
    if slot == 1 then return "Creature-0-3773-329-99-10811-00001A2B3C", 1 end
    return nil
end
_G.UnitIsDead = function(u) return u == "mouseover" end
_G.UnitIsPlayer = function() return false end
_G.UnitGUID = function(u) return (u == "mouseover") and "Creature-0-3773-329-99-10811-00001A2B3C" or nil end
local lootRec = DBP:OnLootReadyScan()
Assert(lootRec == 1 and DBP:IsBossKilledInActiveRun(10811, "기록관 갈포드") == true, "Path 2 LOOT_READY corpse GUID with positive death corroboration recorded Galford (10811)")

-- Path 3: UNIT_HEALTH / UPDATE_MOUSEOVER_UNIT dead npcID=11058 ("프라스 샤비" -> matches "에즈라 그림")
_G.UnitIsDead = function(u) return u == "target" end
_G.UnitIsPlayer = function() return false end
_G.UnitGUID = function(u) return (u == "target") and "Creature-0-3773-329-99-11058-0000999999" or nil end
_G.UnitName = function(u) return (u == "target") and "프라스 샤비" or "플레이어" end
local ok3 = DBP:OnUnitMayHaveDied("target")
Assert(ok3 == true and DBP:IsBossKilledInActiveRun(11058, "에즈라 그림") == true, "Path 3 dead unit GUID matched Fras Siabi -> Ezra Grimm (11058)")

-- Trash mob (non-boss npcID=999999) ignored
_G.UnitGUID = function(u) return (u == "mouseover") and "Creature-0-3773-329-99-999999-0000111111" or nil end
_G.UnitName = function(u) return (u == "mouseover") and "일반 구울" or "플레이어" end
_G.UnitIsDead = function(u) return u == "mouseover" end
Assert(DBP:OnUnitMayHaveDied("mouseover") == false, "Dead trash mob is ignored")

-- Path 4: SavedInstance lockout sync ("남작 리븐데어", npcID=10440)
_G.GetNumSavedInstances = function() return 1 end
_G.GetSavedInstanceInfo = function() return "스트라솔름", 123, 3600, 1, true, false, 0, false, 5, "일반", 1, 1, false, 329 end
_G.GetSavedInstanceEncounterInfo = function() return "남작 리븐데어", nil, true end
local lockAdded = DBP:SyncSavedLockoutKills()
Assert(lockAdded == 1 and DBP:IsBossKilledInActiveRun(10440, "남작 리븐데어") == true, "Path 4 SavedInstance synced Baron Rivendare")

-- Path 5: Right-click manual override toggle (toggle Timmy OFF then ON)
local timmyBoss = idx.byNpcID[10808]
local okM1, stateM1 = DBP:ToggleBossManualKilled(timmyBoss)
Assert(okM1 == true and stateM1 == false and DBP:IsBossKilledInActiveRun(10808, "잔혹한 티미") == false, "Manual right-click overrides auto-kill to unkilled")
local okM2, stateM2 = DBP:ToggleBossManualKilled(timmyBoss)
Assert(okM2 == true and stateM2 == true and DBP:IsBossKilledInActiveRun(10808, "잔혹한 티미") == true, "Manual right-click restores killed state")

-- ============================================================================
-- 5. C_Secrets Fuzzing Fail-Closed
-- ============================================================================
if type(_G.FS_MakeSecret) == "function" then
    local secName = _G.FS_MakeSecret("발나자르")
    local secBool = _G.FS_MakeSecret(1)
    local secUnit = _G.FS_MakeSecret("target")
    local secGuid = _G.FS_MakeSecret("Creature-0-1-329-1-10813-0001")
    local secSys  = _G.FS_MakeSecret("스트라솔름 인스턴스가 초기화되었습니다.")

    Assert(DBP:OnBossKilled(secName, 1) == false, "Secret encounterName fails closed")
    Assert(DBP:OnBossKilled("발나자르", secBool) == false, "Secret success flag fails closed")
    Assert(DBP:OnBossKillEvent(1, secName) == false, "Secret BOSS_KILL name fails closed")
    Assert(DBP:OnUnitMayHaveDied(secUnit) == false, "Secret unit token fails closed")
    Assert(GA.ParseCreatureNpcIdFromGUID(secGuid) == nil, "Secret GUID fails closed")
    Assert(DBP:OnSystemMessage(secSys) == false, "Secret system message fails closed")
    Assert(DBP:IsBossKilledInActiveRun(10813, "발나자르") == false, "Balnazzar not falsely marked killed")
end

-- ============================================================================
-- 6. Wipe Ghost-Run Preservation (30 min TTL) & /reload Restore + System Reset
-- ============================================================================
-- Leave instance as ghost (inInst = false)
_G.IsInInstance = function() return false, "none" end
_G.GetInstanceInfo = function() return "동부 역병지대", "none", 0, "", 0, 0, false, 0 end
DBP:OnInstanceChanged()
local savedRun = PS:GetActiveDungeonRun()
Assert(DBP.activeRun == nil, "Leaving instance clears live activeRun cleanly")
Assert(savedRun ~= nil and savedRun.suspendedAt == mockEpoch, "Wipe/ghost exit persists suspended snapshot to ForeverSuiteV2CharDB")

-- Simulate /reload (wipe Lua memory activeRun) and re-enter 5 minutes later (300s <= 1800s)
DBP.activeRun = nil
mockEpoch = mockEpoch + 300
_G.IsInInstance = function() return true, "party" end
_G.GetInstanceInfo = function() return "스트라솔름", "party", 1, "일반", 5, 0, false, 329 end
DBP:OnInstanceChanged()
Assert(DBP.activeRun ~= nil and DBP.activeRun.suspendedAt == nil, "Re-entering within 30 min after /reload restores activeRun")
Assert(DBP:IsBossKilledInActiveRun(10811, "기록관 갈포드") == true, "Restored run preserves Galford kill")
Assert(DBP:IsBossKilledInActiveRun(11058, "에즈라 그림") == true, "Restored run preserves Ezra/Fras kill")

-- System reset message tight scope & undo check
Assert(DBP:OnSystemMessage("특성이 초기화되었습니다.") == false, "Non-instance reset message (talent) ignored")
Assert(DBP:OnSystemMessage("폐광 인스턴스가 초기화되었습니다.") == false, "Other-dungeon reset message ignored while in Stratholme")
Assert(DBP:OnSystemMessage("스트라솔름 인스턴스가 초기화되었습니다.") == true, "Matching instance reset message detected")
Assert(DBP.activeRun == nil and PS:GetActiveDungeonRun() == nil, "System reset clears activeRun and persisted run")
Assert(DBP:UndoLastReset() == true and DBP.activeRun ~= nil and DBP:IsBossKilledInActiveRun(10811, "기록관 갈포드") == true, "UndoLastReset restores 1-gen snapshot")

-- Pickpocket false-kill prevention (including post-stealth LOOT_READY with NO dead evidence AND mismatched spawn GUID!)
local prevIsStealthed = _G.IsStealthed
_G.IsStealthed = function() return false end
_G.UnitIsDead = function() return nil end
_G.UnitGUID = function() return nil end
_G.GetNumLootItems = function() return 1 end
_G.GetLootSourceInfo = function() return "Creature-0-3773-329-99-10813-0000777777", 1 end
local pickRec = DBP:OnLootReadyScan()
Assert(pickRec == 0 and DBP:IsBossKilledInActiveRun(10813, "발나자르") == false, "Post-stealth LOOT_READY without positive death corroboration does NOT award false kill credit")
-- Different dead spawn with SAME npcID (mismatched spawn GUID) must NOT corroborate loot from a different spawn
_G.UnitIsDead = function(u) return u == "target" end
_G.UnitIsPlayer = function() return false end
_G.UnitGUID = function(u) return (u == "target") and "Creature-0-3773-329-99-10813-0000OTHER1" or nil end
local mismatchRec = DBP:OnLootReadyScan()
Assert(mismatchRec == 0 and DBP:IsBossKilledInActiveRun(10813, "발나자르") == false, "Mismatched spawn GUID dead unit does NOT corroborate loot from different spawn")
_G.IsStealthed = prevIsStealthed

-- Paired physical slot evaluation: Ring 11 occupied (40) + Ring 12 verified empty -> empty-slot upgrade!
local evRingEmpty = DCM.EvaluateLootForPlayer(
    { itemID = 11824, title = "반지 테스트", itemLevel = 50, equipSlot = 11, quality = 3 },
    {
        playerClass = "MAGE",
        physicalSlots = {
            [11] = { readable = true, occupied = true, ilvl = 40 },
            [12] = { readable = true, occupied = false, ilvl = nil },
        },
        equippedReadable = true,
    }
)
Assert(evRingEmpty.isEmptySlotUpgrade == true and evRingEmpty.isUpgrade == true, "Paired ring with empty slot 12 detects empty-slot upgrade")

-- Paired physical slot evaluation: Ring 11 occupied (40) + Ring 12 unreadable -> does NOT fabricate empty slot
local evRingUnreadable = DCM.EvaluateLootForPlayer(
    { itemID = 11824, title = "반지 테스트", itemLevel = 50, equipSlot = 11, quality = 3 },
    {
        playerClass = "MAGE",
        physicalSlots = {
            [11] = { readable = true, occupied = true, ilvl = 40 },
            [12] = { readable = false, occupied = nil, ilvl = nil },
        },
        equippedReadable = true,
    }
)
Assert(evRingUnreadable.isEmptySlotUpgrade == false, "Unreadable ring slot 12 never fabricates empty-slot upgrade")

-- Strict allowlist on GetDeadCreatureIdentity: arena1 / party1 / unreadable UnitIsPlayer rejected
_G.UnitIsDead = function() return true end
_G.UnitIsPlayer = function() return false end
_G.UnitGUID = function() return "Creature-0-3773-329-99-10813-0000777777" end
local nidArena = GA.GetDeadCreatureIdentity("arena1")
Assert(nidArena == nil, "Strict allowlist rejects arena1 token")
_G.UnitIsPlayer = function() return nil end
local nidUnknownPlayer = GA.GetDeadCreatureIdentity("target")
Assert(nidUnknownPlayer == nil, "Unreadable UnitIsPlayer fails closed")

-- Snapshot deep-copy isolation: mutating activeRun after restore never aliases persisted charDB or runHistory
local persistedBefore = PS:GetActiveDungeonRun()
DBP.activeRun.manualOverride[10813] = true
Assert(persistedBefore.manualOverride[10813] == nil, "Deep-copy isolation prevents activeRun mutations from aliasing charDB")
DBP.activeRun.manualOverride[10813] = nil
DBP:ResetActiveRunChecklist()
DBP.activeRun = nil
PS:SetActiveDungeonRun(nil)

-- ============================================================================
-- 7. Boss Mouseover Tooltip Injection, Deduplication & Toggle Suppression
-- ============================================================================
-- Re-enter Stratholme and kill Timmy so tooltip shows [처치 완료 V] for Timmy and [미처치] for Willey
DBP:OnInstanceChanged()
DBP:OnBossKilled("잔혹한 티미", 1)

local capturedLines = {}
local mockTooltip = {
    AddLine = function(_, left)
        capturedLines[#capturedLines + 1] = { left = left }
    end,
    AddDoubleLine = function(_, left, right)
        capturedLines[#capturedLines + 1] = { left = left, right = right }
    end,
    IsForbidden = function() return false end,
}

_G.UnitExists = function() return true end
_G.UnitIsPlayer = function() return false end
_G.UnitName = function() return "포병대장 윌리" end
_G.UnitGUID = function() return "Creature-0-3773-329-99-10997-0000123456" end
local prevUnitClass = _G.UnitClass
_G.UnitClass = function() return "마법사", "MAGE" end

PS:Set("ui", "tooltipBossDrops", true)
local added1 = TEM:OnUnitTooltip(mockTooltip, "mouseover", {})
Assert(added1 >= 2, "Boss mouseover tooltip injected header + drops (added=" .. tostring(added1) .. ")")
Assert(string.find(capturedLines[1].left, "★ 던전 보스", 1, true) ~= nil, "First boss line has ★ 던전 보스 prefix")
Assert(capturedLines[1].right == "[미처치]", "Unkilled boss tooltip shows [미처치]")

-- Duplicate-line guard: passing existingLines containing "★ 던전 보스" adds 0 boss lines
local beforeLen = #capturedLines
local addedDup = TEM:OnUnitTooltip(mockTooltip, "mouseover", { "★ 던전 보스 · 스트라솔름" })
Assert(addedDup == 0 and #capturedLines == beforeLen, "Duplicate boss tooltip call adds 0 lines")

-- Toggle off suppression
PS:Set("ui", "tooltipBossDrops", false)
local addedOff = TEM:OnUnitTooltip(mockTooltip, "mouseover", {})
Assert(addedOff == 0, "ui.tooltipBossDrops=false suppresses boss tooltip lines")
PS:Set("ui", "tooltipBossDrops", true)

-- ============================================================================
-- 8. HUD Checklist Popup, Pin Mode & Combat Fade Safety
-- ============================================================================
local shown = DBP:ToggleQuickLootPopup()
Assert(shown == true and DBP.quickLootPopup and DBP.quickLootPopup:IsShown(), "QuickLoot checklist popup opens")
Assert(DBP.quickLootVM and #DBP.quickLootVM.rows > 0, "Checklist ViewModel populated rows")

-- Unpinned: combat start hides popup
DBP:SetQuickLootPinned(false)
DBP:OnCombatChanged(true)
Assert(not DBP.quickLootPopup:IsShown(), "Unpinned checklist hides on combat enter")

-- Pinned: stays visible on combat enter in L0_HUD strata with combat fade alpha (when combatFade=true)
ns.Api.ProfileStore:Set("quest", "combatFade", true)
DBP:ToggleQuickLootPopup()
DBP:SetQuickLootPinned(true)
DBP:OnCombatChanged(true)
Assert(DBP.quickLootPopup:IsShown(), "Pinned checklist stays visible in combat")
Assert(DBP.quickLootPopup:GetFrameStrata() == ns.UI.Tokens.ELEVATION.L0_HUD, "Pinned checklist drops to LOW strata")
Assert(DBP.quickLootPopup:GetAlpha() < 0.6, "Pinned checklist fades alpha in combat")
DBP:OnCombatChanged(false)
Assert(DBP.quickLootPopup:GetAlpha() == 1.0, "Pinned checklist restores alpha out of combat")
ns.Api.ProfileStore:Set("quest", "combatFade", false)
DBP:SetQuickLootPinned(false)
DBP.quickLootPopup:Hide()

-- Restore mocks cleanly
_G.IsInInstance = prevIsInInstance
_G.GetInstanceInfo = prevGetInstanceInfo
_G.GetSubZoneText = prevGetSubZoneText
_G.GetNumLootItems = prevGetNumLootItems
_G.GetLootSourceInfo = prevGetLootSourceInfo
_G.UnitIsDead = prevUnitIsDead
_G.UnitIsPlayer = prevUnitIsPlayer
_G.UnitGUID = prevUnitGUID
_G.UnitName = prevUnitName
_G.UnitExists = prevUnitExists
_G.GetNumSavedInstances = prevGetNumSaved
_G.GetSavedInstanceInfo = prevGetSavedInfo
_G.GetSavedInstanceEncounterInfo = prevGetSavedEnc
_G.time = prevTime
_G.InCombatLockdown = prevInCombat
_G.UnitClass = prevUnitClass
DBP.activeRun = nil
PS:SetActiveDungeonRun(nil)

print("PASS: 54_v610_dungeon_boss_checklist (all 8 verification areas passed)")
