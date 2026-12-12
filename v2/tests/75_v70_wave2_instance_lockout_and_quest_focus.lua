-- Test 75: ForeverSuite v7.0.0 Wave 2 (A3 Instance 5/hr & 30/24h Lockout Counter + 50-run Ring Buffer, A4 Focused Quest Map Filter & Hover Highlight)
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
-- A3: InstanceLogModel (5/hr, 30/24h sliding windows, 50-run ring buffer, gold/XP delta)
------------------------------------------------------------------------
do
    local ILM = ns.Domain.InstanceLogModel
    assertTrue(type(ILM) == "table", "A3: InstanceLogModel must exist")

    local run = ILM.BeginRun({
        instanceName = "죽음의 폐광",
        instanceID = 36,
        instanceType = "party",
        character = "테스터",
        nowSec = 10000,
        gold = 50000,
        xp = 1000,
        level = 20,
    })
    assertEq(run.instanceName, "죽음의 폐광", "A3: BeginRun records instanceName")

    local done = ILM.CompleteRun(run, {
        nowSec = 11200, -- 20 min
        gold = 85000,   -- +35000c
        xp = 6500,      -- +5500 xp
        level = 20,
    })
    assertEq(done.durationSec, 1200, "A3: duration = 1200s")
    assertEq(done.goldDelta, 35000, "A3: goldDelta = +35000c")
    assertEq(done.xpDelta, 5500, "A3: xpDelta = +5500")
    local summary = ILM.FormatRunSummary(done)
    assertTrue(string.find(summary, "죽음의 폐광", 1, true) ~= nil, "A3: summary contains instance name")

    -- 5/hr & 30/24h lockout sliding windows (exclude raid from 5-man cap!)
    local now = 100000
    local logRuns = {
        { instanceType = "party", enteredAt = now - 300 },   -- within 1h
        { instanceType = "party", enteredAt = now - 1200 },  -- within 1h
        { instanceType = "party", enteredAt = now - 2400 },  -- within 1h
        { instanceType = "party", enteredAt = now - 3500 },  -- within 1h (4th)
        { instanceType = "party", enteredAt = now - 4000 },  -- > 1h, within 24h (5th in 24h)
        { instanceType = "raid",  enteredAt = now - 100 },   -- raid ignored for 5-man lockout
        { instanceType = "party", enteredAt = now - 90000 }, -- > 24h (pruned)
    }
    local st = ILM.PruneAndCountLockouts(logRuns, now)
    assertEq(st.count1h, 4, "A3: count1h = 4 party runs within 3600s")
    assertEq(st.count24h, 5, "A3: count24h = 5 party runs within 86400s")
    assertEq(st.locked1h, false, "A3: 4/5 not yet locked")
    assertEq(st.nextFree1hSec, 0, "A3: nextFree1hSec is 0 when not locked")

    -- 5th run triggers locked1h and computes exact cooldown until oldest 1h run expires (100s)
    logRuns[#logRuns + 1] = { instanceType = "party", enteredAt = now - 50 }
    local st5 = ILM.PruneAndCountLockouts(logRuns, now)
    assertEq(st5.count1h, 5, "A3: count1h = 5")
    assertEq(st5.locked1h, true, "A3: 5/5 triggers locked1h")
    assertEq(st5.nextFree1hSec, 100, "A3: nextFree1hSec = 3600 - 3500 = 100s when locked")
    local badge = ILM.FormatLockoutBadge(st5)
    assertTrue(string.find(badge, "5/5", 1, true) ~= nil, "A3: badge displays 5/5")
    assertTrue(string.find(badge, "6/30", 1, true) ~= nil, "A3: badge displays 6/30")

    -- Bounded 50-run ring buffer
    local buf = {}
    for i = 1, 65 do
        buf = ILM.AppendRunBounded(buf, { instanceName = "Run" .. i, enteredAt = i * 100 }, 50)
    end
    assertEq(#buf, 50, "A3: ring buffer caps strictly at 50 runs")
    assertEq(buf[50].instanceName, "Run65", "A3: newest run preserved at tail")
    assertEq(buf[1].instanceName, "Run16", "A3: oldest excess runs evicted")

    -- Live InstanceTrackerModule badge & PrintStatus
    local liveBadge = ns.Features.InstanceTrackerModule:GetLockoutBadgeText()
    assertTrue(type(liveBadge) == "string" and string.find(liveBadge, "/5", 1, true) ~= nil, "A3: live badge string formatted")
end

------------------------------------------------------------------------
-- A4: Focused Quest Map Filter & Hover Highlight
------------------------------------------------------------------------
do
    local WMM = ns.Domain.WorldMapModel
    local pins = {
        { kind = "quest_active", questID = 101, label = "Q101 목표" },
        { kind = "quest_active", questID = 202, label = "Q202 목표" },
        { kind = "quest_turnin", questID = 101, label = "Q101 보고" },
        { kind = "quest_avail",  questID = 303, label = "Q303 시작" },
        { kind = "fishing_pool", label = "어군 핀" },
        { kind = "service",      label = "여관주인" },
    }

    -- Unfocused returns all pins
    local all = WMM.FilterPinsByFocus(pins, nil)
    assertEq(#all, 6, "A4: nil focus keeps all 6 pins")

    -- Focused on quest 101 keeps only quest 101 pins + non-quest service/fishing pins
    local focused = WMM.FilterPinsByFocus(pins, 101)
    assertEq(#focused, 4, "A4: focused quest 101 keeps Q101 active+turnin + 2 non-quest pins")
    for _, p in ipairs(focused) do
        if p.kind == "quest_active" or p.kind == "quest_turnin" or p.kind == "quest_avail" then
            assertEq(p.questID, 101, "A4: only quest 101 quest pins remain when focused")
        end
    end

    -- Hover highlight visual spec boosts priority=100, size=22, alpha=1.0
    local hoverSpec = WMM.GetPinVisualSpec("quest_active", { isHovered = true, zoomFactor = 1.0 })
    assertEq(hoverSpec.priority, 100, "A4: hovered pin priority boosted to 100")
    assertEq(hoverSpec.size, 22, "A4: hovered pin size boosted to 22")
    assertEq(hoverSpec.alpha, 1.00, "A4: hovered pin alpha is 1.0")

    -- QuestTrackerView:ToggleFocusQuest toggles WorldMapOverlay focus state + QUEST_TURNED_IN auto-clears focus
    local wm = ns.Features.WorldMapOverlay
    local f1 = ns.Features.QuestTrackerView:ToggleFocusQuest(101)
    assertEq(f1, 101, "A4: ToggleFocusQuest sets focused quest to 101")
    assertEq(wm:GetFocusedQuest(), 101, "A4: WorldMapOverlay reflects focused quest 101")
    __FS_FIRE_EVENT("QUEST_TURNED_IN", 101)
    assertEq(wm:GetFocusedQuest(), nil, "A4: QUEST_TURNED_IN auto-clears matching focused quest")
    ns.Features.QuestTrackerView:ToggleFocusQuest(202)
    __FS_FIRE_EVENT("QUEST_REMOVED", 202)
    assertEq(wm:GetFocusedQuest(), nil, "A4: QUEST_REMOVED auto-clears matching focused quest")
    local fToggleOn = ns.Features.QuestTrackerView:ToggleFocusQuest(101)
    assertEq(fToggleOn, 101, "A4: re-focus 101 works")
    local f2 = ns.Features.QuestTrackerView:ToggleFocusQuest(101)
    assertEq(f2, nil, "A4: toggling same quest clears focus")
    assertEq(wm:GetFocusedQuest(), nil, "A4: WorldMapOverlay focus cleared")

    -- Hover highlight sets/clears hoveredQuestID on WorldMapOverlay
    wm:SetHighlightedQuest(202)
    assertEq(wm.hoveredQuestID, 202, "A4: SetHighlightedQuest sets hoveredQuestID")
    wm:SetHighlightedQuest(nil)
    assertEq(wm.hoveredQuestID, nil, "A4: SetHighlightedQuest(nil) clears hoveredQuestID")
end

print(("PASS: 75_v70_wave2_instance_lockout_and_quest_focus (%d assertions)"):format(passed))
