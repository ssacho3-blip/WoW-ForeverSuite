<#
.SYNOPSIS
    ForeverSuite Windows 1-Click Installer & Rollback Tool (WoW Forever _forever_)
.DESCRIPTION
    Zero-dependency PowerShell 5.1+ / 7+ installer for Windows 10/11.
    - Exclusive installer lock prevents concurrent runs
    - Auto-detects World of Warcraft\_forever_ (Registry, C..H drives, or Windows Folder Picker)
    - Creates external WTF ZIP backup (.NET ZipFile incl. hidden files) + committed ForeverSuite* backup (keep=2)
    - Same-directory transactional swap (Invoke-AtomicAddonSwap) preserves unmoved originals & never discards parked originals on restore error
    - Never touches other third-party addons (Baganator, WeakAuras, etc.) or syncs WTF across OSes
#>
[CmdletBinding()]
param(
    [string]$WowDir = "",
    [string]$AddOnsDir = "",
    [string]$WtfDir = "",
    [string]$SourceDir = "",
    [int]$KeepBackups = 2,
    [switch]$Pull,
    [switch]$NoWtfBackup,
    [switch]$NoAutoUpdate,
    [switch]$SkipTaskRegister,
    [switch]$ForceWhileRunning,
    [int]$AutoUpdateIntervalMinutes = 30,
    [string]$ExpectedVersion = "",
    [string]$ExpectedCurrentVersion = "",
    [switch]$EnforceRollbackHold,
    [switch]$ClearRollbackHold,
    [switch]$Rollback,
    [switch]$Quiet,
    [switch]$PauseOnExit
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$SystemPowerShell = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"

$ExpectedAddOns = @(
    "ForeverSuite",
    "ForeverSuite_Data",
    "ForeverSuite_Data_Atlas",
    "ForeverSuite_Data_BiS",
    "ForeverSuite_Data_Dungeon",
    "ForeverSuite_Data_Items",
    "ForeverSuite_Data_MapExtra",
    "ForeverSuite_Data_MapPins",
    "ForeverSuite_Data_Pet",
    "ForeverSuite_Data_Profession",
    "ForeverSuite_Data_QuestExtra",
    "ForeverSuite_Data_Reward",
    "ForeverSuite_Fonts_Global",
    "ForeverSuite_Media",
    "ForeverSuite_Media_Assets"
)

function Write-Info([string]$Msg) {
    Write-Host "[ForeverSuite] $Msg" -ForegroundColor Cyan
}

function Write-Ok([string]$Msg) {
    Write-Host "[OK] $Msg" -ForegroundColor Green
}

function Write-WarnMsg([string]$Msg) {
    Write-Host "[WARN] $Msg" -ForegroundColor Yellow
}

function Write-ErrMsg([string]$Msg) {
    Write-Host "[ERROR] $Msg" -ForegroundColor Red
}

function Finish-Exit([int]$Code, [string]$Summary, [bool]$IsError) {
    if ($PauseOnExit -and -not $Quiet) {
        Write-Host ""
        if ($IsError) {
            Write-ErrMsg $Summary
        } else {
            Write-Ok $Summary
        }
        Write-Host ""
        Read-Host "창을 닫으려면 Enter 키를 누르세요" | Out-Null
    }
    exit $Code
}

function Resolve-ForeverRootFromCandidate([string]$Candidate) {
    if ([string]::IsNullOrWhiteSpace($Candidate)) { return $null }
    $clean = $Candidate.Trim().Trim('"').TrimEnd('\', '/')
    if (-not (Test-Path -LiteralPath $clean -PathType Container)) { return $null }

    if ((Split-Path -Leaf $clean) -ieq "_forever_") {
        return $clean
    }
    $sub = Join-Path $clean "_forever_"
    if (Test-Path -LiteralPath $sub -PathType Container) {
        return $sub
    }
    if ((Split-Path -Leaf $clean) -ieq "AddOns") {
        $iface = Split-Path -Parent $clean
        if ((Split-Path -Leaf $iface) -ieq "Interface") {
            $parentRoot = Split-Path -Parent $iface
            if ((Split-Path -Leaf $parentRoot) -ieq "_forever_") {
                return $parentRoot
            }
            $siblingForever = Join-Path (Split-Path -Parent $parentRoot) "_forever_"
            if (Test-Path -LiteralPath $siblingForever -PathType Container) {
                return $siblingForever
            }
            return $null
        }
    }
    if ((Split-Path -Leaf $clean) -ieq "Interface") {
        $parentRoot = Split-Path -Parent $clean
        if ((Split-Path -Leaf $parentRoot) -ieq "_forever_") {
            return $parentRoot
        }
        $siblingForever = Join-Path (Split-Path -Parent $parentRoot) "_forever_"
        if (Test-Path -LiteralPath $siblingForever -PathType Container) {
            return $siblingForever
        }
        return $null
    }
    return $null
}

function Find-WowForeverRoot {
    param([string]$ExplicitWowDir)

    if (-not [string]::IsNullOrWhiteSpace($ExplicitWowDir)) {
        $resolved = Resolve-ForeverRootFromCandidate $ExplicitWowDir
        if ($resolved) { return $resolved }
        throw "지정한 경로에서 WoW _forever_ 폴더를 찾을 수 없습니다: $ExplicitWowDir"
    }

    $regKeys = @(
        "HKLM:\SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft",
        "HKLM:\SOFTWARE\Blizzard Entertainment\World of Warcraft",
        "HKCU:\Software\Blizzard Entertainment\World of Warcraft"
    )
    foreach ($rk in $regKeys) {
        try {
            if (Test-Path -LiteralPath $rk) {
                $props = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
                if ($null -ne $props -and $props.PSObject.Properties["InstallPath"]) {
                    $resolved = Resolve-ForeverRootFromCandidate ([string]$props.InstallPath)
                    if ($resolved) { return $resolved }
                }
            }
        } catch {
            # Continue scanning
        }
    }

    $relPaths = @(
        "Program Files (x86)\World of Warcraft\_forever_",
        "Program Files\World of Warcraft\_forever_",
        "World of Warcraft\_forever_",
        "Games\World of Warcraft\_forever_",
        "Blizzard\World of Warcraft\_forever_",
        "Battle.net\World of Warcraft\_forever_"
    )
    foreach ($driveLetter in @("C", "D", "E", "F", "G", "H")) {
        $rootDrive = "${driveLetter}:\"
        if (-not (Test-Path -LiteralPath $rootDrive)) { continue }
        foreach ($rp in $relPaths) {
            $cand = Join-Path $rootDrive $rp
            if (Test-Path -LiteralPath $cand -PathType Container) {
                return $cand
            }
        }
    }

    if (-not $Quiet) {
        Write-WarnMsg "기본 경로에서 'World of Warcraft\_forever_' 폴더를 자동 감지하지 못했습니다."
        Write-Info "폴더 선택 창에서 'World of Warcraft' 또는 '_forever_' 폴더를 선택해 주세요..."
        try {
            Add-Type -AssemblyName System.Windows.Forms
            $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
            $dlg.Description = "World of Warcraft (또는 _forever_) 설치 폴더를 선택하세요"
            $dlg.ShowNewFolderButton = $false
            if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                $resolved = Resolve-ForeverRootFromCandidate $dlg.SelectedPath
                if ($resolved) { return $resolved }
                throw "선택한 폴더 아래에 _forever_ 클라이언트가 없습니다: $($dlg.SelectedPath)"
            }
        } catch {
            throw "WoW _forever_ 경로를 선택하지 못했습니다. -WowDir 인자로 경로를 지정해 실행하세요. ($_)"
        }
    }

    throw "World of Warcraft\_forever_ 경로를 찾을 수 없습니다. 예: -WowDir 'C:\Program Files (x86)\World of Warcraft\_forever_'"
}

function Resolve-SourceRoot([string]$ExplicitSource, [string]$ScriptDir) {
    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($ExplicitSource)) {
        $candidates += $ExplicitSource
    }
    $repoRoot = Split-Path -Parent $ScriptDir
    $candidates += (Join-Path $repoRoot "v2")
    $candidates += $repoRoot
    $candidates += $ScriptDir

    foreach ($c in $candidates) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        $coreToc = Join-Path (Join-Path $c "ForeverSuite") "ForeverSuite.toc"
        if (Test-Path -LiteralPath $coreToc -PathType Leaf) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    throw "ForeverSuite 애드온 소스 폴더(v2\ForeverSuite\ForeverSuite.toc)를 찾을 수 없습니다. 전체 ZIP을 압축 해제한 뒤 실행하세요."
}

function Get-TocVersion([string]$TocPath) {
    $lines = Get-Content -LiteralPath $TocPath -Encoding UTF8
    foreach ($line in $lines) {
        if ($line -match '^\s*##\s*Version:\s*(.+?)\s*$') {
            return $Matches[1].Trim()
        }
    }
    return "unknown"
}

function Rotate-Backups([string]$DirPath, [string]$FilterPattern, [int]$Keep) {
    if ($Keep -lt 1) { $Keep = 1 }
    if (-not (Test-Path -LiteralPath $DirPath)) { return }
    $items = @(Get-ChildItem -LiteralPath $DirPath -Filter $FilterPattern -Force | Sort-Object LastWriteTimeUtc -Descending)
    if ($items.Count -gt $Keep) {
        for ($i = $Keep; $i -lt $items.Count; $i++) {
            if ($items[$i].PSIsContainer) {
                $marker = Join-Path $items[$i].FullName "backup.complete"
                if (Test-Path -LiteralPath $marker -PathType Leaf) {
                    try {
                        Remove-Item -LiteralPath $marker -Force
                    } catch {
                        continue
                    }
                    if (Test-Path -LiteralPath $marker -PathType Leaf) {
                        continue
                    }
                }
            }
            Remove-Item -LiteralPath $items[$i].FullName -Recurse -Force -ErrorAction SilentlyContinue
        }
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

function Copy-FolderSafe {
    param(
        [string]$Src,
        [string]$Dst,
        [switch]$BackupMode
    )
    $null = New-Item -ItemType Directory -Path $Dst -Force
    $entries = Get-ChildItem -LiteralPath $Src -Recurse -Force
    $srcResolved = (Resolve-Path -LiteralPath $Src).Path.TrimEnd('\', '/')
    foreach ($item in $entries) {
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw "보안 차단: 심볼릭 링크가 감지되었습니다 ($($item.FullName))"
        }
        $rel = $item.FullName.Substring($srcResolved.Length).TrimStart('\', '/')
        if (-not $BackupMode) {
            $lowerSegs = $rel.ToLowerInvariant().Split(@('\', '/'))
            if ($lowerSegs -contains ".ds_store" -or $lowerSegs -contains "thumbs.db" -or $lowerSegs -contains ".git" -or $lowerSegs -contains "private" -or $lowerSegs -contains "foreversuite_dev") {
                continue
            }
        }
        $targetPath = Join-Path $Dst $rel
        if ($item.PSIsContainer) {
            $null = New-Item -ItemType Directory -Path $targetPath -Force
        } else {
            $parentDir = Split-Path -Parent $targetPath
            if (-not (Test-Path -LiteralPath $parentDir)) {
                $null = New-Item -ItemType Directory -Path $parentDir -Force
            }
            Copy-Item -LiteralPath $item.FullName -Destination $targetPath -Force
        }
    }
}

function Test-WowProcessRunning {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -match '^(Wow|WowClassic|WowClassicT|WowB|WowT)$' })
    return ($procs.Count -gt 0)
}

function Invoke-AtomicAddonSwap {
    param(
        [string]$TargetAddOnsDir,
        [string]$StagingDir,
        [string[]]$AddonNames,
        [string]$RunId
    )
    $oldDir = Join-Path $TargetAddOnsDir ".foreversuite_old_${RunId}"
    $movedAside = New-Object System.Collections.Generic.List[string]
    $promoted = New-Object System.Collections.Generic.List[string]
    $keepOldDir = $false

    # Promote satellite Data/Media/Font folders FIRST and ForeverSuite Core LAST so a crash never leaves new Core with stale data
    $orderedNames = @($AddonNames | Where-Object { $_ -ne "ForeverSuite" })
    if ($AddonNames -contains "ForeverSuite") {
        $orderedNames += "ForeverSuite"
    }

    try {
        $null = New-Item -ItemType Directory -Path $oldDir -Force
        # Phase 1: Move ONLY explicitly owned folders in $ExpectedAddOns aside (never delete user custom ForeverSuite_* folders!)
        foreach ($existing in Get-ChildItem -LiteralPath $TargetAddOnsDir -Directory -Force -ErrorAction SilentlyContinue) {
            if ($ExpectedAddOns -contains $existing.Name) {
                [System.IO.Directory]::Move($existing.FullName, (Join-Path $oldDir $existing.Name))
                $movedAside.Add($existing.Name)
            }
        }
        # Phase 2: Promote staged folders via strict same-directory rename (throws if target exists; never nests)
        foreach ($addon in $orderedNames) {
            [System.IO.Directory]::Move((Join-Path $StagingDir $addon), (Join-Path $TargetAddOnsDir $addon))
            $promoted.Add($addon)
        }
    } catch {
        Write-ErrMsg "원자적 스왑 중 오류 발생 — 안전 복구를 수행합니다: $_"
        # Step A: Remove ONLY folders promoted during this failed swap (never touch unmoved originals!)
        foreach ($pName in $promoted) {
            $pPath = Join-Path $TargetAddOnsDir $pName
            if (Test-Path -LiteralPath $pPath) {
                try {
                    Remove-Item -LiteralPath $pPath -Recurse -Force
                } catch {
                    $keepOldDir = $true
                    Write-WarnMsg "부분 설치 폴더 정리 실패: $pPath ($_)"
                }
            }
        }
        # Step B: Restore every parked original folder via Directory::Move (never nests); preserve $oldDir on any failure!
        foreach ($mName in $movedAside) {
            $parkedPath = Join-Path $oldDir $mName
            $livePath = Join-Path $TargetAddOnsDir $mName
            if (Test-Path -LiteralPath $parkedPath) {
                try {
                    [System.IO.Directory]::Move($parkedPath, $livePath)
                } catch {
                    $keepOldDir = $true
                    Write-ErrMsg "기존 폴더 원복 실패 (보존 경로 유지): $parkedPath ($_)"
                }
            }
        }
        if ($keepOldDir) {
            Write-ErrMsg "복구 미완료 원본이 보존되어 있습니다: $oldDir"
        }
        throw
    } finally {
        if (-not $keepOldDir -and (Test-Path -LiteralPath $oldDir)) {
            Remove-Item -LiteralPath $oldDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

$lockStream = $null
try {
    Write-Host "============================================================" -ForegroundColor DarkYellow
    Write-Host "  ForeverSuite Windows Installer (WoW Forever _forever_)" -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor DarkYellow

    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
    $repoRoot = Split-Path -Parent $scriptDir

    $stateBase = Join-Path $env:USERPROFILE ".foreversuite"
    $backupBase = Join-Path $stateBase "backups"
    $wtfBackupBase = Join-Path $backupBase "wtf_backups"
    $null = New-Item -ItemType Directory -Path $backupBase -Force
    $null = New-Item -ItemType Directory -Path $wtfBackupBase -Force

    # Acquire BOTH exclusive locks in deterministic order to prevent interference with
    # other PowerShell install/rollback runs ($stateBase\installer.lock) AND Setup.exe ($backupBase\installer.lock)
    $lockPath = Join-Path $stateBase "installer.lock"
    $backupLockPath = Join-Path $backupBase "installer.lock"
    $backupLockStream = $null
    try {
        $lockStream = [System.IO.File]::Open($lockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        $backupLockStream = [System.IO.File]::Open($backupLockPath, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    } catch {
        throw "이미 다른 ForeverSuite 설치(또는 Setup.exe/롤백) 작업이 실행 중입니다 ($lockPath / $backupLockPath)."
    }

    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $runId = "${ts}_${PID}_$([Guid]::NewGuid().ToString('N').Substring(0, 8))"

    # Resolve AddOns & WTF paths
    if ([string]::IsNullOrWhiteSpace($AddOnsDir)) {
        $foreverRoot = Find-WowForeverRoot -ExplicitWowDir $WowDir
        $AddOnsDir = Join-Path (Join-Path $foreverRoot "Interface") "AddOns"
        if ([string]::IsNullOrWhiteSpace($WtfDir)) {
            $WtfDir = Join-Path $foreverRoot "WTF"
        }
    }
    $canonicalAddOnsDir = [System.IO.Path]::GetFullPath($AddOnsDir).TrimEnd('\', '/')
    # Validate final destination even when -AddOnsDir is explicitly passed (never allow _retail_!)
    $leafAddOns = Split-Path -Leaf $canonicalAddOnsDir
    $parentIface = Split-Path -Parent $canonicalAddOnsDir
    $leafIface = if ($parentIface) { Split-Path -Leaf $parentIface } else { "" }
    $grandRoot = if ($parentIface) { Split-Path -Parent $parentIface } else { "" }
    $leafRoot = if ($grandRoot) { Split-Path -Leaf $grandRoot } else { "" }
    if (($leafAddOns -ine "AddOns") -or ($leafIface -ine "Interface") -or ($leafRoot -ine "_forever_")) {
        throw "보안 차단: 대상 AddOns 경로가 '_forever_\Interface\AddOns' 구조가 아닙니다 ($canonicalAddOnsDir)."
    }
    foreach ($ancestor in @($grandRoot, $parentIface, $canonicalAddOnsDir)) {
        if (-not [string]::IsNullOrWhiteSpace($ancestor) -and (Test-Path -LiteralPath $ancestor)) {
            $ancItem = Get-Item -LiteralPath $ancestor -Force
            if (($ancItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                throw "보안 차단: 대상 경로에 심볼릭 링크 또는 정션(ReparsePoint)이 포함되어 있습니다 ($ancestor)."
            }
        }
    }
    if (-not (Test-Path -LiteralPath $canonicalAddOnsDir -PathType Container)) {
        $null = New-Item -ItemType Directory -Path $canonicalAddOnsDir -Force
    }
    $AddOnsDir = $canonicalAddOnsDir
    Write-Info "대상 애드온 폴더: $canonicalAddOnsDir"

    if ((-not $ForceWhileRunning) -and (Test-WowProcessRunning)) {
        throw "WoW 클라이언트가 실행 중입니다. NTFS 파일 잠금 및 WTF 손상을 방지하기 위해 WoW를 종료한 뒤 다시 실행하세요 (강제 진행: -ForceWhileRunning)."
    }

    # Fail-Closed check: never overwrite/rollback an AddOns folder that has an unfinished SFX swap_journal
    $pendingJournals = @(Get-ChildItem -LiteralPath $backupBase -File -Force -Filter "swap_journal*.json" -ErrorAction Stop)
    foreach ($jf in $pendingJournals) {
        $jMatchesTarget = $false
        $jCorrupt = $false
        try {
            $jObj = Get-Content -LiteralPath $jf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($null -eq $jObj) {
                $jCorrupt = $true
            } else {
                $derivedTargets = New-Object System.Collections.Generic.List[string]
                if ($jObj.PSObject.Properties["target_addons_dir"] -and -not [string]::IsNullOrWhiteSpace([string]$jObj.target_addons_dir)) {
                    $derivedTargets.Add([System.IO.Path]::GetFullPath([string]$jObj.target_addons_dir).TrimEnd('\', '/'))
                }
                if ($jObj.PSObject.Properties["parking_dir"] -and -not [string]::IsNullOrWhiteSpace([string]$jObj.parking_dir)) {
                    $pParent = Split-Path -Parent ([string]$jObj.parking_dir)
                    if ([string]::IsNullOrWhiteSpace($pParent)) { $jCorrupt = $true }
                    else { $derivedTargets.Add([System.IO.Path]::GetFullPath($pParent).TrimEnd('\', '/')) }
                }
                if ($jObj.PSObject.Properties["staging_dir"] -and -not [string]::IsNullOrWhiteSpace([string]$jObj.staging_dir)) {
                    $sParent = Split-Path -Parent ([string]$jObj.staging_dir)
                    if ([string]::IsNullOrWhiteSpace($sParent)) { $jCorrupt = $true }
                    else { $derivedTargets.Add([System.IO.Path]::GetFullPath($sParent).TrimEnd('\', '/')) }
                }
                if ($derivedTargets.Count -eq 0) {
                    $jCorrupt = $true
                } else {
                    $firstT = $derivedTargets[0]
                    foreach ($dt in $derivedTargets) {
                        if ($dt -ine $firstT) { $jCorrupt = $true }
                        if ($dt -ieq $canonicalAddOnsDir) { $jMatchesTarget = $true }
                    }
                }
            }
        } catch {
            $jCorrupt = $true
        }
        if ($jCorrupt -or $jMatchesTarget) {
            throw "미완료 Setup.exe 복구 저널($($jf.Name))이 감지되었습니다. 데이터 손상을 막기 위해 PowerShell 설치/롤백을 중단합니다. ForeverSuite-Setup-Windows.exe를 1회 실행해 자동 복구를 먼저 완료해 주세요."
        }
    }

    # Rollback mode (selects only committed backups whose manifest-listed folders, allowlist, target & TOCs are 100% intact)
    if ($Rollback) {
        $currentInstalledVer = $null
        $liveCoreToc = Join-Path (Join-Path $canonicalAddOnsDir "ForeverSuite") "ForeverSuite.toc"
        if (Test-Path -LiteralPath $liveCoreToc -PathType Leaf) {
            $currentInstalledVer = Get-TocVersion $liveCoreToc
        }
        $candidates = @(Get-ChildItem -LiteralPath $backupBase -Directory -Filter "prev_backup_*" | Sort-Object LastWriteTimeUtc -Descending)
        $latest = $null
        $expectedBackupFolders = @()
        foreach ($cand in $candidates) {
            $markerPath = Join-Path $cand.FullName "backup.complete"
            if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) { continue }
            $listed = @()
            $expectedCount = 0
            $backupTarget = ""
            foreach ($ml in Get-Content -LiteralPath $markerPath -Encoding UTF8) {
                if ($ml -match '^count=(\d+)$') {
                    $expectedCount = [int]$Matches[1]
                } elseif ($ml -match '^folders=(.+)$') {
                    $listed = @($Matches[1].Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" })
                } elseif ($ml -match '^target=(.+)$') {
                    $backupTarget = [System.IO.Path]::GetFullPath($Matches[1].Trim()).TrimEnd('\', '/')
                }
            }
            if (([string]::IsNullOrWhiteSpace($backupTarget)) -or ($backupTarget -ine $canonicalAddOnsDir)) { continue }
            if ($expectedCount -le 0 -or $listed.Count -ne $expectedCount -or (-not ($listed -contains "ForeverSuite"))) { continue }
            $allAllowed = $true
            foreach ($fn in $listed) {
                if (-not ($ExpectedAddOns -contains $fn)) {
                    $allAllowed = $false
                    break
                }
            }
            if (-not $allAllowed) { continue }
            $allIntact = $true
            foreach ($fn in $listed) {
                if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $cand.FullName $fn) "$fn.toc") -PathType Leaf)) {
                    $allIntact = $false
                    break
                }
            }
            if ($allIntact) {
                $latest = $cand
                $expectedBackupFolders = $listed
                break
            }
        }
        if ($null -eq $latest) {
            throw "복원 가능한 완전한 백업(prev_backup_* + backup.complete 매니페스트 일치)이 없습니다: $backupBase"
        }
        $rbStage = Join-Path $canonicalAddOnsDir ".foreversuite_rb_stage_${runId}"
        $null = New-Item -ItemType Directory -Path $rbStage -Force
        try {
            Write-Info "매니페스트 검증된 최근 백업을 스테이징 중: $($latest.FullName)"
            foreach ($fn in $expectedBackupFolders) {
                Copy-FolderSafe -Src (Join-Path $latest.FullName $fn) -Dst (Join-Path $rbStage $fn) -BackupMode
                if (-not (Test-Path -LiteralPath (Join-Path (Join-Path $rbStage $fn) "$fn.toc") -PathType Leaf)) {
                    throw "백업 스테이징 무결성 오류: $fn.toc 누락"
                }
            }
            $holdPath = Join-Path $stateBase "rollback_hold.json"
            $wroteHold = $false
            if (-not [string]::IsNullOrWhiteSpace($currentInstalledVer) -and $currentInstalledVer -ne "unknown") {
                $holdTmp = "$holdPath.tmp"
                $holdObj = [ordered]@{
                    rolledBackFrom = $currentInstalledVer
                    target         = $canonicalAddOnsDir
                    createdAt      = [DateTimeOffset]::UtcNow.ToString("o")
                }
                ($holdObj | ConvertTo-Json -Depth 2) | Set-Content -LiteralPath $holdTmp -Encoding UTF8
                if (Test-Path -LiteralPath $holdPath -PathType Leaf) {
                    [System.IO.File]::Replace($holdTmp, $holdPath, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($holdTmp, $holdPath)
                }
                $wroteHold = $true
            }
            try {
                Invoke-AtomicAddonSwap -TargetAddOnsDir $canonicalAddOnsDir -StagingDir $rbStage -AddonNames $expectedBackupFolders -RunId $runId
            } catch {
                if ($wroteHold -and (Test-Path -LiteralPath $holdPath -PathType Leaf)) {
                    Remove-Item -LiteralPath $holdPath -Force -ErrorAction SilentlyContinue
                }
                throw
            }
            Finish-Exit -Code 0 -Summary "롤백 완료 ($($expectedBackupFolders.Count)개 폴더 복원됨). 자동 업데이트는 새 버전 출시 또는 수동 설치 전까지 대기합니다." -IsError $false
        } finally {
            if (Test-Path -LiteralPath $rbStage) {
                Remove-Item -LiteralPath $rbStage -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    # Optional git pull when inside a cloned repository
    if ($Pull -and (Test-Path -LiteralPath (Join-Path $repoRoot ".git"))) {
        Write-Info "Git 최신 변경사항을 가져옵니다 (git pull --ff-only origin main)..."
        & git -C $repoRoot pull --ff-only origin main
        if ($LASTEXITCODE -ne 0) {
            throw "git pull 실패 (종료 코드 $LASTEXITCODE)"
        }
    }

    $srcRoot = Resolve-SourceRoot -ExplicitSource $SourceDir -ScriptDir $scriptDir
    $coreVersion = Get-TocVersion (Join-Path (Join-Path $srcRoot "ForeverSuite") "ForeverSuite.toc")
    Write-Info "소스 경로: $srcRoot (ForeverSuite v$coreVersion)"

    if (-not [string]::IsNullOrWhiteSpace($ExpectedVersion)) {
        $expectedClean = $ExpectedVersion.Trim().TrimStart('v', 'V')
        if ($coreVersion -ne $expectedClean) {
            throw "보안 차단: 패키지 TOC 버전($coreVersion)이 요청된 릴리즈 버전($expectedClean)과 일치하지 않습니다."
        }
    }

    # Re-verify current installed version & rollback hold INSIDE installer.lock (prevents TOCTOU race with concurrent rollback)
    $liveCoreTocNow = Join-Path (Join-Path $canonicalAddOnsDir "ForeverSuite") "ForeverSuite.toc"
    $liveCurrentVerNow = if (Test-Path -LiteralPath $liveCoreTocNow -PathType Leaf) { Get-TocVersion $liveCoreTocNow } else { "NONE" }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedCurrentVersion)) {
        $expectedCurClean = $ExpectedCurrentVersion.Trim().TrimStart('v', 'V')
        if ($liveCurrentVerNow -ine $expectedCurClean) {
            throw "동시 설치 또는 롤백이 감지되어 자동 업데이트를 안전하게 취소했습니다 (시작 시점=$expectedCurClean, 현재=$liveCurrentVerNow)."
        }
    }
    $holdPathLocked = Join-Path $stateBase "rollback_hold.json"
    if ($EnforceRollbackHold -and (Test-Path -LiteralPath $holdPathLocked -PathType Leaf)) {
        $holdData = $null
        try {
            $holdData = Get-Content -LiteralPath $holdPathLocked -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            throw "보안/롤백 보호: rollback_hold.json 손상으로 자동 업데이트를 중단합니다."
        }
        $heldSem = if ($null -ne $holdData -and $holdData.PSObject.Properties["rolledBackFrom"]) { Parse-SemVer ([string]$holdData.rolledBackFrom) } else { $null }
        $coreSem = Parse-SemVer $coreVersion
        if ($null -eq $heldSem -or $null -eq $coreSem -or $coreSem -le $heldSem) {
            throw "롤백 보호 활성(v$heldSem)으로 인해 v$coreVersion 자동 업데이트를 차단했습니다."
        }
    }

    foreach ($addon in $ExpectedAddOns) {
        $dirPath = Join-Path $srcRoot $addon
        $tocPath = Join-Path $dirPath "$addon.toc"
        if (-not (Test-Path -LiteralPath $tocPath -PathType Leaf)) {
            throw "필수 애드온 또는 TOC 누락: $tocPath"
        }
        $ver = Get-TocVersion $tocPath
        if ($ver -ne $coreVersion) {
            throw "버전 불일치 감지: $addon.toc ($ver != $coreVersion)"
        }
    }
    Write-Ok "15개 애드온 폴더 및 TOC 무결성 검증 완료 (v$coreVersion)"

    # 1. Pre-deploy WTF backup (Fail-Closed: writes to .tmp then atomically renames; fails install unless -NoWtfBackup)
    if ((-not $NoWtfBackup) -and (-not [string]::IsNullOrWhiteSpace($WtfDir)) -and (Test-Path -LiteralPath $WtfDir -PathType Container)) {
        $wtfZip = Join-Path $wtfBackupBase "WTF_backup_${runId}.zip"
        $wtfTmp = "$wtfZip.tmp"
        Write-Info "WTF 설정 사전 백업 생성 중..."
        try {
            if (Test-Path -LiteralPath $wtfTmp) { Remove-Item -LiteralPath $wtfTmp -Force }
            if (Test-Path -LiteralPath $wtfZip) { Remove-Item -LiteralPath $wtfZip -Force }
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::CreateFromDirectory($WtfDir, $wtfTmp, [System.IO.Compression.CompressionLevel]::Fastest, $false)
            [System.IO.File]::Move($wtfTmp, $wtfZip)
            Write-Ok "WTF 백업 완료: $wtfZip"
            Rotate-Backups -DirPath $wtfBackupBase -FilterPattern "WTF_backup_*.zip" -Keep $KeepBackups
        } catch {
            if (Test-Path -LiteralPath $wtfTmp) {
                Remove-Item -LiteralPath $wtfTmp -Force -ErrorAction SilentlyContinue
            }
            throw "WTF 백업 실패로 설치를 중단합니다 (WoW 종료 후 재시도하거나 -NoWtfBackup으로 명시적 생략 가능): $_"
        }
    }

    # 2. Committed atomic backup of existing ForeverSuite* folders (written to .tmp -> backup.complete manifest -> renamed)
    $tmpBackupDir = Join-Path $backupBase ".tmp_backup_${runId}"
    $prevBackupDir = Join-Path $backupBase "prev_backup_${runId}"
    $backedUpNames = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($existing in Get-ChildItem -LiteralPath $canonicalAddOnsDir -Directory -Force -ErrorAction SilentlyContinue) {
            if ($ExpectedAddOns -contains $existing.Name) {
                if ($backedUpNames.Count -eq 0) {
                    $null = New-Item -ItemType Directory -Path $tmpBackupDir -Force
                }
                Copy-FolderSafe -Src $existing.FullName -Dst (Join-Path $tmpBackupDir $existing.Name) -BackupMode
                $backedUpNames.Add($existing.Name)
            }
        }
        if ($backedUpNames.Count -gt 0) {
            $folderManifest = ($backedUpNames -join ",")
            Set-Content -LiteralPath (Join-Path $tmpBackupDir "backup.complete") -Value "version=$coreVersion`ncount=$($backedUpNames.Count)`nrun=$runId`ntarget=$canonicalAddOnsDir`nfolders=$folderManifest" -Encoding UTF8
            [System.IO.Directory]::Move($tmpBackupDir, $prevBackupDir)
            Write-Ok "기존 ForeverSuite $($backedUpNames.Count)개 폴더 백업 완료: $prevBackupDir"
            Rotate-Backups -DirPath $backupBase -FilterPattern "prev_backup_*" -Keep $KeepBackups
        }
    } finally {
        if (Test-Path -LiteralPath $tmpBackupDir) {
            Remove-Item -LiteralPath $tmpBackupDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 3. Same-directory atomic staging -> verified transactional swap
    $stagingDir = Join-Path $AddOnsDir ".foreversuite_staging_${runId}"
    $null = New-Item -ItemType Directory -Path $stagingDir -Force
    try {
        Write-Info "15개 애드온 폴더 동일 디렉토리 스테이징 복사 중..."
        foreach ($addon in $ExpectedAddOns) {
            Copy-FolderSafe -Src (Join-Path $srcRoot $addon) -Dst (Join-Path $stagingDir $addon)
            $stagedToc = Join-Path (Join-Path $stagingDir $addon) "$addon.toc"
            if (-not (Test-Path -LiteralPath $stagedToc -PathType Leaf)) {
                throw "스테이징 검증 실패: $stagedToc 누락"
            }
        }

        Write-Info "AddOns 폴더에 원자적 스왑 중..."
        Invoke-AtomicAddonSwap -TargetAddOnsDir $AddOnsDir -StagingDir $stagingDir -AddonNames $ExpectedAddOns -RunId $runId
    } finally {
        if (Test-Path -LiteralPath $stagingDir) {
            Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # 4. Post-install verification (TOC existence + version match)
    $verified = 0
    foreach ($addon in $ExpectedAddOns) {
        $installedToc = Join-Path (Join-Path $AddOnsDir $addon) "$addon.toc"
        if (-not (Test-Path -LiteralPath $installedToc -PathType Leaf)) {
            throw "설치 후 검증 실패: $installedToc 누락"
        }
        $installedVer = Get-TocVersion $installedToc
        if ($installedVer -ne $coreVersion) {
            throw "설치 후 버전 검증 실패: $addon.toc ($installedVer != $coreVersion)"
        }
        $verified++
    }

    Write-Ok "설치 검증 완료: $verified / $($ExpectedAddOns.Count) 폴더 (ForeverSuite v$coreVersion)"

    # 5. Persist config & self-install permanent updater + register silent scheduled task
    try {
        $updaterDir = Join-Path $stateBase "updater"
        $null = New-Item -ItemType Directory -Path $updaterDir -Force
        $cfgObj = [ordered]@{
            addOnsDir = $AddOnsDir
            wtfDir    = $WtfDir
            repo      = "ssacho3-blip/WoW-ForeverSuite"
            version   = $coreVersion
            updatedAt = [DateTimeOffset]::UtcNow.ToString("o")
        }
        $cfgPath = Join-Path $stateBase "config.json"
        $cfgTmp = "$cfgPath.tmp"
        ($cfgObj | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $cfgTmp -Encoding UTF8
        if (Test-Path -LiteralPath $cfgPath -PathType Leaf) {
            [System.IO.File]::Replace($cfgTmp, $cfgPath, [NullString]::Value)
        } else {
            [System.IO.File]::Move($cfgTmp, $cfgPath)
        }

        $selfPs = Join-Path $scriptDir "install_windows.ps1"
        $autoPs = Join-Path $scriptDir "auto_update_windows.ps1"
        $dstSelf = Join-Path $updaterDir "install_windows.ps1"
        $dstAuto = Join-Path $updaterDir "auto_update_windows.ps1"
        foreach ($pair in @(@($selfPs, $dstSelf), @($autoPs, $dstAuto))) {
            $sFile = $pair[0]
            $dFile = $pair[1]
            if ((Test-Path -LiteralPath $sFile -PathType Leaf) -and ((Resolve-Path -LiteralPath $sFile).Path -ine $dFile)) {
                $tmpDst = "$dFile.tmp"
                Copy-Item -LiteralPath $sFile -Destination $tmpDst -Force
                if (Test-Path -LiteralPath $dFile -PathType Leaf) {
                    [System.IO.File]::Replace($tmpDst, $dFile, [NullString]::Value)
                } else {
                    [System.IO.File]::Move($tmpDst, $dFile)
                }
            }
        }
        if ((-not $NoAutoUpdate) -and (-not $SkipTaskRegister) -and (Test-Path -LiteralPath $dstAuto -PathType Leaf)) {
            & $SystemPowerShell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $dstAuto -RegisterTask -IntervalMinutes $AutoUpdateIntervalMinutes
            if ($LASTEXITCODE -ne 0) {
                Write-WarnMsg "자동 업데이트 작업 등록에 실패했습니다 (수동 실행은 Update_Now_Windows.bat 사용 가능)."
            } else {
                Write-Ok "자동 업데이트 활성화 완료 (Windows 로그인 시 + 매 ${AutoUpdateIntervalMinutes}분 자동 확인 · 해제: Disable_AutoUpdate_Windows.bat)"
            }
        }
    } catch {
        Write-WarnMsg "자동 업데이트 구성 건너뜀 (애드온 설치 자체는 정상 완료): $_"
    }

    # Clear rollback_hold.json INSIDE installer.lock AFTER post-install verification (Fail-Closed!)
    if ((-not $SkipTaskRegister) -or $EnforceRollbackHold -or $ClearRollbackHold) {
        $holdPath = Join-Path $stateBase "rollback_hold.json"
        if (Test-Path -LiteralPath $holdPath -PathType Leaf) {
            Remove-Item -LiteralPath $holdPath -Force
            if (Test-Path -LiteralPath $holdPath -PathType Leaf) {
                throw "롤백 보호 파일(rollback_hold.json) 삭제에 실패했습니다: $holdPath"
            }
        }
    }

    Write-Info "WoW 클라이언트에서 '/reload' (또는 게임 재실행) 후 '/fs' 를 입력해 확인하세요."
    Finish-Exit -Code 0 -Summary "ForeverSuite v$coreVersion Windows 설치가 완료되었습니다!" -IsError $false
} catch {
    Finish-Exit -Code 1 -Summary "설치 실패: $_" -IsError $true
} finally {
    if ($null -ne $backupLockStream) {
        try { $backupLockStream.Dispose() } catch { }
    }
    if ($null -ne $lockStream) {
        try { $lockStream.Dispose() } catch { }
    }
}
