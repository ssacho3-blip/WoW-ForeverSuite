-- Test 76: ForeverSuite v7.0.0 Wave 3 (A6 27-Spec Tooltip Upgrade Score + ZFS, A7 Alt Rested XP 150% Cap & Cross-Alt Item Lookup)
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
-- A6: 27-Spec Tooltip Upgrade Evaluator (BiSBrowserModel + TooltipModel)
------------------------------------------------------------------------
do
    local BBM = ns.Domain.BiSBrowserModel
    local TM = ns.Domain.TooltipModel

    -- Verify all 9 classes x 3 specs = 27 specs exist
    local specCount = 0
    for _, specs in pairs(BBM.CLASS_SPECS) do
        specCount = specCount + #specs
    end
    assertEq(specCount, 27, "A6: CLASS_SPECS must define all 27 Classic specs")

    -- Candidate upgrade vs weaker equipped item (caster role)
    local cand = { itemID = 19132, itemLevel = 71, note = "지능 +20 / 주문력 +41 / 치명타 +1" }
    local eq   = { itemID = 14152, itemLevel = 58, note = "지능 +12 / 주문력 +18" }
    local res = BBM.EvaluateSpecUpgradeForItem(cand, eq, "MAGE", "caster")
    assertTrue(type(res) == "table", "A6: returns evaluation table")
    assertTrue(res.deltaScore > 0 and res.pctGain > 0, "A6: stronger caster item gives positive deltaScore & pctGain")
    assertEq(res.tone, "OK", "A6: upgrade uses OK tone")
    assertTrue(string.find(res.text, "▲ 전문화 +", 1, true) ~= nil, "A6: formatted upgrade arrow text")

    -- Downgrade check
    local down = BBM.EvaluateSpecUpgradeForItem(eq, cand, "MAGE", "caster")
    assertTrue(down.deltaScore < 0 and down.pctGain < 0, "A6: weaker item gives negative pctGain")
    assertEq(down.tone, "MUTED", "A6: downgrade uses MUTED tone")
    assertTrue(string.find(down.text, "▼ 전문화 -", 1, true) ~= nil, "A6: formatted downgrade arrow text")

    -- Standalone (no equipped item stats) still evaluates spec grade cleanly
    local solo = BBM.EvaluateSpecUpgradeForItem(cand, nil, "MAGE", "caster")
    assertTrue(solo ~= nil and solo.deltaScore == nil and solo.specGrade == "S", "A6: standalone item reports grade without fake %")

    -- Zero Fabricated Status: missing stats + missing iLvl -> nil
    assertEq(BBM.EvaluateSpecUpgradeForItem({ itemID = 99999 }, eq, "MAGE", "caster"), nil, "A6: ZFS returns nil when candidate lacks stats & iLvl")
    assertEq(BBM.EvaluateSpecUpgradeForItem(cand, eq, nil, nil), nil, "A6: ZFS returns nil when class & role unknown")

    -- TooltipModel renders specUpgradeHint line cleanly
    local lines = TM.BuildItemLines(19132, 50000, 1, nil, {
        itemLevel = 71,
        specUpgradeHint = res,
    })
    local foundSpecLine = false
    for _, ln in ipairs(lines) do
        if ln.left == "전문화 평가" and ln.right == res.text then
            foundSpecLine = true
            break
        end
    end
    assertTrue(foundSpecLine, "A6: TooltipModel.BuildItemLines includes '전문화 평가' line")
end

------------------------------------------------------------------------
-- A7: AltInventoryModel (Rested XP 150% Cap, Offline Estimation, Cross-Alt Item Lookup)
------------------------------------------------------------------------
do
    local AIM = ns.Domain.AltInventoryModel
    local store = {}

    local ok1 = AIM.RecordSnapshot(store, {
        name = "아르타스",
        realm = "ForeverKR",
        class = "PALADIN",
        level = 42,
        gold = 1200000,
        zone = "스톰윈드",
        updatedAt = 100000,
        restedXP = 25000,
        xpMax = 100000, -- 25%
        isResting = true,
        hasNewMail = true,
        itemCounts = { [13468] = 3, [13452] = 10 },
    })
    assertEq(ok1, true, "A7: RecordSnapshot succeeds for alt 1")
    assertEq(store["아르타스-ForeverKR"].restedPct, 25, "A7: restedPct computed as 25%")
    assertEq(store["아르타스-ForeverKR"].hasNewMail, true, "A7: hasNewMail recorded")

    -- Offline rested XP gain in inn: 8 hours (28800s) = +5% -> 30%
    local est8h = AIM.EstimateCurrentRestedPct(store["아르타스-ForeverKR"], 100000 + 28800)
    assertEq(est8h, 30, "A7: 8h resting adds +5% rested XP")

    -- Offline rested XP cap at 150% after 20 days
    local estCap = AIM.EstimateCurrentRestedPct(store["아르타스-ForeverKR"], 100000 + (86400 * 20))
    assertEq(estCap, 150, "A7: rested XP caps strictly at 150%")

    -- Lv 60 returns nil (no rested XP at max level)
    AIM.RecordSnapshot(store, {
        name = "제이나",
        realm = "ForeverKR",
        class = "MAGE",
        level = 60,
        gold = 5500000,
        zone = "아이언포지",
        updatedAt = 100000,
        restedPct = 50,
        itemCounts = { [13468] = 5 },
    })
    assertEq(AIM.EstimateCurrentRestedPct(store["제이나-ForeverKR"], 120000), nil, "A7: Lv.60 alt has nil restedPct")

    -- ZFS: alt without restedPct recorded returns nil
    AIM.RecordSnapshot(store, {
        name = "스랄",
        realm = "ForeverKR",
        class = "SHAMAN",
        level = 30,
        gold = 100000,
        updatedAt = 100000,
    })
    assertEq(AIM.EstimateCurrentRestedPct(store["스랄-ForeverKR"], 128800), nil, "A7: ZFS nil when restedPct never recorded")

    -- Cross-alt item lookup & requireOtherAlt guard
    local foundAll = AIM.FindItemAcrossAlts(store, 13468)
    assertEq(foundAll.total, 8, "A7: total Black Lotus across 2 alts = 8")
    assertEq(foundAll.holders[1].name, "제이나", "A7: top holder sorted first")
    local line = AIM.FormatAltHoldersLine(foundAll)
    assertTrue(string.find(line, "총 8개", 1, true) ~= nil and string.find(line, "제이나 5", 1, true) ~= nil, "A7: formatted holders line")

    -- requireOtherAlt=true hides items owned ONLY by current character
    local selfOnly = AIM.FindItemAcrossAlts(store, 13452, { currentCharKey = "아르타스-ForeverKR", requireOtherAlt = true })
    assertEq(selfOnly, nil, "A7: self-only item suppressed when requireOtherAlt=true")
    local otherOwns = AIM.FindItemAcrossAlts(store, 13452, { currentCharKey = "제이나-ForeverKR", requireOtherAlt = true })
    assertEq(otherOwns.total, 10, "A7: item owned by another alt returned when requireOtherAlt=true")
end

print(("PASS: 76_v70_wave3_spec_tooltip_and_alt_assets (%d assertions)"):format(passed))
