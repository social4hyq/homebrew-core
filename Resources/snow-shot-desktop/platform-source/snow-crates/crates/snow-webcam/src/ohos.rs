use crate::{CameraBackend, CaptureOptions, RawFrame};
use std::ffi::c_char;
use std::ptr::null_mut;
use std::time::{Duration, Instant};

#[repr(C)]
#[derive(Default)]
struct SnowOhosWebcamFrame {
    data: *mut u8,
    size: i32,
    width: i32,
    height: i32,
    stride: i32,
    timestamp_ns: i64,
}

#[repr(C)]
struct SnowOhosWebcam {
    _private: [u8; 0],
}

unsafe extern "C" {
    fn snow_ohos_webcam_now_ns() -> i64;
    fn snow_ohos_webcam_open(error: *mut c_char, error_capacity: usize) -> *mut SnowOhosWebcam;
    fn snow_ohos_webcam_poll(
        stream: *mut SnowOhosWebcam,
        timeout_ms: i64,
        output: *mut SnowOhosWebcamFrame,
        error: *mut c_char,
        error_capacity: usize,
    ) -> i32;
    fn snow_ohos_webcam_frame_free(frame: *mut SnowOhosWebcamFrame);
    fn snow_ohos_webcam_destroy(stream: *mut SnowOhosWebcam);
}

struct OhosCamera {
    raw: *mut SnowOhosWebcam,
    anchor: Instant,
    anchor_ns: i64,
}

// The native handle owns all camera resources and is only accessed by the dedicated webcam
// worker thread.
unsafe impl Send for OhosCamera {}

fn native_error(buffer: &[c_char], fallback: &str) -> String {
    let bytes =
        unsafe { std::slice::from_raw_parts(buffer.as_ptr().cast::<u8>(), buffer.len()) };
    let end = bytes.iter().position(|&byte| byte == 0).unwrap_or(bytes.len());
    let text = String::from_utf8_lossy(&bytes[..end]).trim().to_string();
    if text.is_empty() {
        fallback.to_string()
    } else {
        text
    }
}

pub fn open(_options: CaptureOptions) -> Result<Box<dyn CameraBackend>, String> {
    let mut error = [0 as c_char; 1024];
    let raw = unsafe { snow_ohos_webcam_open(error.as_mut_ptr(), error.len()) };
    if raw.is_null() {
        return Err(native_error(
            &error,
            "The OHOS camera could not be opened.",
        ));
    }
    let anchor_ns = unsafe { snow_ohos_webcam_now_ns() };
    Ok(Box::new(OhosCamera {
        raw,
        anchor: Instant::now(),
        anchor_ns,
    }))
}

impl OhosCamera {
    fn frame_instant(&self, timestamp_ns: i64) -> Instant {
        if self.anchor_ns > 0 && timestamp_ns >= self.anchor_ns {
            let delta = (timestamp_ns - self.anchor_ns) as u64;
            if delta <= 3_600_000_000_000 {
                return self.anchor + Duration::from_nanos(delta);
            }
        }
        Instant::now()
    }
}

impl CameraBackend for OhosCamera {
    fn poll(&mut self, timeout: Duration) -> Result<Option<RawFrame>, String> {
        let timeout_ms = i64::try_from(timeout.as_millis())
            .unwrap_or(1000)
            .clamp(0, 1000);
        let mut frame = SnowOhosWebcamFrame::default();
        let mut error = [0 as c_char; 1024];
        let result = unsafe {
            snow_ohos_webcam_poll(
                self.raw,
                timeout_ms,
                &mut frame,
                error.as_mut_ptr(),
                error.len(),
            )
        };
        let data = if frame.data.is_null() {
            Vec::new()
        } else {
            let length = frame.size.max(0) as usize;
            let copy = if length == 0 {
                Vec::new()
            } else {
                unsafe { std::slice::from_raw_parts(frame.data, length) }.to_vec()
            };
            unsafe { snow_ohos_webcam_frame_free(&mut frame) };
            copy
        };
        match result {
            0 => Ok(None),
            1 => {
                let width = u32::try_from(frame.width).unwrap_or(0);
                let height = u32::try_from(frame.height).unwrap_or(0);
                let stride = usize::try_from(frame.stride).unwrap_or(0);
                if width == 0
                    || height == 0
                    || width > 8192
                    || height > 8192
                    || stride < width as usize * 4
                {
                    return Err("OHOS webcam returned invalid frame dimensions.".into());
                }
                let minimum_length = stride
                    .checked_mul(height as usize - 1)
                    .and_then(|offset| offset.checked_add(width as usize * 4))
                    .unwrap_or(usize::MAX);
                if minimum_length > data.len() {
                    return Err("OHOS webcam returned an incomplete frame buffer.".into());
                }
                Ok(Some(RawFrame {
                    width,
                    height,
                    stride,
                    rgba: data,
                    at: self.frame_instant(frame.timestamp_ns),
                }))
            }
            _ => Err(native_error(&error, "OHOS webcam capture failed.")),
        }
    }
}

impl Drop for OhosCamera {
    fn drop(&mut self) {
        if !self.raw.is_null() {
            unsafe { snow_ohos_webcam_destroy(self.raw) };
            self.raw = null_mut();
        }
    }
}
