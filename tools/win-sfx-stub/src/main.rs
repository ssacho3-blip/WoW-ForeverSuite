use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::collections::HashSet;
use std::env;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, Read, Seek, SeekFrom, Write};
use std::path::{Component, Path, PathBuf};
#[cfg(target_os = "windows")]
use std::os::windows::ffi::{OsStrExt, OsStringExt};
#[cfg(target_os = "windows")]
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
#[cfg(target_os = "windows")]
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};
use walkdir::WalkDir;
use zip::write::SimpleFileOptions;
use zip::{CompressionMethod, ZipArchive, ZipWriter};

const TRAILER_MAGIC: &[u8; 8] = b"FSESFX01";
const TRAILER_LEN: u64 = 56; // 8 (magic) + 8 (offset) + 8 (len) + 32 (sha256)
const MAX_ZIP_ENTRIES: usize = 15_000;
const MAX_UNCOMPRESSED_BYTES: u64 = 768 * 1024 * 1024;
const MAX_TOC_BYTES: u64 = 64 * 1024;
const KEEP_BACKUPS: usize = 2;

const EXPECTED_ADDONS: &[&str] = &[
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
    "ForeverSuite_Media_Assets",
];

// Explicit allowlist of historically shipped, now-retired ForeverSuite addon folders.
// Never wildcard-delete arbitrary user-created ForeverSuite_* folders!
const RETIRED_LEGACY_ADDONS: &[&str] = &["ForeverSuiteV2", "ForeverSuite_GJBridge"];

#[derive(Debug, Clone, PartialEq, Eq)]
struct Trailer {
    payload_offset: u64,
    payload_len: u64,
    payload_sha256: [u8; 32],
}

#[derive(Debug, Serialize, Deserialize)]
struct SwapJournal {
    pid: u32,
    timestamp: u64,
    #[serde(default)]
    target_addons_dir: Option<String>,
    parking_dir: String,
    staging_dir: String,
    addons: Vec<String>,
    #[serde(default)]
    bundled_addons: Vec<String>,
    #[serde(default)]
    preexisting_addons: Option<Vec<String>>,
    #[serde(default)]
    legacy_addons: Vec<String>,
    #[serde(default)]
    removed_third_party: Vec<String>,
    #[serde(default)]
    committed: bool,
}

fn is_safe_addon_folder_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('.')
        && !name.contains("..")
        && !name.contains('/')
        && !name.contains('\\')
        && !name.contains(':')
        && !is_windows_reserved_name(name)
}

fn is_blizzard_builtin_dir_name(name: &str) -> bool {
    name.to_ascii_lowercase().starts_with("blizzard_")
}

fn is_reparse_or_symlink(meta: &fs::Metadata) -> bool {
    if meta.file_type().is_symlink() {
        return true;
    }
    #[cfg(target_os = "windows")]
    {
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
        if (meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
            return true;
        }
    }
    false
}

fn is_valid_bundled_addon_name(name: &str) -> bool {
    is_safe_addon_folder_name(name)
        && !name.contains('~')
        && !name.ends_with('.')
        && !name.ends_with(' ')
        && !is_blizzard_builtin_dir_name(name)
        && !is_managed_foreversuite_dir_name(name)
}

fn assert_real_dir_or_absent(path: &Path, label: &str) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(meta) => {
            if is_reparse_or_symlink(&meta) {
                bail!("보안 차단: {label} 경로가 심볼릭 링크 또는 정션입니다: {}", path.display());
            }
            if !meta.is_dir() {
                bail!("무결성 차단: {label} 대상 경로에 폴더가 아닌 일반 파일이 존재합니다: {}", path.display());
            }
            Ok(true)
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e).with_context(|| format!("{label} 경로 상태 확인 실패: {}", path.display())),
    }
}

fn create_exclusive_work_dir(parent: &Path, prefix: &str, pid: u32, ts: u64) -> Result<PathBuf> {
    let parent_meta = fs::symlink_metadata(parent)
        .with_context(|| format!("AddOns 상위 폴더 상태 확인 실패: {}", parent.display()))?;
    if is_reparse_or_symlink(&parent_meta) || !parent_meta.is_dir() {
        bail!("보안 차단: AddOns 상위 폴더가 유효한 실제 디렉토리가 아닙니다: {}", parent.display());
    }
    for attempt in 0u32..32 {
        let name = if attempt == 0 {
            format!("{prefix}{pid}_{ts}")
        } else {
            format!("{prefix}{pid}_{ts}_{attempt}")
        };
        let cand = parent.join(name);
        match fs::create_dir(&cand) {
            Ok(()) => {
                let meta = fs::symlink_metadata(&cand)?;
                if is_reparse_or_symlink(&meta) || !meta.is_dir() {
                    bail!("보안 차단: 작업 폴더가 예상치 못한 파일 형식으로 생성되었습니다: {}", cand.display());
                }
                return Ok(cand);
            }
            Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e).with_context(|| format!("작업 폴더 생성 실패: {}", cand.display())),
        }
    }
    bail!("고유한 작업 폴더를 생성하지 못했습니다 ({prefix})")
}

fn discover_third_party_addons(addons_dir: &Path, excluded_bundled: &[String]) -> Vec<String> {
    let excluded_lower: HashSet<String> = excluded_bundled
        .iter()
        .map(|s| s.to_ascii_lowercase())
        .collect();
    let mut out = Vec::new();
    let Ok(entries) = fs::read_dir(addons_dir) else {
        return out;
    };
    for entry in entries.flatten() {
        let p = entry.path();
        let Ok(meta) = fs::symlink_metadata(&p) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_dir() {
            continue;
        }
        #[cfg(target_os = "windows")]
        {
            const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
            if (meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
                continue;
            }
        }
        let Some(name) = p.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if !is_safe_addon_folder_name(name)
            || is_blizzard_builtin_dir_name(name)
            || is_managed_foreversuite_dir_name(name)
            || excluded_lower.contains(&name.to_ascii_lowercase())
        {
            continue;
        }
        out.push(name.to_string());
    }
    out.sort();
    out
}

fn parse_clean_prompt_choice(input: &str) -> bool {
    input.trim() == "2"
}

fn prompt_clean_third_party_addons(third_party: &[String]) -> bool {
    println!();
    println!("------------------------------------------------------------");
    println!(
        "[안내] 기존 타사 애드온 {}개가 감지되었습니다:",
        third_party.len()
    );
    let preview: Vec<&str> = third_party.iter().take(8).map(String::as_str).collect();
    if third_party.len() > 8 {
        println!(
            "       {} (외 {}개)",
            preview.join(", "),
            third_party.len() - 8
        );
    } else {
        println!("       {}", preview.join(", "));
    }
    println!("       기존 타사 애드온을 어떻게 처리할까요?");
    println!("  [1] 기존 타사 애드온 유지하고 설치/업데이트 (기본값 · 권장)");
    println!("  [2] 기존 타사 애드온 백업 후 삭제하고 클린 설치");
    println!("------------------------------------------------------------");
    print!("선택 (1 또는 2, Enter=1 유지): ");
    let _ = io::stdout().flush();
    let mut line = String::new();
    let _ = io::stdin().lock().read_line(&mut line);
    parse_clean_prompt_choice(&line)
}

fn is_managed_foreversuite_dir_name(name: &str) -> bool {
    if name.is_empty() || name.contains("..") || name.contains('/') || name.contains('\\') {
        return false;
    }
    let low = name.to_ascii_lowercase();
    low == "foreversuite" || low.starts_with("foreversuite_") || is_retired_legacy_addon_name(name)
}

fn is_retired_legacy_addon_name(name: &str) -> bool {
    RETIRED_LEGACY_ADDONS
        .iter()
        .any(|legacy| legacy.eq_ignore_ascii_case(name))
}

fn cmp_numeric_ident(a: &str, b: &str) -> std::cmp::Ordering {
    a.len().cmp(&b.len()).then_with(|| a.cmp(b))
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum PreIdent {
    Num(String),
    Alpha(String),
}

impl Ord for PreIdent {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        match (self, other) {
            (PreIdent::Num(a), PreIdent::Num(b)) => cmp_numeric_ident(a, b),
            (PreIdent::Num(_), PreIdent::Alpha(_)) => std::cmp::Ordering::Less,
            (PreIdent::Alpha(_), PreIdent::Num(_)) => std::cmp::Ordering::Greater,
            (PreIdent::Alpha(a), PreIdent::Alpha(b)) => a.cmp(b),
        }
    }
}

impl PartialOrd for PreIdent {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct SemVer {
    major: String,
    minor: String,
    patch: String,
    pre: Vec<PreIdent>,
}

impl Ord for SemVer {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        cmp_numeric_ident(&self.major, &other.major)
            .then_with(|| cmp_numeric_ident(&self.minor, &other.minor))
            .then_with(|| cmp_numeric_ident(&self.patch, &other.patch))
            .then_with(|| match (self.pre.is_empty(), other.pre.is_empty()) {
                (true, true) => std::cmp::Ordering::Equal,
                (true, false) => std::cmp::Ordering::Greater, // release > prerelease
                (false, true) => std::cmp::Ordering::Less,
                (false, false) => self.pre.cmp(&other.pre),
            })
    }
}

impl PartialOrd for SemVer {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

fn is_valid_semver_ident(seg: &str) -> bool {
    !seg.is_empty()
        && seg
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
}

fn parse_semver(raw: &str) -> Option<SemVer> {
    let trimmed = raw.trim();
    // Allow at most one optional leading 'v'/'V' (reject malformed prefixes like "vv1.2.3")
    let clean = trimmed
        .strip_prefix('v')
        .or_else(|| trimmed.strip_prefix('V'))
        .unwrap_or(trimmed);
    let without_build = if let Some((left, build)) = clean.split_once('+') {
        if build.is_empty() || !build.split('.').all(is_valid_semver_ident) {
            return None;
        }
        left
    } else {
        clean
    };
    let (core, pre_list) = if let Some((left, pre)) = without_build.split_once('-') {
        if pre.is_empty() {
            return None;
        }
        let mut idents = Vec::new();
        for seg in pre.split('.') {
            if !is_valid_semver_ident(seg) {
                return None;
            }
            if seg.bytes().all(|b| b.is_ascii_digit()) {
                if seg.len() > 1 && seg.starts_with('0') {
                    return None;
                }
                idents.push(PreIdent::Num(seg.to_string()));
            } else {
                idents.push(PreIdent::Alpha(seg.to_string()));
            }
        }
        (left, idents)
    } else {
        (without_build, Vec::new())
    };
    let mut parts = core.split('.');
    let major_s = parts.next()?;
    let minor_s = parts.next()?;
    let patch_s = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    for s in [major_s, minor_s, patch_s] {
        if s.is_empty() || (s.len() > 1 && s.starts_with('0')) || !s.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
    }
    Some(SemVer {
        major: major_s.to_string(),
        minor: minor_s.to_string(),
        patch: patch_s.to_string(),
        pre: pre_list,
    })
}

fn extract_installer_filename_semver(name: &str) -> Option<SemVer> {
    if name.is_empty() || name.contains("..") || name.contains('/') || name.contains('\\') || !name.is_ascii() {
        return None;
    }
    // Match wrappers case-insensitively while slicing original-case `name` to preserve prerelease casing
    let low = name.to_ascii_lowercase();
    let (prefix_len, suffix_len) = if low.starts_with("foreversuite-setup-windows-v") {
        let suf = if low.ends_with(".exe.sha256") {
            ".exe.sha256".len()
        } else if low.ends_with(".exe") {
            ".exe".len()
        } else {
            return None;
        };
        ("foreversuite-setup-windows-v".len(), suf)
    } else if low.starts_with("foreversuite-windows-v") {
        let suf = if low.ends_with(".zip.sha256") {
            ".zip.sha256".len()
        } else if low.ends_with(".zip") {
            ".zip".len()
        } else {
            return None;
        };
        if low.contains("-bundled-local") {
            return None;
        }
        ("foreversuite-windows-v".len(), suf)
    } else {
        return None;
    };
    if name.len() <= prefix_len + suffix_len {
        return None;
    }
    let rest = &name[prefix_len..name.len() - suffix_len];
    // Accept ONLY an anchored optional browser duplicate suffix " (<digits>)" — preserve all other annotations!
    let ver_part = if let Some((ver, dup_tail)) = rest.split_once(" (") {
        let digits = dup_tail.strip_suffix(')')?;
        if digits.is_empty() || !digits.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        ver
    } else {
        rest
    };
    parse_semver(ver_part)
}

fn prompt_confirm_downgrade(installed_ver: &str, target_ver: &str) -> bool {
    println!();
    println!("------------------------------------------------------------");
    println!(
        "[경고] 현재 설치된 ForeverSuite(v{installed_ver})보다 낮은 버전(v{target_ver})으로 다운그레이드하려고 합니다."
    );
    println!("------------------------------------------------------------");
    print!("다운그레이드를 계속할까요? (y/N): ");
    let _ = io::stdout().flush();
    let mut line = String::new();
    let _ = io::stdin().lock().read_line(&mut line);
    matches!(line.trim().to_ascii_lowercase().as_str(), "y" | "yes")
}

/// Removes ONLY strictly older versioned ForeverSuite Windows installer files in the same folder
/// as the running SFX (never deletes newer versions, unversioned aliases, symlinks, or unrelated files).
fn cleanup_older_installers(current_sfx: &Path, current_version: &str) -> (usize, u64) {
    let Some(cur_ver) = parse_semver(current_version) else {
        return (0, 0);
    };
    let Some(parent) = current_sfx.parent() else {
        return (0, 0);
    };
    let current_canon = current_sfx.canonicalize().ok();
    let current_name = current_sfx
        .file_name()
        .map(|s| s.to_string_lossy().to_ascii_lowercase());

    let Ok(entries) = fs::read_dir(parent) else {
        return (0, 0);
    };
    let mut removed_count: usize = 0;
    let mut freed_bytes: u64 = 0;
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(meta) = fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.file_type().is_symlink() || !meta.is_file() {
            continue;
        }
        let Some(name) = path.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        let Some(cand_ver) = extract_installer_filename_semver(name) else {
            continue;
        };
        if cand_ver >= cur_ver {
            continue;
        }
        // Strictly skip the currently running installer itself
        if let Some(ref cur_c) = current_canon {
            if let Ok(cand_c) = path.canonicalize() {
                if &cand_c == cur_c {
                    continue;
                }
            }
        }
        if let Some(ref cur_n) = current_name {
            if name.to_ascii_lowercase() == *cur_n {
                continue;
            }
        }
        let sz = meta.len();
        if fs::remove_file(&path).is_ok() {
            removed_count += 1;
            freed_bytes = freed_bytes.saturating_add(sz);
        }
    }
    (removed_count, freed_bytes)
}

#[derive(Debug, Default)]
struct CliOpts {
    verify_only: bool,
    wow_dir: Option<PathBuf>,
    backup_dir: Option<PathBuf>,
    force: bool,
    no_pause: bool,
    clean_addons: bool,
}

fn parse_args<I: IntoIterator<Item = String>>(args: I) -> Result<CliOpts> {
    let mut opts = CliOpts::default();
    let mut it = args.into_iter().skip(1);
    while let Some(arg) = it.next() {
        match arg.as_str() {
            "--verify-only" => opts.verify_only = true,
            "--force" => opts.force = true,
            "--no-pause" => opts.no_pause = true,
            "--clean-addons" => opts.clean_addons = true,
            "--wow-dir" => {
                let p = it.next().context("--wow-dir requires a path argument")?;
                opts.wow_dir = Some(PathBuf::from(p));
            }
            "--backup-dir" => {
                let p = it.next().context("--backup-dir requires a path argument")?;
                opts.backup_dir = Some(PathBuf::from(p));
            }
            "--help" | "-h" => {
                println!("ForeverSuite Offline 1-Click Installer (Windows)");
                println!("  (더블클릭으로 기본 실행 — 압축해제·PowerShell·자동업데이트 없이 즉시 설치)");
                println!("  --wow-dir <PATH>  WoW 또는 _forever_ 설치 경로 직접 지정");
                println!("  --clean-addons    기존 타사 애드온 백업 후 모두 삭제하고 ForeverSuite만 클린 설치");
                println!("  --verify-only     내장 패키지 무결성 및 15개 애드온 검증만 수행");
                println!("  --force           WoW 실행 중 차단 우회");
                println!("  --no-pause        완료 후 Enter 대기 생략");
                std::process::exit(0);
            }
            other => bail!("알 수 없는 옵션: {other}"),
        }
    }
    Ok(opts)
}

fn read_and_verify_trailer(file: &mut File) -> Result<Trailer> {
    let file_len = file.metadata()?.len();
    if file_len < TRAILER_LEN {
        bail!("손상된 설치 파일입니다 (크기가 너무 작음: {file_len} bytes).");
    }
    file.seek(SeekFrom::End(-(TRAILER_LEN as i64)))?;
    let mut raw = [0u8; TRAILER_LEN as usize];
    file.read_exact(&mut raw)?;

    if &raw[0..8] != TRAILER_MAGIC {
        bail!("설치 파일 시그니처(FSESFX01)가 일치하지 않습니다. 파일이 손상되었거나 불완전하게 다운로드되었습니다.");
    }
    let payload_offset = u64::from_le_bytes(raw[8..16].try_into().unwrap());
    let payload_len = u64::from_le_bytes(raw[16..24].try_into().unwrap());
    let mut expected_sha = [0u8; 32];
    expected_sha.copy_from_slice(&raw[24..56]);

    let end_pos = payload_offset
        .checked_add(payload_len)
        .context("페이로드 오프셋 오버플로우")?;
    if payload_len == 0 || end_pos > file_len - TRAILER_LEN {
        bail!(
            "페이로드 범위가 잘못되었습니다 (offset={payload_offset}, len={payload_len}, file_len={file_len})."
        );
    }

    // Stream-verify SHA-256 over exact payload slice
    file.seek(SeekFrom::Start(payload_offset))?;
    let mut hasher = Sha256::new();
    let mut remaining = payload_len;
    let mut buf = [0u8; 64 * 1024];
    while remaining > 0 {
        let to_read = (remaining as usize).min(buf.len());
        let n = file.read(&mut buf[..to_read])?;
        if n == 0 {
            bail!("페이로드 검증 중 예기치 않은 EOF가 발생했습니다.");
        }
        hasher.update(&buf[..n]);
        remaining -= n as u64;
    }
    let actual_sha: [u8; 32] = hasher.finalize().into();
    if actual_sha != expected_sha {
        bail!("내장 설치 패키지 SHA-256 무결성 검증 실패! 다운로드 파일을 삭제하고 다시 받아주세요.");
    }

    Ok(Trailer {
        payload_offset,
        payload_len,
        payload_sha256: expected_sha,
    })
}

struct SliceReader<R> {
    inner: R,
    start: u64,
    len: u64,
    pos: u64,
}

impl<R: Read + Seek> SliceReader<R> {
    fn new(mut inner: R, start: u64, len: u64) -> io::Result<Self> {
        inner.seek(SeekFrom::Start(start))?;
        Ok(Self {
            inner,
            start,
            len,
            pos: 0,
        })
    }
}

impl<R: Read + Seek> Read for SliceReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if self.pos >= self.len {
            return Ok(0);
        }
        let max_bytes = ((self.len - self.pos) as usize).min(buf.len());
        let n = self.inner.read(&mut buf[..max_bytes])?;
        self.pos += n as u64;
        Ok(n)
    }
}

impl<R: Read + Seek> Seek for SliceReader<R> {
    fn seek(&mut self, style: SeekFrom) -> io::Result<u64> {
        let next: i128 = match style {
            SeekFrom::Start(v) => v as i128,
            SeekFrom::End(v) => self.len as i128 + v as i128,
            SeekFrom::Current(v) => self.pos as i128 + v as i128,
        };
        if next < 0 {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "seek before start of payload slice",
            ));
        }
        let clamped = (next as u64).min(self.len);
        self.inner.seek(SeekFrom::Start(self.start + clamped))?;
        self.pos = clamped;
        Ok(self.pos)
    }
}

fn is_windows_reserved_name(seg: &str) -> bool {
    let stem = seg.split('.').next().unwrap_or(seg).to_ascii_uppercase();
    matches!(
        stem.as_str(),
        "CON" | "PRN" | "AUX" | "NUL"
            | "COM1" | "COM2" | "COM3" | "COM4" | "COM5" | "COM6" | "COM7" | "COM8" | "COM9"
            | "LPT1" | "LPT2" | "LPT3" | "LPT4" | "LPT5" | "LPT6" | "LPT7" | "LPT8" | "LPT9"
    )
}

fn sanitize_zip_rel_path(raw_name: &str) -> Result<Option<PathBuf>> {
    if raw_name.is_empty() || raw_name.contains('\0') {
        bail!("ZIP 항목 이름이 잘못되었습니다.");
    }
    let normalized = raw_name.replace('\\', "/");
    let p = Path::new(&normalized);
    let mut clean = PathBuf::new();
    for comp in p.components() {
        match comp {
            Component::Normal(seg) => {
                let s = seg.to_string_lossy();
                if s.chars()
                    .any(|c| matches!(c, '<' | '>' | ':' | '"' | '|' | '?' | '*') || (c as u32) < 0x20)
                    || s.ends_with('.')
                    || s.ends_with(' ')
                    || is_windows_reserved_name(&s)
                {
                    bail!("보안 차단(Win32 경로): 허용되지 않는 파일/폴더명입니다: {raw_name}");
                }
                clean.push(seg);
            }
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                bail!("보안 차단(Zip-Slip): 허용되지 않는 경로 항목입니다: {raw_name}");
            }
        }
    }
    if clean.as_os_str().is_empty() {
        return Ok(None);
    }
    Ok(Some(clean))
}

fn parse_toc_version(toc_path: &Path) -> Result<String> {
    let f = File::open(toc_path)
        .with_context(|| format!("TOC 파일 읽기 실패: {}", toc_path.display()))?;
    let mut content = String::new();
    f.take(MAX_TOC_BYTES + 1)
        .read_to_string(&mut content)
        .with_context(|| format!("TOC 파일 읽기 실패: {}", toc_path.display()))?;
    if content.len() as u64 > MAX_TOC_BYTES {
        bail!("보안 차단: TOC 파일 크기가 제한({MAX_TOC_BYTES}B)을 초과합니다: {}", toc_path.display());
    }
    for line in content.trim_start_matches('\u{feff}').lines() {
        let trimmed = line.trim();
        if let Some(rest) = trimmed.strip_prefix("##") {
            let h = rest.trim();
            if let Some(val) = h.strip_prefix("Version:") {
                let ver = val.trim();
                if !ver.is_empty() {
                    return Ok(ver.to_string());
                }
            }
        }
    }
    bail!("TOC에 ## Version 헤더가 없습니다: {}", toc_path.display())
}

fn verify_embedded_zip_structure<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
) -> Result<(String, Vec<String>)> {
    if archive.len() > MAX_ZIP_ENTRIES {
        bail!("보안 차단: ZIP 항목 수 초과 ({} > {MAX_ZIP_ENTRIES})", archive.len());
    }
    let mut total_bytes: u64 = 0;
    let mut seen_lower: HashSet<String> = HashSet::new();
    let mut found_tocs: HashSet<String> = HashSet::new();
    let mut core_version: Option<String> = None;
    let mut bundled_names: std::collections::BTreeMap<String, String> =
        std::collections::BTreeMap::new();
    let mut bundled_tocs: HashSet<String> = HashSet::new();

    for i in 0..archive.len() {
        let mut entry = archive.by_index(i)?;
        let raw_name = entry.name().to_string();
        let Some(clean) = sanitize_zip_rel_path(&raw_name)? else {
            continue;
        };
        if !entry.is_dir() {
            let key = clean.to_string_lossy().to_lowercase();
            if !seen_lower.insert(key) {
                bail!("보안 차단: 대소문자 충돌 중복 ZIP 항목 감지: {raw_name}");
            }
            total_bytes = total_bytes.saturating_add(entry.size());
            if total_bytes > MAX_UNCOMPRESSED_BYTES {
                bail!(
                    "보안 차단: 압축 해제 용량이 {}MB 제한을 초과합니다.",
                    MAX_UNCOMPRESSED_BYTES / (1024 * 1024)
                );
            }
            let norm = clean.to_string_lossy().replace('\\', "/");
            let parts: Vec<&str> = norm.split('/').collect();
            if parts.len() == 4 && parts[1] == "v2" {
                let addon = parts[2];
                if EXPECTED_ADDONS.contains(&addon) && parts[3] == format!("{addon}.toc") {
                    found_tocs.insert(addon.to_string());
                    let mut text = String::new();
                    let mut limited = (&mut entry).take(MAX_TOC_BYTES + 1);
                    limited.read_to_string(&mut text)?;
                    if text.len() as u64 > MAX_TOC_BYTES {
                        bail!("보안 차단: TOC 파일 크기가 제한({MAX_TOC_BYTES}B)을 초과합니다: {raw_name}");
                    }
                    let mut toc_ver: Option<String> = None;
                    for line in text.trim_start_matches('\u{feff}').lines() {
                        if let Some(rest) = line.trim().strip_prefix("##") {
                            if let Some(val) = rest.trim().strip_prefix("Version:") {
                                toc_ver = Some(val.trim().to_string());
                                break;
                            }
                        }
                    }
                    let ver = toc_ver.with_context(|| format!("TOC 버전 누락: {addon}.toc"))?;
                    if let Some(ref existing) = core_version {
                        if existing != &ver {
                            bail!("내장 패키지 TOC 버전 불일치: {addon}.toc={ver} (기준={existing})");
                        }
                    } else {
                        core_version = Some(ver);
                    }
                }
            } else if parts.len() >= 4 && parts[1] == "bundled_addons" {
                let addon = parts[2];
                if !is_valid_bundled_addon_name(addon) {
                    bail!("보안 차단: 허용되지 않는 동봉 애드온 이름입니다: {addon}");
                }
                let low = addon.to_ascii_lowercase();
                if let Some(prev) = bundled_names.get(&low) {
                    if prev != addon {
                        bail!("보안 차단: 대소문자 충돌 동봉 애드온 폴더 감지: {prev} vs {addon}");
                    }
                } else {
                    bundled_names.insert(low.clone(), addon.to_string());
                }
                if parts.len() == 4 && parts[3].eq_ignore_ascii_case(&format!("{addon}.toc")) {
                    bundled_tocs.insert(low);
                }
            }
        }
    }

    for addon in EXPECTED_ADDONS {
        if !found_tocs.contains(*addon) {
            bail!("내장 패키지에 필수 애드온 TOC가 누락되었습니다: {addon}");
        }
    }
    let mut bundled_list: Vec<String> = Vec::with_capacity(bundled_names.len());
    for (low, addon) in bundled_names {
        if !bundled_tocs.contains(&low) {
            bail!("내장 패키지에 동봉 애드온 TOC가 누락되었습니다: {addon}");
        }
        bundled_list.push(addon);
    }
    bundled_list.sort();
    let ver = core_version.context("내장 패키지에서 ForeverSuite 버전을 확인할 수 없습니다.")?;
    Ok((ver, bundled_list))
}

fn extract_addons_to_staging<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    staging_dir: &Path,
    bundled_addons: &[String],
) -> Result<String> {
    if archive.len() > MAX_ZIP_ENTRIES {
        bail!("보안 차단: ZIP 항목 수 초과 ({} > {MAX_ZIP_ENTRIES})", archive.len());
    }
    fs::create_dir_all(staging_dir)?;
    let expected_set: HashSet<&str> = EXPECTED_ADDONS.iter().copied().collect();
    let bundled_set: HashSet<&str> = bundled_addons.iter().map(String::as_str).collect();
    let mut seen_lower: HashSet<String> = HashSet::new();
    let mut total_bytes: u64 = 0;

    for i in 0..archive.len() {
        let mut entry = archive.by_index(i)?;
        let raw_name = entry.name().to_string();
        let Some(clean) = sanitize_zip_rel_path(&raw_name)? else {
            continue;
        };
        let parts: Vec<String> = clean
            .components()
            .filter_map(|c| match c {
                Component::Normal(s) => Some(s.to_string_lossy().to_string()),
                _ => None,
            })
            .collect();

        // Expect <top_prefix>/v2/<AddonName>/... or <top_prefix>/bundled_addons/<AddonName>/...
        if parts.len() < 3 {
            continue;
        }
        let addon_name = parts[2].as_str();
        let allowed = match parts[1].as_str() {
            "v2" => expected_set.contains(addon_name),
            "bundled_addons" => bundled_set.contains(addon_name),
            _ => false,
        };
        if !allowed {
            continue;
        }

        let mut rel_target = PathBuf::new();
        for seg in &parts[2..] {
            rel_target.push(seg);
        }
        let out_path = staging_dir.join(&rel_target);

        if entry.is_dir() {
            fs::create_dir_all(&out_path)?;
        } else {
            let key = rel_target.to_string_lossy().to_lowercase();
            if !seen_lower.insert(key) {
                bail!("보안 차단: 대소문자 충돌 중복 파일 감지: {raw_name}");
            }
            let declared_size = entry.size();
            if total_bytes.saturating_add(declared_size) > MAX_UNCOMPRESSED_BYTES {
                bail!(
                    "보안 차단: 압축 해제 용량이 {}MB 제한을 초과합니다.",
                    MAX_UNCOMPRESSED_BYTES / (1024 * 1024)
                );
            }
            if let Some(parent) = out_path.parent() {
                fs::create_dir_all(parent)?;
            }
            let remaining_budget = MAX_UNCOMPRESSED_BYTES.saturating_sub(total_bytes);
            let mut out_file = File::create(&out_path)?;
            let mut limited = (&mut entry).take(remaining_budget.saturating_add(1));
            let written = io::copy(&mut limited, &mut out_file)?;
            if written > remaining_budget {
                bail!(
                    "보안 차단: 실제 압축 해제 용량이 {}MB 제한을 초과합니다: {raw_name}",
                    MAX_UNCOMPRESSED_BYTES / (1024 * 1024)
                );
            }
            if written != declared_size {
                bail!(
                    "보안 차단: ZIP 항목 크기 불일치 감지 ({raw_name}: header={declared_size}, actual={written})"
                );
            }
            total_bytes = total_bytes.saturating_add(written);
        }
    }

    // Verify all 15 addons & TOC version consistency in staging
    let core_toc = staging_dir.join("ForeverSuite").join("ForeverSuite.toc");
    let expected_ver = parse_toc_version(&core_toc)?;
    for addon in EXPECTED_ADDONS {
        let toc = staging_dir.join(addon).join(format!("{addon}.toc"));
        if !toc.is_file() {
            bail!("스테이징 검증 실패: {addon}.toc 파일이 누락되었습니다.");
        }
        let ver = parse_toc_version(&toc)?;
        if ver != expected_ver {
            bail!("스테이징 버전 불일치 ({addon}: {ver} != {expected_ver})");
        }
    }
    for addon in bundled_addons {
        let addon_dir = staging_dir.join(addon);
        let has_toc = fs::read_dir(&addon_dir)
            .ok()
            .into_iter()
            .flatten()
            .flatten()
            .any(|e| {
                e.path().is_file()
                    && e.file_name()
                        .to_string_lossy()
                        .eq_ignore_ascii_case(&format!("{addon}.toc"))
            });
        if !has_toc {
            bail!("스테이징 검증 실패: 동봉 애드온 {addon}.toc 파일이 누락되었습니다.");
        }
    }
    Ok(expected_ver)
}

fn unix_timestamp() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn copy_dir_recursive(src: &Path, dst: &Path) -> Result<()> {
    fs::create_dir_all(dst)?;
    for entry in WalkDir::new(src).follow_links(false) {
        let entry = entry?;
        if entry.path_is_symlink() {
            bail!("보안 차단: 심볼릭 링크가 감지되었습니다: {}", entry.path().display());
        }
        let rel = entry.path().strip_prefix(src)?;
        if rel.as_os_str().is_empty() {
            continue;
        }
        let target = dst.join(rel);
        if entry.file_type().is_dir() {
            fs::create_dir_all(&target)?;
        } else {
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent)?;
            }
            fs::copy(entry.path(), &target)?;
        }
    }
    Ok(())
}

fn rotate_named_entries(dir: &Path, prefix: &str, keep: usize) {
    let Ok(rd) = fs::read_dir(dir) else { return };
    let mut items: Vec<(u64, PathBuf)> = rd
        .filter_map(|e| e.ok())
        .filter(|e| e.file_name().to_string_lossy().starts_with(prefix))
        .map(|e| {
            let mtime = e
                .metadata()
                .and_then(|m| m.modified())
                .ok()
                .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
                .map(|d| d.as_secs())
                .unwrap_or(0);
            (mtime, e.path())
        })
        .collect();
    items.sort_by(|a, b| b.0.cmp(&a.0));
    for (_, path) in items.into_iter().skip(keep) {
        if path.is_dir() {
            let _ = fs::remove_dir_all(&path);
        } else {
            let _ = fs::remove_file(&path);
        }
    }
}

fn backup_wtf_to_zip(wtf_dir: &Path, backup_dir: &Path, ts: u64) -> Result<Option<PathBuf>> {
    if !wtf_dir.is_dir() {
        return Ok(None);
    }
    fs::create_dir_all(backup_dir)?;
    let pid = std::process::id();
    let tmp_zip = backup_dir.join(format!(".WTF_backup_{ts}_{pid}.zip.tmp"));
    let final_zip = backup_dir.join(format!("WTF_backup_{ts}_{pid}.zip"));

    {
        let f = File::create(&tmp_zip)?;
        let mut zw = ZipWriter::new(f);
        let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
        for entry in WalkDir::new(wtf_dir).follow_links(false) {
            let entry = entry?;
            if entry.path_is_symlink() {
                continue;
            }
            let rel = entry.path().strip_prefix(wtf_dir)?;
            if rel.as_os_str().is_empty() {
                continue;
            }
            let rel_str = rel.to_string_lossy().replace('\\', "/");
            if entry.file_type().is_dir() {
                let _ = zw.add_directory(format!("{rel_str}/"), opts);
            } else {
                zw.start_file(rel_str, opts)?;
                let mut src_f = File::open(entry.path())?;
                io::copy(&mut src_f, &mut zw)?;
            }
        }
        zw.finish()?;
    }
    if final_zip.exists() {
        let _ = fs::remove_file(&final_zip);
    }
    fs::rename(&tmp_zip, &final_zip)?;
    Ok(Some(final_zip))
}

struct InstallerLock {
    _file: File,
    #[cfg(not(target_os = "windows"))]
    path: PathBuf,
}

impl InstallerLock {
    fn acquire(backup_dir: &Path) -> Result<Self> {
        Self::acquire_file(&backup_dir.join("installer.lock"), backup_dir)
    }

    fn acquire_target(addons_dir: &Path) -> Result<Self> {
        Self::acquire_file(&addons_dir.join("._fs_install.lock"), addons_dir)
    }

    fn acquire_file(lock_path: &Path, parent_dir: &Path) -> Result<Self> {
        fs::create_dir_all(parent_dir)?;
        #[cfg(target_os = "windows")]
        {
            // share_mode(0) holds an OS kernel exclusive handle lock that auto-releases even on hard crash
            let mut file = OpenOptions::new()
                .write(true)
                .create(true)
                .share_mode(0)
                .open(lock_path)
                .map_err(|e| {
                    anyhow::anyhow!(
                        "이미 ForeverSuite 설치 프로그램이 실행 중이거나 잠금 파일을 열 수 없습니다 ({e}). 기존 설치 창이 끝날 때까지 기다려 주세요."
                    )
                })?;
            let _ = write!(file, "pid={}\n", std::process::id());
            Ok(Self { _file: file })
        }
        #[cfg(not(target_os = "windows"))]
        {
            let mut file = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(lock_path)
                .map_err(|e| {
                    anyhow::anyhow!(
                        "이미 ForeverSuite 설치 프로그램이 실행 중입니다 ({e})."
                    )
                })?;
            let _ = write!(file, "pid={}\n", std::process::id());
            Ok(Self {
                _file: file,
                path: lock_path.to_path_buf(),
            })
        }
    }
}

#[cfg(not(target_os = "windows"))]
impl Drop for InstallerLock {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

fn probe_dir_writable(dir: &Path, ts: u64) -> Result<()> {
    fs::create_dir_all(dir).map_err(|e| {
        if e.kind() == io::ErrorKind::PermissionDenied {
            anyhow::anyhow!(
                "설치 폴더 쓰기 권한이 없습니다 ({}). 설치 파일을 우클릭 → '관리자 권한으로 실행'해 주세요.",
                dir.display()
            )
        } else {
            anyhow::anyhow!("설치 폴더를 생성할 수 없습니다 ({}): {e}", dir.display())
        }
    })?;
    let probe = dir.join(format!("._fs_write_probe_{}_{ts}.tmp", std::process::id()));
    let write_res = File::create(&probe);
    match write_res {
        Ok(mut f) => {
            let _ = f.write_all(b"ok");
            drop(f);
            let _ = fs::remove_file(&probe);
            Ok(())
        }
        Err(e) if e.kind() == io::ErrorKind::PermissionDenied => {
            bail!(
                "설치 폴더 쓰기 권한이 없습니다 ({}). 설치 파일을 우클릭 → '관리자 권한으로 실행'해 주세요.",
                dir.display()
            );
        }
        Err(e) => bail!("설치 폴더 쓰기 점검 실패 ({}): {e}", dir.display()),
    }
}

fn write_file_atomic(target: &Path, bytes: &[u8]) -> Result<()> {
    let parent = target.parent().context("파일 상위 폴더를 확인할 수 없습니다.")?;
    let name = target
        .file_name()
        .and_then(|s| s.to_str())
        .context("잘못된 대상 파일 이름")?;
    let tmp = parent.join(format!(".{name}.{}.tmp", std::process::id()));
    {
        let mut f = File::create(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
    }
    // Atomic same-directory replace (never remove target before rename!)
    fs::rename(&tmp, target)?;
    Ok(())
}

fn is_safe_direct_child_with_prefix(parent: &Path, child: &Path, prefix: &str) -> bool {
    let Some(name) = child.file_name().and_then(|s| s.to_str()) else {
        return false;
    };
    if !name.starts_with(prefix) || name.contains("..") {
        return false;
    }
    // Reject symlinks and Windows NTFS Junctions (FILE_ATTRIBUTE_REPARSE_POINT = 0x0400)
    if let Ok(meta) = fs::symlink_metadata(child) {
        if meta.file_type().is_symlink() {
            return false;
        }
        #[cfg(target_os = "windows")]
        {
            const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x0400;
            if (meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
                return false;
            }
        }
    }
    match (parent.canonicalize(), child.canonicalize()) {
        (Ok(p_can), Ok(c_can)) => c_can.parent() == Some(p_can.as_path()),
        _ => match (
            parent.canonicalize(),
            child.parent().and_then(|p| p.canonicalize().ok()),
        ) {
            (Ok(p_can), Some(cp_can)) => p_can == cp_can,
            _ => child.parent() == Some(parent),
        },
    }
}

fn format_backup_target_path(addons_dir: &Path) -> String {
    let resolved = addons_dir
        .canonicalize()
        .unwrap_or_else(|_| addons_dir.to_path_buf());
    let s = resolved.to_string_lossy();
    let stripped = if let Some(rest) = s.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = s.strip_prefix(r"\\?\") {
        rest.to_string()
    } else {
        s.to_string()
    };
    stripped.trim_end_matches(['\\', '/']).to_string()
}

fn journal_path_for_target(backup_dir: &Path, addons_dir: &Path) -> PathBuf {
    let key = format_backup_target_path(addons_dir).to_ascii_lowercase();
    let digest = Sha256::digest(key.as_bytes());
    let mut hex = String::with_capacity(16);
    for b in &digest[..8] {
        use std::fmt::Write as _;
        let _ = write!(&mut hex, "{b:02x}");
    }
    backup_dir.join(format!("swap_journal_{hex}.json"))
}

fn is_generated_staging_dir_name(name: &str) -> bool {
    let Some(rest) = name.strip_prefix("._fs_staging_") else {
        return false;
    };
    let parts: Vec<&str> = rest.split('_').collect();
    if !(parts.len() == 2 || parts.len() == 3) {
        return false;
    }
    parts
        .iter()
        .all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()))
}

const ACTIVE_JOURNAL_MARKER: &str = "._fs_active_journal.txt";

fn reserve_active_journal_marker(addons_dir: &Path, journal_path: &Path) -> Result<PathBuf> {
    let marker = addons_dir.join(ACTIVE_JOURNAL_MARKER);
    let journal_str = journal_path
        .canonicalize()
        .unwrap_or_else(|_| journal_path.to_path_buf())
        .to_string_lossy()
        .to_string();
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&marker)
        .with_context(|| {
            format!(
                "보안/복구 차단: 대상 AddOns에 다른 백업 경로의 미완료 복구 마커({})가 이미 존재합니다. 기존 설치 복구를 먼저 완료해 주세요.",
                marker.display()
            )
        })?;
    f.write_all(journal_str.as_bytes())?;
    f.sync_all()?;
    Ok(marker)
}

fn release_active_journal_marker_if_owned(addons_dir: &Path, journal_path: &Path) {
    let marker = addons_dir.join(ACTIVE_JOURNAL_MARKER);
    let Ok(raw) = fs::read_to_string(&marker) else {
        return;
    };
    let expected = journal_path
        .canonicalize()
        .unwrap_or_else(|_| journal_path.to_path_buf())
        .to_string_lossy()
        .to_string();
    let raw_trimmed = raw.trim();
    if raw_trimmed == expected || raw_trimmed == journal_path.to_string_lossy() {
        let _ = fs::remove_file(&marker);
    }
}

fn cleanup_orphaned_staging_dirs(addons_dir: &Path, backup_dir: &Path) {
    // Fail-safe: if a target-local active journal marker exists (possibly created with a different --backup-dir),
    // skip orphan staging cleanup entirely so we never delete another backup-dir's recovery staging!
    if !matches!(
        fs::symlink_metadata(addons_dir.join(ACTIVE_JOURNAL_MARKER)),
        Err(e) if e.kind() == io::ErrorKind::NotFound
    ) {
        return;
    }
    // Fail-safe: validate ALL journal references and ALL staging candidates BEFORE deleting anything;
    // abort completely on any enumeration, metadata, parse, or canonicalization error.
    let Ok(backup_entries) = fs::read_dir(backup_dir) else {
        return;
    };
    let mut referenced: HashSet<PathBuf> = HashSet::new();
    for entry_res in backup_entries {
        let Ok(entry) = entry_res else {
            return;
        };
        let p = entry.path();
        let fname = entry.file_name().to_string_lossy().to_string();
        if !(fname.starts_with("swap_journal") && fname.ends_with(".json")) {
            continue;
        }
        let Ok(raw) = fs::read_to_string(&p) else {
            return;
        };
        let Ok(j) = serde_json::from_str::<SwapJournal>(&raw) else {
            return;
        };
        let sp = PathBuf::from(&j.staging_dir);
        match fs::symlink_metadata(&sp) {
            Ok(_) => {
                let Ok(canon) = sp.canonicalize() else {
                    return;
                };
                referenced.insert(canon);
            }
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            Err(_) => return,
        }
    }
    let Ok(entries) = fs::read_dir(addons_dir) else {
        return;
    };
    let mut to_remove: Vec<PathBuf> = Vec::new();
    for entry_res in entries {
        let Ok(entry) = entry_res else {
            return;
        };
        let p = entry.path();
        let Ok(meta) = fs::symlink_metadata(&p) else {
            return;
        };
        if is_reparse_or_symlink(&meta) || !meta.is_dir() {
            continue;
        }
        let Some(name) = p.file_name().and_then(|s| s.to_str()) else {
            continue;
        };
        if !is_generated_staging_dir_name(name) {
            continue;
        }
        let Ok(canon) = p.canonicalize() else {
            return;
        };
        if !referenced.contains(&canon) {
            to_remove.push(p);
        }
    }
    for p in to_remove {
        if fs::remove_dir_all(&p).is_err() {
            return;
        }
    }
}

fn resolved_existing_parent_canon(candidate_child: &str) -> Option<PathBuf> {
    let p = PathBuf::from(candidate_child);
    let parent = p.parent()?;
    if !parent.is_dir() {
        return None;
    }
    parent.canonicalize().ok()
}

fn recover_all_matching_journals(addons_dir: &Path, backup_dir: &Path) -> Result<()> {
    let scoped = journal_path_for_target(backup_dir, addons_dir);
    recover_incomplete_journal(addons_dir, &scoped)?;

    // Backward compatibility: skip legacy single-path swap_journal.json ONLY when parking_dir.parent(),
    // staging_dir.parent(), and any declared target_addons_dir all canonicalize to the EXACT SAME existing foreign dir.
    let legacy = backup_dir.join("swap_journal.json");
    match fs::symlink_metadata(&legacy) {
        Ok(meta) => {
            if is_reparse_or_symlink(&meta) || !meta.is_file() {
                bail!(
                    "보안/무결성 차단: swap_journal.json이 일반 파일이 아닙니다: {}",
                    legacy.display()
                );
            }
            let raw = fs::read_to_string(&legacy)?;
            let raw_json: serde_json::Value = serde_json::from_str(&raw).with_context(|| {
                format!(
                    "보안/무결성 차단: 손상되었거나 변조된 swap_journal.json 감지 ({}).",
                    legacy.display()
                )
            })?;
            let has_explicit_target_key = raw_json
                .as_object()
                .map(|m| m.contains_key("target_addons_dir"))
                .unwrap_or(false);
            let parsed: SwapJournal = serde_json::from_value(raw_json).with_context(|| {
                format!(
                    "보안/무결성 차단: 손상되었거나 변조된 swap_journal.json 감지 ({}).",
                    legacy.display()
                )
            })?;
            let addons_canon = addons_dir.canonicalize().with_context(|| {
                format!("AddOns 대상 경로 정규화 실패: {}", addons_dir.display())
            })?;
            let p_parent = resolved_existing_parent_canon(&parsed.parking_dir);
            let s_parent = resolved_existing_parent_canon(&parsed.staging_dir);
            let same_foreign_parent = match (p_parent, s_parent) {
                (Some(pp), Some(sp)) if pp == sp && pp != addons_canon => Some(pp),
                _ => None,
            };
            let definitely_other = match (same_foreign_parent, parsed.target_addons_dir.as_deref()) {
                (Some(foreign), Some(t)) => {
                    let t_trimmed = t.trim();
                    if t_trimmed.is_empty() {
                        false
                    } else {
                        let tp = Path::new(t_trimmed);
                        tp.is_dir()
                            && tp
                                .canonicalize()
                                .ok()
                                .map(|c| c == foreign)
                                .unwrap_or(false)
                    }
                }
                (Some(_), None) => !has_explicit_target_key,
                _ => false,
            };
            if !definitely_other {
                recover_incomplete_journal(addons_dir, &legacy)?;
            }
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => {}
        Err(e) => return Err(e).context("레거시 복구 저널 상태 확인 실패"),
    }
    Ok(())
}

fn validate_journal_before_recovery(addons_dir: &Path, journal: &SwapJournal) -> Result<()> {
    let expected_set: HashSet<&str> = EXPECTED_ADDONS.iter().copied().collect();
    let mut seen_all_lower: HashSet<String> = HashSet::new();

    for addon in &journal.addons {
        if !expected_set.contains(addon.as_str()) {
            bail!("보안 차단: swap_journal.json에 허용되지 않은 애드온 이름이 포함됨: {addon}");
        }
        if !seen_all_lower.insert(addon.to_ascii_lowercase()) {
            bail!("보안 차단: swap_journal.json에 중복 애드온 항목이 포함됨: {addon}");
        }
    }
    for bundled in &journal.bundled_addons {
        if !is_valid_bundled_addon_name(bundled) {
            bail!("보안 차단: swap_journal.json에 허용되지 않은 동봉 애드온 이름이 포함됨: {bundled}");
        }
        if !seen_all_lower.insert(bundled.to_ascii_lowercase()) {
            bail!("보안 차단: swap_journal.json에 중복/충돌 동봉 애드온 항목이 포함됨: {bundled}");
        }
    }
    for legacy in &journal.legacy_addons {
        if !is_managed_foreversuite_dir_name(legacy) || !is_safe_addon_folder_name(legacy) {
            bail!("보안 차단: swap_journal.json에 허용되지 않은 구버전 폴더명이 포함됨: {legacy}");
        }
        if !seen_all_lower.insert(legacy.to_ascii_lowercase()) {
            bail!("보안 차단: swap_journal.json에 중복/충돌 구버전 항목이 포함됨: {legacy}");
        }
    }
    for tp in &journal.removed_third_party {
        if !is_safe_addon_folder_name(tp)
            || is_blizzard_builtin_dir_name(tp)
            || is_managed_foreversuite_dir_name(tp)
        {
            bail!("보안 차단: swap_journal.json에 허용되지 않은 타사 애드온 이름이 포함됨: {tp}");
        }
        if !seen_all_lower.insert(tp.to_ascii_lowercase()) {
            bail!("보안 차단: swap_journal.json에 중복/충돌 타사 애드온 항목이 포함됨: {tp}");
        }
    }

    let managed_lower: HashSet<String> = journal
        .addons
        .iter()
        .chain(journal.bundled_addons.iter())
        .map(|s| s.to_ascii_lowercase())
        .collect();
    if let Some(ref pre) = journal.preexisting_addons {
        let mut seen_pre: HashSet<String> = HashSet::new();
        for name in pre {
            let low = name.to_ascii_lowercase();
            if !managed_lower.contains(&low) {
                bail!("보안 차단: swap_journal.json의 preexisting_addons에 미등록 항목이 포함됨: {name}");
            }
            if !seen_pre.insert(low) {
                bail!("보안 차단: swap_journal.json의 preexisting_addons에 중복 항목이 포함됨: {name}");
            }
        }
    }

    let parking = PathBuf::from(&journal.parking_dir);
    if !is_safe_direct_child_with_prefix(addons_dir, &parking, "._fs_parking_") {
        bail!("보안 차단: swap_journal.json의 parking_dir 경로가 AddOns 내부가 아닙니다.");
    }
    let staging = PathBuf::from(&journal.staging_dir);
    if !is_safe_direct_child_with_prefix(addons_dir, &staging, "._fs_staging_") {
        bail!("보안 차단: swap_journal.json의 staging_dir 경로가 AddOns 내부가 아닙니다.");
    }
    Ok(())
}

fn recover_incomplete_journal(addons_dir: &Path, journal_path: &Path) -> Result<()> {
    match fs::symlink_metadata(journal_path) {
        Ok(meta) => {
            if is_reparse_or_symlink(&meta) || !meta.is_file() {
                bail!(
                    "보안/무결성 차단: swap_journal.json이 일반 파일이 아닙니다: {}",
                    journal_path.display()
                );
            }
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(()),
        Err(e) => {
            return Err(e).with_context(|| {
                format!("복구 저널 상태 확인 실패 (안전 차단): {}", journal_path.display())
            });
        }
    }
    let raw = fs::read_to_string(journal_path)?;
    // Fail-Closed: never silently discard a corrupt/tampered swap_journal.json
    let journal: SwapJournal = serde_json::from_str(&raw).with_context(|| {
        format!(
            "보안/무결성 차단: 손상되었거나 변조된 swap_journal.json 감지 ({}). 이전 설치 상태를 확인한 뒤 수동 점검해 주세요.",
            journal_path.display()
        )
    })?;
    validate_journal_before_recovery(addons_dir, &journal)?;

    let parking = PathBuf::from(&journal.parking_dir);
    let staging = PathBuf::from(&journal.staging_dir);
    let parking_active = assert_real_dir_or_absent(&parking, "parking_dir")?;
    let staging_active = assert_real_dir_or_absent(&staging, "staging_dir")?;

    // Validate EVERY entry inside parking_dir belongs to the journal BEFORE either committed cleanup or rollback!
    if parking_active {
        let registered_lower: HashSet<String> = journal
            .addons
            .iter()
            .chain(journal.bundled_addons.iter())
            .chain(journal.legacy_addons.iter())
            .chain(journal.removed_third_party.iter())
            .map(|s| s.to_ascii_lowercase())
            .collect();
        for entry_res in fs::read_dir(&parking)
            .with_context(|| format!("파킹 폴더 목록 확인 실패: {}", parking.display()))?
        {
            let entry = entry_res?;
            let fname = entry.file_name().to_string_lossy().to_string();
            if !registered_lower.contains(&fname.to_ascii_lowercase()) {
                bail!(
                    "보안/무결성 차단: 파킹 폴더에 저널 미등록 항목이 존재하여 정리를 중단합니다 ({fname})"
                );
            }
        }
    }

    // If swap already committed before crash during cleanup, finish cleanup ONLY (never rollback!)
    if journal.committed {
        if parking_active {
            fs::remove_dir_all(&parking)
                .with_context(|| format!("커밋 완료 후 임시 파킹 폴더 정리 실패: {}", parking.display()))?;
        }
        if staging_active {
            fs::remove_dir_all(&staging)
                .with_context(|| format!("커밋 완료 후 임시 스테이징 폴더 정리 실패: {}", staging.display()))?;
        }
        fs::remove_file(journal_path)?;
        release_active_journal_marker_if_owned(addons_dir, journal_path);
        return Ok(());
    }

    let preexisting_set: Option<HashSet<String>> = journal.preexisting_addons.as_ref().map(|list| {
        list.iter().map(|s| s.to_ascii_lowercase()).collect()
    });

    if parking_active {
        // Pre-validate parked & live entries before any mutation
        for name in journal
            .addons
            .iter()
            .chain(journal.bundled_addons.iter())
            .chain(journal.legacy_addons.iter())
            .chain(journal.removed_third_party.iter())
        {
            let _ = assert_real_dir_or_absent(&parking.join(name), name)?;
            let _ = assert_real_dir_or_absent(&addons_dir.join(name), name)?;
        }
        let mut conflicts: Vec<String> = Vec::new();
        for name in journal.legacy_addons.iter().chain(journal.removed_third_party.iter()) {
            let parked_exists = assert_real_dir_or_absent(&parking.join(name), name)?;
            let live_exists = assert_real_dir_or_absent(&addons_dir.join(name), name)?;
            if parked_exists && live_exists {
                conflicts.push(name.clone());
            }
        }
        if !conflicts.is_empty() {
            let preserve_parent = journal_path
                .parent()
                .context("복구 충돌 사본을 보존할 백업 폴더를 확인할 수 없습니다.")?;
            let preserve_dir = preserve_parent.join(format!(
                "recovery_conflict_{}_{}",
                unix_timestamp(),
                std::process::id()
            ));
            let tmp_preserve = preserve_parent.join(format!(
                ".recovery_conflict_{}_{}.tmp",
                unix_timestamp(),
                std::process::id()
            ));
            let copy_res: Result<()> = (|| {
                for name in &conflicts {
                    copy_dir_recursive(&parking.join(name), &tmp_preserve.join(name))?;
                }
                Ok(())
            })();
            if let Err(e) = copy_res {
                let _ = fs::remove_dir_all(&tmp_preserve);
                bail!("복구 충돌 사본 보존 실패 — 원본 보호를 위해 중단합니다: {e}");
            }
            fs::rename(&tmp_preserve, &preserve_dir)?;
            for name in &conflicts {
                fs::remove_dir_all(parking.join(name)).with_context(|| {
                    format!("보존 완료 후 파킹 충돌 폴더 정리 실패 ({name})")
                })?;
            }
            println!(
                "[복구 안내] 라이브 폴더와 충돌한 파킹 원본 {}개를 백업 폴더로 안전 보존했습니다: {}",
                conflicts.len(),
                preserve_dir.display()
            );
        }

        println!("[복구] 이전 설치 중단 저널을 감지하여 안전하게 전체 롤백합니다...");
        for addon in &journal.addons {
            let live = addons_dir.join(addon);
            let parked = parking.join(addon);
            if assert_real_dir_or_absent(&parked, addon)? {
                if assert_real_dir_or_absent(&live, addon)? {
                    fs::remove_dir_all(&live).with_context(|| {
                        format!("중단 복구 중 부분 교체 폴더 제거 실패: {}", live.display())
                    })?;
                }
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 애드온 복원 실패: {addon}")
                })?;
            } else if let Some(ref pre) = preexisting_set {
                if !pre.contains(&addon.to_ascii_lowercase())
                    && staging_active
                    && !assert_real_dir_or_absent(&staging.join(addon), addon)?
                    && assert_real_dir_or_absent(&live, addon)?
                {
                    fs::remove_dir_all(&live).with_context(|| {
                        format!("중단 복구 중 신규 부분 승격 폴더 제거 실패: {}", live.display())
                    })?;
                }
            }
        }
        for bundled in &journal.bundled_addons {
            let live = addons_dir.join(bundled);
            let parked = parking.join(bundled);
            if assert_real_dir_or_absent(&parked, bundled)? {
                if assert_real_dir_or_absent(&live, bundled)? {
                    fs::remove_dir_all(&live).with_context(|| {
                        format!("중단 복구 중 부분 교체 동봉 애드온 제거 실패: {}", live.display())
                    })?;
                }
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 동봉 애드온 복원 실패: {bundled}")
                })?;
            } else if let Some(ref pre) = preexisting_set {
                if !pre.contains(&bundled.to_ascii_lowercase())
                    && staging_active
                    && !assert_real_dir_or_absent(&staging.join(bundled), bundled)?
                    && assert_real_dir_or_absent(&live, bundled)?
                {
                    fs::remove_dir_all(&live).with_context(|| {
                        format!("중단 복구 중 신규 부분 승격 동봉 애드온 제거 실패: {}", live.display())
                    })?;
                }
            }
        }
        for legacy in &journal.legacy_addons {
            let live = addons_dir.join(legacy);
            let parked = parking.join(legacy);
            if assert_real_dir_or_absent(&parked, legacy)? {
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 구버전 애드온 복원 실패: {legacy}")
                })?;
            }
        }
        for tp in &journal.removed_third_party {
            let live = addons_dir.join(tp);
            let parked = parking.join(tp);
            if assert_real_dir_or_absent(&parked, tp)? {
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 타사 애드온 복원 실패: {tp}")
                })?;
            }
        }
        fs::remove_dir(&parking)
            .with_context(|| format!("롤백 완료 후 파킹 폴더(빈 폴더) 정리 실패: {}", parking.display()))?;
    }
    if staging_active {
        fs::remove_dir_all(&staging)
            .with_context(|| format!("롤백 완료 후 스테이징 폴더 정리 실패: {}", staging.display()))?;
    }
    fs::remove_file(journal_path)?;
    release_active_journal_marker_if_owned(addons_dir, journal_path);
    Ok(())
}

fn atomic_swap_addons(
    staging_dir: &Path,
    addons_dir: &Path,
    backup_dir: &Path,
    ts: u64,
    target_version: &str,
    bundled_addons: &[String],
    third_party_to_remove: &[String],
) -> Result<Option<PathBuf>> {
    fs::create_dir_all(addons_dir)?;
    fs::create_dir_all(backup_dir)?;

    let journal_path = journal_path_for_target(backup_dir, addons_dir);
    recover_all_matching_journals(addons_dir, backup_dir)?;

    let pid = std::process::id();
    let bundled_lower: HashSet<String> = bundled_addons
        .iter()
        .map(|s| s.to_ascii_lowercase())
        .collect();
    for b in bundled_addons {
        if !is_valid_bundled_addon_name(b) {
            bail!("보안 차단: 허용되지 않는 동봉 애드온 이름입니다: {b}");
        }
    }
    // Pre-flight type validation: reject regular files, symlinks, or junctions at any managed/bundled target path
    for addon in EXPECTED_ADDONS {
        let _ = assert_real_dir_or_absent(&addons_dir.join(addon), addon)?;
    }
    for bundled in bundled_addons {
        let _ = assert_real_dir_or_absent(&addons_dir.join(bundled), bundled)?;
    }
    // Discover ONLY explicitly retired legacy ForeverSuite folders (never delete user custom ForeverSuite_*!)
    let mut legacy_addons: Vec<String> = Vec::new();
    if let Ok(entries) = fs::read_dir(addons_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            let Ok(meta) = fs::symlink_metadata(&p) else {
                continue;
            };
            if is_reparse_or_symlink(&meta) || !meta.is_dir() {
                continue;
            }
            let Some(name) = p.file_name().and_then(|s| s.to_str()) else {
                continue;
            };
            if is_retired_legacy_addon_name(name) {
                legacy_addons.push(name.to_string());
            }
        }
    }
    legacy_addons.sort();

    // 1. Atomic external backup copy BEFORE writing swap journal or touching live AddOns.
    //    Managed EXPECTED_ADDONS go into prev_backup_* with PS-compatible backup.complete manifest;
    //    bundled/legacy folders go into separate extra_backup_* so PowerShell -Rollback allowlist stays 100% valid.
    let target_canonical = format_backup_target_path(addons_dir);
    let ext_prev_tmp = backup_dir.join(format!(".prev_backup_{ts}_{pid}.tmp"));
    let ext_prev = backup_dir.join(format!("prev_backup_{ts}_{pid}"));
    let ext_extra_tmp = backup_dir.join(format!(".extra_backup_{ts}_{pid}.tmp"));
    let ext_extra = backup_dir.join(format!("extra_backup_{ts}_{pid}"));
    let mut preexisting_addons: Vec<String> = Vec::new();
    let mut backed_up_managed: Vec<String> = Vec::new();
    let mut backed_up_extra: Vec<String> = Vec::new();
    let backup_res: Result<()> = (|| {
        for addon in EXPECTED_ADDONS {
            let live = addons_dir.join(addon);
            if live.is_dir() {
                preexisting_addons.push((*addon).to_string());
                backed_up_managed.push((*addon).to_string());
                copy_dir_recursive(&live, &ext_prev_tmp.join(addon))?;
            }
        }
        for bundled in bundled_addons {
            let live = addons_dir.join(bundled);
            if live.is_dir() {
                preexisting_addons.push(bundled.clone());
                backed_up_extra.push(bundled.clone());
                copy_dir_recursive(&live, &ext_extra_tmp.join(bundled))?;
            }
        }
        for legacy in &legacy_addons {
            let live = addons_dir.join(legacy);
            if live.is_dir() {
                backed_up_extra.push(legacy.clone());
                copy_dir_recursive(&live, &ext_extra_tmp.join(legacy))?;
            }
        }
        Ok(())
    })();
    if let Err(err) = backup_res {
        let _ = fs::remove_dir_all(&ext_prev_tmp);
        let _ = fs::remove_dir_all(&ext_extra_tmp);
        return Err(err);
    }
    let has_complete_managed_backup = backed_up_managed.iter().any(|n| n == "ForeverSuite")
        && backed_up_managed
            .iter()
            .all(|n| ext_prev_tmp.join(n).join(format!("{n}.toc")).is_file());
    let mut created_prev_backup = false;
    let mut created_extra_backup = false;
    if has_complete_managed_backup {
        let manifest = format!(
            "version={target_version}\ncount={}\nrun={ts}_{pid}\ntarget={target_canonical}\nfolders={}\n",
            backed_up_managed.len(),
            backed_up_managed.join(",")
        );
        write_file_atomic(&ext_prev_tmp.join("backup.complete"), manifest.as_bytes())?;
        fs::rename(&ext_prev_tmp, &ext_prev)?;
        created_prev_backup = true;
    } else if !backed_up_managed.is_empty() {
        // Partial managed state (missing core TOC): preserve under extra_backup_ so valid prev_backup_ slots are never rotated out
        for name in &backed_up_managed {
            copy_dir_recursive(&ext_prev_tmp.join(name), &ext_extra_tmp.join(name))?;
            backed_up_extra.push(name.clone());
        }
        let _ = fs::remove_dir_all(&ext_prev_tmp);
    }
    if !backed_up_extra.is_empty() {
        fs::rename(&ext_extra_tmp, &ext_extra)?;
        created_extra_backup = true;
    }

    // 1b. Backup third-party addons BEFORE removal when clean-install option is selected
    let mut tp_backup_path: Option<PathBuf> = None;
    let mut verified_tp: Vec<String> = Vec::new();
    if !third_party_to_remove.is_empty() {
        let tp_tmp = backup_dir.join(format!(".third_party_backup_{ts}_{pid}.tmp"));
        let tp_final = backup_dir.join(format!("third_party_backup_{ts}_{pid}"));
        let tp_backup_res: Result<()> = (|| {
            for tp in third_party_to_remove {
                if !is_safe_addon_folder_name(tp)
                    || is_blizzard_builtin_dir_name(tp)
                    || is_managed_foreversuite_dir_name(tp)
                    || bundled_lower.contains(&tp.to_ascii_lowercase())
                {
                    continue;
                }
                let live = addons_dir.join(tp);
                if live.is_dir() {
                    copy_dir_recursive(&live, &tp_tmp.join(tp))?;
                    verified_tp.push(tp.clone());
                }
            }
            Ok(())
        })();
        if let Err(err) = tp_backup_res {
            let _ = fs::remove_dir_all(&tp_tmp);
            return Err(err).context("기존 타사 애드온 백업 생성 실패 — 안전을 위해 아무것도 삭제하지 않았습니다");
        }
        if !verified_tp.is_empty() {
            fs::rename(&tp_tmp, &tp_final)?;
            tp_backup_path = Some(tp_final);
        }
    }

    let parking_dir = create_exclusive_work_dir(addons_dir, "._fs_parking_", pid, ts)?;

    // 2. Persist crash-recovery journal atomically right before Phase 1 live mutation
    let mut journal = SwapJournal {
        pid,
        timestamp: ts,
        target_addons_dir: Some(target_canonical),
        parking_dir: parking_dir.to_string_lossy().to_string(),
        staging_dir: staging_dir.to_string_lossy().to_string(),
        addons: EXPECTED_ADDONS.iter().map(|s| s.to_string()).collect(),
        bundled_addons: bundled_addons.to_vec(),
        preexisting_addons: Some(preexisting_addons),
        legacy_addons: legacy_addons.clone(),
        removed_third_party: verified_tp.clone(),
        committed: false,
    };
    // Atomically reserve target-local active journal marker BEFORE publishing the swap journal
    let _active_marker = match reserve_active_journal_marker(addons_dir, &journal_path) {
        Ok(m) => m,
        Err(err) => {
            let _ = fs::remove_dir(&parking_dir);
            return Err(err);
        }
    };
    if let Err(err) = write_file_atomic(&journal_path, &serde_json::to_vec_pretty(&journal)?) {
        let journal_absent = matches!(
            fs::symlink_metadata(&journal_path),
            Err(e) if e.kind() == io::ErrorKind::NotFound
        );
        if journal_absent {
            release_active_journal_marker_if_owned(addons_dir, &journal_path);
        }
        let _ = fs::remove_dir(&parking_dir);
        return Err(err);
    }

    // Phase 1: Park existing live folders + bundled + legacy ForeverSuite_* + selected third-party addons
    let mut parked: Vec<String> = Vec::new();
    let mut promoted: Vec<String> = Vec::new();

    let swap_result: Result<()> = (|| {
        for addon in EXPECTED_ADDONS {
            let live = addons_dir.join(addon);
            if live.exists() {
                fs::rename(&live, parking_dir.join(addon))
                    .with_context(|| format!("기존 애드온 이동 실패: {addon}"))?;
                parked.push((*addon).to_string());
            }
        }
        for bundled in bundled_addons {
            let live = addons_dir.join(bundled);
            if live.exists() {
                fs::rename(&live, parking_dir.join(bundled))
                    .with_context(|| format!("기존 동봉 애드온 이동 실패: {bundled}"))?;
                parked.push(bundled.clone());
            }
        }
        for legacy in &legacy_addons {
            let live = addons_dir.join(legacy);
            if live.exists() {
                fs::rename(&live, parking_dir.join(legacy))
                    .with_context(|| format!("구버전 잔여 애드온 이동 실패: {legacy}"))?;
                parked.push(legacy.clone());
            }
        }
        for tp in &verified_tp {
            let live = addons_dir.join(tp);
            if live.exists() {
                fs::rename(&live, parking_dir.join(tp))
                    .with_context(|| format!("기존 타사 애드온 이동 실패: {tp}"))?;
                parked.push(tp.clone());
            }
        }
        // Phase 2: Promote staged folders into live AddOns
        for addon in EXPECTED_ADDONS {
            let src = staging_dir.join(addon);
            let dst = addons_dir.join(addon);
            fs::rename(&src, &dst)
                .with_context(|| format!("새 애드온 배치 실패: {addon}"))?;
            promoted.push((*addon).to_string());
        }
        for bundled in bundled_addons {
            let src = staging_dir.join(bundled);
            let dst = addons_dir.join(bundled);
            fs::rename(&src, &dst)
                .with_context(|| format!("새 동봉 애드온 배치 실패: {bundled}"))?;
            promoted.push(bundled.clone());
        }
        Ok(())
    })();

    if let Err(err) = swap_result {
        eprintln!("[오류] 설치 중 문제가 발생하여 직전 상태로 자동 롤백합니다: {err}");
        let mut rollback_ok = true;
        for addon in promoted.iter().rev() {
            let live = addons_dir.join(addon);
            if let Err(e) = fs::remove_dir_all(&live) {
                eprintln!("[경고] 부분 승격 폴더 제거 실패 ({}): {e}", live.display());
                rollback_ok = false;
            }
        }
        for addon in parked.iter().rev() {
            let src = parking_dir.join(addon);
            let dst = addons_dir.join(addon);
            if let Err(e) = fs::rename(&src, &dst) {
                eprintln!("[경고] 이전 폴더 복원 실패 ({} -> {}): {e}", src.display(), dst.display());
                rollback_ok = false;
            }
        }
        if rollback_ok {
            let _ = fs::remove_dir_all(&parking_dir);
            if fs::remove_file(&journal_path).is_ok() {
                release_active_journal_marker_if_owned(addons_dir, &journal_path);
            }
        } else {
            eprintln!(
                "[복구 보존] 일부 자동 롤백이 실패하여 복구용 파킹 폴더와 저널을 보존합니다: {} / {}",
                parking_dir.display(),
                journal_path.display()
            );
        }
        return Err(err);
    }

    // Persist committed state BEFORE removing parking_dir so a crash during cleanup never rolls back
    journal.committed = true;
    write_file_atomic(&journal_path, &serde_json::to_vec_pretty(&journal)?)?;

    // Commit complete: permanently delete parked old folders & crash journal, then rotate backup retention
    if let Err(e) = fs::remove_dir_all(&parking_dir) {
        eprintln!("[경고] 이전 파킹 폴더 정리 지연 ({}): {e}", parking_dir.display());
    } else if fs::remove_file(&journal_path).is_ok() {
        release_active_journal_marker_if_owned(addons_dir, &journal_path);
    }
    if created_prev_backup {
        rotate_named_entries(backup_dir, "prev_backup_", KEEP_BACKUPS);
    }
    if created_extra_backup {
        rotate_named_entries(backup_dir, "extra_backup_", KEEP_BACKUPS);
    }
    if tp_backup_path.is_some() {
        rotate_named_entries(backup_dir, "third_party_backup_", KEEP_BACKUPS);
    }
    if !legacy_addons.is_empty() {
        println!(
            "      구버전 잔여 ForeverSuite 폴더 {}개 정리 완료: {}",
            legacy_addons.len(),
            legacy_addons.join(", ")
        );
    }
    Ok(tp_backup_path)
}

fn is_forever_leaf(p: &Path) -> bool {
    p.file_name()
        .map(|s| s.to_string_lossy().eq_ignore_ascii_case("_forever_"))
        .unwrap_or(false)
}

fn resolve_forever_root(candidate: &Path) -> Option<PathBuf> {
    if !candidate.is_dir() {
        return None;
    }
    let leaf = candidate
        .file_name()
        .map(|s| s.to_string_lossy().to_lowercase())
        .unwrap_or_default();
    if leaf == "_forever_" {
        return Some(candidate.to_path_buf());
    }
    let sub = candidate.join("_forever_");
    if sub.is_dir() {
        return Some(sub);
    }
    // Battle.net InstallPath often points to a sibling flavor (_retail_, _classic_, _classic_era_)
    if matches!(
        leaf.as_str(),
        "_retail_" | "_classic_" | "_classic_era_" | "_classic_ptr_" | "_ptr_" | "_anniversary_"
    ) {
        if let Some(sibling) = candidate.parent().map(|p| p.join("_forever_")) {
            if sibling.is_dir() {
                return Some(sibling);
            }
        }
    }
    // Strictly require parent of Interface\AddOns or Interface to be `_forever_` (never install into _retail_)
    if leaf == "addons" {
        if let Some(iface) = candidate.parent() {
            if iface
                .file_name()
                .map(|s| s.to_string_lossy().eq_ignore_ascii_case("Interface"))
                .unwrap_or(false)
            {
                if let Some(root) = iface.parent() {
                    if is_forever_leaf(root) {
                        return Some(root.to_path_buf());
                    }
                }
            }
        }
    }
    if leaf == "interface" {
        if let Some(root) = candidate.parent() {
            if is_forever_leaf(root) {
                return Some(root.to_path_buf());
            }
        }
    }
    None
}

#[cfg(target_os = "windows")]
fn is_wow_running() -> Result<bool> {
    let targets = ["wowclassic.exe", "wow.exe", "wow-64.exe", "wowb.exe", "wowclassict.exe"];
    let out = Command::new("tasklist")
        .args(["/FO", "CSV", "/NH"])
        .output()
        .context("실행 중인 프로세스 확인(tasklist)에 실패했습니다 (안전 차단 · --force로 우회 가능).")?;
    if !out.status.success() {
        bail!("tasklist 종료 코드가 비정상입니다 ({}) — WoW 실행 여부를 확인할 수 없어 설치를 중단합니다.", out.status);
    }
    let text = String::from_utf8_lossy(&out.stdout);
    for line in text.lines() {
        if let Some(first_col) = line.split(',').next() {
            let proc_name = first_col.trim().trim_matches('"');
            if targets.iter().any(|t| proc_name.eq_ignore_ascii_case(t)) {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

#[cfg(not(target_os = "windows"))]
fn is_wow_running() -> Result<bool> {
    Ok(false)
}

#[cfg(target_os = "windows")]
#[link(name = "advapi32")]
extern "system" {
    fn RegOpenKeyExW(
        hkey: isize,
        lp_sub_key: *const u16,
        ul_options: u32,
        sam_desired: u32,
        phk_result: *mut isize,
    ) -> i32;
    fn RegQueryValueExW(
        hkey: isize,
        lp_value_name: *const u16,
        lp_reserved: *mut u32,
        lp_type: *mut u32,
        lp_data: *mut u8,
        lpcb_data: *mut u32,
    ) -> i32;
    fn RegCloseKey(hkey: isize) -> i32;
}

#[cfg(target_os = "windows")]
fn query_reg_sz_utf16(root_hkey: isize, subkey: &str, value_name: &str) -> Option<PathBuf> {
    const KEY_READ: u32 = 0x20019;
    const REG_SZ: u32 = 1;
    const REG_EXPAND_SZ: u32 = 2;
    let sub_w: Vec<u16> = std::ffi::OsStr::new(subkey).encode_wide().chain(Some(0)).collect();
    let val_w: Vec<u16> = std::ffi::OsStr::new(value_name).encode_wide().chain(Some(0)).collect();
    let mut hkey: isize = 0;
    let open_rc = unsafe { RegOpenKeyExW(root_hkey, sub_w.as_ptr(), 0, KEY_READ, &mut hkey) };
    if open_rc != 0 || hkey == 0 {
        return None;
    }
    let mut reg_type: u32 = 0;
    let mut byte_len: u32 = 0;
    let rc1 = unsafe {
        RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            std::ptr::null_mut(),
            &mut reg_type,
            std::ptr::null_mut(),
            &mut byte_len,
        )
    };
    if rc1 != 0 || byte_len < 2 || byte_len > 65536 || (reg_type != REG_SZ && reg_type != REG_EXPAND_SZ) {
        unsafe { RegCloseKey(hkey); }
        return None;
    }
    let mut buf = vec![0u8; (byte_len as usize) + 2];
    let mut read_len = buf.len() as u32;
    let rc2 = unsafe {
        RegQueryValueExW(
            hkey,
            val_w.as_ptr(),
            std::ptr::null_mut(),
            &mut reg_type,
            buf.as_mut_ptr(),
            &mut read_len,
        )
    };
    unsafe { RegCloseKey(hkey); }
    if rc2 != 0 || read_len < 2 || (reg_type != REG_SZ && reg_type != REG_EXPAND_SZ) {
        return None;
    }
    let usable = (read_len as usize).min(buf.len());
    let u16s: Vec<u16> = buf[..usable]
        .chunks_exact(2)
        .map(|c| u16::from_le_bytes([c[0], c[1]]))
        .take_while(|&w| w != 0)
        .collect();
    if u16s.is_empty() {
        return None;
    }
    Some(PathBuf::from(std::ffi::OsString::from_wide(&u16s)))
}

#[cfg(target_os = "windows")]
fn find_wow_candidates_from_registry() -> Vec<PathBuf> {
    // Win32 64-bit predefined HKEYs are sign-extended 32-bit LONG values (0xFFFFFFFF80000001 / ...02)
    const HKEY_CURRENT_USER: isize = 0x8000_0001_u32 as i32 as isize;
    const HKEY_LOCAL_MACHINE: isize = 0x8000_0002_u32 as i32 as isize;
    let keys = [
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft"),
        (HKEY_LOCAL_MACHINE, r"SOFTWARE\Blizzard Entertainment\World of Warcraft"),
        (HKEY_CURRENT_USER, r"Software\Blizzard Entertainment\World of Warcraft"),
    ];
    let mut found = Vec::new();
    for (hive, subkey) in keys {
        if let Some(raw_path) = query_reg_sz_utf16(hive, subkey, "InstallPath") {
            if let Some(root) = resolve_forever_root(&raw_path) {
                found.push(root);
            }
        }
    }
    found
}

#[cfg(not(target_os = "windows"))]
fn find_wow_candidates_from_registry() -> Vec<PathBuf> {
    Vec::new()
}

fn find_wow_forever_root(explicit: Option<&Path>, interactive: bool) -> Result<PathBuf> {
    if let Some(p) = explicit {
        return resolve_forever_root(p).with_context(|| {
            format!("지정한 경로에서 WoW '_forever_' 폴더를 찾을 수 없습니다: {}", p.display())
        });
    }

    let mut candidates: Vec<PathBuf> = Vec::new();
    let mut seen_canon: HashSet<PathBuf> = HashSet::new();
    let mut push_unique = |cand: PathBuf| {
        let key = cand.canonicalize().unwrap_or_else(|_| cand.clone());
        if seen_canon.insert(key) {
            candidates.push(cand);
        }
    };

    for root in find_wow_candidates_from_registry() {
        push_unique(root);
    }

    let rel_paths = [
        r"Program Files (x86)\World of Warcraft\_forever_",
        r"Program Files\World of Warcraft\_forever_",
        r"World of Warcraft\_forever_",
        r"Games\World of Warcraft\_forever_",
        r"Blizzard\World of Warcraft\_forever_",
        r"Battle.net\World of Warcraft\_forever_",
    ];
    for drive in 'C'..='Z' {
        let base = PathBuf::from(format!(r"{drive}:\"));
        if !base.exists() {
            continue;
        }
        for rp in rel_paths {
            let cand = base.join(rp);
            if cand.is_dir() {
                push_unique(cand);
            }
        }
    }

    if candidates.len() == 1 {
        return Ok(candidates.remove(0));
    }
    if candidates.len() > 1 {
        if interactive {
            println!("[안내] 여러 개의 WoW '_forever_' 설치 경로가 발견되었습니다. 설치할 번호를 입력하세요 (기본: 1):");
            for (i, c) in candidates.iter().enumerate() {
                println!("  [{}] {}", i + 1, c.display());
            }
            print!("> ");
            let _ = io::stdout().flush();
            let mut line = String::new();
            let _ = io::stdin().lock().read_line(&mut line);
            let idx = line.trim().parse::<usize>().unwrap_or(1);
            if idx >= 1 && idx <= candidates.len() {
                return Ok(candidates.remove(idx - 1));
            }
        }
        return Ok(candidates.remove(0));
    }

    if interactive {
        println!("[안내] 기본 경로에서 'World of Warcraft\\_forever_' 폴더를 찾지 못했습니다.");
        println!("       WoW 설치 폴더(또는 _forever_ 폴더)를 탐색기에서 끌어다 놓거나 경로를 입력 후 Enter를 누르세요:");
        print!("> ");
        let _ = io::stdout().flush();
        let mut line = String::new();
        let stdin = io::stdin();
        stdin.lock().read_line(&mut line)?;
        let cleaned = line
            .trim()
            .trim_start_matches("& ")
            .trim()
            .trim_matches(|c| c == '"' || c == '\'');
        if let Some(root) = resolve_forever_root(Path::new(cleaned)) {
            return Ok(root);
        }
    }

    bail!("World of Warcraft\\_forever_ 설치 경로를 찾지 못했습니다. --wow-dir 옵션으로 경로를 지정해 주세요.")
}

fn user_backup_dir() -> PathBuf {
    if let Ok(profile) = env::var("USERPROFILE") {
        return PathBuf::from(profile).join(".foreversuite").join("backups");
    }
    if let Ok(home) = env::var("HOME") {
        return PathBuf::from(home).join(".foreversuite").join("backups");
    }
    env::temp_dir().join("foreversuite_backups")
}

fn install_from_sfx_file(sfx_path: &Path, opts: &CliOpts) -> Result<String> {
    let mut file = File::open(sfx_path)
        .with_context(|| format!("설치 파일을 열 수 없습니다: {}", sfx_path.display()))?;
    println!("[1/5] 내장 패키지 무결성(SHA-256) 검증 중...");
    let trailer = read_and_verify_trailer(&mut file)?;

    let slice = SliceReader::new(file, trailer.payload_offset, trailer.payload_len)?;
    let mut archive = ZipArchive::new(slice).context("내장 ZIP 패키지를 열 수 없습니다.")?;
    let (version, bundled_addons) = verify_embedded_zip_structure(&mut archive)?;
    if bundled_addons.is_empty() {
        println!("[OK] ForeverSuite v{version} 패키지 무결성 확인 완료 (15개 애드온 · SHA-256 일치)");
    } else {
        println!(
            "[OK] ForeverSuite v{version} 패키지 무결성 확인 완료 (15개 + 동봉 애드온 {}개 · SHA-256 일치)",
            bundled_addons.len()
        );
        println!("     동봉 애드온: {}", bundled_addons.join(", "));
    }

    if opts.verify_only {
        return Ok(version);
    }

    if !opts.force && is_wow_running()? {
        bail!(
            "WoW 클라이언트가 현재 실행 중입니다! WTF 백업 손상을 막기 위해 WoW를 완전히 종료한 뒤 이 설치 파일을 다시 실행해 주세요."
        );
    }

    println!("[2/5] WoW '_forever_' 설치 폴더 탐색 중...");
    let forever_root = find_wow_forever_root(opts.wow_dir.as_deref(), !opts.no_pause)?;
    let addons_dir = forever_root.join("Interface").join("AddOns");
    let wtf_dir = forever_root.join("WTF");
    let backup_dir = opts.backup_dir.clone().unwrap_or_else(user_backup_dir);
    println!("      감지 경로: {}", forever_root.display());

    // Acquire BOTH backup-scoped and target-scoped exclusive OS locks BEFORE touching backups or live AddOns
    let _instance_lock = InstallerLock::acquire(&backup_dir)?;

    let ts = unix_timestamp();
    // Pre-flight UAC write permission probe BEFORE locking target or rotating WTF backups
    probe_dir_writable(&addons_dir, ts)?;
    let _target_lock = InstallerLock::acquire_target(&addons_dir)?;

    // Recover any interrupted prior swap BEFORE WTF backup or third-party discovery, then clean orphaned staging dirs
    recover_all_matching_journals(&addons_dir, &backup_dir)?;
    cleanup_orphaned_staging_dirs(&addons_dir, &backup_dir);

    // Downgrade guard: prevent accidental overwrite of a newer or indeterminate installed ForeverSuite without confirmation or --force
    let live_core_toc = addons_dir.join("ForeverSuite").join("ForeverSuite.toc");
    if !opts.force {
        match fs::symlink_metadata(&live_core_toc) {
            Err(e) if e.kind() == io::ErrorKind::NotFound => {}
            meta_res => {
                let installed_ver_res = match meta_res {
                    Ok(meta) if !is_reparse_or_symlink(&meta) && meta.is_file() => {
                        parse_toc_version(&live_core_toc)
                    }
                    Ok(_) => Err(anyhow::anyhow!("기존 ForeverSuite.toc가 일반 파일이 아닙니다")),
                    Err(e) => Err(anyhow::anyhow!("기존 ForeverSuite.toc 상태 확인 실패: {e}")),
                };
                let needs_confirm = match (&installed_ver_res, parse_semver(&version)) {
                    (Ok(inst_ver), Some(pkg_sv)) => match parse_semver(inst_ver) {
                        Some(inst_sv) => inst_sv > pkg_sv,
                        None => true,
                    },
                    _ => true,
                };
                if needs_confirm {
                    let inst_label = installed_ver_res.as_deref().unwrap_or("알 수 없음/손상");
                    if opts.no_pause || !prompt_confirm_downgrade(inst_label, &version) {
                        bail!(
                            "다운그레이드/버전 불확정 차단: 현재 설치된 ForeverSuite(v{inst_label})를 v{version}으로 덮어쓰려면 명시적 확인 또는 --force가 필요합니다."
                        );
                    }
                }
            }
        }
    }

    // Ask third-party cleanup preference BEFORE extracting ~280MB staging payload so cancelling leaves 0 temporary files!
    let detected_tp = discover_third_party_addons(&addons_dir, &bundled_addons);
    let third_party_to_remove: Vec<String> = if detected_tp.is_empty() {
        Vec::new()
    } else if opts.clean_addons {
        detected_tp
    } else if !opts.no_pause && prompt_clean_third_party_addons(&detected_tp) {
        detected_tp
    } else {
        Vec::new()
    };

    println!("[3/5] WTF 설정 백업 생성 중...");
    let wtf_backup_created = if let Some(wtf_zip) = backup_wtf_to_zip(&wtf_dir, &backup_dir, ts)? {
        println!("      WTF 백업 완료: {}", wtf_zip.display());
        true
    } else {
        println!("      (WTF 폴더 없음 — 신규 설치로 진행)");
        false
    };

    let total_addons = EXPECTED_ADDONS.len() + bundled_addons.len();
    println!("[4/5] {total_addons}개 애드온 스테이징 추출 중 (완전 오프라인 · 자동업데이트 미등록)...");
    fs::create_dir_all(&addons_dir)?;
    let staging_dir = create_exclusive_work_dir(&addons_dir, "._fs_staging_", std::process::id(), ts)?;
    let extract_res = extract_addons_to_staging(&mut archive, &staging_dir, &bundled_addons);
    let staged_ver = match extract_res {
        Ok(v) => v,
        Err(e) => {
            let _ = fs::remove_dir_all(&staging_dir);
            return Err(e);
        }
    };

    if third_party_to_remove.is_empty() {
        if bundled_addons.is_empty() {
            println!("[5/5] ForeverSuite 원자적 교체 적용 중 (기존 타사 애드온·WTF 100% 보존)...");
        } else {
            println!(
                "[5/5] ForeverSuite + 동봉 애드온 {}개 원자적 교체 적용 중 (기타 타사 애드온·WTF 보존)...",
                bundled_addons.len()
            );
        }
    } else {
        println!(
            "[5/5] 기타 타사 애드온 {}개 백업 후 정리 및 클린 설치 중...",
            third_party_to_remove.len()
        );
    }
    let swap_res = atomic_swap_addons(
        &staging_dir,
        &addons_dir,
        &backup_dir,
        ts,
        &staged_ver,
        &bundled_addons,
        &third_party_to_remove,
    );
    // Preserve staging_dir whenever a recovery journal remains pending or unreadable after failed rollback
    let scoped_journal = journal_path_for_target(&backup_dir, &addons_dir);
    let journal_absent = matches!(
        fs::symlink_metadata(&scoped_journal),
        Err(e) if e.kind() == io::ErrorKind::NotFound
    );
    if swap_res.is_ok() || journal_absent {
        let _ = fs::remove_dir_all(&staging_dir);
    }
    let tp_backup_path = swap_res?;

    // Rotate WTF backups only AFTER install succeeds so failed retries never evict good backups
    if wtf_backup_created {
        rotate_named_entries(&backup_dir, "WTF_backup_", KEEP_BACKUPS);
    }

    // Post-install cleanup: remove ONLY strictly older versioned ForeverSuite installer files
    let (cleaned_files, freed_bytes) = cleanup_older_installers(sfx_path, &staged_ver);

    println!();
    println!("============================================================");
    println!("[완료] ForeverSuite v{staged_ver} 설치가 성공적으로 완료되었습니다!");
    println!("  - 설치 위치: {}", addons_dir.display());
    println!("  - ForeverSuite: 최신 15개 폴더로 원자적 교체 완료");
    if !bundled_addons.is_empty() {
        println!(
            "  - 동봉 외부 애드온: {}개 설치 완료 ({})",
            bundled_addons.len(),
            bundled_addons.join(", ")
        );
    }
    if let Some(ref tp_bk) = tp_backup_path {
        if bundled_addons.is_empty() {
            println!(
                "  - 기존 타사 애드온 정리: {}개 백업 후 삭제 완료 (ForeverSuite 단독 구성)",
                third_party_to_remove.len()
            );
        } else {
            println!(
                "  - 기타 타사 애드온 정리: {}개 백업 후 삭제 완료 (ForeverSuite + 동봉 {}개 구성)",
                third_party_to_remove.len(),
                bundled_addons.len()
            );
        }
        println!("  - 타사 애드온 복원용 백업: {}", tp_bk.display());
    }
    if cleaned_files > 0 {
        let freed_mb = (freed_bytes as f64) / (1024.0 * 1024.0);
        println!("  - 이전 설치 파일 정리: {cleaned_files}개 자동 삭제 ({freed_mb:.1} MB 확보)");
    }
    println!("  - 백업 위치: {}", backup_dir.display());
    println!("  - 자동업데이트: 등록 안 함 (수동 1클릭 재설치 전용)");
    println!("  - 확인 방법: WoW 실행 후 채팅창에 '/fs' 입력 → v{staged_ver} 확인");
    println!("============================================================");
    Ok(staged_ver)
}

fn pause_if_needed(no_pause: bool) {
    if no_pause {
        return;
    }
    println!();
    print!("창을 닫으려면 Enter 키를 누르세요...");
    let _ = io::stdout().flush();
    let mut dummy = String::new();
    let _ = io::stdin().read_line(&mut dummy);
}

#[cfg(target_os = "windows")]
#[link(name = "kernel32")]
extern "system" {
    fn SetConsoleOutputCP(code_page_id: u32) -> i32;
    fn SetConsoleCP(code_page_id: u32) -> i32;
}

#[cfg(target_os = "windows")]
fn enable_utf8_console() {
    unsafe {
        let _ = SetConsoleOutputCP(65001);
        let _ = SetConsoleCP(65001);
    }
}

#[cfg(not(target_os = "windows"))]
fn enable_utf8_console() {}

fn main() {
    enable_utf8_console();
    let opts = match parse_args(env::args()) {
        Ok(o) => o,
        Err(e) => {
            eprintln!("[ERROR] {e}");
            std::process::exit(2);
        }
    };

    println!("============================================================");
    println!("  ForeverSuite Windows 원클릭 오프라인 설치 프로그램");
    println!("  (압축해제 X · PowerShell X · 자동업데이트 등록 X)");
    println!("============================================================");

    let res = env::current_exe()
        .context("현재 실행 파일 경로를 확인할 수 없습니다.")
        .and_then(|exe| install_from_sfx_file(&exe, &opts));

    match res {
        Ok(_) => {
            pause_if_needed(opts.no_pause);
            std::process::exit(0);
        }
        Err(err) => {
            eprintln!();
            eprintln!("[실패] 설치를 완료하지 못했습니다:");
            eprintln!("       {err:#}");
            pause_if_needed(opts.no_pause);
            std::process::exit(1);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    fn build_fake_sfx(dir: &Path, version: &str, include_all_addons: bool) -> PathBuf {
        let zip_path = dir.join("payload.zip");
        {
            let f = File::create(&zip_path).unwrap();
            let mut zw = ZipWriter::new(f);
            let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            let list: &[&str] = if include_all_addons {
                EXPECTED_ADDONS
            } else {
                &["ForeverSuite"]
            };
            for addon in list {
                let toc = format!("ForeverSuite-Windows-v{version}/v2/{addon}/{addon}.toc");
                zw.start_file(toc, opts).unwrap();
                zw.write_all(format!("## Interface: 16001\n## Version: {version}\n").as_bytes())
                    .unwrap();
                let lua = format!("ForeverSuite-Windows-v{version}/v2/{addon}/Init.lua");
                zw.start_file(lua, opts).unwrap();
                zw.write_all(b"local x = 1\n").unwrap();
            }
            zw.finish().unwrap();
        }

        let stub_bytes = b"MZ_FAKE_PE_STUB_HEADER_PADDING_0123456789ABCDEF";
        let zip_bytes = fs::read(&zip_path).unwrap();
        let sha: [u8; 32] = Sha256::digest(&zip_bytes).into();

        let sfx_path = dir.join("ForeverSuite-Setup-Windows.exe");
        let mut out = File::create(&sfx_path).unwrap();
        out.write_all(stub_bytes).unwrap();
        let offset = stub_bytes.len() as u64;
        out.write_all(&zip_bytes).unwrap();
        out.write_all(TRAILER_MAGIC).unwrap();
        out.write_all(&offset.to_le_bytes()).unwrap();
        out.write_all(&(zip_bytes.len() as u64).to_le_bytes()).unwrap();
        out.write_all(&sha).unwrap();
        sfx_path
    }

    #[test]
    fn verify_and_install_preserves_third_party_addons_and_backs_up_wtf() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx(td.path(), "6.13.0", true);

        // Mock WoW _forever_ tree with existing ForeverSuite + third-party Baganator + WTF
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        let wtf = wow_root.join("WTF").join("Account");
        fs::create_dir_all(addons.join("ForeverSuite")).unwrap();
        fs::write(addons.join("ForeverSuite").join("ForeverSuite.toc"), "## Version: 6.12.0\n").unwrap();
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("keep.txt"), "third-party").unwrap();
        fs::create_dir_all(&wtf).unwrap();
        fs::write(wtf.join("Saved.lua"), "settings=true").unwrap();

        // 1. --verify-only passes
        let backup_root = td.path().join("backups");
        let ver_only = install_from_sfx_file(
            &sfx,
            &CliOpts {
                verify_only: true,
                backup_dir: Some(backup_root.clone()),
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert_eq!(ver_only, "6.13.0");

        // 2. Full offline install updates all 15 addons & preserves Baganator
        let installed_ver = install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert_eq!(installed_ver, "6.13.0");
        assert!(backup_root.is_dir(), "Backup directory created");
        let has_wtf_zip = fs::read_dir(&backup_root)
            .unwrap()
            .filter_map(|e| e.ok())
            .any(|e| e.file_name().to_string_lossy().starts_with("WTF_backup_"));
        assert!(has_wtf_zip, "WTF backup ZIP must be created");
        assert_eq!(
            parse_toc_version(&addons.join("ForeverSuite").join("ForeverSuite.toc")).unwrap(),
            "6.13.0"
        );
        for addon in EXPECTED_ADDONS {
            assert!(addons.join(addon).join(format!("{addon}.toc")).is_file());
        }
        assert_eq!(
            fs::read_to_string(addons.join("Baganator").join("keep.txt")).unwrap(),
            "third-party"
        );
    }

    #[test]
    fn tampered_payload_fails_closed() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx(td.path(), "6.13.0", true);
        let mut bytes = fs::read(&sfx).unwrap();
        bytes[60] ^= 0xAA;
        fs::write(&sfx, &bytes).unwrap();

        let err = install_from_sfx_file(
            &sfx,
            &CliOpts {
                verify_only: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap_err();
        assert!(err.to_string().contains("SHA-256"));
    }

    #[test]
    fn missing_addons_in_zip_fails_closed() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx(td.path(), "6.13.0", false);
        let err = install_from_sfx_file(
            &sfx,
            &CliOpts {
                verify_only: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap_err();
        assert!(err.to_string().contains("필수 애드온 TOC"));
    }

    #[test]
    fn zip_slip_entries_are_rejected() {
        assert!(sanitize_zip_rel_path("../evil.lua").is_err());
        assert!(sanitize_zip_rel_path("/etc/passwd").is_err());
        assert!(sanitize_zip_rel_path(r"foo\..\..\bar").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/evil.lua:ads").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/file.").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/file ").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/NUL").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/CON.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/COM1.txt").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/bad<name>.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/bad|pipe.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/bad?q.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/bad*star.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/bad\x07ctrl.lua").is_err());
        assert!(sanitize_zip_rel_path("ForeverSuite/v2/ForeverSuite/Init.lua").is_ok());
    }

    #[test]
    fn tampered_swap_journal_outside_addons_is_rejected() {
        let td = tempdir().unwrap();
        let addons = td.path().join("AddOns");
        let outside = td.path().join("OutsideDir");
        fs::create_dir_all(&addons).unwrap();
        fs::create_dir_all(&outside).unwrap();
        fs::write(outside.join("important.txt"), "keep").unwrap();

        let journal_path = td.path().join("swap_journal.json");
        let j = SwapJournal {
            pid: 1,
            timestamp: 1,
            target_addons_dir: None,
            parking_dir: outside.to_string_lossy().to_string(),
            staging_dir: outside.to_string_lossy().to_string(),
            addons: vec!["../OutsideDir".to_string()],
            bundled_addons: Vec::new(),
            preexisting_addons: Some(Vec::new()),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: false,
        };
        fs::write(&journal_path, serde_json::to_vec(&j).unwrap()).unwrap();

        assert!(recover_incomplete_journal(&addons, &journal_path).is_err());
        assert!(outside.join("important.txt").is_file());

        // Corrupt JSON journal MUST fail-closed (never silently deleted)
        fs::write(&journal_path, b"{corrupt_truncated_json").unwrap();
        assert!(recover_incomplete_journal(&addons, &journal_path).is_err());
        assert!(journal_path.is_file());
    }

    #[test]
    fn resolve_forever_root_rejects_retail_and_finds_sibling() {
        let td = tempdir().unwrap();
        let retail_addons = td.path().join("World of Warcraft").join("_retail_").join("Interface").join("AddOns");
        fs::create_dir_all(&retail_addons).unwrap();
        // Must NEVER accept _retail_/Interface/AddOns as _forever_
        assert!(resolve_forever_root(&retail_addons).is_none());
        // Once sibling _forever_ exists, pointing at _retail_ resolves to sibling _forever_
        let forever = td.path().join("World of Warcraft").join("_forever_");
        fs::create_dir_all(&forever).unwrap();
        assert_eq!(
            resolve_forever_root(&td.path().join("World of Warcraft").join("_retail_")),
            Some(forever.clone())
        );
        // Pointing at _forever_/Interface/AddOns succeeds
        let forever_addons = forever.join("Interface").join("AddOns");
        fs::create_dir_all(&forever_addons).unwrap();
        assert_eq!(resolve_forever_root(&forever_addons), Some(forever));
    }

    #[test]
    fn incomplete_swap_journal_recovers_mid_phase2_without_mixed_versions() {
        let td = tempdir().unwrap();
        let addons = td.path().join("AddOns");
        let parking = addons.join("._fs_parking_999_1");
        let staging = addons.join("._fs_staging_999_1");
        // Simulate mid-Phase-2 crash: ForeverSuite promoted + brand-new ForeverSuite_Media promoted, ForeverSuite_Data still parked
        fs::create_dir_all(addons.join("ForeverSuite")).unwrap();
        fs::write(addons.join("ForeverSuite").join("ver.txt"), "6.13.0-partial").unwrap();
        fs::create_dir_all(addons.join("ForeverSuite_Media")).unwrap();
        fs::write(addons.join("ForeverSuite_Media").join("ver.txt"), "6.13.0-new-orphan").unwrap();
        fs::create_dir_all(parking.join("ForeverSuite")).unwrap();
        fs::write(parking.join("ForeverSuite").join("ver.txt"), "6.12.0-old").unwrap();
        fs::create_dir_all(parking.join("ForeverSuite_Data")).unwrap();
        fs::write(parking.join("ForeverSuite_Data").join("ver.txt"), "6.12.0-old").unwrap();
        fs::create_dir_all(&staging).unwrap();

        let journal_path = td.path().join("swap_journal.json");
        let j = SwapJournal {
            pid: 999,
            timestamp: 1,
            target_addons_dir: None,
            parking_dir: parking.to_string_lossy().to_string(),
            staging_dir: staging.to_string_lossy().to_string(),
            addons: vec![
                "ForeverSuite".to_string(),
                "ForeverSuite_Data".to_string(),
                "ForeverSuite_Media".to_string(),
            ],
            bundled_addons: Vec::new(),
            preexisting_addons: Some(vec!["ForeverSuite".to_string(), "ForeverSuite_Data".to_string()]),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: false,
        };
        fs::write(&journal_path, serde_json::to_vec(&j).unwrap()).unwrap();

        recover_incomplete_journal(&addons, &journal_path).unwrap();
        assert_eq!(
            fs::read_to_string(addons.join("ForeverSuite").join("ver.txt")).unwrap(),
            "6.12.0-old"
        );
        assert_eq!(
            fs::read_to_string(addons.join("ForeverSuite_Data").join("ver.txt")).unwrap(),
            "6.12.0-old"
        );
        assert!(!addons.join("ForeverSuite_Media").exists(), "New orphan addon removed on rollback");
        assert!(!staging.exists(), "Stale staging removed on rollback");
        assert!(!journal_path.exists());
    }

    #[test]
    fn legacy_foreversuite_folders_and_old_installers_are_cleaned_safely() {
        let td = tempdir().unwrap();
        let dl_dir = td.path().join("Downloads");
        fs::create_dir_all(&dl_dir).unwrap();
        let raw_sfx = build_fake_sfx(&dl_dir, "6.17.2", true);
        let sfx = dl_dir.join("ForeverSuite-Setup-Windows-v6.17.2.exe");
        fs::rename(&raw_sfx, &sfx).unwrap();

        // Place older + newer + unversioned ForeverSuite installer files + unrelated user files
        let old_exe_ver = dl_dir.join("ForeverSuite-Setup-Windows-v6.15.0.exe");
        let old_exe_dup = dl_dir.join("ForeverSuite-Setup-Windows-v6.16.0 (1).exe");
        let old_zip = dl_dir.join("ForeverSuite-Windows-v6.12.0.zip");
        let annotated_backup = dl_dir.join("ForeverSuite-Windows-v6.0.0 (personal backup).zip");
        let newer_exe = dl_dir.join("ForeverSuite-Setup-Windows-v7.2.0.exe");
        let newer_zip = dl_dir.join("ForeverSuite-Windows-v7.2.0.zip");
        let unversioned_exe = dl_dir.join("ForeverSuite-Setup-Windows.exe");
        let keep_other = dl_dir.join("ImportantTax2026.exe");
        fs::write(&old_exe_ver, b"old-exe-1").unwrap();
        fs::write(&old_exe_dup, b"old-exe-2").unwrap();
        fs::write(&old_zip, b"old-zip").unwrap();
        fs::write(&annotated_backup, b"keep-annotated").unwrap();
        fs::write(&newer_exe, b"newer-exe").unwrap();
        fs::write(&newer_zip, b"newer-zip").unwrap();
        fs::write(&unversioned_exe, b"unversioned-exe").unwrap();
        fs::write(&keep_other, b"keep-me").unwrap();

        // Mock WoW _forever_ with old ForeverSuite + explicit retired ForeverSuite_GJBridge + user custom ForeverSuite_MyNotes + Baganator
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        fs::create_dir_all(addons.join("ForeverSuite")).unwrap();
        fs::write(addons.join("ForeverSuite").join("ForeverSuite.toc"), "## Version: 6.15.0\n").unwrap();
        fs::write(addons.join("ForeverSuite").join("StaleOldFile.lua"), "old").unwrap();
        fs::create_dir_all(addons.join("ForeverSuite_GJBridge")).unwrap();
        fs::write(addons.join("ForeverSuite_GJBridge").join("old.lua"), "legacy").unwrap();
        fs::create_dir_all(addons.join("ForeverSuite_MyNotes")).unwrap();
        fs::write(addons.join("ForeverSuite_MyNotes").join("custom.lua"), "user-custom").unwrap();
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("keep.txt"), "third-party").unwrap();

        let backup_root = td.path().join("backups");
        let ver = install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert_eq!(ver, "6.17.2");

        // 1. Old ForeverSuite files & explicit retired ForeverSuite_GJBridge are gone; user custom ForeverSuite_MyNotes preserved!
        assert!(!addons.join("ForeverSuite").join("StaleOldFile.lua").exists(), "Stale file inside ForeverSuite removed");
        assert!(!addons.join("ForeverSuite_GJBridge").exists(), "Explicit retired ForeverSuite_GJBridge removed");
        assert_eq!(
            fs::read_to_string(addons.join("ForeverSuite_MyNotes").join("custom.lua")).unwrap(),
            "user-custom",
            "User-created ForeverSuite_* folder MUST NOT be deleted"
        );
        assert_eq!(fs::read_to_string(addons.join("Baganator").join("keep.txt")).unwrap(), "third-party");

        // 2. Strictly older installers removed; newer, unversioned, running SFX, and unrelated files preserved
        assert!(!old_exe_ver.exists(), "Older versioned SFX removed");
        assert!(!old_exe_dup.exists(), "Older duplicate (1) SFX removed");
        assert!(!old_zip.exists(), "Older Windows ZIP removed");
        assert!(annotated_backup.is_file(), "Annotated user backup ZIP MUST NOT be deleted");
        assert!(newer_exe.is_file(), "Newer versioned SFX MUST NOT be deleted by older SFX");
        assert!(newer_zip.is_file(), "Newer versioned ZIP MUST NOT be deleted by older SFX");
        assert!(unversioned_exe.is_file(), "Unversioned latest SFX alias MUST NOT be deleted blindly");
        assert!(sfx.is_file(), "Currently running SFX preserved");
        assert!(keep_other.is_file(), "Unrelated user file preserved");
    }

    #[test]
    fn clean_addons_mode_backs_up_and_removes_third_party_while_preserving_blizzard() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx(td.path(), "6.17.3", true);

        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("bag.lua"), "bag=1").unwrap();
        fs::create_dir_all(addons.join("Questie")).unwrap();
        fs::write(addons.join("Questie").join("q.lua"), "q=1").unwrap();
        fs::create_dir_all(addons.join("Blizzard_CombatLog")).unwrap();
        fs::write(addons.join("Blizzard_CombatLog").join("bliz.lua"), "bliz=1").unwrap();

        let backup_root = td.path().join("backups");
        let ver = install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                clean_addons: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert_eq!(ver, "6.17.3");

        // Third-party addons removed from AddOns, Blizzard_* preserved, all 15 ForeverSuite installed
        assert!(!addons.join("Baganator").exists(), "Baganator removed in clean-addons mode");
        assert!(!addons.join("Questie").exists(), "Questie removed in clean-addons mode");
        assert!(addons.join("Blizzard_CombatLog").join("bliz.lua").is_file(), "Blizzard_* built-in preserved");
        for addon in EXPECTED_ADDONS {
            assert!(addons.join(addon).join(format!("{addon}.toc")).is_file());
        }

        // Full backup of removed third-party addons exists under backups/third_party_backup_*
        let tp_bk = fs::read_dir(&backup_root)
            .unwrap()
            .filter_map(|e| e.ok())
            .find(|e| e.file_name().to_string_lossy().starts_with("third_party_backup_"))
            .expect("third_party_backup_* must be created before deletion");
        assert_eq!(
            fs::read_to_string(tp_bk.path().join("Baganator").join("bag.lua")).unwrap(),
            "bag=1"
        );
        assert_eq!(
            fs::read_to_string(tp_bk.path().join("Questie").join("q.lua")).unwrap(),
            "q=1"
        );
    }

    fn build_fake_sfx_with_bundled(dir: &Path, version: &str, bundled: &[(&str, bool)]) -> PathBuf {
        let zip_path = dir.join("payload_bundled.zip");
        {
            let f = File::create(&zip_path).unwrap();
            let mut zw = ZipWriter::new(f);
            let opts = SimpleFileOptions::default().compression_method(CompressionMethod::Deflated);
            for addon in EXPECTED_ADDONS {
                let toc = format!("ForeverSuite-Windows-v{version}/v2/{addon}/{addon}.toc");
                zw.start_file(toc, opts).unwrap();
                zw.write_all(format!("## Interface: 16001\n## Version: {version}\n").as_bytes())
                    .unwrap();
                let lua = format!("ForeverSuite-Windows-v{version}/v2/{addon}/Init.lua");
                zw.start_file(lua, opts).unwrap();
                zw.write_all(b"local x = 1\n").unwrap();
            }
            for (name, with_toc) in bundled {
                if *with_toc {
                    let toc = format!("ForeverSuite-Windows-v{version}/bundled_addons/{name}/{name}.toc");
                    zw.start_file(toc, opts).unwrap();
                    zw.write_all(b"## Interface: 16001\n## Version: 1.0\n").unwrap();
                }
                let lua = format!("ForeverSuite-Windows-v{version}/bundled_addons/{name}/Main.lua");
                zw.start_file(lua, opts).unwrap();
                zw.write_all(format!("-- bundled {name}\n").as_bytes()).unwrap();
            }
            zw.finish().unwrap();
        }
        let stub_bytes = b"MZ_FAKE_PE_STUB_HEADER_PADDING_0123456789ABCDEF";
        let zip_bytes = fs::read(&zip_path).unwrap();
        let sha: [u8; 32] = Sha256::digest(&zip_bytes).into();
        let sfx_path = dir.join("ForeverSuite-Setup-Windows-Bundle.exe");
        let mut out = File::create(&sfx_path).unwrap();
        out.write_all(stub_bytes).unwrap();
        let offset = stub_bytes.len() as u64;
        out.write_all(&zip_bytes).unwrap();
        out.write_all(TRAILER_MAGIC).unwrap();
        out.write_all(&offset.to_le_bytes()).unwrap();
        out.write_all(&(zip_bytes.len() as u64).to_le_bytes()).unwrap();
        out.write_all(&sha).unwrap();
        sfx_path
    }

    #[test]
    fn clean_prompt_defaults_to_preserve_third_party_addons() {
        assert!(!parse_clean_prompt_choice(""), "Empty Enter must preserve third-party addons");
        assert!(!parse_clean_prompt_choice("1"), "Choice 1 must preserve third-party addons");
        assert!(!parse_clean_prompt_choice("  1\r\n"), "Choice 1 with whitespace must preserve");
        assert!(!parse_clean_prompt_choice("invalid"), "Unknown input must fail safe to preserve");
        assert!(parse_clean_prompt_choice("2"), "Explicit choice 2 triggers clean install");
        assert!(parse_clean_prompt_choice(" 2 \r\n"), "Choice 2 with whitespace triggers clean install");
    }

    #[test]
    fn bundled_addons_install_atomically_and_survive_clean_addons_mode() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx_with_bundled(
            td.path(),
            "7.1.2",
            &[("Baganator", true), ("Auctionator", true)],
        );
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("old.lua"), "old-bag").unwrap();
        fs::create_dir_all(addons.join("Questie")).unwrap();
        fs::write(addons.join("Questie").join("q.lua"), "q=1").unwrap();

        let backup_root = td.path().join("backups");
        let ver = install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                clean_addons: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert_eq!(ver, "7.1.2");
        assert!(addons.join("Baganator").join("Baganator.toc").is_file());
        assert!(!addons.join("Baganator").join("old.lua").exists());
        assert!(addons.join("Auctionator").join("Auctionator.toc").is_file());
        assert!(!addons.join("Questie").exists(), "Non-bundled third-party removed in clean mode");
    }

    #[test]
    fn bundled_addons_reject_invalid_names_and_missing_toc() {
        let td = tempdir().unwrap();
        let bad_bliz = build_fake_sfx_with_bundled(td.path(), "7.1.2", &[("Blizzard_Fake", true)]);
        assert!(install_from_sfx_file(
            &bad_bliz,
            &CliOpts {
                verify_only: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .is_err());

        let td2 = tempdir().unwrap();
        let missing_toc = build_fake_sfx_with_bundled(td2.path(), "7.1.2", &[("Baganator", false)]);
        assert!(install_from_sfx_file(
            &missing_toc,
            &CliOpts {
                verify_only: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .is_err());

        let td3 = tempdir().unwrap();
        let short_alias = build_fake_sfx_with_bundled(td3.path(), "7.1.2", &[("BLIZZA~1", true)]);
        assert!(install_from_sfx_file(
            &short_alias,
            &CliOpts {
                verify_only: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .is_err());
    }

    #[test]
    fn fresh_install_crash_recovery_cleans_orphans_and_committed_journal_never_rolls_back() {
        let td = tempdir().unwrap();
        let addons = td.path().join("AddOns");
        let parking = addons.join("._fs_parking_777_1");
        let staging = addons.join("._fs_staging_777_1");
        fs::create_dir_all(&parking).unwrap();
        fs::create_dir_all(&staging).unwrap();
        // Brand-new fresh install (preexisting_addons = Some([])): Baganator was promoted out of staging before crash
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("Main.lua"), "new").unwrap();
        // Unrelated live folder NOT promoted (still present in staging or not in journal)
        fs::create_dir_all(addons.join("Unrelated")).unwrap();
        fs::write(addons.join("Unrelated").join("keep.lua"), "keep").unwrap();

        let journal_path = td.path().join("swap_journal.json");
        let j = SwapJournal {
            pid: 777,
            timestamp: 1,
            target_addons_dir: None,
            parking_dir: parking.to_string_lossy().to_string(),
            staging_dir: staging.to_string_lossy().to_string(),
            addons: vec!["ForeverSuite".to_string()],
            bundled_addons: vec!["Baganator".to_string()],
            preexisting_addons: Some(Vec::new()),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: false,
        };
        fs::write(&journal_path, serde_json::to_vec(&j).unwrap()).unwrap();
        recover_incomplete_journal(&addons, &journal_path).unwrap();
        assert!(!addons.join("Baganator").exists(), "Orphan promoted bundled addon removed on fresh-install crash recovery");
        assert!(addons.join("Unrelated").join("keep.lua").is_file(), "Unrelated addon untouched");
        assert!(!journal_path.exists());

        // Committed journal crash during parking cleanup: must keep live new version and only delete parking!
        let parking2 = addons.join("._fs_parking_778_2");
        fs::create_dir_all(parking2.join("Baganator")).unwrap();
        fs::write(parking2.join("Baganator").join("Main.lua"), "old").unwrap();
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("Main.lua"), "new-committed").unwrap();
        let j2 = SwapJournal {
            pid: 778,
            timestamp: 2,
            target_addons_dir: None,
            parking_dir: parking2.to_string_lossy().to_string(),
            staging_dir: addons.join("._fs_staging_778_2").to_string_lossy().to_string(),
            addons: vec!["ForeverSuite".to_string()],
            bundled_addons: vec!["Baganator".to_string()],
            preexisting_addons: Some(vec!["Baganator".to_string()]),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: true,
        };
        fs::write(&journal_path, serde_json::to_vec(&j2).unwrap()).unwrap();
        recover_incomplete_journal(&addons, &journal_path).unwrap();
        assert_eq!(fs::read_to_string(addons.join("Baganator").join("Main.lua")).unwrap(), "new-committed");
        assert!(!parking2.exists());
        assert!(!journal_path.exists());
    }

    #[test]
    fn regular_file_collision_at_bundled_target_fails_closed() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx_with_bundled(td.path(), "7.1.2", &[("Baganator", true)]);
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        fs::create_dir_all(&addons).unwrap();
        fs::write(addons.join("Baganator"), "important-user-file").unwrap();

        let backup_root = td.path().join("backups");
        let err = install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root),
                force: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap_err();
        assert!(err.to_string().contains("일반 파일"));
        assert_eq!(fs::read_to_string(addons.join("Baganator")).unwrap(), "important-user-file");
    }

    #[test]
    fn recovery_preserves_third_party_conflict_to_backup_and_rejects_unregistered_preexisting() {
        let td = tempdir().unwrap();
        let addons = td.path().join("AddOns");
        let parking = addons.join("._fs_parking_888_1");
        let staging = addons.join("._fs_staging_888_1");
        fs::create_dir_all(parking.join("Questie")).unwrap();
        fs::write(parking.join("Questie").join("old.lua"), "orig").unwrap();
        fs::create_dir_all(addons.join("Questie")).unwrap();
        fs::write(addons.join("Questie").join("live.lua"), "live").unwrap();
        fs::create_dir_all(&staging).unwrap();

        let journal_path = td.path().join("swap_journal.json");
        let conflict_j = SwapJournal {
            pid: 888,
            timestamp: 1,
            target_addons_dir: Some(format_backup_target_path(&addons)),
            parking_dir: parking.to_string_lossy().to_string(),
            staging_dir: staging.to_string_lossy().to_string(),
            addons: vec!["ForeverSuite".to_string()],
            bundled_addons: Vec::new(),
            preexisting_addons: Some(Vec::new()),
            legacy_addons: Vec::new(),
            removed_third_party: vec!["Questie".to_string()],
            committed: false,
        };
        fs::write(&journal_path, serde_json::to_vec(&conflict_j).unwrap()).unwrap();
        // Conflict MUST preserve parked copy in backup dir, keep live folder, and unblock journal!
        recover_incomplete_journal(&addons, &journal_path).unwrap();
        assert_eq!(fs::read_to_string(addons.join("Questie").join("live.lua")).unwrap(), "live");
        let preserved = fs::read_dir(td.path())
            .unwrap()
            .filter_map(|e| e.ok())
            .find(|e| e.file_name().to_string_lossy().starts_with("recovery_conflict_"))
            .expect("Conflicting parked original must be preserved under recovery_conflict_*");
        assert_eq!(
            fs::read_to_string(preserved.path().join("Questie").join("old.lua")).unwrap(),
            "orig"
        );
        assert!(!journal_path.exists(), "Journal cleared after preserving conflict copy");

        // Tampered preexisting_addons with unregistered addon name must still fail closed
        fs::create_dir_all(&parking).unwrap();
        let bad_pre_j = SwapJournal {
            pid: 888,
            timestamp: 1,
            target_addons_dir: None,
            parking_dir: parking.to_string_lossy().to_string(),
            staging_dir: staging.to_string_lossy().to_string(),
            addons: vec!["ForeverSuite".to_string()],
            bundled_addons: Vec::new(),
            preexisting_addons: Some(vec!["UnregisteredAddon".to_string()]),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: false,
        };
        fs::write(&journal_path, serde_json::to_vec(&bad_pre_j).unwrap()).unwrap();
        assert!(recover_incomplete_journal(&addons, &journal_path).is_err());
    }

    #[test]
    fn sfx_backup_writes_ps_compatible_backup_complete_and_separates_bundled_extra() {
        let td = tempdir().unwrap();
        let sfx = build_fake_sfx_with_bundled(td.path(), "7.1.3", &[("Baganator", true)]);
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        for addon in EXPECTED_ADDONS {
            fs::create_dir_all(addons.join(addon)).unwrap();
            fs::write(
                addons.join(addon).join(format!("{addon}.toc")),
                "## Interface: 16001\n## Version: 7.1.2\n",
            )
            .unwrap();
        }
        fs::create_dir_all(addons.join("Baganator")).unwrap();
        fs::write(addons.join("Baganator").join("old.lua"), "old-bag").unwrap();

        let backup_root = td.path().join("backups");
        install_from_sfx_file(
            &sfx,
            &CliOpts {
                wow_dir: Some(wow_root.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap();

        let prev_bk = fs::read_dir(&backup_root)
            .unwrap()
            .filter_map(|e| e.ok())
            .find(|e| e.file_name().to_string_lossy().starts_with("prev_backup_"))
            .expect("prev_backup_* must be created");
        let marker = fs::read_to_string(prev_bk.path().join("backup.complete"))
            .expect("SFX prev_backup_* MUST write PowerShell-compatible backup.complete manifest");
        assert!(marker.contains("count=15\n"), "manifest count=15: {marker}");
        assert!(
            marker.contains(&format!("target={}\n", format_backup_target_path(&addons))),
            "manifest target matches addons_dir: {marker}"
        );
        assert!(marker.contains("folders=ForeverSuite,"), "manifest lists managed folders: {marker}");
        assert!(!marker.contains("Baganator"), "bundled addon must NOT pollute prev_backup_* manifest");
        assert!(!prev_bk.path().join("Baganator").exists(), "bundled addon must live in extra_backup_*");

        let extra_bk = fs::read_dir(&backup_root)
            .unwrap()
            .filter_map(|e| e.ok())
            .find(|e| e.file_name().to_string_lossy().starts_with("extra_backup_"))
            .expect("extra_backup_* must preserve replaced bundled addon");
        assert_eq!(
            fs::read_to_string(extra_bk.path().join("Baganator").join("old.lua")).unwrap(),
            "old-bag"
        );
    }

    #[test]
    fn per_target_journal_isolates_wow_dirs_cleans_orphan_staging_and_guards_downgrade() {
        let td = tempdir().unwrap();
        let wow_a = td.path().join("WoW_A").join("_forever_");
        let addons_a = wow_a.join("Interface").join("AddOns");
        let wow_b = td.path().join("WoW_B").join("_forever_");
        let addons_b = wow_b.join("Interface").join("AddOns");
        fs::create_dir_all(&addons_a).unwrap();
        fs::create_dir_all(&addons_b).unwrap();
        let backup_root = td.path().join("backups");
        fs::create_dir_all(&backup_root).unwrap();

        // Pending journal for WoW_A MUST NOT block installing into WoW_B!
        let j_a_path = journal_path_for_target(&backup_root, &addons_a);
        let j_a = SwapJournal {
            pid: 555,
            timestamp: 1,
            target_addons_dir: Some(format_backup_target_path(&addons_a)),
            parking_dir: addons_a.join("._fs_parking_555_1").to_string_lossy().to_string(),
            staging_dir: addons_a.join("._fs_staging_555_1").to_string_lossy().to_string(),
            addons: vec!["ForeverSuite".to_string()],
            bundled_addons: Vec::new(),
            preexisting_addons: Some(Vec::new()),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
            committed: false,
        };
        fs::write(&j_a_path, serde_json::to_vec(&j_a).unwrap()).unwrap();

        // Orphaned staging dir in WoW_B (not referenced by any journal) MUST be cleaned up automatically
        let orphan_staging = addons_b.join("._fs_staging_99999_1");
        fs::create_dir_all(&orphan_staging).unwrap();
        fs::write(orphan_staging.join("junk.bin"), "280mb-leftover").unwrap();

        let sfx_v712 = build_fake_sfx(td.path(), "7.1.2", true);
        install_from_sfx_file(
            &sfx_v712,
            &CliOpts {
                wow_dir: Some(wow_b.clone()),
                backup_dir: Some(backup_root.clone()),
                force: true,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap();
        assert!(!orphan_staging.exists(), "Orphaned staging dir in WoW_B must be cleaned");
        assert!(j_a_path.is_file(), "WoW_A pending journal must remain untouched");

        // Downgrade guard: running v7.1.0 SFX over v7.1.2 without --force MUST fail closed
        let sfx_v710 = build_fake_sfx(td.path(), "7.1.0", true);
        let down_err = install_from_sfx_file(
            &sfx_v710,
            &CliOpts {
                wow_dir: Some(wow_b.clone()),
                backup_dir: Some(backup_root.clone()),
                force: false,
                no_pause: true,
                ..CliOpts::default()
            },
        )
        .unwrap_err();
        assert!(
            down_err.to_string().contains("다운그레이드"),
            "Downgrade without --force must be blocked: {down_err}"
        );

        // Downgrade guard with +build metadata & unparseable TOC MUST also fail closed without --force
        fs::write(
            addons_b.join("ForeverSuite").join("ForeverSuite.toc"),
            "## Interface: 16001\n## Version: 8.0.0+build.1\n",
        )
        .unwrap();
        assert!(
            install_from_sfx_file(
                &sfx_v710,
                &CliOpts {
                    wow_dir: Some(wow_b.clone()),
                    backup_dir: Some(backup_root.clone()),
                    force: false,
                    no_pause: true,
                    ..CliOpts::default()
                },
            )
            .is_err(),
            "8.0.0+build.1 MUST be treated as newer than 7.1.0"
        );
        fs::write(
            addons_b.join("ForeverSuite").join("ForeverSuite.toc"),
            "## Interface: 16001\n## Version: custom-dev-build\n",
        )
        .unwrap();
        assert!(
            install_from_sfx_file(
                &sfx_v710,
                &CliOpts {
                    wow_dir: Some(wow_b.clone()),
                    backup_dir: Some(backup_root.clone()),
                    force: false,
                    no_pause: true,
                    ..CliOpts::default()
                },
            )
            .is_err(),
            "Unparseable installed TOC version MUST fail closed without --force"
        );

        // SemVer prerelease precedence: release 7.1.2 > prerelease 7.1.2-rc.1 (must not silently downgrade)
        assert!(parse_semver("7.1.2").unwrap() > parse_semver("7.1.2-rc.1").unwrap());
        assert!(parse_semver("7.1.2-rc.2").unwrap() > parse_semver("7.1.2-rc.1").unwrap());
        assert!(parse_semver("vv7.1.2").is_none(), "Double v prefix must be rejected");
        assert!(parse_semver("7.1.2-").is_none(), "Malformed prerelease must be rejected");
        assert!(parse_semver("7.1.2+").is_none(), "Malformed build metadata must be rejected");
        assert!(
            parse_semver("9999999999999999999999999.0.0").unwrap() > parse_semver("7.1.2").unwrap(),
            "Arbitrary-length numeric SemVer identifiers must compare accurately"
        );
        assert!(
            extract_installer_filename_semver("ForeverSuite-Setup-Windows-v7.1.2-Alpha.exe").unwrap()
                < extract_installer_filename_semver("ForeverSuite-Setup-Windows-v7.1.2-alpha.exe").unwrap(),
            "Case-sensitive prerelease ordering must be preserved from installer filename"
        );
    }
}
