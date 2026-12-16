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
    hotfixRevision = "2026-12-16-mid",
    t1RaidLaunchDateKR = "2026-12-10",
    t1RaidLaunchDateGlobal = "2026-12-09",
    title = "WoW 포에버 1.60.1 밸런스 · 12월 중순 직업/레이드 핫픽스",
    entries = {
        {
            id = "forever_1601_hotfix",
            balancePatch = "1.60.1-202612",
            hotfixRevision = "2026-12-16-mid",
            title = "WoW 포에버 1.60.1 밸런스 · 던전 퀘스트 XP 상향",
            staminaHpAbove20 = 15,
            consumableBonusPct = 25,
            outdoorDmgPct = 20,
            dungeon50DmgPct = 10,
            raidMeleeNerfPct = 25,
            dungeonQuestXpBoost = true,
            t1RaidLaunchDateKR = "2026-12-10",
            t1RaidLaunchDateGlobal = "2026-12-09",
            naturalFlaskNote = "자연의 영약 4종(#274273~274276: 정확성·공격성·정밀함·신속함): 지하 심굴·하이잘 정상 필수 영약",
            essenceDisenchantNote = "유연한 자연의 정수 (Malleable Essence of Nature, #274030): T1 레이드 에픽 마력 추출 → 티어 제작 재료",
            classHotfixesMidDec = {
                "성기사: 신성 충격 기본 치유량 2배 상향 · 빛의 서약 마나 소모 제거",
                "사제: 회개 기본 치유량 2배 상향 · 마력 주입 시전자 자가 동시 적용",
                "주술사: 성난 해일 쿨타임 12초→8초 단축 및 즉시 치유 · 연쇄 치유 보너스 상향",
                "전사: 찌르기 일격 분노 소모→15 생성 전환 · 지하 심굴/하이잘 근접 피해 -25%",
            },
            summary = "20+ 체력당 생명력 +15, 소모품 +25%, 던전 퀘스트 XP 상향, 12월 중순 직업 밸런스(신충·회개 2배/성난해일 8초/찌르기 분노+15) 및 T1 레이드 근접 피해 -25%.",
            dungeonBadge = "1.60.1 던전 퀘스트 XP 상향 추천",
            bisNote = "1.60.1(12월 중순) 체력+15 · 소모품+25% · T1 자연의 영약 & 가단성 자연의 정수 메타 반영",
        },
    },
}
