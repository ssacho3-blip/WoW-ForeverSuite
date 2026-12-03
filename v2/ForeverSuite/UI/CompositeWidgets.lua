-- Module: UI/CompositeWidgets.lua
-- Responsibility: Strangler Fig composite widget slice attached to ns.UI.Widgets.
-- Layer: UI
local _, ns = ...
local W = ns.UI.Widgets
local T = ns.UI.Tokens
local Motion = ns.UI.Motion
local PaintBox = W._CompositePaintBox
local ipairs = ipairs
local pairs = pairs
local tostring = tostring
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local table_insert = table.insert
local string_gsub = string.gsub
local string_sub = string.sub

-- 22. GroupedTabRail: 4-group purpose-driven navigation rail with 150ms sliding gold active indicator & optional badges
function W.GroupedTabRail(parent, width, groups, onSelect)
    local rail = CreateFrame("Frame", nil, parent)
    rail:SetWidth(width or 168)
    PaintBox(rail, T.SURFACE.SUNKEN, T.BORDER.SUBTLE)
    rail._buttons = {}
    rail._byId = {}
    rail._dividers = {}
    rail._headers = {}
    rail._activeId = nil
    rail._indicatorY = -26

    local sliderInd = rail:CreateTexture(nil, "OVERLAY", nil, 3)
    sliderInd:SetSize(3, 18)
    sliderInd:SetPoint("TOPLEFT", rail, "TOPLEFT", 5, -26)
    sliderInd:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
    sliderInd:Hide()
    rail._activeIndicator = sliderInd

    function rail:SetActive(id)
        self._activeId = id
        local targetY = nil
        for _, item in ipairs(self._buttons) do
            local active = (item.id == id)
            local bg = active and T.SURFACE.GOLD_ACTIVE or { 0, 0, 0, 0 }
            item.btn._fsBg:SetColorTexture(bg[1], bg[2], bg[3], bg[4])
            local tc = active and T.TEXT.GOLD or T.TEXT.SECONDARY
            item.btn._label:SetTextColor(tc[1], tc[2], tc[3], tc[4])
            if item.icon and type(item.icon.SetVertexColor) == "function" then
                if active then
                    pcall(item.icon.SetVertexColor, item.icon, 1.0, 0.96, 0.86, 1.0)
                else
                    pcall(item.icon.SetVertexColor, item.icon, 0.78, 0.75, 0.70, 0.85)
                end
            end
            if active then
                if self._activeIndicator then
                    item.accent:Hide()
                else
                    item.accent:Show()
                end
                targetY = item.yPos
            else
                item.accent:Hide()
            end
        end
        if targetY ~= nil and self._activeIndicator then
            local destY = targetY - 4
            local fromY = self._indicatorY or destY
            self._activeIndicator:Show()
            if Motion and type(Motion.Tween) == "function" and math.abs(destY - fromY) > 0.5 then
                Motion.Tween(self, "tabIndicatorY", fromY, destY, 0.15, function(curY)
                    self._indicatorY = curY
                    self._activeIndicator:ClearAllPoints()
                    self._activeIndicator:SetPoint("TOPLEFT", self, "TOPLEFT", 5, curY)
                end)
            else
                self._indicatorY = destY
                self._activeIndicator:ClearAllPoints()
                self._activeIndicator:SetPoint("TOPLEFT", self, "TOPLEFT", 5, destY)
            end
        end
    end

    function rail:SetBadge(id, count)
        local item = self._byId[id]
        if not (item and item.badge) then return end
        local n = tonumber(count) or 0
        if n > 0 then
            item.badge:SetText(n > 99 and "99+" or tostring(n))
            item.badge:Show()
        else
            item.badge:SetText("")
            item.badge:Hide()
        end
    end

    local y = -8
    for gIdx, grp in ipairs(groups or {}) do
        if gIdx > 1 then
            y = y - 6
            local div = rail:CreateTexture(nil, "ARTWORK")
            div:SetHeight(T.PixelSize(rail, 1))
            div:SetPoint("TOPLEFT", rail, "TOPLEFT", 10, y)
            div:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -10, y)
            div:SetColorTexture(T.BORDER.SUBTLE[1], T.BORDER.SUBTLE[2], T.BORDER.SUBTLE[3], 0.6)
            rail._dividers[#rail._dividers + 1] = div
            y = y - 8
        end

        local gHdr = W.Label(rail, grp.title or "", "small", T.TEXT.MUTED, { justifyH = "LEFT", wordWrap = false })
        gHdr:SetPoint("TOPLEFT", rail, "TOPLEFT", 12, y)
        rail._headers[#rail._headers + 1] = gHdr
        y = y - 18

        for _, def in ipairs(grp.items or {}) do
            local btn = CreateFrame("Button", nil, rail)
            btn:SetHeight(26)
            btn:SetPoint("TOPLEFT", rail, "TOPLEFT", 5, y)
            btn:SetPoint("TOPRIGHT", rail, "TOPRIGHT", -5, y)
            PaintBox(btn, { 0, 0, 0, 0 }, nil)

            local accent = btn:CreateTexture(nil, "ARTWORK")
            accent:SetWidth(3)
            accent:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, -4)
            accent:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 0, 4)
            accent:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
            accent:Hide()

            local iconTex = nil
            local textLeft = 11
            if def.icon and def.icon ~= "" then
                iconTex = btn:CreateTexture(nil, "ARTWORK")
                iconTex:SetSize(16, 16)
                iconTex:SetPoint("LEFT", btn, "LEFT", 9, 0)
                if type(iconTex.SetTexture) == "function" then
                    pcall(iconTex.SetTexture, iconTex, def.icon)
                end
                if type(iconTex.SetTexCoord) == "function" then
                    local tr = T.ICON.TRIM
                    pcall(iconTex.SetTexCoord, iconTex, tr[1], tr[2], tr[3], tr[4])
                end
                if type(iconTex.SetVertexColor) == "function" then
                    pcall(iconTex.SetVertexColor, iconTex, 0.78, 0.75, 0.70, 0.85)
                end
                btn._icon = iconTex
                textLeft = 30
            end

            local lbl = W.Label(btn, def.label or def.id, "body", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = false })
            lbl:SetPoint("LEFT", btn, "LEFT", textLeft, 0)
            lbl:SetPoint("RIGHT", btn, "RIGHT", -30, 0)
            btn._label = lbl

            local badge = W.Label(btn, "", "small", T.TEXT.GOLD, { justifyH = "RIGHT", wordWrap = false })
            badge:SetPoint("RIGHT", btn, "RIGHT", -8, 0)
            badge:Hide()

            btn:SetScript("OnEnter", function(self)
                if rail._activeId ~= def.id then
                    self._fsBg:SetColorTexture(T.SURFACE.HOVER[1], T.SURFACE.HOVER[2], T.SURFACE.HOVER[3], 0.55)
                end
            end)
            btn:SetScript("OnLeave", function(self)
                if rail._activeId ~= def.id then
                    self._fsBg:SetColorTexture(0, 0, 0, 0)
                end
            end)
            btn:SetScript("OnClick", function()
                rail:SetActive(def.id)
                if onSelect then onSelect(def.id) end
            end)

            local rec = { id = def.id, btn = btn, accent = accent, badge = badge, icon = iconTex, yPos = y }
            table_insert(rail._buttons, rec)
            rail._byId[def.id] = rec
            y = y - 28
        end
    end

    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(rail, function(f)
            if f._fsBg then
                f._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            W.SetBorderColor(f, T.BORDER.SUBTLE)
            if f._activeIndicator then
                f._activeIndicator:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
            end
            for _, d in ipairs(f._dividers or {}) do
                d:SetColorTexture(T.BORDER.SUBTLE[1], T.BORDER.SUBTLE[2], T.BORDER.SUBTLE[3], 0.6)
            end
            for _, h in ipairs(f._headers or {}) do
                h:SetTextColor(T.TEXT.MUTED[1], T.TEXT.MUTED[2], T.TEXT.MUTED[3], 1)
            end
            for _, item in ipairs(f._buttons or {}) do
                if item.accent then
                    item.accent:SetColorTexture(T.BORDER.GOLD[1], T.BORDER.GOLD[2], T.BORDER.GOLD[3], 1)
                end
                if item.badge then
                    item.badge:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
                end
            end
            if f._activeId then
                f:SetActive(f._activeId)
            end
        end)
    end

    return rail
end

-- 23. ActionInputBar: Inline EditBox(es) + Gold submit button (Zero-Slash input workflows)
function W.ActionInputBar(parent, fields, submitLabel, onSubmit)
    local bar = CreateFrame("Frame", nil, parent)
    bar:SetHeight(28)
    bar._inputs = {}

    local function Submit()
        local vals = {}
        for _, rec in ipairs(bar._inputs) do
            vals[rec.key] = (rec.box:GetText() or "")
        end
        if onSubmit then
            local clear = onSubmit(vals, bar)
            if clear ~= false then
                for _, rec in ipairs(bar._inputs) do
                    if not rec.keepValue then
                        rec.box:SetText("")
                    end
                    rec.box:ClearFocus()
                end
            end
        end
    end

    local x = 0
    for _, fdef in ipairs(fields or {}) do
        local bw = fdef.width or 160
        local box = W.SearchBox(bar, bw, fdef.placeholder or "", nil)
        box:SetPoint("LEFT", bar, "LEFT", x, 0)
        box:SetScript("OnEnterPressed", function()
            Submit()
        end)
        table_insert(bar._inputs, { key = fdef.key or "text", box = box, keepValue = fdef.keepValue == true })
        x = x + bw + 6
    end

    local btn = W.Button(bar, submitLabel or "실행", 96, 24, Submit, true)
    btn:SetPoint("LEFT", bar, "LEFT", x, 0)
    bar._submitBtn = btn

    function bar:GetInput(key)
        for _, rec in ipairs(self._inputs) do
            if rec.key == key then return rec.box end
        end
        return self._inputs[1] and self._inputs[1].box or nil
    end

    function bar:SetValue(key, text)
        local box = self:GetInput(key)
        if box then box:SetText(tostring(text or "")) end
    end

    return bar
end

-- 24. CopyPasteModal: Singleton L3_OVERLAY modal for URL copy & Profile Export/Import (zero slash required)
local sharedCopyModal = nil

function W.CopyPasteModal()
    if sharedCopyModal then
        return sharedCopyModal
    end

    local modal = W.Window("ForeverSuiteV3CopyPasteModal", 520, 232, "★ 복사 · 붙여넣기")
    modal:SetFrameStrata(T.ELEVATION.L3_OVERLAY)
    modal:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 40)

    local sub = W.Label(modal, "", "small", T.TEXT.SECONDARY, { justifyH = "LEFT", wordWrap = true })
    sub:SetPoint("TOPLEFT", modal, "TOPLEFT", 16, -50)
    sub:SetPoint("TOPRIGHT", modal, "TOPRIGHT", -16, -50)

    local scroll = CreateFrame("ScrollFrame", nil, modal)
    scroll:SetPoint("TOPLEFT", modal, "TOPLEFT", 16, -84)
    scroll:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -16, 68)
    if type(scroll.SetClipsChildren) == "function" then
        pcall(scroll.SetClipsChildren, scroll, true)
    end
    PaintBox(scroll, T.SURFACE.SUNKEN, T.BORDER.GOLD_SOFT)

    local box = CreateFrame("EditBox", nil, scroll)
    if type(W.RegisterEditBox) == "function" then W.RegisterEditBox(box) end
    box:SetWidth(464)
    box:SetHeight(76)
    box:SetAutoFocus(false)
    box:SetTextInsets(8, 8, 6, 6)
    box:SetFontObject(T.GetFont("mono"))
    if type(box.SetMultiLine) == "function" then box:SetMultiLine(true) end
    if type(box.SetMaxLetters) == "function" then box:SetMaxLetters(0) end
    if type(scroll.SetScrollChild) == "function" then
        pcall(scroll.SetScrollChild, scroll, box)
    else
        box:SetPoint("TOPLEFT", scroll, "TOPLEFT", 0, 0)
        box:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", -12, 0)
    end
    local sb = nil
    local function SyncModalScrollBar()
        if not sb then return end
        local cur = (type(scroll.GetVerticalScroll) == "function" and scroll:GetVerticalScroll()) or 0
        local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
        local vh = (type(scroll.GetHeight) == "function" and scroll:GetHeight()) or 76
        if maxS > 0 then
            sb:SetMetrics(cur, math.max(1, vh), vh + maxS)
        else
            sb:SetMetrics(0, 1, 0)
        end
    end
    if type(W.ScrollBar) == "function" then
        sb = W.ScrollBar(scroll, 76, function(newOff)
            if type(scroll.SetVerticalScroll) == "function" then
                local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
                local t = math.max(0, math.min(maxS, newOff or 0))
                pcall(scroll.SetVerticalScroll, scroll, t)
            end
        end)
        sb:SetPoint("TOPRIGHT", scroll, "TOPRIGHT", -2, -2)
        sb:SetPoint("BOTTOMRIGHT", scroll, "BOTTOMRIGHT", -2, 2)
        scroll._scrollBar = sb
    end
    if type(scroll.EnableMouse) == "function" then
        scroll:EnableMouse(true)
        scroll:SetScript("OnMouseDown", function()
            if type(box.SetFocus) == "function" then box:SetFocus() end
        end)
    end
    if type(scroll.EnableMouseWheel) == "function" and type(scroll.SetVerticalScroll) == "function" then
        scroll:EnableMouseWheel(true)
        scroll:SetScript("OnMouseWheel", function(self, delta)
            if type(self.UpdateScrollChildRect) == "function" then pcall(self.UpdateScrollChildRect, self) end
            local cur = (type(self.GetVerticalScroll) == "function" and self:GetVerticalScroll()) or 0
            local maxS = (type(self.GetVerticalScrollRange) == "function" and self:GetVerticalScrollRange()) or 0
            local nxt = cur - (delta * 24)
            if nxt < 0 then nxt = 0 end
            if nxt > maxS then nxt = maxS end
            self:SetVerticalScroll(nxt)
            SyncModalScrollBar()
        end)
    end
    box:SetScript("OnTextChanged", function()
        if type(scroll.UpdateScrollChildRect) == "function" then pcall(scroll.UpdateScrollChildRect, scroll) end
        SyncModalScrollBar()
    end)
    box:SetScript("OnCursorChanged", function(_, _, y, _, ch)
        if type(scroll.GetVerticalScroll) ~= "function" or type(scroll.SetVerticalScroll) ~= "function" then return end
        if type(scroll.UpdateScrollChildRect) == "function" then pcall(scroll.UpdateScrollChildRect, scroll) end
        local vh = (type(scroll.GetHeight) == "function" and scroll:GetHeight()) or 76
        local cur = scroll:GetVerticalScroll() or 0
        local maxS = (type(scroll.GetVerticalScrollRange) == "function" and scroll:GetVerticalScrollRange()) or 0
        local top = -(y or 0)
        local bot = top + (ch or 14)
        local nxt = cur
        if top < cur then nxt = top elseif bot > (cur + vh) then nxt = bot - vh end
        if nxt < 0 then nxt = 0 end
        if nxt > maxS then nxt = maxS end
        if nxt ~= cur then pcall(scroll.SetVerticalScroll, scroll, nxt) end
        SyncModalScrollBar()
    end)
    if type(modal.HookScript) == "function" then
        pcall(modal.HookScript, modal, "OnHide", function()
            if type(box.ClearFocus) == "function" then pcall(box.ClearFocus, box) end
        end)
    end
    if T and type(T.RegisterSurface) == "function" then
        T.RegisterSurface(scroll, function(sf)
            if sf._fsBg then
                sf._fsBg:SetColorTexture(T.SURFACE.SUNKEN[1], T.SURFACE.SUNKEN[2], T.SURFACE.SUNKEN[3], T.SURFACE.SUNKEN[4] or 1)
            end
            W.SetBorderColor(sf, T.BORDER.GOLD_SOFT)
            sub:SetTextColor(T.TEXT.SECONDARY[1], T.TEXT.SECONDARY[2], T.TEXT.SECONDARY[3], 1)
        end)
    end
    modal._scrollFrame = scroll

    local statusLbl = W.Label(modal, "", "small", T.TEXT.GOLD, { justifyH = "LEFT", wordWrap = false })
    statusLbl:SetPoint("BOTTOMLEFT", modal, "BOTTOMLEFT", 16, 48)
    statusLbl:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -16, 48)

    local function ExecuteImportSubmit()
        if type(modal._onSubmit) == "function" then
            local raw = string_gsub(box:GetText() or "", "%s+", "")
            local ok, msg = modal._onSubmit(raw)
            if msg then
                statusLbl:SetText(tostring(msg))
                local c = ok and T.SEMANTIC.SUCCESS or T.SEMANTIC.DANGER
                statusLbl:SetTextColor(c[1], c[2], c[3], 1)
            end
            if ok then
                box:ClearFocus()
            end
        end
    end

    local actionBtn = W.Button(modal, "가져오기 적용", 116, 26, ExecuteImportSubmit, true)
    actionBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -96, 14)

    local closeBtn = W.Button(modal, "닫기", 72, 26, function()
        box:ClearFocus()
        modal:Hide()
    end)
    closeBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -16, 14)

    local selectAllBtn = W.Button(modal, "전체 선택", 84, 26, function()
        if type(box.SetFocus) == "function" then box:SetFocus() end
        if type(box.HighlightText) == "function" then box:HighlightText() end
    end)
    selectAllBtn:SetPoint("BOTTOMLEFT", modal, "BOTTOMLEFT", 16, 14)

    box:SetScript("OnEscapePressed", function(self)
        self:ClearFocus()
        modal:Hide()
    end)
    box:SetScript("OnEnterPressed", function(self)
        if modal._mode == "import" then
            ExecuteImportSubmit()
        else
            self:ClearFocus()
        end
    end)

    modal._sub = sub
    modal._box = box
    modal._status = statusLbl
    modal._actionBtn = actionBtn
    modal._mode = "export"
    modal._onSubmit = nil

    function modal:OpenExport(titleText, subtitleText, text)
        self._mode = "export"
        self._onSubmit = nil
        if type(self._box.SetMaxLetters) == "function" then self._box:SetMaxLetters(0) end
        self._title:SetText("★ " .. tostring(titleText or "복사"))
        self._sub:SetText(tostring(subtitleText or "아래 텍스트를 선택한 뒤 Ctrl+C (Cmd+C) 로 복사하세요."))
        self._status:SetText("Ctrl+C (또는 Cmd+C) 로 복사 후 닫기를 누르세요.")
        self._status:SetTextColor(T.TEXT.GOLD[1], T.TEXT.GOLD[2], T.TEXT.GOLD[3], 1)
        self._actionBtn:Hide()
        self:Show()
        self._box:SetText(tostring(text or ""))
        if type(self._scrollFrame.UpdateScrollChildRect) == "function" then
            pcall(self._scrollFrame.UpdateScrollChildRect, self._scrollFrame)
        end
        if type(self._scrollFrame.SetVerticalScroll) == "function" then
            pcall(self._scrollFrame.SetVerticalScroll, self._scrollFrame, 0)
        end
        SyncModalScrollBar()
        if ns.Api and ns.Api.GameAdapters and type(ns.Api.GameAdapters.RunAfter) == "function" then
            ns.Api.GameAdapters.RunAfter(0, function()
                if self._scrollFrame and type(self._scrollFrame.UpdateScrollChildRect) == "function" then
                    pcall(self._scrollFrame.UpdateScrollChildRect, self._scrollFrame)
                end
                SyncModalScrollBar()
            end)
        end
        if type(self._box.SetFocus) == "function" then self._box:SetFocus() end
        if type(self._box.HighlightText) == "function" then self._box:HighlightText() end
    end

    function modal:OpenImport(titleText, subtitleText, onImport, initialText)
        self._mode = "import"
        self._onSubmit = onImport
        if type(self._box.SetMaxLetters) == "function" then self._box:SetMaxLetters(16384) end
        self._title:SetText("★ " .. tostring(titleText or "프로필 가져오기"))
        self._sub:SetText(tostring(subtitleText or "FS2: 또는 FS6|FS2: 프로필 문자열을 붙여넣고 [가져오기 적용]을 누르세요."))
        self._status:SetText("")
        self._actionBtn:Show()
        self:Show()
        self._box:SetText(tostring(initialText or ""))
        if type(self._scrollFrame.UpdateScrollChildRect) == "function" then
            pcall(self._scrollFrame.UpdateScrollChildRect, self._scrollFrame)
        end
        SyncModalScrollBar()
        if type(self._box.SetFocus) == "function" then self._box:SetFocus() end
    end

    sharedCopyModal = modal
    return modal
end
