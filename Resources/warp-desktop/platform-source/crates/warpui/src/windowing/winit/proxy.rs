use std::collections::VecDeque;
use std::fmt;
use std::sync::Arc;

use parking_lot::Mutex;
use winit::event::{StartCause, WindowEvent};
use winit::event_loop::EventLoopProxy as WinitEventLoopProxy;
use winit::window::WindowId;

/// A minimal event wrapper used by the warpui winit host loop.
///
/// winit 0.31 removed typed user events in favour of `EventLoopProxy::wake_up` and an
/// application-owned queue, so warpui keeps its own queue alongside the winit proxy.
#[derive(Debug)]
pub enum Event<T> {
    NewEvents(StartCause),
    UserEvent(T),
    WindowEvent {
        window_id: WindowId,
        event: WindowEvent,
    },
    LoopExiting,
}

#[derive(Debug)]
pub struct EventLoopClosed<T>(pub T);

impl<T: fmt::Debug> fmt::Display for EventLoopClosed<T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "event loop closed (event: {:?})", self.0)
    }
}

impl<T: fmt::Debug> std::error::Error for EventLoopClosed<T> {}

/// Cloneable proxy that queues events and wakes the winit event loop.
pub struct EventLoopProxy<T> {
    queue: Arc<Mutex<VecDeque<T>>>,
    wake: WinitEventLoopProxy,
}

impl<T> Clone for EventLoopProxy<T> {
    fn clone(&self) -> Self {
        Self {
            queue: self.queue.clone(),
            wake: self.wake.clone(),
        }
    }
}

impl<T> fmt::Debug for EventLoopProxy<T> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("EventLoopProxy")
            .field("pending", &self.queue.lock().len())
            .finish()
    }
}

impl<T> EventLoopProxy<T> {
    pub fn new(wake: WinitEventLoopProxy) -> Self {
        Self {
            queue: Arc::new(Mutex::new(VecDeque::new())),
            wake,
        }
    }

    pub fn send_event(&self, event: T) -> Result<(), EventLoopClosed<T>> {
        self.queue.lock().push_back(event);
        self.wake.wake_up();
        Ok(())
    }

    pub(crate) fn drain_events(&self) -> Vec<T> {
        let mut queue = self.queue.lock();
        queue.drain(..).collect()
    }
}
