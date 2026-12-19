//! App icon badge inside the HAP.
//!
//! The sandbox cannot reach the system notification service directly, so the
//! ArkTS side owns `notificationManager.setBadgeNumber`. `setBadge` runs on the
//! UI thread; updates go through a worker that coalesces rapid calls, keeping
//! the last text, so setting a badge never blocks rendering.

use std::sync::{mpsc, Mutex, OnceLock};
use std::task::{Context, Poll, Wake, Waker};

use openharmony_ability::{
    AsyncBridge, BridgeCallOptions, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

struct BadgePlugin;

impl BridgePlugin for BadgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.badge";
}

static BRIDGE: OnceLock<BridgeRuntime> = OnceLock::new();
static QUEUE: OnceLock<Mutex<mpsc::Sender<Option<String>>>> = OnceLock::new();

/// Registers the Rust half of the bridge and starts the update worker.
pub(crate) fn init(app: &OpenHarmonyApp) {
    if let Err(error) = app.register_plugin(BadgePlugin) {
        tracing::warn!("badge bridge plugin: {error}");
    }
    match app.bridge() {
        Ok(bridge) => {
            let _ = BRIDGE.set(bridge);
        }
        Err(error) => {
            tracing::warn!("badge bridge: {error}");
            return;
        }
    }
    let (tx, rx) = mpsc::channel::<Option<String>>();
    if QUEUE.set(Mutex::new(tx)).is_err() {
        return;
    }
    if let Err(error) = std::thread::Builder::new().name("ohos-badge".into()).spawn(move || {
        while let Ok(first) = rx.recv() {
            let mut latest = first;
            while let Ok(next) = rx.try_recv() {
                latest = next;
            }
            let Some(bridge) = BRIDGE.get().cloned() else {
                continue;
            };
            let text = latest.unwrap_or_default();
            let result = block_on(bridge.call_async::<BadgePlugin, _, bool>(
                "set",
                text,
                BridgeCallOptions::default().with_timeout_ms(5_000),
            ));
            if let Err(error) = result {
                tracing::warn!("OHOS app badge: {error}");
            }
        }
    }) {
        tracing::warn!("cannot start the OHOS badge thread: {error}");
    }
}

/// Shows `text` on the app icon; `None` or blank clears it. Non-blocking.
pub(crate) fn set(text: Option<&str>) {
    let Some(queue) = QUEUE.get() else { return };
    if let Ok(tx) = queue.lock() {
        let _ = tx.send(text.map(str::to_owned));
    }
}

/// A single-future executor: the bridge resolves on the ArkTS callback thread.
fn block_on<F: std::future::Future>(future: F) -> F::Output {
    struct ThreadWake(std::thread::Thread);

    impl Wake for ThreadWake {
        fn wake(self: std::sync::Arc<Self>) {
            self.0.unpark();
        }

        fn wake_by_ref(self: &std::sync::Arc<Self>) {
            self.0.unpark();
        }
    }

    let waker = Waker::from(std::sync::Arc::new(ThreadWake(std::thread::current())));
    let mut cx = Context::from_waker(&waker);
    let mut future = std::pin::pin!(future);
    loop {
        match future.as_mut().poll(&mut cx) {
            Poll::Ready(value) => return value,
            Poll::Pending => std::thread::park(),
        }
    }
}
