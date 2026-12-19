//! Bridges winit's `ApplicationHandler` API to warpui's existing winit event loop.

#![cfg(target_env = "ohos")]

use std::mem::ManuallyDrop;

use winit::application::ApplicationHandler;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::ActiveEventLoop;
use winit::window::WindowId;

use super::app::CustomEvent;
use super::proxy::{Event, EventLoopProxy};
use super::EventLoop as WarpEventLoop;
use crate::platform::TerminationMode;

pub(super) struct OhosHost {
    inner: ManuallyDrop<WarpEventLoop>,
    proxy: EventLoopProxy<CustomEvent>,
    platform_events: std::sync::mpsc::Receiver<winit_ohos::events::PlatformEvent>,
    initialized: bool,
    last_color_mode: Option<openharmony_ability::ColorMode>,
    last_display_generation: u64,
    ime_fix_wake_deadline: Option<std::time::Instant>,
}

impl OhosHost {
    pub(super) fn new(inner: WarpEventLoop, proxy: EventLoopProxy<CustomEvent>) -> Self {
        super::ohos_display::ensure_listeners();
        Self {
            inner: ManuallyDrop::new(inner),
            proxy,
            platform_events: winit_ohos::events::subscribe(),
            initialized: false,
            last_color_mode: None,
            last_display_generation: super::ohos_display::generation(),
            ime_fix_wake_deadline: None,
        }
    }

    fn check_display_changes(&mut self, event_loop: &dyn ActiveEventLoop) {
        let generation = super::ohos_display::generation();
        if generation == self.last_display_generation {
            return;
        }
        self.last_display_generation = generation;
        super::ohos_display::refresh_and_log("configuration changed");
        self.inner.handle_ohos_screen_changed();
        self.drain_events(event_loop);
    }

    fn notification_response_data(uri: &str) -> Option<String> {
        let parsed = url::Url::parse(uri).ok()?;
        if parsed.scheme() != "warp-ohos" || parsed.host_str() != Some("response") {
            return None;
        }
        if !matches!(parsed.path(), "" | "/") {
            return None;
        }
        let (_, tag) = parsed
            .query_pairs()
            .find(|(key, _)| key == "tag")?;
        (!tag.is_empty()).then(|| tag.into_owned())
    }

    fn drain_platform_events(&mut self, event_loop: &dyn ActiveEventLoop) {
        let mut urls = Vec::new();
        while let Ok(event) = self.platform_events.try_recv() {
            match event {
                winit_ohos::events::PlatformEvent::Want { uri, .. } if !uri.is_empty() => {
                    if let Some(data) = Self::notification_response_data(&uri) {
                        log::info!("OHOS notification response received");
                        super::ohos::show_window_from_tray();
                        self.inner.handle_ohos_notification_click(data);
                    } else {
                        log::info!("OHOS received platform want URI");
                        // OHOS pickers/file-manager hand out `file://docs/<abs-path>`
                        // URIs; normalize them to standard `file:///<abs-path>` so
                        // `url::Url::to_file_path()` can open the file.
                        let normalized = uri
                            .strip_prefix("file://docs/")
                            .map(|path| format!("file:///{path}"))
                            .unwrap_or(uri);
                        urls.push(normalized);
                    }
                }
                _ => {}
            }
        }
        if !urls.is_empty() {
            self.inner.handle_open_urls(urls);
        }
        for action in super::ohos::take_system_actions() {
            match action {
                super::ohos::OhosSystemAction::NewWindow => {
                    self.inner.handle_ohos_new_window();
                }
                super::ohos::OhosSystemAction::Quit => {
                    let _ = self
                        .proxy
                        .send_event(CustomEvent::Terminate(TerminationMode::Cancellable));
                }
                super::ohos::OhosSystemAction::OpenUri(uri) => {
                    self.inner.handle_open_urls(vec![uri]);
                }
                super::ohos::OhosSystemAction::RootAction(action) => {
                    self.inner.handle_ohos_root_action(&action);
                }
                super::ohos::OhosSystemAction::Scroll {
                    raw_window_id,
                    x,
                    y,
                    delta_x,
                    delta_y,
                    precise,
                } => {
                    self.inner.handle_ohos_axis_scroll(
                        raw_window_id,
                        x,
                        y,
                        delta_x,
                        delta_y,
                        precise,
                    );
                }
                super::ohos::OhosSystemAction::Shortcut(portable_text) => {
                    match crate::keymap::Keystroke::parse(&portable_text) {
                        Ok(keystroke) => {
                            self.inner.handle_event(
                                Event::UserEvent(CustomEvent::GlobalShortcutTriggered(keystroke)),
                                event_loop,
                            );
                        }
                        Err(error) => {
                            log::warn!(
                                "OHOS global shortcut '{portable_text}' is invalid: {error}"
                            );
                        }
                    }
                }
                super::ohos::OhosSystemAction::MenuClick { id } => {
                    self.inner.handle_ohos_menu_click(&id);
                }
                super::ohos::OhosSystemAction::MenuOpened { window_id } => {
                    self.inner.handle_ohos_menu_opened(&window_id);
                }
            }
        }
    }

    fn check_system_theme(&mut self, event_loop: &dyn ActiveEventLoop) {
        let Some(app) = super::ohos::openharmony_app() else {
            return;
        };
        let color_mode = app.config().color_mode;
        match self.last_color_mode {
            None => self.last_color_mode = Some(color_mode),
            Some(previous) if previous != color_mode => {
                self.last_color_mode = Some(color_mode);
                log::info!("OHOS system color mode changed: {color_mode:?}");
                self.inner.handle_event(
                    Event::UserEvent(CustomEvent::SystemThemeChanged),
                    event_loop,
                );
            }
            _ => {}
        }
    }

    fn drain_events(&mut self, event_loop: &dyn ActiveEventLoop) {
        for event in self.proxy.drain_events() {
            self.inner.handle_event(Event::UserEvent(event), event_loop);
        }
    }

    fn arm_ime_fix_wakeup(&mut self) {
        let Some(deadline) = super::ohos::next_ime_key_consumption_fix_deadline() else {
            self.ime_fix_wake_deadline = None;
            return;
        };
        if self.ime_fix_wake_deadline == Some(deadline) {
            return;
        }
        self.ime_fix_wake_deadline = Some(deadline);
        let proxy = self.proxy.clone();
        let wait = deadline.saturating_duration_since(std::time::Instant::now());
        let _ = std::thread::Builder::new()
            .name("ohos-ime-fix-wake".to_owned())
            .spawn(move || {
                std::thread::sleep(wait);
                let _ = proxy.send_event(CustomEvent::OhosImeKeyConsumptionFixTick);
            });
    }
}

impl ApplicationHandler for OhosHost {
    fn new_events(&mut self, _event_loop: &dyn ActiveEventLoop, _cause: StartCause) {}

    fn can_create_surfaces(&mut self, event_loop: &dyn ActiveEventLoop) {
        if !self.initialized {
            self.initialized = true;
            self.inner
                .handle_event(Event::NewEvents(StartCause::Init), event_loop);
            super::ohos_display::refresh_and_log("event loop initialized");
        } else {
            self.inner.handle_ohos_surface_created();
        }
        self.drain_events(event_loop);
        self.drain_platform_events(event_loop);
        self.check_display_changes(event_loop);
        super::ohos_accessibility::ensure_provider(0);
    }

    fn destroy_surfaces(&mut self, event_loop: &dyn ActiveEventLoop) {
        self.inner.handle_ohos_destroy_surfaces(event_loop);
    }

    fn window_event(
        &mut self,
        event_loop: &dyn ActiveEventLoop,
        window_id: WindowId,
        event: WindowEvent,
    ) {
        // Keep the accessibility provider attached to the live XComponent for
        // each Warp window and release the registration when a window closes.
        let raw_window_id = window_id.into_raw() as i64;
        super::ohos_accessibility::ensure_provider(raw_window_id);
        if matches!(event, WindowEvent::Destroyed) {
            super::ohos_accessibility::forget_window(raw_window_id);
        }
        if matches!(event, WindowEvent::Focused(true)) {
            let raw_id = window_id.into_raw() as i64;
            // winit-ohos re-enables IME hardware-key consumption whenever it
            // re-attaches the IME after gaining focus. Re-apply our disables
            // on every focus-in so Enter keeps reaching the editor.
            super::ohos::request_ime_key_consumption_fix(
                raw_id,
                std::time::Duration::from_millis(150),
            );
            self.inner.request_ohos_redraw(window_id);
        }
        self.inner.handle_event(
            Event::WindowEvent { window_id, event },
            event_loop,
        );
        self.drain_events(event_loop);
    }

    fn proxy_wake_up(&mut self, event_loop: &dyn ActiveEventLoop) {
        self.drain_platform_events(event_loop);
        self.drain_events(event_loop);
        self.check_display_changes(event_loop);
    }

    fn about_to_wait(&mut self, event_loop: &dyn ActiveEventLoop) {
        self.drain_platform_events(event_loop);
        self.check_system_theme(event_loop);
        self.drain_events(event_loop);
        self.check_display_changes(event_loop);
        self.inner.apply_ohos_ime_key_fixes();
        self.inner.apply_ohos_window_size_fixes();
        self.arm_ime_fix_wakeup();
    }
}
