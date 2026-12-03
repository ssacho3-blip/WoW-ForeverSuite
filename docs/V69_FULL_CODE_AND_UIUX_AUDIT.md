# ForeverSuite v6.9.0 — 전체 코드베이스 코드리뷰 & UI/UX 정밀 감사 리포트

> **감사 일시**: 2026-12-03  
> **감사 범위**: `v2/ForeverSuite` 전체 **140개 Lua 파일 / 44,663 LOC** (Domain 7,949 · Api 4,927 · Secure 778 · Blizzard 2,098 · Bridges 1,317 · UI 6,998 · Features 20,596)  
> **검증 방식**: 정적 전수 스캔 + 3대 영역 병렬 1차 소스코드 정밀 감사(Core/Security · UI Kit/Visual UX · Features/In-Game UX) + 핵심 P0 1차 라인 교차 확인  
> **총 발견 건수**: **63건** (**P0 치명 13건** · **P1 높음 22건** · **P2 중간/폴리싱 28건**)

---

## 0. 총평 & 긍정 확인 (Verified Strengths)

- **프레임/텍스처 풀링 합격**: `Features/` 전체의 `Render`/`Refresh`/`OnShow`/`OnEvent` 경로에서 무제한 프레임/텍스처 누수가 0건으로 확인되었다(`WorldMapOverlay` 풀 상한 128/4/12, `HudFloating:SetRibbon` 재사용).
- **정적 AST/단위테스트 견고**: `fsx check` 140/140 (0 위반), `fsx test` 45/45 PASS 상태.
- **그러나 실제 인게임 실행·전투·UX 관점에서 즉시 수정 가치가 매우 높은 13건의 P0와 22건의 P1**이 확인되었다. 특히 **단축바 복원 시 슬롯 삭제 위험**, **CommandHub 투명 고착**, **VirtualList 클릭마다 맨 위로 튕김**, **기본 HUD 겹침 3건**, **라이브 테마 전환 시 대부분 위젯 미갱신**은 체감 품질에 직결된다.

---

## 1. P0 Critical — 즉시 수정 권장 (13건)

### [Core / Security — 5건]

| ID | 위치 (`file:line`) | 증상 / 실패 시나리오 | 최소 외과적 수정안 |
|---|---|---|---|
| **C-P0-1** | `Blizzard/ChatFrameAdapter.lua:255-280` (`:276`) | `historyBuffer:PushFront` 훅 내부에서 `entry.message = formatted`로 블리자드 내부 원형 버퍼를 직접 변조(Zero-Taint 위반) + `headIndex`/`maxElements` `IsSecret` 누락 | `PushFront` 직접 변조 제거, `ChatFrameUtil.AddMessageEventFilter` 반환값 치환으로 일원화 |
| **C-P0-2** | `Api/GameAdapters.lua:297-327` (`:303-322`) | **`RestoreActionBarSafe` 슬롯 삭제 버그**: 미습득 주문/없는 아이템/삭제된 매크로도 `pcall(Pickup*)`가 `true`를 반환 → 빈 커서로 `PlaceAction(slot)` + `ClearCursor()` 실행되어 **기존 단축바 스킬이 영구 삭제됨** | 호출 전 `GetCursorInfo()` nil 확인 + `Pickup*` 직후 `GetCursorInfo() ~= nil`(secret 가드) 확인 후에만 `PlaceAction` 실행 |
| **C-P0-3** | `Blizzard/UnitRaidFrameAdapter.lua:585-651,657-670` | 전투 중 설정 변경/`ApplyConfig`/`HideAll` 시 `CreateFrame("AuraContainer", ..., "CustomAuraContainerTemplate")` 및 `SetEnabled`/`SetUnit`/`Show`/`Hide`를 `InCombatLockdown()` 가드 없이 즉시 실행 | `ns.Secure.CombatQueue:RunOrDefer("raid:dispelGlow", ...)`로 전투 중 생성·토글 자동 연기 |
| **C-P0-4** | `Api/Adapters/Social.lua:404,418,432`<br>`Api/Adapters/Unit.lua:216,544,565,597,631,643,656` | 12.1 엔진에서 secret 값도 `type()=="number"/"string"` 반환 → `lineID <= 0`, `unit == ""` 비교 전 `SafeAPI.IsSecret()` 누락 시 전투 중 `attempt to compare secret value` 크래시 위험 | 모든 진입부에 `if SafeAPI.IsSecret(arg) then return ... end` 선행 가드 추가 |
| **C-P0-5** | `Secure/CombatQueue.lua:55-111` | ① OOC에서 `fn`이 재진입 호출 시 `self.flushing`이 false라 무한 재귀 위험 ② OOC 일시 실패로 재큐잉된 작업이 다음 전투 종료까지 영구 방치 ③ 최종 실패 오류를 `geterrorhandler()`에 알리지 않고 삼킴 | `self.flushing or self.activeKey ~= nil`로 재진입 차단, OOC 재큐잉 시 `C_Timer.After(0, Flush)`, 최종 실패 시 `geterrorhandler()` 전달 |

### [UI Kit / Visual UX — 5건]

| ID | 위치 (`file:line`) | 증상 / 실패 시나리오 | 최소 외과적 수정안 |
|---|---|---|---|
| **U-P0-1** | `UI/Motion.lua:84-103`<br>`UI/Widgets/Containers.lua:65`<br>`UI/CommandHub.lua:611-614` | **`CommandHub` 투명(alpha=0) 고착**: `FadeIn`(150ms) 도중 `ESC`나 `×`로 닫으면 `OnFinished` 미호출 → 이후 `JumpTo`가 `win:Show()`만 호출해 투명한 클릭 차단 창이 열림 | `ag:SetScript("OnStop", ...)` + `OnHide`에서 `frame:SetAlpha(1)` 복원, `Containers.lua:65`에 `Motion.InstantHide`, `JumpTo`에서 `SetAlpha(1)` 보장 |
| **U-P0-2** | `UI/VirtualList.lua:48-60,122-162,213-228,262-272` | **네이티브 `ScrollBox` 스크롤 리셋 & 겹침**: `SetDataProvider(dp)`에 `RetainScrollPosition(true)` 누락 → `BiSBrowser` 등에서 아래로 스크롤 후 항목 클릭마다 맨 위로 튕김. `MinimalScrollBar`가 행 우측 텍스트를 가림. `DefaultResetRow`가 `OnClick` 핸들러를 영구 삭제 | `SetDataProvider(dp, retainScroll)`, `ScrollToElementDataIndex` 연결, `SetElementResetter` 등록, `padRight >= 20`, `DefaultResetRow`에서 `SetScript("OnClick", nil)` 제거 |
| **U-P0-3** | `UI/CompositeWidgets.lua:244-254` | **`CopyPasteModal` 텍스트창 버튼 침범**: 다중줄 `EditBox`가 `ScrollFrame` 없이 모달에 직접 배치 → 긴 `FS2:` 프로필 내보내기 시 232px 모달 밖으로 세로 팽창해 하단 버튼(`전체 선택`/`가져오기`/`닫기`)을 완전히 덮음 | `ScrollFrame`(`SetClipsChildren(true)`)으로 `EditBox` 래핑 + 클릭 포커스 연결 |
| **U-P0-4** | `UI/Widgets/Inputs.lua:230-266`<br>`UI/Widgets/TextComposites.lua:302-346` | **`PillBar` & `FlowPillGroup` 7-텍스처 줄무늬 깨짐**: `_fsBg`(`midBand` 중앙 띠)만 색칠해 상·하단 4px 모서리 띠가 이전 색/호버 흰색으로 고착. `FlowPillGroup` `OnLeave`에서 `_label` `(0,-1)` 오프셋 미복원 + 테마 전환 시 `N+1`회 중복 실행 | `btn:SetAccent(sel)` / `_fsRoundedFill:SetColor(bg)` 사용, 자식 버튼 `T.UnregisterSurface`, `OnLeave`/`OnMouseUp` 오프셋 복원 |
| **U-P0-5** | `UI/CommandHub.lua:354-356`<br>`UI/Widgets/Controls.lua:173-176` | **CommandHub `"프로필 공유"` 우클릭(가져오기) 완전 불능**: `W.Button`이 `RegisterForClicks("LeftButtonUp", "RightButtonUp")`를 호출하지 않아 우클릭 이벤트 자체가 발생 안 함 | `shareBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")` 추가 + 좌/우클릭 안내 툴팁 |

### [Features / In-Game UX — 3건]

| ID | 위치 (`file:line`) | 증상 / 실패 시나리오 | 최소 외과적 수정안 |
|---|---|---|---|
| **F-P0-1** | `Features/RaidFrameSuite.lua:185-188` | **한글 주문명 UTF-8 깨짐(□)**: `#shortName > 12`로 원시 바이트 12에서 `string.sub` 절단 → 3바이트 한글 중간이 잘려 전투 중 깨진 글자 출력 | UTF-8 코드포인트 경계 절단 유틸 적용 또는 `FontString:SetWidth` + `SetWordWrap(false)` 위임 |
| **F-P0-2** | `Features/ChatCopyModal.lua:107-116` | **즉시 Ctrl+C 실패**: `editBox:SetFocus()` / `HighlightText(0)`를 `f:Show()`보다 먼저 호출 → 숨김 상태 포커스 무시되어 링크/채팅 복사 시 수동 클릭 필요 | `f:Show()`를 `SetFocus()` / `HighlightText(0)` 위로 이동 |
| **F-P0-3** | `Features/CommandPalette.lua:133,142`<br>`Features/DungeonBrowserPage.lua:830,976-982`<br>`Features/ProfessionPage.lua:472` | **`/fs k` 딥링크(`subTab`) 무응답**: `CommandHub:JumpTo`가 `def:SelectSubTab(subTab)`을 호출하지만 `DungeonBrowserPage`·`ProfessionPage`에 메서드가 없어 항상 기본 탭만 열림. 던전 내부지도 보스 핀 클릭 시 탭 하이라이트도 불일치 | 두 페이지에 `self.tabBar` 저장 + `SelectSubTab(tabId)` 구현 및 내부지도 핀 연동 |

---

## 2. P1 High — 체감 품질·안정성 대폭 개선 (22건)

### [Core / Security — 8건]
- **C-P1-1** `Api/GameAdapters.lua:329-344`: `ExportEditModeStringSafe`가 `layouts.activeLayout`에서 기본 프리셋 2개(`Modern`/`Classic`)를 빼지 않고 `layouts.layouts[activeIdx]` 인덱싱 → **2칸 어긋난 레이아웃 내보내기**
- **C-P1-2** `Blizzard/ObjectiveTrackerAdapter.lua:33-35,50-60,80-108`: `IsForbidden`의 `pcall` `ok` 버림(실패 시 fail-open) + 전투 중 `SetAlpha` 직접 호출
- **C-P1-3** `Bridges/BridgeHost.lua:171-202,252-282`: `CombatQueue` 연기된 `_runInit` 클로저가 전투 종료 후 변경된 상태(`YIELDED`/`FAULTED`)를 재검사하지 않고 덮어씀; `OnAddonLoaded`에서 `YIELDED` 전환 시 `teardown()` 누락
- **C-P1-4** `Bridges/Baganator.lua:227-229`, `Auctionator.lua:129-132`, `DialogueUI.lua:151-154`, `Spoken.lua:124-127`: `/fs bridge reset` 시 `registered=false` 초기화 → 재등록 시 `Baganator` 영구 `FAULTED` 및 타 브리지 외부 콜백 중복 누적
- **C-P1-5** `Blizzard/UnitRaidFrameAdapter.lua:238,686`: Lua 5.1 약한 키 테이블(`overlayByFrame`) 값에 `frame=frame` 역참조가 남아 GC 방지됨 + `hooksInstalled=true`를 함수 존재 확인 전에 설정해 지연 로드된 `CompactRaidFrames` 훅 영구 누락 가능
- **C-P1-6** 다수 파일(`WorldMapAdapter.lua:287`, `UnitRaidFrameAdapter.lua:41,73-75`, `ChatFrameAdapter.lua:35,43,125,207,348`, `Spell.lua:189,195-197,334`, `Fishing.lua:85`, `Auctionator.lua:62,80,95`, `DialogueUI.lua:74,94,123`, `Baganator.lua:35,85`): 세부 `SafeAPI.IsSecret` 가드 보강 필요
- **C-P1-7** `Api/Adapters/Map.lua:175-226`: 로딩 화면 등 일시적 API 실패 시 `mapWorldSizeCache[mapID] = false` 영구 음수 캐싱 → `/reload` 전까지 거리 계산 영구 먹통
- **C-P1-8** `Domain/ChatArchiveModel.lua:413-454`: 검열(`censored==true`) 채팅 라인이 지연 복구 큐 선두에서 최대 30초간 후속 정상 메시지를 막는 Head-of-Line 블로킹

### [UI Kit / Visual UX — 8건]
- **U-P1-1** `UI/CompositeWidgets.lua`, `CommandHub.lua`, `Widgets/*.lua` 전반 (13개 위젯): **라이브 `gold` ↔ `dark` 테마 및 밝기 슬라이더 변경 시 대부분 위젯 미갱신** (`GroupedTabRail`, 푸터, `SearchBox`, `Toggle`, `Slider`, `ScrollBar`, `ScrollText`, `DetailPanel`, `StatCard`, `EmptyState`, `HudGlass`, `BasaltButton`, `HelpPill`, `SectionHeader`, `CopyPasteModal`). `W.Window`는 약한 참조 대신 강한 `RegisterThemeListener` 사용.
- **U-P1-2** `UI/Director.lua:93-105,141,210-233`: 셋업 마법사 미리보기 종료 후 가짜 `COMBAT` 투명도가 1.2초 추가 유지 + `StepTween`이 지수 감쇠라 설정 시간의 ~4.6배 소요 + `ReducedMotion` 미반영
- **U-P1-3** `UI/CommandHub.lua:118-119,340-342,359-370,420-429`: 탭/배경 클릭 후에도 `searchBox` 키보드 포커스 잔류(WASD 먹통) + Enter/방향키 결과 선택 부재 + `GlobalSearchPalette` 화면 클램프 및 스케일 동기화 누락
- **U-P1-4** `UI/CommandHub.lua:551-558,595-604` & `Events.lua:337-346`: 1366×768 등 작은 해상도에서 매 로그인 첫 오픈마다 저장된 허브 위치 초기화 + 창 리사이즈(`UI_SCALE_CHANGED`/`DISPLAY_SIZE_CHANGED`) 시 허브 스케일 미갱신
- **U-P1-5** `UI/HudLayout.lua:288-308,638-673,733-754,858-874`: `Nudge`가 화면 밖으로 무한 증가 + `ResolveOverlaps`가 100% 화면 밖 후보 허용 + `EnableDirectDrag` `OnHide` 미정리 및 다음 클릭 삼킴 + `ResetAll`에서 `hudEditBar` 누락
- **U-P1-6** `UI/Draw.lua:321-359`: `SurfaceRim`이 `UIParent` 형제라 `FadeIn` 시 금장 테두리만 100%로 먼저 튀어나오고 자식 프레임 뒤에 깔림
- **U-P1-7** `UI/Widgets/Inputs.lua:367,398-445`: `W.Slider`가 네이티브 썸(`SetThumbTexture`) + 수동 `knob` **이중 썸 겹침 렌더링** + 코드상 `SetValue` 시에도 `onChange` 발동
- **U-P1-8** `UI/Widgets/TextComposites.lua:60-96`: `W.ScrollText` 줄바꿈 래퍼가 `|H...|h` 하이퍼링크·`|T...|t` 텍스처 중간을 잘라 원시 코드 노출

### [Features / In-Game UX — 6건]
- **F-P1-1** `Features/RaidFrameSuite.lua:87-113,160-173,236`: **`targetedCastHud` 기본 위치가 `combatAssist`(전 해상도 6px) 및 `navArrow`(1366×768 13px)와 충돌** + 4슬롯 텍스트 가로 겹침 + `Init()`에서 미등록되어 `/fs move`에서 이동 불가
- **F-P1-2** `Features/EncounterTimerHud.lua:55,67-72,99` vs `Controls.lua:338` & `HudLayout.lua:387`: **`encounterTimer`가 `W.Toast` 및 `/fs move` 상단 제어 바에 100% 가려짐** + `/fs move` 중 `EncounterTimerHud`/`CombatAssistHud` 자동 숨김
- **F-P1-3** `Features/CombatHudPack.lua:95,116-121` vs `QuestItemDock.lua:179` & `TooltipAdapter.lua:49`: **1366×768에서 `shortBuffHud`가 `QuestItemDock` 슬롯 5–6(31×70px) 및 위로 자라는 기본 `GameTooltip`과 겹침**
- **F-P1-4** `Features/SettingsPage.lua:373-477` & `Bootstrap.lua:175-252` & `DiagnosticsPage.lua:61`: 설정 페이지 열 때 enum/슬라이더 값 미동기화 + 끝까지 스크롤 시 빈 화면 90%/썸 축소 + `worldMapPreset`/`enhanceTooltips`/`showDungeonQuickLoot`/`captureLuaErrors` 실시간 반영 누락
- **F-P1-5** `Features/ChatDrawer.lua:100-142,356-362` & `ChatToolsModule.lua`: 퀵바에서 다른 탭 클릭 시 탭 전환 대신 서랍이 닫힘 + 활성 탭 표시 없음 + 열린 상태에서 실시간 갱신 누락 + 상세창 스크롤/상단정렬 부재
- **F-P1-6** `Features/DungeonBrowserPage.lua:772-781`: BiS 브라우저에서 "던전 보스 보기" 이동 시 우측 상세 패널이 이전 던전에 고정됨

---

## 3. P2 Medium / Polish (28건 요약)

- **Core (8건)**: `ProfileStore.lua:94` `IsMacClient()` 이중/비보호 호출 · `AddonProbe.lua:37-58` 체크 순서/비활성 오판 · `ChatFrameAdapter.lua:159` 런타임 토글 차단 · `TooltipAdapter.lua:43,142,293` 콜백 `pcall` 및 부분 폴백 이중훅 · `Social.lua:244,388` 패턴 미이스케이프/제어문자 미제거 · `Fishing.lua:178` & `FishingCastButton.lua:321` 죽은 폴백/데드코드 · `Syndicator.lua:35`/`Spoken.lua:43`/`EventBus.lua:121` 불필요한 구독/스냅샷 미사용 · `ThreatModel.lua:54`/`ChatArchiveModel.lua:569`/`Item.lua:431` 엣지 방어
- **UI Kit (12건)**: `GroupedTabRail` 이중 골드 인디케이터/배지 겹침 · `Button`/`BasaltButton` 드래그 오프 호버 고착 · `Draw.CreateRoundedBorder` 반투명 HUD 배경 번짐 · `ScrollBar` 짧은 트랙 오버플로우/리사이즈 미반영 · `Toast` 긴 안내문 절단(`wordWrap=false`) · `HudLayout` 568px 제어바 문구 절단 · `SearchBox` 플레이스홀더 2줄 넘침 · `IconFrame:SetQualityBorder` 링 미착색 · `IconRow`/`ListRow` `OnHide` 호버 잔류 · `CreateHairline`/`NineSlice` `DisablePixelSnap` 누락 · `ScrollText` `OnSizeChanged` 미재계산 · `CommandHub:RegisterPage` 중복 등록
- **Features/UX (8건)**: `QuickDockHud`/`ChatQuickBar` Shift+드래그 버튼 간섭 · `SettingsPage` 미니멀 프리셋 6종 누락 & 수동 변경 시 프리셋 강조 잔류 · `FishingCardHud` 전투 중 1Hz 틱 미정지 · `FontsPage` 전투 중 폰트 크기 변경 후 전투 종료 시 미적용 · `Bootstrap.lua:152,170` `hud:layout_locked` 중복 구독 · `BiSBrowserPage` 빈 상태에서 `[던전 보스 보기]` 잔류 · `/fs help` 11개 명령어 누락 & 구버전 폴백 문자열(`6.1.0`/`6.7.1`) · `QuestTrackerView` 상세 카드 긴 퀘스트 절단

---

## 4. 권장 3-Wave 일괄 수정 계획

| Wave | 대상 | 건수 | 핵심 기대 효과 |
|---|---|---|---|
| **Wave 1 (필수 · 최우선 ⭐)** | **P0 Critical 전체** (Core 5 + UI 5 + Features 3) | **13건** | 단축바 슬롯 삭제 방지, ChatFrame Zero-Taint, 12.1 `C_Secrets`/`AuraContainer` 안전화, CommandHub 투명 고착·VirtualList 스크롤 리셋·CopyPasteModal 오버플로우·PillBar 깨짐·한글 UTF-8 깨짐·Ctrl+C·`/fs k` 딥링크 완전 해결 |
| **Wave 2 (강력 추천 ⭐)** | **P1 High 핵심** (HUD 겹침 3종 + 라이브 테마 전 위젯 + Slider 이중썸 + SearchBox 포커스 + SettingsPage/ChatDrawer/DungeonBrowser UX + Core P1 8건) | **22건** | 전 해상도 HUD 무충돌, Gold/Dark 테마 100% 실시간 동기화, 12.1 안정성·브리지 리셋 완전 무결성 |
| **Wave 3 (마무리 폴리싱)** | **P2 Medium / UX Polish** | **28건** | Toast 줄바꿈, QuickDock Shift+드래그, FishingCard 전투 0ms, `/fs help` 최신화, 9-Slice 픽셀 스냅 등 디테일 완성 |
