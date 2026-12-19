#include <QRectF>

#include "snow_shot/platform/screenshotnative.h"

#include <multimodalinput/oh_input_manager.h>
#include <window_manager/oh_display_manager.h>

#include <atomic>
#include <cmath>
#include <cstdint>

// The injection-permission entry points are present in libohinput on OHOS PC
// but are not declared by every SDK header revision. Declare the stable C
// signatures here so the scrolling controller can request user authorization.
extern "C" {
Input_Result OH_Input_RequestInjection(Input_InjectAuthorizeCallback callback);
Input_Result OH_Input_QueryAuthorizedStatus(Input_InjectionStatus* status);
}

namespace snow_shot::platform {
namespace {
std::atomic_bool injectionRequestInFlight{false};

void onInjectionAuthorized(Input_InjectionStatus) {
    injectionRequestInFlight.store(false, std::memory_order_release);
}

int32_t resolveDefaultDisplayId() {
    uint64_t displayId = 0;
    if (OH_NativeDisplayManager_GetDefaultDisplayId(&displayId) == DISPLAY_MANAGER_OK) {
        return static_cast<int32_t>(displayId);
    }
    return 0;
}

float scaleScrollAxisDelta(int rawDelta) {
    if (rawDelta == 0)
        return 0.0f;
    // AutoScroller emits Windows-style WHEEL_DELTA steps (120 per notch).
    // OHOS MOUSE_AXIS_SCROLL_* expects 15.0 degrees per notch.
    const float scaled = static_cast<float>(rawDelta) / 8.0f;
    if (std::abs(scaled) < 1.0f) {
        return rawDelta > 0 ? 1.0f : -1.0f;
    }
    return scaled;
}

ScrollInputResult injectScrollStep(const QRect& selection, const QPoint& delta) {
    struct Input_MouseEvent* event = OH_Input_CreateMouseEvent();
    if (event == nullptr)
        return {ScrollInputResult::Status::PostFailed, 0};
    const QPoint center = selection.center();
    const bool horizontal = delta.x() != 0;
    OH_Input_SetMouseEventAction(event, MOUSE_ACTION_AXIS_UPDATE);
    OH_Input_SetMouseEventDisplayId(event, resolveDefaultDisplayId());
    OH_Input_SetMouseEventDisplayX(event, center.x());
    OH_Input_SetMouseEventDisplayY(event, center.y());
    OH_Input_SetMouseEventGlobalX(event, center.x());
    OH_Input_SetMouseEventGlobalY(event, center.y());
    OH_Input_SetMouseEventAxisType(event, horizontal ? MOUSE_AXIS_SCROLL_HORIZONTAL
                                                     : MOUSE_AXIS_SCROLL_VERTICAL);
    OH_Input_SetMouseEventAxisValue(
        event, scaleScrollAxisDelta(horizontal ? delta.x() : delta.y()));
    const int32_t result = OH_Input_InjectMouseEventGlobal(event);
    OH_Input_DestroyMouseEvent(&event);
    switch (result) {
    case INPUT_SUCCESS:
        return {ScrollInputResult::Status::Posted, 0};
    case INPUT_DEVICE_NOT_SUPPORTED:
        return {ScrollInputResult::Status::Unsupported, 0};
    case INPUT_PARAMETER_ERROR:
        return {ScrollInputResult::Status::InvalidRequest, 0};
    default:
        return {ScrollInputResult::Status::PostFailed, static_cast<quint32>(result)};
    }
}
} // namespace

ScreenshotScrollAuthorization screenshotScrollAuthorization() {
    Input_InjectionStatus status = UNAUTHORIZED;
    if (OH_Input_QueryAuthorizedStatus(&status) == INPUT_SUCCESS) {
        if (status == AUTHORIZED)
            return ScreenshotScrollAuthorization::Granted;
        if (status == AUTHORIZING)
            return ScreenshotScrollAuthorization::Pending;
    }
    return injectionRequestInFlight.load(std::memory_order_acquire)
               ? ScreenshotScrollAuthorization::Pending
               : ScreenshotScrollAuthorization::Denied;
}

ScreenshotScrollAuthorization requestScreenshotScrollAuthorization() {
    const auto current = screenshotScrollAuthorization();
    if (current != ScreenshotScrollAuthorization::Denied)
        return current;
    if (injectionRequestInFlight.exchange(true, std::memory_order_acq_rel))
        return ScreenshotScrollAuthorization::Pending;
    const Input_Result result = OH_Input_RequestInjection(&onInjectionAuthorized);
    if (result != INPUT_SUCCESS)
        injectionRequestInFlight.store(false, std::memory_order_release);
    if (result == INPUT_INJECTION_AUTHORIZED)
        return ScreenshotScrollAuthorization::Granted;
    return screenshotScrollAuthorization();
}

bool screenshotScrollPermission() {
    return screenshotScrollAuthorization() == ScreenshotScrollAuthorization::Granted;
}

ScrollInputResult sendScreenshotScroll(const QRect& selection, const QPoint& delta) {
    if (selection.isEmpty() || delta.isNull())
        return {ScrollInputResult::Status::InvalidRequest, 0};
    if (!screenshotScrollPermission())
        return {ScrollInputResult::Status::PostFailed, 0};
    return injectScrollStep(selection, delta);
}
} // namespace snow_shot::platform
