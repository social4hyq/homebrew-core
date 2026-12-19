//! Loads system fonts on OpenHarmony without relying on fontconfig.
//!
//! OHOS does not ship a fontconfig configuration/library usable by Warp, so we
//! enumerate fonts from the well-known system font directory with `fontdb` and
//! build a small, curated fallback chain for common scripts, CJK and emoji.

use std::collections::BTreeMap;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Result, bail};
use fontdb::Source;
use serde::{Deserialize, Serialize};

use super::font_handle::FontHandle;
use super::{FontFamily, LoadedSystemFonts};
use crate::fonts::{FontInfo, Properties};

const SYSTEM_FONT_DIRS: &[&str] = &["/system/fonts"];

/// Ordered fallback chain. Keep the most common terminal/UI fallback fonts
/// first so glyph lookups for CJK, emoji and symbols resolve quickly.
const FALLBACK_FONT_FILES: &[&str] = &[
    "HarmonyOS_Sans_SC.ttf",
    "NotoSansCJK-Regular.ttc",
    "HMOSColorEmojiCompat.ttf",
    "NotoSansSymbols2-Regular.ttf",
    "NotoSansSymbols-Regular.ttf",
    "DejaVuMathTeXGyre.ttf",
    "HMSymbolVF.ttf",
    "HMOSColorEmojiFlags.ttf",
    "HarmonyOS_Sans.ttf",
    "HarmonyOS_Sans_TC.ttf",
    "NotoNaskhArabicUI[wght].ttf",
    "HarmonyOS_Sans_Naskh_Arabic_UI.ttf",
    "NotoSansDevanagariUI-Regular.ttf",
    "NotoSansBengaliUI-Regular.ttf",
    "NotoSansThai[wdth,wght].ttf",
    "NotoSansHebrew[wdth,wght].ttf",
    "NotoSansTamilUI-Regular.ttf",
    "NotoSansTeluguUI-Regular.ttf",
    "NotoSansKannadaUI-Regular.ttf",
    "NotoSansMalayalamUI-Regular.ttf",
    "NotoSansGujaratiUI-Regular.ttf",
    "NotoSansGurmukhiUI-Regular.ttf",
    "NotoSansSinhalaUI-Regular.ttf",
    "NotoSansKhmer[wdth,wght].ttf",
    "NotoSansLao[wdth,wght].ttf",
    "NotoSansMyanmar[wdth,wght].ttf",
    "NotoSansEthiopic[wdth,wght].ttf",
    "NotoSansArmenian[wdth,wght].ttf",
    "NotoSansGeorgian[wdth,wght].ttf",
    "NotoSansMongolian-Regular.ttf",
    "NotoSerifTibetan[wght].ttf",
    "NotoSansSyriacEastern[wght].ttf",
    "NotoSansThaana[wght].ttf",
    "NotoSansMono[wdth,wght].ttf",
    "NotoSans[wdth,wght].ttf",
    "NotoSansMath-Regular.ttf",
];

#[derive(Clone, Serialize, Deserialize)]
struct SystemFace {
    path: PathBuf,
    index: u32,
    families: Vec<String>,
    monospaced: bool,
}

#[derive(Clone, Serialize, Deserialize)]
struct SystemFontIndex {
    families: BTreeMap<String, Vec<SystemFace>>,
    fallback: Vec<SystemFace>,
}

const FONT_INDEX_CACHE_VERSION: u32 = 1;

#[derive(Serialize, Deserialize)]
struct CachedFontIndex {
    version: u32,
    signature: String,
    index: SystemFontIndex,
}

static SYSTEM_FONTS: LazyLock<SystemFontIndex> = LazyLock::new(load_index);

fn font_index_cache_path() -> Option<PathBuf> {
    let base = std::env::var_os("XDG_CACHE_HOME")
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|home| PathBuf::from(home).join(".cache")))?;
    Some(base.join("warp-oss").join("ohos-font-index-v1.json"))
}

fn font_dir_signature() -> String {
    let mut entries = Vec::new();
    for dir in SYSTEM_FONT_DIRS {
        let Ok(read_dir) = std::fs::read_dir(dir) else {
            continue;
        };
        for entry in read_dir.flatten() {
            let Ok(metadata) = entry.metadata() else {
                continue;
            };
            let name = entry.file_name().to_string_lossy().into_owned();
            let modified_secs = metadata
                .modified()
                .ok()
                .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
                .map(|duration| duration.as_secs())
                .unwrap_or(0);
            entries.push(format!("{name}:{}:{modified_secs}", metadata.len()));
        }
    }
    entries.sort();
    let mut hasher = DefaultHasher::new();
    entries.hash(&mut hasher);
    format!("{:016x}", hasher.finish())
}

fn load_cached_index(signature: &str) -> Option<SystemFontIndex> {
    let path = font_index_cache_path()?;
    let data = std::fs::read(path).ok()?;
    let cached: CachedFontIndex = serde_json::from_slice(&data).ok()?;
    if cached.version == FONT_INDEX_CACHE_VERSION && cached.signature == signature {
        Some(cached.index)
    } else {
        None
    }
}

fn save_cached_index(signature: &str, index: &SystemFontIndex) {
    let Some(path) = font_index_cache_path() else {
        return;
    };
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let cached = CachedFontIndex {
        version: FONT_INDEX_CACHE_VERSION,
        signature: signature.to_owned(),
        index: index.clone(),
    };
    if let Ok(data) = serde_json::to_vec(&cached) {
        let _ = std::fs::write(path, data);
    }
}

fn load_index() -> SystemFontIndex {
    let start = std::time::Instant::now();
    let signature = font_dir_signature();
    if let Some(index) = load_cached_index(&signature) {
        log::info!(
            "OHOS system font index loaded from cache in {:?}: {} families, {} fallback faces",
            start.elapsed(),
            index.families.len(),
            index.fallback.len()
        );
        return index;
    }

    let mut db = fontdb::Database::new();
    for dir in SYSTEM_FONT_DIRS {
        let dir = Path::new(dir);
        if dir.is_dir() {
            db.load_fonts_dir(dir);
        }
    }

    let mut families: BTreeMap<String, Vec<SystemFace>> = BTreeMap::new();
    let mut all_faces = Vec::new();

    for face in db.faces() {
        let path = match &face.source {
            Source::File(path) => path.clone(),
            Source::SharedFile(path, _) => path.clone(),
            Source::Binary(_) => continue,
        };
        if face.families.is_empty() {
            continue;
        }

        let names: Vec<String> = face
            .families
            .iter()
            .map(|(name, _)| name.clone())
            .collect();
        let system_face = SystemFace {
            path,
            index: face.index,
            families: names,
            monospaced: face.monospaced,
        };

        // The first family is the English/typographic family name; use it for
        // the font picker to avoid duplicate localized entries.
        let primary_name = system_face.families[0].clone();
        families
            .entry(primary_name)
            .or_default()
            .push(system_face.clone());
        all_faces.push(system_face);
    }

    all_faces.sort_by_key(|face| {
        let file_name = face
            .path
            .file_name()
            .map(|name| name.to_string_lossy().into_owned())
            .unwrap_or_default();
        let priority = FALLBACK_FONT_FILES
            .iter()
            .position(|candidate| *candidate == file_name)
            .unwrap_or(usize::MAX);
        (priority, file_name, face.index)
    });
    let fallback: Vec<SystemFace> = all_faces
        .into_iter()
        .filter(|face| {
            face.path
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| FALLBACK_FONT_FILES.contains(&name))
        })
        .collect();

    let index = SystemFontIndex { families, fallback };
    save_cached_index(&signature, &index);
    log::info!(
        "OHOS system font index: {} families, {} fallback faces in {:?}",
        index.families.len(),
        index.fallback.len(),
        start.elapsed()
    );
    index
}

fn family_from_faces(name: &str, faces: &[SystemFace]) -> Result<FontFamily> {
    let mut fonts = Vec::new();
    for face in faces {
        let handle = FontHandle::new(face.path.clone(), face.index, face.monospaced);
        match handle.validate_font_data() {
            Ok(()) => {
                fonts.push(handle);
            }
            Err(error) => {
                log::debug!(
                    "Skipping OHOS system font family {name} ({}): {error:?}",
                    face.path.display()
                );
            }
        }
    }
    if fonts.is_empty() {
        bail!("Font family {name} does not contain any valid fonts");
    }
    Ok(FontFamily {
        name: name.to_owned(),
        fonts,
    })
}

pub fn load_all_system_fonts() -> LoadedSystemFonts {
    let index = &*SYSTEM_FONTS;
    let mut families = Vec::new();
    for (name, faces) in &index.families {
        // Only enumerate metadata here. Each system font family is validated
        // and inserted into the text layout system lazily when it is actually
        // selected (via `load_system_font`), which keeps opening the font
        // picker cheap and avoids scanning every system font on startup.
        let is_monospace = faces.iter().any(|face| face.monospaced);
        families.push((
            FontInfo {
                family_name: name.clone(),
                is_monospace,
            },
            FontFamily {
                name: name.clone(),
                fonts: Vec::new(),
            },
        ));
    }
    log::info!("Loaded {} font families", families.len());
    LoadedSystemFonts(families)
}

pub fn load_system_font(family_name: &str) -> Result<FontFamily> {
    let index = &*SYSTEM_FONTS;
    let Some(faces) = index.families.get(family_name) else {
        bail!("Font family {family_name} is not available");
    };
    family_from_faces(family_name, faces)
}

pub fn fallback_fonts(family_name: &str, _properties: Properties) -> Result<Vec<FontHandle>> {
    let index = &*SYSTEM_FONTS;
    let mut fonts = Vec::new();
    for face in &index.fallback {
        if face.families.iter().any(|name| name == family_name) {
            continue;
        }
        fonts.push(FontHandle::new(
            face.path.clone(),
            face.index,
            face.monospaced,
        ));
    }
    Ok(fonts)
}
