//! OpenHarmony Ability entry point for Winc desktop.
//!
//! Launches `winc-app` directly on top of `cpui-render`'s OHOS `OHNativeWindow`
//! presenter and `winit 0.30` bridged onto `winit-ohos`, with zero ArkTS UI chrome
//! and zero runtime dependency on harmonybrew.

use openharmony_ability::OpenHarmonyApp;
use openharmony_ability_derive::ability;

#[ability]
fn main(app: OpenHarmonyApp) {
    ohos_hilog_binding::log::init_once(
        ohos_hilog_binding::log::Config::default()
            .with_max_level(log::LevelFilter::Info)
            .with_tag("WincOhos"),
    );

    // Keep all config/state/cache self-contained inside the app sandbox.
    if let Some(base) = app.base_path() {
        let base_dir = std::path::PathBuf::from(base);
        let data_dir = base_dir.join("winc");
        let _ = std::fs::create_dir_all(&data_dir);
        let _ = std::fs::create_dir_all(data_dir.join("config"));
        let _ = std::fs::create_dir_all(data_dir.join("state"));
        let _ = std::fs::create_dir_all(data_dir.join("cache"));
        unsafe {
            if std::env::var_os("HOME").is_none() {
                std::env::set_var("HOME", &base_dir);
            }
            std::env::set_var("XDG_CONFIG_HOME", data_dir.join("config"));
            std::env::set_var("XDG_DATA_HOME", data_dir.join("state"));
            std::env::set_var("XDG_CACHE_HOME", data_dir.join("cache"));
        }
    }

    winit::platform::ohos::set_openharmony_app(app);
    winc_app::run();
}
