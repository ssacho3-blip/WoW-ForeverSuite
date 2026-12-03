-- Module: Features/ChatCopyModal.lua
-- Responsibility: Independent non-StaticPopup L3 copy dialog for clicked |Haddon:fsurl:|h links
--                 and Shift+Tab full ChatFrame log dumps (with hidden FontString |4:|; normalization).
-- Layer: Features (uses UI/Widgets + UI/Tokens + Domain/ChatToolsModel).
local _, ns = ...
ns.Features = ns.Features or {}

local W = ns.UI.Widgets
local T = ns.UI.Tokens
local CTM = ns.Domain.ChatToolsModel
local type = type
local pcall = pcall
local tostring = tostring
local table_concat = table.concat

local ChatCopyModal = {
    frame = nil,
    titleLbl = nil,
    editBox = nil,
    normFs = nil,
    lastText = "",
}
ns.Features.ChatCopyModal = ChatCopyModal

local function NormalizeViaHiddenFs(raw)
    local s = type(raw) == "string" and raw or ""
    if s == "" then return "" end
    if ChatCopyModal.normFs and type(ChatCopyModal.normFs.SetText) == "function" and type(ChatCopyModal.normFs.GetText) == "function" then
        local okS = pcall(ChatCopyModal.normFs.SetText, ChatCopyModal.normFs, s)
        if okS then
            local okG, got = pcall(ChatCopyModal.normFs.GetText, ChatCopyModal.normFs)
            if okG and type(got) == "string" and got ~= "" then
                s = got
            end
        end
    end
    return CTM.NormalizeForCopy(s)
end

function ChatCopyModal:EnsureFrame()
    if self.frame then
        return self.frame
    end
    local f = W.PopupCard(_G.UIParent, 540, 310, "ForeverSuiteChatCopyModal", T.ELEVATION.L3_OVERLAY)
    f:SetPoint("CENTER", _G.UIParent, "CENTER", 0, 24)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(selfFrame) selfFrame:StartMoving() end)
    f:SetScript("OnDragStop", function(selfFrame) selfFrame:StopMovingOrSizing() end)
    f:SetScript("OnShow", function(selfFrame)
        if type(selfFrame.EnableKeyboard) == "function" then pcall(selfFrame.EnableKeyboard, selfFrame, true) end
    end)
    f:SetScript("OnHide", function(selfFrame)
        if type(selfFrame.EnableKeyboard) == "function" then pcall(selfFrame.EnableKeyboard, selfFrame, false) end
    end)
    f:SetScript("OnKeyDown", function(selfFrame, key)
        local inCombat = ns.Api.SafeAPI.InCombat()
        if key == "ESCAPE" then
            if (not inCombat) and type(selfFrame.SetPropagateKeyboardInput) == "function" then
                pcall(selfFrame.SetPropagateKeyboardInput, selfFrame, false)
            end
            selfFrame:Hide()
        elseif (not inCombat) and type(selfFrame.SetPropagateKeyboardInput) == "function" then
            pcall(selfFrame.SetPropagateKeyboardInput, selfFrame, true)
        end
    end)

    local title = W.Label(f, "채팅 복사 (Ctrl+C · ESC 닫기)", "title", T.TEXT.GOLD, { outline = "OUTLINE" })
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -12)

    local closeBtn = W.MiniButton(f, "×", 24, 20, function()
        f:Hide()
    end, "닫기")
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -10)

    local boxWrap = W.Card(f, 512, 232, nil, T.ELEVATION.L3_OVERLAY)
    boxWrap:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -40)

    local eb = W.MultiLineCopyBox(boxWrap, 496, 216, function()
        f:Hide()
    end)
    eb:SetPoint("TOPLEFT", boxWrap, "TOPLEFT", 8, -8)
    eb:SetPoint("BOTTOMRIGHT", boxWrap, "BOTTOMRIGHT", -8, 8)

    local hint = W.Label(f, "Ctrl+C 로 복사 후 ESC 또는 닫기 버튼으로 닫으세요.", "small", T.TEXT.MUTED)
    hint:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 12)

    local normFs = f:CreateFontString(nil, "ARTWORK")
    normFs:Hide()

    f:Hide()
    self.frame = f
    self.titleLbl = title
    self.editBox = eb
    self.normFs = normFs
    return f
end

function ChatCopyModal:ShowText(titleText, rawText)
    local f = self:EnsureFrame()
    local clean = NormalizeViaHiddenFs(rawText)
    self.lastText = clean
    if self.titleLbl and type(self.titleLbl.SetText) == "function" then
        self.titleLbl:SetText(tostring(titleText or "채팅 복사 (Ctrl+C · ESC 닫기)"))
    end
    if self.editBox then
        pcall(self.editBox.SetText, self.editBox, clean)
    end
    f:Show()
    if self.editBox then
        if type(self.editBox.SetFocus) == "function" then
            pcall(self.editBox.SetFocus, self.editBox)
        end
        if type(self.editBox.HighlightText) == "function" then
            pcall(self.editBox.HighlightText, self.editBox, 0)
        end
    end
    return true
end

function ChatCopyModal:ShowUrl(url)
    if type(url) ~= "string" or url == "" then
        return false, "INVALID_URL"
    end
    local CTM = ns.Domain and ns.Domain.ChatToolsModel
    if CTM and type(CTM.IsSafeHttpUrl) == "function" and not CTM.IsSafeHttpUrl(url) then
        return false, "INVALID_URL"
    end
    return self:ShowText("URL 링크 복사 (Ctrl+C)", url)
end

function ChatCopyModal:ShowLines(titleText, lines)
    if type(lines) ~= "table" or #lines == 0 then
        return false
    end
    local cleaned = {}
    for i = 1, #lines do
        cleaned[#cleaned + 1] = NormalizeViaHiddenFs(lines[i])
    end
    return self:ShowText(titleText or "채팅 로그 복사 (Ctrl+C)", table_concat(cleaned, "\n"))
end

function ChatCopyModal:Hide()
    if self.frame then
        self.frame:Hide()
    end
end
