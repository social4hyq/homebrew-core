//! OpenHarmony webviews over the `ohos.webview` bridge plugin and ArkWeb.
//!
//! Each webview owns an `ohos.node` container FrameNode sized and clipped to the workbench
//! editor area by the `rscode.webview-layout` plugin. The plugin's Web component fills that
//! container; its host page and resource requests are served through a synchronous https
//! intercept handler and page messages arrive through a native JavaScript proxy.

use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex};

use futures::channel::mpsc::UnboundedSender;
use gpui::{App, Bounds, Pixels, Window};
use openharmony_ability::{NodeExt, OpenHarmonyApp};
use openharmony_ability_plugin_webview::{
    WebviewCallbacksBuilder, WebviewCreateRequest, WebviewExt, WebviewHttpsInterceptRequest, WebviewHttpsInterceptResponse, WebviewJavascriptProxyBuilder, WebviewStyle,
};

use super::{MESSAGE_HANDLER, Resources, Webview};

pub type Retained<T> = Rc<T>;

thread_local! {
    static WEBVIEWS: RefCell<HashMap<String, Rc<Resources>>> = RefCell::new(HashMap::new());
}

static NEXT_ID: AtomicU64 = AtomicU64::new(1);

#[derive(Clone)]
pub struct View {
    state: Rc<RefCell<ViewState>>,
}

struct ViewState {
    sender: Sender<Command>,
    bounds: Option<(f64, f64, f64, f64)>,
    visible: bool,
    interactive: bool,
    keyboard: bool,
}

enum Command {
    SetBounds { x: f64, y: f64, width: f64, height: f64, interactive: bool },
    SetVisible(bool),
    Evaluate(String),
    Focus,
    ClearFocus,
    EnableDebugging,
    RegisterProtocols(Vec<String>),
    Remove,
}

impl View {
    fn place(&self, bounds: Bounds<Pixels>) {
        self.place_with(bounds, true);
    }

    fn place_with(&self, bounds: Bounds<Pixels>, interactive: bool) {
        let x = f32::from(bounds.origin.x) as f64;
        let y = f32::from(bounds.origin.y) as f64;
        let width = f32::from(bounds.size.width) as f64;
        let height = f32::from(bounds.size.height) as f64;
        if width <= 0. || height <= 0. {
            self.hide_view();
            return;
        }
        let mut state = self.state.borrow_mut();
        let changed = state.bounds != Some((x, y, width, height)) || !state.visible || state.interactive != interactive;
        state.bounds = Some((x, y, width, height));
        state.visible = true;
        state.interactive = interactive;
        if changed {
            let _ = state.sender.send(Command::SetBounds { x, y, width, height, interactive });
        }
    }

    fn hide_view(&self) {
        let mut state = self.state.borrow_mut();
        if state.visible {
            state.visible = false;
            let _ = state.sender.send(Command::SetVisible(false));
        }
    }

    fn release_keyboard(&self) {
        let mut state = self.state.borrow_mut();
        if state.keyboard {
            state.keyboard = false;
            let _ = state.sender.send(Command::ClearFocus);
        }
    }
}

/// Clips a webview to a region with a frame offset, as notebook output layers and editor insets need.
/// The single ArkUI container cannot mask arbitrary hit rectangles, so only whole-region webviews stay
/// interactive; multi-rect notebook layers remain visible and pass presses to GPUI's cells.
pub struct ClipView {
    view: View,
}

impl ClipView {
    pub fn new(_window: &Window, webview: &Webview) -> Retained<Self> {
        Rc::new(ClipView { view: webview.native.view() })
    }

    pub fn hide(&self) {
        self.view.release_keyboard();
        self.view.hide_view();
    }

    pub fn remove(&self) {
        self.view.release_keyboard();
        self.view.hide_view();
    }

    pub fn place(&self, _webview: &View, _window: &Window, bounds: Bounds<Pixels>, webview_frame: Bounds<Pixels>, hit_rects: Vec<Bounds<Pixels>>, hole: Option<Bounds<Pixels>>, _cx: &mut App) {
        let frame = Bounds::new(bounds.origin + webview_frame.origin, webview_frame.size);
        let interactive = hole.is_none() && hit_rects.len() == 1;
        self.view.place_with(frame, interactive);
    }
}

pub(super) struct Native {
    view: View,
    id: String,
}

impl Native {
    pub(super) fn new(_window: &Window, resources: Rc<Resources>, url: String) -> Self {
        let id = format!("rscode-webview-{}", NEXT_ID.fetch_add(1, Ordering::Relaxed));
        let host_page_protocol = super::webview_url_parts(&url)
            .filter(|(scheme, ..)| *scheme == "https")
            .and_then(|(_, host, _, _)| host.split('.').next().map(str::to_owned));
        let mut protocols: HashSet<String> = host_page_protocol.into_iter().collect();
        protocols.extend(resource_protocols(&resources.roots.borrow()));
        let protocols: Vec<String> = protocols.into_iter().collect();
        WEBVIEWS.with(|views| {
            views.borrow_mut().insert(id.clone(), resources);
        });

        let callback_id = id.clone();
        let callback = WebviewCallbacksBuilder::new(id.clone())
            .on_https_intercept_request(move |request| serve_https(&callback_id, request))
            .build();
        if let Err(error) = callback {
            eprintln!("[webview] OHOS callbacks registration failed: {error}");
        }
        let proxy_id = id.clone();
        let proxy = WebviewJavascriptProxyBuilder::new(id.clone(), MESSAGE_HANDLER)
            .add_method("postMessage", move |_tag, arguments| {
                let text = arguments.first().cloned().unwrap_or_default();
                WEBVIEWS.with(|views| {
                    if let Some(resources) = views.borrow().get(&proxy_id).cloned() {
                        resources.receive(&text);
                    }
                });
            })
            .build();
        if let Err(error) = proxy {
            eprintln!("[webview] OHOS JavaScript proxy registration failed: {error}");
        }

        let (sender, receiver) = mpsc::channel();
        let view = View { state: Rc::new(RefCell::new(ViewState { sender, bounds: None, visible: false, interactive: true, keyboard: false })) };
        let worker_id = id.clone();
        let spawned = crate::ohos_entry::app_handle().map(|app| {
            std::thread::Builder::new()
                .name("ohos-webview".into())
                .spawn(move || worker_main(app, worker_id, url, protocols, receiver))
                .map(|_| ())
                .map_err(|error| eprintln!("[webview] OHOS worker spawn failed: {error}"))
        });
        if spawned.is_none() {
            eprintln!("[webview] OHOS app handle unavailable");
        }
        Native { view, id }
    }

    pub(super) fn view(&self) -> View {
        self.view.clone()
    }

    pub(super) fn hide(&self) {
        self.release_keyboard();
        self.view.hide_view();
    }

    pub(super) fn take_keyboard(&self) {
        let mut state = self.view.state.borrow_mut();
        state.keyboard = true;
        let _ = state.sender.send(Command::Focus);
    }

    pub(super) fn release_keyboard(&self) {
        self.view.release_keyboard();
    }

    pub(super) fn has_keyboard(&self) -> bool {
        self.view.state.borrow().keyboard
    }

    pub(super) fn evaluate(&self, script: &str) {
        let _ = self.view.state.borrow().sender.send(Command::Evaluate(script.to_owned()));
    }

    pub(super) fn open_inspector(&self) {
        let _ = self.view.state.borrow().sender.send(Command::EnableDebugging);
    }

    pub(super) fn update_resource_roots(&self, roots: &[files::Resource]) {
        let protocols: Vec<String> = resource_protocols(roots).into_iter().collect();
        if !protocols.is_empty() {
            let _ = self.view.state.borrow().sender.send(Command::RegisterProtocols(protocols));
        }
    }
}

impl Drop for Native {
    fn drop(&mut self) {
        WEBVIEWS.with(|views| {
            views.borrow_mut().remove(&self.id);
        });
        let _ = self.view.state.borrow().sender.send(Command::Remove);
    }
}

fn encode_authority(authority: &str) -> String {
    let mut encoded = String::new();
    for character in authority.chars() {
        if character.is_ascii_alphanumeric() {
            encoded.push(character);
        } else {
            encoded.push_str(&format!("-{:04x}", u32::from(character)));
        }
    }
    encoded
}

fn resource_protocols(roots: &[files::Resource]) -> HashSet<String> {
    roots.iter().map(|root| format!("{}+{}", root.scheme, encode_authority(&root.authority))).collect()
}

fn serve_https(id: &str, request: WebviewHttpsInterceptRequest) -> WebviewHttpsInterceptResponse {
    let Some((scheme, host, path, query)) = super::webview_url_parts(&request.url) else {
        return WebviewHttpsInterceptResponse::passthrough();
    };
    let Some(resources) = WEBVIEWS.with(|views| views.borrow().get(id).cloned()) else {
        return WebviewHttpsInterceptResponse::passthrough();
    };
    let response: Arc<Mutex<Option<super::Response>>> = Arc::new(Mutex::new(None));
    let slot = response.clone();
    let served = resources.serve(scheme, &host, &path, &query, None, move |answer| {
        *slot.lock().unwrap() = Some(answer);
    });
    if !served {
        return WebviewHttpsInterceptResponse::passthrough();
    }
    let Some((status, headers, body)) = response.lock().unwrap().take() else {
        return WebviewHttpsInterceptResponse { handled: true, status: 404, mime_type: "text/plain".into(), body: Vec::new() };
    };
    let mime_type = headers.iter().find(|(name, _)| name.eq_ignore_ascii_case("content-type")).map(|(_, value)| value.clone()).unwrap_or_else(|| "application/octet-stream".into());
    WebviewHttpsInterceptResponse { handled: true, status, mime_type, body }
}

fn worker_main(app: OpenHarmonyApp, id: String, url: String, protocols: Vec<String>, receiver: mpsc::Receiver<Command>) {
    let client = match app.webview() {
        Ok(client) => client,
        Err(error) => {
            eprintln!("[webview] OHOS webview client unavailable: {error}");
            return;
        }
    };
    let node = match app.node() {
        Ok(node) => node,
        Err(error) => {
            eprintln!("[webview] OHOS node surface unavailable: {error}");
            return;
        }
    };
    let container = match futures::executor::block_on(node.create_container()) {
        Ok(container) => container,
        Err(error) => {
            eprintln!("[webview] OHOS container creation failed: {error}");
            return;
        }
    };
    let _ = futures::executor::block_on(crate::ohos_platform::set_webview_bounds(&app, container, 0., 0., 1., 1., false, true));
    if let Err(error) = futures::executor::block_on(node.mount_into_root(container)) {
        eprintln!("[webview] OHOS container mount failed: {error}");
        let _ = futures::executor::block_on(node.dispose(container));
        return;
    }

    let mut request = WebviewCreateRequest::new(id);
    request.url = Some(url);
    request.parent_handle = Some(container);
    request.style = WebviewStyle { visible: Some(true), ..WebviewStyle::default() };
    request.transparent = Some(true);
    request.dom_storage_access = Some(true);
    request.javascript_enabled = Some(true);
    request.https_intercept_protocol_list = Some(protocols);
    let handle = match futures::executor::block_on(client.create(request)) {
        Ok(handle) => handle,
        Err(error) => {
            eprintln!("[webview] OHOS webview create failed: {error}");
            let _ = futures::executor::block_on(node.dispose(container));
            return;
        }
    };

    let mut bounds: Option<(f64, f64, f64, f64)> = None;
    let mut visible = false;
    let mut interactive = true;
    while let Ok(command) = receiver.recv() {
        match command {
            Command::SetBounds { x, y, width, height, interactive: next_interactive } => {
                bounds = Some((x, y, width, height));
                visible = true;
                interactive = next_interactive;
                let _ = futures::executor::block_on(crate::ohos_platform::set_webview_bounds(&app, container, x, y, width, height, true, interactive));
            }
            Command::SetVisible(false) => {
                visible = false;
                if let Some((x, y, width, height)) = bounds {
                    let _ = futures::executor::block_on(crate::ohos_platform::set_webview_bounds(&app, container, x, y, width, height, false, interactive));
                }
            }
            Command::SetVisible(true) => {
                if let (Some((x, y, width, height)), false) = (bounds, visible) {
                    visible = true;
                    let _ = futures::executor::block_on(crate::ohos_platform::set_webview_bounds(&app, container, x, y, width, height, true, interactive));
                }
            }
            Command::Evaluate(script) => {
                let _ = futures::executor::block_on(handle.evaluate_script(script));
            }
            Command::Focus => {
                let _ = futures::executor::block_on(handle.focus());
            }
            Command::ClearFocus => {
                let _ = futures::executor::block_on(crate::ohos_platform::clear_webview_focus(&app));
            }
            Command::EnableDebugging => {
                let _ = futures::executor::block_on(handle.set_web_debugging_access(true));
            }
            Command::RegisterProtocols(protocols) => {
                let _ = futures::executor::block_on(handle.register_https_intercept(protocols));
            }
            Command::Remove => break,
        }
    }
    let _ = futures::executor::block_on(handle.remove());
    let _ = futures::executor::block_on(node.dispose(container));
}

pub fn supported() -> bool {
    crate::ohos_entry::app_handle().is_some()
}

pub fn place(view: &View, _window: &Window, bounds: Bounds<Pixels>, _cx: &mut App) {
    view.place(bounds);
}

pub fn page_takes_keystroke(_keystroke: &gpui::Keystroke, _window: &Window) -> bool {
    false
}
