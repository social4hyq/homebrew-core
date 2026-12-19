//! OpenHarmony power service: state and events come from the ArkTS platform-state bridge plugin,
//! idle time from GPUI's input tracking, and power-save blockers from the window keep-screen-on API.

use futures::channel::mpsc::UnboundedSender;

use super::PowerEvent;

pub(super) type Assertion = ();

pub(super) fn create_assertion(_blocker_type: &str) -> Option<Assertion> {
    crate::ohos_platform::acquire_wake_lock();
    Some(())
}

pub(super) fn release_assertion(_assertion: Assertion) {
    crate::ohos_platform::release_wake_lock();
}

pub(super) fn screen_locked() -> bool {
    crate::ohos_platform::screen_locked()
}

pub fn system_idle_time() -> u64 {
    gpui_ohos::idle_duration().as_secs()
}

pub fn thermal_state() -> &'static str {
    crate::ohos_platform::thermal_state()
}

pub fn on_battery_power() -> bool {
    crate::ohos_platform::on_battery_power()
}

pub fn animations_disabled() -> bool {
    crate::ohos_platform::animations_disabled()
}

pub fn watch(events: UnboundedSender<PowerEvent>) {
    crate::ohos_platform::watch_power(events);
}

pub fn watch_accessibility_display(changed: UnboundedSender<()>) {
    crate::ohos_platform::watch_accessibility(changed);
}
