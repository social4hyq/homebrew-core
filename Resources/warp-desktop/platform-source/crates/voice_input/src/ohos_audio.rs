//! Native OHAudio microphone capture for OpenHarmony voice input.

use std::ffi::c_void;

const AUDIOSTREAM_SUCCESS: i32 = 0;
const AUDIOSTREAM_TYPE_CAPTURER: i32 = 2;
const AUDIOSTREAM_SOURCE_TYPE_MIC: i32 = 0;
const AUDIOSTREAM_SAMPLE_S16LE: i32 = 1;
const AUDIOSTREAM_ENCODING_TYPE_RAW: i32 = 0;
const AUDIOSTREAM_LATENCY_MODE_NORMAL: i32 = 0;
const CAPTURE_CHANNELS: usize = 2;

type ReadDataCallback =
    Option<unsafe extern "C" fn(*mut c_void, *mut c_void, *mut c_void, i32)>;
type CapturerErrorCallback = Option<unsafe extern "C" fn(*mut c_void, *mut c_void, i32)>;

#[link(name = "ohaudio")]
unsafe extern "C" {
    fn OH_AudioStreamBuilder_Create(builder: *mut *mut c_void, stream_type: i32) -> i32;
    fn OH_AudioStreamBuilder_Destroy(builder: *mut c_void) -> i32;
    fn OH_AudioStreamBuilder_SetSamplingRate(builder: *mut c_void, rate: i32) -> i32;
    fn OH_AudioStreamBuilder_SetChannelCount(builder: *mut c_void, channels: i32) -> i32;
    fn OH_AudioStreamBuilder_SetSampleFormat(builder: *mut c_void, format: i32) -> i32;
    fn OH_AudioStreamBuilder_SetEncodingType(builder: *mut c_void, encoding: i32) -> i32;
    fn OH_AudioStreamBuilder_SetLatencyMode(builder: *mut c_void, mode: i32) -> i32;
    fn OH_AudioStreamBuilder_SetCapturerInfo(builder: *mut c_void, source: i32) -> i32;
    fn OH_AudioStreamBuilder_SetCapturerReadDataCallback(
        builder: *mut c_void,
        callback: ReadDataCallback,
        user_data: *mut c_void,
    ) -> i32;
    fn OH_AudioStreamBuilder_SetCapturerErrorCallback(
        builder: *mut c_void,
        callback: CapturerErrorCallback,
        user_data: *mut c_void,
    ) -> i32;
    fn OH_AudioStreamBuilder_GenerateCapturer(
        builder: *mut c_void,
        capturer: *mut *mut c_void,
    ) -> i32;
    fn OH_AudioCapturer_Start(capturer: *mut c_void) -> i32;
    fn OH_AudioCapturer_Pause(capturer: *mut c_void) -> i32;
    fn OH_AudioCapturer_Stop(capturer: *mut c_void) -> i32;
    fn OH_AudioCapturer_Release(capturer: *mut c_void) -> i32;
    fn OH_AudioCapturer_GetSamplingRate(capturer: *mut c_void, rate: *mut i32) -> i32;
    fn OH_AudioCapturer_GetCurrentState(capturer: *mut c_void, state: *mut i32) -> i32;
    fn OH_AudioCapturer_GetStreamId(capturer: *mut c_void, stream_id: *mut u32) -> i32;
}

struct EmitCallback {
    callback: Box<dyn FnMut(&[f32]) + Send>,
    channels: usize,
    logged_first: bool,
}
struct ErrorCallback(Box<dyn FnMut(i32) + Send>);

unsafe extern "C" fn read_data_callback(
    _capturer: *mut c_void,
    user_data: *mut c_void,
    audio_data: *mut c_void,
    audio_data_size: i32,
) {
    if user_data.is_null() || audio_data.is_null() || audio_data_size <= 0 {
        return;
    }
    let state = unsafe { &mut *(user_data as *mut EmitCallback) };
    let bytes = unsafe {
        std::slice::from_raw_parts(audio_data as *const u8, audio_data_size as usize)
    };
    let channels = state.channels.max(1);
    let frame_bytes = channels * 2;
    let mut samples = Vec::with_capacity(bytes.len() / frame_bytes);
    for frame in bytes.chunks_exact(frame_bytes) {
        let mut sum = 0i32;
        for sample in frame.chunks_exact(2) {
            sum += i16::from_le_bytes([sample[0], sample[1]]) as i32;
        }
        samples.push(sum as f32 / (32768.0 * channels as f32));
    }
    if !state.logged_first {
        state.logged_first = true;
        log::info!(
            "OHOS voice input first callback: bytes={} samples={}",
            audio_data_size,
            samples.len()
        );
    }
    if !samples.is_empty() {
        (state.callback)(&samples);
    }
}

unsafe extern "C" fn error_callback(
    _capturer: *mut c_void,
    user_data: *mut c_void,
    error: i32,
) {
    if user_data.is_null() {
        return;
    }
    let callback = unsafe { &mut *(user_data as *mut ErrorCallback) };
    (callback.0)(error);
}

pub struct OhosAudioStream {
    builder: *mut c_void,
    capturer: *mut c_void,
    emit_callback: *mut EmitCallback,
    error_callback: *mut ErrorCallback,
    sample_rate: f64,
}

impl OhosAudioStream {
    pub(crate) fn create(
        emit: impl FnMut(&[f32]) + Send + 'static,
        error: impl FnMut(i32) + Send + 'static,
    ) -> Result<Self, String> {
        let emit_callback = Box::into_raw(Box::new(EmitCallback {
            callback: Box::new(emit),
            channels: CAPTURE_CHANNELS,
            logged_first: false,
        }));
        let error_callback = Box::into_raw(Box::new(ErrorCallback(Box::new(error))));

        let mut last_error = String::from("OHAudio capturer creation failed");
        // Voice input prefers 16 kHz/48 kHz; the shared resampler converts the
        // captured rate down to 16 kHz.
        for sample_rate in [48_000, 16_000] {
            match Self::create_with_rate(
                sample_rate,
                emit_callback.cast(),
                error_callback.cast(),
            ) {
                Ok((builder, capturer, actual_rate)) => {
                    return Ok(Self {
                        builder,
                        capturer,
                        emit_callback,
                        error_callback,
                        sample_rate: actual_rate,
                    })
                }
                Err(error) => {
                    last_error = error;
                }
            }
        }

        unsafe {
            drop(Box::from_raw(emit_callback));
            drop(Box::from_raw(error_callback));
        }
        Err(last_error)
    }

    fn create_with_rate(
        requested_rate: i32,
        emit_user_data: *mut c_void,
        error_user_data: *mut c_void,
    ) -> Result<(*mut c_void, *mut c_void, f64), String> {
        let mut builder = std::ptr::null_mut();
        let result = unsafe {
            OH_AudioStreamBuilder_Create(&mut builder, AUDIOSTREAM_TYPE_CAPTURER)
        };
        if result != AUDIOSTREAM_SUCCESS || builder.is_null() {
            return Err(format!("OH_AudioStreamBuilder_Create failed: {result}"));
        }

        let setup_result = (|| {
            for (name, code) in [
                (
                    "SetSamplingRate",
                    unsafe { OH_AudioStreamBuilder_SetSamplingRate(builder, requested_rate) },
                ),
                (
                    "SetChannelCount",
                    unsafe {
                        OH_AudioStreamBuilder_SetChannelCount(builder, CAPTURE_CHANNELS as i32)
                    },
                ),
                (
                    "SetSampleFormat",
                    unsafe {
                        OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE)
                    },
                ),
                (
                    "SetEncodingType",
                    unsafe {
                        OH_AudioStreamBuilder_SetEncodingType(
                            builder,
                            AUDIOSTREAM_ENCODING_TYPE_RAW,
                        )
                    },
                ),
                (
                    "SetLatencyMode",
                    unsafe {
                        OH_AudioStreamBuilder_SetLatencyMode(
                            builder,
                            AUDIOSTREAM_LATENCY_MODE_NORMAL,
                        )
                    },
                ),
                (
                    "SetCapturerInfo",
                    unsafe {
                        OH_AudioStreamBuilder_SetCapturerInfo(
                            builder,
                            AUDIOSTREAM_SOURCE_TYPE_MIC,
                        )
                    },
                ),
                (
                    "SetCapturerErrorCallback",
                    unsafe {
                        OH_AudioStreamBuilder_SetCapturerErrorCallback(
                            builder,
                            Some(error_callback),
                            error_user_data,
                        )
                    },
                ),
                (
                    "SetCapturerReadDataCallback",
                    unsafe {
                        OH_AudioStreamBuilder_SetCapturerReadDataCallback(
                            builder,
                            Some(read_data_callback),
                            emit_user_data,
                        )
                    },
                ),
            ] {
                if code != AUDIOSTREAM_SUCCESS {
                    return Err(format!("OHAudio {name} failed: {code}"));
                }
            }
            Ok(())
        })();
        if let Err(error) = setup_result {
            unsafe {
                OH_AudioStreamBuilder_Destroy(builder);
            }
            return Err(format!("{error} (rate {requested_rate})"));
        }

        let mut capturer = std::ptr::null_mut();
        let result = unsafe { OH_AudioStreamBuilder_GenerateCapturer(builder, &mut capturer) };
        if result != AUDIOSTREAM_SUCCESS || capturer.is_null() {
            unsafe {
                OH_AudioStreamBuilder_Destroy(builder);
            }
            return Err(format!(
                "OH_AudioStreamBuilder_GenerateCapturer failed: {result} (rate {requested_rate})"
            ));
        }

        let mut actual_rate = requested_rate;
        let rate_result = unsafe { OH_AudioCapturer_GetSamplingRate(capturer, &mut actual_rate) };
        let sample_rate = if rate_result == AUDIOSTREAM_SUCCESS && actual_rate > 0 {
            actual_rate as f64
        } else {
            requested_rate as f64
        };
        Ok((builder, capturer, sample_rate))
    }

    pub(crate) fn sample_rate(&self) -> f64 {
        self.sample_rate
    }

    pub(crate) fn start(&self) -> Result<(), String> {
        let result = unsafe { OH_AudioCapturer_Start(self.capturer) };
        if result == AUDIOSTREAM_SUCCESS {
            let mut state = -1;
            let state_result =
                unsafe { OH_AudioCapturer_GetCurrentState(self.capturer, &mut state) };
            let mut stream_id = 0;
            let id_result =
                unsafe { OH_AudioCapturer_GetStreamId(self.capturer, &mut stream_id) };
            log::info!(
                "OHOS voice input started: state={state} (result={state_result}) stream_id={stream_id} (result={id_result})"
            );
            Ok(())
        } else {
            Err(format!("OH_AudioCapturer_Start failed: {result}"))
        }
    }

    pub(crate) fn pause(&self) -> Result<(), String> {
        let result = unsafe { OH_AudioCapturer_Pause(self.capturer) };
        if result == AUDIOSTREAM_SUCCESS {
            Ok(())
        } else {
            Err(format!("OH_AudioCapturer_Pause failed: {result}"))
        }
    }
}

impl Drop for OhosAudioStream {
    fn drop(&mut self) {
        unsafe {
            OH_AudioCapturer_Stop(self.capturer);
            OH_AudioCapturer_Release(self.capturer);
            OH_AudioStreamBuilder_Destroy(self.builder);
            drop(Box::from_raw(self.emit_callback));
            drop(Box::from_raw(self.error_callback));
        }
    }
}
