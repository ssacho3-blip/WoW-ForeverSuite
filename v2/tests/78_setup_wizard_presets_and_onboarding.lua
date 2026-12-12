-- Test 78: SetupPresetModel (Domain pure) + SetupWizard v7.0.0 Playstyle Presets, Quick-Start Hints, UI Non-Overlap & Full Undo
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
-- 1. Domain/SetupPresetModel Pure Logic & Fail-Closed Normalization
------------------------------------------------------------------------
do
    local SPM = ns.Domain.SetupPresetModel
    assertTrue(type(SPM) == "table", "Domain/SetupPresetModel must be loaded")

    local presets = SPM.GetPresets()
    assertEq(#presets, 4, "Exactly 4 curated playstyle presets exist")
    assertEq(SPM.GetDefaultPresetId(), "leveling", "Default preset is leveling")

    assertEq(SPM.NormalizePresetId("  DUNGEON "), "dungeon", "NormalizePresetId trims and lowercases")
    assertEq(SPM.NormalizePresetId("economy"), "economy", "NormalizePresetId accepts economy")
    assertEq(SPM.NormalizePresetId("minimal"), "minimal", "NormalizePresetId accepts minimal")
    assertEq(SPM.NormalizePresetId("unknown_xyz"), nil, "NormalizePresetId fail-closed on unknown ID")
    assertEq(SPM.NormalizePresetId(123), nil, "NormalizePresetId fail-closed on non-string")

    -- Every setting in every preset MUST exist in ProfileStore schema and pass validation
    local ps = ns.Api.ProfileStore
    for _, p in ipairs(presets) do
        assertTrue(type(p.shortLabel) == "string" and #p.shortLabel > 0, "Preset has shortLabel: " .. p.id)
        assertTrue(type(p.summary) == "string" and #p.summary > 0, "Preset has summary: " .. p.id)
        assertTrue(#p.settings >= 6, "Preset defines meaningful settings: " .. p.id)
        local undoKeys = SPM.BuildUndoKeys(p.id)
        assertEq(#undoKeys, #p.settings, "BuildUndoKeys deduplicated count matches settings: " .. p.id)
        for _, item in ipairs(p.settings) do
            local schemaKey = item.section .. "." .. item.key
            assertTrue(ps.schemaByKey[schemaKey] ~= nil, "Preset key must be registered in Schemas.lua: " .. schemaKey)
        end
    end

    local hints = SPM.GetQuickStartHints()
    assertEq(#hints, 5, "5-minute Quick-Start exposes 5 essential commands")
    local line = SPM.FormatQuickStartLine()
    assertTrue(string.find(line, "/fs k", 1, true) ~= nil, "Quick-Start line includes /fs k")
    assertTrue(string.find(line, "/fs bis", 1, true) ~= nil, "Quick-Start line includes /fs bis")
    assertTrue(string.find(line, "/fs gold", 1, true) ~= nil, "Quick-Start line includes /fs gold")
    assertTrue(string.find(SPM.FormatPresetSummary("dungeon"), "인던", 1, true) ~= nil, "FormatPresetSummary describes dungeon")
    assertTrue(string.find(SPM.FormatPresetSummary("nope"), "미선택", 1, true) ~= nil, "FormatPresetSummary fail-closed on unknown")
end

------------------------------------------------------------------------
-- 2. SetupWizard UI Preset Chips, Geometry Non-Overlap & Step 3 Quick-Start
------------------------------------------------------------------------
do
    local sw = ns.Features.SetupWizard
    local ps = ns.Api.ProfileStore

    -- Clean any prior snapshot
    ps:SetState("_setupUndoSnapshot", nil)

    sw:Open(1)
    assertTrue(type(sw.presetButtons) == "table" and #sw.presetButtons == 4, "SetupWizard renders 4 preset toggle buttons")
    for i = 1, 4 do
        assertEq(sw.presetButtons[i]:IsShown(), false, "Preset chip hidden on Step 1: #" .. i)
    end

    sw:Open(2)
    for i = 1, 4 do
        assertEq(sw.presetButtons[i]:IsShown(), true, "Preset chip visible on Step 2: #" .. i)
    end
    -- Verify Step 2 preset chips do NOT overlap infoCards[1] or footer
    local _, _, _, _, chipY = sw.presetButtons[1]:GetPoint(1)
    local _, _, _, _, card1Y = sw.infoCards[1]:GetPoint(1)
    assertTrue(chipY == -66 and card1Y == -98, "Step 2 chips (-66, h=24 -> -90) stay clear above infoCards[1] (-98)")
    assertTrue(sw.frame:GetHeight() >= 332, "Wizard height >= 332 provides clear footer margin")

    -- Select preset via SelectPreset & verify checked state + card preview
    local selOk, selId = sw:SelectPreset("dungeon")
    assertEq(selOk, true, "SelectPreset('dungeon') succeeds")
    assertEq(selId, "dungeon", "Selected preset normalized to 'dungeon'")
    assertEq(sw.presetButtons[2]._checked, true, "Dungeon chip checked after select")
    assertEq(sw.presetButtons[1]._checked, false, "Leveling chip unchecked after dungeon select")
    assertTrue(string.find(sw.infoCards[1]._cap:GetText(), "인던", 1, true) ~= nil, "Step 2 card 1 previews selected preset")

    -- Step 3 hides preset chips and shows 5-minute Quick-Start commands (zero raw \n)
    sw:Open(3)
    for i = 1, 4 do
        assertEq(sw.presetButtons[i]:IsShown(), false, "Preset chip hidden on Step 3: #" .. i)
    end
    assertTrue(string.find(sw.infoCards[1]._val:GetText(), "/fs gold", 1, true) ~= nil, "Step 3 card 1 displays Quick-Start commands")
    for i = 1, 3 do
        assertEq(string.find(sw.infoCards[i]._val:GetText(), "\n", 1, true), nil, "Step 3 card has zero raw newline dump: #" .. i)
    end
end

------------------------------------------------------------------------
-- 3. ApplyPreset + Multi-Preset Undo Restoration + Slash + Combat Fail-Closed
------------------------------------------------------------------------
do
    local sw = ns.Features.SetupWizard
    local ps = ns.Api.ProfileStore

    -- Establish clean baseline before applying presets
    ps:SetState("_setupUndoSnapshot", nil)
    ps:Set("combat", "showConsumablesBar", false)
    ps:Set("profession", "showFishingCard", true)
    ps:Set("quest", "compactMode", false)
    ps:Set("ui", "showQuickDock", true)

    -- Apply dungeon preset via slash command
    local okDung, reasonDung = sw:HandleCommand("preset dungeon")
    assertEq(okDung, true, "/fs setup preset dungeon succeeds")
    assertEq(reasonDung, "APPLIED", "ApplyPreset returns APPLIED")
    assertEq(ps:Get("combat", "showConsumablesBar"), true, "Dungeon preset enables consumables bar")
    assertEq(ps:Get("profession", "showFishingCard"), false, "Dungeon preset disables fishing card")

    -- Switch to minimal preset before undoing (snapshot must preserve original pre-setup baseline!)
    local okMin = sw:HandleCommand("preset minimal")
    assertEq(okMin, true, "/fs setup preset minimal succeeds")
    assertEq(ps:Get("quest", "compactMode"), true, "Minimal preset enables compactMode")
    assertEq(ps:Get("ui", "showQuickDock"), false, "Minimal preset hides quick dock")

    -- 1-click Undo restores ALL touched settings back to pre-setup baseline
    local okUndo, undoReason = sw:HandleCommand("undo")
    assertEq(okUndo, true, "/fs setup undo succeeds after multi-preset apply")
    assertEq(undoReason, "UNDONE", "Undo returns UNDONE")
    assertEq(ps:Get("combat", "showConsumablesBar"), false, "Undo restores showConsumablesBar to false")
    assertEq(ps:Get("profession", "showFishingCard"), true, "Undo restores showFishingCard to true")
    assertEq(ps:Get("quest", "compactMode"), false, "Undo restores compactMode to false")
    assertEq(ps:Get("ui", "showQuickDock"), true, "Undo restores showQuickDock to true")

    -- Fail-Closed: unknown preset rejected without mutating state
    local okBad, badReason = sw:HandleCommand("preset invalid_mode")
    assertEq(okBad, false, "Unknown preset rejected")
    assertEq(badReason, "UNKNOWN_PRESET", "Unknown preset reason is UNKNOWN_PRESET")

    -- Fail-Closed: combat blocks preset application AND Undo
    local origInCombat = ns.Api.SafeAPI.InCombat
    ns.Api.SafeAPI.InCombat = function() return true end
    local okCombat, combatReason = sw:ApplyPreset("economy")
    local okUndoCombat, undoCombatReason = sw:Undo()
    ns.Api.SafeAPI.InCombat = origInCombat
    assertEq(okCombat, false, "Combat blocks ApplyPreset")
    assertEq(combatReason, "IN_COMBAT", "Combat reason is IN_COMBAT")
    assertEq(okUndoCombat, false, "Combat blocks Undo")
    assertEq(undoCombatReason, "IN_COMBAT", "Undo combat reason is IN_COMBAT")

    -- Slash refresh while Step 2 wizard is open + case-insensitive preset arg
    sw:Open(2)
    local okEco, ecoReason = sw:HandleCommand("  preset ECONOMY  ")
    assertEq(okEco, true, "Case-insensitive slash preset ECONOMY succeeds")
    assertEq(ecoReason, "APPLIED", "Slash preset ECONOMY returns APPLIED")
    assertEq(sw.selectedPresetId, "economy", "selectedPresetId updated to economy")
    assertEq(sw.presetButtons[3]._checked, true, "Open Step 2 wizard refreshes Economy chip checked state")
    assertTrue(string.find(sw.infoCards[2]._val:GetText(), "골드 파밍", 1, true) ~= nil, "Open Step 2 wizard refreshes applied status card")

    -- Fail-Closed: READ_ONLY preflight blocks ApplyPreset & Undo without clearing snapshot or mutating selectedPresetId
    local origCanWrite = ps.CanWrite
    ps.CanWrite = function() return false end
    local okRoApply, roApplyReason = sw:ApplyPreset("dungeon")
    local okRoUndo, roUndoReason = sw:Undo()
    ps.CanWrite = origCanWrite
    assertEq(okRoApply, false, "READ_ONLY blocks ApplyPreset before mutation")
    assertEq(roApplyReason, "READ_ONLY", "ApplyPreset returns READ_ONLY")
    assertEq(sw.selectedPresetId, "economy", "Failed READ_ONLY apply does not mutate selectedPresetId")
    assertEq(okRoUndo, false, "READ_ONLY blocks Undo before clearing snapshot")
    assertEq(roUndoReason, "READ_ONLY", "Undo returns READ_ONLY")
    assertTrue(type(ps:GetState("_setupUndoSnapshot")) == "table", "READ_ONLY Undo retains snapshot intact")

    -- Final clean Undo restores state
    local okFinalUndo = sw:Undo()
    assertEq(okFinalUndo, true, "Final Undo succeeds after READ_ONLY restored")
    assertEq(ps:GetState("_setupUndoSnapshot"), nil, "Snapshot cleared only after full Undo success")
end

print(("Test 78 PASS: SetupPresetModel + SetupWizard v7.0.0 presets, Quick-Start & Undo verified (%d assertions)!"):format(passed))
