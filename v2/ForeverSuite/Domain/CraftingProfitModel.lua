-- Module: Domain/CraftingProfitModel.lua
-- Responsibility: Pure Classic/Forever 1.60.1 crafting profit/margin calculator (5% AH cut, Fail-Closed on missing prices)
--                 and BiS -> Auctionator shopping query builder (Zero Fabricated Status).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local math_huge = math.huge
local string_lower = string.lower
local string_find = string.find
local table_insert = table.insert
local table_sort = table.sort

local AH_FEE_MULTIPLIER = 0.95

-- Verified Classic / WoW Forever 1.60.1 high-demand recipes with exact reagent quantities.
local CURATED_RECIPES = {
    -- 연금술 (Alchemy)
    { outputItemID = 13452, outputQty = 1, title = "살쾡이의 비약", prof = "연금술", skill = 280, reagents = { { itemID = 13464, name = "황금 산삼", qty = 2 }, { itemID = 13465, name = "은초롱이", qty = 2 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13454, outputQty = 1, title = "상급 비전 비약", prof = "연금술", skill = 285, reagents = { { itemID = 13463, name = "꿈풀", qty = 3 }, { itemID = 13465, name = "은초롱이", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13457, outputQty = 1, title = "상급 화염 보호 물약", prof = "연금술", skill = 290, reagents = { { itemID = 7068, name = "원소의 불", qty = 1 }, { itemID = 13463, name = "꿈풀", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13444, outputQty = 1, title = "일급 마나 물약", prof = "연금술", skill = 295, reagents = { { itemID = 13463, name = "꿈풀", qty = 3 }, { itemID = 13467, name = "얼음송이", qty = 2 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13446, outputQty = 1, title = "일급 치유 물약", prof = "연금술", skill = 275, reagents = { { itemID = 13464, name = "황금 산삼", qty = 2 }, { itemID = 13465, name = "은초롱이", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 5634,  outputQty = 1, title = "자유 행동의 물약", prof = "연금술", skill = 150, reagents = { { itemID = 6370, name = "검은아귀 기름", qty = 2 }, { itemID = 3820, name = "갈래물풀", qty = 1 }, { itemID = 3372, name = "가연성 약병", qty = 1 } } },
    { outputItemID = 3387,  outputQty = 1, title = "제한된 무적 물약", prof = "연금술", skill = 250, reagents = { { itemID = 8839, name = "실명초", qty = 2 }, { itemID = 8845, name = "유령버섯", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13423, outputQty = 1, title = "돌비늘 기름", prof = "연금술", skill = 250, reagents = { { itemID = 13422, name = "돌비늘 뱀장어", qty = 1 }, { itemID = 3372, name = "가연성 약병", qty = 1 } } },
    { outputItemID = 13510, outputQty = 1, title = "티탄의 영약", prof = "연금술", skill = 300, reagents = { { itemID = 8838, name = "태양풀", qty = 30 }, { itemID = 13423, name = "돌비늘 기름", qty = 10 }, { itemID = 13468, name = "검은 연꽃", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 13512, outputQty = 1, title = "강력한 마력의 영약", prof = "연금술", skill = 300, reagents = { { itemID = 13463, name = "꿈풀", qty = 30 }, { itemID = 13465, name = "은초롱이", qty = 10 }, { itemID = 13468, name = "검은 연꽃", qty = 1 }, { itemID = 8925, name = "수정 약병", qty = 1 } } },
    { outputItemID = 6370,  outputQty = 1, title = "검은아귀 기름", prof = "연금술", skill = 80, reagents = { { itemID = 6358, name = "기름기 많은 검은아귀", qty = 2 }, { itemID = 3371, name = "빈 유리병", qty = 1 } } },
    { outputItemID = 6371,  outputQty = 1, title = "화염 기름", prof = "연금술", skill = 130, reagents = { { itemID = 6359, name = "불지느러미 퉁돔", qty = 2 }, { itemID = 3371, name = "빈 유리병", qty = 1 } } },
    -- 요리 (Cooking)
    { outputItemID = 13931, outputQty = 1, title = "밤비늘 수프", prof = "요리", skill = 250, reagents = { { itemID = 13759, name = "생 밤비늘 퉁돔", qty = 1 }, { itemID = 159, name = "시원한 샘물", qty = 1 } } },
    { outputItemID = 13928, outputQty = 1, title = "오징어 구이", prof = "요리", skill = 240, reagents = { { itemID = 13755, name = "겨울오징어", qty = 1 }, { itemID = 3713, name = "부드러운 양념", qty = 1 } } },
    { outputItemID = 13935, outputQty = 1, title = "데친 해비늘 연어", prof = "요리", skill = 250, reagents = { { itemID = 13760, name = "생 해비늘 연어", qty = 1 } } },
    { outputItemID = 12218, outputQty = 1, title = "괴물 오믈렛", prof = "요리", skill = 225, reagents = { { itemID = 12207, name = "거대한 알", qty = 1 }, { itemID = 3713, name = "부드러운 양념", qty = 2 } } },
    { outputItemID = 6657,  outputQty = 1, title = "별미 돌연변이 물고기", prof = "요리", skill = 85, reagents = { { itemID = 6522, name = "돌연변이 물고기", qty = 1 }, { itemID = 2678, name = "순한 양념", qty = 1 } } },
    -- 재봉술 / 가죽세공 / 대장기술 / 기계공학
    { outputItemID = 14342, outputQty = 1, title = "달빛옷감", prof = "재봉술", skill = 250, reagents = { { itemID = 14256, name = "지옥옷감", qty = 2 } } },
    { outputItemID = 14156, outputQty = 1, title = "바닥없는 가방", prof = "재봉술", skill = 300, reagents = { { itemID = 14342, name = "달빛옷감", qty = 12 }, { itemID = 14048, name = "룬무늬 두루마리", qty = 8 }, { itemID = 14341, name = "룬실타래", qty = 2 } } },
    { outputItemID = 15062, outputQty = 1, title = "데빌사우루스 다리보호구", prof = "가죽세공", skill = 300, reagents = { { itemID = 15417, name = "데빌사우루스 가죽", qty = 14 }, { itemID = 8170, name = "튼튼한 가죽", qty = 30 }, { itemID = 14341, name = "룬실타래", qty = 1 } } },
    { outputItemID = 15063, outputQty = 1, title = "데빌사우루스 건틀릿", prof = "가죽세공", skill = 295, reagents = { { itemID = 15417, name = "데빌사우루스 가죽", qty = 8 }, { itemID = 8170, name = "튼튼한 가죽", qty = 30 }, { itemID = 14341, name = "룬실타래", qty = 1 } } },
    { outputItemID = 12359, outputQty = 1, title = "토륨 주괴 제련/가공", prof = "대장기술", skill = 250, reagents = { { itemID = 10620, name = "토륨 광석", qty = 1 } } },
    { outputItemID = 10646, outputQty = 1, title = "고블린 공병 폭탄", prof = "기계공학", skill = 205, reagents = { { itemID = 4338, name = "마법옷감", qty = 1 }, { itemID = 4377, name = "강한 화약", qty = 3 }, { itemID = 10561, name = "불안정한 방아쇠", qty = 1 } } },
    { outputItemID = 20749, outputQty = 1, title = "반짝이는 마술사 오일", prof = "마법부여", skill = 300, reagents = { { itemID = 14344, name = "눈부신 큰 결정", qty = 2 }, { itemID = 4625, name = "화염초", qty = 3 }, { itemID = 18256, name = "마력 깃든 약병", qty = 1 } } },
}

local CraftingProfitModel = {
    CURATED_RECIPES = CURATED_RECIPES,
    AH_FEE_MULTIPLIER = AH_FEE_MULTIPLIER,
}
ns.Domain.CraftingProfitModel = CraftingProfitModel

local function ValidPositivePrice(v)
    if type(v) ~= "number" or v ~= v or v <= 0 or v >= math_huge then
        return nil
    end
    local f = math_floor(v)
    if f < 1 then return nil end
    return f
end

-- Evaluates exact crafting profit/margin after 5% AH cut.
-- Fail-Closed: NEVER fabricates 0c when output or any reagent price is missing!
function CraftingProfitModel.EvaluateRecipeProfit(recipe, getPriceFn)
    if type(recipe) ~= "table" or type(recipe.outputItemID) ~= "number" or recipe.outputItemID <= 0 then
        return { status = "INVALID_RECIPE", netProfit = nil, marginPct = nil, materialCost = nil, outputPrice = nil, missingItems = {} }
    end
    if type(recipe.reagents) ~= "table" or #recipe.reagents == 0 then
        return { status = "NO_REAGENTS", netProfit = nil, marginPct = nil, materialCost = nil, outputPrice = nil, missingItems = {} }
    end
    if type(getPriceFn) ~= "function" then
        return { status = "PRICE_SOURCE_UNAVAILABLE", netProfit = nil, marginPct = nil, materialCost = nil, outputPrice = nil, missingItems = {} }
    end

    local outPrice = ValidPositivePrice(getPriceFn(recipe.outputItemID))
    local outQty = (type(recipe.outputQty) == "number" and recipe.outputQty >= 1) and math_floor(recipe.outputQty) or 1
    local matCost = 0
    local missingItems = {}
    for _, rg in ipairs(recipe.reagents) do
        if type(rg) ~= "table" or type(rg.itemID) ~= "number" or rg.itemID <= 0 then
            return { status = "INVALID_RECIPE", netProfit = nil, marginPct = nil, materialCost = nil, outputPrice = nil, missingItems = {} }
        end
        if type(rg.qty) == "number" and (rg.qty ~= rg.qty or rg.qty >= math_huge or rg.qty < 0) then
            return { status = "INVALID_RECIPE", netProfit = nil, marginPct = nil, materialCost = nil, outputPrice = nil, missingItems = {} }
        end
        local q = (type(rg.qty) == "number" and rg.qty >= 1) and math_floor(rg.qty) or 1
        local rp = ValidPositivePrice(getPriceFn(rg.itemID))
        if rp then
            matCost = matCost + (rp * q)
        else
            missingItems[#missingItems + 1] = tostring(rg.name or ("#" .. tostring(rg.itemID)))
        end
    end

    if not outPrice then
        return {
            status = "MISSING_OUTPUT_PRICE",
            outputPrice = nil,
            materialCost = (#missingItems == 0) and matCost or nil,
            netProfit = nil,
            marginPct = nil,
            missingItems = missingItems,
        }
    end
    if #missingItems > 0 then
        return {
            status = "MISSING_MAT_PRICE",
            outputPrice = outPrice * outQty,
            materialCost = nil,
            netProfit = nil,
            marginPct = nil,
            missingItems = missingItems,
        }
    end

    local grossRevenue = outPrice * outQty
    local netRevenue = math_floor(grossRevenue * AH_FEE_MULTIPLIER)
    local netProfit = netRevenue - matCost
    local marginPct = (matCost > 0) and math_floor(((netProfit * 100) / matCost) + 0.5) or nil
    return {
        status = "OK",
        outputPrice = grossRevenue,
        netRevenue = netRevenue,
        materialCost = matCost,
        netProfit = netProfit,
        marginPct = marginPct,
        missingItems = {},
    }
end

function CraftingProfitModel.RankProfitableRecipes(recipes, getPriceFn, opts)
    opts = type(opts) == "table" and opts or {}
    local src = (type(recipes) == "table" and #recipes > 0) and recipes or CURATED_RECIPES
    local profFilter = (type(opts.profFilter) == "string" and opts.profFilter ~= "" and opts.profFilter ~= "all") and opts.profFilter or nil
    local pricedOnly = opts.pricedOnly == true
    local q = string_lower(tostring(opts.query or ""))

    local out = {}
    for _, r in ipairs(src) do
        if type(r) == "table" and type(r.title) == "string" then
            if (not profFilter) or (r.prof == profFilter) then
                local hay = string_lower(r.title .. " " .. tostring(r.prof or ""))
                if q == "" or string_find(hay, q, 1, true) then
                    local ev = CraftingProfitModel.EvaluateRecipeProfit(r, getPriceFn)
                    if (not pricedOnly) or (ev.status == "OK") then
                        table_insert(out, {
                            recipe = r,
                            eval = ev,
                        })
                    end
                end
            end
        end
    end

    table_sort(out, function(a, b)
        local aOk = (a.eval.status == "OK")
        local bOk = (b.eval.status == "OK")
        if aOk ~= bOk then return aOk end
        if aOk and bOk then
            if a.eval.netProfit ~= b.eval.netProfit then
                return a.eval.netProfit > b.eval.netProfit
            end
            if (a.eval.marginPct or -9999) ~= (b.eval.marginPct or -9999) then
                return (a.eval.marginPct or -9999) > (b.eval.marginPct or -9999)
            end
        end
        return tostring(a.recipe.title) < tostring(b.recipe.title)
    end)

    return out
end

-- Builds a clean Auctionator shopping list payload for AH-buyable BiS items (Fail-Closed on non-AH items).
function CraftingProfitModel.BuildBiSShoppingQuery(item, sourceMeta)
    if type(item) ~= "table" or type(item.title) ~= "string" or item.title == "" then
        return nil, "INVALID_ITEM"
    end
    if type(sourceMeta) == "table" and sourceMeta.ahStatus ~= "YES" then
        return nil, "NOT_AH_BUYABLE"
    end
    return {
        listName = "ForeverSuite BiS",
        searchTerms = { item.title },
    }, nil
end
