use crate::manifest::{
    forbidden_combat_apis, forbidden_legacy_apis, parse_toc, verified_c_apis,
};
use anyhow::{bail, Context, Result};
use full_moon::ast::{
    Assignment, Block, Call, Expression, FunctionArgs, FunctionBody, FunctionCall, Index,
    LocalAssignment, Prefix, Suffix, Var,
};
use full_moon::node::Node;
use full_moon::visitors::{Visit, Visitor};
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use walkdir::WalkDir;

const DOMAIN_ALLOWED_GLOBALS: &[&str] = &[
    "assert", "error", "ipairs", "math", "next", "pairs", "pcall", "select", "string", "table",
    "tonumber", "tostring", "type", "unpack", "xpcall", "true", "false", "nil",
];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Layer {
    Domain,
    Api,
    Blizzard,
    Bridges,
    Secure,
    Ui,
    Features,
    Other,
}

impl Layer {
    fn from_rel_path(rel: &Path) -> Self {
        let first = rel
            .components()
            .next()
            .and_then(|c| c.as_os_str().to_str())
            .unwrap_or("");
        match first {
            "Domain" => Layer::Domain,
            "Api" => Layer::Api,
            "Blizzard" => Layer::Blizzard,
            "Bridges" => Layer::Bridges,
            "Secure" => Layer::Secure,
            "UI" => Layer::Ui,
            "Features" => Layer::Features,
            _ => Layer::Other,
        }
    }
}

#[derive(Debug)]
pub struct CheckReport {
    pub files_checked: usize,
}

struct AstRuleChecker {
    file_label: String,
    layer: Layer,
    scope_stack: Vec<HashSet<String>>,
    aliases: HashMap<String, String>,
    child_region_parents: HashMap<String, String>,
    violations: Vec<String>,
}

impl AstRuleChecker {
    fn new(file_label: String, layer: Layer) -> Self {
        Self {
            file_label,
            layer,
            scope_stack: vec![HashSet::new()],
            aliases: HashMap::new(),
            child_region_parents: HashMap::new(),
            violations: Vec::new(),
        }
    }

    fn define_local(&mut self, name: String) {
        if let Some(top) = self.scope_stack.last_mut() {
            top.insert(name);
        }
    }

    fn is_local(&self, name: &str) -> bool {
        self.scope_stack.iter().rev().any(|s| s.contains(name))
    }

    fn push_violation(&mut self, msg: impl Into<String>) {
        self.violations
            .push(format!("[{}] {}", self.file_label, msg.into()));
    }

    fn strip_quotes(raw: &str) -> Option<String> {
        let s = raw.trim();
        if (s.starts_with('"') && s.ends_with('"') && s.len() >= 2)
            || (s.starts_with('\'') && s.ends_with('\'') && s.len() >= 2)
        {
            return Some(s[1..s.len() - 1].to_string());
        }
        None
    }

    fn extract_suffix_key(&self, suf: &Suffix) -> Option<String> {
        if let Suffix::Index(idx) = suf {
            match idx {
                Index::Dot { name, .. } => return Some(name.token().to_string()),
                Index::Brackets { expression, .. } => {
                    let raw = expression.to_string();
                    let trimmed = raw.trim();
                    if let Some(lit) = Self::strip_quotes(trimmed) {
                        return Some(lit);
                    }
                    if let Some(aliased) = self.aliases.get(trimmed) {
                        if let Some(lit) = Self::strip_quotes(aliased) {
                            return Some(lit);
                        }
                        return Some(aliased.clone());
                    }
                }
                _ => {}
            }
        }
        None
    }

    fn prefix_ident(prefix: &Prefix) -> String {
        match prefix {
            Prefix::Name(tok) => tok.token().to_string(),
            other => other.to_string().trim().to_string(),
        }
    }

    fn resolve_alias_chain(&self, raw: &str) -> String {
        let mut cur = raw.trim().to_string();
        for _ in 0..8 {
            if let Some(next) = self.aliases.get(&cur) {
                if next == &cur {
                    break;
                }
                cur = next.clone();
            } else if let Some(dot) = cur.find('.') {
                let prefix = &cur[..dot];
                if let Some(next_prefix) = self.aliases.get(prefix) {
                    let candidate = format!("{}{}", next_prefix, &cur[dot..]);
                    if candidate == cur {
                        break;
                    }
                    cur = candidate;
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        cur
    }

    fn canonical_path(&self, head: &str, keys: &[String]) -> Vec<String> {
        let mut parts = Vec::new();
        let resolved_head = self.resolve_alias_chain(head);
        for seg in resolved_head.split('.') {
            if !seg.is_empty() {
                parts.push(seg.to_string());
            }
        }
        parts.extend(keys.iter().cloned());
        if parts.first().map(String::as_str) == Some("_G") && parts.len() > 1 {
            parts.remove(0);
        }
        parts
    }

    fn check_c_api(&mut self, ns: &str, method: &str) {
        let full = format!("{ns}.{method}");
        if self.layer == Layer::Domain {
            self.push_violation(format!(
                "Domain layer must be pure (zero WoW I/O): forbidden call '{full}'"
            ));
            return;
        }
        if !verified_c_apis().contains(full.as_str()) {
            self.push_violation(format!("Unverified WoW Forever 1.60.1 C_* API: '{full}'"));
        }
        if full == "C_QuestLog.SetSelectedQuest" {
            self.push_violation(
                "C_QuestLog.SetSelectedQuest is banned in v2 (triggers WorldMap pin taint in 1.60.1)"
                    .to_string(),
            );
        }
        if matches!(self.layer, Layer::Features | Layer::Ui)
            && (ns == "C_SuperTrack" || full == "C_Map.SetUserWaypoint")
        {
            self.push_violation(format!(
                "Layer {:?} must route '{full}' through Api/SafeAPI NavPort (single write path)",
                self.layer
            ));
        }
    }

    fn check_canonical_symbol(&mut self, parts: &[String], raw_head: &str) {
        if raw_head == "_G" && self.layer == Layer::Domain {
            self.push_violation("Domain layer must not access _G".to_string());
        }
        if parts.is_empty() {
            return;
        }
        let first = parts[0].as_str();

        if self.layer == Layer::Domain
            && raw_head != "_G"
            && !self.is_local(raw_head)
            && !DOMAIN_ALLOWED_GLOBALS.contains(&first)
        {
            self.push_violation(format!(
                "Domain layer must be pure (allow-listed Lua 5.1 globals only): forbidden global '{first}'"
            ));
        }

        if forbidden_legacy_apis().contains(&first) {
            self.push_violation(format!("Forbidden legacy WoW API: '{first}'"));
        }
        if forbidden_combat_apis().contains(&first) {
            self.push_violation(format!("Forbidden combat automation API: '{first}'"));
        }
        if first == "CreateFrame" {
            match self.layer {
                Layer::Domain => {
                    self.push_violation("Domain layer must not call CreateFrame".to_string())
                }
                Layer::Features => self.push_violation(
                    "Features layer must use UI/Widgets instead of raw CreateFrame".to_string(),
                ),
                _ => {}
            }
        }
        if first == "EditModeManagerFrame" {
            self.push_violation(
                "Blizzard EditModeManagerFrame coupling is forbidden in v2 (use UI/HudLayout)"
                    .to_string(),
            );
        }
        if self.layer == Layer::Blizzard && parts.iter().any(|p| p == "SetScript") {
            self.push_violation(
                "Blizzard/ layer must NEVER reference or call SetScript (use HookScript only)"
                    .to_string(),
            );
        }
        // v6 7-layer isolation: Blizzard <-> Bridges mutual exclusion + Bridges cannot depend upward on UI/Features
        if self.layer == Layer::Blizzard
            && parts.len() >= 2
            && parts[0] == "ns"
            && parts[1] == "Bridges"
        {
            self.push_violation(
                "Blizzard/ layer must NOT reference ns.Bridges (Rank 3 mutual exclusion)"
                    .to_string(),
            );
        }
        if self.layer == Layer::Bridges
            && parts.len() >= 2
            && parts[0] == "ns"
            && matches!(parts[1].as_str(), "Blizzard" | "UI" | "Features")
        {
            self.push_violation(format!(
                "Bridges/ layer must NOT depend on ns.{} (allowed: Domain, Api, Secure)",
                parts[1]
            ));
        }
        if self.layer == Layer::Api
            && parts.len() >= 2
            && parts[0] == "ns"
            && matches!(
                parts[1].as_str(),
                "Secure" | "Blizzard" | "Bridges" | "UI" | "Features"
            )
        {
            self.push_violation(format!(
                "Api/ layer must NOT depend upward on ns.{}",
                parts[1]
            ));
        }
        if first.starts_with("C_") && parts.len() >= 2 {
            self.check_c_api(first, &parts[1]);
        }
    }

    fn check_call(&mut self, call: &FunctionCall) {
        let raw_head = Self::prefix_ident(call.prefix());
        let suffixes: Vec<&Suffix> = call.suffixes().collect();
        let mut keys = Vec::new();
        for suf in &suffixes {
            if let Some(k) = self.extract_suffix_key(suf) {
                keys.push(k);
            } else {
                break;
            }
        }
        let parts = self.canonical_path(&raw_head, &keys);
        self.check_canonical_symbol(&parts, &raw_head);

        // D1 invariant: also catch rawset(_G, "ForeverSuiteDB"|"ForeverSuiteCharDB", ...)
        // and direct rawset(ForeverSuiteDB|ForeverSuiteCharDB, ...) including aliased vars
        if parts.first().map(String::as_str) == Some("rawset") {
            for suf in &suffixes {
                if let Suffix::Call(Call::AnonymousCall(FunctionArgs::Parentheses {
                    arguments,
                    ..
                })) = suf
                {
                    let args: Vec<String> = arguments
                        .iter()
                        .map(|e| e.to_string().trim().to_string())
                        .collect();
                    let target_arg = args.first().map(String::as_str).unwrap_or("");
                    let resolved_target_full = self.resolve_alias_chain(target_arg);
                    // Also resolve bracket-key variable aliases like _G[svKey] -> _G.ForeverSuiteDB
                    let target_normalized = if let (Some(lb), Some(rb)) =
                        (resolved_target_full.find('['), resolved_target_full.find(']'))
                    {
                        if rb > lb {
                            let head_part = &resolved_target_full[..lb];
                            let inner_raw = resolved_target_full[lb + 1..rb].trim();
                            let inner_res = self.resolve_alias_chain(inner_raw);
                            let inner_clean = Self::strip_quotes(&inner_res).unwrap_or(inner_res);
                            format!("{head_part}.{inner_clean}{}", &resolved_target_full[rb + 1..])
                        } else {
                            resolved_target_full.clone()
                        }
                    } else {
                        resolved_target_full.clone()
                    };
                    let target_root = target_normalized
                        .trim_start_matches("_G.")
                        .split('.')
                        .next()
                        .unwrap_or("");
                    if matches!(target_root, "ForeverSuiteDB" | "ForeverSuiteCharDB") {
                        self.push_violation(format!(
                            "D1 invariant: rawset({target_root}, ...) into legacy v1 SavedVariables is forbidden"
                        ));
                    }
                    if resolved_target_full == "_G" {
                        if let Some(raw_k) = args.get(1) {
                            let resolved_k = self.resolve_alias_chain(raw_k);
                            let key_clean = Self::strip_quotes(&resolved_k).unwrap_or(resolved_k);
                            if matches!(key_clean.as_str(), "ForeverSuiteDB" | "ForeverSuiteCharDB") {
                                self.push_violation(format!(
                                    "D1 invariant: rawset(_G, '{key_clean}', ...) into legacy v1 SavedVariables is forbidden"
                                ));
                            }
                        }
                    }
                }
            }
        }

        // Unwrap pcall(fn, ...) / xpcall(fn, errh, ...) so CreateFrame / Secure SetPoint / layer rules cannot be bypassed
        if matches!(parts.first().map(String::as_str), Some("pcall" | "xpcall")) {
            let is_xpcall = parts.first().map(String::as_str) == Some("xpcall");
            for suf in &suffixes {
                if let Suffix::Call(Call::AnonymousCall(FunctionArgs::Parentheses {
                    arguments,
                    ..
                })) = suf
                {
                    let args: Vec<String> = arguments
                        .iter()
                        .map(|e| e.to_string().trim().to_string())
                        .collect();
                    let fn_raw = Self::strip_outer_parens(args.first().map(String::as_str).unwrap_or(""));
                    let arg_start = if is_xpcall { 2 } else { 1 };
                    let inner_args: &[String] = if args.len() > arg_start {
                        &args[arg_start..]
                    } else {
                        &[]
                    };
                    let fn_resolved_raw = self.resolve_alias_chain(fn_raw);
                    let fn_resolved = Self::strip_outer_parens(&fn_resolved_raw).to_string();
                    let fn_unbracketed = if let (Some(lb), Some(rb)) =
                        (fn_resolved.find('['), fn_resolved.find(']'))
                    {
                        if rb > lb {
                            let head_part = &fn_resolved[..lb];
                            let inner_raw = fn_resolved[lb + 1..rb].trim();
                            let inner_res = self.resolve_alias_chain(inner_raw);
                            let inner_clean = Self::strip_quotes(&inner_res).unwrap_or(inner_res);
                            format!("{head_part}.{inner_clean}{}", &fn_resolved[rb + 1..])
                        } else {
                            fn_resolved.clone()
                        }
                    } else {
                        fn_resolved.clone()
                    };
                    let fn_norm = fn_unbracketed.trim_start_matches("_G.");

                    if fn_norm == "CreateFrame" {
                        match self.layer {
                            Layer::Domain => self.push_violation(
                                "Domain layer must not call CreateFrame (via pcall/xpcall)"
                                    .to_string(),
                            ),
                            Layer::Features => self.push_violation(
                                "Features layer must use UI/Widgets instead of raw CreateFrame (via pcall/xpcall)"
                                    .to_string(),
                            ),
                            _ => {}
                        }
                        self.check_create_frame_args(inner_args);
                    }

                    if let Some((_recv_expr, method)) = fn_norm.rsplit_once('.') {
                        if self.layer == Layer::Blizzard && method == "SetScript" {
                            self.push_violation(
                                "Blizzard/ layer must NEVER call SetScript via pcall/xpcall (use HookScript only)"
                                    .to_string(),
                            );
                        }
                        if self.layer == Layer::Domain
                            && matches!(method, "SetScript" | "HookScript" | "RegisterEvent")
                        {
                            self.push_violation(format!(
                                "Domain/ layer must not call frame method '{method}' via pcall/xpcall"
                            ));
                        }
                        if self.layer == Layer::Secure && method == "SetPoint" && inner_args.len() >= 3
                        {
                            self.check_secure_setpoint_rel(&inner_args[0], &inner_args[2]);
                        }
                    }
                }
            }
        }

        let is_create_frame = parts.first().map(String::as_str) == Some("CreateFrame");
        if is_create_frame {
            for suf in &suffixes {
                if let Suffix::Call(Call::AnonymousCall(FunctionArgs::Parentheses {
                    arguments,
                    ..
                })) = suf
                {
                    let args: Vec<String> = arguments
                        .iter()
                        .map(|e| e.to_string().trim().to_string())
                        .collect();
                    self.check_create_frame_args(&args);
                }
            }
        }

        for suf in &suffixes {
            if let Suffix::Call(Call::MethodCall(mc)) = suf {
                let method = mc.name().token().to_string();
                if self.layer == Layer::Blizzard && method == "SetScript" {
                    self.push_violation(
                        "Blizzard/ layer must NEVER call :SetScript (use :HookScript only)"
                            .to_string(),
                    );
                }
                if self.layer == Layer::Domain
                    && matches!(method.as_str(), "SetScript" | "HookScript" | "RegisterEvent")
                {
                    self.push_violation(format!(
                        "Domain/ layer must not call frame method ':{method}'"
                    ));
                }
                if self.layer == Layer::Secure && method == "SetPoint" {
                    if let FunctionArgs::Parentheses { arguments, .. } = mc.args() {
                        let args: Vec<String> = arguments
                            .iter()
                            .map(|e| e.to_string().trim().to_string())
                            .collect();
                        if args.len() >= 2 {
                            let receiver = parts.join(".");
                            self.check_secure_setpoint_rel(&receiver, args[1].as_str());
                        }
                    }
                }
            }
        }
    }

    fn strip_outer_parens(mut s: &str) -> &str {
        loop {
            let trimmed = s.trim();
            if trimmed.starts_with('(') && trimmed.ends_with(')') {
                let mut depth = 0usize;
                let mut wraps_entire = true;
                for (i, ch) in trimmed.char_indices() {
                    match ch {
                        '(' => depth += 1,
                        ')' => {
                            depth = depth.saturating_sub(1);
                            if depth == 0 && i + ch.len_utf8() < trimmed.len() {
                                wraps_entire = false;
                                break;
                            }
                        }
                        _ => {}
                    }
                }
                if wraps_entire && depth == 0 {
                    s = &trimmed[1..trimmed.len() - 1];
                    continue;
                }
            }
            return trimmed;
        }
    }

    fn check_create_frame_args(&mut self, args: &[String]) {
        if let Some(tpl) = args.get(3) {
            let tpl_clean = Self::strip_outer_parens(tpl);
            let resolved_tpl = self.resolve_alias_chain(tpl_clean);
            if resolved_tpl.contains("SecureActionButtonTemplate")
                || resolved_tpl.contains("Secure")
            {
                if self.layer != Layer::Secure {
                    self.push_violation(format!(
                        "SecureActionButtonTemplate only allowed in Secure/ layer (found in {:?})",
                        self.layer
                    ));
                }
                let parent_ok = args
                    .get(2)
                    .map(|p| {
                        let p_clean = Self::strip_outer_parens(p);
                        p_clean == "UIParent" || p_clean == "_G.UIParent"
                    })
                    .unwrap_or(false);
                if !parent_ok {
                    self.push_violation(
                        "SecureActionButtonTemplate parent MUST be UIParent or _G.UIParent"
                            .to_string(),
                    );
                }
            }
        }
    }

    fn check_secure_setpoint_rel(&mut self, receiver: &str, rel_to: &str) {
        let recv_clean = Self::strip_outer_parens(receiver);
        let rel_clean = Self::strip_outer_parens(rel_to);
        let is_numeric = rel_clean.parse::<f64>().is_ok();
        let is_proven_child_of_rel = self
            .child_region_parents
            .get(recv_clean)
            .map(|parent| parent.as_str() == rel_clean)
            .unwrap_or(false);
        let rel_ok = is_numeric
            || matches!(rel_clean, "UIParent" | "_G.UIParent")
            || is_proven_child_of_rel;
        if !rel_ok {
            self.push_violation(format!(
                "Secure/ layer :SetPoint relativeTo MUST be UIParent or _G.UIParent (or proven child region->parent), never frame '{rel_clean}'"
            ));
        }
    }
}

impl Visitor for AstRuleChecker {
    fn visit_block(&mut self, _node: &Block) {
        self.scope_stack.push(HashSet::new());
    }

    fn visit_block_end(&mut self, _node: &Block) {
        if self.scope_stack.len() > 1 {
            self.scope_stack.pop();
        }
    }

    fn visit_function_body(&mut self, body: &FunctionBody) {
        self.scope_stack.push(HashSet::new());
        self.define_local("self".to_string());
        for p in body.parameters() {
            let p_str = p.to_string().trim().to_string();
            if p_str != "..." {
                self.define_local(p_str);
            }
        }
    }

    fn visit_function_body_end(&mut self, _body: &FunctionBody) {
        if self.scope_stack.len() > 1 {
            self.scope_stack.pop();
        }
    }

    fn visit_local_function(&mut self, node: &full_moon::ast::LocalFunction) {
        self.define_local(node.name().token().to_string());
    }

    fn visit_generic_for(&mut self, node: &full_moon::ast::GenericFor) {
        self.scope_stack.push(HashSet::new());
        for n in node.names() {
            self.define_local(n.token().to_string());
        }
    }

    fn visit_generic_for_end(&mut self, _node: &full_moon::ast::GenericFor) {
        if self.scope_stack.len() > 1 {
            self.scope_stack.pop();
        }
    }

    fn visit_numeric_for(&mut self, node: &full_moon::ast::NumericFor) {
        self.scope_stack.push(HashSet::new());
        self.define_local(node.index_variable().token().to_string());
    }

    fn visit_numeric_for_end(&mut self, _node: &full_moon::ast::NumericFor) {
        if self.scope_stack.len() > 1 {
            self.scope_stack.pop();
        }
    }

    fn visit_local_assignment(&mut self, node: &LocalAssignment) {
        // Evaluate ALL RHS expressions in the PRE-declaration lexical scope BEFORE registering LHS names!
        // Catches `local UnitName = UnitName("player")`, `local GetTime = GetTime or f`, `local x = (UnitName)`, etc.
        let mut rhs_checker = AstRuleChecker {
            file_label: self.file_label.clone(),
            layer: self.layer,
            scope_stack: self.scope_stack.clone(),
            aliases: self.aliases.clone(),
            child_region_parents: self.child_region_parents.clone(),
            violations: Vec::new(),
        };
        for rhs_expr in node.expressions() {
            rhs_expr.visit(&mut rhs_checker);
        }
        self.violations.extend(rhs_checker.violations);

        let names: Vec<String> = node.names().iter().map(|n| n.token().to_string()).collect();
        let exprs: Vec<String> = node
            .expressions()
            .iter()
            .map(|e| e.to_string().trim().to_string())
            .collect();
        for (i, name) in names.iter().enumerate() {
            self.define_local(name.clone());
            if let Some(rhs) = exprs.get(i) {
                if let Some((parent_expr, rest)) = rhs.split_once(':') {
                    let parent_clean = parent_expr.trim();
                    let rest_clean = rest.trim_start();
                    if rest_clean.starts_with("CreateTexture(")
                        || rest_clean.starts_with("CreateFontString(")
                    {
                        self.child_region_parents
                            .insert(name.clone(), parent_clean.to_string());
                    }
                }
                let clean = rhs.trim_start_matches("_G.").to_string();
                if clean
                    .chars()
                    .next()
                    .map(|c| c.is_ascii_alphabetic() || c == '_')
                    .unwrap_or(false)
                    && clean.chars().all(|c| c.is_alphanumeric() || c == '_' || c == '.')
                    || Self::strip_quotes(rhs).is_some()
                {
                    self.aliases.insert(name.clone(), rhs.clone());
                }
            }
        }
    }

    fn visit_assignment(&mut self, node: &Assignment) {
        for var in node.variables() {
            match var {
                Var::Name(tok) => {
                    let name = tok.token().to_string();
                    if matches!(name.as_str(), "ForeverSuiteDB" | "ForeverSuiteCharDB")
                        && !self.is_local(&name)
                    {
                        self.push_violation(format!(
                            "D1 invariant: writing legacy v1 SavedVariables global '{}' is forbidden (active SV is ForeverSuiteV2DB)",
                            name
                        ));
                    }
                }
                Var::Expression(ve) => {
                    let raw_head = Self::prefix_ident(ve.prefix());
                    let mut keys = Vec::new();
                    for suf in ve.suffixes() {
                        if let Some(k) = self.extract_suffix_key(suf) {
                            keys.push(k);
                        }
                    }
                    let parts = self.canonical_path(&raw_head, &keys);
                    if let Some(first) = parts.first() {
                        if matches!(first.as_str(), "ForeverSuiteDB" | "ForeverSuiteCharDB") {
                            self.push_violation(format!(
                                "D1 invariant: mutating legacy v1 SavedVariables '{}' is forbidden: '{}'",
                                first,
                                var.to_string().trim()
                            ));
                        }
                        if matches!(first.as_str(), "ObjectiveTrackerFrame" | "WorldMapFrame")
                            && parts.len() >= 2
                        {
                            self.push_violation(format!(
                                "Direct field write onto Blizzard frame '{}' is forbidden: '{}'",
                                first,
                                var.to_string().trim()
                            ));
                        }
                    }
                }
                _ => {}
            }
        }
    }

    fn visit_function_call(&mut self, call: &FunctionCall) {
        self.check_call(call);
    }

    fn visit_expression(&mut self, expr: &Expression) {
        if let Expression::Var(var) = expr {
            match var {
                Var::Name(tok) => {
                    let name = tok.token().to_string();
                    let parts = self.canonical_path(&name, &[]);
                    self.check_canonical_symbol(&parts, &name);
                }
                Var::Expression(ve) => {
                    let raw_head = Self::prefix_ident(ve.prefix());
                    let mut keys = Vec::new();
                    for suf in ve.suffixes() {
                        if let Some(k) = self.extract_suffix_key(suf) {
                            keys.push(k);
                        }
                    }
                    let parts = self.canonical_path(&raw_head, &keys);
                    self.check_canonical_symbol(&parts, &raw_head);
                }
                _ => {}
            }
        }
    }

    fn visit_prefix(&mut self, prefix: &Prefix) {
        if let Prefix::Name(tok) = prefix {
            let name = tok.token().to_string();
            let parts = self.canonical_path(&name, &[]);
            self.check_canonical_symbol(&parts, &name);
        }
    }
}

pub fn check_secret_dataflow(rel_path: &Path, source: &str) -> Vec<String> {
    let label = rel_path.to_string_lossy().to_string();
    let mut violations = Vec::new();
    let mut secret_vars: HashSet<String> = HashSet::new();
    let mut next_line_secret = false;

    let secret_sources = [
        "GetAuraDuration",
        "GetSpellCooldownDuration",
        "GetAuraApplicationDisplayCount",
    ];
    let forbidden_sinks = ["tostring(", "string.format(", "tonumber("];

    for (idx, raw) in source.lines().enumerate() {
        let line_no = idx + 1;
        let trimmed = raw.trim();
        if trimmed.contains("---@secret") {
            next_line_secret = true;
            continue;
        }
        if trimmed.starts_with("--") || trimmed.is_empty() {
            continue;
        }

        // Reset secret taint scope on new top-level function definitions so vars do not bleed across functions
        if (raw.starts_with("function ") || raw.starts_with("local function ")) && !secret_vars.is_empty() {
            secret_vars.clear();
        }

        // Capture secret-tainted locals or bare assignments from ---@secret or secret-returning 1.60.1 APIs
        // Supports BOTH direct calls `C_X.GetAuraDuration(...)` AND `pcall(C_X.GetAuraDuration, ...)`!
        let assign_slice = trimmed.strip_prefix("local ").unwrap_or(trimmed);
        let is_control_stmt = trimmed.starts_with("if ")
            || trimmed.starts_with("elseif ")
            || trimmed.starts_with("while ")
            || trimmed.starts_with("return ");
        if !is_control_stmt {
            if let Some((lhs, rhs)) = assign_slice.split_once('=') {
                if !rhs.starts_with('=') && !lhs.ends_with('~') && !lhs.ends_with('<') && !lhs.ends_with('>') {
                    let is_source = next_line_secret
                        || secret_sources.iter().any(|src| contains_whole_ident(rhs, src))
                        || secret_vars.iter().any(|sv| rhs.trim() == sv);
                    if is_source {
                        let is_pcall = contains_whole_ident(rhs, "pcall");
                        for (arg_idx, name) in lhs.split(',').enumerate() {
                            let ident = name.trim();
                            // In `local ok, val = pcall(SecretFn, ...)`, only the 1st boolean status var is non-secret.
                            let skip_status = is_pcall && arg_idx == 0;
                            if !skip_status
                                && !ident.is_empty()
                                && ident != "_"
                                && ident.bytes().all(is_ident_char)
                            {
                                secret_vars.insert(ident.to_string());
                            }
                        }
                        next_line_secret = false;
                        continue;
                    }
                }
            }
        }
        next_line_secret = false;

        if secret_vars.is_empty() {
            continue;
        }

        // Sanitizer: ONLY positive `if ...IsSecret(v)... then return` (NEVER `not ...IsSecret(v)`!) clears v
        if trimmed.contains("IsSecret(") && trimmed.contains("return") {
            let mut to_remove = Vec::new();
            for v in &secret_vars {
                let pat = format!("IsSecret({v})");
                if let Some(pos) = trimmed.find(&pat) {
                    // Walk backwards over qualified call chain (e.g. `ns.Api.SafeAPI.` or `_G.`) and optional `(`
                    let bytes = trimmed.as_bytes();
                    let mut p = pos;
                    while p > 0 {
                        let b = bytes[p - 1];
                        if is_ident_char(b) || b == b'.' || b == b':' {
                            p -= 1;
                        } else {
                            break;
                        }
                    }
                    let mut prefix = trimmed[..p].trim_end();
                    while let Some(stripped) = prefix.strip_suffix('(') {
                        prefix = stripped.trim_end();
                    }
                    let negated = prefix.ends_with("not")
                        && prefix
                            .strip_suffix("not")
                            .map(|rest| {
                                rest.is_empty()
                                    || !rest.as_bytes().last().copied().map(is_ident_char).unwrap_or(false)
                            })
                            .unwrap_or(false);
                    if !negated {
                        to_remove.push(v.clone());
                    }
                }
            }
            for v in to_remove {
                secret_vars.remove(&v);
            }
            continue;
        }

        let allowed_nil_check = trimmed.contains("~= nil") || trimmed.contains("== nil");

        for v in &secret_vars {
            if !contains_whole_ident(trimmed, v) {
                continue;
            }
            // Detect forbidden sinks on opaque @secret values EVEN inside SetText/CreateDurationTextBinding calls!
            let bad_concat = trimmed.contains(&format!("{v}.."))
                || trimmed.contains(&format!("{v} .."))
                || trimmed.contains(&format!(".. {v}"))
                || trimmed.contains(&format!("..{v}"));
            let bad_len = trimmed.contains(&format!("#{v}"));
            let bad_rel = [
                " > ", " < ", " >= ", " <= ", " == ", " ~= ", ">0", "<0",
                &format!("{v}>="), &format!("{v}<="), &format!("{v}>"), &format!("{v}<"),
                &format!("{v}=="), &format!("{v}~="), &format!(">={v}"), &format!("<={v}"),
                &format!(">{v}"), &format!("<{v}"),
            ]
                .iter()
                .any(|op| trimmed.contains(op))
                && !allowed_nil_check;
            let bad_arith = [
                " + ", " - ", " * ", " / ", "+1", "-1",
                &format!("{v}+"), &format!("{v}-"), &format!("{v}*"), &format!("{v}/"),
                &format!("+{v}"), &format!("-{v}"), &format!("*{v}"), &format!("/{v}"),
            ]
                .iter()
                .any(|op| trimmed.contains(op));
            let bad_fn = forbidden_sinks
                .iter()
                .any(|f| trimmed.contains(f) && contains_whole_ident(trimmed, v));
            let bad_if = trimmed.starts_with(&format!("if {v} then"))
                || trimmed.starts_with(&format!("elseif {v} then"))
                || trimmed.starts_with(&format!("if not {v} then"))
                || trimmed.starts_with(&format!("elseif not {v} then"));

            if bad_concat || bad_len || bad_rel || bad_arith || bad_fn || bad_if {
                violations.push(format!(
                    "[{label}:{line_no}] I1 @secret violation: illegal operation on opaque secret '{v}' -> '{trimmed}'"
                ));
            }
        }
    }
    violations
}

pub fn check_korean_font_glyph_safety(rel_path: &Path, ast: &full_moon::ast::Ast) -> Vec<String> {
    let label = rel_path.to_string_lossy().to_string();
    let mut violations = Vec::new();
    const UNSAFE_GLYPHS: &[char] = &[
        '\u{2013}', '\u{2014}', '\u{2022}', '\u{2212}', '\u{23F8}', '\u{25B8}', '\u{25BE}',
        '\u{25E6}', '\u{2620}', '\u{2699}', '\u{26A0}', '\u{2713}', '\u{2715}', '\u{2726}',
    ];
    for tok in ast.tokens() {
        if let full_moon::tokenizer::TokenType::StringLiteral { literal, .. } = tok.token_type() {
            let line_no = tok.start_position().map(|p| p.line()).unwrap_or(0);
            let s = literal.as_str();
            if s.to_ascii_uppercase().contains("ARIALN.TTF") {
                violations.push(format!(
                    "[{label}:{line_no}] Korean font safety violation: ARIALN.TTF has 0 Hangul glyphs (use Fonts\\2002.TTF or a Korean TTF)"
                ));
            }
            for ch in s.chars() {
                if UNSAFE_GLYPHS.contains(&ch) {
                    violations.push(format!(
                        "[{label}:{line_no}] Korean glyph safety violation: U+{:04X} ('{ch}') is missing in WoW 2002.TTF / bundled Korean fonts",
                        ch as u32
                    ));
                    break;
                }
            }
        }
    }
    violations
}

pub fn check_lua_source(rel_path: &Path, source: &str) -> Vec<String> {
    let label = rel_path.to_string_lossy().to_string();
    let ast = match full_moon::parse(source) {
        Ok(ast) => ast,
        Err(errs) => {
            return errs
                .into_iter()
                .map(|e| format!("[{label}] Lua 5.1 syntax error: {e}"))
                .collect();
        }
    };

    let mut checker = AstRuleChecker::new(label, Layer::from_rel_path(rel_path));
    checker.visit_ast(&ast);
    checker.violations.extend(check_secret_dataflow(rel_path, source));
    checker.violations.extend(check_korean_font_glyph_safety(rel_path, &ast));
    checker.violations.sort();
    checker.violations.dedup();
    checker.violations
}

pub fn run_check(addon_dir: &Path) -> Result<CheckReport> {
    let toc = parse_toc(addon_dir)?;
    let mut violations = Vec::new();

    if !toc.interfaces.iter().any(|i| i == "16001") {
        violations.push(format!(
            "[TOC] {} missing Interface 16001 (found: {:?})",
            toc.addon_name, toc.interfaces
        ));
    }
    if toc.addon_name == "ForeverSuite_Data" && !toc.load_on_demand {
        violations.push(
            "[TOC] ForeverSuite_Data MUST declare '## LoadOnDemand: 1' (zero login RAM invariant)"
                .to_string(),
        );
    }

    let mut toc_lua_set: HashSet<PathBuf> = HashSet::new();
    for rel in &toc.files {
        let full = addon_dir.join(rel);
        if !full.is_file() {
            violations.push(format!("[TOC] Missing file listed in TOC: {}", rel.display()));
            continue;
        }
        if rel.extension().and_then(|s| s.to_str()) == Some("lua") {
            toc_lua_set.insert(rel.clone());
        }
    }

    let mut disk_lua_set: HashSet<PathBuf> = HashSet::new();
    for entry in WalkDir::new(addon_dir) {
        let entry = entry.with_context(|| format!("Walk error in {}", addon_dir.display()))?;
        if entry.path_is_symlink() {
            violations.push(format!("[FS] Symlink rejected: {}", entry.path().display()));
            continue;
        }
        if !entry.file_type().is_file() {
            continue;
        }
        if entry.path().extension().and_then(|s| s.to_str()) != Some("lua") {
            continue;
        }
        let rel = entry
            .path()
            .strip_prefix(addon_dir)
            .context("Failed to strip addon prefix")?
            .to_path_buf();
        disk_lua_set.insert(rel);
    }

    for orphan in disk_lua_set.difference(&toc_lua_set) {
        violations.push(format!(
            "[TOC] Orphan .lua file not registered in {}.toc: {}",
            toc.addon_name,
            orphan.display()
        ));
    }

    let mut files_checked = 0usize;
    let mut prod_sources = String::new();
    for rel in &toc.files {
        if rel.extension().and_then(|s| s.to_str()) != Some("lua") {
            continue;
        }
        let full = addon_dir.join(rel);
        if !full.is_file() {
            continue;
        }
        let src = fs::read_to_string(&full)
            .with_context(|| format!("Failed to read {}", full.display()))?;
        files_checked += 1;
        prod_sources.push_str(&src);
        prod_sources.push('\n');
        violations.extend(check_lua_source(rel, &src));
    }

    // A0 Anti-Fake Static Wiring Gate: verify zero dead packs, zero unwired feature methods, and zero synthetic placeholder data
    if toc.addon_name == "ForeverSuite" {
        if let Some(v2_root) = addon_dir.parent() {
            let global_fonts = v2_root.join("ForeverSuite_Fonts_Global/GlobalFonts.lua");
            if let Ok(gf_src) = fs::read_to_string(&global_fonts) {
                prod_sources.push_str(&gf_src);
                prod_sources.push('\n');
            }
            violations.extend(check_unwired_feature_methods(addon_dir, &prod_sources));
            violations.extend(check_undefined_game_adapter_calls(addon_dir));
            if v2_root.join("ForeverSuite_Data/gj_lod_manifest.json").is_file() {
                violations.extend(check_dead_packs(v2_root, &prod_sources));
                violations.extend(check_fabricated_pack_data(v2_root));
            }
        }
    }

    if !violations.is_empty() {
        violations.sort();
        violations.dedup();
        let mut msg = format!(
            "fsx check FAILED with {} violation(s) in {}:\n",
            violations.len(),
            addon_dir.display()
        );
        for v in &violations {
            msg.push_str("  - ");
            msg.push_str(v);
            msg.push('\n');
        }
        bail!(msg);
    }

    Ok(CheckReport { files_checked })
}

fn is_ident_char(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'_'
}

fn count_member_refs(haystack: &str, method: &str) -> usize {
    let bytes = haystack.as_bytes();
    let mbytes = method.as_bytes();
    if mbytes.is_empty() || bytes.len() <= mbytes.len() {
        return 0;
    }
    let mut count = 0usize;
    let mut i = 1usize;
    while i + mbytes.len() <= bytes.len() {
        if (bytes[i - 1] == b':' || bytes[i - 1] == b'.')
            && &bytes[i..i + mbytes.len()] == mbytes
        {
            let after_ok = i + mbytes.len() == bytes.len()
                || !is_ident_char(bytes[i + mbytes.len()]);
            if after_ok {
                count += 1;
                i += mbytes.len();
                continue;
            }
        }
        i += 1;
    }
    count
}

fn contains_whole_ident(haystack: &str, ident: &str) -> bool {
    let bytes = haystack.as_bytes();
    let ibytes = ident.as_bytes();
    if ibytes.is_empty() || bytes.len() < ibytes.len() {
        return false;
    }
    for i in 0..=bytes.len() - ibytes.len() {
        if &bytes[i..i + ibytes.len()] == ibytes {
            let before_ok = i == 0 || !is_ident_char(bytes[i - 1]);
            let after_ok =
                i + ibytes.len() == bytes.len() || !is_ident_char(bytes[i + ibytes.len()]);
            if before_ok && after_ok {
                return true;
            }
        }
    }
    false
}

pub fn check_undefined_game_adapter_calls(addon_dir: &Path) -> Vec<String> {
    let mut defined: HashSet<String> = HashSet::new();
    let mut api_files: Vec<PathBuf> = Vec::new();
    let ga_main = addon_dir.join("Api/GameAdapters.lua");
    if ga_main.is_file() {
        api_files.push(ga_main);
    }
    let adapters_dir = addon_dir.join("Api/Adapters");
    if let Ok(rd) = fs::read_dir(&adapters_dir) {
        for ent in rd.flatten() {
            let p = ent.path();
            if p.extension().and_then(|s| s.to_str()) == Some("lua") {
                api_files.push(p);
            }
        }
    }
    for p in &api_files {
        if let Ok(src) = fs::read_to_string(p) {
            for line in src.lines() {
                let t = line.trim();
                for prefix in ["function GameAdapters.", "function ns.Api.GameAdapters."] {
                    if let Some(rest) = t.strip_prefix(prefix) {
                        let name: String = rest.bytes().take_while(|b| is_ident_char(*b)).map(|b| b as char).collect();
                        if !name.is_empty() {
                            defined.insert(name);
                        }
                    }
                }
                for prefix in ["GameAdapters.", "ns.Api.GameAdapters."] {
                    if let Some(rest) = t.strip_prefix(prefix) {
                        if let Some((lhs, _)) = rest.split_once('=') {
                            let name = lhs.trim();
                            if !name.is_empty() && name.bytes().all(is_ident_char) {
                                defined.insert(name.to_string());
                            }
                        }
                    }
                }
            }
        }
    }
    if defined.is_empty() {
        return Vec::new();
    }

    let mut violations = Vec::new();
    let scan_dirs = ["Features", "UI", "Secure", "Bridges", "Blizzard"];
    for dir_name in scan_dirs {
        let dir = addon_dir.join(dir_name);
        let mut stack = vec![dir];
        while let Some(cur) = stack.pop() {
            let Ok(rd) = fs::read_dir(&cur) else { continue };
            for ent in rd.flatten() {
                let p = ent.path();
                if p.is_dir() {
                    stack.push(p);
                } else if p.extension().and_then(|s| s.to_str()) == Some("lua") {
                    let Ok(src) = fs::read_to_string(&p) else { continue };
                    let rel = p.strip_prefix(addon_dir).unwrap_or(&p).to_string_lossy().to_string();
                    for (idx, line) in src.lines().enumerate() {
                        let trimmed = line.trim();
                        if trimmed.starts_with("--") {
                            continue;
                        }
                        let mut search = trimmed;
                        while let Some(pos) = search.find("ns.Api.GameAdapters.") {
                            let after = &search[pos + "ns.Api.GameAdapters.".len()..];
                            let name: String = after.bytes().take_while(|b| is_ident_char(*b)).map(|b| b as char).collect();
                            let rest_after = &after[name.len()..];
                            if !name.is_empty() && rest_after.starts_with('(') && !defined.contains(&name) {
                                violations.push(format!(
                                    "[{rel}:{}] A0 Undefined GameAdapters call: ns.Api.GameAdapters.{name}() is not defined in Api/GameAdapters",
                                    idx + 1
                                ));
                            }
                            search = after;
                        }
                    }
                }
            }
        }
    }
    violations
}

pub fn check_unwired_feature_methods(addon_dir: &Path, prod_sources: &str) -> Vec<String> {
    let mut violations = Vec::new();
    let features_dir = addon_dir.join("Features");
    if !features_dir.is_dir() {
        return violations;
    }
    let lifecycle_allow: HashSet<&str> = HashSet::from([
        "Init", "Build", "OnShow", "OnSearch", "Refresh", "Show", "Hide", "Toggle", "Render",
    ]);
    for entry_res in WalkDir::new(&features_dir) {
        let entry = match entry_res {
            Ok(e) => e,
            Err(err) => {
                violations.push(format!(
                    "[A0-WIRING] Features/ directory traversal error: {err}"
                ));
                continue;
            }
        };
        let path = entry.path();
        if !path.is_file() || path.extension().and_then(|s| s.to_str()) != Some("lua") {
            continue;
        }
        let src = match fs::read_to_string(path) {
            Ok(s) => s,
            Err(err) => {
                violations.push(format!(
                    "[A0-WIRING] Failed to read {}: {err}",
                    path.display()
                ));
                continue;
            }
        };
        let rel_fname = path
            .strip_prefix(&features_dir)
            .ok()
            .map(|p| p.to_string_lossy().replace('\\', "/"))
            .unwrap_or_else(|| {
                path.file_name()
                    .and_then(|s| s.to_str())
                    .unwrap_or("Features.lua")
                    .to_string()
            });
        for line in src.lines() {
            let trimmed = line.trim_start();
            let Some(rest) = trimmed.strip_prefix("function ") else {
                continue;
            };
            let Some((sig, _)) = rest.split_once('(') else {
                continue;
            };
            let sig = sig.trim();
            let method = sig
                .rsplit_once(':')
                .or_else(|| sig.rsplit_once('.'))
                .map(|(_, m)| m.trim());
            let Some(m) = method else {
                continue;
            };
            if m.is_empty()
                || lifecycle_allow.contains(m)
                || m.starts_with("Ensure")
                || !m.bytes().all(is_ident_char)
            {
                continue;
            }
            if count_member_refs(prod_sources, m) <= 1 {
                violations.push(format!(
                    "[A0-WIRING] Features/{rel_fname}: method '{sig}' has 0 production callers (dead/test-only method)"
                ));
            }
        }
    }
    violations
}

pub fn check_dead_packs(v2_root: &Path, prod_sources: &str) -> Vec<String> {
    let mut violations = Vec::new();
    let manifest_path = v2_root.join("ForeverSuite_Data/gj_lod_manifest.json");
    let Ok(raw) = fs::read_to_string(&manifest_path) else {
        return violations;
    };
    let Ok(val) = serde_json::from_str::<serde_json::Value>(&raw) else {
        violations.push("[A0-PACK] Failed to parse ForeverSuite_Data/gj_lod_manifest.json".into());
        return violations;
    };
    let Some(packs) = val.get("packs").and_then(|p| p.as_array()) else {
        return violations;
    };
    for p in packs {
        let pack_id = p.get("pack_id").and_then(|v| v.as_str()).unwrap_or("");
        let addon_name = p.get("addon_name").and_then(|v| v.as_str()).unwrap_or("");
        if pack_id.is_empty() {
            continue;
        }
        if addon_name == "ForeverSuite_Media_Assets" {
            if !contains_whole_ident(prod_sources, "ForeverSuiteMediaAssets") {
                violations.push(
                    "[A0-PACK] ForeverSuite_Media_Assets manifest global 'ForeverSuiteMediaAssets' has 0 production references"
                        .into(),
                );
            }
        } else if !contains_whole_ident(prod_sources, pack_id) {
            violations.push(format!(
                "[A0-PACK] Compiled LoD pack '{pack_id}' ({addon_name}) has 0 production Lua references"
            ));
        }
    }
    violations
}

pub fn check_fabricated_pack_data(v2_root: &Path) -> Vec<String> {
    let mut violations = Vec::new();
    let Ok(dirs) = fs::read_dir(v2_root) else {
        return violations;
    };
    for dir_entry in dirs.flatten() {
        let dpath = dir_entry.path();
        let dname = dpath.file_name().and_then(|s| s.to_str()).unwrap_or("");
        if !dpath.is_dir() || !dname.starts_with("ForeverSuite_Data_") {
            continue;
        }
        let Ok(files) = fs::read_dir(&dpath) else {
            continue;
        };
        for fentry in files.flatten() {
            let fpath = fentry.path();
            let fname = fpath.file_name().and_then(|s| s.to_str()).unwrap_or("");
            if !fname.starts_with("Pack_") || !fname.ends_with(".lua") {
                continue;
            }
            let Ok(src) = fs::read_to_string(&fpath) else {
                continue;
            };
            if src.contains("title=\"호위 퀘스트 #") {
                violations.push(format!(
                    "[A0-DATA] {dname}/{fname}: synthetic placeholder title '호위 퀘스트 #...' detected"
                ));
            }
            if fname.starts_with("Pack_quest_tips_") {
                let mut note_counts: HashMap<String, usize> = HashMap::new();
                let mut total_notes = 0usize;
                for line in src.lines() {
                    if let Some(pos) = line.find("note=\"") {
                        let rest = &line[pos + 6..];
                        if let Some(end) = rest.find('"') {
                            let note = &rest[..end];
                            if !note.is_empty() {
                                total_notes += 1;
                                *note_counts.entry(note.to_string()).or_insert(0) += 1;
                            }
                        }
                    }
                }
                if total_notes >= 10 {
                    if let Some((top_note, max_cnt)) =
                        note_counts.iter().max_by_key(|(_, c)| **c)
                    {
                        if max_cnt * 2 > total_notes {
                            violations.push(format!(
                                "[A0-DATA] {dname}/{fname}: mass-duplicated generic note ({max_cnt}/{total_notes} identical): '{}'",
                                top_note.chars().take(40).collect::<String>()
                            ));
                        }
                    }
                }
            }
        }
    }
    violations
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn domain_layer_enforces_strict_lexical_global_allowlist() {
        // Upvalues, calls, fallback OR, parenthesized RHS, and parameter-name escape across functions
        let src = r#"
local UnitName = UnitName("player")
local GetTime = GetTime or function() return 0 end
local InCombatLockdown = (InCombatLockdown)
local function helper(GetRealmName) return GetRealmName end
local leaked = GetRealmName()
local okFloat = 0.5
"#;
        let errs = check_lua_source(Path::new("Domain/BadModel.lua"), src);
        assert!(errs.iter().any(|e| e.contains("UnitName")), "missed UnitName: {errs:?}");
        assert!(errs.iter().any(|e| e.contains("GetTime")), "missed GetTime: {errs:?}");
        assert!(
            errs.iter().any(|e| e.contains("InCombatLockdown")),
            "missed InCombatLockdown: {errs:?}"
        );
        assert!(
            errs.iter().any(|e| e.contains("GetRealmName")),
            "parameter scope leaked across function: {errs:?}"
        );
        assert!(
            !errs.iter().any(|e| e.contains("'0'")),
            "float 0.5 should not trigger false positive: {errs:?}"
        );
    }

    #[test]
    fn blocks_dot_g_bracket_and_alias_bypasses() {
        let src = r#"
_G.CastSpellByName("Fireball")
_G["TargetUnit"]("target")
_G.C_QuestLog.SetSelectedQuest(101)
local Q = C_QuestLog
Q.SetSelectedQuest(101)
"#;
        let errs = check_lua_source(Path::new("Api/Bypass.lua"), src);
        assert!(errs.iter().any(|e| e.contains("CastSpellByName")));
        assert!(errs.iter().any(|e| e.contains("TargetUnit")));
        assert!(errs.iter().any(|e| e.contains("SetSelectedQuest")));
    }

    #[test]
    fn blizzard_layer_forbids_pcall_setscript_and_all_frame_field_writes() {
        let bad = check_lua_source(
            Path::new("Blizzard/Obj.lua"),
            "pcall(ObjectiveTrackerFrame.SetScript, ObjectiveTrackerFrame, 'OnShow', function() end)\n\
_G.ObjectiveTrackerFrame.flag = true\n\
_G['WorldMapFrame'].x = 1\n\
local f = _G.ObjectiveTrackerFrame\n\
f['myFlag'] = true\n",
        );
        assert!(bad.iter().any(|e| e.contains("SetScript")));
        assert!(bad.iter().any(|e| e.contains("ObjectiveTrackerFrame")));
        assert!(bad.iter().any(|e| e.contains("WorldMapFrame")));

        let good = check_lua_source(
            Path::new("Blizzard/Obj.lua"),
            "ObjectiveTrackerFrame:HookScript('OnShow', function() end)\n",
        );
        assert!(good.is_empty(), "unexpected errors: {good:?}");
    }

    #[test]
    fn secure_button_requires_uiparent_and_catches_aliased_template() {
        let bad = check_lua_source(
            Path::new("Secure/Dock.lua"),
            "local tpl = 'SecureActionButtonTemplate'\nlocal b = CreateFrame('Button', 'B1', myPanel, tpl)\n",
        );
        assert!(bad.iter().any(|e| e.contains("UIParent")));
    }

    #[test]
    fn a0_gate_catches_unwired_methods_dead_packs_and_placeholder_data() {
        let dir = tempfile::tempdir().unwrap();
        let v2 = dir.path();
        let addon = v2.join("ForeverSuite");
        fs::create_dir_all(addon.join("Features")).unwrap();
        fs::create_dir_all(v2.join("ForeverSuite_Data")).unwrap();
        fs::create_dir_all(v2.join("ForeverSuite_Data_QuestExtra")).unwrap();

        let feat_src = "function Mod:WiredFn() return 1 end\nfunction Mod:DeadFn() return 2 end\nfunction Mod:Init() self:WiredFn() end\n";
        fs::write(addon.join("Features/Mod.lua"), feat_src).unwrap();
        let unwired = check_unwired_feature_methods(&addon, feat_src);
        assert!(unwired.iter().any(|e| e.contains("DeadFn")), "missed DeadFn: {unwired:?}");
        assert!(!unwired.iter().any(|e| e.contains("WiredFn")), "false positive WiredFn: {unwired:?}");

        fs::write(
            v2.join("ForeverSuite_Data/gj_lod_manifest.json"),
            r#"{"packs":[{"addon_name":"ForeverSuite_Data_QuestExtra","pack_id":"quest_collection"}]}"#,
        )
        .unwrap();
        let dead = check_dead_packs(v2, "local x = 1");
        assert!(dead.iter().any(|e| e.contains("quest_collection")), "missed dead pack: {dead:?}");

        fs::write(
            v2.join("ForeverSuite_Data_QuestExtra/Pack_quest_tips_01.lua"),
            "{title=\"호위 퀘스트 #155\",note=\"same\"}\n",
        )
        .unwrap();
        let fake = check_fabricated_pack_data(v2);
        assert!(fake.iter().any(|e| e.contains("placeholder")), "missed placeholder: {fake:?}");

        // DDT boundary: exactly 50% (5/10) identical passes, 60% (6/10) fails, 9 entries below threshold passes
        let mut exact_half = String::new();
        for i in 0..5 { exact_half.push_str(&format!("{{title=\"T{i}\",note=\"dup\"}}\n")); }
        for i in 5..10 { exact_half.push_str(&format!("{{title=\"T{i}\",note=\"uniq{i}\"}}\n")); }
        fs::write(v2.join("ForeverSuite_Data_QuestExtra/Pack_quest_tips_01.lua"), &exact_half).unwrap();
        assert!(check_fabricated_pack_data(v2).is_empty(), "50% boundary should pass");

        exact_half.push_str("{title=\"T10\",note=\"dup\"}\n");
        fs::write(v2.join("ForeverSuite_Data_QuestExtra/Pack_quest_tips_01.lua"), &exact_half).unwrap();
        let over_half = check_fabricated_pack_data(v2);
        assert!(over_half.iter().any(|e| e.contains("mass-duplicated")), "54.5% (6/11) must fail: {over_half:?}");
    }

    #[test]
    fn v6_enforces_bridges_mutual_exclusion_and_legacy_sv_readonly() {
        let b_to_bliz = check_lua_source(
            Path::new("Bridges/Bad.lua"),
            "local _, ns = ...\nlocal B = ns.Blizzard\nlocal x = B.TooltipAdapter\nlocal y = ns.Features.HomePage\n",
        );
        assert!(b_to_bliz.iter().any(|e| e.contains("ns.Blizzard")), "missed chained Bridges->Blizzard: {b_to_bliz:?}");
        assert!(b_to_bliz.iter().any(|e| e.contains("ns.Features")), "missed Bridges->Features: {b_to_bliz:?}");

        let bliz_to_b = check_lua_source(
            Path::new("Blizzard/Bad.lua"),
            "local _, ns = ...\nlocal x = ns.Bridges.BridgeHost\n",
        );
        assert!(bliz_to_b.iter().any(|e| e.contains("ns.Bridges")), "missed Blizzard->Bridges: {bliz_to_b:?}");

        let sv_write = check_lua_source(
            Path::new("Api/BadSV.lua"),
            "local G = _G\nlocal svKey = 'ForeverSuiteDB'\n_G[svKey] = {}\nrawset(G, svKey, {})\nrawset(ForeverSuiteDB.profile, 'x', 1)\nrawset(_G['ForeverSuiteDB'], 'y', 2)\nForeverSuiteDB.foo = 1\n_G.ForeverSuiteCharDB.bar = 2\n",
        );
        assert!(sv_write.iter().any(|e| e.contains("ForeverSuiteDB")), "missed ForeverSuiteDB write: {sv_write:?}");
        assert!(sv_write.iter().any(|e| e.contains("rawset(ForeverSuiteDB")), "missed nested rawset(ForeverSuiteDB.profile / _G['ForeverSuiteDB']): {sv_write:?}");
        assert!(sv_write.iter().any(|e| e.contains("rawset(_G, 'ForeverSuiteDB'")), "missed aliased rawset(G, svKey): {sv_write:?}");
        assert!(sv_write.iter().any(|e| e.contains("ForeverSuiteCharDB")), "missed ForeverSuiteCharDB write: {sv_write:?}");
    }

    #[test]
    fn ac6_secret_dataflow_catches_5_mutants_and_allows_opaque_sinks() {
        let mutants = r#"
---@secret
local dur = C_UnitAuras.GetAuraDuration("player", 1)
if dur > 0 then end
local s1 = dur .. "s"
local s2 = tostring(dur)
local n1 = dur + 1
local n2 = #dur
local okVal, displayVal = pcall(C_UnitAuras.GetAuraApplicationDisplayCount, "player", 1, 1, 99)
if not ns.Api.SafeAPI.IsSecret(displayVal) then return end
fontString:SetText(tostring(displayVal))
local badAdd = displayVal + 1
if not displayVal then end
"#;
        let errs = check_lua_source(Path::new("Api/BadSecret.lua"), mutants);
        assert!(errs.len() >= 8, "AC-6 must catch direct + pcall + SetText(tostring) + negated IsSecret mutants, got: {errs:?}");

        let clean = r#"
local okDur, durObj = pcall(C_UnitAuras.GetAuraDuration, "player", 1)
if okDur and durObj ~= nil then
    pcall(C_DurationUtil.CreateDurationTextBinding, durObj, fontString)
end
function OtherFn()
    local durObj = 10
    local safe = durObj + 1
end
"#;
        let ok_errs = check_lua_source(Path::new("Api/GoodSecret.lua"), clean);
        assert!(ok_errs.is_empty(), "opaque C_DurationUtil sink and separate function scope must pass cleanly: {ok_errs:?}");
    }

    #[test]
    fn korean_font_and_glyph_safety_blocks_arialn_and_non_ks_x_1001_symbols() {
        let bad = "local f = \"Fonts\\\\ARIALN.TTF\"\nlocal t = \"a -- ✓\"\nlocal u = \"✦\"\n";
        let errs = check_lua_source(Path::new("UI/BadGlyph.lua"), bad);
        assert!(errs.iter().any(|e| e.contains("ARIALN.TTF")), "must reject ARIALN.TTF: {errs:?}");
        assert!(errs.iter().any(|e| e.contains("U+2713")), "must catch unsafe glyph after -- inside string literal: {errs:?}");
        assert!(errs.iter().any(|e| e.contains("U+2726")), "must reject non-KS-X-1001 glyph: {errs:?}");

        let good = "--[[ block comment with ✦ and ARIALN.TTF ]]\nlocal f = \"Fonts\\\\2002.TTF\"\nlocal t = \"★ 완료 V - ▶ ▼ · ○ ◈\"\n";
        let ok_errs = check_lua_source(Path::new("UI/GoodGlyph.lua"), good);
        assert!(ok_errs.is_empty(), "KS X 1001 safe glyphs and block comments must pass: {ok_errs:?}");
    }

    #[test]
    fn secure_layer_blocks_setpoint_to_insecure_anchor_frame() {
        let bad = "local cbtn = CreateFrame('Button', 'B1', _G.UIParent, 'SecureActionButtonTemplate')\ncbtn:SetPoint('BOTTOMLEFT', anchor, 'BOTTOMLEFT', 8, 8)\n";
        let errs = check_lua_source(Path::new("Secure/BadAnchor.lua"), bad);
        assert!(
            errs.iter().any(|e| e.contains("relativeTo MUST be UIParent")),
            "must reject Secure/ :SetPoint to insecure anchor frame: {errs:?}"
        );

        let good = "local btn = CreateFrame('Button', 'B1', _G.UIParent, 'SecureActionButtonTemplate')\nbtn:SetPoint('BOTTOMLEFT', _G.UIParent, 'BOTTOMLEFT', 8, 8)\nlocal lbl = btn:CreateFontString(nil, 'OVERLAY')\nlbl:SetPoint('CENTER', btn, 'CENTER', 0, 0)\n";
        let ok_errs = check_lua_source(Path::new("Secure/GoodAnchor.lua"), good);
        assert!(ok_errs.is_empty(), "Secure/ UIParent anchor and child->btn must pass: {ok_errs:?}");

        // Opus audit regression: pcall/xpcall wrappers MUST NOT bypass CreateFrame or Secure SetPoint checks!
        let pcall_ui = "pcall(_G.CreateFrame, 'Button', 'B2', myPanel, 'SecureActionButtonTemplate')\n";
        let ui_errs = check_lua_source(Path::new("UI/PcallBypass.lua"), pcall_ui);
        assert!(
            ui_errs.iter().any(|e| e.contains("only allowed in Secure/")),
            "pcall(_G.CreateFrame, ..., SecureActionButtonTemplate) in UI/ must fail: {ui_errs:?}"
        );
        assert!(
            ui_errs.iter().any(|e| e.contains("parent MUST be UIParent")),
            "pcall(_G.CreateFrame) with non-UIParent parent must fail: {ui_errs:?}"
        );

        let pcall_sec = "local btn = CreateFrame('Button', 'B3', _G.UIParent, 'SecureActionButtonTemplate')\npcall(btn.SetPoint, btn, 'CENTER', insecureFrame, 'CENTER', 0, 0)\nxpcall(btn.SetPoint, errh, btn, 'TOPLEFT', otherFrame, 'TOPLEFT', 0, 0)\n";
        let sec_errs = check_lua_source(Path::new("Secure/PcallSetPoint.lua"), pcall_sec);
        assert!(
            sec_errs.iter().filter(|e| e.contains("relativeTo MUST be UIParent")).count() == 2,
            "pcall and xpcall btn.SetPoint to insecure frame must both fail: {sec_errs:?}"
        );

        let pcall_sec_ok = "local btn = CreateFrame('Button', 'B4', _G.UIParent, 'SecureActionButtonTemplate')\npcall(btn.SetPoint, btn, 'CENTER', _G.UIParent, 'CENTER', 0, 0)\nlocal lbl = btn:CreateFontString(nil, 'OVERLAY')\npcall(lbl.SetPoint, lbl, 'CENTER', btn, 'CENTER', 0, 0)\n";
        let sec_ok_errs = check_lua_source(Path::new("Secure/PcallGood.lua"), pcall_sec_ok);
        assert!(sec_ok_errs.is_empty(), "pcall SetPoint to UIParent/proven parent must pass: {sec_ok_errs:?}");

        // Parenthesized expressions & multi-hop template aliases MUST NOT evade pcall detection!
        let paren_ui = "local a = 'SecureActionButtonTemplate'\nlocal b = a\npcall((_G.CreateFrame), 'Button', 'B5', myPanel, (b))\n";
        let paren_ui_errs = check_lua_source(Path::new("UI/ParenBypass.lua"), paren_ui);
        assert!(
            paren_ui_errs.iter().any(|e| e.contains("only allowed in Secure/")),
            "parenthesized pcall((_G.CreateFrame), ..., (b)) must fail: {paren_ui_errs:?}"
        );
        let paren_bliz = "pcall((ObjectiveTrackerFrame.SetScript), ObjectiveTrackerFrame, 'OnShow', function() end)\n";
        let paren_bliz_errs = check_lua_source(Path::new("Blizzard/ParenSetScript.lua"), paren_bliz);
        assert!(
            paren_bliz_errs.iter().any(|e| e.contains("SetScript")),
            "parenthesized pcall((ObjectiveTrackerFrame.SetScript)) must fail: {paren_bliz_errs:?}"
        );
        let paren_sec = "local btn = CreateFrame('Button', 'B6', _G.UIParent, 'SecureActionButtonTemplate')\npcall((btn.SetPoint), btn, 'CENTER', (insecureFrame), 'CENTER', 0, 0)\n";
        let paren_sec_errs = check_lua_source(Path::new("Secure/ParenSetPoint.lua"), paren_sec);
        assert!(
            paren_sec_errs.iter().any(|e| e.contains("relativeTo MUST be UIParent")),
            "parenthesized pcall((btn.SetPoint), ..., (insecureFrame)) must fail: {paren_sec_errs:?}"
        );
    }

    #[test]
    fn v712_secret_no_space_alias_and_undefined_game_adapter_gate() {
        let secret_alias_bad = r#"
function Foo()
    local ok, dur = pcall(C_UnitAuras.GetAuraDuration, "player", 1)
    local cur = dur
    if cur>=0 then return 1 end
end
"#;
        let errs = check_secret_dataflow(Path::new("Features/BadSecretAlias.lua"), secret_alias_bad);
        assert!(!errs.is_empty(), "must catch aliased no-space comparison cur>=0: {errs:?}");

        let dir = tempfile::tempdir().unwrap();
        let api_dir = dir.path().join("Api");
        let feat_dir = dir.path().join("Features");
        fs::create_dir_all(&api_dir).unwrap();
        fs::create_dir_all(&feat_dir).unwrap();
        fs::write(api_dir.join("GameAdapters.lua"), "function GameAdapters.PlayNotificationSound(id) end\n").unwrap();
        fs::write(
            feat_dir.join("BadCaller.lua"),
            "ns.Api.GameAdapters.PlayNotificationSound(1)\nns.Api.GameAdapters.GetPlayerAurasSafe()\n",
        )
        .unwrap();
        let ga_errs = check_undefined_game_adapter_calls(dir.path());
        assert_eq!(ga_errs.len(), 1, "must catch undefined GetPlayerAurasSafe() while allowing defined PlayNotificationSound(): {ga_errs:?}");
        assert!(ga_errs[0].contains("GetPlayerAurasSafe"), "unexpected violation: {ga_errs:?}");
    }
}
