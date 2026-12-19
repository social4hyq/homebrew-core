#ifndef SNOW_SHOT_PLATFORM_OHOS_WINDOWREGISTRY_P_H
#define SNOW_SHOT_PLATFORM_OHOS_WINDOWREGISTRY_P_H

#include <chrono>
#include <cstdint>
#include <mutex>
#include <set>
#include <vector>

namespace snow_shot::platform::ohos {
inline std::mutex windowRegistryMutex;
inline std::set<int32_t> ownedWindowIds;

inline void registerOwnedWindow(int32_t id, bool present) {
    const std::lock_guard lock(windowRegistryMutex);
    if (present)
        ownedWindowIds.insert(id);
    else
        ownedWindowIds.erase(id);
}

inline std::vector<int32_t> ownedWindowSnapshot() {
    const std::lock_guard lock(windowRegistryMutex);
    return {ownedWindowIds.begin(), ownedWindowIds.end()};
}

struct FocusedWindowCapture {
    int32_t windowId = 0;
    int32_t x = 0;
    int32_t y = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    uint64_t displayId = 0;
    std::chrono::steady_clock::time_point capturedAt{};
};

inline FocusedWindowCapture focusedWindowCapture;
inline std::chrono::steady_clock::time_point focusedWindowClearedAt{};

inline void registerFocusedWindowForCapture(int32_t windowId, int32_t x, int32_t y, uint32_t width,
                                            uint32_t height, uint64_t displayId) {
    const std::lock_guard lock(windowRegistryMutex);
    if (windowId <= 0 || width == 0 || height == 0) {
        focusedWindowCapture = {};
        focusedWindowClearedAt = std::chrono::steady_clock::now();
        return;
    }
    focusedWindowCapture = {windowId, x, y, width, height, displayId,
                            std::chrono::steady_clock::now()};
}

inline FocusedWindowCapture focusedWindowCaptureSnapshot() {
    const std::lock_guard lock(windowRegistryMutex);
    return focusedWindowCapture;
}
} // namespace snow_shot::platform::ohos

#endif
