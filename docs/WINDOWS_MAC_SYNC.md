# Windows PC 원클릭 설치 · 자동 업데이트 및 macOS 듀얼 OS 가이드 (`ForeverSuite v6.9.3+`)

`ForeverSuite`는 순수 WoW Lua 5.1 + 표준 TOC(`UTF-8` 무 BOM, `## Interface: 16001, 120105`, 15개 독립 애드온 폴더)로 구성되어 **Windows 10/11 PC와 macOS(MacBook Pro / Mac Studio)에서 100% 동일하게 동작**합니다.

---

## 1. Windows PC 1줄 자동 설치 (최초 1회만 실행 → 이후 영구 자동 업데이트)

Windows PowerShell을 열고 아래 **한 줄**만 붙여넣고 Enter를 누르세요 (Git · Rust · Python · 관리자 권한 일체 불필요):

```powershell
irm https://raw.githubusercontent.com/ssacho3-blip/WoW-ForeverSuite/main/scripts/bootstrap_windows.ps1 | iex
```

또는 GitHub [최신 릴리즈](https://github.com/ssacho3-blip/WoW-ForeverSuite/releases/latest)에서 `ForeverSuite-Windows-vX.Y.Z.zip`을 받아 압축 해제 후 **`Install_ForeverSuite_Windows.bat`** 을 더블클릭해도 동일하게 설치 + 자동 업데이트가 활성화됩니다.

---

## 2. 자동 업데이트 동작 방식 (`ForeverSuite_AutoUpdate`)

설치가 끝나면 `%USERPROFILE%\.foreversuite\updater\`에 영구 업데이터가 복사되고, 사용자 권한 Windows 작업 스케줄러(`ForeverSuite_AutoUpdate`)가 자동 등록됩니다(**압축 푼 Downloads 폴더를 지워도 자동 업데이트가 계속 유지**됩니다).

- **실행 주기**: Windows 로그인 1분 후 + **매 30분마다** 완전 숨김 모드(`run_hidden.vbs`, 검은 콘솔 창 깜빡임 0회)
- **무결성 검증 (Fail-Closed)**: GitHub Releases 최신 버전 SemVer 비교 → 신뢰된 GitHub HTTPS 호스트 검증 → **SHA-256 해시 + 파일명 일치 검증** → Zip-Slip 경로 탈출 검사 → 동일 디렉토리 `Directory::Move` 원자적 스왑
- **게임 중 간섭 제로**: `WowClassic.exe`가 실행 중이면 NTFS 파일 잠금을 피하기 위해 업데이트를 자동 연기하고, 게임 종료 후 다음 주기(또는 로그인 시)에 자동 적용
- **백업 & 로그**:
  - WTF 사전 백업 및 이전 버전 백업: `%USERPROFILE%\.foreversuite\backups\` (최근 2개 자동 회전)
  - 자동 업데이트 로그: `%USERPROFILE%\.foreversuite\logs\autoupdate.log`

### 수동 제어 배치 파일 / 명령어
- **지금 즉시 업데이트 확인**: `Update_Now_Windows.bat` 더블클릭 (또는 `powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.foreversuite\updater\auto_update_windows.ps1"`)
- **자동 업데이트 끄기**: `Disable_AutoUpdate_Windows.bat` 더블클릭 (또는 `...auto_update_windows.ps1 -UnregisterTask`)
- **직전 버전으로 1클릭 롤백**: `Rollback_ForeverSuite_Windows.bat` 더블클릭
- **자동 업데이트 없이 설치만**: `.\scripts\install_windows.ps1 -NoAutoUpdate`
- **수동 WoW 경로 지정**: `.\scripts\install_windows.ps1 -WowDir "D:\Games\World of Warcraft\_forever_"`

---

## 3. macOS ↔ Windows 듀얼 OS 동기화 주의사항

- **`WTF/` 폴더는 절대 클라우드(OneDrive/iCloud)로 동기화하지 마세요**: macOS(Metal, Retina)와 Windows(DirectX 12)는 화면 해상도·UI 스케일·오디오 CVar가 서로 다릅니다.
- **ForeverSuite 설정만 동기화**:
  1. 기존 기기 인게임 `/fs` → 상단 **`프로필 공유`**(또는 `/fs setup export`)에서 문자열 복사
  2. Windows PC 인게임 `/fs` → **`프로필 공유 → 가져오기`** 에 붙여넣기 (기기별 HUD 좌표는 자동 격리되고 기능·테마·슬라이더 설정만 동기화됩니다)
