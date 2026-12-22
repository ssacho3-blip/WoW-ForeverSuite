<#
.SYNOPSIS
    ForeverSuite Windows Background Auto-Updater & Task Scheduler Manager
.DESCRIPTION
    Checks GitHub Releases (or local git clone) for newer ForeverSuite versions,
    verifies SHA-256 & Zip-Slip safety, defers cleanly while WoW is running to avoid NTFS file locks,
    and invokes install_windows.ps1 for atomic installation + WTF backup.
#>
[CmdletBinding()]
param(
    [string]$Repo = "ssacho3-blip/WoW-ForeverSuite",
    [string]$AddOnsDir = "",
    [string]$WtfDir = "",
    [int]$IntervalMinutes = 30,
    [switch]$RegisterTask,
    [switch]$UnregisterTask,
    [switch]$ForceWhileRunning,
    [switch]$ForceUpdate,
    [switch]$Scheduled,
    [switch]$Quiet,
    [switch]$PauseOnExit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$PinnedRepo = "ssacho3-blip/WoW-ForeverSuite"
$SystemPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
$TaskName = "ForeverSuite_AutoUpdate"
$StateBase = Join-Path $env:USERPROFILE ".foreversuite"
$UpdaterDir = Join-Path $StateBase "updater"
$ConfigPath = Join-Path $StateBase "config.json"
$RollbackHoldPath = Join-Path $StateBase "rollback_hold.json"
$LogDir = Join-Path $StateBase "logs"
$LogPath = Join-Path $LogDir "autoupdate.log"

$null = New-Item -ItemType Directory -Path $UpdaterDir -Force
$null = New-Item -ItemType Directory -Path $LogDir -Force

function Write-Log([string]$Level, [string]$Msg) {
    $ts = [DateTime]::Now.ToString("yyyy-MM-dd HH:mm:ss")
    $line = "[$ts] [$Level] $Msg"
    try {
        if ((Test-Path -LiteralPath $LogPath) -and ((Get-Item -LiteralPath $LogPath).Length -gt 524288)) {
            $tail = Get-Content -LiteralPath $LogPath -Tail 200 -Encoding UTF8 -ErrorAction SilentlyContinue
            Set-Content -LiteralPath $LogPath -Value $tail -Encoding UTF8 -ErrorAction SilentlyContinue
        }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8 -ErrorAction SilentlyContinue
    } catch { }
    if (-not $Quiet) {
        $color = switch ($Level) {
            "OK"    { "Green" }
            "WARN"  { "Yellow" }
            "ERROR" { "Red" }
            default { "Cyan" }
        }
        Write-Host $line -ForegroundColor $color
    }
}

function Finish-Exit([int]$Code, [string]$Summary, [bool]$IsError) {
    if ($IsError) { Write-Log "ERROR" $Summary } else { Write-Log "OK" $Summary }
    if ($PauseOnExit -and -not $Quiet) {
        Write-Host ""
        Read-Host "창을 닫으려면 Enter 키를 누르세요" | Out-Null
    }
    exit $Code
}

function Ensure-HiddenVbs([string]$ScriptPath) {
    $vbsPath = Join-Path $UpdaterDir "run_hidden.vbs"
    $safePs = $ScriptPath.Replace('"', '""')
    $safeExe = $SystemPowerShell.Replace('"', '""')
    $vbsContent = @(
        'Option Explicit',
        'Dim sh, cmd',
        'Set sh = CreateObject("WScript.Shell")',
        ("cmd = """"""" + $safeExe + """"" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """"" + $safePs + """"" -Quiet -Scheduled"""),
        'sh.Run cmd, 0, False'
    ) -join "`r`n"
    $tmpVbs = "$vbsPath.tmp"
    Set-Content -LiteralPath $tmpVbs -Value $vbsContent -Encoding Unicode
    if (Test-Path -LiteralPath $vbsPath -PathType Leaf) {
        [System.IO.File]::Replace($tmpVbs, $vbsPath, [NullString]::Value)
    } else {
        [System.IO.File]::Move($tmpVbs, $vbsPath)
    }
    return $vbsPath
}

function Register-AutoUpdateTask([int]$Minutes) {
    if ($Minutes -lt 5) { $Minutes = 5 }
    if ($Minutes -gt 1439) { $Minutes = 1439 }
    $installedAutoScript = Join-Path $UpdaterDir "auto_update_windows.ps1"
    $srcPath = $MyInvocation.PSCommandPath
    if ([string]::IsNullOrWhiteSpace($srcPath)) { $srcPath = $PSCommandPath }
    if (-not [string]::IsNullOrWhiteSpace($srcPath) -and (Test-Path -LiteralPath $srcPath -PathType Leaf)) {
        $resolvedSrc = (Resolve-Path -LiteralPath $srcPath).Path
        $resolvedDst = [System.IO.Path]::GetFullPath($installedAutoScript)
        if ($resolvedSrc -ine $resolvedDst) {
            $tmpAuto = "$installedAutoScript.tmp"
            Copy-Item -LiteralPath $resolvedSrc -Destination $tmpAuto -Force
            if (Test-Path -LiteralPath $installedAutoScript -PathType Leaf) {
                [System.IO.File]::Replace($tmpAuto, $installedAutoScript, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmpAuto, $installedAutoScript)
            }
        }
    }
    $vbsPath = Ensure-HiddenVbs -ScriptPath $installedAutoScript

    $registered = $false
    try {
        if (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue) {
            $action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument "`"$vbsPath`""
            $trigLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
            $trigLogon.Delay = "PT1M"
            $trigRepeat = New-ScheduledTaskTrigger -Once -At ([DateTime]::Now.AddMinutes(5)) -RepetitionInterval (New-TimeSpan -Minutes $Minutes) -RepetitionDuration (New-TimeSpan -Days 3650)
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew
            $principal = New-ScheduledTaskPrincipal -UserId $env:USERNAME -LogonType Interactive -RunLevel Limited
            Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger @($trigLogon, $trigRepeat) -Settings $settings -Principal $principal -Description "ForeverSuite WoW AddOn automatic background updater" -Force | Out-Null
            $registered = $true
        }
    } catch {
        Write-Log "WARN" "Register-ScheduledTask 실패, schtasks.exe로 대체 등록합니다: $_"
    }

    if (-not $registered) {
        $tr = '\"wscript.exe\" \"' + $vbsPath + '\"'
        & schtasks.exe /Create /F /TN $TaskName /SC MINUTE /MO $Minutes /TR $tr | Out-Null
        if ($LASTEXITCODE -ne 0) {
            throw "Windows 작업 스케줄러 등록 실패 (exit=$LASTEXITCODE)"
        }
    }
    Write-Log "OK" "자동 업데이트 예약 작업 등록 완료: '$TaskName' (로그인 시 + 매 ${Minutes}분, 숨김 백그라운드 실행)"
}

function Unregister-AutoUpdateTask {
    $removed = $false
    $found = $false
    if (Get-Command Unregister-ScheduledTask -ErrorAction SilentlyContinue) {
        $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
        if ($null -ne $existing) {
            $found = $true
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction Stop
            $removed = $true
        }
    }
    if (-not $removed) {
        & schtasks.exe /Query /TN $TaskName 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $found = $true
            & schtasks.exe /Delete /F /TN $TaskName | Out-Null
            if ($LASTEXITCODE -ne 0) {
                throw "예약 작업 '$TaskName' 삭제 실패 (exit=$LASTEXITCODE)"
            }
            $removed = $true
        }
    }
    if ($removed) {
        Write-Log "OK" "자동 업데이트 예약 작업 '$TaskName' 해제 완료."
    } elseif (-not $found) {
        Write-Log "INFO" "등록된 자동 업데이트 예약 작업 '$TaskName'이 없습니다."
    }
}

function Parse-SemVer([string]$Raw) {
    if ([string]::IsNullOrWhiteSpace($Raw)) { return $null }
    $clean = $Raw.Trim().TrimStart('v', 'V')
    if ($clean -match '^(\d+)\.(\d+)\.(\d+)$') {
        return [Version]::new([int]$Matches[1], [int]$Matches[2], [int]$Matches[3])
    }
    return $null
}

function Get-LocalInstalledVersion([string]$TargetAddOnsDir) {
    if ([string]::IsNullOrWhiteSpace($TargetAddOnsDir)) { return $null }
    $toc = Join-Path (Join-Path $TargetAddOnsDir "ForeverSuite") "ForeverSuite.toc"
    if (-not (Test-Path -LiteralPath $toc -PathType Leaf)) { return $null }
    foreach ($line in Get-Content -LiteralPath $toc -Encoding UTF8) {
        if ($line -match '^\s*##\s*Version:\s*(.+?)\s*$') {
            return (Parse-SemVer $Matches[1])
        }
    }
    return $null
}

function Assert-TrustedGitHubUrl([string]$Url, [string]$ExpectedRepo = $PinnedRepo) {
    $uri = [Uri]$Url
    if ($uri.Scheme -ne "https") {
        throw "보안 차단: HTTPS가 아닌 다운로드 URL ($Url)"
    }
    $hostLower = $uri.Host.ToLowerInvariant()
    $pathLower = $uri.AbsolutePath.ToLowerInvariant()
    $repoLower = $ExpectedRepo.ToLowerInvariant()
    if ($hostLower -eq "api.github.com") {
        if (-not $pathLower.StartsWith("/repos/$repoLower/")) {
            throw "보안 차단: 허용되지 않은 GitHub API 저장소 경로 ($($uri.AbsolutePath))"
        }
        return
    }
    if ($hostLower -eq "github.com") {
        if (-not $pathLower.StartsWith("/$repoLower/releases/download/")) {
            throw "보안 차단: 허용되지 않은 GitHub 다운로드 저장소 경로 ($($uri.AbsolutePath))"
        }
        return
    }
    throw "보안 차단: 고정 저장소 URL이 아닌 호스트 ($($uri.Host))"
}

function Expand-ZipSafe([string]$ZipPath, [string]$DestDir) {
    $maxEntries = 5000
    $maxTotalBytes = 512L * 1024L * 1024L
    $null = New-Item -ItemType Directory -Path $DestDir -Force
    $destNoSep = [System.IO.Path]::GetFullPath($DestDir).TrimEnd('\', '/')
    $destFull = $destNoSep + [System.IO.Path]::DirectorySeparatorChar
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        if ($archive.Entries.Count -gt $maxEntries) {
            throw "보안 차단: ZIP 엔트리 수 상한 초과 ($($archive.Entries.Count) > $maxEntries)"
        }
        $seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        [long]$totalBytes = 0
        foreach ($entry in $archive.Entries) {
            if ([string]::IsNullOrEmpty($entry.FullName)) { continue }
            $targetPath = [System.IO.Path]::GetFullPath((Join-Path $DestDir $entry.FullName))
            if ((-not $targetPath.StartsWith($destFull, [System.StringComparison]::OrdinalIgnoreCase)) -and ($targetPath -ine $destNoSep)) {
                throw "보안 차단: ZIP 경로 탈출(Zip-Slip) 감지 ($($entry.FullName))"
            }
            if ($entry.FullName.EndsWith("/") -or $entry.FullName.EndsWith("\")) {
                $null = New-Item -ItemType Directory -Path $targetPath -Force
            } else {
                if (-not $seenPaths.Add($targetPath)) {
                    throw "보안 차단: 대소문자 충돌 중복 파일 감지 ($($entry.FullName))"
                }
                $totalBytes += [long]$entry.Length
                if ($totalBytes -gt $maxTotalBytes) {
                    throw "보안 차단: ZIP 압축 해제 크기 상한 초과 (> 512MB)"
                }
                $parent = Split-Path -Parent $targetPath
                if (-not (Test-Path -LiteralPath $parent)) {
                    $null = New-Item -ItemType Directory -Path $parent -Force
                }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $targetPath, $true)
            }
        }
    } finally {
        $archive.Dispose()
    }
}

function Assert-SafeAddonTree([string]$AddonV2Dir) {
    $allowedExts = @(".toc", ".lua", ".xml", ".ttf", ".otf", ".tga", ".blp", ".ogg", ".wav", ".mp3", ".txt", ".md", ".json")
    foreach ($f in Get-ChildItem -LiteralPath $AddonV2Dir -Recurse -File -Force) {
        if (($f.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "보안 차단: 애드온 트리 내 심볼릭 링크 감지 ($($f.FullName))"
        }
        $ext = $f.Extension.ToLowerInvariant()
        if (-not ($allowedExts -contains $ext)) {
            throw "보안 차단: 애드온 패키지 내 허용되지 않은 파일 확장자 ($($f.Name))"
        }
    }
}

function Test-WowProcessRunning {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(Wow|WowClassic|WowClassicT|WowB|WowT)$' })
    return ($procs.Count -gt 0)
}

$autoLockStream = $null
try {
    if ($UnregisterTask) {
        Unregister-AutoUpdateTask
        Finish-Exit -Code 0 -Summary "ForeverSuite 자동 업데이트가 비활성화되었습니다." -IsError $false
    }
    if ($RegisterTask) {
        Register-AutoUpdateTask -Minutes $IntervalMinutes
        Finish-Exit -Code 0 -Summary "ForeverSuite 자동 업데이트 예약 작업이 등록되었습니다." -IsError $false
    }

    # Acquire exclusive auto-update lock
    $autoLockPath = Join-Path $StateBase "autoupdate.lock"
    try {
        $autoLockStream = [System.IO.File]::Open($autoLockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch {
        Write-Log "INFO" "다른 자동 업데이트 작업이 이미 실행 중이므로 이번 주기를 건너뜁니다."
        exit 0
    }

    # Load saved config.json if AddOnsDir not explicitly passed
    $cfg = $null
    if (Test-Path -LiteralPath $ConfigPath -PathType Leaf) {
        try {
            $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Write-Log "WARN" "config.json 읽기 실패: $_"
        }
    }
    if ([string]::IsNullOrWhiteSpace($AddOnsDir) -and $null -ne $cfg -and $cfg.PSObject.Properties["addOnsDir"]) {
        $AddOnsDir = [string]$cfg.addOnsDir
    }
    if ([string]::IsNullOrWhiteSpace($WtfDir) -and $null -ne $cfg -and $cfg.PSObject.Properties["wtfDir"]) {
        $WtfDir = [string]$cfg.wtfDir
    }
    if ($Repo -ine $PinnedRepo) {
        throw "보안 차단: 허용되지 않은 업데이트 저장소 ($Repo != $PinnedRepo)"
    }
    $Repo = $PinnedRepo
    if ([string]::IsNullOrWhiteSpace($AddOnsDir)) {
        throw "설치된 WoW AddOns 경로가 config.json에 없습니다. Install_ForeverSuite_Windows.bat을 먼저 1회 실행하세요."
    }

    # When invoked from a local release folder (e.g. v7.1.2 Update_Now_Windows.bat), atomically sync the trusted
    # sibling updater/installer scripts into $UpdaterDir BEFORE checking whether AddOns are already up-to-date.
    # This ensures users who already updated AddOns via offline Setup.exe still upgrade their scheduled task scripts.
    $invSelfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    if (-not [string]::IsNullOrWhiteSpace($invSelfDir)) {
        $resolvedSelfDir = [System.IO.Path]::GetFullPath($invSelfDir).TrimEnd('\', '/')
        $resolvedUpdaterDir = [System.IO.Path]::GetFullPath($UpdaterDir).TrimEnd('\', '/')
        $resolvedStateBase = [System.IO.Path]::GetFullPath($StateBase).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        if (($resolvedSelfDir -ine $resolvedUpdaterDir) -and (-not $resolvedSelfDir.StartsWith($resolvedStateBase, [System.StringComparison]::OrdinalIgnoreCase))) {
            $sibInstall = Join-Path $resolvedSelfDir "install_windows.ps1"
            $sibAuto = Join-Path $resolvedSelfDir "auto_update_windows.ps1"
            if ((Test-Path -LiteralPath $sibInstall -PathType Leaf) -and (Test-Path -LiteralPath $sibAuto -PathType Leaf)) {
                $dstInst = Join-Path $UpdaterDir "install_windows.ps1"
                $dstAuto = Join-Path $UpdaterDir "auto_update_windows.ps1"
                $syncId = "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())_${PID}_$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
                $bakInst = "$dstInst.syncbak.$syncId"
                $hadOldInst = Test-Path -LiteralPath $dstInst -PathType Leaf
                $keepBackup = $false
                if ($hadOldInst) { Copy-Item -LiteralPath $dstInst -Destination $bakInst -Force }
                try {
                    foreach ($syncPair in @(@($sibInstall, $dstInst), @($sibAuto, $dstAuto))) {
                        $tmpSync = "$($syncPair[1]).tmp"
                        Copy-Item -LiteralPath $syncPair[0] -Destination $tmpSync -Force
                        if (Test-Path -LiteralPath $syncPair[1] -PathType Leaf) {
                            [System.IO.File]::Replace($tmpSync, $syncPair[1], [NullString]::Value)
                        } else {
                            [System.IO.File]::Move($tmpSync, $syncPair[1])
                        }
                    }
                    Write-Log "INFO" "로컬 업데이터 스크립트($UpdaterDir)를 최신 버전으로 동기화했습니다."
                } catch {
                    # Rollback first script via non-destructive Copy-Item from unique timestamped backup (preserves backup intact on error or retry)
                    if ($hadOldInst -and (Test-Path -LiteralPath $bakInst -PathType Leaf)) {
                        try {
                            Copy-Item -LiteralPath $bakInst -Destination $dstInst -Force
                        } catch {
                            $keepBackup = $true
                            Write-Log "ERROR" "업데이터 동기화 롤백 실패 — 원본 백업 보존됨: $bakInst ($_)"
                        }
                    }
                    throw
                } finally {
                    if ((-not $keepBackup) -and (Test-Path -LiteralPath $bakInst -PathType Leaf)) {
                        Remove-Item -LiteralPath $bakInst -Force -ErrorAction SilentlyContinue
                    }
                }
            }
        }
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $localVer = Get-LocalInstalledVersion -TargetAddOnsDir $AddOnsDir
    Write-Log "INFO" "업데이트 확인 시작 (현재: $(if ($localVer) { "v$localVer" } else { "미설치" }) · 저장소: $Repo)"

    # Respect user uninstall on scheduled/background runs: never silently reinstall when ForeverSuite.toc is absent
    if (($null -eq $localVer) -and (-not $ForceUpdate) -and ($Scheduled -or $Quiet)) {
        Finish-Exit -Code 0 -Summary "로컬 ForeverSuite가 설치되어 있지 않아 예약 자동 업데이트를 건너뜁니다 (신규 설치는 Install_ForeverSuite_Windows.bat 또는 Setup.exe를 실행하세요)." -IsError $false
    }

    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    Assert-TrustedGitHubUrl -Url $apiUrl -ExpectedRepo $PinnedRepo
    $headers = @{
        "User-Agent" = "ForeverSuite-Windows-AutoUpdater/1.0"
        "Accept"     = "application/vnd.github+json"
    }
    $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -TimeoutSec 20
    if ($null -eq $release -or [string]::IsNullOrWhiteSpace([string]$release.tag_name)) {
        throw "GitHub 최신 릴리즈 메타데이터를 가져오지 못했습니다."
    }
    $remoteTag = [string]$release.tag_name
    $remoteVer = Parse-SemVer $remoteTag
    if ($null -eq $remoteVer) {
        throw "유효하지 않은 릴리즈 버전 태그: $remoteTag"
    }

    if ($null -ne $localVer -and $remoteVer -le $localVer) {
        Finish-Exit -Code 0 -Summary "이미 최신 버전입니다 (현재 v$localVer · 최신 v$remoteVer)." -IsError $false
    }

    if ((-not $ForceUpdate) -and (Test-Path -LiteralPath $RollbackHoldPath -PathType Leaf)) {
        $hold = $null
        try {
            $hold = Get-Content -LiteralPath $RollbackHoldPath -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Finish-Exit -Code 0 -Summary "보안/롤백 보호: rollback_hold.json이 손상되어 자동 업데이트를 안전하게 중단합니다 (수동 설치로 복구 가능)." -IsError $false
        }
        $heldVer = $null
        if ($null -ne $hold -and $hold.PSObject.Properties["rolledBackFrom"]) {
            $heldVer = Parse-SemVer ([string]$hold.rolledBackFrom)
        }
        if ($null -eq $heldVer) {
            Finish-Exit -Code 0 -Summary "보안/롤백 보호: rollback_hold.json 버전 정보가 유효하지 않아 자동 업데이트를 건너뜁니다." -IsError $false
        }
        if ($remoteVer -le $heldVer) {
            Finish-Exit -Code 0 -Summary "사용자 롤백 보호가 활성화되어 v$remoteVer 자동 재설치를 건너뜁니다 (수동 설치 시 해제됨)." -IsError $false
        }
    }

    Write-Log "INFO" "새 버전 발견: v$remoteVer (현재: $(if ($localVer) { "v$localVer" } else { "없음" }))"

    # Avoid NTFS file lock conflicts if WoW is actively running (defer silently until WoW closes)
    if ((-not $ForceWhileRunning) -and (Test-WowProcessRunning)) {
        Finish-Exit -Code 0 -Summary "WoW 클라이언트가 실행 중이어서 v$remoteVer 업데이트를 게임 종료 후로 연기합니다." -IsError $false
    }

    # Locate paired Windows ZIP and SHA-256 assets & require exact canonical pinned-repo URLs
    $expectedZipName = "ForeverSuite-Windows-v$($remoteVer.ToString()).zip"
    $expectedShaName = "$expectedZipName.sha256"
    $zipAsset = @($release.assets | Where-Object { $_.name -eq $expectedZipName }) | Select-Object -First 1
    $shaAsset = @($release.assets | Where-Object { $_.name -eq $expectedShaName }) | Select-Object -First 1
    if ($null -eq $zipAsset -or $null -eq $shaAsset) {
        throw "릴리즈 $remoteTag 에 필수 에셋($expectedZipName / $expectedShaName)이 아직 준비되지 않았습니다."
    }

    $canonicalZipUrl = "https://github.com/$PinnedRepo/releases/download/$remoteTag/$expectedZipName"
    $canonicalShaUrl = "https://github.com/$PinnedRepo/releases/download/$remoteTag/$expectedShaName"
    $zipUrl = [string]$zipAsset.browser_download_url
    $shaUrl = [string]$shaAsset.browser_download_url
    if ($zipUrl -ine $canonicalZipUrl -or $shaUrl -ine $canonicalShaUrl) {
        throw "보안 차단: 릴리즈 에셋 URL이 고정 저장소 정본 경로와 일치하지 않습니다."
    }
    Assert-TrustedGitHubUrl -Url $zipUrl -ExpectedRepo $PinnedRepo
    Assert-TrustedGitHubUrl -Url $shaUrl -ExpectedRepo $PinnedRepo

    $runId = "$([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())_${PID}_$([Guid]::NewGuid().ToString('N').Substring(0, 8))"
    $workDir = Join-Path $StateBase "dl_${runId}"
    $null = New-Item -ItemType Directory -Path $workDir -Force
    try {
        $zipFile = Join-Path $workDir $expectedZipName
        $shaFile = Join-Path $workDir $expectedShaName
        Write-Log "INFO" "다운로드 중: $expectedZipName ..."
        Invoke-WebRequest -Uri $shaUrl -OutFile $shaFile -Headers @{ "User-Agent" = "ForeverSuite-Windows-AutoUpdater/1.0" } -UseBasicParsing -TimeoutSec 30
        Invoke-WebRequest -Uri $zipUrl -OutFile $zipFile -Headers @{ "User-Agent" = "ForeverSuite-Windows-AutoUpdater/1.0" } -UseBasicParsing -TimeoutSec 300

        # Strict SHA-256 verification (Fail-Closed: verifies both 64-hex digest and target filename!)
        $shaText = (Get-Content -LiteralPath $shaFile -Raw -Encoding UTF8).Trim()
        if ($shaText -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            throw "SHA-256 파일 형식이 올바르지 않습니다: $shaText"
        }
        $expectedHash = $Matches[1].ToLowerInvariant()
        $shaFileName = $Matches[2].Trim()
        if ($shaFileName -ne $expectedZipName) {
            throw "SHA-256 대상 파일명 불일치 (expected=$expectedZipName, got=$shaFileName)"
        }
        $actualHash = (Get-FileHash -LiteralPath $zipFile -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) {
            throw "SHA-256 무결성 검증 실패 (expected=$expectedHash, actual=$actualHash)"
        }
        Write-Log "OK" "SHA-256 무결성 검증 통과 ($actualHash)"

        # Zip-Slip safe extraction
        $extractDir = Join-Path $workDir "extracted"
        Expand-ZipSafe -ZipPath $zipFile -DestDir $extractDir

        $pkgRoot = Join-Path $extractDir "ForeverSuite-Windows-v$($remoteVer.ToString())"
        $pkgSourceV2 = Join-Path $pkgRoot "v2"
        if (-not (Test-Path -LiteralPath $pkgSourceV2 -PathType Container)) {
            throw "압축 해제된 패키지에서 v2 애드온 폴더를 찾을 수 없습니다."
        }
        Assert-SafeAddonTree -AddonV2Dir $pkgSourceV2

        # Defense-in-depth: verify downloaded package TOC version equals $remoteVer BEFORE invoking installer
        $pkgVer = Get-LocalInstalledVersion $pkgSourceV2
        if ($null -eq $pkgVer -or $pkgVer -ne $remoteVer) {
            throw "보안 차단: 다운로드된 패키지 TOC 버전($pkgVer)이 릴리즈 버전($remoteVer)과 일치하지 않습니다."
        }

        # Always execute a locally trusted installer (NEVER from the downloaded $workDir archive!).
        # Prefer sibling install_windows.ps1 next to the running auto_update_windows.ps1 so that:
        #   - Running v7.1.2 Update_Now_Windows.bat on a v7.1.1 install invokes the matching v7.1.2 installer
        #     (which also upgrades %LOCALAPPDATA%\ForeverSuite\updater\*.ps1 atomically), and
        #   - Scheduled tasks running from $UpdaterDir invoke $UpdaterDir\install_windows.ps1 directly.
        $selfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
        $siblingInstaller = if (-not [string]::IsNullOrWhiteSpace($selfDir)) { Join-Path $selfDir "install_windows.ps1" } else { "" }
        $installedUpdater = Join-Path $UpdaterDir "install_windows.ps1"
        $localInstaller = ""
        if (-not [string]::IsNullOrWhiteSpace($siblingInstaller) -and (Test-Path -LiteralPath $siblingInstaller -PathType Leaf)) {
            $localInstaller = $siblingInstaller
        } elseif (Test-Path -LiteralPath $installedUpdater -PathType Leaf) {
            $localInstaller = $installedUpdater
        } else {
            throw "로컬 설치기(install_windows.ps1)를 찾을 수 없습니다. Install_ForeverSuite_Windows.bat을 먼저 실행하세요."
        }
        $workFull = [System.IO.Path]::GetFullPath($workDir).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
        $instFull = [System.IO.Path]::GetFullPath($localInstaller)
        if ($instFull.StartsWith($workFull, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "보안 차단: 다운로드된 임시 경로의 설치기는 실행할 수 없습니다 ($instFull)"
        }

        # Inspect target installer parameter contract (Fail-Closed on metadata lookup failure so safety switches are never silently dropped!)
        $installerParams = $null
        try {
            $cmdMeta = Get-Command -Name $localInstaller -CommandType ExternalScript -ErrorAction Stop
            if ($null -ne $cmdMeta -and $null -ne $cmdMeta.Parameters) {
                $installerParams = $cmdMeta.Parameters
            }
        } catch {
            throw "보안 차단: 로컬 설치기 매개변수 메타데이터 검증에 실패했습니다 ($localInstaller): $_"
        }
        if ($null -eq $installerParams) {
            throw "보안 차단: 로컬 설치기 매개변수 정보를 읽을 수 없어 설치를 중단합니다 ($localInstaller)."
        }

        Write-Log "INFO" "ForeverSuite v$remoteVer 원자적 설치 실행 중 (로컬 신뢰 설치기 사용)..."
        $cleanAddOns = $AddOnsDir.TrimEnd('\', '/')
        $cleanPkgV2 = $pkgSourceV2.TrimEnd('\', '/')
        $expectedCurrentArg = if ($null -ne $localVer) { $localVer.ToString() } else { "NONE" }
        $installArgs = @(
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", $localInstaller,
            "-SourceDir", $cleanPkgV2,
            "-AddOnsDir", $cleanAddOns,
            "-Quiet",
            "-SkipTaskRegister"
        )
        if (-not $installerParams.ContainsKey("ExpectedVersion")) {
            throw "구형 설치기는 -ExpectedVersion 버전 검증을 지원하지 않습니다. v7.1.2 Install_ForeverSuite_Windows.bat 또는 Update_Now_Windows.bat을 실행하세요."
        }
        $installArgs += @("-ExpectedVersion", $remoteVer.ToString())
        if ($installerParams.ContainsKey("ExpectedCurrentVersion")) {
            $installArgs += @("-ExpectedCurrentVersion", $expectedCurrentArg)
        }
        if (-not $ForceUpdate) {
            if (-not $installerParams.ContainsKey("EnforceRollbackHold")) {
                throw "구형 설치기는 -EnforceRollbackHold 롤백 보호를 지원하지 않습니다. v7.1.2 Install_ForeverSuite_Windows.bat 또는 Update_Now_Windows.bat을 실행하세요."
            }
            $installArgs += "-EnforceRollbackHold"
        } else {
            # Clear rollback_hold.json ONLY inside installer.lock (prevents unlocked post-exit race with concurrent rollback)
            if ($installerParams.ContainsKey("ClearRollbackHold")) {
                $installArgs += "-ClearRollbackHold"
            } else {
                throw "구형 설치기는 -ClearRollbackHold를 지원하지 않아 -ForceUpdate를 안전하게 수행할 수 없습니다. Install_ForeverSuite_Windows.bat을 실행하세요."
            }
        }
        if ($ForceWhileRunning) {
            $installArgs += "-ForceWhileRunning"
        }
        if (-not [string]::IsNullOrWhiteSpace($WtfDir)) {
            $installArgs += @("-WtfDir", $WtfDir.TrimEnd('\', '/'))
        }
        & $SystemPowerShell @installArgs
        if ($LASTEXITCODE -ne 0) {
            throw "설치기 실행 실패 (exit=$LASTEXITCODE)"
        }

        Finish-Exit -Code 0 -Summary "ForeverSuite v$remoteVer 자동 업데이트 완료!" -IsError $false
    } finally {
        if (Test-Path -LiteralPath $workDir) {
            Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} catch {
    Finish-Exit -Code 1 -Summary "자동 업데이트 실패: $_" -IsError $true
} finally {
    if ($null -ne $autoLockStream) {
        try { $autoLockStream.Dispose() } catch { }
    }
}
