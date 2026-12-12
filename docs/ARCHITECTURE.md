# ForeverSuite v7.0 — 통합 아키텍처 & 품질 계약서

## 1. 7-Layer 엄격 격리 & Strangler Fig 구조 (175 Lua Modules · `fsx check` AST 강제)

```text
ForeverSuite v7.0.0 (TOC Interface: 16001, 120105 | Client: wowf 1.60.1.71037)
├── ForeverSuite/ (165 Lua)
│   ├── Rank 0 · Domain/   (50 순수 Lua 모델 — _G / CreateFrame / WoW API 0건)
│   │   ├── Coexistence.lua          : 5상태 × 8이벤트(40셀) + 레이드/월드버프/클릭캐스트 외부 공존 정책
│   │   ├── DirectorModel.lua        : 6상태(EDIT_OVERRIDE > COMBAT > DEAD > FISHING > DIALOGUE > EXPLORATION) & 알파 매트릭스
│   │   ├── DataResolver.lua         : STATIC → LIVE → EMBEDDED(≤60KB) 3-계층 조회 & 매니페스트 호환성
│   │   ├── ProfileMigrationModel.lua: schemaVersion=6 Expand-Migrate, 기기 키 격리, _backup_v5 복원, 미래 스키마 Read-Only
│   │   ├── SetupPresetModel.lua     : 4종 플레이스타일 프리셋(leveling/dungeon/economy/minimal), Undo 키 플래너 & 5분 빠른 시작 힌트
│   │   ├── BiSBrowserModel.lua      : 9직업·레벨 맞춤 BiS 필터, 획득처 5종 분류, 실시간 귀속/경매 판별, 27전문화 가중치
│   │   ├── GoldGuideModel.lua       : 레벨별 골드 파밍 가이드 + MarketRankModel 실시간 경매 시세 랭킹
│   │   ├── CraftingProfitModel.lua  : Classic/Forever 24종 레시피 제작 수익 계산 (5% 수수료 · 시세 누락 Fail-Closed)
│   │   ├── ConsumablesModel.lua     : 6슬롯 소모품 바 활성 버프 잠금(ACTIVE_LOCKED) & 중복 섭취 방지
│   │   ├── InstanceLogModel.lua     : 5인 던전 슬라이딩 윈도우 5/h · 30/24h 락아웃 카운터 & 50런 링 버퍼
│   │   ├── WorldBuffModel.lua       : 오닉시아(6h)·네파리안(8h)·대족장(3h)·잔달라 렐름/진영 격리 외침 타이머
│   │   ├── AltInventoryModel.lua    : 부캐 휴식 XP 추정 · 새 우편 배지 · 자체 altLedger 툴팁 보유량
│   │   └── MailboxModel.lua         : Fail-Closed COD 제외 우편함 분석 모델 (비정수 인덱스·미상 COD 차단)
│   ├── Rank 1 · Api/      (15 어댑터 — SafeAPI, AddonProbe, Compat121, DataHub, EventBus, ProfileStore, GameAdapters + Adapters/{Duration,Map,Item,Fishing,Unit,Aura,Spell,Social})
│   ├── Rank 2 · Secure/   (5 전투 격리 — CombatQueue, QuestItemDock, PartyUnitButtonFactory, FishingCastButton, ConsumablesBarFactory · UIParent 직계 전용)
│   ├── Rank 3 · Blizzard/ (6 읽기 전용 HookScript 어댑터 — ObjectiveTracker, WorldMap, Tooltip, CharacterDock, ChatFrame, UnitRaidFrame · Bridges 참조 금지)
│   ├── Rank 3 · Bridges/  (11 외부 전문 앱 공식 API 브리지 — BridgeHost, Baganator, Syndicator, Auctionator, DialogueUI, Spoken, Platynator, RareScanner, EncounterTimeline, CooldownViewer, DamageMeter · Blizzard/Features 참조 금지)
│   ├── Rank 4 · UI/       (17 렌더링 코어 — PixelUtil, Tokens, Draw, Motion, NineSlice, Widgets + Widgets/{Arrow3D,Containers,Controls,Inputs,ListComposites,TextComposites}, CompositeWidgets, VirtualList, HudLayout, Director, CommandHub)
│   └── Rank 5 · Features/ (61 기능/HUD/페이지 — HomePage, BiSBrowserPage, GoldGuidePage, ProfessionPage, SetupWizard, CommandPalette, ConsumablesBarHud, InstanceTrackerModule, WorldBuffModule, PartyGridHud, MailboxModule, Utilities/{Bookmarks,Gdkp,Render}, Boot/{Schemas,Events,Slash}, Bootstrap)
├── ForeverSuite_Data/ (9 Lua · LoadOnDemand: 1 · manifest.lua · 0-Pack 생존)
└── ForeverSuite_Media/ (1 Lua · Burnished Gold 9-Slice · 12-Layer 3D 화살표 · 4종 큐레이션 사운드)
```

> **정적 & 런타임 품질 게이트 (`tools/fsx`)**:
> - `cargo test`: 35개 Rust 단위 테스트 (AST 레이어 격리, `D1` 레거시 SV 쓰기 차단, `A0` 배선·데이터 진정성, `@secret` 데이터플로, DB2 컴파일러, 2-파일 패키징, 외부 백업·원자적 롤백, `taint-report` Fail-Closed 판정)
> - `fsx check`: 175 Lua 파일 TOC↔디스크 정합성, 1.60.1 API 화이트리스트, 7-Layer 역참조 차단, `Blizzard/ SetScript` 금지, `Secure/` `UIParent` 강제, `@secret` 데이터플로 차단
> - `fsx data audit --v2-root v2`: 180 샤드 · 65,457행 DB2 참조 무결성 검증 (0 missing catalog refs · 더미/부위명 오분류 0건)
> - `fsx test v2`: 임베디드 Lua 5.1 VM (`mlua`) 78개 통합 테스트 스위트 (Secret Proxy 퍼징 · UI 겹침 0건 · 674 애셋 무결성 · A1~A10 & SetupWizard 프리셋/Undo 회귀 포함)
> - `fsx taint-report`: WoW `Logs/taint.log` + SavedVariables 파싱, ForeverSuite vs 서드파티 분리 집계, `--out` JSON 증거 번들, ForeverSuite 귀속 오염 시 Fail-Closed(exit 1)

---

## 2. 핵심 불변식 (Invariants)

1. **Zero-Taint & `Blizzard ⊥ Bridges` 격리**:
   - `Blizzard/` 계층은 `HookScript`만 허용하며 Blizzard 프레임에 필드를 쓰거나 `SetScript`를 호출할 수 없습니다.
   - `Blizzard/`와 `Bridges/`는 상호 참조가 금지되어 외부 애드온 오류가 Blizzard 후크로 전파되지 않습니다.
   - 모든 `SecureActionButtonTemplate`은 `Secure/` 계층에서만 `UIParent` 직계 자식으로 생성합니다.
2. **`C_Secrets` 불투명 바인딩 (`I1`/`I2` & AC-6)**:
   - 전투 중 오라/쿨다운 지속시간은 `Api/Adapters/Duration.lua`의 `C_DurationUtil.CreateDurationTextBinding` 및 `C_UnitAuras.GetAuraApplicationDisplayCount`로 불투명 전달되며 `ProcCooldownHud`·`CombatHudPack`에 실전 연결되어 있습니다.
   - `fsx check`의 `check_secret_dataflow`가 `@secret` 변수의 산술·비교·문자열 결합·`tostring`/`format`·단독 진리 분기를 CI 단계에서 차단합니다.
3. **SavedVariables 무손실 확장 (`D1`) & Fail-Closed 안전성**:
   - 활성 SavedVariables는 `ForeverSuiteV2DB` / `ForeverSuiteV2CharDB` (`schemaVersion = 6`)이며, 레거시 `ForeverSuiteDB` / `ForeverSuiteCharDB` 쓰기는 `fsx check`에서 차단합니다.
   - `schemaVersion > 6` 감지 시 자동 `FUTURE_SCHEMA_READONLY` 모드로 진입하며, 우편함 일괄 수령(`MailboxModel`/`MailboxModule`)은 `cod > 0`뿐 아니라 Secret/미상 COD까지 모두 제외하는 Fail-Closed 정책을 강제합니다.
   - `/fs setup` 플레이스타일 프리셋 적용은 OOC에서만 허용되며, 모든 변경 키의 원본 값을 `_setupUndoSnapshot.presetValues`에 기록해 `/fs setup undo`로 1클릭 완전 복원합니다.
4. **유휴 `0.00ms` 성능 & Zero Fabricated Status**:
   - `Director`의 60Hz `_tweenFrame`, `CharacterDockPanel`의 0.15s 티커, `WorldMapOverlay` 좌표 티커는 비활성·수렴 즉시 정지합니다.
   - API·데이터팩·소지 골드·시세 조회 실패 시 가짜 수치(`0골드`, `0ms`) 대신 명시적 미확인 상태(`nil`/`?`)를 표시합니다.
5. **원자적 배포 · 2-파일 분리 패키징 · 외부 백업 격리**:
   - `fsx install`은 백업을 WoW `AddOns/` 외부(`~/.foreversuite/backups`)에 SHA-256 `manifest.json`과 함께 저장(`--keep 2` 회전)하며, `fsx rollback`으로 1명령 원복합니다.
   - 릴리스 아카이브(`fsx package --max-mb 18 --datapack-max-mb 30`)는 Core 3-폴더 ZIP과 선택 DataPack ZIP을 분리 생성하고 `ForeverSuite_Dev/`·`Private/` 유입을 차단합니다.
