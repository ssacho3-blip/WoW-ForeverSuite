-- Module: ForeverSuite_Data/Pack_balance_1601.lua
-- Responsibility: WoW Forever 1.60.1 (2026-12) verified balance & dungeon quest XP hotfix metadata pack.
--                 Pure declarative data stored on _G.ForeverSuiteData.balance1601 (matching fishingPools pattern);
--                 zero WoW API calls.
local root = _G.ForeverSuiteData
if not root then
    root = { epoch = 0, packs = {} }
    _G.ForeverSuiteData = root
end

root.balance1601 = {
    id = "balance_1601",
    _schema = 6,
    _complete = true,
    builtForInterface = 16001,
    builtForBuild = "71139",
    balancePatch = "1.60.1-202612",
    t1RaidLaunchDateKR = "2026-12-10",
    t1RaidLaunchDateGlobal = "2026-12-09",
    title = "WoW 포에버 1.60.1 밸런스 · 던전 퀘스트 XP 상향",
    entries = {
        {
            id = "forever_1601_hotfix",
            balancePatch = "1.60.1-202612",
            title = "WoW 포에버 1.60.1 밸런스 · 던전 퀘스트 XP 상향",
            staminaHpAbove20 = 15,
            consumableBonusPct = 25,
            outdoorDmgPct = 20,
            dungeon50DmgPct = 10,
            dungeonQuestXpBoost = true,
            t1RaidLaunchDateKR = "2026-12-10",
            t1RaidLaunchDateGlobal = "2026-12-09",
            summary = "20레벨 이상 체력 1당 생명력 +15, 소모품 효과 +25%, 야외 몹 공격력 +20%, 50+ 던전 공격력 +10%, 던전 퀘스트 경험치 상향.",
            dungeonBadge = "1.60.1 던전 퀘스트 XP 상향 추천",
            bisNote = "1.60.1 기준 20+ 체력당 생명력 +15 · 소모품 +25% · 12/10 지하 심굴(10인)·하이잘 정상(20인) 개방",
        },
    },
}
