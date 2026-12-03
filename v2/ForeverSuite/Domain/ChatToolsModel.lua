-- Module: Domain/ChatToolsModel.lua
-- Responsibility: Pure Chat History ring buffer (bounded), UTF-8/Korean-safe token URL scanner (255-byte guard),
--                 hyperlink-preserving channel shortener & realm stripper, copy normalizer ({rt1..8}, |4:|;),
--                 and keyword alert matcher (Invariant I4: never stores secret text).
-- Layer: Domain (100% pure Lua 5.1; zero WoW API, zero _G).
local _, ns = ...
ns.Domain = ns.Domain or {}

local type = type
local ipairs = ipairs
local tonumber = tonumber
local tostring = tostring
local math_floor = math.floor
local string_byte = string.byte
local string_find = string.find
local string_format = string.format
local string_gmatch = string.gmatch
local string_gsub = string.gsub
local string_lower = string.lower
local string_match = string.match
local string_sub = string.sub
local table_concat = table.concat
local table_insert = table.insert
local table_remove = table.remove

local MAX_HISTORY = 100
local MAX_URL_LEN = 240
local MAX_CHAT_LINE_BYTES = 255

local KNOWN_TLDS = {
    com = true, net = true, org = true, edu = true, gov = true, info = true,
    io = true, gg = true, tv = true, co = true, me = true, app = true, dev = true,
    kr = true, jp = true, cn = true, tw = true, uk = true, de = true, fr = true,
    es = true, it = true, nl = true, ru = true, eu = true, ca = true, au = true,
    biz = true, xyz = true, site = true, link = true, live = true, pro = true,
}

local TRAILING_ASCII_PUNCT = "[%.,;:!%?%)%]%}'\"]+$"

local ChatToolsModel = {
    MAX_HISTORY = MAX_HISTORY,
    MAX_CHAT_LINE_BYTES = MAX_CHAT_LINE_BYTES,
}
ns.Domain.ChatToolsModel = ChatToolsModel

function ChatToolsModel.SanitizeText(raw)
    if type(raw) ~= "string" then
        return ""
    end
    return (string_gsub(raw, "|", "||"))
end

function ChatToolsModel.IsSafeHttpUrl(url)
    if type(url) ~= "string" or url == "" or #url > MAX_URL_LEN then
        return false
    end
    if string_find(url, "[%c%s|\\@]") then
        return false
    end
    local lower = string_lower(url)
    local host, rest = string_match(lower, "^https?://([%w%-_%.]+%.%a%a+)(.*)$")
    if not host then
        return false
    end
    if rest ~= "" and not string_find(rest, "^[:/%?#]") then
        return false
    end
    if string_find(rest, "^:") and not string_find(rest, "^:%d+([/%?#].*)?$") then
        return false
    end
    return true
end

local function LooksLikeUrlToken(tok)
    if type(tok) ~= "string" or #tok < 4 or #tok > MAX_URL_LEN then
        return false, nil
    end
    if string_find(tok, "[%c%s|\\@]") then
        return false, nil
    end
    local lower = string_lower(tok)
    if string_find(lower, "^https?://") then
        if ChatToolsModel.IsSafeHttpUrl(tok) then
            return true, tok
        end
        return false, nil
    end
    if string_find(lower, "^%a[%w%+%-%.]*://") then
        return false, nil
    end
    if string_find(lower, "^www%.[%w%-_]+%.%a%a+") then
        return true, "https://" .. tok
    end
    local host = string_match(tok, "^([%w%-_%.]+)")
    if not host then
        return false, nil
    end
    local label, tld = string_match(host, "^([%w%-_%.]+)%.(%a%a+)$")
    if not label or not tld then
        return false, nil
    end
    if not KNOWN_TLDS[string_lower(tld)] then
        return false, nil
    end
    -- Reject pure numeric hosts like 1.60.1 or 3.5
    if string_find(label, "^[%d%.]+$") then
        return false, nil
    end
    return true, "https://" .. tok
end

-- Scans an ASCII-safe plain segment (outside existing |H...|h hyperlinks) for URLs.
-- Splits around whitespace and non-ASCII (>= 128) bytes so Korean-adjacent URLs
-- and CJK full-width punctuation are cleanly bounded without corrupting UTF-8 sequences.
local function ScanPlainSegment(seg, wrapLinks, urlCollector)
    if type(seg) ~= "string" or seg == "" then
        return seg, 0
    end
    local out = {}
    local len = #seg
    local pos = 1
    local count = 0

    while pos <= len do
        local b = string_byte(seg, pos)
        if b < 33 or b >= 127 then
            local s = pos
            pos = pos + 1
            while pos <= len do
                local nb = string_byte(seg, pos)
                if nb >= 33 and nb < 127 then
                    break
                end
                pos = pos + 1
            end
            out[#out + 1] = string_sub(seg, s, pos - 1)
        else
            local s = pos
            pos = pos + 1
            while pos <= len do
                local nb = string_byte(seg, pos)
                if nb < 33 or nb >= 127 then
                    break
                end
                pos = pos + 1
            end
            local rawTok = string_sub(seg, s, pos - 1)
            local lead = string_match(rawTok, "^([%(%[%{<'\"`]+)") or ""
            local core = string_sub(rawTok, #lead + 1)
            local trail = string_match(core, TRAILING_ASCII_PUNCT) or ""
            if #trail > 0 then
                core = string_sub(core, 1, #core - #trail)
            end
            local isUrl, fullUrl = LooksLikeUrlToken(core)
            if isUrl and fullUrl then
                count = count + 1
                if urlCollector then
                    urlCollector[#urlCollector + 1] = fullUrl
                end
                if wrapLinks then
                    local safeUrl = string_gsub(fullUrl, "|", "")
                    local safeDisp = string_gsub(core, "|", "")
                    out[#out + 1] = lead .. "|cff38bdf8|Haddon:fsurl:" .. safeUrl .. "|h[" .. safeDisp .. "]|h|r" .. trail
                else
                    out[#out + 1] = rawTok
                end
            else
                out[#out + 1] = rawTok
            end
        end
    end

    return table_concat(out), count
end

-- Splits raw text into existing WoW hyperlinks (|H...|h...|h) vs plain chunks.
local function WalkOutsideHyperlinks(raw, wrapLinks, urlCollector)
    if type(raw) ~= "string" or raw == "" then
        return "", 0
    end
    local parts = {}
    local pos = 1
    local len = #raw
    local total = 0

    while pos <= len do
        local hStart = string_find(raw, "|H", pos, true)
        if not hStart then
            local processed, cnt = ScanPlainSegment(string_sub(raw, pos), wrapLinks, urlCollector)
            parts[#parts + 1] = processed
            total = total + cnt
            break
        end
        if hStart > pos then
            local processed, cnt = ScanPlainSegment(string_sub(raw, pos, hStart - 1), wrapLinks, urlCollector)
            parts[#parts + 1] = processed
            total = total + cnt
        end
        local firstEnd = string_find(raw, "|h", hStart + 2, true)
        if not firstEnd then
            parts[#parts + 1] = string_sub(raw, hStart)
            break
        end
        local secondEnd = string_find(raw, "|h", firstEnd + 2, true)
        if not secondEnd then
            parts[#parts + 1] = string_sub(raw, hStart, firstEnd + 1)
            pos = firstEnd + 2
        else
            parts[#parts + 1] = string_sub(raw, hStart, secondEnd + 1)
            pos = secondEnd + 2
        end
    end

    return table_concat(parts), total
end

-- Wraps detected URLs into Zero-Taint |Haddon:fsurl:...|h links while preserving existing hyperlinks,
-- Korean UTF-8 boundaries, and enforcing WoW's 255-byte chat line limit.
function ChatToolsModel.ScanAndWrapUrls(raw, maxBytes)
    if type(raw) ~= "string" or raw == "" then
        return raw or "", 0
    end
    local cap = (type(maxBytes) == "number" and maxBytes > 0) and math_floor(maxBytes) or MAX_CHAT_LINE_BYTES
    local wrapped, count = WalkOutsideHyperlinks(raw, true, nil)
    if count == 0 then
        return raw, 0
    end
    if #wrapped > cap then
        return raw, 0
    end
    return wrapped, count
end

function ChatToolsModel.ExtractUrls(raw)
    local out = {}
    if type(raw) ~= "string" or raw == "" then
        return out
    end
    WalkOutsideHyperlinks(raw, false, out)
    return out
end

-- Strips "-RealmName" suffix from display text inside |Hplayer:...|h[Name-Realm]|h links without mutating link target.
function ChatToolsModel.StripRealmSuffix(raw)
    if type(raw) ~= "string" or raw == "" then
        return ""
    end
    return (string_gsub(raw, "(|Hplayer[^|]*|h)%[([^%[%]-]+)%-[^%[%]]+%](|h)", "%1[%2]%3"))
end

local CHANNEL_TAG_MAP = {
    { "|Hchannel:GUILD|h.-|h", "|Hchannel:GUILD|h[길]|h" },
    { "|Hchannel:OFFICER|h.-|h", "|Hchannel:OFFICER|h[길관]|h" },
    { "|Hchannel:PARTY_LEADER|h.-|h", "|Hchannel:PARTY_LEADER|h[파장]|h" },
    { "|Hchannel:PARTY|h.-|h", "|Hchannel:PARTY|h[파]|h" },
    { "|Hchannel:RAID_LEADER|h.-|h", "|Hchannel:RAID_LEADER|h[공장]|h" },
    { "|Hchannel:RAID_WARNING|h.-|h", "|Hchannel:RAID_WARNING|h[공경]|h" },
    { "|Hchannel:RAID|h.-|h", "|Hchannel:RAID|h[공]|h" },
    { "|Hchannel:INSTANCE_CHAT_LEADER|h.-|h", "|Hchannel:INSTANCE_CHAT_LEADER|h[인장]|h" },
    { "|Hchannel:INSTANCE_CHAT|h.-|h", "|Hchannel:INSTANCE_CHAT|h[인]|h" },
}

-- Shortens WoW chat channel display labels while preserving clickable |Hchannel:...|h and |Hplayer:...|h links.
function ChatToolsModel.ShortenChannelTags(raw, opts)
    if type(raw) ~= "string" or raw == "" then
        return raw or ""
    end
    local out = raw
    for i = 1, #CHANNEL_TAG_MAP do
        local rule = CHANNEL_TAG_MAP[i]
        out = string_gsub(out, rule[1], rule[2], 1)
    end
    -- Shorten numbered public channels: |Hchannel:channel:2|h[2. 거래 - 스톰윈드]|h -> |Hchannel:channel:2|h[2]|h (or [파찾])
    out = string_gsub(out, "(|Hchannel:channel:([^|]+)|h)%[([^%]]+)%](|h)", function(prefix, idx, label, suffix)
        if string_find(label, "파티찾기", 1, true) or string_find(string_lower(label), "lookingforgroup", 1, true) then
            return prefix .. "[파찾]" .. suffix
        end
        if string_find(label, "거래", 1, true) or string_find(string_lower(label), "trade", 1, true) then
            return prefix .. "[거래]" .. suffix
        end
        return prefix .. "[" .. tostring(idx) .. "]" .. suffix
    end, 1)

    if type(opts) == "table" and opts.stripRealm == true then
        out = ChatToolsModel.StripRealmSuffix(out)
    end
    return out
end

-- Normalizes WoW formatted chat lines into clean plain copy text:
-- preserves {rt1..8}, strips |T/|A/color/hyperlink wrappers, masks |K...|k, resolves |4singular:plural;, unescapes ||.
function ChatToolsModel.NormalizeForCopy(raw)
    if type(raw) ~= "string" or raw == "" then
        return ""
    end
    local s = string_gsub(raw, "[\001-\008\011\012\014-\031]", "")
    -- Temporarily shield escaped double pipes so control-code patterns do not swallow literal pipes
    local PIPE_SENTINEL = "\001FSPIPE\002"
    s = string_gsub(s, "||", PIPE_SENTINEL)
    -- Preserve raid target icons as {rt1}..{rt8}
    s = string_gsub(s, "|T[^|]*[Uu][Ii]%-[Rr][Aa][Ii][Dd][Tt][Aa][Rr][Gg][Ee][Tt][Ii][Nn][Gg][Ii][Cc][Oo][Nn]_(%d)[^|]*|t", "{rt%1}")
    s = string_gsub(s, "|T13700([1-8])[^|]*|t", "{rt%1}")
    -- Strip remaining textures, atlases, protected BattleTag blocks, color escapes, hyperlinks
    s = string_gsub(s, "|T[^|]*|t", "")
    s = string_gsub(s, "|A[^|]*|a", "")
    s = string_gsub(s, "|K[^|]*|k", "[보호된 이름]")
    s = string_gsub(s, "|cn[^:]+:", "")
    s = string_gsub(s, "|c%x%x%x%x%x%x%x%x", "")
    s = string_gsub(s, "|r", "")
    s = string_gsub(s, "|H[^|]*|h", "")
    s = string_gsub(s, "|h", "")
    -- Resolve WoW pluralization grammar: "<N> |4singular:plural;"
    s = string_gsub(s, "(%d+)(%s*)|4([^:;]+):([^;]+);", function(numStr, ws, sing, plur)
        local n = tonumber(numStr) or 0
        return numStr .. ws .. ((n == 1) and sing or plur)
    end)
    s = string_gsub(s, "|4([^:;]+):([^;]+);", "%1")
    -- Restore single literal pipe
    s = string_gsub(s, PIPE_SENTINEL, "|")
    return s
end

function ChatToolsModel.ParseKeywords(rawCsv)
    local out = {}
    if type(rawCsv) ~= "string" or rawCsv == "" then
        return out
    end
    for tok in string_gmatch(rawCsv, "[^,]+") do
        local trimmed = string_gsub(tok, "^%s*(.-)%s*$", "%1")
        if trimmed ~= "" then
            table_insert(out, string_lower(trimmed))
        end
    end
    return out
end

function ChatToolsModel.MatchKeyword(rawMsg, keywords)
    if type(rawMsg) ~= "string" or rawMsg == "" or type(keywords) ~= "table" or #keywords == 0 then
        return nil
    end
    local lower = string_lower(rawMsg)
    for _, kw in ipairs(keywords) do
        if type(kw) == "string" and kw ~= "" and string_find(lower, kw, 1, true) then
            return kw
        end
    end
    return nil
end

-- Appends a sanitized chat record into bounded ring buffer (newest last; oldest evicted when > maxEntries).
function ChatToolsModel.AppendHistory(ring, entry, maxEntries)
    if type(ring) ~= "table" or type(entry) ~= "table" then
        return false
    end
    local cap = (type(maxEntries) == "number" and maxEntries >= 1) and math_floor(maxEntries) or MAX_HISTORY
    local cleanMsg = ChatToolsModel.SanitizeText(entry.text)
    local cleanSender = ChatToolsModel.SanitizeText(entry.sender)
    if cleanMsg == "" then
        return false
    end
    local urls = ChatToolsModel.ExtractUrls(entry.text)
    table_insert(ring, {
        timestamp = (type(entry.timestamp) == "number") and math_floor(entry.timestamp) or 0,
        channel = tostring(entry.channel or "SAY"),
        sender = cleanSender,
        text = cleanMsg,
        urls = urls,
        matchedKeyword = entry.matchedKeyword,
    })
    while #ring > cap do
        table_remove(ring, 1)
    end
    return true
end
