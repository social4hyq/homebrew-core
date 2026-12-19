#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <mutex>
#include <new>
#include <vector>

#include <multimedia/image_framework/image/pixelmap_native.h>
#include <window_manager/oh_display_capture.h>
#include <window_manager/oh_display_manager.h>
#include <window_manager/oh_window.h>
#include <window_manager/oh_window_comm.h>

struct SnowCaptureOhosDisplayInfo {
    uint64_t display_id;
    int32_t x;
    int32_t y;
    uint32_t width;
    uint32_t height;
    float virtual_pixel_ratio;
    uint8_t is_primary;
    uint8_t reserved[3];
};

struct SnowCaptureOhosWindowInfo {
    int32_t x;
    int32_t y;
    uint32_t width;
    uint32_t height;
};

struct SnowCaptureOhosFrame {
    size_t pixel_len;
    uint32_t width;
    uint32_t height;
    uint32_t stride;
    int32_t pixel_format;
};

constexpr int32_t SNOW_CAPTURE_BUFFER_TOO_SMALL = -1001;

namespace {

struct WindowGeometryHint {
    std::mutex mutex;
    int32_t window_id = 0;
    int32_t x = 0;
    int32_t y = 0;
    uint32_t width = 0;
    uint32_t height = 0;
};

WindowGeometryHint& window_geometry_hint() {
    static auto* hint = new WindowGeometryHint;
    return *hint;
}

int32_t read_pixelmap_data(OH_PixelmapNative* pixelmap, uint8_t* pixels, size_t capacity,
                           SnowCaptureOhosFrame* output) {
    if (pixelmap == nullptr || output == nullptr || (pixels == nullptr && capacity != 0)) {
        if (output != nullptr) {
            *output = {};
        }
        return DISPLAY_MANAGER_ERROR_INVALID_PARAM;
    }
    *output = {};

    OH_Pixelmap_ImageInfo* info = nullptr;
    int32_t result = OH_PixelmapImageInfo_Create(&info);
    if (result == IMAGE_SUCCESS && info == nullptr) {
        result = IMAGE_UNKNOWN_ERROR;
    }
    if (result == IMAGE_SUCCESS) {
        result = OH_PixelmapNative_GetImageInfo(pixelmap, info);
    }
    if (result == IMAGE_SUCCESS) {
        result = OH_PixelmapImageInfo_GetWidth(info, &output->width);
    }
    if (result == IMAGE_SUCCESS) {
        result = OH_PixelmapImageInfo_GetHeight(info, &output->height);
    }
    if (result == IMAGE_SUCCESS) {
        result = OH_PixelmapImageInfo_GetRowStride(info, &output->stride);
    }
    if (result == IMAGE_SUCCESS) {
        result = OH_PixelmapImageInfo_GetPixelFormat(info, &output->pixel_format);
    }
    if (info != nullptr) {
        static_cast<void>(OH_PixelmapImageInfo_Release(info));
    }
    if (result != IMAGE_SUCCESS || output->width == 0 || output->height == 0 ||
        output->stride < static_cast<size_t>(output->width) * 4 ||
        (output->pixel_format != PIXEL_FORMAT_RGBA_8888 &&
         output->pixel_format != PIXEL_FORMAT_BGRA_8888)) {
        *output = {};
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }

    const size_t rowBytes = static_cast<size_t>(output->width) * 4;
    if (output->height > std::numeric_limits<size_t>::max() / rowBytes) {
        *output = {};
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }
    const size_t packedSize = rowBytes * output->height;
    if (output->stride > std::numeric_limits<size_t>::max() / output->height) {
        *output = {};
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }
    const size_t nativeSize = static_cast<size_t>(output->stride) * output->height;
    output->pixel_len = nativeSize;
    if (capacity < packedSize) {
        return SNOW_CAPTURE_BUFFER_TOO_SMALL;
    }
    if (pixels == nullptr) {
        *output = {};
        return DISPLAY_MANAGER_ERROR_INVALID_PARAM;
    }

    size_t readSize = nativeSize;
    if (output->stride == rowBytes) {
        result = OH_PixelmapNative_ReadPixels(pixelmap, pixels, &readSize);
    } else {
        auto nativePixels = std::unique_ptr<uint8_t[]>(new (std::nothrow) uint8_t[nativeSize]);
        if (!nativePixels) {
            *output = {};
            return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
        }
        result = OH_PixelmapNative_ReadPixels(pixelmap, nativePixels.get(), &readSize);
        if (result == IMAGE_SUCCESS && readSize == nativeSize) {
            for (uint32_t row = 0; row < output->height; ++row) {
                std::memcpy(pixels + static_cast<size_t>(row) * rowBytes,
                            nativePixels.get() + static_cast<size_t>(row) * output->stride,
                            rowBytes);
            }
        }
    }
    if (result != IMAGE_SUCCESS || readSize != nativeSize) {
        *output = {};
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }
    output->pixel_len = readSize;
    return DISPLAY_MANAGER_OK;
}

bool read_snapshot_pixelmap(OH_PixelmapNative* pixelmap, SnowCaptureOhosFrame* frame,
                             std::vector<uint8_t>* packed) {
    if (pixelmap == nullptr || frame == nullptr || packed == nullptr) {
        return false;
    }
    *frame = {};
    packed->clear();

    OH_Pixelmap_ImageInfo* info = nullptr;
    if (OH_PixelmapImageInfo_Create(&info) != IMAGE_SUCCESS || info == nullptr) {
        return false;
    }
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t stride = 0;
    int32_t format = PIXEL_FORMAT_UNKNOWN;
    const bool infoOk =
        OH_PixelmapNative_GetImageInfo(pixelmap, info) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetWidth(info, &width) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetHeight(info, &height) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetRowStride(info, &stride) == IMAGE_SUCCESS &&
        OH_PixelmapImageInfo_GetPixelFormat(info, &format) == IMAGE_SUCCESS;
    static_cast<void>(OH_PixelmapImageInfo_Release(info));
    if (!infoOk || width == 0 || height == 0 ||
        width > static_cast<uint32_t>(std::numeric_limits<int32_t>::max()) ||
        height > static_cast<uint32_t>(std::numeric_limits<int32_t>::max()) ||
        (format != PIXEL_FORMAT_RGBA_8888 && format != PIXEL_FORMAT_BGRA_8888)) {
        return false;
    }
    const size_t rowBytes = static_cast<size_t>(width) * 4;
    if (stride < rowBytes || height > std::numeric_limits<size_t>::max() / rowBytes ||
        stride > std::numeric_limits<size_t>::max() / height) {
        return false;
    }
    const size_t nativeSize = static_cast<size_t>(stride) * height;
    const size_t packedSize = rowBytes * height;
    uint32_t allocationSize = 0;
    if (OH_PixelmapNative_GetAllocationByteCount(pixelmap, &allocationSize) != IMAGE_SUCCESS ||
        static_cast<uint64_t>(stride) * (height - 1) + rowBytes >
            static_cast<uint64_t>(allocationSize)) {
        return false;
    }
    void* data = nullptr;
    if (OH_PixelmapNative_AccessPixels(pixelmap, &data) != IMAGE_SUCCESS || data == nullptr) {
        return false;
    }
    packed->resize(packedSize);
    const auto* source = static_cast<const uint8_t*>(data);
    for (uint32_t row = 0; row < height; ++row) {
        std::memcpy(packed->data() + static_cast<size_t>(row) * rowBytes,
                    source + static_cast<size_t>(row) * stride, rowBytes);
    }
    static_cast<void>(OH_PixelmapNative_UnaccessPixels(pixelmap));

    frame->pixel_len = nativeSize;
    frame->width = width;
    frame->height = height;
    frame->stride = stride;
    frame->pixel_format = format;
    return true;
}

struct CreatedPixelMap {
    OH_PixelmapNative* pointer = nullptr;

    CreatedPixelMap() = default;
    CreatedPixelMap(const CreatedPixelMap&) = delete;
    CreatedPixelMap& operator=(const CreatedPixelMap&) = delete;
    ~CreatedPixelMap() {
        if (pointer != nullptr) {
            static_cast<void>(OH_PixelmapNative_Release(pointer));
            static_cast<void>(OH_PixelmapNative_Destroy(&pointer));
        }
    }
};

struct PixelMapOptions {
    OH_Pixelmap_InitializationOptions* pointer = nullptr;

    PixelMapOptions() = default;
    PixelMapOptions(const PixelMapOptions&) = delete;
    PixelMapOptions& operator=(const PixelMapOptions&) = delete;
    ~PixelMapOptions() {
        if (pointer != nullptr) {
            static_cast<void>(OH_PixelmapInitializationOptions_Release(pointer));
        }
    }
};

} // namespace

extern "C" void snow_capture_ohos_set_window_geometry(int32_t window_id, int32_t x, int32_t y,
                                                      uint32_t width, uint32_t height) {
    auto& hint = window_geometry_hint();
    const std::lock_guard lock(hint.mutex);
    hint.window_id = window_id;
    hint.x = x;
    hint.y = y;
    hint.width = width;
    hint.height = height;
}

extern "C" void snow_capture_ohos_clear_window_geometry(int32_t window_id) {
    auto& hint = window_geometry_hint();
    const std::lock_guard lock(hint.mutex);
    if (hint.window_id == window_id) {
        hint.window_id = 0;
        hint.width = 0;
        hint.height = 0;
    }
}

extern "C" int32_t snow_capture_ohos_displays(SnowCaptureOhosDisplayInfo* output, size_t capacity,
                                              size_t* out_count) {
    if (out_count == nullptr) {
        return DISPLAY_MANAGER_ERROR_INVALID_PARAM;
    }
    *out_count = 0;

    uint64_t defaultDisplayId = 0;
    const auto defaultResult = OH_NativeDisplayManager_GetDefaultDisplayId(&defaultDisplayId);
    if (defaultResult != DISPLAY_MANAGER_OK) {
        return defaultResult;
    }

    NativeDisplayManager_DisplaysInfo* allDisplays = nullptr;
    const auto createResult = OH_NativeDisplayManager_CreateAllDisplays(&allDisplays);
    if (createResult != DISPLAY_MANAGER_OK) {
        return createResult;
    }
    if (allDisplays == nullptr) {
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }
    struct DisplaysGuard {
        NativeDisplayManager_DisplaysInfo* value;
        ~DisplaysGuard() {
            if (value != nullptr) {
                OH_NativeDisplayManager_DestroyAllDisplays(value);
            }
        }
    } guard{allDisplays};

    if (allDisplays->displaysLength > 0 && allDisplays->displaysInfo == nullptr) {
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }

    size_t count = 0;
    for (uint32_t index = 0; index < allDisplays->displaysLength; ++index) {
        const auto& display = allDisplays->displaysInfo[index];
        if (!display.isAlive || display.width <= 0 || display.height <= 0) {
            continue;
        }
        NativeDisplayManager_SourceMode sourceMode = DISPLAY_SOURCE_MODE_NONE;
        if (OH_NativeDisplayManager_GetDisplaySourceMode(display.id, &sourceMode) ==
                DISPLAY_MANAGER_OK &&
            (sourceMode == DISPLAY_SOURCE_MODE_MIRROR || sourceMode == DISPLAY_SOURCE_MODE_ALONE)) {
            continue;
        }

        if (output != nullptr && count < capacity) {
            int32_t x = 0;
            int32_t y = 0;
            const auto positionResult =
                OH_NativeDisplayManager_GetDisplayPosition(display.id, &x, &y);
            if (positionResult != DISPLAY_MANAGER_OK && display.id != defaultDisplayId &&
                positionResult != DISPLAY_MANAGER_ERROR_DEVICE_NOT_SUPPORTED &&
                positionResult != DISPLAY_MANAGER_ERROR_NOT_SYSTEM_APP) {
                return positionResult;
            }
            float ratio = display.densityPixels;
            if (!std::isfinite(ratio) || ratio <= 0.0F) {
                ratio = 1.0F;
                if (display.id == defaultDisplayId) {
                    float defaultRatio = 1.0F;
                    if (OH_NativeDisplayManager_GetDefaultDisplayVirtualPixelRatio(&defaultRatio) ==
                            DISPLAY_MANAGER_OK &&
                        std::isfinite(defaultRatio) && defaultRatio > 0.0F) {
                        ratio = defaultRatio;
                    }
                }
            }
            auto& entry = output[count];
            entry.display_id = display.id;
            entry.x = x;
            entry.y = y;
            entry.width = static_cast<uint32_t>(display.width);
            entry.height = static_cast<uint32_t>(display.height);
            entry.virtual_pixel_ratio = ratio;
            entry.is_primary = display.id == defaultDisplayId ? 1U : 0U;
            entry.reserved[0] = 0;
            entry.reserved[1] = 0;
            entry.reserved[2] = 0;
        }
        ++count;
    }
    *out_count = count;
    if (output == nullptr || capacity < count) {
        return SNOW_CAPTURE_BUFFER_TOO_SMALL;
    }
    return DISPLAY_MANAGER_OK;
}

extern "C" int32_t snow_capture_ohos_capture(uint64_t display_id, uint8_t* pixels, size_t capacity,
                                             SnowCaptureOhosFrame* output) {
    if (output == nullptr || (pixels == nullptr && capacity != 0) ||
        display_id > std::numeric_limits<uint32_t>::max()) {
        return DISPLAY_MANAGER_ERROR_INVALID_PARAM;
    }
    *output = {};
    OH_PixelmapNative* pixelmap = nullptr;
    const auto captureResult =
        OH_NativeDisplayManager_CaptureScreenPixelmap(static_cast<uint32_t>(display_id), &pixelmap);
    if (captureResult != DISPLAY_MANAGER_OK) {
        if (pixelmap != nullptr) {
            static_cast<void>(OH_PixelmapNative_Release(pixelmap));
            static_cast<void>(OH_PixelmapNative_Destroy(&pixelmap));
        }
        return captureResult;
    }
    if (pixelmap == nullptr) {
        return DISPLAY_MANAGER_ERROR_SYSTEM_ABNORMAL;
    }
    const int32_t result = read_pixelmap_data(pixelmap, pixels, capacity, output);
    static_cast<void>(OH_PixelmapNative_Release(pixelmap));
    static_cast<void>(OH_PixelmapNative_Destroy(&pixelmap));
    return result;
}

extern "C" int32_t snow_capture_ohos_window_info(int32_t window_id,
                                                 SnowCaptureOhosWindowInfo* output) {
    if (window_id <= 0 || output == nullptr) {
        return WINDOW_MANAGER_ERRORCODE_INVALID_PARAM;
    }
    *output = {};
    WindowManager_WindowProperties properties{};
    const int32_t result = OH_WindowManager_GetWindowProperties(window_id, &properties);
    if (result != 0) {
        auto& hint = window_geometry_hint();
        const std::lock_guard lock(hint.mutex);
        if (hint.window_id != window_id || hint.width == 0 || hint.height == 0 ||
            hint.width > static_cast<uint32_t>(std::numeric_limits<int32_t>::max()) ||
            hint.height > static_cast<uint32_t>(std::numeric_limits<int32_t>::max())) {
            return result;
        }
        output->x = hint.x;
        output->y = hint.y;
        output->width = hint.width;
        output->height = hint.height;
        return 0;
    }
    if (properties.windowRect.width == 0 || properties.windowRect.height == 0 ||
        properties.windowRect.width > static_cast<uint32_t>(std::numeric_limits<int32_t>::max()) ||
        properties.windowRect.height >
            static_cast<uint32_t>(std::numeric_limits<int32_t>::max())) {
        return WINDOW_MANAGER_ERRORCODE_STATE_ABNORMAL;
    }
    output->x = properties.windowRect.posX;
    output->y = properties.windowRect.posY;
    output->width = properties.windowRect.width;
    output->height = properties.windowRect.height;
    return 0;
}

namespace {

struct MainWindowSnapshotRequest {
    std::mutex mutex;
    std::condition_variable ready;
    bool completed = false;
    int32_t status = WINDOW_MANAGER_ERRORCODE_SYSTEM_ABNORMAL;
    SnowCaptureOhosFrame frame{};
    std::vector<uint8_t> pixels;
};

std::mutex main_window_snapshot_mutex;
MainWindowSnapshotRequest* active_main_window_snapshot = nullptr;

void on_main_window_snapshot(const OH_PixelmapNative** maps, size_t count) {
    const std::lock_guard activeLock(main_window_snapshot_mutex);
    auto* request = active_main_window_snapshot;
    if (request == nullptr) {
        for (size_t index = 0; maps != nullptr && index < count; ++index) {
            if (maps[index] != nullptr) {
                static_cast<void>(
                    OH_PixelmapNative_Release(const_cast<OH_PixelmapNative*>(maps[index])));
                OH_WindowManager_ReleaseMainWindowSnapshot(maps[index]);
            }
        }
        return;
    }

    int32_t status = WINDOW_MANAGER_ERRORCODE_SYSTEM_ABNORMAL;
    SnowCaptureOhosFrame frame{};
    std::vector<uint8_t> pixels;
    if (maps != nullptr && count == 1 && maps[0] != nullptr) {
        OH_PixelmapNative* pixelmap = const_cast<OH_PixelmapNative*>(maps[0]);
        SnowCaptureOhosFrame readFrame{};
        std::vector<uint8_t> readPixels;
        if (read_snapshot_pixelmap(pixelmap, &readFrame, &readPixels)) {
            frame = readFrame;
            pixels = std::move(readPixels);
            status = 0;
        }
    }
    for (size_t index = 0; index < count; ++index) {
        if (maps[index] != nullptr) {
            static_cast<void>(
                OH_PixelmapNative_Release(const_cast<OH_PixelmapNative*>(maps[index])));
            OH_WindowManager_ReleaseMainWindowSnapshot(maps[index]);
        }
    }
    {
        const std::lock_guard lock(request->mutex);
        request->status = status;
        request->frame = frame;
        request->pixels = std::move(pixels);
        request->completed = true;
    }
    active_main_window_snapshot = nullptr;
    request->ready.notify_all();
}

} // namespace

extern "C" int32_t snow_capture_ohos_window_capture(int32_t window_id, uint8_t* pixels,
                                                    size_t capacity,
                                                    SnowCaptureOhosFrame* output) {
    if (window_id <= 0 || output == nullptr || (pixels == nullptr && capacity != 0)) {
        return WINDOW_MANAGER_ERRORCODE_INVALID_PARAM;
    }
    *output = {};

    MainWindowSnapshotRequest request;
    {
        const std::lock_guard lock(main_window_snapshot_mutex);
        if (active_main_window_snapshot != nullptr) {
            return WINDOW_MANAGER_ERRORCODE_SYSTEM_ABNORMAL;
        }
        active_main_window_snapshot = &request;
    }
    WindowManager_WindowSnapshotConfig config{false};
    const int32_t result =
        OH_WindowManager_GetMainWindowSnapshot(&window_id, 1, config, &on_main_window_snapshot);
    if (result != 0) {
        const std::lock_guard lock(main_window_snapshot_mutex);
        if (active_main_window_snapshot == &request) {
            active_main_window_snapshot = nullptr;
        }
        return result;
    }
    bool completed = false;
    {
        std::unique_lock lock(request.mutex);
        completed = request.ready.wait_for(lock, std::chrono::milliseconds(3000),
                                           [&request] { return request.completed; });
    }
    if (!completed) {
        const std::lock_guard lock(main_window_snapshot_mutex);
        if (active_main_window_snapshot == &request) {
            active_main_window_snapshot = nullptr;
        }
        return WINDOW_MANAGER_ERRORCODE_SYSTEM_ABNORMAL;
    }
    if (request.status != 0) {
        return request.status;
    }
    const size_t packedSize =
        static_cast<size_t>(request.frame.width) * static_cast<size_t>(request.frame.height) * 4;
    *output = request.frame;
    if (capacity < packedSize) {
        return SNOW_CAPTURE_BUFFER_TOO_SMALL;
    }
    if (pixels == nullptr) {
        *output = {};
        return WINDOW_MANAGER_ERRORCODE_INVALID_PARAM;
    }
    if (request.pixels.size() < packedSize) {
        *output = {};
        return WINDOW_MANAGER_ERRORCODE_SYSTEM_ABNORMAL;
    }
    std::memcpy(pixels, request.pixels.data(), packedSize);
    return 0;
}
