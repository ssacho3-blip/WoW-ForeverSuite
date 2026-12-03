# ForeverSuite v6.8 — ChatSuite Concrete Implementation Plan & Architecture Contract

> **Contract ID**: `chatsuite-v68`
> **Tech Lead Sign-Off**: Claude Opus 5.5 (`APPROVED_WITH_CONSTRAINTS`, 2026-12-03)
> **Implementer**: Gemini 4 Neon High (`google`) · **Independent Reviewer**: Cross-Family (`cloud_open`/`openai`) · **Unanchored Auditor**: Grok 4.7 (`xai`)
> **Base**: `ForeverSuite v6.7.1` (`132 Lua`, `25 Rust tests`, `43 Lua VM suites`)

---

## 1. Architecture Contract & 7 Mandatory Constraints (Opus 5.5 Sign-Off)

1. **Zero Writes on Blizzard Frames (`AC-3`)**:
   - `Blizzard/ChatFrameAdapter.lua` uses `HookScript` and `hooksecurefunc` ONLY; zero `SetScript`, zero field writes onto Blizzard frames, zero `SetBackdropBorderColor` on Blizzard EditBox.
   - Channel-colored EditBox border is rendered via a **self-owned sibling overlay frame** anchored to `ChatFrame1EditBox`.
   - Tab `Shift+Click` copy fires only when `IsShiftKeyDown()` and the tab is not being dragged.
2. **Combat-Safe ESC Closing (`AC-6`)**:
   - `ChatDrawer` and `ChatCopyModal` handle `ESCAPE` via own frame `OnKeyDown` (no writes to global `UISpecialFrames` needed for Drawer, or strictly OOC); `PLAYER_REGEN_DISABLED` hides `ChatDrawer` immediately (`COMBAT` = 0 drawer, 0 toast).
   - Post-combat coalesced summary toast emits at most 1 toast per conversation.
3. **Pure Domain Time Injection & `C_Secrets` Fail-Closed (`AC-1`)**:
   - All `Domain/` functions receive `now` as an integer parameter (zero `_G`, zero `time()`, zero `GetTime()`).
   - Message filters check `SafeAPI.IsSecret(msg)` / `SafeAPI.IsSecret(sender)` on line 1. Secret messages pass through untouched (0 string ops) while non-secret `arg11(lineID)` is enqueued in the deferred recovery queue (0 fabricated text).
4. **Korean UTF-8 & 255-Byte Safety (`AC-2`)**:
   - Token URL scanner handles Korean-adjacent URLs (e.g., `사이트www.x.com`, `주소https://a.com`), strips full-width CJK punctuation (`。`, `）`, `，`, `、`, `」`, `』`), skips `|H...|h` hyperlinks, rejects version numbers (`1.60.1`, `3.5`), survives invalid UTF-8 bytes without error, and aborts wrapping if result would exceed safe 255-byte chat line limit.
   - Copy normalizer preserves `{rt1}`..`{rt8}`, strips `|T`/`|A`, masks `|K...|k`, unescapes `||`, and normalizes `|4singular:plural;`.
5. **Strict SV Bounds (`AC-7`)**:
   - `ChatArchiveModel`: max **12 channels**, **300 lines/channel**, **50 whisper threads (LRU)**, **200 messages/thread**, **14-day TTL**, **160 KB total byte budget**, **10% `TRIM_SLACK` single-pass compaction**.
   - Strips color codes before saving; stores integer timestamps; NEVER stores secret or censored text.
6. **Honest Delivery State Machine (`AC-9`) & Soft Quarantine (`AC-8`)**:
   - `PENDING` → `DELIVERED` ONLY on verified `CHAT_MSG_WHISPER_INFORM` echo.
   - `PENDING` → `FAILED` on `ERR_CHAT_PLAYER_NOT_FOUND_S` pattern match OR timeout (never fabricates `DELIVERED`).
   - Quarantine deletes 0 messages, restores in 1 click (inside Drawer + optional `[복원]` print with re-entry guard).
   - Filter memoization caches by `lineId` (or fallback `(event, sender, hash, tick)` when `lineId == 0`) so 7 chat frames increment spam counters only once (`AC-5`).
7. **Deterministic Coexistence (`AC-4`) & Director Matrix (`AC-10`)**:
   - Yield decisions lock at `PLAYER_LOGIN` via `Coexistence.lua` (`WhatTheWhisper`, `Chattynator`, `Prat-3.0`, `BasicChatMods`, `ls_Glass`).
   - `Chattynator` present → `ChatFrameAdapter` installs 0 hooks and 0 filters; `Prat-3.0` present → 0 text filters.
   - `DirectorModel.ALPHA_MATRIX` defines `chatQuickBar` and `chatBackdrop` explicitly in all 6 states.

---

## 2. File-by-File Implementation Plan (Wave 1 → Wave 3)

### Wave 1 — Pure Domain Models, Safe API, Zero-Taint Adapter & Copy Modal
- `tools/fsx/src/manifest.rs`: Add verified 1.60.1 APIs (`C_ChatInfo.IsValidChatLine`, `C_ChatInfo.GetChatLineText`, `C_ChatInfo.GetChatLineSenderName`, `C_ChatInfo.GetChatLineSenderGUID`, `C_ChatInfo.IsChatLineCensored`, `C_BattleNet.GetGameAccountInfoByGUID`, `C_FriendList.IsFriend`, `C_PartyInfo.IsGUIDInGroup`, `C_EventUtils.IsEventValid`).
- `v2/ForeverSuite/Domain/ChatToolsModel.lua` *(extend)*: UTF-8 safe `ScanAndWrapUrls`, `ShortenChannelTags`, `StripRealmSuffix`, `NormalizeForCopy`, `ExtractUrls` upgrade.
- `v2/ForeverSuite/Domain/ChatFilterModel.lua` *(new)*: `NewState`, `ParseFilterWords`, `EvaluateMessage` (6-way known-contact whitelist, `lineId`/fallback memoization, 20-line sliding duplicate throttle, Soft Quarantine entry creation, 1-click `RestoreQuarantined` with re-entry guard).
- `v2/ForeverSuite/Domain/ChatArchiveModel.lua` *(new)*: `NewArchive`, `AppendChannelLog`, `SearchChannelLogs`, `AppendWhisper`, `RegisterPendingWhisper`, `ResolveWhisperEcho`, `FailWhisperByError`, `SweepPendingTimeouts`, `HoldDeferredLine`, `TryReleaseDeferred`, `PruneArchive` (12ch / 300 lines / 50 LRU threads / 200 msgs / 14d TTL / 160KB cap / 10% slack single-pass compaction).
- `v2/ForeverSuite/Domain/Coexistence.lua` *(extend)*: Refine `what_the_whisper` + add `chattynator`, `prat_3_0`, `basic_chat_mods`, `ls_glass`.
- `v2/ForeverSuite/Domain/DirectorModel.lua` *(extend)*: Add `chatQuickBar` and `chatBackdrop` across all 6 states.
- `v2/ForeverSuite/Api/Adapters/Social.lua` *(extend)*: `IsEventValidSafe`, `AddChatEventFilterSafe`, `RegisterAddonHyperlinkSafe`, `GetChatLineByIDSafe`, `IsValidChatLineSafe`, `IsChatLineCensoredSafe`, `IsFriendlyGuidSafe`, `SetEditBoxAltArrowsSafe`, `GetChatTypeColorSafe`.
- `v2/ForeverSuite/Blizzard/ChatFrameAdapter.lua` *(new)*: Zero-Taint `HookScript`-only wheel scroll, Shift+Tab copy (drag-safe), 0.5s debounced sibling backdrop sync, EditBox sibling channel-color border overlay, `FCF_OpenTemporaryWindow` hook, `GetChatFrameLinesSafe`.
- `v2/ForeverSuite/Features/ChatCopyModal.lua` *(new)*: Independent non-`StaticPopup` L3 copy modal (URL pre-select & full-log dump + hidden `FontString` normalization).

### Wave 2 — Non-Invasive Whisper Drawer, Coalesced Toast & Deferred Recovery
- `v2/ForeverSuite/Features/ChatDrawer.lua` *(new)*: L3_OVERLAY 3-tab on-demand drawer (`/fs chat`, `OnKeyDown` ESC, auto-hide on `COMBAT`): Whispers (threads + delivery status + reply draft), Archive (channel/keyword search + range copy), Quarantine (1-click restore + re-entry guarded re-print).
- `v2/ForeverSuite/Features/ChatToolsModule.lua` *(extend)*: Compact quick bar + KS X 1001 safe mini badges (`[귓 N]`, `[로그]`, `[격리 N]`), 1-conversation-1-toast coalescing (suppressed in `COMBAT`, flushed on combat leave), `ChatFilterModel` + `ChatArchiveModel` + `lineID` deferred recovery + SV persistence via `ProfileStore`.

### Wave 3 — Wiring, Settings, Slash Commands, CommandPalette & Full Verification
- `v2/ForeverSuite/Features/Boot/Schemas.lua`: Add consumer-backed `social` settings (`chatEnhanceFrame`, `chatShortenChannels`, `chatLinkUrls`, `chatSpamQuarantine`, `chatCombatSuppressToast`, `chatPersistLogs`).
- `v2/ForeverSuite/Features/Bootstrap.lua`, `Features/Boot/Events.lua`, `Features/Boot/Slash.lua` (`/fs chat`), `Features/CommandPalette.lua`, `ForeverSuite.toc`.
- `v2/tests/44_v68_chatsuite.lua` *(new)*: Exhaustive DDT/BDD test suite covering AC-1 through AC-10.
- Verification: `cargo test` (Rust), `fsx check` (all 3 core addons, 0 violations), `fsx test v2` (44/44 suites, `skipped == 0`), Cross-Family Review, Unanchored Grok 4.7 Release Audit.
