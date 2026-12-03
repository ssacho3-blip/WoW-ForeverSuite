-- Test 42: Clean World Map v2 (Slim Default Bar, 4 Presets, Borderless MapPin, Radius Clustering, Focus Fade)
--          & Full Fog-of-War Reveal (Default ON, Native PIN_FRAME_LEVEL_MAP_EXPLORATION 100% Alpha, Zero-Taint).
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

local WMM = ns.Domain.WorldMapModel
local WMO = ns.Features.WorldMapOverlay
local WMA = ns.Blizzard.WorldMapAdapter

------------------------------------------------------------------------
-- 1. Defaults: Fog-of-War Reveal ON, Preset='quest', Slim Collapsed Bar (32px)
------------------------------------------------------------------------
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapReveal"), true, "worldMapReveal defaults to true (fog-free map)")
assertEq(ns.Api.ProfileStore:Get("ui", "worldMapPreset"), "quest", "worldMapPreset defaults to 'quest'")
WMO:EnsureCard()
assertEq(WMO.collapsed, true, "WorldMapOverlay starts collapsed as a slim coordinate bar")
assertEq(WMO.card:GetHeight(), 32, "Collapsed WorldMapOverlay slim bar height is 32px")
assertEq(WMO.presetBar:IsShown(), false, "Preset bar stays hidden while collapsed")
WMO:SetCollapsed(false)
assertEq(WMO.card:GetHeight(), 250, "Expanded WorldMapOverlay drawer height is 250px")
assertEq(WMO.presetBar:IsShown(), true, "Preset bar shows when expanded")
assertEq(WMO.revealBtn._active, true, "Reveal toggle button is active by default")
WMO:SetCollapsed(true)
assertEq(WMO.card:GetHeight(), 32, "Re-collapsing restores 32px slim bar")

------------------------------------------------------------------------
-- 2. Preset Taxonomy: quest / travel / npc / clean
------------------------------------------------------------------------
assertEq(WMM.AllowsPinKindForPreset("quest", "quest", "all"), true, "quest preset shows quests")
assertEq(WMM.AllowsPinKindForPreset("dungeon", "quest", "all"), true, "quest preset shows dungeon entrances")
assertEq(WMM.AllowsPinKindForPreset("trainer", "quest", "all"), false, "quest preset hides noisy trainers by default")
assertEq(WMM.AllowsPinKindForPreset("service", "quest", "all"), false, "quest preset hides noisy services by default")
assertEq(WMM.AllowsPinKindForPreset("trainer", "quest", "trainer"), false, "category filter intersects strictly within preset (trainer stays hidden in quest preset)")
assertEq(WMM.AllowsPinKindForPreset("dungeon", "quest", "dungeon"), true, "dungeon category works within quest preset")
assertEq(WMM.AllowsPinKindForPreset("trainer", "travel", "trainer"), false, "trainer stays hidden in travel preset even if activeCategory was trainer")
assertEq(WMM.AllowsPinKindForPreset("trainer", "npc", "trainer"), true, "trainer allowed within npc preset")
assertEq(WMM.AllowsPinKindForPreset("quest", "travel", "all"), false, "travel preset hides quests")
assertEq(WMM.AllowsPinKindForPreset("transport", "travel", "all"), true, "travel preset shows transports")
assertEq(WMM.AllowsPinKindForPreset("service", "npc", "all"), true, "npc preset shows services")
assertEq(WMM.AllowsPinKindForPreset("quest_turnin", "clean", "all"), false, "clean preset hides all pins")
assertEq(WMM.AllowsPinKindForPreset("dungeon", "clean", "dungeon"), false, "clean preset hides pins even with category")

------------------------------------------------------------------------
-- 3. Visual Hierarchy, Focus Fade & Zoom Scaling
------------------------------------------------------------------------
local spTurnIn = WMM.GetPinVisualSpec("quest_turnin", { hasSuperTrack = true, zoomFactor = 1.0 })
local spSuper  = WMM.GetPinVisualSpec("quest_active", { isSuperTracked = true, hasSuperTrack = true, zoomFactor = 1.0 })
local spOther  = WMM.GetPinVisualSpec("quest_active", { isSuperTracked = false, hasSuperTrack = true, zoomFactor = 1.0 })
local spStart  = WMM.GetPinVisualSpec("quest", { hasSuperTrack = true, zoomFactor = 1.0 })
local spNormal = WMM.GetPinVisualSpec("quest", { hasSuperTrack = false, zoomFactor = 1.0 })
local spZoomIn = WMM.GetPinVisualSpec("quest_turnin", { hasSuperTrack = false, zoomFactor = 2.0 })

assert(spTurnIn.priority > spSuper.priority and spSuper.priority > spOther.priority and spOther.priority > spStart.priority,
    "Pin visual priority order: turnin > superTracked > active > start")
assertEq(spTurnIn.alpha, 1.0, "Turn-in '?' stays 100% opaque even when another quest is super-tracked")
assertEq(spSuper.alpha, 1.0, "Super-tracked quest stays 100% opaque")
assert(spOther.alpha < 0.7 and spStart.alpha < 0.6, "Non-focused pins fade cleanly when a quest is super-tracked")
assert(spNormal.alpha > spStart.alpha, "Unfocused start pins are brighter than focus-faded ones")
assert(spZoomIn.size >= spTurnIn.size, "Zooming in scales pins smoothly without shrinking")

------------------------------------------------------------------------
-- 4. Radius Clustering (replaces 7-way square fan-out) & Cluster Tooltip
------------------------------------------------------------------------
local projected = {
    { item = { questID = 10, kind = "quest", label = "시작퀘 A" }, sx = 200, sy = 300, spec = WMM.GetPinVisualSpec("quest") },
    { item = { questID = 11, kind = "quest", label = "시작퀘 B" }, sx = 208, sy = 305, spec = WMM.GetPinVisualSpec("quest") },
    { item = { questID = 12, kind = "quest_turnin", label = "[완료 보고] 중요퀘" }, sx = 204, sy = 296, spec = WMM.GetPinVisualSpec("quest_turnin") },
    { item = { questID = 13, kind = "service", label = "여관주인" }, sx = 210, sy = 298, spec = WMM.GetPinVisualSpec("service") },
    { item = { questID = 20, kind = "dungeon", label = "죽음의 폐광 입구" }, sx = 450, sy = 150, spec = WMM.GetPinVisualSpec("dungeon") },
}
local clusters = WMM.ClusterScreenPins(projected, 20)
assertEq(#clusters, 2, "4 nearby pins merge into 1 cluster while distant dungeon stays separate")
assertEq(clusters[1].rep.kind, "quest_turnin", "Highest-priority '?' turn-in is promoted as cluster representative")
assertEq(clusters[1].count, 4, "Cluster records exact merged count=4")
assertEq(clusters[2].rep.kind, "dungeon", "Separate dungeon entrance forms cluster #2")
local tip = WMM.FormatClusterTooltip(clusters[1])
assert(string.find(tip, "[완료 보고] 중요퀘", 1, true) ~= nil, "Cluster tooltip starts with representative title")
assert(string.find(tip, "시작퀘 A", 1, true) ~= nil and string.find(tip, "여관주인", 1, true) ~= nil, "Cluster tooltip lists merged entries")

------------------------------------------------------------------------
-- 5. Clean Preset Hides Pins WITHOUT Disabling Fog-of-War Reveal
------------------------------------------------------------------------
__FS_LOAD_DATA_ADDON("ForeverSuite_Data_MapExtra")
WMO:SetPreset("clean")
local metrics = { left = 100, bottom = 100, width = 800, height = 600, scale = 1.0, clip = { left = 100, right = 900, bottom = 100, top = 700 } }
local shownClean = WMO:RenderCanvasPins(1411, metrics)
assertEq(shownClean, 0, "Clean preset renders 0 pins")
local revFallback = WMO:RenderMapExtras(1411, metrics)
assert(revFallback > 0, "Fog-of-War reveal still renders all Durotar sub-tiles in clean preset (got=" .. tostring(revFallback) .. ")")
WMO:SetPreset("quest")

------------------------------------------------------------------------
-- 6. Zero-Taint Native Exploration-Layer Fog Reveal (Alpha 1.0, Underneath Pins)
------------------------------------------------------------------------
local savedChild = _G.WorldMapFrame.ScrollContainer.Child
local savedGetMgr = _G.WorldMapFrame.GetPinFrameLevelsManager
local savedGetAlpha = _G.WorldMapFrame.GetGlobalAlpha
local mockCanvas = CreateFrame("Frame", nil, _G.WorldMapFrame.ScrollContainer)
mockCanvas:SetFrameLevel(5)
_G.WorldMapFrame.ScrollContainer.Child = mockCanvas
_G.WorldMapFrame.GetPinFrameLevelsManager = function()
    return {
        GetValidFrameLevel = function(_, key)
            return (key == "PIN_FRAME_LEVEL_MAP_EXPLORATION") and 1001 or 2000
        end,
    }
end
_G.WorldMapFrame.GetGlobalAlpha = function() return 0.9 end

local duroTiles = WMM.FilterRevealTiles(_G.ForeverSuiteData.packs.map_reveal.entries, 1411)
local okNative, nCount = WMA:RenderNativeReveal(1411, duroTiles, {})
assertEq(okNative, true, "Native exploration-layer reveal succeeds when ScrollContainer.Child is present")
assert(type(nCount) == "number" and nCount >= 10, "Native reveal renders all Durotar unexplored sub-tiles (got=" .. tostring(nCount) .. ")")
assert(WMA._revealFrame ~= nil and WMA._revealFrame:IsShown() == true, "Native reveal frame is shown")
assertEq(WMA._revealFrame:GetFrameLevel(), 1001, "Native reveal sits strictly at PIN_FRAME_LEVEL_MAP_EXPLORATION underneath pins")
assertEq(WMA._revealFrame:GetAlpha(), 1, "Native reveal inherits parent canvas alpha (1.0, never double-multiplied)")
assertEq(WMA._revealTiles[1]:GetAlpha(), 1, "Unexplored map tiles render at full 100% alpha (zero fog)")

-- Regression: PillBar SetValue syncs presetBar highlight and resets activeCategory to 'all'
WMO.activeCategory = "trainer"
WMO:SetPreset("travel")
assertEq(WMO.presetBar._value, "travel", "SetPreset syncs presetBar active value via SetValue()")
assertEq(WMO.activeCategory, "all", "SetPreset resets activeCategory to 'all'")
WMO:SetPreset("quest")
assertEq(WMO.presetBar._value, "quest", "SetPreset restores quest preset highlight")

-- Regression: Native reveal cache key distinguishes different explored sets of identical count ({A} vs {B})
local okR1 = WMA:RenderNativeReveal(1411, duroTiles, { [8073637] = true })
local sig1 = WMA._revealSig
local okR2 = WMA:RenderNativeReveal(1411, duroTiles, { [8074089] = true })
local sig2 = WMA._revealSig
assertEq(okR1, true, "First exploredSet renders cleanly")
assertEq(okR2, true, "Second exploredSet of same size renders cleanly")
assert(sig1 ~= sig2, "Native reveal cache signature distinguishes {8073637} from {8074089}")

-- Regression: MapPin hover state does not corrupt _baseAlpha when Configure runs while hovered
local hoverPin = WMO:EnsureCanvasPin(1)
hoverPin:Configure("Interface\\GossipFrame\\AvailableQuestIcon", 15, 0.45, false, 1)
hoverPin:FireScript("OnEnter")
assertEq(hoverPin:GetAlpha(), 1.0, "Hovered pin brightens to 1.0")
hoverPin:Configure("Interface\\GossipFrame\\AvailableQuestIcon", 15, 0.86, false, 1)
assertEq(hoverPin:GetAlpha(), 1.0, "Pin stays 1.0 while hovered during Configure update")
hoverPin:FireScript("OnLeave")
assertEq(hoverPin:GetAlpha(), 0.86, "OnLeave restores latest _baseAlpha (0.86), not stale pre-update 0.45")

-- Toggling worldMapReveal=false hides native reveal cleanly
ns.Api.ProfileStore:Set("ui", "worldMapReveal", false)
WMO.showFogReveal = false
WMO:RenderMapExtras(1411, metrics)
assertEq(WMA._revealFrame:IsShown(), false, "Disabling worldMapReveal hides native reveal frame")

-- Restore
ns.Api.ProfileStore:Set("ui", "worldMapReveal", true)
WMO.showFogReveal = true
WMA:HideNativeReveal()
WMA._revealFrame = nil
WMA._revealTiles = {}
_G.WorldMapFrame.ScrollContainer.Child = savedChild
_G.WorldMapFrame.GetPinFrameLevelsManager = savedGetMgr
_G.WorldMapFrame.GetGlobalAlpha = savedGetAlpha
WMO:InvalidatePinCache()

print("OK: 42_clean_worldmap_and_fog_reveal")
