# ForeverSuite v6.8 — 대표 채팅 애드온 6종 실코드 REA(역공학 분석) & 통합 재설계 청사진

> **작성일**: 2026-12-03
> **대상 클라이언트**: `World of Warcraft: Forever` (`_forever_`, 빌드 `1.60.1`, TOC `16001, 120105` — 12.0 Midnight 엔진 + Classic 9직업)
> **조사 방법 (1차 실코드 REA)**:
> - **로컬 실설치**: `WhatTheWhisper` (`/Applications/World of Warcraft/_forever_/Interface/AddOns/WhatTheWhisper`, 90 Lua · 5 Art) + `ForeverSuite v6.7.1` 현행 코드
> - **GitHub 최신 실소스 직접 해부**: `Chattynator` (`hippuli/Chattynator` v226, TOC `16001` 공식 지원) · `BasicChatMods` (`funkydude/BasicChatMods`, 2026-10-22) · `LS: Glass` (`ls-/ls_Glass`, 2026-11-25) · `Prat 3.0` (`sylvanaar/prat-3-0`, 2026-06-26) · `BadBoy` & `BadBoy_CCleaner` (`funkydude/BadBoy`, 2026-10-22) + `Elephant` 아카이브 패턴
> **목표**: 게임 몰입을 해치는 "카톡형 대형 메신저 팝업(`WhatTheWhisper` 1040×640)"을 제거하고, 대표 애드온 6종이 **서로 갖지 못한 S급 기능만 추출·재설계**하여 `ForeverSuite`의 **7-Layer · Zero-Taint · `C_Secrets` · 유휴 `0.00ms` · `Director` 6-State** 불변식 안에 네이티브 통합한다.

---

## 1. 6대 대표 채팅 애드온 실코드 정량·아키텍처 비교 매트릭스

| 항목 | `WhatTheWhisper` | `Chattynator` (v226) | `BasicChatMods` (BCM) | `LS: Glass` | `Prat 3.0` | `BadBoy` (+CCleaner) | **`ForeverSuite v6.7.1` (현행)** |
|---|---|---|---|---|---|---|---|
| **대상 범위** | 귓속말·BNet 전용 | 전체 채팅창 교체 | 기본 채팅창 경량 보강 | 기본 채팅창 출력 교체 | 전체 채팅 텍스트 파이프라인 | 스팸·도배 방역 필터 | 빠른 채널 바·키워드 알림·수집기 |
| **TOC / 1.60.1 대응** | **1.60.1 네이티브** (`Forever.lua`) | **16001·120100 공식** | **12.0 대응** (`issecretvalue`) | `110207` (12.0 미이식) | 12.0 부분 유지보수 | **12.0 대응** (`issecretvalue`) | **16001, 120105 네이티브** |
| **Blizzard `ChatFrame` 개입 방식** | 미개입 (이벤트 구독 독립 창) | **전면 교체** (`SetParent(hidden)` + `UnregisterAllEvents` + `SetScript` 덮어쓰기) | **비파괴 최소 훅** (`hooksecurefunc(historyBuffer, "PushFront")` + `HookScript`) | **출력만 교체** (`FontStringContainer:Hide()` + 커스텀 `MessageLinePool`) | **침습 훅** (`AddMessage` 훅 + `SplitMessage` 28필드 분해) | **공식 필터** (`ChatFrameUtil.AddMessageEventFilter`) | 미개입 (`EventBus` 읽기 전용 + `FCF_SetChatWindowFontSize`) |
| **렌더링 프리미티브** | `Round.tga` 7-tex + 커스텀 버블 | `CreateFontStringPool` + `CreateTexturePool` (2px 구분바) | 기본 `ScrollingMessageFrame` 100% 유지 | `CreateUnsecuredObjectPool` + `GradientBackground` + `outCubic` smoother | 기본 `ScrollingMessageFrame` + Ace3 | 무UI (신고 버튼만) | `UI/Draw` 7-tex + `UI/Motion` + `Director` 6-State |
| **`C_Secrets` (1.60.1) 대응** | **최상** (`arg11 lineID` 지연 복구 큐) | 상 (`UncensorChatLine` 훅) | 중상 (`issecretvalue` 가드) | 미확인 (11.2.7) | 취약 (문자열 직접 가공 충돌 위험) | 상 (`issecretvalue` 가드) | 중 (`SafeAPI.IsSecret` 즉시 드롭, 복구 없음) |
| **Zero-Taint (`fsx check` 호환성)** | 높음 (비보호 프레임 전용) | **위험** (전역 `FCF_OpenTemporaryWindow`/`ChatFrameUtil` 덮어쓰기, `GeneralDockManager:SetScript`) | **최상** (`HookScript` + `hooksecurefunc`, 비-StaticPopup 복사창) | 중 (`FontStringContainer:Hide`, `ChatFrameUtil` 훅) | 낮음 (전역/믹스인 침습 + AceHook) | 중상 (단, `SetCVar("chatBubbles",0)` 위험) | **최상** (`fsx check` AST 강제) |
| **유휴 CPU (`0.00ms` 여부)** | **0.00ms** (트윈 0건 시 `driver:Hide()`) | **주의** (`UpdateAlphas` `alpha==1` 대기 중 `OnUpdate` 상시 유지) | **0.00ms** (완전 이벤트 구동) | **0.00ms** (`not next(activeFrames)` 시 `OnUpdate=nil`) | 중간 (고빈도 정규식·HighCPU 모듈) | **0.00ms** (`lineId` 중복 캐시) | **0.00ms** (불변식) |
| **영구 로그 저장** | 캐릭터별 `WhatTheWhisperHistoryDB` (10% slack 일괄 트림) | `CHATTYNATOR_MESSAGE_LOG` (`C_EncodingUtil.SerializeJSON` 청크) | 없음 (세션 메모리) | 없음 | `History` 모듈 (명령어/제한적) | 선택(`BadBoy_History`) | 없음 (메모리 100건 링버퍼) |

---

## 2. 애드온별 실코드 심층 해부 (채택할 DNA vs 폐기할 안티패턴)

### ① `WhatTheWhisper` *(로컬 실설치 1차 직접 REA)*
> **핵심 정체성**: "WoW 안에서 동작하는 iPad Apple Messages" (`DESIGN.md` — 기본 `1040×640` 2열 창, 사이드바 `320px`, 버블/팝아웃/토스트).

* **✅ 채택할 S급 코드 패턴 (5종)**:
  1. **`C_Secrets` `lineID` 지연 복구 (`Modules/Deferred.lua:1-69`)**:
     - 제한 구역(전장/투기장/인스턴스 채팅 락다운)에서 `CHAT_MSG_*`의 `arg1(text)`, `arg2(sender)`, `arg12(guid)`는 Secret Value로 마스킹되지만, **`arg11(chatLineID)`는 절대 Secret이 아님**.
     - Secret 인자는 즉시 버리고(절대 저장·테스트 금지) `lineID` + 도착 시각만 상한 큐(`MAX_HELD=200`)에 보관 → 락다운 해제 시 `lineID`로 원본 텍스트를 회수해 실제 발송 시각 그대로 복원. 대기 중 가짜 텍스트를 절대 만들지 않음(**Zero Fabricated Status 완벽 부합**).
  2. **실측 전송 상태 머신 & `BattleTag` 영구 키 (`Modules/ChatEvents.lua:31-140`)**:
     - 송신 시 `PENDING` → 서버 에코(`CHAT_MSG_WHISPER_INFORM`) 수신 시 `DELIVERED(OK)` → `ERR_CHAT_PLAYER_NOT_FOUND_S` 수신 시 `FAILED` → 12초 무응답 시 `SENT`로 보수적 전이.
     - Battle.net `accountID`는 세션 한정이고 오프라인 시 해석 실패하므로 `bnKeyCache`로 **`BattleTag`를 영구 스레드 키**로 고정.
  3. **Known-Contact 화이트리스트 + Soft Quarantine 스팸 방역 (`Modules/SpamFilter.lua:1-85`)**:
     - 친구·길드원·배틀넷·내가 먼저 답장한 상대·`"스팸 아님"` 지정자는 **절대 필터링하지 않음**.
     - 모르는 사람 + 필터어 매칭 시 영구 삭제하지 않고 `filtered = true` 격리(무음·무토스트·미읽음 0·기본 채팅 숨김) → 1클릭 복구 가능.
  4. **UTF-8 안전 토큰 URL 파서 (`Modules/URLs.lua:19-70`)**:
     - 거대 단일 정규식 대신 공백 기반 토큰 스캔 → 기존 `|H...|h` 하이퍼링크 내부 침범 불가, 한글 UTF-8 바이트 시퀀스 훼손 없음, `3.5`·`1.60.1` 같은 소수점/버전 숫자 오탐 거부, 보수적 TLD 화이트리스트로 스킴 없는 `discord.gg/xxx`까지 안전 감지.
  5. **1대화 1토스트 병합 + 호버 일시정지 + Amortized 히스토리 트림 (`UI/Toast.lua:1-96`, `Modules/History.lua:110-120`)**:
     - 동일 발신자의 연속 메시지는 새 토스트를 쌓지 않고 기존 토스트를 갱신+타이머 리셋(화면 도배 방지), 마우스 오버 시 진행바 일시정지, 우클릭 즉시 닫기.
     - 히스토리 2,000건 배열에서 매 메시지마다 `table.remove(t, 1)` 하면 $O(N^2)$ → `TRIM_SLACK = 0.10` 초과 시 한 번에 선형 압축.
* **❌ 폐기할 약점 / 안티패턴**:
  * **과대한 메신저 팝업 UX (`1040×640` + 팝아웃 창)**: 게임 플레이 중 시야와 키 포커스를 끊는 근본 원인.
  * **일반·파티·공대·길드·거래 채팅 부재**: 귓속말 외 채널을 전혀 개선하지 못함.
  * **Ace3 풀스택 의존**: `ForeverSuite`의 무의존(Zero-Lib) 순수 Lua 구조에 부적합.

---

### ② `Chattynator` (`hippuli/Chattynator` v226 — TOC `16001` 공식)
> **핵심 정체성**: `plusmouse`의 차세대 모던 채팅창 전면 교체 애드온 (`36 Lua`, 12.0/16001 네이티브).

* **✅ 채택할 S급 코드 패턴 (5종)**:
  1. **Zero-Taint 네이티브 커스텀 하이퍼링크 (`Modifiers/URLs.lua:13, 36-41`)**:
     ```lua
     local substitution = "|cff149bfd|Haddon:fsurllink:%1|h[%1]|h|r"
     EventRegistry:RegisterCallback("SetItemRef", function(_, link) ... end)
     ```
     - 구형 `hooksecurefunc("SetItemRef")`나 `|Hgarrmission:` 편법 없이 **1.60.1/12.0 공식 `|Haddon:|h` + `EventRegistry`**로 클릭 복사 모달 연결.
  2. **하이퍼링크 보존형 채널 축약 (`Modifiers/ShortenChannels.lua:16-100`)**:
     - `(|Hchannel:GUILD|h).-(|h)` 캡처로 **클릭 가능한 채널·플레이어 링크를 깨뜨리지 않고** 표시 라벨만 축약(`[길드]`→`[길]`, `[2. 거래]`→`[2]`).
  3. **한글/CJK 친화 텍스트 렌더링 & 2px 타임스탬프 구분바 (`Display/ScrollingMessages.lua:206-247`)**:
     - `SetNonSpaceWrap(true)`(띄어쓰기 없는 긴 한글/URL 줄바꿈), `SetIndentedWordWrap(not showBar)`, `SetHyperlinkPropagateToParent(true)`, 타임스탬프와 본문 사이 2px 세로 페이드 바.
  4. **JSON 청크 영구 로그 & 1청크/프레임 지연 마이그레이션 (`Core/Messages.lua:33-85`)**:
     - `C_EncodingUtil.SerializeJSON` / `DeserializeJSON`으로 과거 로그를 압축 청크 저장해 SavedVariables 로딩 지연 최소화.
  5. **1.60.1/12.0 실전 지뢰 회피 패턴 (`Core/Messages.lua:143, 152, 166, 197`)**:
     - `C_EventUtils.IsEventValid(e)` 사전 검증 후 등록.
     - `SETTINGS_LOADED`(Taint 유발), `UPDATE_CHAT_COLOR_NAME_BY_CLASS`(에러 유발) 회피.
     - `hooksecurefunc(C_ChatInfo, "UncensorChatLine", ...)`로 신고/해제 라인 동기화.
* **❌ 폐기할 약점 / 안티패턴 (`ForeverSuite fsx check` 정면 충돌)**:
  * **침습적 블리자드 프레임 파괴 (`Core/Overrides.lua:42-155`)**: 전역 `FCF_OpenTemporaryWindow` 및 `ChatFrameUtil.ChatPageUp/Down/ScrollToBottom` 직접 덮어쓰기, `GeneralDockManager:SetScript("OnSizeChanged", nil)`, `ChatFrame1:SetParent(hiddenFrame)`, `ChatFrame1Tab.IsVisible = ...` 필드 쓰기 → **`ForeverSuite` Zero-Taint 규칙 전면 위반**.
  * **유휴 CPU 누수 (`Display/ScrollingMessages.lua:177-187`)**: `fadeEnabled`가 켜져 있고 표시된 줄의 `alpha == 1`이면 페이드 대기 중에도 `any = true`로 남아 `OnUpdate`가 계속 틱함.
  * **부가 기능 공백**: 스팸 방역, 키워드 알림, 귓속말 스레드/전송 확인, `lineID` 지연 복구 없음.

---

### ③ `BasicChatMods` (`funkydude/BasicChatMods`, 2026-10-22)
> **핵심 정체성**: 기본 `ScrollingMessageFrame`을 부수지 않고 최소 훅으로 실용 기능만 얹는 Zero-Overhaul 교과서 (`23 Lua`).

* **✅ 채택할 S급 코드 패턴 (5종)**:
  1. **비파괴 `historyBuffer:PushFront` 훅 + `FCF_OpenTemporaryWindow` 추종 (`BasicCore.lua:70-83, 144, 154`)**:
     - `AddMessage` 덮어쓰기 대신 `hooksecurefunc(cF.historyBuffer, "PushFront", EditMessage)` + `issecretvalue(text)` 가드로 안전하게 텍스트 후가공. 임시 귓속말 창도 `hooksecurefunc("FCF_OpenTemporaryWindow", ...)`로 자동 포섭.
  2. **Zero-Taint 탭 복사 + 레이드 징표 보존 (`chatcopy.lua:16-43, 86-90`)**:
     - `tab:HookScript("OnClick", copyFunc)` — **Shift+탭 클릭**으로 해당 채팅창 전체 로그를 즉시 복사창에 덤프.
     - 복사 시 `|T13700([1-8])...|t` → `{rt1}`..`{rt8}` 변환, 나머지 `|T`/`|A` 제거, 보호 BattleTag `|K...|k` 치환.
  3. **히든 `FontString` 파이프 정규화 + 비-`StaticPopup` 복사 모달 (`BasicCore.lua:59-64`)**:
     - `StaticPopup`을 쓰면 타 애드온/블리자드 팝업 Taint가 전파됨 → 독립 `EditBox` 모달 사용 + 숨김 `FontString:SetText()` → `GetText()` 경유로 `|4시간:시간;` 같은 WoW 복수형 이스케이프를 깨끗한 평문으로 변환.
  4. **초경량 20줄 휠 스크롤 가속 (`scrolldown.lua:6-27`)**:
     - `cF:HookScript("OnMouseWheel", ...)`로 `Shift+휠` 최상단/최하단, `Ctrl+휠` 페이지 업/다운 구현.
  5. **화면 끝 클램프 해제 & 화살표 편집 (`BasicCore.lua:127, 195`, `urlcopy.lua:111`)**:
     - `SetClampRectInsets(0,0,0,0)` + `SetAltArrowKeyMode(false)` + `ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter or ChatFrame_AddMessageEventFilter` 양버전 호환.
* **❌ 폐기할 약점 / 안티패턴**:
  * **구식 URL 파서 (`urlcopy.lua:20-108`)**: 14개의 거대 `gsub`를 메시지마다 순차 실행하며 `"I wish.For"` 같은 평문 오탐이 발생하고, 레거시 `|Hgarrmission:BCMuc:|h` 해킹 링크를 사용 → **`WhatTheWhisper` 토큰 파서 + `Chattynator` `|Haddon:` 링크로 교체**가 압도적 우위.
  * **UI/연출/로그/스팸/귓속말 전무**: 시각적 세련미, 영구 로그 검색, 스팸 격리, 귓속말 관리가 없음.

---

### ④ `LS: Glass` (`ls-/ls_Glass`, 2026-11-25)
> **핵심 정체성**: "유리처럼 부드러운" 개별 메시지 라인 페이드·슬라이드 렌더러.

* **✅ 채택할 S급 코드 패턴 (3종)**:
  1. **공유 단일 `outCubic` 스크롤 스무더 & `0.00ms` 자동 탈착 (`slidingmessageframe.lua:47-98`)**:
     - 단일 프레임 `smoother`가 활성 프레임만 `0.15s outCubic` 보간 후 `not next(activeFrames)` 즉시 `SetScript("OnUpdate", nil)`.
  2. **리사이즈 디바운싱 (`slidingmessageframe.lua:148-153`)**:
     - `OnSizeChanged`는 드래그 중 수십 회 발화하므로 `C_Timer.NewTimer(0.5)` 디바운스로 레이아웃 재계산 1회 압축.
  3. **WoW 엔진 폰트 알파벳 전환 `SetSpacing` 누적 버그 회피 (`messageline.lua:16-19`)**:
     - 영문↔한글 알파벳이 바뀔 때 `FontString` 줄간격이 비정상 증가하는 클라이언트 버그를 `SetSpacing(target)` 재지정으로 방지.
* **❌ 폐기할 약점 / 안티패턴**:
  * **실제 버그 확인 (`slidingmessageframe.lua:105-117`)**: `ChatFrameUtil, "ChatPageUp"`을 두 번 훅(두 번째는 `ChatPageDown` 오타)해 `PageUp` 시 위로 갔다가 즉시 내려가는 버그 존재.
  * **블리자드 `FontStringContainer:Hide()` 침습 + `110207` TOC**: 12.0/1.60.1 네이티브 미검증 + 대량 채팅 시 개별 라인 위젯 레이아웃 부하.

---

### ⑤ `Prat 3.0` (`sylvanaar/prat-3-0`, 2026-06-26)
> **핵심 정체성**: 20년 역사의 모듈형 채팅 프레임워크 (`45+` 모듈, `SplitMessage` 28필드 파서).

* **✅ 채택할 S급 코드 패턴 (3종)**:
  1. **입력창(`EditBox`) 채널 색상 테두리 동기화 (`modules/Editbox.lua:36-38`, `Chattynator/Overrides.lua:186-210`)**:
     - 현재 입력 중인 채널(파티 파랑, 길드 초록, 귓속말 분홍, 공대 주황)에 맞춰 입력창 테두리·헤더 색상을 즉시 반영 → **오채팅(파티에 할 말을 길드/일반에 침) 사고 급감**.
  2. **Sticky Channel(마지막 채널 유지) & 채널 클릭 링크 (`ChannelNames.lua`, `ChannelSticky.lua`)**:
     - 채팅창의 `[파찾]`·`[길]` 태그 클릭 시 즉시 해당 채널 입력 모드로 진입.
  3. **독립 모듈 ON/OFF 아키텍처**: 기능별로 리로드 없이 활성/비활성 토글 가능.
* **❌ 폐기할 약점 / 안티패턴**:
  * **과잉 복잡성 (`services/chatsections.lua:75-100`)**: 모든 메시지를 `PRE/nN/CHANLINK/NN/cC/CHANNELNUM/CC/...` 28개 구간으로 해체·재조립해 CPU와 유지보수 비용이 폭증 (`highcpu2.xml` 별도 분리할 정도).
  * **12.0 `C_Secrets` 취약 & 구형 클라이언트 호환 분기**: `GetBuildInfo() >= 50400` 같은 레거시 분기와 Ace3 의존성이 누적되어 1.60.1 경량 통합에 부적합.

---

### ⑥ `BadBoy` + `BadBoy_CCleaner` (`funkydude`, 2026-10-22) & `Elephant` 패턴
> **핵심 정체성**: 최전단 스팸 방역(`BadBoy`) + 재접속 생존 영구 로그 아카이브(`Elephant`).

* **✅ 채택할 S급 코드 패턴 (4종)**:
  1. **`lineId` 필터 중복 실행 메모이제이션 (`BadBoy_CCleaner.lua:12-16`)**:
     - WoW는 채널을 구독하는 **열린 `ChatFrame` 개수만큼** `AddMessageEventFilter`를 반복 호출함. `if lineId == prevLineId then return result end` 3줄로 중복 연산·중복 로깅을 100% 차단.
  2. **20줄 슬라이딩 중복 도배 쓰로틀링 (`BadBoy.lua:53-73`)**:
     - 링크 제거 + 소문자화 + 기호(`@,./\=`) 정규화 후 동일 `guid`가 최근 20줄 내 동일 광고 반복 시 즉시 억제.
  3. **우호 판별 6중 화이트리스트 (`BadBoy.lua:21-24`)**:
     - `C_BattleNet.GetGameAccountInfoByGUID` · `IsGuildMember` · `C_FriendList.IsFriend` · `C_PartyInfo.IsGUIDInGroup` · `GM` · `DEV`는 절대 스팸 오탐 금지.
  4. **채널별 Bounded 영구 로그 & 검색 (`Elephant` 패턴)**:
     - 공대 분배·거래 약속·귓속말을 채널별 링버퍼로 SavedVariables에 영구 저장(재접속·크래시 생존) + 키워드·발신자 필터 검색 + 구간 복사.
* **❌ 폐기할 약점 / 안티패턴**:
  * **채팅 중 `SetCVar("chatBubbles", 0)` 토글 (`BadBoy.lua:77-83`)**: 클라이언트 크래시 시 CVar 영구 꼬임 및 전투 중 보호 충돌 위험 → **전면 금지**.
  * **하드 삭제(`return true`)**: 오탐 시 복구 불가 → **`WhatTheWhisper`의 Soft Quarantine(격리함 + 1클릭 복구)으로 승화** 필수.

---

## 3. WoW Forever `1.60.1 (12.0 Engine)` 채팅 개발 7대 지뢰 & 생존 규칙

실코드 REA에서 확인된 1.60.1 클라이언트 특화 주의사항입니다.

1. **필터 API 네임스페이스**: `ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter or ChatFrame_AddMessageEventFilter` 폴백 사용 + 반드시 `lineId` 중복 캐시 적용.
2. **커스텀 클릭 링크**: `|Hgarrmission:`·`hooksecurefunc("SetItemRef")` 대신 **`|Haddon:fschat:<payload>|h` + `EventRegistry:RegisterCallback("SetItemRef", ...)`** 사용 (Zero-Taint).
3. **금지 이벤트 & 동적 검증**: 모든 채팅/소셜 이벤트 등록 전 `C_EventUtils.IsEventValid(e)` 검사. `SETTINGS_LOADED`(Taint)·`UPDATE_CHAT_COLOR_NAME_BY_CLASS`(Error) 구독 금지.
4. **`C_Secrets` 불투명 처리**: `arg1(msg)`·`arg2(sender)`·`arg12(guid)`가 Secret이면 즉시 산술/문자열/비교 차단하고, **비-Secret인 `arg11(lineID)`만 지연 복구 큐에 보관**(`Domain` 순수 모델 + `Api` 회수기).
5. **Blizzard `ChatFrame` Zero-Taint 규칙**: `SetParent`·`UnregisterAllEvents`·`SetScript`·전역 `FCF_*` 덮어쓰기·Blizzard 프레임 필드 쓰기 **전면 금지**. 오직 `HookScript` + `hooksecurefunc` + 바깥 형제(Sibling) 프레임 오버레이만 사용.
6. **한글(CJK) 타이포 & 복사 무결성**: 모든 멀티라인 `FontString`에 `SetNonSpaceWrap(true)` + `SetSpacing(3)` 고정(알파벳 전환 누적 버그 방지), 복사 시 히든 `FontString`으로 `|4:|;` 정규화 + `{rt1}`..`{rt8}` 보존 + `|K...|k` 마스킹.
7. **영구 저장소 성능 상한**: `table.remove(t, 1)` 매번 호출 금지 → `TRIM_SLACK(10%)` 일괄 압축 + `ForeverSuiteV2DB` 내 엄격한 캡(채널당 최대 N건 + TTL 만료 정리), 대용량 이력은 `C_EncodingUtil.SerializeJSON` 청크 직렬화 검토.

---

## 4. 14대 기능 교차 매트릭스 (서로 없는 기능 총정리)

| # | 기능 | `WhatTheWhisper` | `Chattynator` | `BCM` | `LS:Glass` | `Prat 3.0` | `BadBoy` | `Elephant` | **현 `FS v6.7`** | **목표 `FS v6.8 ChatSuite`** |
|---|---|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|:---:|
| 1 | 기본 채팅창 비파괴 스킨 · 형제 배경 · 버튼 정리 | ✗ | △*(교체)* | ○ | △*(교체)* | △ | ✗ | ✗ | △ | **◎ (`Blizzard/` Zero-Taint)** |
| 2 | 마우스 휠 가속 (`Shift` 끝점 · `Ctrl` 페이지) | ✗ | ○ | **◎** | ○ | ○ | ✗ | ✗ | ✗ | **◎ (`HookScript` 20줄)** |
| 3 | 채널명 축약 · 서버명 생략 · 직업색상 · 타임스탬프 | ✗ | **◎** | ○ | ✗ | **◎** | ✗ | ✗ | △ | **◎ (링크 보존형 필터)** |
| 4 | EditBox 채널색 테두리 · 방향키 · 상단/하단 · 빠른 바 | ✗ | ○ | ○ | ✗ | **◎** | ✗ | ✗ | ○ | **◎ (기존 빠른 바 확장)** |
| 5 | UTF-8 안전 토큰 URL 감지 + `|Haddon:` 클릭 복사 | **◎** | ○ | △ | ✗ | ○ | ✗ | ✗ | △ | **◎ (`WtW`+`Chattynator` 융합)** |
| 6 | Shift+탭 전체 복사 (`{rt1..8}` 보존 · 비-StaticPopup) | ✗ | ○ | **◎** | ✗ | ○ | ✗ | ○ | ✗ | **◎ (`BCM` 패턴)** |
| 7 | 비침습 귓속말 UX (대형 팝업 X · 미니 뱃지 + 서랍) | ✗*(대형창)* | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | **◎ (게임 몰입 최우선)** |
| 8 | 1대화 1토스트 병합 + 호버 일시정지 + 우클릭 닫기 | **◎** | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | △ | **◎ (`WtW` Toast 패턴)** |
| 9 | 귓속말 전송 상태(`PENDING→OK/FAILED`) & `BattleTag` 키 | **◎** | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | **◎ (`WtW` ChatEvents)** |
| 10 | `C_Secrets` `lineID` 지연 복구 (1.60.1 락다운 생존) | **◎** | △ | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | **◎ (`WtW` Deferred)** |
| 11 | Soft Quarantine 스팸 격리 + 20줄 도배 쓰로틀링 | **◎** | ✗ | ✗ | ✗ | ✗ | ○*(하드)* | ✗ | ✗ | **◎ (`WtW`+`BadBoy` 융합)** |
| 12 | 재접속 생존 영구 로그 + 키워드/발신자 검색 · 범위 복사 | ○*(귓말)* | ○ | ✗ | ✗ | △ | ✗ | **◎** | ✗ | **◎ (Bounded 링버퍼)** |
| 13 | 키워드 토스트/사운드 · 파티찾기 · 골팟(GDKP) 연동 | ✗ | ✗ | ✗ | ✗ | △ | ✗ | ✗ | **◎** | **◎ (기존 파이프라인 유지)** |
| 14 | `Director` 6-State 연출 (`COMBAT/FISHING/DIALOGUE`) | △*(전투)* | ✗ | ✗ | ✗ | ✗ | ✗ | ✗ | **◎** | **◎ (OS 셸 일체화)** |

---

## 5. `ForeverSuite v6.8` 통합 채팅 모듈 (`ChatSuite`) 7-Layer 재설계 청사진

### 5-1. 핵심 UX 철학 — "카톡 팝업 퇴출, 인라인 + 미니 뱃지 + 온디맨드 서랍"

```text
[평상시 · 전투/파밍 중]
  ┌─────────────────────────────────────────┐
  │ (기존 Blizzard ChatFrame — 비파괴 보강)  │  ← 바깥 형제 7-tex 라운드 배경 (Director 알파 연동)
  │ [11:24][파찾] 아서스: 혈장 탱 구함       │  ← 채널 축약 + 직업색 + UTF-8 안전 |Haddon:|h URL
  │ [11:24][귓←] 제이나: 끝나고 같이 가실?   │  ← 기본창 인라인 유지 (팝업 X)
  └─────────────────────────────────────────┘
  [일반][파티][공대][길드][파찾]  [✉ 2] [📋] [🛡1]  ← 빠른 채널 바 + 미읽음 귓말 뱃지 + 로그/복사 + 격리함

[필요할 때만 클릭 / 단축키 (/fs chat)]
  ┌────────────────── ForeverSuite ChatDrawer (L3_OVERLAY · 전투 시 자동 숨김) ──────────────────┐
  │ [귓속말 스레드 (2)]  [영구 로그 · 검색]  [스팸 격리함 (1)]   🔍 검색...              [복사][✕] │
  ├─────────────────────┬───────────────────────────────────────────────────────────────────────┤
  │ ● 제이나 (2)  11:24 │  제이나 · 11:24                                                       │
  │   끝나고 같이 가실? │  "끝나고 같이 가실?"                                                  │
  │   스랄        10:51 │                                          나 · 11:25 · ✓ 전달됨        │
  │   골드 감사합니다   │                                          "넵 5분 뒤 가요!"            │
  │                     ├───────────────────────────────────────────────────────────────────────┤
  │                     │  [답장 입력 (/w 제이나 ...) — Enter 전송 / ESC 닫기]                  │
  └─────────────────────┴───────────────────────────────────────────────────────────────────────┘
```

* **전투 중 방해 `0`**: 귓속말이 와도 대형 창이 뜨지 않고, `Director`가 전투 상태면 토스트마저 억제(또는 22px 미니 뱃지 숫자만 갱신) → 전투 종료 후 1클릭으로 `ChatDrawer`에서 스레드별 확인·답장.
* **Shift+탭 클릭** 또는 `[📋]` 버튼으로 현재 채팅창 전체 로그를 즉시 복사 모달(`CopyModal`, 비-`StaticPopup`)에 출력.
* **스팸 의심 메시지**는 채팅창에서 깔끔히 숨기고 `[🛡1]` 카운터만 증가 → 클릭 시 격리함에서 확인 후 1클릭 `"스팸 아님"` 복구 또는 영구 차단.

### 5-2. 7-Layer 엄격 격리 배치 (`fsx check` AST 100% 통과 설계)

| Layer (Rank) | 신규 / 확장 모듈 | 책임 (단일 책임 · 순수 경계) |
|---|---|---|
| **Rank 0 · `Domain/`** | `ChatToolsModel.lua` (확장) | UTF-8 안전 토큰 URL 파서(`TLD` 화이트리스트 · 버전숫자 거부), 링크 보존 채널 축약, 서버명 생략, 복사 텍스트 정규화(`{rt1..8}` 보존·`|T/|A/|K` 제거) |
| **Rank 0 · `Domain/`** | `ChatFilterModel.lua` (신규) | Known-Contact 화이트리스트 + Soft Quarantine 판정 + 20줄 중복 도배 쓰로틀링 + `lineId` 중복 판정 캐시 |
| **Rank 0 · `Domain/`** | `ChatArchiveModel.lua` (신규) | 채널별 Bounded 영구 로그(`TRIM_SLACK` 10% 일괄 압축 · TTL 만료), 귓속말 스레드/전송 상태 머신(`PENDING→SENT/OK/FAILED`) + `BattleTag` 키, `C_Secrets` `lineID` 지연 복구 큐 모델 |
| **Rank 0 · `Domain/`** | `Coexistence.lua` (확장) | 외부 채팅 애드온 5종(`WhatTheWhisper`, `Chattynator`, `Prat-3.0`, `BasicChatMods`, `ls_Glass`) 공존 정책: `chat_frame_skin`, `chat_text_filter`, `whisper_drawer` 기능별 세분화 양보 |
| **Rank 1 · `Api/`** | `Adapters/Social.lua` (확장) | `AddChatEventFilterSafe`(`ChatFrameUtil` 우선 + 폴백), `RegisterAddonHyperlinkSafe`(`EventRegistry` `SetItemRef`), `GetChatLineByIDSafe`(`lineID` 복구), `IsFriendlyGuidSafe`(BNet/길드/친구/파티/GM), `SetEditBoxAltArrowsSafe` |
| **Rank 3 · `Blizzard/`** | `ChatFrameAdapter.lua` (신규) | **`HookScript` 전용**(Blizzard 프레임 `SetScript`·필드 쓰기 0건): `OnMouseWheel`(Shift/Ctrl 가속), `Tab:OnClick`(Shift+클릭 복사), `OnSizeChanged`(0.5s 디바운스 형제 배경 동기화), `EditBox` 헤더 채널색 연동, `FCF_OpenTemporaryWindow` 안전 추종 |
| **Rank 3 · `Bridges/`** | `ChatAddons.lua` (신규, 선택) | 외부 채팅 애드온 감지 프로브 및 충돌 없는 양보 상태 보고 (`Blizzard/` 참조 금지) |
| **Rank 4 · `UI/`** | 기존 `Draw`/`Motion`/`Widgets`/`Director` 재사용 | 신규 텍스처 0KB (`Round.tga` 7-tex · `Forever Gold`/`Midnight Dark` 토큰 · `SetSpacing(3)` · `SetNonSpaceWrap(true)` · `0.00ms` 유휴 트윈) |
| **Rank 5 · `Features/`** | `ChatToolsModule.lua` (확장) + `ChatDrawer.lua` (신규) + `ChatCopyModal.lua` (신규) | 미니 귓속말/복사/격리함 통합 빠른 바, 1대화 1토스트 병합 알림, 온디맨드 3탭 `ChatDrawer`(귓속말/로그검색/격리함), 클릭 URL·전체 복사 모달, `/fs chat` 슬래시 & `SettingsPage` 옵션 배선 |

### 5-3. 단계별 구현 로드맵 (Wave 1 ~ Wave 3)

* **Wave 1 — Core Pipeline & 비파괴 기본창 보강 (체감 최상 · 저위험)**:
  1. `Domain/ChatToolsModel.lua` 확장 (UTF-8 토큰 URL · 채널 축약 · 서버명 생략 · 복사 정규화) + `Domain/ChatFilterModel.lua` (도배 쓰로틀링 + Soft Quarantine + `lineId` 캐시)
  2. `Api/Adapters/Social.lua` (`ChatFrameUtil.AddMessageEventFilter`, `|Haddon:fsurl:|h` + `EventRegistry` `SetItemRef`, `IsFriendlyGuidSafe`)
  3. `Blizzard/ChatFrameAdapter.lua` (`HookScript` 휠 가속 · Shift+탭 복사 · 형제 배경 + `Director` 알파 연동 · EditBox 채널색 테두리) + `ChatCopyModal.lua`
  4. `Domain/Coexistence.lua` 5종 외부 채팅 애드온 세분화 양보 + `fsx check` / `fsx test` (DDT + Secret Fuzz)
* **Wave 2 — 비침습 귓속말 & 영구 로그 서랍 (`WhatTheWhisper` 완전 대체)**:
  5. `Domain/ChatArchiveModel.lua` (`TRIM_SLACK` 영구 로그 · 귓속말 스레드 · `PENDING→OK/FAILED` 상태 머신 · `lineID` 지연 복구 큐)
  6. `Features/ChatDrawer.lua` (미니 미읽음 뱃지 `[✉ N]` + 3탭 서랍: 귓속말/영구로그 검색/스팸 격리함 1클릭 복구) + 1대화 1토스트 병합(호버 일시정지)
* **Wave 3 — 설정 UI · 공존 실기 QA · `taint.log` 0건 검증**:
  7. `SettingsPage` / `SetupWizard` / `CommandPalette` 배선 + `WhatTheWhisper` ON/OFF 전환 시나리오 및 `fsx taint-report` Fail-Closed 실클라 검증

---

### 부록: 본 REA에서 발견한 기존 `ForeverSuite v6.7.1` 사전 점검 메모
- `tools/fsx/target/debug/fsx check` 실행 시, 직전 `v6.7.1`에서 추가된 `Api/Adapters/Spell.lua`의 `C_Spell`/`C_SpellBook` 5개 API가 구 `fsx` 디버그 바이너리 화이트리스트와 불일치(소스 리빌드 또는 화이트리스트 동기화 필요)하는 것을 함께 확인했습니다. 실제 구현 단계 진입 시 함께 정합성을 맞추면 깔끔합니다.
