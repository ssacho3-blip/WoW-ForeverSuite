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
const MAX_ZIP_ENTRIES: usize = 5000;
const MAX_UNCOMPRESSED_BYTES: u64 = 512 * 1024 * 1024;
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
    parking_dir: String,
    staging_dir: String,
    addons: Vec<String>,
    #[serde(default)]
    preexisting_addons: Vec<String>,
    #[serde(default)]
    legacy_addons: Vec<String>,
    #[serde(default)]
    removed_third_party: Vec<String>,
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

fn discover_third_party_addons(addons_dir: &Path) -> Vec<String> {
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
        {
            continue;
        }
        out.push(name.to_string());
    }
    out.sort();
    out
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
    println!("       타사 애드온과 충돌 없이 ForeverSuite만 온전히 사용하시겠습니까?");
    println!("  [1] 기존 타사 애드온 모두 백업 후 삭제하고 ForeverSuite만 클린 설치 (최초 설치 권장)");
    println!("  [2] 기존 타사 애드온 유지하고 ForeverSuite만 설치/업데이트");
    println!("------------------------------------------------------------");
    print!("선택 (1 또는 2, Enter=1): ");
    let _ = io::stdout().flush();
    let mut line = String::new();
    let _ = io::stdin().lock().read_line(&mut line);
    let trimmed = line.trim();
    trimmed != "2"
}

fn is_managed_foreversuite_dir_name(name: &str) -> bool {
    if name.is_empty() || name.contains("..") || name.contains('/') || name.contains('\\') {
        return false;
    }
    let low = name.to_ascii_lowercase();
    low == "foreversuite" || low.starts_with("foreversuite_")
}

fn is_older_foreversuite_installer_name(name: &str) -> bool {
    if name.is_empty() || name.contains("..") || name.contains('/') || name.contains('\\') {
        return false;
    }
    let low = name.to_ascii_lowercase();
    (low.starts_with("foreversuite-setup-windows")
        && (low.ends_with(".exe") || low.ends_with(".exe.sha256")))
        || (low.starts_with("foreversuite-windows-v")
            && (low.ends_with(".zip") || low.ends_with(".zip.sha256")))
}

/// Removes previous ForeverSuite Windows installer files in the same folder as the running SFX
/// (excluding the currently running SFX itself, symlinks, directories, and unrelated files).
fn cleanup_older_installers(current_sfx: &Path) -> (usize, u64) {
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
        if !is_older_foreversuite_installer_name(name) {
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
                if s.contains(':') || s.ends_with('.') || s.ends_with(' ') || is_windows_reserved_name(&s) {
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
    let content = fs::read_to_string(toc_path)
        .with_context(|| format!("TOC 파일 읽기 실패: {}", toc_path.display()))?;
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

fn verify_embedded_zip_structure<R: Read + Seek>(archive: &mut ZipArchive<R>) -> Result<String> {
    if archive.len() > MAX_ZIP_ENTRIES {
        bail!("보안 차단: ZIP 항목 수 초과 ({} > {MAX_ZIP_ENTRIES})", archive.len());
    }
    let mut total_bytes: u64 = 0;
    let mut seen_lower: HashSet<String> = HashSet::new();
    let mut found_tocs: HashSet<String> = HashSet::new();
    let mut core_version: Option<String> = None;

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
                bail!("보안 차단: 압축 해제 용량이 512MB 제한을 초과합니다.");
            }
            let norm = clean.to_string_lossy().replace('\\', "/");
            let parts: Vec<&str> = norm.split('/').collect();
            if parts.len() == 4 && parts[1] == "v2" {
                let addon = parts[2];
                if EXPECTED_ADDONS.contains(&addon) && parts[3] == format!("{addon}.toc") {
                    found_tocs.insert(addon.to_string());
                    let mut text = String::new();
                    entry.read_to_string(&mut text)?;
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
            }
        }
    }

    for addon in EXPECTED_ADDONS {
        if !found_tocs.contains(*addon) {
            bail!("내장 패키지에 필수 애드온 TOC가 누락되었습니다: {addon}");
        }
    }
    core_version.context("내장 패키지에서 ForeverSuite 버전을 확인할 수 없습니다.")
}

fn extract_addons_to_staging<R: Read + Seek>(
    archive: &mut ZipArchive<R>,
    staging_dir: &Path,
) -> Result<String> {
    if archive.len() > MAX_ZIP_ENTRIES {
        bail!("보안 차단: ZIP 항목 수 초과 ({} > {MAX_ZIP_ENTRIES})", archive.len());
    }
    fs::create_dir_all(staging_dir)?;
    let expected_set: HashSet<&str> = EXPECTED_ADDONS.iter().copied().collect();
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

        // Expect <top_prefix>/v2/<AddonName>/...
        if parts.len() < 3 || parts[1] != "v2" {
            continue;
        }
        let addon_name = parts[2].as_str();
        if !expected_set.contains(addon_name) {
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
                bail!("보안 차단: 압축 해제 용량이 512MB 제한을 초과합니다.");
            }
            if let Some(parent) = out_path.parent() {
                fs::create_dir_all(parent)?;
            }
            let remaining_budget = MAX_UNCOMPRESSED_BYTES.saturating_sub(total_bytes);
            let mut out_file = File::create(&out_path)?;
            let mut limited = (&mut entry).take(remaining_budget.saturating_add(1));
            let written = io::copy(&mut limited, &mut out_file)?;
            if written > remaining_budget {
                bail!("보안 차단: 실제 압축 해제 용량이 512MB 제한을 초과합니다: {raw_name}");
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
    rotate_named_entries(backup_dir, "WTF_backup_", KEEP_BACKUPS);
    Ok(Some(final_zip))
}

struct InstallerLock {
    _file: File,
    #[cfg(not(target_os = "windows"))]
    path: PathBuf,
}

impl InstallerLock {
    fn acquire(backup_dir: &Path) -> Result<Self> {
        fs::create_dir_all(backup_dir)?;
        let lock_path = backup_dir.join("installer.lock");
        #[cfg(target_os = "windows")]
        {
            // share_mode(0) holds an OS kernel exclusive handle lock that auto-releases even on hard crash
            let mut file = OpenOptions::new()
                .write(true)
                .create(true)
                .share_mode(0)
                .open(&lock_path)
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
                .open(&lock_path)
                .map_err(|e| {
                    anyhow::anyhow!(
                        "이미 ForeverSuite 설치 프로그램이 실행 중입니다 ({e})."
                    )
                })?;
            let _ = write!(file, "pid={}\n", std::process::id());
            Ok(Self {
                _file: file,
                path: lock_path,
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
    if target.exists() {
        let _ = fs::remove_file(target);
    }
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

fn recover_incomplete_journal(addons_dir: &Path, journal_path: &Path) -> Result<()> {
    if !journal_path.is_file() {
        return Ok(());
    }
    let raw = fs::read_to_string(journal_path)?;
    let expected_set: HashSet<&str> = EXPECTED_ADDONS.iter().copied().collect();
    // Fail-Closed: never silently discard a corrupt/tampered swap_journal.json
    let journal: SwapJournal = serde_json::from_str(&raw).with_context(|| {
        format!(
            "보안/무결성 차단: 손상되었거나 변조된 swap_journal.json 감지 ({}). 이전 설치 상태를 확인한 뒤 수동 점검해 주세요.",
            journal_path.display()
        )
    })?;
    let preexisting_set: HashSet<&str> = journal.preexisting_addons.iter().map(String::as_str).collect();
    let has_preexisting_record = !journal.preexisting_addons.is_empty();

    let parking = PathBuf::from(&journal.parking_dir);
    if parking.exists() {
        if !is_safe_direct_child_with_prefix(addons_dir, &parking, "._fs_parking_") {
            bail!("보안 차단: swap_journal.json의 parking_dir 경로가 AddOns 내부가 아닙니다.");
        }
        println!("[복구] 이전 설치 중단 저널을 감지하여 안전하게 전체 롤백합니다...");
        for addon in &journal.addons {
            if !expected_set.contains(addon.as_str()) {
                bail!("보안 차단: swap_journal.json에 허용되지 않은 애드온 이름이 포함됨: {addon}");
            }
            let live = addons_dir.join(addon);
            let parked = parking.join(addon);
            if parked.exists() {
                if live.exists() {
                    // Mid-Phase-2 crash: remove partially promoted new folder before restoring old parked copy
                    fs::remove_dir_all(&live).with_context(|| {
                        format!("중단 복구 중 부분 교체 폴더 제거 실패: {}", live.display())
                    })?;
                }
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 애드온 복원 실패: {addon}")
                })?;
            } else if has_preexisting_record && !preexisting_set.contains(addon.as_str()) && live.exists() {
                // Mid-Phase-2 crash on a brand-new addon that did not exist before swap: remove orphan
                fs::remove_dir_all(&live).with_context(|| {
                    format!("중단 복구 중 신규 부분 승격 폴더 제거 실패: {}", live.display())
                })?;
            }
        }
        for legacy in &journal.legacy_addons {
            if !is_managed_foreversuite_dir_name(legacy) {
                bail!("보안 차단: swap_journal.json에 허용되지 않은 구버전 폴더명이 포함됨: {legacy}");
            }
            let live = addons_dir.join(legacy);
            let parked = parking.join(legacy);
            if parked.exists() && !live.exists() {
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 구버전 애드온 복원 실패: {legacy}")
                })?;
            }
        }
        for tp in &journal.removed_third_party {
            if !is_safe_addon_folder_name(tp) || is_blizzard_builtin_dir_name(tp) {
                bail!("보안 차단: swap_journal.json에 허용되지 않은 타사 애드온 이름이 포함됨: {tp}");
            }
            let live = addons_dir.join(tp);
            let parked = parking.join(tp);
            if parked.exists() && !live.exists() {
                fs::rename(&parked, &live).with_context(|| {
                    format!("중단 복구 중 이전 타사 애드온 복원 실패: {tp}")
                })?;
            }
        }
        let _ = fs::remove_dir_all(&parking);
    }
    let staging = PathBuf::from(&journal.staging_dir);
    if staging.exists() {
        if !is_safe_direct_child_with_prefix(addons_dir, &staging, "._fs_staging_") {
            bail!("보안 차단: swap_journal.json의 staging_dir 경로가 AddOns 내부가 아닙니다.");
        }
        let _ = fs::remove_dir_all(&staging);
    }
    let _ = fs::remove_file(journal_path);
    Ok(())
}

fn atomic_swap_addons(
    staging_dir: &Path,
    addons_dir: &Path,
    backup_dir: &Path,
    ts: u64,
    third_party_to_remove: &[String],
) -> Result<Option<PathBuf>> {
    fs::create_dir_all(addons_dir)?;
    fs::create_dir_all(backup_dir)?;

    let journal_path = backup_dir.join("swap_journal.json");
    recover_incomplete_journal(addons_dir, &journal_path)?;

    let pid = std::process::id();
    let expected_lower: HashSet<String> = EXPECTED_ADDONS
        .iter()
        .map(|s| s.to_ascii_lowercase())
        .collect();
    // Discover any retired/legacy ForeverSuite_* folders outside the current 15-folder allowlist
    let mut legacy_addons: Vec<String> = Vec::new();
    if let Ok(entries) = fs::read_dir(addons_dir) {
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
            if is_managed_foreversuite_dir_name(name) && !expected_lower.contains(&name.to_ascii_lowercase()) {
                legacy_addons.push(name.to_string());
            }
        }
    }
    legacy_addons.sort();

    // 1. Atomic external backup copy BEFORE writing swap journal or touching live AddOns
    let ext_prev_tmp = backup_dir.join(format!(".prev_backup_{ts}_{pid}.tmp"));
    let ext_prev = backup_dir.join(format!("prev_backup_{ts}_{pid}"));
    let mut preexisting_addons: Vec<String> = Vec::new();
    let backup_res: Result<()> = (|| {
        for addon in EXPECTED_ADDONS {
            let live = addons_dir.join(addon);
            if live.is_dir() {
                preexisting_addons.push((*addon).to_string());
                copy_dir_recursive(&live, &ext_prev_tmp.join(addon))?;
            }
        }
        for legacy in &legacy_addons {
            let live = addons_dir.join(legacy);
            if live.is_dir() {
                copy_dir_recursive(&live, &ext_prev_tmp.join(legacy))?;
            }
        }
        Ok(())
    })();
    if let Err(err) = backup_res {
        let _ = fs::remove_dir_all(&ext_prev_tmp);
        return Err(err);
    }
    if !preexisting_addons.is_empty() || !legacy_addons.is_empty() {
        fs::rename(&ext_prev_tmp, &ext_prev)?;
        rotate_named_entries(backup_dir, "prev_backup_", KEEP_BACKUPS);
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
            rotate_named_entries(backup_dir, "third_party_backup_", KEEP_BACKUPS);
            tp_backup_path = Some(tp_final);
        }
    }

    let parking_dir = addons_dir.join(format!("._fs_parking_{pid}_{ts}"));
    fs::create_dir_all(&parking_dir)?;

    // 2. Persist crash-recovery journal atomically right before Phase 1 live mutation
    let journal = SwapJournal {
        pid,
        timestamp: ts,
        parking_dir: parking_dir.to_string_lossy().to_string(),
        staging_dir: staging_dir.to_string_lossy().to_string(),
        addons: EXPECTED_ADDONS.iter().map(|s| s.to_string()).collect(),
        preexisting_addons,
        legacy_addons: legacy_addons.clone(),
        removed_third_party: verified_tp.clone(),
    };
    write_file_atomic(&journal_path, &serde_json::to_vec_pretty(&journal)?)?;

    // Phase 1: Park existing live folders + legacy ForeverSuite_* + selected third-party addons
    let mut parked: Vec<String> = Vec::new();
    let mut promoted: Vec<&str> = Vec::new();

    let swap_result: Result<()> = (|| {
        for addon in EXPECTED_ADDONS {
            let live = addons_dir.join(addon);
            if live.exists() {
                fs::rename(&live, parking_dir.join(addon))
                    .with_context(|| format!("기존 애드온 이동 실패: {addon}"))?;
                parked.push((*addon).to_string());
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
            promoted.push(addon);
        }
        Ok(())
    })();

    if let Err(err) = swap_result {
        eprintln!("[오류] 설치 중 문제가 발생하여 직전 상태로 자동 롤백합니다: {err}");
        for addon in promoted.iter().rev() {
            let _ = fs::remove_dir_all(addons_dir.join(addon));
        }
        for addon in parked.iter().rev() {
            let _ = fs::rename(parking_dir.join(addon), addons_dir.join(addon));
        }
        let _ = fs::remove_dir_all(&parking_dir);
        let _ = fs::remove_file(&journal_path);
        return Err(err);
    }

    // Commit complete: permanently delete parked old folders & crash journal
    let _ = fs::remove_dir_all(&parking_dir);
    let _ = fs::remove_file(&journal_path);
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
    let version = verify_embedded_zip_structure(&mut archive)?;
    println!("[OK] ForeverSuite v{version} 패키지 무결성 확인 완료 (15개 애드온 · SHA-256 일치)");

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

    // Acquire single-instance exclusive OS lock BEFORE touching backups or live AddOns
    let _instance_lock = InstallerLock::acquire(&backup_dir)?;

    let ts = unix_timestamp();
    // Pre-flight UAC write permission probe BEFORE rotating WTF backups
    probe_dir_writable(&addons_dir, ts)?;

    println!("[3/5] WTF 설정 백업 생성 중...");
    if let Some(wtf_zip) = backup_wtf_to_zip(&wtf_dir, &backup_dir, ts)? {
        println!("      WTF 백업 완료: {}", wtf_zip.display());
    } else {
        println!("      (WTF 폴더 없음 — 신규 설치로 진행)");
    }

    println!("[4/5] 15개 애드온 스테이징 추출 중 (완전 오프라인 · 자동업데이트 미등록)...");
    fs::create_dir_all(&addons_dir)?;
    let staging_dir = addons_dir.join(format!("._fs_staging_{}_{ts}", std::process::id()));
    let extract_res = extract_addons_to_staging(&mut archive, &staging_dir);
    let staged_ver = match extract_res {
        Ok(v) => v,
        Err(e) => {
            let _ = fs::remove_dir_all(&staging_dir);
            return Err(e);
        }
    };

    // Detect existing third-party addons: prompt ONLY when third-party addons exist (never prompts on clean updates!)
    let detected_tp = discover_third_party_addons(&addons_dir);
    let third_party_to_remove: Vec<String> = if detected_tp.is_empty() {
        Vec::new()
    } else if opts.clean_addons {
        detected_tp
    } else if !opts.no_pause && prompt_clean_third_party_addons(&detected_tp) {
        detected_tp
    } else {
        Vec::new()
    };

    if third_party_to_remove.is_empty() {
        println!("[5/5] ForeverSuite 원자적 교체 적용 중 (타사 애드온·WTF 100% 보존)...");
    } else {
        println!(
            "[5/5] 기존 타사 애드온 {}개 백업 후 정리 및 ForeverSuite 단독 클린 설치 중...",
            third_party_to_remove.len()
        );
    }
    let swap_res = atomic_swap_addons(&staging_dir, &addons_dir, &backup_dir, ts, &third_party_to_remove);
    let _ = fs::remove_dir_all(&staging_dir);
    let tp_backup_path = swap_res?;

    // Post-install cleanup: remove older ForeverSuite installer files in the same download folder
    let (cleaned_files, freed_bytes) = cleanup_older_installers(sfx_path);

    println!();
    println!("============================================================");
    println!("[완료] ForeverSuite v{staged_ver} 설치가 성공적으로 완료되었습니다!");
    println!("  - 설치 위치: {}", addons_dir.display());
    println!("  - ForeverSuite: 최신 15개 폴더로 원자적 교체 완료");
    if let Some(ref tp_bk) = tp_backup_path {
        println!(
            "  - 기존 타사 애드온 정리: {}개 백업 후 삭제 완료 (ForeverSuite 단독 구성)",
            third_party_to_remove.len()
        );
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
            parking_dir: outside.to_string_lossy().to_string(),
            staging_dir: outside.to_string_lossy().to_string(),
            addons: vec!["../OutsideDir".to_string()],
            preexisting_addons: Vec::new(),
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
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
            parking_dir: parking.to_string_lossy().to_string(),
            staging_dir: staging.to_string_lossy().to_string(),
            addons: vec![
                "ForeverSuite".to_string(),
                "ForeverSuite_Data".to_string(),
                "ForeverSuite_Media".to_string(),
            ],
            preexisting_addons: vec!["ForeverSuite".to_string(), "ForeverSuite_Data".to_string()],
            legacy_addons: Vec::new(),
            removed_third_party: Vec::new(),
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
        let sfx = build_fake_sfx(&dl_dir, "6.17.2", true);

        // Place older ForeverSuite installer files + unrelated user files in the same Downloads folder
        let old_exe_ver = dl_dir.join("ForeverSuite-Setup-Windows-v6.15.0.exe");
        let old_exe_dup = dl_dir.join("ForeverSuite-Setup-Windows (1).exe");
        let old_zip = dl_dir.join("ForeverSuite-Windows-v6.12.0.zip");
        let keep_other = dl_dir.join("ImportantTax2026.exe");
        fs::write(&old_exe_ver, b"old-exe-1").unwrap();
        fs::write(&old_exe_dup, b"old-exe-2").unwrap();
        fs::write(&old_zip, b"old-zip").unwrap();
        fs::write(&keep_other, b"keep-me").unwrap();

        // Mock WoW _forever_ with old ForeverSuite + stale file + retired ForeverSuite_LegacyModule + Baganator
        let wow_root = td.path().join("World of Warcraft").join("_forever_");
        let addons = wow_root.join("Interface").join("AddOns");
        fs::create_dir_all(addons.join("ForeverSuite")).unwrap();
        fs::write(addons.join("ForeverSuite").join("StaleOldFile.lua"), "old").unwrap();
        fs::create_dir_all(addons.join("ForeverSuite_LegacyModule")).unwrap();
        fs::write(addons.join("ForeverSuite_LegacyModule").join("old.lua"), "legacy").unwrap();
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

        // 1. Old ForeverSuite files & retired ForeverSuite_* folder are completely gone
        assert!(!addons.join("ForeverSuite").join("StaleOldFile.lua").exists(), "Stale file inside ForeverSuite removed");
        assert!(!addons.join("ForeverSuite_LegacyModule").exists(), "Retired ForeverSuite_* folder removed");
        assert_eq!(fs::read_to_string(addons.join("Baganator").join("keep.txt")).unwrap(), "third-party");

        // 2. Older installer files in Downloads were deleted; current SFX & unrelated files remain intact
        assert!(!old_exe_ver.exists(), "Old versioned SFX removed");
        assert!(!old_exe_dup.exists(), "Duplicate (1) SFX removed");
        assert!(!old_zip.exists(), "Old Windows ZIP removed");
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
}
