-- Module: Bridges/Spoken.lua
-- Responsibility: Official Spoken TTS bridge - tracks voice playback state without mutating CVars,
--                 ducks non-survival ForeverSuite SFX while letting survival alerts pierce, and yields QuestAutomation.
-- Layer: Bridges (Rank 3: zero CVar mutations; AddGate scoped strictly to ForeverSuite-owned clip IDs).
local _, ns = ...
ns.Bridges = ns.Bridges or {}

local type = type
local pcall = pcall
local string_sub = string.sub

local SpokenBridge = {
    registered = false,
    playingFlag = false,
    listeners = {},
}
ns.Bridges.Spoken = SpokenBridge

function SpokenBridge:OnPlaybackChange(cb)
    if type(cb) ~= "function" then return false end
    for i = 1, #self.listeners do
        if self.listeners[i] == cb then
            return true
        end
    end
    self.listeners[#self.listeners + 1] = cb
    return true
end

function SpokenBridge:OffPlaybackChange(cb)
    if type(cb) ~= "function" then return false end
    for i = #self.listeners, 1, -1 do
        if self.listeners[i] == cb then
            table.remove(self.listeners, i)
            return true
        end
    end
    return false
end

function SpokenBridge:NotifyPlayback(isPlaying)
    self.playingFlag = isPlaying == true
    local snap = {}
    for i = 1, #self.listeners do
        snap[i] = self.listeners[i]
    end
    for i = 1, #snap do
        pcall(snap[i], self.playingFlag)
    end
end

local function GetSpoken()
    local sp = ns.Api.AddonProbe.GetGlobal("Spoken")
    return (type(sp) == "table") and sp or nil
end

function SpokenBridge:IsPlaying()
    local sp = GetSpoken()
    if not sp then
        return false
    end
    if type(sp.IsPlaying) == "function" then
        local ok, playing = pcall(sp.IsPlaying, sp)
        if ok then
            self.playingFlag = playing == true
            return self.playingFlag
        end
        -- Fail-Safe: unknown playback state pauses non-essential FS SFX
        return true
    end
    return self.playingFlag == true
end

-- C2 / C7 contract: skip non-survival FS SFX & fishing sound boost while Spoken is playing;
-- critical survival warnings (e.g. HP <= 30%) always bypass audio ducking.
function SpokenBridge:ShouldDuckAudio(isSurvivalAlert)
    if isSurvivalAlert == true then
        return false
    end
    if ns.Bridges.BridgeHost:GetState("spoken") ~= "BRIDGE_ONLY" then
        return false
    end
    return self:IsPlaying()
end

function SpokenBridge:Init()
    local sp = GetSpoken()
    if not sp then
        return "WARMING"
    end
    if self.registered or self.hooksRegistered then
        self.registered = true
        return "OK"
    end

    if type(sp.RegisterCallback) == "function" then
        pcall(sp.RegisterCallback, sp, "PlaybackStarted", function()
            if ns.Bridges.BridgeHost:GetState("spoken") == "BRIDGE_ONLY" then
                SpokenBridge:NotifyPlayback(true)
            end
        end)
        pcall(sp.RegisterCallback, sp, "PlaybackStopped", function()
            if ns.Bridges.BridgeHost:GetState("spoken") == "BRIDGE_ONLY" then
                SpokenBridge:NotifyPlayback(false)
            end
        end)
    end

    -- Official Spoken:AddGate(fn) takes a single gate function(clip) -> holdReason | nil;
    -- always return nil for external clips so Spoken narration is never blocked.
    if type(sp.AddGate) == "function" then
        pcall(sp.AddGate, sp, function(clip)
            if type(clip) == "table" and type(clip.id) == "string" and string_sub(clip.id, 1, 3) == "fs:" then
                return nil
            end
            return nil
        end)
    end

    self.registered = true
    self.hooksRegistered = true
    return "OK"
end

ns.Bridges.BridgeHost:Register({
    id = "spoken",
    target = "Spoken",
    mode = "bridge",
    protected = false,
    yields = { "quest_automation" },
    init = function()
        return SpokenBridge:Init()
    end,
    teardown = function()
        SpokenBridge.registered = false
        SpokenBridge.playingFlag = false
    end,
})
