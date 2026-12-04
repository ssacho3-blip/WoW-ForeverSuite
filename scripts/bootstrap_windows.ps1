<#
.SYNOPSIS
    ForeverSuite Windows 1-Line Web Bootstrap Installer (Pure ASCII, BOM-free for irm | iex on PS 5.1 & 7+)
.DESCRIPTION
    Run directly from Windows PowerShell:
      irm https://raw.githubusercontent.com/ssacho3-blip/WoW-ForeverSuite/main/scripts/bootstrap_windows.ps1 | iex
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$repo = "ssacho3-blip/WoW-ForeverSuite"
$headers = @{ "User-Agent" = "ForeverSuite-Bootstrap/1.0"; "Accept" = "application/vnd.github+json" }

Write-Host "[ForeverSuite] Checking latest GitHub release..." -ForegroundColor Cyan
$rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -Headers $headers -TimeoutSec 20
$ver = ([string]$rel.tag_name).TrimStart('v', 'V')
if ($ver -notmatch '^\d+\.\d+\.\d+$') {
    throw "Invalid latest release version tag: $($rel.tag_name)"
}

$zipName = "ForeverSuite-Windows-v$ver.zip"
$shaName = "$zipName.sha256"
$zipAsset = @($rel.assets | Where-Object { $_.name -eq $zipName }) | Select-Object -First 1
$shaAsset = @($rel.assets | Where-Object { $_.name -eq $shaName }) | Select-Object -First 1
if ($null -eq $zipAsset -or $null -eq $shaAsset) {
    throw "Release v$ver is missing $zipName or $shaName."
}

$tag = [string]$rel.tag_name
$expectedZipUrl = "https://github.com/$repo/releases/download/$tag/$zipName"
$expectedShaUrl = "https://github.com/$repo/releases/download/$tag/$shaName"
if (([string]$zipAsset.browser_download_url -ine $expectedZipUrl) -or ([string]$shaAsset.browser_download_url -ine $expectedShaUrl)) {
    throw "Blocked non-canonical release asset download URL."
}

$tmpRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("foreversuite_bootstrap_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
$null = New-Item -ItemType Directory -Path $tmpRoot -Force
try {
    $zipPath = Join-Path $tmpRoot $zipName
    $shaPath = Join-Path $tmpRoot $shaName
    Write-Host "[ForeverSuite] Downloading ForeverSuite v$ver (~140 MB)..." -ForegroundColor Cyan
    Invoke-WebRequest -Uri ([string]$shaAsset.browser_download_url) -OutFile $shaPath -UseBasicParsing -TimeoutSec 30
    Invoke-WebRequest -Uri ([string]$zipAsset.browser_download_url) -OutFile $zipPath -UseBasicParsing -TimeoutSec 300

    $shaRaw = (Get-Content -LiteralPath $shaPath -Raw -Encoding UTF8).Trim()
    if ($shaRaw -notmatch '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
        throw "Malformed SHA-256 checksum file."
    }
    $expectedHash = $Matches[1].ToLowerInvariant()
    $shaFileName = $Matches[2].Trim()
    if ($shaFileName -cne $zipName) {
        throw "SHA-256 filename mismatch (expected=$zipName, got=$shaFileName)"
    }
    $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw "SHA-256 verification failed (expected=$expectedHash, actual=$actualHash)"
    }
    Write-Host "[OK] SHA-256 verified ($actualHash)" -ForegroundColor Green

    $maxEntries = 5000
    $maxTotalBytes = 512L * 1024L * 1024L
    $extractDir = Join-Path $tmpRoot "pkg"
    $destNoSep = [System.IO.Path]::GetFullPath($extractDir).TrimEnd('\', '/')
    $destFull = $destNoSep + [System.IO.Path]::DirectorySeparatorChar
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $arc = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        if ($arc.Entries.Count -gt $maxEntries) {
            throw "Blocked ZIP exceeding entry limit ($($arc.Entries.Count) > $maxEntries)"
        }
        $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
        [long]$totalBytes = 0
        foreach ($entry in $arc.Entries) {
            if ([string]::IsNullOrEmpty($entry.FullName)) { continue }
            $outPath = [System.IO.Path]::GetFullPath((Join-Path $extractDir $entry.FullName))
            if ((-not $outPath.StartsWith($destFull, [System.StringComparison]::OrdinalIgnoreCase)) -and ($outPath -ine $destNoSep)) {
                throw "Blocked Zip-Slip entry: $($entry.FullName)"
            }
            if ($entry.FullName.EndsWith("/") -or $entry.FullName.EndsWith("\")) {
                $null = New-Item -ItemType Directory -Path $outPath -Force
            } else {
                if (-not $seen.Add($outPath)) {
                    throw "Blocked duplicate case-colliding ZIP entry: $($entry.FullName)"
                }
                $totalBytes += [long]$entry.Length
                if ($totalBytes -gt $maxTotalBytes) {
                    throw "Blocked ZIP exceeding 512MB uncompressed limit"
                }
                $parent = Split-Path -Parent $outPath
                if (-not (Test-Path -LiteralPath $parent)) { $null = New-Item -ItemType Directory -Path $parent -Force }
                [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $outPath, $true)
            }
        }
    } finally {
        $arc.Dispose()
    }

    $psExe = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $installer = Join-Path (Join-Path (Join-Path $extractDir "ForeverSuite-Windows-v$ver") "scripts") "install_windows.ps1"
    & $psExe -NoProfile -ExecutionPolicy Bypass -File $installer
    if ($LASTEXITCODE -ne 0) {
        throw "Installer failed (exit=$LASTEXITCODE)"
    }
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
