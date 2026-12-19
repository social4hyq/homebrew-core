use super::ohos_frame::{
    dimensions_match, layout_bounds, packed_layout, valid_display_geometry,
};
use crate::backend::{CaptureBackend, MonitorCapturer};
use crate::error::{CaptureError, CaptureResult};
use crate::frame::{CapturePixelFormat, Frame};
use crate::monitor::MonitorId;
use crate::region::{MonitorGeometry, MonitorLayout};
use crate::window::WindowId;
use crate::CaptureTargetInfo;

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
struct NativeDisplayInfo {
    display_id: u64,
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    virtual_pixel_ratio: f32,
    is_primary: u8,
    reserved: [u8; 3],
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
struct NativeWindowInfo {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Default)]
struct NativeFrame {
    pixel_len: usize,
    width: u32,
    height: u32,
    stride: u32,
    pixel_format: i32,
}

unsafe extern "C" {
    fn snow_capture_ohos_displays(
        output: *mut NativeDisplayInfo,
        capacity: usize,
        out_count: *mut usize,
    ) -> i32;
    fn snow_capture_ohos_capture(
        display_id: u64,
        pixels: *mut u8,
        capacity: usize,
        output: *mut NativeFrame,
    ) -> i32;
    fn snow_capture_ohos_window_info(
        window_id: i32,
        output: *mut NativeWindowInfo,
    ) -> i32;
    fn snow_capture_ohos_window_capture(
        window_id: i32,
        pixels: *mut u8,
        capacity: usize,
        output: *mut NativeFrame,
    ) -> i32;
}

const NATIVE_BUFFER_TOO_SMALL: i32 = -1001;

fn display_error(operation: &str, code: i32) -> CaptureError {
    match code {
        201 => CaptureError::PermissionDenied,
        1400001 => CaptureError::MonitorLost,
        _ => CaptureError::platform(anyhow::anyhow!("{operation} failed with OHOS error {code}")),
    }
}

fn window_error(operation: &str, code: i32) -> CaptureError {
    match code {
        201 => CaptureError::PermissionDenied,
        202 => CaptureError::BackendUnavailable(
            "OHOS window capture requires a system application".into(),
        ),
        1000 | 1300002 => CaptureError::MonitorLost,
        _ => CaptureError::platform(anyhow::anyhow!("{operation} failed with OHOS error {code}")),
    }
}

fn display_infos() -> CaptureResult<Vec<NativeDisplayInfo>> {
    let mut count = 0usize;
    let mut result = unsafe { snow_capture_ohos_displays(std::ptr::null_mut(), 0, &mut count) };
    if result == NATIVE_BUFFER_TOO_SMALL && count > 0 {
        for _ in 0..3 {
            let mut infos = vec![NativeDisplayInfo::default(); count];
            result = unsafe {
                snow_capture_ohos_displays(infos.as_mut_ptr(), infos.len(), &mut count)
            };
            if result == 0 {
                if count > infos.len() {
                    return Err(CaptureError::BufferOverflow);
                }
                infos.truncate(count);
                if infos.is_empty() {
                    return Err(CaptureError::NoPrimaryMonitor);
                }
                if infos.iter().any(|info| {
                    !valid_display_geometry(info.width, info.height, info.virtual_pixel_ratio)
                }) {
                    return Err(CaptureError::platform(anyhow::anyhow!(
                        "OHOS display enumeration returned invalid geometry"
                    )));
                }
                return Ok(infos);
            }
            if result != NATIVE_BUFFER_TOO_SMALL || count == 0 {
                break;
            }
        }
    } else if result == 0 {
        return Err(CaptureError::NoPrimaryMonitor);
    }
    Err(display_error("OHOS display enumeration", result))
}

fn monitor(info: &NativeDisplayInfo) -> MonitorId {
    MonitorId::from_parts(
        0,
        info.display_id,
        info.display_id as isize,
        format!("display:{}", info.display_id),
        info.is_primary != 0,
    )
}

fn geometry(info: &NativeDisplayInfo) -> MonitorGeometry {
    MonitorGeometry {
        monitor: monitor(info),
        x: info.x,
        y: info.y,
        width: info.width,
        height: info.height,
    }
}

pub(crate) fn layout(selected: Option<&[MonitorId]>) -> CaptureResult<MonitorLayout> {
    let displays = display_infos()?;
    let monitors: Vec<_> = displays
        .iter()
        .filter(|info| {
            selected.is_none_or(|ids| {
                ids.iter()
                    .any(|id| id.raw_handle() == info.display_id as isize)
            })
        })
        .map(geometry)
        .collect();
    let bounds: Vec<_> = monitors
        .iter()
        .map(|monitor| (monitor.x, monitor.y, monitor.width, monitor.height))
        .collect();
    let (virtual_left, virtual_top, virtual_width, virtual_height) = layout_bounds(&bounds)?;
    Ok(MonitorLayout {
        monitors,
        virtual_left,
        virtual_top,
        virtual_width,
        virtual_height,
    })
}

fn window_info(window_id: i32) -> CaptureResult<NativeWindowInfo> {
    let mut info = NativeWindowInfo::default();
    let result = unsafe { snow_capture_ohos_window_info(window_id, &mut info) };
    if result != 0 {
        return Err(window_error("OHOS window inspection", result));
    }
    if info.width == 0
        || info.height == 0
        || info.width > i32::MAX as u32
        || info.height > i32::MAX as u32
    {
        return Err(CaptureError::InvalidTarget(format!("ohos:{window_id}")));
    }
    Ok(info)
}

pub(crate) struct OhosBackend;

impl CaptureBackend for OhosBackend {
    fn enumerate_monitors(&self) -> CaptureResult<Vec<MonitorId>> {
        Ok(display_infos()?.iter().map(monitor).collect())
    }

    fn primary_monitor(&self) -> CaptureResult<MonitorId> {
        display_infos()?
            .iter()
            .find(|info| info.is_primary != 0)
            .map(monitor)
            .ok_or(CaptureError::NoPrimaryMonitor)
    }

    fn monitor_layout(&self) -> CaptureResult<MonitorLayout> {
        layout(None)
    }

    fn inspect_window(&self, window: &WindowId) -> CaptureResult<CaptureTargetInfo> {
        let window_id = window.ohos_id()?;
        let info = window_info(window_id)?;
        Ok(CaptureTargetInfo {
            origin_x: info.x,
            origin_y: info.y,
            width: info.width,
            height: info.height,
        })
    }

    fn create_monitor_capturer(
        &self,
        monitor: &MonitorId,
    ) -> CaptureResult<Box<dyn MonitorCapturer>> {
        let info = display_infos()?
            .into_iter()
            .find(|info| info.display_id as isize == monitor.raw_handle())
            .ok_or(CaptureError::MonitorLost)?;
        Ok(Box::new(OhosCapturer {
            target: OhosTarget::Display {
                display_id: info.display_id,
            },
            width: info.width,
            height: info.height,
            output_format: CapturePixelFormat::Rgba8,
        }))
    }

    fn create_window_capturer(
        &self,
        window: &WindowId,
    ) -> CaptureResult<Box<dyn MonitorCapturer>> {
        let window_id = window.ohos_id()?;
        let info = window_info(window_id)?;
        Ok(Box::new(OhosCapturer {
            target: OhosTarget::Window { window_id },
            width: info.width,
            height: info.height,
            output_format: CapturePixelFormat::Rgba8,
        }))
    }
}

#[derive(Clone, Copy)]
enum OhosTarget {
    Display { display_id: u64 },
    Window { window_id: i32 },
}

impl OhosTarget {
    fn operation(self) -> &'static str {
        match self {
            Self::Display { .. } => "OHOS display capture",
            Self::Window { .. } => "OHOS window capture",
        }
    }

    fn error(self, operation: &str, code: i32) -> CaptureError {
        match self {
            Self::Display { .. } => display_error(operation, code),
            Self::Window { .. } => window_error(operation, code),
        }
    }

    unsafe fn capture(
        self,
        pixels: *mut u8,
        capacity: usize,
        output: *mut NativeFrame,
    ) -> i32 {
        match self {
            Self::Display { display_id } => unsafe {
                snow_capture_ohos_capture(display_id, pixels, capacity, output)
            },
            Self::Window { window_id } => unsafe {
                snow_capture_ohos_window_capture(window_id, pixels, capacity, output)
            },
        }
    }
}

struct OhosCapturer {
    target: OhosTarget,
    width: u32,
    height: u32,
    output_format: CapturePixelFormat,
}

impl MonitorCapturer for OhosCapturer {
    fn set_output_pixel_format(&mut self, format: CapturePixelFormat) -> CaptureResult<()> {
        self.output_format = format;
        Ok(())
    }

    fn capture(&mut self, reuse: Option<Frame>) -> CaptureResult<Frame> {
        let mut frame = reuse.unwrap_or_else(Frame::empty);
        frame.prepare_for_overwrite(self.width, self.height, self.output_format)?;

        let operation = self.target.operation();
        let mut attempts = 0u8;
        loop {
            let mut native = NativeFrame::default();
            let result = unsafe {
                self.target.capture(
                    frame.as_mut_bytes().as_mut_ptr(),
                    frame.as_mut_bytes().len(),
                    &mut native,
                )
            };
            if result == 0 {
                packed_layout(native.width, native.height, native.stride, native.pixel_len)?;
                if !dimensions_match(
                    (frame.width(), frame.height()),
                    (native.width, native.height),
                ) {
                    if attempts >= 2 {
                        return Err(CaptureError::platform(anyhow::anyhow!(
                            "{operation} geometry changed during capture"
                        )));
                    }
                    frame.prepare_for_overwrite(
                        native.width,
                        native.height,
                        self.output_format,
                    )?;
                    attempts += 1;
                    continue;
                }
                self.width = native.width;
                self.height = native.height;
                let native_format = match native.pixel_format {
                    3 => CapturePixelFormat::Rgba8,
                    4 => CapturePixelFormat::Bgra8,
                    format => {
                        return Err(CaptureError::UnsupportedFormat(format!(
                            "OHOS pixel format {format}"
                        )));
                    }
                };
                if native_format != self.output_format {
                    snow_media::convert::swap_red_blue(frame.as_mut_bytes());
                }
                return Ok(frame);
            }
            if result == NATIVE_BUFFER_TOO_SMALL {
                if attempts >= 2 {
                    return Err(CaptureError::BufferOverflow);
                }
                let packed_len =
                    packed_layout(native.width, native.height, native.stride, native.pixel_len)?;
                frame.prepare_for_overwrite(native.width, native.height, self.output_format)?;
                if frame.as_mut_bytes().len() < packed_len {
                    return Err(CaptureError::BufferOverflow);
                }
                attempts += 1;
                continue;
            }
            return Err(self.target.error(operation, result));
        }
    }
}
