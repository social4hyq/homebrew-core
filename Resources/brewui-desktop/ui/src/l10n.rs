use std::cell::Cell;

const LANGUAGE_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-language";
const SYSTEM_LOCALE_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-system-locale";

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum LanguagePreference {
    #[default]
    System,
    Chinese,
    English,
}

impl LanguagePreference {
    pub fn from_str(value: &str) -> Self {
        match value.trim() {
            "zh" | "zh-CN" | "chinese" => Self::Chinese,
            "en" | "en-US" | "english" => Self::English,
            _ => Self::System,
        }
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::System => "system",
            Self::Chinese => "zh",
            Self::English => "en",
        }
    }

    pub fn label(self) -> &'static str {
        match self {
            Self::System => text("跟随系统", "System"),
            Self::Chinese => "中文",
            Self::English => "English",
        }
    }
}

thread_local! {
    static PREFERENCE: Cell<LanguagePreference> = const { Cell::new(LanguagePreference::System) };
    static SYSTEM_IS_CHINESE: Cell<Option<bool>> = const { Cell::new(None) };
}

pub fn initialize() {
    let preference = std::fs::read_to_string(LANGUAGE_PATH)
        .map(|value| LanguagePreference::from_str(&value))
        .unwrap_or_default();
    PREFERENCE.with(|value| value.set(preference));
    let detected = detect_system_chinese(
        std::fs::read_to_string(SYSTEM_LOCALE_PATH).ok().as_deref(),
        std::env::var("LC_ALL").ok().as_deref(),
        std::env::var("LANG").ok().as_deref(),
    );
    SYSTEM_IS_CHINESE.with(|value| value.set(Some(detected)));
}

pub fn preference() -> LanguagePreference {
    PREFERENCE.with(Cell::get)
}

pub fn set_preference(preference: LanguagePreference) {
    PREFERENCE.with(|value| value.set(preference));
    let _ = std::fs::write(LANGUAGE_PATH, preference.as_str());
}

pub fn text(chinese: &'static str, english: &'static str) -> &'static str {
    let preference = PREFERENCE.with(Cell::get);
    match preference {
        LanguagePreference::Chinese => chinese,
        LanguagePreference::English => english,
        LanguagePreference::System => {
            let is_chinese = SYSTEM_IS_CHINESE.with(|cached| {
                if let Some(value) = cached.get() {
                    return value;
                }
                let detected = detect_system_chinese(
                    std::fs::read_to_string(SYSTEM_LOCALE_PATH).ok().as_deref(),
                    std::env::var("LC_ALL").ok().as_deref(),
                    std::env::var("LANG").ok().as_deref(),
                );
                cached.set(Some(detected));
                detected
            });
            if is_chinese {
                chinese
            } else {
                english
            }
        }
    }
}

fn detect_system_chinese(
    file_locale: Option<&str>,
    lc_all: Option<&str>,
    lang: Option<&str>,
) -> bool {
    let locale = file_locale
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .or_else(|| lc_all.map(str::trim).filter(|value| !value.is_empty()))
        .or_else(|| lang.map(str::trim).filter(|value| !value.is_empty()))
        .unwrap_or_default();
    locale_is_chinese(locale)
}

fn locale_is_chinese(locale: &str) -> bool {
    let locale = locale.to_ascii_lowercase();
    locale.starts_with("zh") || locale.contains("chinese")
}

#[cfg(test)]
mod tests {
    use super::{LanguagePreference, detect_system_chinese, locale_is_chinese};

    #[test]
    fn system_language_recognises_chinese_and_english_locales() {
        assert!(locale_is_chinese("zh_CN.UTF-8"));
        assert!(locale_is_chinese("zh-Hans-CN"));
        assert!(locale_is_chinese("zh-Hans"));
        assert!(!locale_is_chinese("en_US.UTF-8"));
        assert!(!locale_is_chinese("en-Latn-US"));
        assert!(!locale_is_chinese(""));
    }

    #[test]
    fn system_locale_file_takes_precedence_over_missing_env() {
        assert!(detect_system_chinese(Some("zh-Hans\n"), None, None));
        assert!(!detect_system_chinese(
            Some("en-Latn-US"),
            Some("zh_CN.UTF-8"),
            None
        ));
        assert!(detect_system_chinese(None, None, Some("zh_CN.UTF-8")));
        assert!(!detect_system_chinese(Some(""), Some(""), Some("")));
    }

    #[test]
    fn preferences_are_persistent_values() {
        assert_eq!(
            LanguagePreference::from_str("zh"),
            LanguagePreference::Chinese
        );
        assert_eq!(
            LanguagePreference::from_str("en"),
            LanguagePreference::English
        );
        assert_eq!(
            LanguagePreference::from_str("other"),
            LanguagePreference::System
        );
        assert_eq!(LanguagePreference::Chinese.as_str(), "zh");
        assert_eq!(LanguagePreference::English.as_str(), "en");
    }
}
