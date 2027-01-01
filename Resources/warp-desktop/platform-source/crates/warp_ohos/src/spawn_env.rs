//! Shared spawn-boundary environment rules for OHOS terminals.
//! Mirrors Resources/_shared/spawn-env/v1/spawn-env.cjs and is checked against
//! the same test-vectors.json by the native test harness.
#![allow(dead_code)]

use std::path::{Component, Path, PathBuf};

fn normalize(value: &str) -> Option<String> {
    if !value.starts_with('/') {
        return None;
    }
    let mut out = PathBuf::from("/");
    for component in Path::new(value).components() {
        match component {
            Component::RootDir | Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Normal(part) => out.push(part),
            Component::Prefix(_) => return None,
        }
    }
    Some(out.to_string_lossy().into_owned())
}

fn inside(value: &str, root: &str) -> bool {
    value == root || value.strip_prefix(root).is_some_and(|rest| rest.starts_with('/'))
}

fn digits_after<'a>(value: &'a str, prefix: &str) -> Option<&'a str> {
    let rest = value.strip_prefix(prefix)?;
    let len = rest.bytes().take_while(u8::is_ascii_digit).count();
    (len > 0).then_some(&rest[len..])
}

fn sandbox_alias(path: &str) -> bool {
    let rest = digits_after(path, "/data/storage/el");
    let Some(rest) = rest else { return false };
    ["base", "bundle"].into_iter().any(|part| {
        rest == part || rest.strip_prefix(part).is_some_and(|tail| tail.starts_with('/'))
    })
}

fn sandbox_physical(path: &str) -> bool {
    let Some(rest) = digits_after(path, "/data/app/el") else { return false };
    let Some(rest) = rest.strip_prefix('/') else { return false };
    let Some(rest) = digits_after(rest, "") else { return false };
    let Some(rest) = rest.strip_prefix('/') else { return false };
    ["base", "bundle"].into_iter().any(|part| {
        rest == part || rest.strip_prefix(part).is_some_and(|tail| tail.starts_with('/'))
    })
}

pub fn sandbox_path(path: &str) -> bool {
    inside(path, "/data/storage/el2/base")
        || inside(path, "/data/storage/el1/bundle")
        || sandbox_alias(path)
        || sandbox_physical(path)
}

pub fn host_path(name: &str, value: &str, home: Option<&str>) -> Option<String> {
    let normalized = normalize(value)?;
    if sandbox_path(&normalized) {
        return None;
    }
    if matches!(name, "TMPDIR" | "XDG_RUNTIME_DIR") {
        if let Some(home) = home.and_then(normalize) {
            if home != "/" && inside(&normalized, &home) {
                return None;
            }
        }
    }
    Some(normalized)
}

pub fn host_library_path(value: &str, bundle_dirs: &[&str]) -> Option<String> {
    let roots: Vec<String> = bundle_dirs.iter().filter_map(|dir| normalize(dir)).collect();
    let dirs: Vec<String> = value
        .split(':')
        .filter_map(|entry| normalize(entry))
        .filter(|entry| !sandbox_path(entry))
        .filter(|entry| !roots.iter().any(|root| inside(entry, root)))
        .collect();
    (!dirs.is_empty()).then(|| dirs.join(":"))
}
