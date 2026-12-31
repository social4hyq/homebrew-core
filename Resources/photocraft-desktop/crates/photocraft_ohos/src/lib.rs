//! OpenHarmony Ability entry point for PhotoCraft desktop.
//!
//! Drives `photocraft_ui_egui::PhotocraftApp` directly on top of
//! `winit-ohos 0.31` + `wgpu 30` + `egui_wgpu::Renderer`, avoiding a fork of
//! `storytold/egui`'s `winit 0.30` runner while keeping the full feature set
//! (`--features heif`, `craft-i18n`, in-window menu bar with Language submenu).

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Instant;

use eframe::egui_wgpu::{self, RenderState, RendererOptions, WgpuConfiguration, WgpuSetup, WgpuSetupCreateNew};
use egui::{Event, Key, Modifiers, MouseWheelSource, PointerButton, Pos2, RawInput, Rect, TouchPhase, Vec2, ViewportCommand};
use photocraft_doc::Document;
use photocraft_engine::Session;
use photocraft_engine::presets::PresetsExt;
use photocraft_ui_egui::window_policy::{self, Backend, TitleBarPref};
use photocraft_ui_egui::{PhotocraftApp, Prefix, Services};
use raw_window_handle::{DisplayHandle, HasDisplayHandle, HasWindowHandle, WindowHandle};
use winit_core::application::ApplicationHandler;
use winit_core::event::{ElementState, Ime, MouseButton, MouseScrollDelta, WindowEvent};
use winit_core::event_loop::{ActiveEventLoop, EventLoopProvider};
use winit_core::keyboard::{Key as WinitKey, NamedKey};
use winit_core::monitor::Fullscreen;
use winit_core::window::{Window, WindowAttributes, WindowId};
use winit_ohos::ability::{OpenHarmonyApp, ability};

/// Safe wrapper around a winit-ohos window handle for `wgpu::Instance::create_surface`.
struct SurfaceWindow(Box<dyn Window>);

impl HasWindowHandle for SurfaceWindow {
    fn window_handle(&self) -> Result<WindowHandle<'_>, raw_window_handle::HandleError> {
        self.0.window_handle()
    }
}

impl HasDisplayHandle for SurfaceWindow {
    fn display_handle(&self) -> Result<DisplayHandle<'_>, raw_window_handle::HandleError> {
        self.0.display_handle()
    }
}

struct GpuState {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    render_state: RenderState,
}

struct PhotocraftOhosApp {
    ohos_app: OpenHarmonyApp,
    window: Option<Arc<SurfaceWindow>>,
    gpu: Option<GpuState>,
    egui_ctx: egui::Context,
    photocraft: Option<Box<PhotocraftApp>>,
    frame: eframe::Frame,
    start_time: Instant,
    raw_input: RawInput,
    modifiers: Modifiers,
    pointer_pos: Pos2,
    pixels_per_point: f32,
}

impl PhotocraftOhosApp {
    fn new(ohos_app: OpenHarmonyApp) -> Self {
        Self {
            ohos_app,
            window: None,
            gpu: None,
            egui_ctx: egui::Context::default(),
            photocraft: None,
            frame: eframe::Frame::_new_kittest(),
            start_time: Instant::now(),
            raw_input: RawInput::default(),
            modifiers: Modifiers::default(),
            pointer_pos: Pos2::ZERO,
            pixels_per_point: 1.0,
        }
    }

    fn config_dir(&self) -> Option<PathBuf> {
        if let Some(dir) = std::env::var_os("PHOTOCRAFT_CONFIG_DIR").filter(|v| !v.is_empty()) {
            return Some(PathBuf::from(dir));
        }
        self.ohos_app.base_path().map(|dir| PathBuf::from(dir).join("photocraft"))
    }

    fn build_services(&self, config_dir: Option<&Path>) -> Services {
        let mut services = Services::default();
        if let Some(dir) = config_dir {
            let _ = std::fs::create_dir_all(dir);
            let opts = photocraft_engine::prefs::store_options(Some(dir));
            services.settings = Some(craft::settings::SettingsStore::open_with(opts));
            let presets_dir = dir.join("Presets");
            let _ = std::fs::create_dir_all(&presets_dir);
            services.preset_store = Some(photocraft_engine::preset_store::open_dir_async(presets_dir));
        }
        services.import = Some(Box::new(|name: &str, bytes: &[u8], opts: &photocraft_io::ImportOptions| {
            photocraft_io::import_with_options(name, bytes, opts)
                .map(|r| (r.document, r.warnings))
                .map_err(|e| e.to_string())
        }));
        services.export = Some(Box::new(|doc: &Document, path: &str, settings: &photocraft_ui_egui::ExportSettings| {
            let opts = settings.io_options();
            photocraft_io::export(doc, path, &opts)
                .map(|r| (r.bytes, r.warnings))
                .map_err(|e| e.to_string())
        }));
        services.write = Some(Box::new(|path: &str, bytes: &[u8]| {
            photocraft_format::atomic_write(Path::new(path), bytes).map_err(|e| e.to_string())
        }));
        services
    }

    fn init_graphics_and_app(&mut self, window: Arc<SurfaceWindow>) {
        let size = window.0.surface_size();
        let width = size.width.max(1);
        let height = size.height.max(1);
        self.pixels_per_point = window.0.scale_factor() as f32;

        // Match gpu_startup.rs Os::Other backend chain: Vulkan -> GL -> CPU.
        let make_instance_desc = || {
            let mut desc = wgpu::InstanceDescriptor::new_without_display_handle();
            desc.backends = wgpu::Backends::VULKAN | wgpu::Backends::GL;
            desc
        };
        let instance = wgpu::Instance::new(make_instance_desc());
        let surface = match instance.create_surface(Arc::clone(&window)) {
            Ok(surface) => surface,
            Err(err) => {
                log::error!("photocraft_ohos: failed to create wgpu surface: {err}");
                return;
            }
        };

        let wgpu_config = WgpuConfiguration {
            wgpu_setup: WgpuSetup::CreateNew(WgpuSetupCreateNew {
                instance_descriptor: make_instance_desc(),
                ..WgpuSetupCreateNew::without_display_handle()
            }),
            ..Default::default()
        };
        let render_state = match pollster::block_on(RenderState::create(
            &wgpu_config,
            &instance,
            Some(&surface),
            RendererOptions::default(),
        )) {
            Ok(rs) => rs,
            Err(err) => {
                log::error!("photocraft_ohos: failed to create egui_wgpu RenderState: {err}");
                return;
            }
        };

        let caps = surface.get_capabilities(&render_state.adapter);
        let format = render_state.target_format;
        let alpha_mode = caps.alpha_modes.first().copied().unwrap_or(wgpu::CompositeAlphaMode::Auto);
        let present_mode = if caps.present_modes.contains(&wgpu::PresentMode::Fifo) {
            wgpu::PresentMode::Fifo
        } else {
            caps.present_modes.first().copied().unwrap_or(wgpu::PresentMode::AutoVsync)
        };
        let config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            format,
            width,
            height,
            present_mode,
            desired_maximum_frame_latency: 2,
            alpha_mode,
            view_formats: vec![],
            color_space: wgpu::SurfaceColorSpace::Auto,
        };
        surface.configure(&render_state.device, &config);

        let config_dir = self.config_dir();
        let saved_prefs = photocraft_engine::prefs::read_saved(config_dir.as_deref());
        // Hide HarmonyOS's native ArkTS title bar and use PhotoCraft's
        // built-in single-row integrated menu bar + window controls.
        let decision = window_policy::decide_for(
            Prefix::new("PHOTOCRAFT"),
            Backend::from_env(),
            TitleBarPref::Integrated,
        );
        let services = self.build_services(config_dir.as_deref());
        let mut session = Session::new();
        if let Some(dir) = config_dir.as_deref() {
            session.presets_mut().tool_presets_folder = Some(dir.join("Presets").join("Tools"));
        }
        let windows = Arc::new(craft::window::system::NoWindows);
        PhotocraftApp::setup_window_with_preferences(
            &self.egui_ctx,
            Default::default(),
            decision,
            config_dir.as_deref(),
            &saved_prefs.prefs.interface,
            windows,
        );
        let mut app = PhotocraftApp::with_context(self.egui_ctx.clone(), session, services);
        app.background_jobs = std::env::var_os("PHOTOCRAFT_INLINE_JOBS").is_none();
        app.set_wgpu(render_state.clone());
        app.start_compositor(&self.egui_ctx);

        self.gpu = Some(GpuState {
            surface,
            config,
            render_state,
        });
        self.photocraft = Some(app);
        self.update_screen_rect(width, height);
    }

    fn update_screen_rect(&mut self, width: u32, height: u32) {
        let ppp = self.pixels_per_point.max(0.5);
        let logical = Vec2::new(width as f32 / ppp, height as f32 / ppp);
        self.raw_input.screen_rect = Some(Rect::from_min_size(Pos2::ZERO, logical));
        self.raw_input.viewports.entry(egui::ViewportId::ROOT).or_default().native_pixels_per_point = Some(ppp);
    }

    fn render_frame(&mut self, event_loop: &dyn ActiveEventLoop) {
        let (maximized, fullscreen) = self
            .window
            .as_ref()
            .map(|w| (w.0.is_maximized(), w.0.fullscreen().is_some()))
            .unwrap_or((false, false));
        let (Some(gpu), Some(app)) = (self.gpu.as_mut(), self.photocraft.as_mut()) else {
            return;
        };
        let frame_texture = match gpu.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(t) | wgpu::CurrentSurfaceTexture::Suboptimal(t) => t,
            wgpu::CurrentSurfaceTexture::Lost | wgpu::CurrentSurfaceTexture::Outdated => {
                gpu.surface.configure(&gpu.render_state.device, &gpu.config);
                return;
            }
            wgpu::CurrentSurfaceTexture::Timeout
            | wgpu::CurrentSurfaceTexture::Occluded
            | wgpu::CurrentSurfaceTexture::Validation => return,
        };

        let mut raw_input = std::mem::take(&mut self.raw_input);
        raw_input.time = Some(self.start_time.elapsed().as_secs_f64());
        let ppp = self.pixels_per_point.max(0.5);
        raw_input.screen_rect = Some(Rect::from_min_size(
            Pos2::ZERO,
            Vec2::new(gpu.config.width as f32 / ppp, gpu.config.height as f32 / ppp),
        ));
        let vp_info = raw_input.viewports.entry(egui::ViewportId::ROOT).or_default();
        vp_info.native_pixels_per_point = Some(ppp);
        vp_info.maximized = Some(maximized);
        vp_info.fullscreen = Some(fullscreen);

        let frame = &mut self.frame;
        let full_output = self.egui_ctx.run_ui(raw_input, |ui| {
            eframe::App::logic(app.as_mut(), ui.ctx(), frame);
            eframe::App::ui(app.as_mut(), ui, frame);
        });

        let paint_jobs = self.egui_ctx.tessellate(full_output.shapes, full_output.pixels_per_point);
        let screen_descriptor = egui_wgpu::ScreenDescriptor {
            size_in_pixels: [gpu.config.width, gpu.config.height],
            pixels_per_point: full_output.pixels_per_point,
        };

        let view = frame_texture.texture.create_view(&wgpu::TextureViewDescriptor::default());
        let mut encoder = gpu.render_state.device.create_command_encoder(&wgpu::CommandEncoderDescriptor {
            label: Some("photocraft-ohos-frame"),
        });

        {
            let mut renderer = gpu.render_state.renderer.write();
            for (id, deltas) in &full_output.textures_delta.set {
                for image_delta in deltas {
                    renderer.update_texture(&gpu.render_state.device, &gpu.render_state.queue, *id, image_delta);
                }
            }
            let user_cmd_bufs = renderer.update_buffers(
                &gpu.render_state.device,
                &gpu.render_state.queue,
                &mut encoder,
                &paint_jobs,
                &screen_descriptor,
            );
            {
                let render_pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("photocraft-ohos-pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: &view,
                        depth_slice: None,
                        resolve_target: None,
                        ops: wgpu::Operations {
                            load: wgpu::LoadOp::Clear(wgpu::Color {
                                r: 0.14,
                                g: 0.14,
                                b: 0.14,
                                a: 1.0,
                            }),
                            store: wgpu::StoreOp::Store,
                        },
                    })],
                    depth_stencil_attachment: None,
                    occlusion_query_set: None,
                    timestamp_writes: None,
                    multiview_mask: None,
                });
                let mut render_pass = render_pass.forget_lifetime();
                renderer.render(&mut render_pass, &paint_jobs, &screen_descriptor);
            }
            for id in &full_output.textures_delta.free {
                renderer.free_texture(id);
            }
            let mut cmds = user_cmd_bufs;
            cmds.push(encoder.finish());
            gpu.render_state.queue.submit(cmds);
        }

        gpu.render_state.queue.present(frame_texture);

        let root_vp = full_output.viewport_output.get(&egui::ViewportId::ROOT);
        let needs_repaint = root_vp.is_some_and(|v| v.repaint_delay.is_zero());
        let commands: Vec<ViewportCommand> = root_vp.map(|v| v.commands.clone()).unwrap_or_default();

        let mut close_requested = false;
        if let Some(window) = &self.window {
            for cmd in commands {
                match cmd {
                    ViewportCommand::StartDrag => {
                        let _ = window.0.drag_window();
                    }
                    ViewportCommand::Minimized(minimized) => {
                        window.0.set_minimized(minimized);
                    }
                    ViewportCommand::Maximized(max) => {
                        window.0.set_maximized(max);
                    }
                    ViewportCommand::Fullscreen(fs) => {
                        window.0.set_fullscreen(if fs {
                            Some(Fullscreen::Borderless(None))
                        } else {
                            None
                        });
                    }
                    ViewportCommand::Title(title) => {
                        window.0.set_title(&title);
                    }
                    ViewportCommand::Close => {
                        close_requested = true;
                    }
                    _ => {}
                }
            }
            if needs_repaint && !close_requested {
                window.0.request_redraw();
            }
        }
        if close_requested {
            if let Some(app) = self.photocraft.as_mut() {
                eframe::App::on_exit(app.as_mut());
            }
            event_loop.exit();
        }
    }

    fn map_key(key: &WinitKey) -> Option<Key> {
        match key {
            WinitKey::Named(named) => match named {
                NamedKey::ArrowDown => Some(Key::ArrowDown),
                NamedKey::ArrowLeft => Some(Key::ArrowLeft),
                NamedKey::ArrowRight => Some(Key::ArrowRight),
                NamedKey::ArrowUp => Some(Key::ArrowUp),
                NamedKey::Escape => Some(Key::Escape),
                NamedKey::Tab => Some(Key::Tab),
                NamedKey::Backspace => Some(Key::Backspace),
                NamedKey::Enter => Some(Key::Enter),
                NamedKey::Insert => Some(Key::Insert),
                NamedKey::Delete => Some(Key::Delete),
                NamedKey::Home => Some(Key::Home),
                NamedKey::End => Some(Key::End),
                NamedKey::PageUp => Some(Key::PageUp),
                NamedKey::PageDown => Some(Key::PageDown),
                NamedKey::F1 => Some(Key::F1),
                NamedKey::F2 => Some(Key::F2),
                NamedKey::F3 => Some(Key::F3),
                NamedKey::F4 => Some(Key::F4),
                NamedKey::F5 => Some(Key::F5),
                NamedKey::F6 => Some(Key::F6),
                NamedKey::F7 => Some(Key::F7),
                NamedKey::F8 => Some(Key::F8),
                NamedKey::F9 => Some(Key::F9),
                NamedKey::F10 => Some(Key::F10),
                NamedKey::F11 => Some(Key::F11),
                NamedKey::F12 => Some(Key::F12),
                _ => None,
            },
            WinitKey::Character(s) => {
                if s.as_str() == " " {
                    Some(Key::Space)
                } else {
                    Key::from_name(s.as_str())
                }
            }
            _ => None,
        }
    }
}

impl ApplicationHandler for PhotocraftOhosApp {
    fn can_create_surfaces(&mut self, event_loop: &dyn ActiveEventLoop) {
        if self.window.is_some() {
            return;
        }
        let attrs = WindowAttributes::default()
            .with_title("PhotoCraft")
            .with_decorations(false);
        match event_loop.create_window(attrs) {
            Ok(window) => {
                let surface_window = Arc::new(SurfaceWindow(window));
                self.init_graphics_and_app(Arc::clone(&surface_window));
                surface_window.0.request_redraw();
                self.window = Some(surface_window);
            }
            Err(err) => {
                log::error!("photocraft_ohos: failed to create window: {err}");
            }
        }
    }

    fn resumed(&mut self, _event_loop: &dyn ActiveEventLoop) {}

    fn window_event(&mut self, event_loop: &dyn ActiveEventLoop, _id: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::CloseRequested => {
                if let Some(app) = self.photocraft.as_mut() {
                    eframe::App::on_exit(app.as_mut());
                }
                event_loop.exit();
            }
            WindowEvent::SurfaceResized(size) => {
                let width = size.width.max(1);
                let height = size.height.max(1);
                if let Some(gpu) = self.gpu.as_mut() {
                    gpu.config.width = width;
                    gpu.config.height = height;
                    gpu.surface.configure(&gpu.render_state.device, &gpu.config);
                }
                self.update_screen_rect(width, height);
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::ScaleFactorChanged { scale_factor, .. } => {
                self.pixels_per_point = scale_factor as f32;
                if let Some(gpu) = self.gpu.as_ref() {
                    let (w, h) = (gpu.config.width, gpu.config.height);
                    self.update_screen_rect(w, h);
                }
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::PointerMoved { position, .. } => {
                let ppp = self.pixels_per_point.max(0.5);
                let pos = Pos2::new(position.x as f32 / ppp, position.y as f32 / ppp);
                self.pointer_pos = pos;
                self.raw_input.events.push(Event::PointerMoved(pos));
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::PointerButton { button, state, position, .. } => {
                let ppp = self.pixels_per_point.max(0.5);
                let pos = Pos2::new(position.x as f32 / ppp, position.y as f32 / ppp);
                self.pointer_pos = pos;
                let egui_button = match button.mouse_button() {
                    Some(MouseButton::Left) => Some(PointerButton::Primary),
                    Some(MouseButton::Right) => Some(PointerButton::Secondary),
                    Some(MouseButton::Middle) => Some(PointerButton::Middle),
                    Some(MouseButton::Back) => Some(PointerButton::Extra1),
                    Some(MouseButton::Forward) => Some(PointerButton::Extra2),
                    _ => Some(PointerButton::Primary),
                };
                if let Some(button) = egui_button {
                    self.raw_input.events.push(Event::PointerButton {
                        pos,
                        button,
                        pressed: state == ElementState::Pressed,
                        modifiers: self.modifiers,
                    });
                }
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::PointerLeft { .. } => {
                self.raw_input.events.push(Event::PointerGone);
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::MouseWheel { delta, .. } => {
                let (delta, unit) = match delta {
                    MouseScrollDelta::LineDelta(x, y) => (Vec2::new(x, y), egui::MouseWheelUnit::Line),
                    MouseScrollDelta::PixelDelta(p) => {
                        let ppp = self.pixels_per_point.max(0.5);
                        (Vec2::new(p.x as f32 / ppp, p.y as f32 / ppp), egui::MouseWheelUnit::Point)
                    }
                    _ => return,
                };
                self.raw_input.events.push(Event::MouseWheel {
                    unit,
                    delta,
                    phase: TouchPhase::Move,
                    source: MouseWheelSource::Unknown,
                    modifiers: self.modifiers,
                });
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::ModifiersChanged(mods) => {
                let state = mods.state();
                self.modifiers = Modifiers {
                    alt: state.alt_key(),
                    ctrl: state.control_key(),
                    shift: state.shift_key(),
                    mac_cmd: false,
                    command: state.control_key(),
                };
            }
            WindowEvent::KeyboardInput { event, .. } => {
                let pressed = event.state == ElementState::Pressed;
                if let Some(key) = Self::map_key(&event.logical_key) {
                    self.raw_input.events.push(Event::Key {
                        key,
                        physical_key: None,
                        pressed,
                        repeat: event.repeat,
                        modifiers: self.modifiers,
                    });
                }
                if pressed && !self.modifiers.ctrl && !self.modifiers.alt
                    && let Some(text) = event.text.as_deref()
                    && !text.is_empty()
                    && text.chars().all(|c| !c.is_control())
                {
                    self.raw_input.events.push(Event::Text(text.to_owned()));
                }
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::Ime(ime) => {
                match ime {
                    Ime::Commit(text) => {
                        self.raw_input.events.push(Event::Ime(egui::ImeEvent::Commit(text)));
                    }
                    Ime::Preedit(text, range) => {
                        let active_range_chars = range.map(|(s, e)| {
                            let start = text.get(..s).map_or(0, |sub| sub.chars().count());
                            let end = text.get(..e).map_or(start, |sub| sub.chars().count());
                            start..end
                        });
                        self.raw_input.events.push(Event::Ime(egui::ImeEvent::Preedit {
                            text,
                            active_range_chars,
                        }));
                    }
                    Ime::Enabled => {
                        self.raw_input.events.push(Event::Ime(egui::ImeEvent::Enabled));
                    }
                    Ime::Disabled => {
                        self.raw_input.events.push(Event::Ime(egui::ImeEvent::Disabled));
                    }
                    _ => {}
                }
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::Focused(focused) => {
                self.raw_input.events.push(Event::WindowFocused(focused));
                if let Some(window) = &self.window {
                    window.0.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => {
                self.render_frame(event_loop);
            }
            _ => {}
        }
    }
}

#[ability]
fn openharmony_app(app: OpenHarmonyApp) {
    ohos_hilog_binding::log::init_once(
        ohos_hilog_binding::log::Config::default()
            .with_max_level(log::LevelFilter::Info)
            .with_tag("PhotoCraftOHOS"),
    );
    log::info!("photocraft_ohos: starting OpenHarmony ability");

    let event_loop = match winit_ohos::EventLoop::from_openharmony_app(app.clone()) {
        Ok(el) => el,
        Err(err) => {
            log::error!("photocraft_ohos: failed to create winit-ohos event loop: {err}");
            return;
        }
    };

    let handler = PhotocraftOhosApp::new(app);
    if let Err(err) = Box::new(event_loop).run_app(Box::new(handler)) {
        log::error!("photocraft_ohos: event loop exited with error: {err}");
    }
}
