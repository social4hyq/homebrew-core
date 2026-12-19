#![cfg(target_env = "ohos")]

/// Hides the root window to the OHOS status bar tray.
pub fn hide_app_to_tray() -> bool {
    crate::windowing::winit::ohos::hide_root_window_to_tray()
}

/// Restores the root window from the OHOS status bar tray.
pub fn show_app_from_tray() -> bool {
    crate::windowing::winit::ohos::show_window_from_tray()
}
