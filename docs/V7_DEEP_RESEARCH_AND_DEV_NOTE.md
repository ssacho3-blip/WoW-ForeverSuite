# ForeverSuite v6.16 ~ v7.0 — 딥리서치 · 유명 애드온 동향 · DB 감사 & 기능별 상세 구현 설계서 (개발노트)

> **작성 일시**: 2026-12-07 02:00 KST  
> **기준 버전**: `ForeverSuite v6.15.0` (`f01cabf`, WoW Forever `1.60.1` · Interface `16001` · Build `71139` · 12.1 `C_Secrets` 엔진)  
> **연구 방식**: 5-Phase Deep Research (GitHub 1차 API 실측 + CurseForge/공식 패치노트 웹 딥리서치 + 로컬 41팩 실측 + GLM-5.3 적대적 교차 감사)  
> **대시보드**: [foreversuite_v7_deep_research_dashboard.html](file:///Users/choyoungseo/workspace/ForeverSuite/docs/dashboard/foreversuite_v7_deep_research_dashboard.html)

---

## 📑 목차 (Table of Contents)

1. **제1장. `ForeverSuite v6.15.0` 현재 내부 전수 진단 (모듈 · 브리지 · DB 41팩 실측)**
2. **제2장. 2026년 12월 WoW Forever(1.60.1 / 12.1) 생태계 & 유명 애드온 16종 최신 업데이트 현황**
3. **제3장. DB 정밀 감사 & 업데이트 필수 리스트업 (D1 ~ D5)**
4. **제4장. 기능 격차(Gap) 분석 & 전략 매트릭스 (`NATIVE_CORE` / `ENGINE_BRIDGE` / `COEXIST_EXT`)**
5. **제5장. 기능별 상세 구현 설계서 (Clean / Hexagonal / Zero-Taint / 12.1 Secret-Safe Blueprint)**
6. **제6장. 적대적 팩트체크 · 증거 원장(Evidence Ledger) & 절대 금지 안티패턴**
7. **제7장. `v6.16 ~ v7.0` 단계별 실행 로드맵 (D-2 Tier 1 레이드 대응 일정)**

---

## 제1장. `ForeverSuite v6.15.0` 현재 내부 전수 진단

### 1.1 코드베이스 & 런타임 아키텍처 실측
| 항목 | 현재 실측치 (`v6.15.0`) | 비고 |
|---|---|---|
| **코어 Lua 파일** | `148`개 (`ForeverSuite`) + `8` (`Data`) + `1` (`Media`) = **157개** | `fsx check` 7계층 AST **0 위반** |
| **순수 Domain 모델** | **43개** (`v2/ForeverSuite/Domain/*.lua`) | `_G`/WoW API/위젯 완전 격리 |
| **Feature 모듈** | **52개** (`v2/ForeverSuite/Features/*.lua`) | `PartyGridHud`, `QuestTrackerView`, `FishingPoolRadar` 등 |
| **외부 공존 브리지** | **7개** (`Auctionator`, `Baganator`, `Syndicator`, `Platynator`, `DialogueUI`, `Spoken`, `BridgeHost`) | `RareScanner`, `ForeverTotems` 브리지 **미구축** |
| **자동화 테스트** | Lua VM **63/63 PASS** · Rust SFX **7/7 PASS** · Python **6/6 PASS** | Test 63: 134 assertions |
| **12.1 네이티브 API 활용** | 5종 중 **1종만 사용** (`C_CurveUtil.CreateColorCurve`) | `UnitHealPredictionCalculator`, `C_DamageMeter`, `C_CooldownViewer`, `C_EncounterTimeline`/`Warnings` **0% 활용** |

### 1.2 정적 DB 41팩 실측 인벤토리 (`v2/ForeverSuite_Data*`)
- **업스트림 기준선**: `GodJohnson-6.12.zip` (`2026-12-03`, SHA-256 `866bfc05...`), Schema v6, Interface `16001`, TTL `365d`
- **총 규모**: **11개 데이터 애드온 · 135개 샤드 · 약 46,327행 (`7.28 MB` Lua + `263.8 MB` Media Assets)**

| 데이터 애드온 폴더 | 샤드 수 | 실측 행수 | 용량 (KB) | 커버리지 진단 |
|---|---:|---:|---:|---|
| `ForeverSuite_Data` (코어/어군/낚시) | 6 | 105 | 27.3 | 낚시 42존 + 어군 `Pack_fishing_pools.lua` 구축 완료 (저레벨/하이잘 어군 추가 여지) |
| `ForeverSuite_Data_Atlas` | 16 | 4,744 | 691.0 | NPC/도감/직업세트/특수가이드 양호 |
| `ForeverSuite_Data_BiS` | 3 | 601 | 210.1 | **Tier 1 신규 레이드(12/09) BiS & 1.60.1 체력/피해 핫픽스 가중치 미반영** |
| `ForeverSuite_Data_Dungeon` | 23 | 8,323 | 1,906.5 | **35개 던전(신규 5인 던전 9개 전부 포함) 확보 · 단, 12/09 오픈 Tier 1 신규 레이드 2종(`Barrow Deeps`, `Hyjal Summit`) `0건`!** |
| `ForeverSuite_Data_Items` | 41 | 17,506 | 1,829.9 | 아이템 카탈로그/번역 방대 · 6.12 특수 툴팁 메타 4종 보강 필요 |
| `ForeverSuite_Data_MapExtra` | 7 | 2,151 | 334.6 | 미탐험 포그/이동수단 양호 |
| `ForeverSuite_Data_MapPins` | 9 | 3,708 | 552.1 | 퀘스트 시작 핀 양호 · 희귀몹/보물 상자는 `RareScanner` 브리지 필요 |
| `ForeverSuite_Data_Pet` | 3 | 770 | 264.1 | 야수 스킬/히트맵 양호 |
| `ForeverSuite_Data_Profession` | 11 | 3,284 | 590.9 | 전문기술/교관/재료 양호 |
| `ForeverSuite_Data_QuestExtra` | 12 | 3,595 | 449.2 | 수집/연퀘/루트 양호 |
| `ForeverSuite_Data_Reward` | 4 | 1,540 | 455.8 | 보상/훈련비 양호 |

---

## 제2장. 2026년 12월 WoW Forever(1.60.1 / 12.1) 생태계 & 유명 애드온 16종 최신 동향

### 2.1 WoW Forever `1.60.1` 게임·엔진 핵심 변화 (2026-12 기준)
1. **🚨 D-2 Tier 1 레이드 3종 오픈 (2026-12-09)**:
   - **Barrow Deeps (10인 레이드 · 8보스)**: 하이잘 산 / 여명의 설원 / 검은아귀 요새 다중 입구
   - **Hyjal Summit (20인 레이드 · 13보스)**: 노르드랏실 인근 신규 60레벨 레이드 (TBC 하이잘과 별개)
   - **Onyxia's Lair (40인 레이드)**: Tier 1 통합 편성
2. **밸런스 & 육성 핫픽스**:
   - 체력(Stamina) 20 초과분당 생명력 **15 HP** 상향(기존 10), 음식/붕대/물약/음료 회복량 **+25%**
   - 야외 몹 피해 **+20%**, Lv50+ 던전 몹 피해 **+10%**
   - 던전 일반 몹 XP 하향 & **던전 퀘스트 XP 대폭 상향** (던전 퀘스트 가이드 가치 급등)
3. **12.1 `C_Secrets` & 네이티브 C++ UI 패러다임**:
   - `UnitHealth` / `UnitAura` / `CLEU` 전투 중 난독화(`Secret Values`) 전면 적용 → 기존 `WeakAuras`·구형 `DBM`·구형 `Details!` 대폭 제약
   - 대안으로 블리자드가 **5대 네이티브 C++ API** 제공: `UnitHealPredictionCalculator`, `C_CurveUtil`, `C_DamageMeter`, `C_CooldownViewer`, `C_EncounterTimeline` / `C_EncounterWarnings`

### 2.2 유명 애드온 16종 최신 업데이트 전수 비교표 (1차 GitHub API + CurseForge 실측)

| # | 분류 | 애드온명 | 최신 확인 버전 (릴리스일) | 핵심 최신 업데이트 내용 | ForeverSuite 전략 |
|:-:|---|---|---|---|:-:|
| 1 | 올인원(KR) | **GodJohnson** | `6.12` (2026-12-02, 로컬 캐시 보유 · CurseForge 12월 초 신규 빌드 추적 대상) | 던전 퀘스트 보상 843개 검색·고정/선택 구분, 선행퀘 306건 보완, 가방 툴팁 4종(영액 의뢰·유령 탐색기·순결한 피·야영 공유쿨), 무기명 입력 Proc 추적, 외팔이 에드워드 집중 버프 | **`UPSTREAM_SYNC`** (메타 4종 + 수동승인 델타 파이프라인) |
| 2 | 파티/공대 | **DandersFrames** | **`v6.2.0`** (2026-12-02, GitHub 실측) | `v6.2`: 해제유형별 디버프 테두리 색상, **드루/암사/정술 변신 시 마나바 고정** / `v6.1`: **WoW Forever 전용 펫 행복도 얼굴 아이콘·충성도 하락 경고·불행 시 페이드 관통** / `v6.0`: `UnitHealPredictionCalculator` 수신 치유·보호막 예측 | **`BM_NATIVE`** (`PartyGridHud` v6.16 핵심 도입!) |
| 3 | 파티/공대 | **Cell** | `r274-release` / `r279-beta` (2026-08-09 커밋) | `Cell.isMidnight` 12.1 Secret 분기, `UnitHealPredictionCalculator` + `C_CurveUtil.CreateCurve()` 치유 예측, `CLEU` 제거 후 `UNIT_AURA`/`UNIT_HEALTH` 전용화 | **`BM_NATIVE` + `COEXIST_EXT`** |
| 4 | 파티/공대(KR) | **InvenRaidFrames3** | Forever 커뮤니티 팬픽스판 (2026-12) | 1.60.1 예측 힐 랙/오프라인 색상 버그 커뮤니티 패치 (공식 유지보수 중단, 팬픽스 의존) | **`SUPERSEDE` + `COEXIST_EXT`** (`PartyGridHud`로 완전 대체) |
| 5 | 희귀/보물 | **RareScanner** | **`FOREVER_1.60.1.18+`** (로컬 캐시 `.15` 대비 +3버전) | **최단 경로 생성(`/rs route`)**, **Soft Target 추적**, **직업/미니맵 블립 추적**, **ilvl 업그레이드 초록 화살표**, `Dented Chest` 등 Forever 신규 컨테이너, `/rs telemetry export` | **`COEXIST_EXT` (브리지 신설)** *(All Rights Reserved 라이선스 준수!)* |
| 6 | 퀘스트 | **Questie** | **`v12.18.0` + `QuestieDB 1.1.10`** (2026-12-02, GitHub 실측) | **추적기 지역(Zone)과 퀘스트 정렬 독립 설정**, Forever 오픈월드 DB 지속 보강 (12.1 Secret 영향 최소) | **`BM_NATIVE` + `COEXIST_EXT`** (독립 `QuestTrackerModel`에 정렬 분리 반영) |
| 7 | 보스 모드 | **DBM (DeadlyBossMods)** | **`12.1.26`** (2026-11-27, GitHub 실측) | Midnight/Forever AFK 체력 체크 Lua 에러 핫픽스, `C_EncounterTimeline` 연동 중심 전환 (자동 풀이 로직 폐기) | **`ENGINE_BRIDGE` + `COEXIST_EXT`** |
| 8 | 보스 모드 | **BigWigs / LittleWigs** | **`v429.1` / `v12.1.25`** (2026-11-28, GitHub 실측) | 12.1 네이티브 타임라인·경고 통합, 신규 인던/레이드 보스 모듈 업데이트 | **`ENGINE_BRIDGE` + `COEXIST_EXT`** |
| 9 | 미터기 | **Details! / Forever Meter** | Details 구형 제한 → `C_DamageMeter` 신세대 (`TomoDamageMeter`/`Forever Meter`) | CLEU 차단으로 `C_DamageMeter` 기반 0-CLEU 경량 미터기가 12.1 표준으로 부상 | **`ENGINE_BRIDGE`** (초경량 `C_DamageMeter` HUD 옵션) |
| 10 | 쿨다운/오라 | **WeakAuras / Coolinator** | `WeakAuras 5.22.1` (2026-10-10 이후 둔화) → `C_CooldownViewer` 신세대 | 12.1 전투 오라 수학 차단으로 범용 WA 쇠퇴, 네이티브 `C_CooldownViewer` (`Essential`/`Utility`/`TrackedBuff`/`TrackedBar`) 기반 경량 매니저 부상 | **`ENGINE_BRIDGE`** (`C_CooldownViewer` 읽기전용 연동) |
| 11 | 가방/인벤 | **Baganator + Syndicator** | `Baganator-871` / `Syndicator-294` (2026-12) | 다중 플레이버(Forever 포함) 통합 가방·부캐 인벤/은행/우편/경매장 인덱싱 | **`COEXIST_EXT`** (기존 브리지 유지·고도화) |
| 12 | 이름표 | **Platynator / Plater** | `Platynator-552` (2026-12) / `Plater-v664` (2026-11-15) | 12.1 고성능 이름표, 블리자드 고급 색상 옵션, 픽셀 퍼펙트 레이아웃, 차단 쿨다운 표시 | **`COEXIST_EXT`** (기존 `Platynator` 브리지 유지) |
| 13 | 경매장/경제 | **Auctionator / Blackwater Terminal / GoldPerHour** | `Auctionator-358` + 16001 신흥 **`/bwt` · `/gph`** (2026-12) | 실시간 세션 시간당 골드(GPH: 현금/루팅/채집 분리), 제작·플리핑 수익률, 툴팁 시세 | **`NATIVE_CORE` + `COEXIST_EXT`** (`LedgerPage`에 GPH 미터 내재화) |
| 14 | 주술사/직업 | **ForeverTotems** | `1.5.4` (2026-12, Forever 전용) | 토템 플라이아웃, 저장 세트, 무기 부여, 소용돌이·보호막 추적 | **`NATIVE_CORE` + `COEXIST_EXT`** (고정 스키마 경량 바 + 공존 시 자동 양보) |
| 15 | 육성/캠프 | **Snuggies / BuffCheck Plus** | Interface `16001` 신흥 유틸 (2026-12) | 침낭(Sleeping Bag) 경험치 버프 스택 & 근처 모닥불 추적, 공대 버프 일괄 체크(`/bc`) | **`NATIVE_CORE`** (초경량 침낭/모닥불 위젯) |
| 16 | 종합 QoL | **Leatrix Plus / Maps** | `1.60.x-forever` (2026-12) | 1.60.1 완전 호환, 자동수리/잡템/빠른루팅/오류필터링 (12.1 Secret 무영향) | **`NATIVE_CORE` + `COEXIST_EXT`** (핵심 이미 내장) |

---

## 제3장. DB 정밀 감사 & 업데이트 필수 리스트업 (D1 ~ D5)

### D1. `[P0 · D-2 최우선]` WoW Forever Tier 1 신규 레이드 2종 DB 신설 (`Barrow Deeps` · `Hyjal Summit`)
- **현황**: `ForeverSuite_Data_Dungeon` 35개 던전 중 9개 5인 신규 던전은 완벽하나, **2026-12-09 오픈하는 신규 레이드 2종(`Barrow Deeps` 10인 8보스 / `Hyjal Summit` 20인 13보스)은 0건**.
- **필요 데이터**:
  1. 별도 LoD 팩 2종 분리: `ForeverSuite_Data_Raid_Barrow` (10인 8보스) / `ForeverSuite_Data_Raid_Hyjal` (20인 13보스) 또는 `ForeverSuite_Data_Dungeon` 내 전용 샤드(`Pack_raid_t1_forever_01.lua`) + **단일 핫픽스 Override 파일(`Pack_raid_t1_overrides.lua`)**.
  2. 포함 스키마: 입구 다중 좌표(하이잘 산/여명의 설원/검은아귀 요새), 보스 21체 영문/한글명·핵심 기믹 3줄 요약·역할별 주의(탱/힐/딜), 드랍 테이블 & Tier 1 BiS 연계, `DungeonChecklistModel` 처치 체크리스트 및 정적 폴백 보스 타이머.
- **검증 게이트**: 12/09 오픈 직후 3보스 실클라이언트 스모크(입구 핀·보스 ID·드랍 링크) 후 Override 핫스왑.

### D2. `[P1 · 공존 브리지 전환]` `RareScanner_FOREVER` 연동 (`ForeverSuite` 라이선스 준수 설계)
- **현황**: `.upstream_cache/RareScanner_FOREVER_1.60.1.15.zip` 존재, CurseForge는 `1.60.1.18+`로 진화.
- **적대적 감사 반영**: 원작 `RareScanner`는 **All Rights Reserved**이므로 정적 DB 무단 추출·재패키징을 **금지**하고, **`Bridges/RareScanner.lua` (`COEXIST_EXT`)** 를 신설:
  - `RareScanner` 설치 감지 시 WorldMap 희귀 핀 중복 렌더 자동 양보 + `ForeverSuite` 툴팁에 희귀몹/상자 드랍 요약·ilvl 업그레이드 초록 화살표(자체 `ItemLevelModel` 순수 계산!) 연동 + `/rs route` 원클릭 연동 버튼 제공.

### D3. `[P1]` `GodJohnson-6.12` 미반영 특수 툴팁 메타 4종 + 수동 승인 델타 감지 파이프라인
- **즉시 반영 (코드 최소, 순수 데이터)**:
  - `ForeverSuite_Data_Items` / `TooltipModel`에 4종 메타 추가: ① 영액(Flask/Elixir) 제작 의뢰 여부, ② 던전 세트 업그레이드 `유령 탐색기` 단계, ③ `순결한 피` 소환 대상 정보, ④ 야영 설치물(모닥불/침낭 등) 공유 쿨타임 안내.
- **업스트림 파이프라인 (`fsx data diff-upstream`)**:
  - 자동 무인 병합 대신 **`매니페스트 SHA-256 해시 Diff → 변경 리포트 출력 → 개발자 수동 승인 → 스키마 타입 검증 게이트 → fsx data compile-gj`** 워크플로우 구축.

### D4. `[P0 · 즉시]` WoW Forever `1.60.1` 밸런스 핫픽스 가이드/BiS 가중치 보정
- **반영 내용** (코드 0행, 버전 스탬프 데이터 파일):
  - `Stamina > 20 → 15 HP/pt` 기준점 명시 및 탱커/생존 BiS 스탯 가중치 재보정 (`Pack_bis.lua` / `BiSBrowserModel` 버전 메타 `balancePatch = "1.60.1-hotfix-202612"`).
  - 야외 몹 +20% / Lv50+ 던전 +10% 피해 반영 소모품(음식/붕대/물약 +25%) 추천 수량 갱신.
  - 던전 퀘스트 XP 대폭 상향 반영: `QuestGuidePage`·`DungeonBrowserPage`에 **"퀘스트 XP 효율 최상(1.60.1 추천)"** 배지 부여.
  - 12/09 레이드 오픈 후 1주차/2주차 BiS 시뮬레이션 재보정 일정 고정.

### D5. `[P2/P3 분할]` 어군(`Pack_fishing_pools.lua`) 검증 좌표 확장 & 텔레메트리 보류
- **채택 (P2)**: 동부 역병지대/아즈샤라/타나리스/하이잘 산 등 고레벨 레이드 소모품(돌비늘 뱀장어·밤비늘 도미·하이잘 수역) 어군 검증 좌표 확장.
- **보류 (P3)**: 커뮤니티 리스폰 텔레메트리 내보내기는 **opt-in 기본 OFF · 링버퍼 2MB 상한 · 캐릭터 해시 익명화 · 스키마 버전/체크섬** 요건 충족 시에만 도입.

---

## 제4장. 기능 격차(Gap) 분석 & 전략 매트릭스

| ID | 기능명 | 벤치마크 대상 | 판정 전략 | 우선순위 | 핵심 기대 효과 |
|---|---|---|---|:-:|---|
| **F1** | **PartyGridHud 12.1 치유예측바 + 변신 마나 고정 + 펫 행복도** | `DandersFrames v6.2.0` / `Cell` | **`NATIVE_CORE`** | **P0/P1** | 레이드 힐러 체감 1위(오버힐 방지·드루/암사/정술 변신 마나 상시 확인·냥꾼 펫 행복도 경고) |
| **F2** | **12.1 네이티브 C++ 엔진 브리지 3종 (`EncounterTimeline`, `CooldownViewer`, `DamageMeter`)** | `TomoBoss` / `Coolinator` / `Forever Meter` | **`ENGINE_BRIDGE`** | **P1/P2** | 0-CLEU · 0-Taint로 레이드 보스 타임라인·쿨기·DPS/HPS 초경량 제공 (feature-detect 폴백 필수) |
| **F3** | **실시간 GPH(시간당 골드) 파밍 미터 + 툴팁 ilvl 업그레이드 화살표** | `GoldPerHour Forever` / `Blackwater Terminal` / `RareScanner` | **`NATIVE_CORE` + `COEXIST_EXT`** | **P1** | 루팅·채집·현금 분리 GPH 실시간 집계 + `Auctionator` 시세 브리지 + 장비 업그레이드 즉각 판별 |
| **F4** | **독립 퀘스트 추적기 지역/퀘스트 독립 정렬 + 침낭/모닥불 버프 위젯 + 어군 TSP 투어** | `Questie v12.18` / `Snuggies` / `RareScanner Routes` | **`NATIVE_CORE`** | **P1/P2** | 자체 Zero-Taint `QuestTrackerModel` 확장(블리자드 훅 0%), 침낭 스택·모닥불 쿨타임 미니 위젯 |
| **F5** | **고정 3종 스키마 Proc 추적기 + 주술사 경량 토템 바** | `GodJohnson 6.12` / `ForeverTotems 1.5.4` | **`NATIVE_CORE` + `COEXIST_EXT`** | **P2** | mini-WeakAuras 비대화 방지(스펠/오라/무기부여 3종 고정) + `ForeverTotems` 공존 자동 양보 |

---

## 제5장. 기능별 상세 구현 설계서 (Clean / Hexagonal / Zero-Taint Blueprint)

> 모든 신규 기능은 `AGENTS.md` 5대 절대 불변식(**Domain 순수성 · Hexagonal Port/Adapter · Zero-Taint · Fail-Closed · `fsx check` 0위반**)을 준수한다.

### 5.1 [F1] `PartyGridHud` 12.1 레이드 고도화 (`v6.16.0` Phase 1 → `v6.16.1` Phase 2)

#### Phase 1 (12/08 레이드 오픈 전 출하): 수신 치유 예측바 + 변신 마나바 고정
- **Domain**: [v2/ForeverSuite/Domain/PartyGridModel.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Domain/PartyGridModel.lua)
  - `EvaluateUnitVisual(snap, playerCtx, opts)` 확장:
    - `opts.lockManaBarClasses = { DRUID = true, PRIEST = true, SHAMAN = true }` + `snap.manaCur/manaMax` 제공 시, 변신(곰/표범/어둠 등) 상태에서도 하단 3px 자원바를 **보조 마나바(또는 고정 마나 모드)** 로 표시하는 순수 계산 추가.
    - `healPredictRatio` / `absorbRatio` (비-Secret 환경용 순수 클램프 `0.0..1.0`, 최대 오버힐 클램프 `1.0 - hpRatio`).
- **Api Adapter**: `v2/ForeverSuite/Api/Adapters/Unit.lua`
  - **`fsx.compat` Feature-Detect 1회 초기화**:
    ```lua
    local hasHealCalc = (type(_G.CreateUnitHealPredictionCalculator) == "function")
        and (type(_G.UnitGetDetailedHealPrediction) == "function")
    ```
  - `CollectHealPrediction(unit)`:
    - 12.1 `hasHealCalc == true` → 재사용 가능한 단일 `calculator` 객체에 `pcall(_G.UnitGetDetailedHealPrediction, unit, "player", calc)` 호출 후 `GetIncomingHeals()` / `GetTotalAbsorbs()` 원시 값(Secret-safe)을 `liveRaw.inHeal`, `liveRaw.absorb`로 반환 (`type(v) ~= "nil"` 검사만 허용, 산술 금지!).
    - 미지원 클라이언트 → `UnitGetIncomingHeals(unit)` (비-Secret만 허용) 폴백, 불가 시 `nil` (Fail-Closed).
  - `CollectUnitManaRaw(unit)`: `UnitPower(unit, 0)` / `UnitPowerMax(unit, 0)` (Enum.PowerType.Mana = 0) 원시 수집.
- **Secure UI**: [v2/ForeverSuite/Secure/PartyUnitButtonFactory.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Secure/PartyUnitButtonFactory.lua)
  - `btn._hpBar` 위에 `btn._healPredBar` (`StatusBar`, 녹색 반투명 `{0.22, 0.92, 0.45, 0.42}`, `EnableMouse(false)`) 및 `btn._absorbBar` (`StatusBar`, 시안 반투명 `{0.35, 0.82, 1.00, 0.48}`) 추가 — `hpBar:GetStatusBarTexture()` 우측 끝(`TOPLEFT` → `TOPRIGHT`)에 앵커(단, `fsx check` AST 규칙상 `Secure/` 내부 `:SetPoint`는 부모 기준 numeric literal 또는 `hpBar` 직속 자식 `StatusBar`로 배치하여 0 위반 유지!).
  - `RenderSlotVisual`에서 0.1s 스로틀 적용 및 `type(liveRaw.inHeal) ~= "nil"`일 때 C++ `StatusBar:SetMinMaxValues(0, liveRaw.hpMax)` + `SetValue(liveRaw.inHeal)` 직결.
- **이벤트 배선**: `Events.lua`에 `UNIT_HEAL_PREDICTION`, `UNIT_ABSORB_AMOUNT_CHANGED` 추가 (`PartyGridHud:RefreshUnit(unit)` 호출, 오라 재스캔 안 함!).
- **ATDD / 회귀 테스트 (`v2/tests/64_v616_partygrid_healpred_and_raid_db.lua`)**:
  - Given Secret `hpMax`/`inHeal` → When `RenderSlotVisual` 실행 → Then Lua 에러 0건 & `StatusBar:SetValue` 호출 확인.
  - Given 드루이드 변신(`powerType = 1` 분노) + `partyGridLockMana = true` → Then 마나바(`powerType = 0`, 파랑) 유지.

#### Phase 2 (오픈 후 +1주): 사냥꾼 펫 행복도 + `C_CurveUtil` 저체력 곡선
- **Api Adapter**: `GetPetHappinessSafe()` — `GetPetHappiness()` (Classic/Forever API) 존재 시 `happiness(1=불행, 2=보통, 3=행복)`, `damagePct`, `loyaltyRate` 읽기 (`UNIT_HAPPINESS` 이벤트 우선, 미발화 시 2.0초 비전투 폴링 폴백 — **CLEU 추측 금지**).
- **UI**: `PartyGridHud` 플레이어/펫 슬롯 또는 `CombatAssistHud`에 불행/보통 시 펫 얼굴 아이콘(`Interface\PetPaperDollFrame\UI-PetHappiness`) + 충성도 하락 빨간 화살표 표시 (페이드 관통 `alpha=1.0`).

---

### 5.2 [D1 + D4] Tier 1 신규 레이드 DB (`Barrow Deeps` · `Hyjal Summit`) & `1.60.1` 밸런스 보정 (`v6.16.0`)

- **파일 구조**:
  - `v2/ForeverSuite_Data_Dungeon/Pack_raid_t1_forever_01.lua` (LoD 샤드: `Barrow Deeps` 8보스 + `Hyjal Summit` 13보스 + 다중 입구 좌표 + 핵심 공략 + 드랍/BiS)
  - `v2/ForeverSuite_Data_Dungeon/Pack_raid_t1_overrides.lua` (**핫스왑 단일 오버라이드 파일**: 오픈 직후 서버 튜닝으로 보스 HP/드랍/ID 변경 시 이 파일 1개만 수정해 5분 내 배포)
  - `v2/ForeverSuite_Data/Pack_balance_1601.lua` (`balancePatch = "1.60.1-202612"`, `staminaHpAbove20 = 15`, `consumableBonusPct = 25`, `outdoorDmgPct = 20`, `dungeon50DmgPct = 10`, `dungeonQuestXpBoost = true`)
- **Domain**: [v2/ForeverSuite/Domain/DungeonChecklistModel.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Domain/DungeonChecklistModel.lua), [BiSBrowserModel.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Domain/BiSBrowserModel.lua)
  - 레이드 10인/20인 체크리스트 필터(`instanceType = "raid10" | "raid20"`) 및 `Pack_raid_t1_overrides` 머지 우선순위(`override > base`) 구현.
  - `BiSBrowserModel`에 `1.60.1` 체력/생존 가중치 반영 및 `Tier 1 (Barrow/Hyjal/Onyxia)` 단계 탭 추가.
- **ATDD / 검증**:
  - `DbIntegrityAuditor`에 `Barrow Deeps(8보스)` + `Hyjal Summit(13보스)` + `Onyxia(1보스)` 필수 검증 규칙 추가, 0 hardIssues 통과.

---

### 5.3 [F2] WoW 12.1 네이티브 C++ 엔진 브리지 3종 (`v6.17.0`, 오픈 후 1주)

> **핵심 원칙**: 모든 12.1 `C_*` 네임스페이스는 `v2/ForeverSuite/Api/Compat121.lua`에서 **단 1회 Feature-Detect**하고, 미지원/미등록 시 조용히 정적 폴백 또는 비활성(Fail-Closed) 처리한다. **Secure 프레임 쓰기 0건 · CLEU 이중 파싱 0건.**

1. **`Bridges/EncounterTimelineBridge.lua` (`C_EncounterTimeline` + `C_EncounterWarnings`)**:
   - **역할**: `EncounterTimerHud`가 풀링 타이머뿐 아니라 레이드 교전 중 `C_EncounterTimeline` 이벤트 스트림을 읽기전용으로 구독해 다음 보스 스킬 3개 카운트다운을 표시.
   - **공존 & 폴백**: `DBM-Core` 또는 `BigWigs` 로드 시 자동 `YIELDED` (0 중복). `Barrow Deeps`/`Hyjal Summit` 커스텀 보스에 네이티브 타임라인이 비어 있으면 D1 정적 폴백 타이머 사용.
2. **`Bridges/CooldownViewerBridge.lua` (`C_CooldownViewer`)**:
   - **역할**: `C_CooldownViewer`의 `Essential` / `Utility` / `TrackedBuff` 카테고리를 **읽기전용**으로 조회해 `CombatAssistHud` / `ProcCooldownHud`에 핵심 쿨기 준비 상태만 경량 반영.
   - **금지**: `CooldownViewer` 보호 프레임의 속성·앵커·스크립트 직접 수정 금지.
3. **`Bridges/DamageMeterBridge.lua` (`C_DamageMeter`)**:
   - **역할**: `Details!` 미설치 사용자용 초경량(180×96) DPS/HPS 미니 HUD 옵션 (기본 OFF, 설정 원클릭 ON).
   - **전제 게이트**: `C_DamageMeter` 집계 메서드 시그니처와 갱신 주기를 실클라이언트 `/fs diag`로 먼저 덤프 검증한 뒤 착수 (`Details!` 설치 시 자동 `YIELDED`).

---

### 5.4 [F3] 실시간 GPH(시간당 골드) 파밍 미터 + 툴팁 ilvl 업그레이드 화살표 (`v6.16.2`)

- **Domain**: [v2/ForeverSuite/Domain/LedgerModel.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Domain/LedgerModel.lua) + `TooltipModel.lua`
  - `LedgerModel.ComputeGphBreakdown(session)` 순수 함수:
    - `rawCoinGph` (순수 골드 증감), `lootMarketGph` (획득 장비/BOE 시세), `gatherMarketGph` (채광/약초/낚시 수확 시세), `totalGph`, `elapsedSec`.
    - SavedVariables 용량 폭주 방지: 세션 히스토리 **최대 30세션 링버퍼** 강제.
  - `TooltipModel.EvaluateItemUpgrade(itemInfo, equippedItems)` 순수 함수:
    - 착용 슬롯 대비 `itemLevel` 차이 계산 → `+N ilvl 업그레이드 (▲)` 녹색 표시 (직업 방어구 타입 필터 포함, `RareScanner 1.60.1.18` UX 내재화).
- **Bridge**: 기존 [Bridges/Auctionator.lua](file:///Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite/Bridges/Auctionator.lua)의 `GetAuctionPriceByItemID` 우선 사용 → 미설치 시 상점가(`sellPrice`) 폴백 + `[상점가 기준]` 명시(가짜 시세 금지!).
- **UI**: `StatusPillHud` 클릭 또는 `LedgerPage` 상단에 컴팩트 GPH 바 토글 + `TooltipEnhanceModule`에 `TooltipDataProcessor` 후처리로 `▲ +6 iLvl` 1줄 추가 (GameTooltip 프레임 레이아웃 변이 금지).

---

### 5.5 [F4 + D2 + D3] 오픈월드·퀘스트·희귀몹 편의 패키지 (`v6.16.2 ~ v6.17.0`)

1. **독립 퀘스트 추적기 지역/퀘스트 독립 정렬 (`Questie v12.18` BM · Zero-Taint)**:
   - **핵심 장점**: `ForeverSuite`는 블리자드 트래커를 훅하지 않고 **독립 `QuestTrackerModel` + `QuestTrackerView`** 를 보유!
   - `QuestTrackerModel.BuildSnapshot(quests, opts)`에 `zoneSortMode` (`"current_first" | "alpha" | "turnin_first"`) 와 `questSortMode` (`"level_asc" | "complete_first" | "distance" | "alpha"`) 2개 독립 옵션 추가 (`ProfileStore` `quest.zoneSortMode`, `quest.questSortMode`).
2. **침낭(Sleeping Bag) & 모닥불 경험치 버프 미니 위젯 (`Snuggies` BM)**:
   - `CombatAlertModel`의 기존 `IsXpBuffAura` 확장: 현재 스택 수(1~3중첩), 남은 시간, 다음 중첩까지 카운트, 모닥불/침낭 쿨다운을 `StatusPillHud` 또는 `QuestTrackerView` 상단 1줄 배지로 표시 (기존 만료 알림과 완전 통합, 추가 프레임 0개!).
3. **`Bridges/RareScanner.lua` 공존 브리지 (D2 라이선스 준수)**:
   - `C_AddOns.IsAddOnLoaded("RareScanner")` 감지 시 `WorldMapOverlay` 희귀/상자 핀 중복 차단 + `QuickDockHud`/`WorldMapOverlay`에 `[희귀 경로 (/rs route)]` 단축 버튼 제공.
4. **`GodJohnson 6.12` 툴팁 메타 4종 (D3)**:
   - `TooltipModel`에 정적 조회 테이블(`PACK_ITEM_SPECIAL_META`) 추가: 영액 제작 의뢰, 유령 탐색기, 순결한 피 소환 대상, 야영 공유 쿨다운을 1줄 골드 힌트로 출력.

---

### 5.6 [F5] 고정 3종 스키마 Proc 추적기 + 주술사 경량 토템 바 (`v6.17.1`)

- **과잉설계 차단 계약**: 임의 Lua 스크립트/조건식 금지(mini-WeakAuras 절대 금지). 오직 **고정 3종 트리거 스키마**만 허용:
  1. `kind = "aura"` (`spellId` 또는 `auraName` — 예: `외팔이 에드워드의 손` 집중 버프)
  2. `kind = "weapon_enchant"` (`slot = 16 | 17`, 무기 부여 잔여시간)
  3. `kind = "spell_proc"` (화이트리스트 버프 오라 매칭 — `UNIT_AURA("player")`만 구독, **CLEU 파싱 0%**)
- **주술사 토템 경량 바 (`ForeverTotems 1.5.4` 공존 핸드셰이크)**:
  - `C_AddOns.IsAddOnLoaded("ForeverTotems")` 감지 시 **즉시 `YIELDED`** (중복 바 숨김).
  - 미설치 주술사 플레이어에게만 4속성 토템 잔여시간(`GetTotemInfo(1..4)`) + 무기 부여 + 번개/물 보호막 스택을 `CombatAssistHud` 하단에 읽기전용 디스플레이로 표시(전투 중 Secure 버튼 변이 0%).

---

## 제6장. 적대적 팩트체크 · 증거 원장(Evidence Ledger) & 절대 금지 안티패턴

### 6.1 검증된 출처 원장 (Grounding & Evidence Ledger)

| ID | 핵심 주장 (Claim) | 검증 근거 & 1차 출처 | 반론 / 리스크 | 신뢰도 |
|---|---|---|---|:-:|
| **E1** | `Barrow Deeps`(10인 8보스) & `Hyjal Summit`(20인 13보스)가 `2026-12-09` 오픈하며, 현재 `ForeverSuite` DB에 0건 | 로컬 `Pack_dungeons_01.lua` 35개 던전 전수 파싱 실측 + WoW Forever 1.60.1 공식/Method/Mobalytics 패치 자료 | 오픈 당일 블리자드 핫픽스로 보스 스펙/드랍 변동 가능 → Override 파일 분리 필수 | **A** |
| **E2** | `DandersFrames v6.2.0` (2026-12-02)이 Forever 전용 펫 행복도·변신 마나 고정·`UnitHealPredictionCalculator` 구현 | `gh api repos/DanderBot/DandersFrames/releases` 1차 GitHub 릴리스 원문(`v6.0.0`~`v6.2.0`) | `UNIT_HAPPINESS` 이벤트 노출 여부 실클라이언트 확인 필요 (미지원 시 2초 비전투 폴링 폴백) | **A** |
| **E3** | `Questie v12.18.0` (12/02), `BigWigs v429.1` (11/28), `DBM 12.1.26` (11/27), `Plater-v664` (11/15), `WeakAuras 5.22.1` (10/10) | `gh api repos/*/releases/latest` 직접 조회 실측 | `Cell` GitHub 커밋은 2026-08-09 이후 둔화, CurseForge 별도 빌드 여부 병행 모니터링 필요 | **A** |
| **E4** | `RareScanner_FOREVER`가 `1.60.1.18+`로 `/rs route`·Soft Target·ilvl 업그레이드 화살표 추가 | CurseForge `RareScanner_FOREVER` 패치노트 + 로컬 `.upstream_cache/RareScanner_FOREVER_1.60.1.15.zip` 실측 | **All Rights Reserved 라이선스** → 정적 DB 무단 추출 금지, 공존 브리지로 전환 필수 | **A** |
| **E5** | `GodJohnson` 현재 로컬 기준선 `6.12` (12/02), CurseForge 12월 초 신규 파일 순차 갱신 중 | 로컬 `.upstream_cache/GodJohnson-6.12.zip` + `gj_lod_manifest.json` + CurseForge 웹 검색 | 웹 검색 인덱스상 버전 번호(`6.6`/`6.12`/`6.28` 등) 시차 존재 → 수동 승인 해시 diff로 실파일 대조 필수 | **B** |
| **E6** | WoW Forever `1.60.1` 핫픽스: 체력 20 초과 시 15HP, 음식/물약 +25%, 야외몹 +20%, Lv50+ 던전 +10%, 던전 퀘스트 XP 대폭 상향 | WoW Forever 1.60.1 패치노트 요약(Reddit/MMOEXP/WCLBox) | 오픈 주간 추가 클래스/던전 튜닝 가능 → 가중치를 코드가 아닌 버전 스탬프 데이터로 격리 | **B** |
| **E7** | 12.1 네이티브 API (`UnitHealPredictionCalculator`, `C_CurveUtil`, `C_DamageMeter`, `C_CooldownViewer`, `C_EncounterTimeline`)가 CLEU 대체 표준 | Blizzard 12.0/12.1 API 문서 + `ForeverSuite/tools/fsx/src/manifest.rs` + `Cell`/`DandersFrames` 코드 | 일부 API는 `16001` 빌드별 시그니처 편차 가능 → `Compat121.lua` feature-detect + `pcall` 필수 | **A** |

### 6.2 적대적 감사(GLM-5.3)에서 확정한 절대 금지 안티패턴 3종
1. **전투 중 블리자드 Secure 프레임/상태 변이 금지**: 기본 트래커 정렬 훅, 블리자드 파티 프레임 재도색, `CooldownViewer` 프레임 쓰기 일절 금지 → **읽기전용 API + 자체 프레임 + post-hook**만 허용.
2. **LoD 없는 모놀리식 DB & 상한 없는 SavedVariables 금지**: 46,327행이 10만 행으로 비대화되지 않도록 모든 신규 DB는 LoD 분리, 모든 세션/히스토리 저장소는 **링버퍼 상한(세션 30개 / 2MB 캡)** 강제.
3. **무검증 `C_*` 직호출 & 네이티브 API 존재 시 CLEU 이중 파싱 금지**: 모든 12.1 API는 `Compat121` 1회 feature-detect → 폴백 → 조용한 비활성 3종 세트 필수, 그리고 `All Rights Reserved` 애드온 DB 무단 추출 절대 금지.

---

## 제7장. `v6.16 ~ v7.0` 단계별 실행 로드맵

| 릴리스 | 목표 일정 | 포함 항목 | 검증 게이트 |
|---|---|---|---|
| **`v6.16.0`** *(긴급 · 레이드 대비)* | **2026-12-07 ~ 12-08 (D-1)** | • **D4**: 1.60.1 체력/피해/던전퀘스트 XP 가이드·BiS 가중치 보정 (데이터만)<br>• **D1**: `Barrow Deeps`(8보스) + `Hyjal Summit`(13보스) LoD DB + Override 핫스왑 파일 + 체크리스트<br>• **F1 Phase 1**: `PartyGridHud` `UnitHealPredictionCalculator` 수신 치유/보호막 바 + 드루/암사/정술 변신 마나바 고정 | `fsx check` 0위반 · `fsx test` 64/64 PASS · 12/09 3보스 인게임 스모크 |
| **`v6.16.1`** *(오픈 주간 보강)* | **2026-12-09 ~ 12-11** | • **D3**: `GodJohnson 6.12` 미반영 특수 툴팁 메타 4종 + `fsx data diff-upstream` (수동 승인)<br>• **F3**: 실시간 GPH 미터(`LedgerModel` + `Auctionator` 브리지) + 툴팁 `▲ +iLvl` 화살표<br>• **F4**: 독립 `QuestTrackerModel` 지역/퀘스트 독립 정렬 + 침낭/모닥불 1줄 위젯<br>• **D2**: `Bridges/RareScanner.lua` 공존 브리지 | 66/66 PASS · Override 핫픽스 1차 보정 |
| **`v6.17.0`** *(12.1 네이티브 승격)* | **2026-12-14 ~ 12-18** | • **F1 Phase 2**: 사냥꾼 펫 행복도/충성도 아이콘 + `C_CurveUtil` 저체력 곡선<br>• **F2**: `Compat121.lua` + `EncounterTimeline` / `CooldownViewer` / `DamageMeter` 읽기전용 3종 브리지<br>• **F5**: 고정 3종 스키마 Proc 추적기 + 주술사 경량 토템 바(`ForeverTotems` 공존 양보)<br>• **D5**: 고레벨 어군 좌표 확장 | 실클라이언트 `/fs diag` 12.1 API 계약 덤프 검증 + 70/70 PASS |
| **`v7.0.0`** *(마일스톤)* | **2026-12 말** | • Tier 1 레이드 실전 데이터 2차 BiS 확정 · `fsx` 자동 릴리스+테스터 메일 원클릭 파이프라인 통합 · `v7` 종합 Carbon + Codex + Grok 3패밀리 릴리스 감사 | 전 지표 100/100 PASS |
