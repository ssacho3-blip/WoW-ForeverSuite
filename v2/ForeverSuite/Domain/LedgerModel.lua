-- Module: Domain/LedgerModel.lua
-- Responsibility: Pure gold ledger computation and tabular currency formatting.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local math_floor = math.floor
local math_abs = math.abs
local string_format = string.format

local LedgerModel = {}
ns.Domain.LedgerModel = LedgerModel

function LedgerModel.FormatCopper(copper)
    if type(copper) ~= "number" then
        return "-"
    end
    local sign = copper < 0 and "-" or ""
    local absVal = math_floor(math_abs(copper) + 0.5)
    local g = math_floor(absVal / 10000)
    local s = math_floor((absVal % 10000) / 100)
    local c = absVal % 100
    if g > 0 then
        return string_format("%s%dg %02ds %02dc", sign, g, s, c)
    elseif s > 0 then
        return string_format("%s%ds %02dc", sign, s, c)
    end
    return string_format("%s%dc", sign, c)
end

function LedgerModel.Summarize(entries)
    local income = 0
    local expense = 0
    local count = 0
    for i = 1, #(entries or {}) do
        local e = entries[i]
        if type(e) == "table" and type(e.delta) == "number" then
            count = count + 1
            if e.delta >= 0 then
                income = income + e.delta
            else
                expense = expense + math_abs(e.delta)
            end
        end
    end
    return {
        count = count,
        income = income,
        expense = expense,
        net = income - expense,
    }
end

-- v6.16.1 (F3): Real-Time GPH (Gold Per Hour) Farming Meter + Auctionator/Vendor Fallback + 30-Session Ring Buffer
LedgerModel.MAX_GPH_SESSIONS = 30
LedgerModel.MIN_GPH_ELAPSED_SEC = 10

function LedgerModel.EvaluateItemValuation(itemID, count, auctionPrice, vendorPrice)
    if type(itemID) ~= "number" or itemID <= 0 then
        return nil
    end
    local qty = (type(count) == "number" and count > 0) and math_floor(count) or 1
    if type(auctionPrice) == "number" and auctionPrice == auctionPrice and auctionPrice > 0 then
        return {
            itemID = math_floor(itemID),
            count = qty,
            unitCopper = math_floor(auctionPrice),
            copper = math_floor(auctionPrice * qty),
            source = "auctionator",
        }
    end
    if type(vendorPrice) == "number" and vendorPrice == vendorPrice and vendorPrice > 0 then
        return {
            itemID = math_floor(itemID),
            count = qty,
            unitCopper = math_floor(vendorPrice),
            copper = math_floor(vendorPrice * qty),
            source = "vendor",
        }
    end
    return nil
end

function LedgerModel.ComputeGphBreakdown(session, nowSec)
    if type(session) ~= "table" then
        return nil
    end
    local startAt = session.startedAt
    if type(startAt) ~= "number" or startAt ~= startAt or type(nowSec) ~= "number" or nowSec ~= nowSec then
        return nil
    end
    local elapsed = nowSec - startAt
    if elapsed < LedgerModel.MIN_GPH_ELAPSED_SEC then
        return nil
    end
    local rawCoin = (type(session.rawCoinCopper) == "number" and session.rawCoinCopper == session.rawCoinCopper) and session.rawCoinCopper or 0
    local lootVal = (type(session.lootMarketCopper) == "number" and session.lootMarketCopper == session.lootMarketCopper) and session.lootMarketCopper or 0
    local gatherVal = (type(session.gatherMarketCopper) == "number" and session.gatherMarketCopper == session.gatherMarketCopper) and session.gatherMarketCopper or 0
    local scale = 3600.0 / elapsed

    local rawCoinGph = math_floor(rawCoin * scale + 0.5)
    local lootMarketGph = math_floor(lootVal * scale + 0.5)
    local gatherMarketGph = math_floor(gatherVal * scale + 0.5)
    local totalCopper = rawCoin + lootVal + gatherVal
    local totalGph = math_floor(totalCopper * scale + 0.5)

    local priceTag = "현금 기준"
    if lootVal > 0 or gatherVal > 0 then
        if session.usedAuctionPrice and session.usedVendorFallback then
            priceTag = "경매장+상점가"
        elseif session.usedAuctionPrice then
            priceTag = "경매장 시세"
        else
            priceTag = "상점가 기준"
        end
    end

    return {
        elapsedSec = math_floor(elapsed),
        rawCoinCopper = rawCoin,
        lootMarketCopper = lootVal,
        gatherMarketCopper = gatherVal,
        totalCopper = totalCopper,
        rawCoinGph = rawCoinGph,
        lootMarketGph = lootMarketGph,
        gatherMarketGph = gatherMarketGph,
        totalGph = totalGph,
        priceTag = priceTag,
    }
end

function LedgerModel.AppendGphHistory(history, record, maxCap)
    local cap = (type(maxCap) == "number" and maxCap >= 1) and math_floor(maxCap) or LedgerModel.MAX_GPH_SESSIONS
    local out = {}
    if type(history) == "table" then
        for i = 1, #history do
            out[#out + 1] = history[i]
        end
    end
    if type(record) == "table" then
        out[#out + 1] = record
    end
    while #out > cap do
        table.remove(out, 1)
    end
    return out
end
