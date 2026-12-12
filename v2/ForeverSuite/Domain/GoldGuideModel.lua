-- Module: Domain/GoldGuideModel.lua
-- Responsibility: Pure Lua 5.1 level-aware fast gold farming guide domain model for Classic Era & WoW Forever 1.60.1.
--                 Maps player level (1-60) to curated high-yield routes (fishing, pools, gathering, mob drops),
--                 joins live Auctionator prices without fabricating 0c, and computes mount gold goal progress.
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G, zero CreateFrame).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tostring = tostring
local math_floor = math.floor
local tonumber = tonumber
local string_find = string.find
local string_lower = string.lower
local string_gsub = string.gsub
local table_sort = table.sort

local GoldGuideModel = {}
ns.Domain.GoldGuideModel = GoldGuideModel

GoldGuideModel.BRACKETS = {
    { id = "auto",    label = "내 레벨(자동)", short = "자동",   minLv = 1,  maxLv = 60 },
    { id = "lv1_20",  label = "Lv 1~20",      short = "1~20",   minLv = 1,  maxLv = 20 },
    { id = "lv21_35", label = "Lv 21~35",     short = "21~35",  minLv = 21, maxLv = 35 },
    { id = "lv36_45", label = "Lv 36~45",     short = "36~45",  minLv = 36, maxLv = 45 },
    { id = "lv46_55", label = "Lv 46~55",     short = "46~55",  minLv = 46, maxLv = 55 },
    { id = "lv56_60", label = "Lv 56~60",     short = "56~60",  minLv = 56, maxLv = 60 },
}

local BRACKET_BY_ID = {}
for i = 1, #GoldGuideModel.BRACKETS do
    BRACKET_BY_ID[GoldGuideModel.BRACKETS[i].id] = GoldGuideModel.BRACKETS[i]
end

-- Curated Classic Era + WoW Forever 1.60.1 fast gold routes across 5 level brackets (25 verified routes).
-- Every route includes verified mapID/x/y for 1-click /way navigation and real itemIDs for live Auctionator pricing.
GoldGuideModel.ROUTES = {
    -- ================= Lv 1~20: 초반 종잣돈 · 가방·스킬비 확보 =================
    {
        id = "g1_deviate",
        bracket = "lv1_20",
        priority = 1,
        category = "fishing",
        tag = "낚시·어군",
        title = "통곡 오아시스 돌연변이 물고기 어군",
        zone = "불모의 땅 · 잊혀진 웅덩이",
        reqSkill = "낚시 1+",
        faction = "ALL",
        itemIDs = { 6522 },
        mapID = 1413, x = 0.552, y = 0.418,
        why = "숙련 1부터 낚을 수 있는 최고 효자 어종. 요리/생물 그대로 경매장 회전율이 매우 빨라 초반 종잣돈 1순위.",
    },
    {
        id = "g1_oily_westfall",
        bracket = "lv1_20",
        priority = 2,
        category = "fishing",
        tag = "낚시·어군",
        title = "서부 몰락지대 해안 기름기 많은 아귀 · 표류 잔해",
        zone = "서부 몰락지대 해안",
        reqSkill = "낚시 55+",
        faction = "ALLIANCE",
        itemIDs = { 6358, 2589, 2318 },
        mapID = 1436, x = 0.284, y = 0.442,
        why = "연금술 자유 행동의 물약 핵심 재료(검은아귀 기름) + 표류 잔해 상자에서 옷감·가죽·포션이 함께 나와 수익 안정적.",
    },
    {
        id = "g1_oily_barrens",
        bracket = "lv1_20",
        priority = 2,
        category = "fishing",
        tag = "낚시·어군",
        title = "톱니항 동부 해안 기름기 많은 아귀 어군",
        zone = "불모의 땅 · 톱니항 해안",
        reqSkill = "낚시 55+",
        faction = "HORDE",
        itemIDs = { 6358, 6308 },
        mapID = 1413, x = 0.630, y = 0.528,
        why = "톱니항 바로 아래 해안을 따라 어군이 밀집. 기름기 많은 아귀는 저레벨부터 만렙까지 꾸준히 팔리는 연금 재료.",
    },
    {
        id = "g1_darkshore_wreck",
        bracket = "lv1_20",
        priority = 3,
        category = "fishing",
        tag = "낚시·어군",
        title = "어둠해안 해안선 어군 · 표류 잔해 순회",
        zone = "어둠의 해안",
        reqSkill = "낚시 55+",
        faction = "ALLIANCE",
        itemIDs = { 6358, 6359 },
        mapID = 1439, x = 0.358, y = 0.412,
        why = "긴 해안선을 따라 몹 애드 없이 안전하게 어군·표류 잔해를 쓸어 담으며 낚시 숙련과 골드를 동시에 확보.",
    },
    {
        id = "g1_copper_herbs",
        bracket = "lv1_20",
        priority = 4,
        category = "gather",
        tag = "채집",
        title = "초반 약초(은엽초·평온초·뱀뿌리) + 구리 광맥 동시 채집",
        zone = "엘윈 숲 · 듀로타 · 어둠해안",
        reqSkill = "채집 1~75",
        faction = "ALL",
        itemIDs = { 2452, 2450, 765, 2770 },
        mapID = 1429, x = 0.480, y = 0.580,
        why = "신속의 물약 재료인 갈래물풀(찔레가시/마법초 부산물)과 구리 주괴는 경매장에서 20개 묶음 단위로 즉시 소화됨.",
    },
    {
        id = "g1_deadmines_cloth",
        bracket = "lv1_20",
        priority = 5,
        category = "mob",
        tag = "사냥·드랍",
        title = "인간형 몹 사냥 (리넨·양모 옷감 + 녹템 경매/마부)",
        zone = "서부 몰락지대 · 불모의 땅",
        reqSkill = "Lv 14~20",
        faction = "ALL",
        itemIDs = { 2592, 2589, 10940 },
        mapID = 1436, x = 0.425, y = 0.715,
        why = "저레벨 인간형 몹은 리넨·양모 옷감과 녹색 장비를 동시에 드랍. 20개 묶음 경매 출품으로 초반 가방/스킬비 해결.",
    },

    -- ================= Lv 21~35: 40레벨 말 100g 준비 핵심 구간 =================
    {
        id = "g2_sagefish_hillsbrad",
        bracket = "lv21_35",
        priority = 1,
        category = "fishing",
        tag = "낚시·어군",
        title = "힐스브래드 강변 총명어 떼 집중 순회",
        zone = "힐스브래드 구릉지 · 남녘해안 동쪽 강",
        reqSkill = "낚시 75+",
        faction = "ALL",
        itemIDs = { 21071, 6361 },
        mapID = 1424, x = 0.624, y = 0.425,
        why = "힐러·캐스터 5초당 마나회복 음식 재료 총명어 어군이 강변에 17곳 밀집. 40말 100g 모으기 최고 효율 루트.",
    },
    {
        id = "g2_sagefish_ashenvale",
        bracket = "lv21_35",
        priority = 2,
        category = "fishing",
        tag = "낚시·어군",
        title = "잿빛 골짜기 내륙 수역 총명어 떼 순회",
        zone = "잿빛 골짜기 강·호수",
        reqSkill = "낚시 75+",
        faction = "ALL",
        itemIDs = { 21071, 6362 },
        mapID = 1440, x = 0.485, y = 0.681,
        why = "내륙 강과 호수에 25개 총명어 스폰 포인트 분포. /fs fish tour 로 최단 순회 시 시간당 어획량 극대화.",
    },
    {
        id = "g2_firefin_stv",
        bracket = "lv21_35",
        priority = 3,
        category = "fishing",
        tag = "낚시·어군",
        title = "가시덤불 · 저습지 해안 불지느러미 퉁돔 & 검은아귀",
        zone = "가시덤불 골짜기 · 저습지 해안",
        reqSkill = "낚시 130+",
        faction = "ALL",
        itemIDs = { 6359, 6358 },
        mapID = 1434, x = 0.270, y = 0.740,
        why = "화염 강화 비약 핵심 재료인 불지느러미 기름 수요가 레이드 시즌 내내 유지되어 단가가 높게 형성됨.",
    },
    {
        id = "g2_redridge_forever",
        bracket = "lv21_35",
        priority = 4,
        category = "fishing",
        tag = "낚시·어군",
        title = "붉은마루 호수 엉뚱지느러미 떼 (포에버 전용)",
        zone = "붉은마루 산맥 · 영원의 호수",
        reqSkill = "낚시 75+",
        faction = "ALL",
        itemIDs = { 251524, 6289 },
        mapID = 1433, x = 0.545, y = 0.512,
        why = "WoW 포에버 전용 어군 포인트. 경쟁이 적고 안전 지대라 저숙련에서도 편안하게 수익화 가능.",
    },
    {
        id = "g2_arathi_elementals",
        bracket = "lv21_35",
        priority = 5,
        category = "mob",
        tag = "사냥·드랍",
        title = "아라시 고원 정령 마법진 (원소의 불·대지·물)",
        zone = "아라시 고원 · 속박의 마법진",
        reqSkill = "Lv 32~38",
        faction = "ALL",
        itemIDs = { 7068, 7067, 7070 },
        mapID = 1417, x = 0.520, y = 0.505,
        why = "화염 보호 물약·자연 보호 물약 재료인 원소의 불/대지가 드랍. 경매장 단가가 높아 40말 자금 단축에 직결.",
    },
    {
        id = "g2_iron_herbs",
        bracket = "lv21_35",
        priority = 6,
        category = "gather",
        tag = "채집",
        title = "아라시 · 천침 봉우리 철 광맥 & 갈래물풀·생명의 뿌리",
        zone = "아라시 고원 · 버섯구름 봉우리",
        reqSkill = "채집 125+",
        faction = "ALL",
        itemIDs = { 2452, 3357, 2772, 3575 },
        mapID = 1417, x = 0.460, y = 0.420,
        why = "철 주괴/강철 주괴와 중급 약초는 30~40레벨 제작·전문기술 숙련 수요가 꾸준해 빠른 현금화에 유리.",
    },

    -- ================= Lv 36~45: 40레벨 말 100g 막판 스퍼트 =================
    {
        id = "g3_badlands_earth",
        bracket = "lv36_45",
        priority = 1,
        category = "mob",
        tag = "사냥·드랍",
        title = "황야의 땅 바위 정령 (원소의 대지 · 단단한 암석)",
        zone = "황야의 땅 서부",
        reqSkill = "Lv 38~43",
        faction = "ALL",
        itemIDs = { 7067, 7912, 3858 },
        mapID = 1418, x = 0.165, y = 0.620,
        why = "상급 자연 보호 물약·숫돌 핵심 재료 원소의 대지 최고 파밍처. 회색 잡템 상점가도 높아 40말 자금 최속 확보.",
    },
    {
        id = "g3_tanaris_eel",
        bracket = "lv36_45",
        priority = 2,
        category = "fishing",
        tag = "낚시·어군",
        title = "타나리스 동부 해안 돌비늘 뱀장어 · 밤비늘 퉁돔",
        zone = "타나리스 · 스팀휘들 항구 해안",
        reqSkill = "낚시 205+",
        faction = "ALL",
        itemIDs = { 13422, 13759, 13755 },
        mapID = 1446, x = 0.682, y = 0.245,
        why = "티탄의 영약 재료 돌비늘 뱀장어 + 야간(18~06시) 마나회복 요리 밤비늘 퉁돔 동시 수급. 낚시 골드 최상위 스팟.",
    },
    {
        id = "g3_stv_jaguar_coast",
        bracket = "lv36_45",
        priority = 3,
        category = "fishing",
        tag = "낚시·어군",
        title = "가시덤불 해안 어군 · 표류 잔해 54포인트 순회",
        zone = "가시덤불 골짜기 서부 해안",
        reqSkill = "낚시 150+",
        faction = "ALL",
        itemIDs = { 13422, 6359, 4338 },
        mapID = 1434, x = 0.257, y = 0.492,
        why = "불지느러미·검은아귀·표류 잔해(비단/마법 옷감, 두꺼운 가죽, 치유 물약)를 /fs fish tour 로 끊김 없이 순회.",
    },
    {
        id = "g3_swamp_jaguars",
        bracket = "lv36_45",
        priority = 4,
        category = "mob",
        tag = "사냥·드랍",
        title = "슬픔의 늪 맹수 · 용혈족 (작은 화염 주머니 · 두꺼운 가죽)",
        zone = "슬픔의 늪 · 안개갈대 해안",
        reqSkill = "Lv 38~44",
        faction = "ALL",
        itemIDs = { 4402, 4304, 13758 },
        mapID = 1435, x = 0.850, y = 0.480,
        why = "드래곤 요리/물약 재료 작은 화염 주머니와 두꺼운 가죽, 해안 낚시까지 동선이 겹쳐 경험치+골드 병행에 최적.",
    },
    {
        id = "g3_mithril_fadeleaf",
        bracket = "lv36_45",
        priority = 5,
        category = "gather",
        tag = "채집",
        title = "황야의 땅 · 페랄라스 미스릴 광맥 & 시체꽃·미명초",
        zone = "황야의 땅 · 페랄라스",
        reqSkill = "채집 175+",
        faction = "ALL",
        itemIDs = { 3858, 3860, 3818, 8838 },
        mapID = 1418, x = 0.420, y = 0.350,
        why = "미스릴 주괴와 도적 실명 가루 재료 미명초는 경매장 상시 고수요 품목.",
    },

    -- ================= Lv 46~55: 만렙 & 60빠른말 준비 =================
    {
        id = "g4_feralas_eel",
        bracket = "lv46_55",
        priority = 1,
        category = "fishing",
        tag = "낚시·어군",
        title = "페랄라스 해안 돌비늘 뱀장어 · 밤비늘 퉁돔 집중 낚시",
        zone = "페랄라스 · 잊혀진 해안",
        reqSkill = "낚시 225+",
        faction = "ALL",
        itemIDs = { 13422, 13759, 13755 },
        mapID = 1444, x = 0.458, y = 0.684,
        why = "돌비늘 뱀장어 어군 밀도가 매우 높고 경쟁이 타나리스보다 적어 안정적인 시간당 골드 확보 가능.",
    },
    {
        id = "g4_azshara_water",
        bracket = "lv46_55",
        priority = 2,
        category = "fishing",
        tag = "낚시·어군",
        title = "아즈샤라 폭풍의 만 원소의 물 웅덩이 & 겨울오징어",
        zone = "아즈샤라 · 폭풍의 만",
        reqSkill = "낚시 250~275+",
        faction = "ALL",
        itemIDs = { 7070, 13755, 13422 },
        mapID = 1447, x = 0.660, y = 0.510,
        why = "물 웅덩이에서 상급 냉기 보호 물약 재료 원소의 물(및 물의 정수) 획득 + 해안가 겨울오징어·돌비늘 동시 파밍.",
    },
    {
        id = "g4_ungoro_devilsaur",
        bracket = "lv46_55",
        priority = 3,
        category = "gather",
        tag = "채집",
        title = "운고로 분화구 화염 정령 · 데빌사우루스 가죽 · 황금 산삼",
        zone = "운고로 분화구 · 불기둥 마루",
        reqSkill = "Lv 50~55 / 채집 250+",
        faction = "ALL",
        itemIDs = { 15417, 7068, 13464, 13465 },
        mapID = 1449, x = 0.495, y = 0.470,
        why = "데빌사우루스 가죽, 산은초롱이, 원소의 불, 풍부한 토륨 광맥이 원형 동선 안에 모두 모여 있어 최고의 복합 파밍지.",
    },
    {
        id = "g4_felwood_satyr",
        bracket = "lv46_55",
        priority = 4,
        category = "mob",
        tag = "사냥·드랍",
        title = "악령의 숲 사티로스 (지옥옷감 · 악마의 룬 · 룬무늬 옷감)",
        zone = "악령의 숲 · 비취불꽃 골짜기",
        reqSkill = "Lv 50~55",
        faction = "ALL",
        itemIDs = { 14256, 14047, 13463 },
        mapID = 1448, x = 0.465, y = 0.295,
        why = "지옥옷감과 룬무늬 옷감은 경매장 현금화가 즉각적이며, 마나 캐스터용 악마의 룬까지 자체 수급 가능.",
    },

    -- ================= Lv 56~60: 60레벨 빠른 말 1,000g & 레이드 소비품 =================
    {
        id = "g5_hyjal_epl_fish",
        bracket = "lv56_60",
        priority = 1,
        category = "fishing",
        tag = "낚시·어군",
        title = "하이잘 산(포에버) · 동부 역병지대 · 여명의 설원 고급 어군",
        zone = "하이잘 산 · 동부 역병지대 · 여명의 설원",
        reqSkill = "낚시 275~300",
        faction = "ALL",
        itemIDs = { 13422, 13759, 13888, 13889 },
        mapID = 2482, x = 0.678, y = 0.394,
        why = "티탄 영약·마나 요리·체력/정신력 레이드 음식 핵심 어종을 최고 숙련 수역에서 집중 파밍. 60빠른말 1,000g 안정 루트.",
    },
    {
        id = "g5_lotus_plaguebloom",
        bracket = "lv56_60",
        priority = 2,
        category = "gather",
        tag = "채집",
        title = "동부 역병지대 · 여명의 설원 검은 연꽃 & 역병초·얼음송이",
        zone = "동부 역병지대 · 여명의 설원",
        reqSkill = "약초채집 285~300",
        faction = "ALL",
        itemIDs = { 13468, 13466, 13467, 13465 },
        mapID = 1423, x = 0.540, y = 0.580,
        why = "영약 핵심 재료 검은 연꽃과 살쾡이/마나 물약 재료 역병초·얼음송이는 만렙 경매장 최상위 단가 품목.",
    },
    {
        id = "g5_rich_thorium",
        bracket = "lv56_60",
        priority = 3,
        category = "gather",
        tag = "채집",
        title = "풍부한 토륨 광맥 순회 (신비한 수정 · 토륨 주괴)",
        zone = "동부 역병지대 · 여명의 설원 · 실리더스",
        reqSkill = "채광 275+",
        faction = "ALL",
        itemIDs = { 12363, 12359, 10620 },
        mapID = 1452, x = 0.585, y = 0.470,
        why = "아케이나이트 주괴 재료 신비한 수정 1개만 떠도 60빠른말 자금이 단숨에 점프. 토륨 주괴·보석 부산물 수익도 탄탄.",
    },
    {
        id = "g5_tyrs_hand_essences",
        bracket = "lv56_60",
        priority = 4,
        category = "mob",
        tag = "사냥·드랍",
        title = "티르의 손 · 실리더스 정령 (불·바람·물·대지의 정수 · 십자군)",
        zone = "동부 역병지대 · 티르의 손 / 실리더스",
        reqSkill = "Lv 58~60",
        faction = "ALL",
        itemIDs = { 7078, 7082, 7080, 12811, 14047 },
        mapID = 1423, x = 0.835, y = 0.785,
        why = "십자군 정예의 높은 현금+룬무늬 옷감+희귀 도안/정의의 보주, 또는 실리더스/악령의 숲 원소 정수 파밍으로 고시급(GPH) 달성.",
    },
}

local function IsPositivePrice(v)
    return type(v) == "number" and v == v and v > 0 and v < 1e15
end

function GoldGuideModel.ResolveBracketForLevel(level)
    local lvl = (type(level) == "number") and level or tonumber(level)
    if type(lvl) ~= "number" or lvl ~= lvl or lvl <= 20 then
        return "lv1_20"
    elseif lvl <= 35 then
        return "lv21_35"
    elseif lvl <= 45 then
        return "lv36_45"
    elseif lvl <= 55 then
        return "lv46_55"
    else
        return "lv56_60"
    end
end

function GoldGuideModel.FormatCount(n)
    if type(n) ~= "number" or n ~= n or n < 0 then
        return nil
    end
    local s = tostring(math_floor(n))
    local out = s
    while true do
        local nextOut, k = string_gsub(out, "^(%d+)(%d%d%d)", "%1,%2")
        out = nextOut
        if k == 0 then break end
    end
    return out
end

function GoldGuideModel.GetBracketSpec(bracketId)
    return BRACKET_BY_ID[bracketId] or BRACKET_BY_ID.lv1_20
end

function GoldGuideModel.GetDefaultMountGoalForLevel(level)
    if type(level) == "number" and level == level and level >= 40 then
        return "mount60"
    end
    return "mount40"
end

local function MatchesFaction(routeFaction, playerFaction)
    if routeFaction == "ALL" or type(routeFaction) ~= "string" then
        return true
    end
    if type(playerFaction) ~= "string" or playerFaction == "" then
        return true
    end
    return string_lower(routeFaction) == string_lower(playerFaction)
end

-- Builds level-tailored gold farming recommendations enriched with live Auctionator prices & mount goal counts.
-- Zero fabricated prices: missing AH prices keep bestPriceCopper = nil and mountUnitsNeeded = nil.
function GoldGuideModel.BuildLevelRecommendations(opts)
    opts = type(opts) == "table" and opts or {}
    local level = (type(opts.level) == "number" and opts.level == opts.level and opts.level > 0) and math_floor(opts.level) or nil
    local reqBracket = (type(opts.bracketId) == "string" and opts.bracketId ~= "") and opts.bracketId or "auto"
    local effectiveBracket = (reqBracket == "auto") and GoldGuideModel.ResolveBracketForLevel(level) or reqBracket
    if not BRACKET_BY_ID[effectiveBracket] then
        effectiveBracket = "lv1_20"
    end
    local tagFilter = (type(opts.tagFilter) == "string" and opts.tagFilter ~= "") and opts.tagFilter or "all"
    local faction = opts.faction
    local getPriceFn = opts.getPriceFn
    local currentCopper = opts.currentCopper
    local goalCopper = opts.goalCopper

    local mrm = ns.Domain and ns.Domain.MarketRankModel
    local qRaw = string_lower(tostring(opts.query or ""))
    local qNorm = (mrm and type(mrm.NormalizeSearchText) == "function") and mrm.NormalizeSearchText(opts.query) or qRaw

    local rows = {}
    local pricedCount = 0

    for idx, r in ipairs(GoldGuideModel.ROUTES) do
        if r.bracket == effectiveBracket and MatchesFaction(r.faction, faction) then
            local catOk = (tagFilter == "all") or (r.category == tagFilter)
            if catOk then
                local hayRaw = string_lower(tostring(r.title) .. " " .. tostring(r.zone) .. " " .. tostring(r.tag) .. " " .. tostring(r.why))
                local hayNorm = (mrm and type(mrm.NormalizeSearchText) == "function") and mrm.NormalizeSearchText(r.title .. " " .. r.zone .. " " .. r.why) or hayRaw
                local qOk = (qRaw == "") or (string_find(hayRaw, qRaw, 1, true) ~= nil) or (qNorm ~= "" and string_find(hayNorm, qNorm, 1, true) ~= nil)
                if qOk then
                    local bestItemID = r.itemIDs and r.itemIDs[1] or nil
                    local bestPrice = nil
                    if type(getPriceFn) == "function" and type(r.itemIDs) == "table" then
                        for i = 1, #r.itemIDs do
                            local iid = r.itemIDs[i]
                            local p = getPriceFn(iid)
                            if IsPositivePrice(p) then
                                local fp = math_floor(p)
                                if (not bestPrice) or fp > bestPrice then
                                    bestPrice = fp
                                    bestItemID = iid
                                end
                            end
                        end
                    end

                    local mountUnits = nil
                    local mountAchieved = false
                    if bestPrice then
                        pricedCount = pricedCount + 1
                        if mrm and type(mrm.ComputeMountGoalProgress) == "function" then
                            local gp = mrm.ComputeMountGoalProgress(currentCopper, goalCopper, bestPrice)
                            mountUnits = gp.unitsNeeded
                            mountAchieved = gp.achieved == true
                        end
                    end

                    rows[#rows + 1] = {
                        id = r.id,
                        bracket = r.bracket,
                        priority = r.priority or 99,
                        category = r.category,
                        tag = r.tag,
                        title = r.title,
                        zone = r.zone,
                        reqSkill = r.reqSkill,
                        faction = r.faction,
                        itemIDs = r.itemIDs,
                        bestItemID = bestItemID,
                        bestPriceCopper = bestPrice,
                        hasPrice = (bestPrice ~= nil),
                        mountUnitsNeeded = mountUnits,
                        mountAchieved = mountAchieved,
                        mapID = r.mapID,
                        x = r.x,
                        y = r.y,
                        why = r.why,
                        _seq = idx,
                    }
                end
            end
        end
    end

    -- Sort: routes with live AH price rank first by highest AH unit price desc, then curated priority asc
    table_sort(rows, function(a, b)
        if a.hasPrice ~= b.hasPrice then
            return a.hasPrice
        end
        if a.hasPrice and b.hasPrice and a.bestPriceCopper ~= b.bestPriceCopper then
            return a.bestPriceCopper > b.bestPriceCopper
        end
        if a.priority ~= b.priority then
            return a.priority < b.priority
        end
        return a._seq < b._seq
    end)

    return rows, {
        detectedLevel = level,
        requestedBracket = reqBracket,
        effectiveBracket = effectiveBracket,
        bracketSpec = BRACKET_BY_ID[effectiveBracket],
        totalCount = #rows,
        pricedCount = pricedCount,
    }
end
