# ForeverSuite v6.5.0 — WoW 포에버 단일 연출자 OS 셸 & 통합 애드온

- **대상 클라이언트**: `World of Warcraft: Forever` (`_forever_`, 빌드 `1.60.1.71037`, TOC `16001, 120105`)
- **아키텍처 철학 (길 C: 단일 연출자 OS 셸 + 외부 전문 앱 편입)**:
  - **2-파일 분리 배포 (GitHub Releases 자동 발행)**:
    1. **`ForeverSuite-v6.5.0.zip` (필수 Core · ~16.6 MB raw / ~4.1 MB zip, ≤18 MB 캡)**: `ForeverSuite` (코어 OS 셸 · 129 Lua) + `ForeverSuite_Data` (LoadOnDemand 경량 도감 · 0-Pack 생존) + `ForeverSuite_Media` (Burnished Gold 9-Slice · 12-Layer 3D 화살표 · 4종 큐레이션 사운드)
    2. **`ForeverSuite-DataPack-v6.5.0.zip` (선택 도감 DataPack · ~4.9 MB raw / ~0.7 MB zip)**: 10개 LoadOnDemand 대용량 도감·던전·상급자·퀘스트 팩 (미설치 시에도 코어 100% 무오류 기동)
  - **7-Layer 엄격 격리 (`fsx check` AST 강제)**: `Domain(Rank 0)` → `Api(Rank 1)` → `Secure(Rank 2)` → `Blizzard(Rank 3)` ⊥ `Bridges(Rank 3)` → `UI(Rank 4)` → `Features(Rank 5)`
  - **Strangler Fig 모듈화 (`v6.5.0`)**: 4대 대형 파일(`GameAdapters`, `Widgets`/`CompositeWidgets`, `UtilitiesPage`, `Bootstrap`)을 `Api/Adapters/*`, `UI/Widgets/*`, `Features/Utilities/*`, `Features/Boot/*`로 100% 하위 호환 분할 완료
  - **Zero-Taint · `C_Secrets` 불변식**: `Blizzard/` `SetScript` 전면 금지(`HookScript` 전용), `Secure/` `UIParent` 직계 앵커, `fsx check` `@secret` 데이터플로 AST 게이트, `C_DurationUtil` 네이티브 C++ 타이머 바인딩
  - **100% Rust `fsx` 툴체인** (`tools/fsx`): AST 정적 검증(`fsx check`), 임베디드 Lua 5.1 VM 테스트(`fsx test` · 32/32), 2-파일 패키징(`fsx package`), 외부 백업 회전·원자적 롤백(`fsx install`/`rollback`), 실클라 `taint.log` Fail-Closed 감사(`fsx taint-report`)

---

## 1. 핵심 기능 요약 (`v6.0 ~ v6.5`)

| 영역 | 주요 기능 |
| --- | --- |
| **공존 중재 & 8대 외부 앱 통합** | `Domain/Coexistence.lua` (5상태 × 8이벤트 = 40셀) · `Baganator`(4코너 배지·정리 필), `Syndicator`(부캐 통합 골드·부족 재료 차감·툴팁 보유량), `Auctionator`(전문기술 쇼핑리스트·낚시 시세·파밍 GPH 합산·툴팁 상점가 양보), `DialogueUI`(한국어 네이티브 퀘스트 보호·보상 평가), `Spoken`(TTS 재생 중 비생존 음향 및 낚시 음향 강조 자동 일시정지/전투 후 재조정), `Platynator`·`ForeverTotems`·`RareScanner`·`Postal` 자동 양보 |
| **5-State 연출자 (`Director`) & 네이티브 HUD** | `EDIT_OVERRIDE > COMBAT > DEAD(죽은 척하기 제외) > FISHING(탈것 제외) > DIALOGUE > EXPLORATION` 실시간 HUD 알파 연출 · `C_DurationUtil` C++ 타이머(`ProcCooldownHud` · `CombatHudPack`) · 퀘스트 현재 지역 필터·완료 띵동 알림·버프 감사·Lv<60 경험치 버프 만료 경보 |
| **낚시·채집·경제 생활 QoL** | 낚시 HUD(`Auctionator` 실시간 어종 시세 · `<60s` 미끼 골드/위험 점멸 · 활성 퀘스트 어종 `★ [퀘]` · Spoken 음향 연동), 채집 추적 누락 경보 & 비전투 4초 자동 교대(`/fs track auto`), 부캐 전문기술 다일 쿨다운 자동 동기화(48h/72h/96h), Zero-Taint 우편함 안전 일괄 수령(`/fs mail`, Fail-Closed COD 차단 · `Postal` 자동 양보) |
| **명령 팔레트 & 캐릭터창 도킹** | 독립 `L3_OVERLAY` 명령 팔레트(`CommandPalette`, `/fs k`) · `CharacterFrame` 우측(자동 좌측 반전) Zero-Taint 3탭 도킹 패널(`[스탯 / 업글 Top3 / 5레벨 스킬 + ★ 직업 상급자 3D 화살표]`) · 0KB 내장 `SoundKitID` 8종 카탈로그 |
| **3-계층 설정 · 3기기 동기화** | `ForeverSuiteV2DB` `schemaVersion = 6` (`profiles.account` + 기기별 레이아웃 격리) · `/fs setup` 3단계 마법사 · `/fs setup undo` 1클릭 원복 · `/fs setup export` 기기 키 제외 휴대 프로필(`FS6\|FS2:...`) · `/fsdb restore v5` |

---

## 2. 게임 내 주요 명령어

- `/fs` (또는 `/fs2`) : 통합 Command Hub 열기/닫기 (`ESC` 지원)
- `/fs k` (또는 `/fs palette`, `/fs search`) : 독립 빠른 명령 팔레트 (빠른 실행 · 기능 · 설정 · 도감 통합 검색)
- `/fs mail` : 우편함 안전 일괄 수령 (COD·미상 COD 우편 Fail-Closed 제외 · `Postal` 활성 시 자동 양보)
- `/fs fish` : 낚시 원클릭 도우미 HUD 토글 (어종 시세 · 미끼 경고 · 퀘스트 어종 강조)
- `/fs track [auto]` : 채집 추적 순환 또는 비전투 4초 자동 교대 토글
- `/fs setup [undo|export]` : 3단계 초기 연출 마법사 · 원복 · 3기기 휴대 프로필 내보내기
- `/fs move` : HUD 이동 모드 토글 (`EDIT_OVERRIDE` · 기기 키별 좌표 격리)
- `/fs bridges` / `/fs reset [id]` : 외부 애드온 브리지 공존 상태 조회 및 재초기화
- `/fsdb [restore v5]` : DB 스키마·기기 키 확인 및 v5 백업 복원
- `/way <x> <y> [이름]` / `/fs clearway` : 12-Layer 3D 화살표 + 네이티브 웨이포인트
- `/fs [dungeons|bis|professions|questguide|codex|partyfinder|utilities|ledger|fonts|settings|diagnostics]` : 허브 페이지 바로가기

---

## 3. 빌드 · 검증 · 설치 · 실클라 QA (`tools/fsx`)

```bash
# 1. Rust 단위 테스트 (22/22)
cd /Users/choyoungseo/workspace/ForeverSuite/tools/fsx && cargo test

# 2. 3개 코어 애드온 AST 정적 게이트 (7-Layer, D1, A0, @secret 데이터플로)
cargo run --quiet -- check /Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite
cargo run --quiet -- check /Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite_Data
cargo run --quiet -- check /Users/choyoungseo/workspace/ForeverSuite/v2/ForeverSuite_Media

# 3. 임베디드 Lua 5.1 VM 통합 테스트 (32/32)
cd /Users/choyoungseo/workspace/ForeverSuite && tools/fsx/target/debug/fsx test /Users/choyoungseo/workspace/ForeverSuite/v2

# 4. 2-파일 릴리스 ZIP 패키징 (Core ≤18 MB · DataPack ≤30 MB · SHA-256 검증)
tools/fsx/target/debug/fsx package --source /Users/choyoungseo/workspace/ForeverSuite/v2 --out /Users/choyoungseo/workspace/ForeverSuite/dist --tag v6.5.0 --max-mb 18 --datapack-max-mb 30

# 5. WoW Forever 클라이언트 원자적 설치 (외부 백업 ~/.foreversuite/backups, --keep 2) & 롤백
tools/fsx/target/debug/fsx install --source /Users/choyoungseo/workspace/ForeverSuite/v2 --addons-dir "/Applications/World of Warcraft/_forever_/Interface/AddOns" --wtf-dir "/Applications/World of Warcraft/_forever_/WTF"
tools/fsx/target/debug/fsx rollback --addons-dir "/Applications/World of Warcraft/_forever_/Interface/AddOns"

# 6. 실클라이언트 Phase 4 QA (인게임 `/console taintLog 2` 실행 후 Q1~Q5 테스트 뒤 Fail-Closed 감사)
tools/fsx/target/debug/fsx taint-report \
  --taint-log "/Applications/World of Warcraft/_forever_/Logs/taint.log" \
  --saved-vars "/Applications/World of Warcraft/_forever_/WTF/Account/<ACCOUNT>/SavedVariables/ForeverSuite.lua" \
  --out /tmp/fs_taint_evidence.json
```

### 실클라이언트 `Q1 ~ Q5` QA 체크리스트 (`AC-10`)
1. **Q1 (전투·Taint)**: `/console taintLog 2` → 낚싯대 우클릭 무장 직후 전투 진입·시점 회전 → 전투 중 `/reload` → 죽은척하기/소멸 복구 확인
2. **Q2 (외부 공존)**: 외부 8종 ON + 주술사 접속 → 가방 열기(`Syndicator` `BRIDGE_WARMING→BRIDGE_ONLY`) → 한글/영문 퀘스트 대화(`DialogueUI`·`Spoken`)
3. **Q3 (크래시 복구·성능)**: 낚시 사운드 부스트 ON → 강제종료 후 재접속 시 `cvarRestoreJournal` 원복 확인 + `C_AddOnProfiler` 전투 중앙값 `≤1.0ms`
4. **Q4 (0-Pack·우편 COD)**: `ForeverSuite_Data` 제거 부팅 0에러 확인 + 우편함 COD 우편 안전 제외(`/fs mail`) 확인
5. **Q5 (Setup·3기기)**: `/fs setup` → `/fs setup export` → `/fs setup undo` 원복 + 해상도 전환 시 1px/겹침 0건 확인 후 `fsx taint-report` 실행 (`VERDICT: PASS`)

상세 문서:
- [v6.0 마스터 설계 명세서 (`docs/V6_MASTER_DESIGN_SPEC.md`)](docs/V6_MASTER_DESIGN_SPEC.md)
- [아키텍처 & 품질 계약서 (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)
- [버전별 변경 이력 (`CHANGELOG.md`)](CHANGELOG.md)
- [macOS / Windows 동기화 가이드 (`docs/WINDOWS_MAC_SYNC.md`)](docs/WINDOWS_MAC_SYNC.md)
