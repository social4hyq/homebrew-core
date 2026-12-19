#include <ohaudio/native_audiocapturer.h>
#include <ohaudio/native_audiostream_base.h>
#include <ohaudio/native_audiostreambuilder.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <new>
#include <time.h>
#include <utility>
#include <vector>

namespace {

constexpr int32_t kSourceSystem = 0;
constexpr int32_t kSourceMicrophone = 1;

constexpr int32_t kCreateOk = 0;
constexpr int32_t kCreatePermissionDenied = 1;
constexpr int32_t kCreateUnavailable = 2;
constexpr int32_t kCreateInvalidConfig = 3;

constexpr int32_t kEventPacket = 1;
constexpr int32_t kEventReady = 2;
constexpr int32_t kEventPermissionDenied = 3;
constexpr int32_t kEventUnavailable = 4;

constexpr size_t kMaximumQueuedPackets = 512;

struct QueuedEvent {
    int32_t kind = 0;
    std::vector<uint8_t> bytes;
    int32_t frames = 0;
    int32_t sample_rate = 0;
    int32_t channels = 0;
    int64_t timestamp_ns = 0;
};

int64_t monotonic_now_ns() {
    struct timespec ts {};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return static_cast<int64_t>(ts.tv_sec) * 1'000'000'000LL + static_cast<int64_t>(ts.tv_nsec);
}

int32_t map_stream_error(OH_AudioStream_Result result) {
    if (result == static_cast<OH_AudioStream_Result>(201)) {
        return kCreatePermissionDenied;
    }
    switch (result) {
    case AUDIOSTREAM_SUCCESS:
        return kCreateOk;
    case AUDIOSTREAM_ERROR_INVALID_PARAM:
        return kCreateInvalidConfig;
    case AUDIOSTREAM_ERROR_UNSUPPORTED_FORMAT:
    case AUDIOSTREAM_ERROR_UNSUPPORTED_ABILITY:
    case AUDIOSTREAM_ERROR_ILLEGAL_STATE:
    case AUDIOSTREAM_ERROR_SYSTEM:
    case AUDIOSTREAM_ERROR_SERVICE_DIED:
        return kCreateUnavailable;
    default:
        return kCreateUnavailable;
    }
}

} // namespace

struct SnowOhosAudioStream {
    int32_t kind = kSourceSystem;
    int32_t sample_rate = 48000;
    int32_t channels = 2;
    OH_AudioCapturer* capturer = nullptr;
    std::atomic_bool stopped{false};
    std::mutex mutex;
    std::condition_variable cv;
    std::deque<QueuedEvent> events;
    std::mutex lifecycle_mutex;
    std::condition_variable lifecycle_cv;
    bool destroying = false;
    int32_t callbacks_in_flight = 0;
};

struct SnowOhosAudioEvent {
    int32_t kind;
    uint8_t* data;
    int32_t data_size;
    int32_t frames;
    int32_t sample_rate;
    int32_t channels;
    int64_t timestamp_ns;
};

namespace {

class CallbackGuard {
public:
    explicit CallbackGuard(SnowOhosAudioStream* stream) : stream_(stream) {
        if (stream_ == nullptr) {
            return;
        }
        std::lock_guard lock(stream_->lifecycle_mutex);
        if (stream_->destroying) {
            stream_ = nullptr;
            return;
        }
        ++stream_->callbacks_in_flight;
    }

    ~CallbackGuard() {
        if (stream_ == nullptr) {
            return;
        }
        std::lock_guard lock(stream_->lifecycle_mutex);
        if (--stream_->callbacks_in_flight == 0) {
            stream_->lifecycle_cv.notify_all();
        }
    }

    CallbackGuard(const CallbackGuard&) = delete;
    CallbackGuard& operator=(const CallbackGuard&) = delete;

    explicit operator bool() const { return stream_ != nullptr; }

private:
    SnowOhosAudioStream* stream_;
};

void push_event(SnowOhosAudioStream* stream, QueuedEvent event) {
    if (stream == nullptr || stream->stopped.load(std::memory_order_acquire)) {
        return;
    }
    {
        std::lock_guard lock(stream->mutex);
        if (stream->stopped.load(std::memory_order_relaxed)) {
            return;
        }
        if (event.kind == kEventPacket && stream->events.size() >= kMaximumQueuedPackets) {
            stream->events.pop_front();
        }
        stream->events.push_back(std::move(event));
    }
    stream->cv.notify_one();
}

void push_status(SnowOhosAudioStream* stream, int32_t kind) {
    QueuedEvent event;
    event.kind = kind;
    event.timestamp_ns = monotonic_now_ns();
    push_event(stream, std::move(event));
}

void on_read_data(OH_AudioCapturer* capturer, void* user_data, void* audio_data,
                  int32_t audio_data_size) {
    (void)capturer;
    CallbackGuard guard(static_cast<SnowOhosAudioStream*>(user_data));
    if (!guard) {
        return;
    }
    auto* stream = static_cast<SnowOhosAudioStream*>(user_data);
    if (stream->stopped.load(std::memory_order_acquire) || audio_data == nullptr ||
        audio_data_size <= 0) {
        return;
    }
    const int32_t frame_bytes = stream->channels * static_cast<int32_t>(sizeof(int16_t));
    if (frame_bytes <= 0) {
        return;
    }
    const int32_t usable_size = audio_data_size - (audio_data_size % frame_bytes);
    if (usable_size <= 0) {
        return;
    }
    QueuedEvent event;
    event.kind = kEventPacket;
    event.sample_rate = stream->sample_rate;
    event.channels = stream->channels;
    event.frames = usable_size / frame_bytes;
    event.timestamp_ns = monotonic_now_ns();
    const auto* bytes = static_cast<const uint8_t*>(audio_data);
    event.bytes.assign(bytes, bytes + usable_size);
    push_event(stream, std::move(event));
}

void on_error(OH_AudioCapturer* capturer, void* user_data, OH_AudioStream_Result error) {
    (void)capturer;
    CallbackGuard guard(static_cast<SnowOhosAudioStream*>(user_data));
    if (!guard) {
        return;
    }
    auto* stream = static_cast<SnowOhosAudioStream*>(user_data);
    push_status(stream, map_stream_error(error) == kCreatePermissionDenied
                            ? kEventPermissionDenied
                            : kEventUnavailable);
}

void on_playback_capture_start(OH_AudioCapturer* capturer, void* user_data,
                               OH_AudioStream_PlaybackCaptureStartState state) {
    (void)capturer;
    CallbackGuard guard(static_cast<SnowOhosAudioStream*>(user_data));
    if (!guard) {
        return;
    }
    auto* stream = static_cast<SnowOhosAudioStream*>(user_data);
    switch (state) {
    case AUDIOSTREAM_PLAYBACKCAPTURE_START_STATE_SUCCESS:
        push_status(stream, kEventReady);
        break;
    case AUDIOSTREAM_PLAYBACKCAPTURE_START_STATE_NOT_AUTHORIZED:
        push_status(stream, kEventPermissionDenied);
        break;
    case AUDIOSTREAM_PLAYBACKCAPTURE_START_STATE_FAILED:
    default:
        push_status(stream, kEventUnavailable);
        break;
    }
}

int32_t create_stream(int32_t kind, int32_t sample_rate, int32_t channels,
                      SnowOhosAudioStream** output, int32_t* error_code) {
    if (output == nullptr) {
        return kCreateInvalidConfig;
    }
    *output = nullptr;
    if (error_code != nullptr) {
        *error_code = 0;
    }
    if ((kind != kSourceSystem && kind != kSourceMicrophone) || sample_rate <= 0 ||
        channels <= 0 || channels > 2) {
        if (error_code != nullptr) {
            *error_code = kCreateInvalidConfig;
        }
        return kCreateInvalidConfig;
    }

    auto* stream = new (std::nothrow) SnowOhosAudioStream;
    if (stream == nullptr) {
        if (error_code != nullptr) {
            *error_code = kCreateUnavailable;
        }
        return kCreateUnavailable;
    }
    stream->kind = kind;
    stream->sample_rate = sample_rate;
    stream->channels = channels;

    OH_AudioStreamBuilder* builder = nullptr;
    OH_AudioStream_Result result =
        OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_CAPTURER);
    if (result != AUDIOSTREAM_SUCCESS || builder == nullptr) {
        delete stream;
        if (error_code != nullptr) {
            *error_code = map_stream_error(result);
        }
        return map_stream_error(result);
    }

    result = OH_AudioStreamBuilder_SetSamplingRate(builder, sample_rate);
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetChannelCount(builder, channels);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_NORMAL);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetCapturerReadDataCallback(builder, on_read_data, stream);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_SetCapturerErrorCallback(builder, on_error, stream);
    }
    if (result == AUDIOSTREAM_SUCCESS) {
        if (kind == kSourceMicrophone) {
            result = OH_AudioStreamBuilder_SetCapturerInfo(
                builder, AUDIOSTREAM_SOURCE_TYPE_MIC);
        } else {
            result = OH_AudioStreamBuilder_SetPlaybackCaptureMode(
                builder, AUDIOSTREAM_PLAYBACKCAPTURE_MODE_DEFAULT |
                             AUDIOSTREAM_PLAYBACKCAPTURE_MODE_EXCLUDING_SELF);
        }
    }

    OH_AudioCapturer* capturer = nullptr;
    if (result == AUDIOSTREAM_SUCCESS) {
        result = OH_AudioStreamBuilder_GenerateCapturer(builder, &capturer);
    }
    OH_AudioStreamBuilder_Destroy(builder);
    if (result != AUDIOSTREAM_SUCCESS || capturer == nullptr) {
        delete stream;
        if (error_code != nullptr) {
            *error_code = map_stream_error(result);
        }
        return map_stream_error(result);
    }
    stream->capturer = capturer;

    if (kind == kSourceMicrophone) {
        result = OH_AudioCapturer_Start(capturer);
        if (result != AUDIOSTREAM_SUCCESS) {
            OH_AudioCapturer_Release(capturer);
            stream->capturer = nullptr;
            delete stream;
            if (error_code != nullptr) {
                *error_code = map_stream_error(result);
            }
            return map_stream_error(result);
        }
    } else {
        result = OH_AudioCapturer_RequestPlaybackCaptureStart(
            capturer, on_playback_capture_start, stream);
        if (result != AUDIOSTREAM_SUCCESS) {
            OH_AudioCapturer_Release(capturer);
            stream->capturer = nullptr;
            delete stream;
            if (error_code != nullptr) {
                *error_code = map_stream_error(result);
            }
            return map_stream_error(result);
        }
    }

    *output = stream;
    return kCreateOk;
}

void stop_stream(SnowOhosAudioStream* stream) {
    if (stream == nullptr) {
        return;
    }
    if (stream->stopped.exchange(true, std::memory_order_acq_rel)) {
        return;
    }
    {
        std::lock_guard lock(stream->mutex);
        stream->events.clear();
    }
    stream->cv.notify_all();
    if (stream->capturer != nullptr) {
        OH_AudioStream_State state = AUDIOSTREAM_STATE_INVALID;
        if (OH_AudioCapturer_GetCurrentState(stream->capturer, &state) == AUDIOSTREAM_SUCCESS &&
            (state == AUDIOSTREAM_STATE_RUNNING || state == AUDIOSTREAM_STATE_PAUSED)) {
            static_cast<void>(OH_AudioCapturer_Stop(stream->capturer));
        }
    }
}

void destroy_stream(SnowOhosAudioStream* stream) {
    if (stream == nullptr) {
        return;
    }
    stop_stream(stream);
    {
        std::lock_guard lock(stream->lifecycle_mutex);
        stream->destroying = true;
    }
    if (stream->capturer != nullptr) {
        static_cast<void>(OH_AudioCapturer_Release(stream->capturer));
        stream->capturer = nullptr;
    }
    {
        std::unique_lock lock(stream->lifecycle_mutex);
        stream->lifecycle_cv.wait_for(lock, std::chrono::milliseconds(500),
                                      [stream] { return stream->callbacks_in_flight == 0; });
    }
    delete stream;
}

} // namespace

extern "C" {

int64_t snow_ohos_audio_now_ns() {
    return monotonic_now_ns();
}

int32_t snow_ohos_audio_create(int32_t kind, int32_t sample_rate, int32_t channels,
                               SnowOhosAudioStream** output, int32_t* error_code) {
    return create_stream(kind, sample_rate, channels, output, error_code);
}

int32_t snow_ohos_audio_next_event(SnowOhosAudioStream* stream, SnowOhosAudioEvent* event,
                                   int32_t timeout_ms) {
    if (stream == nullptr || event == nullptr) {
        return 0;
    }
    *event = {};
    std::unique_lock lock(stream->mutex);
    if (stream->events.empty() && timeout_ms > 0) {
        stream->cv.wait_for(lock, std::chrono::milliseconds(timeout_ms),
                            [stream] { return !stream->events.empty(); });
    }
    if (stream->events.empty()) {
        return 0;
    }
    QueuedEvent queued = std::move(stream->events.front());
    stream->events.pop_front();
    lock.unlock();

    event->kind = queued.kind;
    event->frames = queued.frames;
    event->sample_rate = queued.sample_rate;
    event->channels = queued.channels;
    event->timestamp_ns = queued.timestamp_ns;
    if (queued.kind == kEventPacket && !queued.bytes.empty()) {
        event->data = static_cast<uint8_t*>(std::malloc(queued.bytes.size()));
        if (event->data == nullptr) {
            event->kind = kEventUnavailable;
            return 1;
        }
        std::memcpy(event->data, queued.bytes.data(), queued.bytes.size());
        event->data_size = static_cast<int32_t>(queued.bytes.size());
    }
    return 1;
}

void snow_ohos_audio_event_free(SnowOhosAudioEvent* event) {
    if (event == nullptr) {
        return;
    }
    if (event->data != nullptr) {
        std::free(event->data);
        event->data = nullptr;
    }
    event->data_size = 0;
}

void snow_ohos_audio_stop(SnowOhosAudioStream* stream) {
    stop_stream(stream);
}

void snow_ohos_audio_destroy(SnowOhosAudioStream* stream) {
    destroy_stream(stream);
}

} // extern "C"
