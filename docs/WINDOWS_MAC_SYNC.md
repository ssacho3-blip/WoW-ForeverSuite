# Windows PC 원클릭 설치 및 macOS 듀얼 OS 동기화 가이드 (`ForeverSuite v6.9.3+`)

`ForeverSuite`는 순수 WoW Lua 5.1 + 표준 TOC(`UTF-8` 무 BOM, `## Interface: 16001, 120105`, 15개 독립 애드온 폴더)로 구성되어 **Windows 10/11 PC와 macOS(MacBook Pro / Mac Studio)에서 100% 동일하게 동작**합니다.

---

## 1. 운영체제별 설치 요약 (총 15개 애드온 폴더)

| 운영체제 | 기본 WoW `_forever_` 애드온 경로 | 원클릭 설치 도구 |
| :--- | :--- | :--- |
| **Windows 10/11 PC** | `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\` | **`Install_ForeverSuite_Windows.bat` (더블클릭 · 추가 설치 불필요)** |
| **macOS** (MacBook Pro / Mac Studio) | `/Applications/World of Warcraft/_forever_/Interface/AddOns/` | `./tools/fsx/target/release/fsx install --source v2 --addons-dir ...` |

설치 시 `Interface\AddOns\`에 아래 **15개 폴더**가 원자적으로 설치됩니다(타사 애드온 `Baganator`, `WeakAuras` 등은 건드리지 않음):
- 코어 & 미디어(5종): `ForeverSuite`, `ForeverSuite_Data`, `ForeverSuite_Media`, `ForeverSuite_Media_Assets`, `ForeverSuite_Fonts_Global`
- LoadOnDemand 확장 도감 팩(10종): `ForeverSuite_Data_Atlas`, `ForeverSuite_Data_BiS`, `ForeverSuite_Data_Dungeon`, `ForeverSuite_Data_Items`, `ForeverSuite_Data_MapExtra`, `ForeverSuite_Data_MapPins`, `ForeverSuite_Data_Pet`, `ForeverSuite_Data_Profession`, `ForeverSuite_Data_QuestExtra`, `ForeverSuite_Data_Reward`

---

## 2. Windows PC 설치 방법 (2가지 중 선택)

### 방법 A: 올인원 포터블 ZIP 사용 (Git/Python/Rust 일체 불필요 · 가장 간단)
1. macOS에서 빌드하거나 GitHub Releases에서 받은 **`ForeverSuite-Windows-v6.9.3.zip`** 을 Windows PC로 옮겨 아무 폴더에나 **압축 해제**합니다.
   - *(macOS에서 즉시 생성: `python3 scripts/build_windows_zip.py` → `dist/ForeverSuite-Windows-v6.9.3.zip`)*
2. 압축 해제한 폴더 안의 **`Install_ForeverSuite_Windows.bat`** 을 **더블클릭**합니다.
   - Windows SmartScreen 경고가 표시되면 **`추가 정보` → `실행`** 을 누릅니다.
3. 설치기가 자동으로 수행하는 작업:
   - Windows 레지스트리 및 `C:`~`H:` 드라이브를 자동 탐색해 `World of Warcraft\_forever_\Interface\AddOns` 경로를 감지합니다(커스텀 경로이면 Windows 폴더 선택 창이 열립니다).
   - 설치 전 `WTF` 폴더 ZIP 백업 및 기존 `ForeverSuite*` 폴더 백업을 `%USERPROFILE%\.foreversuite\backups\`(최근 2개 회전)에 저장합니다.
   - 15개 폴더와 `.toc` 버전을 사전 검증한 뒤 원자적으로 교체하고, 오류 시 이전 버전으로 자동 복원합니다.
4. WoW 실행 중이면 채팅창에 **`/reload`** 입력 후 `/fs` 로 확인합니다.

### 방법 B: Git 클론 후 1클릭 설치 및 업데이트 (자동 최신 유지 권장)
Windows PowerShell에서 최초 1회 클론 후, 이후에는 배치 파일만 실행하면 됩니다.

```powershell
# 최초 1회
git clone https://github.com/ssacho3-blip/WoW-ForeverSuite.git C:\workspace\ForeverSuite
cd C:\workspace\ForeverSuite
.\scripts\install_windows.ps1

# 이후 업데이트 (Git pull + 자동 설치)
.\scripts\install_windows.ps1 -Pull
```

### 롤백 및 고급 옵션
- **1클릭 롤백**: `Rollback_ForeverSuite_Windows.bat` 더블클릭 (또는 `.\scripts\install_windows.ps1 -Rollback`)
- **수동 경로 지정**: `.\scripts\install_windows.ps1 -WowDir "D:\Games\World of Warcraft\_forever_"`
- **WTF 백업 생략**: `.\scripts\install_windows.ps1 -NoWtfBackup`

---

## 3. Windows ↔ macOS 듀얼 OS 운영 주의사항 (`WTF` 동기화 금지)

- **`WTF/` 폴더는 절대 클라우드(OneDrive/iCloud)로 동기화하지 마세요**: macOS(Metal, Retina)와 Windows(DirectX 12)는 화면 해상도·UI 스케일·오디오 출력 장치 CVar가 달라 설정이 깨질 수 있습니다.
- **ForeverSuite 설정만 동기화하는 정식 방법**:
  1. 기존 기기 인게임에서 **`/fs`** → 상단 **`프로필 공유`** (또는 `/fs setup export`)로 `FS6|FS2:...` 문자열 복사
  2. Windows PC 인게임에서 **`/fs`** → **`프로필 공유 → 가져오기`** 에 붙여넣기 (기기별 HUD 좌표는 자동 격리되고 기능·테마·슬라이더 설정만 안전하게 동기화됩니다)
