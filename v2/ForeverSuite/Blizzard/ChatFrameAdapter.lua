-- Module: Blizzard/ChatFrameAdapter.lua
-- Responsibility: Zero-Taint non-destructive ChatFrame enhancer (HookScript-only wheel scroll, drag-safe Shift+Tab copy,
--                 0.5s debounced sibling backdrop for Director alpha, sibling EditBox channel-color border,
--                 and FCF_OpenTemporaryWindow hook).
-- Layer: Blizzard (Rank 3: ZERO SetScript calls, ZERO field writes onto Blizzard frames, ZERO Bridges/Features refs).
local _, ns = ...
ns.Blizzard = ns.Blizzard or {}

local type = type
local pcall = pcall
local tostring = tostring

local attachedFrames = {}
local wheelHooked = {}
local copyHooked = {}
local backdropHooked = {}
local editBorderHooked = {}
local tabDragging = {}
local backdropMap = {}
local resizeTokens = {}
local editBorderMap = {}
local editMethodHooked = {}
local tempHooked = false
local headerHooked = false
local dockSelectHooked = false
local dockSelectCallbacks = {}

local ChatFrameAdapter = {
    primaryBackdrop = nil,
    onTabShiftCopyCb = nil,
    onFormatDisplayLineCb = nil,
    schedulerFn = nil,
    lastOpts = nil,
}
ns.Blizzard.ChatFrameAdapter = ChatFrameAdapter

local function IsSecret(v)
    return ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(v) == true
end

local function SafeIsShiftDown()
    if type(_G.IsShiftKeyDown) == "function" then
        local ok, v = pcall(_G.IsShiftKeyDown)
        return ok and (not IsSecret(v)) and v == true
    end
    return false
end

local function SafeIsCtrlDown()
    if type(_G.IsControlKeyDown) == "function" then
        local ok, v = pcall(_G.IsControlKeyDown)
        return ok and (not IsSecret(v)) and v == true
    end
    return false
end

local function SafeFrameIsShown(f)
    if type(f) ~= "table" or type(f.IsShown) ~= "function" then
        return false
    end
    local ok, s = pcall(f.IsShown, f)
    return ok and (not IsSecret(s)) and s == true
end

local function CreateSiblingBackdrop(cf)
    if backdropMap[cf] then
        return backdropMap[cf]
    end
    if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then
        return nil
    end
    local ok, bg = pcall(_G.CreateFrame, "Frame", nil, _G.UIParent)
    if not ok or type(bg) ~= "table" then
        return nil
    end
    pcall(bg.SetFrameStrata, bg, "BACKGROUND")
    pcall(bg.EnableMouse, bg, false)
    pcall(bg.SetPoint, bg, "TOPLEFT", cf, "TOPLEFT", -6, 6)
    pcall(bg.SetPoint, bg, "BOTTOMRIGHT", cf, "BOTTOMRIGHT", 6, -6)
    if type(bg.CreateTexture) == "function" then
        local okT, fill = pcall(bg.CreateTexture, bg, nil, "BACKGROUND")
        if okT and type(fill) == "table" and type(fill.SetAllPoints) == "function" then
            pcall(fill.SetAllPoints, fill, bg)
            if type(fill.SetColorTexture) == "function" then
                pcall(fill.SetColorTexture, fill, 0.06, 0.055, 0.075, 0.62)
            end
        end
    end
    backdropMap[cf] = bg
    return bg
end

local function CreateSiblingEditBorder(editBox)
    if editBorderMap[editBox] then
        return editBorderMap[editBox]
    end
    if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then
        return nil
    end
    local ok, ov = pcall(_G.CreateFrame, "Frame", nil, _G.UIParent)
    if not ok or type(ov) ~= "table" then
        return nil
    end
    local ebStrata = (type(editBox.GetFrameStrata) == "function" and select(2, pcall(editBox.GetFrameStrata, editBox))) or "LOW"
    if type(ebStrata) ~= "string" or IsSecret(ebStrata) or ebStrata == "" then ebStrata = "LOW" end
    pcall(ov.SetFrameStrata, ov, ebStrata)
    pcall(ov.EnableMouse, ov, false)
    pcall(ov.SetPoint, ov, "TOPLEFT", editBox, "TOPLEFT", -2, 2)
    pcall(ov.SetPoint, ov, "BOTTOMRIGHT", editBox, "BOTTOMRIGHT", 2, -2)
    local edges = {}
    if type(ov.CreateTexture) == "function" then
        local specs = {
            { "TOPLEFT", "TOPRIGHT", 0, 1 },
            { "BOTTOMLEFT", "BOTTOMRIGHT", 0, 1 },
            { "TOPLEFT", "BOTTOMLEFT", 1, 0 },
            { "TOPRIGHT", "BOTTOMRIGHT", 1, 0 },
        }
        for i = 1, #specs do
            local sp = specs[i]
            local okE, tex = pcall(ov.CreateTexture, ov, nil, "OVERLAY")
            if okE and type(tex) == "table" then
                pcall(tex.SetPoint, tex, sp[1], ov, sp[1], 0, 0)
                pcall(tex.SetPoint, tex, sp[2], ov, sp[2], 0, 0)
                if sp[3] > 0 then pcall(tex.SetWidth, tex, sp[3]) end
                if sp[4] > 0 then pcall(tex.SetHeight, tex, sp[4]) end
                if type(tex.SetColorTexture) == "function" then
                    pcall(tex.SetColorTexture, tex, 0.85, 0.72, 0.35, 0.85)
                end
                edges[#edges + 1] = tex
            end
        end
    end
    pcall(ov.Hide, ov)
    local rec = { frame = ov, edges = edges }
    editBorderMap[editBox] = rec
    return rec
end

local function SyncEditBorderColor(editBox, forceHide)
    local rec = editBorderMap[editBox]
    if not rec then
        return
    end
    local shown = (not forceHide) and SafeFrameIsShown(editBox)
    if shown and type(editBox.GetAlpha) == "function" then
        local okA, alpha = pcall(editBox.GetAlpha, editBox)
        if okA and (not IsSecret(alpha)) and type(alpha) == "number" and alpha <= 0.05 then
            shown = false
        end
    end
    if shown and type(editBox.HasFocus) == "function" then
        local okF, focused = pcall(editBox.HasFocus, editBox)
        if okF and (not IsSecret(focused)) and focused == false then
            shown = false
        end
    end
    if not shown then
        pcall(rec.frame.Hide, rec.frame)
        return
    end
    if type(editBox.GetFrameStrata) == "function" then
        local okS, ebStrata = pcall(editBox.GetFrameStrata, editBox)
        if okS and (not IsSecret(ebStrata)) and type(ebStrata) == "string" and ebStrata ~= "" then
            pcall(rec.frame.SetFrameStrata, rec.frame, ebStrata)
        end
    end
    if type(editBox.GetFrameLevel) == "function" and type(rec.frame.SetFrameLevel) == "function" then
        local okL, ebLvl = pcall(editBox.GetFrameLevel, editBox)
        if okL and (not IsSecret(ebLvl)) and type(ebLvl) == "number" then
            pcall(rec.frame.SetFrameLevel, rec.frame, ebLvl + 1)
        end
    end
    local okAttr, chatType = false, nil
    if type(editBox.GetAttribute) == "function" then
        okAttr, chatType = pcall(editBox.GetAttribute, editBox, "chatType")
        if (not okAttr) or IsSecret(chatType) or type(chatType) ~= "string" then
            chatType = nil
        end
    end
    local col = ns.Api and ns.Api.GameAdapters and ns.Api.GameAdapters.GetChatTypeColorSafe(chatType)
    local r, g, b = 0.85, 0.72, 0.35
    if col then
        r, g, b = col[1], col[2], col[3]
    end
    for i = 1, #rec.edges do
        local tex = rec.edges[i]
        if type(tex.SetColorTexture) == "function" then
            pcall(tex.SetColorTexture, tex, r, g, b, 0.88)
        end
    end
    pcall(rec.frame.Show, rec.frame)
end

function ChatFrameAdapter:SetScheduler(fn)
    self.schedulerFn = (type(fn) == "function") and fn or nil
end

-- Attaches non-destructive HookScript listeners to a single ChatFrame + Tab + EditBox.
-- Refuses immediately (0 hooks) when opts.yielded == true (AC-4).
function ChatFrameAdapter:AttachFrame(cf, tab, editBox, opts)
    opts = (type(opts) == "table") and opts or {}
    if opts.yielded == true then
        return false
    end
    if type(cf) ~= "table" or type(cf.HookScript) ~= "function" then
        return false
    end
    attachedFrames[cf] = true

    if opts.enableWheel ~= false and not wheelHooked[cf] then
        wheelHooked[cf] = true
        pcall(cf.HookScript, cf, "OnMouseWheel", function(frame, delta)
            if IsSecret(delta) or type(delta) ~= "number" then return end
            if delta > 0 then
                if SafeIsShiftDown() and type(frame.ScrollToTop) == "function" then
                    pcall(frame.ScrollToTop, frame)
                elseif SafeIsCtrlDown() and type(frame.PageUp) == "function" then
                    pcall(frame.PageUp, frame)
                end
            elseif delta < 0 then
                if SafeIsShiftDown() and type(frame.ScrollToBottom) == "function" then
                    pcall(frame.ScrollToBottom, frame)
                elseif SafeIsCtrlDown() and type(frame.PageDown) == "function" then
                    pcall(frame.PageDown, frame)
                end
            end
        end)
    end

    if opts.enableCopy ~= false and type(tab) == "table" and type(tab.HookScript) == "function" and not copyHooked[tab] then
        copyHooked[tab] = true
        pcall(tab.HookScript, tab, "OnDragStart", function(t)
            tabDragging[t] = true
        end)
        pcall(tab.HookScript, tab, "OnDragStop", function(t)
            if type(ChatFrameAdapter.schedulerFn) == "function" then
                pcall(ChatFrameAdapter.schedulerFn, 0.15, function()
                    tabDragging[t] = false
                end)
            else
                tabDragging[t] = false
            end
        end)
        pcall(tab.HookScript, tab, "OnClick", function(t)
            if SafeIsShiftDown() and not tabDragging[t] then
                local cb = opts.onTabShiftCopy or ChatFrameAdapter.onTabShiftCopyCb
                if type(cb) == "function" then
                    pcall(cb, cf)
                end
            end
        end)
    end

    if opts.enableBackdrop == true then
        local bg = CreateSiblingBackdrop(cf)
        if bg then
            if not self.primaryBackdrop then
                self.primaryBackdrop = bg
            end
            local function syncVis()
                local anyDockedShown = SafeFrameIsShown(cf)
                local dock = _G.GENERAL_CHAT_DOCK
                if (not anyDockedShown) and type(dock) == "table" and type(dock.DOCKED_CHAT_FRAMES) == "table" then
                    for _, df in ipairs(dock.DOCKED_CHAT_FRAMES) do
                        if SafeFrameIsShown(df) then
                            anyDockedShown = true
                            break
                        end
                    end
                end
                local blizzBg = _G.ChatFrame1Background
                if anyDockedShown and type(blizzBg) == "table" and type(blizzBg.GetAlpha) == "function" then
                    local okA, ba = pcall(blizzBg.GetAlpha, blizzBg)
                    if okA and (not IsSecret(ba)) and type(ba) == "number" and ba <= 0.05 then
                        local mouseOver = (type(cf.IsMouseOver) == "function") and (select(2, pcall(cf.IsMouseOver, cf)) == true)
                        if not mouseOver then
                            anyDockedShown = false
                        end
                    end
                end
                if anyDockedShown then
                    pcall(bg.Show, bg)
                else
                    pcall(bg.Hide, bg)
                end
            end
            syncVis()
            if not backdropHooked[cf] then
                backdropHooked[cf] = true
                pcall(cf.HookScript, cf, "OnShow", syncVis)
                pcall(cf.HookScript, cf, "OnHide", syncVis)
                if type(cf.HookScript) == "function" then
                    pcall(cf.HookScript, cf, "OnEnter", syncVis)
                    pcall(cf.HookScript, cf, "OnLeave", syncVis)
                end
                dockSelectCallbacks[#dockSelectCallbacks + 1] = syncVis
                if (not dockSelectHooked) and type(_G.hooksecurefunc) == "function" and type(_G.FCF_SelectDockFrame) == "function" then
                    local okHook = pcall(_G.hooksecurefunc, "FCF_SelectDockFrame", function()
                        for i = 1, #dockSelectCallbacks do
                            pcall(dockSelectCallbacks[i])
                        end
                    end)
                    if okHook then
                        dockSelectHooked = true
                    end
                end
                pcall(cf.HookScript, cf, "OnSizeChanged", function()
                    local tok = (resizeTokens[cf] or 0) + 1
                    resizeTokens[cf] = tok
                    local function resync()
                        if resizeTokens[cf] ~= tok then return end
                        pcall(bg.ClearAllPoints, bg)
                        pcall(bg.SetPoint, bg, "TOPLEFT", cf, "TOPLEFT", -6, 6)
                        pcall(bg.SetPoint, bg, "BOTTOMRIGHT", cf, "BOTTOMRIGHT", 6, -6)
                    end
                    if type(ChatFrameAdapter.schedulerFn) == "function" then
                        pcall(ChatFrameAdapter.schedulerFn, 0.5, resync)
                    else
                        resync()
                    end
                end)
            end
        end
    end

    if opts.enableEditBorder == true and type(editBox) == "table" and type(editBox.HookScript) == "function" then
        CreateSiblingEditBorder(editBox)
        if not editBorderHooked[editBox] then
            editBorderHooked[editBox] = true
            pcall(editBox.HookScript, editBox, "OnShow", function(eb) SyncEditBorderColor(eb) end)
            pcall(editBox.HookScript, editBox, "OnHide", function(eb) SyncEditBorderColor(eb, true) end)
            pcall(editBox.HookScript, editBox, "OnEditFocusGained", function(eb) SyncEditBorderColor(eb) end)
            pcall(editBox.HookScript, editBox, "OnEditFocusLost", function(eb) SyncEditBorderColor(eb, true) end)
        end
        if type(_G.hooksecurefunc) == "function" then
            if (not editMethodHooked[editBox]) and type(editBox.UpdateHeader) == "function" then
                editMethodHooked[editBox] = true
                pcall(_G.hooksecurefunc, editBox, "UpdateHeader", function(eb)
                    if type(eb) == "table" then SyncEditBorderColor(eb) end
                end)
            end
            if not headerHooked and type(_G.ChatEdit_UpdateHeader) == "function" then
                headerHooked = true
                pcall(_G.hooksecurefunc, "ChatEdit_UpdateHeader", function(eb)
                    if type(eb) == "table" then SyncEditBorderColor(eb) end
                end)
            end
        end
    end

    -- v6.9.1 C-P0-1 Zero-Taint: never mutate Blizzard cf.historyBuffer.elements in-place;
    -- all chat formatting runs strictly through ChatFrameUtil.AddMessageEventFilter.

    return true
end

function ChatFrameAdapter:InitAll(opts)
    opts = (type(opts) == "table") and opts or {}
    self.lastOpts = opts
    self.onTabShiftCopyCb = opts.onTabShiftCopy
    self.onFormatDisplayLineCb = opts.onFormatDisplayLine
    if opts.yielded == true then
        return 0
    end
    local maxW = _G.NUM_CHAT_WINDOWS or 10
    local count = 0
    for i = 1, maxW do
        local cf = _G["ChatFrame" .. tostring(i)]
        local tab = _G["ChatFrame" .. tostring(i) .. "Tab"]
        local eb = _G["ChatFrame" .. tostring(i) .. "EditBox"]
        if cf and i ~= 2 then
            local frameOpts = {
                yielded = false,
                enableWheel = opts.enableWheel ~= false,
                enableCopy = opts.enableCopy ~= false,
                enableBackdrop = (i == 1) and (opts.enableBackdrop == true) or false,
                enableEditBorder = (i == 1) and (opts.enableEditBorder == true) or false,
                enableFormatHook = opts.enableFormatHook == true,
                onTabShiftCopy = opts.onTabShiftCopy,
                onFormatDisplayLine = opts.onFormatDisplayLine,
            }
            if self:AttachFrame(cf, tab, eb, frameOpts) then
                count = count + 1
            end
        end
    end
    if not tempHooked and type(_G.hooksecurefunc) == "function" and type(_G.FCF_OpenTemporaryWindow) == "function" then
        tempHooked = true
        pcall(_G.hooksecurefunc, "FCF_OpenTemporaryWindow", function()
            if not ChatFrameAdapter.lastOpts or ChatFrameAdapter.lastOpts.yielded == true then
                return
            end
            for i = 11, 30 do
                local cf = _G["ChatFrame" .. tostring(i)]
                if not cf then break end
                local tab = _G["ChatFrame" .. tostring(i) .. "Tab"]
                local eb = _G["ChatFrame" .. tostring(i) .. "EditBox"]
                ChatFrameAdapter:AttachFrame(cf, tab, eb, {
                    yielded = false,
                    enableWheel = ChatFrameAdapter.lastOpts.enableWheel ~= false,
                    enableCopy = ChatFrameAdapter.lastOpts.enableCopy ~= false,
                    enableBackdrop = false,
                    enableEditBorder = false,
                    enableFormatHook = ChatFrameAdapter.lastOpts.enableFormatHook == true,
                    onTabShiftCopy = ChatFrameAdapter.lastOpts.onTabShiftCopy,
                    onFormatDisplayLine = ChatFrameAdapter.lastOpts.onFormatDisplayLine,
                })
            end
        end)
    end
    return count
end

function ChatFrameAdapter.GetChatFrameLinesSafe(cf)
    local out = {}
    if type(cf) ~= "table" or type(cf.GetNumMessages) ~= "function" or type(cf.GetMessageInfo) ~= "function" then
        return out
    end
    local okN, num = pcall(cf.GetNumMessages, cf)
    if (not okN) or IsSecret(num) or type(num) ~= "number" or num <= 0 then
        return out
    end
    local SafeAPI = ns.Api and ns.Api.SafeAPI
    for i = 1, num do
        local okM, line = pcall(cf.GetMessageInfo, cf, i)
        if okM and type(line) == "string" and (not SafeAPI or not SafeAPI.IsSecret(line)) then
            out[#out + 1] = line
        end
    end
    return out
end
