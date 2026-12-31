//! Zero-subprocess installed inventory reader.
//!
//! Reads Homebrew's internal API index/payload cache by byte range (only the
//! installed slices are parsed) plus Cellar `INSTALL_RECEIPT.json` files, falling
//! back to the tap formula `.rb` header for tap packages absent from the internal
//! API payload. Uses only `std` so `model_tests.rs` can compile it directly.

use std::borrow::Cow;
use std::collections::HashMap;
use std::cmp::Ordering;
use std::fs::{self, File};
use std::io::{BufRead, BufReader};
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};

#[derive(Clone, Debug, PartialEq)]
pub struct LocalPackage {
    pub kind: String,
    pub name: String,
    pub full_name: String,
    pub tap: String,
    pub ruby_source_path: String,
    pub desc: String,
    pub license: String,
    pub homepage: String,
    pub installed_version: String,
    pub latest_version: String,
    pub outdated: bool,
    pub poured: bool,
    pub install_time: f64,
    pub installed_on_request: bool,
    pub keg_only: bool,
    pub pinned: bool,
    pub deprecated: bool,
    pub installed_versions: Vec<String>,
    pub linked_keg: String,
    pub caveats: String,
    pub deps: Vec<String>,
}

#[derive(Debug)]
enum JVal<'a> {
    Null,
    Bool(bool),
    Num(&'a str),
    Str(Cow<'a, str>),
    Arr(Vec<JVal<'a>>),
    Obj(Vec<(Cow<'a, str>, JVal<'a>)>),
}

impl<'a> JVal<'a> {
    fn get(&self, key: &str) -> Option<&JVal<'a>> {
        match self {
            JVal::Obj(items) => items.iter().find(|(k, _)| k.as_ref() == key).map(|(_, v)| v),
            _ => None,
        }
    }

    fn as_str(&self) -> Option<&str> {
        match self {
            JVal::Str(value) => Some(value.as_ref()),
            _ => None,
        }
    }

    fn as_bool(&self) -> Option<bool> {
        match self {
            JVal::Bool(value) => Some(*value),
            _ => None,
        }
    }

    fn as_f64(&self) -> Option<f64> {
        match self {
            JVal::Num(text) => text.parse().ok(),
            _ => None,
        }
    }

    fn as_u64(&self) -> Option<u64> {
        match self {
            JVal::Num(text) => text.parse().ok(),
            _ => None,
        }
    }

    fn as_array(&self) -> Option<&[JVal<'a>]> {
        match self {
            JVal::Arr(items) => Some(items.as_slice()),
            _ => None,
        }
    }
}

struct JsonParser<'a> {
    bytes: &'a [u8],
    pos: usize,
}

fn is_ws(byte: u8) -> bool {
    matches!(byte, b' ' | b'\t' | b'\n' | b'\r')
}

impl<'a> JsonParser<'a> {
    fn skip_ws(&mut self) {
        while self.pos < self.bytes.len() && is_ws(self.bytes[self.pos]) {
            self.pos += 1;
        }
    }

    fn parse_string(&mut self) -> Option<Cow<'a, str>> {
        if self.bytes.get(self.pos) != Some(&b'"') {
            return None;
        }
        self.pos += 1;
        let start = self.pos;
        let mut has_escape = false;
        let end = loop {
            let b = *self.bytes.get(self.pos)?;
            if b == b'"' {
                let end = self.pos;
                self.pos += 1;
                break end;
            }
            if b < 0x20 {
                return None;
            }
            if b == b'\\' {
                has_escape = true;
                self.pos += 1;
                if self.bytes.get(self.pos).is_none() {
                    return None;
                }
            }
            self.pos += 1;
        };
        if !has_escape {
            return std::str::from_utf8(&self.bytes[start..end]).ok().map(Cow::Borrowed);
        }
        let raw = &self.bytes[start..end];
        let mut out = String::with_capacity(raw.len());
        let mut i = 0;
        while i < raw.len() {
            if raw[i] != b'\\' {
                let ch = std::str::from_utf8(&raw[i..]).ok()?.chars().next()?;
                out.push(ch);
                i += ch.len_utf8();
                continue;
            }
            i += 1;
            let esc = *raw.get(i)?;
            i += 1;
            match esc {
                b'"' => out.push('"'),
                b'\\' => out.push('\\'),
                b'/' => out.push('/'),
                b'b' => out.push('\u{0008}'),
                b'f' => out.push('\u{000c}'),
                b'n' => out.push('\n'),
                b'r' => out.push('\r'),
                b't' => out.push('\t'),
                b'u' => {
                    let hex_slice = raw.get(i..i + 4)?;
                    let hex_str = std::str::from_utf8(hex_slice).ok()?;
                    let mut code = u32::from_str_radix(hex_str, 16).ok()?;
                    i += 4;
                    if (0xD800..=0xDBFF).contains(&code) {
                        if raw.get(i) != Some(&b'\\') || raw.get(i + 1) != Some(&b'u') {
                            return None;
                        }
                        i += 2;
                        let lo_hex = std::str::from_utf8(raw.get(i..i + 4)?).ok()?;
                        let lo = u32::from_str_radix(lo_hex, 16).ok()?;
                        if !(0xDC00..=0xDFFF).contains(&lo) {
                            return None;
                        }
                        i += 4;
                        code = 0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00);
                    } else if (0xDC00..=0xDFFF).contains(&code) {
                        return None;
                    }
                    out.push(char::from_u32(code)?);
                }
                _ => return None,
            }
        }
        Some(Cow::Owned(out))
    }

    fn parse_value(&mut self, depth: usize) -> Option<JVal<'a>> {
        if depth > 64 {
            return None;
        }
        self.skip_ws();
        let byte = *self.bytes.get(self.pos)?;
        match byte {
            b'{' => {
                self.pos += 1;
                let mut items = Vec::new();
                self.skip_ws();
                if self.bytes.get(self.pos) == Some(&b'}') {
                    self.pos += 1;
                    return Some(JVal::Obj(items));
                }
                loop {
                    self.skip_ws();
                    let key = self.parse_string()?;
                    self.skip_ws();
                    if self.bytes.get(self.pos) != Some(&b':') {
                        return None;
                    }
                    self.pos += 1;
                    let value = self.parse_value(depth + 1)?;
                    items.push((key, value));
                    self.skip_ws();
                    match self.bytes.get(self.pos) {
                        Some(b',') => self.pos += 1,
                        Some(b'}') => {
                            self.pos += 1;
                            return Some(JVal::Obj(items));
                        }
                        _ => return None,
                    }
                }
            }
            b'[' => {
                self.pos += 1;
                let mut items = Vec::new();
                self.skip_ws();
                if self.bytes.get(self.pos) == Some(&b']') {
                    self.pos += 1;
                    return Some(JVal::Arr(items));
                }
                loop {
                    items.push(self.parse_value(depth + 1)?);
                    self.skip_ws();
                    match self.bytes.get(self.pos) {
                        Some(b',') => self.pos += 1,
                        Some(b']') => {
                            self.pos += 1;
                            return Some(JVal::Arr(items));
                        }
                        _ => return None,
                    }
                }
            }
            b'"' => self.parse_string().map(JVal::Str),
            b't' if self.bytes.get(self.pos..self.pos + 4) == Some(b"true") => {
                self.pos += 4;
                Some(JVal::Bool(true))
            }
            b'f' if self.bytes.get(self.pos..self.pos + 5) == Some(b"false") => {
                self.pos += 5;
                Some(JVal::Bool(false))
            }
            b'n' if self.bytes.get(self.pos..self.pos + 4) == Some(b"null") => {
                self.pos += 4;
                Some(JVal::Null)
            }
            b'-' | b'0'..=b'9' => {
                let start = self.pos;
                if byte == b'-' {
                    self.pos += 1;
                }
                match self.bytes.get(self.pos) {
                    Some(b'0') => self.pos += 1,
                    Some(b'1'..=b'9') => {
                        self.pos += 1;
                        while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                            self.pos += 1;
                        }
                    }
                    _ => return None,
                }
                if self.bytes.get(self.pos) == Some(&b'.') {
                    self.pos += 1;
                    let frac_start = self.pos;
                    while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                        self.pos += 1;
                    }
                    if self.pos == frac_start {
                        return None;
                    }
                }
                if matches!(self.bytes.get(self.pos), Some(b'e') | Some(b'E')) {
                    self.pos += 1;
                    if matches!(self.bytes.get(self.pos), Some(b'+') | Some(b'-')) {
                        self.pos += 1;
                    }
                    let exp_start = self.pos;
                    while matches!(self.bytes.get(self.pos), Some(b'0'..=b'9')) {
                        self.pos += 1;
                    }
                    if self.pos == exp_start {
                        return None;
                    }
                }
                Some(JVal::Num(std::str::from_utf8(&self.bytes[start..self.pos]).ok()?))
            }
            _ => None,
        }
    }
}

fn parse_json(bytes: &[u8]) -> Option<JVal<'_>> {
    let mut parser = JsonParser { bytes, pos: 0 };
    let value = parser.parse_value(0)?;
    parser.skip_ws();
    if parser.pos != bytes.len() {
        return None;
    }
    Some(value)
}

fn version_cmp(a: &str, b: &str) -> Ordering {
    let ab = a.as_bytes();
    let bb = b.as_bytes();
    let (mut i, mut j) = (0, 0);
    loop {
        if i >= ab.len() || j >= bb.len() {
            return (ab.len() - i).cmp(&(bb.len() - j));
        }
        let (x, y) = (ab[i], bb[j]);
        if x.is_ascii_digit() && y.is_ascii_digit() {
            let x_start = i;
            let y_start = j;
            while i < ab.len() && ab[i].is_ascii_digit() {
                i += 1;
            }
            while j < bb.len() && bb[j].is_ascii_digit() {
                j += 1;
            }
            let xtrim = trim_zeros(&ab[x_start..i]);
            let ytrim = trim_zeros(&bb[y_start..j]);
            let ord = xtrim.len().cmp(&ytrim.len()).then_with(|| xtrim.cmp(ytrim));
            if ord != Ordering::Equal {
                return ord;
            }
        } else {
            let ord = x.cmp(&y);
            if ord != Ordering::Equal {
                return ord;
            }
            i += 1;
            j += 1;
        }
    }
}

fn trim_zeros(digits: &[u8]) -> &[u8] {
    let first_nonzero = digits.iter().position(|&b| b != b'0').unwrap_or(digits.len() - 1);
    &digits[first_nonzero..]
}

fn version_is_older(installed: &str, latest: &str) -> bool {
    !installed.is_empty() && !latest.is_empty() && version_cmp(installed, latest) == Ordering::Less
}

struct ApiIndex {
    file: File,
    base: u64,
    max_offset: u64,
    formulae: HashMap<String, (u64, u64)>,
}

impl ApiIndex {
    fn open(payload_path: &Path, index_path: &Path) -> Option<Self> {
        let index_bytes = fs::read(index_path).ok()?;
        let parsed = parse_json(&index_bytes)?;
        let Some(JVal::Obj(obj_items)) = parsed.get("formulae") else {
            return None;
        };
        let index_size = parsed.get("source_size")?.as_u64()?;
        let index_mtime = parsed.get("source_mtime_ns")?.as_u64()?;
        let max_offset = parsed.get("payload_bytesize")?.as_u64()?;

        let file = File::open(payload_path).ok()?;
        let mut header_line = Vec::with_capacity(1024);
        let header_len = {
            let mut reader = BufReader::new(&file);
            reader.read_until(b'\n', &mut header_line).ok()?
        };
        if header_len == 0 || header_line.last() != Some(&b'\n') {
            return None;
        }
        let header = parse_json(&header_line)?;
        if header.get("source_size")?.as_u64()? != index_size
            || header.get("source_mtime_ns")?.as_u64()? != index_mtime
        {
            return None;
        }
        let base = header_len as u64;
        let mut formulae = HashMap::with_capacity(obj_items.len());
        for (key, value) in obj_items {
            if let Some(arr) = value.as_array()
                && arr.len() == 2
                && let (Some(off), Some(len)) = (arr[0].as_u64(), arr[1].as_u64())
                && off.checked_add(len).is_some_and(|end| end <= max_offset)
            {
                formulae.insert(key.to_string(), (off, len));
            }
        }
        Some(Self {
            file,
            base,
            max_offset,
            formulae,
        })
    }

    fn with_entry<T>(&self, name: &str, read: impl FnOnce(&JVal<'_>) -> T) -> Option<T> {
        let &(off, len) = self.formulae.get(name)?;
        if off.checked_add(len)? > self.max_offset || len > 4 * 1024 * 1024 {
            return None;
        }
        let mut buf = vec![0u8; len as usize];
        self.file.read_exact_at(&mut buf, self.base + off).ok()?;
        let parsed = parse_json(&buf)?;
        Some(read(&parsed))
    }
}

fn find_api_index(api_dirs: &[PathBuf]) -> Option<ApiIndex> {
    for dir in api_dirs {
        let entries = match fs::read_dir(dir) {
            Ok(entries) => entries,
            Err(_) => continue,
        };
        for entry in entries.flatten() {
            let name = entry.file_name();
            let name = name.to_string_lossy();
            if !name.starts_with("packages.") || !name.ends_with(".jws.json.payload.index") {
                continue;
            }
            let payload_path = dir.join(name.strip_suffix(".index").unwrap_or(&name));
            let index_path = entry.path();
            if let Some(index) = ApiIndex::open(&payload_path, &index_path) {
                return Some(index);
            }
        }
    }
    None
}

fn push_unique(list: &mut Vec<String>, value: String) {
    if !value.is_empty() && !list.contains(&value) {
        list.push(value);
    }
}

fn api_entry_deps(entry: &JVal<'_>) -> Vec<String> {
    let mut deps = Vec::new();
    let Some(items) = entry.get("stable_dependencies").and_then(JVal::as_array) else {
        return deps;
    };
    for item in items {
        if let Some(name) = item.as_str() {
            push_unique(&mut deps, name.to_string());
        } else if let JVal::Obj(pairs) = item {
            for (name, tag) in pairs {
                if tag.as_str() == Some(":required") {
                    push_unique(&mut deps, name.to_string());
                }
            }
        }
    }
    deps
}

fn quoted_strings(line: &str) -> Vec<String> {
    let bytes = line.as_bytes();
    let mut out = Vec::new();
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] != b'"' {
            i += 1;
            continue;
        }
        i += 1;
        let mut buf = Vec::new();
        while i < bytes.len() && bytes[i] != b'"' {
            if bytes[i] == b'\\' && i + 1 < bytes.len() {
                i += 1;
                buf.push(match bytes[i] {
                    b'n' => b'\n',
                    b't' => b'\t',
                    other => other,
                });
                i += 1;
            } else {
                buf.push(bytes[i]);
                i += 1;
            }
        }
        if let Ok(text) = String::from_utf8(buf) {
            out.push(text);
        }
        i += 1;
    }
    out
}

fn quoted_value(line: &str) -> Option<String> {
    quoted_strings(line).into_iter().next()
}

fn tap_ruby_path(tap: &str, name: &str) -> String {
    let _ = tap;
    let first = name
        .chars()
        .next()
        .map(|c| c.to_ascii_lowercase())
        .unwrap_or('a');
    format!("Formula/{first}/{name}.rb")
}

fn tap_directory(homebrew_repo: &Path, tap: &str) -> PathBuf {
    let Some((owner, repo)) = tap.split_once('/') else {
        return homebrew_repo.to_path_buf();
    };
    let dir_name = if repo.starts_with("homebrew-") {
        repo.to_string()
    } else {
        format!("homebrew-{repo}")
    };
    homebrew_repo.join("Library/Taps").join(owner).join(dir_name)
}

#[allow(clippy::type_complexity)]
fn read_rb_fallback(
    path: &Path,
) -> (String, String, String, String, u64, bool, Vec<String>) {
    let text = fs::read_to_string(path).unwrap_or_default();
    let mut desc = String::new();
    let mut homepage = String::new();
    let mut license = String::new();
    let mut version = String::new();
    let mut revision = 0u64;
    let mut keg_only = false;
    let mut deps = Vec::new();
    for raw_line in text.lines() {
        let line = raw_line.trim_start();
        if desc.is_empty() && line.starts_with("desc ") {
            desc = quoted_value(line).unwrap_or_default();
        } else if homepage.is_empty() && line.starts_with("homepage ") {
            homepage = quoted_value(line).unwrap_or_default();
        } else if license.is_empty() && line.starts_with("license ") {
            license = quoted_value(line).unwrap_or_default();
        } else if version.is_empty() && line.starts_with("version ") {
            version = quoted_value(line).unwrap_or_default();
        } else if line.starts_with("revision ") {
            revision = line["revision ".len()..]
                .trim()
                .split_whitespace()
                .next()
                .and_then(|s| s.parse().ok())
                .unwrap_or(0);
        } else if line.starts_with("keg_only") && !line.starts_with("keg_only :conditional") {
            keg_only = true;
        }
        if line.starts_with("depends_on ")
            && !line.contains(":build")
            && !line.contains(":test")
            && !line.contains(":optional")
            && !line.contains(" if ")
            && !line.contains(" unless ")
        {
            for dep in quoted_strings(line) {
                push_unique(&mut deps, dep);
            }
        }
    }
    (desc, homepage, license, version, revision, keg_only, deps)
}

fn full_name_for(tap: &str, name: &str) -> String {
    if tap.is_empty() || tap == "harmonybrew/core" || tap == "homebrew/core" {
        name.to_string()
    } else {
        format!("{tap}/{name}")
    }
}

fn active_version(opt_dir: &Path, name: &str, versions: &[String]) -> Option<String> {
    if let Ok(target) = fs::read_link(opt_dir.join(name))
        && let Some(file_name) = target.file_name()
    {
        let candidate = file_name.to_string_lossy().to_string();
        if versions.contains(&candidate) {
            return Some(candidate);
        }
    }
    versions.last().cloned()
}

fn scan_cellar(
    cellar_dir: &Path,
    opt_dir: &Path,
    linked_dir: &Path,
    pinned_dir: &Path,
    homebrew_repo: &Path,
    prefix_str: &str,
    api: Option<&ApiIndex>,
    out: &mut Vec<LocalPackage>,
) {
    let entries = match fs::read_dir(cellar_dir) {
        Ok(entries) => entries,
        Err(_) => return,
    };
    let mut names: Vec<String> = entries
        .flatten()
        .filter(|entry| !entry.file_name().to_string_lossy().starts_with('.'))
        .filter(|entry| entry.file_type().map(|t| t.is_dir()).unwrap_or(false))
        .map(|entry| entry.file_name().to_string_lossy().to_string())
        .collect();
    names.sort();
    for name in names {
        let keg_dir = cellar_dir.join(&name);
        let mut versions: Vec<String> = fs::read_dir(&keg_dir)
            .into_iter()
            .flatten()
            .flatten()
            .filter(|entry| !entry.file_name().to_string_lossy().starts_with('.'))
            .filter(|entry| entry.file_type().map(|t| t.is_dir()).unwrap_or(false))
            .map(|entry| entry.file_name().to_string_lossy().to_string())
            .collect();
        versions.sort_by(|a, b| version_cmp(a, b));
        let Some(active) = active_version(opt_dir, &name, &versions) else {
            continue;
        };
        let receipt_bytes = fs::read(keg_dir.join(&active).join("INSTALL_RECEIPT.json")).unwrap_or_default();
        let receipt = parse_json(&receipt_bytes);
        let tap = receipt
            .as_ref()
            .and_then(|r| r.get("source"))
            .and_then(|s| s.get("tap"))
            .and_then(JVal::as_str)
            .unwrap_or("")
            .to_string();
        let receipt_stable = receipt
            .as_ref()
            .and_then(|r| r.get("source"))
            .and_then(|s| s.get("versions"))
            .and_then(|v| v.get("stable"))
            .and_then(JVal::as_str)
            .unwrap_or("")
            .to_string();
        let receipt_path = receipt
            .as_ref()
            .and_then(|r| r.get("source"))
            .and_then(|s| s.get("path"))
            .and_then(JVal::as_str)
            .unwrap_or("")
            .to_string();
        let install_time = receipt
            .as_ref()
            .and_then(|r| r.get("time"))
            .and_then(JVal::as_f64)
            .unwrap_or(0.0);
        let poured = receipt
            .as_ref()
            .and_then(|r| r.get("poured_from_bottle"))
            .and_then(JVal::as_bool)
            .unwrap_or(false);
        let on_request = receipt
            .as_ref()
            .and_then(|r| r.get("installed_on_request"))
            .and_then(JVal::as_bool)
            .unwrap_or(true);
        let linked_keg = fs::read_link(linked_dir.join(&name))
            .ok()
            .and_then(|p| p.file_name().map(|s| s.to_string_lossy().to_string()))
            .unwrap_or_default();
        let pinned = fs::symlink_metadata(pinned_dir.join(&name))
            .map(|m| m.file_type().is_symlink())
            .unwrap_or(false);

        let mut pkg = LocalPackage {
            kind: "formula".to_string(),
            name: name.clone(),
            full_name: full_name_for(&tap, &name),
            tap: tap.clone(),
            ruby_source_path: tap_ruby_path(&tap, &name),
            desc: String::new(),
            license: String::new(),
            homepage: String::new(),
            installed_version: active.clone(),
            latest_version: active.clone(),
            outdated: false,
            poured,
            install_time,
            installed_on_request: on_request,
            keg_only: false,
            pinned,
            deprecated: false,
            installed_versions: versions.clone(),
            linked_keg,
            caveats: String::new(),
            deps: Vec::new(),
        };

        let enriched = api.and_then(|index| {
            index.with_entry(&name, |entry| {
                let desc = entry.get("desc").and_then(JVal::as_str).unwrap_or("");
                let homepage = entry.get("homepage").and_then(JVal::as_str).unwrap_or("");
                let license = entry.get("license").and_then(JVal::as_str).unwrap_or("");
                let caveats = entry
                    .get("caveats")
                    .and_then(JVal::as_str)
                    .unwrap_or("")
                    .replace("$HOMEBREW_PREFIX", prefix_str);
                let stable = entry
                    .get("stable_version")
                    .and_then(JVal::as_str)
                    .unwrap_or("");
                let revision = entry.get("revision").and_then(JVal::as_u64).unwrap_or(0);
                let keg_only = match entry.get("keg_only_args").and_then(JVal::as_array) {
                    Some(items) => items.iter().any(|item| {
                        item.as_str()
                            .is_some_and(|s| s == ":versioned_formula" || !s.starts_with(':'))
                    }),
                    None => false,
                };
                (
                    desc.to_string(),
                    homepage.to_string(),
                    license.to_string(),
                    caveats,
                    stable.to_string(),
                    revision,
                    keg_only,
                    api_entry_deps(entry),
                )
            })
        });
        if let Some((desc, homepage, license, caveats, stable, revision, keg_only, deps)) = enriched {
            let latest = if stable.is_empty() {
                receipt_stable.clone()
            } else if revision > 0 {
                format!("{stable}_{revision}")
            } else {
                stable
            };
            pkg.desc = desc;
            pkg.homepage = homepage;
            pkg.license = license;
            pkg.caveats = caveats;
            pkg.keg_only = keg_only;
            pkg.deps = deps;
            if !latest.is_empty() {
                pkg.latest_version = latest;
            }
        } else {
            let mut rb_path = PathBuf::from(&receipt_path);
            if !receipt_path.ends_with(".rb") || !rb_path.is_file() {
                rb_path = tap_directory(homebrew_repo, &tap).join(tap_ruby_path(&tap, &name));
            }
            let (desc, homepage, license, version, revision, keg_only, deps) =
                read_rb_fallback(&rb_path);
            pkg.desc = desc;
            pkg.homepage = homepage;
            pkg.license = license;
            pkg.keg_only = keg_only;
            pkg.deps = deps;
            let latest = if version.is_empty() {
                active.clone()
            } else if revision > 0 {
                format!("{version}_{revision}")
            } else {
                version
            };
            pkg.latest_version = latest;
        }
        pkg.outdated = version_is_older(&pkg.installed_version, &pkg.latest_version);
        out.push(pkg);
    }
}

fn scan_casks(
    caskroom_dir: &Path,
    prefix_str: &str,
    out: &mut Vec<LocalPackage>,
) {
    let entries = match fs::read_dir(caskroom_dir) {
        Ok(entries) => entries,
        Err(_) => return,
    };
    for entry in entries.flatten() {
        if entry.file_name().to_string_lossy().starts_with('.') {
            continue;
        }
        if !entry.file_type().map(|t| t.is_dir()).unwrap_or(false) {
            continue;
        }
        let token = entry.file_name().to_string_lossy().to_string();
        let mut versions: Vec<String> = fs::read_dir(entry.path())
            .into_iter()
            .flatten()
            .flatten()
            .filter(|e| !e.file_name().to_string_lossy().starts_with('.'))
            .filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false))
            .map(|e| e.file_name().to_string_lossy().to_string())
            .collect();
        versions.sort_by(|a, b| version_cmp(a, b));
        let Some(installed) = versions.last().cloned() else {
            continue;
        };
        out.push(LocalPackage {
            kind: "cask".to_string(),
            name: token.clone(),
            full_name: token,
            tap: String::new(),
            ruby_source_path: String::new(),
            desc: String::new(),
            license: String::new(),
            homepage: String::new(),
            installed_version: installed.clone(),
            latest_version: installed,
            outdated: false,
            poured: false,
            install_time: 0.0,
            installed_on_request: true,
            keg_only: false,
            pinned: false,
            deprecated: false,
            installed_versions: versions,
            linked_keg: String::new(),
            caveats: String::new(),
            deps: Vec::new(),
        });
    }
    let _ = prefix_str;
}

pub fn scan_in_dirs(
    cellar_dir: &Path,
    caskroom_dir: &Path,
    opt_dir: &Path,
    linked_dir: &Path,
    pinned_dir: &Path,
    homebrew_repo: &Path,
    prefix: &Path,
    api_dirs: &[PathBuf],
) -> Vec<LocalPackage> {
    let api = find_api_index(api_dirs);
    let prefix_str = prefix.to_string_lossy();
    let mut out = Vec::new();
    scan_cellar(
        cellar_dir,
        opt_dir,
        linked_dir,
        pinned_dir,
        homebrew_repo,
        &prefix_str,
        api.as_ref(),
        &mut out,
    );
    scan_casks(caskroom_dir, &prefix_str, &mut out);
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// Scans `prefix/Cellar` and the Homebrew internal API cache without spawning brew.
/// Returns an empty vector when the Cellar cannot be read (caller falls back to host).
pub fn scan_installed(home: &Path, prefix: &Path) -> Vec<LocalPackage> {
    let mut api_dirs = vec![home.join(".cache/Homebrew/api/internal")];
    if let Some(xdg_cache) = std::env::var_os("XDG_CACHE_HOME").map(PathBuf::from) {
        api_dirs.push(xdg_cache.join("Homebrew/api/internal"));
    }
    if let Some(hb_cache) = std::env::var_os("HOMEBREW_CACHE").map(PathBuf::from) {
        api_dirs.push(hb_cache.join("api/internal"));
    }
    scan_in_dirs(
        &prefix.join("Cellar"),
        &prefix.join("Caskroom"),
        &prefix.join("opt"),
        &prefix.join("var/homebrew/linked"),
        &prefix.join("var/homebrew/pinned"),
        &prefix.join("Homebrew"),
        prefix,
        &api_dirs,
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::symlink;
    use std::sync::atomic::{AtomicU64, Ordering as AtomicOrdering};

    static COUNTER: AtomicU64 = AtomicU64::new(0);

    struct TempTree(PathBuf);

    impl TempTree {
        fn new() -> Self {
            let serial = COUNTER.fetch_add(1, AtomicOrdering::SeqCst);
            let path = std::env::temp_dir().join(format!(
                "brewui-inventory-test-{}-{serial}",
                std::process::id()
            ));
            let _ = fs::remove_dir_all(&path);
            fs::create_dir_all(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for TempTree {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn json_parser_handles_escapes_numbers_and_rejects_garbage() {
        let value = parse_json(br#"{"s":"a\n\"b\"\u0041\uD83D\uDE00","n":12345678901234567890,"b":true,"nil":null}"#)
            .unwrap();
        assert_eq!(value.get("s").unwrap().as_str(), Some("a\n\"b\"A😀"));
        let big = parse_json(br#"{"n":123456789012345678901234567890}"#).unwrap();
        assert_eq!(big.get("n").unwrap().as_u64(), None);
        assert_eq!(value.get("n").unwrap().as_f64(), Some(1.2345678901234567e19));
        assert_eq!(value.get("b").unwrap().as_bool(), Some(true));
        assert!(matches!(value.get("nil"), Some(JVal::Null)));
        assert!(parse_json(br#"{"a":1} trailing"#).is_none());
        assert!(parse_json(br#"{"a":01}"#).is_none());
        assert!(parse_json(br#"{"a":"\ud800"}"#).is_none());
        assert!(parse_json(br#"[1,]"#).is_none());
    }

    #[test]
    fn version_comparison_handles_numeric_segments_and_revision() {
        assert!(version_is_older("1.9", "1.10"));
        assert!(version_is_older("1.0", "1.0_1"));
        assert!(!version_is_older("1.0_1", "1.0_1"));
        assert!(!version_is_older("2.0", "1.9_4"));
        assert!(version_is_older("20260817.0", "20260817.0_1"));
    }

    #[test]
    fn scans_cellar_receipts_and_index_slices_without_subprocesses() {
        let tree = TempTree::new();
        let prefix = tree.0.join("prefix");
        let home = tree.0.join("home");
        let cellar = prefix.join("Cellar");
        let opt = prefix.join("opt");
        let linked = prefix.join("var/homebrew/linked");
        let pinned = prefix.join("var/homebrew/pinned");
        for dir in [&cellar, &opt, &linked, &pinned, &home] {
            fs::create_dir_all(dir).unwrap();
        }

        let core_ver = "1.2_3";
        fs::create_dir_all(cellar.join("corepkg/.brew")).unwrap();
        fs::create_dir_all(cellar.join(format!("corepkg/{core_ver}"))).unwrap();
        fs::write(
            cellar.join(format!("corepkg/{core_ver}/INSTALL_RECEIPT.json")),
            br#"{"time":1700000001,"poured_from_bottle":true,"installed_on_request":false,
                 "runtime_dependencies":[{"full_name":"directdep","declared_directly":true},{"full_name":"social4hyq/core/indirect","declared_directly":false}],
                 "source":{"tap":"harmonybrew/core","versions":{"stable":"1.2"}}}"#,
        )
        .unwrap();
        symlink(format!("../Cellar/corepkg/{core_ver}"), opt.join("corepkg")).unwrap();
        symlink(format!("../Cellar/corepkg/{core_ver}"), linked.join("corepkg")).unwrap();
        symlink(format!("../Cellar/corepkg/{core_ver}"), pinned.join("corepkg")).unwrap();

        let tap_ver = "0.9.0";
        fs::create_dir_all(cellar.join(format!("ownpkg/{tap_ver}"))).unwrap();
        let rb_path = prefix
            .join("Homebrew/Library/Taps/social4hyq/homebrew-core/Formula/o/ownpkg.rb");
        fs::create_dir_all(rb_path.parent().unwrap()).unwrap();
        fs::write(
            &rb_path,
            "class Ownpkg < Formula\n  desc \"Own package\"\n  homepage \"https://example.com\"\n  version \"0.10.0\"\n  revision 1\n  license \"MIT\"\n  depends_on \"depa\"\n  depends_on \"builddep\" => :build\nend\n",
        )
        .unwrap();
        fs::write(
            cellar.join(format!("ownpkg/{tap_ver}/INSTALL_RECEIPT.json")),
            format!(
                "{{\"time\":1700000002,\"installed_on_request\":true,\"source\":{{\"tap\":\"social4hyq/core\",\"path\":\"{}\",\"versions\":{{\"stable\":\"0.9.0\"}}}}}}",
                rb_path.display()
            ),
        )
        .unwrap();

        let e1 = r#"{"desc":"Core package","homepage":"https://core.example","license":"MIT","stable_version":"1.2","revision":4,"caveats":"Set $HOMEBREW_PREFIX","keg_only_args":[":versioned_formula"],"stable_dependencies":["directdep",{"builddep":":build"}]}"#;
        let body = format!("{{\"formulae\":{{\"corepkg\":{e1},\"unused\":{{\"desc\":\"unused\"}}}}}}");
        let off1 = body.find(e1).unwrap();
        let index = format!(
            "{{\"version\":1,\"source_size\":123,\"source_mtime_ns\":456,\"payload_bytesize\":{},\"formulae\":{{\"corepkg\":[{off1},{}],\"unused\":[0,2]}}}}",
            body.len(),
            e1.len()
        );
        let api_dir = home.join(".cache/Homebrew/api/internal");
        fs::create_dir_all(&api_dir).unwrap();
        let header = "{\"source_size\":123,\"source_mtime_ns\":456}\n";
        fs::write(api_dir.join("packages.arm64_ohos.jws.json.payload"), format!("{header}{body}")).unwrap();
        fs::write(
            api_dir.join("packages.arm64_ohos.jws.json.payload.index"),
            index,
        )
        .unwrap();
        let packages = scan_in_dirs(
            &cellar,
            &prefix.join("Caskroom"),
            &opt,
            &linked,
            &pinned,
            &prefix.join("Homebrew"),
            &prefix,
            &[api_dir],
        );
        assert_eq!(packages.len(), 2);
        assert_eq!(packages[0].name, "corepkg");
        assert_eq!(packages[0].desc, "Core package");
        assert_eq!(packages[0].latest_version, "1.2_4");
        assert_eq!(packages[0].installed_version, "1.2_3");
        assert!(packages[0].outdated);
        assert!(packages[0].keg_only);
        assert!(packages[0].pinned);
        assert_eq!(packages[0].linked_keg, "1.2_3");
        assert_eq!(packages[0].caveats, format!("Set {prefix_str}", prefix_str = prefix.to_string_lossy()));
        assert_eq!(packages[0].deps, vec!["directdep".to_string()]);

        assert_eq!(packages[1].name, "ownpkg");
        assert_eq!(packages[1].full_name, "social4hyq/core/ownpkg");
        assert_eq!(packages[1].desc, "Own package");
        assert_eq!(packages[1].latest_version, "0.10.0_1");
        assert!(packages[1].outdated);
        assert!(packages[1].installed_on_request);
        assert_eq!(packages[1].deps, vec!["depa".to_string()]);
    }
}
