# ForeverSuite v6.9 — WoW Forever `1.60.1 (12.1 Engine)` 공대 애드온 총정리 & `C_Secrets` 돌파 기술 해부

> **작성일**: 2026-12-03 (2차 심층 보강판)  
> **대상 클라이언트**: WoW Forever (`_forever_` / `1.60.1`, 내부 코드명 `Camelot`, TOC `16001` — Vanilla~Cataclysm 콘텐츠 + **Retail 12.1 모던 UI/보안 엔진**)  
> **1차 실코드 직접 검증 리포지토리**:
> - `DanderBot/DandersFrames` (`v6.3.0-alpha.1`, `## Interface: 120107, 16001`, 2026-11-08) — `ClientFlavor.lua`, `HealthFade.lua`, `Range.lua`, `Dispel.lua`, `AuraContainer.lua`, `TargetedSpells.lua`, `MidnightSafe.lua`, `AuraAdapter.lua`
> - `Bodify/BetterBlizzFrames` (`BetterBlizzFrames_Camelot.toc`, `## Interface: 16001`, 2026-11-08) — `raidFramePixelBorder.lua`, `playerDispelGlow.lua`, `healthbarColor.lua`, `partyHighlight.lua`, `partySecureLayout.lua`, `healthbarMirror.lua`, `combat.lua`
> - `oUF-wow/oUF` (2026-10-31) — `elements/health.lua` (`GameVersion.Forever` 지원 확인)
> - `BigWigsMods/BigWigs` (`## Interface: ..., 16001`, 2026-11-18) — `BigWigs.toc`, `Init_Camelot.lua`, `Plugins/Timeline.lua`
> - `enderneko/Cell` (2026-11-11) — `Cell_Deprecated.toc` 확인 (Retail 12.0 중단 및 `16001` 미지원 확인)

---

## 0. 핵심 반전: "방법이 있었다!" (`12.1 Engine` C++ 파이프라인의 정체)

12.0(`Midnight`) 초기에는 `C_Secrets` 때문에 커스텀 공대 프레임 전체가 사실상 사망한 것처럼 보였지만, **WoW Forever `1.60.1`이 탑재한 12.1 모던 엔진**에서 블리자드가 **7가지 공식 불투명(Opaque) C++ 파이프라인**을 개방하면서 상황이 완전히 달라졌다.

- **핵심 원리**: *"Lua가 전투 숫자를 읽고 `if`로 분기하는 것은 영구 봉쇄되었지만, **애드온이 프레임·커브·필터·애니메이션을 설계해서 C++ 엔진에 넘기면 블리자드 보안 코드가 대신 그려준다.**"*
- **실전 증명**: **`DandersFrames`** (`## Interface: 120107, 16001` · `koKR.lua` · `SpellDB_Forever.lua` 탑재)는 이 7가지 기법을 조합해 **전투 중 치유예측·보호막·저체력 강조/만피 페이드·해제 글로우·HoT/생존기 트래킹·사거리 페이드·클릭 시전·본인 타겟 시전 경고**를 WoW Forever `1.60.1`에서 합법적으로 전부 구현해냈다.
- **중요 팩트 정정 (`Cell` vs `DandersFrames`)**: 1차 GitHub 소스 확인 결과, **`enderneko/Cell` 공식 리포는 12.0을 `Cell_Deprecated.toc`로 중단했고 `16001` TOC가 없다.** 현재 12.1/1.60.1 공대 프레임의 실질적 후계자는 **`DandersFrames`**다.

---

## 1. 1.60.1 (`12.1 Engine`) `C_Secrets` 돌파 7대 공식 C++ 기법 (1차 실코드 검증)

| # | 해결 대상 | 기존에 불가능해 보였던 이유 | 1.60.1 / 12.1 공식 돌파 기법 (실코드 검증) | 출처 |
|---|---|---|---|---|
| **1** | **체력바 · 치유 예측 · 보호막 · 치유 흡수** | `UnitHealth()`가 secret이라 Lua에서 `cur / max`나 `cur + incomingHeal` 덧셈 시 즉시 에러 | **`CreateUnitHealPredictionCalculator()`** + `UnitGetDetailedHealPrediction(unit, 'player', calc)`로 C++이 계산한 secret 값을 `StatusBar:SetMinMaxValues(0, max)` / `SetValue(val, Enum.StatusBarInterpolation.ExponentialEaseOut)`에 직접 전달. 오버힐/오버실드는 `SetAlphaFromBoolean(clamped, 1, 0)` | `oUF/elements/health.lua` |
| **2** | **만피 페이드 · 저체력 경고 · 체력 그라데이션** | `if hpPct < 0.35 then` 비교가 secret 에러로 전면 차단 | **`C_CurveUtil.CreateColorCurve()`**로 계단형 커브(`pos-0.001` = belowAlpha, `pos+0.001` = aboveAlpha)를 만든 뒤 **`UnitHealthPercent(unit, true, curve)`** 호출 → 반환된 `color:GetRGBA()`의 `alpha`를 `frame:SetAlpha(a)`에 직결! Lua 비교 0건으로 저체력 강조·만피 반투명 완벽 구현 | `DandersFrames/Features/HealthFade.lua` |
| **3** | **버프 · 디버프 · HoT · 해제 글로우 · 팬데믹 깜빡임** | `C_UnitAuras`의 `spellId`/`expirationTime`/`dispelName`이 전부 secret이라 필터·정렬 불가 | **`CreateFrame("AuraContainer", ...)`** + `AddAuraGroup`(행) / `AddAuraSlot`(오버레이) + `candidateFilters`로 주문 ID·해제 타입(`Magic/Curse/Disease/Poison/Bleed`)·정렬을 C++에 위임. `initializeFrame` 안에 선언적 **`AnimationGroup`**을 붙이면 팬데믹 깜빡임·해제 호흡(Pulse)까지 Lua `OnUpdate` 0ms로 구동! *(주의: `customDispelColorMap`은 secret `dispelName`에서 흰색 버그 발생 → 반드시 **`customDispelColorCurve`** 사용)* | `DandersFrames/Frames/AuraContainer.lua`, `Features/Dispel.lua`, `BetterBlizzFrames/shared/playerDispelGlow.lua` |
| **4** | **체력/마나/결손 수치 텍스트 & "0이면 숨기기"** | `string.format("%.0f%%", secret)` 및 `if deficit == 0` 전부 에러 | **`AbbreviateNumbers(v)`**(`"287k"`), **`C_StringUtil.RoundToNearestString(pct, 1)`**(`"84%"`), **`C_StringUtil.TruncateWhenZero(v)`**(0이면 빈 문자열) 전부 secret-safe! 숨겨둔 `FontString`에 `SetText(TruncateWhenZero(v))` 후 `not scratch:GetText()`로 secret zero 판별까지 가능 | `DandersFrames/TextDesigner/MidnightSafe.lua` |
| **5** | **40yd / 30yd 공대원 사거리 페이드** | `UnitInRange()`가 전투 중 secret boolean을 반환해 `if not inRange` 불가 | **`C_Spell.IsSpellInRange(spellID, unit)`는 secret이 아니라 일반 boolean 반환!** 직업·특성별 아군 기준 주문(회복/치유의 물결/성빛 등)으로 정밀 사거리 판별 후, 기준 주문 없는 직업만 `UnitInRange()` + `SetAlphaFromBoolean` 폴백 | `DandersFrames/Features/Range.lua` |
| **6** | **적 시전 대상 경고 (누가 맞는지)** | `UnitIsUnit("nameplateXtarget", "partyN")`은 12.1에서 `nil` → 개별 공대원 프레임 위 아이콘은 엔진 불가 | **`UnitIsUnit("nameplateXtarget", "player")`는 항상 허용됨!** `C_Spell.IsSpellImportant`와 조합해 **본인에게 날아오는 적 위험 시전 경고(Personal Targeted Spells)**는 100% 합법 구현 | `DandersFrames/Features/TargetedSpells.lua` |
| **7** | **보스 타이머 · 타임라인 · 데미지 미터** | `COMBAT_LOG_EVENT_UNFILTERED`(CLEU) 제거/제한 | 보스 타이머는 **`C_EncounterTimeline`** (`combatWarningsEnabled`, `encounterTimelineEnabled`) 공식 연동, 딜·힐 미터는 블리자드 네이티브 **`C_DamageMeter`** 연동 | `BigWigs/Plugins/Timeline.lua` |

---

## 2. 공대 관련 애드온 전체 생태계 4대 카테고리 · 16종 정밀 지도 (`1.60.1` 기준)

### 카테고리 A. 공대 · 파티 · 유닛 프레임 (7종)

| 애드온 | 1.60.1 (`16001`) 지원 | 핵심 강점 | 1.60.1 한계 / 주의점 | 추천 포지션 |
|---|---|---|---|---|
| **DandersFrames** (`v6.3+` + `_UnitFrames`) | ✅ **공식 `16001` TOC** (`DF.IS_FOREVER`, `SpellDB_Forever.lua`, `koKR.lua` 내장) | 위 **7대 C++ 기법 전부 구현**. AuraDesigner·TextDesigner·HealthFade·Range·Dispel·ClickCasting·유닛프레임까지 올인원. `DandersFrames_Options` LoD 분리로 로그인 메모리 27.5% 절감 | `Cell`보다 신생(v6.3 알파/베타 빠른 진화 중), 옵션이 방대해 초기 세팅 10~15분 필요 | **메인 힐러 · 공대 전문 1순위 ⭐** |
| **BetterBlizzFrames** (`Camelot`) | ✅ **공식 `16001` TOC** (`BetterBlizzFrames_Camelot.toc`) | 블리자드 기본 유닛/파티/공대 프레임의 감성을 유지하면서 1px 픽셀 보더·직업색·해제 글로우·시전바·전투 아이콘 등 30+ 보강 제공 | 공대 프레임 자체 레이아웃 자유도는 `DandersFrames`/`Grid2`보다 낮음; 일부 Blizzard 프레임 직접 필드 기록 존재 | **기본 프레임 감성 + 시각 완성도 1순위** |
| **Grid2** | ⚠️ 12.0/12.1 업데이트 (16001 확인 필요) | 극강의 경량화·모듈형 인디케이터(코너 사각형/바/아이콘 자유 배치). `DandersFrames`도 최적화 패턴을 참고한 원조 | 설정 진입 장벽이 높음; Forever 전용 주문 DB는 별도 세팅 필요 | 경량 커스텀 마니아·하드코어 힐러 |
| **VuhDo** | ⚠️ 12.1 대응(`v3.221+`) (16001 확인 필요) | 힐러 전용 올인원(클릭 시전+부케+클러스터) 전통 강자 | 12.0 API 제한으로 구형 비상모드/오버힐 파싱 등 일부 축소, 무거운 레거시 설정 UI | 기존 VuhDo 장기 숙련자 한정 |
| **Cell** (`enderneko/Cell`) | ❌ **1차 소스 확인: `Cell_Deprecated.toc` (12.0 중단), `16001` 미지원** | Classic Era/TBC/Wrath/Cata/MoP에서는 여전히 최상급 | WoW Forever `1.60.1`(12.1 엔진)에서는 공식 미지원 → **`DandersFrames`로 갈아타는 것이 정석** | Forever 1.60.1 비추천 |
| **InvenRaidFrames3 (`IRF3`) & `IUF`** | ❌ 원작 중단 / 비공식 팬픽스 | 한국 유저에게 가장 익숙한 UI·프리셋·인벤 공유 프로필 | 구형 CLEU/Lua 연산 구조로 12.1 엔진에서 제약·오류 잦음 (`DandersFrames`의 `koKR` + AuraDesigner가 사실상 상위 호환) | 기존 프로필 향수 유저 외 비추천 |
| **Blizzard 1.60.1 기본 (+ `ForeverSuite` v6.9 보강)** | ✅ **100% 네이티브** | 편집모드 + 기본 클릭 시전 + **추가 애드온 0개**. `ForeverSuite` v6.9 보강 시 1px 보더·저체력 ColorCurve·해제 글로우·직업색·사거리까지 Zero-Taint로 확보 | 40인 초고밀도 HoT 코너 커스텀(힐러 전용)은 `DandersFrames` 영역 | **딜러·탱커·솔플·경량 유저 1순위 ⭐** |

### 카테고리 B. 보스 모드 · 전투 타임라인 · 경고 (3종)

| 애드온 | 1.60.1 (`16001`) 지원 | 동작 방식 & 특징 | `ForeverSuite`와의 관계 |
|---|---|---|---|
| **BigWigs** (+ `BigWigs_Classic`) | ✅ **공식 `16001` TOC** + `Init_Camelot.lua` (`isForever = true`) 1차 검증 | 경량·모듈형 보스 타이머/경고. `Plugins/Timeline.lua`로 블리자드 네이티브 `C_EncounterTimeline`과 연동(`enhanced` / `blizzbars` / `blizztimeline`) | **보스 타이머 1순위 추천** (가장 가볍고 16001 공식 지원 검증됨). `ForeverSuite EncounterTimerHud`의 풀 타이머와 공존 |
| **DBM (Deadly Boss Mods)** | ✅ Forever `16001` 전용 빌드 배포 | 한국 공대에서 음성/경고 친화도 높음. **주의**: 반드시 CurseForge에서 Classic Era가 아닌 **Forever (`16001`)** 태그 버전을 설치해야 정상 초기화 | `BigWigs` 대안 (취향 선택) |
| **Blizzard 기본 보스 타임라인 + `ForeverSuite EncounterTimerHud`** | ✅ **100% 네이티브** | 12.1 기본 `combatWarningsEnabled` / `encounterTimelineEnabled` + `ForeverSuite`의 전투 경과 시간 · `/fs2 pull` · 인던/보스 핵심 공략 팁 | 보스모드 미설치 유저용 기본 안전망 |

### 카테고리 C. 공대 루팅 · 전리품 분배 (2종)

| 애드온 | 1.60.1 (`16001`) 지원 | 핵심 역할 | 추천 대상 |
|---|---|---|---|
| **Gargul** | ✅ Forever `16001` 지원판 배포 | Classic/Forever 공대 **마스터루트 · 주사위(Roll) · 소프트예약(SoftRes) · 골팟(GDKP) 경매·분배·로그 내보내기** 업계 표준 | 공대장 · 막공/골팟/SR 공대 필수 |
| **RCLootCouncil** | ⚠️ Forever 호환판 확인 필요 | 길드 **루트 카운슬(투표·BiS·업그레이드 판단·지급 이력)** 표준 | 길드 고정 공대 (루트 카운슬 운영 시) |

### 카테고리 D. 딜·힐 미터 · 어그로 · 공대 택틱 · 오라 트래커 (4종)

| 애드온 | 1.60.1 (`16001`) 현황 | 핵심 역할 & 변화점 | `ForeverSuite`와의 관계 |
|---|---|---|---|
| **Blizzard 기본 Damage Meter (`C_DamageMeter`) & `Details!`** | ✅ 기본 네이티브 / `Details!` 12.1 제한적 호환 | 12.1에서 블리자드 자체 딜/힐 미터가 내장되어 캐주얼·공대 기본 확인은 추가 애드온 없이도 가능. `Details!`는 상세 로그·사후 분석용 | `ForeverSuite`는 이미 `damagemeters-background` 네이티브 아틀라스 활용 중 |
| **`ForeverSuite` `ThreatMeterHud`** | ✅ **내장 완료 (1.60.1 네이티브)** | Zero-Taint · OOC `0.00ms` 실시간 어그로 미터 (별도 `Details! TinyThreat` 불필요) | `ForeverSuite` 기본 탑재 |
| **Method Raid Tools (`MRT`)** | ⚠️ 12.0/12.1 대응 (16001 확인 필요) | 공대 메모(Note)·생존기 택틱 표·전투 준비 체크·리마인더. *(단, 12.1 CLEU 제한으로 실시간 파티 외생기 쿨 자동 감지 기능은 축소)* | 공대장·택틱 메모 공유가 필요한 고정 공대 |
| **WeakAuras (`WA`) & `OmniCD`** | 🔴 **12.0/12.1 대폭 제한** | 전투 중 공대 상태 교차 판독·보스 자동 솔버·파티 쿨다운 CLEU 추적 대부분 차단. 개인 버프/쿨 표시는 잔존하나 역할이 **`DandersFrames`(AuraDesigner) + `Blizzard Cooldown Manager` + `ForeverSuite ProcCooldownHud`**로 분산 이관 | `ForeverSuite`의 `ProcCooldownHud`·`CombatHudPack`이 개인 발동/쿨 역할 대체 |

---

## 3. 실전 공대 세팅 조합 3선 (목적별 추천)

### 조합 A. "가장 가볍고 깔끔한 올인원" — `ForeverSuite v6.9 (업그레이드 보강)` + `BigWigs` (+ 필요 시 `Gargul`)
- **적합 유저**: 딜러 · 탱커 · 솔플 · 5인 던전 · 라이트 힐러 (애드온 개수 최소화 선호)
- **구성**:
  - **`ForeverSuite` v6.9 (옵션 1+ 구현 시)**: 기본 유닛/공대 프레임에 **12.1 C++ 기법 5종**을 Zero-Taint로 직접 내장
    1. 1px 형제 픽셀 보더 + 마나바 구분선 (`SetAlphaFromBoolean`)
    2. `ColorCurve` 기반 **저체력 강조 / 만피 페이드** (`UnitHealthPercent(unit, true, curve)`)
    3. `CustomAuraContainerTemplate` 기반 **해제 가능 디버프 글로우** (`customDispelColorCurve`)
    4. `C_ClassColor` 직업색 + 어그로/대상 하이라이트 + 대상/주시 전투 아이콘
    5. `UnitIsUnit("nameplateXtarget", "player")` 기반 **나에게 날아오는 적 주요 시전 경고** + 7종 외부 프레임 자동 양보
  - **`BigWigs` (`16001`)**: 보스 타이머·경고 전담
  - **블리자드 기본 클릭 시전 + 기본 Damage Meter** 활용 → 추가 애드온 단 **1~2개**로 공대 풀세팅 완료!

### 조합 B. "메인 힐러 · 40인 하드코어 공대 최강 세팅 ⭐" — `DandersFrames (16001)` + `BigWigs` + `Gargul` + `ForeverSuite`
- **적합 유저**: 메인 힐러(사제·성기사·복술·회드) · 40인 레이드 정공 · `IRF3`/`Cell` 수준의 HoT/디버프/클릭시전 커스텀이 꼭 필요한 유저
- **구성**:
  - **`DandersFrames` (`16001` 공식 + `koKR`)**: 공대·파티·유닛 프레임 + 클릭 시전 + AuraDesigner(HoT/생존기/해제/팬데믹) + HealthFade + 사거리 전담
  - **`BigWigs` (또는 `DBM Forever`)**: 보스 타임라인·경고
  - **`Gargul`**: 공대 전리품·주사위·SR·골팟 분배
  - **`ForeverSuite`**: `Coexistence`가 `DandersFrames` 감지 시 유닛/공대 스킨을 **자동 양보**하고, 채팅(`ChatSuite`)·어그로(`ThreatMeter`)·발동/생존기(`ProcCooldownHud`)·맵·퀘스트·거래·우편·가방 OS 셸 전담!

### 조합 C. "블리자드 기본 감성 극대화" — `BetterBlizzFrames (16001)` + `BigWigs` + `ForeverSuite`
- **적합 유저**: 블리자드 오리지널/클래식 초상화 유닛 프레임 디자인을 좋아하면서 깔끔하게 다듬고 싶은 유저
- **구성**: `BetterBlizzFrames`가 유닛/공대 시각 커스텀 전담, `ForeverSuite`가 자동 양보 + 나머지 UI/HUD 전체 전담.

---

## 4. `ForeverSuite` v6.9 구현 선택지 (최종 의사결정)

1차 실코드 검증을 통해 **기존에 "불가능"으로 보였던 저체력 강조/만피 페이드(`ColorCurve`), C++ 해제 글로우(`AuraContainer`), 본인 타겟 시전 경고(`nameplateXtarget == player`)까지 Zero-Taint로 구현 가능함**이 확인되었다.

- **선택 1 (옵션 1+ 강력 추천 ⭐)**: `ForeverSuite v6.9`에 **12.1 C++ 5종 비파괴 유닛/공대 보강 + 7종 외부 공대 프레임(`DandersFrames`/`BetterBlizzFrames`/`Grid2`/`VuhDo`/`Cell`/`IRF3`/`IUF`/`ElvUI`) + 보스모드(`BigWigs`/`DBM`) 자동 공존 브리지** 구현
- **선택 2 (조합 B 직행)**: 공대 프레임은 **`DandersFrames (16001)`** 설치로 맡기고, `ForeverSuite`에는 **공존 자동 양보 브리지 + `BigWigs`/`DBM`/`DandersFrames` 연동 상태 진단**만 초경량 추가
- **선택 3 (현행 유지)**: v6.8 유지
