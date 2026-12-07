-- Module: Features/ThreatMeterHud.lua
-- Responsibility: Zero-Taint Secret-Safe Threat Meter HUD (cancels ticker OOC -> 0% idle CPU; never touches nameplates).
-- Layer: Features (uses UI/Widgets + Domain/ThreatModel + Api/GameAdapters).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local ipairs = ipairs

local MAX_ROWS = 6
local NARROW_MAX_ROWS = 4
local NARROW_VIEWPORT_WIDTH = 1316
local METER_WIDTH = 184
local ROW_HEIGHT = 16
local DEFAULT_HEIGHT = 88

local ThreatMeterHud = {
    card = nil,
    headerLbl = nil,
    rows = {},
    ticker = nil,
    lastSnapshot = nil,
}
ns.Features.ThreatMeterHud = ThreatMeterHud

function ThreatMeterHud:GetMaxVisibleRows()
    local sw = (_G.UIParent and type(_G.UIParent.GetWidth) == "function") and _G.UIParent:GetWidth() or 1366
    if type(sw) == "number" and sw > 0 and sw < NARROW_VIEWPORT_WIDTH then
        return NARROW_MAX_ROWS
    end
    return MAX_ROWS
end

local function ToneColor(tone)
    if tone == "GOLD" then return T.TEXT.GOLD end
    if tone == "DANGER" then return T.SEMANTIC.DANGER end
    if tone == "WARN" then return T.SEMANTIC.WARN end
    if tone == "MUTED" then return T.TEXT.MUTED end
    return T.TEXT.PRIMARY
end

function ThreatMeterHud:Init()
    if self.card then
        return self.card
    end
    -- WoW 1.60.1 native damagemeters atlases (feature-detected) with translucent dark glass fallback
    local card = W.HudGlass(_G.UIParent, METER_WIDTH, DEFAULT_HEIGHT, "ForeverSuiteThreatMeter", T.ELEVATION.L0_HUD, {
        bg = { 0.042, 0.038, 0.048, 0.64 },
        border = T.BORDER.HUD_GLASS,
    })
    if T.TrySetAtlas and card._fsBg and T.TrySetAtlas(card._fsBg, "damagemeters-background", false) then
        card._fsUsesNativeAtlas = true
    end
    local hdrBar = card:CreateTexture(nil, "BACKGROUND", nil, 0)
    hdrBar:SetHeight(20)
    hdrBar:SetPoint("TOPLEFT", card, "TOPLEFT", 1, -1)
    hdrBar:SetPoint("TOPRIGHT", card, "TOPRIGHT", -1, -1)
    if not (T.TrySetAtlas and T.TrySetAtlas(hdrBar, "ui-damagemeters-header-bar", false)) then
        hdrBar:SetColorTexture(0.11, 0.09, 0.07, 0.72)
    end
    local hdr = W.Label(card, "★ 위협 수준 (Threat)", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false, outline = "OUTLINE" })
    hdr:SetPoint("TOPLEFT", card, "TOPLEFT", 8, -4)
    hdr:SetPoint("TOPRIGHT", card, "TOPRIGHT", -8, -4)
    local hdrRule = card:CreateTexture(nil, "ARTWORK")
    hdrRule:SetHeight(T.PixelSize(card, 1))
    hdrRule:SetPoint("TOPLEFT", card, "TOPLEFT", 6, -19)
    hdrRule:SetPoint("TOPRIGHT", card, "TOPRIGHT", -6, -19)
    hdrRule:SetColorTexture(T.BORDER.GOLD_SOFT[1], T.BORDER.GOLD_SOFT[2], T.BORDER.GOLD_SOFT[3], 0.55)

    for i = 1, MAX_ROWS do
        local row = W.ListRow(card, ROW_HEIGHT, nil)
        row:SetPoint("TOPLEFT", card, "TOPLEFT", 4, -(21 + (i - 1) * ROW_HEIGHT))
        row:SetPoint("TOPRIGHT", card, "TOPRIGHT", -4, -(21 + (i - 1) * ROW_HEIGHT))
        -- B1: Rows have no click handlers; disable mouse on rows so dragging ANY part of the card works seamlessly
        if type(row.EnableMouse) == "function" then
            row:EnableMouse(false)
        end
        row:Hide()
        self.rows[i] = row
    end

    card:Hide()
    if type(card.HookScript) == "function" then
        card:HookScript("OnHide", function(selfFrame)
            if selfFrame._fsDirectDragging then
                selfFrame._fsDirectDragging = false
                if type(selfFrame.StopMovingOrSizing) == "function" then
                    selfFrame:StopMovingOrSizing()
                end
                if ns.UI and ns.UI.HudLayout and type(ns.UI.HudLayout.SaveCurrentPosition) == "function" then
                    ns.UI.HudLayout:SaveCurrentPosition("threatMeter")
                end
            end
        end)
    end
    self.card = card
    self.headerLbl = hdr

    -- One-shot migration of untouched legacy defaults (BOTTOMRIGHT -12, 80 | TOP -256, -20 | TOPRIGHT -200, -20)
    -- to upper-center-left TOP -228, -96 (clears MinimapCluster 256px, BuffFrame, TargetFrame, NavArrow, QuickDock)
    local ps = ns.Api and ns.Api.ProfileStore
    local alreadyMigrated = ps and ps:Get("combat", "threatAnchorMigratedV655") == true
    local savedLayout = ps and ps:GetLayout("threatMeter")
    if (not alreadyMigrated)
        and type(savedLayout) == "table"
        and (savedLayout.scale == nil or savedLayout.scale == 1.0)
        and (savedLayout.relPoint == nil or savedLayout.relPoint == savedLayout.point)
        and (
            (savedLayout.point == "BOTTOMRIGHT" and savedLayout.x == -12 and savedLayout.y == 80)
            or (savedLayout.point == "TOP" and savedLayout.x == -256 and savedLayout.y == -20)
            or (savedLayout.point == "TOPRIGHT" and savedLayout.x == -200 and savedLayout.y == -20)
        )
    then
        ps:SetLayout("threatMeter", {
            point = "TOP",
            relPoint = "TOP",
            x = -228,
            y = -96,
            scale = 1.0,
        })
    end
    if ps and not alreadyMigrated then
        ps:Set("combat", "threatAnchorMigratedV655", true)
    end

    ns.UI.HudLayout:Register("threatMeter", card, {
        point = "TOP",
        relPoint = "TOP",
        x = -228,
        y = -96,
    }, "위협 수준 미터", nil, { pinTop = true })
    if type(ns.UI.HudLayout.EnableDirectDrag) == "function" then
        ns.UI.HudLayout:EnableDirectDrag("threatMeter", card, {
            requireShift = false,
            allowInCombat = true,
        })
    end
    return card
end

function ThreatMeterHud:StopTicker()
    if self.ticker then
        ns.Api.GameAdapters.CancelTicker(self.ticker)
        self.ticker = nil
    end
end

function ThreatMeterHud:Refresh(inCombatOverride)
    self:Init()
    if ns.UI.HudLayout and ns.UI.HudLayout:IsUnlocked() then
        return nil
    end
    local enabled = ns.Api.ProfileStore:Get("combat", "showThreatMeter") ~= false
    local inCombat = (inCombatOverride == true)
        or (inCombatOverride == nil and ns.Api.SafeAPI.InCombat() == true)
    if not enabled or not inCombat then
        self:StopTicker()
        self.card:Hide()
        return nil
    end
    -- Ensure live ticker even if enabled mid-combat or after mid-combat /reload (F4)
    if not self.ticker then
        self.ticker = ns.Api.GameAdapters.StartTicker(0.25, function()
            ThreatMeterHud:Refresh()
        end)
    end

    local units = ns.Api.GameAdapters.GetRosterUnitTokens()
    local samples = {}
    for _, u in ipairs(units) do
        local s = ns.Api.GameAdapters.GetUnitThreatSample(u, "target")
        if s then
            samples[#samples + 1] = s
        end
    end

    local maxRows = self:GetMaxVisibleRows()
    local snap = ns.Domain.ThreatModel.BuildSnapshot(samples, maxRows)
    self.lastSnapshot = snap

    if snap.mode == "EMPTY" then
        self.card:Hide()
        return snap
    end

    if snap.mode == "SECRET_LOCKED" then
        self.headerLbl:SetText("★ 위협 수준 · 집계 불가")
        W.SetBorderColor(self.card, T.BORDER.HAIRLINE)
    elseif snap.warning then
        self.headerLbl:SetText("★ 위협 수준 · 어그로 주의!")
        W.SetBorderColor(self.card, T.SEMANTIC.DANGER)
    else
        self.headerLbl:SetText("★ 위협 수준 (Threat)")
        W.SetBorderColor(self.card, T.BORDER.GOLD_SOFT)
    end

    local count = #snap.rows
    for i = 1, MAX_ROWS do
        local row = self.rows[i]
        local r = snap.rows[i]
        if r then
            local col = ToneColor(r.tone)
            local barCol = (r.class and T.CLASS_COLORS and T.CLASS_COLORS[r.class]) or col
            row._left:SetText(r.name)
            row._left:SetTextColor(col[1], col[2], col[3], 1)
            row._right:SetText(r.rightText)
            row._right:SetTextColor(col[1], col[2], col[3], 1)
            row:SetRowStyle({ col[1] * 0.12, col[2] * 0.12, col[3] * 0.12, 0.25 }, col, 0, 3, nil, 8)
            if type(row.SetGauge) == "function" then
                local pct = (type(r.ratio) == "number") and (r.ratio * 100) or 0
                row:SetGauge(pct, { barCol[1], barCol[2], barCol[3], 0.62 }, METER_WIDTH - 8)
            end
            row:Show()
        else
            if type(row.SetGauge) == "function" then row:SetGauge(0, nil) end
            row:Hide()
        end
    end

    self.card:SetHeight(24 + count * ROW_HEIGHT)
    self.card:Show()
    return snap
end

function ThreatMeterHud:OnCombatStart()
    if ns.Api.ProfileStore:Get("combat", "showThreatMeter") == false then
        return
    end
    self:Refresh(true)
    if not self.ticker then
        self.ticker = ns.Api.GameAdapters.StartTicker(0.25, function()
            ThreatMeterHud:Refresh()
        end)
    end
end

function ThreatMeterHud:OnCombatEnd()
    self:StopTicker()
    if self.card then
        self.card:Hide()
    end
end
