use anyhow::{bail, Context, Result};
use regex::Regex;
use serde::Serialize;
use std::collections::BTreeMap;
use std::fs;
use std::path::Path;

#[derive(Debug, Default, Serialize)]
pub struct TaintReportData {
    pub taint_log_evidence_lines: usize,
    pub saved_vars_has_diagnostics: bool,
    pub taint_log_hits: BTreeMap<String, usize>,
    pub fs_taint_hits: BTreeMap<String, usize>,
    pub third_party_taint_hits: BTreeMap<String, usize>,
    pub canary_counts: BTreeMap<String, usize>,
    pub fs_canary_counts: BTreeMap<String, usize>,
    pub canary_taint_total: usize,
    pub canary_unaccounted_total: usize,
    pub gj_usage: BTreeMap<String, usize>,
    pub fs_total_incidents: usize,
    pub verdict: String,
    pub reason: String,
}

fn is_foreversuite_addon(addon: &str) -> bool {
    let lower = addon.to_ascii_lowercase();
    lower == "foreversuite" || lower.starts_with("foreversuite_")
}

fn is_foreversuite_key(key: &str) -> bool {
    let lower = key.to_ascii_lowercase();
    if let Some(rest) = lower.strip_prefix("taintedby:") {
        return is_foreversuite_addon(rest);
    }
    if let Some(rest) = lower.strip_prefix("stackref:") {
        return is_foreversuite_addon(rest);
    }
    if lower.starts_with("unclassifiedfs:") || lower.starts_with("secretcanary:") {
        return true;
    }
    if let Some((head, tail)) = lower.split_once(':') {
        // SavedVariables canary format: BLOCKED:ForeverSuite:Func or FORBIDDEN:SECRET:Func
        if head == "blocked" || head == "forbidden" {
            if let Some((addon, _)) = tail.split_once(':') {
                return is_foreversuite_addon(addon) || addon == "secret" || addon == "unknown";
            }
            return is_foreversuite_addon(tail) || tail == "secret" || tail == "unknown";
        }
        return is_foreversuite_addon(head);
    }
    is_foreversuite_addon(&lower)
}

pub fn parse_taint_log_with_evidence(content: &str) -> (BTreeMap<String, usize>, usize) {
    let mut counts = BTreeMap::new();
    let mut evidence_lines = 0usize;

    let re_wow_ts = Regex::new(r"^\s*\d{1,2}/\d{1,2}\s+\d{1,2}:\d{2}").expect("valid regex");
    let re_retail = Regex::new(
        r"(?i)blocked(?:\s+in\s+combat)?\s+because\s+of\s+taint\s+from\s+([A-Za-z0-9_-]+)\s*-\s*([A-Za-z0-9_.:()]+)",
    )
    .expect("valid regex");
    // Match `AddOn 'Name'` whether target function is quoted or unquoted
    let re_addon_quoted = Regex::new(
        r#"(?i)(?:ADDON_ACTION_BLOCKED|ADDON_ACTION_FORBIDDEN).*?AddOn\s+['"]([A-Za-z0-9_-]+)['"](?:.*?(?:['"]([A-Za-z0-9_.:()]+)['"]|function\s+([A-Za-z0-9_.:()]+)))?"#,
    )
    .expect("valid regex");
    // Space-separated: `ADDON_ACTION_BLOCKED ForeverSuite CompactRaidFrame1:Show()` or `ADDON_ACTION_FORBIDDEN ForeverSuite CastSpellByName()`
    // Must run BEFORE colon-attached form so `Frame:Show()` isn't mistaken for `Addon:Func`!
    let re_blocked_space = Regex::new(
        r"(?i)(?:ADDON_ACTION_BLOCKED|ADDON_ACTION_FORBIDDEN)\s+([A-Za-z0-9_-]+)\s+([A-Za-z0-9_.:()]+)",
    )
    .expect("valid regex");
    // Colon-attached immediately after event/action token: `ADDON_ACTION_FORBIDDEN GodJohnsonGoldBorder:Show()`
    let re_blocked_colon = Regex::new(
        r"(?i)(?:ADDON_ACTION_BLOCKED|ADDON_ACTION_FORBIDDEN|Action\[.*?\]\s+(?:blocked|forbidden))\s+([A-Za-z0-9_-]+):([A-Za-z0-9_.:()]+)",
    )
    .expect("valid regex");
    let re_tainted = Regex::new(
        r"(?i)(?:Execution|Global(?:\s+variable)?\s+\S+(?:\s+was)?)\s+tainted\s+by\s+([A-Za-z0-9_-]+)",
    )
    .expect("valid regex");
    let re_addon_stack =
        Regex::new(r"(?i)Interface[/\\]AddOns[/\\](ForeverSuite[A-Za-z0-9_-]*)").expect("valid regex");

    for line in content.lines() {
        let lower = line.to_ascii_lowercase();
        let has_taint_kw = lower.contains("taint")
            || lower.contains("blocked")
            || lower.contains("forbidden");

        let mut matched_key: Option<String> = None;

        if let Some(cap) = re_retail.captures(line) {
            matched_key = Some(format!("{}:{}", &cap[1], &cap[2]));
        } else if let Some(cap) = re_addon_quoted.captures(line) {
            let fn_name = cap
                .get(2)
                .or_else(|| cap.get(3))
                .map(|m| m.as_str())
                .unwrap_or("ProtectedAction");
            matched_key = Some(format!("{}:{}", &cap[1], fn_name));
        } else if let Some(cap) = re_blocked_space.captures(line) {
            matched_key = Some(format!("{}:{}", &cap[1], &cap[2]));
        } else if let Some(cap) = re_blocked_colon.captures(line) {
            matched_key = Some(format!("{}:{}", &cap[1], &cap[2]));
        } else if let Some(cap) = re_tainted.captures(line) {
            matched_key = Some(format!("TaintedBy:{}", &cap[1]));
        } else if has_taint_kw {
            if let Some(cap) = re_addon_stack.captures(line) {
                matched_key = Some(format!("StackRef:{}", &cap[1]));
            }
        }

        // Unbreakable Fail-Closed safety net: any taint/blocked/forbidden line mentioning ForeverSuite
        // that was either unmatched or attributed to a non-ForeverSuite key MUST still be flagged.
        let mut recorded_any = false;
        if let Some(k) = matched_key {
            let fs_attributed = is_foreversuite_key(&k);
            *counts.entry(k).or_insert(0) += 1;
            recorded_any = true;
            if has_taint_kw && lower.contains("foreversuite") && !fs_attributed {
                let snippet: String = line.trim().chars().take(64).collect();
                *counts
                    .entry(format!("UnclassifiedFS:{}", snippet))
                    .or_insert(0) += 1;
            }
        } else if has_taint_kw && lower.contains("foreversuite") {
            let snippet: String = line.trim().chars().take(64).collect();
            *counts
                .entry(format!("UnclassifiedFS:{}", snippet))
                .or_insert(0) += 1;
            recorded_any = true;
        }

        if recorded_any || re_wow_ts.is_match(line) {
            evidence_lines += 1;
        }
    }
    (counts, evidence_lines)
}

/// Extract a strictly balanced `{ ... }` Lua table substring starting at `open_brace_idx`.
/// Returns `None` if `open_brace_idx` is not `{` or if the table is truncated/unbalanced.
fn extract_balanced_table_at(content: &str, open_brace_idx: usize) -> Option<&str> {
    let bytes = content.as_bytes();
    if open_brace_idx >= bytes.len() || bytes[open_brace_idx] != b'{' {
        return None;
    }
    let mut i = open_brace_idx;
    let mut depth = 0usize;
    let mut in_str = false;
    let mut escaped = false;
    while i < bytes.len() {
        let b = bytes[i];
        if in_str {
            if escaped {
                escaped = false;
            } else if b == b'\\' {
                escaped = true;
            } else if b == b'"' {
                in_str = false;
            }
        } else {
            match b {
                b'"' => in_str = true,
                b'{' => depth += 1,
                b'}' => {
                    depth = depth.saturating_sub(1);
                    if depth == 0 {
                        return Some(&content[open_brace_idx..=i]);
                    }
                }
                _ => {}
            }
        }
        i += 1;
    }
    None
}

/// Find a DIRECT child key `["key_name"] = <value>` at `depth == 1` inside a balanced Lua table `{ ... }`.
/// Returns the slice starting immediately after `=` (trimmed of leading ASCII whitespace).
fn find_direct_field_value<'a>(table_src: &'a str, key_name: &str) -> Option<&'a str> {
    let bytes = table_src.as_bytes();
    if bytes.first() != Some(&b'{') || bytes.last() != Some(&b'}') {
        return None;
    }
    let needle = format!("[\"{}\"]", key_name);
    let needle_bytes = needle.as_bytes();
    let mut i = 0usize;
    let mut depth = 0usize;
    let mut in_str = false;
    let mut escaped = false;

    while i < bytes.len() {
        let b = bytes[i];
        if in_str {
            if escaped {
                escaped = false;
            } else if b == b'\\' {
                escaped = true;
            } else if b == b'"' {
                in_str = false;
            }
            i += 1;
            continue;
        }
        if depth == 1 && bytes[i..].starts_with(needle_bytes) {
            let mut j = i + needle_bytes.len();
            while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                j += 1;
            }
            if j < bytes.len() && bytes[j] == b'=' {
                j += 1;
                while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                    j += 1;
                }
                return Some(&table_src[j..]);
            }
        }
        match b {
            b'"' => in_str = true,
            b'{' => depth += 1,
            b'}' => depth = depth.saturating_sub(1),
            _ => {}
        }
        i += 1;
    }
    None
}

fn find_direct_child_table<'a>(table_src: &'a str, key_name: &str) -> Option<&'a str> {
    let val = find_direct_field_value(table_src, key_name)?;
    if !val.starts_with('{') {
        return None;
    }
    extract_balanced_table_at(val, 0)
}

fn find_direct_child_usize(table_src: &str, key_name: &str) -> Option<usize> {
    let val = find_direct_field_value(table_src, key_name)?;
    let digits_len = val.bytes().take_while(|b| b.is_ascii_digit()).count();
    if digits_len == 0 {
        return None;
    }
    val[..digits_len].parse::<usize>().ok()
}

/// Strictly descend `ForeverSuiteV2DB = { ... }` -> direct `["v2"]` -> direct `["diagnostics"]`
/// requiring BOTH `["taintTotal"]` and `["taintCounts"]` to be present (Fail-Closed on truncated/empty/legacy SV).
pub fn parse_active_saved_vars_diagnostics(
    content: &str,
) -> (bool, BTreeMap<String, usize>, usize, BTreeMap<String, usize>) {
    let mut taint_counts = BTreeMap::new();
    let gj_usage = BTreeMap::new();

    let re_v2_root = Regex::new(r"(?m)^\s*ForeverSuiteV2DB\s*=\s*\{").expect("valid regex");
    let Some(m) = re_v2_root.find(content) else {
        return (false, taint_counts, 0, gj_usage);
    };
    let open_brace_pos = m.end() - 1;
    let Some(v2_root_tbl) = extract_balanced_table_at(content, open_brace_pos) else {
        // Truncated or corrupted outer table -> Fail-Closed NOT_RUN
        return (false, taint_counts, 0, gj_usage);
    };
    let Some(v2_tbl) = find_direct_child_table(v2_root_tbl, "v2") else {
        return (false, taint_counts, 0, gj_usage);
    };
    let Some(diag_tbl) = find_direct_child_table(v2_tbl, "diagnostics") else {
        return (false, taint_counts, 0, gj_usage);
    };
    let Some(taint_total) = find_direct_child_usize(diag_tbl, "taintTotal") else {
        return (false, taint_counts, 0, gj_usage);
    };
    let Some(tc_tbl) = find_direct_child_table(diag_tbl, "taintCounts") else {
        return (false, taint_counts, 0, gj_usage);
    };

    let re_kv = Regex::new(r#"\["([^"]+)"\]\s*=\s*(\d+)"#).expect("valid regex");
    for kv in re_kv.captures_iter(tc_tbl) {
        if let Ok(n) = kv[2].parse::<usize>() {
            *taint_counts.entry(kv[1].to_string()).or_insert(0) += n;
        }
    }

    (true, taint_counts, taint_total, gj_usage)
}

pub fn build_report_data(
    taint_log_text: Option<&str>,
    saved_vars_text: Option<&str>,
) -> TaintReportData {
    let mut report = TaintReportData::default();
    let mut missing_evidence_reasons: Vec<&str> = Vec::new();

    if let Some(text) = taint_log_text {
        let (hits, ev_lines) = parse_taint_log_with_evidence(text);
        report.taint_log_evidence_lines = ev_lines;
        if ev_lines == 0 {
            missing_evidence_reasons
                .push("taint.log has 0 recognized WoW log lines (enable /console taintLog 2)");
        }
        report.taint_log_hits = hits;
        for (k, v) in &report.taint_log_hits {
            if is_foreversuite_key(k) {
                report.fs_taint_hits.insert(k.clone(), *v);
            } else {
                report.third_party_taint_hits.insert(k.clone(), *v);
            }
        }
    }
    if let Some(text) = saved_vars_text {
        let (has_diag, tc, taint_total, gj) = parse_active_saved_vars_diagnostics(text);
        report.saved_vars_has_diagnostics = has_diag;
        if !has_diag {
            missing_evidence_reasons.push(
                "SavedVariables missing valid ForeverSuiteV2DB.v2.diagnostics (taintTotal + taintCounts)",
            );
        }
        let recorded_sum: usize = tc.values().sum();
        report.canary_taint_total = taint_total;
        report.canary_unaccounted_total = taint_total.saturating_sub(recorded_sum);
        for (k, v) in &tc {
            if is_foreversuite_key(k) {
                report.fs_canary_counts.insert(k.clone(), *v);
            }
        }
        report.canary_counts = tc;
        report.gj_usage = gj;
    }

    let fs_log_total: usize = report.fs_taint_hits.values().sum();
    let fs_canary_total: usize = report.fs_canary_counts.values().sum();
    report.fs_total_incidents = fs_log_total + fs_canary_total + report.canary_unaccounted_total;

    if report.fs_total_incidents > 0 {
        report.verdict = "FAIL".to_string();
        report.reason = format!(
            "detected {} ForeverSuite/unaccounted taint incident(s)",
            report.fs_total_incidents
        );
    } else if !missing_evidence_reasons.is_empty() {
        report.verdict = "NOT_RUN".to_string();
        report.reason = missing_evidence_reasons.join("; ");
    } else {
        report.verdict = "PASS".to_string();
        report.reason = "verified clean evidence with 0 ForeverSuite taint incidents".to_string();
    }
    report
}

pub fn run_report(
    taint_log: Option<&Path>,
    saved_vars: Option<&Path>,
    out_json: Option<&Path>,
    allow_fail: bool,
) -> Result<()> {
    if taint_log.is_none() && saved_vars.is_none() {
        bail!("Provide at least one of --taint-log or --saved-vars");
    }

    let taint_text = match taint_log {
        Some(p) => Some(
            fs::read_to_string(p)
                .with_context(|| format!("Failed to read taint log: {}", p.display()))?,
        ),
        None => None,
    };
    let sv_text = match saved_vars {
        Some(p) => Some(
            fs::read_to_string(p)
                .with_context(|| format!("Failed to read SavedVariables: {}", p.display()))?,
        ),
        None => None,
    };

    let report = build_report_data(taint_text.as_deref(), sv_text.as_deref());

    println!("=== ForeverSuite fsx taint-report ===");
    println!(
        "[taint.log evidence lines: {} | ForeverSuite hits: {} ({} total) | Third-party: {} ({} total)]",
        report.taint_log_evidence_lines,
        report.fs_taint_hits.len(),
        report.fs_taint_hits.values().sum::<usize>(),
        report.third_party_taint_hits.len(),
        report.third_party_taint_hits.values().sum::<usize>()
    );
    print_sorted(&report.fs_taint_hits);
    print_sorted(&report.third_party_taint_hits);
    println!(
        "[Active v2.diagnostics Canary: present={} | taintTotal={} | unaccounted={} | ForeverSuite hits={}]",
        report.saved_vars_has_diagnostics,
        report.canary_taint_total,
        report.canary_unaccounted_total,
        report.fs_canary_counts.values().sum::<usize>()
    );
    print_sorted(&report.canary_counts);
    println!("[VERDICT] {} — {}", report.verdict, report.reason);

    if let Some(out_path) = out_json {
        if let Some(parent) = out_path.parent() {
            if !parent.as_os_str().is_empty() {
                fs::create_dir_all(parent)?;
            }
        }
        let json = serde_json::to_string_pretty(&report)?;
        fs::write(out_path, json)
            .with_context(|| format!("Failed to write JSON report: {}", out_path.display()))?;
        println!("[OK] Wrote JSON evidence bundle: {}", out_path.display());
    }

    if report.verdict != "PASS" && !allow_fail {
        bail!(
            "Fail-Closed AC-10 gate [{}]: {}",
            report.verdict,
            report.reason
        );
    }

    Ok(())
}

fn print_sorted(map: &BTreeMap<String, usize>) {
    let mut rows: Vec<(&String, &usize)> = map.iter().collect();
    rows.sort_by(|a, b| b.1.cmp(a.1).then_with(|| a.0.cmp(b.0)));
    for (k, v) in rows {
        println!("  {:>6}x  {}", v, k);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn fail_closed_on_empty_or_garbage_inputs_no_false_pass() {
        let empty_log = build_report_data(Some(""), None);
        assert_eq!(empty_log.verdict, "NOT_RUN");

        let garbage_log = build_report_data(Some("hello world\nnot a wow taint log\n"), None);
        assert_eq!(garbage_log.verdict, "NOT_RUN");

        let garbage_sv = build_report_data(None, Some("RandomAddonDB = { foo = 1 }"));
        assert_eq!(garbage_sv.verdict, "NOT_RUN");
    }

    #[test]
    fn catches_all_1601_foreversuite_taint_variants_and_handles_hyphens() {
        let log = "11/28 23:00:01.000 An action was blocked because of taint from ForeverSuite - Button:Show()\n\
11/28 23:00:02.000 Global variable SLASH_FOREVERSUITE1 tainted by ForeverSuite\n\
11/28 23:00:03.000 ADDON_ACTION_BLOCKED AddOn 'ForeverSuite' tried to call 'CompactRaidFrame1:Show()'\n\
11/28 23:00:04.000 ADDON_ACTION_FORBIDDEN ForeverSuite CastSpellByName()\n\
11/28 23:00:05.000 Taint: Interface/AddOns/ForeverSuite/Features/Bootstrap.lua Blocked\n\
11/28 23:00:06.000 Execution tainted by DBM-Core\n";
        let rep = build_report_data(Some(log), None);
        assert_eq!(rep.verdict, "FAIL");
        assert_eq!(rep.fs_total_incidents, 5);
        assert_eq!(rep.third_party_taint_hits.get("TaintedBy:DBM-Core"), Some(&1));
    }

    #[test]
    fn catches_adversarial_space_colon_and_unquoted_addon_blocked_lines() {
        let cases = [
            "11/28 23:01 ADDON_ACTION_FORBIDDEN ForeverSuite CompactRaidFrame1:Show()",
            "11/28 23:02 ADDON_ACTION_BLOCKED ForeverSuite Button:SetAttribute()",
            "11/28 23:03 ADDON_ACTION_BLOCKED AddOn 'ForeverSuite' tried to call the protected function CompactRaidFrame1:Show()",
            "11/28 23:04 ADDON_ACTION_BLOCKED ForeverSuite UseAction() Interface/AddOns/ForeverSuite/a.lua:12",
        ];
        for line in cases {
            let rep = build_report_data(Some(line), None);
            assert_eq!(
                rep.verdict, "FAIL",
                "Expected FAIL for ForeverSuite line: {line} (hits={:?})",
                rep.taint_log_hits
            );
            assert!(
                rep.fs_total_incidents >= 1,
                "Expected fs_total_incidents >= 1 for: {line}"
            );
        }

        let dbm_line = "11/28 23:05 ADDON_ACTION_BLOCKED DBM-Core Frame:Show()";
        let dbm_rep = build_report_data(Some(dbm_line), None);
        assert_eq!(dbm_rep.verdict, "PASS");
        assert_eq!(
            dbm_rep.third_party_taint_hits.get("DBM-Core:Frame:Show()"),
            Some(&1)
        );
    }

    #[test]
    fn strict_saved_vars_tree_descent_rejects_truncated_empty_nil_and_nested_decoys() {
        // 1. Truncated outer table -> NOT_RUN (never PASS!)
        let truncated = r#"
ForeverSuiteV2DB = {
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 0,
            ["taintCounts"] = {},
        },
    },
"#;
        assert_eq!(build_report_data(None, Some(truncated)).verdict, "NOT_RUN");

        // 2. Empty diagnostics table missing taintTotal/taintCounts -> NOT_RUN
        let empty_diag = r#"
ForeverSuiteV2DB = {
    ["v2"] = {
        ["diagnostics"] = {},
    },
}
"#;
        assert_eq!(build_report_data(None, Some(empty_diag)).verdict, "NOT_RUN");

        // 3. ForeverSuiteV2DB = nil followed by legacy ForeverSuiteDB -> NOT_RUN
        let nil_v2 = r#"
ForeverSuiteV2DB = nil
ForeverSuiteDB = {
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 0,
            ["taintCounts"] = {},
        },
    },
}
"#;
        assert_eq!(build_report_data(None, Some(nil_v2)).verdict, "NOT_RUN");

        // 4. Nested decoy profiles.account.diagnostics BEFORE real v2.diagnostics (3 FS hits) -> FAIL!
        let decoy_before_real = r#"
ForeverSuiteV2DB = {
    ["profiles"] = {
        ["account"] = {
            ["diagnostics"] = {
                ["taintTotal"] = 0,
                ["taintCounts"] = {},
            },
        },
    },
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 3,
            ["taintCounts"] = { ["BLOCKED:ForeverSuite:Show"] = 3 },
        },
    },
}
"#;
        let rep = build_report_data(None, Some(decoy_before_real));
        assert_eq!(rep.verdict, "FAIL");
        assert_eq!(rep.fs_total_incidents, 3);
    }

    #[test]
    fn passes_clean_timestamped_log_with_third_party_only_and_ignores_backup_sv() {
        let log = "11/28 23:00:01.000 Execution tainted by SomeOtherAddon\n\
11/28 23:00:02.000 An action was blocked in combat because of taint from SomeOtherAddon - CompactRaidFrame:Show()\n";
        let sv = r#"
ForeverSuiteDB = {
    ["_diagnostics"] = {
        ["taintCounts"] = { ["BLOCKED:ForeverSuite:OldLegacy"] = 9 },
    },
}
ForeverSuiteV2DB = {
    ["_backup_v5"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 4,
            ["taintCounts"] = { ["BLOCKED:ForeverSuite:OldV5"] = 4 },
        },
    },
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 0,
            ["taintCounts"] = {},
        },
    },
}
"#;
        let rep = build_report_data(Some(log), Some(sv));
        assert_eq!(rep.verdict, "PASS");
        assert_eq!(rep.fs_total_incidents, 0);
        assert_eq!(rep.third_party_taint_hits.len(), 2);
        assert!(rep.saved_vars_has_diagnostics);
    }

    #[test]
    fn flags_unaccounted_taint_total_and_secret_or_unknown_canary_fail_closed() {
        let sv_capped = r#"
ForeverSuiteV2DB = {
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 5,
            ["taintCounts"] = { ["BLOCKED:OtherAddon:Foo"] = 2 },
        },
    },
}
"#;
        let rep1 = build_report_data(None, Some(sv_capped));
        assert_eq!(rep1.verdict, "FAIL");
        assert_eq!(rep1.canary_unaccounted_total, 3);

        let sv_secret = r#"
ForeverSuiteV2DB = {
    ["v2"] = {
        ["diagnostics"] = {
            ["taintTotal"] = 2,
            ["taintCounts"] = { ["BLOCKED:SECRET:Show"] = 1, ["BLOCKED:UNKNOWN:UNKNOWN"] = 1 },
        },
    },
}
"#;
        let rep2 = build_report_data(None, Some(sv_secret));
        assert_eq!(rep2.verdict, "FAIL");
        assert_eq!(rep2.fs_total_incidents, 2);
    }
}
