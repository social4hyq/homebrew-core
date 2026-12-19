//! Native OHAudio audible bell for OpenHarmony.

use std::ffi::c_void;
use std::time::Duration;

const AUDIOSTREAM_SUCCESS: i32 = 0;
const AUDIOSTREAM_TYPE_RENDERER: i32 = 1;
const AUDIOSTREAM_SAMPLE_S16LE: i32 = 1;
const AUDIOSTREAM_ENCODING_TYPE_RAW: i32 = 0;
const AUDIOSTREAM_LATENCY_MODE_NORMAL: i32 = 0;
const AUDIOSTREAM_USAGE_NOTIFICATION: i32 = 7;

const SAMPLE_RATE: u32 = 48_000;
const TONE_HZ: f32 = 880.0;
const TONE_SAMPLES: usize = (SAMPLE_RATE as usize * 180) / 1000;
const AMPLITUDE: f32 = 0.28;

type WriteDataCallback = Option<
    unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void, i32) -> i32,
>;
type ErrorCallback = Option<unsafe extern "C" fn(*mut c_void, *mut c_void, i32)>;

#[link(name = "ohaudio")]
unsafe extern "C" {
    fn OH_AudioStreamBuilder_Create(builder: *mut *mut c_void, stream_type: i32) -> i32;
    fn OH_AudioStreamBuilder_Destroy(builder: *mut c_void) -> i32;
    fn OH_AudioStreamBuilder_SetSamplingRate(builder: *mut c_void, rate: i32) -> i32;
    fn OH_AudioStreamBuilder_SetChannelCount(builder: *mut c_void, channels: i32) -> i32;
    fn OH_AudioStreamBuilder_SetSampleFormat(builder: *mut c_void, format: i32) -> i32;
    fn OH_AudioStreamBuilder_SetEncodingType(builder: *mut c_void, encoding: i32) -> i32;
    fn OH_AudioStreamBuilder_SetLatencyMode(builder: *mut c_void, mode: i32) -> i32;
    fn OH_AudioStreamBuilder_SetRendererInfo(builder: *mut c_void, usage: i32) -> i32;
    fn OH_AudioStreamBuilder_SetRendererWriteDataCallback(
        builder: *mut c_void,
        callback: WriteDataCallback,
        user_data: *mut c_void,
    ) -> i32;
    fn OH_AudioStreamBuilder_SetRendererErrorCallback(
        builder: *mut c_void,
        callback: ErrorCallback,
        user_data: *mut c_void,
    ) -> i32;
    fn OH_AudioStreamBuilder_GenerateRenderer(
        builder: *mut c_void,
        renderer: *mut *mut c_void,
    ) -> i32;
    fn OH_AudioRenderer_Start(renderer: *mut c_void) -> i32;
    fn OH_AudioRenderer_Stop(renderer: *mut c_void) -> i32;
    fn OH_AudioRenderer_Release(renderer: *mut c_void) -> i32;
}

struct ToneState {
    written: usize,
    logged_first: bool,
}

unsafe extern "C" fn write_data_callback(
    _renderer: *mut c_void,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) -> i32 {
    if audio_data.is_null() || audio_data_size <= 0 {
        return 0;
    }
    let bytes = unsafe {
        std::slice::from_raw_parts_mut(audio_data as *mut u8, audio_data_size as usize)
    };
    let Some(state) = (unsafe { user_data.cast::<ToneState>().as_mut() }) else {
        bytes.fill(0);
        return 0;
    };
    if !state.logged_first {
        state.logged_first = true;
        log::info!(
            "OHOS audible bell write callback: bytes={} sample_rate={}",
            audio_data_size,
            SAMPLE_RATE
        );
    }
    for frame in bytes.chunks_exact_mut(2) {
        let sample = if state.written < TONE_SAMPLES {
            let index = state.written;
            state.written += 1;
            let phase =
                2.0 * std::f32::consts::PI * TONE_HZ * index as f32 / SAMPLE_RATE as f32;
            let fade = (index.min(TONE_SAMPLES - 1 - index) as f32 / 240.0).min(1.0);
            let value = (phase.sin() * AMPLITUDE * fade * i16::MAX as f32) as i16;
            value.to_le_bytes()
        } else {
            state.written = state.written.saturating_add(1);
            [0, 0]
        };
        frame.copy_from_slice(&sample);
    }
    0
}

unsafe extern "C" fn error_callback(
    _renderer: *mut c_void,
    _user_data: *mut c_void,
    error: i32,
) {
    log::warn!("OHOS audible bell renderer error: {error}");
}

/// An OpenHarmony audible bell backed by a short OHAudio renderer stream.
pub(super) struct AudibleBell;

impl AudibleBell {
    pub fn new() -> Self {
        Self
    }

    pub fn ring(&self) -> anyhow::Result<()> {
        let spawned = std::thread::Builder::new()
            .name("ohos-audible-bell".to_owned())
            .spawn(play_bell);
        if let Err(error) = spawned {
            log::warn!("OHOS audible bell thread failed: {error}");
        }
        Ok(())
    }
}

fn play_bell() {
    let mut builder = std::ptr::null_mut();
    let result = unsafe {
        OH_AudioStreamBuilder_Create(&mut builder, AUDIOSTREAM_TYPE_RENDERER)
    };
    if result != AUDIOSTREAM_SUCCESS || builder.is_null() {
        log::warn!("OHOS audible bell builder create failed: {result}");
        return;
    }

    let mut tone = ToneState {
        written: 0,
        logged_first: false,
    };
    let mut renderer = std::ptr::null_mut();
    let setup_result = (|| {
        let calls = [
            ("SetSamplingRate", unsafe {
                OH_AudioStreamBuilder_SetSamplingRate(builder, SAMPLE_RATE as i32)
            }),
            ("SetChannelCount", unsafe {
                OH_AudioStreamBuilder_SetChannelCount(builder, 1)
            }),
            ("SetSampleFormat", unsafe {
                OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE)
            }),
            ("SetEncodingType", unsafe {
                OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW)
            }),
            ("SetLatencyMode", unsafe {
                OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_NORMAL)
            }),
            ("SetRendererInfo", unsafe {
                OH_AudioStreamBuilder_SetRendererInfo(builder, AUDIOSTREAM_USAGE_NOTIFICATION)
            }),
            ("SetRendererWriteDataCallback", unsafe {
                OH_AudioStreamBuilder_SetRendererWriteDataCallback(
                    builder,
                    Some(write_data_callback),
                    (&mut tone as *mut ToneState).cast(),
                )
            }),
            ("SetRendererErrorCallback", unsafe {
                OH_AudioStreamBuilder_SetRendererErrorCallback(
                    builder,
                    Some(error_callback),
                    std::ptr::null_mut(),
                )
            }),
        ];
        for (name, code) in calls {
            if code != AUDIOSTREAM_SUCCESS {
                return Err(format!("{name} failed: {code}"));
            }
        }
        let result =
            unsafe { OH_AudioStreamBuilder_GenerateRenderer(builder, &mut renderer) };
        if result != AUDIOSTREAM_SUCCESS || renderer.is_null() {
            return Err(format!("GenerateRenderer failed: {result}"));
        }
        Ok(())
    })();

    if let Err(error) = setup_result {
        log::warn!("OHOS audible bell setup failed: {error}");
        if !renderer.is_null() {
            unsafe {
                OH_AudioRenderer_Release(renderer);
            }
        }
        unsafe {
            OH_AudioStreamBuilder_Destroy(builder);
        }
        return;
    }

    let start = unsafe { OH_AudioRenderer_Start(renderer) };
    if start != AUDIOSTREAM_SUCCESS {
        log::warn!("OHOS audible bell start failed: {start}");
    } else {
        log::info!("OHOS audible bell renderer started");
        std::thread::sleep(Duration::from_millis(220));
        let stop = unsafe { OH_AudioRenderer_Stop(renderer) };
        if stop != AUDIOSTREAM_SUCCESS {
            log::warn!("OHOS audible bell stop failed: {stop}");
        }
    }
    unsafe {
        OH_AudioRenderer_Release(renderer);
        OH_AudioStreamBuilder_Destroy(builder);
    }
}
