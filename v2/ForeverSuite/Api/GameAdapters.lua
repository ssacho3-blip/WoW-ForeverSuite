-- Module: Api/GameAdapters.lua
-- Responsibility: Core WoW Forever 1.60.1 adapter facade (System, Time, CVars, Audio/SoundKit, EditMode, ActionBar).
--                 Domain-specific slices load in Api/Adapters/{Map,Item,Fishing,Unit,Aura,Spell,Social}.lua.
-- Layer: Api (all C_Secrets & pcall boundaries enforced here; zero raw C_* calls in Domain/Features).
local _, ns = ...
ns.Api = ns.Api or {}

local SafeAPI = ns.Api.SafeAPI
local UNAVAILABLE = SafeAPI.UNAVAILABLE
local type = type
local pcall = pcall
local ipairs = ipairs
local tonumber = tonumber
local tostring = tostring
local string_match = string.match

local GameAdapters = {}
ns.Api.GameAdapters = GameAdapters

-- Handles both modern boolean (true/false) and classic Lua (1/nil) WoW API returns.
local function IsTruthy(v)
    return v ~= nil and v ~= false and v ~= 0
end
GameAdapters._IsTruthy = IsTruthy

-- Fail-closed shift helper: returns true|false|nil (nil when unreadable/secret so QoL automation won't bypass user Shift)
function GameAdapters.IsShiftDownState()
    if type(_G.IsShiftKeyDown) ~= "function" then
        return nil
    end
    local v = SafeAPI.SafeRead(_G.IsShiftKeyDown)
    if v == UNAVAILABLE then
        return nil
    end
    return IsTruthy(v)
end

function GameAdapters.IsShiftDown()
    local st = GameAdapters.IsShiftDownState()
    return st == true
end

function GameAdapters.GetEpochTimestamp()
    local t = SafeAPI.SafeRead(_G.time)
    if t ~= UNAVAILABLE and type(t) == "number" then
        return t
    end
    return 0
end

function GameAdapters.StartTicker(intervalSec, fn)
    if C_Timer and type(C_Timer.NewTicker) == "function" then
        local ok, ticker = pcall(C_Timer.NewTicker, intervalSec, fn)
        if ok and ticker then
            return ticker
        end
    end
    return nil
end

function GameAdapters.CancelTicker(ticker)
    if ticker and type(ticker.Cancel) == "function" then
        pcall(ticker.Cancel, ticker)
    end
end

function GameAdapters.RunAfter(delaySec, fn)
    if C_Timer and type(C_Timer.After) == "function" then
        local ok = pcall(C_Timer.After, delaySec, fn)
        return ok and true or false
    end
    return false
end

function GameAdapters.GetMonotonicTime()
    local t = SafeAPI.SafeRead(_G.GetTime)
    if t ~= UNAVAILABLE and type(t) == "number" then
        return t
    end
    return nil
end

function GameAdapters.IsAutoLootModifierDown()
    if type(_G.IsModifiedClick) == "function" then
        local v = SafeAPI.SafeRead(_G.IsModifiedClick, "AUTOLOOTTOGGLE")
        if v == UNAVAILABLE then
            return nil
        end
        return IsTruthy(v)
    end
    if type(_G.IsShiftKeyDown) ~= "function" then
        return nil
    end
    local v = SafeAPI.SafeRead(_G.IsShiftKeyDown)
    if v == UNAVAILABLE then
        return nil
    end
    return IsTruthy(v)
end

function GameAdapters.GetCVarRaw(name)
    if type(name) ~= "string" or name == "" then
        return nil
    end
    local v = UNAVAILABLE
    if C_CVar and type(C_CVar.GetCVar) == "function" then
        v = SafeAPI.SafeRead(C_CVar.GetCVar, name)
    elseif type(_G.GetCVar) == "function" then
        v = SafeAPI.SafeRead(_G.GetCVar, name)
    end
    if v == UNAVAILABLE then
        return nil
    end
    return v
end

function GameAdapters.GetCVarBool(name)
    local v = GameAdapters.GetCVarRaw(name)
    if v == nil then
        return nil
    end
    if v == "1" or v == "true" or v == true or v == 1 then
        return true
    end
    if v == "0" or v == "false" or v == false or v == 0 then
        return false
    end
    return nil
end

function GameAdapters.GetCVarSafe(name)
    if type(name) ~= "string" or name == "" then
        return nil, "INVALID"
    end
    if C_CVar and type(C_CVar.GetCVar) == "function" then
        local v = SafeAPI.SafeRead(C_CVar.GetCVar, name)
        if v == UNAVAILABLE then return nil, "UNAVAILABLE" end
        return v, (v ~= nil) and "OK" or "NOT_FOUND"
    end
    if type(_G.GetCVar) == "function" then
        local v = SafeAPI.SafeRead(_G.GetCVar, name)
        if v == UNAVAILABLE then return nil, "UNAVAILABLE" end
        return v, (v ~= nil) and "OK" or "NOT_FOUND"
    end
    return nil, "UNSUPPORTED"
end

function GameAdapters.SetCVarSafe(name, value)
    if SafeAPI.InCombat() then
        return false, "IN_COMBAT"
    end
    if type(name) ~= "string" or name == "" then
        return false, "INVALID"
    end
    if C_CVar and type(C_CVar.SetCVar) == "function" then
        local ok, res = pcall(C_CVar.SetCVar, name, tostring(value))
        local applied = ok and res ~= false
        return applied, applied and "APPLIED" or "FAILED"
    end
    if type(_G.SetCVar) == "function" then
        local ok, res = pcall(_G.SetCVar, name, tostring(value))
        local applied = ok and res ~= false
        return applied, applied and "APPLIED" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

function GameAdapters.IsControlDown()
    if type(_G.IsControlKeyDown) ~= "function" then return false end
    local v = SafeAPI.SafeRead(_G.IsControlKeyDown)
    return v ~= UNAVAILABLE and IsTruthy(v)
end

function GameAdapters.IsAltDown()
    if type(_G.IsAltKeyDown) ~= "function" then return false end
    local v = SafeAPI.SafeRead(_G.IsAltKeyDown)
    return v ~= UNAVAILABLE and IsTruthy(v)
end

-- KPI-10: Local + Server clock time
function GameAdapters.GetClockInfo()
    local lh, lm = nil, nil
    if type(_G.date) == "function" then
        local ok, dt = pcall(_G.date, "*t")
        if ok and type(dt) == "table" and type(dt.hour) == "number" and type(dt.min) == "number" then
            lh, lm = dt.hour, dt.min
        end
    end
    local sh, sm = nil, nil
    if type(_G.GetGameTime) == "function" then
        local ok, h, m = pcall(_G.GetGameTime)
        if ok and (not SafeAPI.IsSecret(h)) and (not SafeAPI.IsSecret(m)) and type(h) == "number" and type(m) == "number" then
            sh, sm = h, m
        end
    end
    return lh, lm, sh, sm
end

function GameAdapters.SetAudioDuckPredicate(fn)
    GameAdapters.audioDuckPredicate = (type(fn) == "function") and fn or nil
end

-- Append-only 0KB built-in WoW SoundKitID catalog (ForeverTotems REA Pattern 5)
GameAdapters.SOUNDKIT_CATALOG = {
    raid_warning   = 8959,
    quest_complete = 619,
    ready_check    = 8960,
    level_up       = 888,
    coin           = 120,
    tell           = 3081,
    map_ping       = 3175,
    ui_click       = 856,
}

-- I7: Play notification sound file (ForeverSuite_Media_Assets) or built-in SoundKitID safely without touching CVars
function GameAdapters.PlayNotificationSound(soundKey, volumePct, channel, isSurvivalAlert)
    if type(GameAdapters.audioDuckPredicate) == "function" then
        local okDuck, shouldDuck = pcall(GameAdapters.audioDuckPredicate, isSurvivalAlert == true)
        if okDuck and shouldDuck == true then
            return false
        end
    end
    local ch = (channel == "Master") and "Master" or "SFX"
    if type(soundKey) == "number" and soundKey > 0 and type(_G.PlaySound) == "function" then
        return pcall(_G.PlaySound, soundKey, ch) and true or false
    end
    if type(soundKey) ~= "string" or soundKey == "" or soundKey == "none" then
        return false
    end
    if not string.match(soundKey, "^[a-z0-9_]+$") then
        return false
    end
    local builtInId = GameAdapters.SOUNDKIT_CATALOG[soundKey]
    if type(builtInId) == "number" and type(_G.PlaySound) == "function" then
        return pcall(_G.PlaySound, builtInId, ch) and true or false
    end
    if type(_G.PlaySoundFile) == "function" then
        local vol = tonumber(volumePct) or 75
        local step = (vol <= 35) and 25 or ((vol <= 62) and 50 or ((vol <= 87) and 75 or 100))
        local ext = (soundKey == "cash") and ".wav"
            or ((soundKey == "cooking_master" and step == 100) and ".mp3" or ".ogg")
        local mediaRoot = (_G.ForeverSuiteMedia and type(_G.ForeverSuiteMedia.mediaRoot) == "string")
            and _G.ForeverSuiteMedia.mediaRoot or "Interface\\AddOns\\ForeverSuite_Media_Assets\\"
        local path = mediaRoot .. "Notifications\\" .. soundKey .. "_" .. tostring(step) .. ext
        local ok, played = pcall(_G.PlaySoundFile, path, ch)
        -- WoW PlaySoundFile returns (true, handle) on playback success and (nil/false) on failure!
        -- Previously `played ~= false` treated nil failure as success and swallowed audio silently.
        if ok and played == true then return true end
    end
    if type(_G.PlaySound) == "function" then
        local fallbackId = (soundKey == "dingdong" or soundKey == "quest_complete" or soundKey == "oishii_high" or soundKey == "oishii_deep")
            and 619 or 8959
        return pcall(_G.PlaySound, fallbackId, ch) and true or false
    end
    return false
end

-- D7: Safe addon-message channel for Party Quest Sync (C_ChatInfo.RegisterAddonMessagePrefix / SendAddonMessage)
function GameAdapters.RegisterAddonPrefixSafe(prefix)
    if type(prefix) ~= "string" or prefix == "" then return false end
    if C_ChatInfo and type(C_ChatInfo.RegisterAddonMessagePrefix) == "function" then
        local ok = pcall(C_ChatInfo.RegisterAddonMessagePrefix, prefix)
        return ok and true or false
    end
    return false
end

function GameAdapters.SendAddonMessageSafe(prefix, payload, channel)
    if SafeAPI.InCombat() or GameAdapters.IsChatMessagingLocked() then
        return false, "LOCKED"
    end
    if type(prefix) ~= "string" or type(payload) ~= "string" or #payload > 240 then
        return false, "INVALID"
    end
    local ch = channel or (GameAdapters.IsInRaidSafe() and "RAID" or (GameAdapters.IsInGroupSafe() and "PARTY" or nil))
    if not ch then return false, "NO_GROUP" end
    if C_ChatInfo and type(C_ChatInfo.SendAddonMessage) == "function" then
        local ok = pcall(C_ChatInfo.SendAddonMessage, prefix, payload, ch)
        return ok and true or false, ok and "SENT" or "FAILED"
    end
    return false, "UNSUPPORTED"
end

-- A7: Safe OOC ActionBar snapshot & restore + EditMode export/import + Chat window layout
function GameAdapters.SnapshotActionBarSafe(maxSlot)
    local cap = (type(maxSlot) == "number" and maxSlot > 0 and maxSlot <= 120) and maxSlot or 72
    if type(_G.GetActionInfo) ~= "function" then return {} end
    local snap = {}
    for slot = 1, cap do
        local ok, kind, id, sub = pcall(_G.GetActionInfo, slot)
        if ok and (not SafeAPI.IsSecret(kind)) and (not SafeAPI.IsSecret(id))
            and (kind == "spell" or kind == "item" or kind == "macro") and id
        then
            snap[slot] = { kind = kind, id = id, sub = (not SafeAPI.IsSecret(sub)) and sub or nil }
        end
    end
    return snap
end

function GameAdapters.RestoreActionBarSafe(snap)
    if SafeAPI.InCombat() then return false, "IN_COMBAT" end
    if type(snap) ~= "table" or type(_G.PlaceAction) ~= "function" then return false, "UNSUPPORTED" end
    local hasCursorInfo = (type(_G.GetCursorInfo) == "function")
    if hasCursorInfo then
        local okPre, preType = pcall(_G.GetCursorInfo)
        if (not okPre) or SafeAPI.IsSecret(preType) or preType ~= nil then
            return false, "CURSOR_BUSY"
        end
    end
    local restored = 0
    for slot, rec in pairs(snap) do
        if SafeAPI.InCombat() then
            if type(_G.ClearCursor) == "function" then pcall(_G.ClearCursor) end
            return false, "IN_COMBAT"
        end
        if type(slot) == "number" and slot >= 1 and slot <= 120 and slot == math.floor(slot) and type(rec) == "table" then
            local validId = false
            if rec.kind == "spell" or rec.kind == "item" then
                validId = type(rec.id) == "number" and rec.id > 0 and rec.id == math.floor(rec.id)
            elseif rec.kind == "macro" then
                validId = (type(rec.id) == "number" and rec.id > 0 and rec.id == math.floor(rec.id))
                    or (type(rec.id) == "string" and rec.id ~= "" and not string.find(rec.id, "[|%c]"))
            end
            local picked = false
            if validId then
                if rec.kind == "spell" then
                    if C_Spell and type(C_Spell.PickupSpell) == "function" then
                        picked = pcall(C_Spell.PickupSpell, rec.id)
                    elseif type(_G.PickupSpell) == "function" then
                        picked = pcall(_G.PickupSpell, rec.id)
                    end
                elseif rec.kind == "item" then
                    if C_Item and type(C_Item.PickupItem) == "function" then
                        picked = pcall(C_Item.PickupItem, rec.id)
                    elseif type(_G.PickupItem) == "function" then
                        picked = pcall(_G.PickupItem, rec.id)
                    end
                elseif rec.kind == "macro" and type(_G.PickupMacro) == "function" then
                    picked = pcall(_G.PickupMacro, rec.id)
                end
            end
            if picked and hasCursorInfo then
                local okCur, curType = pcall(_G.GetCursorInfo)
                if (not okCur) or SafeAPI.IsSecret(curType) or curType == nil then
                    if type(_G.ClearCursor) == "function" then pcall(_G.ClearCursor) end
                    picked = false
                end
            end
            if picked then
                pcall(_G.PlaceAction, slot)
                if type(_G.ClearCursor) == "function" then pcall(_G.ClearCursor) end
                restored = restored + 1
            end
        end
    end
    return true, restored
end

function GameAdapters.ExportEditModeStringSafe()
    if SafeAPI.InCombat() then return nil, "IN_COMBAT" end
    if not (C_EditMode and type(C_EditMode.GetLayouts) == "function" and type(C_EditMode.ConvertLayoutInfoToString) == "function") then
        return nil, "UNSUPPORTED"
    end
    local layouts = SafeAPI.SafeRead(C_EditMode.GetLayouts)
    if layouts == UNAVAILABLE or type(layouts) ~= "table" or type(layouts.layouts) ~= "table" then
        return nil, "NO_LAYOUTS"
    end
    local presetCount = (_G.Enum and _G.Enum.EditModePresetLayoutConstants and _G.Enum.EditModePresetLayoutConstants.NumPresetLayouts) or 2
    local rawActive = layouts.activeLayout
    local customIdx = 1
    if (not SafeAPI.IsSecret(rawActive)) and type(rawActive) == "number" then
        if rawActive > presetCount then
            customIdx = rawActive - presetCount
        elseif rawActive >= 1 and rawActive <= #layouts.layouts then
            customIdx = rawActive
        end
    end
    local info = layouts.layouts[customIdx] or layouts.layouts[1]
    if type(info) ~= "table" then return nil, "NO_ACTIVE_LAYOUT" end
    local str = SafeAPI.SafeRead(C_EditMode.ConvertLayoutInfoToString, info)
    if str == UNAVAILABLE or type(str) ~= "string" or str == "" then return nil, "ENCODE_FAILED" end
    return str, "OK"
end

function GameAdapters.ImportEditModeStringSafe(layoutStr, layoutName)
    if SafeAPI.InCombat() then return false, "IN_COMBAT" end
    if type(layoutStr) ~= "string" or layoutStr == "" then return false, "EMPTY" end
    if #layoutStr > 16384 then return false, "TOO_LARGE" end
    if not (C_EditMode and type(C_EditMode.ConvertStringToLayoutInfo) == "function"
        and type(C_EditMode.GetLayouts) == "function" and type(C_EditMode.SaveLayouts) == "function")
    then
        return false, "UNSUPPORTED"
    end
    local info = SafeAPI.SafeRead(C_EditMode.ConvertStringToLayoutInfo, layoutStr)
    if info == UNAVAILABLE or type(info) ~= "table" then return false, "INVALID_STRING" end
    local cleanName = (type(layoutName) == "string") and string.gsub(layoutName, "[|%c]", "") or ""
    if #cleanName > 32 then
        local cut = 32
        while cut > 0 do
            local b = string.byte(cleanName, cut + 1)
            if not b or b < 128 or b >= 192 then break end
            cut = cut - 1
        end
        cleanName = string.sub(cleanName, 1, cut)
    end
    info.layoutName = (cleanName ~= "") and cleanName or "ForeverSuite"
    local layouts = SafeAPI.SafeRead(C_EditMode.GetLayouts)
    if layouts == UNAVAILABLE or type(layouts) ~= "table" then return false, "NO_LAYOUTS" end
    layouts.layouts = layouts.layouts or {}
    if #layouts.layouts >= 5 then
        return false, "LAYOUT_LIMIT"
    end
    layouts.layouts[#layouts.layouts + 1] = info
    local ok = pcall(C_EditMode.SaveLayouts, layouts)
    return ok and true or false, ok and "IMPORTED" or "SAVE_FAILED"
end

function GameAdapters.GetServerTimeSafe()
    if type(_G.GetServerTime) == "function" then
        local t = SafeAPI.SafeRead(_G.GetServerTime)
        if t ~= UNAVAILABLE and type(t) == "number" and t > 0 then
            return math.floor(t)
        end
    end
    if type(_G.time) == "function" then
        local t = SafeAPI.SafeRead(_G.time)
        if t ~= UNAVAILABLE and type(t) == "number" and t > 0 then
            return math.floor(t)
        end
    end
    return nil
end
