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
    [switch]$Quiet,
    [switch]$PauseOnExit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$TaskName = "ForeverSuite_AutoUpdate"
$StateBase = Join-Path $env:USERPROFILE ".foreversuite"
$UpdaterDir = Join-Path $StateBase "updater"
$ConfigPath = Join-Path $StateBase "config.json"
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
    $vbsContent = @(
        'Option Explicit',
        'Dim sh, cmd',
        'Set sh = CreateObject("WScript.Shell")',
        ("cmd = ""powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File """"" + $safePs + """"" -Quiet"""),
        'sh.Run cmd, 0, False'
    ) -join "`r`n"
    $tmpVbs = "$vbsPath.tmp"
    Set-Content -LiteralPath $tmpVbs -Value $vbsContent -Encoding Unicode
    if (Test-Path -LiteralPath $vbsPath -PathType Leaf) {
        [System.IO.File]::Replace($tmpVbs, $vbsPath, $null)
    } else {
        [System.IO.File]::Move($tmpVbs, $vbsPath)
    }
    return $vbsPath
}

function Register-AutoUpdateTask([int]$Minutes) {
    if ($Minutes -lt 5) { $Minutes = 5 }
    if ($Minutes -gt 1439) { $Minutes = 1439 }
    $installedAutoScript = Join-Path $UpdaterDir "auto_update_windows.ps1"
    if (-not (Test-Path -LiteralPath $installedAutoScript -PathType Leaf)) {
        Copy-Item -LiteralPath $MyInvocation.PSCommandPath -Destination $installedAutoScript -Force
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
    try {
        if (Get-Command Unregister-ScheduledTask -ErrorAction SilentlyContinue) {
            $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
            if ($null -ne $existing) {
                Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
                $removed = $true
            }
        }
    } catch { }
    if (-not $removed) {
        & schtasks.exe /Delete /F /TN $TaskName 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { $removed = $true }
    }
    if ($removed) {
        Write-Log "OK" "자동 업데이트 예약 작업 '$TaskName' 해제 완료."
    } else {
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

function Assert-TrustedGitHubUrl([string]$Url) {
    $uri = [Uri]$Url
    if ($uri.Scheme -ne "https") {
        throw "보안 차단: HTTPS가 아닌 다운로드 URL ($Url)"
    }
    $allowedHosts = @("github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com", "api.github.com")
    if (-not ($allowedHosts -contains $uri.Host.ToLowerInvariant())) {
        throw "보안 차단: 허용되지 않은 다운로드 호스트 ($($uri.Host))"
    }
}

function Expand-ZipSafe([string]$ZipPath, [string]$DestDir) {
    $null = New-Item -ItemType Directory -Path $DestDir -Force
    $destNoSep = [System.IO.Path]::GetFullPath($DestDir).TrimEnd('\', '/')
    $destFull = $destNoSep + [System.IO.Path]::DirectorySeparatorChar
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        foreach ($entry in $archive.Entries) {
            if ([string]::IsNullOrEmpty($entry.FullName)) { continue }
            $targetPath = [System.IO.Path]::GetFullPath((Join-Path $DestDir $entry.FullName))
            if ((-not $targetPath.StartsWith($destFull, [System.StringComparison]::OrdinalIgnoreCase)) -and ($targetPath -ine $destNoSep)) {
                throw "보안 차단: ZIP 경로 탈출(Zip-Slip) 감지 ($($entry.FullName))"
            }
            if ($entry.FullName.EndsWith("/") -or $entry.FullName.EndsWith("\")) {
                $null = New-Item -ItemType Directory -Path $targetPath -Force
            } else {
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
    if ($null -ne $cfg -and $cfg.PSObject.Properties["repo"] -and -not [string]::IsNullOrWhiteSpace([string]$cfg.repo)) {
        $Repo = [string]$cfg.repo
    }
    if ([string]::IsNullOrWhiteSpace($AddOnsDir)) {
        throw "설치된 WoW AddOns 경로가 config.json에 없습니다. Install_ForeverSuite_Windows.bat을 먼저 1회 실행하세요."
    }

    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $localVer = Get-LocalInstalledVersion -TargetAddOnsDir $AddOnsDir
    Write-Log "INFO" "업데이트 확인 시작 (현재: $(if ($localVer) { "v$localVer" } else { "미설치" }) · 저장소: $Repo)"

    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    Assert-TrustedGitHubUrl $apiUrl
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

    Write-Log "INFO" "새 버전 발견: v$remoteVer (현재: $(if ($localVer) { "v$localVer" } else { "없음" }))"

    # Avoid NTFS file lock conflicts if WoW is actively running (defer silently until WoW closes)
    if ((-not $ForceWhileRunning) -and (Test-WowProcessRunning)) {
        Finish-Exit -Code 0 -Summary "WoW 클라이언트가 실행 중이어서 v$remoteVer 업데이트를 게임 종료 후로 연기합니다." -IsError $false
    }

    # Locate paired Windows ZIP and SHA-256 assets
    $expectedZipName = "ForeverSuite-Windows-v$($remoteVer.ToString()).zip"
    $expectedShaName = "$expectedZipName.sha256"
    $zipAsset = @($release.assets | Where-Object { $_.name -eq $expectedZipName }) | Select-Object -First 1
    $shaAsset = @($release.assets | Where-Object { $_.name -eq $expectedShaName }) | Select-Object -First 1
    if ($null -eq $zipAsset -or $null -eq $shaAsset) {
        throw "릴리즈 $remoteTag 에 필수 에셋($expectedZipName / $expectedShaName)이 아직 준비되지 않았습니다."
    }

    $zipUrl = [string]$zipAsset.browser_download_url
    $shaUrl = [string]$shaAsset.browser_download_url
    Assert-TrustedGitHubUrl $zipUrl
    Assert-TrustedGitHubUrl $shaUrl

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
        $pkgInstaller = Join-Path (Join-Path $pkgRoot "scripts") "install_windows.ps1"
        $pkgSourceV2 = Join-Path $pkgRoot "v2"
        if (-not (Test-Path -LiteralPath $pkgInstaller -PathType Leaf)) {
            throw "압축 해제된 패키지에서 install_windows.ps1을 찾을 수 없습니다."
        }

        # Execute atomic installation using the new package's verified installer
        Write-Log "INFO" "ForeverSuite v$remoteVer 원자적 설치 실행 중..."
        $cleanAddOns = $AddOnsDir.TrimEnd('\', '/')
        $cleanPkgV2 = $pkgSourceV2.TrimEnd('\', '/')
        $installArgs = @(
            "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", $pkgInstaller,
            "-SourceDir", $cleanPkgV2,
            "-AddOnsDir", $cleanAddOns,
            "-Quiet",
            "-SkipTaskRegister"
        )
        if (-not [string]::IsNullOrWhiteSpace($WtfDir)) {
            $installArgs += @("-WtfDir", $WtfDir.TrimEnd('\', '/'))
        }
        & powershell.exe @installArgs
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
