-- Test 77: ForeverSuite v7.0.0 Wave 4 (A8 World Buffs Timer + NovaWorldBuffs Yield, A9 FarmHud Lite + Combat Restore, A10 Click-Casting + Clique Yield + Patch Notes)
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
-- A8: WorldBuffModel & WorldBuffModule (Yell Detection, 6h/8h/3h Cooldowns, ZFS, NovaWorldBuffs Auto-Yield)
------------------------------------------------------------------------
do
    local WBM = ns.Domain.WorldBuffModel
    local WBF = ns.Features.WorldBuffModule

    local mOny = WBM.MatchBossYell("스톰윈드의 백성들이여, 오늘의 승리를 축하하노라! 오닉시아의 머리가 걸렸습니다!", "상급 대군주 볼바르")
    assertTrue(mOny ~= nil and mOny.id == "onyxia", "A8: matches Onyxia yell from official herald")
    local mNef = WBM.MatchBossYell("네파리안이 쓰러졌다!", "대군주 사울팽")
    assertTrue(mNef ~= nil and mNef.id == "nefarian", "A8: matches Nefarian yell before Onyxia")
    local mRend = WBM.MatchBossYell("대족장의 축복이 오그리마에 내렸습니다!", "스랄")
    assertTrue(mRend ~= nil and mRend.id == "warchief", "A8: matches Warchief yell from Thrall")
    assertEq(WBM.MatchBossYell("오닉시아가 나타난다!", "일반 경비병"), nil, "A8: rejects non-herald NPC yelling buff keyword")
    assertEq(WBM.MatchBossYell("그냥 일반 몬스터 외침입니다.", "코볼트"), nil, "A8: ignores unrelated yells")

    -- Zero Fabricated Status before observation
    local store = {}
    local emptyStates = WBM.GetCooldownStates(store, 200000)
    assertEq(emptyStates[1].lastDropAt, nil, "A8: unobserved buff has nil lastDropAt")
    assertEq(emptyStates[1].remainingSec, nil, "A8: unobserved buff has nil remainingSec")
    assertEq(emptyStates[1].ready, nil, "A8: unobserved buff has nil ready")
    assertEq(WBM.FormatSummaryLine(emptyStates), "월드버프 관측 기록 없음", "A8: summary line reflects no observations")

    -- Record Onyxia drop scoped to Alliance; verify Horde scope remains completely isolated!
    local allyScope = WBM.MakeScopeKey("ForeverKR", "Alliance")
    local hordeScope = WBM.MakeScopeKey("ForeverKR", "Horde")
    assertEq(WBM.RecordDrop(store, "onyxia", 200000, "Alliance", "볼바르", allyScope), true, "A8: RecordDrop succeeds with scopeKey")
    local stAllyMid = WBM.GetCooldownStates(store, 200000 + 3600, allyScope) -- 1h elapsed -> 5h left
    local stHordeMid = WBM.GetCooldownStates(store, 200000 + 3600, hordeScope)
    -- BUFF order: 1=nefarian, 2=onyxia
    assertEq(stAllyMid[2].ready, false, "A8: Alliance Onyxia on cooldown after 1h")
    assertEq(stAllyMid[2].remainingSec, 18000, "A8: 5h (18000s) remaining")
    assertEq(stHordeMid[2].lastDropAt, nil, "A8: Horde scope MUST NOT be polluted by Alliance drop")
    local stReady = WBM.GetCooldownStates(store, 200000 + 21600, allyScope) -- 6h elapsed -> ready
    assertEq(stReady[2].ready, true, "A8: Onyxia ready after 6h")
    assertEq(stReady[2].remainingSec, 0, "A8: 0s remaining when ready")

    -- Live feature event handler + NovaWorldBuffs auto-yield
    local origIsLoaded = ns.Api.SafeAPI.IsAddOnLoadedByName
    ns.Api.SafeAPI.IsAddOnLoadedByName = function(name)
        if name == "NovaWorldBuffs" then return true end
        return origIsLoaded(name)
    end
    assertEq(WBF:IsYielded(), true, "A8: yields when NovaWorldBuffs loaded")
    local okY, stY = WBF:OnMonsterYell("오닉시아가 쓰러졌다!", "볼바르")
    assertEq(okY, false, "A8: OnMonsterYell yields when NovaWorldBuffs loaded")
    assertEq(stY, "YIELDED", "A8: returns YIELDED")
    assertTrue(string.find(WBF:GetSummaryText(), "NovaWorldBuffs", 1, true) ~= nil, "A8: summary notes NovaWorldBuffs yield")

    ns.Api.SafeAPI.IsAddOnLoadedByName = origIsLoaded
    -- Guard: inside raid/dungeon instance, boss yells MUST NOT trigger World Buff timers!
    local origInInst = _G.IsInInstance
    _G.IsInInstance = function() return true, "raid" end
    local okInstYell, stInstYell = WBF:OnMonsterYell("네파리안의 최후가 다가온다!", "네파리안")
    assertEq(okInstYell, false, "A8: raid boss yell inside instance must be ignored")
    assertEq(stInstYell, "IN_INSTANCE", "A8: returns IN_INSTANCE inside raid")
    _G.IsInInstance = origInInst

    -- Guard: C_Secrets proxy yell payload MUST fail closed cleanly
    local okSecYell, stSecYell = WBF:OnMonsterYell(FS_MakeSecret("오닉시아의 머리가 걸렸다!", "string"), "볼바르")
    assertEq(okSecYell, false, "A8: C_Secrets yell string must be rejected")
    assertEq(stSecYell, "SECRET", "A8: returns SECRET on secret yell")

    local okLive, bid = WBF:OnMonsterYell("오닉시아의 머리가 걸렸다!", "볼바르")
    assertEq(okLive, true, "A8: live OnMonsterYell records buff when not yielded")
    assertEq(bid, "onyxia", "A8: returned buff id = onyxia")
end

------------------------------------------------------------------------
-- A9: FarmHud Lite (OOC Toggle, Minimap Restore on Combat, FarmHud Auto-Yield)
------------------------------------------------------------------------
do
    local FPR = ns.Features.FishingPoolRadar

    -- Provide mock Minimap frame
    local origMinimap = _G.Minimap
    local mmState = { point = "TOPRIGHT", relPoint = "TOPRIGHT", x = -10, y = -10, scale = 1.0, alpha = 1.0, mouse = true }
    _G.Minimap = {
        GetPoint = function(_, idx) return mmState.point, _G.UIParent, mmState.relPoint, mmState.x, mmState.y end,
        ClearAllPoints = function() end,
        SetPoint = function(_, p, _, rp, x, y) mmState.point = p; mmState.relPoint = rp; mmState.x = x; mmState.y = y end,
        GetScale = function() return mmState.scale end,
        SetScale = function(_, s) mmState.scale = s end,
        GetAlpha = function() return mmState.alpha end,
        SetAlpha = function(_, a) mmState.alpha = a end,
        IsMouseEnabled = function() return mmState.mouse end,
        EnableMouse = function(_, m) mmState.mouse = m end,
    }

    -- Auto-yield if FarmHud addon loaded
    local origIsLoaded = ns.Api.SafeAPI.IsAddOnLoadedByName
    ns.Api.SafeAPI.IsAddOnLoadedByName = function(name)
        if name == "FarmHud" then return true end
        return origIsLoaded(name)
    end
    local okFY, stFY = FPR:ToggleFarmHudOverlay()
    assertEq(okFY, false, "A9: yields when FarmHud addon is loaded")
    assertEq(stFY, "YIELDED", "A9: returns YIELDED")
    ns.Api.SafeAPI.IsAddOnLoadedByName = origIsLoaded

    -- Combat guard prevents turning ON during combat
    _G.__FS_MOCK.inCombat = true
    local okC, stC = FPR:ToggleFarmHudOverlay()
    assertEq(okC, false, "A9: refuses to enable FarmHud Lite in combat")
    assertEq(stC, "IN_COMBAT", "A9: status is IN_COMBAT")

    -- OOC enable centers translucent click-through Minimap
    _G.__FS_MOCK.inCombat = false
    local okOn, activeOn = FPR:ToggleFarmHudOverlay()
    assertEq(okOn, true, "A9: OOC enable succeeds")
    assertEq(activeOn, true, "A9: farmHudActive = true")
    assertEq(mmState.point, "CENTER", "A9: Minimap anchored to CENTER")
    assertEq(mmState.alpha, 0.55, "A9: Minimap alpha lowered to 0.55")
    assertEq(mmState.mouse, false, "A9: Minimap is click-through while active")

    -- Combat start (PLAYER_REGEN_DISABLED) automatically restores Minimap!
    -- Also verify manual Toggle OFF during combat is blocked by OOC guard
    _G.__FS_MOCK.inCombat = true
    local okToggleOffCombat, stToggleOffCombat = FPR:ToggleFarmHudOverlay()
    assertEq(okToggleOffCombat, false, "A9: manual Toggle OFF during combat blocked by OOC guard")
    assertEq(stToggleOffCombat, "IN_COMBAT", "A9: returns IN_COMBAT")
    _G.__FS_MOCK.inCombat = false

    __FS_FIRE_EVENT("PLAYER_REGEN_DISABLED")
    assertEq(FPR.farmHudActive, false, "A9: combat start automatically disables FarmHud Lite")
    assertEq(mmState.point, "TOPRIGHT", "A9: Minimap original anchor restored")
    assertEq(mmState.alpha, 1.0, "A9: Minimap original alpha restored")
    assertEq(mmState.mouse, true, "A9: Minimap original mouse state restored")

    -- Verify falsy mouse=false & alpha=0 are preserved accurately on restore
    mmState.mouse = false
    mmState.alpha = 0
    local okOn2 = FPR:ToggleFarmHudOverlay()
    assertEq(okOn2, true, "A9: second enable succeeds")
    -- Late-load ADDON_LOADED for FarmHud automatically restores Minimap!
    __FS_FIRE_EVENT("ADDON_LOADED", "FarmHud")
    assertEq(FPR.farmHudActive, false, "A9: late-load ADDON_LOADED(FarmHud) auto-restores Minimap")
    assertEq(mmState.mouse, false, "A9: falsy mouseEnabled=false preserved on restore")
    assertEq(mmState.alpha, 0, "A9: falsy alpha=0 preserved on restore")

    _G.Minimap = origMinimap
end

------------------------------------------------------------------------
-- A10: Party Click-Casting (Validator, OOC Secure Attributes, Clique Yield) + Patch Notes
------------------------------------------------------------------------
do
    local PGM = ns.Domain.PartyGridModel
    local PBF = ns.Secure.PartyUnitButtonFactory

    -- Validator rejects plain Left-Click ("1" with "") and newline injection
    local valid = PGM.ValidateClickCastBindings({
        { button = "1", modifier = "",      actionType = "spell", value = "소생" }, -- MUST BE REJECTED!
        { button = "2", modifier = "",      actionType = "spell", value = "소생" },
        { button = "2", modifier = "shift", actionType = "spell", value = "보호막\n/camp" }, -- MUST BE REJECTED!
        { button = "2", modifier = "ctrl",  actionType = "spell", value = "마법 무효화" },
    })
    assertEq(#valid, 2, "A10: validator keeps 2 valid bindings and rejects Left-Click + newline")
    assertEq(valid[1].attrTypeKey, "type2", "A10: button 2 -> type2")
    assertEq(valid[1].attrValKey, "spell2", "A10: button 2 spell -> spell2")
    assertEq(valid[2].attrTypeKey, "ctrl-type2", "A10: ctrl+button 2 -> ctrl-type2")

    local priestDefs = PGM.GetDefaultClassClickCast("PRIEST")
    assertEq(#priestDefs, 3, "A10: PRIEST has 3 default click-cast bindings")
    local warriorDefs = PGM.GetDefaultClassClickCast("WARRIOR")
    assertEq(#warriorDefs, 0, "A10: WARRIOR has 0 default click-cast bindings")

    -- Ensure party buttons exist and test OOC + InCombat + Clique yield
    _G.__FS_MOCK.inCombat = false
    PBF:EnsureButtons()

    _G.__FS_MOCK.inCombat = true
    local okCCCombat, stCCCombat = PBF:ApplyClickCastBindings(priestDefs)
    assertEq(okCCCombat, false, "A10: refuses Secure click-cast attribute writes in combat")
    assertEq(stCCCombat, "IN_COMBAT", "A10: returns IN_COMBAT")

    -- Apply bindings first, then verify late-load Clique yield PURGES prior ForeverSuite click-cast attributes!
    _G.__FS_MOCK.inCombat = false
    local okApply, nBound = PBF:ApplyClickCastBindings(priestDefs)
    assertEq(okApply, true, "A10: OOC ApplyClickCastBindings succeeds")
    assertEq(nBound, 3, "A10: 3 bindings applied")
    assertEq(PBF.buttons[1]:GetAttribute("type1"), "target", "A10: Left-Click target preserved")
    assertEq(PBF.buttons[1]:GetAttribute("type2"), "spell", "A10: Right-Click bound to spell")
    assertEq(PBF.buttons[1]:GetAttribute("spell2"), "소생", "A10: Right-Click casts 소생")

    local origCAddOns = _G.C_AddOns
    _G.C_AddOns = { IsAddOnLoaded = function(name) return name == "Clique" end }
    local okYield, stYield = PBF:ApplyClickCastBindings(priestDefs)
    assertEq(okYield, false, "A10: yields automatically when Clique is loaded")
    assertEq(stYield, "YIELDED:Clique", "A10: returns YIELDED:Clique")
    assertEq(PBF.buttons[1]:GetAttribute("type2"), "togglemenu", "A10: Clique yield MUST purge prior spell binding and restore togglemenu")
    assertEq(PBF.buttons[1]:GetAttribute("spell2"), nil, "A10: Clique yield MUST clear spell2 attribute")
    _G.C_AddOns = origCAddOns

    -- Clearing bindings restores Right-Click togglemenu
    local okClear = PBF:ApplyClickCastBindings({})
    assertEq(okClear, true, "A10: clearing bindings succeeds OOC")
    assertEq(PBF.buttons[1]:GetAttribute("type2"), "togglemenu", "A10: Right-Click restored to togglemenu")

    -- Combat-transition CombatQueue defer & post-combat flush for PartyGridHud click-casting
    ns.Api.ProfileStore:Set("combat", "partyGridClickCast", true)
    _G.__FS_MOCK.inCombat = true
    local okDef, stDef = ns.Features.PartyGridHud:SyncClickCastBindings()
    assertEq(okDef, false, "A10: SyncClickCastBindings defers in combat")
    assertEq(stDef, "DEFERRED", "A10: returns DEFERRED in combat")
    _G.__FS_MOCK.inCombat = false
    __FS_FIRE_EVENT("PLAYER_REGEN_ENABLED")
    assertEq(ns.Secure.CombatQueue:PendingCount(), 0, "A10: PLAYER_REGEN_ENABLED flushes deferred click-cast sync")
    ns.Api.ProfileStore:Set("combat", "partyGridClickCast", false)
    ns.Features.PartyGridHud:SyncClickCastBindings()

    -- In-game Patch Notes summary & v7.0.0 version parity
    __FS_LOAD_DATA_ADDON("ForeverSuite_Data")
    local origMeta = _G.C_AddOns and _G.C_AddOns.GetAddOnMetadata
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = function() return nil end end
    assertEq(ns.Api.SafeAPI.GetAddonVersion(), "7.0.0", "Release metadata: SafeAPI version is 7.0.0")
    assertEq(_G.ForeverSuiteData and _G.ForeverSuiteData.version, "7.0.0", "Release metadata: Data manifest version is 7.0.0")
    local pn = ns.Features.HomePage:GetPatchNotesSummary()
    assertEq(pn.version, "7.0.0", "Release metadata: HomePage patch notes version is 7.0.0")
    if _G.C_AddOns then _G.C_AddOns.GetAddOnMetadata = origMeta end
    assertTrue(type(pn) == "table" and type(pn.lines) == "table" and #pn.lines >= 10, "A10: HomePage patch notes summary lists A1~A10")
end

print(("PASS: 77_v70_wave4_worldbuffs_farmhud_clickcast_patchnotes (%d assertions)"):format(passed))
