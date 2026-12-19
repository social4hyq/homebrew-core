#![cfg(target_env = "ohos")]

use warpui_core::platform::menu::MenuBar;
use warpui_core::AppContext;

use super::app::{AppBackend, AppBuilder};
use super::AsInnerMut;

/// OpenHarmony-specific application configuration.
pub trait AppExt {
    /// Sets the application menu bar constructor function.
    fn set_menu_bar_builder(&mut self, value: impl FnOnce(&mut AppContext) -> MenuBar + 'static);
}

impl AppExt for AppBuilder {
    fn set_menu_bar_builder(&mut self, value: impl FnOnce(&mut AppContext) -> MenuBar + 'static) {
        match self.as_inner_mut() {
            AppBackend::CurrentPlatform(app) => app.set_menu_bar_builder(Box::new(value)),
            AppBackend::Windowless(_) => (),
        }
    }
}

/// Opens the native application menu popup for `window_id` at content-local
/// logical coordinates.
pub fn show_app_menu(window_id: warpui_core::WindowId, x: f64, y: f64) -> bool {
    crate::windowing::winit::ohos::popup_app_menu(window_id, x, y)
}

/// Hides the root window to the OHOS status bar tray.
pub fn hide_app_to_tray() -> bool {
    crate::windowing::winit::ohos::hide_root_window_to_tray()
}

/// Restores the root window from the OHOS status bar tray.
pub fn show_app_from_tray() -> bool {
    crate::windowing::winit::ohos::show_window_from_tray()
}
