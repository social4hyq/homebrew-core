//! Attention sounds inside the HAP.
//!
//! The app sandbox cannot spawn a player, so the ArkTS side owns playback: it
//! receives the file bytes over the ability bridge and feeds them to an
//! AVPlayer. `sound.rs` keeps the file/fallback logic; this module only carries
//! the bytes across.

use std::path::Path;
use std::sync::OnceLock;
use std::task::{Context, Poll, Wake, Waker};

use openharmony_ability::{
    AsyncBridge, BridgeCallOptions, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

struct AudioPlugin;

impl BridgePlugin for AudioPlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.audio";
}

static BRIDGE: OnceLock<BridgeRuntime> = OnceLock::new();

/// Registers the Rust half of the bridge and keeps the runtime for sound playback.
pub(crate) fn init(app: &OpenHarmonyApp) {
    if let Err(error) = app.register_plugin(AudioPlugin) {
        tracing::warn!("audio bridge plugin: {error}");
    }
    match app.bridge() {
        Ok(bridge) => {
            let _ = BRIDGE.set(bridge);
        }
        Err(error) => tracing::warn!("audio bridge: {error}"),
    }
}

pub(crate) fn play_file(path: &Path) -> Result<(), String> {
    let bytes = std::fs::read(path).map_err(|e| format!("cannot read {}: {e}", path.display()))?;
    let bridge = BRIDGE
        .get()
        .cloned()
        .ok_or_else(|| "the platform audio bridge is not ready".to_owned())?;
    let accepted: bool = block_on(bridge.call_async::<AudioPlugin, _, _>(
        "play",
        bytes,
        BridgeCallOptions::default().with_timeout_ms(10_000),
    ))
    .map_err(|e| e.to_string())?;
    if accepted {
        Ok(())
    } else {
        Err("the platform audio player refused the sound".to_owned())
    }
}

/// A single-future executor: the bridge resolves on the ArkTS callback thread.
pub(crate) fn block_on<F: std::future::Future>(future: F) -> F::Output {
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
