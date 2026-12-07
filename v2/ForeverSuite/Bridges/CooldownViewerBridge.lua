-- Module: Bridges/CooldownViewerBridge.lua
-- Responsibility: Read-only WoW 12.1 C_CooldownViewer bridge (Essential / Utility / TrackedBuff).
--                 Strictly read-only: NEVER writes, anchors, or hooks protected Blizzard CooldownViewer frames.
-- Layer: Bridges (Rank 3: depends ONLY on Domain, Api, Secure).
local _, ns = ...
ns.Bridges = ns.Bridges or {}

local type = type
local pcall = pcall
local ipairs = ipairs
local math_floor = math.floor

local CooldownViewerBridge = {}
ns.Bridges.CooldownViewerBridge = CooldownViewerBridge

function CooldownViewerBridge:IsAvailable()
    local c121 = ns.Api and ns.Api.Compat121
    if not c121 then
        return false
    end
    local caps = c121:GetCapabilities()
    return caps.cooldownViewer == true
end

-- Reads a CooldownViewer category (0=Essential, 1=Utility, 2=TrackedBuff) safely; returns {} Fail-Closed.
function CooldownViewerBridge:GetCategoryCooldowns(category, limit)
    local out = {}
    if not self:IsAvailable() then
        return out
    end
    local cvNs = ns.Api.Compat121:GetNamespace("C_CooldownViewer")
    if type(cvNs) ~= "table" or type(cvNs.GetCooldownViewerCategorySet) ~= "function" then
        return out
    end
    local cat = (type(category) == "number") and math_floor(category) or 0
    local ok, ids = pcall(cvNs.GetCooldownViewerCategorySet, cat)
    if (not ok) or type(ids) ~= "table" then
        return out
    end
    local cap = (type(limit) == "number" and limit >= 1) and math_floor(limit) or 8
    for _, cdID in ipairs(ids) do
        if #out >= cap then break end
        if (not ns.Api.SafeAPI.IsSecret(cdID)) and type(cdID) == "number" and cdID > 0 then
            local info = nil
            if type(cvNs.GetCooldownViewerCooldownInfo) == "function" then
                local okI, raw = pcall(cvNs.GetCooldownViewerCooldownInfo, cdID)
                if okI and type(raw) == "table" then
                    info = raw
                end
            end
            local sid = (info and not ns.Api.SafeAPI.IsSecret(info.spellID) and type(info.spellID) == "number") and info.spellID or nil
            local nm = (info and not ns.Api.SafeAPI.IsSecret(info.name) and type(info.name) == "string") and info.name or nil
            out[#out + 1] = {
                cooldownID = cdID,
                spellID = sid,
                name = nm,
                category = cat,
                source = "native_121",
            }
        end
    end
    return out
end
