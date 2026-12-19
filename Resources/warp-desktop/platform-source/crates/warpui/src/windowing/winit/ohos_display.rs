//! OpenHarmony display enumeration and logical-coordinate conversion.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicU32, Ordering};
use std::time::{Duration, Instant};

use parking_lot::Mutex;
use pathfinder_geometry::rect::RectF;
use pathfinder_geometry::vector::Vector2F;

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct OhosDisplay {
    pub id: u32,
    pub name: String,
    /// Physical position relative to the primary display's top-left corner, in px.
    pub origin_px: (i32, i32),
    pub width_px: u32,
    pub height_px: u32,
    pub density: f32,
    pub rotation: u32,
    pub is_primary: bool,
}

impl OhosDisplay {
    pub(crate) fn density(&self) -> f32 {
        if self.density.is_finite() && self.density > 0.0 {
            self.density
        } else {
            1.0
        }
    }

    pub(crate) fn logical_origin(&self) -> Vector2F {
        let scale = self.density();
        Vector2F::new(
            self.origin_px.0 as f32 / scale,
            self.origin_px.1 as f32 / scale,
        )
    }

    pub(crate) fn logical_size(&self) -> Vector2F {
        let scale = self.density();
        Vector2F::new(
            self.width_px as f32 / scale,
            self.height_px as f32 / scale,
        )
    }

    pub(crate) fn logical_bounds(&self) -> RectF {
        RectF::new(self.logical_origin(), self.logical_size())
    }

    pub(crate) fn local_physical_to_global_logical(&self, x: i32, y: i32) -> Vector2F {
        let scale = self.density();
        self.logical_origin() + Vector2F::new(x as f32 / scale, y as f32 / scale)
    }

    /// Converts Warp's global logical rectangle into physical pixels relative to this display.
    pub(crate) fn global_logical_to_local_physical(&self, bounds: RectF) -> (i64, i64, i64, i64) {
        let scale = self.density();
        let origin = self.logical_origin();
        let local = bounds.origin() - origin;
        let x = (local.x() * scale).round() as i64;
        let y = (local.y() * scale).round() as i64;
        let width = (bounds.width() * scale).round().max(1.0) as i64;
        let height = (bounds.height() * scale).round().max(1.0) as i64;
        (x, y, width, height)
    }
}

struct DisplayCache {
    generation: u64,
    displays: Vec<OhosDisplay>,
}

static EVENT_GENERATION: AtomicU64 = AtomicU64::new(0);
static LAST_ACTIVE_DISPLAY_ID: AtomicU32 = AtomicU32::new(u32::MAX);
static LISTENERS_INSTALLED: AtomicBool = AtomicBool::new(false);
static CACHE: Mutex<Option<DisplayCache>> = Mutex::new(None);
static EXPECTED_WINDOW_DISPLAYS: Mutex<Option<HashMap<i64, (u32, Instant)>>> = Mutex::new(None);

fn remember_expected_window_display(window_id: i64, display_id: u32) {
    let mut expected = EXPECTED_WINDOW_DISPLAYS.lock();
    expected
        .get_or_insert_with(HashMap::new)
        .insert(window_id, (display_id, Instant::now()));
}

fn take_expected_window_display(window_id: i64, keep_if_recent: bool) -> Option<u32> {
    let mut expected = EXPECTED_WINDOW_DISPLAYS.lock();
    let Some(map) = expected.as_mut() else {
        return None;
    };
    let Some(&(display_id, recorded_at)) = map.get(&window_id) else {
        return None;
    };
    if keep_if_recent && recorded_at.elapsed() < Duration::from_secs(5) {
        Some(display_id)
    } else {
        map.remove(&window_id);
        None
    }
}

fn clear_expected_window_display(window_id: i64) {
    if let Some(map) = EXPECTED_WINDOW_DISPLAYS.lock().as_mut() {
        map.remove(&window_id);
    }
}

pub(crate) fn generation() -> u64 {
    EVENT_GENERATION.load(Ordering::Acquire)
}

pub(crate) fn remember_active_display(id: Option<u32>) {
    if let Some(id) = id {
        LAST_ACTIVE_DISPLAY_ID.store(id, Ordering::Release);
    }
}

fn last_active_display_id() -> Option<u32> {
    let id = LAST_ACTIVE_DISPLAY_ID.load(Ordering::Acquire);
    (id != u32::MAX).then_some(id)
}

unsafe extern "C" fn on_display_event(display_id: u64) {
    EVENT_GENERATION.fetch_add(1, Ordering::AcqRel);
    log::info!("OHOS display manager event for display {display_id}");
    if let Some(app) = super::ohos::openharmony_app() {
        app.create_waker().wake();
    }
}

pub(crate) fn ensure_listeners() {
    if LISTENERS_INSTALLED.swap(true, Ordering::AcqRel) {
        return;
    }
    use ohos_display_sys::*;
    let mut index = 0u32;
    unsafe {
        let result = OH_NativeDisplayManager_RegisterDisplayChangeListener(
            Some(on_display_event),
            &mut index,
        );
        if result != NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK {
            log::warn!("OHOS register display change listener failed: {result}");
        }
        index = 0;
        let result = OH_NativeDisplayManager_RegisterDisplayAddListener(
            Some(on_display_event),
            &mut index,
        );
        if result != NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK {
            log::warn!("OHOS register display add listener failed: {result}");
        }
        index = 0;
        let result = OH_NativeDisplayManager_RegisterDisplayRemoveListener(
            Some(on_display_event),
            &mut index,
        );
        if result != NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK {
            log::warn!("OHOS register display remove listener failed: {result}");
        }
    }
}

fn query_displays() -> Vec<OhosDisplay> {
    use ohos_display_sys::*;

    let mut default_id = 0u64;
    let mut display_list = Vec::new();
    unsafe {
        if OH_NativeDisplayManager_GetDefaultDisplayId(&mut default_id)
            != NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK
        {
            default_id = 0;
        }
        let mut ptr = std::ptr::null_mut();
        if OH_NativeDisplayManager_CreateAllDisplays(&mut ptr)
            == NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK
            && !ptr.is_null()
        {
            let info = &*ptr;
            if info.displaysLength <= 128 && !info.displaysInfo.is_null() {
                let displays =
                    std::slice::from_raw_parts(info.displaysInfo, info.displaysLength as usize);
                for display in displays {
                    if !display.isAlive || display.width <= 0 || display.height <= 0 {
                        continue;
                    }
                    let name_end = display
                        .name
                        .iter()
                        .position(|&c| c == 0)
                        .unwrap_or(display.name.len());
                    let name_bytes: Vec<u8> = display.name[..name_end]
                        .iter()
                        .map(|&c| c as u8)
                        .collect();
                    let name = String::from_utf8_lossy(&name_bytes).into_owned();
                    let mut x = 0i32;
                    let mut y = 0i32;
                    if OH_NativeDisplayManager_GetDisplayPosition(
                        u64::from(display.id),
                        &mut x,
                        &mut y,
                    ) != NativeDisplayManager_ErrorCode_DISPLAY_MANAGER_OK
                    {
                        x = 0;
                        y = 0;
                    }
                    display_list.push(OhosDisplay {
                        id: display.id,
                        name,
                        origin_px: (x, y),
                        width_px: display.width as u32,
                        height_px: display.height as u32,
                        density: display.densityPixels,
                        rotation: display.rotation,
                        is_primary: u64::from(display.id) == default_id,
                    });
                }
            }
            OH_NativeDisplayManager_DestroyAllDisplays(ptr);
        }
    }

    if display_list.is_empty() {
        let mut width = 0i32;
        let mut height = 0i32;
        let mut density = 1.0f32;
        unsafe {
            OH_NativeDisplayManager_GetDefaultDisplayWidth(&mut width);
            OH_NativeDisplayManager_GetDefaultDisplayHeight(&mut height);
            OH_NativeDisplayManager_GetDefaultDisplayDensityPixels(&mut density);
        }
        display_list.push(OhosDisplay {
            id: u32::try_from(default_id).unwrap_or(0),
            name: "Default".to_owned(),
            origin_px: (0, 0),
            width_px: width.max(1) as u32,
            height_px: height.max(1) as u32,
            density: if density.is_finite() && density > 0.0 {
                density
            } else {
                1.0
            },
            rotation: 0,
            is_primary: true,
        });
    }

    display_list.sort_by(|a, b| {
        b.is_primary
            .cmp(&a.is_primary)
            .then_with(|| a.origin_px.1.cmp(&b.origin_px.1))
            .then_with(|| a.origin_px.0.cmp(&b.origin_px.0))
            .then_with(|| a.id.cmp(&b.id))
    });
    if !display_list.iter().any(|display| display.is_primary) {
        if let Some(first) = display_list.first_mut() {
            first.is_primary = true;
        }
    }
    display_list
}

pub(crate) fn snapshot() -> Vec<OhosDisplay> {
    let generation = generation();
    {
        let cache = CACHE.lock();
        if let Some(cache) = cache.as_ref()
            && cache.generation == generation
            && !cache.displays.is_empty()
        {
            return cache.displays.clone();
        }
    }
    let displays = query_displays();
    let mut cache = CACHE.lock();
    *cache = Some(DisplayCache {
        generation,
        displays: displays.clone(),
    });
    displays
}

pub(crate) fn refresh_and_log(reason: &str) -> Vec<OhosDisplay> {
    let displays = snapshot();
    log::info!(
        "OHOS displays ({reason}): count={} details={}",
        displays.len(),
        format_displays(&displays)
    );
    displays
}

fn format_displays(displays: &[OhosDisplay]) -> String {
    displays
        .iter()
        .map(|display| {
            format!(
                "{{id={} primary={} name={:?} origin_px=({},{}) size_px={}x{} density={:.3} rotation={} logical_origin=({:.1},{:.1}) logical_size={:.1}x{:.1}}}",
                display.id,
                display.is_primary,
                display.name,
                display.origin_px.0,
                display.origin_px.1,
                display.width_px,
                display.height_px,
                display.density(),
                display.rotation,
                display.logical_origin().x(),
                display.logical_origin().y(),
                display.logical_size().x(),
                display.logical_size().y(),
            )
        })
        .collect::<Vec<_>>()
        .join(", ")
}

fn primary(displays: &[OhosDisplay]) -> OhosDisplay {
    displays
        .iter()
        .find(|display| display.is_primary)
        .or_else(|| displays.first())
        .cloned()
        .unwrap_or_else(|| OhosDisplay {
            id: 0,
            name: "Default".to_owned(),
            origin_px: (0, 0),
            width_px: 1280,
            height_px: 800,
            density: 1.0,
            rotation: 0,
            is_primary: true,
        })
}

pub(crate) fn resolve_display(displays: &[OhosDisplay], display_id: Option<u32>) -> OhosDisplay {
    display_id
        .and_then(|id| displays.iter().find(|display| display.id == id))
        .cloned()
        .unwrap_or_else(|| primary(displays))
}

pub(crate) fn window_display_id(window: &dyn winit::window::Window) -> Option<u32> {
    use winit_ohos::WindowExtOpenHarmony as _;
    let logical_id = window.id().into_raw() as i64;
    let actual = window.real_window_id().and_then(|real_id| {
        openharmony_ability::window_manager::Window::from_id(real_id)
            .properties()
            .ok()
            .map(|properties| properties.display_id)
    });
    if let Some(actual) = actual {
        if let Some(expected) = take_expected_window_display(logical_id, true) {
            if expected == actual {
                clear_expected_window_display(logical_id);
                return Some(actual);
            }
            // The native move request can resolve just before the WindowManager
            // properties catch up. Prefer the expected target briefly; after that
            // trust the OS value (for example after a user-driven cross-screen drag).
            return Some(expected);
        }
        return Some(actual);
    }
    if let Some(expected) = take_expected_window_display(logical_id, true) {
        return Some(expected);
    }
    window
        .current_monitor()
        .map(|monitor| monitor.native_id() as u32)
}

pub(crate) fn display_for_window(window: &dyn winit::window::Window) -> OhosDisplay {
    let displays = snapshot();
    let display_id = window_display_id(window);
    resolve_display(&displays, display_id)
}

pub(crate) fn active_display(active_id: Option<u32>) -> OhosDisplay {
    let displays = snapshot();
    let remembered = active_id.or_else(last_active_display_id);
    if active_id.is_some() {
        remember_active_display(active_id);
    }
    resolve_display(&displays, remembered)
}

pub(crate) fn bounds_for_display_idx(
    displays: &[OhosDisplay],
    display_idx: crate::DisplayIdx,
) -> Option<RectF> {
    let index = match display_idx {
        crate::DisplayIdx::Primary => 0,
        crate::DisplayIdx::External(index) => index + 1,
    };
    displays.get(index).map(OhosDisplay::logical_bounds)
}

fn overlap_area(a: RectF, b: RectF) -> f32 {
    let left = a.origin().x().max(b.origin().x());
    let top = a.origin().y().max(b.origin().y());
    let right = a.max_x().min(b.max_x());
    let bottom = a.max_y().min(b.max_y());
    if right > left && bottom > top {
        (right - left) * (bottom - top)
    } else {
        0.0
    }
}

pub(crate) fn display_for_bounds(displays: &[OhosDisplay], bounds: RectF) -> Option<OhosDisplay> {
    let mut best: Option<(OhosDisplay, f32)> = None;
    let center = bounds.center();
    for display in displays {
        let logical = display.logical_bounds();
        let overlap = overlap_area(logical, bounds);
        if overlap > 0.0
            && best.as_ref().is_none_or(|(_, best_overlap)| overlap > *best_overlap)
        {
            best = Some((display.clone(), overlap));
        }
    }
    if let Some((display, _)) = best {
        return Some(display);
    }
    let mut nearest: Option<(OhosDisplay, f32)> = None;
    for display in displays {
        let logical = display.logical_bounds();
        let display_center = logical.center();
        let dx = center.x() - display_center.x();
        let dy = center.y() - display_center.y();
        let distance = dx * dx + dy * dy;
        if nearest
            .as_ref()
            .is_none_or(|(_, best_distance)| distance < *best_distance)
        {
            nearest = Some((display.clone(), distance));
        }
    }
    nearest.map(|(display, _)| display)
}

/// Moves/resizes an OHOS window on an explicit display using physical display-local pixels.
pub(crate) fn apply_window_bounds(
    window_id: i64,
    bounds: RectF,
    border: (u32, u32),
) {
    let displays = snapshot();
    let Some(display) = display_for_bounds(&displays, bounds) else {
        log::warn!("OHOS set bounds: no display available for window {window_id}");
        return;
    };
    let (x, y, width, height) = display.global_logical_to_local_physical(bounds);
    let width = width.saturating_add(i64::from(border.0));
    let height = height.saturating_add(i64::from(border.1));
    remember_expected_window_display(window_id, display.id);
    log::info!(
        "OHOS set window {window_id} bounds on display {}: local=({x},{y}) size={width}x{height} logical=({:.1},{:.1},{:.1},{:.1}) border={:?}",
        display.id,
        bounds.origin().x(),
        bounds.origin().y(),
        bounds.width(),
        bounds.height(),
        border,
    );
    super::ohos::spawn_plugin_task("OHOS window bounds", move |app| {
        let client = match winit_ohos::plugins::window::WindowClient::new(&app) {
            Ok(client) => client,
            Err(error) => {
                log::warn!("OHOS set bounds client unavailable: {error}");
                return;
            }
        };
        let request = winit_ohos::plugins::window::WindowDisplayBoundsRequest {
            window_id,
            display_id: i64::from(display.id),
            x,
            y,
            width,
            height,
        };
        match futures::executor::block_on(client.set_bounds_on_display(request)) {
            Ok(()) => log::info!(
                "OHOS set window {window_id} bounds applied on display {}",
                display.id
            ),
            Err(error) => log::warn!(
                "OHOS set window {window_id} bounds on display {} failed: {error}",
                display.id
            ),
        }
    });
}
