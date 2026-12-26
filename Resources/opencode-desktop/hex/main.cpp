// Minimal HarmonyOS Hex local capture service for OpenCode.
//
// OpenCode does not drive Hex through its CLI once it is running. It reads
// local-api.json and uses Hex's loopback HTTP API: /capabilities, /dictations,
// heartbeats, finish/cancel, /models, and /transcriptions. This service keeps
// that contract inside OpenCode's HAP, captures with OHAudio, and transcribes
// locally with whisper.cpp. It deliberately has no UI and no network access
// beyond the loopback listener.

#include <ohaudio/native_audiocapturer.h>
#include <ohaudio/native_audiostream_base.h>
#include <ohaudio/native_audiostreambuilder.h>
#include <transcribe.h>
#include <transcribe/vad.h>

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cmath>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace {

constexpr int32_t kSampleRate = 16000;
constexpr size_t kMaxCaptureSeconds = 10 * 60;
constexpr size_t kMaxCaptureSamples = kMaxCaptureSeconds * kSampleRate;
constexpr size_t kMaxRequestBytes = 64ULL * 1024ULL * 1024ULL;
constexpr size_t kMaxHeaderBytes = 16ULL * 1024ULL;
constexpr int64_t kLeaseMillis = 12'000;
std::atomic<bool> g_started{false};
std::mutex g_log_mutex;
std::string g_support_dir;

int64_t now_ms() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(steady_clock::now().time_since_epoch()).count();
}

std::string trim(const std::string& value) {
    size_t start = 0;
    while (start < value.size() &&
           (value[start] == ' ' || value[start] == '\t' || value[start] == '\r' || value[start] == '\n')) {
        ++start;
    }
    size_t end = value.size();
    while (end > start &&
           (value[end - 1] == ' ' || value[end - 1] == '\t' || value[end - 1] == '\r' || value[end - 1] == '\n')) {
        --end;
    }
    return value.substr(start, end - start);
}

std::string lower(std::string value) {
    for (char& c : value) {
        if (c >= 'A' && c <= 'Z') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return value;
}

void log_line(const std::string& message) {
    std::lock_guard<std::mutex> lock(g_log_mutex);
    if (g_support_dir.empty()) {
        return;
    }
    std::string path = g_support_dir + "/hex.log";
    struct stat st {};
    if (stat(path.c_str(), &st) == 0 && st.st_size > 2 * 1024 * 1024) {
        truncate(path.c_str(), 0);
    }
    int fd = open(path.c_str(), O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    if (fd < 0) {
        return;
    }
    time_t raw = time(nullptr);
    struct tm local {};
    localtime_r(&raw, &local);
    char stamp[32];
    strftime(stamp, sizeof(stamp), "%Y-%m-%d %H:%M:%S", &local);
    std::string line = std::string(stamp) + " " + message + "\n";
    const char* ptr = line.data();
    size_t remaining = line.size();
    while (remaining > 0) {
        ssize_t written = write(fd, ptr, remaining);
        if (written < 0) {
            if (errno == EINTR) {
                continue;
            }
            break;
        }
        ptr += written;
        remaining -= static_cast<size_t>(written);
    }
    close(fd);
}

std::string parent_dir(const std::string& path) {
    size_t slash = path.find_last_of('/');
    if (slash == std::string::npos) {
        return ".";
    }
    if (slash == 0) {
        return "/";
    }
    return path.substr(0, slash);
}

std::string random_token() {
    static const char* hex = "0123456789abcdef";
    unsigned char bytes[24];
    bool ok = false;
    int fd = open("/dev/urandom", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        size_t got = 0;
        while (got < sizeof(bytes)) {
            ssize_t n = read(fd, bytes + got, sizeof(bytes) - got);
            if (n < 0 && errno == EINTR) {
                continue;
            }
            if (n <= 0) {
                break;
            }
            got += static_cast<size_t>(n);
        }
        close(fd);
        ok = got == sizeof(bytes);
    }
    if (!ok) {
        throw std::runtime_error("could not get random bytes for Hex");
    }
    std::string out = "hex_";
    out.reserve(out.size() + sizeof(bytes) * 2);
    for (unsigned char byte : bytes) {
        out.push_back(hex[byte >> 4]);
        out.push_back(hex[byte & 0x0f]);
    }
    return out;
}

bool constant_time_eq(const std::string& a, const std::string& b) {
    if (a.size() != b.size()) {
        return false;
    }
    unsigned char diff = 0;
    for (size_t i = 0; i < a.size(); ++i) {
        diff |= static_cast<unsigned char>(a[i] ^ b[i]);
    }
    return diff == 0;
}

std::string json_escape(const std::string& value) {
    std::string out;
    out.reserve(value.size() + 16);
    for (unsigned char c : value) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
        }
    }
    return out;
}

std::string json_error(const std::string& code) {
    return "{\"code\":\"" + json_escape(code) + "\"}";
}

std::string json_quote(const std::string& value) {
    return "\"" + json_escape(value) + "\"";
}

bool json_string_field(const std::string& body, const std::string& key, std::string& value) {
    std::string needle = "\"" + key + "\"";
    size_t pos = body.find(needle);
    if (pos == std::string::npos) {
        return false;
    }
    pos = body.find(':', pos + needle.size());
    if (pos == std::string::npos) {
        return false;
    }
    pos = body.find('"', pos + 1);
    if (pos == std::string::npos) {
        return false;
    }
    std::string out;
    for (size_t i = pos + 1; i < body.size(); ++i) {
        char c = body[i];
        if (c == '\\' && i + 1 < body.size()) {
            char next = body[++i];
            switch (next) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                default: out.push_back(next); break;
            }
            continue;
        }
        if (c == '"') {
            value = std::move(out);
            return true;
        }
        out.push_back(c);
    }
    return false;
}

bool parse_u64(const std::string& text, uint64_t& value) {
    if (text.empty()) {
        return false;
    }
    uint64_t result = 0;
    for (char c : text) {
        if (c < '0' || c > '9') {
            return false;
        }
        uint64_t next = result * 10 + static_cast<uint64_t>(c - '0');
        if (next < result) {
            return false;
        }
        result = next;
    }
    value = result;
    return true;
}

uint32_t read_u32_le(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) | (static_cast<uint32_t>(p[3]) << 24);
}

uint16_t read_u16_le(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

class AudioCapture {
public:
    AudioCapture() = default;
    ~AudioCapture() { stop(); }
    AudioCapture(const AudioCapture&) = delete;
    AudioCapture& operator=(const AudioCapture&) = delete;

    bool start(std::string& error) {
        for (int attempt = 0; attempt < 13; ++attempt) {
            if (start_once(error)) {
                return true;
            }
            error.clear();
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
        }
        return start_once(error);
    }

    bool start_once(std::string& error) {
        reset();
        OH_AudioStreamBuilder* builder = nullptr;
        OH_AudioStream_Result result =
            OH_AudioStreamBuilder_Create(&builder, AUDIOSTREAM_TYPE_CAPTURER);
        if (result != AUDIOSTREAM_SUCCESS || builder == nullptr) {
            error = "OHAudio builder create failed: " + std::to_string(static_cast<int>(result));
            return false;
        }

        auto set = [&](const char* name, OH_AudioStream_Result code) {
            if (code != AUDIOSTREAM_SUCCESS && error.empty()) {
                error = std::string("OHAudio ") + name + " failed: " +
                        std::to_string(static_cast<int>(code));
            }
            return code == AUDIOSTREAM_SUCCESS;
        };

        bool ok = set("sampling rate", OH_AudioStreamBuilder_SetSamplingRate(builder, kSampleRate));
        if (ok) ok = set("channel count", OH_AudioStreamBuilder_SetChannelCount(builder, 1));
        if (ok) ok = set("sample format", OH_AudioStreamBuilder_SetSampleFormat(builder, AUDIOSTREAM_SAMPLE_S16LE));
        if (ok) ok = set("encoding", OH_AudioStreamBuilder_SetEncodingType(builder, AUDIOSTREAM_ENCODING_TYPE_RAW));
        if (ok) ok = set("latency", OH_AudioStreamBuilder_SetLatencyMode(builder, AUDIOSTREAM_LATENCY_MODE_NORMAL));
        if (ok) ok = set("capturer info", OH_AudioStreamBuilder_SetCapturerInfo(builder, AUDIOSTREAM_SOURCE_TYPE_MIC));
        if (ok) ok = set("read callback", OH_AudioStreamBuilder_SetCapturerReadDataCallback(builder, &AudioCapture::on_read, this));
        if (ok) ok = set("error callback", OH_AudioStreamBuilder_SetCapturerErrorCallback(builder, &AudioCapture::on_error, this));

        OH_AudioCapturer* capturer = nullptr;
        if (ok) {
            result = OH_AudioStreamBuilder_GenerateCapturer(builder, &capturer);
            ok = set("generate capturer", result) && capturer != nullptr;
        }
        OH_AudioStreamBuilder_Destroy(builder);
        if (!ok || capturer == nullptr) {
            if (error.empty()) {
                error = "OHAudio capturer generation failed";
            }
            if (capturer != nullptr) {
                OH_AudioCapturer_Release(capturer);
            }
            return false;
        }
        capturer_ = capturer;

        result = OH_AudioCapturer_Start(capturer_);
        if (result != AUDIOSTREAM_SUCCESS) {
            error = "OHAudio capturer start failed: " + std::to_string(static_cast<int>(result));
            OH_AudioCapturer_Release(capturer_);
            capturer_ = nullptr;
            return false;
        }
        OH_AudioStream_State state = AUDIOSTREAM_STATE_INVALID;
        OH_AudioCapturer_GetCurrentState(capturer_, &state);
        log_line("audio capture started state=" + std::to_string(static_cast<int>(state)));
        return true;
    }

    void stop() {
        if (stopping_.exchange(true, std::memory_order_acq_rel)) {
            return;
        }
        {
            std::lock_guard<std::mutex> lock(lifecycle_mutex_);
            destroying_ = true;
        }
        if (capturer_ != nullptr) {
            OH_AudioStream_State state = AUDIOSTREAM_STATE_INVALID;
            if (OH_AudioCapturer_GetCurrentState(capturer_, &state) == AUDIOSTREAM_SUCCESS &&
                (state == AUDIOSTREAM_STATE_RUNNING || state == AUDIOSTREAM_STATE_PAUSED)) {
                OH_AudioCapturer_Stop(capturer_);
            }
            OH_AudioCapturer_Release(capturer_);
            capturer_ = nullptr;
        }
        std::unique_lock<std::mutex> lock(lifecycle_mutex_);
        lifecycle_cv_.wait_for(lock, std::chrono::milliseconds(500),
                               [this] { return callbacks_in_flight_ == 0; });
    }

    std::vector<int16_t> take_samples() {
        std::lock_guard<std::mutex> lock(samples_mutex_);
        std::vector<int16_t> out;
        out.swap(samples_);
        return out;
    }

    bool failed() const { return failed_.load(std::memory_order_acquire); }
    std::string error() const {
        std::lock_guard<std::mutex> lock(error_mutex_);
        return error_;
    }

private:
    class CallbackGuard {
    public:
        explicit CallbackGuard(AudioCapture* capture) : capture_(capture) {
            if (capture_ == nullptr) {
                return;
            }
            std::lock_guard<std::mutex> lock(capture_->lifecycle_mutex_);
            if (capture_->destroying_) {
                capture_ = nullptr;
                return;
            }
            ++capture_->callbacks_in_flight_;
        }
        ~CallbackGuard() {
            if (capture_ == nullptr) {
                return;
            }
            std::lock_guard<std::mutex> lock(capture_->lifecycle_mutex_);
            if (--capture_->callbacks_in_flight_ == 0) {
                capture_->lifecycle_cv_.notify_all();
            }
        }
        explicit operator bool() const { return capture_ != nullptr; }
    private:
        AudioCapture* capture_;
    };

    void reset() {
        stopping_.store(false, std::memory_order_release);
        failed_.store(false, std::memory_order_release);
        std::lock_guard<std::mutex> lock(lifecycle_mutex_);
        destroying_ = false;
    }

    static void on_read(OH_AudioCapturer*, void* user_data, void* audio_data, int32_t audio_data_size) {
        CallbackGuard guard(static_cast<AudioCapture*>(user_data));
        if (!guard) {
            return;
        }
        auto* self = static_cast<AudioCapture*>(user_data);
        if (self->stopping_.load(std::memory_order_acquire) || audio_data == nullptr || audio_data_size < 2) {
            return;
        }
        size_t count = static_cast<size_t>(audio_data_size) / sizeof(int16_t);
        const auto* samples = static_cast<const int16_t*>(audio_data);
        std::lock_guard<std::mutex> lock(self->samples_mutex_);
        size_t room = self->samples_.size() < kMaxCaptureSamples ? kMaxCaptureSamples - self->samples_.size() : 0;
        size_t take = std::min(room, count);
        self->samples_.insert(self->samples_.end(), samples, samples + take);
    }

    static void on_error(OH_AudioCapturer*, void* user_data, OH_AudioStream_Result error) {
        CallbackGuard guard(static_cast<AudioCapture*>(user_data));
        if (!guard) {
            return;
        }
        auto* self = static_cast<AudioCapture*>(user_data);
        self->failed_.store(true, std::memory_order_release);
        std::lock_guard<std::mutex> lock(self->error_mutex_);
        self->error_ = "OHAudio error " + std::to_string(static_cast<int>(error));
        log_line(self->error_);
    }

    OH_AudioCapturer* capturer_ = nullptr;
    std::atomic<bool> stopping_{false};
    std::atomic<bool> failed_{false};
    std::mutex samples_mutex_;
    std::vector<int16_t> samples_;
    mutable std::mutex error_mutex_;
    std::string error_;
    std::mutex lifecycle_mutex_;
    std::condition_variable lifecycle_cv_;
    int callbacks_in_flight_ = 0;
    bool destroying_ = false;
};

extern "C" char* hex_cjk_format_simplified(const char* ptr);
extern "C" void hex_cjk_string_free(char* ptr);

class SpeechEngine {
public:
    SpeechEngine() = default;
    ~SpeechEngine() {
        if (vad_session_ != nullptr) {
            transcribe_vad_session_free(vad_session_);
        }
        if (vad_model_ != nullptr) {
            transcribe_model_free(vad_model_);
        }
        if (asr_session_ != nullptr) {
            transcribe_close(asr_session_);
        }
    }
    SpeechEngine(const SpeechEngine&) = delete;
    SpeechEngine& operator=(const SpeechEngine&) = delete;

    bool load(const std::string& model_path, const std::string& vad_path, std::string& error) {
        std::lock_guard<std::mutex> lock(mutex_);
        struct transcribe_session_params sp;
        transcribe_session_params_init(&sp);
        sp.n_threads = 8;
        transcribe_status st = transcribe_open(model_path.c_str(), nullptr, &sp, &asr_session_);
        if (st != TRANSCRIBE_OK || asr_session_ == nullptr) {
            error = std::string("could not load speech model: ") + transcribe_status_string(st);
            return false;
        }

        st = transcribe_model_load_file(vad_path.c_str(), nullptr, &vad_model_);
        if (st != TRANSCRIBE_OK || vad_model_ == nullptr) {
            error = std::string("could not load speech detector: ") + transcribe_status_string(st);
            return false;
        }
        struct transcribe_vad_session_params vp;
        transcribe_vad_session_params_init(&vp);
        vp.n_threads = 2;
        st = transcribe_vad_session_init(vad_model_, &vp, &vad_session_);
        if (st != TRANSCRIBE_OK || vad_session_ == nullptr) {
            error = std::string("could not start speech detector: ") + transcribe_status_string(st);
            return false;
        }
        return true;
    }

    std::string transcribe_pcm16(const std::vector<int16_t>& pcm, uint64_t& duration_ms) {
        duration_ms = static_cast<uint64_t>(pcm.size()) * 1000ULL / static_cast<uint64_t>(kSampleRate);
        std::vector<float> samples;
        samples.reserve(pcm.size());
        for (int16_t sample : pcm) {
            samples.push_back(static_cast<float>(sample) / 32768.0f);
        }
        return transcribe_samples(samples);
    }

    std::string transcribe_wav(const std::vector<uint8_t>& wav, uint64_t& duration_ms) {
        std::vector<float> samples;
        if (!decode_wav(wav, samples, duration_ms)) {
            return std::string();
        }
        return transcribe_samples(samples);
    }

private:
    bool has_speech(const std::vector<float>& samples) {
        struct transcribe_vad_params vp;
        transcribe_vad_params_init(&vp);
        vp.threshold = 0.4;
        vp.min_speech_ms = 160;
        transcribe_status st = transcribe_vad_run(vad_session_, samples.data(), static_cast<int>(samples.size()), &vp);
        if (st != TRANSCRIBE_OK) {
            log_line("speech detector failed: " + std::string(transcribe_status_string(st)));
            return true;
        }
        struct transcribe_vad_result result;
        transcribe_vad_result_init(&result);
        if (transcribe_vad_get_result(vad_session_, &result) != TRANSCRIBE_OK) {
            return true;
        }
        int64_t first = -1;
        int64_t last = 0;
        for (int32_t i = 0; i < result.n_segments; ++i) {
            struct transcribe_vad_segment seg;
            transcribe_vad_segment_init(&seg);
            if (transcribe_vad_get_segment(vad_session_, i, &seg) != TRANSCRIBE_OK) {
                continue;
            }
            if (first < 0 || seg.start_sample < first) {
                first = seg.start_sample;
            }
            if (seg.end_sample > last) {
                last = seg.end_sample;
            }
        }
        return first >= 0 && last > first;
    }

    std::string transcribe_samples(const std::vector<float>& samples) {
        if (samples.size() < 1600) {
            return std::string();
        }
        std::lock_guard<std::mutex> lock(mutex_);
        if (asr_session_ == nullptr || vad_session_ == nullptr) {
            return std::string();
        }
        int64_t t0 = now_ms();
        if (!has_speech(samples)) {
            log_line("no speech detected, skipped transcription");
            return std::string();
        }
        struct transcribe_run_params rp;
        transcribe_run_params_init(&rp);
        rp.task = TRANSCRIBE_TASK_TRANSCRIBE;
        rp.timestamps = TRANSCRIBE_TIMESTAMPS_NONE;
        transcribe_status st = transcribe_run(asr_session_, samples.data(), static_cast<int>(samples.size()), &rp);
        int64_t elapsed = now_ms() - t0;
        if (st != TRANSCRIBE_OK) {
            log_line("transcribe_run failed: " + std::string(transcribe_status_string(st)));
            return std::string();
        }
        const char* text = transcribe_full_text(asr_session_);
        std::string raw = text != nullptr ? text : "";
        char* formatted = hex_cjk_format_simplified(raw.c_str());
        if (formatted == nullptr) {
            return raw;
        }
        std::string out = formatted;
        hex_cjk_string_free(formatted);
        log_line("transcribed speech in " + std::to_string(elapsed) + " ms");
        return out;
    }

    bool decode_wav(const std::vector<uint8_t>& wav, std::vector<float>& out, uint64_t& duration_ms) {
        if (wav.size() < 44 || std::memcmp(wav.data(), "RIFF", 4) != 0 ||
            std::memcmp(wav.data() + 8, "WAVE", 4) != 0) {
            return false;
        }
        uint16_t format = 0;
        uint16_t channels = 0;
        uint32_t rate = 0;
        uint16_t bits = 0;
        const uint8_t* data = nullptr;
        uint32_t data_size = 0;
        size_t offset = 12;
        while (offset + 8 <= wav.size()) {
            const uint8_t* header = wav.data() + offset;
            uint32_t size = read_u32_le(header + 4);
            size_t payload = offset + 8;
            if (payload + size > wav.size()) {
                size = static_cast<uint32_t>(wav.size() - payload);
            }
            if (std::memcmp(header, "fmt ", 4) == 0 && size >= 16) {
                format = read_u16_le(wav.data() + payload);
                channels = read_u16_le(wav.data() + payload + 2);
                rate = read_u32_le(wav.data() + payload + 4);
                bits = read_u16_le(wav.data() + payload + 14);
            } else if (std::memcmp(header, "data", 4) == 0) {
                data = wav.data() + payload;
                data_size = size;
                break;
            }
            offset = payload + size + (size & 1U);
        }
        if (data == nullptr || channels == 0 || rate < 8000 ||
            !((format == 1 && bits == 16) || (format == 3 && bits == 32))) {
            return false;
        }
        size_t frame_bytes = static_cast<size_t>(channels) * (bits / 8);
        size_t frames = data_size / frame_bytes;
        if (frames > kMaxCaptureSeconds * static_cast<uint64_t>(rate)) {
            return false;
        }
        if (frames == 0) {
            duration_ms = 0;
            out.clear();
            return true;
        }
        std::vector<float> mono;
        mono.reserve(frames);
        for (size_t frame = 0; frame < frames; ++frame) {
            const uint8_t* p = data + frame * frame_bytes;
            float sum = 0.0f;
            for (uint16_t channel = 0; channel < channels; ++channel) {
                if (format == 1) {
                    int16_t sample = static_cast<int16_t>(read_u16_le(p + channel * 2));
                    sum += static_cast<float>(sample) / 32768.0f;
                } else {
                    uint32_t raw = read_u32_le(p + channel * 4);
                    float sample = 0.0f;
                    std::memcpy(&sample, &raw, sizeof(sample));
                    if (!std::isfinite(sample)) {
                        return false;
                    }
                    sum += std::clamp(sample, -1.0f, 1.0f);
                }
            }
            mono.push_back(sum / static_cast<float>(channels));
        }
        duration_ms = static_cast<uint64_t>(frames) * 1000ULL / rate;
        if (rate == static_cast<uint32_t>(kSampleRate)) {
            out = std::move(mono);
            return true;
        }
        size_t target_frames = static_cast<size_t>(
            static_cast<uint64_t>(frames) * static_cast<uint64_t>(kSampleRate) / rate);
        out.resize(target_frames);
        for (size_t i = 0; i < target_frames; ++i) {
            double src = static_cast<double>(i) * static_cast<double>(rate) / static_cast<double>(kSampleRate);
            size_t left = static_cast<size_t>(src);
            size_t right = std::min(left + 1, frames - 1);
            float frac = static_cast<float>(src - static_cast<double>(left));
            out[i] = mono[left] * (1.0f - frac) + mono[right] * frac;
        }
        return true;
    }


    std::mutex mutex_;
    struct transcribe_session* asr_session_ = nullptr;
    struct transcribe_model* vad_model_ = nullptr;
    struct transcribe_vad_session* vad_session_ = nullptr;
};

struct HttpRequest {
    std::string method;
    std::string target;
    std::string path;
    std::string query;
    std::map<std::string, std::string> headers;
    std::vector<uint8_t> body;
};

struct HttpResponse {
    int status = 200;
    std::string content_type = "application/json";
    std::string body;
};

const char* reason_phrase(int status) {
    switch (status) {
        case 200: return "OK";
        case 201: return "Created";
        case 204: return "No Content";
        case 400: return "Bad Request";
        case 401: return "Unauthorized";
        case 403: return "Forbidden";
        case 404: return "Not Found";
        case 409: return "Conflict";
        case 413: return "Payload Too Large";
        case 415: return "Unsupported Media Type";
        case 500: return "Internal Server Error";
        case 503: return "Service Unavailable";
        default: return "Error";
    }
}

HttpResponse json_response(int status, const std::string& body) {
    HttpResponse response;
    response.status = status;
    response.content_type = "application/json";
    response.body = body;
    return response;
}

HttpResponse empty_response(int status) {
    HttpResponse response;
    response.status = status;
    response.content_type.clear();
    response.body.clear();
    return response;
}

class HexService {
public:
    explicit HexService(std::string model_path, std::string vad_path)
        : model_path_(std::move(model_path)), vad_path_(std::move(vad_path)) {}

    ~HexService() { shutdown(); }

    bool init(std::string& error) {
        if (!speech_.load(model_path_, vad_path_, error)) {
            return false;
        }
        watchdog_ = std::thread([this] { lease_watchdog(); });
        return true;
    }

    void shutdown() {
        bool first = !shutdown_.exchange(true, std::memory_order_acq_rel);
        if (first) {
            std::unique_ptr<AudioCapture> capture;
            {
                std::lock_guard<std::mutex> lock(state_mutex_);
                capture = std::move(active_.capture);
                active_ = Active{};
            }
            state_cv_.notify_all();
            if (capture) {
                capture->stop();
            }
        }
        if (watchdog_.joinable() && watchdog_.get_id() != std::this_thread::get_id()) {
            watchdog_.join();
        }
    }

    HttpResponse handle(const HttpRequest& request) {
        if (request.method == "GET" && request.path == "/health") {
            return json_response(200, "{\"version\":\"3.9.1-ohos\",\"apiVersion\":\"2\"}");
        }
        if (request.method == "GET" && request.path == "/capabilities") {
            bool capture = !shutdown_.load(std::memory_order_acquire);
            std::ostringstream body;
            body << "{\"audioFormats\":[\"audio/wav\"],\"partialTranscripts\":false,"
                 << "\"serviceCapture\":" << (capture ? "true" : "false")
                 << ",\"dictationPartials\":false,\"streams\":false,"
                 << "\"outputProcessing\":false,\"developerControl\":false,\"control\":false}";
            return json_response(200, body.str());
        }
        if (request.method == "GET" && request.path == "/models") {
            return json_response(200,
                "[{\"id\":\"qwen3_asr06_b\",\"name\":\"Qwen3-ASR 0.6B (bundled)\","
                "\"installed\":true,\"verified\":true,\"managed\":true,"
                "\"downloadBytes\":null,\"languages\":[\"auto\",\"en\",\"zh\",\"ja\",\"ko\",\"fr\",\"de\",\"es\",\"ru\"],"
                "\"supportsLanguageDetection\":true,\"source\":\"bundled\"}]");
        }
        if (request.method == "POST" && request.path == "/dictations") {
            std::string source;
            if (!json_string_field(std::string(request.body.begin(), request.body.end()), "source", source) ||
                trim(source).empty()) {
                return json_response(400, json_error("invalid-source"));
            }
            return start_dictation();
        }
        if (request.method == "POST" && request.path == "/transcriptions") {
            if (request.headers.find("content-type") == request.headers.end() ||
                request.headers.at("content-type").rfind("audio/wav", 0) != 0) {
                return json_response(415, json_error("unsupported-audio"));
            }
            uint64_t duration_ms = 0;
            std::string transcript = speech_.transcribe_wav(request.body, duration_ms);
            if (request.body.empty() || duration_ms == 0) {
                return json_response(400, json_error("invalid-audio"));
            }
            return json_response(200, "{\"transcript\":" + json_quote(transcript) +
                                        ",\"durationMs\":" + std::to_string(duration_ms) + "}");
        }
        if (request.path.rfind("/dictations/", 0) == 0) {
            return handle_dictation(request);
        }
        return json_response(404, json_error("not_found"));
    }

private:
    enum class Phase { Idle, Capturing, Finishing, Finished };

    struct Active {
        uint64_t id = 0;
        std::string owner;
        Phase phase = Phase::Idle;
        std::unique_ptr<AudioCapture> capture;
        int64_t heartbeat_ms = 0;
        std::string transcript;
        uint64_t duration_ms = 0;
    };

    HttpResponse start_dictation() {
        uint64_t id = 0;
        std::string owner;
        auto capture = std::make_unique<AudioCapture>();
        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (shutdown_.load(std::memory_order_acquire)) {
                return json_response(503, json_error("shutting-down"));
            }
            if (active_.phase != Phase::Idle && active_.phase != Phase::Finished) {
                return json_response(409, json_error("dictation-busy"));
            }
            id = next_id_++;
            owner = random_token();
            active_.id = id;
            active_.owner = owner;
            active_.phase = Phase::Capturing;
            active_.heartbeat_ms = now_ms();
        }

        std::string audio_error;
        if (!capture->start(audio_error)) {
            log_line("could not start audio capture: " + audio_error);
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (active_.id == id && active_.phase == Phase::Capturing) {
                active_ = Active{};
            }
            return json_response(409, json_error("microphone-lost"));
        }

        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (active_.id != id || active_.phase != Phase::Capturing) {
                capture->stop();
                return json_response(404, json_error("dictation-not-found"));
            }
            active_.capture = std::move(capture);
            active_.heartbeat_ms = now_ms();
        }
        std::ostringstream body;
        body << "{\"id\":" << id << ",\"ownerToken\":" << json_quote(owner)
             << ",\"sampleRate\":" << kSampleRate << ",\"backend\":\"local\"}";
        return json_response(201, body.str());
    }

    HttpResponse handle_dictation(const HttpRequest& request) {
        std::string rest = request.path.substr(std::strlen("/dictations/"));
        size_t slash = rest.find('/');
        if (slash == std::string::npos) {
            return json_response(404, json_error("not_found"));
        }
        uint64_t id = 0;
        if (!parse_u64(rest.substr(0, slash), id)) {
            return json_response(404, json_error("not_found"));
        }
        std::string action = rest.substr(slash + 1);
        auto owner_it = request.headers.find("x-hex-dictation-token");
        if (owner_it == request.headers.end()) {
            return json_response(404, json_error("dictation-not-found"));
        }
        const std::string& owner = owner_it->second;

        if (request.method == "POST" && action == "heartbeat") {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (active_.id != id || active_.owner != owner ||
                (active_.phase != Phase::Capturing && active_.phase != Phase::Finishing)) {
                return json_response(404, json_error("dictation-not-found"));
            }
            active_.heartbeat_ms = now_ms();
            return empty_response(204);
        }
        if (request.method == "POST" && action == "cancel") {
            std::unique_ptr<AudioCapture> capture;
            {
                std::lock_guard<std::mutex> lock(state_mutex_);
                if (active_.id != id || active_.owner != owner || active_.phase == Phase::Idle) {
                    return json_response(404, json_error("dictation-not-found"));
                }
                capture = std::move(active_.capture);
                active_ = Active{};
                state_cv_.notify_all();
            }
            if (capture) {
                capture->stop();
            }
            return empty_response(204);
        }
        if (request.method == "GET" && action == "partials") {
            return json_response(404, json_error("dictation-not-found"));
        }
        if (request.method == "POST" && action == "finish") {
            return finish_dictation(id, owner);
        }
        return json_response(404, json_error("not_found"));
    }

    HttpResponse finish_dictation(uint64_t id, const std::string& owner) {
        std::unique_ptr<AudioCapture> capture;
        {
            std::unique_lock<std::mutex> lock(state_mutex_);
            if (active_.id != id || active_.owner != owner) {
                return json_response(404, json_error("dictation-not-found"));
            }
            if (active_.phase == Phase::Finished) {
                return finished_response();
            }
            if (active_.phase == Phase::Finishing) {
                state_cv_.wait_for(lock, std::chrono::seconds(140), [this, id] {
                    return active_.id != id || active_.phase == Phase::Finished || active_.phase == Phase::Idle;
                });
                if (active_.id == id && active_.phase == Phase::Finished) {
                    return finished_response();
                }
                return json_response(404, json_error("dictation-not-found"));
            }
            if (active_.phase != Phase::Capturing) {
                return json_response(404, json_error("dictation-not-found"));
            }
            active_.phase = Phase::Finishing;
            capture = std::move(active_.capture);
        }

        uint64_t duration_ms = 0;
        std::string transcript;
        bool audio_failed = false;
        std::string audio_error;
        if (capture) {
            capture->stop();
            audio_failed = capture->failed();
            audio_error = capture->error();
            std::vector<int16_t> samples = capture->take_samples();
            duration_ms = static_cast<uint64_t>(samples.size()) * 1000ULL / static_cast<uint64_t>(kSampleRate);
            if (!(audio_failed && samples.empty())) {
                transcript = speech_.transcribe_pcm16(samples, duration_ms);
            }
        }

        {
            std::lock_guard<std::mutex> lock(state_mutex_);
            if (active_.id != id || active_.phase != Phase::Finishing) {
                return json_response(404, json_error("dictation-not-found"));
            }
            if (audio_failed && transcript.empty()) {
                active_ = Active{};
                state_cv_.notify_all();
                log_line("audio capture failed: " + audio_error);
                return json_response(409, json_error("microphone-lost"));
            }
            log_line("dictation finished: duration_ms=" + std::to_string(duration_ms) +
                     " transcript_bytes=" + std::to_string(transcript.size()));
            active_.phase = Phase::Finished;
            active_.capture.reset();
            active_.transcript = std::move(transcript);
            active_.duration_ms = duration_ms;
            state_cv_.notify_all();
            return finished_response();
        }
    }

    HttpResponse finished_response() {
        return json_response(200, "{\"transcript\":" + json_quote(active_.transcript) +
                                    ",\"durationMs\":" + std::to_string(active_.duration_ms) + "}");
    }

    void lease_watchdog() {
        while (!shutdown_.load(std::memory_order_acquire)) {
            std::this_thread::sleep_for(std::chrono::milliseconds(500));
            std::unique_ptr<AudioCapture> capture;
            {
                std::lock_guard<std::mutex> lock(state_mutex_);
                if (active_.phase == Phase::Capturing &&
                    now_ms() - active_.heartbeat_ms > kLeaseMillis) {
                    capture = std::move(active_.capture);
                    active_ = Active{};
                    state_cv_.notify_all();
                }
            }
            if (capture) {
                log_line("dictation lease expired; releasing microphone");
                capture->stop();
            }
        }
    }

    std::string model_path_;
    std::string vad_path_;
    SpeechEngine speech_;
    std::mutex state_mutex_;
    std::condition_variable state_cv_;
    Active active_;
    uint64_t next_id_ = 1;
    std::atomic<bool> shutdown_{false};
    std::thread watchdog_;
};

bool write_all(int fd, const char* data, size_t size) {
    size_t written = 0;
    while (written < size) {
        ssize_t n = write(fd, data + written, size - written);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        written += static_cast<size_t>(n);
    }
    return true;
}

bool send_all(int fd, const char* data, size_t size) {
    size_t written = 0;
    while (written < size) {
        ssize_t n = send(fd, data + written, size - written, MSG_NOSIGNAL);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            return false;
        }
        if (n == 0) {
            return false;
        }
        written += static_cast<size_t>(n);
    }
    return true;
}

bool read_request(int fd, HttpRequest& request, int& error_status) {
    std::string raw;
    raw.reserve(4096);
    char buffer[4096];
    size_t header_end = std::string::npos;
    while (header_end == std::string::npos) {
        ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) {
                continue;
            }
            error_status = 400;
            return false;
        }
        raw.append(buffer, static_cast<size_t>(n));
        if (raw.size() > kMaxHeaderBytes) {
            error_status = 413;
            return false;
        }
        header_end = raw.find("\r\n\r\n");
    }

    std::string header_block = raw.substr(0, header_end);
    size_t line_end = header_block.find("\r\n");
    std::string request_line = line_end == std::string::npos ? header_block : header_block.substr(0, line_end);
    std::istringstream line_stream(request_line);
    std::string version;
    if (!(line_stream >> request.method >> request.target >> version)) {
        error_status = 400;
        return false;
    }
    size_t query = request.target.find('?');
    request.path = query == std::string::npos ? request.target : request.target.substr(0, query);
    request.query = query == std::string::npos ? std::string() : request.target.substr(query + 1);

    size_t pos = line_end == std::string::npos ? header_block.size() : line_end + 2;
    while (pos < header_block.size()) {
        size_t next = header_block.find("\r\n", pos);
        std::string line = next == std::string::npos ? header_block.substr(pos) : header_block.substr(pos, next - pos);
        size_t colon = line.find(':');
        if (colon != std::string::npos) {
            std::string key = lower(trim(line.substr(0, colon)));
            std::string value = trim(line.substr(colon + 1));
            request.headers[key] = value;
        }
        if (next == std::string::npos) {
            break;
        }
        pos = next + 2;
    }

    size_t content_length = 0;
    auto length_it = request.headers.find("content-length");
    if (length_it != request.headers.end()) {
        uint64_t parsed = 0;
        if (!parse_u64(length_it->second, parsed) || parsed > kMaxRequestBytes) {
            error_status = parsed > kMaxRequestBytes ? 413 : 400;
            return false;
        }
        content_length = static_cast<size_t>(parsed);
    }

    size_t body_start = header_end + 4;
    request.body.assign(raw.begin() + static_cast<std::ptrdiff_t>(body_start), raw.end());
    while (request.body.size() < content_length) {
        ssize_t n = recv(fd, buffer, std::min(sizeof(buffer), content_length - request.body.size()), 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) {
                continue;
            }
            error_status = 400;
            return false;
        }
        request.body.insert(request.body.end(), buffer, buffer + n);
    }
    if (request.body.size() > content_length) {
        request.body.resize(content_length);
    }
    return true;
}

void write_response(int fd, const HttpResponse& response) {
    std::ostringstream head;
    head << "HTTP/1.1 " << response.status << " " << reason_phrase(response.status) << "\r\n";
    if (!response.content_type.empty()) {
        head << "Content-Type: " << response.content_type << "\r\n";
    }
    head << "Content-Length: " << response.body.size() << "\r\n";
    head << "Connection: close\r\n\r\n";
    std::string header = head.str();
    send_all(fd, header.data(), header.size());
    if (!response.body.empty()) {
        send_all(fd, response.body.data(), response.body.size());
    }
}

bool is_loopback_host(const std::string& host) {
    if (host.empty()) {
        return true;
    }
    std::string value = lower(host);
    if (!value.empty() && value.front() == '[') {
        size_t close = value.find(']');
        if (close != std::string::npos) {
            value = value.substr(1, close - 1);
        }
    } else {
        size_t colon = value.find(':');
        if (colon != std::string::npos) {
            value = value.substr(0, colon);
        }
    }
    return value == "127.0.0.1" || value == "localhost" || value == "::1";
}

class HttpServer {
public:
    HttpServer(HexService& service, std::string token)
        : service_(service), token_(std::move(token)) {}

    ~HttpServer() {
        if (listen_fd_ >= 0) {
            close(listen_fd_);
        }
    }

    bool start(uint16_t& port, std::string& error) {
        listen_fd_ = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
        if (listen_fd_ < 0) {
            error = "socket failed";
            return false;
        }
        int one = 1;
        setsockopt(listen_fd_, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        sockaddr_in address {};
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        address.sin_port = 0;
        if (bind(listen_fd_, reinterpret_cast<sockaddr*>(&address), sizeof(address)) != 0) {
            error = "bind failed: " + std::to_string(errno);
            close(listen_fd_);
            listen_fd_ = -1;
            return false;
        }
        if (listen(listen_fd_, 32) != 0) {
            error = "listen failed: " + std::to_string(errno);
            close(listen_fd_);
            listen_fd_ = -1;
            return false;
        }
        socklen_t length = sizeof(address);
        if (getsockname(listen_fd_, reinterpret_cast<sockaddr*>(&address), &length) != 0) {
            error = "getsockname failed";
            close(listen_fd_);
            listen_fd_ = -1;
            return false;
        }
        port = ntohs(address.sin_port);
        return true;
    }

    // Once published, the listener lives with the app process.
    [[noreturn]] void serve() noexcept {
        for (;;) {
            int fd = accept4(listen_fd_, nullptr, nullptr, SOCK_CLOEXEC);
            if (fd < 0) {
                if (errno != EINTR) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(20));
                }
                continue;
            }
            if (connections_.fetch_add(1) >= 8) {
                connections_.fetch_sub(1);
                close(fd);
                continue;
            }
            try {
                std::thread([this, fd] {
                    try {
                        handle_connection(fd);
                    } catch (...) {
                        // A failed request must leave the application running.
                    }
                    close(fd);
                    connections_.fetch_sub(1);
                }).detach();
            } catch (...) {
                close(fd);
                connections_.fetch_sub(1);
            }
        }
    }

private:
    void handle_connection(int fd) {
        struct timeval timeout {};
        timeout.tv_sec = 30;
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));

        HttpRequest request;
        int error_status = 400;
        if (!read_request(fd, request, error_status)) {
            write_response(fd, json_response(error_status,
                json_error(error_status == 413 ? "resource-exhausted" : "invalid-request")));
            return;
        }
        auto host_it = request.headers.find("host");
        if (host_it != request.headers.end() && !is_loopback_host(host_it->second)) {
            write_response(fd, json_response(403, json_error("invalid-host")));
            return;
        }
        auto auth_it = request.headers.find("authorization");
        std::string expected = "Bearer " + token_;
        if (auth_it == request.headers.end() || !constant_time_eq(auth_it->second, expected)) {
            write_response(fd, empty_response(401));
            return;
        }
        HttpResponse response = service_.handle(request);
        write_response(fd, response);
    }

    HexService& service_;
    std::string token_;
    std::atomic<unsigned> connections_{0};
    int listen_fd_ = -1;
};

bool write_discovery(const std::string& path, uint16_t port, const std::string& token) {
    std::string temporary = path + ".tmp." + std::to_string(getpid());
    unlink(temporary.c_str());
    int fd = open(temporary.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) {
        return false;
    }
    std::ostringstream body;
    body << "{\"port\":" << port << ",\"token\":" << json_quote(token)
         << ",\"apiVersion\":\"2\",\"pid\":" << getpid() << "}\n";
    std::string data = body.str();
    bool ok = write_all(fd, data.data(), data.size());
    if (ok) {
        fsync(fd);
    }
    close(fd);
    if (!ok || rename(temporary.c_str(), path.c_str()) != 0) {
        unlink(temporary.c_str());
        return false;
    }
    chmod(path.c_str(), 0600);
    return true;
}

void run_service(const std::string& support, const std::string& model, const std::string& vad_model) {
    int lock_fd = open((support + "/hex.lock").c_str(), O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock_fd < 0) {
        log_line("could not open Hex lock");
        return;
    }
    struct LockFile {
        int fd;
        ~LockFile() { close(fd); }
    } lock{lock_fd};
    if (flock(lock.fd, LOCK_EX | LOCK_NB) != 0) {
        log_line("could not lock Hex support directory");
        return;
    }

    std::string discovery = support + "/local-api.json";
    unlink(discovery.c_str());
    HexService service(model, vad_model);
    std::string error;
    if (!service.init(error)) {
        log_line(error);
        return;
    }
    std::string token = random_token();
    HttpServer server(service, token);
    uint16_t port = 0;
    if (!server.start(port, error)) {
        log_line(error);
        return;
    }
    if (!write_discovery(discovery, port, token)) {
        log_line("could not write " + discovery);
        return;
    }
    log_line("listening on 127.0.0.1:" + std::to_string(port) + " model=" + model);
    server.serve();
}

} // namespace

extern "C" __attribute__((visibility("default")))
int opencode_hex_start(const char* support, const char* library) noexcept {
    if (g_started.exchange(true)) {
        return 0;
    }
    try {
        std::string support_models = std::string(support) + "/models/";
        std::string model = support_models + "Qwen3-ASR-0.6B-Q8_0.gguf";
        std::string vad_model = support_models + "silero-vad-v6.2-F32.gguf";
        if (access(model.c_str(), R_OK) != 0 || access(vad_model.c_str(), R_OK) != 0) {
            model = parent_dir(library) + "/hex-model/hex-model.bin";
            vad_model = parent_dir(library) + "/hex-model/silero-vad.bin";
        }
        if (access(model.c_str(), R_OK) != 0 || access(vad_model.c_str(), R_OK) != 0) {
            g_started.store(false);
            return 1;
        }
        g_support_dir = support;
        std::thread([dir = std::string(support), model = std::move(model), vad_model = std::move(vad_model)] {
            try {
                run_service(dir, model, vad_model);
            } catch (...) {
                log_line("could not initialize bundled Hex");
            }
            g_started.store(false);
        }).detach();
        return 0;
    } catch (...) {
        g_started.store(false);
        return 1;
    }
}
