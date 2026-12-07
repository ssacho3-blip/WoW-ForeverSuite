-- Test 66: ForeverSuite v6.17.0 Regression Suite
--   1. F1 Phase 2: Hunter Pet Happiness & Loyalty Warning (DandersFrames v6.1 BM; pierceFade on unhappy/falling)
--   2. F2: Api/Compat121 + Read-Only 12.1 Native Bridges (EncounterTimeline, CooldownViewer, DamageMeter)
--   3. F5-A: Fixed 3-Schema Proc Tracker (aura / weapon_enchant / spell_proc; rejects arbitrary script fields)
--   4. F5-B: Lightweight Shaman Totem Bar (read-only GetTotemInfo + ForeverTotems coexistence yield)
--   5. D5: Expanded High-Level Raid Consumable Fishing Pool Coordinates (1423/1444/1452/2482)
local ns = _G.ForeverSuite
assert(type(ns) == "table", "ForeverSuite namespace must exist")

local function assertEq(actual, expected, msg)
    if actual ~= expected then
        error((msg or "assertEq failed") .. " (expected=" .. tostring(expected) .. ", got=" .. tostring(actual) .. ")")
    end
end

__FS_FIRE_EVENT("PLAYER_LOGIN")

------------------------------------------------------------------------
-- 1. F1 Phase 2: Hunter Pet Happiness & Loyalty Warning
------------------------------------------------------------------------
do
    local CAM = ns.Domain.CombatAlertModel
    local unhappy = CAM.EvaluatePetHappiness(1, 75, -1, "HUNTER", true)
    assert(type(unhappy) == "table" and unhappy.state == "unhappy", "Happiness 1 -> unhappy")
    assertEq(unhappy.needsAlert, true, "Unhappy pet triggers alert")
    assertEq(unhappy.pierceFade, true, "Unhappy pet pierces HUD fade")
    assertEq(unhappy.loyaltyFalling, true, "Negative loyaltyRate sets loyaltyFalling=true")
    assertEq(unhappy.tone, "DANGER", "Unhappy pet uses DANGER tone")

    local content = CAM.EvaluatePetHappiness(2, 100, 0, "HUNTER", true)
    assert(type(content) == "table" and content.state == "content" and content.needsAlert == true, "Content pet warns")
    assertEq(content.pierceFade, false, "Stable content pet does not pierce fade")

    local happy = CAM.EvaluatePetHappiness(3, 125, 1, "HUNTER", true)
    assert(type(happy) == "table" and happy.state == "happy" and happy.needsAlert == false, "Happy stable pet stays silent")

    assertEq(CAM.EvaluatePetHappiness(1, 75, -1, "WARRIOR", true), nil, "Non-Hunter returns nil")
    assertEq(CAM.EvaluatePetHappiness(1, 75, -1, "HUNTER", false), nil, "Hunter without pet returns nil")

    -- CombatAssistHud live integration
    local origClass = ns.Api.GameAdapters.GetPlayerClass
    local origPet = ns.Api.GameAdapters.GetPetHappinessSafe
    ns.Api.GameAdapters.GetPlayerClass = function() return "HUNTER" end
    ns.Api.GameAdapters.GetPetHappinessSafe = function() return { happiness = 1, damagePct = 75, loyaltyRate = -1 } end
    local res = ns.Features.CombatAssistHud:Refresh(false)
    assertEq(res, "PET_HAPPINESS", "CombatAssistHud enters PET_HAPPINESS state for unhappy Hunter pet")
    assertEq(ns.Features.CombatAssistHud.petIcon:IsShown(), true, "Pet face icon shown on unhappy alert")
    ns.Api.GameAdapters.GetPlayerClass = origClass
    ns.Api.GameAdapters.GetPetHappinessSafe = origPet
end

------------------------------------------------------------------------
-- 2. F2: Api/Compat121 + 3 Read-Only 12.1 Native Engine Bridges
------------------------------------------------------------------------
do
    local C121 = ns.Api.Compat121
    local ETB = ns.Bridges.EncounterTimelineBridge
    local CVB = ns.Bridges.CooldownViewerBridge
    local DMB = ns.Bridges.DamageMeterBridge
    assert(C121 and ETB and CVB and DMB, "Compat121 and all 3 native bridges must exist")

    -- Save originals
    local origET = rawget(_G, "C_EncounterTimeline")
    local origCV = rawget(_G, "C_CooldownViewer")
    local origDM = rawget(_G, "C_DamageMeter")

    -- 2a. Fail-Closed when 12.1 APIs absent
    rawset(_G, "C_EncounterTimeline", nil)
    rawset(_G, "C_CooldownViewer", nil)
    rawset(_G, "C_DamageMeter", nil)
    C121:Reset()
    assertEq(ETB:IsAvailable(), false, "EncounterTimelineBridge Fail-Closed when absent")
    assertEq(#ETB:GetUpcomingEvents(3), 0, "Absent EncounterTimeline returns empty list")
    assertEq(CVB:IsAvailable(), false, "CooldownViewerBridge Fail-Closed when absent")
    assertEq(#CVB:GetCategoryCooldowns(0, 5), 0, "Absent CooldownViewer returns empty list")
    assertEq(DMB:IsAvailable(), false, "DamageMeterBridge Fail-Closed when absent/disabled")

    -- 2b. Mock 12.1 native APIs + Secret Value filtering + external addon auto-yield
    rawset(_G, "C_EncounterTimeline", {
        GetEventList = function()
            return {
                { id = 1, spellName = "심연의 숨결", remaining = 12.4 },
                { id = 2, spellName = "서리 회오리", remaining = 4.2 },
                { id = 3, spellName = FS_MakeSecret("비밀"), remaining = 2.0 },
            }
        end,
    })
    rawset(_G, "C_CooldownViewer", {
        GetCooldownViewerCategorySet = function(cat)
            return (cat == 0) and { 10, 20, FS_MakeSecret(30) } or {}
        end,
        GetCooldownViewerCooldownInfo = function(id)
            return { spellID = id * 100, name = "쿨기 " .. tostring(id) }
        end,
    })
    rawset(_G, "C_DamageMeter", {
        GetCombatSessionFromType = function()
            return {
                combatSources = {
                    { name = "딜러A", totalAmount = 120000, amountPerSecond = 842.6 },
                    { name = "딜러B", totalAmount = 155000, amountPerSecond = 1091.2 },
                    { name = FS_MakeSecret("비밀유닛"), totalAmount = 999999, amountPerSecond = 9999 },
                },
            }
        end,
    })
    C121:Reset()

    local caps = C121:GetCapabilities()
    assertEq(caps.encounterTimeline, true, "Compat121 detects C_EncounterTimeline")
    assertEq(caps.cooldownViewer, true, "Compat121 detects C_CooldownViewer")
    assertEq(caps.damageMeter, true, "Compat121 detects C_DamageMeter")
    assert(string.find(C121:FormatDiagnosticSummary(), "Timeline=ON", 1, true) ~= nil, "Diagnostic summary reports Timeline=ON")

    -- EncounterTimelineBridge sorts soonest first and drops secret entries
    local evs = ETB:GetUpcomingEvents(2)
    assertEq(#evs, 2, "EncounterTimelineBridge returns 2 clean events (drops secret)")
    assertEq(evs[1].label, "서리 회오리", "Soonest boss event sorted first")

    -- Auto-yields to DBM-Core
    _G.__FS_MOCK.loadedAddOns["DBM-Core"] = true
    assertEq(ETB:IsYielded(), true, "EncounterTimelineBridge yields to DBM-Core")
    assertEq(#ETB:GetUpcomingEvents(2), 0, "Yielded EncounterTimelineBridge returns empty")
    _G.__FS_MOCK.loadedAddOns["DBM-Core"] = false

    -- CooldownViewerBridge read-only Essential cooldowns (drops secret ID)
    local cds = CVB:GetCategoryCooldowns(0, 5)
    assertEq(#cds, 2, "CooldownViewerBridge returns 2 clean Essential cooldowns")
    assertEq(cds[1].spellID, 1000, "CooldownViewerBridge resolves spellID cleanly")

    -- DamageMeterBridge: default OFF -> opt-in ON -> Details auto-yield
    assertEq(DMB:GetSessionSummary(5).available, false, "DamageMeterBridge stays OFF by default")
    ns.Api.ProfileStore:Set("combat", "showNativeDamageMeter", true)
    local dmSum = DMB:GetSessionSummary(5)
    assertEq(dmSum.available, true, "DamageMeterBridge activates when opted-in")
    assertEq(#dmSum.rows, 2, "DamageMeterBridge filters secret source and returns 2 rows")
    assertEq(dmSum.rows[1].name, "딜러B", "DamageMeterBridge sorts highest total first")
    assertEq(dmSum.rows[1].perSecond, 1091, "DamageMeterBridge rounds DPS cleanly")

    _G.__FS_MOCK.loadedAddOns["Details"] = true
    local dmYield = DMB:GetSessionSummary(5)
    assertEq(dmYield.yielded, true, "DamageMeterBridge yields to Details!")
    assertEq(dmYield.available, false, "Yielded DamageMeterBridge stays inactive")
    _G.__FS_MOCK.loadedAddOns["Details"] = false
    ns.Api.ProfileStore:Set("combat", "showNativeDamageMeter", false)

    rawset(_G, "C_EncounterTimeline", origET)
    rawset(_G, "C_CooldownViewer", origCV)
    rawset(_G, "C_DamageMeter", origDM)
    C121:Reset()
end

------------------------------------------------------------------------
-- 3. F5-A: Fixed 3-Schema Proc Tracker (Anti-WeakAuras Bloat Enforcement)
------------------------------------------------------------------------
do
    local CHM = ns.Domain.CombatHudModel
    -- Reject arbitrary scripts and unsupported kinds
    local okBadScript, errScript = CHM.ValidateFixedProcRule({ kind = "aura", auraName = "x", script = "return true" })
    assertEq(okBadScript, false, "Must reject rule with arbitrary script field")
    assertEq(errScript, "FORBIDDEN_SCRIPT_FIELD", "Returns FORBIDDEN_SCRIPT_FIELD")

    local okBadKind, errKind = CHM.ValidateFixedProcRule({ kind = "combat_log_custom", spellId = 123 })
    assertEq(okBadKind, false, "Must reject unknown trigger kind")
    assertEq(errKind, "UNSUPPORTED_KIND", "Returns UNSUPPORTED_KIND")

    -- Accept all 3 allowed schemas
    local okA = CHM.ValidateFixedProcRule({ kind = "aura", auraName = "에드워드의 통찰", label = "외팔이 에드워드!" })
    local okW = CHM.ValidateFixedProcRule({ kind = "weapon_enchant", slot = 16, label = "질풍 부여" })
    local okP = CHM.ValidateFixedProcRule({ kind = "spell_proc", spellId = 17941, label = "일몰" })
    assertEq(okA, true, "Accepts fixed 'aura' schema")
    assertEq(okW, true, "Accepts fixed 'weapon_enchant' schema")
    assertEq(okP, true, "Accepts fixed 'spell_proc' schema")

    -- Evaluate Edward's Insight aura match & weapon enchant match
    local hitAura = CHM.EvaluateFixedProcRules(
        { { kind = "aura", auraName = "에드워드의 통찰", label = "외팔이 에드워드 집중!" } },
        { { name = "에드워드의 통찰", spellId = 99911 } },
        {}
    )
    assert(type(hitAura) == "table" and hitAura.name == "외팔이 에드워드 집중!", "Evaluates aura proc match cleanly")

    local hitWeap = CHM.EvaluateFixedProcRules(
        { { kind = "weapon_enchant", slot = 16, label = "주무기 부여 활성" } },
        {},
        { [16] = { active = true, remSec = 120 } }
    )
    assert(type(hitWeap) == "table" and hitWeap.kind == "weapon_enchant", "Evaluates weapon_enchant proc match cleanly")
end

------------------------------------------------------------------------
-- 4. F5-B: Lightweight Shaman Totem Bar + ForeverTotems Coexistence Yield
------------------------------------------------------------------------
do
    local CAM = ns.Domain.CombatAlertModel
    local totems = {
        { slot = 1, name = "불타는 토템", startTime = 100, duration = 60 },
        { slot = 4, name = "질풍의 토템", startTime = 110, duration = 120 },
    }
    local tv = CAM.EvaluateShamanTotems(totems, 120, "SHAMAN", false)
    assert(type(tv) == "table" and tv.count == 2, "Evaluates 2 active Shaman totems")
    assert(string.find(tv.text, "불 40s", 1, true) ~= nil and string.find(tv.text, "바람 110s", 1, true) ~= nil,
        "Formats Korean totem slot remaining seconds cleanly")

    -- Yields completely when ForeverTotems is installed
    assertEq(CAM.EvaluateShamanTotems(totems, 120, "SHAMAN", true), nil, "Shaman totem bar yields cleanly to ForeverTotems")
    assertEq(CAM.EvaluateShamanTotems(totems, 120, "MAGE", false), nil, "Non-Shaman returns nil")
end

------------------------------------------------------------------------
-- 5. D5: Expanded High-Level Raid Consumable Fishing Pools (1423/1444/1452/2482)
------------------------------------------------------------------------
do
    local origLoad = C_AddOns.LoadAddOn
    C_AddOns.LoadAddOn = function(name)
        if string.find(tostring(name), "^ForeverSuite_Data") then
            local loaded = __FS_LOAD_DATA_ADDON(name)
            _G.__FS_MOCK.loadedAddOns[name] = loaded
            return loaded, loaded and nil or "LOAD_FAILED"
        end
        return origLoad(name)
    end
    ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
    local fp = _G.ForeverSuiteData and _G.ForeverSuiteData.fishingPools
    assert(type(fp) == "table" and type(fp.entries) == "table", "fishingPools pack must load")
    local byMap = {}
    for _, e in ipairs(fp.entries) do
        assert(type(e.x) == "number" and e.x >= 0 and e.x <= 1 and type(e.y) == "number" and e.y >= 0 and e.y <= 1,
            "All fishing pool coords must stay inside [0..1]")
        byMap[e.mapID] = (byMap[e.mapID] or 0) + 1
    end
    assert((byMap[1423] or 0) >= 4, "Eastern Plaguelands (1423) raid fishing pools added")
    assert((byMap[1444] or 0) >= 5, "Feralas (1444) raid fishing pools added")
    assert((byMap[1452] or 0) >= 3, "Winterspring (1452) raid fishing pools added")
    assert((byMap[2482] or 0) >= 4, "Mount Hyjal (2482) raid fishing pools added")
    C_AddOns.LoadAddOn = origLoad
end

print("PASS: 66_v617_compat121_bridges_pet_proc_totem_pools (F1-P2 Pet, F2 12.1 Bridges, F5 Proc+Totem, D5 Pools verified)")
