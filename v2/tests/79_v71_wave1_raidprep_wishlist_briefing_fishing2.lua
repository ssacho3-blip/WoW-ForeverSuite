-- Test 79: ForeverSuite v7.1.0 Wave 1 — S1 RaidPrepChecker, S2 GearHuntWishlist, S3 BossBriefing, S4 Fishing 2.0 & FishRadar Pivot
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local passed = 0
local function assertEq(actual, expected, msg)
    assert(actual == expected, ("FAIL [%s]: expected=%s, actual=%s"):format(msg, tostring(expected), tostring(actual)))
    passed = passed + 1
end
local function assertTrue(cond, msg)
    assert(cond, "FAIL [" .. tostring(msg) .. "]")
    passed = passed + 1
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- S1: RaidPrepModel & RaidPrepHud (OOC Raid Buff/Flask/Food/Soulstone Check)
------------------------------------------------------------------------
do
    local RPM = ns.Domain.RaidPrepModel
    assertTrue(type(RPM) == "table", "S1: RaidPrepModel must exist")

    local roster = {
        {
            name = "탱커", classFile = "WARRIOR", online = true, dead = false, aurasReadable = true,
            auras = {
                { name = "신의 권능: 인내", spellId = 21562 },
                { name = "자연의 영약", spellId = 0 },
                { name = "포만감", spellId = 0 },
            },
        },
        {
            name = "사제힐", classFile = "PRIEST", online = true, dead = false, aurasReadable = true,
            auras = {
                { name = "신의 권능: 인내", spellId = 21562 },
                { name = "영혼석 부활", spellId = 20707 },
            },
        },
        {
            name = "흑마딜", classFile = "WARLOCK", online = true, dead = false, aurasReadable = true,
            auras = {},
        },
        {
            name = "비밀유저", classFile = "MAGE", online = true, dead = false, aurasReadable = false,
            auras = {},
        },
    }

    local summary = RPM.EvaluateRaidPrep(roster, { inCombat = false })
    assertEq(summary.totalChecked, 4, "S1: totalChecked=4")
    assertEq(summary.flaskOk, 1, "S1: 1 member has Natural Flask")
    assertEq(summary.foodOk, 1, "S1: 1 member has Well Fed")
    assertEq(summary.soulstoneCount, 1, "S1: 1 soulstone detected when Warlock present")
    assertEq(summary.unknownCount, 1, "S1: 1 unreadable/secret aura member counted as unknown (Fail-Closed)")
    assertEq(#summary.missingFlask, 2, "S1: 2 readable members missing flask (never accuses secret member)")
    assertEq(#summary.missingClassBuffs.FORT, 1, "S1: only 흑마딜 missing FORT (비밀유저 excluded)")

    -- Fail-Closed in combat: must never accuse anyone
    local combatSummary = RPM.EvaluateRaidPrep(roster, { inCombat = true })
    assertEq(combatSummary.status, "IN_COMBAT", "S1: combat eval must Fail-Closed as IN_COMBAT")
    assertEq(#combatSummary.missingFlask, 0, "S1: combat eval must have 0 false accusations")

    local report = RPM.FormatMissingPrepReport(summary, 240)
    assertTrue(type(report) == "string" and #report > 0 and #report <= 240, "S1: chat report must be <= 240 bytes")
    assertTrue(report:find("영약", 1, true) ~= nil, "S1: report mentions missing flask")
    assertTrue(report:find("|", 1, true) == nil, "S1(P2-1): report must not contain '|' stripped by SendChatSafe")

    -- P2-1: Tight maxBytes must truncate segment 1 instead of returning bare prefix
    local tight = RPM.FormatMissingPrepReport(summary, 60)
    assertTrue(#tight <= 60 and #tight > #"[도핑점검] ", "S1(P2-1): tight maxBytes truncates gracefully")

    -- P0-6: Offline Priest/Warlock must NOT accuse online raiders of missing FORT/Soulstone
    local offlineCasterSummary = RPM.EvaluateRaidPrep({
        { name = "온라인전사", classFile = "WARRIOR", online = true, dead = false, aurasReadable = true, auras = {} },
        { name = "오프사제", classFile = "PRIEST", online = false, dead = false, aurasReadable = false, auras = {} },
        { name = "오프흑마", classFile = "WARLOCK", online = false, dead = false, aurasReadable = false, auras = {} },
    }, { inCombat = false })
    assertEq(#offlineCasterSummary.missingClassBuffs.FORT, 0, "S1(P0-6): offline Priest must not require FORT")
    assertEq(offlineCasterSummary.hasWarlock, false, "S1(P0-6): offline Warlock must not require Soulstone")

    assertTrue(type(ns.Features.RaidPrepHud) == "table", "S1: RaidPrepHud feature must exist")
    assertTrue(type(ns.Features.RaidPrepHud.ScanNow) == "function", "S1: RaidPrepHud.ScanNow must exist")
end

------------------------------------------------------------------------
-- S2: GearWishlistModel & BiS/Tooltip/Loot Integration
------------------------------------------------------------------------
do
    local GWM = ns.Domain.GearWishlistModel
    assertTrue(type(GWM) == "table", "S2: GearWishlistModel must exist")

    local list = {}
    local ok1, st1 = GWM.AddItem(list, { itemID = 19019, name = "우레폭풍", source = "화산 심장부" })
    assertTrue(ok1 == true and st1 == "ADDED", "S2: AddItem inserts new target item")
    local okDup, stDup = GWM.AddItem(list, { itemID = 19019, name = "우레폭풍" })
    assertTrue(okDup == false and stDup == "DUPLICATE", "S2: duplicate itemID rejected")
    assertTrue(GWM.HasItem(list, 19019) == true, "S2: HasItem returns true")

    GWM.AddItem(list, { itemID = 18803, name = "핀클의 용암 굴착기", source = "지하 심굴" })
    assertEq(#GWM.FilterActive(list), 2, "S2: 2 active wishlist items")

    local matched = GWM.MatchLootMessage(list, "전리품을 획득했습니다: |cffff8000|Hitem:19019::::::::60:::::::|h[우레폭풍]|h|r")
    assertTrue(type(matched) == "table" and matched.itemID == 19019, "S2: MatchLootMessage detects self loot")

    -- P1-1: Other players' loot and Need/Greed roll lines must NEVER falsely mark wishlist obtained!
    assertEq(GWM.MatchLootMessage(list, "홍길동님이 아이템을 획득했습니다: |cffff8000|Hitem:19019::::::::60:::::::|h[우레폭풍]|h|r"), nil, "S2(P1-1): teammate loot ignored")
    assertEq(GWM.MatchLootMessage(list, "입찰을 선택했습니다: |cffff8000|Hitem:19019::::::::60:::::::|h[우레폭풍]|h|r"), nil, "S2(P1-1): roll choice line ignored")

    local okMark = GWM.MarkObtained(list, 19019, 1000)
    assertTrue(okMark == true, "S2: MarkObtained succeeds")
    assertEq(#GWM.FilterActive(list), 1, "S2: obtained item filtered out of active list")

    local okRem = GWM.RemoveItem(list, 18803)
    assertTrue(okRem == true and GWM.HasItem(list, 18803) == false, "S2: RemoveItem removes item")

    -- Feature wiring
    assertTrue(type(ns.Features.GearWishlistModule) == "table", "S2: GearWishlistModule must exist")
    assertTrue(ns.Features.GearWishlistModule:ToggleItem({ itemID = 22691, name = "타락한 파멸의 인도자", source = "낙스라마스" }) == true, "S2: module ToggleItem adds")
    assertTrue(ns.Features.GearWishlistModule:HasItem(22691) == true, "S2: module HasItem true after toggle")
end

------------------------------------------------------------------------
-- S3: BossBriefingModel & 1-Click Raid Callout + Role Filter
------------------------------------------------------------------------
do
    local BBM = ns.Domain.BossBriefingModel
    assertTrue(type(BBM) == "table", "S3: BossBriefingModel must exist")

    local sampleBoss = {
        name = "한기포효",
        dungeon = "지하 심굴",
        summary = "탱커 교대 3중첩 필수. 힐러는 냉기 회오리 직후 광역 치유 집중. 딜러는 얼음 토템 최우선 점사 및 산개 유지.",
        roleTips = {
            tank = "냉기 약화 3중첩 시 도발 인계",
            healer = "냉기 회오리 직후 공대 광역 치유 집중",
            dps = "얼음 토템 최우선 점사 · 8m 산개",
        },
    }

    local tankBrief = BBM.BuildRoleBriefing(sampleBoss, "tank")
    assertTrue(tankBrief:find("도발 인계", 1, true) ~= nil, "S3: tank role briefing returns tank tip")

    local lines = BBM.BuildChatLines(sampleBoss, "all", 3)
    assertTrue(type(lines) == "table" and #lines >= 1 and #lines <= 3, "S3: BuildChatLines returns 1..3 lines")
    for i = 1, #lines do
        assertTrue(#lines[i] <= 220, "S3: chat line " .. i .. " within 220 bytes")
    end

    assertTrue(BBM.CanBroadcast(100, 90, 5) == true, "S3: cooldown elapsed allows broadcast")
    assertTrue(BBM.CanBroadcast(100, 98, 5) == false, "S3: within cooldown blocks spam")

    assertTrue(type(ns.Features.DungeonBrowserPage.BroadcastBossBriefing) == "function", "S3: DungeonBrowserPage.BroadcastBossBriefing exists")
end

------------------------------------------------------------------------
-- S4: FishingCycleModel (Nightfin/Sunscale/Winter Squid + Openable Clams) & FishRadar Pivot
------------------------------------------------------------------------
do
    local FCM = ns.Domain.FishingCycleModel
    assertTrue(type(FCM) == "table", "S4: FishingCycleModel must exist")

    -- 02:30 in December -> Nightfin Snapper peak (00:00..06:00, 210m left) + Winter Squid season
    local nightEval = FCM.EvaluateCycleFish(2, 30, 12, 16)
    assertTrue(type(nightEval) == "table", "S4: nightEval returned")
    assertEq(nightEval.primary.itemID, 13759, "S4: Nightfin Snapper active at 02:30")
    assertEq(nightEval.primary.remainingMin, 210, "S4: 210 minutes remaining until 06:00")
    assertTrue(nightEval.winterSquidSeason == true, "S4: Dec 16 is Winter Squid season")

    -- 13:00 in December -> Winter Squid peak (12:00..18:00) & Sunscale Salmon
    local noonEval = FCM.EvaluateCycleFish(13, 0, 12, 16)
    assertTrue(type(noonEval) == "table" and noonEval.primary ~= nil, "S4: noonEval has primary fish")
    assertEq(noonEval.winterSquidPeak, true, "S4: 13:00 Dec is Winter Squid peak")

    -- Fail-Closed invalid clock
    assertEq(FCM.EvaluateCycleFish(nil, nil, 12, 16), nil, "S4: invalid clock returns nil (Zero Fabricated Status)")

    -- Openable fishing items (clams / wreckage trunks)
    local bestOpen = FCM.FindBestOpenableInBags({
        { itemID = 6948, count = 1, isLocked = false }, -- Hearthstone (not openable)
        { itemID = 7973, count = 4, isLocked = false }, -- Big-mouth Clam
        { itemID = 21113, count = 2, isLocked = false }, -- Watertight Trunk (higher priority)
    })
    assertTrue(type(bestOpen) == "table" and bestOpen.itemID == 21113 and bestOpen.count == 2, "S4: prioritizes trunk over clam")

    -- FishRadar pivot: default hover alert opt-in (false) so users aren't misled
    local hoverDef = ns.Api.ProfileStore:Get("profession", "fishingPoolHoverAlert")
    assertEq(hoverDef, false, "S4: fishingPoolHoverAlert default must be false (opt-in pivot)")
    assertTrue(type(ns.Secure.FishingCastButton.EnsureExtraOpenButton) == "function", "S4: Secure extra open button exists")
end

print(("PASS: 79_v71_wave1_raidprep_wishlist_briefing_fishing2 (%d assertions)"):format(passed))
