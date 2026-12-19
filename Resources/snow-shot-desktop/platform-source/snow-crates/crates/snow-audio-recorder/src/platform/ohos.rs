use crate::{
    AudioControlHandle, AudioFormat, AudioSourceStatus,
    backend::{AudioBackend, AudioRecorderEngine, EngineEvent},
    control::source_index,
    device::{AudioDeviceInfo, DeviceFlow, DeviceSelector},
    error::{AudioError, AudioResult},
    packet::{AudioEvent, AudioPacket, AudioPacketMetadata, AudioSourceKind},
    session::{AudioStreamConfig, SourceConfig},
};
use snow_core::cancellation::CancellationToken;
use snow_core::timestamp::{StreamTimestamp, TickFormat};
use std::ptr::null_mut;
use std::time::{Duration, Instant};

const SOURCE_SYSTEM: i32 = 0;
const SOURCE_MICROPHONE: i32 = 1;

const CREATE_OK: i32 = 0;
const CREATE_PERMISSION_DENIED: i32 = 1;
const CREATE_INVALID_CONFIG: i32 = 3;

const EVENT_PACKET: i32 = 1;
const EVENT_READY: i32 = 2;
const EVENT_PERMISSION_DENIED: i32 = 3;
const EVENT_UNAVAILABLE: i32 = 4;

const MAX_DRAIN_WAIT: Duration = Duration::from_millis(120);

#[repr(C)]
struct SnowOhosAudioEvent {
    kind: i32,
    data: *mut u8,
    data_size: i32,
    frames: i32,
    sample_rate: i32,
    channels: i32,
    timestamp_ns: i64,
}

impl Default for SnowOhosAudioEvent {
    fn default() -> Self {
        Self {
            kind: 0,
            data: null_mut(),
            data_size: 0,
            frames: 0,
            sample_rate: 0,
            channels: 0,
            timestamp_ns: 0,
        }
    }
}

#[repr(C)]
struct SnowOhosAudioStream {
    _private: [u8; 0],
}

unsafe extern "C" {
    fn snow_ohos_audio_now_ns() -> i64;
    fn snow_ohos_audio_create(
        kind: i32,
        sample_rate: i32,
        channels: i32,
        output: *mut *mut SnowOhosAudioStream,
        error_code: *mut i32,
    ) -> i32;
    fn snow_ohos_audio_next_event(
        stream: *mut SnowOhosAudioStream,
        event: *mut SnowOhosAudioEvent,
        timeout_ms: i32,
    ) -> i32;
    fn snow_ohos_audio_event_free(event: *mut SnowOhosAudioEvent);
    fn snow_ohos_audio_stop(stream: *mut SnowOhosAudioStream);
    fn snow_ohos_audio_destroy(stream: *mut SnowOhosAudioStream);
}

enum OhosEvent {
    Packet(AudioEvent),
    Ready,
    None,
}

struct OhosStream {
    raw: *mut SnowOhosAudioStream,
    anchor_rust: Instant,
    anchor_ns: i64,
    sequence: u64,
    discontinuity: bool,
}

// The native stream owns a callback queue protected by a mutex; all access happens
// through the C bridge from the dedicated audio worker.
unsafe impl Send for OhosStream {}

impl OhosStream {
    fn start(kind: i32, format: AudioFormat) -> AudioResult<Self> {
        format.validate()?;
        let mut raw: *mut SnowOhosAudioStream = null_mut();
        let mut error_code = 0i32;
        let result = unsafe {
            snow_ohos_audio_create(
                kind,
                format.sample_rate as i32,
                format.channels as i32,
                &mut raw,
                &mut error_code,
            )
        };
        if result != CREATE_OK || raw.is_null() {
            return Err(match result {
                CREATE_PERMISSION_DENIED => AudioError::AccessDenied,
                CREATE_INVALID_CONFIG => {
                    AudioError::InvalidConfig("OHOS audio stream configuration is unsupported".into())
                }
                _ => AudioError::BackendUnavailable(format!(
                    "OHOS audio capture failed to start (code {result}, detail {error_code})"
                )),
            });
        }
        Ok(Self {
            raw,
            anchor_rust: Instant::now(),
            anchor_ns: unsafe { snow_ohos_audio_now_ns() },
            sequence: 0,
            discontinuity: true,
        })
    }

    fn next_event(&mut self, source: AudioSourceKind) -> AudioResult<OhosEvent> {
        let mut event = SnowOhosAudioEvent::default();
        let got = unsafe { snow_ohos_audio_next_event(self.raw, &mut event, 0) };
        if got == 0 {
            return Ok(OhosEvent::None);
        }
        let result = self.convert_event(source, &mut event);
        unsafe { snow_ohos_audio_event_free(&mut event) };
        result
    }

    fn convert_event(
        &mut self,
        source: AudioSourceKind,
        event: &mut SnowOhosAudioEvent,
    ) -> AudioResult<OhosEvent> {
        match event.kind {
            EVENT_PACKET => {
                if event.data.is_null() || event.data_size < 0 {
                    return Err(AudioError::BackendUnavailable(
                        "OHOS audio returned an invalid packet".into(),
                    ));
                }
                let byte_len = event.data_size as usize;
                let bytes = unsafe { std::slice::from_raw_parts(event.data.cast_const(), byte_len) };
                let mut data = Vec::with_capacity(byte_len / 2);
                for chunk in bytes.chunks_exact(2) {
                    data.push(i16::from_le_bytes([chunk[0], chunk[1]]));
                }
                let channels = u16::try_from(event.channels.max(1))
                    .map_err(|_| AudioError::BackendUnavailable("invalid audio channels".into()))?;
                let sample_rate = u32::try_from(event.sample_rate.max(1)).map_err(|_| {
                    AudioError::BackendUnavailable("invalid audio sample rate".into())
                })?;
                let frames = (data.len() / usize::from(channels)) as u32;
                if frames == 0 {
                    return Ok(OhosEvent::None);
                }
                data.truncate(frames as usize * usize::from(channels));
                let delta = event
                    .timestamp_ns
                    .saturating_sub(self.anchor_ns)
                    .max(0) as u64;
                let end_instant = self
                    .anchor_rust
                    .checked_add(Duration::from_nanos(delta))
                    .unwrap_or_else(Instant::now);
                self.sequence = self.sequence.wrapping_add(1);
                let discontinuity = std::mem::take(&mut self.discontinuity);
                Ok(OhosEvent::Packet(AudioEvent::Packet(AudioPacket {
                    source,
                    format: AudioFormat::new(sample_rate, channels),
                    frames,
                    data,
                    metadata: AudioPacketMetadata {
                        sequence: self.sequence,
                        discontinuity,
                        capture_time_estimated: false,
                        stream_timestamp: Some(StreamTimestamp {
                            instant: end_instant,
                            raw_os_ticks: None,
                            tick_format: TickFormat::Hns100,
                        }),
                        ..Default::default()
                    },
                })))
            }
            EVENT_READY => Ok(OhosEvent::Ready),
            EVENT_PERMISSION_DENIED => Err(AudioError::AccessDenied),
            EVENT_UNAVAILABLE => Err(AudioError::DeviceUnavailable(
                "OHOS audio source is unavailable".into(),
            )),
            _ => Ok(OhosEvent::None),
        }
    }
}

impl Drop for OhosStream {
    fn drop(&mut self) {
        unsafe {
            snow_ohos_audio_stop(self.raw);
            snow_ohos_audio_destroy(self.raw);
        }
        self.raw = null_mut();
    }
}

pub(crate) struct OhosAudioBackend;

impl AudioBackend for OhosAudioBackend {
    fn enumerate_devices(&self, flow: DeviceFlow) -> AudioResult<Vec<AudioDeviceInfo>> {
        let (id, name) = match flow {
            DeviceFlow::Render => ("ohos:system", "System audio"),
            DeviceFlow::Capture => ("ohos:microphone", "Default microphone"),
        };
        Ok(vec![AudioDeviceInfo {
            id: id.into(),
            name: name.into(),
            is_default: true,
            is_active: true,
            flow,
        }])
    }

    fn create_engine(
        &self,
        config: AudioStreamConfig,
    ) -> AudioResult<Box<dyn AudioRecorderEngine>> {
        Self::create_engine_impl(config, None)
    }

    fn create_engine_with_controls(
        &self,
        config: AudioStreamConfig,
        control: &AudioControlHandle,
    ) -> AudioResult<Box<dyn AudioRecorderEngine>> {
        let cancellation = config.cancellation.clone();
        Self::create_engine_impl(config, Some(control)).inspect_err(|_| {
            if cancellation.commit(|| control.mark_stopped()).is_err() {
                control.mark_stopped();
            }
        })
    }
}

impl OhosAudioBackend {
    fn create_engine_impl(
        config: AudioStreamConfig,
        control: Option<&AudioControlHandle>,
    ) -> AudioResult<Box<dyn AudioRecorderEngine>> {
        config.validate()?;
        if config.system.enabled && !matches!(config.system.device, DeviceSelector::DefaultRender) {
            return Err(AudioError::InvalidConfig(
                "OHOS system audio uses desktop playback, not a render device".into(),
            ));
        }
        if config.microphone.enabled
            && !matches!(config.microphone.device, DeviceSelector::DefaultCapture)
        {
            return Err(AudioError::InvalidConfig(
                "OHOS microphone device selection is unavailable".into(),
            ));
        }
        let mut source_states = [AudioSourceStatus::Disabled; 2];
        let system = start_source(
            AudioSourceKind::System,
            &config.system,
            &config.cancellation,
            control,
            &mut source_states[0],
            || OhosStream::start(SOURCE_SYSTEM, config.system.output_format),
        )?;
        if config.cancellation.is_canceled() {
            return Err(AudioError::Canceled);
        }
        let microphone = start_source(
            AudioSourceKind::Microphone,
            &config.microphone,
            &config.cancellation,
            control,
            &mut source_states[1],
            || OhosStream::start(SOURCE_MICROPHONE, config.microphone.output_format),
        )?;
        if config.cancellation.is_canceled() {
            return Err(AudioError::Canceled);
        }
        if system.is_none() && microphone.is_none() {
            return Err(AudioError::DeviceUnavailable(
                "no audio source started".into(),
            ));
        }
        Ok(Box::new(Engine {
            config,
            sources: [system, microphone],
            source_states,
        }))
    }
}

fn start_source(
    source: AudioSourceKind,
    config: &SourceConfig,
    cancellation: &CancellationToken,
    control: Option<&AudioControlHandle>,
    status: &mut AudioSourceStatus,
    start: impl FnOnce() -> AudioResult<OhosStream>,
) -> AudioResult<Option<OhosStream>> {
    let result = if !config.enabled {
        *status = AudioSourceStatus::Disabled;
        Ok(None)
    } else {
        match start() {
            Ok(stream) => {
                *status = if source == AudioSourceKind::System {
                    AudioSourceStatus::Starting
                } else {
                    AudioSourceStatus::Ready
                };
                Ok(Some(stream))
            }
            Err(error) => {
                *status = if matches!(error, AudioError::AccessDenied) {
                    AudioSourceStatus::PermissionDenied
                } else {
                    AudioSourceStatus::Unavailable
                };
                if config.required {
                    Err(error)
                } else {
                    Ok(None)
                }
            }
        }
    };
    if cancellation
        .commit(|| {
            if let Some(control) = control {
                control.set_source_status(source, *status);
            }
        })
        .is_err()
    {
        *status = AudioSourceStatus::Stopped;
        return Err(AudioError::Canceled);
    }
    result
}

struct Engine {
    config: AudioStreamConfig,
    sources: [Option<OhosStream>; 2],
    source_states: [AudioSourceStatus; 2],
}

impl Engine {
    fn drain_source(
        &mut self,
        source: AudioSourceKind,
        events: &mut Vec<AudioEvent>,
        last_end: &mut Option<Instant>,
    ) {
        let index = source_index(source);
        loop {
            let step = match self.sources[index].as_mut() {
                Some(stream) => stream.next_event(source),
                None => return,
            };
            match step {
                Ok(OhosEvent::Packet(event)) => {
                    if let AudioEvent::Packet(packet) = &event {
                        if let Some(stamp) = &packet.metadata.stream_timestamp {
                            *last_end = Some(stamp.instant);
                        }
                    }
                    events.push(event);
                }
                Ok(OhosEvent::Ready) => {
                    self.source_states[index] = AudioSourceStatus::Ready;
                }
                Ok(OhosEvent::None) => return,
                Err(error) => {
                    self.sources[index] = None;
                    let required = match source {
                        AudioSourceKind::System => self.config.system.required,
                        AudioSourceKind::Microphone => self.config.microphone.required,
                    };
                    self.source_states[index] = if matches!(error, AudioError::AccessDenied) {
                        AudioSourceStatus::PermissionDenied
                    } else {
                        AudioSourceStatus::Unavailable
                    };
                    if required {
                        events.push(AudioEvent::Error(error));
                    }
                    return;
                }
            }
        }
    }
}

impl AudioRecorderEngine for Engine {
    fn source_states(&self) -> Option<[AudioSourceStatus; 2]> {
        Some(self.source_states)
    }

    fn drain_pending(&mut self, stopped_at: Instant) -> Vec<AudioEvent> {
        let mut events = Vec::new();
        let mut last_end = None;
        let deadline = stopped_at.min(Instant::now()) + MAX_DRAIN_WAIT;
        loop {
            self.drain_source(AudioSourceKind::System, &mut events, &mut last_end);
            self.drain_source(AudioSourceKind::Microphone, &mut events, &mut last_end);
            if self.sources.iter().all(Option::is_none) {
                break;
            }
            if last_end.is_some_and(|end| end >= stopped_at) {
                break;
            }
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            std::thread::sleep(
                Duration::from_millis(2).min(deadline.saturating_duration_since(now)),
            );
        }
        events
    }

    fn poll(&mut self, timeout: Duration) -> AudioResult<EngineEvent> {
        let deadline = Instant::now() + timeout;
        loop {
            if self.config.cancellation.is_canceled() {
                return Err(AudioError::Canceled);
            }
            let mut events = Vec::new();
            let mut ready_changed = false;
            for source in [AudioSourceKind::System, AudioSourceKind::Microphone] {
                let index = source_index(source);
                loop {
                    let step = match self.sources[index].as_mut() {
                        Some(stream) => stream.next_event(source),
                        None => break,
                    };
                    match step {
                        Ok(OhosEvent::Packet(event)) => events.push(event),
                        Ok(OhosEvent::Ready) => {
                            self.source_states[index] = AudioSourceStatus::Ready;
                            ready_changed = true;
                        }
                        Ok(OhosEvent::None) => break,
                        Err(error) => {
                            self.sources[index] = None;
                            let required = match source {
                                AudioSourceKind::System => self.config.system.required,
                                AudioSourceKind::Microphone => {
                                    self.config.microphone.required
                                }
                            };
                            self.source_states[index] = if matches!(
                                error,
                                AudioError::AccessDenied
                            ) {
                                AudioSourceStatus::PermissionDenied
                            } else {
                                AudioSourceStatus::Unavailable
                            };
                            if required {
                                return Err(error);
                            }
                            if self.sources.iter().all(Option::is_none) {
                                return Err(match error {
                                    AudioError::AccessDenied => AudioError::AccessDenied,
                                    other => AudioError::DeviceUnavailable(other.to_string()),
                                });
                            }
                            break;
                        }
                    }
                }
            }
            if !events.is_empty() {
                return Ok(EngineEvent::Events(events));
            }
            if ready_changed {
                return Ok(EngineEvent::Idle);
            }
            if Instant::now() >= deadline {
                return Ok(EngineEvent::Idle);
            }
            std::thread::sleep(
                Duration::from_millis(2).min(deadline.saturating_duration_since(Instant::now())),
            );
        }
    }
}
