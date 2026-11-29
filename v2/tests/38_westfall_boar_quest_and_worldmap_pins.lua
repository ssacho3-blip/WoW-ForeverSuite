-- Test 38: Westfall Boar Korean Compound Matching (`뿔엄니멧돼지` <-> `뿔엄니 돼지 간`),
--          C_TooltipInfo.GetUnit + LeaderBoard Fallback, Multi-Quest Target Pill,
--          and Westfall Active Objective (`★`) / Turn-In (`?`) WorldMap Pins + Strata Promotion.
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local TM = ns.Domain.TooltipModel
local TEM = ns.Features.TooltipEnhanceModule
local WMO = ns.Features.WorldMapOverlay

------------------------------------------------------------------------
-- 1. Korean compound-species mismatch: `뿔엄니멧돼지` vs `뿔엄니 돼지 간: 5/8` & `뿔엄니 돼지 주둥이: 4/3`
------------------------------------------------------------------------
local westfallQuests = {
    {
        questID = 22,
        title = "뿔엄니멧돼지 간 파이",
        isComplete = false,
        objectives = {
            { text = "뿔엄니 돼지 간: 5/8", finished = false },
        },
    },
    {
        questID = 38,
        title = "서부 몰락지대 스튜",
        isComplete = false,
        objectives = {
            { text = "뿔엄니 돼지 주둥이: 4/3", finished = true },
            { text = "게살: 0/3", finished = false },
            { text = "멀록 눈알: 0/3", finished = false },
        },
    },
    {
        questID = 12,
        title = "서부 몰락지대 민병대",
        isComplete = false,
        objectives = {
            { text = "데피아즈단 처치: 7/15", finished = false },
        },
    },
    {
        questID = 9,
        title = "수확의 계절",
        isComplete = false,
        objectives = {
            { text = "수확기의 연료: 3/20", finished = false },
        },
    },
}

-- Direct match WITHOUT isBlizzRelated: `뿔엄니멧돼지`, `새끼 뿔엄니멧돼지`, `큰 뿔엄니멧돼지` ALL match `뿔엄니 돼지 간`!
for _, mobName in ipairs({ "뿔엄니멧돼지", "새끼 뿔엄니멧돼지", "큰 뿔엄니멧돼지" }) do
    local m = TM.MatchUnitQuestObjectives(mobName, westfallQuests, { includeCompleted = true })
    assertEq(#m, 2, mobName .. " matches BOTH '뿔엄니 돼지 간' and '뿔엄니 돼지 주둥이'")
    assertEq(m[1].questID, 22, mobName .. " matches Quest #22")
    assertEq(m[2].questID, 38, mobName .. " matches Quest #38 (and NOT 게살/멀록 눈알)")
end

-- Unrelated boar (`긴주둥이멧돼지`) must NOT falsely match `뿔엄니 돼지 간` when isBlizzRelated=false!
local mUnrelated = TM.MatchUnitQuestObjectives("긴주둥이멧돼지", westfallQuests, { includeCompleted = true })
assertEq(#mUnrelated, 0, "Unrelated '긴주둥이멧돼지' must NOT falsely match '뿔엄니 돼지 간'")

-- Humanoid faction role suffix stripping: `데피아즈단 약탈자` -> `데피아즈단 처치`
local mDefias = TM.MatchUnitQuestObjectives("데피아즈단 약탈자", westfallQuests, {})
assertEq(#mDefias, 1, "'데피아즈단 약탈자' matches generic '데피아즈단 처치'")
assertEq(mDefias[1].questID, 12, "'데피아즈단 약탈자' resolves to Quest #12")

-- Blocker 1 regression: `데피아즈단 도적` must NOT match role-specific `데피아즈단 약탈자 처치`!
local roleSpecificQuests = {
    { questID = 13, title = "서부 몰락지대 민병대", objectives = { { text = "데피아즈단 약탈자 처치: 2/15", finished = false } } },
    { questID = 14, title = "서부 몰락지대 민병대", objectives = { { text = "데피아즈단 밀수업자 처치: 1/15", finished = false } } },
    { questID = 90, title = "늑대 고기", objectives = { { text = "늑대 살코기: 0/6", finished = false } } },
    { questID = 91, title = "거미 다리", objectives = { { text = "거미 다리: 0/6", finished = false } } },
}
assertEq(#TM.MatchUnitQuestObjectives("데피아즈단 도적", roleSpecificQuests, {}), 0, "B1: '데피아즈단 도적' must NOT cross-match '데피아즈단 약탈자 처치'")
assertEq(#TM.MatchUnitQuestObjectives("데피아즈단 약탈자", { roleSpecificQuests[2] }, {}), 0, "B1: '데피아즈단 약탈자' must NOT cross-match '데피아즈단 밀수업자 처치'")
assertEq(#TM.MatchUnitQuestObjectives("데피아즈단 약탈자", { roleSpecificQuests[1] }, {}), 1, "B1: exact role '데피아즈단 약탈자' still matches '데피아즈단 약탈자 처치'")

-- Blocker 2 regression: bare species (`멧돼지`, `검은늑대`, `독거미`) and normalized bare objectives must NOT over-match without isBlizzRelated
assertEq(#TM.MatchUnitQuestObjectives("멧돼지", westfallQuests, { includeCompleted = true }), 0, "B2: bare '멧돼지' must NOT match '뿔엄니 돼지 간' without isBlizzRelated")
assertEq(#TM.MatchUnitQuestObjectives("검은늑대", roleSpecificQuests, {}), 0, "B2: '검은늑대' must NOT match generic '늑대 살코기' without isBlizzRelated")
assertEq(#TM.MatchUnitQuestObjectives("독거미", roleSpecificQuests, {}), 0, "B2: '독거미' must NOT match generic '거미 다리' without isBlizzRelated")
local bareObjQuests = {
    { questID = 92, title = "검은늑대 사냥", objectives = { { text = "검은늑대 처치: 0/8", finished = false } } },
    { questID = 93, title = "독거미 소탕", objectives = { { text = "독거미 처치: 0/8", finished = false } } },
}
assertEq(#TM.MatchUnitQuestObjectives("숲늑대", bareObjQuests, {}), 0, "B2b: '숲늑대' must NOT match '검은늑대 처치'")
assertEq(#TM.MatchUnitQuestObjectives("회색늑대", bareObjQuests, {}), 0, "B2b: '회색늑대' must NOT match '검은늑대 처치'")
assertEq(#TM.MatchUnitQuestObjectives("숲거미", bareObjQuests, {}), 0, "B2b: '숲거미' must NOT match '독거미 처치'")
assertEq(#TM.MatchUnitQuestObjectives("광산 거미", bareObjQuests, {}), 0, "B2b: '광산 거미' must NOT match '독거미 처치'")
assert(#TM.MatchUnitQuestObjectives("검은늑대", roleSpecificQuests, { isBlizzRelated = true }) >= 1, "B2: '검은늑대' matches '늑대 살코기' when Blizzard confirms isBlizzRelated=true")

-- Server-authoritative C_TooltipInfo.GetUnit lines match zero-overlap mob/item pairs (`수확 골렘` -> `수확기의 연료`)
local mServer = TM.MatchUnitQuestObjectives("허수아비 골렘", westfallQuests, {
    tooltipQuestLines = { "허수아비 골렘", "레벨 14 기계", "수확의 계절", " - 수확기의 연료: 3/20" },
})
assertEq(#mServer, 1, "Server tooltipQuestLines match zero-overlap mob -> '수확기의 연료'")
assertEq(mServer[1].questID, 9, "Zero-overlap server match resolves to Quest #9")

-- Blizzard-flagged generic boar (`서부 몰락지대 멧돼지`) matches `뿔엄니 돼지 간` via normalized 2-char tail (`돼지`)
local mBlizzBoar = TM.MatchUnitQuestObjectives("서부 몰락지대 멧돼지", westfallQuests, { isBlizzRelated = true })
assert(#mBlizzBoar >= 1 and mBlizzBoar[1].questID == 22, "Blizzard-flagged generic boar matches '뿔엄니 돼지 간'")

------------------------------------------------------------------------
-- 2. Classic LeaderBoard Fallback in SafeAPI.CollectQuestLog()
------------------------------------------------------------------------
local savedQL = _G.C_QuestLog
local savedNumLB = _G.GetNumQuestLeaderBoards
local savedGetLB = _G.GetQuestLogLeaderBoard
_G.C_QuestLog = {
    GetNumQuestLogEntries = function() return 2 end,
    GetInfo = function(idx)
        if idx == 1 then return { isHeader = true, title = "서부 몰락지대" } end
        return { isHeader = false, isHidden = false, questID = 22, title = "뿔엄니멧돼지 간 파이", level = 12 }
    end,
    GetQuestObjectives = function() return {} end, -- Empty on some Classic builds!
    IsComplete = function() return false end,
}
_G.GetNumQuestLeaderBoards = function(idx) return (idx == 2) and 1 or 0 end
_G.GetQuestLogLeaderBoard = function(j, idx)
    if idx == 2 and j == 1 then return "뿔엄니 돼지 간: 5/8", "item", false end
    return nil
end
local lbQuests = ns.Api.SafeAPI.CollectQuestLog()
assertEq(#lbQuests, 1, "CollectQuestLog collects quest #22")
assertEq(#lbQuests[1].objectives, 1, "Classic GetQuestLogLeaderBoard fallback populates missing objectives")
assertEq(lbQuests[1].objectives[1].text, "뿔엄니 돼지 간: 5/8", "LeaderBoard objective text preserved")
_G.C_QuestLog = savedQL
_G.GetNumQuestLeaderBoards = savedNumLB
_G.GetQuestLogLeaderBoard = savedGetLB

------------------------------------------------------------------------
-- 3. C_TooltipInfo.GetUnit integration + Multi-Quest TargetQuestPill rendering
------------------------------------------------------------------------
local savedUnitExists = _G.UnitExists
local savedUnitIsPlayer = _G.UnitIsPlayer
local savedUnitName = _G.UnitName
local savedCTooltipInfo = _G.C_TooltipInfo
local savedCollectQL = ns.Api.SafeAPI.CollectQuestLog

_G.UnitExists = function(u) return u == "target" end
_G.UnitIsPlayer = function() return false end
_G.UnitName = function() return "새끼 뿔엄니멧돼지" end
_G.C_TooltipInfo = {
    GetUnit = function()
        return {
            lines = {
                { leftText = "새끼 뿔엄니멧돼지" },
                { leftText = "뿔엄니 돼지 간: 5/8" },
            },
        }
    end,
}
ns.Api.SafeAPI.CollectQuestLog = function() return westfallQuests end

local ctx = ns.Api.GameAdapters.GetUnitQuestContext("target")
assert(ctx ~= nil and #ctx.tooltipQuestLines == 2, "GetUnitQuestContext extracts C_TooltipInfo.GetUnit lines")

local shown, summary = TEM:RefreshTargetQuestPill()
assertEq(shown, true, "Clicking '새끼 뿔엄니멧돼지' shows ForeverSuiteTargetQuestPill")
assert(string.find(summary or "", "뿔엄니 돼지 간", 1, true) ~= nil, "TargetQuestPill prioritizes unfinished '뿔엄니 돼지 간: 5/8'")
assert(TEM.targetQuestPill:IsShown(), "TargetQuestPill frame is visibly shown")
assert(TEM.targetQuestPill._extraLines[1]:IsShown(), "Multi-quest TargetQuestPill displays 2nd quest (#38) on extra row")
assert(string.find(TEM.targetQuestPill._extraLines[1]:GetText(), "뿔엄니 돼지 주둥이", 1, true) ~= nil, "Extra row shows Quest #38 snout objective")
assert(TEM.targetQuestPill:GetHeight() >= 60, "TargetQuestPill expands height cleanly for 2nd quest line")

-- Blocker 3 regression: TargetQuestPill anchors directly to ForeverSuiteTooltipAnchor (TOP->BOTTOM, clear of character center)
local pPt, pRel = TEM.targetQuestPill:GetPoint(1)
assertEq(pPt, "TOP", "B3: TargetQuestPill aligns TOP edge below anchor BOTTOM")
assertEq(pRel, TEM:EnsureTooltipAnchor(), "B3: TargetQuestPill anchors directly to ForeverSuiteTooltipAnchor")

-- Blocker 7 regression: Secret data.lines must never error or leak
local savedIsSec = _G.issecretvalue
local secretLines = { { leftText = "SECRET" } }
_G.issecretvalue = function(v) return v == secretLines end
_G.C_TooltipInfo = { GetUnit = function() return { lines = secretLines } end }
local ctxSec = ns.Api.GameAdapters.GetUnitQuestContext("target")
assert(ctxSec ~= nil and #ctxSec.tooltipQuestLines == 0, "B7: Secret data.lines safely skipped in GetUnitQuestContext")
_G.issecretvalue = savedIsSec

_G.UnitExists = savedUnitExists
_G.UnitIsPlayer = savedUnitIsPlayer
_G.UnitName = savedUnitName
_G.C_TooltipInfo = savedCTooltipInfo
ns.Api.SafeAPI.CollectQuestLog = savedCollectQL

------------------------------------------------------------------------
-- 4. Westfall (1436) Active Objective (`★`) & Turn-In (`?`) WorldMap Pins + Strata Promotion
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_MapPins")
local origCollect = ns.Api.SafeAPI.CollectQuestLog
local origGetLv = ns.Api.GameAdapters.GetPlayerLevel
local origGetFac = ns.Api.GameAdapters.GetPlayerFaction
local origSuper = ns.Api.SafeAPI.GetSuperTrackedQuestID
local origCQL = _G.C_QuestLog

ns.Api.GameAdapters.GetPlayerLevel = function() return 14 end
ns.Api.GameAdapters.GetPlayerFaction = function() return "Alliance" end
ns.Api.SafeAPI.GetSuperTrackedQuestID = function() return 22 end
ns.Api.SafeAPI.CollectQuestLog = function()
    return {
        { questID = 22, title = "뿔엄니멧돼지 간 파이", mapID = 1436, isComplete = false, objectives = { { text = "뿔엄니 돼지 간: 5/8", finished = false } } },
        { questID = 36, title = "서부 몰락지대 스튜", mapID = 1436, isComplete = true, objectives = { { text = "살마 살딘에게 보고", finished = true } } },
    }
end
_G.C_QuestLog = {
    GetQuestsOnMap = function(mid)
        if mid == 1436 then
            return {
                { questID = 22, isQuestStart = false, isQuestEnd = false, x = 0.42, y = 0.48 },
                { questID = 36, isQuestStart = false, isQuestEnd = true, x = 0.5642, y = 0.3052 },
            }
        end
        return {}
    end,
    GetLogIndexForQuestID = function(qid) return (qid == 22 or qid == 36) and 1 or nil end,
    IsComplete = function(qid) return qid == 36 end,
    ReadyForTurnIn = function(qid) return qid == 36 end,
}

WMO:InvalidatePinCache()
assertEq(WMO.lastCanvasSig, nil, "InvalidatePinCache clears lastCanvasSig so open WorldMap immediately re-renders")

local westfallPins = WMO:BuildPinListForMap(1436)
local turnInPin, activePin, startCount = nil, nil, 0
for _, p in ipairs(westfallPins) do
    if p.kind == "quest_turnin" then turnInPin = p
    elseif p.kind == "quest_active" then activePin = p
    elseif p.kind == "quest" then startCount = startCount + 1 end
end
assert(turnInPin ~= nil and turnInPin.questID == 36 and turnInPin.glyph == "?", "Westfall WorldMap shows completed turn-in '?' pin for #36")
assert(activePin ~= nil and activePin.questID == 22 and activePin.glyph == "★", "Westfall WorldMap shows active objective '★' pin for #22")
assert(string.find(activePin.label, "뿔엄니 돼지 간: 5/8", 1, true) ~= nil, "Active Westfall pin tooltip includes live objective progress")
assert(startCount >= 1, "Westfall WorldMap also shows unaccepted level-appropriate '!' quest starts")
assertEq(westfallPins[1].kind, "quest_turnin", "Turn-in '?' pin gets #1 priority so it is never truncated")

-- Blocker 4 regression: clicking an active quest pin sets source="quest", requests super-track, and does NOT queue manual waypoint
local pinBtn = WMO:EnsureCanvasPin(1)
pinBtn._pinData = activePin
ns.Api.NavPort.pendingWaypoint = { mapID = 1436, x = 0.1, y = 0.1 }
pinBtn:GetScript("OnClick")(pinBtn, "LeftButton")
assertEq(ns.Features.NavigationHud.target.source, "quest", "B4: Clicking active quest pin tracks as source='quest' (not manual)")
assertEq(ns.Features.NavigationHud.target.questID, 22, "B4: Active quest pin targets quest #22")
assertEq(ns.Api.NavPort.pendingWaypoint, nil, "B4: Clicking active quest pin cancels stale manual pendingWaypoint")
ns.Features.NavigationHud:Clear()

-- Blocker 5 regression: SUPER_TRACKING_CHANGED invalidates WorldMap pin cache
WMO.cachedPinKey = "stale_key"
WMO.lastCanvasSig = "stale_sig"
__FS_FIRE_EVENT("SUPER_TRACKING_CHANGED")
assertEq(WMO.cachedPinKey, nil, "B5: SUPER_TRACKING_CHANGED clears cachedPinKey")
assertEq(WMO.lastCanvasSig, nil, "B5: SUPER_TRACKING_CHANGED clears lastCanvasSig")

-- Blocker 6 regression: GetActiveQuestPinsOnMap must NOT place in-progress pin on static map_quest_starts giver coords
local origResolve = ns.Api.GameAdapters.ResolveQuestWaypoint
_G.C_QuestLog.GetQuestsOnMap = function() return {} end
ns.Api.GameAdapters.ResolveQuestWaypoint = function()
    return { mapID = 1436, x = 0.5642, y = 0.3052, isComplete = false, source = "fs_pack_map_quest_starts" }
end
local noStartLeak = ns.Api.GameAdapters.GetActiveQuestPinsOnMap(1436)
assertEq(#noStartLeak, 0, "B6: GetActiveQuestPinsOnMap ignores fs_pack_map_quest_starts static giver coords")
ns.Api.GameAdapters.ResolveQuestWaypoint = origResolve

-- SyncMapStrata promotes strictly above WorldMapFrame.ScrollContainer / MapCanvas level 2000+
WMO:EnsureCard()
WMO:EnsurePinLayer()
WMO:SyncMapStrata({ strata = "HIGH", level = 10 })
assertEq(WMO.pinLayer:GetFrameStrata(), "DIALOG", "Windowed HIGH WorldMap promotes pinLayer one strata up to DIALOG")
WMO:SyncMapStrata({ strata = "FULLSCREEN_DIALOG", level = 15 })
assertEq(WMO.pinLayer:GetFrameStrata(), "FULLSCREEN_DIALOG", "Maximized FULLSCREEN_DIALOG keeps strata")
assert(WMO.pinLayer:GetFrameLevel() >= 3000, "Maximized FULLSCREEN_DIALOG promotes pinLayer level >= 3000 above MapCanvas pins")

-- Restore
ns.Api.SafeAPI.CollectQuestLog = origCollect
ns.Api.GameAdapters.GetPlayerLevel = origGetLv
ns.Api.GameAdapters.GetPlayerFaction = origGetFac
ns.Api.SafeAPI.GetSuperTrackedQuestID = origSuper
_G.C_QuestLog = origCQL
WMO:InvalidatePinCache()

print("OK: 38_westfall_boar_quest_and_worldmap_pins")
