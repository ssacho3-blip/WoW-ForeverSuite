-- Module: ForeverSuite_Data_Dungeon/Pack_raid_t1_overrides.lua
-- Responsibility: Single-file live hotswap override table for WoW Forever Tier 1 Raids
--                 (지하 심굴 · 하이잘 정상). Post-launch instanceID, npcID, exact Korean boss names,
--                 and verified loot itemsCsv are patched ONLY here without touching core modules.
--                 Merge precedence: override > base (Pure Domain: DungeonBrowserModel.Merge*).
if type(_G.ForeverSuite_RegisterPack) ~= "function" then return end

_G.ForeverSuite_RegisterPack("raid_t1_overrides", 6, {
    title = "WoW 포에버 Tier 1 공격대 라이브 핫스왑 오버라이드",
    category = "dungeon",
    balancePatch = "1.60.1-202612",
    overrideRevision = "2026-12-07-prelaunch",
}, 1, 1, {
    -- Post-launch example entry shape (leave empty until 2026-12-10 live verification; Zero Fabricated Data!):
    -- { target = "dungeon", id = "barrow_deeps", instance = 3100, launchStatus = "개방 완료" },
    -- { target = "boss", bossKey = "hyjal_summit_01", npcID = 270001, title = "실제 보스명", itemsCsv = "280001,280002", itemCount = 2, status = "verified" },
})
