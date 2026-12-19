#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
include!("main.rs");

/// Entry point for the OpenHarmony cdylib and the desktop binary.
pub fn run_app() -> anyhow::Result<()> {
    main()
}
