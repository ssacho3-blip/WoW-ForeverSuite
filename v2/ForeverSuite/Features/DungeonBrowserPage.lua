-- Module: Features/DungeonBrowserPage.lua
-- Responsibility: ForeverSuite v3.0 2-Pane Dungeon Browser (40 dungeons, 272 bosses -> IconRow drops w/ live +iLvl delta,
--                 432-quest live readiness checklist, W.ScrollText overview, W.ScrollBar on both panes, and Run Report).
-- Layer: Features (uses UI/Widgets + CompositeWidgets + Domain/DungeonBrowserModel + Api/SafeAPI/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs
local tostring = tostring
local type = type
local math_max = math.max
local math_min = math.min
local math_floor = math.floor

local function IsValidWaypointPoint(mid, x, y)
    return type(mid) == "number" and mid > 0 and mid < 1e9 and mid == mid and math_floor(mid) == mid
        and type(x) == "number" and type(y) == "number"
        and x == x and y == y and x >= 0 and x <= 1 and y >= 0 and y <= 1
end

local LEFT_ROWS = 15
local RIGHT_ROWS = 11

local DungeonBrowserPage = {
    id = "dungeons",
    label = "던전 도감",
    group = "combat",
    host = nil,
    leftRows = {},
    rightRows = {},
    leftScrollBar = nil,
    rightScrollBar = nil,
    raidFilter = "all",
    activeTab = "overview", -- overview | map | bosses | quests | steps | report
    questFilter = "all", -- all | AVAILABLE | IN_LOG | COMPLETED
    questFaction = "auto", -- auto | Horde | Alliance | All
    questFactionBar = nil,
    selectedDungeon = nil,
    selectedBoss = nil,
    mapPageIdx = 1,
    leftOffset = 0,
    rightOffset = 0,
    lootByID = nil,
    portraitsByNpc = nil,
    lastQuery = "",
    lastLoadStatus = "LOADED",
    overviewMetaCard = nil,
    overviewMetaLabels = {},
    questFilterBar = nil,
    mapPanel = nil,
    mapTex = nil,
    mapTitleLbl = nil,
    mapNoteLbl = nil,
    mapPrevBtn = nil,
    mapNextBtn = nil,
    mapPinButtons = {},
    quickLootBtn = nil,
    quickLootPopup = nil,
    quickLootRows = {},
    quickLootPinned = false,
    quickLootHideKilled = false,
    quickLootWing = "all",
    quickLootWingManual = false,
    quickLootExpandedNpcID = nil,
    quickLootDropFilter = nil,
    quickLootWingBtns = {},
    quickLootFilterBtns = {},
    quickLootUnkilledBtn = nil,
    quickLootPinBtn = nil,
    quickLootResetBtn = nil,
    quickLootSubLbl = nil,
    quickLootVM = nil,
    bossFilterBar = nil,
    bossDropFilter = "all",
    activeBossByNpcID = {},
    bisSetCache = nil,
    bisSetEpoch = -1,
    rollPreviewCard = nil,
    rollPreviewTitle = nil,
    rollPreviewSub = nil,
    emptyState = nil,
    activeRun = nil,
    runHistory = {},
    _runSeq = 0,
    _lastResetSnapshot = nil,
    _unitDeathScanAt = {},
}
ns.Features.DungeonBrowserPage = DungeonBrowserPage

local QUICK_LOOT_VISIBLE_ROWS = 9
local RUN_SUSPEND_TTL_SEC = 1800
local UNIT_DEATH_THROTTLE_SEC = 0.25

local function CloneRunSnapshot(run)
    if type(run) ~= "table" then return nil end
    local copy = {
        runId = run.runId,
        name = run.name,
        instanceID = run.instanceID,
        dungeonKey = run.dungeonKey,
        instType = run.instType,
        startedAt = run.startedAt,
        updatedAt = run.updatedAt,
        suspendedAt = run.suspendedAt,
        endedAt = run.endedAt,
        elapsed = run.elapsed,
        startMoney = run.startMoney,
        goldDelta = run.goldDelta,
        startXp = run.startXp,
        xpGained = run.xpGained,
        xpPerHour = run.xpPerHour,
        bossesKilled = {},
        bossKillTimes = {},
        killedByNpcID = {},
        killedByName = {},
        manualOverride = {},
    }
    for i, v in ipairs(run.bossesKilled or {}) do
        copy.bossesKilled[i] = v
    end
    for i, v in ipairs(run.bossKillTimes or {}) do
        copy.bossKillTimes[i] = v
    end
    for k, v in pairs(run.killedByNpcID or {}) do
        if type(v) == "table" then
            copy.killedByNpcID[k] = { source = v.source, at = v.at }
        else
            copy.killedByNpcID[k] = v
        end
    end
    for k, v in pairs(run.killedByName or {}) do
        if type(v) == "table" then
            copy.killedByName[k] = { source = v.source, at = v.at }
        else
            copy.killedByName[k] = v
        end
    end
    for k, v in pairs(run.manualOverride or {}) do
        copy.manualOverride[k] = v
    end
    return copy
end

local function QualityColor(q)
    return (type(q) == "number" and T.QUALITY[q]) or T.TEXT.PRIMARY
end

local function CompactKey(s)
    if type(s) ~= "string" or s == "" then return "" end
    local c = string.gsub(s, "%s+", "")
    c = string.gsub(c, "[%p]", "")
    return string.lower(c)
end

local function SetPopupSpecialFrame(name, enable)
    if type(_G.UISpecialFrames) ~= "table" then return end
    local idx = nil
    for i = 1, #_G.UISpecialFrames do
        if _G.UISpecialFrames[i] == name then
            idx = i
            break
        end
    end
    if enable and not idx then
        _G.UISpecialFrames[#_G.UISpecialFrames + 1] = name
    elseif (not enable) and idx then
        table.remove(_G.UISpecialFrames, idx)
    end
end

local function LevelDifficultyColor(levelsStr, isRaid, playerLv)
    if isRaid then return T.SEMANTIC.WARN end
    if type(playerLv) ~= "number" or playerLv < 1 or type(levelsStr) ~= "string" then
        return T.SEMANTIC.INFO
    end
    local lo, hi = string.match(levelsStr, "(%d+)%D+(%d+)")
    local minL = tonumber(lo) or tonumber(string.match(levelsStr, "(%d+)"))
    local maxL = tonumber(hi) or minL
    if not minL then return T.SEMANTIC.INFO end
    if playerLv + 4 < minL then return T.SEMANTIC.DANGER end
    if playerLv <= maxL + 2 then return T.TEXT.GOLD end
    return T.SEMANTIC.SUCCESS
end

function DungeonBrowserPage:GetBiSItemSet()
    local curEpoch = (ns.Api.DataHub and type(ns.Api.DataHub.GetEpoch) == "function" and ns.Api.DataHub:GetEpoch()) or 0
    local bisPack = _G.ForeverSuiteData and _G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.bis
    local bisLen = (type(bisPack) == "table" and type(bisPack.entries) == "table") and #bisPack.entries or 0
    if self.bisSetCache and self.bisSetEpoch == curEpoch and self._bisSetLen == bisLen then
        return self.bisSetCache
    end
    local set = {}
    if bisLen > 0 then
        for _, b in ipairs(bisPack.entries) do
            if type(b.itemID) == "number" and b.itemID > 0 then
                set[b.itemID] = true
            end
        end
    end
    self.bisSetCache = set
    self.bisSetEpoch = curEpoch
    self._bisSetLen = bisLen
    return set
end

function DungeonBrowserPage:EnsureDataLoaded()
    local ok, st = ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_Dungeon")
    if not ns.Api.SafeAPI.InCombat() then
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data")
        ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Data_BiS")
    end
    self.lastLoadStatus = st or (ok and "LOADED" or "LOAD_FAILED")
    local packs = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
    if ok and type(packs) == "table" then
        if (not self.lootByID) and type(packs.dungeon_loot) == "table" and type(packs.dungeon_loot.entries) == "table" then
            self.lootByID = ns.Domain.DungeonBrowserModel.IndexLootByItemID(packs.dungeon_loot.entries)
        end
        if (not self.portraitsByNpc) and type(packs.dungeon_portraits) == "table" and type(packs.dungeon_portraits.entries) == "table" then
            self.portraitsByNpc = ns.Domain.DungeonBrowserModel.IndexPortraitsByNpcID(packs.dungeon_portraits.entries)
        end
    end
    return ok, st
end

function DungeonBrowserPage:GetMergedDungeonData()
    local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}
    local model = ns.Domain and ns.Domain.DungeonBrowserModel
    local baseD = (packs.dungeons and packs.dungeons.entries) or nil
    local t1D = (packs.raid_t1_dungeons and packs.raid_t1_dungeons.entries) or nil
    local baseB = (packs.dungeon_bosses and packs.dungeon_bosses.entries) or nil
    local t1B = (packs.raid_t1_bosses and packs.raid_t1_bosses.entries) or nil
    local baseE = (packs.dungeon_entrances and packs.dungeon_entrances.entries) or nil
    local t1E = (packs.raid_t1_entrances and packs.raid_t1_entrances.entries) or nil
    local ov = (packs.raid_t1_overrides and packs.raid_t1_overrides.entries) or nil
    local c = self._mergedDungeonCache
    if c
        and c.baseD == baseD and c.t1D == t1D
        and c.baseB == baseB and c.t1B == t1B
        and c.baseE == baseE and c.t1E == t1E
        and c.ov == ov
        and c.lenD == (baseD and #baseD or 0) and c.lenT1D == (t1D and #t1D or 0)
        and c.lenB == (baseB and #baseB or 0) and c.lenT1B == (t1B and #t1B or 0)
        and c.lenOv == (ov and #ov or 0)
    then
        return c.dungeons, c.bosses, c.entrances
    end
    local dList, bList, eList
    if model and type(model.MergeDungeons) == "function" then
        dList = model.MergeDungeons(baseD or {}, t1D or {}, ov or {})
        bList = model.MergeBosses(baseB or {}, t1B or {}, ov or {})
        eList = model.MergeEntrances(baseE or {}, t1E or {}, ov or {})
    else
        dList, bList, eList = baseD or {}, baseB or {}, baseE or {}
    end
    self._mergedDungeonCache = {
        baseD = baseD, t1D = t1D,
        baseB = baseB, t1B = t1B,
        baseE = baseE, t1E = t1E,
        ov = ov,
        lenD = baseD and #baseD or 0, lenT1D = t1D and #t1D or 0,
        lenB = baseB and #baseB or 0, lenT1B = t1B and #t1B or 0,
        lenOv = ov and #ov or 0,
        dungeons = dList,
        bosses = bList,
        entrances = eList,
    }
    return dList, bList, eList
end

function DungeonBrowserPage:CollectActiveQuestTexts()
    local texts = {}
    local activeQuests = ns.Api.SafeAPI.CollectQuestLog()
    for _, q in ipairs(activeQuests or {}) do
        if type(q) == "table" then
            if type(q.title) == "string" and q.title ~= "" then
                texts[#texts + 1] = q.title
            end
            if type(q.objectives) == "table" then
                for _, o in ipairs(q.objectives) do
                    if type(o) == "table" and type(o.text) == "string" and o.text ~= "" then
                        texts[#texts + 1] = o.text
                    end
                end
            end
        end
    end
    return texts
end

function DungeonBrowserPage:BuildLiveItemMetaForBosses(bosses)
    local metaMap = {}
    if not (ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetItemEquipMetaSafe) == "function") then
        return metaMap
    end
    local lootMap = self.lootByID or {}
    for _, b in ipairs(bosses or {}) do
        if type(b) == "table" and type(b.itemsCsv) == "string" and b.itemsCsv ~= "" then
            local ids = ns.Domain.DungeonBrowserModel.ParseIdCsv(b.itemsCsv)
            for _, iid in ipairs(ids) do
                if metaMap[iid] == nil then
                    local it = lootMap[iid]
                    -- Only query instant DBC meta when static itemType is absent or needs subclass resolution
                    if (not it) or (type(it.itemType) ~= "string" or it.itemType == "") then
                        local m = ns.Api.GameAdapters.GetItemEquipMetaSafe(iid)
                        metaMap[iid] = m or false
                    else
                        metaMap[iid] = false
                    end
                end
            end
        end
    end
    return metaMap
end

function DungeonBrowserPage:ResolveCurrentChecklistDungeon()
    local dungeons = self:GetMergedDungeonData()
    if self.activeRun then
        local resolved = ns.Domain.DungeonChecklistModel.ResolveActiveDungeon(dungeons, {
            instanceID = self.activeRun.instanceID,
            name = self.activeRun.name,
        })
        if resolved then
            return resolved
        end
    end
    return self.selectedDungeon or dungeons[1]
end

function DungeonBrowserPage:SyncActiveBossLookup()
    local map = {}
    if self.activeRun then
        local _, allBosses = self:GetMergedDungeonData()
        local d = self:ResolveCurrentChecklistDungeon()
        if d then
            self.activeRun.dungeonKey = d.id
            local bosses = ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, d)
            for _, b in ipairs(bosses) do
                if type(b.npcID) == "number" and b.npcID > 0 then
                    map[b.npcID] = b
                end
            end
        end
    end
    self.activeBossByNpcID = map
end

function DungeonBrowserPage:PersistActiveRun()
    if ns.Api.ProfileStore and type(ns.Api.ProfileStore.SetActiveDungeonRun) == "function" then
        ns.Api.ProfileStore:SetActiveDungeonRun(CloneRunSnapshot(self.activeRun))
    end
end

function DungeonBrowserPage:IsBossKilledInActiveRun(npcID, bossName)
    if not self.activeRun then return false end
    local model = ns.Domain.DungeonChecklistModel
    if not model then return false end
    return model.IsBossKilled({ npcID = npcID, title = bossName }, self.activeRun)
end

local function ShowChecklistRowHover(btn)
    if not (_G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function") then return end
    if btn and type(btn._item) == "table" then
        local it = btn._item
        pcall(function()
            _G.GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
            _G.GameTooltip:ClearLines()
            if type(it.itemID) == "number" and it.itemID > 0 and type(_G.GameTooltip.SetHyperlink) == "function" then
                pcall(_G.GameTooltip.SetHyperlink, _G.GameTooltip, "item:" .. tostring(it.itemID))
            end
            local col = QualityColor(it.quality)
            _G.GameTooltip:AddLine(ns.Api.GameAdapters.ResolveItemDisplayName(it.itemID, it.title), col[1], col[2], col[3])
            if type(it.itemLevel) == "number" and it.itemLevel > 0 then
                _G.GameTooltip:AddLine("아이템 레벨: " .. tostring(it.itemLevel), T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
            end
            if type(it.slot) == "string" and it.slot ~= "" then
                _G.GameTooltip:AddLine("부위: " .. it.slot .. ((type(it.itemType) == "string" and it.itemType ~= "") and (" (" .. it.itemType .. ")") or ""), T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3])
            end
            _G.GameTooltip:AddLine("Shift+좌클릭: 채팅 링크 삽입", T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3])
            _G.GameTooltip:Show()
        end)
    elseif btn and type(btn._bossEntry) == "table" then
        local be = btn._bossEntry
        pcall(function()
            _G.GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
            _G.GameTooltip:ClearLines()
            local statusStr = be.killed and "[처치 완료 V]" or "[미처치]"
            _G.GameTooltip:AddLine(tostring(be.boss.title or "보스") .. " " .. statusStr, T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
            if be.cls and be.cls.cleanTip ~= "" then
                _G.GameTooltip:AddLine(be.cls.cleanTip, T.TEXT.PRIMARY[1], T.TEXT.PRIMARY[2], T.TEXT.PRIMARY[3], true)
            end
            _G.GameTooltip:AddLine("좌클릭: 드랍 펼치기/접기 · 우클릭: 처치 수동 체크 토글", T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3])
            _G.GameTooltip:Show()
        end)
    end
end

local function HideChecklistHover()
    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
        pcall(_G.GameTooltip.Hide, _G.GameTooltip)
    end
end

function DungeonBrowserPage:SetQuickLootCombatClickThrough(clickThrough)
    local pop = self.quickLootPopup
    if not pop then return end
    local allow = not (clickThrough == true)
    if type(pop.EnableMouse) == "function" then
        pcall(pop.EnableMouse, pop, allow)
    end
    if type(pop.EnableMouseWheel) == "function" then
        pcall(pop.EnableMouseWheel, pop, allow)
    end
    local function SetBtnMouse(f)
        if f and type(f.EnableMouse) == "function" then
            pcall(f.EnableMouse, f, allow)
        end
    end
    SetBtnMouse(self.quickLootCloseBtn)
    SetBtnMouse(self.quickLootResetBtn)
    SetBtnMouse(self.quickLootPinBtn)
    SetBtnMouse(self.quickLootUnkilledBtn)
    SetBtnMouse(self.quickLootScrollBar)
    for _, wb in ipairs(self.quickLootWingBtns or {}) do SetBtnMouse(wb) end
    for _, fb in ipairs(self.quickLootFilterBtns or {}) do SetBtnMouse(fb) end
    for _, row in ipairs(self.quickLootRows or {}) do SetBtnMouse(row) end
    self.quickLootClickThrough = (clickThrough == true)
end

function DungeonBrowserPage:ApplyQuickLootPinStyle(inCombat)
    local pop = self.quickLootPopup
    if not pop then return end
    local pinned = self.quickLootPinned == true
    if type(pop.SetFrameStrata) == "function" then
        pop:SetFrameStrata(pinned and T.ELEVATION.L0_HUD or T.ELEVATION.L3_OVERLAY)
    end
    if not ns.Api.SafeAPI.InCombat() then
        SetPopupSpecialFrame("ForeverSuiteQuickLootPopup", not pinned)
    elseif ns.Secure and ns.Secure.CombatQueue then
        local wantSpecial = not pinned
        ns.Secure.CombatQueue:RunOrDefer("dungeon:specialFrame", function()
            SetPopupSpecialFrame("ForeverSuiteQuickLootPopup", wantSpecial)
        end)
    end
    if self.quickLootPinBtn and type(self.quickLootPinBtn.SetActive) == "function" then
        self.quickLootPinBtn:SetActive(pinned)
    end
    local combatNow = (inCombat == nil) and ns.Api.SafeAPI.InCombat() or (inCombat == true)
    if type(pop.SetAlpha) == "function" then
        if pinned and combatNow and ns.Api.ProfileStore:Get("quest", "combatFade") ~= false then
            pop:SetAlpha(0.48)
        else
            pop:SetAlpha(1.0)
        end
    end
    -- Prevent pinned translucent checklist popup from swallowing combat mouse clicks & camera wheel!
    self:SetQuickLootCombatClickThrough(pinned and combatNow)
end

function DungeonBrowserPage:SetQuickLootPinned(flag)
    self.quickLootPinned = (flag == true)
    if ns.Api.ProfileStore then
        ns.Api.ProfileStore:SetState("dungeonChecklistPinned", self.quickLootPinned)
    end
    self:ApplyQuickLootPinStyle()
end

function DungeonBrowserPage:OnCombatChanged(inCombat)
    local pop = self.quickLootPopup
    if not pop then return end
    if inCombat then
        if self.quickLootPinned then
            self:ApplyQuickLootPinStyle(true)
        else
            pop:Hide()
        end
    else
        self:ApplyQuickLootPinStyle(false)
    end
end

function DungeonBrowserPage:EnsureQuickLootHud()
    if self.quickLootBtn then return self.quickLootBtn end
    self.quickLootPinned = (ns.Api.ProfileStore and ns.Api.ProfileStore:GetState("dungeonChecklistPinned") == true) or false
    self.quickLootDropFilter = (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "dungeonLootFilterMode")) or "class"

    local btn = W.Button(_G.UIParent, "★ 던전 보스 체크", 168, 24, function(_, mouseBtn)
        if mouseBtn == "RightButton" then
            DungeonBrowserPage:SetQuickLootPinned(not DungeonBrowserPage.quickLootPinned)
            ns.Api.SafeAPI.Print(DungeonBrowserPage.quickLootPinned and "던전 체크리스트 HUD [고정] 활성화 (전투 중 반투명 유지)" or "던전 체크리스트 HUD [고정] 해제")
        else
            DungeonBrowserPage:ToggleQuickLootPopup()
        end
    end, true)
    if type(btn.RegisterForClicks) == "function" then
        btn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    end
    btn:Hide()
    self.quickLootBtn = btn
    ns.UI.HudLayout:Register("dungeonQuickLoot", btn, {
        point = "TOPRIGHT",
        relPoint = "TOPRIGHT",
        x = -206,
        y = -216,
    }, "던전 미처치 보스 & 드랍 체크리스트 HUD")
    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("dungeonQuickLoot", btn, { requireShift = true })
    end

    local pop = W.Card(_G.UIParent, 356, 396, "ForeverSuiteQuickLootPopup", T.ELEVATION.L3_OVERLAY)
    pop:SetPoint("TOPRIGHT", btn, "BOTTOMRIGHT", 0, -4)
    W.MakeDraggable(pop, "quickLootPopup", nil)
    W.SetBorderColor(pop, T.BORDER.GOLD)
    if type(pop.EnableMouseWheel) == "function" then
        pop:EnableMouseWheel(true)
        pop:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            DungeonBrowserPage.quickLootOffset = (DungeonBrowserPage.quickLootOffset or 0) + (delta > 0 and -2 or 2)
            DungeonBrowserPage:RenderQuickLootRows()
        end)
    end

    local pHdr = W.Label(pop, "★ 던전 보스 체크리스트", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    pHdr:SetPoint("TOPLEFT", pop, "TOPLEFT", 10, -8)
    pHdr:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -116, -8)
    pop._hdr = pHdr

    local pClose = W.MiniButton(pop, "×", 20, 18, function() pop:Hide() end, "닫기")
    pClose:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -6, -6)
    self.quickLootCloseBtn = pClose

    local pReset = W.MiniButton(pop, "초기화", 42, 18, function()
        DungeonBrowserPage:ResetActiveRunChecklist()
    end, "이번 던전 처치 체크 초기화")
    pReset:SetPoint("RIGHT", pClose, "LEFT", -4, 0)
    self.quickLootResetBtn = pReset

    local pPin = W.MiniButton(pop, "고정", 34, 18, function()
        DungeonBrowserPage:SetQuickLootPinned(not DungeonBrowserPage.quickLootPinned)
    end, "고정 시 전투 중에도 반투명으로 유지 (ESC 비닫힘)")
    pPin:SetPoint("RIGHT", pReset, "LEFT", -4, 0)
    self.quickLootPinBtn = pPin

    local subLbl = W.Label(pop, "미처치 보스 · 내 직업 맞춤 드랍", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    subLbl:SetPoint("TOPLEFT", pop, "TOPLEFT", 10, -27)
    subLbl:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -10, -27)
    self.quickLootSubLbl = subLbl

    -- Row A: Multi-wing pills (up to 5 pooled MiniButtons; hidden for single-wing dungeons)
    self.quickLootWingBtns = {}
    for wIdx = 1, 5 do
        local wb = W.MiniButton(pop, "", 48, 18, function(b)
            if b._wingKey then
                DungeonBrowserPage.quickLootWing = b._wingKey
                DungeonBrowserPage.quickLootWingManual = (b._wingKey ~= "all")
                DungeonBrowserPage.quickLootOffset = 0
                DungeonBrowserPage:RefreshQuickLootHud(true)
            end
        end)
        wb:Hide()
        self.quickLootWingBtns[wIdx] = wb
    end

    -- Row B: Drop filter pills + Unkilled-only toggle
    local filterSpecs = {
        { value = "class",   label = "내 직업",  width = 54 },
        { value = "upgrade", label = "업글·BiS", width = 62 },
        { value = "all",     label = "전체",     width = 44 },
    }
    self.quickLootFilterBtns = {}
    for idx, spec in ipairs(filterSpecs) do
        local fb = W.MiniButton(pop, spec.label, spec.width, 18, function()
            DungeonBrowserPage.quickLootDropFilter = spec.value
            if ns.Api.ProfileStore and ns.Api.ProfileStore:CanWrite() then
                ns.Api.ProfileStore:Set("ui", "dungeonLootFilterMode", spec.value)
            end
            DungeonBrowserPage.quickLootOffset = 0
            DungeonBrowserPage:RefreshQuickLootHud(true)
        end)
        fb._filterValue = spec.value
        self.quickLootFilterBtns[idx] = fb
    end

    local unkBtn = W.MiniButton(pop, "미처치만", 60, 18, function()
        DungeonBrowserPage.quickLootHideKilled = not DungeonBrowserPage.quickLootHideKilled
        DungeonBrowserPage.quickLootOffset = 0
        DungeonBrowserPage:RefreshQuickLootHud(true)
    end, "아직 안 잡은 보스만 모아 보기")
    self.quickLootUnkilledBtn = unkBtn

    self.quickLootRows = {}
    self.quickLootItems = {}
    self.quickLootOffset = 0
    for i = 1, QUICK_LOOT_VISIBLE_ROWS do
        local r = W.IconRow(pop, 30, function(rowBtn, mouseBtn)
            if rowBtn._bossEntry then
                if mouseBtn == "RightButton" then
                    DungeonBrowserPage:ToggleBossManualKilled(rowBtn._bossEntry.boss)
                else
                    local bKey = rowBtn._bossEntry.bossKey
                    local nid = rowBtn._bossEntry.npcID
                    if bKey ~= nil then
                        if DungeonBrowserPage.quickLootExpandedBossKey == bKey then
                            DungeonBrowserPage.quickLootExpandedBossKey = nil
                        else
                            DungeonBrowserPage.quickLootExpandedBossKey = bKey
                        end
                        DungeonBrowserPage.quickLootExpandedNpcID = (type(nid) == "number" and nid > 0 and DungeonBrowserPage.quickLootExpandedBossKey) and nid or nil
                    elseif type(nid) == "number" and nid > 0 then
                        if DungeonBrowserPage.quickLootExpandedNpcID == nid then
                            DungeonBrowserPage.quickLootExpandedNpcID = nil
                        else
                            DungeonBrowserPage.quickLootExpandedNpcID = nid
                        end
                    end
                    DungeonBrowserPage:RefreshQuickLootHud(true)
                end
            elseif rowBtn._item and type(rowBtn._item.itemID) == "number" and ns.Api.GameAdapters.IsShiftDown() then
                ns.Api.GameAdapters.InsertItemChatLink(rowBtn._item.itemID, rowBtn._item.title)
            end
        end)
        r:SetTooltipHandler(ShowChecklistRowHover, HideChecklistHover)
        r:SetPoint("TOPLEFT", pop, "TOPLEFT", 6, -(70 + (i - 1) * 32))
        r:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -16, -(70 + (i - 1) * 32))
        r:Hide()
        self.quickLootRows[i] = r
    end
    local qsb = W.ScrollBar(pop, 304, function(newOff)
        DungeonBrowserPage.quickLootOffset = newOff
        DungeonBrowserPage:RenderQuickLootRows()
    end)
    qsb:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -3, -70)
    qsb:SetPoint("BOTTOMRIGHT", pop, "BOTTOMRIGHT", -3, 12)
    self.quickLootScrollBar = qsb
    pop:Hide()
    self.quickLootPopup = pop
    self:ApplyQuickLootPinStyle()
    return btn
end

function DungeonBrowserPage:BuildCurrentChecklistViewModel(overrideDungeon, overrideDropFilter, overrideHideKilled, overrideExpandedNpcID, overrideExpandedBossKey)
    local _, allBosses = self:GetMergedDungeonData()
    local targetDungeon = overrideDungeon or self:ResolveCurrentChecklistDungeon()
    local bosses = targetDungeon and ns.Domain.DungeonBrowserModel.GetBossesForDungeon(
        allBosses, targetDungeon
    ) or {}
    local gearSnap = ns.Api.GameAdapters.GetEquippedGearSnapshot()
    local liveMeta = self:BuildLiveItemMetaForBosses(bosses)
    local dropFilter = overrideDropFilter
        or self.quickLootDropFilter
        or (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "dungeonLootFilterMode"))
        or "class"

    return ns.Domain.DungeonChecklistModel.BuildChecklistViewModel(
        targetDungeon,
        bosses,
        self.lootByID,
        self.activeRun,
        {
            wingKey = (overrideDungeon == nil) and self.quickLootWing or "all",
            dropFilter = dropFilter,
            hideKilled = overrideHideKilled == true,
            unkilledFirst = (overrideDungeon == nil),
            selectedBossNpcID = overrideExpandedNpcID,
            selectedBossKey = overrideExpandedBossKey,
            playerClass = ns.Api.GameAdapters.GetPlayerClass(),
            equippedIlvlBySlot = gearSnap.ilvlBySlot,
            slotOccupied = gearSnap.slotOccupied,
            physicalSlots = gearSnap.physicalSlots,
            equippedReadable = gearSnap.readable,
            bisSet = self:GetBiSItemSet(),
            liveMetaByItemID = liveMeta,
            activeQuestTexts = self:CollectActiveQuestTexts(),
        }
    )
end

function DungeonBrowserPage:RefreshQuickLootHud(forceRenderPopup)
    local btn = self.quickLootBtn
    local pop = self.quickLootPopup
    if not btn and not forceRenderPopup then return false end
    -- Skip heavy ViewModel rebuilds on field UNIT_INVENTORY_CHANGED when no active run & HUD is hidden
    if (not forceRenderPopup) and (not self.activeRun) then
        local btnShown = btn and type(btn.IsShown) == "function" and btn:IsShown()
        local popShown = pop and type(pop.IsShown) == "function" and pop:IsShown()
        if (not btnShown) and (not popShown) then
            return false
        end
    end
    if not btn then btn = self:EnsureQuickLootHud(); pop = self.quickLootPopup end

    local vm = self:BuildCurrentChecklistViewModel(
        nil,
        self.quickLootDropFilter,
        self.quickLootHideKilled,
        self.quickLootExpandedNpcID,
        self.quickLootExpandedBossKey
    )
    self.quickLootVM = vm

    if btn and btn._label and type(btn._label.SetText) == "function" then
        btn._label:SetText(vm.pillSummaryText)
        local tc = vm.isAllRequiredCleared and T.SEMANTIC.SUCCESS or T.TEXT.GOLD
        if type(btn._label.SetTextColor) == "function" then
            btn._label:SetTextColor(tc[1], tc[2], tc[3], 1)
        end
    end

    if not pop or (not forceRenderPopup and not pop:IsShown()) then
        return true
    end

    local dTitle = (vm.dungeon and vm.dungeon.title) or (self.activeRun and self.activeRun.name) or "던전"
    pop._hdr:SetText("★ " .. tostring(dTitle) .. " 체크리스트")
    if self.quickLootSubLbl then
        self.quickLootSubLbl:SetText(vm.headerSummaryText)
        local sc = vm.isAllRequiredCleared and T.SEMANTIC.SUCCESS or T.TEXT.SECONDARY
        self.quickLootSubLbl:SetTextColor(sc[1], sc[2], sc[3], 1)
    end

    -- Layout wing row (when multi-wing dungeon) + filter row dynamically
    local hasWings = type(vm.wings) == "table" and #vm.wings > 1
    local curX = 8
    for i = 1, 5 do
        local wb = self.quickLootWingBtns[i]
        local wSpec = hasWings and vm.wings[i] or nil
        if wb and wSpec then
            wb._wingKey = wSpec.key
            if wb._label then wb._label:SetText(wSpec.label) end
            wb:SetWidth(wSpec.width or 48)
            wb:ClearAllPoints()
            wb:SetPoint("TOPLEFT", pop, "TOPLEFT", curX, -46)
            wb:SetActive(vm.activeWingKey == wSpec.key)
            wb:Show()
            curX = curX + (wSpec.width or 48) + 4
        elseif wb then
            wb._wingKey = nil
            wb:Hide()
        end
    end

    local filterY = hasWings and -68 or -46
    local listStartY = hasWings and 92 or 70
    local fx = 8
    local activeFilter = self.quickLootDropFilter
        or (ns.Api.ProfileStore and ns.Api.ProfileStore:Get("ui", "dungeonLootFilterMode"))
        or "class"
    for _, fb in ipairs(self.quickLootFilterBtns) do
        fb:ClearAllPoints()
        fb:SetPoint("TOPLEFT", pop, "TOPLEFT", fx, filterY)
        fb:SetActive(fb._filterValue == activeFilter)
        fb:Show()
        fx = fx + (fb:GetWidth() or 54) + 4
    end
    if self.quickLootUnkilledBtn then
        self.quickLootUnkilledBtn:ClearAllPoints()
        self.quickLootUnkilledBtn:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -8, filterY)
        self.quickLootUnkilledBtn:SetActive(self.quickLootHideKilled == true)
        self.quickLootUnkilledBtn:Show()
    end

    self.quickLootListStartY = listStartY
    self.quickLootVisibleCount = hasWings and (QUICK_LOOT_VISIBLE_ROWS - 1) or QUICK_LOOT_VISIBLE_ROWS
    if self.quickLootScrollBar then
        self.quickLootScrollBar:ClearAllPoints()
        self.quickLootScrollBar:SetPoint("TOPRIGHT", pop, "TOPRIGHT", -3, -listStartY)
        self.quickLootScrollBar:SetPoint("BOTTOMRIGHT", pop, "BOTTOMRIGHT", -3, 10)
    end

    self.quickLootItems = vm.rows
    self:RenderQuickLootRows()
    return true
end

function DungeonBrowserPage:ToggleQuickLootPopup()
    self:EnsureQuickLootHud()
    local pop = self.quickLootPopup
    if not pop then return false end
    if pop:IsShown() then
        pop:Hide()
        return false
    end
    if not ns.Api.SafeAPI.InCombat() then
        self:EnsureDataLoaded()
    end
    self:SyncActiveBossLookup()
    self:RefreshQuickLootHud(true)
    self:ApplyQuickLootPinStyle()
    pop:Show()
    return true
end

function DungeonBrowserPage:RenderQuickLootRows()
    local list = self.quickLootItems or {}
    local visCount = self.quickLootVisibleCount or QUICK_LOOT_VISIBLE_ROWS
    local startY = self.quickLootListStartY or 70
    local maxOff = (#list > visCount) and (#list - visCount) or 0
    local off = self.quickLootOffset or 0
    if off < 0 then off = 0 elseif off > maxOff then off = maxOff end
    self.quickLootOffset = off

    for i = 1, QUICK_LOOT_VISIBLE_ROWS do
        local r = self.quickLootRows[i]
        local entry = (i <= visCount) and list[off + i] or nil
        if entry then
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", self.quickLootPopup, "TOPLEFT", 6, -(startY + (i - 1) * 32))
            r:SetPoint("TOPRIGHT", self.quickLootPopup, "TOPRIGHT", -16, -(startY + (i - 1) * 32))
            if entry.kind == "boss" then
                local be = entry.entry
                local mark = be.killed and "[V] " or "[ ] "
                local arrow = entry.expanded and "▼ " or "▶ "
                local badgeBit = (be.cls.badge ~= "") and (" " .. be.cls.badge) or ""
                local questBit = be.hasQuest and " [퀘]" or ""
                local rightTxt
                local rightCol
                if be.killed then
                    rightTxt = "처치 완료"
                    rightCol = T.SEMANTIC.SUCCESS
                elseif be.bisCount > 0 then
                    rightTxt = "★BiS " .. tostring(be.bisCount) .. " · " .. tostring(be.usableCount) .. "종"
                    rightCol = T.TEXT.GOLD
                elseif be.upgradeCount > 0 then
                    rightTxt = "업글 " .. tostring(be.upgradeCount) .. "▲ · " .. tostring(be.usableCount) .. "종"
                    rightCol = T.SEMANTIC.SUCCESS
                elseif be.usableCount > 0 then
                    rightTxt = "내 직업 " .. tostring(be.usableCount) .. "종"
                    rightCol = T.TEXT.PRIMARY
                elseif be.totalDrops > 0 then
                    rightTxt = "전체 " .. tostring(be.totalDrops) .. "종"
                    rightCol = T.TEXT.MUTED
                else
                    rightTxt = (be.cls.badge ~= "") and be.cls.badge or "드랍 없음"
                    rightCol = T.TEXT.MUTED
                end
                local bossIcon = (T.ICON and T.ICON.CUSTOM and T.ICON.CUSTOM.boss) or T.ICON.FALLBACK
                r:SetData({
                    icon = bossIcon,
                    fallbackGlyph = be.killed and "V" or "★",
                    borderCol = be.killed and T.SEMANTIC.SUCCESS or (entry.expanded and T.BORDER.GOLD or T.BORDER.SUBTLE),
                    title = arrow .. mark .. tostring(be.boss.title or "") .. badgeBit .. questBit,
                    subtitle = (be.cls.cleanTip ~= "") and be.cls.cleanTip or nil,
                    titleCol = be.killed and T.TEXT.MUTED or (entry.expanded and T.TEXT.GOLD or T.TEXT.PRIMARY),
                    rightText = rightTxt,
                    rightCol = rightCol,
                    selected = entry.expanded,
                    sepCol = T.BORDER.SUBTLE,
                })
                r._bossEntry = be
                r._item = nil
                r:Show()
            elseif entry.kind == "drop" then
                local ev = entry.eval
                local it = ev.item
                local qCol = it.placeholder and T.TEXT.MUTED or QualityColor(it.quality)
                local rightParts = {}
                if ev.ilvl then rightParts[#rightParts + 1] = "iLvl " .. tostring(ev.ilvl) end
                if ev.badge ~= "" then rightParts[#rightParts + 1] = ev.badge end
                local rCol = (ev.tone == "GOLD") and T.TEXT.GOLD or ((ev.tone == "SUCCESS") and T.SEMANTIC.SUCCESS or T.TEXT.SECONDARY)
                local subParts = {}
                if type(it.slot) == "string" and it.slot ~= "" then subParts[#subParts + 1] = it.slot end
                if type(it.itemType) == "string" and it.itemType ~= "" then subParts[#subParts + 1] = it.itemType end
                if not ev.usable then subParts[#subParts + 1] = "타 직업" end
                r:SetData({
                    icon = ns.Api.GameAdapters.GetItemIconSafe(it.itemID, it.icon),
                    borderCol = qCol,
                    title = "  " .. ns.Api.GameAdapters.ResolveItemDisplayName(it.itemID, it.title),
                    subtitle = (#subParts > 0) and ("  " .. table.concat(subParts, " · ")) or nil,
                    titleCol = qCol,
                    rightText = table.concat(rightParts, " "),
                    rightCol = rCol,
                    bgCol = { 0.08, 0.08, 0.10, 0.35 },
                })
                r._bossEntry = nil
                r._item = it
                r:Show()
            else
                r:SetData({
                    showIcon = false,
                    title = "  " .. tostring(entry.text or ""),
                    titleCol = T.TEXT.MUTED,
                    rightText = "",
                })
                r._bossEntry = nil
                r._item = nil
                r:Show()
            end
        else
            r._bossEntry = nil
            r._item = nil
            r:Hide()
        end
    end
    if self.quickLootScrollBar then
        self.quickLootScrollBar:SetMetrics(off, visCount, #list)
    end
end

-- B7: Non-tainting Loot Roll Preview (START_LOOT_ROLL)
function DungeonBrowserPage:OnStartLootRoll(rollID)
    if ns.Api.ProfileStore:Get("ui", "showRollPreview") == false then return false end
    local info = ns.Api.GameAdapters.GetLootRollItemSafe(rollID)
    if not info then return false end
    local equipped = ns.Api.GameAdapters.GetEquippedItemLevelMap()
    local bisSet = self:GetBiSItemSet()
    local eqSlot = ns.Domain.BiSBrowserModel and ns.Domain.BiSBrowserModel.ResolveEquipSlot({ slot = info.equipLoc }) or nil
    local eval = ns.Domain.DungeonBrowserModel.EvaluateRollItem(info.itemID, info.itemLevel, eqSlot, equipped, bisSet)
    if not eval then return false end
    local body = tostring(info.name) .. (info.itemLevel and (" (iLvl " .. tostring(info.itemLevel) .. ")") or "") .. " - " .. tostring(eval.verdict)
    W.Toast("주사위 미리보기", body, (eval.tone == "GOLD" or eval.tone == "SUCCESS") and "SUCCESS" or "INFO", 5.0)
    return true, eval
end

function DungeonBrowserPage:SyncSavedLockoutKills()
    if not self.activeRun then return 0 end
    local savedKills = ns.Api.GameAdapters.GetSavedInstanceBossKills(self.activeRun.instanceID, self.activeRun.name)
    local added = 0
    for _, bName in ipairs(savedKills or {}) do
        if self:RecordBossKillCandidate({ name = bName, source = "lockout" }) then
            added = added + 1
        end
    end
    return added
end

function DungeonBrowserPage:OnInstanceChanged()
    local inInst, instType, instName, instanceID, subZone = ns.Api.GameAdapters.GetInstanceContext()
    local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
    local nowEpoch = ns.Api.GameAdapters.GetEpochTimestamp and ns.Api.GameAdapters.GetEpochTimestamp() or now
    local money = ns.Api.SafeAPI.GetPlayerMoney() or 0
    local xpSnap = ns.Api.GameAdapters.GetPlayerXPSnapshot()
    local curXp = xpSnap and xpSnap.xp or 0

    local function SameRun(r)
        if type(r) ~= "table" then return false end
        if type(instanceID) == "number" and instanceID > 0 and type(r.instanceID) == "number" and r.instanceID > 0 then
            return r.instanceID == instanceID
        end
        return type(instName) == "string" and instName ~= "" and r.name == instName
    end

    local function ArchiveRun(run)
        if type(run) ~= "table" then return end
        local snap = CloneRunSnapshot(run)
        snap.endedAt = now
        snap.elapsed = math_max(0, now - (snap.startedAt or now))
        snap.goldDelta = money - (snap.startMoney or money)
        if curXp >= (snap.startXp or 0) then
            snap.xpGained = math_max(snap.xpGained or 0, curXp - (snap.startXp or 0))
        end
        snap.xpPerHour = ns.Domain.DungeonBrowserModel.ComputeXpPerHour(snap.xpGained, snap.elapsed)
        -- Dedupe by stable runId so re-exiting a resumed run updates rather than duplicating history
        if snap.runId then
            for i = #self.runHistory, 1, -1 do
                if self.runHistory[i] and self.runHistory[i].runId == snap.runId then
                    table.remove(self.runHistory, i)
                end
            end
        end
        table.insert(self.runHistory, 1, snap)
        if #self.runHistory > 15 then
            table.remove(self.runHistory)
        end
    end

    if inInst and (instType == "party" or instType == "raid") and ((type(instName) == "string" and instName ~= "") or (type(instanceID) == "number" and instanceID > 0)) then
        if self.activeRun and SameRun(self.activeRun) then
            self.activeRun.suspendedAt = nil
            self.activeRun.updatedAt = nowEpoch
            if type(instName) == "string" and instName ~= "" then self.activeRun.name = instName end
            if type(instanceID) == "number" and instanceID > 0 then self.activeRun.instanceID = instanceID end
        else
            -- Check per-character persisted run (restores wipe ghost-runs & /reload within 30 min as an independent deep copy)
            local saved = ns.Api.ProfileStore and ns.Api.ProfileStore:GetActiveDungeonRun() or nil
            local savedAge = (type(saved) == "table") and (nowEpoch - (saved.suspendedAt or saved.updatedAt or nowEpoch)) or 999999
            if saved and SameRun(saved) and savedAge >= 0 and savedAge <= RUN_SUSPEND_TTL_SEC then
                if self.activeRun and not SameRun(self.activeRun) then
                    ArchiveRun(self.activeRun)
                end
                local restored = CloneRunSnapshot(saved)
                if restored.runId then
                    for i = #self.runHistory, 1, -1 do
                        if self.runHistory[i] and self.runHistory[i].runId == restored.runId then
                            table.remove(self.runHistory, i)
                        end
                    end
                end
                restored.suspendedAt = nil
                restored.endedAt = nil
                restored.updatedAt = nowEpoch
                self.activeRun = restored
            else
                if self.activeRun then
                    ArchiveRun(self.activeRun)
                end
                self._runSeq = (self._runSeq or 0) + 1
                self.activeRun = {
                    runId = tostring(nowEpoch) .. ":" .. tostring(instanceID or 0) .. ":" .. tostring(self._runSeq),
                    name = instName or "",
                    instanceID = instanceID,
                    instType = instType,
                    startedAt = now,
                    updatedAt = nowEpoch,
                    startMoney = money,
                    startXp = curXp,
                    xpGained = 0,
                    bossesKilled = {},
                    bossKillTimes = {},
                    killedByNpcID = {},
                    killedByName = {},
                    manualOverride = {},
                }
                self.quickLootWing = "all"
                self.quickLootWingManual = false
                self.quickLootExpandedNpcID = nil
            end
        end

        local function FinishInstanceMount()
            self:SyncActiveBossLookup()
            if self.activeRun and self.activeRun.dungeonKey and not self.quickLootWingManual then
                local autoWing = ns.Domain.DungeonChecklistModel.DetectWingFromContext(self.activeRun.dungeonKey, subZone, nil)
                if autoWing and autoWing ~= "all" then
                    self.quickLootWing = autoWing
                end
            end
            self:SyncSavedLockoutKills()
            self:PersistActiveRun()
            if ns.Api.ProfileStore:Get("ui", "showDungeonQuickLoot") ~= false then
                local btn = self:EnsureQuickLootHud()
                btn:Show()
                self:RefreshQuickLootHud(false)
            elseif self.quickLootBtn and not (ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()) then
                self.quickLootBtn:Hide()
                if self.quickLootPopup then self.quickLootPopup:Hide() end
            end
        end

        if ns.Api.SafeAPI.InCombat() then
            if ns.Secure and ns.Secure.CombatQueue then
                ns.Secure.CombatQueue:RunOrDefer("dungeon:loadPacks", function()
                    DungeonBrowserPage:EnsureDataLoaded()
                    FinishInstanceMount()
                end)
            end
            FinishInstanceMount()
        else
            self:EnsureDataLoaded()
            FinishInstanceMount()
        end
    else
        -- Outside instance: archive run report immediately AND persist suspended snapshot (30-min TTL)
        -- so wipe ghost-runs & /reload re-entries restore 100% of boss kills without losing runHistory!
        if self.activeRun then
            local run = self.activeRun
            run.suspendedAt = nowEpoch
            run.updatedAt = nowEpoch
            ArchiveRun(run)
            if ns.Api.ProfileStore and type(ns.Api.ProfileStore.SetActiveDungeonRun) == "function" then
                ns.Api.ProfileStore:SetActiveDungeonRun(CloneRunSnapshot(run))
            end
            self.activeRun = nil
            self.activeBossByNpcID = {}
        end
        if self.quickLootBtn and not (ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked()) then
            self.quickLootBtn:Hide()
        end
        if self.quickLootPopup then self.quickLootPopup:Hide() end
    end
end

function DungeonBrowserPage:RecordBossKillCandidate(candidate)
    if (not self.activeRun) or self.activeRun.suspendedAt or type(candidate) ~= "table" then
        return false, nil
    end
    local npcID = (type(candidate.npcID) == "number" and candidate.npcID > 0) and candidate.npcID or nil
    local rawName = (type(candidate.name) == "string" and candidate.name ~= "") and candidate.name or nil
    if (not npcID) and (not rawName) then
        return false, nil
    end

    local src = tostring(candidate.source or "auto")
    local matched = npcID and self.activeBossByNpcID and self.activeBossByNpcID[npcID] or nil
    if not matched then
        local _, allBosses = self:GetMergedDungeonData()
        local d = self:ResolveCurrentChecklistDungeon()
        local bosses = d and ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, d) or {}
        local exactOnly = (src ~= "encounter" and src ~= "boss_kill")
        matched = ns.Domain.DungeonChecklistModel.MatchBossInList(bosses, { npcID = npcID, name = rawName }, { exactOnly = exactOnly })
    end

    local run = self.activeRun
    run.killedByNpcID = run.killedByNpcID or {}
    run.killedByName = run.killedByName or {}
    run.bossesKilled = run.bossesKilled or {}
    run.bossKillTimes = run.bossKillTimes or {}

    local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
    local stamp = ns.Domain.DungeonBrowserModel.FormatDuration(math_max(0, now - (run.startedAt or now)))

    if matched then
        local mNpc = matched.npcID
        if type(mNpc) == "number" and mNpc > 0 and run.killedByNpcID[mNpc] then
            return false, matched
        end
        local mComp = CompactKey(matched.title)
        if mComp ~= "" and run.killedByName[mComp] then
            return false, matched
        end
        if type(mNpc) == "number" and mNpc > 0 then
            run.killedByNpcID[mNpc] = { source = src, at = stamp }
        end
        if mComp ~= "" then
            run.killedByName[mComp] = { source = src, at = stamp }
        end
        local idx = #run.bossesKilled + 1
        run.bossesKilled[idx] = tostring(matched.title or rawName or ("#" .. tostring(mNpc or "?")))
        run.bossKillTimes[idx] = stamp
        run.updatedAt = ns.Api.GameAdapters.GetEpochTimestamp and ns.Api.GameAdapters.GetEpochTimestamp() or now

        -- Auto-focus wing for multi-wing dungeons when first boss in a wing is slain
        if run.dungeonKey and not self.quickLootWingManual and type(matched.order) == "number" then
            local w = ns.Domain.DungeonChecklistModel.DetectWingFromContext(run.dungeonKey, nil, matched.order)
            if w and w ~= "all" then
                self.quickLootWing = w
            end
        end
        self:PersistActiveRun()
        self:RefreshQuickLootHud(false)
        if self.host and type(self.host.IsVisible) == "function" and self.host:IsVisible() and (self.activeTab == "bosses" or self.activeTab == "report") then
            self:RenderRight()
        end
        return true, matched
    end

    -- Fallback when encounter fires before pack is loaded (encounter/boss_kill only, never random trash)
    if (src == "encounter" or src == "boss_kill") and rawName then
        local cKey = CompactKey(rawName)
        if cKey ~= "" and not run.killedByName[cKey] then
            run.killedByName[cKey] = { source = src, at = stamp }
            local idx = #run.bossesKilled + 1
            run.bossesKilled[idx] = rawName
            run.bossKillTimes[idx] = stamp
            self:PersistActiveRun()
            self:RefreshQuickLootHud(false)
            return true, nil
        end
    end
    return false, nil
end

function DungeonBrowserPage:OnBossKilled(encounterName, success)
    if ns.Api.SafeAPI.IsSecret(success) or ns.Api.SafeAPI.IsSecret(encounterName) then
        return false
    end
    if success == 1 or success == true then
        if self.activeRun and type(encounterName) == "string" and encounterName ~= "" then
            return self:RecordBossKillCandidate({ name = encounterName, source = "encounter" })
        end
    end
    return false
end

function DungeonBrowserPage:OnBossKillEvent(encounterID, encounterName)
    if ns.Api.SafeAPI.IsSecret(encounterID) or ns.Api.SafeAPI.IsSecret(encounterName) then
        return false
    end
    if self.activeRun and type(encounterName) == "string" and encounterName ~= "" then
        return self:RecordBossKillCandidate({ name = encounterName, source = "boss_kill" })
    end
    return false
end

local LOOT_CORROBORATE_UNITS = { "target", "mouseover", "focus", "boss1", "boss2", "boss3", "boss4", "boss5" }

function DungeonBrowserPage:HasPositiveDeathEvidence(targetGuid, targetNpcID)
    if type(targetGuid) ~= "string" or targetGuid == "" or type(targetNpcID) ~= "number" or targetNpcID <= 0 then
        return false
    end
    for i = 1, #LOOT_CORROBORATE_UNITS do
        local dNid, _, dGuid = ns.Api.GameAdapters.GetDeadCreatureIdentity(LOOT_CORROBORATE_UNITS[i])
        if dNid == targetNpcID and dGuid == targetGuid then
            return true
        end
    end
    return false
end

function DungeonBrowserPage:OnLootReadyScan()
    if (not self.activeRun) or self.activeRun.suspendedAt then
        return 0
    end
    local recorded = 0
    -- Strict Fail-Closed: require exact spawn GUID + npcID positive death corroboration for every loot source.
    -- Never falls back to unrelated dead units when GetLootSourceInfo is available!
    local sources, hasLootSourceApi = ns.Api.GameAdapters.GetLootSourceNpcIdsSafe()
    for _, src in ipairs(sources or {}) do
        if type(src) == "table" and self.activeBossByNpcID and self.activeBossByNpcID[src.npcID]
            and self:HasPositiveDeathEvidence(src.guid, src.npcID)
        then
            if self:RecordBossKillCandidate({ npcID = src.npcID, source = "loot_source" }) then
                recorded = recorded + 1
            end
        end
    end
    if (not hasLootSourceApi) and recorded == 0 then
        for _, tok in ipairs({ "target", "mouseover" }) do
            local nid, name = ns.Api.GameAdapters.GetDeadCreatureIdentity(tok)
            if nid and self.activeBossByNpcID and self.activeBossByNpcID[nid] then
                if self:RecordBossKillCandidate({ npcID = nid, name = name, source = "loot_unit" }) then
                    recorded = recorded + 1
                end
            end
        end
    end
    return recorded
end

function DungeonBrowserPage:OnUnitMayHaveDied(unit, throttle)
    if (not self.activeRun) or self.activeRun.suspendedAt then
        return false
    end
    if ns.Api.SafeAPI.IsSecret(unit) or type(unit) ~= "string" or unit == "" then
        return false
    end
    if throttle then
        local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
        local last = self._unitDeathScanAt[unit] or 0
        if (now - last) < UNIT_DEATH_THROTTLE_SEC then
            return false
        end
        self._unitDeathScanAt[unit] = now
    end
    local npcID, name = ns.Api.GameAdapters.GetDeadCreatureIdentity(unit)
    if not npcID then
        return false
    end
    if self.activeBossByNpcID and self.activeBossByNpcID[npcID] then
        return self:RecordBossKillCandidate({ npcID = npcID, name = name, source = "unit_dead" })
    end
    return false
end

function DungeonBrowserPage:ToggleBossManualKilled(boss)
    if type(boss) ~= "table" then
        return false
    end
    local d = self.selectedDungeon or self:ResolveCurrentChecklistDungeon()
    local bKey = ns.Domain.DungeonChecklistModel.GetBossKey(boss, d and d.id or nil)
    local hasNpc = (type(boss.npcID) == "number" and boss.npcID > 0)
    if (not bKey) and (not hasNpc) then
        return false
    end
    if not self.activeRun then
        local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
        self.activeRun = {
            name = (d and d.title) or "던전",
            instanceID = d and d.instance or nil,
            dungeonKey = d and d.id or nil,
            instType = "party",
            startedAt = now,
            updatedAt = ns.Api.GameAdapters.GetEpochTimestamp and ns.Api.GameAdapters.GetEpochTimestamp() or now,
            startMoney = ns.Api.SafeAPI.GetPlayerMoney() or 0,
            startXp = 0,
            xpGained = 0,
            bossesKilled = {},
            bossKillTimes = {},
            killedByNpcID = {},
            killedByName = {},
            manualOverride = {},
        }
    end
    self.activeRun.manualOverride = self.activeRun.manualOverride or {}
    local curKilled = ns.Domain.DungeonChecklistModel.IsBossKilled(boss, self.activeRun)
    local nextVal = not curKilled
    if bKey then
        self.activeRun.manualOverride[bKey] = nextVal
    end
    if hasNpc then
        self.activeRun.manualOverride[boss.npcID] = nextVal
    end
    self:PersistActiveRun()
    self:RefreshQuickLootHud(false)
    if self.host and type(self.host.IsVisible) == "function" and self.host:IsVisible() and self.activeTab == "bosses" then
        self:RenderRight()
    end
    return true, not curKilled
end

function DungeonBrowserPage:ResetActiveRunChecklist()
    if self.activeRun then
        self._lastResetSnapshot = CloneRunSnapshot(self.activeRun)
        self.activeRun.killedByNpcID = {}
        self.activeRun.killedByName = {}
        self.activeRun.manualOverride = {}
        self.activeRun.bossesKilled = {}
        self.activeRun.bossKillTimes = {}
        self.activeRun.updatedAt = ns.Api.GameAdapters.GetEpochTimestamp and ns.Api.GameAdapters.GetEpochTimestamp() or (ns.Api.GameAdapters.GetMonotonicTime() or 0)
        self:PersistActiveRun()
    end
    self:RefreshQuickLootHud(false)
    if self.host and type(self.host.IsVisible) == "function" and self.host:IsVisible() and (self.activeTab == "bosses" or self.activeTab == "report") then
        self:RenderRight()
    end
    ns.Api.SafeAPI.Print("던전 보스 처치 체크리스트를 초기화했습니다. (실수 시 /fs boss undo 로 복구)")
    return true
end

function DungeonBrowserPage:UndoLastReset()
    if type(self._lastResetSnapshot) ~= "table" then
        ns.Api.SafeAPI.Print("복구할 직전 초기화 스냅샷이 없습니다.")
        return false
    end
    self.activeRun = CloneRunSnapshot(self._lastResetSnapshot)
    self._lastResetSnapshot = nil
    self:SyncActiveBossLookup()
    self:PersistActiveRun()
    self:RefreshQuickLootHud(false)
    if self.host and type(self.host.IsVisible) == "function" and self.host:IsVisible() and (self.activeTab == "bosses" or self.activeTab == "report") then
        self:RenderRight()
    end
    ns.Api.SafeAPI.Print("던전 보스 체크리스트를 직전 상태로 복구했습니다.")
    return true
end

function DungeonBrowserPage:OnSystemMessage(msg)
    if ns.Api.SafeAPI.IsSecret(msg) or type(msg) ~= "string" then
        return false
    end
    local targetName = (self.activeRun and self.activeRun.name)
        or (ns.Api.ProfileStore and ns.Api.ProfileStore:GetActiveDungeonRun() and ns.Api.ProfileStore:GetActiveDungeonRun().name)
        or nil
    if ns.Domain.DungeonChecklistModel.IsInstanceResetMessage(msg, targetName) then
        if self.activeRun then
            self._lastResetSnapshot = CloneRunSnapshot(self.activeRun)
            self.activeRun = nil
            self.activeBossByNpcID = {}
            self:PersistActiveRun()
            self:RefreshQuickLootHud(false)
        elseif ns.Api.ProfileStore and ns.Api.ProfileStore:GetActiveDungeonRun() then
            self._lastResetSnapshot = CloneRunSnapshot(ns.Api.ProfileStore:GetActiveDungeonRun())
            ns.Api.ProfileStore:SetActiveDungeonRun(nil)
        end
        return true
    end
    return false
end

local function ShowItemHover(btn)
    local it = btn and btn._item
    if type(it) ~= "table" or not (_G.GameTooltip and type(_G.GameTooltip.SetOwner) == "function") then return end
    pcall(function()
        _G.GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        _G.GameTooltip:ClearLines()
        if type(it.itemID) == "number" and it.itemID > 0 and type(_G.GameTooltip.SetHyperlink) == "function" then
            pcall(_G.GameTooltip.SetHyperlink, _G.GameTooltip, "item:" .. tostring(it.itemID))
        end
        local col = QualityColor(it.quality)
        _G.GameTooltip:AddLine(tostring(it.title or "아이템"), col[1], col[2], col[3])
        if type(it.itemLevel) == "number" and it.itemLevel > 0 then
            _G.GameTooltip:AddLine("아이템 레벨: " .. tostring(it.itemLevel), T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3])
        end
        if type(it.slot) == "string" and it.slot ~= "" then
            _G.GameTooltip:AddLine("부위: " .. it.slot, T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3])
        end
        _G.GameTooltip:Show()
    end)
end

local function HideHover()
    if _G.GameTooltip and type(_G.GameTooltip.Hide) == "function" then
        pcall(_G.GameTooltip.Hide, _G.GameTooltip)
    end
end

function DungeonBrowserPage:RenderRight()
    if not (self.host and self.overviewBody and self.entranceBtn and self.rightTitle and self.rightSub) then return end
    for i = 1, RIGHT_ROWS do
        if self.rightRows[i] then self.rightRows[i]:Hide() end
    end
    self.overviewBody:Hide()
    if self.overviewMetaCard then self.overviewMetaCard:Hide() end
    if self.questFilterBar then self.questFilterBar:Hide() end
    if self.questFactionBar then self.questFactionBar:Hide() end
    if self.bossFilterBar then self.bossFilterBar:Hide() end
    if self.mapPanel then self.mapPanel:Hide() end
    if self.emptyState then self.emptyState:Hide() end
    self.entranceBtn:Hide()
    if self.rightScrollBar then self.rightScrollBar:SetMetrics(0, RIGHT_ROWS, 0) end

    local d = self.selectedDungeon
    if not d and self.activeTab ~= "report" then
        self.rightTitle:SetText("좌측 목록에서 던전을 선택하세요")
        self.rightSub:SetText("")
        local packsCheck = _G.ForeverSuiteData and _G.ForeverSuiteData.packs
        if (not packsCheck or not packsCheck.dungeons) and self.emptyState then
            self.emptyState:SetMessage("던전 데이터팩 미로드", "상태: " .. tostring(self.lastLoadStatus or "LOAD_FAILED") .. " (비전투 시 자동 로드)")
            self.emptyState:Show()
        end
        return
    end

    if d then
        self.rightTitle:SetText("★ " .. tostring(d.title) .. (d.levels and d.levels ~= "" and (" (" .. d.levels .. ")") or ""))
        self.rightSub:SetText(tostring(d.zone or ""))
    end

    if self.activeTab == "overview" then
        local bossTxt = (type(d.bossCount) == "number") and (tostring(d.bossCount) .. "명") or "정보 없음"
        local questTxt = (type(d.questCount) == "number") and (tostring(d.questCount) .. "개") or "정보 없음"
        local lvTxt = (d.levels and d.levels ~= "") and d.levels or (d.isRaid and "60 공대" or "정보 없음")
        if self.overviewMetaCard then
            if self.overviewMetaLabels[1] then self.overviewMetaLabels[1]:SetText("권장: " .. lvTxt .. " (" .. tostring(d.partySize or (d.isRaid and 40 or 5)) .. "인)") end
            if self.overviewMetaLabels[2] then self.overviewMetaLabels[2]:SetText("수록 보스: " .. bossTxt) end
            if self.overviewMetaLabels[3] then self.overviewMetaLabels[3]:SetText("던전 퀘스트: " .. questTxt) end
            self.overviewMetaCard:Show()
        end
        local routeText = (d.note and d.note ~= "") and d.note or "월드맵에서 입구 위치를 확인하세요."
        local showEnt = (d.entranceNote and d.entranceNote ~= "" and d.entranceNote ~= routeText and d.entranceNote ~= "던전 입구")
        local balPack = _G.ForeverSuiteData and (_G.ForeverSuiteData.balance1601 or (_G.ForeverSuiteData.packs and _G.ForeverSuiteData.packs.balance_1601))
        local balMeta = (balPack and ns.Domain.DungeonBrowserModel.GetBalanceHotfixMeta)
            and ns.Domain.DungeonBrowserModel.GetBalanceHotfixMeta(balPack.entries) or nil
        local hotfixBlock = ""
        if balMeta and (d.isRaid ~= true) and (type(d.questCount) == "number" and d.questCount > 0) and balMeta.dungeonQuestXpBoost then
            hotfixBlock = "\n\n■ " .. tostring(balMeta.dungeonBadge or "1.60.1 던전 퀘스트 XP 상향 추천")
                .. "\n" .. tostring(balMeta.summary or "")
        elseif d.isForeverT1Raid and type(d.launchStatus) == "string" and d.launchStatus ~= "" then
            hotfixBlock = "\n\n■ WoW 포에버 Tier 1 개방 상태\n" .. d.launchStatus
        end
        local txt = "■ 위치 · 규모: " .. tostring(d.zone or "정보 없음")
            .. "\n\n■ 진입 루트 · 핵심 팁\n" .. routeText
            .. (showEnt and ("\n\n■ 입구 상세 안내\n" .. d.entranceNote) or "")
            .. hotfixBlock
        self.overviewBody:SetText(txt)
        self.overviewBody:Show()
        if type(d.mapID) == "number" and type(d.x) == "number" and type(d.y) == "number" then
            self.entranceBtn:Show()
        end
        return
    end

    local packs = (_G.ForeverSuiteData and _G.ForeverSuiteData.packs) or {}

    if self.activeTab == "map" then
        if not ns.Api.SafeAPI.InCombat() then
            ns.Api.SafeAPI.LoadDataPack("ForeverSuite_Media_Assets")
        end
        local pages, routeNotes = ns.Domain.DungeonBrowserModel.GetMapPagesForDungeon(
            packs.dungeon_map_meta and packs.dungeon_map_meta.entries or {}, d
        )
        if self.mapPanel then
            for i = 1, #self.mapPinButtons do self.mapPinButtons[i]:Hide() end
            if #pages == 0 then
                self.mapTitleLbl:SetText("등록된 내부 지도 없음 - 개요 탭에서 입구 /way 를 이용하세요")
                self.mapNoteLbl:SetText(tostring(d.note or ""))
                if self.mapTex then self.mapTex:Hide() end
                if self.mapPrevBtn then self.mapPrevBtn:Hide() end
                if self.mapNextBtn then self.mapNextBtn:Hide() end
            else
                if self.mapPageIdx < 1 then self.mapPageIdx = 1 end
                if self.mapPageIdx > #pages then self.mapPageIdx = #pages end
                local pg = pages[self.mapPageIdx]
                local texPath = ns.Domain.DungeonBrowserModel.ResolveMapTexturePath(pg)
                local cleanTitle = string.gsub(tostring(pg.title or d.title), "\n", " ")
                self.mapTitleLbl:SetText(
                    cleanTitle
                    .. ((pg.pageName and pg.pageName ~= "") and (" · " .. pg.pageName) or "")
                    .. " (" .. tostring(self.mapPageIdx) .. "/" .. tostring(#pages) .. ")"
                )
                local noteStr = tostring(pg.note or "")
                if #routeNotes > 0 then
                    noteStr = noteStr .. (noteStr ~= "" and " | " or "") .. tostring(routeNotes[1].title or "") .. ": " .. tostring(routeNotes[1].note or "")
                end
                self.mapNoteLbl:SetText(noteStr ~= "" and noteStr or "보스 핀 번호를 클릭하면 해당 보스 드랍으로 바로 이동합니다.")
                if self.mapTex and texPath then
                    self.mapTex:SetTexture(texPath)
                    self.mapTex:Show()
                end
                if self.mapPrevBtn then if #pages > 1 then self.mapPrevBtn:Show() else self.mapPrevBtn:Hide() end end
                if self.mapNextBtn then if #pages > 1 then self.mapNextBtn:Show() else self.mapNextBtn:Hide() end end
                local pins = ns.Domain.DungeonBrowserModel.ParseBossPins(pg.bossPinsCsv)
                local _, allBosses = self:GetMergedDungeonData()
                local bosses = ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, d)
                local mapW, mapH = 340, 340
                for idx = 1, math_min(#pins, #self.mapPinButtons) do
                    local pin = pins[idx]
                    local btn = self.mapPinButtons[idx]
                    local bossIdx = tonumber(pin.label)
                    local bossRec = bossIdx and bosses[bossIdx] or nil
                    local lblStr = tostring(pin.label or "")
                    btn:SetLabel(lblStr)
                    if type(btn.SetWidth) == "function" then
                        local pinW = (#lblStr > 3) and math_min(92, math_max(28, math.floor(#lblStr * 4.5 + 10))) or 22
                        btn:SetWidth(pinW)
                    end
                    btn._tooltipText = bossRec and ("보스 #" .. lblStr .. ": " .. tostring(bossRec.title)) or ("위치 핀 #" .. lblStr)
                    btn._bossRec = bossRec
                    btn:ClearAllPoints()
                    btn:SetPoint("CENTER", self.mapTex, "TOPLEFT", pin.nx * mapW, -(pin.ny * mapH))
                    btn:Show()
                end
            end
            self.mapPanel:Show()
        end
        return
    end

    local rowsToShow = {}

    if self.activeTab == "bosses" then
        if self.bossFilterBar then self.bossFilterBar:Show() end
        local vm = self:BuildCurrentChecklistViewModel(
            d,
            self.bossDropFilter or "all",
            false,
            self.selectedBoss and self.selectedBoss.npcID or nil
        )
        if not self.selectedBoss and vm.bossEntries[1] then
            self.selectedBoss = vm.bossEntries[1].boss
            vm = self:BuildCurrentChecklistViewModel(
                d,
                self.bossDropFilter or "all",
                false,
                self.selectedBoss and self.selectedBoss.npcID or nil
            )
        end
        local isMatchingActive = (self.activeRun and (self.activeRun.dungeonKey == d.id or self.activeRun.instanceID == d.instance))
        if isMatchingActive then
            self.rightSub:SetText(vm.headerSummaryText .. " · 보스 우클릭: 처치 수동 체크")
        else
            self.rightSub:SetText("보스 " .. tostring(#vm.bossEntries) .. "명 · 좌클릭: 드랍 펼치기 · 우클릭: 처치 체크 · Shift+클릭: 링크")
        end

        for _, be in ipairs(vm.bossEntries) do
            local b = be.boss
            local isSel = (self.selectedBoss and self.selectedBoss.title == b.title)
            local bossBaseIcon = (T.ICON and T.ICON.CUSTOM and T.ICON.CUSTOM.boss) or T.ICON.FALLBACK
            local mark = isMatchingActive and (be.killed and "[V] " or "[ ] ") or (be.killed and "[V] " or "")
            local badgeBit = (be.cls.badge ~= "") and (" " .. be.cls.badge) or ""
            local questBit = be.hasQuest and " [퀘]" or ""
            local rightTxt = (type(b.itemCount) == "number") and (tostring(b.itemCount) .. "종 드랍") or "드랍 정보"
            local rightCol = T.TEXT.SECONDARY
            if be.killed then
                rightTxt = "처치 완료"
                rightCol = T.SEMANTIC.SUCCESS
            elseif be.bisCount > 0 then
                rightTxt = "★BiS " .. tostring(be.bisCount) .. " · " .. tostring(be.usableCount) .. "/" .. tostring(be.totalDrops) .. "종"
                rightCol = T.TEXT.GOLD
            elseif be.upgradeCount > 0 then
                rightTxt = "업글 " .. tostring(be.upgradeCount) .. "▲ · " .. tostring(be.usableCount) .. "/" .. tostring(be.totalDrops) .. "종"
                rightCol = T.SEMANTIC.SUCCESS
            end
            rowsToShow[#rowsToShow + 1] = {
                title = (isSel and "▼ " or "▶ ") .. mark .. tostring(b.title) .. badgeBit .. questBit,
                subtitle = (be.cls.cleanTip ~= "") and be.cls.cleanTip or nil,
                right = rightTxt,
                rightCol = rightCol,
                color = be.killed and T.TEXT.MUTED or (isSel and T.TEXT.GOLD or T.TEXT.PRIMARY),
                icon = bossBaseIcon,
                glyph = be.killed and "V" or "★",
                borderCol = be.killed and T.SEMANTIC.SUCCESS or (isSel and T.BORDER.GOLD or T.BORDER.SUBTLE),
                selected = isSel,
                onClick = function(mouseBtn)
                    if mouseBtn == "RightButton" then
                        DungeonBrowserPage:ToggleBossManualKilled(b)
                        return
                    end
                    if isSel then
                        DungeonBrowserPage.selectedBoss = nil
                    else
                        DungeonBrowserPage.selectedBoss = b
                    end
                    DungeonBrowserPage.rightOffset = 0
                    DungeonBrowserPage:RenderRight()
                end,
            }
            if isSel then
                for _, ev in ipairs(be.drops) do
                    local it = ev.item
                    local qCol = it.placeholder and T.TEXT.MUTED or QualityColor(it.quality)
                    local iconTex = (type(it.itemID) == "number") and ns.Api.GameAdapters.GetItemIconSafe(it.itemID, it.icon) or nil
                    local rightCol2 = (ev.tone == "GOLD") and T.TEXT.GOLD or ((ev.tone == "SUCCESS") and T.SEMANTIC.SUCCESS or T.TEXT.SECONDARY)
                    local rightParts = {}
                    if ev.ilvl then rightParts[#rightParts + 1] = "iLvl " .. tostring(ev.ilvl) end
                    if ev.badge ~= "" then rightParts[#rightParts + 1] = ev.badge end
                    local subParts = {}
                    if it.slot and it.slot ~= "" then subParts[#subParts + 1] = it.slot end
                    if it.itemType and it.itemType ~= "" then subParts[#subParts + 1] = it.itemType end
                    rowsToShow[#rowsToShow + 1] = {
                        title = ns.Api.GameAdapters.ResolveItemDisplayName(it.itemID, it.title),
                        subtitle = (#subParts > 0) and table.concat(subParts, " · ") or nil,
                        right = table.concat(rightParts, " "),
                        color = qCol,
                        rightCol = rightCol2,
                        icon = iconTex,
                        borderCol = qCol,
                        item = it,
                        onClick = (type(it.itemID) == "number") and function()
                            if ns.Api.GameAdapters.IsShiftDown() then
                                ns.Api.GameAdapters.InsertItemChatLink(it.itemID, it.title)
                            end
                        end or nil,
                    }
                end
            end
        end
        if #rowsToShow == 0 then
            rowsToShow[1] = { title = "등록된 보스 드랍 정보가 없습니다.", right = "", color = T.TEXT.MUTED, showIcon = false }
        end

    elseif self.activeTab == "quests" then
        if self.questFilterBar then self.questFilterBar:Show() end
        if self.questFactionBar then self.questFactionBar:Show() end
        local effFac = self.questFaction
        if effFac == "auto" or not effFac then
            local det = ns.Api.GameAdapters.GetPlayerFaction()
            effFac = (det == "Horde" or det == "Alliance") and det or "All"
        end
        local allQ = packs.dungeon_quests and packs.dungeon_quests.entries or {}
        local dqrEntries = packs.dungeon_quest_rewards and packs.dungeon_quest_rewards.entries or {}
        local curEpoch = (ns.Api.DataHub and type(ns.Api.DataHub.GetEpoch) == "function" and ns.Api.DataHub:GetEpoch()) or 0
        if self._dqrCacheEpoch ~= curEpoch or self._dqrCacheCount ~= #dqrEntries or type(self._dqrByQuestID) ~= "table" then
            local idxMap = {}
            for _, dr in ipairs(dqrEntries) do
                if type(dr) == "table" and type(dr.questID) == "number" and dr.questID > 0 then
                    idxMap[dr.questID] = dr
                end
            end
            self._dqrByQuestID = idxMap
            self._dqrCacheEpoch = curEpoch
            self._dqrCacheCount = #dqrEntries
        end
        local dqrByQuestID = self._dqrByQuestID
        local statusMap = { completed = {}, inLog = {} }
        for _, q in ipairs(allQ) do
            if q.dungeonKey == d.id or q.dungeonName == d.title then
                statusMap.completed[q.questID] = ns.Api.GameAdapters.IsQuestCompleted(q.questID)
                statusMap.inLog[q.questID] = ns.Api.SafeAPI.IsQuestInLog(q.questID)
                if type(q.prereqID) == "number" and q.prereqID > 0 then
                    statusMap.completed[q.prereqID] = ns.Api.GameAdapters.IsQuestCompleted(q.prereqID)
                end
            end
        end
        local qRows, counts = ns.Domain.DungeonBrowserModel.BuildQuestReadiness(allQ, d, statusMap, effFac)
        local facLbl = (effFac == "Horde") and "호드" or ((effFac == "Alliance") and "얼라" or "전체")
        self.rightSub:SetText(
            "[" .. facLbl .. "] 완료 " .. tostring(counts.completed) .. " · 진행중 " .. tostring(counts.inLog)
            .. " · 수락가능 " .. tostring(counts.available) .. " · 선행필요 " .. tostring(counts.prereq)
        )
        local qf = self.questFilter or "all"
        for _, qr in ipairs(qRows) do
            local pass = (qf == "all")
                or (qf == "AVAILABLE" and (qr.state == "AVAILABLE" or qr.state == "PREREQ_NEEDED"))
                or (qr.state == qf)
            if pass then
                local q = qr.quest
                local dqr = (type(q.questID) == "number") and dqrByQuestID[q.questID] or nil
                local tag, col, glyph
                if qr.state == "COMPLETED" then tag, col, glyph = "[완료] ", T.SEMANTIC.SUCCESS, "V"
                elseif qr.state == "IN_LOG" then tag, col, glyph = "[진행] ", T.TEXT.GOLD, "?"
                elseif qr.state == "PREREQ_NEEDED" then tag, col, glyph = "[선행필요] ", T.SEMANTIC.DANGER, "×"
                else tag, col, glyph = "[미수락] ", T.TEXT.PRIMARY, "!" end
                local fBadge = (q.faction == "Horde") and "[호드]" or ((q.faction == "Alliance") and "[얼라]" or "[공용]")
                local rewBit = ""
                if type(dqr) == "table" then
                    if type(dqr.rewardSummary) == "string" and dqr.rewardSummary ~= "" then
                        rewBit = " · 보상: " .. dqr.rewardSummary
                    elseif type(dqr.endQuestName) == "string" and dqr.endQuestName ~= "" and dqr.endQuestID ~= q.questID then
                        rewBit = " · 최종: " .. dqr.endQuestName
                    end
                end
                local readyTurnIn = (qr.state == "IN_LOG") and ns.Api.GameAdapters.IsQuestReadyForTurnIn(q.questID)
                local hasStart = IsValidWaypointPoint(q.mapID, q.x, q.y)
                local hasTurnIn = IsValidWaypointPoint(q.turninMapID, q.turninX, q.turninY)
                local useTurnIn = hasTurnIn and readyTurnIn
                local navMap = useTurnIn and q.turninMapID or (hasStart and q.mapID or nil)
                local navX = useTurnIn and q.turninX or (hasStart and q.x or nil)
                local navY = useTurnIn and q.turninY or (hasStart and q.y or nil)
                local wayTag = navMap and (useTurnIn and " · 보고 /way" or " · /way") or ""
                rowsToShow[#rowsToShow + 1] = {
                    title = tag .. tostring(q.title) .. (q.inside and " (내부)" or ""),
                    subtitle = fBadge .. ((q.npc and q.npc ~= "") and (" · NPC: " .. tostring(q.npc)) or "") .. rewBit,
                    right = (q.level and q.level > 0 and ("Lv." .. tostring(q.level)) or "") .. wayTag,
                    color = col,
                    glyph = glyph,
                    borderCol = col,
                    onClick = function()
                        local chainNote = ""
                        if type(dqr) == "table" then
                            if type(dqr.endQuestName) == "string" and dqr.endQuestName ~= "" and dqr.endQuestID ~= q.questID then
                                chainNote = " [최종: " .. dqr.endQuestName .. "]"
                            end
                            if type(dqr.rewardSummary) == "string" and dqr.rewardSummary ~= "" then
                                chainNote = chainNote .. " 보상: " .. dqr.rewardSummary
                            end
                        end
                        if navMap and navX and navY then
                            local targetLabel = useTurnIn and ("[완료 보고] " .. tostring(q.title)) or tostring(q.title)
                            if ns.Features.NavigationHud then
                                ns.Features.NavigationHud:SetTarget(navMap, navX, navY, targetLabel)
                            end
                            local zName = ns.Api.GameAdapters.GetMapName(navMap) or ("Map #" .. tostring(navMap))
                            local cTxt = (ns.Domain.WorldMapModel and ns.Domain.WorldMapModel.FormatCoordPair(navX, navY)) or ""
                            local locTxt = (cTxt ~= "" and cTxt ~= "-") and (" [" .. zName .. " " .. cTxt .. "]") or (" [" .. zName .. "]")
                            local who = useTurnIn and tostring(q.turninNpc or q.npc or "") or tostring(q.npc or "")
                            ns.Api.SafeAPI.Print("던전 퀘스트 안내: " .. targetLabel .. " - " .. who .. locTxt .. chainNote)
                        else
                            ns.Api.SafeAPI.Print(tostring(q.title) .. " (" .. tostring(q.npc or "") .. "): " .. tostring(q.objective or "") .. chainNote)
                        end
                    end,
                }
            end
        end
        if #rowsToShow == 0 then
            rowsToShow[1] = { title = "조건에 맞는 던전 퀘스트가 없습니다.", right = "", color = T.TEXT.MUTED, showIcon = false }
        end

    elseif self.activeTab == "entrances" then
        local _, _, allEnt = self:GetMergedDungeonData()
        local matched = {}
        for _, ent in ipairs(allEnt) do
            if type(ent) == "table" and (
                (type(d.instance) == "number" and d.instance > 0 and ent.instance == d.instance)
                or (type(d.id) == "string" and d.id ~= "" and (ent.dungeonKey == d.id or ent.key == d.id))
                or (d.title and ent.dungeon == d.title)
            ) then
                matched[#matched + 1] = ent
            end
        end
        local list = (#matched > 0) and matched or allEnt
        self.rightSub:SetText((#matched > 0) and (tostring(d.title) .. " 다중 입구·구역 안내 (" .. tostring(#matched) .. "건)") or ("전체 던전 입구·구역 분리 가이드 (" .. tostring(#list) .. "건)"))
        for _, ent in ipairs(list) do
            rowsToShow[#rowsToShow + 1] = {
                title = tostring(ent.title or ent.dungeon or "던전 입구"),
                subtitle = tostring(ent.zone or ""),
                right = ent.mapID and "/way 이동" or "안내",
                color = T.TEXT.GOLD,
                glyph = "★",
                borderCol = T.BORDER.GOLD_SOFT,
                onClick = function()
                    if type(ent.mapID) == "number" and type(ent.x) == "number" and type(ent.y) == "number" then
                        if ns.Features.NavigationHud then
                            ns.Features.NavigationHud:SetTarget(ent.mapID, ent.x, ent.y, ent.title)
                        end
                        ns.Api.SafeAPI.Print("던전 입구 안내: " .. tostring(ent.title) .. ((ent.note and ent.note ~= "") and (" - " .. tostring(ent.note)) or ""))
                    elseif type(ent.note) == "string" and ent.note ~= "" then
                        ns.Api.SafeAPI.Print(tostring(ent.title) .. ": " .. ent.note)
                    end
                end,
            }
        end
        if #rowsToShow == 0 then
            rowsToShow[1] = { title = "등록된 던전 입구 정보가 없습니다.", right = "", color = T.TEXT.MUTED, showIcon = false }
        end

    elseif self.activeTab == "steps" then
        if self.questFactionBar then self.questFactionBar:Show() end
        local det = ns.Api.GameAdapters.GetPlayerFaction()
        local effFac = (self.questFaction == "Horde" or self.questFaction == "Alliance" or self.questFaction == "All")
            and self.questFaction or ((det == "Horde" or det == "Alliance") and det or "All")
        local allQ = packs.dungeon_quests and packs.dungeon_quests.entries or {}
        local qSet, compSet = {}, {}
        for _, q in ipairs(allQ) do
            if (q.dungeonKey == d.id or q.dungeonName == d.title)
                and ns.Domain.DungeonBrowserModel.MatchesQuestFaction(q.faction, effFac)
            then
                qSet[q.questID] = true
                compSet[q.questID] = ns.Api.GameAdapters.IsQuestCompleted(q.questID)
            end
        end
        local allSteps = packs.dungeon_steps and packs.dungeon_steps.entries or {}
        for _, st in ipairs(allSteps) do
            if type(st) == "table" and type(st.questID) == "number"
                and ns.Domain.DungeonBrowserModel.MatchesQuestFaction(st.faction, effFac)
            then
                if qSet[st.questID] or st.dungeon == d.title then
                    compSet[st.questID] = ns.Api.GameAdapters.IsQuestCompleted(st.questID)
                end
            end
        end
        local stepRows = ns.Domain.DungeonBrowserModel.FilterStepsForDungeon(allSteps, d, qSet, compSet, effFac)
        local doneCnt = 0
        for _, sr in ipairs(stepRows) do if sr.done then doneCnt = doneCnt + 1 end end
        local facLbl = (effFac == "Horde") and "호드" or ((effFac == "Alliance") and "얼라" or "전체")
        self.rightSub:SetText("[" .. facLbl .. "] 단계별 진행 체크리스트: " .. tostring(doneCnt) .. " / " .. tostring(#stepRows) .. " 완료 (클릭하여 /way)")
        for idx, sr in ipairs(stepRows) do
            local st = sr.step
            local readyTurnIn = ns.Api.GameAdapters.IsQuestReadyForTurnIn(st.questID)
            local hasStart = IsValidWaypointPoint(st.mapID, st.x, st.y)
            local hasTurnIn = IsValidWaypointPoint(st.turninMapID, st.turninX, st.turninY)
            local useTurnIn = hasTurnIn and readyTurnIn
            local navMap = useTurnIn and st.turninMapID or (hasStart and st.mapID or nil)
            local navX = useTurnIn and st.turninX or (hasStart and st.x or nil)
            local navY = useTurnIn and st.turninY or (hasStart and st.y or nil)
            local wayTag = navMap and (useTurnIn and " · 보고 /way" or " · /way") or ""
            rowsToShow[#rowsToShow + 1] = {
                title = (sr.done and "[V] " or ("[" .. tostring(idx) .. "] ")) .. tostring(st.title),
                subtitle = tostring(st.giver or "") .. ((st.source and st.source ~= "") and (" · " .. st.source) or ""),
                right = (st.questLevel and st.questLevel > 0 and ("Lv." .. tostring(st.questLevel)) or "") .. wayTag,
                color = sr.done and T.SEMANTIC.SUCCESS or T.TEXT.PRIMARY,
                glyph = sr.done and "V" or "▶",
                borderCol = sr.done and T.SEMANTIC.SUCCESS or T.BORDER.GOLD_SOFT,
                onClick = function()
                    if navMap and navX and navY then
                        local targetLabel = useTurnIn and ("[완료 보고] " .. tostring(st.title)) or tostring(st.giver or st.title)
                        if ns.Features.NavigationHud then
                            ns.Features.NavigationHud:SetTarget(navMap, navX, navY, targetLabel)
                        end
                        local zName = ns.Api.GameAdapters.GetMapName(navMap) or ("Map #" .. tostring(navMap))
                        local cTxt = (ns.Domain.WorldMapModel and ns.Domain.WorldMapModel.FormatCoordPair(navX, navY)) or ""
                        local locTxt = (cTxt ~= "" and cTxt ~= "-") and (" [" .. zName .. " " .. cTxt .. "]") or (" [" .. zName .. "]")
                        local who = useTurnIn and tostring(st.turninNpc or st.giver or "") or tostring(st.source or st.giver or "")
                        ns.Api.SafeAPI.Print("단계 안내: " .. tostring(st.title) .. " - " .. who .. locTxt)
                    else
                        ns.Api.SafeAPI.Print("단계 안내: " .. tostring(st.title) .. " - " .. tostring(st.source or st.giver or "내부 진행"))
                    end
                end,
            }
        end
        if #rowsToShow == 0 then
            rowsToShow[1] = { title = "이 던전에 등록된 세부 진행 단계가 없습니다 (퀘스트 준비 탭을 확인하세요).", right = "", color = T.TEXT.MUTED, showIcon = false }
        end

    elseif self.activeTab == "report" then
        local lockBadge = ""
        if ns.Features and ns.Features.InstanceTrackerModule and type(ns.Features.InstanceTrackerModule.GetLockoutBadgeText) == "function" then
            lockBadge = " · " .. tostring(ns.Features.InstanceTrackerModule:GetLockoutBadgeText())
        end
        self.rightTitle:SetText("★ 던전 클리어 리포트 (시간 · XP/h · 보스 타임라인 · 골드)")
        self.rightSub:SetText("던전 입장·보스 처치 시각·경험치·골드 변화 자동 기록" .. lockBadge)
        local ledger = ns.Domain and ns.Domain.LedgerModel
        local fmtCopper = (ledger and type(ledger.FormatCopper) == "function")
            and ledger.FormatCopper
            or function(v) return tostring(v or 0) .. "c" end
        local function FormatBossTimeline(run)
            local list = run and run.bossesKilled or {}
            if #list == 0 then return "보스 0처치" end
            local times = run and run.bossKillTimes or {}
            local acc = {}
            for i = 1, #list do
                local t = times[i]
                acc[i] = t and ("[" .. tostring(t) .. "] " .. tostring(list[i])) or tostring(list[i])
            end
            return table.concat(acc, ", ")
        end
        if self.activeRun then
            local now = ns.Api.GameAdapters.GetMonotonicTime() or 0
            local elSec = math_max(0, now - (self.activeRun.startedAt or now))
            local el = ns.Domain.DungeonBrowserModel.FormatDuration(elSec)
            local xpSnap = ns.Api.GameAdapters.GetPlayerXPSnapshot()
            local gain = (xpSnap and xpSnap.xp >= (self.activeRun.startXp or 0)) and (xpSnap.xp - (self.activeRun.startXp or 0)) or (self.activeRun.xpGained or 0)
            local xph = ns.Domain.DungeonBrowserModel.ComputeXpPerHour(gain, elSec)
            local bossTxt = FormatBossTimeline(self.activeRun)
            rowsToShow[#rowsToShow + 1] = {
                title = "[진행중] " .. tostring(self.activeRun.name),
                subtitle = bossTxt .. (gain > 0 and (" · XP +" .. tostring(gain)) or "") .. (xph and (" (" .. tostring(xph) .. "/h)") or ""),
                right = el,
                color = T.TEXT.GOLD,
                icon = "Interface\\Icons\\INV_Misc_PocketWatch_01",
                glyph = "시간",
                borderCol = T.BORDER.GOLD,
            }
        end
        for _, r in ipairs(self.runHistory) do
            local bossTxt = FormatBossTimeline(r)
            local xpTxt = (r.xpGained and r.xpGained > 0) and (" · XP +" .. tostring(r.xpGained) .. (r.xpPerHour and (" (" .. tostring(r.xpPerHour) .. "/h)") or "")) or ""
            rowsToShow[#rowsToShow + 1] = {
                title = tostring(r.name),
                subtitle = bossTxt .. xpTxt,
                right = ns.Domain.DungeonBrowserModel.FormatDuration(r.elapsed or 0) .. " · " .. fmtCopper(r.goldDelta or 0),
                color = T.SEMANTIC.SUCCESS,
                glyph = "V",
                borderCol = T.SEMANTIC.SUCCESS,
            }
        end
        if #rowsToShow == 0 then
            rowsToShow[1] = { title = "던전 입장 시 경과 시간·보스 처치 시각·경험치(XP/h)·골드가 자동 기록됩니다.", right = "", color = T.TEXT.MUTED, showIcon = false }
        end
    end

    local hasFilterRow = (self.activeTab == "quests" or self.activeTab == "steps" or self.activeTab == "bosses")
    local visRows = hasFilterRow and (RIGHT_ROWS - 1) or RIGHT_ROWS
    local rowStartY = hasFilterRow and 84 or 52
    local total = #rowsToShow
    local maxOff = math_max(0, total - visRows)
    self.rightOffset = math_max(0, math_min(maxOff, self.rightOffset))
    for i = 1, RIGHT_ROWS do
        local row = self.rightRows[i]
        local data = (i <= visRows) and rowsToShow[self.rightOffset + i] or nil
        if data then
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", self.rightPane, "TOPLEFT", 6, -(rowStartY + (i - 1) * 36))
            row:SetPoint("TOPRIGHT", self.rightPane, "TOPRIGHT", -16, -(rowStartY + (i - 1) * 36))
            row:SetData({
                icon = data.icon,
                fallbackGlyph = data.glyph,
                showIcon = data.showIcon,
                borderCol = data.borderCol,
                title = data.title,
                subtitle = data.subtitle,
                titleCol = data.color,
                rightText = data.right,
                rightCol = data.rightCol or T.TEXT.SECONDARY,
                selected = data.selected,
                sepCol = T.BORDER.SUBTLE,
            })
            row._item = data.item
            row._onActivate = data.onClick
            row:Show()
        else
            row._item = nil
            row._onActivate = nil
            row:Hide()
        end
    end
    if self.rightScrollBar then
        self.rightScrollBar:SetMetrics(self.rightOffset, visRows, total)
    end
end

function DungeonBrowserPage:RenderLeft(query)
    if not self.host then return end
    self.lastQuery = query or ""
    local allD = self:GetMergedDungeonData()
    local filtered = ns.Domain.DungeonBrowserModel.FilterDungeons(allD, self.lastQuery, self.raidFilter)
    local pLv = ns.Api.GameAdapters.GetPlayerLevel()
    if self.selectedDungeon then
        local stillPresent = false
        for i = 1, #filtered do
            if filtered[i] and filtered[i].id == self.selectedDungeon.id then
                stillPresent = true
                break
            end
        end
        if not stillPresent then
            self.selectedDungeon = filtered[1]
            self.selectedBoss = nil
            self.rightOffset = 0
        end
    elseif filtered[1] then
        self.selectedDungeon = filtered[1]
    end
    local total = #filtered
    local maxOff = math_max(0, total - LEFT_ROWS)
    self.leftOffset = math_max(0, math_min(maxOff, self.leftOffset))
    for i = 1, LEFT_ROWS do
        local row = self.leftRows[i]
        local d = filtered[self.leftOffset + i]
        if d then
            local sel = (self.selectedDungeon and self.selectedDungeon.id == d.id)
            row._dungeon = d
            row._left:SetText((sel and "▶ " or "") .. tostring(d.title))
            local c = sel and T.TEXT.GOLD or T.TEXT.PRIMARY
            row._left:SetTextColor(c[1], c[2], c[3], 1)
            local lvBadge = (d.levels and d.levels ~= "") and string.gsub(d.levels, "레벨", "") or (d.isRaid and "60 공대" or "5인")
            if d.isRaid then lvBadge = tostring(d.partySize or 40) .. "인 공대" end
            row._right:SetText(lvBadge)
            local rc = LevelDifficultyColor(d.levels, d.isRaid, pLv)
            row._right:SetTextColor(rc[1], rc[2], rc[3], 1)
            row:SetRowStyle(sel and T.SURFACE.GOLD_TINT or { 0, 0, 0, 0 }, sel and T.BORDER.GOLD or nil, 0, 2, nil, 6)
            row:Show()
        else
            row._dungeon = nil
            row:Hide()
        end
    end
    if self.leftScrollBar then
        self.leftScrollBar:SetMetrics(self.leftOffset, LEFT_ROWS, total)
    end
    self:RenderRight()
end

function DungeonBrowserPage:Build(parent)
    self.host = parent
    local hdr = W.SectionHeader(parent, "던전 통합 도감 (개요 · 보스·드랍 아이콘 · 퀘스트 준비 · 클리어 리포트)")
    hdr:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, 0)
    hdr:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)

    local filterBar = W.PillBar(parent, {
        { value = "all",     label = "전체",    width = 56 },
        { value = "dungeon", label = "5인 던전", width = 76 },
        { value = "raid",    label = "공격대",  width = 66 },
    }, self.raidFilter, function(v)
        DungeonBrowserPage.raidFilter = v
        DungeonBrowserPage.leftOffset = 0
        DungeonBrowserPage:RenderLeft(DungeonBrowserPage.lastQuery)
    end)
    filterBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -28)
    filterBar:SetWidth(220)

    local tabBar = W.PillBar(parent, {
        { value = "overview",  label = "개요",      width = 50 },
        { value = "map",       label = "내부 지도",  width = 70 },
        { value = "bosses",    label = "보스·드랍",  width = 70 },
        { value = "quests",    label = "퀘스트",    width = 56 },
        { value = "steps",     label = "진행 단계",  width = 70 },
        { value = "entrances", label = "입구",      width = 48 },
        { value = "report",    label = "리포트",    width = 56 },
    }, self.activeTab, function(v)
        DungeonBrowserPage.activeTab = v
        DungeonBrowserPage.rightOffset = 0
        DungeonBrowserPage.mapPageIdx = 1
        DungeonBrowserPage:RenderRight()
    end)
    tabBar:SetPoint("TOPLEFT", parent, "TOPLEFT", 242, -28)
    tabBar:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -28)
    self.tabBar = tabBar

    local leftPane = W.Card(parent, 232, 470)
    leftPane:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -60)
    leftPane:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", 0, 14)
    if type(leftPane.EnableMouseWheel) == "function" then
        leftPane:EnableMouseWheel(true)
        leftPane:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            DungeonBrowserPage.leftOffset = DungeonBrowserPage.leftOffset + (delta > 0 and -3 or 3)
            DungeonBrowserPage:RenderLeft(DungeonBrowserPage.lastQuery)
        end)
    end
    for i = 1, LEFT_ROWS do
        local row = W.ListRow(leftPane, 29, function(btn)
            if btn._dungeon then
                DungeonBrowserPage.selectedDungeon = btn._dungeon
                DungeonBrowserPage.selectedBoss = nil
                DungeonBrowserPage.rightOffset = 0
                DungeonBrowserPage:RenderLeft(DungeonBrowserPage.lastQuery)
            end
        end)
        row:SetPoint("TOPLEFT", leftPane, "TOPLEFT", 4, -(6 + (i - 1) * 30))
        row:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -14, -(6 + (i - 1) * 30))
        self.leftRows[i] = row
    end
    local lsb = W.ScrollBar(leftPane, 456, function(newOff)
        DungeonBrowserPage.leftOffset = newOff
        DungeonBrowserPage:RenderLeft(DungeonBrowserPage.lastQuery)
    end)
    lsb:SetPoint("TOPRIGHT", leftPane, "TOPRIGHT", -3, -6)
    lsb:SetPoint("BOTTOMRIGHT", leftPane, "BOTTOMRIGHT", -3, 6)
    self.leftScrollBar = lsb

    local rightPane = W.Card(parent, 526, 470)
    rightPane:SetPoint("TOPLEFT", leftPane, "TOPRIGHT", 10, 0)
    rightPane:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 14)
    self.rightPane = rightPane
    if type(rightPane.EnableMouseWheel) == "function" then
        rightPane:EnableMouseWheel(true)
        rightPane:SetScript("OnMouseWheel", function(_, delta)
            if not delta or delta == 0 then return end
            DungeonBrowserPage.rightOffset = DungeonBrowserPage.rightOffset + (delta > 0 and -3 or 3)
            DungeonBrowserPage:RenderRight()
        end)
    end

    self.rightTitle = W.Label(rightPane, "", "heading", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    self.rightTitle:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 12, -10)
    self.rightTitle:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -12, -10)

    self.rightSub = W.Label(rightPane, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    self.rightSub:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 12, -30)
    self.rightSub:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -12, -30)

    -- 3-metric overview strip
    local metaCard = W.Card(rightPane, 502, 34)
    metaCard:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -50)
    metaCard:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -10, -50)
    W.SetBorderColor(metaCard, T.BORDER.GOLD_SOFT)
    local m1 = W.Label(metaCard, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    m1:SetPoint("LEFT", metaCard, "LEFT", 10, 0)
    local m2 = W.Label(metaCard, "", "small", T.TEXT.PRIMARY, { justifyH = "CENTER", wordWrap = false })
    m2:SetPoint("CENTER", metaCard, "CENTER", 0, 0)
    local m3 = W.Label(metaCard, "", "small", T.SEMANTIC.INFO, { justifyH = "RIGHT", wordWrap = false })
    m3:SetPoint("RIGHT", metaCard, "RIGHT", -10, 0)
    metaCard:Hide()
    self.overviewMetaCard = metaCard
    self.overviewMetaLabels = { m1, m2, m3 }

    -- Quests status filter pill bar + Horde/Alliance faction pill bar
    local qfBar = W.PillBar(rightPane, {
        { value = "all",       label = "전체",   width = 48 },
        { value = "AVAILABLE", label = "미수락", width = 56 },
        { value = "IN_LOG",    label = "진행중", width = 56 },
        { value = "COMPLETED", label = "완료",   width = 48 },
    }, self.questFilter, function(v)
        DungeonBrowserPage.questFilter = v
        DungeonBrowserPage.rightOffset = 0
        DungeonBrowserPage:RenderRight()
    end)
    qfBar:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -50)
    qfBar:SetWidth(232)
    qfBar:Hide()
    self.questFilterBar = qfBar

    local qFacBar = W.PillBar(rightPane, {
        { value = "auto",     label = "내 진영", width = 58 },
        { value = "Horde",    label = "호드",    width = 44 },
        { value = "Alliance", label = "얼라",    width = 44 },
        { value = "All",      label = "전체",    width = 44 },
    }, self.questFaction, function(v)
        DungeonBrowserPage.questFaction = v
        DungeonBrowserPage.rightOffset = 0
        DungeonBrowserPage:RenderRight()
    end)
    qFacBar:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -10, -50)
    qFacBar:SetWidth(224)
    qFacBar:Hide()
    self.questFactionBar = qFacBar

    local bFilterBar = W.PillBar(rightPane, {
        { value = "all",     label = "전체 드랍", width = 70 },
        { value = "class",   label = "내 직업",   width = 62 },
        { value = "upgrade", label = "업글·BiS",  width = 70 },
    }, self.bossDropFilter, function(v)
        DungeonBrowserPage.bossDropFilter = v
        DungeonBrowserPage.rightOffset = 0
        DungeonBrowserPage:RenderRight()
    end)
    bFilterBar:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -50)
    bFilterBar:SetWidth(220)
    bFilterBar:Hide()
    self.bossFilterBar = bFilterBar

    self.overviewBody = W.ScrollText(rightPane, 502, 332, { lineHeight = 18 })
    self.overviewBody:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -90)
    self.overviewBody:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -10, 44)

    -- B5: Interior Map Viewer panel (renders ForeverSuite_Media_Assets dungeon artwork + interactive Boss Pins)
    local mapPanel = W.Card(rightPane, 506, 404)
    mapPanel:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -52)
    mapPanel:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -10, 10)
    W.SetBorderColor(mapPanel, T.BORDER.GOLD_SOFT)
    local mTitle = W.Label(mapPanel, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    mTitle:SetPoint("TOPLEFT", mapPanel, "TOPLEFT", 10, -8)
    mTitle:SetPoint("TOPRIGHT", mapPanel, "TOPRIGHT", -124, -8)
    local mPrev = W.MiniButton(mapPanel, "◀ 이전", 54, 18, function()
        DungeonBrowserPage.mapPageIdx = DungeonBrowserPage.mapPageIdx - 1
        DungeonBrowserPage:RenderRight()
    end, "이전 층/구역 지도")
    mPrev:SetPoint("TOPRIGHT", mapPanel, "TOPRIGHT", -64, -6)
    local mNext = W.MiniButton(mapPanel, "다음 ▶", 54, 18, function()
        DungeonBrowserPage.mapPageIdx = DungeonBrowserPage.mapPageIdx + 1
        DungeonBrowserPage:RenderRight()
    end, "다음 층/구역 지도")
    mNext:SetPoint("TOPRIGHT", mapPanel, "TOPRIGHT", -6, -6)
    local mTex = mapPanel:CreateTexture(nil, "ARTWORK")
    mTex:SetSize(340, 340)
    mTex:SetPoint("TOP", mapPanel, "TOP", 0, -28)
    local mNote = W.Label(mapPanel, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
    mNote:SetPoint("BOTTOMLEFT", mapPanel, "BOTTOMLEFT", 10, 8)
    mNote:SetPoint("BOTTOMRIGHT", mapPanel, "BOTTOMRIGHT", -10, 8)
    self.mapPinButtons = {}
    for idx = 1, 16 do
        local pb = W.MiniButton(mapPanel, tostring(idx), 22, 20, function(btn)
            if btn._bossRec then
                DungeonBrowserPage.selectedBoss = btn._bossRec
                DungeonBrowserPage:SelectSubTab("bosses")
            end
        end, "보스 위치")
        pb:SetActive(true)
        pb:Hide()
        self.mapPinButtons[idx] = pb
    end
    mapPanel:Hide()
    self.mapPanel = mapPanel
    self.mapTex = mTex
    self.mapTitleLbl = mTitle
    self.mapNoteLbl = mNote
    self.mapPrevBtn = mPrev
    self.mapNextBtn = mNext

    local empty = W.EmptyState(rightPane, { title = "던전 데이터 없음", desc = "" })
    empty:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 10, -52)
    empty:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -10, 12)
    self.emptyState = empty

    self.entranceBtn = W.Button(rightPane, "던전 입구 /way 안내 시작", 184, 26, function()
        local d = DungeonBrowserPage.selectedDungeon
        if d and type(d.mapID) == "number" and type(d.x) == "number" and type(d.y) == "number" then
            if ns.Features.NavigationHud then
                ns.Features.NavigationHud:SetTarget(d.mapID, d.x, d.y, d.title .. " 입구")
            end
            ns.Api.SafeAPI.Print("던전 입구 내비게이션: " .. tostring(d.title))
        end
    end, true)
    self.entranceBtn:SetPoint("BOTTOMLEFT", rightPane, "BOTTOMLEFT", 10, 10)
    self.entranceBtn:Hide()

    for i = 1, RIGHT_ROWS do
        local row = W.IconRow(rightPane, 34, function(btn, mouseBtn)
            if type(btn._onActivate) == "function" then btn._onActivate(mouseBtn) end
        end)
        row:SetTooltipHandler(ShowItemHover, HideHover)
        row:SetPoint("TOPLEFT", rightPane, "TOPLEFT", 6, -(52 + (i - 1) * 36))
        row:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -16, -(52 + (i - 1) * 36))
        row:Hide()
        self.rightRows[i] = row
    end

    local rsb = W.ScrollBar(rightPane, 404, function(newOff)
        DungeonBrowserPage.rightOffset = newOff
        DungeonBrowserPage:RenderRight()
    end)
    rsb:SetPoint("TOPRIGHT", rightPane, "TOPRIGHT", -3, -52)
    rsb:SetPoint("BOTTOMRIGHT", rightPane, "BOTTOMRIGHT", -3, 10)
    self.rightScrollBar = rsb
end

function DungeonBrowserPage:SelectSubTab(tabId)
    if type(tabId) ~= "string" or tabId == "" then return false end
    self.activeTab = tabId
    self.rightOffset = 0
    self.mapPageIdx = 1
    if self.tabBar and type(self.tabBar.SetValue) == "function" then
        self.tabBar:SetValue(tabId)
    end
    self:RenderRight()
    return true
end

function DungeonBrowserPage:OnShow()
    self:EnsureDataLoaded()
    self:RenderLeft("")
    ns.UI.CommandHub:RefreshStatusBar()
end

function DungeonBrowserPage:OnSearch(query)
    self.leftOffset = 0
    self:RenderLeft(query)
end

-- S3: 1-Click Boss Strategy Briefing (tank/healer/dps/all) with anti-spam cooldown.
function DungeonBrowserPage:BroadcastBossBriefing(bossEntry, role, channel)
    local targetBoss = bossEntry or self.selectedBoss
    if type(targetBoss) ~= "table" then
        ns.Api.SafeAPI.Print("전송할 보스를 먼저 선택하세요 (/fs dungeons).")
        return false, "NO_BOSS"
    end
    local now = (ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.GetMonotonicTime) == "function")
        and ns.Api.GameAdapters.GetMonotonicTime() or 0
    if not ns.Domain.BossBriefingModel.CanBroadcast(now, self._lastBriefingAt, 5) then
        ns.Api.SafeAPI.Print("보스 브리핑 재전송 대기 중 (5초 쿨다운).")
        return false, "COOLDOWN"
    end
    local lines = ns.Domain.BossBriefingModel.BuildChatLines(targetBoss, role or "all", 3)
    if #lines == 0 then
        return false, "EMPTY_BRIEFING"
    end
    self._lastBriefingAt = now
    local dest = channel
    if not dest then
        local inRaid = ns.Api.GameAdapters and type(ns.Api.GameAdapters.IsInRaidSafe) == "function" and ns.Api.GameAdapters.IsInRaidSafe()
        local inGroup = ns.Api.GameAdapters and type(ns.Api.GameAdapters.IsInGroupSafe) == "function" and ns.Api.GameAdapters.IsInGroupSafe()
        dest = inRaid and "RAID" or (inGroup and "PARTY" or nil)
    end
    for i = 1, #lines do
        if dest and ns.Api.GameAdapters and type(ns.Api.GameAdapters.SendChatSafe) == "function" then
            ns.Api.GameAdapters.SendChatSafe(lines[i], dest)
        else
            ns.Api.SafeAPI.Print(lines[i])
        end
    end
    return true, lines
end

-- A3 / P2-8: In-instance numbered boss route state & ENCOUNTER_END auto-check (12.1 C_Secrets safe).
-- Uses actual merged boss pack via GetMergedDungeonData() + GetBossesForDungeon() and reuses activeRun kill state!
function DungeonBrowserPage:GetBossRouteState(dungeonKey, bosses)
    local activeDungeon = nil
    if (not dungeonKey) and type(self.ResolveCurrentChecklistDungeon) == "function" then
        activeDungeon = self:ResolveCurrentChecklistDungeon()
    end
    local d = activeDungeon or self.selectedDungeon
    local key = dungeonKey or (d and (d.id or d.title)) or ""
    local list = bosses
    if type(list) ~= "table" or #list == 0 then
        if d and type(self.GetMergedDungeonData) == "function" and ns.Domain and ns.Domain.DungeonBrowserModel
            and type(ns.Domain.DungeonBrowserModel.GetBossesForDungeon) == "function"
        then
            local _, allBosses = self:GetMergedDungeonData()
            list = ns.Domain.DungeonBrowserModel.GetBossesForDungeon(allBosses, d)
        end
        if (type(list) ~= "table" or #list == 0) and d and type(d.bosses) == "table" then
            list = d.bosses
        end
        list = list or {}
    end

    local runKey = (self.activeRun and tostring(self.activeRun.dungeonKey or key) .. ":" .. tostring(self.activeRun.startedAt or 0))
        or tostring(key)
    self._killedBossesByRun = self._killedBossesByRun or {}
    local runKills = self._killedBossesByRun[runKey] or {}
    local mergedKilled = {}
    for k, v in pairs(runKills) do
        if v then mergedKilled[k] = true end
    end
    if self.activeRun and ns.Domain and ns.Domain.DungeonChecklistModel
        and type(ns.Domain.DungeonChecklistModel.IsBossKilled) == "function"
    then
        for i = 1, #list do
            local b = list[i]
            if ns.Domain.DungeonChecklistModel.IsBossKilled(b, self.activeRun) then
                if type(b.npcID) == "number" and b.npcID > 0 then mergedKilled[b.npcID] = true end
                if type(b.title) == "string" and b.title ~= "" then mergedKilled[b.title] = true end
                if type(b.name) == "string" and b.name ~= "" then mergedKilled[b.name] = true end
            end
        end
    end
    return ns.Domain.DungeonRouteModel.BuildRouteState(key, list, mergedKilled)
end

function DungeonBrowserPage:OnEncounterEnded(encounterID, encounterName, success)
    if ns.Api and ns.Api.SafeAPI then
        if ns.Api.SafeAPI.IsSecret(success) or ns.Api.SafeAPI.IsSecret(encounterID) or ns.Api.SafeAPI.IsSecret(encounterName) then
            return false
        end
    end
    if success ~= 1 and success ~= true then
        return false
    end
    local d = (type(self.ResolveCurrentChecklistDungeon) == "function" and self:ResolveCurrentChecklistDungeon())
        or self.selectedDungeon
    local key = (d and (d.id or d.title)) or ""
    local runKey = (self.activeRun and tostring(self.activeRun.dungeonKey or key) .. ":" .. tostring(self.activeRun.startedAt or 0))
        or tostring(key)
    self._killedBossesByRun = self._killedBossesByRun or {}
    local runKills = self._killedBossesByRun[runKey]
    if type(runKills) ~= "table" then
        runKills = {}
        self._killedBossesByRun[runKey] = runKills
    end
    -- Keep encounterID in its own string namespace ("enc:<id>") so it NEVER collides with npcID!
    if type(encounterID) == "number" and encounterID > 0 then
        runKills["enc:" .. tostring(encounterID)] = true
    end
    if type(encounterName) == "string" and encounterName ~= "" then
        runKills[encounterName] = true
    end
    local route = self:GetBossRouteState()
    if route and (route.totalCount or 0) > 0 then
        ns.Api.SafeAPI.Print("[던전 동선] " .. ns.Domain.DungeonRouteModel.FormatRouteSummary(route))
    end
    return true
end
