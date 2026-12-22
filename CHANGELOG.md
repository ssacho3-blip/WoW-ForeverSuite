# Changelog

All notable changes to **ForeverSuite** are documented in this file.

## [7.1.3] - 2026-12-22

### Claude Opus 5.6 + GPT-6.3 Astra Dual-Audit Hardening (`82/82 Lua + 38/38 fsx + 17/17 SFX + 7/7 Python Tests PASS`)
- **[High] Windows SFX ↔ PowerShell `Rollback` 백업 호환성 복구 (`tools/win-sfx-stub/src/main.rs` · `scripts/install_windows.ps1`)**:
  - 오프라인 `Setup.exe`가 생성하는 `prev_backup_*`에도 PowerShell 호환 `backup.complete` 매니페스트(`version`/`count`/`run`/`target`/`folders`)를 원자적으로 기록하고, 동봉·구버전 폴더는 `extra_backup_*`로 분리해 SFX 설치 후 `Rollback_ForeverSuite_Windows.bat` 복원이 100% 정상 동작하도록 수정.
  - 모든 백업(`prev_backup_*`, `extra_backup_*`, `third_party_backup_*`, `WTF_backup_*`) 회전 시점을 원자적 커밋 성공 이후로 이동해 반복 실패 시 기존 정상 롤백 백업이 밀려나지 않도록 보호.
- **[Medium] SFX 크래시 복구 저널 격리 · 오설치/오삭제 전면 차단 (`tools/win-sfx-stub/src/main.rs` · `scripts/install_windows.ps1` · `scripts/auto_update_windows.ps1` · `scripts/build_windows_zip.py`)**:
  - 복구 저널을 대상 `AddOns` 경로별 `swap_journal_<hash>.json`으로 분리하고, 대상 경로 잠금(`._fs_install.lock`) + 활성 마커(`._fs_active_journal.txt`)로 다중 설치/다른 `--backup-dir` 간 경합 차단, 충돌 시 파킹 원본을 `recovery_conflict_*`에 보존.
  - 타사 애드온 정리 확인 프롬프트를 ~280MB 스테이징 추출 이전으로 이동하고 미참조 고아 `._fs_staging_*` 폴더를 Fail-Safe로 자동 정리.
  - PowerShell 설치기에서도 미완료 `swap_journal*.json` 감지 시 Fail-Closed 중단, `-WowDir`/`-AddOnsDir` 모두 `_forever_\Interface\AddOns` 구조 및 `ReparsePoint`(정션/심볼릭 링크) 검증 강제.
  - 구버전 정리를 명시적 `RETIRED_LEGACY_ADDONS`(`ForeverSuiteV2`, `ForeverSuite_GJBridge`)로 제한해 사용자 커스텀 `ForeverSuite_*` 폴더 보존.
  - 엄격한 SemVer 2.0.0 비교(프리릴리스 우선순위·원본 대소문자 보존·임의 길이 숫자) 및 ` ([0-9]+)` 앵커 매칭으로 구버전 SFX가 신버전/사용자 백업 파일을 삭제하지 못하도록 차단하고 다운그레이드 가드 추가.
  - 예약 자동 업데이트(`-Scheduled`) 시 사용자가 삭제한 애드온(`ForeverSuite.toc` 부재)을 몰래 재설치하지 않도록 수정, 로컬 동봉 빌드(`--bundle-addon`)는 `-bundled-local.zip` + `dist/local-bundled/`로 분리.
- **[Medium / Low] WoW Lua 런타임 버그 4건 수정 (`Domain/ProfileMigrationModel.lua` · `Features/Boot/Events.lua` · `Domain/InstanceLogModel.lua` · `Features/InstanceTrackerModule.lua` · `Secure/FishingCastButton.lua`)**:
  - UI 배율/해상도 변경 시 새 장치 키가 오래된 v5 `devices.legacy` 대신 최신 `v2.layout`을 우선 상속하도록 수정(비테이블 손상 복구 포함).
  - `PLAYER_ENTERING_WORLD`, `PLAYER_LOGOUT`, `CHAT_MSG_SYSTEM`, `PLAYER_REGEN_DISABLED`, `PLAYER_REGEN_ENABLED`의 모듈별 호출을 `SafeStep`으로 격리해 한 모듈 오류가 뒤따르는 전투/로그아웃 정리를 중단시키지 않도록 보강.
  - 동일 캐릭터(`Name-Realm`)·인스턴스·난이도(`difficultyID`) 단시간 재입장(15분)을 기존 런에 병합해 수리·정비 복귀 시 1시간 5회 제한 중복 카운트 방지(인스턴스 초기화 메시지 감지 시 새 카운트), 동일 던전 내 `/reload` 시 2시간 초과도 정규 캐릭터 일치 조건으로 안전 복원.
  - `FishingCastButton:SyncDock`의 `GEOMETRY_UNAVAILABLE` 조기 반환 시 `fsVisible=false` 초기화.
- **[CI / AST] 정적 분석 `pcall`/`xpcall` 언래핑 및 `windows-latest` CI 신설 (`tools/fsx/src/check.rs` · `.github/workflows/ci.yml`)**:
  - `pcall`/`xpcall` + 괄호 표현식 + 다중 홉 별칭으로 감싼 `CreateFrame`/`SetScript`/`Secure SetPoint` 우회까지 정적 차단.
  - PR/Push CI에 `windows-latest` 잡을 추가해 SFX Rust 테스트, Python 패키징/SFX 테스트, PowerShell 5.1 `_retail_`·예약 삭제·PS↔SFX 롤백·저널 차단 통합 테스트 자동 실행.

## [7.1.2] - 2026-12-17

### GPT-6.3 Astra Deep Audit Full Hardening (27+1 Verified Fixes · `81/81 Lua + 38/38 Rust + 6/6 Python Tests PASS`)
- **[P0-1 / P1-9] Windows 설치기·자동업데이터 소유권 및 롤백 보호 원자화 (`scripts/install_windows.ps1` · `scripts/auto_update_windows.ps1`)**:
  - `Invoke-AtomicAddonSwap`의 `ForeverSuite_*` 와일드카드 격리·삭제를 제거하고 백업·격리·삭제 모두 `$ExpectedAddOns` 명시 소유권 목록으로 통일(비관리 사용자 폴더 100% 보존, `-BackupMode` 무손실 백업).
  - `installer.lock` 및 `backups\installer.lock`(`Setup.exe` 공용 락) 이중 선점 내부에서 `-ExpectedVersion`, `-ExpectedCurrentVersion`, `-EnforceRollbackHold`, `-ClearRollbackHold` 및 설치 후 15개 TOC 버전 일치 재검증으로 동시 롤백·설치 경쟁 차단.
  - 오프라인 `Setup.exe`는 작업 스케줄러를 건드리지 않는 수동 1클릭 설치기이므로, 기존 v7.1.1에서 백그라운드 자동 업데이트 예약 작업을 켜 두었던 사용자는 ZIP의 `Update_Now_Windows.bat` 또는 `Install_ForeverSuite_Windows.bat`을 1회 실행해 `%USERPROFILE%\.foreversuite\updater\` 스크립트를 v7.1.2로 함께 갱신할 수 있습니다(이미 최신 버전이어도 스크립트를 원자적으로 동기화).
- **[P1-1 / P1-2 / P2-3] 스마트 우편 서버·진영 격리 및 첨부 다중집합 정밀 검증 (`Domain/MailboxModel.lua` · `Features/MailboxModule.lua` · `Api/Adapters/Social.lua`)**:
  - 부캐 우편 라우팅을 `smartMailRoutesV2[realm:faction]`으로 격리하고 미확인 서버·타 서버 규칙 및 공백 추가 토큰 차단.
  - `SendAltMailBatchSafe`에서 `SendMailFrame:IsVisible()`·`GetCursorInfo`·`GetSendMailItem` 필수 검증 및 계획 `(itemID, stackCount)` 다중집합 1:1 대조(부분 첨부·불일치 시 `ClearSendMail` 후 `SendMail` 0회).
  - `VerifyMailSlotStillSafe` 헤더 API 부재 시 Fail-Closed 및 금액·첨부 재검증 적용.
- **[P1-3] v5→v6 프로필 보호 아이템 합집합 보존 (`Domain/ProfileMigrationModel.lua` · `Features/MerchantModule.lua`)**:
  - 레거시 V1 `protectedItems`가 기존 V2 보호 목록을 덮어쓰지 않고 합집합 병합하며, 손상 시 `_protectedItemsCorrupted` 플래그로 자동 판매·우편 발송 Fail-Closed 차단.
- **[P1-4 / P3-3] 원클릭 소모품 바 실전 오라 어댑터 배선 & 비활성 조기 반환 (`Features/ConsumablesBarHud.lua` · `Domain/ConsumablesModel.lua` · `Secure/ConsumablesBarFactory.lua`)**:
  - 미존재 `GetPlayerAurasSafe()` 호출을 실제 `ScanUnitAurasForRaidFrame("player", "HELPFUL")`로 교체해 활성 영약 중복 섭취 잠금(`ACTIVE_LOCKED`) 및 Secret 오라 잠금(`UNVERIFIED_LOCKED`) 실전 작동, 빈 슬롯 텍스처 초기화, 비활성 시 `UNIT_AURA` 가방 스캔 0회.
- **[P1-5 / P1-6 / P1-7 / P1-8] 전투 안전·Clique 보호·CVar 공유 소유권·퀘스트 화폐 가드**:
  - FarmHud Lite `RestoreFarmHudOverlay` 전투 진입 시 `CombatQueue` 지연 + 다중 앵커(`GetNumPoints`) 스냅샷 복원 (`Features/FishingPoolRadar.lua`).
  - 파티 클릭캐스트 속성 소유권(`_fsOwnedClickCast`) 추적으로 `Clique`/`Clicked`/`Cell` 선점 속성 100% 보존 (`Secure/PartyUnitButtonFactory.lua`).
  - 낚시 CVar 저널 기록 선행 검증 및 기능별 공유 소유권(`_cvarOwners`) 도입 (`Api/Adapters/Fishing.lua`).
  - `CompleteQuestSafe`·`TurnInQuestSafe` 공통 `CheckQuestRequiredCostsSafe()`로 골드·아이템·화폐(`GetNumQuestCurrencies` / `C_QuestOffer.GetQuestRequiredCurrencyInfo`) 일괄 차단 (`Api/Adapters/Spell.lua`).
- **[P2-1 ~ P2-14 & P3-1 ~ P3-2 + 보너스] 런타임 계약·T1 레이드·컴파일러·정적 분석 하드닝**:
  - `GetAlpha()`/`instType` Secret 가드 (`Director.lua`, `FishingPoolRadar.lua`, `WorldBuffModule.lua`), `EncounterTimelineBridge` 숫자 이벤트 ID 조회, `Unit.lua` 오프라인 `online=false` 보존, `ScanMerchantItemsSafe` `C_MerchantFrame.GetItemInfo` 우선 + 8번 `extendedCost` 인덱스 교정.
  - `InstanceTrackerModule` `curChar` 스코프 수정(`/reload` 복구) 및 `INSIDE/OUTSIDE/UNKNOWN` 3-상태 전환.
  - `DungeonBrowserPage` 실제 병합 보스 배열 동선 연결(`GetBossRouteState`), `BossBriefingModel` 실제 `tip` 공략 연결 및 출처 문구 필터링, 하이잘 `npcID=0` 6보스 `bossKey` 개별 확장·수동 처치 지원.
  - `FishingCastButton` EasyCast 상태 드라이버·타이머 등록 검증, `DataResolver` 도메인 키 인덱스(`instance=36` 폐광 정확 조회), `MerchantModel.ParseItemArgWithTail` 공백 포함 아이템 링크 파서(`BagWatchHud`/`GearWishlistModule`), 어군 알림 `PlayNotificationSound` 및 레벨업 알림 `GetSpellName` 배선 교정(`SpellRankAuditModule`).
  - `fsx`: `gj_compiler.rs` 매니페스트+애드온 단일 트랜잭션 승격 및 공백 무관 lazy bucket·T1 팩 내용 검증, `check.rs` `GameAdapters` 미정의 호출 정적 게이트(`check_undefined_game_adapter_calls`) 및 공백 없는 Secret 연산/별칭 추적, `test_runner.rs` `EventBus` 예외 자동 실패 및 `__FS_V2_ROOT` 경로 독립화.

## [7.1.1] - 2026-12-16

### Full Upstream DB Refresh (`GodJohnson-6.12` → `GodJohnson-6.155`, 2026-12-15) + Tier 1 Raid Live Loot & Boss Sync (`80/80 Lua + 36/36 Rust Tests PASS`)
- **[DB Refresh] `GodJohnson-6.155` 전체 11개 LoD 데이터 팩 재컴파일 (`181 샤드 · 45 서브팩 · 65,995 검증 행 · 0 오류`)**:
  - **Tier 1 신규 공격대 실측 데이터 전면 반영**: **지하 심굴**(`instance=3052`, 10인, 8우두머리 실명·NPC ID·44개 드랍) 및 **하이잘 정상**(`instance=2981`, 20인, 13우두머리 실명·NPC ID·152개 드랍) 정식 통합 (`dungeons` 35→37, `dungeon_bosses` 373→394).
  - **던전 드랍·아이템·퀘스트·지도 확장**: `dungeon_loot` 5,357→**5,574**(+217건, 13샤드), `item_catalog` 22,587→**22,790**(+203건), `item_translations` 10,103→**10,115**, `map_quest_starts` 3,708→**3,791**(+83건), `media_assets` 268→**269**(`BlackmawFesteringGrotto.tga` 추가, 원시 `BlackmawGrottoSource/` 타일 제외).
- **[Compiler] `tools/fsx/src/gj_compiler.rs` 6.155 호환성 및 무결성 강화 (`cargo test` 36/36 PASS)**:
  - `DungeonLootDetails4201.lua` 5.089 지연 로딩 버킷(`setmetatable` + `buckets[key]`) 강제 실체화(Fail-Closed 앵커 검증 포함)로 2,741건 누락 가능성 원천 차단.
  - `ClassSetUpgradeData348.lua` → `DungeonLevel60Data4130.lua` → `DungeonEntranceAuditData351.lua` TOC 로드 순서 정렬(`ForeverRaidSchedule647` 의존성 해결, 37개 다중 입구 보존).
  - `BiSFarmItems682` 드랍 이름 보강 + `ItemCatalogSetSources616.lua` / `ForeverAcquisition616.lua` BiS 획득처 보강.
  - `stage_lod_addon` 및 `manifest.lua` 생성 시 수동 큐레이션 T1 공대 팩(`Pack_raid_t1_forever_01.lua`, `Pack_raid_t1_overrides.lua`) 자동 보존.
- **[Domain] `DungeonBrowserModel.MergeDungeons` · `MergeBosses` 라이브 병합 고도화**:
  - `dungeonKey#order` 단일 키 중복 제거 및 비파괴 병합(`override > live base > prelaunch curated`)으로 지하 심굴 8보스·하이잘 정상 13보스 중복 0건 보장, 실측 `instance`/`npcID`/`itemsCsv`와 큐레이션 날개(`wing`)·3입구 가이드 동시 유지.
- **[SemVer] 전체 15개 `.toc`, `manifest.lua`, `DataBootstrap.lua`, `SafeAPI.lua`, `HomePage.lua`, `SetupWizard.lua` `7.1.1` 1:1 동기화**.

## [7.1.0] - 2026-12-16

### Ecosystem 10-Feature Expansion (`S1~S4`, `A1~A4`, `B1~B2`) + Gemini 4 Carbon High Code Review Hardening (`80/80 Lua + 35/35 Rust Tests PASS`)
- **[S1] 공대·파티 도핑/버프/영혼석 일괄 점검 HUD (`Domain/RaidPrepModel.lua` · `Features/RaidPrepHud.lua` · `Api/Adapters/Unit.lua`)**:
  - 비전투(`OOC`) 전용 5/10/20/40인 영약(WoW Forever 자연의 영약 4종 포함)·음식·직업 버프·영혼석 일괄 점검(`/fs prep`), `READY_CHECK` 옵트인 자동 팝업(`social.prepAutoOnReadyCheck`), 전투 진입 시 자동 숨김, `UnitIsVisible`/유령/오프라인 Fail-Closed(원거리 공대원 허위 미도핑 고발 0건), 1클릭 `/ra`·`/p` 요약 전송(`SendChatSafe`, `|` 제거 및 UTF-8 안전 절단).
- **[S2] BiS & 던전 드랍 개인 '장비 사냥' 위시리스트 (`Domain/GearWishlistModel.lua` · `Features/GearWishlistModule.lua` · `TooltipEnhanceModule`)**:
  - 기존 BiS/던전 DB 100% 재활용(`/fs wish [add|del|list|clear]`), 툴팁 황금 배지(`★ 장비 사냥 목표`), 본인 획득(`CHAT_MSG_LOOT`) 엄격 판별(파티원 획득·입찰/차비 제외) 후 달성 축하 알림.
- **[S3] 보스 공략 1클릭 공대 브리핑 & 역할별(탱/힐/딜) 필터 (`Domain/BossBriefingModel.lua` · `DungeonBrowserPage`)**:
  - 탱커·힐러·딜러·전체 역할별 핵심 요약 추출 및 5초 스팸 방지 쿨다운 적용 `/ra`·`/p` 1클릭 전송(`/fs brief [tank|healer|dps|all]`).
- **[S4] 어군 추적기 피벗 → 실전 낚시 2.0 (`Domain/FishingCycleModel.lua` · `Api/Adapters/Fishing.lua` · `Secure/FishingCastButton.lua` · `FishingCardHud`)**:
  - 실시간 불가한 `fishingPoolHoverAlert` 기본값을 `false`(옵트인)로 피벗하고, 서버 시계 기반 황금 어종 실시간 타이머(`밤비늘 도미`·`겨울 오징어`·`햇살비늘 연어`/`여름 농어`, `/fs fish cycle`), `UIParent` 직속 `SecureActionButton` 조개·표류 상자 1클릭 개봉(`SyncExtraOpenButton` 12.1 `C_Secrets` & `GetEffectiveScale` 안전 보정), `cvarRestoreJournal` 크래시 안전 Soft-Target 프리셋(`/fs fish softtarget`) 추가.
- **[A1] 파티원 위치 & 인던 입구 도착 예상시간("어디?") (`Domain/PartyStatusModel.lua` · `Api/Adapters/Map.lua` · `PartyStatusHud`)**:
  - `/fs where`로 파티/공대원별 현재 지역·인던 내부 여부(`UIMapType.Dungeon`)·입구 거리(m)·도착 ETA 계산(타 지역 ETA 미날조).
- **[A2] 스마트 부캐 우편 자동 분류 발송 (`Domain/MailboxModel.lua` · `Api/Adapters/Social.lua` · `MailboxModule`)**:
  - `/fs mail route <분류> <캐릭터명>` · `/fs mail send` (최대 12칸/배치, `SendMailFrame` 열림 필수 검증으로 포션 섭취·착귀 장착 사고 원천 차단, `isBound == false`·미잠금·비보호·비본인(-Realm 제거)·Postal 양보·발송 중 락 Fail-Closed 강제).
- **[A3] 인던/레이드 내부 번호 동선 & `ENCOUNTER_END` 자동 체크 (`Domain/DungeonRouteModel.lua` · `DungeonBrowserPage`)**:
  - 지하 심굴·하이잘 정상·오닉시아 추천 동선 안내 및 12.1 `C_Secrets` 안전 처치 자동 체크.
- **[A4] 1.60.1 12월 중순 핫픽스 · 자연의 영약 4종(#274273~274276) · 유연한 자연의 정수(#274030) · 인던퀘 분리 자동수락 (`Pack_balance_1601.lua` · `ConsumablesModel` · `QuestAutomation`)**:
  - 필드 `autoAccept`와 독립된 `quest.autoAcceptDungeon` 토글 + `IsShiftDownState()` Fail-Closed 우회.
- **[B1] WoW 포에버 수집 도서 트래커 (`Domain/LoreBooksModel.lua` · `Features/LoreBooksModule.lua` · `WorldMapOverlay`)**:
  - 검증된 `ForeverSuite_Data_Atlas` 도서관 책 40권 연동 + `ITEM_TEXT_BEGIN` 자동 완독 기록 + `/fs books` + 옵트인 월드맵 핀(`RareScanner:ShouldYieldRarePins()` 자동 양보).
- **[B2] 상인 화폐 부족분 판별 & 가방 핵심 재료 상시 카운터 HUD (`Domain/MerchantModel.lua` · `MerchantModule` · `Features/BagWatchHud.lua`)**:
  - 상점 퀵바 `구매확인` 버튼(Fail-Closed 확장 화폐 검증) 및 `BAG_UPDATE_DELAYED` 기반 초경량 재료 카운터(`/fs watchbar`).

## [7.0.0] - 2026-12-13

### Ecosystem Benchmark Adoption Release (`A1 ~ A10`, 4 Waves · 77/77 Lua + 35/35 Rust Tests PASS)
- **[A1] BiS → Auctionator 원클릭 경매 검색 & 제작 수익 계산기 (`Domain/CraftingProfitModel.lua` · `BiSBrowserPage` · `ProfessionPage`)**:
  - `BiSBrowserPage` 상세 하단에 `경매 검색` 버튼 추가(BoE/거래 가능 장비만 Auctionator 쇼핑리스트 전송, 귀속 장비 Fail-Closed 차단).
  - `ProfessionPage` 시세·수익 탭에 `제작수익` 모드 추가(Classic/Forever 핵심 24종 레시피, 경매장 수수료 5% 공제, 시세 누락·비정상 재료 Fail-Closed 및 `C_Secrets` 경계 필터링).
- **[A2] 원클릭 소모품 바 & 중복 섭취 방지 잠금 (`Domain/ConsumablesModel.lua` · `Secure/ConsumablesBarFactory.lua` · `Features/ConsumablesBarHud.lua`)**:
  - UIParent 직접 부모 6슬롯 `SecureActionButtonTemplate` 바(`/fs consumes [list]`), 활성 버프(잔여 > 5분) 자동 잠금(`ACTIVE_LOCKED` · 속성 해제 + 녹색 체크), 전투 중 `CombatQueue:RunOrDefer` OOC 지연 적용.
- **[A3] 인던 5/시간 · 30/24시간 락아웃 카운터 & 러닝 리포트 (`Domain/InstanceLogModel.lua` · `Features/InstanceTrackerModule.lua` · `DungeonBrowserPage`)**:
  - 5인 던전 슬라이딩 윈도우 1시간(5회)/24시간(30회) 카운터 + 50런 링 버퍼 저장(`/fs instances`), `DungeonBrowserPage` 리포트 탭 실시간 배지 연동, 임계 접근 시(4/5 · 25/30) 경고 알림.
- **[A4] 퀘스트 지도 집중 필터 & 추적기 호버 하이라이트 (`Domain/WorldMapModel.lua` · `WorldMapOverlay` · `QuestTrackerView`)**:
  - 단일 퀘스트 집중 필터(`/fs quest focus` · 상세 카드 `지도 집중` 버튼) 및 추적기 항목 마우스오버 시 월드맵 핀 실시간 강조(`priority=100, size=22`).
- **[A5] 레벨업(Ding!) 신규 해금 스킬·교관 비용 자동 알림 (`Domain/SpellRankModel.lua` · `SpellRankAuditModule`)**:
  - `PLAYER_LEVEL_UP` 시 현재 직업·레벨의 미습득 신규 스킬 목록과 총 상급자 훈련 비용 자동 안내.
- **[A6] 27개 전문화 가중치 툴팁 업그레이드 평가 (`Domain/BiSBrowserModel.lua` · `TooltipModel` · `TooltipEnhanceModule`)**:
  - 9직업×3전문화(27스펙) 가중치 기반 `▲ 전문화 +N% (등급)` 툴팁 표시(스탯 부재 시 Zero Fabricated Status `nil` 처리).
- **[A7] 부캐 휴식 경험치(%) · 새 우편 대시보드 & 툴팁 부캐 보유량 (`Domain/AltInventoryModel.lua` · `Utilities/{Gdkp,Render}` · `TooltipEnhanceModule`)**:
  - 오프라인 경과 시간 기반 휴식 경험치 추정(여관 5%/8h · 야외 5%/32h, 최대 150% 상한, Lv 60 `nil`), 새 우편 배지 및 Syndicator 미설치 시 자체 `altLedger` 기반 타 부캐 보유량 툴팁 표시(`requireOtherAlt`).
- **[A8] 월드버프 쿨다운 타이머 (`Domain/WorldBuffModel.lua` · `Features/WorldBuffModule.lua` · `HomePage`)**:
  - 오닉시아(6h)·네파리안(8h)·대족장(3h)·잔달라 외침 감지(`/fs wbuffs` · 홈 대시보드 요약), 인던/레이드 내부 보스 전투 외침 차단(`IN_INSTANCE`), `NovaWorldBuffs` 자동 양보.
- **[A9] FarmHud Lite 채집 미니맵 오버레이 (`Features/FishingPoolRadar.lua`)**:
  - 비전투 화면 중앙 반투명 미니맵 오버레이(`/fs farmhud`), 전투 진입(`PLAYER_REGEN_DISABLED`) 및 `FarmHud` 애드온 감지 시 원위치 자동 복원(`mouseEnabled=false`/`alpha=0` 무손실 스냅샷).
- **[A10] 파티 클릭-캐스팅 & 인게임 1.60.1 패치노트 (`Domain/PartyGridModel.lua` · `Secure/PartyUnitButtonFactory.lua` · `PartyGridHud` · `HomePage`)**:
  - 옵트인(기본 OFF) OOC 클릭-캐스팅(`/fs pg clickcast`, 좌클릭 타겟팅 절대 보호, `Clique`/`Clicked`/`Cell` 자동 양보) 및 홈 대시보드 패치노트 버튼(`/fs patch`).

## [6.20.1] - 2026-12-13

### BiS & ItemCatalog DB Quality Cleanup (`slotOnlyAcq 749->0`, `1,664` Sources Recovered, `764` Dummies Stripped)
- **BiS 획득처 부위명 오분류 749건 완전 제거 (`tools/fsx/src/gj_compiler.rs`)**:
  - `dungeon_loot` 역조인 시 부위명만 들어 있던 항목(`"다리"`, `"가슴"`, `"한손 장비"` 등 749건)을 필터링(`stripLeadingSlotPrefix` · `SLOT_ONLY_NOISE`)해 `[드랍]` 오분류를 `749 -> 0건`으로 정리했습니다.
- **BiS 실제 획득처 1,664건 추가 복원 (`698 -> 2,362개`, 3.4배 증가)**:
  - `ForeverSuite_Data_Profession` · `ForeverSuite_Data_Reward` · `dungeon_quest_rewards` 시드를 BiS 컴파일에 연결해 **`[제작]` 979건**, **`[상인]` 805건**(상인 판매·평판 교환·명예 PvP), **`[드랍]` 324건**(순수 던전·보스 드랍), **`[퀘스트]` 227건**, **`[월드드랍]` 27건**으로 정밀 재분류했습니다(예: `폭풍매듭 바지 #10010` → `제작(재봉술 185)`).
- **아이템 도감 블리자드 내부 더미 764건 제거 (`23,351 -> 22,587개`, 51 샤드)**:
  - `OLDRecruit's Belt`, `TEST`, `Monster -`, `[PH]`, `zzOLD` 등 미사용 내부 더미 764건을 필터링(`IsDummyDb2Name`, 참조 무결성 `0 missing catalog refs` 유지). `Test 72` 회귀 가드 보강(72 assertions).

## [6.20.0] - 2026-12-13

### Automatic Class-Fit & Level-Fit BiS Recommendations (`Test 73` PASS)
- **BiS 추천 장비 내 직업 · 내 레벨 자동 맞춤 기본 활성화 (`Domain/BiSBrowserModel.lua` · `Features/BiSBrowserPage.lua`)**:
  - `BiSBrowserPage` 진입 시 **`내 직업 맞춤` (`classOnly = true`)** 및 **`내 레벨 맞춤` (`levelOnly = true`)**을 기본 ON으로 적용해, 현재 캐릭터의 직업과 레벨에 바로 맞는 장비가 최우선으로 표시됩니다.
  - **9개 직업 전체 장비·무기·성물·Lv 40 방어구 해금 정밀 판별 (`CanClassUseEquipment` · `IsRecommendedForClass`)**:
    - 전사/성기사 Lv 40 미만 `판금` 차단, 사냥꾼/주술사 Lv 40 미만 `사슬` 차단(`내 레벨 맞춤` 해제 시 Lv 60 엔드게임 판금/사슬 미리보기 허용).
    - 물리 직업(전사·도적·사냥꾼) 비-망토 `천` 및 순수 주문/지능 장신구·반지 제외, 순수 캐스터(마법사·흑마법사·사제) 근접/힘 전용 장비 제외, `성물`(성서·우상·토템) 직업별 Fail-Closed 잠금 및 실시간 `C_Item.GetItemInfoInstant` 연동(`classID=0` 폴백이 정적 `itemType`을 우회하던 버그 수정).
  - **현재 레벨 구간 자동 매칭 (`GetLevelWindow` · `MatchesLevelFilter` · `GetLevelBadge`)**:
    - Lv 1~59: `[현재 레벨 - 10 ~ 현재 레벨 + 3]` 구간 필터링(요구 레벨 초과 시 `Lv27(곧착용)` / `Lv55(부족)` 배지 표시, `reqLevel=0` 퀘스트 보상은 `itemLevel - 5` 폴백 휴리스틱 적용).
    - Lv 60 만렙: `Lv 50~60` 엔드게임 Pre-BiS & 레이드 BiS 구간 자동 필터링.
  - **UI & 상태바 동기화**: 상단 토글 3종(`내 직업 맞춤` · `내 레벨 맞춤` · `업그레이드만`) 재배치(`Test 19` 겹침 0건), 하단 상태바에 현재 직업·레벨 범위(`전사 · Lv.28(18~31)`) 또는 미확인 시 정직한 안내(`레벨 정보 미확인(전체)`) 표시.
  - 회귀 테스트 `v2/tests/73_bis_class_and_level_recommendations.lua` (2,591 assertions) 신설.

## [6.19.0] - 2026-12-12

### Full DB2 Item/BiS Expansion (BiS 4,016 & ItemCatalog 23,351) + BiS Source/Auction Check & Readability Overhaul (`Test 72` PASS)
- **도감·아이템·BiS DB 대규모 확장 (`tools/fsx/src/gj_compiler.rs` · `ForeverSuite_Data_BiS` · `ForeverSuite_Data_Items`)**:
  - **BiS DB 7배 확장 (`576 -> 4,016`개, 9 샤드)**: WoW Forever 1.60.1.71037 `BiSItemFacts315` (Lv 1~60 장비 3,588종 + 34개 한글 능력치) + `AcquisitionData` (111종 퀘스트 보상 매핑) + `Acquisitions408` (제작/획득처) + `dungeon_loot` 역조인을 통합 컴파일. 중복 `" · "` 획득처 문구 자동 제거, `bind`(`pickup`/`equip`/`none`) 및 `sourceKind`(`quest`/`dungeon`/`world`/`craft`/`vendor`) 정본 보존.
  - **전체 아이템 도감 DB 3.4배 확장 (`6,862 -> 23,351`개, 52 샤드)**: `ItemCatalogData315`의 유효(`metadataMissing=false`, `<UNUSED>`/`<NYI>` 제외) DB2 1.60.1.71037 전 아이템 병합(`fsx data audit` 181 샤드·45 서브팩·66,221행·0건 오류 검증, T1 공격대 수동팩 무손실 보존).
- **BiS 추천 장비 획득 방식·경매장 구매 가능 여부 체크 & 가독성 개선 (`Domain/BiSBrowserModel.lua` · `Api/Adapters/Item.lua` · `Features/BiSBrowserPage.lua`)**:
  - **획득처 배지 & 필터 5종**: `[퀘스트]` / `[드랍]` / `[월드드랍]` / `[제작]` / `[상인]` 배지 및 `전체 | 퀘스트 | 드랍 | 제작 | 경매 O ★` 필터 바 신설(복합 획득처 아이템은 제작·드랍 양쪽에서 검색 가능).
  - **경매장 구매 가능 여부 실시간 체크 (`[O]` / `[X]` / `[?]`)**: `GameAdapters.GetItemBindTypeSafe(itemID)`(Secret-safe, 미캐시 항목 최대 3회 재조회 상한)로 클라이언트 실귀속(`0=귀속없음, 1=획귀, 2=착귀, 3=사귀, 4=퀘스트`)을 1순위 권위로 판별하고, 정적 `bind` 및 `Auctionator` 실시간 시세와 결합(근거 부재 시 `경매 ?` 유지 — Zero Fabricated Status).
  - **가독성 개편**: 좌측 행 1줄(`[배지] 아이템명`) + 2줄(`[부위·Lv] · ★경매 O(시세) / 경매 X · 정제 획득처`), 우측 상세 카드 구조화 섹션(`■ 획득 방식` · `■ 경매장 구매` · `■ 획득처` · `■ 기본 정보` · `■ 핵심 능력치` 다중 불릿 줄바꿈), `Test 19` 5개 필터 픽셀 겹침 0건 및 `Test 72` (68 assertions) 신설.

## [6.18.0] - 2026-12-12

### Dedicated Gold Farming Guide Page (Level-Aware Routes) & Live AH Fish/Material Price Rankings (`Test 70~71` PASS)
- **생활 · 경제 전용 `골드 파밍` 허브 페이지 신설 (`Domain/GoldGuideModel.lua` · `Features/GoldGuidePage.lua`, `/fs gold` · `/fs money`)**:
  - `CommandHub` 좌측 레일 `생활 · 경제` 그룹에 `골드 파밍` 등록(총 13페이지, `Test 19` UI 겹침·클리핑 0건 검증).
  - **내 레벨 추천 (`recommend`)**: 현재 캐릭터 레벨(`UnitLevel`)과 진영(`Alliance`/`Horde`)을 자동 감지해 5단계 레벨 구간(`1~20` · `21~35` · `36~45` · `46~55` · `56~60`) 25개 검증 루트를 실시간 `Auctionator` 경매가 순으로 정렬하고, 클릭 1번으로 `/way` 3D 화살표 길안내 및 툴팁 핵심 품목 시세·20개 묶음 가격 제공.
  - **말(탈것) 골드 목표 계산**: Lv 40 미만은 `40말 100g`, Lv 40 이상은 `60말 1,000g` 자동 목표(90g/900g 할인 포함 순환), 남은 골드 및 핵심 아이템 기준 말까지 필요 개수(천 단위 콤마 포맷, 미스캔/nil 골드 시 `0c` 미날조).
  - **비싼 물고기 · 비싼 재료 올인원 탭**: `시세만`, `내 숙련만`, `보유만`, 11개 재료 분류 필터, 전투 중 `IN_COMBAT` Fail-Closed 차단 및 `CombatQueue` 전투 종료 후 자동 갱신.
- **경매가 비싼 물고기·재료 시세 랭킹 전방위 통합 (`Domain/MarketRankModel.lua` · `Bridges/Auctionator.lua`)**:
  - `Bridges/Auctionator.lua`: `GetAuctionAge(itemID)`(스캔 경과 일수, 일시 `pcall` 오류 미캐싱) 및 `IsReady()` 추가.
  - `Features/ProfessionPage.lua`: `시세 랭킹` 서브탭 신설(`/fs market [fish|mat|<분류>]`) 및 `재료·은행` 탭 `[비싼 순*]` 정렬 + `lastFilteredMaterials` 1:1 동기화.
  - `Features/CodexPage.lua`: `낚시` 도감 탭 `비싼 순 ★ | 숙련 순 | 지역 순` + `내 숙련 가능만` · `시세만` 서브바 및 실시간 경매가 표시.
  - `Features/FishingCardHud.lua`: 기존 오타/띄어쓰기 어종(`불지느러미 퉁돔`·`밤비늘 퉁돔`·`겨울오징어`·`하얀비늘 연어`) 시세 누락 수정, 현재 지역 물고기 퀘스트 우선 → 경매가 비싼 순 중복 제거 자동 정렬, 헤더 `시세` 버튼 및 `/fs fish rank` 추가.
  - 회귀 테스트 `v2/tests/70_market_rank_fish_and_materials.lua` (93 assertions) 및 `v2/tests/71_gold_farming_guide_page.lua` (156 assertions) 신설.

## [6.17.5] - 2026-12-08

### Combat Cooldown HUD, Healer Range HUD, Shaman Totem Secret Persistence & Threat Sync (`Test 69` PASS)
- **주요 쿨다운 추적 HUD (`skillCooldownHud`) 전투 중 `C_Secrets` 유지 & 바인딩 누수 제거**:
  - `Api/Adapters/Spell.lua`: `GetSpellCooldownSafe()`가 평문 반환 시 기존 3-값 계약을 100% 유지하면서, 전투 중 `startTime`/`duration`이 Secret Value일 때 `(nil, nil, isEnabled, true, activeHint)`를 반환하도록 보강.
  - `Features/ProcCooldownHud.lua` · `Features/Boot/Events.lua`: 비전투 선행 쿨기 및 전투 중 `UNIT_SPELLCAST_SUCCEEDED`로 시전한 쿨기를 `C_DurationUtil.CreateDurationTextBinding` 네이티브 카운트다운으로 유지(미시전 주문 가짜 표시 0건), 0.25초 중복 바인딩 제거 및 순수 네이티브 바인딩 시 폴링 티커 정지(`0% idle CPU`), 전투 시작/종료 즉시 동기화.
- **대상 사거리 HUD (`rangeHud`) 힐러 아군 사거리 지원 & `nil` 오판 수정**:
  - `Api/Adapters/Spell.lua`: `IsSpellInRangeSafe()`가 `nil`을 `false`로 강제 변환해 `"사거리 밖 X"` 오표시하던 버그 수정.
  - `Api/Adapters/Unit.lua` · `Features/CombatHudPack.lua`: `IsTargetHostileSafe()` + 직업별 적대/우호(치유) 후보 주문 목록(`CLASS_HOSTILE_RANGE_SPELLS` / `CLASS_FRIENDLY_RANGE_SPELLS`)을 분리해 성직자(사제·성기사) 등 힐러가 전투 중 아군을 타겟팅할 때 `"치유 사거리 내 V"` / `"치유 사거리 밖 X"`를 정확히 표시.
- **주술사 토템 바 & 위협 수준 미터기 보강**:
  - `Api/Adapters/Unit.lua` · `Domain/CombatAlertModel.lua` · `Features/CombatAssistHud.lua`: 전투 중 `GetTotemInfo` 시간값이 Secret Value여도 활성 토템을 `"불 활성"` 등으로 유지하고 불필요한 1.0초 티커 정지.
  - `Features/ThreatMeterHud.lua` · `Features/Boot/Events.lua`: `Refresh(inCombatOverride)` 추가로 `PLAYER_REGEN_DISABLED` 직후 깜빡임 제거 및 전투 중 `PLAYER_TARGET_CHANGED` 즉시 갱신.
  - 회귀 테스트 `v2/tests/69_combat_cooldown_range_totem_threat_fixes.lua` 신설.

## [6.17.4] - 2026-12-08

### Combat Short Buff HUD & CombatAssistHud 12.1 `C_Secrets` Persistence Fix (`Test 68` PASS)
- **단기 버프 만료 HUD (`shortBuffHud`) 전투 진입 소실 수정**:
  - `Api/Adapters/Aura.lua`: `GetPlayerHelpfulAuras()`가 전투 중 `duration`/`expirationTime`이 12.1 Secret Value로 마스킹되어도 `auraInstanceID` + `durationSecret` + `C_UnitAuras.GetAuraDuration` 존재 여부(`hasDuration`)를 유지하도록 보강하고, 중간 슬롯이 `UNAVAILABLE`일 때 루프 조기 종료(`break`) 대신 건너뛰기 처리.
  - `Domain/CombatHudModel.lua` · `Features/CombatHudPack.lua` · `Features/Boot/Events.lua`: 단기/장기 버프 인스턴스 캐시와 장기 버프 패턴 필터(`IsLikelyLongBuff`)로 전투 중 단기 버프(`신의 권능: 보호막`·`소생`·`소실` 등) 및 만료 직전(≤30초) 버프를 유지하고, `C_DurationUtil.CreateDurationTextBinding` 중복 바인딩 방지 및 순수 네이티브 바인딩 시 0.25초 Lua 폴링 정지(`0% idle CPU`), `PLAYER_REGEN_DISABLED`/`ENABLED` 즉시 동기화 추가.
- **전투·버프 보조 바 (`CombatAssistHud`) 12.1 Secret-safe 저체력 경고 & 전투 중 버프 누락 옵션**:
  - `Domain/CombatAlertModel.lua` · `Features/CombatAssistHud.lua`: 전투 중 `UnitHealth("player")`가 Secret Value여도 `C_CurveUtil` + `UnitHealthPercent` 기반 `lowHpSecretWrap`으로 생명력 ≤30% 생존 경고가 정상 표시되도록 보강(사망/유령 시 차단).
  - `Features/Boot/Schemas.lua`: `combat.buffReminderInCombat` 설정(기본 OFF) 추가 — 활성화 시 전투 중에도 성직자 `신의 권능: 인내`·`내면의 열정` 등 자가 버프 누락 경고 유지(Secret 시 `AURA_UNAVAILABLE` Fail-Closed).
  - 회귀 테스트 `v2/tests/68_combat_shortbuff_and_assist_secret_safety.lua` (31 assertions) 신설.

## [6.17.3] - 2026-12-07

### Windows 1-Click Installer: Optional First-Time Clean Install (Backup & Remove Third-Party AddOns)
- **타사 애드온 감지 시 선택적 단독 클린 설치 (`tools/win-sfx-stub/src/main.rs`)**:
  - `Interface\AddOns`에 타사 애드온이 감지될 때만 1회 선택 메뉴 표시: `[1] 기존 타사 애드온 모두 백업 후 삭제하고 ForeverSuite만 단독 클린 설치 (Enter 기본 · 최초 설치 권장)` / `[2] 기존 타사 애드온 유지하고 ForeverSuite만 설치·업데이트`.
  - 이미 ForeverSuite만 설치된 이후 업데이트에서는 묻지 않고 바로 설치 진행.
  - `[1]` 선택(또는 `--clean-addons`) 시 삭제 전 `~/.foreversuite/backups/third_party_backup_*`에 통째로 사전 백업 + 실패/중단 시 `SwapJournal` 자동 원복 + `Blizzard_*` 기본 폴더 절대 보호. (`win-sfx-stub` Rust 테스트 **9/9 PASS**)

## [6.17.2] - 2026-12-07

### Windows 1-Click Installer Clean-Upgrade & Old Installer Auto-Cleanup (`win-sfx-stub` 8/8 Rust Tests PASS)
- **이전 ForeverSuite 잔여 애드온 폴더 완전 삭제**: `tools/win-sfx-stub/src/main.rs`가 현재 15개 `EXPECTED_ADDONS`뿐 아니라 구버전에 남아있던 모든 `ForeverSuite_*` 잔여 폴더까지 안전하게 파킹 → 스왑 성공 시 완전 삭제(실패/중단 저널 복구 시 100% 원복, 타사 애드온·`WTF` 100% 보존).
- **이전 다운로드 설치 파일 자동 정리**: 설치 성공 직후 현재 실행 중인 자기 자신을 제외하고 같은 폴더(`다운로드` 등)에 쌓여있던 구버전 `ForeverSuite-Setup-Windows*.exe` / `ForeverSuite-Windows-v*.zip` 및 `.sha256` 파일을 자동 삭제하고 확보 용량(MB)을 안내.

## [6.17.1] - 2026-12-07

### Full Code Review Hardening (`v6.16.0`~`v6.17.0` Multi-Family Audit: 7 P1 + 9 P2 Fixes · Test 67 PASS)
- **WoW 12.1 Secret Value & 런타임 하드닝**:
  - `Bridges/DamageMeterBridge.lua` · `Bridges/EncounterTimelineBridge.lua`: Secret Value truthiness 오류를 유발할 수 있는 `or` 체이닝 제거(명시적 후보 키 순회 + `IsSecret()` 선검사) 및 `startTime` 없는 순수 `duration` 폴백 차단.
  - `Features/ProcCooldownHud.lua`: `GetWeaponEnchantInfo()` 만료시간(`mhExp`/`ohExp`) 산술 전 `IsSecret()` 가드 보강, `/fs proc list | remove | clear` 관리 명령어 완비.
  - `Features/PartyGridHud.lua` · `Api/Adapters/Unit.lua` · `Secure/PartyUnitButtonFactory.lua`: 예정 치유 0.10초 스로틀에 유닛별 트레일링 플러시 추가(치유 종료 잔상 방지), 계산기 일시 실패 시 레거시 자동 폴백 + `PLAYER_ENTERING_WORLD` 능력치 캐시 초기화, `isSecretFn` Fail-Closed 강화.
- **기능 정확도 & HUD 완성도**:
  - `Features/LedgerPage.lua`: `gphCoinBaseline` 도입으로 `[GPH 초기화]` 이후 이전 세션 현금 수익 누수 완전 차단, 한글/영문 획득 문자열(`받았습니다`/`You receive item`/`x2.`) 파싱 확장, 직업용품 서브클래스 분리(옷감→루팅, 약초·광석·가죽·원소→채집).
  - `Domain/TooltipModel.lua` · `Features/TooltipEnhanceModule.lua`: 방패(전사·성기사·주술사)·성물(성서/우상/토템)·원거리 무기(마법봉/활·총·투척)·40레벨 미만 판금/사슬 제한 추가 및 착용 장비 스냅샷 캐싱(`PLAYER_EQUIPMENT_CHANGED`/`UNIT_INVENTORY_CHANGED` 무효화).
  - `Features/CombatAssistHud.lua`: 주술사 경량 토템 표시 활성 전용 1.0초 카운트다운 티커(비활성 시 즉시 정지, 유휴 CPU 0%) 및 사냥꾼 펫 아이콘 표시 시 라벨 X 오프셋(`+10px`)·폭(`268px`) 보정.
  - `Features/DungeonBrowserPage.lua` · `Domain/DungeonBrowserModel.lua` · `Features/QuestTrackerView.lua`: 던전 병합 데이터 메모이제이션, 보스/입구 병합 키 일치성 보강, `UNIT_AURA("player")` 침낭/XP 버프 배지 변경 감지 경량 갱신.
  - 회귀 테스트 `v2/tests/67_v6171_code_review_hardening.lua` 신설.

## [6.7.1] - 2026-12-03

### Frontier Audit Hardening (`Claude Opus 5.5` + `Codex GPT-6.2 Sol` 1 Blocker + 9 Major Fixes)
- **설정·월드맵 정합성**: `Schemas.lua` `ui.worldMapPreset` 타입을 `choice` → `enum`으로 수정해 설정 화면 정상 렌더링 복원; `WorldMapModel.AllowsPinKindForPreset`을 프리셋-카테고리 교집합으로 엄격화하고 `SetPreset` 시 `activeCategory="all"` 자동 초기화; `WorldMapAdapter:RenderNativeReveal` 캐시 키를 정렬된 탐험 ID 집합 + 데이터 epoch로 확장.
- **`/fs ranks` 비동기·보안 하드닝**: `Api/Adapters/Spell.lua` `GetCursorInfo()` 반환 `pType`/`pSpellID` 모두 `IsSecret` Fail-Closed 선검사; `SpellRankModel.ClassifyUpgradeBatchStatus`에서 즉시+대기 혼합 배치를 `PENDING`으로 정확 분류; `SpellRankAuditModule`에서 슬롯 재시도·동기 성공 시 구 타이머 즉시 무효화, `OnCombatStart`의 무관한 유저 커서 오삭제 제거, 창 미생성 시 불필요한 `ComputeTrainingCostSummary` 지연.
- **Rust 컴파일러·퀘스트 토스트 하드닝**: `gj_compiler.rs` 3필드 `{sid,lv,cost},` 행 파싱 및 `TrainingPrices218.lua` 0행 Fail-Closed 오류 처리, `dungeon_quest_rewards` 보상 출처 ID(`rewSourceId`)와 태그 조회 일치, `Events.lua` `PLAYER_ENTERING_WORLD` 선행 가방 프라이밍 추가.

## [6.7.0] - 2026-12-03

### GodJohnson 6.12 Upstream DB (`training_prices` 1,401 · `dungeon_quest_rewards` 222), `/fs ranks` Async Verification & Expected Gold, and Quest-Starter Loot Toast (`Test 43` · `fsx data audit` 45,744 rows PASS)
- **업스트림 `GodJohnson-6.12.zip` 컴파일 & 2대 신규 LoD 팩 추가 (`compile-gj`: 41 서브팩 · 130 샤드 · 45,970 엔트리 / `fsx data audit`: 134 파일 · 45,744행 0이슈)**:
  - `tools/fsx/src/gj_compiler.rs`: `TrainingPrices218.lua`를 Lua 실행 없이 순수 Rust 리터럴 파서(`extract_training_prices_rows`)로 안전 추출해 `ForeverSuite_Data_Atlas`에 `training_prices`(1,401행) 추가; `DungeonQuestDetails219.lua`에서 연쇄 최종 반납 퀘스트 및 `[선택]`/`[지급]` 보상 카탈로그 `dungeon_quest_rewards`(222행)를 `ForeverSuite_Data_Dungeon`에 추가.
  - 전 15개 애드온 `.toc` · `manifest.lua` · `Media.lua` `6.7.0` 록스텝 동기화.
- **`/fs ranks` 비동기 `ACTIONBAR_SLOT_CHANGED` 검증 상태머신 & 상급자 예상 골드 계산**:
  - `Api/Adapters/Spell.lua` + `Domain/SpellRankModel.lua` + `Features/SpellRankAuditModule.lua` + `Features/Boot/Events.lua`: `GetCursorInfo()` 4번째 반환값 `spellID` 런타임 검증(`PICKUP_MISMATCH` Fail-Closed), 서버 비동기 지연 시 `PENDING_VERIFY` → `ACTIONBAR_SLOT_CHANGED` 확인(`VERIFIED`) / 세대 토큰(ABA 방지) 1.0초 타임아웃(`VERIFY_TIMEOUT`) / 전투 진입(`PLAYER_REGEN_DISABLED`) 즉시 중단(`COMBAT_ABORTED` + `ClearCursorSafe()`), 배치 상태 명시 구분(`NOOP`/`SUCCESS`/`PENDING`/`PARTIAL`/`FAILED`), 및 `training_prices` 기반 미습득 상급자 스킬 예상 골드 표시(누락 시 가짜 `0g` 금지).
- **퀘스트 시작 아이템 획득 토스트 · 알림음 & 던전 퀘스트 `[선택]`/`[지급]` 보상 연동**:
  - `Features/QuestExtraModule.lua` + `Features/Boot/Schemas.lua` + `Features/Boot/Events.lua`: `quest.starterLootAlert`(기본 ON) — 로그인 2초 프라이밍(스팸 방지), 진영·완료/수락 중 필터, 세션 dedupe 적용.
  - `Features/DungeonBrowserPage.lua`: 던전 퀘스트 탭에 O(1) 캐시된 `dungeon_quest_rewards`(`[선택]`/`[지급]` 보상 요약 및 최종 연쇄 퀘스트) 연동 및 `tests/43_v67_gj612_ranks_async_gold_starter_toast.lua` 회귀 테스트 신설.

## [6.6.0] - 2026-12-03

### Clean World Map v2 & Full Fog-of-War Reveal, `/fs ranks`, Tooltip P1 Perf Fix & 6 New GJ 6.8 DB Packs (`Test 41~42` · `fsx data audit` 44,121 rows PASS)
- **클린 월드맵 v2 & 안개 없는 전체 지도 기본 개방 (`WorldMapOverlay` · `WorldMapAdapter` · `WorldMapModel`, `Test 42`)**:
  - `Blizzard/WorldMapAdapter.lua`: Zero-Taint 네이티브 탐험 레이어(`PIN_FRAME_LEVEL_MAP_EXPLORATION`)에서 미탐험 45개 구역 타일(최대 128 서브타일)을 `alpha = 1.0` (`TRILINEAR`)로 직접 렌더해 블리자드 플레이어 화살표·비행 조련사·퀘스트·RareScanner 핀을 가리지 않고 전체 지도를 100% 선명 개방(`worldMapReveal` 기본 ON, 기존 프로파일 1회 자동 마이그레이션, `Leatrix_Maps` 감지 시 자동 양보).
  - `Features/WorldMapOverlay.lua` + `UI/Widgets/Controls.lua` + `Domain/WorldMapModel.lua`: 기본 접힘 `324×32px` 슬림 좌표 바 + `[필터 +]` 접이식 드로어(지도 가림 면적 87% 축소), 4종 1-클릭 프리셋(`퀘스트`[기본] · `던전·교통` · `마을NPC` · `핀숨김`), 배경·테두리 없는 투명 심볼 핀 `Widgets.MapPin`, 화면 반경 클러스터링(`ClusterScreenPins`) + 시각적 위계·포커스 페이드(`GetPinVisualSpec`) 도입.
- **낮은 등급 주문 점검 & 비전투 원클릭 최고 등급 교체 (`SpellRankAudit`, `/fs ranks`)**:
  - `Domain/SpellRankModel.lua`: 한국어(`12 레벨`/`4 등급`/`3단계`)·영문(`Rank 7`) 등급 파싱, 최고 등급 매핑, 의도적 다운랭크 제외 목록, 슬롯→바·버튼 라벨 순수 도메인 모델 신설.
  - `Api/Adapters/Spell.lua` + `tools/fsx/src/manifest.rs`: WoW 1.60.1 검증 `C_SpellBook` / `GetActionInfo` / `C_Spell.PickupSpell` / `PlaceAction` 어댑터 추가(전투 중 100% Fail-Closed `IN_COMBAT` 차단).
  - `Features/SpellRankAuditModule.lua` + `Features/CharacterDockPanel.lua` + `Features/CommandPalette.lua` + `Features/Boot/Slash.lua`: 독립 `L3_OVERLAY` 점검 창(ESC/`×` 닫기, 개별/일괄 교체, 제외 토글) 및 캐릭터 도크 스킬 탭·명령 팔레트·`/fs ranks` 연동.
- **툴팁 P1 성능 버그 수정, 프레임 분산 워밍 & 가방 퀘템/완료 정리 뱃지**:
  - `Features/TooltipEnhanceModule.lua` + `Domain/TooltipModel.lua`: `tooltipItemSources=false` 시 매 호버마다 10,103행 `item_translations`를 재구축하던 `_builtEpoch` 캐시 가드 버그 수정(`_indexesBuiltForEpoch`), 첫 아이템 호버 시 5개 LoD 팩 동기 로드를 `0.00s..0.20s` 프레임 분산 워밍으로 전환, 성서/가방 퀘템 용도(`반납·퀘스트 용도`) 및 모든 연계 퀘스트 완료 시 `★ 완료된 퀘스트 아이템 — 정리 가능` 툴팁 뱃지 자동 표시.
- **6대 신규 GJ 6.8 DB 팩 컴파일 + `manifest.lua` 자동 동기화 (`compile-gj`: `125` 샤드 · `44,347` 엔트리 = GJ `124` 샤드 `44,079`행 + `media_assets` `268` 에셋 / `fsx data audit`: `129` `Pack_*.lua` 파일 · `44,121`행 = `44,347 - 268 + 42` / DataPack ZIP `134` 파일 = `124` 샤드 + `10` `.toc`)**:
  - `tools/fsx/src/gj_compiler.rs`: `dungeon_entrances`(37건, 스트라솔름 후문·놈리건 뒷문·울다만 후문 등), `prof_specializations`(11건), `class_set_upgrades`(114건, T0.5), `item_sets`(541세트), `bag_quest_items`(647건), `completed_quest_items`(1,612건) 추출 추가 및 `ForeverSuite_Data/manifest.lua` 39팩 레지스트리 자동 동기화.
  - `CodexPage`(16탭)·`ProfessionPage`(`전문화` 탭)·`DungeonBrowserPage`(`입구` 탭)·`CommandPalette` 전면 연동 및 `tests/41_v66_spellrank_tooltip_and_new_db_packs.lua` 회귀 테스트 신설.

## [6.5.9] - 2026-12-02

### GodJohnson 6.8 Upstream DB Upgrade, +329 Late-Game Class Quests & 10K Korean Item Translations (`Test 40` · `fsx data audit` 41,159 rows PASS)
- **업스트림 DB `GodJohnson-6.8.zip` 전면 재컴파일 (`compile-gj`: `114` 샤드 · `41,385` 엔트리 = GJ 데이터 `113` 샤드 `41,117`행 + `media_assets` `268` 에셋 / `fsx data audit`: `118` `Pack_*.lua` 파일 · `41,159`행 = GJ `113` 샤드 `41,117`행 + 큐레이션 `Pack_fishing` `42`행)**:
  - `tools/fsx/src/gj_compiler.rs`: `ClassQuestLateData354.lua` 통합으로 후반부·학카르 신전·포에버 전용 직업 퀘스트 **329건** 추가(`class_quests` `625 → 954`행, `<UNUSED>/<NYI>` 0건 유지), `englishName354` 보존 및 `MapPins` 빈 제목 폴백 경로 연결.
  - `ForeverSuite_Data_Items`: 확장된 `ItemTranslation445.lua` 컴파일로 한국어 아이템·툴팁 번역 사전 **`116 → 10,103`행**(`+9,987`건) 대폭 확장, `item_catalog` `6,862`행 · `dungeon_loot` `5,357`행 · `quest_routes` `542`행 갱신.
  - `ForeverSuite_Data_Reward`: `ItemTranslation445.lua` 연동 및 정확한 UTF-8 코드포인트 한글 범위 판별(`U+AC00..U+D7A3`, `U+3131..U+318E`)로 악센트·리거처(`é`/`’`/`ﬀ`) 포함 영문 보상까지 한글화 폴백 + 원문 `altName` 보존.
  - `ForeverSuite_Media_Assets`: GJ 6.8 기준 미사용 구형 `Dungeon4130` 장식 커버(`.tga`/`.blp`) 정리(`310 → 268` 에셋)로 불필요 용량 절감.
- **클라이언트 빌드·버전 매니페스트 1:1 동기화**:
  - `ForeverSuite_Data/manifest.lua`: `builtForBuild` `71037 → 71139`(실클라 `1.60.1.71139`), `upstreamSource` `GodJohnson-6.8`, `version` `6.5.9` 동기화 및 전 15개 애드온 `.toc` `6.5.9` 록스텝 검증.
  - `tests/40_db_integrity_and_cross_verification.lua`: v6.5.9 DB 업그레이드·매니페스트 회귀 검증 추가.

## [6.5.8] - 2026-11-29

### Dummy Class Quest Purge, 15-TOC Version Lockstep & Memoized Live Item Fallbacks
- `tools/fsx/src/gj_compiler.rs` + `ForeverSuite_Data_Atlas`: `<UNUSED>`/`<NYI>` 블리자드 더미 직업 퀘스트 13건 제거 및 전 15개 애드온 `.toc` 버전 록스텝 Fail-Closed 감사 추가.
- `Api/Adapters/Item.lua` + `BiSBrowserPage` / `CodexPage` / `DungeonBrowserPage`: 빈 아이콘·영문 전용 아이템명 대상 메모이즈드 실시간 클라이언트(`C_Item.GetItemInfoInstant` / `C_Item.GetItemInfo`) 폴백 및 `DbIntegrityAuditor` 정밀도 보강.

## [6.5.7] - 2026-11-29

### 5-Vector DB Integrity Overhaul, Korean MapPins Titles & `/fsdb verify` Live Auditor
- `tools/fsx/src/gj_compiler.rs` + `.github/workflows/ci.yml`: `fsx data audit` CI 게이트 도입, `MapPins` 한국어 제목 추출(`3,671/3,708`), `item_catalog` 전수 참조 병합.
- `Features/DbIntegrityAuditor.lua` + `tests/40_db_integrity_and_cross_verification.lua`: 인게임 Zero-Taint 교차 검증 명령(`/fsdb verify`) 및 40번 통합 DB 회귀 테스트 신설.

## [6.5.6] - 2026-11-29

### Quest Tracker Readability & Combat Fade Lock
- `Features/QuestTrackerView.lua`: 고대비 스크림, 실시간 `OUTLINE` 동기화, 전투 중 `0.48` 페이드 통일 및 상단 `pinTop` 고정.

## [6.5.5] - 2026-11-29

### ThreatMeterHud Relocation & Blizzard Overlap Guard Hardening
- `Features/ThreatMeterHud.lua` + `UI/HudLayout.lua`: `MinimapCluster`/`BuffFrame` 겹침 제거 및 블리자드 보호 영역 가드 보강.

## [6.5.4] - 2026-11-29

### Carbon UI/UX Deep Audit P0 & P1 Polish (`Test 39`, 39/39 PASS · Hardened `Test 19` 0 Collisions · Claude `BRIEF_PERFECT`)
- **캐릭터 정중앙 가림 해소 & HUD 충돌 전면 제거 (`P0-2`, `P0-3`, `P0-5`)**:
  - `Features/TooltipEnhanceModule.lua`: `ForeverSuiteTooltipAnchor` + `ForeverSuiteTargetQuestPill`("퀘스트 관련 대상" 박스) 기본 위치를 액션바 바로 위 우하단 여유 구역(`BOTTOM +140, 212`, 배지 `y=132..208`)으로 이동(기존 `CENTER +80, +24` 자동 마이그레이션). 6종 전 해상도에서 캐릭터 정중앙·액션바·채팅창·`RangeHud`·`ShortBuffHud`·`FishingCard` 충돌 0건.
  - `Features/ThreatMeterHud.lua` + `UI/HudLayout.lua`: 위협 미터를 폭 `184px` · `TOPRIGHT -200, -20`(미니맵 좌측 상단)으로 이동해 `TargetFrame` 정면 겹침 제거(기존 위치 자동 마이그레이션), `GetBlizzardProtectedRects()`에 `PlayerFrame`/`TargetFrame` 추가 및 `ResolveOverlaps()` 완전 탈출 점프 보강.
  - `Features/MailboxModule.lua` + `UI/Widgets/Controls.lua` + `Features/FishingCardHud.lua`: 우편함 바를 `MailFrame` 상단 앵커(+ 드래그 위치 보존), 알림 토스트를 `TOP 0, -18`로 분리해 상단 중앙 3중 겹침 해소, 낚시 행 클릭을 `NavigationHud:SetTarget`으로 수정.
- **명령 팔레트 크래시 · 월드맵 토글/Z-Order/핀 시인성 · 테마 · 추적기 · 모달 일관성 (`P0-1`, `P0-4`, `P1-1~P1-4`)**:
  - `Features/CommandPalette.lua`: 미존재 `OpenPage` 호출을 `CommandHub:JumpTo(pageId, { subTab, searchQuery, packId })`로 통합.
  - `Features/WorldMapOverlay.lua` + `UI/Draw.lua`: `안개밝힘`·`채집히트맵`·`펫히트맵` 토글 `ProfileStore` 양방향 동기화, `/fs`·`/fs k` 열림 시 핀·안개·히트맵 자동 억제, `_fsSurfaceRim` 스트라타 동기화, 진행(`★`)/완료(`?`) 배지 글리프 + 겹침 핀 `±13px` 팬아웃 + 카드 3행 `314px` 우측 끝 정렬.
  - `UI/Widgets/Inputs.lua` + `TextComposites.lua` + `Controls.lua`: 다크 테마 전환 시 `PillBar`/`FlowPillGroup` 선택 하이라이트 보존 및 `MiniButton` 표면 리스너 등록.
  - `Features/QuestTrackerView.lua`: 768p 가시 행을 14행+로 복원(`uiH - 366`)하고 목표 수량(`5/8`)을 `row._right`에 우측 고정 표시(`1/2/3` 오분리 가드 포함).
  - `UI/HudLayout.lua` + `Features/SetupWizard.lua` + `CharacterDockPanel.lua` + `MerchantModule.lua`: `HudEditBar` ESC 잠금 종료, `SetupWizard` 드래그·`×`·`:Close()`·`"default_kr"` 복원 수정, `CharacterDock` `×` 닫기, `MerchantQuickBar` `L2_WORKSPACE` 스트라타 & 드래그 위치 보존.

## [6.5.3] - 2026-11-29

### Westfall Boar Quest Tooltip Fix & WorldMap Active/Turn-In Quest Pins (`Test 38`, 38/38 PASS · Claude `BRIEF_PERFECT`)
- **몹 클릭·마우스오버 한국어 복합 종명 & 서버 확정 퀘스트 매칭 (`Test 38`, 54 assertions)**:
  - `Domain/TooltipModel.lua`: 한국어 복합 종명 정규화(`뿔엄니멧돼지` ↔ `뿔엄니 돼지 간`, 맨 종명 `돼지/늑대/거미/곰` 오탐 차단), 일반 진영 처치(`데피아즈단 약탈자` → `데피아즈단 처치`, 역할별 오탐 차단), 서버 툴팁 라인 우선 매칭(`tooltipQuestLines`) 추가.
  - `Api/Adapters/Unit.lua` + `Blizzard/TooltipAdapter.lua` + `tools/fsx/src/manifest.rs`: `C_TooltipInfo.GetUnit` 및 `TooltipDataProcessor` `data.lines` 추출 (`C_Secrets` 선검사 적용).
  - `Api/SafeAPI.lua`: `C_QuestLog.GetQuestObjectives` 빈 결과 시 클래식 `GetNumQuestLeaderBoards` / `GetQuestLogLeaderBoard` 폴백 추가.
  - `Features/TooltipEnhanceModule.lua` + `Features/Bootstrap.lua`: `ForeverSuiteTargetQuestPill`을 최대 3줄 동적 높이·금색 강조 바·화면 클램프·앵커 직접 부착 및 스케일 동기화로 업그레이드.
- **서부 몰락지대 및 전 지역 월드맵 진행 중(`★`)·완료 보고(`?`) 퀘스트 핀 & 스트라타 승격**:
  - `Api/Adapters/Map.lua`: `GameAdapters.GetActiveQuestPinsOnMap(mapID)` 추가 (`C_QuestLog.GetQuestsOnMap` + 블리자드 검증 웨이포인트 전용 폴백, 시작 NPC 팩 혼입 차단).
  - `Features/WorldMapOverlay.lua` + `Features/Boot/Events.lua`: 완료 보고 `?`(초록)·진행 중 `★`(파랑/금색)·미수락 `!`(노랑) 3종 핀 표시(동일 좌표 중복 병합, `22x22`, 최대 48개), `SyncMapStrata` 상위 스트라타/레벨(`DIALOG` / `+3000`) 승격으로 캔버스 가림 제거, 핀 클릭 시 `source="quest"` 슈퍼트랙 연동 + `dismissedQuestID` 초기화 + `SUPER_TRACKING_CHANGED` 캐시 무효화.

## [6.5.2] - 2026-11-29

### Real-Gameplay UX Upgrade: `km` Navigation, Map-Click/Coord Input, Center Tooltip Anchor, Top Threat Meter & Unit Quest Tooltip/Dingdong (`Test 35~37`, 37/37 PASS · Claude `NITS_ONLY`)
- **실제 지역 크기 기반 `km` 내비게이션 & 지도 클릭/좌표 입력 (`Test 35`, 23 assertions)**:
  - `Api/Adapters/Map.lua` + `Domain/NavigationModel.lua` + `Features/NavigationHud.lua`: Blizzard `C_Map.GetMapWorldSize` / `C_Map.GetWorldPosFromMapPos` 기반 실제 `km` 거리(`1.25 km` / `0.38 km`, 설정 `ui.navDistanceUnit`: `km` / `m·km 자동` / `좌표 단위`) 및 `12m` 도착 반경 적용.
  - `Blizzard/WorldMapAdapter.lua` + `Features/WorldMapOverlay.lua` + `Features/Boot/Events.lua` + `Api/SafeAPI.lua` + `Features/CorpseGuideModule.lua`: 블리자드 기본 핀(`Ctrl+좌클릭`, `USER_WAYPOINT_UPDATED`) 양방향 자동 내비 연동(부활 후 원 핀 소유권 비탈취 복원 포함), 설정 가능한 지도 클릭 단축키(`Alt+좌클릭` / `Shift+좌클릭` / 끄기), 월드맵 오버레이 내 **좌표 입력 바(`[좌표]` + `[이동]` + `[해제]` + `[핀찍기]`)** 추가.
- **대상 툴팁 화면 중앙 자유 배치 & 어그로 미터기 상단 자유 배치 (`Test 36`, 33 assertions · `Test 19` 6종 해상도 충돌 0건)**:
  - `Blizzard/TooltipAdapter.lua` + `Features/TooltipEnhanceModule.lua`: `ForeverSuiteTooltipAnchor` (`CENTER +80, +24`)를 `HudLayout`에 등록해 `/fs move`로 자유 이동 가능(`ui.tooltipAnchorMode`: `화면 중간(자유배치)` / `커서 옆` / `기본(우하단)`, 전투 중에도 우하단 복귀 방지).
  - `Features/ThreatMeterHud.lua` + `UI/HudLayout.lua`: 어그로 미터기 기본 위치를 **화면 상단(`TOP -256, -20`)**으로 이동(기존 기본값 자동 마이그레이션), 행 마우스 가로채기 해제(`EnableMouse(false)`), 전투 중 `Shift+드래그` 및 `/fs move` 자유 배치 개방.
- **몹 클릭·마우스오버 연계 퀘스트 표시 & 퀘스트 목표/완료 "띵동" 수정 (`Test 37`, 37 assertions)**:
  - `Domain/TooltipModel.lua` + `Api/Adapters/Unit.lua` + `Blizzard/TooltipAdapter.lua` + `Features/TooltipEnhanceModule.lua`: `TooltipDataType.Unit` / `OnTooltipSetUnit` 후킹 및 한글 띄어쓰기·접두어 매칭 + `C_QuestLog.UnitIsRelatedToActiveQuest` 결합으로 몹 마우스오버(`GameTooltip`)와 몹 클릭(`ForeverSuiteTargetQuestPill`, 툴팁 앵커 연동) 모두에 연계 퀘스트 목표(예: `뿔엄니멧돼지 → 뿔엄니멧돼지 간: 3/8`)를 실시간 표시.
  - `Api/GameAdapters.lua` + `Features/QuestExtraModule.lua`: `PlaySoundFile` `nil` 실패 무음 버그 수정(`played == true` 판정 + 내장 `SoundKit 619` 폴백), `QUEST_WATCH_UPDATE` 연동 및 개별 목표·전체 완료 즉시 `"띵동"` 사운드 + Toast 배너 출력(로그인 지연 스팸·실패 퀘스트 방지).

## [6.5.1] - 2026-11-29

### In-Game UX Polish & Popup Close Audit (`Test 33` & `Test 34`, 34/34 PASS · Claude `NITS_ONLY`)
- **월드맵 적정 레벨 퀘스트 핀 필터 (`Test 33`, 97 assertions)**:
  - `Domain/WorldMapModel.lua`: `IsQuestLevelAppropriate` (SSOT `QuestTrackerModel.GetQuestGreenRange` 위임), 레벨 근접순 정렬, 동일 NPC 좌표 겹침 핀 `외 N건` 병합.
  - `Features/WorldMapOverlay.lua`: 1클릭 **`[적정퀘만]`** 3단계 순환 버튼(`적정퀘만(-5/+3 · 60Lv은 53~60) → 회색제외 → 전체퀘`) 및 설정 `ui.worldMapQuestLevelFilter` 추가.
- **퀘스트 추적기 지역별 완료 보고 표시 (`Test 34`, 30 assertions)**:
  - `Features/QuestTrackerView.lua` + `Domain/QuestTrackerModel.lua`: 완료 퀘스트의 보고 지역을 신뢰 소스 허용 목록(Blizzard 네이티브 웨이포인트/POI · 로드된 `quest_routes`; 시작 NPC 팩 제외) + `questID`별 O(1) 캐시로 해석해 `지역별` 그룹핑·`현재 지역만` 필터에서 실제 완료 보고 지역 헤더 `(N · 완료 M)` 최상단에 **`완료 보고`** 배지와 안내 행을 표시.
- **전수 팝업 닫기·ESC 안전 감사 (`Test 31`, 58+ assertions)**:
  - `Features/MailboxModule.lua` + `Features/MerchantModule.lua` + `Features/Boot/Events.lua`: 우편함 일괄 정리 바와 상점 퀵바 모두에 `×` 닫기 버튼, `ESC`(`UISpecialFrames`), `PLAYER_INTERACTION_MANAGER_FRAME_HIDE`(MailInfo=17 / Merchant=5), Alt+Z 부모 숨김 보호(`self:IsShown()` 가드), `MAIL_SHOW` 1프레임 지연 재확인(`RunAfter(0)`), 열림 중 0.25초 자동 숨김 워치독을 적용.
  - `CommandPalette`, `SetupWizard`, `QuickLootPopup`, `GlobalSearchPalette` 전수 `UISpecialFrames` `ESC` 닫기 및 `OnHide` 상태 동기화 보강.

## [6.5.0] - 2026-11-28

### Strangler Fig Architecture Modularization, Fail-Closed `fsx taint-report` & Docs Sync
- **4대 God-File Strangler Fig 분할 (100% 하위 호환 · `Test 32`)**:
  - `Api/GameAdapters.lua` (`2,585L → 378L`) → `Api/Adapters/{Map,Item,Fishing,Unit,Aura,Spell,Social}.lua` 7개 도메인 슬라이스 분리.
  - `UI/Widgets.lua` (`1,772L → 271L`) + `UI/CompositeWidgets.lua` (`1,155L → 336L`) → `UI/Widgets/{Arrow3D,Containers,Controls,Inputs,ListComposites,TextComposites}.lua` 6개 슬라이스 분리.
  - `Features/UtilitiesPage.lua` (`1,203L → 336L`) → `Features/Utilities/{Bookmarks,Gdkp,Render}.lua` 3개 슬라이스 분리.
  - `Features/Bootstrap.lua` (`884L → 347L`) → `Features/Boot/{Events,Slash}.lua` 분리(기존 `Schemas.lua`와 함께 Boot 3분할 완성).
- **Rust `fsx taint-report` Fail-Closed 업그레이드 (`cargo test` 22/22 PASS)**:
  - ForeverSuite 귀속 오염 vs 서드파티 오염 분리 집계, `AddOn '...'`·공백/콜론 구분·하이픈 애드온·`in combat` 생략·대소문자 무관 스택 참조 및 `foreversuite` 불변 안전망, 빈/무관 입력 `NOT_RUN` Fail-Closed, `depth==1` 직계 트리 하강(`ForeverSuiteV2DB` → `v2` → `diagnostics`, `taintTotal`+`taintCounts` 필수 · 손상/잘린 파일·백업·미끼 테이블 배제 · `SECRET`/`UNKNOWN` 감지), `--out <json>` 증거 번들 출력.
- **리포지토리 문서 동기화**: `README.md`, `CHANGELOG.md`, `docs/ARCHITECTURE.md`를 `v6.5.0` 기준으로 최신화하고 Phase 4 실클라 `Q1~Q5` QA 런북 추가.

## [6.4.0] - 2026-11-28

### Master Spec & Benchmark P0 + P1 Full Parity (`Test 31`, 47 assertions · GLM-5.3 `NITS_ONLY`)
- **P0 실전 연동 6건**:
  - `Api/Adapters/Duration.lua` (`C_DurationUtil`)를 `ProcCooldownHud`·`CombatHudPack`에 실전 연결(`GameAdapters.GetPlayerHelpfulAuras` `auraInstanceID` 전파).
  - `TooltipEnhanceModule` + `TooltipModel`: `Auctionator` 상점가 중복 표시 양보 + `Syndicator` 계정 전체 보유량(`부캐 보유 (Syndicator)`) 표시.
  - `Bridges/Spoken.lua` + `FishingCardHud` + `Bootstrap`: Spoken TTS 재생 중 낚시 음향 강조 자동 일시정지/재개 및 전투 종료(`PLAYER_REGEN_ENABLED`) 후 `ReconcileSpokenAudio()` 재조정.
  - `CharacterDockPanel`: 스킬 탭 `[★ 직업 상급자 3D 화살표 안내]` 1클릭 길안내(`atlas_npcs` 진영·동일 맵 우선 매칭).
  - `FishingCardHud`: 미끼 `<60초` 골드/위험 점멸 경고 및 활성 퀘스트 어종 `★ [퀘]` 강조.
  - `Features/CommandPalette.lua`: 독립 `L3_OVERLAY` 빠른 명령 팔레트(`/fs k` · `/fs palette` · `/fs search`).
- **P1 아키텍처 & QoL 5건**:
  - `Features/Boot/Schemas.lua` 선언형 스키마 추출, `GameAdapters.SOUNDKIT_CATALOG` 0KB 내장 알림음 8종.
  - `Domain/MailboxModel.lua` + `Features/MailboxModule.lua`: Zero-Taint 우편함 안전 일괄 수령(`/fs mail`, Fail-Closed COD 차단 · `Postal` 자동 양보 · 다중 첨부 안전 수령).
  - `SetupWizard`: 동적 버전 타이틀 및 기기 식별자 제외 3기기 휴대 프로필 내보내기(`FS6|FS2:...`, `/fs setup export`).

## [6.3.0] - 2026-11-28

### Economy Synergy, AltCooldown Auto-Sync & Gathering QoL (`Test 30`, 71 assertions · GLM-5.3 `NITS_ONLY`)
- `Auctionator`·`Syndicator` 실시간 UI 통합: 전문기술 부족 재료 쇼핑리스트 생성(부캐 재고 차감), 낚시 HUD 어종 시세, 파밍 순골드+경매품 합산 시급(GPH), 캐릭터 도크 계정 통합 골드.
- `AltCooldown` 자동 기록기(32-bit 음수 `startTime` 보정 + Fail-Closed 가드), `TrackingSwitcher` 채집 추적 누락 경보 & 비전투 4초 자동 교대(`/fs track auto`), `CharacterGuideModel` `table.sort` 비교기 수정.

## [6.2.0] - 2026-11-28

### Split Core + DataPack Release, Curated Sounds & Quest/Buff UX
- `fsx package` & GitHub Actions 2-파일 분리 배포(`ForeverSuite-vX.Y.Z.zip` Core + `ForeverSuite-DataPack-vX.Y.Z.zip` + SHA-256).
- 4종 큐레이션 사운드 Fail-Closed 번들, 35/35 던전/공격대 데이터 완성, 퀘스트 현재 지역 필터 · 완료 `띵동` 알림 · 자동 버프 감사 · Lv<60 경험치 버프 만료 경보.

## [6.1.0] - 2026-11-28

### UI Visual Overhaul (`Test 26`, 210 assertions · `Test 27`, 674 asset integrity checks)
- `UI/Draw.lua` · `UI/Motion.lua` · `UI/VirtualList.lua` 도입, 갓존슨 × DialogueUI × Baganator 시각 융합 오버홀, 18 UI_ART + 9 직업 + 18 커스텀 + 화살표 에셋 무결성 전수 검증.

## [6.0.0] - 2026-11-28

### Architecture & Release ("길 C: 단일 연출자 OS 셸 + 외부 전문 앱 편입")
- **Phase 1 — P0 코어 경화, 1.15GB 디스크 정리, 6대 외부 전문 애드온 브리지 (`Test 23`, 255 assertions)**:
  - `Secure/CombatQueue.lua`: `Flush()` 항목별 `InCombat()` 재검사, 잔여 테일 보존, `xpcall` 격리 + 고아 복구, `maxRetry=2`, 동일 키 신규 콜백 덮어쓰기 보호.
  - `Api/EventBus.lua`: `(ownerKey, fn)` 스냅샷 디스패치, `select('#', ...)` 전체 가변인자 전달, O(1) `OffEvent`.
  - `Api/ProfileStore.lua`: C7 `cvarRestoreJournal` 영속화 및 비전투 안전 복구(`RestoreCvarJournal`).
  - `Domain/Coexistence.lua` (5상태 × 8이벤트 = 40셀 DDT) + `Api/AddonProbe.lua` + `Bridges/{BridgeHost,Baganator,Syndicator,Auctionator,DialogueUI,Spoken,Platynator}.lua` (실제 설치된 1.60.1 애드온 시그니처 100% 정합).
  - `tools/fsx`: 7-Layer `Blizzard ⊥ Bridges` 상호 배제 및 `ForeverSuiteDB`/`ForeverSuiteCharDB` 쓰기 금지(`D1`), 외부 백업(`~/.foreversuite/backups`) + SHA-256 매니페스트 + `--keep 2` 회전 + `--prune-internal-backups` + 원자적 `fsx rollback`.
- **Phase 2 — v5→v6 3-계층 SV 마이그레이션, 3-계층 DataHub, ≤18MB 3-폴더 패키징 & CI (`Test 24`, 65 assertions)**:
  - `Domain/ProfileMigrationModel.lua` (`schemaVersion = 6`): Expand-Migrate 무손실 마이그레이션, `_backup_v5` + `/fsdb restore v5`, 기기 키(`%dx%d@%.2f:%s`)별 레이아웃 격리, 미래 스키마 `FUTURE_SCHEMA_READONLY` 가드.
  - `Domain/DataResolver.lua` + `Api/DataHub.lua` + `ForeverSuite_Data/manifest.lua`: `STATIC → LIVE → EMBEDDED(≤60KB)` 3-계층 조회, `ForeverSuite_RegisterPack(2|6)` 에폭 갱신 및 0-Pack 생존 보장.
  - 무손실 POT `.tga` RLE 압축(`UI` 3.7M→2.7M, `Arrows` 5.0M→1.7M), `fsx package --max-mb 18` 3-폴더 ZIP 빌더 (`16.31 MB raw / 4.47 MB zip`), `.github/workflows/release.yml` & `ci.yml` 100% Rust `fsx` 전환.
- **Phase 3 — HiDPI 1px, 5-State Director, CharacterDock 3탭, `/fs setup`, `C_DurationUtil`, `@secret` AST 게이트 (`Test 25`, 69 assertions)**:
  - `UI/PixelUtil.lua`, `Domain/DirectorModel.lua`, `UI/Director.lua` (단일 60Hz `_tweenFrame` · `1.2s` 전투 종료 홀드 · `350ms` 대화 디바운스 · `combatFade` 존중 · 전투 시연 선점).
  - `Features/CorpseGuideModule.lua` (죽은 척하기 배제 + 시체 도착/부활 시 수동 `/way`·퀘스트 메타데이터 원복), `Features/TrackingSwitcher.lua` (`/fs track`).
  - `Blizzard/CharacterDockAdapter.lua` + `Features/CharacterDockPanel.lua` (Zero-Taint `HookScript` 우측/좌측 자동 반전 3탭 도킹 패널).
  - `Features/SetupWizard.lua` (`/fs setup` 3단계 + `ForeverSuite_Media_Assets` LSM 한글 폰트 등록 + `/fs setup undo`), `Domain/AltCooldownModel.lua`, `Api/Adapters/Duration.lua` (`C_DurationUtil` 불투명 바인딩).
  - `tools/fsx/src/check.rs`: `check_secret_dataflow` I1/AC-6 정적 데이터플로 게이트 (`pcall`·`SetText(tostring)`·정규화 `not IsSecret`·함수 스코프 격리 포함).

## [0.5.4] - 2026-11-23

### Synced & Added (`FS-V054-ECOSYSTEM-UPGRADE`)
- **GodJohnson Upstream `v5.312` (`rev 664`, Client `1.60.1.71037`, File ID `9753333`)**:
  - Synced `pinned_upstream.json` and `ForeverSuite_GJBridge/Bridge.lua` (`ns.UPSTREAM_PIN = "5.312"`) across all 21 upstream folders with full `folder_sha256` verification, and aligned `tests/binary_api_manifest.py` + `tests/wow_forever_mock.py` to live client build `1.60.1.71037`.
- **`DialogueUI` & `Spoken` Quest Dialog Coexistence (`ForeverSuite/Core/Init.lua`, `ForeverSuite_GJBridge/State.lua`, `Bridge.lua`, `UI/SettingsPanel.lua`)**:
  - Extended `questAutoDialog` yield rules in `ForeverSuite` to cover `Spoken` alongside `DialogueUI`, and added `questDialog` reconciliation in `ForeverSuite_GJBridge` (`ReconcileExternalCoexistence`) so GodJohnson's `automation.gossip/accept/complete` automatically yields when `DialogueUI` or `Spoken` is loaded (preserving Korean quest voiceover and immersive dialogue across `PLAYER_LOGIN`, late `ADDON_LOADED`, `/fsgj sync`, and `ApplyAuthorPreset`, with strict Read-Only schema protection).
- **Shaman Dual-Requirement Out-of-Combat Buff Check (`ForeverSuite/Modules/Combat.lua`, `UI/SettingsPanel.lua`)**:
  - Upgraded `Combat:CheckOutOfCombatBuffs()` so Shamans knowing both a Shield (`Lightning`/`Water`/`Earth Shield`) and a Weapon Imbue (`Rockbiter`/`Flametongue`/`Frostbrand`/`Windfury`) independently verify BOTH buffs instead of satisfying on either one alone, with specific missing-buff notices (`주술사 보호막` / `무기 강화` / `주술사 보호막 · 무기 강화`) and strict `C_Secrets` fail-closed guards.
- **One-Click Nearest Fishing School `/way` Pin & `Baganator` Protected Badge (`UI/FishingTargetModel.lua`, `UI/FishingTargetHud.lua`, `Modules/Map.lua`, `ForeverSuite_GJBridge/State.lua`)**:
  - Stored valid `schoolPoints` coordinates from `GodJohnsonProfessionData` in `FishingTargetModel`, added `FindNearestSchoolPoint()` and `Map:SetWaypointAt()`, and wired left-clicking a school fish row in `ForeverSuiteFishingTargetHUD` to set a native 3D SuperTrack waypoint at the closest school coordinate.
  - Added `/fs protect` integration (`보호` badge in sky-blue, highest priority) to the `Baganator` `fsgj_badge` corner widget while moving widget helpers to `State.lua` to preserve the `< 700`-line Lua budget.
- **Documentation Parity (`README.md`, `docs/ARCHITECTURE.md`, `docs/WINDOWS_MAC_SYNC.md`)**:
  - Updated all architecture, sync, and command references from `v0.3.2` / `v5.236` / legacy path to `v0.5.4` / `v5.312` / `1.60.1.71037` / `<repo-root>`.

## [0.5.3] - 2026-11-22

### Added (`FS-V053-FISHING-TARGET-HUD`)
- **Current-Zone Fishing Target Fish HUD (`ForeverSuite/UI/FishingTargetModel.lua`, `UI/FishingTargetHud.lua`, `Modules/Profession.lua`, `Core/ProfileManager.lua`, `UI/SettingsPanel.lua`)**:
  - Added an MVVM dark-slate & gold HUD (`ForeverSuiteFishingTargetHUD`) that automatically appears when a fishing pole is equipped (or when pinned via `/fs fish` / unlocked via `/fs move`), working seamlessly alongside GodJohnson even when double-click fishing is yielded.
  - Dynamically reads current-zone fish species, school coordinates, and practical usage notes from `GodJohnsonProfessionData` (`ProfessionData472` + `ProfessionPracticalData5165`) read-only, with a built-in Classic/Forever zone fallback table when standalone.
  - Displays player fishing skill vs zone recommended skill (`숙련 N / 권장 M`), highlights active fishing quest target fish (`★ [퀘스트]`, including Nat Pagle `#6607` and active quest objective matches), tracks live session catches (`xN`) on tracked fish loot only, and exposes `/fs fish [list | auto | on | off | reset]` + `profession.showFishingTargetHUD` in `/fs` (`169 passed`).

## [0.5.2] - 2026-11-21

### Added (`FS-V052-BAGANATOR-WIDGETS`)
- **`Baganator` Corner Widget Bridge for GodJohnson Labels (`ForeverSuite_GJBridge/Bridge.lua`, `State.lua`, `ForeverSuite/UI/SettingsPanel.lua`)**:
  - Automatically registers two idempotent `Baganator.API.RegisterCornerWidget` overlays without modifying upstream `GodJohnsonGoldBorder` or `Baganator`:
    - `fsgj_material` (`bottom_left`): renders localized profession material labels (`요리`, `약초`, `가죽`, `광석`, `천`, `생선`, `마부`, `재료`, etc.) using GodJohnson's `BagMaterialMatch` and configured `reagentColors` / `UIFontPath` (11pt `OUTLINE`).
    - `fsgj_badge` (`top_right`): renders `다크문`, `평판`, `책`, and `버프` consumable/event badges via `DarkmoonGoods`, `BagReputationItem`, `BagLibraryBookInfo471`, and `BagBuffItem`.
- **One-Time `Auctionator` Auto-Scan Seed (`ForeverSuite_GJBridge/Bridge.lua`)**:
  - Seeds `Auctionator` `autoscan_2 = true` and `replicate_scan_3 = true` once on `PLAYER_LOGIN` (persisted via `ForeverSuiteDB.gjBridge.auctionatorAutoscanSeeded`) so Auction House price databases refresh automatically while respecting subsequent user preference changes (`163 passed`).

## [0.5.1] - 2026-11-21

### Added & Fixed (`FS-V051-EXTERNAL-COEXISTENCE`)
- **External Specialist Addon Coexistence (`ForeverSuite_GJBridge/Bridge.lua`, `State.lua`, `Branding.lua`, `ForeverSuite/UI/SettingsPanel.lua`)**:
  - Added `ReconcileExternalCoexistence(C)` to automatically yield overlapping `GodJohnsonGoldBorder` features without modifying upstream files: `auctionHelper` (`enabled`/`tooltips`/`autoScan`) yields to `Auctionator`, `enemyNameplates` (`enabled`/`replaceNative`) yields to `Platynator`/`Plater`/`Kui_Nameplates`/`TidyPlates_ThreatPlates` (with combat-safe `PLAYER_REGEN_ENABLED` refresh deferral), and `altInventory.tooltips`/`bankMaterials.tooltips` yield to `Syndicator`/`Baganator`.
  - Preserves coexistence across `PLAYER_LOGIN`, late `ADDON_LOADED`, `/fsgj sync`, and `ApplyAuthorPreset`, with re-entrancy guards and strict future-schema read-only protection.
- **Zero-Duplicate Item Tooltips (`ForeverSuite/Core/Init.lua`, `Modules/Inventory.lua`, `ForeverSuite_GJBridge/Bridge.lua`)**:
  - Added `tooltipVendorPrice` (`Auctionator`) and `tooltipItemLevel` (`GodJohnsonGoldBorder`) `FeatureYield` arbitration so vendor price and item-level lines never duplicate while `[판매 보호됨]` badges and `/fs cheap` remain active (`162 passed`).

## [0.5.0] - 2026-11-21

### Added & Hardened (`FS-V050-SMART-QOL`)
- **Low-Bag Auto-Cheap Notice (`ForeverSuite/Modules/Inventory.lua`)**:
  - Automatically emits a single non-spamming chat line (`가방 여유 N칸 — 최저가 추천: ... | 전체 보기: /fs cheap`) on `BAG_UPDATE_DELAYED` whenever free bag slots drop to `<= 2` (edge-triggered with 60s cooldown), including full coexistence when `Baganator` yields `bagHud` and fail-closed silence on incomplete/`C_Secrets` scans.
- **Combat-Safe UI Scale Command (`/fs scale [0.64~1.00 | reset]`) (`ForeverSuite/Core/Init.lua`, `UI/SettingsPanel.lua`)**:
  - Prints live `useUiScale` / `uiScale` state, applies validated scale bounds (`0.64..1.00`) or resets to Blizzard auto-scaling (`useUiScale=0`) through `CombatQueue:RunOrDefer` with readback verification so MacBook Pro Retina and Mac Studio displays can switch scales with one command.
- **4th Level-Up Event Ordering Guard (`ForeverSuite/Modules/Utility.lua`)**:
  - Hardened `SyncSessionXP()` wait condition to defer once whenever `lvl == lastLevel + 1` and `xp == lastXP` even if `maxXP` already updated before `UnitXP` wrapped (`159 passed`).

## [0.4.0] - 2026-11-21

### Added (`FS-V040-CHEAP-XP`)
- **Lowest-Value Bag Guide (`/fs cheap [1~10]`, alias `/fs junk`) (`ForeverSuite/Modules/Inventory.lua`, `UI/SettingsPanel.lua`)**:
  - Scans bags `0..4` with full `pcall` + `C_Secrets` + item-cache fail-closed guards and ranks unprotected, non-quest Poor/Common sellable items by lowest total stack vendor value (`sellPrice * stackCount`, Poor before Common tie-break) so players know which single slot loses the least gold when bags are full.
  - Guidance-only (zero `DeleteCursorItem` / auto-sell calls); rejects non-positive limits cleanly and flags uncached `C_Item.GetItemInfo == nil` slots as incomplete.
- **Session XP/Hour & Level-Up ETA Tracker (`/fs xp [reset]` + BagHUD Tooltip) (`ForeverSuite/Modules/Utility.lua`, `Modules/Inventory.lua`)**:
  - Tracks session XP gained across `PLAYER_XP_UPDATE` and `PLAYER_LEVEL_UP` with full classic/forever event-ordering resilience (`pendingLevelUp` + bounded `waitCount`, zero stall or double-count across level rollovers), rested XP readout, max-level detection, `C_Secrets` gap resync without fabricated deltas, and Zero Fabricated Status (`—` before XP gain or `< 1s` elapsed).
  - Surfaces live `세션 XP/시간` in the BagHUD tooltip when enabled and adds manifest `patch_zip_url` version parity test (`156 passed`).

## [0.3.9] - 2026-11-21

### Hardened (`FS-PREEMPTIVE-AUDIT-V039`)
- **Zero-Taint `GameTooltip` & Fail-Closed Bag Capacity (`ForeverSuite/Modules/Inventory.lua`)**:
  - Replaced direct `_fs*` field mutations on Blizzard's global `GameTooltip` frame with module-local weak-key tables (`__mode = "k"`), preventing tooltip taint propagation in WoW Forever `1.60.1`.
  - Wrapped `C_Container.GetContainerNumSlots` / `GetContainerNumFreeSlots` in `pcall` + `ns.IsSecret` guards, returning an incomplete scan (`nil, nil, true` -> `가방: —`) whenever any bag is unreadable instead of fabricating partial totals.
- **Combat-Safe & Read-Only-Safe CVar Management (`ForeverSuite/Modules/Utility.lua`, `Modules/Profession.lua`)**:
  - Routed `Utility:ApplyQoLCVars()` / `RestoreQoLCVars()` and `Profession:SyncFishingSoundBoost()` / `RestoreFishingSoundBoost()` through `CombatQueue:RunOrDefer` with strict `CanWrite()` guards, independent `Sound_SFXVolume` / `Sound_MusicVolume` recovery, and accurate return values.
- **`C_Secrets` & Weapon Enchant Reactivity (`ForeverSuite/Modules/Profession.lua`, `Modules/Quest.lua`, `Modules/Combat.lua`)**:
  - Guarded `GetInventoryItemID`, `GetItemInfo` fishing-pole fields, `C_Minimap.GetNumTrackingTypes`, and `C_SuperTrack.GetSuperTrackedQuestID` against `SecretValue` traps.
  - Subscribed `Combat` to `WEAPON_ENCHANT_CHANGED` (`0.30s` bucket) so Shaman/Rogue weapon imbue changes refresh out-of-combat buff state immediately (`151 passed`).

## [0.3.8] - 2026-11-21

### Fixed (`FS-TEMP-ENCHANT-ICON`)
- **Weapon Enchant Buff Icon Display (`ForeverSuite/Modules/Combat.lua`, `Core/ProfileManager.lua`, `UI/SettingsPanel.lua`)**:
  - Added `combat.showTempEnchantIcon` (default `true`, toggleable in `/fs` → `Combat` detail drawer as `무기 강화 버프 아이콘 표시`) managing WoW Forever `1.60.1`'s verified `displayTemporaryEnchantIcon` CVar via `CombatQueue:RunOrDefer` without ever mutating Blizzard's `BuffFrame` (zero taint on EditMode / protected `CancelUnitBuff`), so Shaman weapon imbues (e.g., Rockbiter Weapon) and Rogue poisons display their enchant spell icon instead of the equipped weapon texture.
- **Fail-Closed CVar Verification & Combat-Safe Startup Recovery (`ForeverSuite/Core/Init.lua`, `Core/ProfileManager.lua`)**:
  - Hardened `ns.SafeSetCVar` with `applied == false` and live readback verification (`ns.CVarValuesMatch`), preserved original `pendingCVarRestores` entries on clamped client writes or failed readback, and routed `ProfileManager:RecoverPendingCVars()` through `CombatQueue:RunOrDefer("profile:recoverPendingCVars", ...)` for combat-reload safety (`150 passed`).

## [0.3.7] - 2026-11-19

### Fixed (`FS-BUFF-RANK-FIX`)
- **Out-of-Combat Class Buff False-Alarm Fix (`ForeverSuite/Modules/Combat.lua`)**:
  - Expanded `CLASS_BUFF_FAMILIES` across all 9 classes to cover all Classic/Era/Forever spell ranks and aura/blessing/shield/armor/aspect variants instead of Rank 1 spell IDs only.
  - Added a `C_Secrets`-safe `C_UnitAuras.GetAuraDataByIndex("player", i, "HELPFUL")` fallback scan matching both spell ID sets and cached localized spell names (`C_Spell.GetSpellInfo`) so higher ranks or custom Forever spell IDs never trigger false missing-buff alerts.
  - Accepted numeric truthy (`1`) weapon enchant flags in `GetWeaponEnchantInfo` and added 10 new DDT/regression tests in `tests/test_forever_suite.py` (`148 passed`).

## [0.3.6] - 2026-11-19

### Changed & Hardened (`FS-V036-ECOSYSTEM`)
- **Zero-Flicker Combat Default Tracker Hide (`ForeverSuite/UI/DefaultTrackerSync.lua`)**:
  - Applied unprotected `SetAlpha(0)` immediately when Blizzard shows `ObjectiveTrackerFrame`/`QuestWatchFrame` during `InCombatLockdown()` (matching Questie `6e2d15b`), preventing the default tracker from flashing over `ForeverSuiteQuestTracker` before `CombatQueue` defers `Hide()`, and restoring `SetAlpha(1)` before `Show()`.
- **Persistent Per-Quest Folding & Zone Transition Debounce (`ForeverSuite/Core/ProfileManager.lua`, `UI/QuestTracker.lua`, `Modules/Quest.lua`, `Modules/Profession.lua`)**:
  - Persisted per-quest right-click collapse state (`collapsedQuests`) across `/reload` with hierarchy + `ClearCollapsedQuests()` support.
  - Debounced `ZONE_CHANGED_NEW_AREA` through `0.30s` / `0.35s` buckets to avoid stale/empty zone strings immediately after portals (`forever-lint FL013` parity).
- **Hybrid Feature-Level Coexistence & 16001 Static Checks (`ForeverSuite/Core/Init.lua`, `ModuleManager.lua`, `Modules/*`, `tests/test_forever_suite.py`)**:
  - Added granular `FeatureYield` rules for `Plumber` (`fastLoot`), `DialogueUI` (`questAutoDialog`), `Leatrix_Maps` (`mapCoords`), `BetterBags`/`Baganator`/`Bagnon` (`bagHud`), `!KalielsTracker` (`questTrackerHud`), and `TomTom` (`way`), keeping orthogonal `/fs layer`, map coords, and `[판매 보호됨]`/vendor-price tooltips active.
  - Added `forever-lint` Forever 1.60.1 parity rules to static Lua compliance tests (`GetFrameStrata`, `WOW_PROJECT_CLASSIC`, guarded `SendChatMessage`, multiline `GetBuildInfo >= 100000`).
- **Settings Panel Search (`ForeverSuite/UI/Framework.lua`, `UI/SettingsPanel.lua`)**:
  - Added a cross-module keyword search box inside `/fs` detail settings drawer to filter options across all 7 modules without leaving the panel.

## [0.3.5] - 2026-11-19

### Fixed (`FS-QUEST-NAV-FIX`)
- **Live Special Quest Item Button Anchor (`ForeverSuite/UI/QuestTracker.lua`)**:
  - Replaced SavedVariables-only anchor math with `ResolveItemButtonAnchor()` reading live screen coordinates (`GetLeft`/`GetRight`/`GetTop`, `UIParent:GetWidth`, `GetEffectiveScale()` ratio, and `widget:GetTop`) anchored to `UIParent` `"BOTTOMLEFT"` inside `CombatQueue:RunOrDefer`, preventing item button drift under `SetClampedToScreen(true)` or mismatched `point`/`relPoint` settings while preserving headless fallback and `UIParent` isolation.
- **Quest Row Readability & Hover Tooltip (`ForeverSuite/UI/QuestTracker.lua`, `ForeverSuite/UI/QuestTrackerModel.lua`)**:
  - Stripped color codes when calculating `rightReserve` badge clearance and added `questZone` + up to 4 `questObjectives` to quest-row hover tooltips so truncated titles/objectives remain readable.
- **ForeverSuite ↔ GodJohnson Navigation Sync & `/way` Protection (`ForeverSuite_GJBridge/Bridge.lua`, `ForeverSuite/Modules/Quest.lua`, `ForeverSuite/Modules/Map.lua`)**:
  - Added `SyncExternalQuestNavigation` & `ShouldPreserveActiveNavigation` bridge hooks so left-clicking a quest in `ForeverSuiteQuestTracker` unpauses/re-syncs `GJCompanion` 3D arrow navigation without clobbering manual checkpoints or service routes.
  - Hardened `/way` (`clear`/`reset` whitespace & case trimming, overview-map fallback to player map) and preserved active `/way` or external checkpoints during `QUEST_ACCEPTED` `autoSuperTrack`.

## [0.3.4] - 2026-11-18

### Synced & Improved (`FS-UPSTREAM-GJ-5278` & `navRangeLayout`)
- **GodJohnson Upstream `v5.278` (`rev 630`, Client `1.60.1.70938`, File ID `9663720`)**:
  - Updated `pinned_upstream.json` and `ForeverSuite_GJBridge/Bridge.lua` (`ns.UPSTREAM_PIN = "5.278"`) across all 21 upstream folders with full `folder_sha256` verification, incorporating upstream quest 3D navigation arrow handoff and world map pin combat-safety fixes.
- **GJBridge Navigation Arrow & Target Range Separation (`ForeverSuite_GJBridge/State.lua`, `ForeverSuite_GJBridge/Branding.lua`, `ForeverSuite_GJBridge/Bridge.lua`)**:
  - Added one-time non-destructive overlap separation (`navRangeLayout`: nav arrow `y=0.74`, range display `y=0.36`), `/fsgj layout` manual reset, and automatic re-separation on `ApplyAuthorPreset` while respecting user drags and combat lockdown.
- **Settings Panel Bridge Tab Parity (`ForeverSuite/UI/SettingsPanel.lua`)**:
  - Updated `BuildBridgeStatusText()` to display all 7 personalization overrides including `navRangeLayout`.

## [0.3.3] - 2026-11-17

### Hardened (`FS-V033-AUDIT-FIX` — `Claude Opus 5.5` Audit & `DeepSeek` Review)
- **Fail-Closed Nameplate CVar & Module State Safety (`Core/ProfileManager.lua`, `Modules/Combat.lua`)**:
  - Enforced `ProfileManager:CanWrite()` at `ApplyTemporaryCVar` entry and inside the deferred `CombatQueue` preset closure, removing unrecorded `SafeSetCVar` fallbacks.
  - Guarded `/fs nameplate on|off` against disabled/yielded `Combat` module state and aligned status output with actual runtime outcomes (external addon yield, combat deferral, or unsupported CVar failure).
  - Removed user-toggleable `nameplateShowEnemies` / `nameplateShowAll` from `NAMEPLATE_CVAR_PRESET` so player `V` / `Shift-V` toggles persist across reloads, and cleaned legacy snapshots (`LEGACY_NAMEPLATE_CVARS`) on external yield.
- **GJBridge Schema & Guard Parity (`ForeverSuite_GJBridge/State.lua`, `ForeverSuite_GJBridge/Bridge.lua`)**:
  - Replaced duplicated schema cap constant with dynamic `ResolveSupportedFsSchema()` referencing `FS.ProfileManager.SCHEMA_VERSION` and harmonized `FS.IsFeatureYielded` / `FS.GetFeatureYieldOwner` function guards.
- **Automated Release & Mailing Pipeline (`scripts/release.py`, `scripts/notify_release.py`, `.github/workflows/release.yml`)**:
  - Added version-parity bumper, verified HTTP 200 + SHA-256 download gate, idempotent sent ledger, and Gmail OAuth / SMTP release mailing automation with PII-free test coverage.

## [0.3.2] - 2026-11-16

### Added (`FS-INTEGRATE-2026-ADDONS-V032`)
- **Zero-Taint Nameplate Readability & Stacking Preset (`Modules/Combat.lua`, `Core/ProfileManager.lua`, `UI/SettingsPanel.lua`)**:
  - Added `combat.enhanceNameplates` (`ApplyTemporaryCVar` / `RestoreTemporaryCVar` backed up in `pendingCVarRestores` and deferred safely via `CombatQueue:RunOrDefer`) configuring verified `1.60.1` CVars (`nameplateShowEnemies=1`, `nameplateShowEnemyMinions=1`, `nameplateShowAll=1`, `nameplateMotion=1`, `nameplateMaxDistance=41`, `nameplateSelectedScale=1.2`).
  - Automatically yields and restores original CVars if external nameplate addons (`Platynator`, `Plater`, `Kui_Nameplates`, `TidyPlates_ThreatPlates`) are loaded, plus `/fs nameplate [on|off|status]`.
- **Forever Expansion Quest Badge (`UI/QuestLogCollector.lua`, `UI/QuestTrackerModel.lua`)**:
  - Queries `C_QuestLog.GetQuestExpansion(qid)` (with `info.expansionID` fallback) and displays `|cff2dd4bf[∞ 포에버]|r` in `QuestTracker` for non-vanilla Forever expansion quests (`expansionID >= 1`).
- **Layer & Instance Diagnostic (`Modules/Map.lua`, `UI/SettingsPanel.lua`)**:
  - Added `Map.ExtractZoneLayerFromGUID` (with `ns.IsSecret` guard) and `/fs layer` to inspect current `ZoneUID`, `InstanceID`, `ServerID`, and instance state from `target`/`mouseover`/`npc` GUIDs.

## [0.3.1] - 2026-11-15

### Upgraded (`FS-V031-OPUS-FABLE-CONSENSUS` — `Claude Opus 5.5` × `Claude Fable 5.2` Synthesis)
- **Client `1.60.1.70938` TOC & `C_AddOns` Metadata Alignment (`ForeverSuite.toc`, `ForeverSuite_GJBridge.toc`, `Core/Init.lua`)**:
  - Aligned `## Interface: 16001, 120105` with upstream `GodJohnson v5.236`, eliminating retired `11701` header drift.
  - Preferred `C_AddOns.GetAddOnMetadata` with safe `_G.GetAddOnMetadata` fallback in `Core/Init.lua` and synced `tests/binary_api_manifest.py` + `tests/wow_forever_mock.py` to build `1.60.1.70938` (`TOC 16001`).
- **Zero-SV-Mutation `ForeverSuite_GJBridge` & `ProfileShare` Purity (`ForeverSuite_GJBridge/Bridge.lua`)**:
  - Replaced all `_fsgj*` flags on `GJCompanion`, frames, and `GodJohnsonCompanionDB` with private weak-key tables (`__mode = "k"`) and `_G.ForeverSuiteDB.gjBridge` (`tradeNotifySeeded`, `starterLootSeeded`), guaranteeing 100% clean `ProfileShare.lua:282` validation.
  - Added lossless one-time migration of legacy `tradeManager404._fsgjUserInitialized` preserving existing user `notify` preferences while scrubbing `GodJohnsonCompanionDB`.
  - Wrapped `C.ApplyAuthorPreset` with pre/post snapshots (`notify`, `starterLoot`) that restore personal overrides and re-run `C.CommitSettings()` + `C.RefreshQuestAnnounce()` + `ns.SyncOwnership()` strictly when `ApplyAuthorPreset` returns `true`.
  - Switched `questAnnounce` personalization to pure render/playback interception (`C.QuestAnnounce.Format` plain prefix check `"[갓존슨]"` → `"[포에버]"`, `NotificationSoundNames` label remap, `PlayNotificationSound` remap to `"dingdong"`) without mutating `ExtraSchemas` or saved templates, and removed unintended `libraryBooksAccess471` initialization.
  - Updated `C.BuildHome404` wrapper for `v5.236` (`Home404.lua:12-37`): swaps child `ChannelLogo` region via `GetRegions()`, rewrites `setupReminder` & `notice`, forwards return tuples, and re-propagates upstream errors via `error(err, 0)`. Removed dead `BuildYouTubeButton`, `vitalAlerts`, `BorderApply`, and `RefreshUtilities` hooks.
- **Granular 6-Key Single-Owner Arbitration (`Modules/Quest.lua`, `UI/SettingsPanel.lua`, `ForeverSuite_GJBridge/Bridge.lua`)**:
  - Split monolithic `"questAuto"` into independent `"questAutoAccept"` (`GJ automation.accept`) and `"questAutoTurnIn"` (`GJ automation.complete`) ownership keys across `Quest.lua`, `Bridge.lua`, and `SettingsPanel.lua`.
- **Bridge-Aware Economy Gold Ledger (`Modules/Economy.lua`, `Core/MoneyLedgerQueue.lua`, `Modules/Utility.lua`, `Modules/Quest.lua`)**:
  - Installed `hooksecurefunc` attribution hooks on `RepairAllItems`, `C_Container.UseContainerItem` (guarded by `IsMerchantContextOpen()` and `target == nil`), and `GetQuestReward` with `_fs*ArmedAt` deduplication and `3.0s` max TTL so `Economy` accurately classifies `REPAIR`, `VENDOR_SELL`, and `QUEST` deltas even when `ForeverSuite` yields automation to `GodJohnsonGoldBorder` or when the player clicks manually, without misclassifying negative vendor purchases or party loot gold.
- **Full-Tree `folder_sha256` Upstream Pin Verification & Dynamic Release Versioning (`scripts/sync_upstream.py`, `scripts/deploy_mac.sh`, `scripts/build_win_exe.py`, `scripts/package_release.py`, `pinned_upstream.json`)**:
  - Added deterministic Merkle-style `folder_sha256` across every file in all 21 `GodJohnson*` folders, enforced fail-closed in `sync_upstream.py --verify-dir` and `deploy_mac.sh`.
  - Eliminated hardcoded version strings in `package_release.py` and `build_win_exe.py` by reading `0.3.1` dynamically from `ForeverSuite/ForeverSuite.toc`.

## [0.3.0] - 2026-11-12

### Synced (`FS-UPSTREAM-GJ-5236` — 2026-11-14)
- **GodJohnson Upstream `v5.236` (`rev 588`, Client `1.60.1.70938`)**:
  - Updated `pinned_upstream.json` and `ForeverSuite_GJBridge` (`ns.UPSTREAM_PIN = "5.236"`, CurseForge File ID `9609539`, 21 folders, SHA-256 `900d2c532396eec4...`) and rebuilt `dist/ForeverSuite_Installer.exe` + `dist/ForeverSuite-v0.3.0.zip`.
  - Extended `scripts/sync_upstream.py` to parse 2-segment archive versions (`GodJohnson-5.236.zip`) directly and auto-detect target WoW Forever client builds (`1.60.1.70938`).

### Improved (`FS-QUEST-HUD-V2` & `FS-QUEST-HUD-V2-POLISH` — 2026-11-14)
- **High-Visibility Right-Side Quest Tracker HUD (`UI/QuestTrackerModel.lua`, `UI/QuestTracker.lua`, `Modules/Quest.lua`)**:
  - 3-tier visual hierarchy (`GameFontNormal` group/quest headers vs `GameFontHighlightSmall` objective sub-rows) with `1px` crisp drop shadows preserved across `SetFontObject` transitions, `340px` width, `22px` row height, `3px`/`4px` semantic left accent bars, and `2px` objective guide rails.
  - Right-aligned quest progress summary badges (`c/m`, `완료`, `실패`, `[아이템]`) and 100% KS X 1001 Korean WoW (`koKR`) font glyph compatibility (`●`, `×`, `▶`, `◆`, `▷`, `·`).
  - Automatic combat backdrop semi-transparency (`PLAYER_REGEN_DISABLED` / `PLAYER_REGEN_ENABLED`, toggleable via `/fs quest fade`) and `0.45s` golden row highlight flash upon objective progress/completion increments.

### Added (`P0` · `P1` · `P2` Full Upgrade — `FS-V030-FULL-UPGRADE`)
- **Settings Panel (`UI/SettingsPanel.lua`, `UI/Framework.lua`, `Core/ProfileManager.lua`)**:
  - Idempotent `_G.UISpecialFrames` registration (`ESC` closes `/fs`, never duplicates across opens or `/reload`).
  - 3 mutually exclusive tabs: `[모듈 · 세부설정]`, `[GJ 브리지 상태]` (live `ForeverSuite_GJBridge` status & ownership inspector), and `[골드 원장]` (session revenue/expense breakdown + reset button).
  - Per-module detail drawer exposing all configurable `ProfileManager` boolean keys (including `autoRepair`, `useGuildRepair`, `autoSellJunk`, `fastAutoLoot`, `applyQoLCVars`, `autoAccept`, `autoTurnIn`, `doubleClickFishing`, `fishingSoundBoost`, `lowHealthAlert`, `showCoordsOnWorldMap`, `enableWaySlash`, `hudUnlocked`, and Quest/Inventory/Economy toggles) with live runtime sync and read-only schema rollback protection.
  - Dynamic version banner (`v0.3.0 · 1.60.1 (16001)`) derived from TOC metadata + `GetBuildInfo()`.
- **Quest Tracker UX & Combat-Safe Item Pool (`UI/QuestTracker.lua`, `UI/QuestLogCollector.lua`, `UI/DefaultTrackerSync.lua`)**:
  - `Ctrl+LeftClick` opens quest details via combat-safe fallback chain (`QuestMapFrame_OpenToQuestDetails` → `QuestMapFrame_ShowQuestDetails` → `ToggleQuestLog` + `C_QuestLog.SetSelectedQuest`).
  - `Alt+LeftClick` (or `Shift+LeftClick` while a chat editbox is focused) inserts quest hyperlinks (`GetQuestLink`); `Shift+LeftClick` without chat focus toggles quest watch.
  - Hovering truncated `objective` rows displays full objective text + quest title in `GameTooltip`.
  - `[잠금]` pill button (`quest.trackerLocked`) and `/fs quest lock` freeze drag positioning while keeping row clicks active.
  - Pooled `SecureActionButtonTemplate` quest item buttons (`ForeverSuiteQuestItemBtn1..6`) strictly parented & anchored to `UIParent` and synchronized via `CombatQueue:RunOrDefer` (`0` taint / `0` `ADDON_ACTION_BLOCKED` in combat).
- **9-Class Buff & Weapon Enchant Audit + Cursor Coordinates (`Modules/Combat.lua`, `Modules/Map.lua`)**:
  - Expanded out-of-combat buff check across all 9 Classic classes (`MAGE`, `PRIEST`, `WARRIOR`, `DRUID`, `PALADIN`, `SHAMAN`, `WARLOCK`, `HUNTER`, `ROGUE`) using spell-family group variants + `GetWeaponEnchantInfo` for `ROGUE`/`SHAMAN`, with unlearned/resting/mounted/taxi/secret suppression.
  - Added WorldMap normalized cursor coordinates alongside player coordinates (`플레이어: X, Y  |  커서: X, Y`).
- **Inventory, Merchant & Profession Enhancements (`Modules/Inventory.lua`, `Modules/Utility.lua`, `Modules/Profession.lua`, `Modules/Economy.lua`)**:
  - Stack vendor value (`묶음 판매가(xN)`) for bag/slot stacks `N >= 2`, `[판매 보호됨]` tooltip badge, and duplicate-line guard (`NumLines`).
  - `/fs protect <아이템링크|itemID|list>` protection manager and `/fs sell` manual 12-item safe batch command with residual count notice when >12 grey items remain.
  - `classID == 7` (Trade Goods / fish) gather yield vs general loot separation with lossless async item-cache (`nil`) reconciliation and party loot filtering.
  - `/fs move` (`reset`) unified HUD unlock/drag/persistence for `ForeverSuiteBagHUD` and `ForeverSuiteHealthAlertFrame`, plus live `Economy` session gold ledger tooltip on `ForeverSuiteBagHUD` hover.
- **Architecture & Build Pipeline (`Core/MoneyLedgerQueue.lua`, `scripts/sync_upstream.py`, `scripts/package_release.py`)**:
  - Split `Core/Init.lua` (`Core/MoneyLedgerQueue.lua`) and `UI/QuestTracker.lua` (`UI/QuestLogCollector.lua`, `UI/DefaultTrackerSync.lua`), keeping all `UI/*.lua` modules under 700 lines with standardized `--` module contract headers across all 18 Lua files.
  - Hardened `sync_upstream.py` to preserve `patch_zip_url`/`patch_zip_sha256`, enforce `--expected-sha256` fail-closed before mutating pins, unwrap single-wrapper archives, write JSON atomically, and share `resolve_default_extract_dir` (`--print-extract-dir`) with `deploy_mac.sh`.

## [0.2.0] - 2026-11-10

### Added
- Regional (`ZONE`, current zone pinned first) and difficulty-tier (`LEVEL`) on-screen Quest Tracker HUD (`UI/QuestTrackerModel.lua`, `UI/QuestTracker.lua`).
- Upstream pin synced to `GodJohnson v5.0.213` (revision `565`, 21 folders) with personalized quest sound (`dingdong`) override in `ForeverSuite_GJBridge`.

## [0.1.0] - 2026-11-05

### Added
- Initial 3-Tier architecture (`GodJohnson` read-only base + `ForeverSuite` fault-isolated suite + `ForeverSuite_GJBridge` single-owner arbitrator) and deterministic Windows PE32+ 1-click installer (`ForeverSuite_Installer.exe`).
