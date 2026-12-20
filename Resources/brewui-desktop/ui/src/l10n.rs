use std::cell::Cell;

const LANGUAGE_PATH: &str = "/data/storage/el2/base/haps/entry/files/brewui-language";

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
}

pub fn initialize() {
    let preference = std::fs::read_to_string(LANGUAGE_PATH)
        .map(|value| LanguagePreference::from_str(&value))
        .unwrap_or_default();
    PREFERENCE.with(|value| value.set(preference));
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
            let locale = std::env::var("LC_ALL")
                .ok()
                .filter(|value| !value.is_empty())
                .or_else(|| std::env::var("LANG").ok())
                .unwrap_or_default();
            if locale_is_chinese(&locale) {
                chinese
            } else {
                english
            }
        }
    }
}

fn locale_is_chinese(locale: &str) -> bool {
    let locale = locale.to_ascii_lowercase();
    locale.starts_with("zh") || locale.contains("chinese")
}

#[cfg(test)]
mod tests {
    use super::{LanguagePreference, locale_is_chinese};

    #[test]
    fn system_language_recognises_chinese_and_english_locales() {
        assert!(locale_is_chinese("zh_CN.UTF-8"));
        assert!(locale_is_chinese("zh-Hans-CN"));
        assert!(!locale_is_chinese("en_US.UTF-8"));
        assert!(!locale_is_chinese(""));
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
