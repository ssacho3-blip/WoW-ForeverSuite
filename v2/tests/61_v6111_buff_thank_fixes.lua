-- Test 61: ForeverSuite v6.11.1 Auto-Thank Buff Fixes
-- Covers all 5 root causes:
--   1. Login automatically primes aurasPrimed so the VERY FIRST buff received triggers thank-you immediately
--   2. Open-world passerby buff (sourceUnit=nil, isFromPlayerOrPlayerPet=false, known class buff) triggers /thank solo & PARTY chat in party
--   3. Food / self-buff / nil isFromPlayerOrPlayerPet with sourceUnit=nil strictly fail closed (0 false thanks)
--   4. Unrelated aura with Secret sourceUnit at slot 1 does NOT abort detecting a valid buff at slot 2
--   5. Re-buffing an existing buff (expirationTime jumps >= 30s after cooldown) triggers thank-you, and party1 token routes to PARTY even before knownMembers sync
local ns = _G.ForeverSuite
__FS_FIRE_EVENT("PLAYER_LOGIN")

local function assertEq(actual, expected, msg)
    assert(actual == expected, (msg or "assertEq failed") .. " (got=" .. tostring(actual) .. ", expected=" .. tostring(expected) .. ")")
end

do
    local ag = ns.Features.AutoGreetingModule
    local origNow = _G.__FS_MOCK.now
    local origInGroup = _G.__FS_MOCK.inGroup
    local origInRaid = _G.__FS_MOCK.inRaid
    local origUnitNames = _G.__FS_MOCK.unitNames
    local origAuraList = _G.__FS_MOCK.auraList
    local origSentChats = _G.__FS_MOCK.sentChats
    local origSentEmotes = _G.__FS_MOCK.sentEmotes

    -- (1) Login must have already primed aurasPrimed!
    assertEq(ag.state.aurasPrimed, true, "PLAYER_LOGIN must prime aurasPrimed so first received buff is NOT swallowed")

    ns.Api.ProfileStore:Set("social", "autoThankBuff", true)
    ag.state.cooldowns = {}
    ag.state.seenAuras = {}
    ag.state.seenAuraExp = {}
    ag.state.knownMembers = {} -- Deliberately empty to verify party1 token routing!
    _G.__FS_MOCK.now = 10000
    _G.__FS_MOCK.inGroup = true
    _G.__FS_MOCK.inRaid = false
    _G.__FS_MOCK.unitNames = { player = "영웅", party1 = "빛사제" }
    _G.__FS_MOCK.sentChats = {}
    _G.__FS_MOCK.sentEmotes = {}

    -- (2) First buff after login from party1 (even with empty knownMembers) routes immediately to PARTY
    _G.__FS_MOCK.auraList = {
        { spellId = 21562, name = "신의 권능: 인내", sourceUnit = "party1", duration = 1800, expirationTime = 11800, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 1, "First buff after login must immediately send PARTY thank")
    assertEq(_G.__FS_MOCK.sentChats[1].channel, "PARTY", "party1 sourceUnit routes strictly to PARTY even before knownMembers sync")
    assert(string.find(_G.__FS_MOCK.sentChats[1].msg, "빛사제", 1, true) ~= nil, "Includes caster name")

    -- (3) Re-buff refresh (+600s expirationTime after 60s cooldown) triggers thank-you again!
    _G.__FS_MOCK.now = 10100
    _G.__FS_MOCK.auraList = {
        { spellId = 21562, name = "신의 권능: 인내", sourceUnit = "party1", duration = 1800, expirationTime = 12400, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 2, "Refreshed Fortitude (expirationTime +600s after cooldown) triggers thank-you")

    -- (4) Unrelated aura with Secret sourceUnit at slot 1 must NOT block readable buff at slot 2
    _G.__FS_MOCK.now = 10200
    _G.__FS_MOCK.unitNames = { player = "영웅", party1 = "빛사제", party2 = "냉법사" }
    _G.__FS_MOCK.auraList = {
        { spellId = 77777, name = "무관한 장신구", sourceUnit = FS_MakeSecret("src", "string"), duration = 0, expirationTime = 0 },
        { spellId = 21562, name = "신의 권능: 인내", sourceUnit = "party1", duration = 1800, expirationTime = 12400, isFromPlayerOrPlayerPet = false },
        { spellId = 1459, name = "신비한 지능", sourceUnit = "party2", duration = 1800, expirationTime = 12000, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 3, "Secret sourceUnit on unrelated slot 1 must NOT block detecting slot 3 Intellect")
    assert(string.find(_G.__FS_MOCK.sentChats[3].msg, "냉법사", 1, true) ~= nil, "Thanked Mage for Intellect")

    -- (5) Open-world passerby buff (solo, sourceUnit=nil, isFromPlayerOrPlayerPet=false, Mark of the Wild) triggers /thank emote
    _G.__FS_MOCK.inGroup = false
    _G.__FS_MOCK.now = 10300
    _G.__FS_MOCK.auraList = {
        { spellId = 1126, name = "야생의 징표", sourceUnit = nil, duration = 1800, expirationTime = 12100, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentEmotes, 1, "Open-world passerby Mark of the Wild (sourceUnit=nil) triggers /thank emote")
    assertEq(_G.__FS_MOCK.sentEmotes[1].token, "THANK", "Emote token is THANK")

    -- (6) Anonymous Food, self-buff, nil origin, AND world/NPC substring lookalikes ("Blessing of Blackfathom", "가시 갑옷") must NOT trigger thank
    _G.__FS_MOCK.now = 10400
    _G.__FS_MOCK.auraList = {
        { spellId = 19705, name = "포만감", sourceUnit = nil, duration = 900, expirationTime = 11300, isFromPlayerOrPlayerPet = false },
        { spellId = 1243, name = "신의 권능: 인내", sourceUnit = nil, duration = 1800, expirationTime = 12200, isFromPlayerOrPlayerPet = true },
        { spellId = 19740, name = "힘의 축복", sourceUnit = nil, duration = 300, expirationTime = 10700, isFromPlayerOrPlayerPet = nil },
        { spellId = 88801, name = "Blessing of Blackfathom", sourceUnit = nil, duration = 3600, expirationTime = 14000, isFromPlayerOrPlayerPet = false },
        { spellId = 88802, name = "가시 갑옷", sourceUnit = nil, duration = 600, expirationTime = 11000, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentEmotes, 1, "Food, self-buff, ambiguous nil-origin, and NPC/world substring buffs must send 0 extra emotes")
    assertEq(#_G.__FS_MOCK.sentChats, 3, "Food, self-buff, ambiguous nil-origin, and NPC/world substring buffs must send 0 extra chats")

    -- (7) Anonymous party buff (inGroup=true, sourceUnit=nil, isFromPlayerOrPlayerPet=false) sends PARTY thank without empty name
    _G.__FS_MOCK.inGroup = true
    _G.__FS_MOCK.now = 10500
    _G.__FS_MOCK.auraList = {
        { spellId = 19742, name = "지혜의 축복", sourceUnit = nil, duration = 300, expirationTime = 10800, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 4, "Masked-source party buff sends clean PARTY thank")
    assertEq(_G.__FS_MOCK.sentChats[4].channel, "PARTY", "Sent to PARTY channel")
    assertEq(_G.__FS_MOCK.sentChats[4].msg, "지혜의 축복 감사합니다!", "Clean message without empty caster name")

    -- (8) Fail-Closed on nil IsInRaidState & 3s PEW grace window absorbs relog buffs silently
    local origRaidState = ns.Api.GameAdapters.IsInRaidState
    ns.Api.GameAdapters.IsInRaidState = function() return nil end
    _G.__FS_MOCK.now = 10600
    local okNilRaid, nilRaidReason = ag:OnAnonymousExternalBuffReceived("신의 권능: 인내")
    assertEq(okNilRaid, false, "nil IsInRaidState must fail closed")
    assertEq(nilRaidReason, "RAID_SUPPRESSED", "Returns RAID_SUPPRESSED on unknown raid state")
    ns.Api.GameAdapters.IsInRaidState = origRaidState

    _G.__FS_MOCK.now = 10700
    __FS_FIRE_EVENT("PLAYER_ENTERING_WORLD")
    _G.__FS_MOCK.now = 10701 -- 1s after PEW -> inside 3s relog grace window!
    _G.__FS_MOCK.auraList = {
        { spellId = 20217, name = "왕의 축복", sourceUnit = "party1", duration = 300, expirationTime = 11001, isFromPlayerOrPlayerPet = false },
    }
    __FS_FIRE_EVENT("UNIT_AURA", "player")
    assertEq(#_G.__FS_MOCK.sentChats, 4, "Persisted buff landing within 3s after PEW must be silently absorbed")

    -- Restore globals
    _G.__FS_MOCK.now = origNow
    _G.__FS_MOCK.inGroup = origInGroup
    _G.__FS_MOCK.inRaid = origInRaid
    _G.__FS_MOCK.unitNames = origUnitNames
    _G.__FS_MOCK.auraList = origAuraList
    _G.__FS_MOCK.sentChats = origSentChats
    _G.__FS_MOCK.sentEmotes = origSentEmotes
end

print("PASS: 61_v6111_buff_thank_fixes (login prime, passerby sourceUnit=nil, secret sourceUnit isolation, re-buff refresh & party routing verified)")
