#include "renderer.h"

#include <ace/xcomponent/native_interface_xcomponent.h>
#include <arkui/ui_input_event.h>
#include <cstring>
#include <time.h>
#include <native_buffer/buffer_common.h>
#include <native_buffer/native_buffer.h>
#include <native_window/buffer_handle.h>
#include <native_window/external_window.h>

extern "C" void terminal_platform_surface_size(uint64_t width, uint64_t height);
extern "C" void terminal_platform_surface_created(void);
extern "C" void terminal_platform_surface_destroyed(void);
extern "C" void terminal_platform_pointer_move(double x_px, double y_px, int mods);
extern "C" void terminal_platform_pointer_button(double x_px, double y_px, int button, int action, int mods);
extern "C" void terminal_platform_pointer_scroll(double x_px, double y_px, double dx, double dy, int mods);
extern "C" void terminal_platform_pointer_pinch(double x_px, double y_px, double scale, int action);
extern "C" void terminal_platform_context_menu(double x_px, double y_px);
extern "C" void terminal_platform_hover(bool is_hover);

namespace {

OHNativeWindow *window = nullptr;
uint64_t surface_width = 0;
uint64_t surface_height = 0;
int last_mouse_button = 1;
bool touch_pressed = false;
bool touch_moved = false;
int32_t swap_interval = 1;
int64_t touch_down_ms = 0;
float touch_start_x = 0.0f;
float touch_start_y = 0.0f;

int64_t monotonic_ms() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

void on_surface_created(OH_NativeXComponent *component, void *native_window) {
    window = static_cast<OHNativeWindow *>(native_window);
    OH_NativeXComponent_GetXComponentSize(component, native_window, &surface_width, &surface_height);
    if (window) {
        OH_NativeWindow_NativeWindowHandleOpt(window, SET_FORMAT, NATIVEBUFFER_PIXEL_FMT_RGBA_8888);
        uint64_t usage = NATIVEBUFFER_USAGE_CPU_READ_OFTEN | NATIVEBUFFER_USAGE_CPU_WRITE |
                         NATIVEBUFFER_USAGE_HW_RENDER | NATIVEBUFFER_USAGE_HW_TEXTURE;
        OH_NativeWindow_NativeWindowHandleOpt(window, SET_USAGE, usage);
        OH_NativeWindow_NativeWindowHandleOpt(window, SET_SWAP_INTERVAL, swap_interval);
        if (surface_width > 0 && surface_height > 0) {
            OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY,
                                                  int32_t(surface_width), int32_t(surface_height));
        }
    }
    terminal_platform_surface_size(surface_width, surface_height);
    terminal_platform_surface_created();
}

void on_surface_changed(OH_NativeXComponent *component, void *native_window) {
    window = static_cast<OHNativeWindow *>(native_window);
    OH_NativeXComponent_GetXComponentSize(component, native_window, &surface_width, &surface_height);
    if (window && surface_width > 0 && surface_height > 0) {
        OH_NativeWindow_NativeWindowHandleOpt(window, SET_BUFFER_GEOMETRY,
                                              int32_t(surface_width), int32_t(surface_height));
    }
    terminal_platform_surface_size(surface_width, surface_height);
}

void on_surface_destroyed(OH_NativeXComponent *, void *) {
    terminal_platform_surface_destroyed();
    window = nullptr;
    surface_width = 0;
    surface_height = 0;
    terminal_platform_surface_size(0, 0);
}

int map_mouse_button(uint32_t button) {
    if (button & OH_NATIVEXCOMPONENT_RIGHT_BUTTON) return 2;
    if (button & OH_NATIVEXCOMPONENT_MIDDLE_BUTTON) return 3;
    if (button & OH_NATIVEXCOMPONENT_BACK_BUTTON) return 4;
    if (button & OH_NATIVEXCOMPONENT_FORWARD_BUTTON) return 5;
    return 1;
}

void on_mouse_event(OH_NativeXComponent *component, void *native_window) {
    OH_NativeXComponent_MouseEvent event;
    memset(&event, 0, sizeof(event));
    if (OH_NativeXComponent_GetMouseEvent(component, native_window, &event) !=
        OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        return;
    }
    const double px = static_cast<double>(event.x);
    const double py = static_cast<double>(event.y);
    switch (event.action) {
        case OH_NATIVEXCOMPONENT_MOUSE_PRESS: {
            last_mouse_button = map_mouse_button(event.button);
            terminal_platform_pointer_button(px, py, last_mouse_button, 1, -1);
            break;
        }
        case OH_NATIVEXCOMPONENT_MOUSE_RELEASE: {
            const int button = event.button != 0 ? map_mouse_button(event.button) : last_mouse_button;
            terminal_platform_pointer_button(px, py, button, 0, -1);
            break;
        }
        case OH_NATIVEXCOMPONENT_MOUSE_MOVE:
            terminal_platform_pointer_move(px, py, -1);
            break;
        case OH_NATIVEXCOMPONENT_MOUSE_CANCEL: {
            const int button = event.button != 0 ? map_mouse_button(event.button) : last_mouse_button;
            terminal_platform_pointer_button(px, py, button, 0, -1);
            break;
        }
        default:
            break;
    }
}

void on_hover_event(OH_NativeXComponent *, bool is_hover) {
    terminal_platform_hover(is_hover);
}

void on_touch_event(OH_NativeXComponent *component, void *native_window) {
    OH_NativeXComponent_TouchEvent event;
    memset(&event, 0, sizeof(event));
    if (OH_NativeXComponent_GetTouchEvent(component, native_window, &event) !=
        OH_NATIVEXCOMPONENT_RESULT_SUCCESS) {
        return;
    }
    float tx = event.x;
    float ty = event.y;
    if (tx == 0.0f && ty == 0.0f && event.numPoints > 0) {
        tx = event.touchPoints[0].x;
        ty = event.touchPoints[0].y;
    }
    const double px = static_cast<double>(tx);
    const double py = static_cast<double>(ty);
    switch (event.type) {
        case OH_NATIVEXCOMPONENT_DOWN:
            touch_pressed = true;
            touch_moved = false;
            touch_down_ms = monotonic_ms();
            touch_start_x = tx;
            touch_start_y = ty;
            terminal_platform_pointer_button(px, py, 1, 1, -1);
            break;
        case OH_NATIVEXCOMPONENT_MOVE:
            if (touch_pressed) {
                const float dx = tx - touch_start_x;
                const float dy = ty - touch_start_y;
                if (dx * dx + dy * dy > 144.0f) touch_moved = true;
            }
            terminal_platform_pointer_move(px, py, -1);
            break;
        case OH_NATIVEXCOMPONENT_UP: {
            const bool long_press = touch_pressed && !touch_moved &&
                                    (monotonic_ms() - touch_down_ms >= 550);
            touch_pressed = false;
            terminal_platform_pointer_button(px, py, 1, 0, -1);
            if (long_press) terminal_platform_context_menu(px, py);
            break;
        }
        case OH_NATIVEXCOMPONENT_CANCEL:
            touch_pressed = false;
            terminal_platform_pointer_button(px, py, 1, 0, -1);
            break;
        default:
            break;
    }
}

int modifiers_from_keys(uint64_t keys) {
    int mods = 0;
    if (keys & ARKUI_MODIFIER_KEY_SHIFT) mods |= 1;
    if (keys & ARKUI_MODIFIER_KEY_CTRL) mods |= 2;
    if (keys & ARKUI_MODIFIER_KEY_ALT) mods |= 4;
    return mods;
}

void on_ui_input_event(OH_NativeXComponent *, ArkUI_UIInputEvent *event, ArkUI_UIInputEvent_Type type) {
    if (!event) return;
    const int32_t event_type = OH_ArkUI_UIInputEvent_GetType(event);
    if (type != ARKUI_UIINPUTEVENT_TYPE_AXIS && event_type != ARKUI_UIINPUTEVENT_TYPE_AXIS) {
        return;
    }
    const float x = OH_ArkUI_PointerEvent_GetX(event);
    const float y = OH_ArkUI_PointerEvent_GetY(event);
    if (OH_ArkUI_AxisEvent_HasAxis(event, UI_AXIS_TYPE_PINCH_AXIS)) {
        const double scale = OH_ArkUI_AxisEvent_GetPinchAxisScaleValue(event);
        if (scale > 0.0) {
            const int32_t action = OH_ArkUI_AxisEvent_GetAxisAction(event);
            terminal_platform_pointer_pinch(x, y, scale, action);
            return;
        }
    }
    const double dy = OH_ArkUI_AxisEvent_GetVerticalAxisValue(event);
    const double dx = OH_ArkUI_AxisEvent_GetHorizontalAxisValue(event);
    if (dx == 0.0 && dy == 0.0) return;
    uint64_t keys = 0;
    int mods = -1;
    if (OH_ArkUI_UIInputEvent_GetModifierKeyStates(event, &keys) == 0) {
        mods = modifiers_from_keys(keys);
    }
    terminal_platform_pointer_scroll(x, y, -dx * 3.0, dy * 3.0, mods);
}
} // namespace

extern "C" {

void renderer_register_xcomponent(napi_env env, napi_value exports) {
    napi_value object;
    OH_NativeXComponent *component = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &object) != napi_ok || !object ||
        napi_unwrap(env, object, reinterpret_cast<void **>(&component)) != napi_ok || !component) {
        return;
    }
    static OH_NativeXComponent_Callback callbacks = {
        .OnSurfaceCreated = on_surface_created,
        .OnSurfaceChanged = on_surface_changed,
        .OnSurfaceDestroyed = on_surface_destroyed,
        .DispatchTouchEvent = on_touch_event,
    };
    OH_NativeXComponent_RegisterCallback(component, &callbacks);
    static OH_NativeXComponent_MouseEvent_Callback mouse_callbacks = {
        .DispatchMouseEvent = on_mouse_event,
        .DispatchHoverEvent = on_hover_event,
    };
    OH_NativeXComponent_RegisterMouseEventCallback(component, &mouse_callbacks);
    OH_NativeXComponent_RegisterUIInputEventCallback(
        component, on_ui_input_event, ARKUI_UIINPUTEVENT_TYPE_AXIS);
}

void *renderer_native_window(void) {
    return window;
}

bool renderer_present_frame(const uint8_t *pixels, uint32_t width, uint32_t height) {
    if (!window || !pixels || width == 0 || height == 0) {
        return false;
    }
    OHNativeWindowBuffer *buffer = nullptr;
    Region region = { .rects = nullptr, .rectNumber = 0 };
    if (OH_NativeWindow_LockBuffer(window, region, &buffer) != 0 || !buffer) {
        return false;
    }
    BufferHandle *handle = OH_NativeWindow_GetBufferHandleFromNative(buffer);
    const bool can_write = handle && handle->virAddr && handle->width > 0 && handle->height > 0 &&
                           static_cast<uint64_t>(handle->stride) >= static_cast<uint64_t>(handle->width) * 4;
    if (can_write) {
        auto *destination = static_cast<uint8_t *>(handle->virAddr);
        const uint32_t dst_width = static_cast<uint32_t>(handle->width);
        const uint32_t dst_height = static_cast<uint32_t>(handle->height);
        if (dst_width == width && dst_height == height) {
            const size_t row_bytes = static_cast<size_t>(width) * 4;
            for (uint32_t y = 0; y < height; ++y) {
                const uint8_t *src = pixels + static_cast<size_t>(height - 1 - y) * row_bytes;
                auto *row = destination + static_cast<size_t>(y) * handle->stride;
                std::memcpy(row, src, row_bytes);
            }
        } else {
            for (uint32_t y = 0; y < dst_height; ++y) {
                const uint64_t source_y = height - 1 - static_cast<uint64_t>(y) * height / dst_height;
                auto *row = destination + static_cast<size_t>(y) * handle->stride;
                const auto *src_row = reinterpret_cast<const uint32_t *>(
                    pixels + static_cast<size_t>(source_y) * width * 4);
                auto *dst_row = reinterpret_cast<uint32_t *>(row);
                for (uint32_t x = 0; x < dst_width; ++x) {
                    const uint64_t source_x = static_cast<uint64_t>(x) * width / dst_width;
                    dst_row[x] = src_row[source_x];
                }
            }
        }
    }
    const bool flushed = OH_NativeWindow_UnlockAndFlushBuffer(window) == 0;
    return flushed && can_write;
}

void renderer_set_swap_interval(bool enabled) {
    swap_interval = enabled ? 1 : 0;
    if (window) {
        OH_NativeWindow_NativeWindowHandleOpt(window, SET_SWAP_INTERVAL, swap_interval);
    }
}

bool renderer_surface_size(uint64_t *width, uint64_t *height) {
    if (width) *width = surface_width;
    if (height) *height = surface_height;
    return surface_width > 0 && surface_height > 0;
}

} // extern "C"
