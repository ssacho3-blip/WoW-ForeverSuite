# ForeverSuite v7.0.0 — WoW 포에버 단일 연출자 OS 셸 & 통합 애드온

- **대상 클라이언트**: `World of Warcraft: Forever` (`_forever_`, 빌드 `1.60.1.71037`, TOC `16001, 120105`)
- **아키텍처 철학 (길 C: 단일 연출자 OS 셸 + 외부 전문 앱 공존 중재)**:
  - **2-파일 분리 배포 (GitHub Releases 자동 발행)**:
    1. **`ForeverSuite-v7.0.0.zip` (필수 Core · ≤18 MB 캡)**: `ForeverSuite` (코어 OS 셸 · 165 Lua) + `ForeverSuite_Data` (LoadOnDemand 경량 도감 · 9 Lua · 0-Pack 생존) + `ForeverSuite_Media` (Burnished Gold 9-Slice · 12-Layer 3D 화살표 · 4종 큐레이션 사운드)
    2. **`ForeverSuite-DataPack-v7.0.0.zip` (선택 도감 DataPack · ≤30 MB 캡)**: LoadOnDemand 대용량 도감·던전·BiS(4,016)·아이템(22,587)·상급자·퀘스트 팩 (180 샤드 · 65,457행 · 0건 오류 · 미설치 시에도 코어 100% 무오류 기동)
  - **7-Layer 엄격 격리 (`fsx check` 175 Lua AST 강제)**: `Domain(Rank 0)` → `Api(Rank 1)` → `Secure(Rank 2)` → `Blizzard(Rank 3)` ⊥ `Bridges(Rank 3)` → `UI(Rank 4)` → `Features(Rank 5)`
  - **Zero-Taint · `C_Secrets` 불변식**: `Blizzard/` `SetScript` 전면 금지(`HookScript` 전용), `Secure/` `UIParent` 직계 앵커, `fsx check` `@secret` 데이터플로 AST 게이트, `C_DurationUtil` 네이티브 C++ 타이머 바인딩
  - **100% Rust `fsx` 툴체인** (`tools/fsx`): AST 정적 검증(`fsx check` · 175 Lua 0위반), DB2 컴파일·감사(`fsx data audit`), 임베디드 Lua 5.1 VM 테스트(`fsx test` · 78/78 + Rust `cargo test` · 35/35), 2-파일 패키징(`fsx package`), 외부 백업 회전·원자적 롤백(`fsx install`/`rollback`), 실클라 `taint.log` Fail-Closed 감사(`fsx taint-report`)

---

## 0. 처음 5분 빠른 시작 (신규 유저 온보딩)

기능이 많지만 처음에는 **아래 3단계와 핵심 명령어 5개**만 기억하면 충분합니다.

1. **1클릭 초기 설정**: 인게임에서 `/fs setup` 실행 → Step 2에서 플레이스타일 프리셋 1개 선택 후 적용
   - `레벨링` (`/fs setup preset leveling`, 추천): 현재 지역 퀘스트 자동 추적 · 업글 화살표 · 낚시 HUD
   - `인던·레이드` (`/fs setup preset dungeon`): 소모품 바 · 위협/보스 타이머 · 파티 그리드 · 전투 중 퀘스트 페이드
   - `생활·골드` (`/fs setup preset economy`): 낚시/어군 레이더 · 채집 추적 · 안전 우편 수령 · 잡템 자동 판매
   - `미니멀` (`/fs setup preset minimal`): 외부 애드온과 공존하며 컴팩트 추적기·툴팁 보강만 유지
   - *(언제든 `/fs setup undo`로 적용 전 상태로 1클릭 원복)*
2. **핵심 명령어 5개**:
   - `/fs` — 통합 Command Hub 열기/닫기
   - `/fs k` — 빠른 명령 팔레트 (기능·설정·도감 통합 검색)
   - `/fs bis` — 내 직업·내 레벨 자동 맞춤 추천 장비 + 획득처·경매장 구매 가능 여부
   - `/fs gold` — 내 레벨 맞춤 골드 파밍 가이드 + 실시간 경매가 물고기·재료 시세 랭킹
   - `/fs move` — 플로팅 HUD 위치 이동 (`ESC`로 즉시 종료, 기기별 좌표 자동 격리)
3. **외부 애드온 공존**: `Baganator`, `Syndicator`, `Auctionator`, `DialogueUI`, `Spoken`, `Platynator`, `Postal`, `NovaWorldBuffs`, `FarmHud`, `Clique`/`Cell` 등이 설치되어 있으면 충돌 없이 자동 연동·양보합니다(`/fs bridges`로 상태 확인).

---

## 1. 핵심 기능 요약 (`v6.0 ~ v7.0.0`)

| 영역 | 주요 기능 |
| --- | --- |
| **공존 중재 & 11대 외부 앱 브리지** | `Domain/Coexistence.lua` (40셀 중재) · `Baganator`·`Syndicator`·`Auctionator`·`DialogueUI`·`Spoken`·`Platynator`·`RareScanner`·`EncounterTimeline`·`CooldownViewer`·`DamageMeter` 연동 + `Postal`·`NovaWorldBuffs`·`FarmHud`·`Clique`/`Cell` 자동 양보 |
| **5-State 연출자 (`Director`) & 전투 HUD** | `EDIT_OVERRIDE > COMBAT > DEAD > FISHING > DIALOGUE > EXPLORATION` 실시간 알파 연출 · `C_DurationUtil` 타이머(`ProcCooldownHud`·`CombatHudPack`) · 원클릭 소모품 바(`A2`, 활성 버프 중복 방지 잠금) · 인던 `5/h·30/24h` 락아웃 카운터(`A3`) · 월드버프 쿨다운 타이머(`A8`) · 옵트인 파티 클릭-캐스팅(`A10`) |
| **도감 · BiS · 27전문화 툴팁 평가** | 정화 완료 DB2 도감(BiS 4,016 · 아이템 22,587 · 오분류 0 · 더미 제거) · 내 직업·내 레벨 자동 맞춤 BiS(Lv 40 판금/사슬 해금 · 획득처 5필터 · 실시간 귀속/경매 O·X 체크) · BiS→Auctionator 원클릭 경매 검색(`A1`) · 27개 전문화 가중치 툴팁 업그레이드 평가(`A6`) |
| **생활 · 경제 · 골드 파밍 QoL** | 레벨별 골드 파밍 가이드(`/fs gold`) · 실시간 경매가 비싼 물고기/재료 시세 랭킹(`/fs market`) · 제작 수익 계산기(`A1`, 경매 수수료 5% 공제) · 낚시 HUD & 어군 레이더 · FarmHud Lite 채집 미니맵 오버레이(`A9`) · Zero-Taint COD 차단 안전 우편 일괄 수령(`/fs mail`) |
| **퀘스트 · 성장 · 부캐 관리** | 단일 퀘스트 지도 집중 & 추적기 호버 핀 강조(`A4`) · 레벨업(Ding!) 신규 스킬·교관 비용 자동 알림(`A5`) · 부캐 휴식 경험치(%)·새 우편·전문기술 다일 쿨다운·자체 툴팁 보유량(`A7`) · 인게임 `1.60.1` 패치노트(`/fs patch`) |
| **3-계층 설정 · 온보딩 · 3기기 동기화** | `ForeverSuiteV2DB` `schemaVersion = 6` (`profiles.account` + 기기별 레이아웃 격리) · `/fs setup` 3단계 마법사 + 4종 플레이스타일 프리셋 + `/fs setup undo` 1클릭 원복 · `/fs setup export` 휴대 프로필(`FS6\|...`) · `/fsdb restore v5` |

---

## 2. 게임 내 주요 명령어

- `/fs` (또는 `/fs2`) : 통합 Command Hub 열기/닫기 (`ESC` 지원)
- `/fs k` (또는 `/fs palette`, `/fs search`) : 독립 빠른 명령 팔레트 (실행 · 기능 · 설정 · 도감 통합 검색)
- `/fs setup [preset <leveling|dungeon|economy|minimal>|undo|export]` : 3단계 초기 연출 마법사 · 1클릭 프리셋 · 원복 · 3기기 프로필 내보내기
- `/fs bis` / `/fs gold` / `/fs market` : 내 직업·레벨 맞춤 BiS · 레벨별 골드 파밍 · 경매 시세 랭킹
- `/fs consumes [list]` / `/fs instances` / `/fs wbuffs` : 원클릭 소모품 바 · 인던 5/h·30/24h 락아웃 · 월드버프 타이머
- `/fs fish` / `/fs farmhud` / `/fs track [auto]` : 낚시 HUD · FarmHud Lite 오버레이 · 채집 추적 순환/자동 교대
- `/fs mail` : 우편함 안전 일괄 수령 (COD·미상 COD Fail-Closed 제외 · `Postal` 자동 양보)
- `/fs quest focus` / `/fs pg clickcast` / `/fs patch` : 퀘스트 지도 집중 · 파티 클릭-캐스팅 토글 · 1.60.1 패치노트
- `/fs move` / `/fs bridges` / `/fs db` : HUD 이동 모드 · 외부 브리지 상태 · DB 스키마 확인
- `/way <x> <y> [이름]` / `/fs clearway` : 12-Layer 3D 화살표 + 네이티브 웨이포인트

---

## 3. 빌드 · 검증 · 설치 · 실클라 QA (`tools/fsx`)

```bash
# 1. Rust 단위 테스트 (35/35)
cd tools/fsx && cargo test

# 2. 3개 코어 애드온 AST 정적 게이트 (175 Lua · 7-Layer, D1, A0, @secret 데이터플로)
cargo run --quiet -- check ../../v2/ForeverSuite
cargo run --quiet -- check ../../v2/ForeverSuite_Data
cargo run --quiet -- check ../../v2/ForeverSuite_Media

# 3. DB2 샤드 무결성 감사 (180 샤드 · 65,457행 · 0 missing refs)
cd ../.. && tools/fsx/target/debug/fsx data audit --v2-root v2

# 4. 임베디드 Lua 5.1 VM 통합 테스트 (78/78)
tools/fsx/target/debug/fsx test v2

# 5. 2-파일 릴리스 ZIP 패키징 (Core ≤18 MB · DataPack ≤30 MB · SHA-256 검증)
tools/fsx/target/debug/fsx package --source v2 --out dist --tag v7.0.0 --max-mb 18 --datapack-max-mb 30

# 6. WoW Forever 클라이언트 원자적 설치 (외부 백업 ~/.foreversuite/backups, --keep 2) & 롤백
tools/fsx/target/debug/fsx install --source v2 --addons-dir "/Applications/World of Warcraft/_forever_/Interface/AddOns" --wtf-dir "/Applications/World of Warcraft/_forever_/WTF"
tools/fsx/target/debug/fsx rollback --addons-dir "/Applications/World of Warcraft/_forever_/Interface/AddOns"

# 7. 실클라이언트 Phase 4 QA (인게임 `/console taintLog 2` 실행 후 Q1~Q5 테스트 뒤 Fail-Closed 감사)
tools/fsx/target/debug/fsx taint-report \
  --taint-log "/Applications/World of Warcraft/_forever_/Logs/taint.log" \
  --saved-vars "/Applications/World of Warcraft/_forever_/WTF/Account/<ACCOUNT>/SavedVariables/ForeverSuite.lua" \
  --out /tmp/fs_taint_evidence.json
```

### 실클라이언트 `Q1 ~ Q5` QA 체크리스트 (`AC-10`)
1. **Q1 (전투·Taint)**: `/console taintLog 2` → 소모품 바·낚싯대 무장 직후 전투 진입·시점 회전 → 전투 중 `/reload` → 죽은척하기/소멸 복구 확인
2. **Q2 (외부 공존)**: 외부 8종+ ON + 주술사 접속 → 가방 열기(`Syndicator`) → 한글/영문 퀘스트 대화(`DialogueUI`·`Spoken`) → `NovaWorldBuffs`·`FarmHud`·`Clique` 자동 양보 확인
3. **Q3 (크래시 복구·성능)**: 낚시 사운드 부스트 ON → 강제종료 후 재접속 시 `cvarRestoreJournal` 원복 확인 + `C_AddOnProfiler` 전투 중앙값 `≤1.0ms`
4. **Q4 (0-Pack·우편 COD)**: `ForeverSuite_Data` 제거 부팅 0에러 확인 + 우편함 COD 우편 안전 제외(`/fs mail`) 확인
5. **Q5 (Setup·3기기)**: `/fs setup` 프리셋 적용 → `/fs setup export` → `/fs setup undo` 원복 + 해상도 전환 시 1px/겹침 0건 확인 후 `fsx taint-report` 실행 (`VERDICT: PASS`)

상세 문서:
- [v7.0 심층 조사 및 개발 노트 (`docs/V7_DEEP_RESEARCH_AND_DEV_NOTE.md`)](docs/V7_DEEP_RESEARCH_AND_DEV_NOTE.md)
- [v6.0 마스터 설계 명세서 (`docs/V6_MASTER_DESIGN_SPEC.md`)](docs/V6_MASTER_DESIGN_SPEC.md)
- [아키텍처 & 품질 계약서 (`docs/ARCHITECTURE.md`)](docs/ARCHITECTURE.md)
- [버전별 변경 이력 (`CHANGELOG.md`)](CHANGELOG.md)
- [macOS / Windows 동기화 가이드 (`docs/WINDOWS_MAC_SYNC.md`)](docs/WINDOWS_MAC_SYNC.md)
