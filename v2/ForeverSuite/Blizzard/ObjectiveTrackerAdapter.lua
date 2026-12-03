-- Module: Blizzard/ObjectiveTrackerAdapter.lua
-- Responsibility: Zero-taint 3-mode (coexist / dim alpha / hide non-combat) adapter for Blizzard's default quest tracker frames
--                 (ObjectiveTrackerFrame, QuestObjectiveTracker, QuestWatchFrame, WatchFrame).
-- Layer: Blizzard
local _, ns = ...
ns.Blizzard = ns.Blizzard or {}

local pcall = pcall
local type = type
local ipairs = ipairs

local Adapter = {
    mode = "coexist",
    hooked = false,
    hookedFrames = {},
    touched = false,
}
ns.Blizzard.ObjectiveTrackerAdapter = Adapter

local CANDIDATE_NAMES = {
    "ObjectiveTrackerFrame",
    "QuestObjectiveTracker",
    "QuestWatchFrame",
    "WatchFrame",
}

local function IsForbiddenSafe(f)
    if type(f) ~= "table" then return true end
    if ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(f) then return true end
    if type(f.IsForbidden) == "function" then
        local ok, forb = pcall(f.IsForbidden, f)
        if (not ok) or (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.IsSecret(forb)) or forb == true then
            return true
        end
    end
    return false
end

local function RunOrDeferSafe(key, fn)
    if ns.Secure and ns.Secure.CombatQueue and type(ns.Secure.CombatQueue.RunOrDefer) == "function" then
        ns.Secure.CombatQueue:RunOrDefer(key, fn)
    elseif not (ns.Api and ns.Api.SafeAPI and ns.Api.SafeAPI.InCombat()) then
        pcall(fn)
    end
end

local function CollectTrackerFrames()
    local frames = {}
    local seen = {}
    for _, name in ipairs(CANDIDATE_NAMES) do
        local f = _G[name]
        if type(f) == "table" and not seen[f] and not IsForbiddenSafe(f) then
            seen[f] = true
            frames[#frames + 1] = { name = name, frame = f }
        end
    end
    return frames
end

local function EnsureHook(frame, frameKey)
    if Adapter.hookedFrames[frame] or not (frame and type(frame.HookScript) == "function") then
        return
    end
    Adapter.hookedFrames[frame] = true
    Adapter.hooked = true
    pcall(frame.HookScript, frame, "OnShow", function(f)
        if IsForbiddenSafe(f) then return end
        if Adapter.mode == "dim" then
            RunOrDeferSafe("blizz:dimObjTracker:" .. tostring(frameKey), function()
                if Adapter.mode == "dim" and f.SetAlpha then
                    pcall(f.SetAlpha, f, 0.15)
                end
            end)
        elseif Adapter.mode == "hide" then
            RunOrDeferSafe("blizz:hideObjTracker:" .. tostring(frameKey), function()
                if Adapter.mode == "hide" then
                    if f.SetAlpha then pcall(f.SetAlpha, f, 0) end
                    if f.Hide then pcall(f.Hide, f) end
                end
            end)
        end
    end)
end

function Adapter:ApplyMode(mode)
    local nextMode = mode or "coexist"
    self.mode = nextMode
    local entries = CollectTrackerFrames()
    if #entries == 0 then
        return false
    end

    -- True hands-off default: never touch Blizzard's tracker if coexist and never touched in this session!
    if nextMode == "coexist" then
        if not self.touched then
            return true
        end
        for _, entry in ipairs(entries) do
            local frame, key = entry.frame, entry.name
            RunOrDeferSafe("blizz:showObjTracker:" .. key, function()
                if Adapter.mode == "coexist" then
                    if frame.SetAlpha then pcall(frame.SetAlpha, frame, 1.0) end
                    if frame.Show then pcall(frame.Show, frame) end
                end
            end)
        end
        return true
    end

    self.touched = true
    for _, entry in ipairs(entries) do
        local frame, key = entry.frame, entry.name
        EnsureHook(frame, key)
        if nextMode == "dim" then
            RunOrDeferSafe("blizz:showObjTracker:" .. key, function()
                if Adapter.mode == "dim" then
                    if frame.SetAlpha then pcall(frame.SetAlpha, frame, 0.15) end
                    if frame.Show then pcall(frame.Show, frame) end
                end
            end)
        elseif nextMode == "hide" then
            RunOrDeferSafe("blizz:hideObjTracker:" .. key, function()
                if Adapter.mode == "hide" then
                    if frame.SetAlpha then pcall(frame.SetAlpha, frame, 0) end
                    if frame.Hide then pcall(frame.Hide, frame) end
                end
            end)
        end
    end
    return true
end
