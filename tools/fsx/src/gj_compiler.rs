use anyhow::{bail, Context, Result};
use mlua::{ChunkMode, HookTriggers, Lua, LuaOptions, StdLib, Table, Value, VmState};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs;
use std::io::{Cursor, Read};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};
use zip::ZipArchive;

const SHARD_SIZE: usize = 450;
const MAX_ZIP_ENTRY_BYTES: u64 = 24 * 1024 * 1024;
const MAX_ARCHIVE_TOTAL_BYTES: u64 = 512 * 1024 * 1024;
const SANDBOX_MAX_INSTRUCTIONS: u64 = 500_000_000;
const SANDBOX_MAX_WALL_SECS: u64 = 30;

fn is_safe_lua_ident(s: &str) -> bool {
    if s.is_empty() {
        return false;
    }
    let mut chars = s.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if !(first.is_ascii_alphabetic() || first == '_') {
        return false;
    }
    if !chars.all(|c| c.is_ascii_alphanumeric() || c == '_') {
        return false;
    }
    !matches!(
        s,
        "and"
            | "break"
            | "do"
            | "else"
            | "elseif"
            | "end"
            | "false"
            | "for"
            | "function"
            | "if"
            | "in"
            | "local"
            | "nil"
            | "not"
            | "or"
            | "repeat"
            | "return"
            | "then"
            | "true"
            | "until"
            | "while"
    )
}

fn is_safe_rel_zip_path(rel: &str) -> bool {
    if rel.is_empty() || rel.starts_with('/') || rel.contains('\\') || rel.contains(':') || rel.contains('\0') {
        return false;
    }
    let p = Path::new(rel);
    let mut has_component = false;
    for comp in p.components() {
        match comp {
            Component::Normal(seg) => {
                if seg.is_empty() {
                    return false;
                }
                has_component = true;
            }
            _ => return false,
        }
    }
    has_component
}

#[derive(Debug, Serialize)]
struct GjPackProvenance {
    addon_name: String,
    pack_id: String,
    title: String,
    source_files: Vec<String>,
    input_count: usize,
    output_count: usize,
    skipped_count: usize,
    shards: usize,
    output_sha256: String,
}

#[derive(Debug, Serialize)]
struct GjBuildManifest {
    generator: String,
    source_zip: String,
    source_zip_sha256: String,
    packs: Vec<GjPackProvenance>,
}

fn sha256_bytes(bytes: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(bytes);
    format!("{:x}", h.finalize())
}

fn lua_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for ch in s.chars() {
        match ch {
            '\\' => out.push_str("\\\\"),
            '"' => out.push_str("\\\""),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{2013}' | '\u{2014}' => out.push('-'),
            c if (c as u32) < 0x20 => {}
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

fn extract_training_prices_rows(src: &str) -> (usize, usize, Vec<String>) {
    const CLASSES: [&str; 9] = [
        "DRUID", "HUNTER", "MAGE", "PALADIN", "PRIEST", "ROGUE", "SHAMAN", "WARLOCK", "WARRIOR",
    ];
    let mut cur_class: Option<&'static str> = None;
    let mut inp = 0usize;
    let mut skip = 0usize;
    let mut dedup: std::collections::BTreeMap<(&'static str, u32), (u32, u64)> = std::collections::BTreeMap::new();

    for raw_line in src.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with("--") {
            continue;
        }
        if let Some(eq_pos) = line.find('=') {
            let lhs = line[..eq_pos].trim();
            let rhs = line[eq_pos + 1..].trim();
            if rhs.starts_with('{') {
                if let Some(&cls) = CLASSES.iter().find(|&&c| c == lhs) {
                    cur_class = Some(cls);
                    continue;
                }
            }
        }
        let Some(cls) = cur_class else { continue };
        if line == "}," || line == "}" {
            cur_class = None;
            continue;
        }
        if !line.starts_with('{') {
            continue;
        }
        inp += 1;
        let body = line.trim_start_matches('{');
        let body = body.trim_end_matches(',').trim_end();
        let body = body.strip_suffix('}').unwrap_or(body);
        let mut parts = body.split(',');
        let sid_ok = parts.next().and_then(|s| s.trim().trim_end_matches('}').parse::<u32>().ok());
        let lv_ok = parts.next().and_then(|s| s.trim().trim_end_matches('}').parse::<u32>().ok());
        let cost_ok = parts.next().and_then(|s| s.trim().trim_end_matches('}').parse::<u64>().ok());
        match (sid_ok, lv_ok, cost_ok) {
            (Some(sid), Some(lv), Some(cost)) if sid > 0 && (1..=60).contains(&lv) && cost > 0 => {
                dedup.entry((cls, sid)).or_insert((lv, cost));
            }
            _ => {
                skip += 1;
            }
        }
    }

    let mut ordered: Vec<(&'static str, u32, u32, u64)> = dedup
        .into_iter()
        .map(|((cls, sid), (lv, cost))| (cls, lv, sid, cost))
        .collect();
    ordered.sort_by_key(|&(cls, lv, sid, _)| (cls, lv, sid));

    let rows = ordered
        .into_iter()
        .map(|(cls, lv, sid, cost)| {
            format!("{{class=\"{cls}\",costCopper={cost},level={lv},spellID={sid}}}")
        })
        .collect();
    (inp, skip, rows)
}

fn read_zip_lua<R: Read + std::io::Seek>(
    archive: &mut ZipArchive<R>,
    exact_path: &str,
) -> Result<Option<String>> {
    if !is_safe_rel_zip_path(exact_path) {
        bail!("Unsafe zip path rejected: {exact_path}");
    }
    let mut found_idx = None;
    for i in 0..archive.len() {
        let e = archive
            .by_index(i)
            .with_context(|| format!("Failed inspecting ZIP entry #{i}"))?;
        if e.name() == exact_path {
            if e.is_symlink() {
                bail!("Symlink rejected in ZIP entry: {exact_path}");
            }
            if e.size() > MAX_ZIP_ENTRY_BYTES {
                bail!(
                    "ZIP entry exceeds safety cap ({} > {} bytes): {}",
                    e.size(),
                    MAX_ZIP_ENTRY_BYTES,
                    exact_path
                );
            }
            found_idx = Some(i);
            break;
        }
    }
    let Some(i) = found_idx else {
        return Ok(None);
    };
    let entry = archive.by_index(i)?;
    let mut buf = Vec::new();
    let mut limited = entry.take(MAX_ZIP_ENTRY_BYTES + 1);
    limited
        .read_to_end(&mut buf)
        .with_context(|| format!("Failed reading {exact_path}"))?;
    if buf.len() as u64 > MAX_ZIP_ENTRY_BYTES {
        bail!("ZIP entry decompressed past safety cap: {exact_path}");
    }
    if buf.starts_with(&[0x1b]) {
        bail!("Binary Lua bytecode rejected in ZIP entry: {exact_path}");
    }
    let s = String::from_utf8(buf)
        .with_context(|| format!("Non-UTF-8 Lua file in ZIP: {exact_path}"))?;
    Ok(Some(s.trim_start_matches('\u{feff}').to_string()))
}

fn create_sandboxed_lua() -> Result<Lua> {
    create_sandboxed_lua_with_limit(SANDBOX_MAX_INSTRUCTIONS)
}

fn create_sandboxed_lua_with_limit(insn_limit: u64) -> Result<Lua> {
    let lua = Lua::new_with(
        StdLib::TABLE | StdLib::STRING | StdLib::MATH,
        LuaOptions::default(),
    )
    .map_err(|e| anyhow::anyhow!("Failed to create sandboxed Lua VM: {e}"))?;
    lua.set_memory_limit(256 * 1024 * 1024)
        .map_err(|e| anyhow::anyhow!("Failed to enforce sandbox memory limit: {e}"))?;

    let insn_counter = Arc::new(AtomicU64::new(0));
    let counter_clone = Arc::clone(&insn_counter);
    let started_at = Instant::now();
    let max_wall = Duration::from_secs(SANDBOX_MAX_WALL_SECS);
    lua.set_hook(
        HookTriggers::new().every_nth_instruction(100_000),
        move |_lua, _debug| {
            let next = counter_clone.fetch_add(100_000, Ordering::Relaxed) + 100_000;
            if next > insn_limit {
                return Err(mlua::Error::RuntimeError(
                    "Lua sandbox instruction limit exceeded".to_string(),
                ));
            }
            if started_at.elapsed() > max_wall {
                return Err(mlua::Error::RuntimeError(
                    "Lua sandbox wall-clock timeout exceeded".to_string(),
                ));
            }
            Ok(VmState::Continue)
        },
    );

    let g = lua.globals();
    for banned in [
        "dofile",
        "loadfile",
        "load",
        "loadstring",
        "require",
        "collectgarbage",
        "coroutine",
        "debug",
    ] {
        g.set(banned, Value::Nil)
            .map_err(|e| anyhow::anyhow!("Failed stripping global '{banned}': {e}"))?;
    }

    lua.load(
        r#"
        GJCompanion = {
            Dungeons = {},
            DungeonInfo = {},
            Quests = {},
            QuestFinishLocations = {},
            PublicDungeonLoot = {},
            PublicDungeonItems = {},
            PublicDungeonExtras = {},
            PlayLootEvidence = {},
            DungeonEntranceData4110 = {},
            DungeonPrerequisites = {},
            DungeonInside = {},
            ClassQuestWalkthrough434 = {},
            LazyDungeonRecord5089 = function(t) return t end,
        }
        "#,
    )
    .set_mode(ChunkMode::Text)
    .exec()
    .map_err(|e| anyhow::anyhow!("Sandbox init failed: {e}"))?;
    Ok(lua)
}

fn exec_zip_lua_patched<R: Read + std::io::Seek>(
    lua: &Lua,
    archive: &mut ZipArchive<R>,
    path: &str,
    required: bool,
    loaded_sources: &mut Vec<String>,
    replacements: &[(&str, &str)],
) -> Result<bool> {
    if let Some(mut src) = read_zip_lua(archive, path)? {
        for (from, to) in replacements {
            if !src.contains(from) {
                if required {
                    bail!("Required patch anchor '{from}' not found in {path}");
                }
                return Ok(false);
            }
            src = src.replacen(from, to, 1);
        }
        let res = lua.load(&src).set_name(path).set_mode(ChunkMode::Text).exec();
        if let Err(e) = res {
            if required {
                bail!("Sandboxed execution error in required {path}: {e}");
            }
            return Ok(false);
        }
        loaded_sources.push(path.to_string());
        Ok(true)
    } else if required {
        bail!("Required GodJohnson source file missing from ZIP: {path}");
    } else {
        Ok(false)
    }
}

fn exec_zip_lua<R: Read + std::io::Seek>(
    lua: &Lua,
    archive: &mut ZipArchive<R>,
    path: &str,
    required: bool,
    loaded_sources: &mut Vec<String>,
) -> Result<bool> {
    exec_zip_lua_patched(lua, archive, path, required, loaded_sources, &[])
}

fn exec_zip_lua_prefix<R: Read + std::io::Seek>(
    lua: &Lua,
    archive: &mut ZipArchive<R>,
    path: &str,
    stop_before: &str,
    required: bool,
    loaded_sources: &mut Vec<String>,
) -> Result<bool> {
    if let Some(src) = read_zip_lua(archive, path)? {
        let Some(pos) = src.find(stop_before) else {
            if required {
                bail!("Required marker '{stop_before}' not found in {path}");
            }
            return Ok(false);
        };
        let prefix = &src[..pos];
        let res = lua.load(prefix).set_name(path).set_mode(ChunkMode::Text).exec();
        if let Err(e) = res {
            if required {
                bail!("Sandboxed execution error in required prefix of {path}: {e}");
            }
            return Ok(false);
        }
        loaded_sources.push(path.to_string());
        Ok(true)
    } else if required {
        bail!("Required GodJohnson source file missing from ZIP: {path}");
    } else {
        Ok(false)
    }
}

fn serialize_lua_entry(tbl: &Table) -> Result<String> {
    let mut kv: BTreeMap<String, String> = BTreeMap::new();
    for pair in tbl.pairs::<Value, Value>() {
        let (k, v) = pair.map_err(|e| anyhow::anyhow!("{e}"))?;
        let key = match k {
            Value::String(s) => s.to_str().map_err(|e| anyhow::anyhow!("{e}"))?.to_string(),
            _ => continue,
        };
        if !is_safe_lua_ident(&key) {
            bail!("Unsafe Lua table key rejected during serialization: {key}");
        }
        let rendered = match v {
            Value::String(s) => {
                let st = s.to_str().map_err(|e| anyhow::anyhow!("{e}"))?;
                if st.is_empty() {
                    continue;
                }
                lua_escape(&st)
            }
            Value::Integer(n) => n.to_string(),
            Value::Number(f) => {
                if !f.is_finite() {
                    continue;
                }
                if (f - f.round()).abs() < 1e-6 && f.abs() < 1e12 {
                    format!("{}", f.round() as i64)
                } else {
                    format!("{f:.4}")
                }
            }
            Value::Boolean(b) => if b { "true" } else { "false" }.to_string(),
            _ => continue,
        };
        kv.insert(key, rendered);
    }
    let mut parts = Vec::with_capacity(kv.len());
    for (k, v) in kv {
        parts.push(format!("{k}={v}"));
    }
    Ok(format!("{{{}}}", parts.join(",")))
}

struct StagedAddon {
    stage_dir: PathBuf,
    target_dir: PathBuf,
    prev_dir: PathBuf,
}

fn parse_toc_version(toc_path: &Path) -> Result<String> {
    let content = fs::read_to_string(toc_path)
        .with_context(|| format!("Cannot read TOC file: {}", toc_path.display()))?;
    for line in content.lines() {
        if let Some(rest) = line.trim().strip_prefix("## Version:") {
            let ver = rest.trim();
            if !ver.is_empty() {
                return Ok(ver.to_string());
            }
        }
    }
    bail!("Missing or empty '## Version:' header in {}", toc_path.display())
}

fn read_core_toc_version(v2_root: &Path) -> Result<String> {
    parse_toc_version(&v2_root.join("ForeverSuite").join("ForeverSuite.toc"))
}

fn stage_lod_addon(
    v2_root: &Path,
    addon_name: &str,
    toc_title: &str,
    toc_notes: &str,
    packs_data: Vec<(String, String, String, Vec<String>, usize, usize, Vec<String>)>,
) -> Result<(StagedAddon, Vec<GjPackProvenance>)> {
    let target_dir = v2_root.join(addon_name);
    let pid = std::process::id();
    let stage_dir = v2_root.join(format!(".{addon_name}.stage.{pid}"));
    let prev_dir = v2_root.join(format!(".{addon_name}.prev.{pid}"));
    if stage_dir.exists() {
        fs::remove_dir_all(&stage_dir)?;
    }
    fs::create_dir_all(&stage_dir)?;

    let mut toc_files: Vec<String> = Vec::new();
    let mut prov_out: Vec<GjPackProvenance> = Vec::new();

    for (pack_id, title, category, sources, input_count, skipped_count, serialized_entries) in packs_data {
        let output_count = serialized_entries.len();
        if output_count == 0 {
            let _ = fs::remove_dir_all(&stage_dir);
            bail!("Refusing to emit empty LoD pack '{pack_id}' in {addon_name} (input={input_count}, skipped={skipped_count})");
        }
        let total_shards = (output_count + SHARD_SIZE - 1) / SHARD_SIZE;
        let mut combined_hasher = Sha256::new();

        for shard_idx in 0..total_shards {
            let start = shard_idx * SHARD_SIZE;
            let end = std::cmp::min(output_count, start + SHARD_SIZE);
            let slice = &serialized_entries[start..end];

            let file_name = format!("Pack_{pack_id}_{:02}.lua", shard_idx + 1);
            let mut body = String::with_capacity(slice.len() * 140 + 256);
            body.push_str(&format!(
                "-- Auto-generated LoadOnDemand shard ({}/{}) by fsx data compile-gj\n",
                shard_idx + 1,
                total_shards
            ));
            body.push_str(&format!(
                "ForeverSuite_RegisterPack({}, 2, {{ title = {}, category = {}, source = \"Extracted from Local GodJohnson Backup\", license = \"Personal-Local-Only\" }}, {}, {}, {{\n",
                lua_escape(&pack_id),
                lua_escape(&title),
                lua_escape(&category),
                shard_idx + 1,
                total_shards
            ));
            for entry in slice {
                body.push_str(entry);
                body.push_str(",\n");
            }
            body.push_str("})\n");

            if body.contains("GJCompanion") || body.contains("GodJohnsonGoldBorder") {
                let _ = fs::remove_dir_all(&stage_dir);
                bail!("Forbidden legacy token leaked into {addon_name}/{file_name}");
            }
            if body.contains("table: 0x") || body.contains("function: 0x") {
                let _ = fs::remove_dir_all(&stage_dir);
                bail!("Corrupted Lua memory address leaked into {addon_name}/{file_name}");
            }
            full_moon::parse(&body).map_err(|errs| {
                let _ = fs::remove_dir_all(&stage_dir);
                anyhow::anyhow!("Generated Lua syntax error in {addon_name}/{file_name}: {errs:?}")
            })?;

            combined_hasher.update(body.as_bytes());
            fs::write(stage_dir.join(&file_name), body.as_bytes())?;
            toc_files.push(file_name);
        }

        prov_out.push(GjPackProvenance {
            addon_name: addon_name.to_string(),
            pack_id,
            title,
            source_files: sources,
            input_count,
            output_count,
            skipped_count,
            shards: total_shards,
            output_sha256: format!("{:x}", combined_hasher.finalize()),
        });
    }

    if addon_name == "ForeverSuite_Data_Dungeon" {
        for (manual_file, required_packs) in [
            (
                "Pack_raid_t1_forever_01.lua",
                &["raid_t1_bosses", "raid_t1_dungeons", "raid_t1_entrances"][..],
            ),
            ("Pack_raid_t1_overrides.lua", &["raid_t1_overrides"][..]),
        ] {
            let src_manual = target_dir.join(manual_file);
            if src_manual.is_file() {
                let manual_src = fs::read_to_string(&src_manual)
                    .with_context(|| format!("Failed to read manual T1 pack: {}", src_manual.display()))?;
                full_moon::parse(&manual_src)
                    .map_err(|e| anyhow::anyhow!("Invalid Lua syntax in manual T1 pack {manual_file}: {e:?}"))?;
                if !manual_src.contains("ForeverSuite_RegisterPack(") {
                    bail!("Fail-closed: manual T1 pack {manual_file} missing ForeverSuite_RegisterPack call");
                }
                for req_pid in required_packs {
                    let q1 = format!("\"{req_pid}\"");
                    let q2 = format!("'{req_pid}'");
                    if !manual_src.contains(&q1) && !manual_src.contains(&q2) {
                        bail!("Fail-closed: manual T1 pack {manual_file} missing required pack_id '{req_pid}'");
                    }
                }
                fs::copy(&src_manual, stage_dir.join(manual_file))?;
                toc_files.push(manual_file.to_string());
            }
        }
    }

    let toc_ver = read_core_toc_version(v2_root)?;
    let mut toc = format!(
        "## Interface: 16001, 120105\n\
## Title: |cffd4af37Forever|rSuite · {toc_title} (LoD)\n\
## Notes: {toc_notes}\n\
## Author: Youngseo Cho (Derived from local personal archive)\n\
## Version: {toc_ver}\n\
## LoadOnDemand: 1\n\
## Dependencies: ForeverSuite\n\n"
    );
    for f in &toc_files {
        toc.push_str(f);
        toc.push('\n');
    }
    fs::write(stage_dir.join(format!("{addon_name}.toc")), toc.as_bytes())?;

    Ok((
        StagedAddon {
            stage_dir,
            target_dir,
            prev_dir,
        },
        prov_out,
    ))
}

struct StagedFile {
    stage_path: PathBuf,
    target_path: PathBuf,
    prev_path: PathBuf,
}

fn commit_staged_generation(staged_addons: Vec<StagedAddon>, staged_files: Vec<StagedFile>) -> Result<()> {
    let mut swapped_addons: Vec<(StagedAddon, bool)> = Vec::new();
    let mut swapped_files: Vec<(StagedFile, bool)> = Vec::new();

    let res: Result<()> = (|| {
        for s in staged_addons {
            if s.prev_dir.exists() {
                fs::remove_dir_all(&s.prev_dir)?;
            }
            let had_prev = s.target_dir.exists();
            if had_prev {
                fs::rename(&s.target_dir, &s.prev_dir)?;
            }
            if let Err(e) = fs::rename(&s.stage_dir, &s.target_dir) {
                if had_prev {
                    let _ = fs::rename(&s.prev_dir, &s.target_dir);
                }
                let _ = fs::remove_dir_all(&s.stage_dir);
                return Err(e.into());
            }
            swapped_addons.push((s, had_prev));
        }
        for sf in staged_files {
            if sf.prev_path.exists() {
                fs::remove_file(&sf.prev_path)?;
            }
            let had_prev = sf.target_path.exists();
            if had_prev {
                fs::rename(&sf.target_path, &sf.prev_path)?;
            }
            if let Err(e) = fs::rename(&sf.stage_path, &sf.target_path) {
                if had_prev {
                    let _ = fs::rename(&sf.prev_path, &sf.target_path);
                }
                let _ = fs::remove_file(&sf.stage_path);
                return Err(e.into());
            }
            swapped_files.push((sf, had_prev));
        }
        Ok(())
    })();

    if let Err(err) = res {
        let mut rollback_errs: Vec<String> = Vec::new();
        for (sf, had_prev) in swapped_files.into_iter().rev() {
            if sf.target_path.exists() {
                if let Err(e) = fs::remove_file(&sf.target_path) {
                    rollback_errs.push(format!("remove {}: {e}", sf.target_path.display()));
                }
            }
            if had_prev {
                if let Err(e) = fs::rename(&sf.prev_path, &sf.target_path) {
                    rollback_errs.push(format!("restore {}: {e}", sf.target_path.display()));
                }
            }
        }
        for (s, had_prev) in swapped_addons.into_iter().rev() {
            if s.target_dir.exists() {
                if let Err(e) = fs::remove_dir_all(&s.target_dir) {
                    rollback_errs.push(format!("remove {}: {e}", s.target_dir.display()));
                }
            }
            if had_prev {
                if let Err(e) = fs::rename(&s.prev_dir, &s.target_dir) {
                    rollback_errs.push(format!("restore {}: {e}", s.target_dir.display()));
                }
            }
        }
        if !rollback_errs.is_empty() {
            bail!("{err}; rollback errors: {}", rollback_errs.join(" | "));
        }
        return Err(err);
    }

    for (sf, had_prev) in swapped_files {
        if had_prev {
            let _ = fs::remove_file(&sf.prev_path);
        }
    }
    for (s, had_prev) in swapped_addons {
        if had_prev {
            let _ = fs::remove_dir_all(&s.prev_dir);
        }
    }
    Ok(())
}

/// Whitespace-resilient detector/patcher for lazy-loaded `C.DungeonLootDetails4201 = setmetatable(...)` (P2-14).
fn patch_lazy_loot_4201_source(loot_src: &str) -> Result<String> {
    // Find all occurrences of `setmetatable` followed by optional whitespace and `(`
    let bytes = loot_src.as_bytes();
    let needle = b"setmetatable";
    let mut setmeta_positions = Vec::new();
    let mut i = 0usize;
    while i + needle.len() <= bytes.len() {
        if &bytes[i..i + needle.len()] == needle {
            let before_ok = i == 0 || !(bytes[i - 1].is_ascii_alphanumeric() || bytes[i - 1] == b'_');
            let mut j = i + needle.len();
            while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                j += 1;
            }
            if before_ok && j < bytes.len() && bytes[j] == b'(' {
                setmeta_positions.push(i);
            }
            i += needle.len();
        } else {
            i += 1;
        }
    }
    if setmeta_positions.is_empty() {
        return Ok(loot_src.to_string());
    }
    let mut anchor_starts = Vec::new();
    for pos in &setmeta_positions {
        let prefix = &loot_src[..*pos];
        let trimmed = prefix.trim_end();
        if let Some(before_eq) = trimmed.strip_suffix('=') {
            let lhs = before_eq.trim_end();
            // Match `C.DungeonLootDetails4201` allowing optional whitespace around `.`
            let mut segs = lhs.rsplitn(2, '.');
            let rhs_field = segs.next().unwrap_or("").trim();
            let lhs_rest = segs.next().unwrap_or("").trim_end();
            let obj_ident = lhs_rest
                .rsplit(|c: char| !(c.is_ascii_alphanumeric() || c == '_'))
                .next()
                .unwrap_or("");
            if rhs_field == "DungeonLootDetails4201" && (obj_ident == "C" || obj_ident == "GJCompanion") {
                let start_idx = lhs_rest.len() - obj_ident.len();
                anchor_starts.push((start_idx, obj_ident.to_string()));
            }
        }
    }
    if anchor_starts.len() != 1 {
        bail!(
            "Lazy DungeonLootDetails4201 format drifted: found {} setmetatable calls and {} expected anchors",
            setmeta_positions.len(),
            anchor_starts.len()
        );
    }
    let (idx, obj_ident) = &anchor_starts[0];
    let mut patched = String::with_capacity(loot_src.len() + 48);
    patched.push_str(&loot_src[..*idx]);
    patched.push_str(&format!("{obj_ident}.__FS_LootBuckets4201=buckets; "));
    patched.push_str(&loot_src[*idx..]);
    Ok(patched)
}

fn collect_entries_from_lua(lua: &Lua, extractor_script: &str) -> Result<(usize, usize, Vec<String>)> {
    let res: Table = lua
        .load(extractor_script)
        .set_mode(ChunkMode::Text)
        .eval()
        .map_err(|e| anyhow::anyhow!("Extractor Lua failed: {e}"))?;
    let input_count: usize = res.get("input").unwrap_or(0);
    let skipped_count: usize = res.get("skipped").unwrap_or(0);
    let rows: Table = res
        .get("rows")
        .map_err(|e| anyhow::anyhow!("Missing rows table: {e}"))?;
    let mut out = Vec::new();
    for item in rows.sequence_values::<Table>() {
        let t = item.map_err(|e| anyhow::anyhow!("{e}"))?;
        out.push(serialize_lua_entry(&t)?);
    }
    Ok((input_count, skipped_count, out))
}

pub fn compile_gj_lod_packs(zip_path: &Path, v2_root: &Path) -> Result<()> {
    let raw_zip = fs::read(zip_path)
        .with_context(|| format!("Failed to read ZIP: {}", zip_path.display()))?;
    let zip_sha = sha256_bytes(&raw_zip);

    let mut archive = ZipArchive::new(Cursor::new(&raw_zip))
        .with_context(|| format!("Invalid ZIP archive: {}", zip_path.display()))?;
    let mut all_prov: Vec<GjPackProvenance> = Vec::new();
    let mut staged_addons: Vec<StagedAddon> = Vec::new();
    let mut referenced_item_rows: Vec<String> = Vec::new();
    let mut dungeon_turnin_route_rows: Vec<String> = Vec::new();
    let mut bis_dungeon_loot_rows: Vec<String> = Vec::new();
    let mut bis_dungeon_quest_reward_rows: Vec<String> = Vec::new();
    let mut bis_prof_rows: Vec<String> = Vec::new();
    let mut bis_reward_rows: Vec<String> = Vec::new();

    let stage_res: Result<()> = (|| {
        // ---------------------------------------------------------------------
        // 1. ForeverSuite_Data_Dungeon (dungeons + dungeon_bosses + dungeon_quests + dungeon_loot)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonExtra.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonAlliance.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonPlayEvidence.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonGuideData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonGnomeregan.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonWetlands.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonReferenceUpdate.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonBlueleaf.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonMaps.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonBossPins.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonLevel60Maps4130.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonPublicReference.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonReferenceRefresh438.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonDalaran468.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonDalaranMaps468.lua", false, &mut src)?;
            // Execute only the pure data-initialization prefix of DungeonBrowser.lua
            // (builds C.DungeonInfo for all 15 low-to-mid-level dungeons and merges PublicDungeonLoot + PlayLootEvidence)
            exec_zip_lua_prefix(
                &lua,
                &mut archive,
                "GodJohnsonGoldBorder/DungeonBrowser.lua",
                "\nlocal function DB()",
                true,
                &mut src,
            )?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonEntranceData4110.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassSetUpgradeData348.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonLevel60Data4130.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonEntranceAuditData351.lua", false, &mut src)?;
            {
                let loot_path = "GodJohnsonGoldBorder/DungeonLootDetails4201.lua";
                let loot_src = read_zip_lua(&mut archive, loot_path)?
                    .ok_or_else(|| anyhow::anyhow!("Required GodJohnson source file missing from ZIP: {loot_path}"))?;
                let patched_src = patch_lazy_loot_4201_source(&loot_src)?;
                lua.load(&patched_src)
                    .set_name(loot_path)
                    .set_mode(ChunkMode::Text)
                    .exec()
                    .map_err(|e| anyhow::anyhow!("Sandboxed execution error in required {loot_path}: {e}"))?;
                src.push(loot_path.to_string());
            }
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/Dungeon196Data.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonLegacyEncounters196.lua", true, &mut src)?;
            exec_zip_lua_patched(
                &lua,
                &mut archive,
                "GodJohnsonGoldBorder/DungeonLootRelease196.lua",
                true,
                &mut src,
                &[("function C.DungeonReleaseItem196(id)", "C.DungeonReleasePacked196=packed\nfunction C.DungeonReleaseItem196(id)")],
            )?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonLootCoverage218.lua", true, &mut src)?;
            // UI-only map presentation files are intentionally omitted from the headless compiler;
            // ensure mapPages exists so DungeonSources221 can append Forever interior pages cleanly.
            lua.load("for _, d in ipairs(GJCompanion.DungeonInfo or {}) do d.mapPages = d.mapPages or {} end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("DungeonInfo mapPages init failed: {e}"))?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonSources221.lua", true, &mut src)?;
            // Fail-closed compiler invariant: every dungeon in C.DungeonInfo must have bosses populated
            // (guards against future GodJohnson TOC drift silently dropping low-level/Forever dungeons).
            lua.load(
                r#"
                local C = GJCompanion
                if type(C.DungeonInfo) ~= "table" or #C.DungeonInfo < 30 then
                    error("Fail-closed invariant: C.DungeonInfo underpopulated (" .. tostring(type(C.DungeonInfo) == "table" and #C.DungeonInfo or 0) .. ")")
                end
                local empty = {}
                for _, d in ipairs(C.DungeonInfo) do
                    if type(d) == "table" and type(d.name) == "string" and (type(d.bosses) ~= "table" or #d.bosses == 0) then
                        empty[#empty+1] = d.name .. "(" .. tostring(d.instance or "?") .. ")"
                    end
                end
                if #empty > 0 then
                    error("Fail-closed invariant: dungeons with 0 bosses detected (possible TOC drift): " .. table.concat(empty, ", "))
                end
                "#,
            )
            .set_mode(ChunkMode::Text)
            .exec()
            .map_err(|e| anyhow::anyhow!("Dungeon compilation invariant failed: {e}"))?;
            lua.load("for _, d in ipairs(GJCompanion.Dungeons or {}) do if d.instance == nil then d.instance = d.key or d.name end end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("DungeonData normalization failed: {e}"))?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapTransportData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonInterior219.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonBossRouteData223.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonKrolSteps259.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonOtherSteps259.lua", false, &mut src)?;
            lua.load("GJCompanion.Quests = GJCompanion.Quests or {}; GJCompanion.QuestFinishLocations = GJCompanion.QuestFinishLocations or {}; GJCompanion.DungeonPrerequisites = GJCompanion.DungeonPrerequisites or {}; GJCompanion.DungeonInside = GJCompanion.DungeonInside or {}")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("Dungeon readiness table init failed: {e}"))?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonQuestReadiness196.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapServiceNPCData.lua", false, &mut src)?;
            exec_zip_lua_patched(
                &lua,
                &mut archive,
                "GodJohnsonGoldBorder/DungeonPortrait221.lua",
                false,
                &mut src,
                &[("local appearances={", "GJCompanion.DungeonPortraits221={")],
            )?;

            let (d_in, d_skip, d_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local byKey, byInst, byTitle = {}, {}, {}
                local entByInst = {}
                for inst, ed in pairs(C.DungeonEntranceData4110 or {}) do
                    if type(ed) == "table" and type(ed.points) == "table" and ed.points[1] then
                        entByInst[inst] = ed
                    end
                end
                for _, er in ipairs(C.MapEntranceRows or {}) do
                    if type(er) == "table" and er[4] and not entByInst[er[4]] then
                        entByInst[er[4]] = { points = { { mapID = er[1], x = er[2], y = er[3], label = "던전 입구" } } }
                    end
                end
                local function normCoord(x, y)
                    if type(x) ~= "number" or type(y) ~= "number" then return nil, nil end
                    if x > 1 or y > 1 then return x / 100.0, y / 100.0 end
                    return x, y
                end
                local function cleanLevels(lv)
                    local s = tostring(lv or "")
                    s = string.gsub(s, "%s*·%s*클래식 참고", "")
                    s = string.gsub(s, "^%s+", "")
                    s = string.gsub(s, "%s+$", "")
                    return s
                end
                local function trimTrailDot(s)
                    while true do
                        local trimmed = string.gsub(s, "%s+$", "")
                        if #trimmed >= 2 and string.sub(trimmed, -2) == "·" then
                            s = string.sub(trimmed, 1, -3)
                        else
                            return trimmed
                        end
                    end
                end
                local function cleanZone(z, entNote, region, pSize)
                    local s = tostring(z or "")
                    if type(entNote) == "string" and entNote ~= "" then
                        local pos = string.find(s, entNote, 1, true)
                        if pos then
                            s = trimTrailDot(string.sub(s, 1, pos - 1))
                        end
                    end
                    if s == "" and type(region) == "string" and region ~= "" then
                        s = region .. (type(pSize) == "number" and pSize > 0 and (" · " .. tostring(pSize) .. "인") or "")
                    end
                    return s
                end
                local function isNumericKey(k)
                    return type(k) == "string" and string.match(k, "^%d+$") ~= nil
                end
                local function addDungeon(d, fallbackKey)
                    if type(d) ~= "table" or type(d.name) ~= "string" or d.name == "" then skip = skip + 1; return end
                    local key = tostring(d.key or fallbackKey or d.instance or d.name)
                    local inst = (type(d.instance) == "number") and d.instance or 0
                    local hasExplicitPartySize = type(d.partySize) == "number" and d.partySize > 0
                    local pSize = hasExplicitPartySize and d.partySize or (d.isRaid and 40 or 5)
                    local qCount = type(d.quests) == "table" and #d.quests or 0
                    local bCount = type(d.bosses) == "table" and #d.bosses or 0
                    local lvClean = cleanLevels(d.levels)
                    local ed = (inst > 0) and entByInst[inst] or nil
                    local entNote = ""
                    local mapID, nx, ny = nil, nil, nil
                    if ed and ed.points and ed.points[1] then
                        local pt = ed.points[1]
                        local tx, ty = normCoord(pt.x, pt.y)
                        if type(pt.mapID) == "number" and tx and ty and tx >= 0 and tx <= 1 and ty >= 0 and ty <= 1 then
                            mapID, nx, ny = pt.mapID, tx, ty
                            entNote = tostring(ed.instructions or pt.description or pt.label or "")
                        end
                    end
                    local rawZone = tostring(d.intro or d.region or d.levels or "")
                    local zoneClean = cleanZone(rawZone, entNote, d.region, pSize)
                    local existing = byKey[key] or (inst > 0 and byInst[inst]) or nil
                    if not existing then
                        local byT = byTitle[d.name]
                        if byT and (inst == 0 or (byT.instance or 0) == 0 or byT.instance == inst) then
                            existing = byT
                        end
                    end
                    if existing then
                        if isNumericKey(existing.id) and (not isNumericKey(key)) then
                            existing.id = key
                        end
                        if inst > 0 and (existing.instance == 0 or existing.instance == nil) then
                            existing.instance = inst
                            byInst[inst] = existing
                        end
                        if bCount > (existing.bossCount or 0) then existing.bossCount = bCount end
                        if qCount > (existing.questCount or 0) then existing.questCount = qCount end
                        if d.isRaid == true or key == "barrow_deeps" or key == "hyjal_summit" then existing.isRaid = true end
                        if hasExplicitPartySize then
                            existing.partySize = d.partySize
                        end
                        if lvClean ~= "" and (existing.levels == "" or #lvClean < #existing.levels) then
                            existing.levels = lvClean
                        end
                        if type(d.route) == "string" and #d.route > #(existing.note or "") then
                            existing.note = d.route
                        end
                        if zoneClean ~= "" and (existing.zone == "" or (#existing.zone > 60 and #zoneClean < #existing.zone)) then
                            existing.zone = zoneClean
                        end
                        if mapID and not existing.mapID then
                            existing.mapID = mapID; existing.x = nx; existing.y = ny
                        end
                        if entNote ~= "" and (not existing.entranceNote or existing.entranceNote == "" or existing.entranceNote == "던전 입구") then
                            existing.entranceNote = entNote
                        end
                        byKey[key] = existing
                        return
                    end
                    local row = {
                        id = key,
                        instance = inst,
                        title = d.name,
                        levels = lvClean,
                        faction = tostring(d.guideFaction or d.faction or "Both"),
                        isRaid = (d.isRaid == true) or (key == "barrow_deeps") or (key == "hyjal_summit"),
                        partySize = pSize,
                        zone = zoneClean,
                        note = tostring(d.route or ""),
                        questCount = qCount,
                        bossCount = bCount,
                        category = "dungeon",
                    }
                    if mapID then
                        row.mapID = mapID; row.x = nx; row.y = ny
                        row.entranceNote = entNote
                    end
                    rows[#rows+1] = row
                    byKey[key] = row
                    byTitle[d.name] = row
                    if inst > 0 then byInst[inst] = row end
                end
                for _, d in ipairs(C.Dungeons or {}) do inp = inp + 1; addDungeon(d, nil) end
                for k, d in pairs(C.DungeonInfo or {}) do inp = inp + 1; addDungeon(d, k) end
                for _, row in ipairs(rows) do
                    if row.zone == "" or (row.entranceNote and row.zone == row.entranceNote) then
                        row.zone = tostring(row.partySize or 5) .. "인" .. (row.levels ~= "" and (" · " .. row.levels) or "")
                    end
                end
                table.sort(rows, function(a,b)
                    if tostring(a.title) ~= tostring(b.title) then return tostring(a.title) < tostring(b.title) end
                    return tostring(a.id) < tostring(b.id)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (b_in, b_skip, b_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local seen = {}
                local keyByInst = {}
                for _, d in ipairs(C.Dungeons or {}) do
                    if type(d) == "table" and type(d.instance) == "number" and type(d.key) == "string" and d.key ~= "" then
                        keyByInst[d.instance] = d.key
                    end
                end
                local function scanBosses(d, dKey)
                    if type(d) ~= "table" or type(d.bosses) ~= "table" then return end
                    local dName = tostring(d.name or dKey or "")
                    local inst = type(d.instance) == "number" and d.instance or 0
                    local resolvedKey = tostring(d.key or (inst > 0 and keyByInst[inst]) or dKey or dName)
                    for idx, b in ipairs(d.bosses) do
                        inp = inp + 1
                        if type(b) == "table" and type(b.name) == "string" and b.name ~= "" then
                            local key = dName .. ":" .. b.name
                            if not seen[key] then
                                seen[key] = true
                                local ids, seenId = {}, {}
                                for _, iid in ipairs(b.items or {}) do
                                    if type(iid) == "number" and iid > 0 and not seenId[iid] then
                                        seenId[iid] = true
                                        ids[#ids+1] = tostring(iid)
                                    end
                                end
                                rows[#rows+1] = {
                                    dungeonKey = resolvedKey,
                                    dungeonName = dName,
                                    instance = inst,
                                    order = idx,
                                    title = b.name,
                                    npcID = type(b.npc) == "number" and b.npc or 0,
                                    itemsCsv = table.concat(ids, ","),
                                    itemCount = #ids,
                                    tip = tostring(b.tip or ""),
                                }
                            end
                        else
                            skip = skip + 1
                        end
                    end
                end
                for _, d in ipairs(C.DungeonInfo or {}) do scanBosses(d, d.key or d.instance) end
                for k, d in pairs(C.DungeonInfo or {}) do if type(k) ~= "number" then scanBosses(d, k) end end
                for _, d in ipairs(C.Dungeons or {}) do scanBosses(d, d.key) end
                table.sort(rows, function(a,b)
                    if a.dungeonName ~= b.dungeonName then return a.dungeonName < b.dungeonName end
                    if a.order ~= b.order then return a.order < b.order end
                    return a.title < b.title
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapQuestStartData.lua", false, &mut src)?;
            lua.load("if type(GJCompanion.LoadMapQuestPins) == 'function' then GJCompanion.LoadMapQuestPins() end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("LoadMapQuestPins failed in dungeon_quests: {e}"))?;
            let (q_in, q_skip, q_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local seen = {}
                local prereqs = C.DungeonPrerequisites or {}
                local insides = C.DungeonInside or {}
                local qStartById, qStartList, npcCoordById = {}, {}, {}
                local function addNpcCoord(nid, mid, x, y)
                    if type(nid) ~= "number" or nid <= 0 or type(mid) ~= "number" or mid <= 0 then return end
                    if type(x) ~= "number" or type(y) ~= "number" or x < 0 or x > 1 or y < 0 or y > 1 then return end
                    if mid == 1453 and y < 0.23 then return end
                    npcCoordById[nid] = npcCoordById[nid] or {}
                    local list = npcCoordById[nid][mid]
                    if not list then list = {}; npcCoordById[nid][mid] = list end
                    list[#list + 1] = { x = x, y = y }
                end
                local mapIdsSorted = {}
                for mid in pairs(C.MapQuestStartZones or {}) do
                    if type(mid) == "number" then mapIdsSorted[#mapIdsSorted + 1] = mid end
                end
                table.sort(mapIdsSorted)
                for _, mid in ipairs(mapIdsSorted) do
                    local blob = C.MapQuestStartZones[mid]
                    if type(blob) == "string" then
                        for line in string.gmatch(blob, "[^\r\n]+") do
                            local f = {}
                            local startIdx = 1
                            while true do
                                local sep = string.find(line, "|", startIdx, true)
                                if sep then
                                    f[#f + 1] = string.sub(line, startIdx, sep - 1)
                                    startIdx = sep + 1
                                else
                                    f[#f + 1] = string.sub(line, startIdx)
                                    break
                                end
                            end
                            local qid, rx, ry = tonumber(f[1]), tonumber(f[2]), tonumber(f[3])
                            local npcId = tonumber(f[15])
                            if qid and rx and ry and rx >= 0 and rx <= 10000 and ry >= 0 and ry <= 10000 then
                                local fx, fy = rx / 10000.0, ry / 10000.0
                                qStartById[qid] = qStartById[qid] or {}
                                local list = qStartById[qid][mid]
                                if not list then list = {}; qStartById[qid][mid] = list end
                                list[#list + 1] = { x = fx, y = fy, npcID = npcId }
                                qStartList[qid] = qStartList[qid] or {}
                                qStartList[qid][#qStartList[qid] + 1] = { mapID = mid, x = fx, y = fy, npcID = npcId, npc = f[14] or "" }
                                if npcId and npcId > 0 then
                                    addNpcCoord(npcId, mid, fx, fy)
                                end
                            end
                        end
                    end
                end
                for mid, npcs in pairs(C.MapServiceNPCs or {}) do
                    if type(mid) == "number" and type(npcs) == "table" then
                        for _, sn in ipairs(npcs) do
                            if type(sn) == "table" and type(sn.id) == "number" and type(sn.x) == "number" and type(sn.y) == "number" then
                                local sx, sy = sn.x, sn.y
                                if sx > 1 or sy > 1 then sx, sy = sx / 100.0, sy / 100.0 end
                                addNpcCoord(sn.id, mid, sx, sy)
                            end
                        end
                    end
                end
                local function snapSameMap(refs, lx, ly)
                    if not (refs and #refs > 0) then return lx, ly, false end
                    local bestRef, minD = nil, 999
                    for _, cand in ipairs(refs) do
                        local d = math.sqrt((lx - cand.x) ^ 2 + (ly - cand.y) ^ 2)
                        if d < minD then minD = d; bestRef = cand end
                    end
                    if bestRef and minD > 0.02 then
                        return bestRef.x, bestRef.y, true
                    end
                    return lx, ly, true
                end
                local function pointsAreCompact(list)
                    if not (type(list) == "table" and #list > 0) then return false end
                    for i = 1, #list do
                        local a = list[i]
                        for j = i + 1, #list do
                            local b = list[j]
                            local dx = (b.x or 0) - (a.x or 0)
                            local dy = (b.y or 0) - (a.y or 0)
                            if math.sqrt(dx * dx + dy * dy) > 0.02 then
                                return false
                            end
                        end
                    end
                    return true
                end
                local function pickSingleMapFromList(list, requiredMid)
                    if not (type(list) == "table" and #list > 0) then return nil end
                    local filtered = {}
                    if requiredMid ~= nil then
                        for _, item in ipairs(list) do
                            if item.mapID == requiredMid then filtered[#filtered + 1] = item end
                        end
                    else
                        local firstMid = list[1].mapID
                        for _, item in ipairs(list) do
                            if item.mapID ~= firstMid then return nil end
                            filtered[#filtered + 1] = item
                        end
                    end
                    if #filtered == 0 or not pointsAreCompact(filtered) then return nil end
                    return filtered[1]
                end
                local function pickSingleNpcCoord(nid, requiredMid)
                    local byMap = (type(nid) == "number" and nid > 0) and npcCoordById[nid] or nil
                    if not byMap then return nil end
                    if requiredMid ~= nil then
                        local pts = byMap[requiredMid]
                        if pts and pointsAreCompact(pts) then
                            return { mapID = requiredMid, x = pts[1].x, y = pts[1].y }
                        end
                        return nil
                    end
                    local onlyMid, onlyList = nil, nil
                    for mid, pts in pairs(byMap) do
                        if onlyMid ~= nil then return nil end
                        onlyMid, onlyList = mid, pts
                    end
                    if onlyMid and onlyList and pointsAreCompact(onlyList) then
                        return { mapID = onlyMid, x = onlyList[1].x, y = onlyList[1].y }
                    end
                    return nil
                end
                local function reconcilePoint(pt, qidHint, npcHint, isStart)
                    local npcId = (type(pt) == "table" and (tonumber(pt.npcID) or tonumber(pt.npc))) or (isStart and type(npcHint) == "number" and npcHint) or 0
                    local mid = (type(pt) == "table" and type(pt.mapID) == "number" and pt.mapID > 0) and pt.mapID or nil
                    local lx = (type(pt) == "table" and type(pt.x) == "number") and pt.x or nil
                    local ly = (type(pt) == "table" and type(pt.y) == "number") and pt.y or nil
                    if lx and ly and (lx > 1 or ly > 1) then lx, ly = lx / 100.0, ly / 100.0 end
                    if mid and lx and ly then
                        local matched = false
                        if isStart and qidHint and qStartById[qidHint] and qStartById[qidHint][mid] then
                            lx, ly, matched = snapSameMap(qStartById[qidHint][mid], lx, ly)
                        end
                        if (not matched) and npcId > 0 and npcCoordById[npcId] and npcCoordById[npcId][mid] then
                            lx, ly, matched = snapSameMap(npcCoordById[npcId][mid], lx, ly)
                        end
                        if mid == 1453 and ly < 0.23 then
                            -- Reject un-reconciled Classic 1.12 Stormwind pre-Harbor coordinate (never snap turn-in to starter!)
                            return nil, nil, nil
                        end
                        if lx >= 0 and lx <= 1 and ly >= 0 and ly <= 1 then
                            return mid, lx, ly
                        end
                        return nil, nil, nil
                    end
                    -- Preserve explicit mapID when partial point is provided (never jump to a different map!)
                    if isStart and qidHint then
                        local cand = pickSingleMapFromList(qStartList[qidHint], mid)
                        if cand and not (cand.mapID == 1453 and cand.y < 0.23) then
                            return cand.mapID, cand.x, cand.y
                        end
                    end
                    if npcId > 0 then
                        local cand = pickSingleNpcCoord(npcId, mid)
                        if cand and not (cand.mapID == 1453 and cand.y < 0.23) then
                            return cand.mapID, cand.x, cand.y
                        end
                    end
                    return nil, nil, nil
                end
                local function cleanLandmarkNote(s)
                    if type(s) ~= "string" then return "" end
                    local out = string.gsub(s, "%s*·%s*정확한 좌표 확인 중", "")
                    return string.gsub(out, "^%s*(.-)%s*$", "%1")
                end
                C.__FS_ReconcilePoint = reconcilePoint
                C.__FS_CleanLandmarkNote = cleanLandmarkNote
                C.__FS_QStartList = qStartList
                C.__FS_DungeonByQid = {}
                C.__FS_TurninByQid = {}
                local function recordTurnin(qid, primaryPt, secondaryPt)
                    if type(qid) ~= "number" or qid <= 0 then return nil end
                    for i = 1, 2 do
                        local tiPt = (i == 1) and primaryPt or secondaryPt
                        if type(tiPt) == "table" then
                            local tm, tx, ty = reconcilePoint(tiPt, qid, nil, false)
                            if tm and tx and ty then
                                local tNpc = cleanLandmarkNote(tostring(tiPt.note or ""))
                                if not C.__FS_TurninByQid[qid] then
                                    C.__FS_TurninByQid[qid] = { mapID = tm, x = tx, y = ty, npc = tNpc }
                                end
                                return tm, tx, ty, tNpc
                            end
                        end
                    end
                    return nil
                end
                for _, d in ipairs(C.Dungeons or {}) do
                    local dKey = tostring(d.key or d.name or "")
                    local dName = tostring(d.name or dKey)
                    for _, q in ipairs(d.quests or {}) do
                        inp = inp + 1
                        if type(q) == "table" and type(q.id) == "number" and type(q.name) == "string" then
                            local sk = dKey .. ":" .. tostring(q.id)
                            if not seen[sk] then
                                seen[sk] = true
                                if not C.__FS_DungeonByQid[q.id] then
                                    C.__FS_DungeonByQid[q.id] = dName
                                end
                                local prereqVal = type(prereqs[q.id]) == "number" and prereqs[q.id] or 0
                                if prereqVal == 0 and type(q.any196) == "table" and type(q.any196[1]) == "number" then
                                    prereqVal = q.any196[1]
                                end
                                local isInside = (insides[q.id] == true) or (q.inside196 == true)
                                local npcStr = tostring(q.npc or q.giver196 or "")
                                local row = {
                                    dungeonKey = dKey,
                                    dungeonName = dName,
                                    questID = q.id,
                                    title = q.name,
                                    level = type(q.level) == "number" and q.level or 0,
                                    minLevel = type(q.minLevel) == "number" and q.minLevel or 0,
                                    faction = tostring(q.faction or d.guideFaction or d.faction or "Both"),
                                    npc = npcStr,
                                    objective = tostring(q.objective or ""),
                                    chain = tostring(q.chain or ""),
                                    prereqID = prereqVal,
                                    inside = isInside,
                                }
                                if not isInside then
                                    local sm, sx, sy = reconcilePoint(q.location or q.startLocation, q.id, q.npcID, true)
                                    if sm and sx and sy then
                                        row.mapID = sm; row.x = sx; row.y = sy
                                        row.npc = cleanLandmarkNote(row.npc)
                                    end
                                end
                                local tm, tx, ty, tNpc = recordTurnin(q.id, q.turninLocation, C.QuestFinishLocations and C.QuestFinishLocations[q.id] or nil)
                                if tm and tx and ty then
                                    row.turninMapID = tm; row.turninX = tx; row.turninY = ty
                                    if tNpc and tNpc ~= "" then row.turninNpc = tNpc end
                                end
                                rows[#rows+1] = row
                            end
                        else
                            skip = skip + 1
                        end
                    end
                end
                -- Also capture turn-in locations for breadcrumb/outdoor chain quests kept in C.Quests / C.QuestFinishLocations
                local qAllIds = {}
                for qid in pairs(C.Quests or {}) do if type(qid) == "number" then qAllIds[#qAllIds + 1] = qid end end
                for qid in pairs(C.QuestFinishLocations or {}) do if type(qid) == "number" and not (C.Quests and C.Quests[qid]) then qAllIds[#qAllIds + 1] = qid end end
                table.sort(qAllIds)
                for _, qid in ipairs(qAllIds) do
                    local q = C.Quests and C.Quests[qid]
                    recordTurnin(qid, type(q) == "table" and q.turninLocation or nil, C.QuestFinishLocations and C.QuestFinishLocations[qid] or nil)
                end
                table.sort(rows, function(a,b)
                    if a.dungeonName ~= b.dungeonName then return a.dungeonName < b.dungeonName end
                    if a.level ~= b.level then return a.level < b.level end
                    return a.questID < b.questID
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemReferenceData5089.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemTranslation445.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/ItemCatalogData315.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/BiSData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/BiSQuestRewards452.lua", false, &mut src)?;

            let (l_in, l_skip, l_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local merged = {}
                local bossByItem = {}
                for _, d in ipairs(C.DungeonInfo or {}) do
                    for _, b in ipairs(d.bosses or {}) do
                        for _, iid in ipairs(b.items or {}) do
                            if type(iid) == "number" and not bossByItem[iid] then
                                bossByItem[iid] = { dungeon = d.name, boss = b.name }
                            end
                        end
                    end
                end
                for id, it in pairs(C.PublicDungeonItems or {}) do
                    if type(id) == "number" and type(it) == "table" then merged[id] = it end
                end
                if type(C.DungeonLootDetails4201) == "table" and getmetatable(C.DungeonLootDetails4201) ~= nil
                    and type(C.__FS_LootBuckets4201) ~= "table"
                then
                    error("Fail-closed: DungeonLootDetails4201 has metatable but C.__FS_LootBuckets4201 was not captured")
                end
                if type(C.__FS_LootBuckets4201) == "table" and type(C.DungeonLootDetails4201) == "table" then
                    local bucketCount = 0
                    for bk, build in pairs(C.__FS_LootBuckets4201) do
                        if type(build) == "function" then
                            bucketCount = bucketCount + 1
                            local okB, errB = pcall(build, C.DungeonLootDetails4201)
                            if not okB then
                                error("Fail-closed: lazy loot bucket " .. tostring(bk) .. " failed: " .. tostring(errB))
                            end
                        end
                    end
                    if bucketCount == 0 then
                        error("Fail-closed: C.__FS_LootBuckets4201 materialized 0 buckets")
                    end
                    local matCount = 0
                    for id, it in pairs(C.DungeonLootDetails4201) do
                        if type(id) == "number" and type(it) == "table" then
                            matCount = matCount + 1
                        end
                    end
                    if matCount == 0 then
                        error("Fail-closed: C.__FS_LootBuckets4201 produced 0 loot items")
                    end
                end
                for id, it in pairs(C.DungeonLootDetails4201 or {}) do
                    if type(id) == "number" and type(it) == "table" and not merged[id] then merged[id] = it end
                end
                if type(C.DungeonReleaseItem196) == "function" and type(C.DungeonReleasePacked196) == "table" then
                    for id in pairs(C.DungeonReleasePacked196) do
                        if type(id) == "number" then
                            local rel = C.DungeonReleaseItem196(id)
                            if type(rel) == "table" then
                                local prev = merged[id]
                                if type(rel.name) == "string" and string.match(rel.name, "%S") ~= nil then
                                    merged[id] = rel
                                elseif not prev then
                                    merged[id] = rel
                                end
                            end
                        end
                    end
                end
                local refData = (type(C.PrepareItemReferenceCatalog5089) == "function") and C.PrepareItemReferenceCatalog5089() or {}
                local refItems = (type(refData) == "table" and type(refData.items) == "table") and refData.items or {}
                local catItems = (type(C.ItemCatalogData315) == "table" and type(C.ItemCatalogData315.items) == "table") and C.ItemCatalogData315.items or {}
                local bisItems = (type(C.BiSData) == "table" and type(C.BiSData.items) == "table") and C.BiSData.items or {}
                local farmItems682 = (type(C.BiSFarmItems682) == "table") and C.BiSFarmItems682 or {}
                local transNames = (type(C.ItemTranslations445) == "table" and type(C.ItemTranslations445.names) == "table") and C.ItemTranslations445.names or {}
                for id in pairs(bossByItem) do
                    local cur = merged[id]
                    if not (type(cur) == "table" and type(cur.name) == "string" and cur.name ~= "") then
                        local cat = catItems[id]
                        local ref = refItems[id]
                        local bis = bisItems[id] or farmItems682[id]
                        local koName = transNames[id]
                            or (type(bis) == "table" and type(bis.name) == "string" and bis.name ~= "" and bis.name)
                            or (type(cat) == "table" and type(cat.name) == "string" and cat.name ~= "" and cat.name)
                            or (type(ref) == "table" and type(ref.koName) == "string" and ref.koName ~= "" and ref.koName)
                            or (type(ref) == "table" and type(ref.name) == "string" and ref.name ~= "" and ref.name)
                            or (type(ref) == "table" and type(ref.enName) == "string" and ref.enName ~= "" and ref.enName)
                            or nil
                        if koName then
                            local src = (type(bis) == "table" and bis) or (type(cat) == "table" and cat) or (type(ref) == "table" and ref) or {}
                            merged[id] = {
                                name = koName,
                                altName = (type(bis) == "table" and bis.altName) or (type(cat) == "table" and cat.altName) or (type(ref) == "table" and ref.enName) or "",
                                quality = (type(src.quality) == "number" and src.quality) or (type(ref) == "table" and ref.quality) or 1,
                                itemLevel = (type(src.itemLevel) == "number" and src.itemLevel) or (type(ref) == "table" and ref.itemLevel) or 0,
                                requiredLevel = (type(src.requiredLevel) == "number" and src.requiredLevel) or 0,
                                slot = (type(src.slot) == "string" and src.slot) or (type(src.slotName) == "string" and src.slotName) or "",
                                type = (type(src.type) == "string" and src.type) or "",
                            }
                        end
                    end
                end
                local SLOT_TO_INV = {
                    ["머리"] = 1, ["목"] = 2, ["어깨"] = 3, ["가슴"] = 5, ["허리"] = 6,
                    ["다리"] = 7, ["발"] = 8, ["손목"] = 9, ["손"] = 10, ["손가락"] = 11,
                    ["장신구"] = 13, ["등"] = 15, ["망토"] = 15, ["주장비"] = 16, ["한손"] = 16,
                    ["한손 장비"] = 16, ["양손"] = 16, ["양손 장비"] = 16, ["보조장비"] = 17,
                    ["방패"] = 17, ["원거리"] = 18, ["원거리 장비"] = 18, ["마법봉"] = 18,
                    ["투척"] = 18, ["투척 무기"] = 18, ["성물"] = 18, ["성서"] = 18,
                }
                local ids = {}
                for id in pairs(merged) do ids[#ids+1] = id end
                table.sort(ids)
                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local it = merged[id]
                    local name = type(it.name) == "string" and it.name or nil
                    local ref = refItems[id]
                    local cat = catItems[id]
                    local bis = bisItems[id]
                    local canonicalKo = transNames[id]
                        or (type(ref) == "table" and type(ref.koName) == "string" and ref.koName ~= "" and not string.match(ref.koName, "^아이템 #%d+$") and ref.koName)
                        or (type(ref) == "table" and type(ref.name) == "string" and ref.name ~= "" and not string.match(ref.name, "^아이템 #%d+$") and ref.name)
                        or (type(bis) == "table" and type(bis.name) == "string" and bis.name ~= "" and not string.match(bis.name, "^아이템 #%d+$") and bis.name)
                        or (type(cat) == "table" and type(cat.name) == "string" and cat.name ~= "" and not string.match(cat.name, "^아이템 #%d+$") and cat.name)
                        or nil
                    if canonicalKo and (not name or name == "" or string.match(name, "^아이템 #%d+$") or string.match(name, "^%[.*%]$")) then
                        name = canonicalKo
                    end
                    if name and name ~= "" then
                        local src = bossByItem[id]
                        local slotName = type(it.slot) == "string" and it.slot or ""
                        local row = {
                            itemID = id,
                            title = name,
                            altName = type(it.altName) == "string" and it.altName or "",
                            quality = type(it.quality) == "number" and it.quality or 1,
                            itemLevel = type(it.itemLevel) == "number" and it.itemLevel or 0,
                            reqLevel = type(it.requiredLevel) == "number" and it.requiredLevel or 0,
                            slot = slotName,
                            equipSlot = SLOT_TO_INV[slotName] or 0,
                            itemType = type(it.type) == "string" and it.type or "",
                            dungeon = src and src.dungeon or "",
                            boss = src and src.boss or "",
                            zone = src and (src.dungeon .. " · " .. src.boss) or ((slotName ~= "" and slotName) or (type(it.type) == "string" and it.type or "던전 드랍")),
                        }
                        rows[#rows+1] = row
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (st_in, st_skip, st_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local reconcile = C.__FS_ReconcilePoint
                local cleanNote = C.__FS_CleanLandmarkNote or function(s) return tostring(s or "") end
                local dungeonByQid = C.__FS_DungeonByQid or {}
                local turninByQid = C.__FS_TurninByQid or {}
                local qids = {}
                for qid in pairs(C.DungeonVerifiedSteps259 or {}) do
                    if type(qid) == "number" then qids[#qids+1] = qid end
                end
                table.sort(qids)
                for _, qid in ipairs(qids) do
                    inp = inp + 1
                    local s = C.DungeonVerifiedSteps259[qid]
                    if type(s) == "table" and type(s.name) == "string" and s.name ~= "" then
                        local reqs = {}
                        for _, r in ipairs(s.requires or {}) do
                            if type(r) == "number" then reqs[#reqs+1] = tostring(r) end
                        end
                        local excl = {}
                        for _, e in ipairs(s.exclusiveTo or {}) do
                            if type(e) == "number" then excl[#excl+1] = tostring(e) end
                        end
                        local dName = (type(s.dungeon) == "string" and s.dungeon ~= "") and s.dungeon or (dungeonByQid[qid] or "")
                        local row = {
                            questID = qid,
                            title = s.name,
                            faction = tostring(s.faction or "Both"),
                            minLevel = type(s.minLevel) == "number" and s.minLevel or 0,
                            questLevel = type(s.questLevel) == "number" and s.questLevel or 0,
                            giver = tostring(s.giver or ""),
                            npcID = type(s.npcID) == "number" and s.npcID or 0,
                            source = tostring(s.source or s.note or ""),
                            dungeon = dName,
                            requiresCsv = table.concat(reqs, ","),
                            supersededBy = type(s.supersededBy) == "number" and s.supersededBy or 0,
                        }
                        if #excl > 0 then
                            row.exclusiveCsv = table.concat(excl, ",")
                        end
                        local isIndoorOrItem = (s.kind == "instance" or s.kind == "item")
                        if type(reconcile) == "function" and not isIndoorOrItem then
                            local hasAnyLoc = (type(s.mapID) == "number" and s.mapID > 0) or type(s.x) == "number" or type(s.y) == "number"
                            local rawPt = hasAnyLoc and { mapID = s.mapID, x = s.x, y = s.y, npcID = s.npcID } or nil
                            local sm, sx, sy = reconcile(rawPt, qid, s.npcID, true)
                            if sm and sx and sy then
                                row.mapID = sm; row.x = sx; row.y = sy
                                row.source = cleanNote(row.source)
                            end
                        elseif type(s.mapID) == "number" and type(s.x) == "number" and type(s.y) == "number" then
                            local nx, ny = s.x, s.y
                            if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                            if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 then
                                row.mapID = s.mapID; row.x = nx; row.y = ny
                            end
                        end
                        local ti = turninByQid[qid]
                        if type(ti) == "table" and type(ti.mapID) == "number" and type(ti.x) == "number" and type(ti.y) == "number" then
                            row.turninMapID = ti.mapID; row.turninX = ti.x; row.turninY = ti.y
                            if type(ti.npc) == "string" and ti.npc ~= "" then row.turninNpc = ti.npc end
                        end
                        rows[#rows+1] = row
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (_, _, ti_route_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp = {}, 0
                local tMap = C.__FS_TurninByQid or {}
                local ids = {}
                for qid in pairs(tMap) do
                    if type(qid) == "number" and qid > 0 then ids[#ids + 1] = qid end
                end
                table.sort(ids)
                for _, qid in ipairs(ids) do
                    inp = inp + 1
                    local ti = tMap[qid]
                    if type(ti) == "table" and type(ti.mapID) == "number" and type(ti.x) == "number" and type(ti.y) == "number" then
                        rows[#rows + 1] = {
                            kind = "turnin",
                            questID = qid,
                            mapID = ti.mapID,
                            x = ti.x,
                            y = ti.y,
                            title = (type(ti.npc) == "string" and ti.npc ~= "") and ti.npc or ("완료 보고 #" .. tostring(qid)),
                        }
                    end
                end
                return { input = inp, skipped = 0, rows = rows }
                "#,
            )?;
            dungeon_turnin_route_rows = ti_route_rows;

            let (pt_in, pt_skip, pt_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local nids = {}
                for nid in pairs(C.DungeonPortraits221 or {}) do
                    if type(nid) == "number" then nids[#nids+1] = nid end
                end
                table.sort(nids)
                for _, nid in ipairs(nids) do
                    inp = inp + 1
                    local p = C.DungeonPortraits221[nid]
                    if type(p) == "table" and type(p[1]) == "number" then
                        rows[#rows+1] = {
                            npcID = nid,
                            displayID = p[1],
                            fileDataID = type(p[2]) == "number" and p[2] or 0,
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (mm_in, mm_skip, mm_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local labels = C.DungeonMapArtworkLabels or {}
                local bossPts = C.DungeonArtworkBossPoints or {}
                local cat = C.DungeonMapCatalog or {}
                local instIds = {}
                for inst in pairs(cat) do
                    if type(inst) == "number" then instIds[#instIds+1] = inst end
                end
                table.sort(instIds)
                local seenTex = {}
                local function formatPins(tex)
                    local pts = bossPts[tex]
                    if type(pts) ~= "table" then return "" end
                    local keys = {}
                    for k in pairs(pts) do keys[#keys+1] = tostring(k) end
                    table.sort(keys)
                    local acc = {}
                    for _, ks in ipairs(keys) do
                        local v = pts[tonumber(ks) or ks]
                        if type(v) == "table" and type(v[1]) == "number" and type(v[2]) == "number" then
                            acc[#acc+1] = ks .. ":" .. tostring(v[1]) .. ":" .. tostring(v[2])
                        end
                    end
                    return table.concat(acc, "|")
                end
                for _, inst in ipairs(instIds) do
                    local c = cat[inst]
                    if type(c) == "table" then
                        local pages = c.pages or {}
                        if #pages == 0 and type(c.texture) == "string" then
                            pages = { { name = c.name or "", texture = c.texture, extension = c.extension or "tga" } }
                        end
                        for idx, pg in ipairs(pages) do
                            inp = inp + 1
                            if type(pg) == "table" and type(pg.texture) == "string" and pg.texture ~= "" then
                                local ext = tostring(pg.extension or "tga")
                                local lbl = labels[pg.texture]
                                local title = (type(lbl) == "table" and type(lbl.title) == "string" and lbl.title) or tostring(pg.name or c.name or pg.texture)
                                seenTex[pg.texture] = true
                                rows[#rows+1] = {
                                    instance = inst,
                                    pageIndex = idx,
                                    texture = pg.texture,
                                    extension = ext,
                                    title = title,
                                    pageName = tostring(pg.name or ""),
                                    note = tostring(pg.note or ""),
                                    bossPinsCsv = formatPins(pg.texture),
                                }
                            else
                                skip = skip + 1
                            end
                        end
                    end
                end
                -- Also include standalone artwork label sheets not already in DungeonMapCatalog
                local texNames = {}
                for tex in pairs(labels) do if not seenTex[tex] then texNames[#texNames+1] = tex end end
                table.sort(texNames)
                for _, tex in ipairs(texNames) do
                    inp = inp + 1
                    local lbl = labels[tex]
                    if type(lbl) == "table" and type(lbl.title) == "string" then
                        rows[#rows+1] = {
                            instance = 0,
                            pageIndex = 1,
                            texture = tex,
                            extension = "tga",
                            title = lbl.title,
                            pageName = "",
                            note = "",
                            bossPinsCsv = formatPins(tex),
                        }
                    else
                        skip = skip + 1
                    end
                end
                -- Also include Maraudon boss route guide notes
                local mIds = {}
                for nid in pairs(C.MaraudonBossGuide311 or {}) do if type(nid) == "number" then mIds[#mIds+1] = nid end end
                table.sort(mIds)
                for _, nid in ipairs(mIds) do
                    inp = inp + 1
                    local mg = C.MaraudonBossGuide311[nid]
                    if type(mg) == "table" then
                        rows[#rows+1] = {
                            instance = 349,
                            pageIndex = 99,
                            texture = "CL_Maraudon_GJ4131",
                            extension = "tga",
                            npcID = nid,
                            title = tostring(mg.location or ""),
                            note = tostring(mg.tip or ""),
                            outside = mg.outside == true,
                        }
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (ent_in, ent_skip, ent_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local dNames = {}
                for _, d in ipairs(C.DungeonInfo or {}) do
                    if type(d) == "table" and type(d.instance) == "number" and type(d.name) == "string" then
                        dNames[d.instance] = d.name
                    end
                end
                local instIds = {}
                for inst in pairs(C.DungeonEntranceData4110 or {}) do
                    if type(inst) == "number" then instIds[#instIds+1] = inst end
                end
                table.sort(instIds)
                for _, inst in ipairs(instIds) do
                    local ed = C.DungeonEntranceData4110[inst]
                    if type(ed) == "table" then
                        local dName = dNames[inst] or tostring(ed.name or ("던전 #" .. tostring(inst)))
                        local routes = type(ed.routes) == "table" and ed.routes or {}
                        if #routes > 0 then
                            for _, rt in ipairs(routes) do
                                inp = inp + 1
                                local pt = (type(rt.points) == "table" and type(rt.points[1]) == "table") and rt.points[1] or ((type(ed.points) == "table" and ed.points[1]) or nil)
                                local row = {
                                    instance = inst,
                                    key = tostring(rt.key or "main"),
                                    dungeon = dName,
                                    title = dName .. " · " .. tostring(rt.title or "입구"),
                                    zone = tostring((pt and pt.label) or dName),
                                    note = tostring(rt.instructions or ""),
                                }
                                if pt and type(pt.mapID) == "number" and type(pt.x) == "number" and type(pt.y) == "number" then
                                    local px, py = pt.x, pt.y
                                    if px > 1 or py > 1 then px, py = px / 100.0, py / 100.0 end
                                    if px >= 0 and px <= 1 and py >= 0 and py <= 1 then
                                        row.mapID = pt.mapID; row.x = px; row.y = py
                                    end
                                end
                                rows[#rows+1] = row
                            end
                        else
                            inp = inp + 1
                            local pt = (type(ed.points) == "table" and ed.points[1]) or nil
                            if pt and type(pt.mapID) == "number" and type(pt.x) == "number" and type(pt.y) == "number" then
                                local px, py = pt.x, pt.y
                                if px > 1 or py > 1 then px, py = px / 100.0, py / 100.0 end
                                if px >= 0 and px <= 1 and py >= 0 and py <= 1 then
                                    rows[#rows+1] = {
                                        instance = inst,
                                        key = "main",
                                        dungeon = dName,
                                        title = dName .. " · 기본 입구",
                                        zone = tostring(pt.label or dName),
                                        mapID = pt.mapID,
                                        x = px,
                                        y = py,
                                        note = tostring(ed.instructions or pt.description or ""),
                                    }
                                else skip = skip + 1 end
                            else skip = skip + 1 end
                        end
                    end
                end
                local aKeys = {}
                for k in pairs(C.DungeonAnnouncedEntrances351 or {}) do aKeys[#aKeys+1] = k end
                table.sort(aKeys)
                for _, k in ipairs(aKeys) do
                    local ae = C.DungeonAnnouncedEntrances351[k]
                    if type(ae) == "table" and type(ae.name) == "string" then
                        inp = inp + 1
                        local pt = (type(ae.points) == "table" and ae.points[1]) or nil
                        local row = {
                            instance = 0,
                            key = tostring(k),
                            dungeon = ae.name,
                            title = ae.name .. " · " .. tostring(ae.routeTitle351 or "예정 입구"),
                            zone = tostring(ae.availability351 or ae.name),
                            note = tostring(ae.instructions or ""),
                        }
                        if pt and type(pt.mapID) == "number" and type(pt.x) == "number" and type(pt.y) == "number" then
                            local px, py = pt.x, pt.y
                            if px > 1 or py > 1 then px, py = px / 100.0, py / 100.0 end
                            if px >= 0 and px <= 1 and py >= 0 and py <= 1 then
                                row.mapID = pt.mapID; row.x = px; row.y = py
                            end
                        end
                        rows[#rows+1] = row
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/DungeonQuestDetails219.lua", false, &mut src)?;
            let (dqr_in, dqr_skip, dqr_rows) = collect_entries_from_lua(
                &lua,
                r##"
                local C = GJCompanion
                local cat = type(C.DungeonQuestCatalog348) == "table" and C.DungeonQuestCatalog348 or nil
                if not cat then return { input = 0, skipped = 0, rows = {} } end
                local ends = type(cat.ends) == "table" and cat.ends or {}
                local rewards = type(cat.rewards) == "table" and cat.rewards or {}
                local names = type(cat.names) == "table" and cat.names or {}
                local items = type(cat.items) == "table" and cat.items or {}
                local kinds = type(cat.kinds) == "table" and cat.kinds or {}
                local qidSet, qids = {}, {}
                for qid in pairs(ends) do
                    if type(qid) == "number" and qid > 0 and not qidSet[qid] then qidSet[qid] = true; qids[#qids+1] = qid end
                end
                for qid in pairs(rewards) do
                    if type(qid) == "number" and qid > 0 and not qidSet[qid] then qidSet[qid] = true; qids[#qids+1] = qid end
                end
                table.sort(qids)
                local rows, inp, skip = {}, 0, 0
                for _, qid in ipairs(qids) do
                    inp = inp + 1
                    local endId = (type(ends[qid]) == "number" and ends[qid] > 0) and ends[qid] or qid
                    local endName = tostring((type(names[endId]) == "string" and names[endId]) or "")
                    local rewSourceId = qid
                    local rewList = rewards[qid]
                    if (type(rewList) ~= "table" or #rewList == 0) and endId ~= qid then
                        rewSourceId = endId
                        rewList = rewards[endId]
                    end
                    local rawKinds = kinds[rewSourceId]
                    local kMap = (type(rawKinds) == "table") and rawKinds or {}
                    local idParts, labelParts = {}, {}
                    local choiceCnt, guarCnt = 0, 0
                    if type(rewList) == "table" then
                        for _, iid in ipairs(rewList) do
                            if type(iid) == "number" and iid > 0 then
                                idParts[#idParts+1] = tostring(iid)
                                local kTag = tostring(kMap[iid] or "")
                                if kTag == "선택" then choiceCnt = choiceCnt + 1
                                elseif kTag == "지급" then guarCnt = guarCnt + 1 end
                                local iName = tostring(items[iid] or ("#" .. tostring(iid)))
                                if #labelParts < 4 then
                                    labelParts[#labelParts+1] = (kTag ~= "" and ("[" .. kTag .. "] ") or "") .. iName
                                end
                            end
                        end
                    end
                    if #idParts > 0 or (endId ~= qid and endName ~= "") then
                        local sumTxt = table.concat(labelParts, " · ")
                        if #idParts > 4 then
                            sumTxt = sumTxt .. " 외 " .. tostring(#idParts - 4) .. "종"
                        end
                        rows[#rows+1] = {
                            questID = qid,
                            endQuestID = endId,
                            endQuestName = endName,
                            rewardItemsCsv = table.concat(idParts, ","),
                            rewardSummary = sumTxt,
                            choiceCount = choiceCnt,
                            guaranteedCount = guarCnt,
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "##,
            )?;

            referenced_item_rows.extend(l_rows.iter().cloned());
            bis_dungeon_loot_rows.extend(l_rows.iter().cloned());
            bis_dungeon_quest_reward_rows.extend(dqr_rows.iter().cloned());
            let mut d_packs = vec![
                ("dungeons".into(), "던전 가이드 전체".into(), "dungeon".into(), src.clone(), d_in, d_skip, d_rows),
                ("dungeon_bosses".into(), "던전 보스 및 드랍 매핑".into(), "dungeon".into(), src.clone(), b_in, b_skip, b_rows),
                ("dungeon_quests".into(), "던전 퀘스트 준비 목록".into(), "dungeon".into(), src.clone(), q_in, q_skip, q_rows),
                ("dungeon_loot".into(), "던전 드랍 아이템 전체".into(), "dungeon".into(), src.clone(), l_in, l_skip, l_rows),
            ];
            if !st_rows.is_empty() {
                d_packs.push(("dungeon_steps".into(), "던전 단계별 진행 체크리스트".into(), "dungeon".into(), src.clone(), st_in, st_skip, st_rows));
            }
            if !pt_rows.is_empty() {
                d_packs.push(("dungeon_portraits".into(), "던전 보스 초상화·모델 매핑".into(), "dungeon".into(), src.clone(), pt_in, pt_skip, pt_rows));
            }
            if !mm_rows.is_empty() {
                d_packs.push(("dungeon_map_meta".into(), "던전 내부 지도·보스 핀·루트 메타".into(), "dungeon".into(), src.clone(), mm_in, mm_skip, mm_rows));
            }
            if !ent_rows.is_empty() {
                d_packs.push(("dungeon_entrances".into(), "던전 다중 입구·구역 분리 가이드".into(), "dungeon".into(), src.clone(), ent_in, ent_skip, ent_rows));
            }
            if !dqr_rows.is_empty() {
                d_packs.push(("dungeon_quest_rewards".into(), "던전 퀘스트 연쇄 최종 반납·선택/지급 보상 카탈로그".into(), "dungeon".into(), src, dqr_in, dqr_skip, dqr_rows));
            }

            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_Dungeon",
                "Dungeon & Loot DB",
                "ForeverSuite LoadOnDemand 던전·보스·퀘스트·드랍·내부지도·단계별 체크리스트 전체 DB",
                d_packs,
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 3. ForeverSuite_Data_Profession (prof_guides + professions + prof_trainers + Rogue Poison)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/ProfessionData472.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/ProfessionPracticalData5165.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/RoguePoisonCatalogue204.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/FishingDirections205.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/CookingDirections205.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/ProfessionMasters279.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ProfessionMaterialData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapServiceNPCData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapQuestStartData.lua", false, &mut src)?;
            lua.load("if type(GJCompanion.LoadMapQuestPins) == 'function' then GJCompanion.LoadMapQuestPins() end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("LoadMapQuestPins failed in prof_trainers: {e}"))?;
            exec_zip_lua_patched(
                &lua,
                &mut archive,
                "GodJohnsonGoldBorder/ProfessionRecommendations419.lua",
                false,
                &mut src,
                &[("local picks={", "GJCompanion.ProfPicks419={")],
            )?;

            let (g_in, g_skip, g_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local profs = (type(C.ProfessionData472) == "table" and C.ProfessionData472.professions) or {}
                local pract = C.ProfessionPracticalData5165 or {}
                local function isTrainerRole(role)
                    if type(role) ~= "string" or role == "" then return true end
                    return role == "교관" or role == "교본 상인" or role == "숙련 퀘스트"
                end
                for _, p in ipairs(profs) do
                    inp = inp + 1
                    local pid = p.id
                    local pname = tostring(p.name or ("전문기술 #" .. tostring(pid or 0)))
                    local pr = pract[pid] or {}
                    local routeParts = {}
                    for _, rt in ipairs(pr.routes or {}) do
                        if type(rt) == "table" then
                            routeParts[#routeParts+1] =
                                tostring(rt.min or 1) .. "-" .. tostring(rt.max or 300) .. " " .. tostring(rt.title or "")
                                .. " | " .. tostring(rt.action or "") .. " (" .. tostring(rt.where or "") .. ")"
                        end
                    end
                    local trainerCnt = 0
                    for _, npc in ipairs(p.npcs or {}) do
                        if type(npc) == "table" and isTrainerRole(npc.role) then
                            trainerCnt = trainerCnt + 1
                        end
                    end
                    rows[#rows+1] = {
                        profID = type(pid) == "number" and pid or 0,
                        title = pname,
                        kind = tostring(p.kind or "primary"),
                        summary = tostring(pr.summary or p.summary or ""),
                        startGuide = tostring(pr.start or p.classSkillGuide or ""),
                        tips = tostring(pr.tips or ""),
                        masterGuide = tostring(p.masterGuidance279 or ""),
                        routesText = table.concat(routeParts, "\n"),
                        recipeCount = type(p.recipes) == "table" and #p.recipes or 0,
                        npcCount = trainerCnt,
                    }
                end
                table.sort(rows, function(a,b) return a.title < b.title end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (r_in, r_skip, r_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local profs = (type(C.ProfessionData472) == "table" and C.ProfessionData472.professions) or {}
                for _, p in ipairs(profs) do
                    local pname = tostring(p.name or ("전문기술 #" .. tostring(p.id or 0)))
                    for _, rec in ipairs(p.recipes or {}) do
                        inp = inp + 1
                        local rname = type(rec.name) == "string" and rec.name or nil
                        if rname and rname ~= "" then
                            local sk = type(rec.skill) == "number" and rec.skill or (type(rec.clientMinSkill) == "number" and rec.clientMinSkill or 0)
                            rows[#rows+1] = {
                                title = rname,
                                itemID = type(rec.itemID) == "number" and rec.itemID or (type(rec.craftedItemID) == "number" and rec.craftedItemID or 0),
                                spellID = type(rec.spellID) == "number" and rec.spellID or 0,
                                profID = type(p.id) == "number" and p.id or 0,
                                prof = pname,
                                skill = sk,
                                zone = pname .. " · 숙련 " .. tostring(sk),
                                note = tostring(rec.source or rec.sourceType or ""),
                            }
                        else
                            skip = skip + 1
                        end
                    end
                end
                table.sort(rows, function(a,b)
                    if a.prof ~= b.prof then return a.prof < b.prof end
                    if a.skill ~= b.skill then return a.skill < b.skill end
                    return a.title < b.title
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (t_in, t_skip, t_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local seen = {}
                local function isTrainerRole(role)
                    if type(role) ~= "string" or role == "" then return true end
                    return role == "교관" or role == "교본 상인" or role == "숙련 퀘스트"
                end
                -- Build Forever 1.60.1 authoritative coordinate index from MapServiceNPCs (primary) & MapQuestStartZones (secondary)
                -- to reconcile stale Classic 1.12 Stormwind (1453) / Redridge (1433) / EPL (1423) trainer coordinates.
                local refById, refByName = {}, {}
                local function recordNameRef(key, pt)
                    local cur = refByName[key]
                    if cur == nil then
                        refByName[key] = pt
                    elseif type(cur) == "table" then
                        local d = math.sqrt((cur.x - pt.x) ^ 2 + (cur.y - pt.y) ^ 2)
                        if d > 0.01 then
                            refByName[key] = false -- ambiguous duplicate name on same map: require exact npcID
                        end
                    end
                end
                for mid, list in pairs(C.MapServiceNPCs or {}) do
                    if type(mid) == "number" and type(list) == "table" then
                        for _, sn in ipairs(list) do
                            if type(sn) == "table" and type(sn.x) == "number" and type(sn.y) == "number" then
                                local sx, sy = sn.x, sn.y
                                if sx > 1 or sy > 1 then sx, sy = sx / 100.0, sy / 100.0 end
                                if sx >= 0 and sx <= 1 and sy >= 0 and sy <= 1 then
                                    if type(sn.id) == "number" and sn.id > 0 then
                                        refById[tostring(mid) .. ":" .. tostring(sn.id)] = { x = sx, y = sy }
                                    end
                                    if type(sn.name) == "string" and sn.name ~= "" then
                                        recordNameRef(tostring(mid) .. ":" .. sn.name, { x = sx, y = sy })
                                    end
                                end
                            end
                        end
                    end
                end
                for mid, blob in pairs(C.MapQuestStartZones or {}) do
                    if type(mid) == "number" and type(blob) == "string" then
                        for line in string.gmatch(blob, "[^\r\n]+") do
                            local f = {}
                            local sPos = 1
                            while true do
                                local sep = string.find(line, "|", sPos, true)
                                if sep then
                                    f[#f+1] = string.sub(line, sPos, sep - 1)
                                    sPos = sep + 1
                                else
                                    f[#f+1] = string.sub(line, sPos)
                                    break
                                end
                            end
                            local rx, ry = tonumber(f[2]), tonumber(f[3])
                            local npcName = f[14]
                            local npcId = tonumber(f[15])
                            if rx and ry and rx >= 0 and rx <= 10000 and ry >= 0 and ry <= 10000 then
                                local sx, sy = rx / 10000.0, ry / 10000.0
                                if npcId and npcId > 0 and not refById[tostring(mid) .. ":" .. tostring(npcId)] then
                                    refById[tostring(mid) .. ":" .. tostring(npcId)] = { x = sx, y = sy }
                                end
                                if type(npcName) == "string" and npcName ~= "" then
                                    local nk = tostring(mid) .. ":" .. npcName
                                    if refByName[nk] == nil then
                                        refByName[nk] = { x = sx, y = sy }
                                    end
                                end
                            end
                        end
                    end
                end
                local profs = (type(C.ProfessionData472) == "table" and C.ProfessionData472.professions) or {}
                for _, p in ipairs(profs) do
                    local pname = tostring(p.name or ("전문기술 #" .. tostring(p.id or 0)))
                    for _, npc in ipairs(p.npcs or {}) do
                        inp = inp + 1
                        if not (type(npc) == "table" and isTrainerRole(npc.role)) then
                            skip = skip + 1
                        else
                            local name = type(npc.name) == "string" and npc.name or nil
                            local mapID = type(npc.mapID) == "number" and npc.mapID or nil
                            local x = type(npc.x) == "number" and npc.x or nil
                            local y = type(npc.y) == "number" and npc.y or nil
                            if name and mapID and x and y then
                                local nx, ny = x, y
                                if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                                local byIdRef = type(npc.npcID) == "number" and refById[tostring(mapID) .. ":" .. tostring(npc.npcID)] or nil
                                local byNameRef = refByName[tostring(mapID) .. ":" .. name]
                                local ref = (type(byIdRef) == "table" and byIdRef) or (type(byNameRef) == "table" and byNameRef) or nil
                                if ref then
                                    local dx, dy = nx - ref.x, ny - ref.y
                                    if math.sqrt(dx * dx + dy * dy) > 0.02 then
                                        nx, ny = ref.x, ref.y
                                    end
                                end
                                if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 then
                                    local key = pname .. ":" .. tostring(npc.npcID or name) .. ":" .. tostring(mapID)
                                    if not seen[key] then
                                        seen[key] = true
                                        local row = {
                                            title = name .. " (" .. pname .. ")",
                                            zone = tostring(npc.zone or "") .. (npc.faction and (" · " .. tostring(npc.faction)) or ""),
                                            mapID = mapID,
                                            x = nx,
                                            y = ny,
                                            profID = type(p.id) == "number" and p.id or 0,
                                            prof = pname,
                                            note = tostring(npc.note or npc.role or ""),
                                            category = "trainer",
                                        }
                                        if type(npc.role) == "string" and npc.role ~= "" then
                                            row.role = npc.role
                                        end
                                        rows[#rows+1] = row
                                    end
                                else
                                    skip = skip + 1
                                end
                            else
                                skip = skip + 1
                            end
                        end
                    end
                end
                table.sort(rows, function(a,b) return a.title < b.title end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (m_in, m_skip, m_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local ids = {}
                for id in pairs(C.ProfessionMaterialData or {}) do
                    if type(id) == "number" then ids[#ids+1] = id end
                end
                table.sort(ids)
                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local rec = C.ProfessionMaterialData[id]
                    if type(rec) == "table" and type(rec[1]) == "string" then
                        rows[#rows+1] = {
                            itemID = id,
                            kind = rec[1],
                            profMask = type(rec[2]) == "number" and rec[2] or 0,
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (pr_in, pr_skip, pr_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local ids = {}
                for id in pairs(C.ProfPicks419 or {}) do
                    if type(id) == "number" then ids[#ids+1] = id end
                end
                table.sort(ids)
                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local p = C.ProfPicks419[id]
                    if type(p) == "table" and type(p.label) == "string" then
                        rows[#rows+1] = {
                            itemID = id,
                            label = p.label,
                            reason = tostring(p.reason or ""),
                            condition = tostring(p.condition or ""),
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonProfessionData/ProfessionSpecializationData354.lua", false, &mut src)?;
            let (ps_in, ps_skip, ps_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local pNames = {}
                for _, p in ipairs((type(C.ProfessionData472) == "table" and C.ProfessionData472.professions) or {}) do
                    if type(p) == "table" and type(p.id) == "number" then pNames[p.id] = tostring(p.name or "") end
                end
                local pids = {}
                for pid in pairs(C.ProfessionSpecializationData354 or {}) do
                    if type(pid) == "number" then pids[#pids+1] = pid end
                end
                table.sort(pids)
                for _, pid in ipairs(pids) do
                    local spec = C.ProfessionSpecializationData354[pid]
                    local pname = pNames[pid] or ("전문기술 #" .. tostring(pid))
                    for _, br in ipairs((type(spec) == "table" and spec.branches) or {}) do
                        inp = inp + 1
                        if type(br) == "table" and type(br.name) == "string" and br.name ~= "" then
                            local mats = {}
                            for _, rm in ipairs(br.rawMaterials or br.turnins or {}) do
                                if type(rm) == "table" and type(rm.name) == "string" then
                                    mats[#mats+1] = rm.name .. "x" .. tostring(rm.count or 1)
                                end
                            end
                            local routeLines = {}
                            local firstMap, firstX, firstY, firstZone = nil, nil, nil, nil
                            local function scanRoutes(list)
                                for _, rt in ipairs(list or {}) do
                                    if type(rt) == "table" and type(rt.name) == "string" then
                                        local fac = (type(rt.faction) == "string" and rt.faction ~= "") and ("[" .. rt.faction .. "] ") or ""
                                        routeLines[#routeLines+1] = fac .. rt.name .. (rt.zone and (" (" .. tostring(rt.zone) .. ")") or "") .. (rt.approach and (" - " .. tostring(rt.approach)) or "")
                                        if not firstMap and type(rt.mapID) == "number" and type(rt.x) == "number" and type(rt.y) == "number" then
                                            local rx, ry = rt.x, rt.y
                                            if rx > 1 or ry > 1 then rx, ry = rx / 100.0, ry / 100.0 end
                                            if rx >= 0 and rx <= 1 and ry >= 0 and ry <= 1 then
                                                firstMap, firstX, firstY, firstZone = rt.mapID, rx, ry, tostring(rt.zone or "")
                                            end
                                        end
                                    end
                                end
                            end
                            scanRoutes(br.routes)
                            for _, st in ipairs(br.steps or {}) do
                                if type(st) == "table" then scanRoutes(st.routes) end
                            end
                            local noteParts = {}
                            if type(br.benefit) == "string" and br.benefit ~= "" then noteParts[#noteParts+1] = "■ 장점: " .. br.benefit end
                            if type(br.requirements) == "string" and br.requirements ~= "" then noteParts[#noteParts+1] = "■ 조건: " .. br.requirements end
                            if #mats > 0 then noteParts[#noteParts+1] = "■ 핵심 재료: " .. table.concat(mats, ", ") end
                            if #routeLines > 0 then noteParts[#noteParts+1] = "■ NPC·길안내:\n" .. table.concat(routeLines, "\n") end
                            local row = {
                                profID = pid,
                                profName = pname,
                                key = tostring(br.key or br.name),
                                title = pname .. " · " .. br.name,
                                level = type(br.level) == "number" and br.level or 35,
                                skill = type(br.skill) == "number" and br.skill or 200,
                                short = tostring(br.short or ""),
                                zone = firstZone or (pname .. " · 숙련 " .. tostring(br.skill or 200)),
                                note = table.concat(noteParts, "\n"),
                            }
                            if firstMap then row.mapID = firstMap; row.x = firstX; row.y = firstY end
                            rows[#rows+1] = row
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            bis_prof_rows.extend(r_rows.iter().cloned());
            let mut prof_packs = vec![
                ("prof_guides".into(), "전문기술 구간별 육성 가이드".into(), "profession".into(), src.clone(), g_in, g_skip, g_rows),
                ("professions".into(), "전문기술 제조법 전체".into(), "profession".into(), src.clone(), r_in, r_skip, r_rows),
                ("prof_trainers".into(), "전문기술 교관·대가·낚시/요리 길안내".into(), "profession".into(), src.clone(), t_in, t_skip, t_rows),
            ];
            if !m_rows.is_empty() {
                prof_packs.push(("prof_materials".into(), "전문기술 재료 역추적 인덱스".into(), "profession".into(), src.clone(), m_in, m_skip, m_rows));
            }
            if !pr_rows.is_empty() {
                prof_packs.push(("prof_recommendations".into(), "전문기술 실전 추천 품목".into(), "profession".into(), src.clone(), pr_in, pr_skip, pr_rows));
            }
            if !ps_rows.is_empty() {
                prof_packs.push(("prof_specializations".into(), "전문기술 전문화 선택 가이드".into(), "profession".into(), src, ps_in, ps_skip, ps_rows));
            }

            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_Profession",
                "Profession DB",
                "ForeverSuite LoadOnDemand 12대 전문기술(독 제조 포함) 육성 가이드·제조법·재료·추천·교관 전체 DB",
                prof_packs,
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 4. ForeverSuite_Data_Reward (rewards + merchant_crates)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonRewardData/Data416.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonRewardData/MerchantGuideData4111.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemTranslation445.lua", false, &mut src)?;

            let (inp, skip, rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local data = C.RewardCatalogData416 or {}
                local items = data.items or {}
                local trans = (type(C.ItemTranslations445) == "table" and type(C.ItemTranslations445.names) == "table") and C.ItemTranslations445.names or {}
                local function HasHangul(s)
                    if type(s) ~= "string" then return false end
                    local i, len = 1, #s
                    while i <= len - 2 do
                        local b1, b2, b3 = string.byte(s, i, i + 2)
                        if b1 >= 224 and b1 <= 239 and b2 >= 128 and b2 <= 191 and b3 >= 128 and b3 <= 191 then
                            local cp = (b1 - 224) * 4096 + (b2 - 128) * 64 + (b3 - 128)
                            if (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0x3131 and cp <= 0x318E) then
                                return true
                            end
                            i = i + 3
                        else
                            i = i + 1
                        end
                    end
                    return false
                end
                for _, off in ipairs(data.offers or {}) do
                    inp = inp + 1
                    local iid = type(off.itemID) == "number" and off.itemID or 0
                    local it = items[iid] or {}
                    local rawName = (type(it.name) == "string" and it.name ~= "") and it.name or nil
                    local koTrans = (iid > 0 and type(trans[iid]) == "string" and trans[iid] ~= "") and trans[iid] or nil
                    local hasHangul = HasHangul(rawName)
                    local name = ((not hasHangul) and koTrans) and koTrans or (rawName or koTrans)
                    if name then
                        local v = (type(off.vendors) == "table" and off.vendors[1]) or nil
                        local mapID = v and type(v.mapID) == "number" and v.mapID or 0
                        local vx, vy = -1, -1
                        if v and type(v.x) == "number" and type(v.y) == "number" then
                            vx, vy = v.x, v.y
                            if vx > 1 or vy > 1 then vx, vy = vx / 100.0, vy / 100.0 end
                        end
                        local alt = (type(it.altName) == "string" and it.altName ~= "") and it.altName or (((not hasHangul) and koTrans and rawName) or "")
                        local row = {
                            itemID = iid,
                            title = name,
                            altName = alt,
                            quality = type(it.quality) == "number" and it.quality or 1,
                            itemLevel = type(it.itemLevel) == "number" and it.itemLevel or 0,
                            mode = tostring(off.mode or "reward"),
                            team = tostring(off.team or "Neutral"),
                            costText = tostring(off.costText or off.priceText or off.reputation or ""),
                            availability = tostring(off.availability or ""),
                            zone = tostring(off.mode or "보상") .. (off.team and (" · " .. tostring(off.team)) or ""),
                            note = tostring(off.sourceText or (v and (tostring(v.name or "") .. " (" .. tostring(v.zone or "") .. ")")) or ""),
                        }
                        if mapID > 0 and vx >= 0 and vx <= 1 and vy >= 0 and vy <= 1 then
                            row.mapID = mapID; row.x = vx; row.y = vy
                        end
                        rows[#rows+1] = row
                    else
                        skip = skip + 1
                    end
                end
                for _, cr in ipairs((C.MerchantGuideData4111 and C.MerchantGuideData4111.crates) or {}) do
                    inp = inp + 1
                    if type(cr.name) == "string" then
                        local opts = {}
                        for _, o in ipairs(cr.options or {}) do
                            if o.name then opts[#opts+1] = tostring(o.name) .. "x" .. tostring(o.count or 1) end
                        end
                        rows[#rows+1] = {
                            itemID = type(cr.id) == "number" and cr.id or 0,
                            title = "[상인 상자] " .. cr.name,
                            zone = "상인 가이드 · Lv." .. tostring(cr.level or 1),
                            mode = "merchant",
                            team = "Neutral",
                            note = table.concat(opts, ", "),
                        }
                    end
                end
                table.sort(rows, function(a,b)
                    if tostring(a.title) ~= tostring(b.title) then return tostring(a.title) < tostring(b.title) end
                    return (a.itemID or 0) < (b.itemID or 0)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            referenced_item_rows.extend(rows.iter().cloned());
            bis_reward_rows.extend(rows.iter().cloned());
            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_Reward",
                "Rewards & Merchant DB",
                "ForeverSuite LoadOnDemand 포에버 명예/평판/상인 보상 전체 DB",
                vec![("rewards".into(), "포에버 보상·상인 전체".into(), "reward".into(), src, inp, skip, rows)],
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 2. ForeverSuite_Data_BiS (bis + BiSItemFacts315 + AcquisitionData + Acquisitions408 + DungeonLoot reverse join)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/BiSData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/BiSItemFacts315.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/AcquisitionData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/Acquisitions408.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/BiSQuestRewards452.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/ItemCatalogSetSources616.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/ForeverAcquisition616.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemTranslation445.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/BiSEvidence.lua", false, &mut src)?;

            // Seed dungeon_loot, dungeon_quest_rewards, professions, and rewards rows for accurate BiS source enrichment
            let seed_specs: [(&str, &Vec<String>); 4] = [
                ("_DungeonLootSeed", &bis_dungeon_loot_rows),
                ("_DungeonQuestRewardSeed", &bis_dungeon_quest_reward_rows),
                ("_ProfRecipeSeed", &bis_prof_rows),
                ("_RewardVendorSeed", &bis_reward_rows),
            ];
            for (field, vec_rows) in seed_specs {
                if !vec_rows.is_empty() {
                    let mut seed_lua = String::with_capacity(vec_rows.len() * 140 + 64);
                    seed_lua.push_str("GJCompanion.");
                    seed_lua.push_str(field);
                    seed_lua.push_str(" = {\n");
                    for r in vec_rows {
                        seed_lua.push_str(r);
                        seed_lua.push_str(",\n");
                    }
                    seed_lua.push_str("}\n");
                    lua.load(&seed_lua)
                        .set_name(field)
                        .set_mode(ChunkMode::Text)
                        .exec()
                        .map_err(|e| anyhow::anyhow!("Failed loading {field} for BiS: {e}"))?;
                }
            }

            let (inp, skip, rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local items = (type(C.BiSData) == "table" and type(C.BiSData.items) == "table") and C.BiSData.items or {}
                local facts315 = (type(C.BiSItemFacts315) == "table") and C.BiSItemFacts315 or {}
                local questAcq = (type(C.BiSAcquisitionData) == "table") and C.BiSAcquisitionData or {}
                local recipes = (type(C.AcquisitionFacts408) == "table" and type(C.AcquisitionFacts408.recipes) == "table") and C.AcquisitionFacts408.recipes or {}
                local sourcesMap = (type(C.AcquisitionFacts408) == "table" and type(C.AcquisitionFacts408.sources) == "table") and C.AcquisitionFacts408.sources or {}
                local setRewards616 = (type(C.ForeverSetRewardSources616) == "table") and C.ForeverSetRewardSources616 or {}
                local foreverAcq616Fn = (type(C.ForeverAcquisition616) == "function") and C.ForeverAcquisition616 or nil
                local transNames = (type(C.ItemTranslations445) == "table" and type(C.ItemTranslations445.names) == "table") and C.ItemTranslations445.names or {}

                local SLOT_ONLY_NOISE = {
                    ["머리"]=true, ["목"]=true, ["어깨"]=true, ["등"]=true, ["망토"]=true,
                    ["가슴"]=true, ["손목"]=true, ["손"]=true, ["허리"]=true, ["다리"]=true,
                    ["발"]=true, ["손가락"]=true, ["장신구"]=true, ["방패"]=true,
                    ["한손"]=true, ["한손 장비"]=true, ["양손"]=true, ["양손 장비"]=true,
                    ["주장비"]=true, ["보조장비"]=true, ["원거리"]=true, ["원거리 장비"]=true,
                    ["마법봉"]=true, ["성물"]=true, ["기타"]=true,
                }
                local function stripLeadingSlotPrefix(z)
                    if type(z) ~= "string" then return "" end
                    z = (string.gsub(string.gsub(z, "^%s+", ""), "%s+$", ""))
                    if z == "" or SLOT_ONLY_NOISE[z] then return "" end
                    local p1, p2 = string.find(z, " · ", 1, true)
                    if p1 then
                        local head = (string.gsub(string.gsub(string.sub(z, 1, p1 - 1), "^%s+", ""), "%s+$", ""))
                        if SLOT_ONLY_NOISE[head] then
                            z = (string.gsub(string.gsub(string.sub(z, p2 + 1), "^%s+", ""), "%s+$", ""))
                        end
                    end
                    if z == "" or SLOT_ONLY_NOISE[z] then return "" end
                    return z
                end

                -- Build reverse index: itemID -> real dungeon/boss loot source (skips bare slot-only zones)
                local dungeonSrcByItem = {}
                for _, dl in ipairs(C._DungeonLootSeed or {}) do
                    if type(dl) == "table" and type(dl.itemID) == "number" and dl.itemID > 0 and type(dl.zone) == "string" then
                        local cleanZone = stripLeadingSlotPrefix(dl.zone)
                        if cleanZone ~= "" then
                            local cur = dungeonSrcByItem[dl.itemID]
                            if not cur then
                                dungeonSrcByItem[dl.itemID] = cleanZone
                            elseif not string.find(cur, cleanZone, 1, true) then
                                dungeonSrcByItem[dl.itemID] = cur .. " / " .. cleanZone
                            end
                        end
                    end
                end

                -- Build reverse index: itemID -> crafted profession recipe source from professions pack
                local profCraftByItem = {}
                for _, pr in ipairs(C._ProfRecipeSeed or {}) do
                    if type(pr) == "table" and type(pr.itemID) == "number" and pr.itemID > 0
                        and type(pr.prof) == "string" and pr.prof ~= ""
                    then
                        local skStr = (type(pr.skill) == "number" and pr.skill > 0) and (" " .. tostring(pr.skill)) or ""
                        local lbl = "제작(" .. pr.prof .. skStr .. ")"
                        if not profCraftByItem[pr.itemID] then
                            profCraftByItem[pr.itemID] = lbl
                        end
                    end
                end

                -- Build reverse index: itemID -> merchant / reputation / honor vendor source from rewards pack
                local rewardVendorByItem = {}
                for _, rw in ipairs(C._RewardVendorSeed or {}) do
                    if type(rw) == "table" and type(rw.itemID) == "number" and rw.itemID > 0 then
                        local mode = tostring(rw.mode or "")
                        local team = tostring(rw.team or "")
                        local teamTag = (team == "Alliance") and " (얼라이언스)" or ((team == "Horde") and " (호드)" or "")
                        local lbl = nil
                        if mode == "merchant" then
                            lbl = "상인 판매" .. teamTag
                        elseif mode == "honor" then
                            lbl = "명예 PvP 보상" .. teamTag
                        elseif mode == "reputation" then
                            local note = (type(rw.note) == "string") and rw.note or ""
                            local repPrefix = nil
                            if string.find(note, "평판", 1, true) and not string.find(note, "현재 클라이언트", 1, true) then
                                local pPub = string.find(note, " · 공개", 1, true) or string.find(note, ";", 1, true)
                                repPrefix = pPub and string.sub(note, 1, pPub - 1) or note
                            end
                            if repPrefix and repPrefix ~= "" then
                                lbl = repPrefix .. teamTag
                            else
                                lbl = "평판 교환" .. teamTag
                            end
                        end
                        if lbl and not rewardVendorByItem[rw.itemID] then
                            rewardVendorByItem[rw.itemID] = lbl
                        end
                    end
                end

                -- Build reverse index: itemID -> quest reward metadata from AcquisitionData.lua
                local questByItem = {}
                for qid, qRec in pairs(questAcq) do
                    if type(qRec) == "table" then
                        for factionKey, fObj in pairs(qRec) do
                            if type(fObj) == "table" and type(fObj.rewards) == "table" then
                                local qName = tostring(fObj.name or ("퀘스트 #" .. tostring(qid)))
                                local startZone = ""
                                if type(fObj.start) == "table" and type(fObj.start[1]) == "table" then
                                    local z = fObj.start[1].zone
                                    local npc = fObj.start[1].name
                                    if type(z) == "string" and z ~= "" then
                                        startZone = z .. ((type(npc) == "string" and npc ~= "") and (" · " .. npc) or "")
                                    end
                                end
                                local label = "퀘스트 보상 · " .. qName .. (startZone ~= "" and (" (" .. startZone .. ")") or "")
                                for _, rItemID in ipairs(fObj.rewards) do
                                    if type(rItemID) == "number" and rItemID > 0 then
                                        if not questByItem[rItemID] then
                                            questByItem[rItemID] = label
                                        elseif not string.find(questByItem[rItemID], qName, 1, true) then
                                            questByItem[rItemID] = questByItem[rItemID] .. " / " .. label
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
                for _, dqr in ipairs(C._DungeonQuestRewardSeed or {}) do
                    if type(dqr) == "table" and type(dqr.rewardItemsCsv) == "string" and dqr.rewardItemsCsv ~= "" then
                        local qName = (type(dqr.endQuestName) == "string" and dqr.endQuestName ~= "") and dqr.endQuestName or nil
                        if qName then
                            local label = "퀘스트 보상 · " .. qName
                            for idStr in string.gmatch(dqr.rewardItemsCsv, "(%d+)") do
                                local rid = tonumber(idStr)
                                if rid and rid > 0 then
                                    if not questByItem[rid] then
                                        questByItem[rid] = label
                                    elseif not string.find(questByItem[rid], qName, 1, true) then
                                        questByItem[rid] = questByItem[rid] .. " / " .. label
                                    end
                                end
                            end
                        end
                    end
                end

                local function trimStr(s)
                    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
                end

                local function flattenText(v)
                    if type(v) == "string" then return v end
                    if type(v) == "number" then return tostring(v) end
                    if type(v) == "table" then
                        local acc, seen = {}, {}
                        for _, item in ipairs(v) do
                            local s = trimStr(flattenText(item))
                            if s ~= "" and not seen[s] then
                                seen[s] = true
                                acc[#acc+1] = s
                            end
                        end
                        if #acc > 0 then return table.concat(acc, " / ") end
                        if type(v.where) == "string" and v.where ~= "" then return v.where end
                        if type(v.text) == "string" and v.text ~= "" then return v.text end
                        if type(v.name) == "string" and v.name ~= "" then return v.name end
                    end
                    return ""
                end

                -- Deduplicate repeated segments separated by " · " (fixes "A · B · A · B · A · B" noise)
                local function dedupeAcqParts(rawParts)
                    local out, seen = {}, {}
                    local function pushPiece(piece)
                        local t = trimStr(piece)
                        if t ~= "" and not seen[t] then
                            seen[t] = true
                            out[#out+1] = t
                        end
                    end
                    for _, raw in ipairs(rawParts) do
                        local s = trimStr(raw)
                        if s ~= "" then
                            -- Split on " · " to collapse repeated "Dungeon · Boss · Dungeon · Boss"
                            local segs = {}
                            local startPos = 1
                            while true do
                                local p1, p2 = string.find(s, " · ", startPos, true)
                                if not p1 then
                                    segs[#segs+1] = trimStr(string.sub(s, startPos))
                                    break
                                end
                                segs[#segs+1] = trimStr(string.sub(s, startPos, p1 - 1))
                                startPos = p2 + 1
                            end
                            local dedupSegs, seenSeg = {}, {}
                            for _, sg in ipairs(segs) do
                                if sg ~= "" and not seenSeg[sg] then
                                    seenSeg[sg] = true
                                    dedupSegs[#dedupSegs+1] = sg
                                end
                            end
                            local cleaned = table.concat(dedupSegs, " · ")
                            if cleaned ~= "" then
                                pushPiece(cleaned)
                            end
                        end
                    end
                    -- Final pass across combined pieces for exact duplicate phrases
                    local joined = table.concat(out, " · ")
                    local finalSegs, finalSeen = {}, {}
                    local pos = 1
                    while true do
                        local p1, p2 = string.find(joined, " · ", pos, true)
                        local seg = p1 and trimStr(string.sub(joined, pos, p1 - 1)) or trimStr(string.sub(joined, pos))
                        if seg ~= "" and not SLOT_ONLY_NOISE[seg] and not finalSeen[seg] then
                            finalSeen[seg] = true
                            finalSegs[#finalSegs+1] = seg
                        end
                        if not p1 then break end
                        pos = p2 + 1
                    end
                    return table.concat(finalSegs, " · ")
                end

                local STAT315_ORDER = {
                    { "STR", "힘" }, { "AGI", "민첩성" }, { "STA", "체력" }, { "INT", "지능" }, { "SPI", "정신력" },
                    { "ATTACK_POWER", "전투력" }, { "RANGED_ATTACK_POWER", "원거리 전투력" }, { "FERAL_ATTACK_POWER", "야성 전투력" },
                    { "SPELL_DAMAGE_DONE", "주문 공격력" }, { "SPELL_HEALING_DONE", "치유량" },
                    { "FIRE_POWER", "화염 공격력" }, { "FROST_POWER", "냉기 공격력" }, { "SHADOW_POWER", "암흑 공격력" },
                    { "ARCANE_POWER", "비전 공격력" }, { "NATURE_POWER", "자연 공격력" }, { "HOLY_POWER", "신성 공격력" },
                    { "MANA_REGEN", "5초당 마나 회복" }, { "CRIT_RATING", "치명타" }, { "HIT_RATING", "적중" },
                    { "HASTE_RATING", "가속" }, { "EXPERTISE_RATING", "숙련" }, { "SPELL_PENETRATION", "주문 관통력" },
                    { "DEFENSE", "방어 숙련도" }, { "DODGE", "회피" }, { "PARRY", "무기 막기" },
                    { "BLOCK", "방패 막기" }, { "BLOCK_VALUE", "방패 피해 방어량" }, { "ARMOR", "방어도" },
                    { "FIRE_RESISTANCE", "화염 저항" }, { "FROST_RESISTANCE", "냉기 저항" },
                    { "NATURE_RESISTANCE", "자연 저항" }, { "SHADOW_RESISTANCE", "암흑 저항" },
                    { "ARCANE_RESISTANCE", "비전 저항" },
                }

                local SLOT_TO_INV = {
                    ["머리"] = 1, ["목"] = 2, ["어깨"] = 3, ["가슴"] = 5, ["허리"] = 6,
                    ["다리"] = 7, ["발"] = 8, ["손목"] = 9, ["손"] = 10, ["손가락"] = 11,
                    ["장신구"] = 13, ["등"] = 15, ["망토"] = 15, ["주장비"] = 16, ["한손"] = 16,
                    ["한손 장비"] = 16, ["양손"] = 16, ["양손 장비"] = 16, ["보조장비"] = 17,
                    ["방패"] = 17, ["원거리"] = 18, ["원거리 장비"] = 18, ["마법봉"] = 18,
                    ["투척"] = 18, ["성물"] = 18, ["성서"] = 18, ["우상"] = 18, ["토템"] = 18,
                }

                local idSet = {}
                for id in pairs(items) do if type(id) == "number" and id > 0 then idSet[id] = true end end
                for id in pairs(facts315) do if type(id) == "number" and id > 0 then idSet[id] = true end end
                local ids = {}
                for id in pairs(idSet) do ids[#ids+1] = id end
                table.sort(ids)

                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local it = items[id]
                    local f3 = facts315[id]
                    local base = (type(it) == "table") and it or f3
                    local rawName = (type(it) == "table" and type(it.name) == "string" and it.name ~= "") and it.name
                        or ((type(transNames[id]) == "string" and transNames[id] ~= "") and transNames[id]
                        or ((type(f3) == "table" and type(f3.name) == "string" and f3.name ~= "") and f3.name or nil))
                    if type(base) == "table" and type(rawName) == "string" and rawName ~= ""
                        and not string.find(rawName, "<UNUSED>", 1, true)
                        and not string.find(rawName, "<NYI>", 1, true)
                    then
                        local statParts = {}
                        if type(it) == "table" then
                            for _, st in ipairs(it.stats or {}) do
                                if type(st) == "table" and st.label and st.value then
                                    statParts[#statParts+1] = tostring(st.label) .. " +" .. tostring(st.value)
                                end
                            end
                            for _, ef in ipairs(it.effects or {}) do
                                if type(ef) == "table" and type(ef.text) == "string" and ef.text ~= "" then
                                    statParts[#statParts+1] = trimStr(ef.text)
                                end
                            end
                        elseif type(f3) == "table" then
                            local cs = f3.comparisonStats315
                            if type(cs) == "table" then
                                for _, pair in ipairs(STAT315_ORDER) do
                                    local v = cs[pair[1]]
                                    if type(v) == "number" and v > 0 then
                                        -- Skip bare armor on non-armor if 0; include positive values
                                        if pair[1] ~= "ARMOR" or #statParts < 5 then
                                            statParts[#statParts+1] = pair[2] .. " +" .. tostring(v)
                                        end
                                    end
                                end
                            end
                            for _, ef in ipairs(f3.effects or {}) do
                                if type(ef) == "table" and type(ef.text) == "string" and ef.text ~= ""
                                    and not string.find(ef.text, "추가 효과 수치", 1, true)
                                then
                                    statParts[#statParts+1] = trimStr(ef.text)
                                end
                            end
                        end

                        local acqParts = {}
                        local hasCraft, hasQuest, hasDungeon, hasWorld, hasVendor = false, false, false, false, false
                        local recs = recipes[id]
                        if type(recs) == "table" and #recs > 0 then
                            hasCraft = true
                            for _, r in ipairs(recs) do
                                if type(r) == "table" and r.profession then
                                    local skVal = r.skill or r.skillEstimate
                                    local skStr = (skVal ~= nil) and (" " .. tostring(skVal)) or ""
                                    local srcStr = flattenText(r.source)
                                    acqParts[#acqParts+1] = "제작(" .. tostring(r.profession) .. skStr .. ")" .. (srcStr ~= "" and (": " .. srcStr) or "")
                                end
                            end
                        end
                        if questByItem[id] then
                            hasQuest = true
                            acqParts[#acqParts+1] = questByItem[id]
                        end
                        if not hasCraft and profCraftByItem[id] then
                            hasCraft = true
                            acqParts[#acqParts+1] = profCraftByItem[id]
                        end
                        if dungeonSrcByItem[id] then
                            hasDungeon = true
                            acqParts[#acqParts+1] = dungeonSrcByItem[id]
                        end
                        if rewardVendorByItem[id] then
                            hasVendor = true
                            acqParts[#acqParts+1] = rewardVendorByItem[id]
                        end
                        local srcs = sourcesMap[id]
                        if type(srcs) == "table" then
                            for _, sItem in ipairs(srcs) do
                                local stxt = flattenText(sItem)
                                if stxt ~= "" then acqParts[#acqParts+1] = stxt end
                            end
                        end
                        if type(it) == "table" then
                            if type(it.obtain) == "string" and it.obtain ~= "" then acqParts[#acqParts+1] = it.obtain end
                            if type(it.dropSource) == "string" and it.dropSource ~= "" then acqParts[#acqParts+1] = it.dropSource end
                            if type(it.questName) == "string" and it.questName ~= "" then
                                hasQuest = true
                                acqParts[#acqParts+1] = "퀘스트 보상 · " .. it.questName
                            end
                        end
                        local setSrc616 = setRewards616[id]
                        if type(setSrc616) == "string" and setSrc616 ~= "" then
                            hasQuest = true
                            acqParts[#acqParts+1] = (string.gsub(setSrc616, "\n", " · "))
                        elseif #acqParts == 0 and foreverAcq616Fn then
                            local ok616, list616 = pcall(foreverAcq616Fn, id, 2)
                            if ok616 and type(list616) == "table" then
                                for _, s616 in ipairs(list616) do
                                    if type(s616) == "string" and s616 ~= "" then
                                        acqParts[#acqParts+1] = s616
                                    end
                                end
                            end
                        end

                        local cleanAcq = dedupeAcqParts(acqParts)
                        if string.find(cleanAcq, "퀘스트", 1, true) then hasQuest = true end
                        if string.find(cleanAcq, "제작(", 1, true) or string.find(cleanAcq, "제작", 1, true) then hasCraft = true end
                        if string.find(cleanAcq, "월드 드랍", 1, true) then hasWorld = true end
                        if string.find(cleanAcq, "판매", 1, true) or string.find(cleanAcq, "교환", 1, true)
                            or string.find(cleanAcq, "평판", 1, true) or string.find(cleanAcq, "명예", 1, true)
                            or string.find(cleanAcq, "도서관 책", 1, true)
                        then
                            hasVendor = true
                        end
                        if string.find(cleanAcq, "드랍", 1, true) or string.find(cleanAcq, "일반 몹", 1, true) then
                            if not hasWorld then hasDungeon = true end
                        end

                        -- Deterministic primary badge precedence: craft > quest > dungeon > world > vendor > fallback dungeon.
                        -- Multi-source discoverability is preserved via cleanAcq matching in Domain/BiSBrowserModel.lua.
                        local sourceKind = ""
                        if hasCraft then sourceKind = "craft"
                        elseif hasQuest then sourceKind = "quest"
                        elseif hasDungeon then sourceKind = "dungeon"
                        elseif hasWorld then sourceKind = "world"
                        elseif hasVendor then sourceKind = "vendor"
                        elseif cleanAcq ~= "" then sourceKind = "dungeon"
                        end

                        local bindVal = (type(it) == "table" and type(it.bind) == "string") and it.bind or ""
                        if bindVal == "" and sourceKind == "quest" then
                            bindVal = "pickup"
                        end

                        local slotName = (type(it) == "table" and type(it.slot) == "string" and it.slot ~= "") and it.slot
                            or ((type(f3) == "table" and type(f3.slot) == "string" and f3.slot ~= "") and f3.slot or "장비")
                        local iLvl = (type(it) == "table" and type(it.itemLevel) == "number" and it.itemLevel > 0) and it.itemLevel
                            or ((type(f3) == "table" and type(f3.itemLevel) == "number" and f3.itemLevel > 0) and f3.itemLevel or 0)
                        local reqLv = (type(it) == "table" and type(it.requiredLevel) == "number" and it.requiredLevel > 0) and it.requiredLevel
                            or ((type(f3) == "table" and type(f3.requiredLevel) == "number" and f3.requiredLevel > 0) and f3.requiredLevel or 0)
                        local qual = (type(it) == "table" and type(it.quality) == "number" and it.quality > 0) and it.quality
                            or ((type(f3) == "table" and type(f3.quality) == "number" and f3.quality > 0) and f3.quality or 1)
                        local iType = (type(it) == "table" and type(it.type) == "string" and it.type ~= "") and it.type
                            or ((type(f3) == "table" and type(f3.type) == "string" and f3.type ~= "") and f3.type or "")
                        local altNm = (type(it) == "table" and type(it.altName) == "string" and it.altName ~= "") and it.altName
                            or ((type(f3) == "table" and type(f3.altName) == "string") and f3.altName or "")

                        rows[#rows+1] = {
                            itemID = id,
                            title = rawName,
                            altName = altNm,
                            quality = qual,
                            itemLevel = iLvl,
                            reqLevel = reqLv,
                            slot = slotName,
                            equipSlot = SLOT_TO_INV[slotName] or 0,
                            itemType = iType,
                            bind = bindVal,
                            sourceKind = sourceKind,
                            acq = cleanAcq,
                            zone = slotName .. (iLvl > 0 and (" · iLvl " .. tostring(iLvl)) or ""),
                            note = table.concat(statParts, " / "),
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (ev_in, ev_skip, ev_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local classes = (type(C.BiSEvidence) == "table" and type(C.BiSEvidence.classes) == "table") and C.BiSEvidence.classes or {}
                local cNames = {}
                for cls in pairs(classes) do cNames[#cNames+1] = cls end
                table.sort(cNames)
                for _, cls in ipairs(cNames) do
                    local cTbl = classes[cls]
                    if type(cTbl) == "table" and type(cTbl.specs) == "table" then
                        for _, sp in ipairs(cTbl.specs) do
                            inp = inp + 1
                            if type(sp) == "table" and type(sp.key) == "string" then
                                local prio = {}
                                for _, p in ipairs(sp.priorities or {}) do
                                    if type(p) == "string" then prio[#prio+1] = p end
                                end
                                local statNotes = {}
                                if type(sp.effects) == "table" then
                                    local sk = {}
                                    for k in pairs(sp.effects) do sk[#sk+1] = tostring(k) end
                                    table.sort(sk)
                                    for _, k in ipairs(sk) do
                                        if type(sp.effects[k]) == "string" then
                                            statNotes[#statNotes+1] = k .. ": " .. sp.effects[k]
                                        end
                                    end
                                end
                                rows[#rows+1] = {
                                    class = cls,
                                    spec = sp.key,
                                    title = tostring(sp.name or sp.key),
                                    role = tostring(sp.role or ""),
                                    summary = tostring(sp.summary or ""),
                                    priorities = table.concat(prio, " | "),
                                    statNotes = table.concat(statNotes, "\n"),
                                }
                            else
                                skip = skip + 1
                            end
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            referenced_item_rows.extend(rows.iter().cloned());
            let mut bis_packs = vec![("bis".into(), "BiS 장비 및 획득처 전체".into(), "bis".into(), src.clone(), inp, skip, rows)];
            if !ev_rows.is_empty() {
                bis_packs.push(("bis_evidence".into(), "직업·전문화별 BiS 능력치 우선순위 가이드".into(), "bis".into(), src, ev_in, ev_skip, ev_rows));
            }
            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_BiS",
                "BiS Gear DB",
                "ForeverSuite LoadOnDemand BiS 장비·비교·전문화 가중치·획득처 전체 DB",
                bis_packs,
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 5. ForeverSuite_Data_Pet (hunter_pets with multi-spawn allLocs & abilities)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonHunterPetData/Data4114.lua", true, &mut src)?;

            let (inp, skip, rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local data = C.HunterPetData4114 or {}
                local famNames = {}
                for _, f in ipairs(data.families or {}) do
                    if type(f) == "table" and f.id then famNames[f.id] = tostring(f.name or f.id) end
                end
                for _, b in ipairs(data.beasts or data.pets or {}) do
                    inp = inp + 1
                    if type(b) == "table" and type(b.name) == "string" and b.name ~= "" then
                        local fam = famNames[b.familyID] or tostring(b.family or "야수")
                        local minL = type(b.minLevel) == "number" and b.minLevel or 0
                        local maxL = type(b.maxLevel) == "number" and b.maxLevel or minL
                        local locs = type(b.locations) == "table" and b.locations or {}
                        local loc = locs[1]
                        local multi = {}
                        for i = 1, math.min(#locs, 6) do
                            local l = locs[i]
                            if type(l) == "table" and type(l.mapID) == "number" and type(l.x) == "number" and type(l.y) == "number" then
                                local lx, ly = l.x, l.y
                                if lx > 1 or ly > 1 then lx, ly = lx / 100.0, ly / 100.0 end
                                if lx >= 0 and lx <= 1 and ly >= 0 and ly <= 1 then
                                    multi[#multi+1] = string.format("%d:%.3f:%.3f:%s", l.mapID, lx, ly, tostring(l.zone or ""))
                                end
                            end
                        end
                        local abIds = {}
                        for _, aid in ipairs(b.learnedAbilityIDs or {}) do
                            if type(aid) == "number" then abIds[#abIds+1] = tostring(aid) end
                        end
                        local row = {
                            npcID = type(b.npcID) == "number" and b.npcID or 0,
                            title = b.name .. (b.rare and " ★희귀" or ""),
                            altName = type(b.englishName) == "string" and b.englishName or "",
                            family = fam,
                            minLevel = minL,
                            maxLevel = maxL,
                            zone = fam .. " · Lv." .. tostring(minL) .. (maxL > minL and ("-" .. tostring(maxL)) or "") .. (loc and loc.zone and (" · " .. tostring(loc.zone)) or ""),
                            rare = b.rare == true,
                            allLocs = table.concat(multi, "|"),
                            abilitiesCsv = table.concat(abIds, ","),
                            locCount = #locs,
                        }
                        if loc and type(loc.mapID) == "number" and type(loc.x) == "number" and type(loc.y) == "number" then
                            local lx, ly = loc.x, loc.y
                            if lx > 1 or ly > 1 then lx, ly = lx / 100.0, ly / 100.0 end
                            if lx >= 0 and lx <= 1 and ly >= 0 and ly <= 1 then
                                row.mapID = loc.mapID; row.x = lx; row.y = ly
                            end
                        end
                        rows[#rows+1] = row
                    else
                        skip = skip + 1
                    end
                end
                table.sort(rows, function(a,b)
                    if tostring(a.title) ~= tostring(b.title) then return tostring(a.title) < tostring(b.title) end
                    return (a.npcID or 0) < (b.npcID or 0)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (ab_in, ab_skip, ab_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local data = C.HunterPetData4114 or {}
                local abs = data.abilities or {}
                local function addAb(a, fallbackId)
                    inp = inp + 1
                    if type(a) == "table" and type(a.name) == "string" and a.name ~= "" then
                        rows[#rows+1] = {
                            abilityID = type(a.id) == "number" and a.id or (type(fallbackId) == "number" and fallbackId or 0),
                            title = a.name,
                            rank = type(a.rank) == "number" and a.rank or 0,
                            spellID = type(a.spellID) == "number" and a.spellID or 0,
                            family = tostring(a.family or ""),
                            note = tostring(a.description or a.summary or ""),
                        }
                    else
                        skip = skip + 1
                    end
                end
                if #abs > 0 then
                    for idx, a in ipairs(abs) do addAb(a, idx) end
                else
                    local ids = {}
                    for k in pairs(abs) do if type(k) == "number" then ids[#ids+1] = k end end
                    table.sort(ids)
                    for _, k in ipairs(ids) do addAb(abs[k], k) end
                end
                table.sort(rows, function(a,b)
                    if a.title ~= b.title then return a.title < b.title end
                    return (a.rank or 0) < (b.rank or 0)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let mut pet_packs = vec![("hunter_pets".into(), "사냥꾼 야수 도감 전체".into(), "pet".into(), src.clone(), inp, skip, rows)];
            if !ab_rows.is_empty() {
                pet_packs.push(("pet_abilities".into(), "사냥꾼 야수 기술·등급 전체".into(), "pet".into(), src, ab_in, ab_skip, ab_rows));
            }

            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_Pet",
                "Hunter Pet DB",
                "ForeverSuite LoadOnDemand 사냥꾼 야수 길들이기·다중 서식지·기술·등급 전체 DB",
                pet_packs,
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 6. ForeverSuite_Data_Atlas (atlas_npcs + class_quests with walkthroughs + quest_chains + training_spells)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapServiceNPCData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassTrainerLocations.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapTransportData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/LibraryBooksData450.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestLateData354.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestRewardData433.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestWalkthroughData434.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestMartialGuide434.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestHunterPriestGuide434.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestDruidGuide434.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestConditions.lua", false, &mut src)?;
            lua.load("GJCompanion.ClassQuestConditions = GJCompanion.ClassQuestConditions or {}; GJCompanion.ClassQuestWalkthrough434 = GJCompanion.ClassQuestWalkthrough434 or {}")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("init ClassQuest tables failed: {e}"))?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestReleaseCorrections.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/QuestChainData270.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/TrainingData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapQuestStartData.lua", false, &mut src)?;
            lua.load("if type(GJCompanion.LoadMapQuestPins) == 'function' then GJCompanion.LoadMapQuestPins() end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("LoadMapQuestPins failed in atlas/class_quests: {e}"))?;

            let (n_in, n_skip, n_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local seen = {}
                local mapIDs = {}
                for mid in pairs(C.MapServiceNPCs or {}) do if type(mid) == "number" then mapIDs[#mapIDs+1] = mid end end
                table.sort(mapIDs)
                for _, mid in ipairs(mapIDs) do
                    for _, npc in ipairs(C.MapServiceNPCs[mid] or {}) do
                        inp = inp + 1
                        if type(npc) == "table" and type(npc.name) == "string" and type(npc.x) == "number" and type(npc.y) == "number" then
                            local nx, ny = npc.x, npc.y
                            if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                            if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 then
                                local key = tostring(mid) .. ":" .. tostring(npc.id or npc.name)
                                if not seen[key] then
                                    seen[key] = true
                                    local cat = (npc.kind == "classNPC" or npc.kind == "professionNPC") and "trainer" or "service"
                                    rows[#rows+1] = {
                                        mapID = mid, x = nx, y = ny,
                                        name = npc.name .. (npc.service and (" (" .. tostring(npc.service) .. ")") or ""),
                                        title = npc.name .. (npc.service and (" (" .. tostring(npc.service) .. ")") or ""),
                                        service = tostring(npc.service or ""),
                                        zone = tostring(npc.service or "서비스 NPC") .. (npc.faction and (" · " .. tostring(npc.faction)) or ""),
                                        category = cat,
                                        class = type(npc.class) == "string" and npc.class or "",
                                        faction = type(npc.faction) == "string" and npc.faction or "",
                                    }
                                end
                            else skip = skip + 1 end
                        else skip = skip + 1 end
                    end
                end
                for _, tr in ipairs(C.ClassTrainerLocations or {}) do
                    inp = inp + 1
                    if type(tr) == "table" and type(tr.mapID) == "number" and type(tr.x) == "number" and type(tr.y) == "number" then
                        local nx, ny = tr.x, tr.y
                        if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                        local key = tostring(tr.mapID) .. ":" .. tostring(tr.id or tr.name)
                        if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 and not seen[key] then
                            seen[key] = true
                            rows[#rows+1] = {
                                mapID = tr.mapID, x = nx, y = ny,
                                name = tostring(tr.name) .. " (" .. tostring(tr.class or "직업") .. " 상급자)",
                                title = tostring(tr.name) .. " (" .. tostring(tr.class or "직업") .. " 상급자)",
                                zone = tostring(tr.region or "") .. " · " .. tostring(tr.class or ""),
                                category = "trainer",
                                class = tostring(tr.class or ""),
                                faction = tostring(tr.faction or ""),
                            }
                        end
                    end
                end
                for mid, docks in pairs(C.MapTransitDocks or {}) do
                    if type(mid) == "number" and type(docks) == "table" then
                        for _, dk in ipairs(docks) do
                            inp = inp + 1
                            if type(dk) == "table" and type(dk[1]) == "number" and type(dk[2]) == "number" and type(dk[3]) == "string" then
                                local nx, ny = dk[1], dk[2]
                                if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                                local key = "transit:" .. tostring(mid) .. ":" .. dk[3]
                                if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 and not seen[key] then
                                    seen[key] = true
                                    rows[#rows+1] = {
                                        mapID = mid, x = nx, y = ny,
                                        name = dk[3],
                                        title = dk[3],
                                        service = "교통편",
                                        zone = "배 · 비행선 · 지하철",
                                        category = "transport",
                                        class = "",
                                        faction = "",
                                    }
                                end
                            end
                        end
                    end
                end
                table.sort(rows, function(a,b)
                    if a.mapID ~= b.mapID then return a.mapID < b.mapID end
                    return tostring(a.name) < tostring(b.name)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (q_in, q_skip, q_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local walks = C.ClassQuestWalkthrough434 or {}
                local chains = C.QuestChainStarts270 or {}
                local rewards = C.ClassQuestRewardData433 or {}
                local qStartById = {}
                local qStartFaction = {}
                for mid, blob in pairs(C.MapQuestStartZones or {}) do
                    if type(mid) == "number" and type(blob) == "string" then
                        for line in string.gmatch(blob, "[^\r\n]+") do
                            local f1, f2, f3, _, f5 = string.match(line, "^(%d+)|(%d+)|(%d+)|([^|]*)|([^|]*)")
                            local qid, rx, ry = tonumber(f1), tonumber(f2), tonumber(f3)
                            if qid and rx and ry and rx >= 0 and rx <= 10000 and ry >= 0 and ry <= 10000
                                and not (mid == 1453 and ry < 2300)
                            then
                                qStartById[qid] = qStartById[qid] or {}
                                local list = qStartById[qid][mid]
                                if not list then list = {}; qStartById[qid][mid] = list end
                                list[#list + 1] = { rx = rx, ry = ry, x = rx / 10000.0, y = ry / 10000.0 }
                                if f5 == "Alliance" or f5 == "Horde" or f5 == "Both" then
                                    if not qStartFaction[qid] then
                                        qStartFaction[qid] = f5
                                    elseif qStartFaction[qid] ~= f5 then
                                        qStartFaction[qid] = "Both"
                                    end
                                end
                            end
                        end
                    end
                end
                local function pointsAreCompact(list)
                    if type(list) ~= "table" or #list == 0 then return false end
                    if #list == 1 then return true end
                    for i = 1, #list do
                        for j = i + 1, #list do
                            local dx = list[i].rx - list[j].rx
                            local dy = list[i].ry - list[j].ry
                            if (dx * dx + dy * dy) > 40000 then return false end
                        end
                    end
                    return true
                end
                local function pickSingleCompactMap(byMap)
                    if type(byMap) ~= "table" then return nil, nil, nil end
                    local onlyMid, onlyList = nil, nil
                    for mid, list in pairs(byMap) do
                        if onlyMid ~= nil then return nil, nil, nil end
                        onlyMid, onlyList = mid, list
                    end
                    if not (onlyMid and pointsAreCompact(onlyList)) then return nil, nil, nil end
                    local sx, sy = 0, 0
                    for _, pt in ipairs(onlyList) do sx = sx + pt.x; sy = sy + pt.y end
                    local ax, ay = sx / #onlyList, sy / #onlyList
                    if onlyMid == 1453 and ay < 0.23 then return nil, nil, nil end
                    if ax >= 0 and ax <= 1 and ay >= 0 and ay <= 1 then
                        return onlyMid, ax, ay
                    end
                    return nil, nil, nil
                end
                local swLaurenaX, swLaurenaY = nil, nil
                for _, sn in ipairs((C.MapServiceNPCs and C.MapServiceNPCs[1453]) or {}) do
                    if type(sn) == "table" and sn.id == 376 and type(sn.x) == "number" and type(sn.y) == "number" then
                        local lx, ly = sn.x, sn.y
                        if lx > 1 or ly > 1 then lx, ly = lx / 100.0, ly / 100.0 end
                        swLaurenaX, swLaurenaY = lx, ly
                        break
                    end
                end
                local ids = {}
                for id in pairs(C.ClassQuests or {}) do if type(id) == "number" then ids[#ids+1] = id end end
                table.sort(ids)
                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local q = C.ClassQuests[id]
                    local qUpper = (type(q) == "table" and type(q.name) == "string") and string.upper(q.name) or ""
                    local isDummy = (qUpper == "") or string.find(qUpper, "<UNUSED>", 1, true) ~= nil or string.find(qUpper, "<NYI>", 1, true) ~= nil
                    if type(q) == "table" and type(q.name) == "string" and not isDummy then
                        local st = (type(q.starts) == "table" and q.starts[1]) or nil
                        local stepLines = {}
                        if type(q.releaseStartNote) == "string" and q.releaseStartNote ~= "" then
                            stepLines[#stepLines+1] = "[포에버 수락 안내] " .. q.releaseStartNote
                        end
                        local w = walks[id]
                        if type(w) == "table" and type(w.steps) == "table" then
                            for idx, s in ipairs(w.steps) do
                                if type(s) == "table" and s.text then
                                    stepLines[#stepLines+1] = tostring(idx) .. ". " .. (s.title and ("[" .. tostring(s.title) .. "] ") or "") .. tostring(s.text)
                                end
                            end
                        end
                        local nextIds = {}
                        if type(chains[id]) == "table" then
                            for _, nid in ipairs(chains[id]) do
                                if type(nid) == "number" then nextIds[#nextIds+1] = tostring(nid) end
                            end
                        end
                        local rewSummaryParts, rewItemIds = {}, {}
                        local rw = rewards[id]
                        if type(rw) == "table" and type(rw.items) == "table" then
                            for _, ri in ipairs(rw.items) do
                                if type(ri) == "table" and type(ri.name) == "string" and ri.name ~= "" then
                                    local tag = ri.choice and "[선택] " or ""
                                    local desc = (type(ri.description) == "string" and ri.description ~= "") and (" (" .. ri.description .. ")") or ""
                                    rewSummaryParts[#rewSummaryParts+1] = tag .. ri.name .. desc
                                    if type(ri.id) == "number" and ri.id > 0 then
                                        rewItemIds[#rewItemIds+1] = tostring(ri.id)
                                    end
                                end
                            end
                        end
                        local sideVal = type(q.side) == "number" and q.side or 3
                        local qf = qStartFaction[id]
                        if qf == "Alliance" then
                            sideVal = 1
                        elseif qf == "Horde" then
                            sideVal = 2
                        elseif type(q.raceMask) == "number" and q.raceMask > 0 and q.raceMask < 256 and math.floor(q.raceMask) == q.raceMask then
                            -- Classic race bits: Alliance = 1(Human)+4(Dwarf)+8(NE)+64(Gnome)=77; Horde = 2(Orc)+16(UD)+32(Tauren)+128(Troll)=178
                            local rem = math.floor(q.raceMask)
                            local hasA, hasH, hasOther = false, false, false
                            local bitVal = 1
                            while rem > 0 do
                                if (rem % 2) == 1 then
                                    if bitVal == 1 or bitVal == 4 or bitVal == 8 or bitVal == 64 then hasA = true
                                    elseif bitVal == 2 or bitVal == 16 or bitVal == 32 or bitVal == 128 then hasH = true
                                    else hasOther = true end
                                end
                                rem = math.floor(rem / 2)
                                bitVal = bitVal * 2
                            end
                            if hasA and (not hasH) and (not hasOther) then sideVal = 1
                            elseif hasH and (not hasA) and (not hasOther) then sideVal = 2 end
                        end
                        local row = {
                            questID = id,
                            title = q.name,
                            altName = (type(q.en) == "string" and q.en ~= "") and q.en or (type(q.englishName354) == "string" and q.englishName354 or ""),
                            level = type(q.level) == "number" and q.level or 0,
                            minLevel = type(q.minLevel) == "number" and q.minLevel or 0,
                            classMask = type(q.classMask) == "number" and q.classMask or 0,
                            side = sideVal,
                            zone = "Lv." .. tostring(q.level or 0) .. " (최소 " .. tostring(q.minLevel or 0) .. ")",
                            walkthrough = table.concat(stepLines, "\n"),
                            chainCsv = table.concat(nextIds, ","),
                            rewardSummary = table.concat(rewSummaryParts, "\n"),
                            rewardItemIDs = table.concat(rewItemIds, ","),
                        }
                        local chosenMap, chosenX, chosenY = nil, nil, nil
                        if st and type(st.mapID) == "number" and type(st.x) == "number" and type(st.y) == "number" then
                            local sx, sy = st.x, st.y
                            if sx > 1 or sy > 1 then sx, sy = sx / 100.0, sy / 100.0 end
                            local refs = qStartById[id] and qStartById[id][st.mapID] or nil
                            if refs and #refs > 0 then
                                local bestRef, minD = nil, 999
                                for _, cand in ipairs(refs) do
                                    local d = math.sqrt((sx - cand.x) ^ 2 + (sy - cand.y) ^ 2)
                                    if d < minD then minD = d; bestRef = cand end
                                end
                                if bestRef and minD > 0.02 then
                                    sx, sy = bestRef.x, bestRef.y
                                end
                                chosenMap, chosenX, chosenY = st.mapID, sx, sy
                            elseif qStartById[id] then
                                -- Forever 1.60.1 MapQuestStartZones excludes st.mapID: reconcile only if a single compact map exists;
                                -- otherwise fail closed (unset pin) rather than retaining a contradicted legacy map.
                                local fm, fx, fy = pickSingleCompactMap(qStartById[id])
                                if fm then
                                    chosenMap, chosenX, chosenY = fm, fx, fy
                                end
                            elseif st.mapID == 1453 and swLaurenaX and swLaurenaY
                                and math.abs(sx - 0.388) < 0.005 and math.abs(sy - 0.264) < 0.005
                            then
                                -- Quest 94773 (Divine Grace) in ClassQuestData still carries Classic 1.12 Cathedral coords (38.8, 26.4) for High Priestess Laurena (id=376)
                                chosenMap, chosenX, chosenY = st.mapID, swLaurenaX, swLaurenaY
                            else
                                chosenMap, chosenX, chosenY = st.mapID, sx, sy
                            end
                        elseif qStartById[id] then
                            -- Populate Forever 1.60.1 start coord when ClassQuestReleaseCorrections cleared stale starts={} or start was absent
                            local fm, fx, fy = pickSingleCompactMap(qStartById[id])
                            if fm then
                                chosenMap, chosenX, chosenY = fm, fx, fy
                            end
                        elseif id == 94773 and swLaurenaX and swLaurenaY then
                            -- Quest 94773 (Divine Grace) starts at High Priestess Laurena (id=376) in Stormwind Cathedral;
                            -- ClassQuestReleaseCorrections cleared its legacy 1.12 coords, so bind Forever MapServiceNPCs coords.
                            chosenMap, chosenX, chosenY = 1453, swLaurenaX, swLaurenaY
                        end
                        if chosenMap and chosenX and chosenY
                            and chosenX >= 0 and chosenX <= 1 and chosenY >= 0 and chosenY <= 1
                            and not (chosenMap == 1453 and chosenY < 0.23)
                        then
                            row.mapID = chosenMap; row.x = chosenX; row.y = chosenY
                        end
                        rows[#rows+1] = row
                    else skip = skip + 1 end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (s_in, s_skip, s_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local classes = {}
                for cls in pairs(C.TrainingData or {}) do classes[#classes+1] = cls end
                table.sort(classes)
                for _, cls in ipairs(classes) do
                    for _, sp in ipairs(C.TrainingData[cls] or {}) do
                        inp = inp + 1
                        if type(sp) == "table" and type(sp.id) == "number" and type(sp.level) == "number" then
                            rows[#rows+1] = {
                                class = cls, spellID = sp.id, level = sp.level,
                                cost = type(sp.cost) == "number" and sp.cost or 0,
                            }
                        else skip = skip + 1 end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (b_in, b_skip, b_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local books = (type(C.LibraryBooksData450) == "table" and C.LibraryBooksData450.books) or {}
                for _, bk in ipairs(books) do
                    inp = inp + 1
                    if type(bk) == "table" and type(bk.name) == "string" and bk.name ~= "" then
                        local loc = (type(bk.locations) == "table" and bk.locations[1]) or nil
                        local row = {
                            kind = "book",
                            itemID = type(bk.itemID) == "number" and bk.itemID or 0,
                            questID = type(bk.questID) == "number" and bk.questID or 0,
                            title = "[도서관 책] " .. bk.name,
                            altName = tostring(bk.en or ""),
                            set = tostring(bk.set or ""),
                            zone = loc and tostring(loc.region or "") or "",
                            note = loc and tostring(loc.landmark or "") or "",
                        }
                        if loc and type(loc.mapID) == "number" and type(loc.x) == "number" and type(loc.y) == "number" then
                            local nx, ny = loc.x, loc.y
                            if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                            if nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 then
                                row.mapID = loc.mapID; row.x = nx; row.y = ny
                            end
                        end
                        rows[#rows+1] = row
                    else skip = skip + 1 end
                end
                local specials = {
                    { kind = "special", itemID = 280612, questID = 0, title = "[특수] 밤의 감시자의 횃불", zone = "그늘숲 · 까마귀 언덕", mapID = 1431, x = 0.172, y = 0.538, note = "까마귀 언덕 마을 큰 집 뒤편 야외 화장실 옆 쓰러진 경비병 (추가 제보: 47.7, 59.4 / 66.1, 34.0 / 45.6, 79.1)" },
                    { kind = "special", itemID = 221498, questID = 79192, title = "[특수] 12칸 가방 · 디딤돌", zone = "불모의 땅 / 서부 몰락지대 → 돌발톱 산맥", mapID = 1442, x = 0.408, y = 0.526, note = "불모의 땅(46.4, 73.9) 또는 서부 몰락지대(37.0, 50.0) 불타버린 잔해 시작 → 돌발톱 산맥 샛길(51.4, 52.4) → 숨은 야영지(40.8, 52.6) 휴대용 쓰레기통" },
                    { kind = "special", itemID = 211527, questID = 79192, title = "[특수] 아늑한 침낭 (휴식 경험치 버프)", zone = "돌발톱 산맥 → 소라딘의 성벽", mapID = 1442, x = 0.396, y = 0.498, note = "돌발톱 야영지 북쪽 절벽 흙무더기(39.6, 49.8) 연계 후 아라시 고원 소라딘의 성벽에서 완료" },
                    { kind = "special", itemID = 280700, questID = 95647, title = "[특수] 물약 가방 장신구 (저습지 발굴현장)", zone = "저습지 (Lv.24+)", mapID = 1437, x = 0.478, y = 0.562, note = "호드: 랩터 고기 4개 선택 보상(#95697) / 얼라이언스: 아딘 찾기(#95647) → 귀환 보고(#95809) 확정 지급" },
                }
                for _, sp in ipairs(specials) do
                    inp = inp + 1
                    rows[#rows+1] = sp
                end
                table.sort(rows, function(a,b)
                    if a.kind ~= b.kind then return a.kind < b.kind end
                    return tostring(a.title) < tostring(b.title)
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/GameSettingsPresetData5139.lua", false, &mut src)?;
            let (gp_in, gp_skip, gp_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local blocked = {
                    accessibilityScreenNarrationEnabled = true,
                    accessibilityScreenNarrationSpeechRate = true,
                    accessibilityScreenNarrationVoice = true,
                    Sound_EnableAllSound = true,
                    Sound_MasterVolume = true,
                    Sound_MusicVolume = true,
                    Sound_SFXVolume = true,
                    Sound_AmbienceVolume = true,
                    Sound_DialogVolume = true,
                    gxMonitor = true,
                    gxWindow = true,
                    gxMaximize = true,
                }
                local pd = C.GameSettingsPresetData5139
                if type(pd) == "table" and type(pd.cvars) == "table" then
                    for _, cv in ipairs(pd.cvars) do
                        inp = inp + 1
                        if type(cv) == "table" and type(cv.name) == "string" and cv.name ~= "" and type(cv.value) == "string" and not blocked[cv.name] then
                            local nm = cv.name
                            local cat = "general"
                            if string.find(nm, "camera", 1, true) or string.find(nm, "Camera", 1, true) then cat = "camera"
                            elseif string.find(nm, "chat", 1, true) or string.find(nm, "Chat", 1, true) then cat = "chat"
                            elseif string.find(nm, "combat", 1, true) or string.find(nm, "Combat", 1, true) or string.find(nm, "floatingCombat", 1, true) then cat = "combat"
                            elseif string.find(nm, "nameplate", 1, true) or string.find(nm, "Nameplate", 1, true) then cat = "nameplate"
                            end
                            -- Exclude enemy nameplate CVars to respect Platynator isolation
                            if cat ~= "nameplate" then
                                rows[#rows+1] = { name = nm, value = cv.value, category = cat }
                            else
                                skip = skip + 1
                            end
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassSetUpgradeData348.lua", false, &mut src)?;
            let (t05_in, t05_skip, t05_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local d = C.ClassSetUpgradeData348
                if type(d) ~= "table" then return { input = 0, skipped = 0, rows = {} } end
                local stages = type(d.stages) == "table" and d.stages or {}
                local cq = type(C.ClassQuests) == "table" and C.ClassQuests or {}
                local ashNote = type(C.VolcanicAshGuide370) == "string" and C.VolcanicAshGuide370 or ""
                local function lookupQuest(qid)
                    local q = qid and cq[qid] or nil
                    if type(q) ~= "table" then return nil end
                    local st = (type(q.starts) == "table" and q.starts[1]) or nil
                    local mapID, x, y, region = nil, nil, nil, ""
                    if st and type(st.mapID) == "number" and type(st.x) == "number" and type(st.y) == "number" then
                        local sx, sy = st.x, st.y
                        if sx > 1 or sy > 1 then sx, sy = sx / 100.0, sy / 100.0 end
                        if sx >= 0 and sx <= 1 and sy >= 0 and sy <= 1 then
                            mapID, x, y = st.mapID, sx, sy
                        end
                        region = tostring(st.region or "")
                    end
                    return tostring(q.name or ""), tostring(q.objective or ""), mapID, x, y, region
                end
                for stepIdx, st in ipairs(d.steps or {}) do
                    if type(st) == "table" then
                        local stg = tonumber(st.stage) or 1
                        local stgName = tostring(stages[stg] or ("단계 " .. tostring(stg)))
                        local hint = tostring(st.hint or "")
                        if type(st.classPart) == "number" then
                            local partIdx = st.classPart
                            for _, cls in ipairs(d.classes or {}) do
                                local tok = tostring(cls.token or "")
                                local lbl = tostring(cls.label or tok)
                                for _, side in ipairs({ "Alliance", "Horde" }) do
                                    local arr = cls[side]
                                    local rec = (type(arr) == "table") and arr[partIdx] or nil
                                    if type(rec) == "table" and type(rec.id) == "number" then
                                        inp = inp + 1
                                        local qName, qObj, mid, mx, my, reg = lookupQuest(rec.id)
                                        local altIds = {}
                                        for _, aid in ipairs(rec.ids or {}) do altIds[#altIds+1] = tostring(aid) end
                                        local row = {
                                            stage = stg,
                                            stageName = stgName,
                                            stepIndex = stepIdx,
                                            classToken = tok,
                                            classLabel = lbl,
                                            side = side,
                                            questID = rec.id,
                                            altQuestIDsCsv = table.concat(altIds, ","),
                                            title = (qName and qName ~= "") and ("[" .. lbl .. " · " .. stgName .. "] " .. qName) or ("[" .. lbl .. " · " .. stgName .. "] " .. hint),
                                            hint = hint,
                                            zone = ((reg and reg ~= "") and reg or stgName) .. " · " .. side,
                                            note = ((qObj and qObj ~= "") and (hint .. "\n\n" .. qObj) or hint),
                                        }
                                        if mid then row.mapID = mid; row.x = mx; row.y = my end
                                        rows[#rows+1] = row
                                    end
                                end
                            end
                        elseif type(st.variants) == "table" then
                            for _, vr in ipairs(st.variants) do
                                if type(vr) == "table" and type(vr.id) == "number" then
                                    inp = inp + 1
                                    local qName, qObj, mid, mx, my, reg = lookupQuest(vr.id)
                                    local side = (type(vr.side) == "string" and vr.side ~= "") and vr.side or "Both"
                                    local extra = (vr.id == 8921 and ashNote ~= "") and ("\n\n■ 화산재 팁: " .. ashNote) or ""
                                    local row = {
                                        stage = stg,
                                        stageName = stgName,
                                        stepIndex = stepIdx,
                                        classToken = "ALL",
                                        classLabel = "공통",
                                        side = side,
                                        questID = vr.id,
                                        title = (qName and qName ~= "") and ("[" .. stgName .. "] " .. qName) or ("[" .. stgName .. "] " .. hint),
                                        hint = hint,
                                        zone = ((reg and reg ~= "") and reg or stgName) .. " · " .. side,
                                        note = ((qObj and qObj ~= "") and (hint .. "\n\n" .. qObj) or hint) .. extra,
                                    }
                                    if mid then row.mapID = mid; row.x = mx; row.y = my end
                                    rows[#rows+1] = row
                                end
                            end
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (tp_in, tp_skip, tp_rows) = if let Some(tp_txt) = read_zip_lua(&mut archive, "GodJohnsonGoldBorder/TrainingPrices218.lua")? {
                src.push("GodJohnsonGoldBorder/TrainingPrices218.lua".into());
                let (i, sk, r) = extract_training_prices_rows(&tp_txt);
                if r.is_empty() {
                    bail!("TrainingPrices218.lua present in ZIP but yielded 0 valid rows (in={i}, skip={sk})");
                }
                (i, sk, r)
            } else {
                (0, 0, Vec::new())
            };

            let mut atlas_packs = vec![
                ("atlas_npcs".into(), "서비스 NPC · 직업 상급자 · 교통편 전체".into(), "atlas".into(), src.clone(), n_in, n_skip, n_rows),
                ("class_quests".into(), "직업 퀘스트 및 단계별 공략서 전체".into(), "quest".into(), src.clone(), q_in, q_skip, q_rows),
                ("special_guides".into(), "특수 퀘스트 · 포에버 도서관 책 전체".into(), "quest".into(), src.clone(), b_in, b_skip, b_rows),
                ("training_spells".into(), "직업별 스킬 습득 테이블".into(), "character".into(), src.clone(), s_in, s_skip, s_rows),
            ];
            if !gp_rows.is_empty() {
                atlas_packs.push(("game_presets".into(), "갓존슨 권장 게임 CVar 프리셋 전체".into(), "preset".into(), src.clone(), gp_in, gp_skip, gp_rows));
            }
            if !t05_rows.is_empty() {
                atlas_packs.push(("class_set_upgrades".into(), "만렙 직업 세트(T0.5) 업그레이드 가이드".into(), "quest".into(), src.clone(), t05_in, t05_skip, t05_rows));
            }
            if !tp_rows.is_empty() {
                atlas_packs.push(("training_prices".into(), "직업 상급자 스킬 습득 비용 테이블".into(), "character".into(), src, tp_in, tp_skip, tp_rows));
            }

            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_Atlas",
                "Atlas, Quests & Training DB",
                "ForeverSuite LoadOnDemand 서비스 NPC·교통편·직업 퀘스트·특수 퀘스트·도서관 책·스킬·게임 프리셋 DB",
                atlas_packs,
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 7. ForeverSuite_Data_MapPins (WorldMap Quest Start `!` pins from MapQuestStartData.lua 940KB)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapQuestStartData.lua", true, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ClassQuestLateData354.lua", false, &mut src)?;
            lua.load("if type(GJCompanion.LoadMapQuestPins) == 'function' then GJCompanion.LoadMapQuestPins() end")
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("LoadMapQuestPins failed: {e}"))?;

            let (p_in, p_skip, p_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local seenPin = {}
                local getTitle = (type(C.MapQuestLocalTitle) == "function") and C.MapQuestLocalTitle or nil
                local classQuests = type(C.ClassQuests) == "table" and C.ClassQuests or {}
                local function FallbackQuestTitle(qid)
                    local cq = classQuests[qid]
                    if type(cq) == "table" and type(cq.name) == "string" and cq.name ~= "" then
                        local up = string.upper(cq.name)
                        if not string.find(up, "<UNUSED>", 1, true) and not string.find(up, "<NYI>", 1, true) then
                            return cq.name
                        end
                    end
                    return nil
                end
                local mids = {}
                for mid in pairs(C.MapQuestStartZones or {}) do
                    if type(mid) == "number" then mids[#mids+1] = mid end
                end
                table.sort(mids)
                for _, mid in ipairs(mids) do
                    local blob = C.MapQuestStartZones[mid]
                    if type(blob) == "string" then
                        for line in string.gmatch(blob, "[^\r\n]+") do
                            inp = inp + 1
                            local f = {}
                            local start = 1
                            while true do
                                local sep = string.find(line, "|", start, true)
                                if sep then
                                    f[#f+1] = string.sub(line, start, sep - 1)
                                    start = sep + 1
                                else
                                    f[#f+1] = string.sub(line, start)
                                    break
                                end
                            end
                            local qid = tonumber(f[1])
                            local rx = tonumber(f[2])
                            local ry = tonumber(f[3])
                            if qid and rx and ry and rx >= 0 and rx <= 10000 and ry >= 0 and ry <= 10000 then
                                local minL = tonumber(f[4]) or 0
                                local faction = (f[5] and f[5] ~= "") and f[5] or "Both"
                                local prereq = tonumber(f[9]) or 0
                                local lvl = tonumber(f[13]) or minL
                                if minL > 0 and lvl < minL then
                                    lvl = minL
                                end
                                local npc = (f[14] and f[14] ~= "") and f[14] or ("퀘스트 #" .. tostring(qid))
                                local dedupKey = tostring(mid) .. ":" .. tostring(qid) .. ":" .. tostring(rx) .. ":" .. tostring(ry) .. ":" .. npc
                                if seenPin[dedupKey] then
                                    skip = skip + 1
                                else
                                    seenPin[dedupKey] = true
                                    local qTitle = getTitle and getTitle(qid) or nil
                                    if type(qTitle) ~= "string" or qTitle == "" then
                                        qTitle = FallbackQuestTitle(qid)
                                    end
                                    local row = {
                                        mapID = mid,
                                        questID = qid,
                                        x = rx / 10000.0,
                                        y = ry / 10000.0,
                                        level = lvl,
                                        minLevel = minL,
                                        faction = faction,
                                        prereqID = prereq,
                                        npc = npc,
                                    }
                                    if type(qTitle) == "string" and qTitle ~= "" then
                                        row.title = qTitle
                                    end
                                    rows[#rows+1] = row
                                end
                            else
                                skip = skip + 1
                            end
                        end
                    end
                end
                table.sort(rows, function(a,b)
                    if a.mapID ~= b.mapID then return a.mapID < b.mapID end
                    return a.questID < b.questID
                end)
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (st, prov) = stage_lod_addon(
                v2_root,
                "ForeverSuite_Data_MapPins",
                "WorldMap Quest Pins DB",
                "ForeverSuite LoadOnDemand 전 지역 월드맵 미수락 퀘스트(!) 시작 핀 DB",
                vec![("map_quest_starts".into(), "월드맵 미수락 퀘스트 시작 핀".into(), "map".into(), src, p_in, p_skip, p_rows)],
            )?;
            staged_addons.push(st);
            all_prov.extend(prov);
        }

        // ---------------------------------------------------------------------
        // 8. ForeverSuite_Data_Items (Full 1.56 MB ItemReferenceData5089 + EN<->KR Translation Tables)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            let has_ref = exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemReferenceData5089.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/ItemCatalogData315.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/ItemTranslation445.lua", false, &mut src)?;
            exec_zip_lua_patched(
                &lua,
                &mut archive,
                "GodJohnsonGoldBorder/TooltipTranslation438.lua",
                false,
                &mut src,
                &[("local exact={", "GJCompanion.TooltipExact438={")],
            )?;
            // Seed all itemIDs referenced by dungeon_loot, bis, and rewards so item_catalog achieves 100% referential integrity
            if !referenced_item_rows.is_empty() {
                let mut seed_lua = String::with_capacity(referenced_item_rows.len() * 140 + 64);
                seed_lua.push_str("GJCompanion._RefItemRows = {\n");
                for r in &referenced_item_rows {
                    seed_lua.push_str(r);
                    seed_lua.push_str(",\n");
                }
                seed_lua.push_str("}\n");
                lua.load(&seed_lua)
                    .set_name("_ref_item_seed")
                    .set_mode(ChunkMode::Text)
                    .exec()
                    .map_err(|e| anyhow::anyhow!("Failed loading referenced item seed: {e}"))?;
            }

            let mut item_packs = Vec::new();
            if has_ref || !referenced_item_rows.is_empty() {
                let (c_in, c_skip, c_rows) = collect_entries_from_lua(
                    &lua,
                    r#"
                    local C = GJCompanion
                    local data = (type(C.PrepareItemReferenceCatalog5089) == "function") and C.PrepareItemReferenceCatalog5089() or {}
                    local items = (type(data) == "table" and type(data.items) == "table") and data.items or {}
                    local db2Items = (type(C.ItemCatalogData315) == "table" and type(C.ItemCatalogData315.items) == "table") and C.ItemCatalogData315.items or {}
                    local trans = (type(C.ItemTranslations445) == "table" and type(C.ItemTranslations445.names) == "table") and C.ItemTranslations445.names or {}
                    local function IsPlaceholder(s)
                        return type(s) ~= "string" or s == "" or string.match(s, "^아이템 #%d+$") ~= nil
                    end
                    local refById = {}
                    for _, r in ipairs(C._RefItemRows or {}) do
                        if type(r) == "table" and type(r.itemID) == "number" and r.itemID > 0 then
                            local cur = refById[r.itemID]
                            if not cur then
                                refById[r.itemID] = r
                            else
                                if IsPlaceholder(cur.title) and (not IsPlaceholder(r.title)) then
                                    cur.title = r.title
                                end
                                if (cur.altName == nil or cur.altName == "") and type(r.altName) == "string" and r.altName ~= "" then
                                    cur.altName = r.altName
                                end
                                if (cur.itemLevel or 0) <= 0 and type(r.itemLevel) == "number" and r.itemLevel > 0 then
                                    cur.itemLevel = r.itemLevel
                                end
                                if (cur.quality or 1) <= 1 and type(r.quality) == "number" and r.quality > 1 then
                                    cur.quality = r.quality
                                end
                                if (cur.equipSlot or 0) <= 0 and type(r.equipSlot) == "number" and r.equipSlot > 0 then
                                    cur.equipSlot = r.equipSlot
                                end
                                if (cur.slot == nil or cur.slot == "") and type(r.slot) == "string" and r.slot ~= "" then
                                    cur.slot = r.slot
                                end
                            end
                        end
                    end
                    -- Deterministic itemID deduplication (idSet keys) and field precedence:
                    -- Title: ItemTranslations445 > ItemReferenceData5089 > refById > ItemCatalogData315 > enName.
                    -- Metadata: ItemReferenceData5089 > refById/ItemCatalogData315 (filtering <UNUSED>/<NYI>).
                    local idSet = {}
                    for id in pairs(items) do if type(id) == "number" and id > 0 then idSet[id] = true end end
                    for id in pairs(refById) do idSet[id] = true end
                    local function IsDummyDb2Name(s)
                        if type(s) ~= "string" or s == "" then return true end
                        local u = string.upper(s)
                        if string.find(u, "<UNUSED>", 1, true) or string.find(u, "<NYI>", 1, true)
                            or string.find(u, "DEPRECATED", 1, true) or string.find(u, "(OLD)", 1, true)
                            or string.find(u, "(TEST)", 1, true) or string.find(u, "[PH]", 1, true)
                        then
                            return true
                        end
                        if string.match(s, "^OLD[A-Z]") or string.match(s, "^OLD ") or string.match(s, "^zzOLD") or string.match(s, "^ZZOLD")
                            or string.match(s, "^TEST") or string.match(s, "^QA ") or string.match(s, "^PH ")
                            or string.match(s, "^Monster %-") or string.match(s, "^UNUSED") or string.match(s, "^DND")
                            or string.match(s, "^NPC ")
                        then
                            return true
                        end
                        return false
                    end
                    for id, dItem in pairs(db2Items) do
                        if type(id) == "number" and id > 0 and type(dItem) == "table"
                            and dItem.metadataMissing == false
                            and not IsDummyDb2Name(dItem.name)
                        then
                            idSet[id] = true
                        end
                    end
                    local ids = {}
                    for id in pairs(idSet) do ids[#ids+1] = id end
                    table.sort(ids)
                    local INV_NAME = {
                        [1]="머리",[2]="목",[3]="어깨",[4]="속옷",[5]="가슴",[6]="허리",[7]="다리",[8]="발",
                        [9]="손목",[10]="손",[11]="손가락",[12]="장신구",[13]="한손",[14]="방패",[15]="원거리",
                        [16]="등",[17]="양손",[18]="가방",[19]="휘장",[20]="가슴",[21]="주장비",[22]="보조장비",
                        [23]="보조장비",[25]="투척",[26]="원거리",[28]="성물",
                    }
                    local rows, inp, skip = {}, 0, 0
                    for _, id in ipairs(ids) do
                        inp = inp + 1
                        local it = items[id]
                        local rr = refById[id]
                        local db2 = db2Items[id]
                        local cand1 = trans[id]
                        local cand2 = (type(it) == "table") and (it.koName or it.name) or nil
                        local cand3 = (type(rr) == "table") and rr.title or nil
                        local cand4 = (type(db2) == "table" and type(db2.name) == "string") and db2.name or nil
                        local enName = (type(it) == "table" and type(it.enName) == "string" and it.enName ~= "") and it.enName
                            or ((type(it) == "table" and type(it.altName) == "string" and it.altName ~= "") and it.altName
                            or ((type(db2) == "table" and type(db2.altName) == "string" and db2.altName ~= "") and db2.altName
                            or ((type(rr) == "table" and type(rr.altName) == "string") and rr.altName or "")))
                        local title = nil
                        if not IsPlaceholder(cand1) then title = cand1
                        elseif not IsPlaceholder(cand2) then title = cand2
                        elseif not IsPlaceholder(cand3) then title = cand3
                        elseif not IsPlaceholder(cand4) then title = cand4
                        elseif not IsPlaceholder(enName) then title = enName
                        elseif rr and type(rr.title) == "string" and rr.title ~= "" then title = rr.title
                        end
                        if title then
                            local inv = (type(it) == "table" and type(it.inventoryType) == "number" and it.inventoryType > 0) and it.inventoryType
                                or ((type(db2) == "table" and type(db2.inventoryType) == "number" and db2.inventoryType > 0) and db2.inventoryType
                                or ((type(rr) == "table" and type(rr.equipSlot) == "number" and rr.equipSlot > 0) and rr.equipSlot or 0))
                            local slotName = INV_NAME[inv]
                                or ((type(db2) == "table" and type(db2.slot) == "string" and db2.slot ~= "") and db2.slot
                                or ((type(rr) == "table" and type(rr.slot) == "string") and rr.slot or ""))
                            local iconId = (type(it) == "table" and type(it.icon) == "number" and it.icon > 0) and it.icon
                                or ((type(db2) == "table" and type(db2.icon) == "number" and db2.icon > 0) and db2.icon or 0)
                            local classId = (type(it) == "table" and type(it.classID) == "number" and it.classID > 0) and it.classID
                                or ((type(db2) == "table" and type(db2.classID) == "number" and db2.classID > 0) and db2.classID or 0)
                            local quality = (type(it) == "table" and type(it.quality) == "number" and it.quality > 1) and it.quality
                                or ((type(rr) == "table" and type(rr.quality) == "number" and rr.quality > 0) and rr.quality
                                or ((type(db2) == "table" and type(db2.quality) == "number" and db2.quality >= 0) and db2.quality
                                or ((type(it) == "table" and type(it.quality) == "number") and it.quality or 1)))
                            local iLvl = (type(it) == "table" and type(it.itemLevel) == "number" and it.itemLevel > 0) and it.itemLevel
                                or ((type(rr) == "table" and type(rr.itemLevel) == "number" and rr.itemLevel > 0) and rr.itemLevel
                                or ((type(db2) == "table" and type(db2.itemLevel) == "number" and db2.itemLevel > 0) and db2.itemLevel or 0))
                            local setName = (type(it) == "table" and type(it.setName) == "string") and it.setName or ""
                            local zone = (setName ~= "") and ("세트 · " .. setName)
                                or (slotName ~= "" and slotName
                                or ((type(rr) == "table" and type(rr.zone) == "string" and rr.zone ~= "") and rr.zone or "아이템 도감"))
                            rows[#rows+1] = {
                                itemID = id,
                                title = title,
                                altName = enName,
                                quality = quality,
                                itemLevel = iLvl,
                                icon = iconId,
                                slot = slotName,
                                equipSlot = inv,
                                classID = classId,
                                setName = setName,
                                zone = zone,
                            }
                        else
                            skip = skip + 1
                        end
                    end
                    return { input = inp, skipped = skip, rows = rows }
                    "#,
                )?;
                if !c_rows.is_empty() {
                    item_packs.push(("item_catalog".into(), "전체 아이템 레퍼런스 카탈로그".into(), "item".into(), src.clone(), c_in, c_skip, c_rows));
                }
            }

            let (tr_in, tr_skip, tr_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local names = (type(C.ItemTranslations445) == "table" and type(C.ItemTranslations445.names) == "table") and C.ItemTranslations445.names or {}
                local nids = {}
                for id in pairs(names) do if type(id) == "number" then nids[#nids+1] = id end end
                table.sort(nids)
                for _, id in ipairs(nids) do
                    inp = inp + 1
                    local ko = names[id]
                    if type(ko) == "string" and ko ~= "" then
                        rows[#rows+1] = { kind = "item", itemID = id, ko = ko }
                    else
                        skip = skip + 1
                    end
                end
                local exact = C.TooltipExact438 or {}
                local eKeys = {}
                for k in pairs(exact) do if type(k) == "string" then eKeys[#eKeys+1] = k end end
                table.sort(eKeys)
                for _, k in ipairs(eKeys) do
                    inp = inp + 1
                    local v = exact[k]
                    if type(v) == "string" and v ~= "" then
                        rows[#rows+1] = { kind = "clause", en = k, ko = v }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;
            if !tr_rows.is_empty() {
                item_packs.push(("item_translations".into(), "아이템·툴팁 영한 번역 사전".into(), "item".into(), src.clone(), tr_in, tr_skip, tr_rows));
            }
            exec_zip_lua(&lua, &mut archive, "GodJohnsonBiSData/ItemSetCatalogData315.lua", false, &mut src)?;
            let (is_in, is_skip, is_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local sets = (type(C.ItemSetCatalogData315) == "table" and type(C.ItemSetCatalogData315.sets) == "table") and C.ItemSetCatalogData315.sets or {}
                local sids = {}
                for sid in pairs(sets) do if type(sid) == "number" then sids[#sids+1] = sid end end
                table.sort(sids)
                for _, sid in ipairs(sids) do
                    inp = inp + 1
                    local s = sets[sid]
                    if type(s) == "table" and type(s.name) == "string" and s.name ~= "" then
                        local itemIds = {}
                        for _, iid in ipairs(s.items or {}) do
                            if type(iid) == "number" and iid > 0 then itemIds[#itemIds+1] = tostring(iid) end
                        end
                        local bonusList = {}
                        for _, b in ipairs(s.bonuses or {}) do
                            if type(b) == "table" then
                                bonusList[#bonusList+1] = { th = tonumber(b.threshold) or 0, txt = tostring(b.description or b.name or "") }
                            end
                        end
                        table.sort(bonusList, function(a, b) return a.th < b.th end)
                        local bParts = {}
                        for _, b in ipairs(bonusList) do
                            if b.txt ~= "" then
                                bParts[#bParts+1] = "(" .. tostring(b.th) .. "세트) " .. b.txt
                            end
                        end
                        rows[#rows+1] = {
                            setID = sid,
                            title = s.name,
                            itemCount = #itemIds,
                            itemIDsCsv = table.concat(itemIds, ","),
                            zone = "세트 · " .. tostring(#itemIds) .. "부위",
                            note = table.concat(bParts, "\n"),
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;
            if !is_rows.is_empty() {
                item_packs.push(("item_sets".into(), "클래식·포에버 장비 세트 보너스 도감".into(), "item".into(), src, is_in, is_skip, is_rows));
            }
            if !item_packs.is_empty() {
                let (st, prov) = stage_lod_addon(
                    v2_root,
                    "ForeverSuite_Data_Items",
                    "Full Item Catalog & Translation DB",
                    "ForeverSuite LoadOnDemand 전체 아이템 레퍼런스 카탈로그(1.56MB) 및 영한 툴팁 번역 사전",
                    item_packs,
                )?;
                staged_addons.push(st);
                all_prov.extend(prov);
            }
        }

        // ---------------------------------------------------------------------
        // 9. ForeverSuite_Data_QuestExtra (Dialogue Routes, Interaction Targets, Collection, Starters, Escorts, QuickTips, Growth)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            lua.load("GJCompanion.QuestObjectiveTargets = {}").set_mode(ChunkMode::Text).exec().ok();
            exec_zip_lua_patched(
                &lua, &mut archive, "GodJohnsonGoldBorder/QuestDialogueRoutes.lua", false, &mut src,
                &[("local finish={", "GJCompanion.QuestDialogueFinish={")],
            )?;
            exec_zip_lua_patched(
                &lua, &mut archive, "GodJohnsonGoldBorder/QuestInteractionTargets196.lua", false, &mut src,
                &[("local additions={", "GJCompanion.QuestInteractionAdditions={")],
            )?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/QuestCollectionData447.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/QuestStarterData424.lua", false, &mut src)?;
            exec_zip_lua_patched(
                &lua, &mut archive, "GodJohnsonGoldBorder/EscortQuests249.lua", false, &mut src,
                &[("local escorts = {", "GJCompanion.EscortQuestsMap = {")],
            )?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/QuestPracticalTips279.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/QuickTipsData428.lua", false, &mut src)?;
            exec_zip_lua_patched(
                &lua, &mut archive, "GodJohnsonGoldBorder/GrowthGuideData5042.lua", false, &mut src,
                &[("local tips={", "GJCompanion.GrowthTips5042={")],
            )?;

            let (mut qr_in, qr_skip, mut qr_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local fIds = {}
                for qid in pairs(C.QuestDialogueFinish or {}) do if type(qid) == "number" then fIds[#fIds+1] = qid end end
                table.sort(fIds)
                for _, qid in ipairs(fIds) do
                    inp = inp + 1
                    local f = C.QuestDialogueFinish[qid]
                    if type(f) == "table" and type(f[1]) == "number" and f[1] > 0 and f[1] < 1e9 and f[1] == f[1] and math.floor(f[1]) == f[1]
                        and type(f[2]) == "number" and type(f[3]) == "number"
                    then
                        local nx, ny = f[2], f[3]
                        if nx > 1 or ny > 1 then nx, ny = nx / 100.0, ny / 100.0 end
                        if nx == nx and ny == ny and nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1
                            and not (f[1] == 1453 and ny < 0.23)
                        then
                            rows[#rows+1] = {
                                kind = "dialogue",
                                questID = qid,
                                mapID = f[1],
                                x = nx,
                                y = ny,
                                title = tostring(f[4] or ("퀘스트 #" .. tostring(qid))),
                            }
                        else
                            skip = skip + 1
                        end
                    else
                        skip = skip + 1
                    end
                end
                local aIds = {}
                for qid in pairs(C.QuestInteractionAdditions or {}) do if type(qid) == "number" then aIds[#aIds+1] = qid end end
                table.sort(aIds)
                for _, qid in ipairs(aIds) do
                    for _, obj in ipairs(C.QuestInteractionAdditions[qid] or {}) do
                        inp = inp + 1
                        if type(obj) == "table" and type(obj.name) == "string" and obj.name ~= "" then
                            local tLabels, seenLbl = {}, {}
                            for _, tg in ipairs(obj.targets or {}) do
                                if type(tg) == "table" and tg.label then
                                    local lbl = tostring(tg.label)
                                    if lbl ~= "" and not seenLbl[lbl] then
                                        seenLbl[lbl] = true
                                        tLabels[#tLabels+1] = lbl
                                    end
                                end
                            end
                            rows[#rows+1] = {
                                kind = "interact",
                                questID = qid,
                                itemID = type(obj.itemID) == "number" and obj.itemID or 0,
                                count = type(obj.count) == "number" and obj.count or 1,
                                action = tostring(obj.action or "interact"),
                                title = obj.name,
                                note = table.concat(tLabels, " / "),
                            }
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;
            if !dungeon_turnin_route_rows.is_empty() {
                let mut seen_turnin_qids = std::collections::HashSet::new();
                for r in &qr_rows {
                    if r.contains("kind=\"dialogue\"") && r.contains("mapID=") && r.contains("x=") && r.contains("y=") {
                        if let Some(pos) = r.find("questID=") {
                            let rest = &r[pos + 8..];
                            let digits: String = rest.chars().take_while(|c| c.is_ascii_digit()).collect();
                            if !digits.is_empty() {
                                seen_turnin_qids.insert(digits);
                            }
                        }
                    }
                }
                for tr in &dungeon_turnin_route_rows {
                    let qid_key = tr.find("questID=").map(|pos| {
                        tr[pos + 8..].chars().take_while(|c| c.is_ascii_digit()).collect::<String>()
                    }).unwrap_or_default();
                    if !qid_key.is_empty() && seen_turnin_qids.insert(qid_key) {
                        qr_rows.push(tr.clone());
                        qr_in += 1;
                    }
                }
            }

            let (qc_in, qc_skip, qc_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local items = (type(C.QuestCollectionData447) == "table" and type(C.QuestCollectionData447.items) == "table") and C.QuestCollectionData447.items or {}
                local ids = {}
                for id in pairs(items) do if type(id) == "number" then ids[#ids+1] = id end end
                table.sort(ids)
                for _, id in ipairs(ids) do
                    inp = inp + 1
                    local it = items[id]
                    if type(it) == "table" and type(it.name) == "string" and it.name ~= "" then
                        local qList, iList = {}, {}
                        for qid in pairs(it.quests or {}) do if type(qid) == "number" then qList[#qList+1] = tostring(qid) end end
                        for iid in pairs(it.instances or {}) do if type(iid) == "number" then iList[#iList+1] = tostring(iid) end end
                        table.sort(qList); table.sort(iList)
                        rows[#rows+1] = {
                            itemID = id,
                            title = it.name,
                            altName = tostring(it.en or ""),
                            questsCsv = table.concat(qList, ","),
                            instancesCsv = table.concat(iList, ","),
                            generalDrop = it.generalDrop == true,
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (qs_in, qs_skip, qs_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                for _, r in ipairs(C.QuestStarterRecords4024 or {}) do
                    inp = inp + 1
                    if type(r) == "table" and type(r.itemID) == "number" then
                        local qList, nList = {}, {}
                        for _, qid in ipairs(r.quests or {}) do qList[#qList+1] = tostring(qid) end
                        for _, nid in ipairs(r.npcs or {}) do nList[#nList+1] = tostring(nid) end
                        rows[#rows+1] = {
                            itemID = r.itemID,
                            minLevel = type(r.minLevel) == "number" and r.minLevel or 0,
                            faction = tostring(r.faction or "Both"),
                            questsCsv = table.concat(qList, ","),
                            npcsCsv = table.concat(nList, ","),
                        }
                    else
                        skip = skip + 1
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            // Extract real inline escort names/notes from EscortQuests249.lua comments so ZERO synthetic placeholder copy is generated
            {
                let mut escort_comment_lua = String::from("GJCompanion.EscortComments = {\n");
                if let Some(raw) = read_zip_lua(&mut archive, "GodJohnsonGoldBorder/EscortQuests249.lua")? {
                    for line in raw.lines() {
                        let trimmed = line.trim();
                        if let Some(rest) = trimmed.strip_prefix('[') {
                            if let Some((id_str, after_id)) = rest.split_once(']') {
                                if let Ok(qid) = id_str.trim().parse::<u32>() {
                                    if let Some((_, comment)) = after_id.split_once("--") {
                                        let trimmed_comment = comment.trim();
                                        if !trimmed_comment.is_empty() {
                                            let escaped = lua_escape(trimmed_comment);
                                            escort_comment_lua.push_str(&format!("  [{qid}] = {escaped},\n"));
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                escort_comment_lua.push_str("}\n");
                lua.load(&escort_comment_lua).set_mode(ChunkMode::Text).exec().ok();
            }

            let (qt_in, qt_skip, qt_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local comments = C.EscortComments or {}
                local eIds = {}
                for qid in pairs(C.EscortQuestsMap or {}) do if type(qid) == "number" then eIds[#eIds+1] = qid end end
                table.sort(eIds)
                for _, qid in ipairs(eIds) do
                    inp = inp + 1
                    local desc = comments[qid]
                    if type(desc) == "string" and desc ~= "" then
                        rows[#rows+1] = {
                            kind = "escort",
                            questID = qid,
                            title = "[호위] " .. desc,
                            category = "escort",
                            summary = "호위 대상: " .. desc .. " (퀘스트 #" .. tostring(qid) .. ")",
                            note = "호위 대상: " .. desc .. " · 퀘스트 #" .. tostring(qid) .. " (Forever 1.60.1 검증 호위 단계). 선행 몹 정리 및 파티 동행을 권장합니다.",
                        }
                    else
                        skip = skip + 1
                    end
                end
                for _, qt in ipairs(C.QuickTipsData428 or {}) do
                    inp = inp + 1
                    if type(qt) == "table" and type(qt.title) == "string" then
                        local loc = (type(qt.locations) == "table" and type(qt.locations[1]) == "table") and qt.locations[1] or nil
                        local mapID = (loc and type(loc.mapID) == "number") and loc.mapID or nil
                        local lx = (loc and type(loc.x) == "number") and (loc.x > 1 and (loc.x / 100.0) or loc.x) or nil
                        local ly = (loc and type(loc.y) == "number") and (loc.y > 1 and (loc.y / 100.0) or loc.y) or nil
                        local row = {
                            kind = "quicktip",
                            key = tostring(qt.key or ""),
                            category = tostring(qt.category or "general"),
                            title = qt.title,
                            summary = tostring(qt.summary or ""),
                            meta = tostring(qt.meta or ""),
                            note = tostring(qt.body or ""),
                        }
                        if mapID and lx and ly then
                            row.mapID = mapID
                            row.x = lx
                            row.y = ly
                        end
                        rows[#rows+1] = row
                    end
                end
                local gKeys = {}
                for k in pairs(C.GrowthTips5042 or {}) do gKeys[#gKeys+1] = tostring(k) end
                table.sort(gKeys)
                for _, k in ipairs(gKeys) do
                    inp = inp + 1
                    local g = C.GrowthTips5042[k]
                    if type(g) == "table" and type(g.title) == "string" then
                        rows[#rows+1] = {
                            kind = "growth",
                            key = k,
                            category = "growth",
                            title = g.title,
                            note = table.concat(g.lines or {}, "\n"),
                        }
                    end
                end
                if type(C.KrolPreparationWarning279) == "string" and C.KrolPreparationWarning279 ~= "" then
                    inp = inp + 1
                    rows[#rows+1] = { kind = "practical", key = "krol_warn", category = "dungeon", title = "크롤도크 보루 사전 준비 주의", note = C.KrolPreparationWarning279 }
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            exec_zip_lua_patched(
                &lua, &mut archive, "GodJohnsonGoldBorder/BagQuestItemGuide347.lua", false, &mut src,
                &[
                    ("local librams={", "GJCompanion.BagLibrams347={"),
                    ("local quests={", "GJCompanion.BagQuests347={"),
                    ("local itemUses={", "GJCompanion.BagItemUses347={"),
                ],
            )?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/CompletedQuestItemData.lua", false, &mut src)?;
            let (bq_in, bq_skip, bq_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local lids = {}
                for iid in pairs(C.BagLibrams347 or {}) do if type(iid) == "number" then lids[#lids+1] = iid end end
                table.sort(lids)
                for _, iid in ipairs(lids) do
                    inp = inp + 1
                    local lb = C.BagLibrams347[iid]
                    if type(lb) == "table" and type(lb.effect) == "string" then
                        local mats = type(lb.materials) == "table" and table.concat(lb.materials, " · ") or ""
                        rows[#rows+1] = {
                            kind = "libram",
                            itemID = iid,
                            title = "[성서 마부] " .. lb.effect,
                            zone = tostring(lb.place or "성서 반납"),
                            npc = tostring(lb.npc or ""),
                            note = "효과: " .. lb.effect .. "\n재료: " .. mats .. "\n반납: " .. tostring(lb.npc or "") .. " (" .. tostring(lb.place or "") .. ")" .. (lb.condition and ("\n조건: " .. tostring(lb.condition)) or ""),
                        }
                    else skip = skip + 1 end
                end
                -- BagQuestItemGuide347 contact[2] is strictly Questie AreaTableID (never uiMapID); map explicitly to Forever 1.60.1 uiMapID.
                -- Forever 1.60.1 custom AreaID 16593 (Zephras Isle: Sendal Forest / Valanar) -> uiMapID 2521 (verified against MapQuestStartData quest 92466).
                local AREA_TO_UIMAP = {
                    [1]=1426, [3]=1418, [4]=1419, [8]=1435, [10]=1431, [11]=1437, [12]=1429,
                    [14]=1411, [15]=1445, [16]=1447, [17]=1413, [28]=1422, [33]=1434, [36]=1416,
                    [38]=1432, [40]=1436, [41]=1430, [44]=1433, [45]=1417, [46]=1428, [47]=1425,
                    [51]=1427, [85]=1420, [130]=1421, [139]=1423, [141]=1438, [148]=1439,
                    [215]=1412, [267]=1424, [331]=1440, [357]=1444, [361]=1448, [400]=1441,
                    [405]=1443, [406]=1442, [440]=1446, [490]=1449, [493]=1450, [618]=1452,
                    [1377]=1451, [1497]=1458, [1519]=1453, [1537]=1455, [1637]=1454,
                    [1638]=1456, [1657]=1457, [16593]=2521,
                }
                local qMap = type(C.BagQuests347) == "table" and C.BagQuests347 or {}
                local uids = {}
                for iid in pairs(C.BagItemUses347 or {}) do if type(iid) == "number" then uids[#uids+1] = iid end end
                table.sort(uids)
                for _, iid in ipairs(uids) do
                    inp = inp + 1
                    local uses = C.BagItemUses347[iid]
                    if type(uses) == "table" and #uses > 0 then
                        local qids, descParts = {}, {}
                        local firstNpc, firstZone = "", ""
                        local firstMap, firstX, firstY = nil, nil, nil
                        for _, u in ipairs(uses) do
                            local qid = type(u) == "table" and tonumber(u[1]) or nil
                            if qid then
                                qids[#qids+1] = tostring(qid)
                                local q = qMap[qid]
                                if type(q) == "table" then
                                    local qn = tostring(q.name or ("퀘스트 #" .. tostring(qid)))
                                    local ct = type(q.contact) == "table" and q.contact or nil
                                    local npcStr = ct and tostring(ct[1] or "") or ""
                                    local zStr = ct and tostring(ct[3] or "") or ""
                                    if zStr == "" and ct and ct[2] == 16593 then
                                        zStr = "제프라스 섬"
                                    end
                                    if firstNpc == "" and npcStr ~= "" then firstNpc = npcStr end
                                    if firstZone == "" and zStr ~= "" then firstZone = zStr end
                                    if not firstMap and ct and type(ct[2]) == "number" and type(ct[4]) == "number" and type(ct[5]) == "number" then
                                        -- Strictly map AreaTableID via AREA_TO_UIMAP only (never mix AreaTableID & uiMapID namespaces)
                                        local resolvedMap = AREA_TO_UIMAP[ct[2]]
                                        local cx, cy = ct[4], ct[5]
                                        if cx > 1 or cy > 1 then cx, cy = cx / 100.0, cy / 100.0 end
                                        if type(resolvedMap) == "number" and cx >= 0 and cx <= 1 and cy >= 0 and cy <= 1 then
                                            firstMap, firstX, firstY = resolvedMap, cx, cy
                                        end
                                    end
                                    descParts[#descParts+1] = qn .. (npcStr ~= "" and (" → " .. npcStr) or "") .. (zStr ~= "" and (" (" .. zStr .. ")") or "")
                                end
                            end
                        end
                        if #qids > 0 then
                            local row = {
                                kind = "quest_use",
                                itemID = iid,
                                questsCsv = table.concat(qids, ","),
                                title = (#descParts > 0) and descParts[1] or ("가방 퀘스트 용도 #" .. tostring(iid)),
                                zone = (firstZone ~= "" and firstZone or "가방 퀘스트 용도"),
                                npc = firstNpc,
                                note = table.concat(descParts, "\n"),
                            }
                            if firstMap then row.mapID = firstMap; row.x = firstX; row.y = firstY end
                            rows[#rows+1] = row
                        else skip = skip + 1 end
                    else skip = skip + 1 end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;
            let (cq_in, cq_skip, cq_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local qNames = type(C.CompletedQuestItemQuestNames4221) == "table" and C.CompletedQuestItemQuestNames4221 or {}
                local iids = {}
                for iid in pairs(C.CompletedQuestItemUses or {}) do if type(iid) == "number" then iids[#iids+1] = iid end end
                table.sort(iids)
                for _, iid in ipairs(iids) do
                    inp = inp + 1
                    local qlist = C.CompletedQuestItemUses[iid]
                    if type(qlist) == "table" and #qlist > 0 then
                        local qids, names = {}, {}
                        for _, qid in ipairs(qlist) do
                            if type(qid) == "number" and qid > 0 then
                                qids[#qids+1] = tostring(qid)
                                if type(qNames[qid]) == "string" and qNames[qid] ~= "" then
                                    names[#names+1] = qNames[qid]
                                end
                            end
                        end
                        if #qids > 0 then
                            rows[#rows+1] = {
                                itemID = iid,
                                questsCsv = table.concat(qids, ","),
                                questNames = table.concat(names, ", "),
                            }
                        else skip = skip + 1 end
                    else skip = skip + 1 end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let mut qx_packs = Vec::new();
            if !qr_rows.is_empty() { qx_packs.push(("quest_routes".into(), "퀘스트 대화 루트·상호작용 대상".into(), "quest".into(), src.clone(), qr_in, qr_skip, qr_rows)); }
            if !qc_rows.is_empty() { qx_packs.push(("quest_collection".into(), "퀘스트 수집 완료 알림 데이터".into(), "quest".into(), src.clone(), qc_in, qc_skip, qc_rows)); }
            if !qs_rows.is_empty() { qx_packs.push(("quest_starters".into(), "퀘스트 시작 아이템·드랍처 힌트".into(), "quest".into(), src.clone(), qs_in, qs_skip, qs_rows)); }
            if !qt_rows.is_empty() { qx_packs.push(("quest_tips".into(), "호위 퀘스트·퀵 팁·성장 가이드".into(), "quest".into(), src.clone(), qt_in, qt_skip, qt_rows)); }
            if !bq_rows.is_empty() { qx_packs.push(("bag_quest_items".into(), "가방 성서·계약서·퀘스트 용도 가이드".into(), "quest".into(), src.clone(), bq_in, bq_skip, bq_rows)); }
            if !cq_rows.is_empty() { qx_packs.push(("completed_quest_items".into(), "완료된 일회성 퀘스트 아이템 정리 인덱스".into(), "quest".into(), src, cq_in, cq_skip, cq_rows)); }
            if !qx_packs.is_empty() {
                let (st, prov) = stage_lod_addon(
                    v2_root,
                    "ForeverSuite_Data_QuestExtra",
                    "Quest Routes, Tips & Growth DB",
                    "ForeverSuite LoadOnDemand 퀘스트 대화 루트·상호작용·수집 알림·호위·퀵팁·성장 가이드 전체 DB",
                    qx_packs,
                )?;
                staged_addons.push(st);
                all_prov.extend(prov);
            }
        }

        // ---------------------------------------------------------------------
        // 10. ForeverSuite_Data_MapExtra (WorldMap Fog-of-War Reveal + Gather & Pet Heatmaps)
        // ---------------------------------------------------------------------
        {
            let lua = create_sandboxed_lua()?;
            let mut src = Vec::new();
            exec_zip_lua(&lua, &mut archive, "GodJohnsonGoldBorder/MapRevealData.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonAtlasData/GatherHeatmapData411.lua", false, &mut src)?;
            exec_zip_lua(&lua, &mut archive, "GodJohnsonHunterPetData/PetHeatmapData4115.lua", false, &mut src)?;

            let (mr_in, mr_skip, mr_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local mids = {}
                for mid in pairs(C.MapRevealData or {}) do if type(mid) == "number" then mids[#mids+1] = mid end end
                table.sort(mids)
                for _, mid in ipairs(mids) do
                    for _, ov in ipairs(C.MapRevealData[mid] or {}) do
                        inp = inp + 1
                        if type(ov) == "table" and type(ov.files) == "table" and #ov.files > 0 then
                            local fl = {}
                            for _, fid in ipairs(ov.files) do fl[#fl+1] = tostring(fid) end
                            rows[#rows+1] = {
                                mapID = mid,
                                w = type(ov.w) == "number" and ov.w or 256,
                                h = type(ov.h) == "number" and ov.h or 256,
                                x = type(ov.x) == "number" and ov.x or 0,
                                y = type(ov.y) == "number" and ov.y or 0,
                                filesCsv = table.concat(fl, ","),
                            }
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (gh_in, gh_skip, gh_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local function rewriteMedia(p)
                    if type(p) ~= "string" then return "" end
                    return (string.gsub(p, "Interface\\AddOns\\GodJohnsonGoldBorder\\Media\\", "Interface\\AddOns\\ForeverSuite_Media_Assets\\"))
                end
                local iIds = {}
                for iid in pairs(C.GatherHeatmapData411 or {}) do if type(iid) == "number" then iIds[#iIds+1] = iid end end
                table.sort(iIds)
                for _, iid in ipairs(iIds) do
                    local byMap = C.GatherHeatmapData411[iid]
                    local mIds = {}
                    for mid in pairs(byMap or {}) do if type(mid) == "number" then mIds[#mIds+1] = mid end end
                    table.sort(mIds)
                    for _, mid in ipairs(mIds) do
                        inp = inp + 1
                        local rec = byMap[mid]
                        if type(rec) == "table" and type(rec.file) == "string" then
                            local tc = rec.texCoord or {0,1,0,1}
                            rows[#rows+1] = {
                                itemID = iid,
                                mapID = mid,
                                points = type(rec.points) == "number" and rec.points or 0,
                                file = rewriteMedia(rec.file),
                                u1 = type(tc[1]) == "number" and tc[1] or 0,
                                u2 = type(tc[2]) == "number" and tc[2] or 1,
                                v1 = type(tc[3]) == "number" and tc[3] or 0,
                                v2 = type(tc[4]) == "number" and tc[4] or 1,
                            }
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let (ph_in, ph_skip, ph_rows) = collect_entries_from_lua(
                &lua,
                r#"
                local C = GJCompanion
                local rows, inp, skip = {}, 0, 0
                local function rewriteMedia(p)
                    if type(p) ~= "string" then return "" end
                    return (string.gsub(p, "Interface\\AddOns\\GodJohnsonGoldBorder\\Media\\", "Interface\\AddOns\\ForeverSuite_Media_Assets\\"))
                end
                local ph = C.PetHeatmapData4115 or {}
                local sprites = ph.sprites or {}
                local petsMap = ph.pets or {}
                local npcIds = {}
                for nid in pairs(petsMap) do if type(nid) == "number" then npcIds[#npcIds+1] = nid end end
                table.sort(npcIds)
                for _, nid in ipairs(npcIds) do
                    for _, rec in ipairs(petsMap[nid] or {}) do
                        inp = inp + 1
                        local sp = (type(rec) == "table" and type(rec.sprite) == "number") and sprites[rec.sprite] or nil
                        if sp and type(sp.file) == "string" and type(rec.mapID) == "number" and type(rec.rect) == "table" then
                            local uv = sp.uv or {0,1,0,1}
                            local rc = rec.rect
                            rows[#rows+1] = {
                                npcID = nid,
                                mapID = rec.mapID,
                                points = type(rec.points) == "number" and rec.points or 0,
                                file = rewriteMedia(sp.file),
                                u1 = type(uv[1]) == "number" and uv[1] or 0,
                                u2 = type(uv[2]) == "number" and uv[2] or 1,
                                v1 = type(uv[3]) == "number" and uv[3] or 0,
                                v2 = type(uv[4]) == "number" and uv[4] or 1,
                                x0 = type(rc[1]) == "number" and rc[1] or 0,
                                x1 = type(rc[2]) == "number" and rc[2] or 1,
                                y0 = type(rc[3]) == "number" and rc[3] or 0,
                                y1 = type(rc[4]) == "number" and rc[4] or 1,
                            }
                        else
                            skip = skip + 1
                        end
                    end
                end
                return { input = inp, skipped = skip, rows = rows }
                "#,
            )?;

            let mut mx_packs = Vec::new();
            if !mr_rows.is_empty() { mx_packs.push(("map_reveal".into(), "월드맵 미탐험 지역 밝히기 오버레이".into(), "map".into(), src.clone(), mr_in, mr_skip, mr_rows)); }
            if !gh_rows.is_empty() { mx_packs.push(("gather_heatmap".into(), "채집물(약초·광맥) 밀도 히트맵".into(), "map".into(), src.clone(), gh_in, gh_skip, gh_rows)); }
            if !ph_rows.is_empty() { mx_packs.push(("pet_heatmap".into(), "사냥꾼 야수 출현 밀도 히트맵".into(), "map".into(), src, ph_in, ph_skip, ph_rows)); }
            if !mx_packs.is_empty() {
                let (st, prov) = stage_lod_addon(
                    v2_root,
                    "ForeverSuite_Data_MapExtra",
                    "WorldMap Reveal & Heatmaps DB",
                    "ForeverSuite LoadOnDemand 월드맵 미탐험 밝히기·채집 히트맵·야수 히트맵 전체 DB",
                    mx_packs,
                )?;
                staged_addons.push(st);
                all_prov.extend(prov);
            }
        }

        // ---------------------------------------------------------------------
        // 11. ForeverSuite_Media_Assets (LoD Binary Media Pack: Dungeon Maps, Arrows, Heatmaps, Sounds, Fonts)
        // ---------------------------------------------------------------------
        {
            let addon_name = "ForeverSuite_Media_Assets";
            let target_dir = v2_root.join(addon_name);
            let pid = std::process::id();
            let stage_dir = v2_root.join(format!(".{addon_name}.stage.{pid}"));
            let prev_dir = v2_root.join(format!(".{addon_name}.prev.{pid}"));
            if stage_dir.exists() {
                fs::remove_dir_all(&stage_dir)?;
            }
            fs::create_dir_all(&stage_dir)?;

            let mut copied_count = 0usize;
            let mut sound_files: Vec<String> = Vec::new();
            let mut font_files: Vec<String> = Vec::new();
            let mut map_files: Vec<String> = Vec::new();
            let mut arrow_files: Vec<String> = Vec::new();
            let prefix = "GodJohnsonGoldBorder/Media/";

            let mut cumulative_media_bytes: u64 = 0;
            for i in 0..archive.len() {
                let entry = archive.by_index(i)?;
                if entry.is_dir() || entry.is_symlink() {
                    continue;
                }
                if entry.enclosed_name().is_none() {
                    continue;
                }
                let name = entry.name().to_string();
                let Some(rel) = name.strip_prefix(prefix) else {
                    continue;
                };
                if !is_safe_rel_zip_path(rel) {
                    continue;
                }
                let low = rel.to_lowercase();
                let is_source_dir = Path::new(rel).parent().map_or(false, |p| {
                    p.components().any(|c| {
                        c.as_os_str()
                            .to_str()
                            .map_or(false, |s| s.to_ascii_lowercase().ends_with("source"))
                    })
                });
                let keep = if rel.starts_with("Maps/") && !is_source_dir && (low.ends_with(".tga") || low.ends_with(".blp")) {
                    map_files.push(rel.to_string());
                    true
                } else if rel.starts_with("Dungeon4130/") && (low.ends_with(".tga") || low.ends_with(".blp")) {
                    map_files.push(rel.to_string());
                    true
                } else if rel.starts_with("Arrows/") && low.ends_with(".tga") {
                    arrow_files.push(rel.to_string());
                    true
                } else if (rel.starts_with("GatherHeat4110/") || rel.starts_with("PetHeat4115/")) && low.ends_with(".tga") {
                    true
                } else if rel.starts_with("Fonts/") && (low.ends_with(".ttf") || low.ends_with(".otf")) {
                    font_files.push(rel.to_string());
                    true
                } else if rel.starts_with("Notifications/") && (low.ends_with(".ogg") || low.ends_with(".wav") || low.ends_with(".mp3")) {
                    // Keep 4 volume steps (_25/_50/_75/_100) + non-suffixed clips for crisp volume control without CVar writes
                    let stem = low.rsplit('/').next().unwrap_or("");
                    let keep_snd = stem.ends_with("_25.ogg")
                        || stem.ends_with("_50.ogg")
                        || stem.ends_with("_75.ogg")
                        || stem.ends_with("_100.ogg")
                        || !stem.contains('_')
                        || stem.ends_with(".wav")
                        || stem.ends_with(".mp3");
                    if keep_snd {
                        sound_files.push(rel.to_string());
                    }
                    keep_snd
                } else {
                    false
                };
                if !keep {
                    continue;
                }
                if entry.size() > MAX_ZIP_ENTRY_BYTES {
                    continue;
                }
                let dst = stage_dir.join(rel);
                if let Some(parent) = dst.parent() {
                    fs::create_dir_all(parent)?;
                }
                let mut buf = Vec::with_capacity(entry.size().min(1024 * 1024) as usize);
                let mut limited = entry.take(MAX_ZIP_ENTRY_BYTES + 1);
                limited.read_to_end(&mut buf)?;
                if buf.len() as u64 > MAX_ZIP_ENTRY_BYTES {
                    bail!("Media ZIP entry decompressed past safety cap: {rel}");
                }
                cumulative_media_bytes = cumulative_media_bytes.saturating_add(buf.len() as u64);
                if cumulative_media_bytes > MAX_ARCHIVE_TOTAL_BYTES {
                    bail!("Cumulative media ZIP extraction exceeded safety cap ({MAX_ARCHIVE_TOTAL_BYTES} bytes)");
                }
                fs::write(&dst, &buf)?;
                copied_count += 1;
            }

            let extracted_count = copied_count;
            if extracted_count > 0 {
                // Preserve bespoke local UI/ and Icons/ art kits across media regeneration
                let mut preserved_ui_tgas = 0usize;
                let mut preserved_icon_tgas = 0usize;
                for sub in ["UI", "Icons"] {
                    let src_sub = target_dir.join(sub);
                    if src_sub.is_dir() {
                        let dst_sub = stage_dir.join(sub);
                        fs::create_dir_all(&dst_sub)?;
                        for entry in fs::read_dir(&src_sub)? {
                            let entry = entry?;
                            let p = entry.path();
                            if p.is_file() && !p.is_symlink() {
                                if let Some(fname) = p.file_name() {
                                    fs::copy(&p, dst_sub.join(fname))?;
                                    if p.extension().and_then(|s| s.to_str()).map(|s| s.eq_ignore_ascii_case("tga")).unwrap_or(false) {
                                        if sub == "UI" {
                                            preserved_ui_tgas += 1;
                                        } else {
                                            preserved_icon_tgas += 1;
                                        }
                                        copied_count += 1;
                                    }
                                }
                            }
                        }
                    }
                }
                sound_files.sort();
                font_files.sort();
                map_files.sort();
                arrow_files.sort();
                let manifest_lua = format!(
                    "-- Auto-generated ForeverSuite Media Assets Manifest\n\
_G.ForeverSuiteMediaAssets = {{\n\
    root = \"Interface\\\\AddOns\\\\ForeverSuite_Media_Assets\\\\\",\n\
    counts = {{ total = {}, maps = {}, arrows = {}, sounds = {}, fonts = {}, ui = {}, icons = {} }},\n\
}}\n",
                    copied_count,
                    map_files.len(),
                    arrow_files.len(),
                    sound_files.len(),
                    font_files.len(),
                    preserved_ui_tgas,
                    preserved_icon_tgas
                );
                full_moon::parse(&manifest_lua)
                    .map_err(|e| anyhow::anyhow!("Invalid AssetsManifest.lua: {e:?}"))?;
                fs::write(stage_dir.join("AssetsManifest.lua"), manifest_lua.as_bytes())?;
                let media_ver = read_core_toc_version(v2_root)?;
                let toc = format!(
                    "## Interface: 16001, 120105\n\
## Title: |cffd4af37Forever|rSuite · Media Assets (LoD)\n\
## Notes: ForeverSuite LoadOnDemand 던전 내부 지도·화살표·히트맵·알림음·한글 폰트 통합 미디어 팩\n\
## Author: Youngseo Cho\n\
## Version: {media_ver}\n\
## LoadOnDemand: 1\n\
## Dependencies: ForeverSuite\n\n\
AssetsManifest.lua\n"
                );
                fs::write(stage_dir.join(format!("{addon_name}.toc")), toc.as_bytes())?;
                staged_addons.push(StagedAddon {
                    stage_dir,
                    target_dir,
                    prev_dir,
                });
                all_prov.push(GjPackProvenance {
                    addon_name: addon_name.to_string(),
                    pack_id: "media_assets".into(),
                    title: "던전 내부 지도·화살표·히트맵·알림음·한글 폰트 통합 미디어".into(),
                    source_files: vec!["Media/Maps".into(), "Media/Dungeon4130".into(), "Media/Arrows".into(), "Media/Notifications".into(), "Media/Fonts".into()],
                    input_count: copied_count,
                    output_count: copied_count,
                    skipped_count: 0,
                    shards: 1,
                    output_sha256: sha256_bytes(manifest_lua.as_bytes()),
                });
            } else {
                let _ = fs::remove_dir_all(&stage_dir);
            }
        }

        Ok(())
    })();

    if let Err(err) = stage_res {
        for s in &staged_addons {
            let _ = fs::remove_dir_all(&s.stage_dir);
        }
        return Err(err);
    }

    let data_dir = v2_root.join("ForeverSuite_Data");
    fs::create_dir_all(&data_dir)?;
    let manifest = GjBuildManifest {
        generator: format!("fsx {}", env!("CARGO_PKG_VERSION")),
        source_zip: zip_path
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("Legacy_addons_backup.zip")
            .to_string(),
        source_zip_sha256: zip_sha,
        packs: all_prov,
    };
    let manifest_json = serde_json::to_string_pretty(&manifest)? + "\n";
    // Auto-sync v2/ForeverSuite_Data/manifest.lua with core version, upstream source, epoch, and full sub-pack registry
    // P2-13: Stage BOTH manifest.lua and gj_lod_manifest.json alongside addon directories and commit as ONE atomic generation!
    let pid = std::process::id();
    let mut staged_files: Vec<StagedFile> = Vec::new();
    if let Ok(core_ver) = read_core_toc_version(v2_root) {
        let up_stem = manifest.source_zip.trim_end_matches(".zip");
        let now_epoch = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_secs())
            .unwrap_or(1796218000);
        let mut pack_lines = String::new();
        let mut seen_packs = std::collections::BTreeMap::<String, usize>::new();
        seen_packs.insert("fishing".into(), 1);
        let dungeon_dir = v2_root.join("ForeverSuite_Data_Dungeon");
        if dungeon_dir.join("Pack_raid_t1_forever_01.lua").is_file() {
            seen_packs.insert("raid_t1_bosses".into(), 1);
            seen_packs.insert("raid_t1_dungeons".into(), 1);
            seen_packs.insert("raid_t1_entrances".into(), 1);
        }
        if dungeon_dir.join("Pack_raid_t1_overrides.lua").is_file() {
            seen_packs.insert("raid_t1_overrides".into(), 1);
        }
        for p in &manifest.packs {
            if p.pack_id != "media_assets" {
                seen_packs.insert(p.pack_id.clone(), p.shards);
            }
        }
        for (pid_key, shards) in &seen_packs {
            if !is_safe_lua_ident(pid_key) {
                bail!("Unsafe pack_id rejected in manifest.lua generation: {pid_key}");
            }
            pack_lines.push_str(&format!("        {pid_key} = {{ shards = {shards}, ttlDays = 365 }},\n"));
        }
        let escaped_core_ver = lua_escape(&core_ver);
        let escaped_up_stem = lua_escape(&up_stem);
        let lua_manifest = format!(
            "-- Module: ForeverSuite_Data/manifest.lua\n\
-- Responsibility: v6 Static LoD Data Pack Manifest (interface version, build, TTL, and full pack registry).\n\
--                 Auto-synced by fsx data compile-gj.\n\
_G.ForeverSuiteData = _G.ForeverSuiteData or {{ epoch = 0, packs = {{}} }}\n\
_G.ForeverSuiteData.version = {escaped_core_ver}\n\n\
_G.ForeverSuiteData.manifest = {{\n\
    schema = 6,\n\
    builtForInterface = 16001,\n\
    builtForBuild = \"71139\",\n\
    upstreamSource = {escaped_up_stem},\n\
    generatedEpoch = {now_epoch},\n\
    ttlDays = 365,\n\
    packs = {{\n\
{pack_lines}    }},\n\
}}\n"
        );
        full_moon::parse(&lua_manifest)
            .map_err(|e| anyhow::anyhow!("Invalid generated manifest.lua: {e:?}"))?;
        let ml_tmp = data_dir.join(format!(".manifest.{pid}.tmp"));
        fs::write(&ml_tmp, lua_manifest.as_bytes())?;
        staged_files.push(StagedFile {
            stage_path: ml_tmp,
            target_path: data_dir.join("manifest.lua"),
            prev_path: data_dir.join(format!(".manifest.{pid}.prev")),
        });
    }

    let manifest_path = data_dir.join("gj_lod_manifest.json");
    let manifest_tmp = data_dir.join(format!(".gj_lod_manifest.{pid}.tmp"));
    fs::write(&manifest_tmp, manifest_json.as_bytes())?;
    staged_files.push(StagedFile {
        stage_path: manifest_tmp,
        target_path: manifest_path,
        prev_path: data_dir.join(format!(".gj_lod_manifest.{pid}.prev")),
    });

    commit_staged_generation(staged_addons, staged_files)?;

    let total_entries: usize = manifest.packs.iter().map(|p| p.output_count).sum();
    let total_shards: usize = manifest.packs.iter().map(|p| p.shards).sum();
    println!(
        "[OK] fsx data compile-gj: generated {} LoD addon packs ({} sub-packs, {} total entries across {} shards)",
        {
            let mut uniq = std::collections::BTreeSet::new();
            for p in &manifest.packs {
                uniq.insert(p.addon_name.as_str());
            }
            uniq.len()
        },
        manifest.packs.len(),
        total_entries,
        total_shards
    );
    for p in &manifest.packs {
        println!(
            "  - {:<28} {:<16} in={:<5} out={:<5} skip={:<4} shards={}",
            p.addon_name, p.pack_id, p.input_count, p.output_count, p.skipped_count, p.shards
        );
    }
    Ok(())
}

/// Cross-pack referential integrity, schema, coordinate, placeholder, and Korean title audit across all v2/ForeverSuite_Data* packs.
pub fn audit_lod_packs(v2_root: &Path) -> Result<()> {
    let lua = create_sandboxed_lua()?;
    lua.load(
        r#"
        _G.ForeverSuiteData = { packs = {} }
        _G.__FS_AUDIT_SCHEMA_ERRORS = {}
        function ForeverSuite_RegisterPack(id, schemaVer, meta, shardIdx, shardTotal, entries)
            if type(id) ~= "string" then return end
            -- Legacy 2-arg curated packs (e.g. ForeverSuite_Data/Pack_fishing.lua): never populate shardsSeen so they cannot mask required sharded packs
            if type(schemaVer) == "table" and meta == nil then
                local p = _G.ForeverSuiteData.packs[id]
                if not p then
                    p = { id = id, schemaVer = 1, meta = schemaVer, entries = schemaVer.entries or {}, shardsSeen = nil, shardTotal = 0, dupShards = 0, mismatchedTotal = false }
                    _G.ForeverSuiteData.packs[id] = p
                end
                return
            end
            if schemaVer ~= 2 and schemaVer ~= 6 then
                _G.__FS_AUDIT_SCHEMA_ERRORS[#_G.__FS_AUDIT_SCHEMA_ERRORS + 1] = "invalid_schema:" .. tostring(id) .. "=" .. tostring(schemaVer)
                return
            end
            local p = _G.ForeverSuiteData.packs[id]
            if not p or type(p.shardsSeen) ~= "table" or p.schemaVer == 1 then
                p = { id = id, schemaVer = schemaVer, meta = meta, entries = {}, shardsSeen = {}, shardTotal = shardTotal or 1, dupShards = 0, mismatchedTotal = false }
                _G.ForeverSuiteData.packs[id] = p
            end
            if type(shardTotal) == "number" and shardTotal > 0 and p.shardTotal ~= shardTotal then
                p.mismatchedTotal = true
            end
            if type(shardIdx) == "number" then
                p.shardsSeen = p.shardsSeen or {}
                if p.shardsSeen[shardIdx] then
                    p.dupShards = p.dupShards + 1
                else
                    p.shardsSeen[shardIdx] = true
                end
            end
            for _, e in ipairs(entries or {}) do
                p.entries[#p.entries + 1] = e
            end
        end
        "#,
    )
    .set_mode(ChunkMode::Text)
    .exec()
    .map_err(|e| anyhow::anyhow!("audit VM init failed: {e}"))?;

    let mut addon_dirs: Vec<PathBuf> = Vec::new();
    for entry in fs::read_dir(v2_root).with_context(|| format!("Cannot read {}", v2_root.display()))? {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().to_string();
        if entry.file_type()?.is_dir() && name.starts_with("ForeverSuite_Data") {
            addon_dirs.push(entry.path());
        }
    }
    addon_dirs.sort();
    if addon_dirs.is_empty() {
        bail!("No ForeverSuite_Data* packs found under {}", v2_root.display());
    }

    let mut files_loaded = 0usize;
    for dir in &addon_dirs {
        let mut luas: Vec<PathBuf> = Vec::new();
        for ent in fs::read_dir(dir)? {
            let ent = ent?;
            let p = ent.path();
            if p.extension().and_then(|s| s.to_str()) == Some("lua") {
                let fname = p.file_name().and_then(|s| s.to_str()).unwrap_or("");
                if fname.starts_with("Pack_") {
                    luas.push(p);
                }
            }
        }
        luas.sort();
        for f in luas {
            let src = fs::read_to_string(&f)
                .with_context(|| format!("Failed reading {}", f.display()))?;
            lua.load(&src)
                .set_name(f.to_string_lossy().as_ref())
                .set_mode(ChunkMode::Text)
                .exec()
                .map_err(|e| anyhow::anyhow!("Lua load error in {}: {e}", f.display()))?;
            files_loaded += 1;
        }
    }

    if files_loaded == 0 {
        bail!("fsx data audit FAILED: 0 Pack_*.lua shard files found under {}", v2_root.display());
    }

    let report: Table = lua
        .load(
            r##"
            local packs = _G.ForeverSuiteData.packs
            local issues = {}
            for _, se in ipairs(_G.__FS_AUDIT_SCHEMA_ERRORS or {}) do
                issues[#issues + 1] = se
            end
            local packCount, totalRows = 0, 0
            local badCoords, badMaps, placeholders, dummyQuests = 0, 0, 0, 0
            local VALID_UIMAP = { [947]=true, [2482]=true, [2521]=true, [2548]=true, [2652]=true, [2665]=true }
            for mid = 1411, 1459 do VALID_UIMAP[mid] = true end
            local REQUIRED_PACKS = {
                "dungeons", "dungeon_bosses", "dungeon_quests", "dungeon_loot",
                "bis", "rewards", "atlas_npcs", "map_quest_starts", "item_catalog", "quest_routes",
            }
            for _, reqId in ipairs(REQUIRED_PACKS) do
                local rp = packs[reqId]
                if not rp or #(rp.entries or {}) == 0 then
                    issues[#issues + 1] = "missing_or_empty_required_pack:" .. reqId
                elseif type(rp.shardsSeen) ~= "table" or (tonumber(rp.shardTotal) or 0) < 1 then
                    issues[#issues + 1] = "legacy_stub_required_pack:" .. reqId
                end
            end
            for pid, p in pairs(packs) do
                packCount = packCount + 1
                if p.mismatchedTotal then
                    issues[#issues + 1] = "shard_total_mismatch:" .. pid
                end
                if (p.dupShards or 0) > 0 then
                    issues[#issues + 1] = "duplicate_shard:" .. pid
                end
                if type(p.shardsSeen) == "table" then
                    local st = tonumber(p.shardTotal) or 1
                    for si = 1, st do
                        if not p.shardsSeen[si] then
                            issues[#issues + 1] = "missing_shard:" .. pid .. "#" .. tostring(si) .. "/" .. tostring(st)
                        end
                    end
                end
                for _, r in ipairs(p.entries or {}) do
                    totalRows = totalRows + 1
                    if type(r) == "table" then
                        if r.mapID ~= nil then
                            if type(r.mapID) ~= "number" or not VALID_UIMAP[r.mapID] then
                                badMaps = badMaps + 1
                                if #issues < 30 then issues[#issues + 1] = "invalid_uimap_id:" .. pid .. "=" .. tostring(r.mapID) end
                            end
                        elseif r.x ~= nil or r.y ~= nil then
                            badMaps = badMaps + 1
                            if #issues < 30 then issues[#issues + 1] = "missing_uimap_id_with_coords:" .. pid end
                        end
                        if r.x ~= nil or r.y ~= nil then
                            if type(r.x) ~= "number" or type(r.y) ~= "number" or r.x ~= r.x or r.y ~= r.y then
                                badCoords = badCoords + 1
                            elseif pid == "map_reveal" then
                                if r.x < 0 or r.y < 0 or (type(r.w) == "number" and r.w <= 0) or (type(r.h) == "number" and r.h <= 0) then
                                    badCoords = badCoords + 1
                                end
                            elseif r.x < 0 or r.x > 1 or r.y < 0 or r.y > 1 then
                                badCoords = badCoords + 1
                            end
                        end
                        if r.turninMapID ~= nil then
                            if type(r.turninMapID) ~= "number" or not VALID_UIMAP[r.turninMapID] then
                                badMaps = badMaps + 1
                                if #issues < 30 then issues[#issues + 1] = "invalid_turnin_uimap_id:" .. pid .. "=" .. tostring(r.turninMapID) end
                            elseif r.turninX == nil or r.turninY == nil then
                                badCoords = badCoords + 1
                                if #issues < 30 then issues[#issues + 1] = "missing_turnin_coords_with_mapid:" .. pid end
                            end
                        elseif r.turninX ~= nil or r.turninY ~= nil then
                            badMaps = badMaps + 1
                            if #issues < 30 then issues[#issues + 1] = "missing_turnin_uimap_id_with_coords:" .. pid end
                        end
                        if r.turninX ~= nil or r.turninY ~= nil then
                            if type(r.turninX) ~= "number" or type(r.turninY) ~= "number"
                                or r.turninX ~= r.turninX or r.turninY ~= r.turninY
                                or r.turninX < 0 or r.turninX > 1 or r.turninY < 0 or r.turninY > 1
                            then
                                badCoords = badCoords + 1
                            end
                        end
                        if pid == "dungeon_quests" or pid == "dungeon_steps" or pid == "quest_routes" then
                            if r.mapID == 1453 and type(r.y) == "number" and r.y < 0.23 then
                                badCoords = badCoords + 1
                                if #issues < 30 then issues[#issues + 1] = "legacy_112_stormwind_start:" .. pid .. "#" .. tostring(r.questID or "?") end
                            end
                            if r.turninMapID == 1453 and type(r.turninY) == "number" and r.turninY < 0.23 then
                                badCoords = badCoords + 1
                                if #issues < 30 then issues[#issues + 1] = "legacy_112_stormwind_turnin:" .. pid .. "#" .. tostring(r.questID or "?") end
                            end
                        end
                        if type(r.title) == "string" and string.match(r.title, "^아이템 #%d+$") then
                            placeholders = placeholders + 1
                            if #issues < 30 then issues[#issues + 1] = "placeholder:" .. pid .. "#" .. tostring(r.itemID or "?") end
                        end
                        if type(r.title) == "string" then
                            local up = string.upper(r.title)
                            if string.find(up, "<UNUSED>", 1, true) or string.find(up, "<NYI>", 1, true) then
                                dummyQuests = dummyQuests + 1
                                if #issues < 30 then issues[#issues + 1] = "dummy_quest_title:" .. pid .. "#" .. tostring(r.questID or "?") end
                            end
                        end
                    end
                end
            end
            if totalRows == 0 then issues[#issues + 1] = "zero_total_rows" end
            if badCoords > 0 then issues[#issues + 1] = "badCoords=" .. tostring(badCoords) end
            if badMaps > 0 then issues[#issues + 1] = "badMaps=" .. tostring(badMaps) end

            -- Cross-pack NPC coordinate drift gate: prof_trainers must agree with atlas_npcs / map_quest_starts within 3.5 map units
            local function stripParenName(s)
                if type(s) ~= "string" then return "" end
                local trimmed = string.gsub(s, "%s*%([^%)]*%)%s*$", "")
                return string.gsub(trimmed, "^%s*(.-)%s*$", "%1")
            end
            local refCoords = {}
            for _, r in ipairs((packs.atlas_npcs and packs.atlas_npcs.entries) or {}) do
                if type(r) == "table" and type(r.mapID) == "number" and type(r.x) == "number" and type(r.y) == "number" then
                    local bn = stripParenName(r.name or r.title)
                    if bn ~= "" then
                        local k = tostring(r.mapID) .. ":" .. bn
                        refCoords[k] = refCoords[k] or {}
                        refCoords[k][#refCoords[k] + 1] = { x = r.x, y = r.y }
                    end
                end
            end
            for _, r in ipairs((packs.map_quest_starts and packs.map_quest_starts.entries) or {}) do
                if type(r) == "table" and type(r.mapID) == "number" and type(r.x) == "number" and type(r.y) == "number" and type(r.npc) == "string" and r.npc ~= "" then
                    local k = tostring(r.mapID) .. ":" .. r.npc
                    refCoords[k] = refCoords[k] or {}
                    refCoords[k][#refCoords[k] + 1] = { x = r.x, y = r.y }
                end
            end
            local coordDrifts, trainerTotal, trainerVerified = 0, 0, 0
            for _, r in ipairs((packs.prof_trainers and packs.prof_trainers.entries) or {}) do
                if type(r) == "table" and type(r.mapID) == "number" and type(r.x) == "number" and type(r.y) == "number" then
                    trainerTotal = trainerTotal + 1
                    local bn = stripParenName(r.title or r.name)
                    local refs = refCoords[tostring(r.mapID) .. ":" .. bn]
                    if refs then
                        trainerVerified = trainerVerified + 1
                        local minD = 999
                        for _, pt in ipairs(refs) do
                            local d = math.sqrt((r.x - pt.x) ^ 2 + (r.y - pt.y) ^ 2)
                            if d < minD then minD = d end
                        end
                        if minD > 0.035 then
                            coordDrifts = coordDrifts + 1
                            if #issues < 30 then
                                issues[#issues + 1] = "trainer_coord_drift:" .. tostring(r.mapID) .. ":" .. bn .. "=" .. string.format("%.1f", minD * 100)
                            end
                        end
                    end
                end
            end
            if trainerTotal > 0 and trainerVerified == 0 then
                issues[#issues + 1] = "trainer_coord_audit_zero_coverage=" .. tostring(trainerTotal)
            end
            if coordDrifts > 0 then issues[#issues + 1] = "trainer_coord_drifts=" .. tostring(coordDrifts) end

            local cat = {}
            for _, r in ipairs((packs.item_catalog and packs.item_catalog.entries) or {}) do
                if type(r.itemID) == "number" and r.itemID > 0 then cat[r.itemID] = true end
            end
            local missingCat = 0
            for _, refId in ipairs({ "bis", "dungeon_loot", "rewards" }) do
                for _, r in ipairs((packs[refId] and packs[refId].entries) or {}) do
                    if type(r.itemID) == "number" and r.itemID > 0 and not cat[r.itemID] then
                        missingCat = missingCat + 1
                        if #issues < 30 then issues[#issues + 1] = "missing_catalog:" .. refId .. "#" .. tostring(r.itemID) end
                    end
                end
            end

            local mpTotal, mpWithTitle, mpInv, mpDups = 0, 0, 0, 0
            local seenMp = {}
            for _, r in ipairs((packs.map_quest_starts and packs.map_quest_starts.entries) or {}) do
                mpTotal = mpTotal + 1
                if type(r.title) == "string" and r.title ~= "" then mpWithTitle = mpWithTitle + 1 end
                if type(r.minLevel) == "number" and type(r.level) == "number" and r.level > 0 and r.minLevel > r.level then
                    mpInv = mpInv + 1
                end
                local dk = tostring(r.mapID) .. ":" .. tostring(r.questID) .. ":" .. tostring(r.npc) .. ":" .. tostring(r.x) .. ":" .. tostring(r.y)
                if seenMp[dk] then mpDups = mpDups + 1 else seenMp[dk] = true end
            end
            if mpInv > 0 then issues[#issues + 1] = "mapPins_level_inversions=" .. tostring(mpInv) end
            if mpDups > 0 then issues[#issues + 1] = "mapPins_exact_dups=" .. tostring(mpDups) end
            if mpTotal == 0 or mpWithTitle < math.floor(mpTotal * 0.98) then
                issues[#issues + 1] = "mapPins_korean_title_coverage_low=" .. tostring(mpWithTitle) .. "/" .. tostring(mpTotal)
            end

            local dupNotes = 0
            for _, r in ipairs((packs.quest_routes and packs.quest_routes.entries) or {}) do
                if type(r.note) == "string" and string.find(r.note, " / ", 1, true) then
                    local seen = {}
                    for part in string.gmatch(r.note, "([^/]+)") do
                        local tr = string.match(part, "^%s*(.-)%s*$")
                        if seen[tr] then dupNotes = dupNotes + 1 break end
                        seen[tr] = true
                    end
                end
            end
            if dupNotes > 0 then issues[#issues + 1] = "quest_routes_dup_notes=" .. tostring(dupNotes) end

            return {
                packCount = packCount,
                totalRows = totalRows,
                missingCat = missingCat,
                placeholders = placeholders,
                badCoords = badCoords,
                mpTotal = mpTotal,
                mpWithTitle = mpWithTitle,
                issues = issues,
            }
            "##,
        )
        .set_mode(ChunkMode::Text)
        .eval()
        .map_err(|e| anyhow::anyhow!("DB audit script failed: {e}"))?;

    let issues_tbl: Table = report.get("issues").map_err(|e| anyhow::anyhow!("{e}"))?;
    let mut issues: Vec<String> = Vec::new();
    for pair in issues_tbl.sequence_values::<String>() {
        issues.push(pair.map_err(|e| anyhow::anyhow!("{e}"))?);
    }

    // Fail-Closed TOC version lockstep: whenever ForeverSuite/ core dir exists, Core TOC must parse cleanly
    // and EVERY sibling ForeverSuite* dir MUST have a readable .toc with matching ## Version:
    let core_dir = v2_root.join("ForeverSuite");
    if core_dir.is_dir() {
        match read_core_toc_version(v2_root) {
            Err(e) => issues.push(format!("core_toc_invalid:{e}")),
            Ok(expected_ver) => {
                for ent in fs::read_dir(v2_root)? {
                    let ent = ent?;
                    let dn = ent.file_name().to_string_lossy().to_string();
                    if ent.file_type()?.is_dir() && dn.starts_with("ForeverSuite") {
                        let toc_p = ent.path().join(format!("{dn}.toc"));
                        match parse_toc_version(&toc_p) {
                            Err(_) => issues.push(format!("toc_missing_or_invalid:{dn}")),
                            Ok(found_ver) if found_ver != expected_ver => {
                                issues.push(format!("toc_version_mismatch:{dn}={found_ver}(expected={expected_ver})"));
                            }
                            Ok(_) => {}
                        }
                    }
                }
            }
        }
    }
    let pack_count: usize = report.get("packCount").map_err(|e| anyhow::anyhow!("{e}"))?;
    let total_rows: usize = report.get("totalRows").map_err(|e| anyhow::anyhow!("{e}"))?;
    let mp_total: usize = report.get("mpTotal").map_err(|e| anyhow::anyhow!("{e}"))?;
    let mp_with_title: usize = report.get("mpWithTitle").map_err(|e| anyhow::anyhow!("{e}"))?;
    if !issues.is_empty() {
        bail!(
            "fsx data audit FAILED ({} issue(s) across {} packs / {} rows): {}",
            issues.len(),
            pack_count,
            total_rows,
            issues.join(", ")
        );
    }
    println!(
        "[OK] fsx data audit passed: {} shard files, {} sub-packs, {} rows verified (0 missing catalog refs, 0 placeholders, 0 bad coords, MapPins titles {}/{})",
        files_loaded, pack_count, total_rows, mp_with_title, mp_total
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs::File;
    use std::io::Write;
    use tempfile::tempdir;
    use zip::write::SimpleFileOptions;
    use zip::ZipWriter;

    #[test]
    fn rejects_wrong_zip_and_binary_lua_bytecode_fail_closed() -> Result<()> {
        let dir = tempdir()?;
        let bad_zip = dir.path().join("wrong.zip");
        {
            let f = File::create(&bad_zip)?;
            let mut zw = ZipWriter::new(f);
            zw.start_file("Account/ForeverSuite.lua", SimpleFileOptions::default())?;
            zw.write_all(b"ForeverSuiteDB = {}\n")?;
            zw.finish()?;
        }
        let out_root = dir.path().join("v2");
        fs::create_dir_all(&out_root)?;
        assert!(compile_gj_lod_packs(&bad_zip, &out_root).is_err());
        assert!(!out_root.join("ForeverSuite_Data_Dungeon").exists());

        let bin_zip = dir.path().join("bytecode.zip");
        {
            let f = File::create(&bin_zip)?;
            let mut zw = ZipWriter::new(f);
            zw.start_file("GodJohnsonGoldBorder/DungeonData.lua", SimpleFileOptions::default())?;
            zw.write_all(b"\x1bLuaQ\x00\x01")?;
            zw.finish()?;
        }
        assert!(compile_gj_lod_packs(&bin_zip, &out_root).is_err());
        Ok(())
    }

    #[test]
    fn audit_lod_packs_fails_closed_on_empty_missing_pack_and_missing_shard() -> Result<()> {
        // 1. Empty ForeverSuite_Data directory -> must FAIL
        let d1 = tempdir()?;
        fs::create_dir_all(d1.path().join("ForeverSuite_Data"))?;
        assert!(audit_lod_packs(d1.path()).is_err(), "empty data dir must fail closed");

        // 2. Missing required packs (only dungeons present) -> must FAIL
        let d2 = tempdir()?;
        let dun_dir = d2.path().join("ForeverSuite_Data_Dungeon");
        fs::create_dir_all(&dun_dir)?;
        fs::write(
            dun_dir.join("Pack_dungeons_01.lua"),
            "ForeverSuite_RegisterPack(\"dungeons\", 2, {}, 1, 1, {{id=\"dm\",title=\"죽음의 폐광\",bossCount=1}})\n",
        )?;
        assert!(audit_lod_packs(d2.path()).is_err(), "missing required packs must fail closed");

        // 3. Missing shard 2/2 -> must FAIL even if all required pack names exist
        let d3 = tempdir()?;
        let all_dir = d3.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&all_dir)?;
        let reqs = [
            "dungeons", "dungeon_bosses", "dungeon_quests", "dungeon_loot",
            "bis", "rewards", "atlas_npcs", "map_quest_starts", "item_catalog", "quest_routes",
        ];
        for req in reqs {
            let body = if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 2, {{mapID=1436,questID=9,x=0.5,y=0.3,level=15,minLevel=8,npc=\"농부\",title=\"죽음의 땅\"}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(all_dir.join(format!("Pack_{req}_01.lua")), body)?;
        }
        let err = audit_lod_packs(d3.path()).unwrap_err().to_string();
        assert!(err.contains("missing_shard:map_quest_starts#2/2"), "must catch missing shard 2/2, got: {err}");

        // 4. Legacy non-sharded stub for required pack (e.g., ForeverSuite_Data/Pack_bis.lua) -> must FAIL closed
        let d4 = tempdir()?;
        let all_dir4 = d4.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&all_dir4)?;
        for req in reqs {
            let body = if req == "bis" {
                "_G.ForeverSuiteData = _G.ForeverSuiteData or { packs = {} }; _G.ForeverSuiteData.packs.bis = { entries = {{ itemID = 100, title = \"레거시 폴백\" }} }\n".to_string()
            } else if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1436,questID=9,x=0.5,y=0.3,level=15,minLevel=8,npc=\"농부\",title=\"죽음의 땅\"}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(all_dir4.join(format!("Pack_{req}_01.lua")), body)?;
        }
        let err4 = audit_lod_packs(d4.path()).unwrap_err().to_string();
        assert!(err4.contains("legacy_stub_required_pack:bis"), "legacy stub must never satisfy required sharded pack, got: {err4}");

        // 5. <UNUSED> dummy quest title + 2-arg legacy RegisterPack + invalid schema 99 -> must FAIL closed
        let d5 = tempdir()?;
        let all_dir5 = d5.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&all_dir5)?;
        for req in reqs {
            let body = if req == "bis" {
                "ForeverSuite_RegisterPack(\"bis\", { entries = {{ itemID = 100, title = \"2인자 레거시\" }} })\n".to_string()
            } else if req == "rewards" {
                "ForeverSuite_RegisterPack(\"rewards\", 99, {}, 1, 1, {{ itemID = 100, title = \"잘못된 스키마\" }})\n".to_string()
            } else if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1436,questID=9,x=0.5,y=0.3,level=15,minLevel=8,npc=\"농부\",title=\"<UNUSED>\"}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(all_dir5.join(format!("Pack_{req}_01.lua")), body)?;
        }
        let err5 = audit_lod_packs(d5.path()).unwrap_err().to_string();
        assert!(err5.contains("legacy_stub_required_pack:bis"), "2-arg legacy pack must not satisfy required pack, got: {err5}");
        assert!(err5.contains("invalid_schema:rewards=99"), "invalid schema must be rejected, got: {err5}");
        assert!(err5.contains("dummy_quest_title:map_quest_starts#9"), "<UNUSED> dummy quest must fail closed, got: {err5}");

        // 6. Missing or mismatched sibling .toc when Core ForeverSuite/ exists -> must FAIL closed
        let d6 = tempdir()?;
        let core_dir6 = d6.path().join("ForeverSuite");
        let all_dir6 = d6.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&core_dir6)?;
        fs::create_dir_all(&all_dir6)?;
        fs::write(core_dir6.join("ForeverSuite.toc"), "## Interface: 16001\n## Version: 6.5.8\n")?;
        for req in reqs {
            let body = if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1436,questID=9,x=0.5,y=0.3,level=15,minLevel=8,npc=\"농부\",title=\"죽음의 땅\"}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(all_dir6.join(format!("Pack_{req}_01.lua")), body)?;
        }
        let err6_missing = audit_lod_packs(d6.path()).unwrap_err().to_string();
        assert!(err6_missing.contains("toc_missing_or_invalid:ForeverSuite_Data_All"), "missing sibling toc must fail closed, got: {err6_missing}");
        fs::write(all_dir6.join("ForeverSuite_Data_All.toc"), "## Interface: 16001\n## Version: 4.0.0\n")?;
        let err6_mismatch = audit_lod_packs(d6.path()).unwrap_err().to_string();
        assert!(err6_mismatch.contains("toc_version_mismatch:ForeverSuite_Data_All=4.0.0(expected=6.5.8)"), "mismatched sibling toc must fail closed, got: {err6_mismatch}");
        Ok(())
    }

    #[test]
    fn v659_reward_hangul_check_late_quests_and_mappins_fallback() -> Result<()> {
        use std::io::Write;
        use tempfile::tempdir;
        let dir = tempdir()?;
        let zip_path = dir.path().join("GodJohnson-synthetic.zip");
        let v2_root = dir.path().join("v2");
        fs::create_dir_all(v2_root.join("ForeverSuite"))?;
        fs::write(v2_root.join("ForeverSuite/ForeverSuite.toc"), "## Interface: 16001\n## Version: 6.5.9\n")?;
        {
            let file = fs::File::create(&zip_path)?;
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            let entries: &[(&str, &str)] = &[
                ("GodJohnsonGoldBorder/DungeonData.lua", "GJCompanion.DungeonInfo = {}\nfor i=1,30 do GJCompanion.DungeonInfo[i]={instance=i,name='던전'..i,bosses={{name='보스'..i,loot={{id=100+i,name='드랍'..i}}}},quests={{id=200+i,name='던전퀘'..i}}} end\nGJCompanion.Dungeons = GJCompanion.DungeonInfo\n"),
                ("GodJohnsonGoldBorder/DungeonGuideData.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonPublicReference.lua", "GJCompanion.PublicDungeonItems = { [101] = { name = '드랍1', quality = 3 } }\n"),
                ("GodJohnsonGoldBorder/DungeonLevel60Data4130.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootDetails4201.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/Dungeon196Data.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLegacyEncounters196.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootRelease196.lua", "local C=GJCompanion\nfunction C.DungeonReleaseItem196(id) return nil end\n"),
                ("GodJohnsonGoldBorder/DungeonBrowser.lua", "-- stub\nlocal function DB() end\n"),
                ("GodJohnsonGoldBorder/DungeonLootCoverage218.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonSources221.lua", "-- stub\n"),
                ("GodJohnsonBiSData/BiSData.lua", "GJCompanion.BiSData = { items = { [3001] = { name = '전설의 검', slot = '주장비' } } }\n"),
                ("GodJohnsonProfessionData/ProfessionData472.lua", "GJCompanion.ProfessionData472 = { professions = { { id = 171, name = '연금술', recipes = { { id = 1, name = '치유 물약', skill = 1 } }, npcs = { { name = '연금 교관', mapID = 1453, x = 50, y = 50 } } } } }\n"),
                ("GodJohnsonRewardData/Data416.lua", "GJCompanion.RewardCatalogData416 = { items = { [5001] = { name = \"Atiesh\u{2019}s Cr\u{00e8}me\", quality = 4 }, [5002] = { name = '이미 한글 보상', quality = 3 }, [5003] = { name = \"First O\u{FB00}icer \u{A000}\", quality = 3 } }, offers = { { itemID = 5001, mode = 'reward', team = 'Neutral' }, { itemID = 5002, mode = 'reward', team = 'Neutral' }, { itemID = 5003, mode = 'reward', team = 'Neutral' } } }\n"),
                ("GodJohnsonGoldBorder/ItemTranslation445.lua", "GJCompanion.ItemTranslations445 = { names = { [5001] = '아티쉬의 크림', [5002] = '덮어쓰면 안됨', [5003] = '일등 항해사' } }\n"),
                ("GodJohnsonHunterPetData/Data4114.lua", "GJCompanion.HunterPetData4114 = { families = {{ id = 1, name = '늑대' }}, beasts = {{ npcID = 10, name = '회색 늑대', familyID = 1, minLevel = 10, maxLevel = 12 }}, abilities = {} }\n"),
                ("GodJohnsonGoldBorder/MapServiceNPCData.lua", "GJCompanion.MapServiceNPCs = { [1453] = {{ id = 1, name = '경비병', service = '안내', x = 50, y = 50 }} }\n"),
                ("GodJohnsonGoldBorder/ClassQuestData.lua", "GJCompanion.ClassQuests = { [100] = { id = 100, name = '기본 직업 퀘스트', en = 'Base Quest', level = 20, minLevel = 15, classMask = 1, side = 3 } }\n"),
                ("GodJohnsonGoldBorder/ClassQuestLateData354.lua", "GJCompanion.ClassQuests[97185] = { id = 97185, name = '정의와 응보', englishName354 = 'Justice and Retribution', level = 60, minLevel = 60, classMask = 2, side = 2 }\nGJCompanion.ClassQuests[97999] = { id = 97999, name = '<NYI> Dummy Quest', englishName354 = 'Dummy', level = 60, minLevel = 60, classMask = 2, side = 2 }\n"),
                ("GodJohnsonGoldBorder/TrainingData.lua", "GJCompanion.TrainingData = { WARRIOR = {{ id = 78, name = '영웅의 일격', level = 1 }} }\n"),
                ("GodJohnsonGoldBorder/MapQuestStartData.lua", "GJCompanion.MapQuestStartZones = { [1420] = '97185|2209|4466|60|Horde||||0||||60|다니타 모르\\n97999|2500|4500|60|Horde||||0||||60|더미 NPC' }\nfunction GJCompanion.MapQuestLocalTitle(qid) return nil end\n"),
            ];
            for (name, body) in entries {
                z.start_file(*name, opts)?;
                z.write_all(body.as_bytes())?;
            }
            z.finish()?;
        }

        compile_gj_lod_packs(&zip_path, &v2_root)?;

        let reward_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Reward/Pack_rewards_01.lua"))?;
        assert!(reward_lua.contains("title=\"아티쉬의 크림\""), "non-ASCII accented English reward must localize via ItemTranslation445, got: {reward_lua}");
        assert!(reward_lua.contains("altName=\"Atiesh\u{2019}s Cr\u{00e8}me\""), "original accented English reward title must be preserved in altName, got: {reward_lua}");
        assert!(reward_lua.contains("title=\"이미 한글 보상\""), "existing Korean reward title must not be overwritten, got: {reward_lua}");
        assert!(reward_lua.contains("title=\"일등 항해사\"") && reward_lua.contains("altName=\"First O\u{FB00}icer \u{A000}\""), "non-Hangul BMP/ligature characters (U+FB00, U+A000) must still localize and preserve altName, got: {reward_lua}");

        let cq_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Atlas/Pack_class_quests_01.lua"))?;
        assert!(cq_lua.contains("questID=97185") && cq_lua.contains("title=\"정의와 응보\"") && cq_lua.contains("altName=\"Justice and Retribution\""), "ClassQuestLateData354 must populate title and englishName354 altName, got: {cq_lua}");
        assert!(!cq_lua.contains("97999"), "<NYI> dummy quest from ClassQuestLateData354 must be filtered out");

        let mp_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_MapPins/Pack_map_quest_starts_01.lua"))?;
        assert!(mp_lua.contains("questID=97185") && mp_lua.contains("title=\"정의와 응보\""), "MapPins must fall back to ClassQuests Korean title when MapQuestLocalTitle is nil, got: {mp_lua}");
        assert!(!mp_lua.contains("<NYI>"), "MapPins fallback must reject <NYI> dummy titles, got: {mp_lua}");
        Ok(())
    }

    #[test]
    fn extract_training_prices_parses_literals_without_lua_execution() {
        let sample = r#"
local C=GJCompanion
if ver~='1.60.1' or tostring(build)~='70938' then return end
local rows={
 DRUID={
  {1126,1,10,false,false,false,false},
  {8921,4,100,false,false,false,false},
  {99999,4,0,false,false,false,false},
  {1126,1,10,false,false,false,false},
 },
 MAGE={
  {133,1,10},
 },
}
"#;
        let (inp, skip, rows) = extract_training_prices_rows(sample);
        assert_eq!(inp, 5);
        assert_eq!(skip, 1);
        assert_eq!(rows.len(), 3);
        assert!(rows[0].contains("class=\"DRUID\"") && rows[0].contains("spellID=1126") && rows[0].contains("costCopper=10"));
        assert!(rows[1].contains("class=\"DRUID\"") && rows[1].contains("spellID=8921") && rows[1].contains("costCopper=100"));
        assert!(rows[2].contains("class=\"MAGE\"") && rows[2].contains("spellID=133") && rows[2].contains("costCopper=10"));
    }

    #[test]
    fn v692_sec02_rejects_malicious_lua_table_keys_and_validates_idents() -> Result<()> {
        assert!(is_safe_lua_ident("valid_Key123"));
        assert!(!is_safe_lua_ident(""));
        assert!(!is_safe_lua_ident("123bad"));
        assert!(!is_safe_lua_ident("if"));
        assert!(!is_safe_lua_ident("a=1,b"));
        assert!(!is_safe_lua_ident("x]=1};print(1)--"));

        let lua = create_sandboxed_lua()?;
        let ok_tbl = lua.create_table().map_err(|e| anyhow::anyhow!("{e}"))?;
        ok_tbl.set("id", 42).map_err(|e| anyhow::anyhow!("{e}"))?;
        ok_tbl.set("title", "안전한 \"제목\"\n줄바꿈").map_err(|e| anyhow::anyhow!("{e}"))?;
        let rendered = serialize_lua_entry(&ok_tbl)?;
        assert!(rendered.contains("id=42"));
        assert!(rendered.contains("title=\"안전한 \\\"제목\\\"\\n줄바꿈\""));

        let bad_tbl = lua.create_table().map_err(|e| anyhow::anyhow!("{e}"))?;
        bad_tbl
            .set("x]=1};os.execute('pwn')--", "boom")
            .map_err(|e| anyhow::anyhow!("{e}"))?;
        assert!(
            serialize_lua_entry(&bad_tbl).is_err(),
            "FS-SEC-02: serialize_lua_entry must reject non-identifier table keys"
        );
        Ok(())
    }

    #[test]
    fn v692_sec03_sec13_enforces_sandbox_cpu_hook_and_safe_zip_paths() -> Result<()> {
        assert!(is_safe_rel_zip_path("Maps/Elwynn.tga"));
        assert!(!is_safe_rel_zip_path("../evil.tga"));
        assert!(!is_safe_rel_zip_path("/etc/passwd"));
        assert!(!is_safe_rel_zip_path("Maps\\..\\evil.tga"));
        assert!(!is_safe_rel_zip_path("C:evil.tga"));

        let lua = create_sandboxed_lua_with_limit(200_000)?;
        let res = lua
            .load("local i = 0; while true do i = i + 1 end")
            .set_mode(ChunkMode::Text)
            .exec();
        assert!(res.is_err(), "FS-SEC-13: infinite loop must be aborted by instruction hook");
        let err_msg = format!("{}", res.unwrap_err());
        assert!(
            err_msg.contains("instruction limit exceeded"),
            "expected instruction limit error, got: {err_msg}"
        );
        Ok(())
    }

    #[test]
    fn v694_reconciles_trainer_coords_filters_vendors_maps_area_ids_and_audits_drift() -> Result<()> {
        let dir = tempdir()?;
        let zip_path = dir.path().join("GodJohnson-coords.zip");
        let v2_root = dir.path().join("v2");
        fs::create_dir_all(v2_root.join("ForeverSuite"))?;
        fs::write(v2_root.join("ForeverSuite/ForeverSuite.toc"), "## Interface: 16001\n## Version: 6.9.4\n")?;
        {
            let file = fs::File::create(&zip_path)?;
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            let entries: &[(&str, &str)] = &[
                ("GodJohnsonGoldBorder/DungeonData.lua", "GJCompanion.DungeonInfo = {}\nfor i=1,30 do GJCompanion.DungeonInfo[i]={instance=i,name='던전'..i,bosses={{name='보스'..i,loot={{id=100+i,name='드랍'..i}}}},quests={{id=387+i-1,name='퀘스트'..i,location={mapID=1453,x=41.0,y=58.0}}}} end\nGJCompanion.Dungeons = GJCompanion.DungeonInfo\n"),
                ("GodJohnsonGoldBorder/DungeonGuideData.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonPublicReference.lua", "GJCompanion.PublicDungeonItems = { [101] = { name = '드랍1', quality = 3 } }\n"),
                ("GodJohnsonGoldBorder/DungeonLevel60Data4130.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootDetails4201.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/Dungeon196Data.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLegacyEncounters196.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootRelease196.lua", "local C=GJCompanion\nfunction C.DungeonReleaseItem196(id) return nil end\n"),
                ("GodJohnsonGoldBorder/DungeonBrowser.lua", "-- stub\nlocal function DB() end\n"),
                ("GodJohnsonGoldBorder/DungeonLootCoverage218.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonSources221.lua", "-- stub\n"),
                ("GodJohnsonBiSData/BiSData.lua", "GJCompanion.BiSData = { items = { [3001] = { name = '전설의 검', slot = '주장비' } } }\n"),
                ("GodJohnsonProfessionData/ProfessionData472.lua", "GJCompanion.ProfessionData472 = { professions = { { id = 186, name = '채광', recipes = { { id = 1, name = '구리 제련', skill = 1 } }, npcs = { { npcID = 5513, name = '겔만 스톤핸드', role = '교관', mapID = 1453, x = 51.0, y = 17.2, zone = '스톰윈드', faction = 'Alliance' }, { npcID = 9999, name = '도안 상인', role = '제조법 상인', mapID = 1453, x = 63.3, y = 37.7, zone = '스톰윈드', faction = 'Alliance' } } } } }\n"),
                ("GodJohnsonRewardData/Data416.lua", "GJCompanion.RewardCatalogData416 = { items = { [5001] = { name = '한글 보상', quality = 3 } }, offers = { { itemID = 5001, mode = 'reward', team = 'Neutral' } } }\n"),
                ("GodJohnsonHunterPetData/Data4114.lua", "GJCompanion.HunterPetData4114 = { families = {{ id = 1, name = '늑대' }}, beasts = {{ npcID = 10, name = '회색 늑대', familyID = 1, minLevel = 10, maxLevel = 12 }}, abilities = {} }\n"),
                ("GodJohnsonGoldBorder/MapServiceNPCData.lua", "GJCompanion.MapServiceNPCs = { [1453] = {{ id = 5513, name = '겔만 스톤핸드', service = '채광 상급자', kind = 'professionNPC', faction = 'A', x = 0.5925, y = 0.3783 }, { id = 376, name = '대여사제 로레나', service = '직업 상급자', kind = 'classNPC', class = 'PRIEST', faction = 'A', x = 0.4953, y = 0.4460 }} }\n"),
                ("GodJohnsonGoldBorder/ClassQuestData.lua", "GJCompanion.ClassQuests = { [94773] = { id = 94773, name = 'Divine Grace', en = 'Divine Grace', level = 10, minLevel = 10, classMask = 16, side = 1, starts = {{ mapID = 1453, x = 38.8, y = 26.4 }} } }\n"),
                ("GodJohnsonGoldBorder/TrainingData.lua", "GJCompanion.TrainingData = { WARRIOR = {{ id = 78, name = '영웅의 일격', level = 1 }} }\n"),
                ("GodJohnsonGoldBorder/MapQuestStartData.lua", "GJCompanion.MapQuestStartZones = { [1453] = '387|5149|6938|22|Alliance||||0||||26|교도소장 델워터|1719' }\nfunction GJCompanion.MapQuestLocalTitle(qid) return '폭동 진압' end\n"),
                ("GodJohnsonGoldBorder/BagQuestItemGuide347.lua", "local librams={}\nlocal quests={ [10]={ name='스톰윈드 반납', contact={'제니아 캐논',1519,'스톰윈드',49.6,85.8} }, [11]={ name='제프라스 반납', contact={'보로',16593,'',42.79,23.58} }, [12]={ name='던전 내부', contact={'리드로스',2557,'혈투의 전장',50.0,50.0} }, [13]={ name='미매핑 네임스페이스 충돌', contact={'테스트',1453,'충돌지역',50.0,50.0} } }\nlocal itemUses={ [9001]={{10}}, [9002]={{11}}, [9003]={{12}}, [9004]={{13}} }\n"),
            ];
            for (name, body) in entries {
                z.start_file(*name, opts)?;
                z.write_all(body.as_bytes())?;
            }
            z.finish()?;
        }

        compile_gj_lod_packs(&zip_path, &v2_root)?;

        let pt_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Profession/Pack_prof_trainers_01.lua"))?;
        assert!(pt_lua.contains("x=0.5925") && pt_lua.contains("y=0.3783"), "Stormwind trainer must reconcile to Forever 1.60.1 coords, got: {pt_lua}");
        assert!(!pt_lua.contains("도안 상인"), "Recipe vendors must be excluded from prof_trainers, got: {pt_lua}");
        let pg_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Profession/Pack_prof_guides_01.lua"))?;
        assert!(pg_lua.contains("npcCount=1"), "prof_guides.npcCount must count trainers only, got: {pg_lua}");

        let atlas_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Atlas/Pack_atlas_npcs_01.lua"))?;
        assert!(atlas_lua.contains("category=\"trainer\"") && atlas_lua.contains("겔만 스톤핸드"), "professionNPC must be categorized as trainer, got: {atlas_lua}");

        let dq_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Dungeon/Pack_dungeon_quests_01.lua"))?;
        assert!(dq_lua.contains("questID=387") && dq_lua.contains("x=0.5149") && dq_lua.contains("y=0.6938"), "Stormwind dungeon quest must reconcile via MapQuestStartZones, got: {dq_lua}");

        let cq_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Atlas/Pack_class_quests_01.lua"))?;
        assert!(cq_lua.contains("questID=94773") && cq_lua.contains("x=0.4953") && cq_lua.contains("y=0.4460"), "Divine Grace must reconcile to Forever Cathedral coords, got: {cq_lua}");

        let bq_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_QuestExtra/Pack_bag_quest_items_01.lua"))?;
        assert!(bq_lua.contains("itemID=9001") && bq_lua.contains("mapID=1453"), "AreaID 1519 must convert to uiMapID 1453, got: {bq_lua}");
        assert!(bq_lua.contains("itemID=9002") && bq_lua.contains("mapID=2521") && bq_lua.contains("제프라스 섬"), "AreaID 16593 must convert to uiMapID 2521, got: {bq_lua}");
        assert!(!bq_lua.contains("mapID=1519") && !bq_lua.contains("mapID=16593") && !bq_lua.contains("mapID=2557"), "Raw AreaTableIDs must never leak into Pack_bag_quest_items, got: {bq_lua}");
        assert!(
            !bq_lua.lines().any(|l| l.contains("itemID=9004") && l.contains("mapID=1453")),
            "Unmapped AreaTableID colliding with uiMapID range (1453) must NOT pass through as mapID, got: {bq_lua}"
        );

        // Verify audit_lod_packs rejects invalid AreaID, missing mapID with coords, and trainer coordinate drift fail-closed
        let bad_dir = tempdir()?;
        let adir = bad_dir.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&adir)?;
        let reqs = [
            "dungeons", "dungeon_bosses", "dungeon_quests", "dungeon_loot",
            "bis", "rewards", "atlas_npcs", "map_quest_starts", "item_catalog", "quest_routes",
        ];
        for req in reqs {
            let body = if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1453,questID=9,x=0.5925,y=0.3783,level=15,minLevel=8,npc=\"겔만 스톤핸드\",title=\"채광\"}})\n".to_string()
            } else if req == "atlas_npcs" {
                "ForeverSuite_RegisterPack(\"atlas_npcs\", 2, {}, 1, 1, {{mapID=1453,name=\"겔만 스톤핸드 (채광 상급자)\",x=0.5925,y=0.3783}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(adir.join(format!("Pack_{req}_01.lua")), body)?;
        }
        fs::write(
            adir.join("Pack_prof_trainers_01.lua"),
            "ForeverSuite_RegisterPack(\"prof_trainers\", 2, {}, 1, 1, {{mapID=1453,title=\"겔만 스톤핸드 (채광)\",x=0.5100,y=0.1720}})\n",
        )?;
        fs::write(
            adir.join("Pack_bag_quest_items_01.lua"),
            "ForeverSuite_RegisterPack(\"bag_quest_items\", 2, {}, 1, 1, {{itemID=9001,mapID=1519,x=0.5,y=0.5,title=\"잘못된 AreaID\"},{itemID=9002,x=0.5,y=0.5,title=\"mapID 누락\"}})\n",
        )?;
        let err = audit_lod_packs(bad_dir.path()).unwrap_err().to_string();
        assert!(err.contains("invalid_uimap_id:bag_quest_items=1519"), "audit must reject AreaTableID 1519, got: {err}");
        assert!(err.contains("missing_uimap_id_with_coords:bag_quest_items"), "audit must reject coords with nil mapID, got: {err}");
        assert!(err.contains("trainer_coord_drift:1453:겔만 스톤핸드"), "audit must reject >3.5 unit trainer coord drift, got: {err}");

        // Verify zero-coverage fail-closed guard when prof_trainers has rows but neither atlas_npcs nor map_quest_starts matches
        fs::write(
            adir.join("Pack_atlas_npcs_01.lua"),
            "ForeverSuite_RegisterPack(\"atlas_npcs\", 2, {}, 1, 1, {{mapID=1453,name=\"다른 NPC (안내)\",x=0.5,y=0.5}})\n",
        )?;
        fs::write(
            adir.join("Pack_map_quest_starts_01.lua"),
            "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1453,questID=9,x=0.5,y=0.5,level=15,minLevel=8,npc=\"다른 NPC\",title=\"퀘스트\"}})\n",
        )?;
        fs::write(
            adir.join("Pack_bag_quest_items_01.lua"),
            "ForeverSuite_RegisterPack(\"bag_quest_items\", 2, {}, 1, 1, {{itemID=9001,mapID=1453,x=0.5,y=0.5,title=\"정상\"}})\n",
        )?;
        let err_zero = audit_lod_packs(bad_dir.path()).unwrap_err().to_string();
        assert!(err_zero.contains("trainer_coord_audit_zero_coverage"), "audit must fail-closed on 0 trainer coverage, got: {err_zero}");
        Ok(())
    }

    #[test]
    fn v697_audit_rejects_bad_turnin_and_legacy_112_stormwind_coords() -> Result<()> {
        let d = tempdir()?;
        let adir = d.path().join("ForeverSuite_Data_All");
        fs::create_dir_all(&adir)?;
        let reqs = [
            "dungeons", "dungeon_bosses", "dungeon_quests", "dungeon_loot",
            "bis", "rewards", "atlas_npcs", "map_quest_starts", "item_catalog", "quest_routes",
        ];
        for req in reqs {
            let body = if req == "dungeon_quests" {
                "ForeverSuite_RegisterPack(\"dungeon_quests\", 2, {}, 1, 1, {{questID=2928,mapID=1453,x=0.554,y=0.124,turninMapID=1453,turninX=0.554,turninY=0.124,title=\"회전천공식 발굴기\"},{questID=2923,turninMapID=9999,turninX=0.5,turninY=0.5,title=\"잘못된 완료 맵\"},{questID=2925,turninX=0.5,turninY=0.5,title=\"완료 맵 누락\"},{questID=2927,turninMapID=1426,title=\"완료 좌표 누락\"}})\n".to_string()
            } else if req == "map_quest_starts" {
                "ForeverSuite_RegisterPack(\"map_quest_starts\", 2, {}, 1, 1, {{mapID=1453,questID=2928,x=0.6263,y=0.3411,level=30,minLevel=20,npc=\"소리없는 쇼니\",title=\"회전천공식 발굴기\"}})\n".to_string()
            } else {
                format!("ForeverSuite_RegisterPack(\"{req}\", 2, {{}}, 1, 1, {{{{itemID=100,title=\"정상 아이템\"}}}})\n")
            };
            fs::write(adir.join(format!("Pack_{req}_01.lua")), body)?;
        }
        let err = audit_lod_packs(d.path()).unwrap_err().to_string();
        assert!(err.contains("legacy_112_stormwind_start:dungeon_quests#2928"), "must catch legacy 1.12 Stormwind start, got: {err}");
        assert!(err.contains("legacy_112_stormwind_turnin:dungeon_quests#2928"), "must catch legacy 1.12 Stormwind turnin, got: {err}");
        assert!(err.contains("invalid_turnin_uimap_id:dungeon_quests=9999"), "must catch invalid turninMapID, got: {err}");
        assert!(err.contains("missing_turnin_uimap_id_with_coords:dungeon_quests"), "must catch turnin coords without turninMapID, got: {err}");
        assert!(err.contains("missing_turnin_coords_with_mapid:dungeon_quests"), "must catch turninMapID without coords, got: {err}");
        Ok(())
    }

    #[test]
    fn v699_class_quest_release_corrections_and_map_reconciliation() -> Result<()> {
        let dir = tempdir()?;
        let zip_path = dir.path().join("GodJohnson-6.12.zip");
        let v2_root = dir.path().join("v2");
        fs::create_dir_all(v2_root.join("ForeverSuite"))?;
        fs::create_dir_all(v2_root.join("ForeverSuite_Data"))?;
        fs::write(
            v2_root.join("ForeverSuite/ForeverSuite.toc"),
            "## Interface: 16001\n## Title: ForeverSuite\n## Version: 6.9.9\n",
        )?;
        {
            let file = fs::File::create(&zip_path)?;
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            let entries: &[(&str, &str)] = &[
                ("GodJohnsonGoldBorder/DungeonData.lua", "GJCompanion.DungeonInfo = {}\nfor i=1,30 do GJCompanion.DungeonInfo[i]={instance=i,name='던전'..i,bosses={{name='보스'..i,loot={{id=100+i,name='드랍'..i}}}},quests={{id=387+i-1,name='퀘스트'..i,location={mapID=1453,x=41.0,y=58.0}}}} end\nGJCompanion.Dungeons = GJCompanion.DungeonInfo\n"),
                ("GodJohnsonGoldBorder/DungeonGuideData.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonPublicReference.lua", "GJCompanion.PublicDungeonItems = { [101] = { name = '드랍1', quality = 3 } }\n"),
                ("GodJohnsonGoldBorder/DungeonLevel60Data4130.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootDetails4201.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/Dungeon196Data.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLegacyEncounters196.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootRelease196.lua", "local C=GJCompanion\nfunction C.DungeonReleaseItem196(id) return nil end\n"),
                ("GodJohnsonGoldBorder/DungeonBrowser.lua", "-- stub\nlocal function DB() end\n"),
                ("GodJohnsonGoldBorder/DungeonLootCoverage218.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonSources221.lua", "-- stub\n"),
                ("GodJohnsonBiSData/BiSData.lua", "GJCompanion.BiSData = { items = { [3001] = { name = '전설의 검', slot = '주장비' } } }\n"),
                ("GodJohnsonProfessionData/ProfessionData472.lua", "GJCompanion.ProfessionData472 = { professions = { { id = 186, name = '채광', recipes = { { id = 1, name = '구리 제련', skill = 1 } }, npcs = { { npcID = 5513, name = '겔만 스톤핸드', role = '교관', mapID = 1453, x = 59.25, y = 37.83, zone = '스톰윈드', faction = 'Alliance' } } } } }\n"),
                ("GodJohnsonRewardData/Data416.lua", "GJCompanion.RewardCatalogData416 = { items = { [5001] = { name = '한글 보상', quality = 3 } }, offers = { { itemID = 5001, mode = 'reward', team = 'Neutral' } } }\n"),
                ("GodJohnsonHunterPetData/Data4114.lua", "GJCompanion.HunterPetData4114 = { families = {{ id = 1, name = '늑대' }}, beasts = {{ npcID = 10, name = '회색 늑대', familyID = 1, minLevel = 10, maxLevel = 12 }}, abilities = {} }\n"),
                ("GodJohnsonGoldBorder/MapServiceNPCData.lua", "GJCompanion.MapServiceNPCs = { [1453] = {{ id = 5513, name = '겔만 스톤핸드', service = '채광 상급자', kind = 'professionNPC', faction = 'A', x = 0.5925, y = 0.3783 }} }\n"),
                ("GodJohnsonGoldBorder/ClassQuestData.lua", "GJCompanion.ClassQuests = { [26] = { id = 26, name = '귀중한 교훈', en = 'A Lesson to Learn', level = 16, minLevel = 16, classMask = 1024, side = 1, raceMask = 32, starts = {{ mapID = 1456, x = 76.48, y = 27.22 }} }, [5641] = { id = 5641, name = '두려움 없는 용기', en = 'Chastise', level = 20, minLevel = 20, classMask = 16, side = 1, starts = {{ mapID = 1453, x = 49.53, y = 44.60 }} }, [5646] = { id = 5646, name = '파멸의 역병', en = 'Devouring Plague', level = 20, minLevel = 20, classMask = 16, side = 2, starts = {{ mapID = 1456, x = 25.64, y = 20.70 }} }, [8801] = { id = 8801, name = '다중맵 충돌', en = 'Multi Map', level = 20, minLevel = 20, classMask = 16, side = 1, starts = {{ mapID = 1453, x = 50.0, y = 50.0 }} }, [8802] = { id = 8802, name = '정확 경계', en = 'Exact Boundary', level = 20, minLevel = 20, classMask = 16, side = 1, starts = {} }, [8803] = { id = 8803, name = '스톰윈드 필터', en = 'SW Filter', level = 20, minLevel = 20, classMask = 16, side = 1, starts = {} } }\n"),
                ("GodJohnsonGoldBorder/ClassQuestReleaseCorrections.lua", "local q = GJCompanion.ClassQuests\nq[5641].starts = {}; q[5641].releaseStartNote = '포에버 공개 DB: 대사제 로한'\nq[5646].starts = {}; q[5646].name = '어둠의 희생'; q[5646].en = 'Dark Sacrifice'\n"),
                ("GodJohnsonGoldBorder/TrainingData.lua", "GJCompanion.TrainingData = { WARRIOR = {{ id = 78, name = '영웅의 일격', level = 1 }} }\n"),
                ("GodJohnsonGoldBorder/MapQuestStartData.lua", "GJCompanion.MapQuestStartZones = { [1457] = '26|3537|840|16|Alliance||||0||||16|마스렌길 베어워커|4217\\n8801|3000|3000|20|Alliance||||0||||20|NPC1|1\\n8802|3000|4000|20|Alliance||||0||||20|NPC2|2\\n8802|3200|4000|20|Alliance||||0||||20|NPC3|3', [1455] = '5641|2473|816|20|Alliance||||0||||20|대사제 로한|5141\\n8801|2000|2000|20|Alliance||||0||||20|NPC4|4', [1454] = '5646|3559|8782|20|Horde||||0||||20|우르쿄|6018', [1453] = '8803|5000|2250|20|Alliance||||0||||20|OldSW|5\\n8803|5000|2400|20|Alliance||||0||||20|NewSW|6' }\nfunction GJCompanion.MapQuestLocalTitle(qid) return nil end\n"),
            ];
            for (name, body) in entries {
                z.start_file(*name, opts)?;
                z.write_all(body.as_bytes())?;
            }
            z.finish()?;
        }

        compile_gj_lod_packs(&zip_path, &v2_root)?;

        let cq_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Atlas/Pack_class_quests_01.lua"))?;
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=26,") && l.contains("mapID=1457") && l.contains("side=1") && l.contains("x=0.3537") && l.contains("y=0.0840")),
            "#26 must reconcile to Alliance Darnassus (1457), got: {cq_lua}"
        );
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=5641,") && l.contains("mapID=1455") && l.contains("x=0.2473") && l.contains("y=0.0816") && l.contains("포에버 수락 안내")),
            "#5641 must reconcile cleared starts={{}} to Forever Ironforge (1455) and preserve releaseStartNote, got: {cq_lua}"
        );
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=5646,") && l.contains("title=\"어둠의 희생\"") && l.contains("mapID=1454") && l.contains("x=0.3559") && l.contains("y=0.8782")),
            "#5646 must apply corrected title and reconcile to Orgrimmar (1454), got: {cq_lua}"
        );
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=8801,") && !l.contains("mapID=")),
            "#8801 contradicted by multi-map index must fail closed with no pin, got: {cq_lua}"
        );
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=8802,") && l.contains("mapID=1457") && l.contains("x=0.3100") && l.contains("y=0.4000")),
            "#8802 exact 200-unit boundary (3000 & 3200) must be accepted as compact, got: {cq_lua}"
        );
        assert!(
            cq_lua.lines().any(|l| l.contains("questID=8803,") && l.contains("mapID=1453") && l.contains("x=0.5000") && l.contains("y=0.2400")),
            "#8803 must discard Stormwind ry=2250 before averaging so clean y=0.2400 survives uncontaminated, got: {cq_lua}"
        );
        Ok(())
    }

    #[test]
    fn v711_gj_6155_lazy_loot_buckets_616_bis_and_t1_preservation() -> Result<()> {
        let dir = tempdir()?;
        let zip_path = dir.path().join("GodJohnson-6.155.zip");
        let v2_root = dir.path().join("v2");
        fs::create_dir_all(v2_root.join("ForeverSuite"))?;
        fs::create_dir_all(v2_root.join("ForeverSuite_Data"))?;
        fs::create_dir_all(v2_root.join("ForeverSuite_Data_Dungeon"))?;
        fs::write(
            v2_root.join("ForeverSuite/ForeverSuite.toc"),
            "## Interface: 16001\n## Title: ForeverSuite\n## Version: 7.1.1\n",
        )?;
        fs::write(
            v2_root.join("ForeverSuite_Data_Dungeon/Pack_raid_t1_forever_01.lua"),
            "ForeverSuite_RegisterPack(\"raid_t1_dungeons\", 6, {}, 1, 1, {})\n\
             ForeverSuite_RegisterPack(\"raid_t1_bosses\", 6, {}, 1, 1, {})\n\
             ForeverSuite_RegisterPack(\"raid_t1_entrances\", 6, {}, 1, 1, {})\n",
        )?;
        fs::write(
            v2_root.join("ForeverSuite_Data_Dungeon/Pack_raid_t1_overrides.lua"),
            "ForeverSuite_RegisterPack(\"raid_t1_overrides\", 6, {}, 1, 1, {})\n",
        )?;
        {
            let file = fs::File::create(&zip_path)?;
            let mut z = zip::ZipWriter::new(file);
            let opts = zip::write::SimpleFileOptions::default();
            let entries: &[(&str, &str)] = &[
                ("GodJohnsonGoldBorder/DungeonData.lua", "GJCompanion.DungeonInfo = {}\nfor i=1,30 do GJCompanion.DungeonInfo[i]={instance=i,name='던전'..i,bosses={{name='보스'..i,loot={{id=100+i,name='드랍'..i}}}},quests={{id=387+i-1,name='퀘스트'..i}}} end\nGJCompanion.DungeonInfo[31]={key='barrow_deeps',instance=3052,name='지하 심굴',partySize=10,isRaid=false,bosses={{name='한기포효',items={278555}}}}\nGJCompanion.DungeonInfo[32]={key='brs',instance=229,name='검은바위 첨탑',partySize=10,isRaid=false,bosses={{name='드라키사스',items={101}}}}\nGJCompanion.Dungeons = GJCompanion.DungeonInfo\n"),
                ("GodJohnsonGoldBorder/DungeonGuideData.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonPublicReference.lua", "GJCompanion.PublicDungeonItems = { [101] = { name = '드랍1', quality = 3 } }\n"),
                ("GodJohnsonGoldBorder/ClassSetUpgradeData348.lua", "GJCompanion.ClassSetUpgradeData348 = { quests = { [8950] = { text = '정수 획득' } } }\n"),
                ("GodJohnsonGoldBorder/DungeonLevel60Data4130.lua", "local _t = GJCompanion.ClassSetUpgradeData348.quests[8950].text\nassert(_t == '정수 획득')\n"),
                ("GodJohnsonGoldBorder/DungeonLootDetails4201.lua", "local C=GJCompanion\nlocal buckets={[544]=function(items) rawset(items,278555,C.LazyDungeonRecord5089({name='서리울음의 망토',quality=4,itemLevel=66,slot='등',type='천'},'t0:',{})) end}\nC.DungeonLootDetails4201=setmetatable({},{__index=function(items,id) local k=math.floor(id/512); local b=buckets[k]; if b then b(items); buckets[k]=nil end; return rawget(items,id) end})\n"),
                ("GodJohnsonGoldBorder/Dungeon196Data.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLegacyEncounters196.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonLootRelease196.lua", "local C=GJCompanion\nfunction C.DungeonReleaseItem196(id) return nil end\n"),
                ("GodJohnsonGoldBorder/DungeonBrowser.lua", "-- stub\nlocal function DB() end\n"),
                ("GodJohnsonGoldBorder/DungeonLootCoverage218.lua", "-- stub\n"),
                ("GodJohnsonGoldBorder/DungeonSources221.lua", "-- stub\n"),
                ("GodJohnsonBiSData/BiSData.lua", "GJCompanion.BiSData = { items = { [226929] = { name = '마술사의 손목보호구', slot = '손목' }, [278555] = { name = '서리울음의 망토', slot = '등' } } }\n"),
                ("GodJohnsonBiSData/ItemCatalogSetSources616.lua", "GJCompanion.ForeverSetRewardSources616 = { [226929] = '세트 업그레이드 · 진지한 제안\\n교환처 · 델리아나' }\n"),
                ("GodJohnsonBiSData/ForeverAcquisition616.lua", "function GJCompanion.ForeverAcquisition616(id, limit) if id == 278555 then return { '우두머리 전리품 · 한기포효 (지하 심굴)' } end end\n"),
                ("GodJohnsonProfessionData/ProfessionData472.lua", "GJCompanion.ProfessionData472 = { professions = { { id = 186, name = '채광', recipes = { { id = 1, name = '구리 제련', skill = 1 } }, npcs = { { npcID = 5513, name = '겔만 스톤핸드', role = '교관', mapID = 1453, x = 59.25, y = 37.83, zone = '스톰윈드', faction = 'Alliance' } } } } }\n"),
                ("GodJohnsonRewardData/Data416.lua", "GJCompanion.RewardCatalogData416 = { items = { [5001] = { name = '한글 보상', quality = 3 } }, offers = { { itemID = 5001, mode = 'reward', team = 'Neutral' } } }\n"),
                ("GodJohnsonHunterPetData/Data4114.lua", "GJCompanion.HunterPetData4114 = { families = {{ id = 1, name = '늑대' }}, beasts = {{ npcID = 10, name = '회색 늑대', familyID = 1, minLevel = 10, maxLevel = 12 }}, abilities = {} }\n"),
                ("GodJohnsonGoldBorder/MapServiceNPCData.lua", "GJCompanion.MapServiceNPCs = { [1453] = {{ id = 5513, name = '겔만 스톤핸드', service = '채광 상급자', kind = 'professionNPC', faction = 'A', x = 0.5925, y = 0.3783 }} }\n"),
                ("GodJohnsonGoldBorder/ClassQuestData.lua", "GJCompanion.ClassQuests = { [26] = { id = 26, name = '귀중한 교훈', en = 'A Lesson to Learn', level = 16, minLevel = 16, classMask = 1024, side = 1, raceMask = 32, starts = {{ mapID = 1457, x = 35.37, y = 8.40 }} } }\n"),
                ("GodJohnsonGoldBorder/TrainingData.lua", "GJCompanion.TrainingData = { WARRIOR = {{ id = 78, name = '영웅의 일격', level = 1 }} }\n"),
                ("GodJohnsonGoldBorder/MapQuestStartData.lua", "GJCompanion.MapQuestStartZones = { [1457] = '26|3537|840|16|Alliance||||0||||16|마스렌길|4217' }\nfunction GJCompanion.MapQuestLocalTitle(qid) return nil end\n"),
            ];
            for (name, body) in entries {
                z.start_file(*name, opts)?;
                z.write_all(body.as_bytes())?;
            }
            z.finish()?;
        }

        compile_gj_lod_packs(&zip_path, &v2_root)?;

        // 1. Lazy bucket loot materialized
        let loot_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Dungeon/Pack_dungeon_loot_01.lua"))?;
        assert!(loot_lua.contains("itemID=278555") && loot_lua.contains("서리울음의 망토"), "Lazy bucket 4201 loot must materialize: {loot_lua}");
        // 2. 10-man Barrow Deeps flagged as isRaid=true, while 10-man BRS stays isRaid=false (B1)
        let dun_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_Dungeon/Pack_dungeons_01.lua"))?;
        assert!(dun_lua.lines().any(|l| l.contains("id=\"barrow_deeps\"") && l.contains("isRaid=true")), "10-man Barrow Deeps must be isRaid=true: {dun_lua}");
        assert!(dun_lua.lines().any(|l| l.contains("id=\"brs\"") && l.contains("isRaid=false")), "10-man BRS dungeon must stay isRaid=false: {dun_lua}");
        // 3. BiS enriched with ForeverSetRewardSources616 & ForeverAcquisition616
        let bis_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data_BiS/Pack_bis_01.lua"))?;
        assert!(bis_lua.contains("itemID=226929") && bis_lua.contains("세트 업그레이드"), "BiS must include ItemCatalogSetSources616: {bis_lua}");
        assert!(bis_lua.contains("itemID=278555") && bis_lua.contains("한기포효"), "BiS must include ForeverAcquisition616 fallback: {bis_lua}");
        // 4. Manual T1 raid packs preserved in directory, TOC, and manifest.lua
        assert!(v2_root.join("ForeverSuite_Data_Dungeon/Pack_raid_t1_forever_01.lua").is_file());
        assert!(v2_root.join("ForeverSuite_Data_Dungeon/Pack_raid_t1_overrides.lua").is_file());
        let dun_toc = fs::read_to_string(v2_root.join("ForeverSuite_Data_Dungeon/ForeverSuite_Data_Dungeon.toc"))?;
        assert!(dun_toc.contains("Pack_raid_t1_forever_01.lua") && dun_toc.contains("Pack_raid_t1_overrides.lua"));
        let manifest_lua = fs::read_to_string(v2_root.join("ForeverSuite_Data/manifest.lua"))?;
        assert!(manifest_lua.contains("raid_t1_dungeons") && manifest_lua.contains("raid_t1_overrides") && manifest_lua.contains("GodJohnson-6.155"));
        Ok(())
    }

    #[test]
    fn v712_p2_13_14_lazy_bucket_whitespace_t1_content_and_atomic_rollback() -> Result<()> {
        // 1. Whitespace-resilient lazy bucket patcher handles spacing changes AND fails closed on format drift
        let spaced = "local C = GJCompanion\nlocal buckets = {}\nC . DungeonLootDetails4201 = setmetatable ( {}, {} )\n";
        let patched = patch_lazy_loot_4201_source(spaced)?;
        assert!(patched.contains("C.__FS_LootBuckets4201=buckets;"), "Whitespace variant must be patched");

        let drifted = "local C = GJCompanion\nlocal x = setmetatable ({}, {})\n";
        assert!(patch_lazy_loot_4201_source(drifted).is_err(), "Drifted setmetatable without anchor must fail closed");

        // 2. Atomic generation commit rolls back BOTH addon dirs AND manifest files on failure
        let dir = tempdir()?;
        let addon_target = dir.path().join("ForeverSuite_Data_Dungeon");
        let addon_stage = dir.path().join(".stage_addon");
        let addon_prev = dir.path().join(".prev_addon");
        fs::create_dir_all(&addon_target)?;
        fs::create_dir_all(&addon_stage)?;
        fs::write(addon_target.join("old.lua"), "OLD_ADDON")?;
        fs::write(addon_stage.join("new.lua"), "NEW_ADDON")?;

        let m_target = dir.path().join("manifest.lua");
        let m_stage = dir.path().join(".manifest.tmp");
        let m_prev = dir.path().join(".manifest.prev");
        fs::write(&m_target, "OLD_MANIFEST")?;
        fs::write(&m_stage, "NEW_MANIFEST")?;

        // Second file points to a missing stage_path to force mid-commit failure AFTER addon_target & m_target swapped!
        let missing_stage = dir.path().join(".nonexistent.tmp");
        let j_target = dir.path().join("gj_lod_manifest.json");
        let j_prev = dir.path().join(".gj.prev");
        fs::write(&j_target, "OLD_JSON")?;

        let res = commit_staged_generation(
            vec![StagedAddon {
                stage_dir: addon_stage,
                target_dir: addon_target.clone(),
                prev_dir: addon_prev,
            }],
            vec![
                StagedFile {
                    stage_path: m_stage,
                    target_path: m_target.clone(),
                    prev_path: m_prev,
                },
                StagedFile {
                    stage_path: missing_stage,
                    target_path: j_target.clone(),
                    prev_path: j_prev,
                },
            ],
        );
        assert!(res.is_err(), "Mid-commit failure must error");
        assert_eq!(fs::read_to_string(addon_target.join("old.lua"))?, "OLD_ADDON", "Addon directory must roll back");
        assert_eq!(fs::read_to_string(&m_target)?, "OLD_MANIFEST", "manifest.lua must roll back");
        assert_eq!(fs::read_to_string(&j_target)?, "OLD_JSON", "gj_lod_manifest.json must remain intact");
        Ok(())
    }
}
