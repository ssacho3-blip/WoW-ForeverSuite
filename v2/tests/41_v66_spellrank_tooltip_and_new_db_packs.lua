-- Test 41: ForeverSuite v6.6.0 — SpellRankAudit (Family Disambiguation, Slot Revalidation, Combat/Cursor Fail-Closed),
--          Tooltip P1 Perf Fix, Staggered Warming & Combat Retry, Bag Quest/Cleanup Badges, 6 New GJ 6.8 DB Packs
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "assertEq failed") .. " (expected=" .. tostring(expected) .. ", actual=" .. tostring(actual) .. ")")
    end
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

local DATA_ADDONS = {
    "ForeverSuite_Data",
    "ForeverSuite_Data_Dungeon",
    "ForeverSuite_Data_BiS",
    "ForeverSuite_Data_Profession",
    "ForeverSuite_Data_Reward",
    "ForeverSuite_Data_Pet",
    "ForeverSuite_Data_Atlas",
    "ForeverSuite_Data_MapPins",
    "ForeverSuite_Data_Items",
    "ForeverSuite_Data_QuestExtra",
    "ForeverSuite_Data_MapExtra",
}
for _, name in ipairs(DATA_ADDONS) do
    local loaded = __FS_LOAD_DATA_ADDON(name)
    assert(loaded, "failed loading data addon: " .. name)
    _G.__FS_MOCK.loadedAddOns[name] = true
end

------------------------------------------------------------------------
-- 1. Domain/SpellRankModel DDT + Family Disambiguation + Malformed Input Rejection
------------------------------------------------------------------------
local SRM = ns.Domain.SpellRankModel
assert(type(SRM) == "table", "v6.6.0: SpellRankModel loaded")
assertEq(SRM.ParseRankNumber("12 레벨"), 12, "ParseRankNumber Korean 레벨")
assertEq(SRM.ParseRankNumber("4 등급"), 4, "ParseRankNumber Korean 등급")
assertEq(SRM.ParseRankNumber("3단계"), 3, "ParseRankNumber Korean 단계")
assertEq(SRM.ParseRankNumber("Rank 7"), 7, "ParseRankNumber English Rank")
assertEq(SRM.ParseRankNumber("지속효과"), nil, "ParseRankNumber ignores passive subtext")
assertEq(SRM.ParseRankNumber(""), nil, "ParseRankNumber ignores empty")
assertEq(SRM.FormatSlotLabel(1), "바 1 · 1번", "FormatSlotLabel slot 1")
assertEq(SRM.FormatSlotLabel(13), "바 2 · 1번", "FormatSlotLabel slot 13")
assertEq(SRM.FormatSlotLabel(120), "바 10 · 12번", "FormatSlotLabel slot 120")
assertEq(SRM.FormatSlotLabel(1.5), "슬롯 ?", "FormatSlotLabel rejects fractional slot")
assertEq(SRM.FormatSlotLabel(0 / 0), "슬롯 ?", "FormatSlotLabel rejects NaN slot")

local maxMap, ambig = SRM.BuildMaxRankMap({
    { spellID = 116,   name = "얼음 화살", subtext = "1 레벨",  skillLine = "냉기" },
    { spellID = 10181, name = "얼음 화살", subtext = "10 레벨", skillLine = "냉기" },
    { spellID = 25304, name = "얼음 화살", subtext = "11 레벨", skillLine = "냉기" },
    { spellID = 2050,  name = "하급 치유", subtext = "1 레벨",  skillLine = "신성" },
    { spellID = 2053,  name = "하급 치유", subtext = "3 레벨",  skillLine = "신성" },
    -- Ambiguous: two distinct spellIDs sharing the same (name, rank)
    { spellID = 7001,  name = "중복 주문", subtext = "1 레벨",  skillLine = "일반" },
    { spellID = 7002,  name = "중복 주문", subtext = "1 레벨",  skillLine = "일반" },
    { spellID = 7003,  name = "중복 주문", subtext = "2 레벨",  skillLine = "일반" },
    -- Ambiguous: same localized name across different skillLines
    { spellID = 8001,  name = "교차 계열", subtext = "1 레벨",  skillLine = "화염" },
    { spellID = 8002,  name = "교차 계열", subtext = "2 레벨",  skillLine = "비전" },
})
assertEq(maxMap["얼음 화살"].rank, 11, "BuildMaxRankMap picks highest rank 11")
assertEq(maxMap["얼음 화살"].spellID, 25304, "BuildMaxRankMap picks highest spellID 25304")
assertEq(maxMap["얼음 화살"].familyKey, "냉기:얼음 화살", "BuildMaxRankMap builds familyKey from skillLine")
assertEq(maxMap["중복 주문"], nil, "Fail-Closed: duplicate (name, rank) marked ambiguous and excluded")
assertEq(ambig["중복 주문"], true, "ambig tracks duplicate (name, rank)")
assertEq(maxMap["교차 계열"], nil, "Fail-Closed: cross-skillLine name collision marked ambiguous and excluded")
assertEq(ambig["교차 계열"], true, "ambig tracks cross-skillLine collision")

local outdated, ignored = SRM.AuditActionSlots({
    { slot = 1,   spellID = 10181, name = "얼음 화살", subtext = "10 레벨" },
    { slot = 2,   spellID = 25304, name = "얼음 화살", subtext = "11 레벨" },
    { slot = 5,   spellID = 2050,  name = "하급 치유", subtext = "1 레벨" },
    { slot = 6,   spellID = 7001,  name = "중복 주문", subtext = "1 레벨" },
    { slot = 1.5, spellID = 10181, name = "얼음 화살", subtext = "10 레벨" },
    { slot = 0/0, spellID = 10181, name = "얼음 화살", subtext = "10 레벨" },
}, maxMap, { ["신성:하급 치유"] = true })
assertEq(#outdated, 1, "AuditActionSlots detects 1 unambiguous valid outdated slot")
assertEq(ignored, 1, "AuditActionSlots honors familyKey exclusion")
assertEq(outdated[1].slot, 1, "AuditActionSlots slot 1 outdated")
assertEq(outdated[1].maxSpellID, 25304, "AuditActionSlots suggests maxSpellID 25304")

------------------------------------------------------------------------
-- 2. SpellRankAuditModule + Api/Adapters/Spell Revalidation & Fail-Closed Guards
------------------------------------------------------------------------
do
    local origBook = _G.C_SpellBook
    local origAction = _G.GetActionInfo
    local origPlace = _G.PlaceAction
    local origClear = _G.ClearCursor
    local origCursor = _G.GetCursorInfo
    local origCSpell = _G.C_Spell
    local origInCombat = ns.Api.SafeAPI.InCombat

    local inCombat = false
    local cursorType = nil
    local cursorID = nil
    local barState = { [3] = { "spell", 10181 } }

    ns.Api.SafeAPI.InCombat = function() return inCombat end
    _G.C_Spell = {
        GetSpellInfo = function(id)
            if id == 10181 or id == 25304 then return { name = "얼음 화살", spellID = id } end
            return nil
        end,
        GetSpellSubtext = function(id)
            if id == 10181 then return "10 레벨" end
            if id == 25304 then return "11 레벨" end
            return nil
        end,
        IsSpellKnown = function(id) return id == 25304 or id == 10181 end,
        PickupSpell = function(id) cursorType, cursorID = "spell", id end,
    }
    _G.C_SpellBook = {
        GetNumSpellBookSkillLines = function() return 1 end,
        GetSpellBookSkillLineInfo = function() return { name = "냉기", itemIndexOffset = 0, numSpellBookItems = 2, shouldHide = false } end,
        GetSpellBookItemInfo = function(idx)
            if idx == 1 then return { itemType = 1, spellID = 10181, isPassive = false } end
            return { itemType = 1, spellID = 25304, isPassive = false }
        end,
    }
    _G.GetActionInfo = function(slot)
        local s = barState[slot]
        if s then return s[1], s[2] end
        return nil
    end
    _G.GetCursorInfo = function()
        if cursorType == "spell" then return cursorType, 1, "spell", cursorID end
        return cursorType, cursorID
    end
    _G.PlaceAction = function(slot)
        if cursorType == "spell" and cursorID then
            barState[slot] = { "spell", cursorID }
        end
    end
    _G.ClearCursor = function() cursorType, cursorID = nil, nil end

    local mod = ns.Features.SpellRankAuditModule
    local list = mod:Scan()
    assertEq(#list, 1, "SpellRankAuditModule:Scan finds 1 outdated action bar slot")
    assertEq(list[1].slot, 3, "SpellRankAuditModule:Scan detects slot 3")

    -- Malformed slot inputs rejected Fail-Closed
    local okFrac, rFrac = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(1.5, 10181, 25304)
    assertEq(okFrac, false, "Fractional slot rejected")
    assertEq(rFrac, "INVALID_ARGS", "Fractional slot returns INVALID_ARGS")
    local okNaN, rNaN = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe(0 / 0, 10181, 25304)
    assertEq(okNaN, false, "NaN slot rejected")
    assertEq(rNaN, "INVALID_ARGS", "NaN slot returns INVALID_ARGS")
    local okStr, rStr = ns.Api.GameAdapters.UpgradeActionSlotSpellSafe("3", 10181, 25304)
    assertEq(okStr, false, "String slot rejected")
    assertEq(rStr, "INVALID_ARGS", "String slot returns INVALID_ARGS")

    -- Combat Fail-Closed check
    inCombat = true
    local okC, reasonC = mod:UpgradeSlot(list[1])
    assertEq(okC, false, "UpgradeSlot fails closed in combat")
    assertEq(reasonC, "IN_COMBAT", "UpgradeSlot returns IN_COMBAT")
    local upCntC, upReasonC = mod:UpgradeAll()
    assertEq(upCntC, 0, "UpgradeAll returns 0 in combat")
    assertEq(upReasonC, "IN_COMBAT", "UpgradeAll returns IN_COMBAT")
    inCombat = false

    -- Non-empty cursor fails closed without clobbering user cursor
    cursorType, cursorID = "item", 6948
    local okBusy, rBusy = mod:UpgradeSlot(list[1])
    assertEq(okBusy, false, "Non-empty cursor fails closed")
    assertEq(rBusy, "CURSOR_BUSY", "Non-empty cursor returns CURSOR_BUSY")
    assertEq(cursorID, 6948, "User cursor item preserved untouched")
    cursorType, cursorID = nil, nil

    -- Stale slot revalidation: if player edited bar after scanning, refuse to overwrite!
    barState[3] = { "macro", 99 }
    local okStale, rStale = mod:UpgradeSlot(list[1])
    assertEq(okStale, false, "Stale slot revalidation refuses overwrite")
    assertEq(rStale, "SLOT_CHANGED", "Stale slot returns SLOT_CHANGED")
    assertEq(barState[3][1], "macro", "Player macro on slot 3 preserved untouched")

    -- Valid OOC upgrade succeeds & verifies final slot state
    barState[3] = { "spell", 10181 }
    local upCnt, upStatus, upDetails = mod:UpgradeAll()
    assertEq(upCnt, 1, "UpgradeAll upgrades 1 verified slot")
    assertEq(upStatus, "SUCCESS", "UpgradeAll status SUCCESS")
    assertEq(#upDetails, 1, "UpgradeAll returns per-slot detail")
    assertEq(upDetails[1].ok, true, "Per-slot result ok=true")
    assertEq(barState[3][2], 25304, "Action slot 3 verified at max spellID 25304")

    -- Ignore toggle suppresses spell via familyKey
    barState[3] = { "spell", 10181 }
    mod:ToggleIgnoreSpell("냉기:얼음 화살")
    local listAfterIgn, ignCnt = mod:Scan()
    assertEq(#listAfterIgn, 0, "ToggleIgnoreSpell suppresses spell from outdated list")
    assertEq(ignCnt, 1, "ToggleIgnoreSpell increments ignored count")
    mod:ClearIgnored()

    ns.Api.SafeAPI.InCombat = origInCombat
    _G.C_SpellBook = origBook
    _G.GetActionInfo = origAction
    _G.PlaceAction = origPlace
    _G.ClearCursor = origClear
    _G.GetCursorInfo = origCursor
    _G.C_Spell = origCSpell
end

------------------------------------------------------------------------
-- 3. TooltipEnhanceModule P1 Perf Fix, Staggered Warming + Combat Retry & Cleanup Validation
------------------------------------------------------------------------
do
    local tt = ns.Features.TooltipEnhanceModule
    local origBuildTrans = ns.Domain.TooltipModel.BuildTranslationLookup
    local origRunAfter = ns.Api.SafeAPI.RunAfter
    local origLoadPack = ns.Api.SafeAPI.LoadDataPack
    local origInCombat = ns.Api.SafeAPI.InCombat
    local buildCalls = 0
    local queuedCbs = {}
    local inCombat = false

    ns.Api.SafeAPI.InCombat = function() return inCombat end
    ns.Domain.TooltipModel.BuildTranslationLookup = function(entries)
        buildCalls = buildCalls + 1
        return origBuildTrans(entries)
    end
    ns.Api.SafeAPI.RunAfter = function(delay, fn)
        queuedCbs[#queuedCbs + 1] = { delay = delay, fn = fn }
    end
    local loadedNow = {}
    ns.Api.SafeAPI.LoadDataPack = function(addonName)
        loadedNow[addonName] = true
        return true, "LOADED"
    end

    -- 3a. P1 bugfix: tooltipItemSources=false & tooltipTranslation=true must build ONCE per epoch
    ns.Api.ProfileStore:Set("ui", "tooltipItemSources", false)
    ns.Api.ProfileStore:Set("ui", "tooltipTranslation", true)
    tt._loadedPackAddons = { ForeverSuite_Data_Items = true }
    tt._warmingInFlight = false
    tt._indexCacheSig = nil
    tt.sourceIndex = nil
    tt.itemTransMap = nil

    tt:EnsureIndexes()
    tt:EnsureIndexes()
    tt:EnsureIndexes()
    assertEq(buildCalls, 1, "v6.6.0 P1 fix: BuildTranslationLookup runs ONCE per epoch even when tooltipItemSources=false")

    -- 3b. Staggered warming + hover between callbacks + combat-skipped callback retry!
    ns.Api.ProfileStore:Set("ui", "tooltipItemSources", true)
    tt._loadedPackAddons = {}
    tt._warmingInFlight = false
    tt._indexCacheSig = nil
    queuedCbs = {}
    loadedNow = {}
    tt:EnsureIndexes()
    assertEq(#queuedCbs, 4, "v6.6.0: staggered LoD warming queues 4 deferred packs")
    -- Hover between callbacks before deferred packs finish (cache sig matches)
    local buildsMid = buildCalls
    tt:EnsureIndexes()
    assertEq(buildCalls, buildsMid, "Mid-warmup hover reuses cache without redundant rebuild")
    -- Simulate combat starting during deferred callbacks -> callbacks skip load cleanly
    inCombat = true
    for _, cb in ipairs(queuedCbs) do cb.fn() end
    assertEq(tt._warmingInFlight, false, "Warming flag clears after combat-skipped callbacks")
    assertEq(tt._loadedPackAddons["ForeverSuite_Data_Items"], nil, "Combat-skipped pack not falsely marked loaded")
    -- Combat ends -> next OOC hover retries remaining unloaded packs!
    inCombat = false
    queuedCbs = {}
    tt:EnsureIndexes()
    assert(#queuedCbs >= 3, "OOC hover retries combat-skipped packs")
    for _, cb in ipairs(queuedCbs) do cb.fn() end
    assertEq(tt._loadedPackAddons["ForeverSuite_Data_Items"], true, "Retried pack marked loaded once OOC")
    -- After staggered arrival cleared _indexCacheSig, next EnsureIndexes rebuilds with newly arrived data
    local buildsBeforeFinal = buildCalls
    tt:EnsureIndexes()
    assertEq(buildCalls, buildsBeforeFinal + 1, "Staggered pack arrival invalidates cache and rebuilds once")

    -- 3c. Bag quest item + Completed quest item cleanup badges (including empty/holey questIDs guard)
    local origIsComp = ns.Api.GameAdapters.IsQuestCompleted
    local addedLines = {}
    local origAddLine = ns.Blizzard.TooltipAdapter.AddLine
    ns.Blizzard.TooltipAdapter.AddLine = function(_, l, r)
        addedLines[#addedLines + 1] = { left = l, right = r }
        return true
    end

    ns.Api.GameAdapters.IsQuestCompleted = function() return false end
    addedLines = {}
    tt:OnItemTooltip({}, 11732)
    local foundBagHint = false
    for _, ln in ipairs(addedLines) do
        if ln.left == "반납·퀘스트 용도" then foundBagHint = true break end
    end
    assert(foundBagHint, "v6.6.0: Libram item 11732 shows bagQuestHint in tooltip")

    -- Uncompleted quest item 182 (quest 6) -> NO cleanup badge
    addedLines = {}
    tt:OnItemTooltip({}, 182)
    local foundCleanupUncomp = false
    for _, ln in ipairs(addedLines) do
        if ln.left == "★ 완료된 퀘스트 아이템" then foundCleanupUncomp = true break end
    end
    assertEq(foundCleanupUncomp, false, "v6.6.0: uncompleted quest item 182 must NOT show cleanup badge")

    -- Completed quest item 182 (quest 6) -> shows cleanup badge
    ns.Api.GameAdapters.IsQuestCompleted = function(qid) return qid == 6 end
    addedLines = {}
    tt:OnItemTooltip({}, 182)
    local foundCleanupDone = false
    for _, ln in ipairs(addedLines) do
        if ln.left == "★ 완료된 퀘스트 아이템" then foundCleanupDone = true break end
    end
    assert(foundCleanupDone, "v6.6.0: completed one-time quest item 182 shows cleanup badge")

    -- Malformed empty / holey questIDs entry must NEVER award cleanup badge
    tt.completedQuestItemIndex[999901] = { questIDs = {}, count = 0, questNames = "빈 목록" }
    tt.completedQuestItemIndex[999902] = { questIDs = { [1] = 6, [3] = 6 }, count = 3, questNames = "구멍 목록" }
    addedLines = {}
    tt:OnItemTooltip({}, 999901)
    tt:OnItemTooltip({}, 999902)
    local foundBadCleanup = false
    for _, ln in ipairs(addedLines) do
        if ln.left == "★ 완료된 퀘스트 아이템" then foundBadCleanup = true break end
    end
    assertEq(foundBadCleanup, false, "v6.6.0 P2: empty or holey questIDs must NEVER award cleanup badge")
    tt.completedQuestItemIndex[999901] = nil
    tt.completedQuestItemIndex[999902] = nil

    ns.Api.SafeAPI.InCombat = origInCombat
    ns.Domain.TooltipModel.BuildTranslationLookup = origBuildTrans
    ns.Api.SafeAPI.RunAfter = origRunAfter
    ns.Api.SafeAPI.LoadDataPack = origLoadPack
    ns.Api.GameAdapters.IsQuestCompleted = origIsComp
    ns.Blizzard.TooltipAdapter.AddLine = origAddLine
end

------------------------------------------------------------------------
-- 4. All 6 New GJ 6.8 DB Packs & Auto-Synced manifest.lua Verification
------------------------------------------------------------------------
do
    local packs = _G.ForeverSuiteData.packs
    local man = _G.ForeverSuiteData.manifest
    assert(type(_G.ForeverSuiteData.version) == "string" and string.find(_G.ForeverSuiteData.version, "^[67]%.%d+%.%d+$") ~= nil, "v6.6.0+: ForeverSuiteData.version auto-synced")
    assertEq(man.builtForBuild, "71139", "v6.6.0+: manifest builtForBuild synced to 71139")
    assert(type(man.upstreamSource) == "string" and string.find(man.upstreamSource, "^GodJohnson%-6%.") ~= nil, "v6.6.0+: manifest upstreamSource synced")
    assert(#(packs.dungeon_entrances and packs.dungeon_entrances.entries or {}) >= 35, "v6.6.0: dungeon_entrances >= 35")
    assert(#(packs.prof_specializations and packs.prof_specializations.entries or {}) >= 10, "v6.6.0: prof_specializations >= 10")
    assert(#(packs.class_set_upgrades and packs.class_set_upgrades.entries or {}) >= 100, "v6.6.0: class_set_upgrades >= 100")
    assert(#(packs.item_sets and packs.item_sets.entries or {}) >= 500, "v6.6.0: item_sets >= 500")
    assert(#(packs.bag_quest_items and packs.bag_quest_items.entries or {}) >= 600, "v6.6.0: bag_quest_items >= 600")
    assert(#(packs.completed_quest_items and packs.completed_quest_items.entries or {}) >= 1500, "v6.6.0: completed_quest_items >= 1500")
    for _, pid in ipairs({ "dungeon_entrances", "prof_specializations", "class_set_upgrades", "item_sets", "bag_quest_items", "completed_quest_items" }) do
        assert(type(man.packs[pid]) == "table" and man.packs[pid].shards >= 1, "v6.6.0: manifest.packs lists " .. pid)
    end
end

print("OK: 41_v66_spellrank_tooltip_and_new_db_packs")
