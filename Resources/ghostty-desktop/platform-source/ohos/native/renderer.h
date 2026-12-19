#ifndef GHOSTTY_OHOS_RENDERER_H
#define GHOSTTY_OHOS_RENDERER_H

#include <napi/native_api.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

void renderer_register_xcomponent(napi_env env, napi_value exports);
bool renderer_present_frame(const uint8_t *pixels, uint32_t width, uint32_t height);
bool renderer_surface_size(uint64_t *width, uint64_t *height);
void renderer_set_swap_interval(bool enabled);

#ifdef __cplusplus
}
#endif

#endif
