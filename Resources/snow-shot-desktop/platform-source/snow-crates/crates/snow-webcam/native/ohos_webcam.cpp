#include <accesstoken/ability_access_control.h>
#include <multimedia/image_framework/image/image_native.h>
#include <multimedia/image_framework/image/image_source_native.h>
#include <multimedia/image_framework/image/picture_native.h>
#include <multimedia/image_framework/image/pixelmap_native.h>
#include <native_buffer/native_buffer.h>
#include <ohcamera/camera.h>
#include <ohcamera/camera_input.h>
#include <ohcamera/camera_manager.h>
#include <ohcamera/capture_session.h>
#include <ohcamera/photo_native.h>
#include <ohcamera/photo_output.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <map>
#include <mutex>
#include <new>
#include <string>
#include <time.h>
#include <utility>
#include <vector>

namespace {

constexpr uint32_t kMaxSourceDimension = 1024;
constexpr uint32_t kPreferredMinimumCrop = 500;
constexpr size_t kMaxImageBytes = 64u * 1024u * 1024u;
constexpr uint32_t kMaxPixelCount = 16u * 1024u * 1024u;

int64_t monotonic_now_ns() {
    struct timespec ts {};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return 0;
    }
    return static_cast<int64_t>(ts.tv_sec) * 1'000'000'000LL + static_cast<int64_t>(ts.tv_nsec);
}

void copy_error(char* error, size_t capacity, const std::string& message) {
    if (error == nullptr || capacity == 0) {
        return;
    }
    const size_t count = std::min(message.size(), capacity - 1);
    std::memcpy(error, message.data(), count);
    error[count] = '\0';
}

std::string camera_error_text(const char* operation, Camera_ErrorCode code) {
    switch (code) {
        case CAMERA_CONFLICT_CAMERA:
            return "The camera is already in use by another application.";
        case CAMERA_DEVICE_DISABLED:
            return "Camera access is disabled on this device.";
        case CAMERA_DEVICE_PREEMPTED:
            return "The camera was preempted by another application.";
        case CAMERA_SERVICE_FATAL_ERROR:
            return "The OHOS camera service is unavailable.";
        default:
            return std::string(operation) + " failed with OHOS error " +
                   std::to_string(static_cast<int>(code));
    }
}

struct FrameBuffer {
    int32_t width = 0;
    int32_t height = 0;
    int32_t stride = 0;
    int64_t timestamp_ns = 0;
    std::vector<uint8_t> rgba;
};

struct SnowOhosWebcam {
    Camera_Manager* manager = nullptr;
    Camera_Input* input = nullptr;
    Camera_CaptureSession* session = nullptr;
    Camera_PhotoOutput* photo = nullptr;
    PhotoOutput_Callbacks photoCallbacks {};
    CaptureSession_Callbacks sessionCallbacks {};
    bool inputOpened = false;
    bool photoErrorCallbackRegistered = false;
    bool photoAvailableCallbackRegistered = false;
    bool sessionCallbackRegistered = false;
    bool sessionStarted = false;
    bool preferUncompressed = false;
    bool captureInFlight = false;
    bool hasFrame = false;
    bool error = false;
    bool destroying = false;
    int32_t callbacksInFlight = 0;
    std::string errorMessage;
    FrameBuffer frame;
    std::mutex mutex;
    std::condition_variable cv;
};

std::mutex g_registryMutex;
std::condition_variable g_registryCv;
std::map<Camera_PhotoOutput*, SnowOhosWebcam*> g_registry;

SnowOhosWebcam* acquire_callback_stream(Camera_PhotoOutput* output) {
    std::lock_guard lock(g_registryMutex);
    auto it = g_registry.find(output);
    if (it == g_registry.end()) {
        return nullptr;
    }
    auto* stream = it->second;
    if (stream == nullptr || stream->destroying) {
        return nullptr;
    }
    ++stream->callbacksInFlight;
    return stream;
}

void finish_callback(SnowOhosWebcam* stream) {
    std::lock_guard lock(g_registryMutex);
    if (stream != nullptr && stream->callbacksInFlight > 0) {
        --stream->callbacksInFlight;
        if (stream->callbacksInFlight == 0) {
            g_registryCv.notify_all();
        }
    }
}

void set_stream_error(SnowOhosWebcam* stream, const std::string& message) {
    {
        std::lock_guard lock(stream->mutex);
        if (!stream->error) {
            stream->error = true;
            stream->errorMessage = message;
        }
        stream->captureInFlight = false;
    }
    stream->cv.notify_all();
}

bool pixelmap_to_rgba(OH_PixelmapNative* pixelmap, std::vector<uint8_t>& rgba, int32_t& width,
                      int32_t& height, std::string& error) {
    if (pixelmap == nullptr) {
        error = "OHOS webcam returned an empty image.";
        return false;
    }
    OH_Pixelmap_ImageInfo* info = nullptr;
    if (OH_PixelmapImageInfo_Create(&info) != IMAGE_SUCCESS || info == nullptr) {
        error = "OHOS webcam image info creation failed.";
        return false;
    }
    bool ok = false;
    uint32_t imageWidth = 0;
    uint32_t imageHeight = 0;
    if (OH_PixelmapNative_GetImageInfo(pixelmap, info) != IMAGE_SUCCESS ||
        OH_PixelmapImageInfo_GetWidth(info, &imageWidth) != IMAGE_SUCCESS ||
        OH_PixelmapImageInfo_GetHeight(info, &imageHeight) != IMAGE_SUCCESS) {
        error = "OHOS webcam image info query failed.";
    } else if (imageWidth == 0 || imageHeight == 0 || imageWidth > 8192 || imageHeight > 8192) {
        error = "OHOS webcam returned invalid frame dimensions.";
    } else if (static_cast<uint64_t>(imageWidth) * imageHeight > kMaxPixelCount) {
        error = "OHOS webcam frame dimensions are too large.";
    } else {
        const size_t pixelCount = static_cast<size_t>(imageWidth) * imageHeight;
        std::vector<uint8_t> argb(pixelCount * 4);
        size_t bufferSize = argb.size();
        const Image_ErrorCode result =
            OH_PixelmapNative_GetArgbPixels(pixelmap, argb.data(), &bufferSize);
        if (result != IMAGE_SUCCESS || bufferSize < argb.size()) {
            error = "OHOS webcam ARGB conversion failed with OHOS error " +
                    std::to_string(static_cast<int>(result));
        } else {
            rgba.resize(pixelCount * 4);
            for (size_t index = 0; index < pixelCount; ++index) {
                const uint8_t* source = argb.data() + index * 4;
                uint8_t* target = rgba.data() + index * 4;
                target[0] = source[1];
                target[1] = source[2];
                target[2] = source[3];
                target[3] = source[0] == 0 ? 255 : source[0];
            }
            width = static_cast<int32_t>(imageWidth);
            height = static_cast<int32_t>(imageHeight);
            ok = true;
        }
    }
    OH_PixelmapImageInfo_Release(info);
    return ok;
}

bool looks_like_image(const std::vector<uint8_t>& bytes) {
    if (bytes.size() >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
        return true;
    }
    if (bytes.size() >= 12 && std::memcmp(bytes.data() + 4, "ftyp", 4) == 0) {
        return true;
    }
    return bytes.size() >= 8 && bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E &&
           bytes[3] == 0x47;
}

bool extract_image_bytes(OH_ImageNative* image, std::vector<uint8_t>& output, std::string& error) {
    if (image == nullptr) {
        error = "OHOS webcam photo did not contain an image.";
        return false;
    }
    size_t typeCount = 0;
    if (OH_ImageNative_GetComponentTypes(image, nullptr, &typeCount) != IMAGE_SUCCESS ||
        typeCount == 0 || typeCount > 64) {
        error = "OHOS webcam photo has no image components.";
        return false;
    }
    std::vector<uint32_t> componentStorage(typeCount, 0);
    uint32_t* types = componentStorage.data();
    size_t reported = typeCount;
    if (OH_ImageNative_GetComponentTypes(image, &types, &reported) != IMAGE_SUCCESS ||
        types == nullptr || reported == 0) {
        error = "OHOS webcam component query failed.";
        return false;
    }
    std::vector<uint32_t> components(types, types + reported);

    std::vector<uint8_t> fallback;
    for (const uint32_t component : components) {
        OH_NativeBuffer* buffer = nullptr;
        if (OH_ImageNative_GetByteBuffer(image, component, &buffer) != IMAGE_SUCCESS ||
            buffer == nullptr) {
            continue;
        }
        size_t bufferSize = 0;
        if (OH_ImageNative_GetBufferSize(image, component, &bufferSize) != IMAGE_SUCCESS) {
            bufferSize = 0;
        }
        if (bufferSize == 0) {
            OH_NativeBuffer_Config config {};
            OH_NativeBuffer_GetConfig(buffer, &config);
            if (config.stride > 0 && config.height > 0) {
                bufferSize = static_cast<size_t>(config.stride) *
                             static_cast<size_t>(config.height);
            }
        }
        if (bufferSize == 0 || bufferSize > kMaxImageBytes) {
            continue;
        }
        void* address = nullptr;
        if (OH_NativeBuffer_Map(buffer, &address) != 0 || address == nullptr) {
            continue;
        }
        std::vector<uint8_t> candidate(bufferSize);
        std::memcpy(candidate.data(), address, bufferSize);
        OH_NativeBuffer_Unmap(buffer);

        if (looks_like_image(candidate)) {
            output = std::move(candidate);
            return true;
        }
        if (fallback.empty()) {
            fallback = std::move(candidate);
        }
    }
    if (!fallback.empty()) {
        output = std::move(fallback);
        return true;
    }
    error = "OHOS webcam photo buffer is empty.";
    return false;
}

bool decode_image_bytes(const std::vector<uint8_t>& bytes, std::vector<uint8_t>& rgba,
                        int32_t& width, int32_t& height, std::string& error) {
    OH_ImageSourceNative* source = nullptr;
    if (OH_ImageSourceNative_CreateFromData(const_cast<uint8_t*>(bytes.data()), bytes.size(),
                                            &source) != IMAGE_SUCCESS ||
        source == nullptr) {
        error = "OHOS webcam image source creation failed.";
        return false;
    }
    bool ok = false;
    OH_PixelmapNative* pixelmap = nullptr;
    OH_DecodingOptions* options = nullptr;
    OH_ImageSource_Info* info = nullptr;
    do {
        if (OH_DecodingOptions_Create(&options) != IMAGE_SUCCESS || options == nullptr) {
            error = "OHOS webcam decode options creation failed.";
            break;
        }
        (void)OH_DecodingOptions_SetPixelFormat(options, PIXEL_FORMAT_RGBA_8888);
        if (OH_ImageSourceInfo_Create(&info) == IMAGE_SUCCESS && info != nullptr &&
            OH_ImageSourceNative_GetImageInfo(source, 0, info) == IMAGE_SUCCESS) {
            uint32_t sourceWidth = 0;
            uint32_t sourceHeight = 0;
            if (OH_ImageSourceInfo_GetWidth(info, &sourceWidth) == IMAGE_SUCCESS &&
                OH_ImageSourceInfo_GetHeight(info, &sourceHeight) == IMAGE_SUCCESS &&
                sourceWidth > 0 && sourceHeight > 0) {
                const uint32_t maxSide = std::max(sourceWidth, sourceHeight);
                if (maxSide > kMaxSourceDimension) {
                    const uint64_t scaledWidth =
                        (static_cast<uint64_t>(sourceWidth) * kMaxSourceDimension + maxSide / 2) /
                        maxSide;
                    const uint64_t scaledHeight =
                        (static_cast<uint64_t>(sourceHeight) * kMaxSourceDimension + maxSide / 2) /
                        maxSide;
                    Image_Size desired {};
                    desired.width =
                        static_cast<uint32_t>(std::max<uint64_t>(1, scaledWidth));
                    desired.height =
                        static_cast<uint32_t>(std::max<uint64_t>(1, scaledHeight));
                    (void)OH_DecodingOptions_SetDesiredSize(options, &desired);
                }
            }
        }
        if (OH_ImageSourceNative_CreatePixelmap(source, options, &pixelmap) != IMAGE_SUCCESS ||
            pixelmap == nullptr) {
            error = "OHOS webcam image decode failed.";
            break;
        }
        ok = pixelmap_to_rgba(pixelmap, rgba, width, height, error);
    } while (false);
    if (pixelmap != nullptr) {
        static_cast<void>(OH_PixelmapNative_Release(pixelmap));
        static_cast<void>(OH_PixelmapNative_Destroy(&pixelmap));
    }
    if (info != nullptr) {
        OH_ImageSourceInfo_Release(info);
    }
    if (options != nullptr) {
        OH_DecodingOptions_Release(options);
    }
    OH_ImageSourceNative_Release(source);
    return ok;
}

bool photo_to_frame(SnowOhosWebcam* stream, OH_PhotoNative* photo, FrameBuffer& frame,
                    std::string& error) {
    std::vector<uint8_t> rgba;
    int32_t width = 0;
    int32_t height = 0;
    bool converted = false;

    if (stream->preferUncompressed) {
        OH_PictureNative* picture = nullptr;
        if (OH_PhotoNative_GetUncompressedImage(photo, &picture) == CAMERA_OK &&
            picture != nullptr) {
            OH_PixelmapNative* pixelmap = nullptr;
            if (OH_PictureNative_GetMainPixelmap(picture, &pixelmap) == IMAGE_SUCCESS &&
                pixelmap != nullptr) {
                converted = pixelmap_to_rgba(pixelmap, rgba, width, height, error);
            }
            if (pixelmap != nullptr) {
                static_cast<void>(OH_PixelmapNative_Release(pixelmap));
                static_cast<void>(OH_PixelmapNative_Destroy(&pixelmap));
            }
            static_cast<void>(OH_PictureNative_Release(picture));
        }
    }
    if (!converted) {
        error.clear();
        OH_ImageNative* image = nullptr;
        if (OH_PhotoNative_GetMainImage(photo, &image) != CAMERA_OK || image == nullptr) {
            error = "OHOS webcam photo did not contain an image.";
            return false;
        }
        std::vector<uint8_t> bytes;
        // OH_PhotoNative owns the main image; OH_PhotoNative_Release frees it.
        if (!extract_image_bytes(image, bytes, error) ||
            !decode_image_bytes(bytes, rgba, width, height, error)) {
            return false;
        }
    }

    frame.width = width;
    frame.height = height;
    frame.stride = width * 4;
    frame.timestamp_ns = monotonic_now_ns();
    frame.rgba = std::move(rgba);
    return true;
}

void on_photo_available(Camera_PhotoOutput* output, OH_PhotoNative* photo) {
    SnowOhosWebcam* stream = acquire_callback_stream(output);
    if (stream == nullptr) {
        if (photo != nullptr) {
            OH_PhotoNative_Release(photo);
        }
        return;
    }
    FrameBuffer frame;
    std::string error;
    if (photo == nullptr) {
        error = "OHOS webcam returned an empty photo callback.";
    } else {
        photo_to_frame(stream, photo, frame, error);
        OH_PhotoNative_Release(photo);
    }
    if (error.empty()) {
        {
            std::lock_guard lock(stream->mutex);
            stream->frame = std::move(frame);
            stream->hasFrame = true;
            stream->captureInFlight = false;
        }
        stream->cv.notify_all();
    } else {
        set_stream_error(stream, error);
    }
    finish_callback(stream);
}

void on_photo_error(Camera_PhotoOutput* output, Camera_ErrorCode errorCode) {
    SnowOhosWebcam* stream = acquire_callback_stream(output);
    if (stream == nullptr) {
        return;
    }
    set_stream_error(stream, camera_error_text("OHOS webcam photo output", errorCode));
    finish_callback(stream);
}

void on_session_error(Camera_CaptureSession* session, Camera_ErrorCode errorCode) {
    std::vector<SnowOhosWebcam*> streams;
    {
        std::lock_guard lock(g_registryMutex);
        for (const auto& entry : g_registry) {
            SnowOhosWebcam* stream = entry.second;
            if (stream != nullptr && !stream->destroying && stream->session == session) {
                ++stream->callbacksInFlight;
                streams.push_back(stream);
            }
        }
    }
    for (SnowOhosWebcam* stream : streams) {
        set_stream_error(stream, camera_error_text("OHOS webcam capture session", errorCode));
        finish_callback(stream);
    }
}

bool choose_photo_profile(Camera_OutputCapability* capability, Camera_Profile& selected,
                          std::string& error) {
    if (capability == nullptr || capability->photoProfiles == nullptr ||
        capability->photoProfilesSize == 0) {
        error = "OHOS webcam has no photo output profiles.";
        return false;
    }
    const Camera_Profile* best = nullptr;
    uint64_t bestScore = std::numeric_limits<uint64_t>::max();
    for (uint32_t index = 0; index < capability->photoProfilesSize; ++index) {
        const Camera_Profile* profile = capability->photoProfiles[index];
        if (profile == nullptr || profile->size.width == 0 || profile->size.height == 0) {
            continue;
        }
        int formatRank = 0;
        switch (profile->format) {
            case CAMERA_FORMAT_JPEG:
                formatRank = 0;
                break;
            case CAMERA_FORMAT_HEIC:
                formatRank = 1;
                break;
            case CAMERA_FORMAT_RGBA_8888:
            case CAMERA_FORMAT_YUV_420_SP:
                formatRank = 2;
                break;
            default:
                continue;
        }
        const uint64_t minSide = std::min<uint64_t>(profile->size.width, profile->size.height);
        const uint64_t maxSide = std::max<uint64_t>(profile->size.width, profile->size.height);
        uint64_t penalty = 0;
        if (minSide < kPreferredMinimumCrop) {
            penalty += (kPreferredMinimumCrop - minSide) * 1'000'000ULL;
        }
        if (maxSide > 1920) {
            penalty += (maxSide - 1920) * 1'000'000ULL;
        }
        penalty += maxSide > kMaxSourceDimension ? maxSide - kMaxSourceDimension
                                                 : kMaxSourceDimension - maxSide;
        const uint64_t score =
            static_cast<uint64_t>(formatRank) * 1'000'000'000'000ULL + penalty;
        if (score < bestScore) {
            bestScore = score;
            best = profile;
        }
    }
    if (best == nullptr) {
        error = "OHOS webcam has no supported photo output profile.";
        return false;
    }
    selected = *best;
    return true;
}

void cleanup_handle(SnowOhosWebcam* stream) {
    if (stream == nullptr) {
        return;
    }
    {
        std::unique_lock lock(g_registryMutex);
        stream->destroying = true;
        for (auto it = g_registry.begin(); it != g_registry.end();) {
            if (it->second == stream) {
                it = g_registry.erase(it);
            } else {
                ++it;
            }
        }
        g_registryCv.wait(lock, [stream] { return stream->callbacksInFlight == 0; });
    }
    if (stream->session != nullptr) {
        if (stream->sessionStarted) {
            (void)OH_CaptureSession_Stop(stream->session);
            stream->sessionStarted = false;
        }
        if (stream->sessionCallbackRegistered) {
            (void)OH_CaptureSession_UnregisterCallback(stream->session,
                                                       &stream->sessionCallbacks);
            stream->sessionCallbackRegistered = false;
        }
    }
    if (stream->photo != nullptr) {
        if (stream->photoAvailableCallbackRegistered) {
            (void)OH_PhotoOutput_UnregisterPhotoAvailableCallback(stream->photo,
                                                                 on_photo_available);
            stream->photoAvailableCallbackRegistered = false;
        }
        if (stream->photoErrorCallbackRegistered) {
            (void)OH_PhotoOutput_UnregisterCallback(stream->photo, &stream->photoCallbacks);
            stream->photoErrorCallbackRegistered = false;
        }
    }
    if (stream->input != nullptr && stream->inputOpened) {
        (void)OH_CameraInput_Close(stream->input);
        stream->inputOpened = false;
    }
    if (stream->photo != nullptr) {
        (void)OH_PhotoOutput_Release(stream->photo);
        stream->photo = nullptr;
    }
    if (stream->session != nullptr) {
        (void)OH_CaptureSession_Release(stream->session);
        stream->session = nullptr;
    }
    if (stream->input != nullptr) {
        (void)OH_CameraInput_Release(stream->input);
        stream->input = nullptr;
    }
    if (stream->manager != nullptr) {
        (void)OH_Camera_DeleteCameraManager(stream->manager);
        stream->manager = nullptr;
    }
    delete stream;
}

} // namespace

extern "C" {

struct SnowOhosWebcamFrame {
    uint8_t* data;
    int32_t size;
    int32_t width;
    int32_t height;
    int32_t stride;
    int64_t timestamp_ns;
};

int64_t snow_ohos_webcam_now_ns() {
    return monotonic_now_ns();
}

SnowOhosWebcam* snow_ohos_webcam_open(char* error, size_t error_capacity) {
    auto* stream = new (std::nothrow) SnowOhosWebcam;
    if (stream == nullptr) {
        copy_error(error, error_capacity, "OHOS webcam allocation failed.");
        return nullptr;
    }
    std::string failure;
    Camera_Device* cameras = nullptr;
    uint32_t cameraCount = 0;
    Camera_OutputCapability* capability = nullptr;
    do {
        if (!OH_AT_CheckSelfPermission("ohos.permission.CAMERA")) {
            failure =
                "Camera access was denied. Enable camera permission for Snow Shot in "
                "system settings.";
            break;
        }
        Camera_ErrorCode result = OH_Camera_GetCameraManager(&stream->manager);
        if (result != CAMERA_OK || stream->manager == nullptr) {
            failure = camera_error_text("OHOS camera manager", result);
            break;
        }
        result = OH_CameraManager_GetSupportedCameras(stream->manager, &cameras, &cameraCount);
        if (result != CAMERA_OK || cameras == nullptr || cameraCount == 0) {
            failure = result == CAMERA_OK
                          ? "No camera is available on this device."
                          : camera_error_text("OHOS camera enumeration", result);
            break;
        }
        uint32_t selected = 0;
        for (uint32_t index = 0; index < cameraCount; ++index) {
            if (cameras[index].cameraPosition == CAMERA_POSITION_FRONT) {
                selected = index;
                break;
            }
        }
        result = OH_CameraManager_CreateCameraInput(stream->manager, &cameras[selected],
                                                    &stream->input);
        if (result != CAMERA_OK || stream->input == nullptr) {
            failure = camera_error_text("OHOS camera input creation", result);
            break;
        }
        result = OH_CameraInput_Open(stream->input);
        if (result != CAMERA_OK) {
            failure = result == CAMERA_SERVICE_FATAL_ERROR
                          ? "Camera access was denied or the OHOS camera service is "
                            "unavailable. Enable camera permission for Snow Shot in system "
                            "settings."
                          : camera_error_text("OHOS camera open", result);
            break;
        }
        stream->inputOpened = true;
        result = OH_CameraManager_GetSupportedCameraOutputCapability(
            stream->manager, &cameras[selected], &capability);
        if (result != CAMERA_OK || capability == nullptr) {
            failure = camera_error_text("OHOS camera capability query", result);
            break;
        }
        Camera_Profile profile {};
        if (!choose_photo_profile(capability, profile, failure)) {
            break;
        }
        stream->preferUncompressed = profile.format != CAMERA_FORMAT_JPEG &&
                                     profile.format != CAMERA_FORMAT_HEIC;
        result = OH_CameraManager_CreatePhotoOutputWithoutSurface(stream->manager, &profile,
                                                                  &stream->photo);
        if (result != CAMERA_OK || stream->photo == nullptr) {
            failure = camera_error_text("OHOS webcam photo output creation", result);
            break;
        }
        result = OH_CameraManager_CreateCaptureSession(stream->manager, &stream->session);
        if (result != CAMERA_OK || stream->session == nullptr) {
            failure = camera_error_text("OHOS webcam session creation", result);
            break;
        }
        stream->photoCallbacks = {};
        stream->photoCallbacks.onError = on_photo_error;
        result = OH_PhotoOutput_RegisterCallback(stream->photo, &stream->photoCallbacks);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam callback registration", result);
            break;
        }
        stream->photoErrorCallbackRegistered = true;
        result = OH_PhotoOutput_RegisterPhotoAvailableCallback(stream->photo,
                                                               on_photo_available);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam photo callback registration", result);
            break;
        }
        stream->photoAvailableCallbackRegistered = true;
        stream->sessionCallbacks = {};
        stream->sessionCallbacks.onError = on_session_error;
        result = OH_CaptureSession_RegisterCallback(stream->session, &stream->sessionCallbacks);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session callback registration", result);
            break;
        }
        stream->sessionCallbackRegistered = true;
        result = OH_CaptureSession_SetSessionMode(stream->session, NORMAL_PHOTO);
        if (result != CAMERA_OK && result != CAMERA_OPERATION_NOT_ALLOWED) {
            failure = camera_error_text("OHOS webcam session mode", result);
            break;
        }
        result = OH_CaptureSession_BeginConfig(stream->session);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session begin config", result);
            break;
        }
        result = OH_CaptureSession_AddInput(stream->session, stream->input);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session input", result);
            break;
        }
        result = OH_CaptureSession_AddPhotoOutput(stream->session, stream->photo);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session photo output", result);
            break;
        }
        result = OH_CaptureSession_CommitConfig(stream->session);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session commit", result);
            break;
        }
        {
            std::lock_guard lock(g_registryMutex);
            g_registry[stream->photo] = stream;
        }
        result = OH_CaptureSession_Start(stream->session);
        if (result != CAMERA_OK) {
            failure = camera_error_text("OHOS webcam session start", result);
            break;
        }
        stream->sessionStarted = true;
    } while (false);

    if (capability != nullptr && stream->manager != nullptr) {
        (void)OH_CameraManager_DeleteSupportedCameraOutputCapability(stream->manager, capability);
    }
    if (cameras != nullptr && stream->manager != nullptr) {
        (void)OH_CameraManager_DeleteSupportedCameras(stream->manager, cameras, cameraCount);
    }
    if (!failure.empty()) {
        copy_error(error, error_capacity, failure);
        cleanup_handle(stream);
        return nullptr;
    }
    return stream;
}

int32_t snow_ohos_webcam_poll(SnowOhosWebcam* stream, int64_t timeout_ms,
                              SnowOhosWebcamFrame* output, char* error, size_t error_capacity) {
    if (output != nullptr) {
        *output = {};
    }
    if (stream == nullptr || output == nullptr) {
        copy_error(error, error_capacity, "OHOS webcam handle is null.");
        return -1;
    }
    if (timeout_ms < 0) {
        timeout_ms = 0;
    } else if (timeout_ms > 1000) {
        timeout_ms = 1000;
    }
    bool startCapture = false;
    {
        std::lock_guard lock(stream->mutex);
        if (stream->error) {
            copy_error(error, error_capacity, stream->errorMessage);
            return -1;
        }
        if (!stream->hasFrame && !stream->captureInFlight) {
            stream->captureInFlight = true;
            startCapture = true;
        }
    }
    if (startCapture) {
        const Camera_ErrorCode result = OH_PhotoOutput_Capture(stream->photo);
        if (result != CAMERA_OK) {
            const std::string message =
                camera_error_text("OHOS webcam capture", result);
            {
                std::lock_guard lock(stream->mutex);
                stream->captureInFlight = false;
                if (!stream->error) {
                    stream->error = true;
                    stream->errorMessage = message;
                }
            }
            stream->cv.notify_all();
            copy_error(error, error_capacity, message);
            return -1;
        }
    }
    std::unique_lock lock(stream->mutex);
    if (!stream->hasFrame && !stream->error && timeout_ms > 0) {
        stream->cv.wait_for(lock, std::chrono::milliseconds(timeout_ms),
                            [stream] { return stream->hasFrame || stream->error; });
    }
    if (stream->error) {
        copy_error(error, error_capacity, stream->errorMessage);
        return -1;
    }
    if (!stream->hasFrame) {
        return 0;
    }
    const size_t byteCount = stream->frame.rgba.size();
    auto* data = static_cast<uint8_t*>(std::malloc(byteCount));
    if (data == nullptr) {
        stream->error = true;
        stream->errorMessage = "OHOS webcam frame allocation failed.";
        stream->captureInFlight = false;
        lock.unlock();
        copy_error(error, error_capacity, "OHOS webcam frame allocation failed.");
        return -1;
    }
    std::memcpy(data, stream->frame.rgba.data(), byteCount);
    output->data = data;
    output->size = static_cast<int32_t>(std::min<size_t>(byteCount, INT32_MAX));
    output->width = stream->frame.width;
    output->height = stream->frame.height;
    output->stride = stream->frame.stride;
    output->timestamp_ns = stream->frame.timestamp_ns;
    stream->hasFrame = false;
    return 1;
}

void snow_ohos_webcam_frame_free(SnowOhosWebcamFrame* frame) {
    if (frame == nullptr) {
        return;
    }
    if (frame->data != nullptr) {
        std::free(frame->data);
        frame->data = nullptr;
    }
    frame->size = 0;
}

void snow_ohos_webcam_destroy(SnowOhosWebcam* stream) {
    cleanup_handle(stream);
}

} // extern "C"
