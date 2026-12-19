#include <database/pasteboard/oh_pasteboard.h>
#include <database/udmf/uds.h>
#include <errno.h>
#include <fcntl.h>
#include <ghostty.h>
#include <hilog/log.h>
#include <math.h>
#include <napi/native_api.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <signal.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "renderer.h"

#define MAX_TABS 24
#define MAX_EXTRA_WINDOWS 4
#define MAX_PENDING_ACTIONS 512
#define MAX_PENDING_CLIPBOARD 8
#define MAX_LEAVES 64

void ghostty_stage(const char *stage) { (void)stage; }

extern bool ghostty_ohos_take_frame(
    ghostty_surface_t surface,
    void (*callback)(void *, const uint8_t *, uint32_t, uint32_t),
    void *userdata);
extern const char *ghostty_surface_last_error(void);
extern void ghostty_surface_ohos_set_native_window(ghostty_surface_t, void *);
extern bool ghostty_surface_ohos_direct_active(ghostty_surface_t);
extern void *renderer_native_window(void);

/* ------------------------------------------------------------------ */
/* Data model                                                          */
/* ------------------------------------------------------------------ */

typedef struct Node Node;
typedef struct Pane Pane;

struct Pane {
    int id;
    ghostty_surface_t surface;
    Node *node;
    char title[512];
    char pwd[1024];
    char hover_url[1024];
    uint8_t *frame;
    uint32_t frame_w;
    uint32_t frame_h;
    uint32_t last_w;
    uint32_t last_h;
    bool focus_state;
    bool closing;
    bool readonly;
    bool mouse_hidden;
    int mouse_shape;
    uint64_t sb_total;
    uint64_t sb_offset;
    uint64_t sb_len;
    bool search_active;
    char search_needle[512];
    long long search_total;
    long long search_selected;
    int progress_state;
    int progress;
    bool exited;
    uint32_t exit_code;
    uint64_t exit_runtime_ms;
};

typedef enum {
    NODE_LEAF,
    NODE_SPLIT,
} NodeKind;

struct Node {
    NodeKind kind;
    Node *parent;
    /* Split fields. horizontal means children are side by side. */
    bool horizontal;
    double ratio;
    Node *a;
    Node *b;
    /* Leaf fields. */
    Pane *pane;
    /* Layout in physical pixels, top-left origin. */
    uint64_t rx;
    uint64_t ry;
    uint64_t rw;
    uint64_t rh;
};

typedef struct {
    Node *root;
    Pane *active;
    char tab_title[512];
    char color[16];
    bool bell;
    int progress_state;
    int progress;
    bool zoomed;
} Tab;

typedef enum {
    PEND_CLOSE_SURFACE = 1000,
} PendingInternalTag;

typedef struct {
    int tag;
    int pane_id;
    int i1;
    int i2;
    int i3;
    bool flag;
    char *s1;
    char *s2;
    char *export_contents;
    size_t export_len;
    ghostty_action_split_direction_e split_dir;
    ghostty_action_goto_split_e goto_split;
    ghostty_action_goto_tab_e goto_tab;
    ghostty_action_resize_split_s resize_split;
    ghostty_action_close_tab_mode_e close_mode;
    ghostty_action_open_url_kind_e url_kind;
    ghostty_action_progress_report_s progress;
    ghostty_action_command_finished_s command_finished;
    ghostty_surface_message_childexited_s child_exited;
    uint8_t bg[3];
    uint8_t fg[3];
    uint8_t divider[3];
    float config_font_points;
    bool has_theme;
    bool has_divider;
    bool has_unfocused_fill;
    uint8_t unfocused_fill[3];
    float unfocused_opacity;
    uint32_t shell_features;
    bool shell_integration_enabled;
    bool window_save_state;
    bool preserve_zoom;
    uint32_t bell_features;
    ghostty_config_t config_clone;
} PendingAction;

typedef struct {
    bool used;
    int id;
    bool is_write;
    bool is_read;
    int pane_id;
    ghostty_surface_t surface;
    void *state;
    char *mime;
    char *data;
    size_t len;
    char *html;
    size_t html_len;
    char *name;
    bool can_remember;
    ghostty_clipboard_request_e request;
    ghostty_clipboard_content_s *contents;
    size_t contents_len;
} PendingClipboard;

typedef struct {
    char *data;
    size_t len;
    size_t cap;
} Buf;

static bool ghostty_initialized = false;
static bool running = false;
static ghostty_app_t app = NULL;
static ghostty_config_t current_config = NULL;
static Tab tabs[MAX_TABS];
static int tab_count = 0;
static int active_tab = -1;
static int next_pane_id = 1;
static char window_title[512] = "";
static char working_directory[4096] = "/data/storage/el2/base/haps/entry/files";
static char shell_path[4096] = "/system/bin/sh";
static char shell_lib_path[4096] = "";
static char shell_command[4300] = "exec /system/bin/sh -i";
static char configured_command[4300] = "";
static char configured_initial_command[4300] = "";
static char configured_working_directory[4096] = "";
static bool initial_command_used = false;
static bool restoring_transfer_session = false;
static long long undo_timeout_ms = 5000;
static char config_file_path[4200] = "";
static char config_errors_text[8192] = "";
static int config_errors_count = 0;
static char compat_config_path[4300] = "";
static char window_slot[32] = "";
static long long window_slot_reserved_ms[MAX_EXTRA_WINDOWS + 1] = {0};
static char last_error[512] = "";
static float display_density = 1.0f;

static float surface_content_scale(void) {
    return display_density > 0.1f ? display_density : 1.0f;
}
static float base_font_px = 13.0f;
static float config_font_points = 13.0f;
static uint8_t theme_bg[3] = { 0x28, 0x2c, 0x34 };
static uint8_t theme_fg[3] = { 0xee, 0xee, 0xee };
static uint8_t theme_divider[3] = { 0, 0, 0 };
static bool theme_divider_set = false;
static double unfocused_split_opacity = 0.7;
static uint8_t theme_unfocused_fill[3] = { 0x28, 0x2c, 0x34 };
static bool theme_unfocused_fill_set = false;
static bool preserve_zoom_navigation = false;
static bool shell_integration_enabled = true;
static bool window_save_state_enabled = true;
static uint32_t shell_feature_bits = 5u;
static char shell_features_env[128] = "cursor:steady,title";
static bool bell_system = false;
static bool bell_audio = false;
static bool bell_attention = true;
static bool bell_title = true;
static bool bell_border = false;

typedef struct {
    int tag;
    union {
        float percentage;
        uint32_t pixels;
    } value;
} QuickTerminalSizeC;

typedef struct {
    QuickTerminalSizeC primary;
    QuickTerminalSizeC secondary;
} QuickTerminalSizePairC;

static Pane *quick_pane = NULL;
static bool quick_visible = false;
static bool quick_autohide = false;
static double quick_animation_duration = 0.2;
static double quick_anim_progress = 0.0;
static double quick_anim_from = 0.0;
static bool quick_anim_target = false;
static bool quick_anim_active = false;
static long long quick_anim_start_ms = 0;
static char quick_position[16] = "top";
static QuickTerminalSizeC quick_primary = {0};
static QuickTerminalSizeC quick_secondary = {0};

typedef enum {
    DROP_LEFT = 0,
    DROP_RIGHT = 1,
    DROP_UP = 2,
    DROP_DOWN = 3,
} PaneDropDir;

static char drag_handle_mode[16] = "auto";
static bool window_new_tab_at_end = false;
static bool tab_inherit_cwd = true;
static bool split_inherit_cwd = true;
static bool window_inherit_cwd = true;
static bool window_inherit_font_size = true;
static char inherited_window_cwd[1024] = "";
static double inherited_window_font_points = 0.0;
static uint32_t initial_window_width = 0;
static uint32_t initial_window_height = 0;
static uint32_t min_window_width = 0;
static uint32_t min_window_height = 0;
static bool has_window_pos = false;
static int window_pos_x = 0;
static int window_pos_y = 0;
static bool mouse_hide_while_typing = false;
static bool typing_mouse_hidden = false;
static char right_click_action[32] = "context-menu";
static char middle_click_action[32] = "primary-paste";
static bool window_decorations_config = true;
static char bell_audio_path[4096] = "";
static double bell_audio_volume = 0.5;
static char window_theme_mode[16] = "auto";
static char window_titlebar_bg[8] = "";
static char window_titlebar_fg[8] = "";
static char window_show_tab_bar_mode[16] = "auto";
static char gtk_titlebar_style_mode[16] = "native";
static char window_colorspace_mode[16] = "srgb";
static bool window_step_resize = false;
static bool initial_window_enabled = true;
static bool quit_after_last_window_closed = false;
static long long quit_after_last_window_closed_delay_ms = 0;
static bool quit_timer_active = false;
static long long quit_timer_deadline_ms = 0;
static bool quick_restore_visible = false;
static char quick_screen_mode[16] = "main";
static char quick_space_behavior[16] = "move";
static bool focus_follows_mouse = false;
static char window_title_font_family[256] = "";
static int notify_command_finish_mode = 0;
static bool notify_command_finish_bell = true;
static bool notify_command_finish_notify = false;
static long long notify_command_finish_after_ms = 5000;
static char macos_window_buttons[16] = "visible";
static char macos_titlebar_style[16] = "transparent";
static char macos_titlebar_proxy_icon[16] = "visible";
static bool macos_window_shadow = true;
static char macos_non_native_fullscreen[24] = "false";
static bool window_vsync_config = true;
static char macos_option_as_alt[16] = "auto";
static bool macos_secure_input_indication = true;
static bool macos_auto_secure_input = true;
static bool secure_input_enabled = false;
static bool float_on_top = false;
static double background_opacity_config = 1.0;
static Pane *drag_pane = NULL;
static Pane *direct_egl_pane = NULL;
static Pane *direct_egl_disabling_pane = NULL;
static int direct_egl_wait_frames = 0;
static Pane *drag_drop_target = NULL;
static Pane *drag_handle_hover = NULL;
static int drag_drop_dir = -1;
static bool drag_dragging = false;
static double drag_start_x = 0.0;
static double drag_start_y = 0.0;

static void reset_pane_drag(void);

static void apply_shell_feature_bits(uint32_t bits) {
    shell_feature_bits = bits;
    char buf[128];
    size_t pos = 0;
    buf[0] = '\0';
    if (bits & 1u) {
        const char *feature = "cursor";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    if (bits & 4u) {
        if (pos > 0) buf[pos++] = ',';
        const char *feature = "title";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    if (bits & 2u) {
        if (pos > 0) buf[pos++] = ',';
        const char *feature = "sudo";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    if (bits & 8u) {
        if (pos > 0) buf[pos++] = ',';
        const char *feature = "ssh-env";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    if (bits & 16u) {
        if (pos > 0) buf[pos++] = ',';
        const char *feature = "ssh-terminfo";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    if (bits & 32u) {
        if (pos > 0) buf[pos++] = ',';
        const char *feature = "path";
        size_t n = strlen(feature);
        memcpy(buf + pos, feature, n); pos += n;
    }
    buf[pos] = '\0';
    if (pos == 0) {
        snprintf(buf, sizeof(buf), "no-cursor,no-title");
    }
    snprintf(shell_features_env, sizeof(shell_features_env), "%s", buf);
}

static void apply_bell_features(uint32_t bits) {
    bell_system = (bits & 1u) != 0;
    bell_audio = (bits & 2u) != 0;
    bell_attention = (bits & 4u) != 0;
    bell_title = (bits & 8u) != 0;
    bell_border = (bits & 16u) != 0;
}
static char theme_bg_hex[8] = "#282c34";
static char theme_fg_hex[8] = "#eeeeee";
static uint64_t last_surface_width = 800;
static uint64_t last_surface_height = 480;
static uint8_t *canvas_pixels = NULL;
static uint32_t canvas_width = 0;
static uint32_t canvas_height = 0;

static PendingAction pending_actions[MAX_PENDING_ACTIONS];
static int pending_action_count = 0;
static PendingClipboard pending_clipboard[MAX_PENDING_CLIPBOARD];
static int next_clipboard_id = 1;

typedef enum {
    PENDING_CLOSE_NONE = 0,
    PENDING_CLOSE_PANE,
    PENDING_CLOSE_TAB,
    PENDING_CLOSE_WINDOW,
    PENDING_CLOSE_QUIT,
} PendingCloseKind;

static struct {
    int kind;
    int pane_id;
    int tab_index;
    int close_mode;
} pending_close;

static char *dup_str(const char *src);
static void free_pending_clipboard(PendingClipboard *p);

#define MAX_PALETTE_COMMANDS 256
typedef struct {
    char *title;
    char *detail;
    char *action;
    char *action_key;
} PaletteCommandEntry;
static PaletteCommandEntry palette_cmds[MAX_PALETTE_COMMANDS];
static int palette_cmd_count = 0;

static void clear_palette_commands(void) {
    for (int i = 0; i < palette_cmd_count; i++) {
        free(palette_cmds[i].title);
        free(palette_cmds[i].detail);
        free(palette_cmds[i].action);
        free(palette_cmds[i].action_key);
    }
    memset(palette_cmds, 0, sizeof(palette_cmds));
    palette_cmd_count = 0;
}

static void load_palette_commands(ghostty_config_t cfg) {
    clear_palette_commands();
    if (!cfg) return;
    ghostty_config_command_list_s list;
    memset(&list, 0, sizeof(list));
    if (!ghostty_config_get(cfg, &list, "command-palette-entry", strlen("command-palette-entry"))) {
        return;
    }
    for (size_t i = 0; i < list.len && palette_cmd_count < MAX_PALETTE_COMMANDS; i++) {
        const ghostty_command_s *cmd = &list.commands[i];
        if (!cmd->title || !cmd->action) continue;
        if (strncmp(cmd->action, "crash", 5) == 0) continue;
        if (strcmp(cmd->action, "toggle_secure_input") == 0) continue;
        if (strcmp(cmd->action, "check_for_updates") == 0) continue;
        char *title = dup_str(cmd->title);
        char *detail = dup_str(cmd->description ? cmd->description : "");
        char *action = dup_str(cmd->action);
        char *action_key = dup_str(cmd->action_key ? cmd->action_key : "");
        if (!title || !detail || !action || !action_key) {
            free(title); free(detail); free(action); free(action_key);
            continue;
        }
        PaletteCommandEntry *e = &palette_cmds[palette_cmd_count++];
        e->title = title;
        e->detail = detail;
        e->action = action;
        e->action_key = action_key;
    }
}

static Buf event_buf = { 0 };
static bool has_events = false;

/* Pending split divider drag. */
static Node *drag_split = NULL;
static uint64_t drag_last_w = 0;
static uint64_t drag_last_h = 0;
static int divider_hover = 0;

/* Current modifier state derived from the last key event. */
static uint32_t current_mods = 0;

/* ------------------------------------------------------------------ */
/* Small helpers                                                       */
/* ------------------------------------------------------------------ */

static void ohos_log(const char *message) {
    if (!message) return;
    OH_LOG_Print(LOG_APP, LOG_INFO, 0xD002, "Ghostty", "%{public}s", message);
}

static char *dup_n(const char *src, size_t len) {
    if (!src) return NULL;
    char *out = malloc(len + 1);
    if (!out) return NULL;
    memcpy(out, src, len);
    out[len] = '\0';
    return out;
}

static char *dup_str(const char *src) {
    if (!src) return NULL;
    return dup_n(src, strlen(src));
}

static void set_string(char *dst, size_t cap, const char *src) {
    if (!dst || cap == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    size_t len = strlen(src);
    if (len >= cap) len = cap - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static void set_string_n(char *dst, size_t cap, const char *src, size_t len) {
    if (!dst || cap == 0) return;
    if (!src) {
        dst[0] = '\0';
        return;
    }
    if (len >= cap) len = cap - 1;
    memcpy(dst, src, len);
    dst[len] = '\0';
}

static void buf_init(Buf *b) {
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void buf_free(Buf *b) {
    free(b->data);
    b->data = NULL;
    b->len = 0;
    b->cap = 0;
}

static void buf_reserve(Buf *b, size_t extra) {
    if (b->len + extra + 1 <= b->cap) return;
    size_t cap = b->cap ? b->cap : 256;
    while (cap < b->len + extra + 1) cap *= 2;
    char *next = realloc(b->data, cap);
    if (!next) return;
    b->data = next;
    b->cap = cap;
}

static void buf_append(Buf *b, const char *s, size_t len) {
    if (!s || len == 0) return;
    buf_reserve(b, len);
    if (!b->data) return;
    memcpy(b->data + b->len, s, len);
    b->len += len;
    b->data[b->len] = '\0';
}

static void buf_puts(Buf *b, const char *s) {
    if (!s) return;
    buf_append(b, s, strlen(s));
}

static void buf_printf(Buf *b, const char *fmt, ...) {
    char temp[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(temp, sizeof(temp), fmt, ap);
    va_end(ap);
    if (n <= 0) return;
    if ((size_t)n < sizeof(temp)) {
        buf_append(b, temp, (size_t)n);
        return;
    }
    char *big = malloc((size_t)n + 1);
    if (!big) return;
    va_start(ap, fmt);
    vsnprintf(big, (size_t)n + 1, fmt, ap);
    va_end(ap);
    buf_append(b, big, (size_t)n);
    free(big);
}

static void buf_json_string_n(Buf *b, const char *s, size_t len) {
    buf_puts(b, "\"");
    if (s) {
        for (size_t i = 0; i < len; i++) {
            unsigned char c = (unsigned char)s[i];
            switch (c) {
                case '"': buf_puts(b, "\\\""); break;
                case '\\': buf_puts(b, "\\\\"); break;
                case '\b': buf_puts(b, "\\b"); break;
                case '\f': buf_puts(b, "\\f"); break;
                case '\n': buf_puts(b, "\\n"); break;
                case '\r': buf_puts(b, "\\r"); break;
                case '\t': buf_puts(b, "\\t"); break;
                default:
                    if (c < 0x20) {
                        buf_printf(b, "\\u%04x", c);
                    } else {
                        buf_append(b, (const char *)&c, 1);
                    }
                    break;
            }
        }
    }
    buf_puts(b, "\"");
}

static void buf_json_string(Buf *b, const char *s) {
    buf_json_string_n(b, s ? s : "", s ? strlen(s) : 0);
}

static void buf_json_key(Buf *b, const char *key) {
    if (b->len > 0 && b->data[b->len - 1] != '{') buf_puts(b, ",");
    buf_json_string(b, key);
    buf_puts(b, ":");
}

static void buf_kv_str(Buf *b, const char *key, const char *val) {
    buf_json_key(b, key);
    buf_json_string(b, val ? val : "");
}

static void buf_kv_nstr(Buf *b, const char *key, const char *val, size_t len) {
    buf_json_key(b, key);
    buf_json_string_n(b, val ? val : "", val ? len : 0);
}

static void buf_kv_int(Buf *b, const char *key, long long val) {
    buf_json_key(b, key);
    buf_printf(b, "%lld", val);
}

static void buf_kv_bool(Buf *b, const char *key, bool val) {
    buf_json_key(b, key);
    buf_puts(b, val ? "true" : "false");
}

static void buf_kv_double(Buf *b, const char *key, double val) {
    buf_json_key(b, key);
    buf_printf(b, "%.2f", val);
}

static void event_start(const char *type) {
    if (!event_buf.data) buf_init(&event_buf);
    buf_puts(&event_buf, has_events ? ",{" : "{");
    has_events = true;
    buf_puts(&event_buf, "\"type\":");
    buf_json_string(&event_buf, type);
}

static void event_str(const char *key, const char *val) {
    if (!event_buf.data) return;
    buf_kv_str(&event_buf, key, val);
}

static void event_nstr(const char *key, const char *val, size_t len) {
    if (!event_buf.data) return;
    buf_kv_nstr(&event_buf, key, val, len);
}

static void event_int(const char *key, long long val) {
    if (!event_buf.data) return;
    buf_kv_int(&event_buf, key, val);
}

static void event_bool(const char *key, bool val) {
    if (!event_buf.data) return;
    buf_kv_bool(&event_buf, key, val);
}

static void event_end(void) {
    if (event_buf.data) buf_puts(&event_buf, "}");
}

static napi_value text_n(napi_env env, const char *value, size_t length) {
    napi_value result;
    if (napi_create_string_utf8(env, value ? value : "", length, &result) != napi_ok) {
        napi_throw_error(env, NULL, "Unable to create terminal text");
        return NULL;
    }
    return result;
}

static napi_value text(napi_env env, const char *value) {
    return text_n(env, value, value ? strlen(value) : 0);
}

static napi_value undefined_value(napi_env env) {
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

static bool read_napi_string(napi_env env, napi_value value, char **out, size_t *out_len) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, NULL, 0, &len) != napi_ok) return false;
    char *buf = malloc(len + 1);
    if (!buf) return false;
    if (napi_get_value_string_utf8(env, value, buf, len + 1, &len) != napi_ok) {
        free(buf);
        return false;
    }
    buf[len] = '\0';
    if (out) *out = buf;
    else free(buf);
    if (out_len) *out_len = len;
    return true;
}

static uint32_t rgb_luma(uint8_t r, uint8_t g, uint8_t b) {
    return (uint32_t)r * 299u + (uint32_t)g * 587u + (uint32_t)b * 114u;
}

static void update_theme_hex(void) {
    snprintf(theme_bg_hex, sizeof(theme_bg_hex), "#%02x%02x%02x",
             theme_bg[0], theme_bg[1], theme_bg[2]);
    snprintf(theme_fg_hex, sizeof(theme_fg_hex), "#%02x%02x%02x",
             theme_fg[0], theme_fg[1], theme_fg[2]);
}

/* ------------------------------------------------------------------ */
/* Clipboard helpers                                                   */
/* ------------------------------------------------------------------ */

/* Write plain/HTML text plus optional arbitrary MIME entries (for example
 * image/png from the Kitty clipboard protocol) into one OHOS UDMF record. */
static bool clipboard_write_udmf(const char *content, size_t len,
                                 const char *html, size_t html_len,
                                 const ghostty_clipboard_content_s *entries,
                                 size_t entries_len) {
    bool has_html = html && html_len > 0;
    bool has_extra = false;
    if (entries) {
        for (size_t i = 0; i < entries_len; i++) {
            const ghostty_clipboard_content_s *entry = &entries[i];
            if (!entry->mime || !entry->data || entry->len == 0) continue;
            if (strcmp(entry->mime, "text/plain") == 0 ||
                strcmp(entry->mime, "text/html") == 0) continue;
            has_extra = true;
            break;
        }
    }
    if (!content && !has_html && !has_extra) return false;

    char *copy = NULL;
    if (content) {
        copy = dup_n(content, len);
        if (!copy) return false;
    }
    char *html_copy = NULL;
    if (has_html) {
        html_copy = dup_n(html, html_len);
        if (!html_copy) {
            free(copy);
            return false;
        }
    }

    OH_Pasteboard *pasteboard = OH_Pasteboard_Create();
    OH_UdmfData *data = OH_UdmfData_Create();
    OH_UdmfRecord *record = OH_UdmfRecord_Create();
    OH_UdsPlainText *plain = copy ? OH_UdsPlainText_Create() : NULL;
    OH_UdsHtml *html_uds = html_copy ? OH_UdsHtml_Create() : NULL;
    int status = -1;
    bool added = false;
    if (pasteboard && data && record) {
        if (copy && plain &&
            OH_UdsPlainText_SetContent(plain, copy) == 0 &&
            OH_UdmfRecord_AddPlainText(record, plain) == 0) {
            added = true;
        }
        if (html_copy && html_uds &&
            OH_UdsHtml_SetContent(html_uds, html_copy) == 0 &&
            OH_UdsHtml_SetPlainContent(html_uds, copy ? copy : "") == 0 &&
            OH_UdmfRecord_AddHtml(record, html_uds) == 0) {
            added = true;
        }
        if (entries) {
            for (size_t i = 0; i < entries_len; i++) {
                const ghostty_clipboard_content_s *entry = &entries[i];
                if (!entry->mime || !entry->data || entry->len == 0) continue;
                if (strcmp(entry->mime, "text/plain") == 0 ||
                    strcmp(entry->mime, "text/html") == 0) continue;
                if (OH_UdmfRecord_AddGeneralEntry(record, entry->mime,
                        (unsigned char *)entry->data, (unsigned int)entry->len) == 0) {
                    added = true;
                }
            }
        }
        if (added && OH_UdmfData_AddRecord(data, record) == 0) {
            status = OH_Pasteboard_SetData(pasteboard, data);
        }
    }
    OH_UdsHtml_Destroy(html_uds);
    OH_UdsPlainText_Destroy(plain);
    OH_UdmfRecord_Destroy(record);
    OH_UdmfData_Destroy(data);
    OH_Pasteboard_Destroy(pasteboard);
    free(html_copy);
    free(copy);
    return status == 0;
}

static bool clipboard_write_rich(const char *content, size_t len, const char *html, size_t html_len) {
    return clipboard_write_udmf(content, len, html, html_len, NULL, 0);
}

static bool clipboard_write_contents(const ghostty_clipboard_content_s *contents, size_t content_len) {
    if (!contents || content_len == 0) return false;
    const char *text = NULL;
    size_t text_len = 0;
    const char *html = NULL;
    size_t html_len = 0;
    for (size_t i = 0; i < content_len; i++) {
        const ghostty_clipboard_content_s *entry = &contents[i];
        if (!entry->mime || !entry->data) continue;
        if (strcmp(entry->mime, "text/plain") == 0 && !text) {
            text = entry->data;
            text_len = entry->len;
        } else if (strcmp(entry->mime, "text/html") == 0 && !html) {
            html = entry->data;
            html_len = entry->len;
        }
    }
    if (!text) {
        for (size_t i = 0; i < content_len; i++) {
            const ghostty_clipboard_content_s *entry = &contents[i];
            if (entry->mime && entry->data && strncmp(entry->mime, "text/", 5) == 0) {
                text = entry->data;
                text_len = entry->len;
                break;
            }
        }
    }
    return clipboard_write_udmf(text, text_len, html, html_len, contents, content_len);
}

static bool clipboard_write_plain(const char *content, size_t len) {
    return clipboard_write_rich(content, len, NULL, 0);
}

static char *clipboard_read_text(size_t *out_len) {
    OH_Pasteboard *pasteboard = OH_Pasteboard_Create();
    int status = -1;
    OH_UdmfData *data = pasteboard ? OH_Pasteboard_GetData(pasteboard, &status) : NULL;
    OH_UdsPlainText *plain = OH_UdsPlainText_Create();
    const char *content = NULL;
    char *copy = NULL;
    if (data && plain && OH_UdmfData_GetPrimaryPlainText(data, plain) == 0) {
        content = OH_UdsPlainText_GetContent(plain);
    }
    if (content) {
        size_t len = strlen(content);
        copy = dup_n(content, len);
        if (out_len) *out_len = len;
    }
    OH_UdsPlainText_Destroy(plain);
    OH_UdmfData_Destroy(data);
    OH_Pasteboard_Destroy(pasteboard);
    return copy;
}

/* ------------------------------------------------------------------ */
/* Tree helpers                                                        */
/* ------------------------------------------------------------------ */

static Pane *find_pane_by_id(int id) {
    if (id <= 0) return NULL;
    if (quick_pane && quick_pane->id == id) return quick_pane;
    for (int t = 0; t < tab_count; t++) {
        Node *stack[MAX_LEAVES * 2];
        int sp = 0;
        if (tabs[t].root) stack[sp++] = tabs[t].root;
        while (sp > 0) {
            Node *n = stack[--sp];
            if (!n) continue;
            if (n->kind == NODE_LEAF) {
                if (n->pane && n->pane->id == id) return n->pane;
            } else {
                if (n->a && sp < (int)(sizeof(stack) / sizeof(stack[0]))) stack[sp++] = n->a;
                if (n->b && sp < (int)(sizeof(stack) / sizeof(stack[0]))) stack[sp++] = n->b;
            }
        }
    }
    return NULL;
}

static bool tree_contains(Node *n, Pane *pane) {
    if (!n) return false;
    if (n->kind == NODE_LEAF) return n->pane == pane;
    return tree_contains(n->a, pane) || tree_contains(n->b, pane);
}

static int find_tab_index_for_pane(Pane *pane) {
    if (!pane) return -1;
    for (int i = 0; i < tab_count; i++) {
        if (tree_contains(tabs[i].root, pane)) return i;
    }
    return -1;
}

static Tab *tab_for_pane(Pane *pane) {
    int idx = find_tab_index_for_pane(pane);
    return idx >= 0 ? &tabs[idx] : NULL;
}

static Pane *first_leaf_pane(Node *n) {
    if (!n) return NULL;
    if (n->kind == NODE_LEAF) return n->pane;
    Pane *p = first_leaf_pane(n->a);
    if (p) return p;
    return first_leaf_pane(n->b);
}

static Pane *last_leaf_pane(Node *n) {
    if (!n) return NULL;
    if (n->kind == NODE_LEAF) return n->pane;
    Pane *p = last_leaf_pane(n->b);
    if (p) return p;
    return last_leaf_pane(n->a);
}

static int collect_leaves(Node *n, Pane **out, int max) {
    if (!n || max <= 0) return 0;
    if (n->kind == NODE_LEAF) {
        if (n->pane) {
            out[0] = n->pane;
            return 1;
        }
        return 0;
    }
    int count = collect_leaves(n->a, out, max);
    if (count < max) count += collect_leaves(n->b, out + count, max - count);
    return count;
}

static int count_leaves(Node *n) {
    if (!n) return 0;
    if (n->kind == NODE_LEAF) return n->pane ? 1 : 0;
    return count_leaves(n->a) + count_leaves(n->b);
}

static Pane *focused_pane(void) {
    if (quick_visible && quick_pane && quick_pane->surface && !quick_pane->closing) return quick_pane;
    if (active_tab < 0 || active_tab >= tab_count) return NULL;
    Tab *t = &tabs[active_tab];
    if (t->active && t->active->surface && !t->active->closing) return t->active;
    Pane *p = first_leaf_pane(t->root);
    if (p) t->active = p;
    return p;
}

static Node *node_new_leaf(Pane *pane) {
    Node *n = calloc(1, sizeof(Node));
    if (!n) return NULL;
    n->kind = NODE_LEAF;
    n->pane = pane;
    if (pane) pane->node = n;
    return n;
}

static void free_pane(Pane *pane) {
    if (!pane) return;
    pane->closing = true;
    ghostty_surface_t surface = pane->surface;
    pane->surface = NULL;
    if (surface) ghostty_surface_free(surface);
    free(pane->frame);
    pane->frame = NULL;
    free(pane);
}

static void node_free_tree(Node *n) {
    if (!n) return;
    if (n->kind == NODE_SPLIT) {
        node_free_tree(n->a);
        node_free_tree(n->b);
    } else if (n->pane) {
        free_pane(n->pane);
    }
    free(n);
}

static void apply_focus_states(void) {
    Pane *fp = focused_pane();
    for (int t = 0; t < tab_count; t++) {
        Tab *tab = &tabs[t];
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
        for (int i = 0; i < count; i++) {
            Pane *p = leaves[i];
            if (!p || !p->surface || p->closing) continue;
            bool want = (t == active_tab) && (p == fp);
            if (p->focus_state != want) {
                p->focus_state = want;
                ghostty_surface_set_focus(p->surface, want);
            }
        }
    }
    if (quick_pane && quick_pane->surface && !quick_pane->closing) {
        bool want = quick_visible;
        if (quick_pane->focus_state != want) {
            quick_pane->focus_state = want;
            ghostty_surface_set_focus(quick_pane->surface, want);
        }
    }
}

/* ------------------------------------------------------------------ */
/* Pending actions                                                     */
/* ------------------------------------------------------------------ */

static void free_pending_action(PendingAction *a) {
    if (!a) return;
    free(a->s1);
    free(a->s2);
    free(a->export_contents);
    a->s1 = NULL;
    a->s2 = NULL;
    a->export_contents = NULL;
    a->export_len = 0;
    if (a->config_clone) {
        ghostty_config_free(a->config_clone);
        a->config_clone = NULL;
    }
}

static void queue_action(PendingAction *a) {
    if (pending_action_count >= MAX_PENDING_ACTIONS) {
        free_pending_action(a);
        return;
    }
    pending_actions[pending_action_count++] = *a;
}

static int pane_id_from_surface(ghostty_surface_t surface) {
    if (!surface) return 0;
    void *ud = ghostty_surface_userdata(surface);
    if (!ud) return 0;
    Pane *pane = (Pane *)ud;
    return pane->id;
}

static void queue_close_surface(Pane *pane) {
    if (!pane || pane->closing) return;
    PendingAction a;
    memset(&a, 0, sizeof(a));
    a.tag = PEND_CLOSE_SURFACE;
    a.pane_id = pane->id;
    queue_action(&a);
}

/* ------------------------------------------------------------------ */
/* Config                                                              */
/* ------------------------------------------------------------------ */

static const char *compat_config_contents =
    "# OpenHarmony defaults: also accept macOS-style Command (Super) shortcuts.\n"
    "keybind = super+t=new_tab\n"
    "keybind = super+n=new_window\n"
    "keybind = super+w=close_surface\n"
    "keybind = super+alt+w=close_tab:this\n"
    "keybind = super+shift+w=close_window\n"
    "keybind = super+d=new_split:right\n"
    "keybind = super+shift+d=new_split:down\n"
    "keybind = super+alt+left=goto_split:left\n"
    "keybind = super+alt+right=goto_split:right\n"
    "keybind = super+alt+up=goto_split:up\n"
    "keybind = super+alt+down=goto_split:down\n"
    "keybind = super+ctrl+left=resize_split:left,10\n"
    "keybind = super+ctrl+right=resize_split:right,10\n"
    "keybind = super+ctrl+up=resize_split:up,10\n"
    "keybind = super+ctrl+down=resize_split:down,10\n"
    "keybind = super+ctrl+equal=equalize_splits\n"
    "keybind = super+shift+p=toggle_command_palette\n"
    "keybind = super+f=start_search\n"
    "keybind = super+e=search_selection\n"
    "keybind = super+g=navigate_search:next\n"
    "keybind = super+shift+g=navigate_search:previous\n"
    "keybind = super+comma=open_config\n"
    "keybind = super+shift+comma=reload_config\n"
    "keybind = super+c=copy_to_clipboard:mixed\n"
    "keybind = super+v=paste_from_clipboard\n"
    "keybind = super+a=select_all\n"
    "keybind = super+k=clear_screen\n"
    "keybind = super+q=quit\n"
    "keybind = super+equal=increase_font_size:1\n"
    "keybind = super+minus=decrease_font_size:1\n"
    "keybind = super+0=reset_font_size\n"
    "keybind = super+enter=toggle_split_zoom\n"
    "keybind = super+shift+enter=toggle_fullscreen\n"
    "keybind = super+1=goto_tab:1\n"
    "keybind = super+2=goto_tab:2\n"
    "keybind = super+3=goto_tab:3\n"
    "keybind = super+4=goto_tab:4\n"
    "keybind = super+5=goto_tab:5\n"
    "keybind = super+6=goto_tab:6\n"
    "keybind = super+7=goto_tab:7\n"
    "keybind = super+8=goto_tab:8\n"
    "keybind = super+9=last_tab\n"
    "keybind = super+left=text:\\x01\n"
    "keybind = super+right=text:\\x05\n"
    "keybind = super+backspace=text:\\x15\n"
    "keybind = alt+left=esc:b\n"
    "keybind = alt+right=esc:f\n"
    "font-size = 13\n"
    "shell-integration-features = cursor,title,no-path\n";

static void write_fontconfig(void) {
    if (working_directory[0] == '\0') return;
    char dir[4300];
    char cache[4300];
    char cfg_path[4300];
    snprintf(dir, sizeof(dir), "%s/fontconfig-cache", working_directory);
    mkdir(dir, 0700);
    snprintf(cfg_path, sizeof(cfg_path), "%s/fonts.conf", working_directory);
    FILE *f = fopen(cfg_path, "wb");
    if (!f) return;
    fprintf(f,
        "<?xml version=\"1.0\"?>\n"
        "<!DOCTYPE fontconfig SYSTEM \"urn:fontconfig:fonts.dtd\">\n"
        "<fontconfig>\n"
        "  <dir>/system/fonts</dir>\n"
        "  <dir>/storage/Users/currentUser/.harmonybrew/share/fonts</dir>\n"
        "  <dir>/storage/Users/currentUser/.local/share/fonts</dir>\n"
        "  <dir>/storage/Users/currentUser/.fonts</dir>\n"
        "  <cachedir>%s</cachedir>\n"
        "  <alias binding=\"same\"><family>monospace</family><prefer>\n"
        "    <family>Noto Sans Mono CJK SC</family><family>Noto Sans Mono</family>\n"
        "    <family>JetBrains Mono NL</family><family>DejaVu Sans Mono</family>\n"
        "  </prefer></alias>\n"
        "  <alias binding=\"same\"><family>mono</family><prefer>\n"
        "    <family>Noto Sans Mono CJK SC</family><family>Noto Sans Mono</family>\n"
        "  </prefer></alias>\n"
        "  <alias binding=\"same\"><family>sans-serif</family><prefer>\n"
        "    <family>HarmonyOS Sans</family><family>Noto Sans CJK SC</family>\n"
        "  </prefer></alias>\n"
        "  <alias binding=\"same\"><family>serif</family><prefer>\n"
        "    <family>Noto Serif CJK SC</family><family>Noto Serif</family>\n"
        "  </prefer></alias>\n"
        "</fontconfig>\n", dir);
    fclose(f);
    setenv("FONTCONFIG_FILE", cfg_path, 1);
    setenv("FONTCONFIG_PATH", working_directory, 1);
}

static void write_compat_config(void) {
    if (working_directory[0] == '\0') return;
    snprintf(compat_config_path, sizeof(compat_config_path),
             "%s/compat.ghostty", working_directory);
    FILE *f = fopen(compat_config_path, "wb");
    if (!f) {
        compat_config_path[0] = '\0';
        return;
    }
    fwrite(compat_config_contents, 1, strlen(compat_config_contents), f);
    fclose(f);
}

static void wakeup_cb(void *userdata) { (void)userdata; }

static bool dir_accessible(const char *path);

static const char *default_shell_cwd(void) {
    if (configured_working_directory[0] && dir_accessible(configured_working_directory)) {
        return configured_working_directory;
    }
    if (access("/storage/Users/currentUser", X_OK) == 0) return "/storage/Users/currentUser";
    if (access(working_directory, X_OK) == 0) return working_directory;
    return "/data/storage/el2/base/haps/entry/files";
}

static const char *shell_home_dir(void) {
    if (access("/storage/Users/currentUser", X_OK) == 0) return "/storage/Users/currentUser";
    if (access(working_directory, X_OK) == 0) return working_directory;
    return "/data/storage/el2/base/haps/entry/files";
}

static bool valid_tab_color(const char *color) {
    if (!color || !color[0]) return false;
    static const char *const colors[] = {
        "none", "blue", "purple", "pink", "red", "orange",
        "yellow", "green", "teal", "graphite"
    };
    for (size_t i = 0; i < sizeof(colors) / sizeof(colors[0]); i++) {
        if (strcmp(color, colors[i]) == 0) return true;
    }
    return false;
}

static void parse_layout_config(ghostty_config_t cfg) {
    window_new_tab_at_end = false;
    tab_inherit_cwd = true;
    split_inherit_cwd = true;
    window_inherit_cwd = true;
    window_inherit_font_size = true;
    has_window_pos = false;
    window_pos_x = 0;
    window_pos_y = 0;
    if (!cfg) return;
    const char *pos = NULL;
    if (ghostty_config_get(cfg, &pos, "window-new-tab-position",
                           strlen("window-new-tab-position")) && pos &&
        strcmp(pos, "end") == 0) {
        window_new_tab_at_end = true;
    }
    bool inherit = true;
    if (ghostty_config_get(cfg, &inherit, "tab-inherit-working-directory",
                           strlen("tab-inherit-working-directory"))) {
        tab_inherit_cwd = inherit;
    }
    inherit = true;
    if (ghostty_config_get(cfg, &inherit, "split-inherit-working-directory",
                           strlen("split-inherit-working-directory"))) {
        split_inherit_cwd = inherit;
    }
    inherit = true;
    if (ghostty_config_get(cfg, &inherit, "window-inherit-working-directory",
                           strlen("window-inherit-working-directory"))) {
        window_inherit_cwd = inherit;
    }
    inherit = true;
    if (ghostty_config_get(cfg, &inherit, "window-inherit-font-size",
                           strlen("window-inherit-font-size"))) {
        window_inherit_font_size = inherit;
    }
    short px = 0;
    short py = 0;
    bool has_x = ghostty_config_get(cfg, &px, "window-position-x",
                                    strlen("window-position-x"));
    bool has_y = ghostty_config_get(cfg, &py, "window-position-y",
                                    strlen("window-position-y"));
    if (has_x && has_y) {
        has_window_pos = true;
        window_pos_x = (int)px;
        window_pos_y = (int)py;
    }
}

static void parse_drag_handle_config(ghostty_config_t cfg) {
    set_string(drag_handle_mode, sizeof(drag_handle_mode), "auto");
    if (!cfg) return;
    const char *mode = NULL;
    if (ghostty_config_get(cfg, &mode, "drag-handle", strlen("drag-handle")) &&
        mode && mode[0]) {
        if (strcmp(mode, "always") == 0 || strcmp(mode, "never") == 0) {
            set_string(drag_handle_mode, sizeof(drag_handle_mode), mode);
        }
    }
}

static void parse_quick_config(ghostty_config_t cfg) {
    set_string(quick_position, sizeof(quick_position), "top");
    set_string(quick_screen_mode, sizeof(quick_screen_mode), "main");
    set_string(quick_space_behavior, sizeof(quick_space_behavior), "move");
    memset(&quick_primary, 0, sizeof(quick_primary));
    memset(&quick_secondary, 0, sizeof(quick_secondary));
    quick_autohide = false;
    if (!cfg) return;
    bool autohide = false;
    if (ghostty_config_get(cfg, &autohide, "quick-terminal-autohide",
                           strlen("quick-terminal-autohide"))) {
        quick_autohide = autohide;
    }
    double anim = 0.2;
    if (ghostty_config_get(cfg, &anim, "quick-terminal-animation-duration",
                           strlen("quick-terminal-animation-duration"))) {
        if (anim < 0.0) anim = 0.0;
        if (anim > 5.0) anim = 5.0;
    }
    quick_animation_duration = anim;
    const char *pos = NULL;
    if (ghostty_config_get(cfg, &pos, "quick-terminal-position",
                           strlen("quick-terminal-position")) && pos && pos[0]) {
        set_string(quick_position, sizeof(quick_position), pos);
    }
    const char *screen = NULL;
    if (ghostty_config_get(cfg, &screen, "quick-terminal-screen",
                           strlen("quick-terminal-screen")) && screen && screen[0]) {
        if (strcmp(screen, "mouse") == 0) set_string(quick_screen_mode, sizeof(quick_screen_mode), "mouse");
        else if (strcmp(screen, "macos-menu-bar") == 0) set_string(quick_screen_mode, sizeof(quick_screen_mode), "macos-menu-bar");
        else set_string(quick_screen_mode, sizeof(quick_screen_mode), "main");
    }
    const char *space_behavior = NULL;
    if (ghostty_config_get(cfg, &space_behavior, "quick-terminal-space-behavior",
                           strlen("quick-terminal-space-behavior")) && space_behavior && space_behavior[0]) {
        if (strcmp(space_behavior, "remain") == 0) set_string(quick_space_behavior, sizeof(quick_space_behavior), "remain");
        else set_string(quick_space_behavior, sizeof(quick_space_behavior), "move");
    }
    QuickTerminalSizePairC size;
    memset(&size, 0, sizeof(size));
    if (ghostty_config_get(cfg, &size, "quick-terminal-size",
                           strlen("quick-terminal-size"))) {
        quick_primary = size.primary;
        quick_secondary = size.secondary;
    }
}

static void parse_behavior_config(ghostty_config_t cfg) {
    mouse_hide_while_typing = false;
    window_step_resize = false;
    initial_window_enabled = true;
    quit_after_last_window_closed = false;
    quit_after_last_window_closed_delay_ms = 0;
    focus_follows_mouse = false;
    window_title_font_family[0] = '\0';
    notify_command_finish_mode = 0;
    notify_command_finish_bell = true;
    notify_command_finish_notify = false;
    notify_command_finish_after_ms = 5000;
    set_string(right_click_action, sizeof(right_click_action), "context-menu");
    set_string(middle_click_action, sizeof(middle_click_action), "primary-paste");
    window_decorations_config = true;
    set_string(macos_window_buttons, sizeof(macos_window_buttons), "visible");
    set_string(macos_titlebar_style, sizeof(macos_titlebar_style), "transparent");
    set_string(macos_titlebar_proxy_icon, sizeof(macos_titlebar_proxy_icon), "visible");
    macos_window_shadow = true;
    set_string(macos_non_native_fullscreen, sizeof(macos_non_native_fullscreen), "false");
    window_vsync_config = true;
    set_string(macos_option_as_alt, sizeof(macos_option_as_alt), "auto");
    macos_secure_input_indication = true;
    macos_auto_secure_input = true;
    set_string(window_theme_mode, sizeof(window_theme_mode), "auto");
    window_titlebar_bg[0] = '\0';
    window_titlebar_fg[0] = '\0';
    set_string(window_colorspace_mode, sizeof(window_colorspace_mode), "srgb");
    bell_audio_path[0] = '\0';
    bell_audio_volume = 0.5;
    if (!cfg) return;
    const char *wtheme = NULL;
    if (ghostty_config_get(cfg, &wtheme, "window-theme", strlen("window-theme")) &&
        wtheme && wtheme[0]) {
        set_string(window_theme_mode, sizeof(window_theme_mode), wtheme);
    }
    const char *window_buttons = NULL;
    if (ghostty_config_get(cfg, &window_buttons, "macos-window-buttons",
                           strlen("macos-window-buttons")) &&
        window_buttons && window_buttons[0]) {
        set_string(macos_window_buttons, sizeof(macos_window_buttons), window_buttons);
    }
    const char *titlebar_style = NULL;
    if (ghostty_config_get(cfg, &titlebar_style, "macos-titlebar-style",
                           strlen("macos-titlebar-style")) &&
        titlebar_style && titlebar_style[0]) {
        set_string(macos_titlebar_style, sizeof(macos_titlebar_style), titlebar_style);
    }
    const char *proxy_icon = NULL;
    if (ghostty_config_get(cfg, &proxy_icon, "macos-titlebar-proxy-icon",
                           strlen("macos-titlebar-proxy-icon")) &&
        proxy_icon && proxy_icon[0]) {
        if (strcmp(proxy_icon, "hidden") == 0) set_string(macos_titlebar_proxy_icon, sizeof(macos_titlebar_proxy_icon), "hidden");
        else set_string(macos_titlebar_proxy_icon, sizeof(macos_titlebar_proxy_icon), "visible");
    }
    bool secure_indication = true;
    if (ghostty_config_get(cfg, &secure_indication, "macos-secure-input-indication",
                           strlen("macos-secure-input-indication"))) {
        macos_secure_input_indication = secure_indication;
    }
    bool auto_secure = true;
    if (ghostty_config_get(cfg, &auto_secure, "macos-auto-secure-input",
                           strlen("macos-auto-secure-input"))) {
        macos_auto_secure_input = auto_secure;
    }
    bool window_shadow = true;
    if (ghostty_config_get(cfg, &window_shadow, "macos-window-shadow",
                           strlen("macos-window-shadow"))) {
        macos_window_shadow = window_shadow;
    }
    const char *non_native = NULL;
    if (ghostty_config_get(cfg, &non_native, "macos-non-native-fullscreen",
                           strlen("macos-non-native-fullscreen")) && non_native && non_native[0]) {
        if (strcmp(non_native, "true") == 0 || strcmp(non_native, "visible-menu") == 0 ||
            strcmp(non_native, "padded-notch") == 0) {
            set_string(macos_non_native_fullscreen, sizeof(macos_non_native_fullscreen), non_native);
        } else {
            set_string(macos_non_native_fullscreen, sizeof(macos_non_native_fullscreen), "false");
        }
    }
    bool vsync = true;
    if (ghostty_config_get(cfg, &vsync, "window-vsync", strlen("window-vsync"))) {
        window_vsync_config = vsync;
    }
    renderer_set_swap_interval(window_vsync_config);
    const char *option_alt = NULL;
    if (ghostty_config_get(cfg, &option_alt, "macos-option-as-alt",
                           strlen("macos-option-as-alt")) && option_alt && option_alt[0]) {
        set_string(macos_option_as_alt, sizeof(macos_option_as_alt), option_alt);
    }
    const char *colorspace = NULL;
    if (ghostty_config_get(cfg, &colorspace, "window-colorspace",
                           strlen("window-colorspace")) &&
        colorspace && colorspace[0]) {
        set_string(window_colorspace_mode, sizeof(window_colorspace_mode), colorspace);
    }
    ghostty_config_color_s titlebar_bg;
    if (ghostty_config_get(cfg, &titlebar_bg, "window-titlebar-background",
                           strlen("window-titlebar-background"))) {
        snprintf(window_titlebar_bg, sizeof(window_titlebar_bg), "#%02x%02x%02x",
                 titlebar_bg.r, titlebar_bg.g, titlebar_bg.b);
    }
    ghostty_config_color_s titlebar_fg;
    if (ghostty_config_get(cfg, &titlebar_fg, "window-titlebar-foreground",
                           strlen("window-titlebar-foreground"))) {
        snprintf(window_titlebar_fg, sizeof(window_titlebar_fg), "#%02x%02x%02x",
                 titlebar_fg.r, titlebar_fg.g, titlebar_fg.b);
    }
    bool hide_mouse = false;
    if (ghostty_config_get(cfg, &hide_mouse, "mouse-hide-while-typing",
                           strlen("mouse-hide-while-typing"))) {
        mouse_hide_while_typing = hide_mouse;
    }
    bool step_resize = false;
    if (ghostty_config_get(cfg, &step_resize, "window-step-resize",
                           strlen("window-step-resize"))) {
        window_step_resize = step_resize;
    }
    bool initial_window = true;
    if (ghostty_config_get(cfg, &initial_window, "initial-window",
                           strlen("initial-window"))) {
        initial_window_enabled = initial_window;
    }
    bool quit_after_close = false;
    if (ghostty_config_get(cfg, &quit_after_close, "quit-after-last-window-closed",
                           strlen("quit-after-last-window-closed"))) {
        quit_after_last_window_closed = quit_after_close;
    }
    size_t quit_delay_ns = 0;
    if (ghostty_config_get(cfg, &quit_delay_ns, "quit-after-last-window-closed-delay",
                           strlen("quit-after-last-window-closed-delay"))) {
        quit_after_last_window_closed_delay_ms = (long long)(quit_delay_ns / 1000000ull);
        if (quit_after_last_window_closed_delay_ms < 0) quit_after_last_window_closed_delay_ms = 0;
    }
    bool focus_mouse = false;
    if (ghostty_config_get(cfg, &focus_mouse, "focus-follows-mouse",
                           strlen("focus-follows-mouse"))) {
        focus_follows_mouse = focus_mouse;
    }
    const char *title_font = NULL;
    if (ghostty_config_get(cfg, &title_font, "window-title-font-family",
                           strlen("window-title-font-family")) &&
        title_font && title_font[0]) {
        set_string(window_title_font_family, sizeof(window_title_font_family), title_font);
    }
    const char *notify_mode = NULL;
    if (ghostty_config_get(cfg, &notify_mode, "notify-on-command-finish",
                           strlen("notify-on-command-finish")) && notify_mode) {
        if (strcmp(notify_mode, "always") == 0) notify_command_finish_mode = 2;
        else if (strcmp(notify_mode, "unfocused") == 0) notify_command_finish_mode = 1;
        else notify_command_finish_mode = 0;
    }
    uint32_t notify_actions = 1u;
    if (ghostty_config_get(cfg, &notify_actions, "notify-on-command-finish-action",
                           strlen("notify-on-command-finish-action"))) {
        notify_command_finish_bell = (notify_actions & 1u) != 0;
        notify_command_finish_notify = (notify_actions & 2u) != 0;
    }
    size_t notify_after_ns = 5000000000ull;
    if (ghostty_config_get(cfg, &notify_after_ns, "notify-on-command-finish-after",
                           strlen("notify-on-command-finish-after"))) {
        notify_command_finish_after_ms = (long long)(notify_after_ns / 1000000ull);
        if (notify_command_finish_after_ms < 0) notify_command_finish_after_ms = 0;
    }
    const char *right_click = NULL;
    if (ghostty_config_get(cfg, &right_click, "right-click-action",
                           strlen("right-click-action")) && right_click && right_click[0]) {
        set_string(right_click_action, sizeof(right_click_action), right_click);
    }
    const char *middle_click = NULL;
    if (ghostty_config_get(cfg, &middle_click, "middle-click-action",
                           strlen("middle-click-action")) && middle_click && middle_click[0]) {
        set_string(middle_click_action, sizeof(middle_click_action), middle_click);
    }
    const char *decor = NULL;
    if (ghostty_config_get(cfg, &decor, "window-decoration",
                           strlen("window-decoration")) && decor &&
        strcmp(decor, "none") == 0) {
        window_decorations_config = false;
    }
    ghostty_config_path_s bell_path;
    memset(&bell_path, 0, sizeof(bell_path));
    if (ghostty_config_get(cfg, &bell_path, "bell-audio-path",
                           strlen("bell-audio-path")) &&
        bell_path.path && bell_path.path[0]) {
        set_string(bell_audio_path, sizeof(bell_audio_path), bell_path.path);
    }
    double volume = 0.5;
    if (ghostty_config_get(cfg, &volume, "bell-audio-volume",
                           strlen("bell-audio-volume"))) {
        if (volume < 0.0) volume = 0.0;
        if (volume > 1.0) volume = 1.0;
        bell_audio_volume = volume;
    }
}

static void set_theme_from_config(ghostty_config_t cfg) {
    ghostty_config_color_s bg;
    ghostty_config_color_s fg;
    float font = 0.0f;
    if (cfg && ghostty_config_get(cfg, &bg, "background", strlen("background"))) {
        theme_bg[0] = bg.r;
        theme_bg[1] = bg.g;
        theme_bg[2] = bg.b;
    }
    if (cfg && ghostty_config_get(cfg, &fg, "foreground", strlen("foreground"))) {
        theme_fg[0] = fg.r;
        theme_fg[1] = fg.g;
        theme_fg[2] = fg.b;
    }
    double bg_opacity = 1.0;
    if (cfg && ghostty_config_get(cfg, &bg_opacity, "background-opacity",
                                  strlen("background-opacity"))) {
        if (bg_opacity < 0.0) bg_opacity = 0.0;
        if (bg_opacity > 1.0) bg_opacity = 1.0;
    }
    background_opacity_config = bg_opacity;
    ghostty_config_color_s divider;
    if (cfg && ghostty_config_get(cfg, &divider, "split-divider-color", strlen("split-divider-color"))) {
        theme_divider[0] = divider.r;
        theme_divider[1] = divider.g;
        theme_divider[2] = divider.b;
        theme_divider_set = true;
    } else {
        theme_divider_set = false;
    }
    double uopacity = 0.7;
    if (cfg && ghostty_config_get(cfg, &uopacity, "unfocused-split-opacity",
                                  strlen("unfocused-split-opacity"))) {
        if (uopacity < 0.15) uopacity = 0.15;
        if (uopacity > 1.0) uopacity = 1.0;
    } else {
        uopacity = 0.7;
    }
    unfocused_split_opacity = uopacity;
    ghostty_config_color_s ufill;
    if (cfg && ghostty_config_get(cfg, &ufill, "unfocused-split-fill",
                                  strlen("unfocused-split-fill"))) {
        theme_unfocused_fill[0] = ufill.r;
        theme_unfocused_fill[1] = ufill.g;
        theme_unfocused_fill[2] = ufill.b;
        theme_unfocused_fill_set = true;
    } else {
        theme_unfocused_fill_set = false;
    }
    uint32_t sfeatures = 5u;
    if (cfg && ghostty_config_get(cfg, &sfeatures, "shell-integration-features",
                                  strlen("shell-integration-features"))) {
        apply_shell_feature_bits(sfeatures);
    } else {
        apply_shell_feature_bits(5u);
    }
    const char *sintegration = NULL;
    if (cfg && ghostty_config_get(cfg, &sintegration, "shell-integration",
                                  strlen("shell-integration")) && sintegration &&
        strcmp(sintegration, "none") == 0) {
        shell_integration_enabled = false;
    } else {
        shell_integration_enabled = true;
    }
    const char *wsave = NULL;
    if (cfg && ghostty_config_get(cfg, &wsave, "window-save-state",
                                  strlen("window-save-state")) && wsave &&
        strcmp(wsave, "never") == 0) {
        window_save_state_enabled = false;
    } else {
        window_save_state_enabled = true;
    }
    uint32_t preserve_bits = 0;
    if (cfg && ghostty_config_get(cfg, &preserve_bits, "split-preserve-zoom", strlen("split-preserve-zoom"))) {
        preserve_zoom_navigation = (preserve_bits & 1u) != 0;
    } else {
        preserve_zoom_navigation = false;
    }
    if (cfg && ghostty_config_get(cfg, &preserve_bits, "bell-features", strlen("bell-features"))) {
        apply_bell_features(preserve_bits);
    } else {
        apply_bell_features(12u);
    }
    parse_layout_config(cfg);
    parse_drag_handle_config(cfg);
    parse_quick_config(cfg);
    parse_behavior_config(cfg);
    if (cfg && ghostty_config_get(cfg, &font, "font-size", strlen("font-size")) && font > 0.0f) {
        config_font_points = font;
        base_font_px = font;
    }
    update_theme_hex();
}

static void resolve_config_path(void) {
    const char *xdg = getenv("XDG_CONFIG_HOME");
    char base[3800];
    if (xdg && xdg[0]) {
        snprintf(base, sizeof(base), "%s", xdg);
    } else {
        snprintf(base, sizeof(base), "%s/.config", working_directory);
    }
    char new_path[4200];
    snprintf(new_path, sizeof(new_path), "%s/ghostty/config.ghostty", base);
    if (access(new_path, R_OK) == 0) {
        set_string(config_file_path, sizeof(config_file_path), new_path);
        return;
    }
    snprintf(new_path, sizeof(new_path), "%s/ghostty/config", base);
    if (access(new_path, R_OK) == 0) {
        set_string(config_file_path, sizeof(config_file_path), new_path);
        return;
    }
    snprintf(new_path, sizeof(new_path), "%s/ghostty/config.ghostty", base);
    set_string(config_file_path, sizeof(config_file_path), new_path);
}

static void trim_config_value(char *v, char *vend, char **out) {
    while (v < vend && (*v == ' ' || *v == '\t')) v++;
    while (vend > v && (vend[-1] == '\n' || vend[-1] == '\r' ||
                        vend[-1] == ' ' || vend[-1] == '\t')) vend--;
    *vend = '\0';
    if ((v[0] == '"' || v[0] == '\'') && vend - v >= 2 && vend[-1] == v[0]) {
        v++;
        vend[-1] = '\0';
    }
    *out = v;
}

static void strip_command_prefix(char **v) {
    if (strncmp(*v, "direct:", 7) == 0) {
        *v += 7;
    } else if (strncmp(*v, "shell:", 6) == 0) {
        *v += 6;
    } else if (strncmp(*v, "direct: ", 8) == 0) {
        *v += 8;
    } else if (strncmp(*v, "shell: ", 7) == 0) {
        *v += 7;
    }
    while (**v == ' ' || **v == '\t') (*v)++;
}

static bool parse_duration_ms(const char *text, long long *out_ms) {
    if (!text || !out_ms) return false;
    const char *p = text;
    double total_ms = 0.0;
    bool any = false;
    while (*p) {
        while (*p == ' ' || *p == '\t') p++;
        if (!*p) break;
        char *end = NULL;
        double number = strtod(p, &end);
        if (end == p || number < 0.0) return false;
        p = end;
        while (*p == ' ' || *p == '\t') p++;
        double factor = 0.0;
        if (strncmp(p, "ms", 2) == 0) { factor = 1.0; p += 2; }
        else if (strncmp(p, "us", 2) == 0) { factor = 0.001; p += 2; }
        else if (strncmp(p, "ns", 2) == 0) { factor = 0.000001; p += 2; }
        else if (*p == '\xc2' && (unsigned char)p[1] == 0xb5 && p[2] == 's') { factor = 0.001; p += 3; }
        else if (*p == 's') { factor = 1000.0; p++; }
        else if (*p == 'm') { factor = 60000.0; p++; }
        else if (*p == 'h') { factor = 3600000.0; p++; }
        else if (*p == 'd') { factor = 86400000.0; p++; }
        else if (*p == 'w') { factor = 604800000.0; p++; }
        else if (*p == 'y') { factor = 31536000000.0; p++; }
        else return false;
        total_ms += number * factor;
        any = true;
    }
    if (!any) return false;
    if (total_ms < 0.0) total_ms = 0.0;
    *out_ms = (long long)(total_ms + 0.5);
    return true;
}

static void apply_configured_command(void) {
    configured_command[0] = '\0';
    configured_initial_command[0] = '\0';
    configured_working_directory[0] = '\0';
    set_string(window_show_tab_bar_mode, sizeof(window_show_tab_bar_mode), "auto");
    set_string(gtk_titlebar_style_mode, sizeof(gtk_titlebar_style_mode), "native");
    undo_timeout_ms = 5000;
    if (!config_file_path[0]) return;
    FILE *f = fopen(config_file_path, "rb");
    if (!f) return;
    char line[8192];
    while (fgets(line, sizeof(line), f)) {
        char *p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '\0' || *p == '\n' || *p == '\r' || *p == '#') continue;
        char *eq = strchr(p, '=');
        if (!eq) continue;
        char *kend = eq;
        while (kend > p && (kend[-1] == ' ' || kend[-1] == '\t')) kend--;
        size_t klen = (size_t)(kend - p);
        char *v = NULL;
        trim_config_value(eq + 1, eq + 1 + strlen(eq + 1), &v);
        if (!v || !v[0]) continue;
        if (klen == 7 && strncmp(p, "command", 7) == 0) {
            char *cmd = v;
            strip_command_prefix(&cmd);
            if (cmd[0]) set_string(configured_command, sizeof(configured_command), cmd);
            const char *first_end = cmd;
            while (*first_end && *first_end != ' ' && *first_end != '\t') first_end++;
            size_t first_len = (size_t)(first_end - cmd);
            if (first_len > 0 && first_len < sizeof(shell_path) && cmd[0] == '/') {
                char candidate[4096];
                memcpy(candidate, cmd, first_len);
                candidate[first_len] = '\0';
                if (access(candidate, X_OK) == 0) {
                    set_string(shell_path, sizeof(shell_path), candidate);
                }
            }
        } else if (klen == 15 && strncmp(p, "initial-command", 15) == 0) {
            char *cmd = v;
            strip_command_prefix(&cmd);
            if (cmd[0]) set_string(configured_initial_command, sizeof(configured_initial_command), cmd);
        } else if (klen == strlen("window-show-tab-bar") &&
                   strncmp(p, "window-show-tab-bar", klen) == 0) {
            if (strcmp(v, "always") == 0 || strcmp(v, "auto") == 0 || strcmp(v, "never") == 0) {
                set_string(window_show_tab_bar_mode, sizeof(window_show_tab_bar_mode), v);
            }
        } else if (klen == strlen("gtk-titlebar-style") &&
                   strncmp(p, "gtk-titlebar-style", klen) == 0) {
            if (strcmp(v, "native") == 0 || strcmp(v, "tabs") == 0) {
                set_string(gtk_titlebar_style_mode, sizeof(gtk_titlebar_style_mode), v);
            }
        } else if (klen == 12 && strncmp(p, "undo-timeout", 12) == 0) {
            long long parsed = 0;
            if (parse_duration_ms(v, &parsed)) undo_timeout_ms = parsed;
        } else if (klen == 17 && strncmp(p, "working-directory", 17) == 0) {
            const char *home = shell_home_dir();
            if (strcmp(v, "home") == 0) {
                set_string(configured_working_directory, sizeof(configured_working_directory), home);
            } else if (strncmp(v, "~/", 2) == 0) {
                char expanded[4096];
                snprintf(expanded, sizeof(expanded), "%s/%s", home, v + 2);
                if (dir_accessible(expanded)) {
                    set_string(configured_working_directory, sizeof(configured_working_directory), expanded);
                }
            } else if (strcmp(v, "inherit") == 0) {
                char cwd[4096];
                if (getcwd(cwd, sizeof(cwd)) && dir_accessible(cwd)) {
                    set_string(configured_working_directory, sizeof(configured_working_directory), cwd);
                }
            } else if (v[0] == '/') {
                if (dir_accessible(v)) {
                    set_string(configured_working_directory, sizeof(configured_working_directory), v);
                }
            }
        }
    }
    fclose(f);
}

static ghostty_config_t load_config_from_files(void) {
    ghostty_config_t cfg = ghostty_config_new();
    if (!cfg) return NULL;
    if (compat_config_path[0] && access(compat_config_path, R_OK) == 0) {
        ghostty_config_load_file(cfg, compat_config_path);
    }
    ghostty_config_load_default_files(cfg);
    ghostty_config_load_recursive_files(cfg);
    ghostty_config_finalize(cfg);
    uint32_t diag_count = ghostty_config_diagnostics_count(cfg);
    char diag_line[512];
    snprintf(diag_line, sizeof(diag_line), "config path=%s diagnostics=%u",
             config_file_path, diag_count);
    ohos_log(diag_line);
    const char *first_diag = NULL;
    config_errors_text[0] = '\0';
    config_errors_count = 0;
    size_t errors_len = 0;
    for (uint32_t i = 0; i < diag_count; i++) {
        ghostty_diagnostic_s diag = ghostty_config_get_diagnostic(cfg, i);
        if (diag.message) {
            ohos_log(diag.message);
            if (!first_diag) first_diag = diag.message;
            config_errors_count++;
            size_t msg_len = strlen(diag.message);
            if (errors_len + msg_len + 2 < sizeof(config_errors_text)) {
                if (errors_len > 0) config_errors_text[errors_len++] = '\n';
                memcpy(config_errors_text + errors_len, diag.message, msg_len);
                errors_len += msg_len;
                config_errors_text[errors_len] = '\0';
            }
        }
    }
    if (diag_count > 0) {
        event_start("config-error");
        event_str("message", first_diag ? first_diag : "Configuration error");
        event_int("count", (long long)diag_count);
        event_str("details", config_errors_text);
        event_end();
    }
    return cfg;
}

/* ------------------------------------------------------------------ */
/* Surface / pane creation                                             */
/* ------------------------------------------------------------------ */

typedef struct {
    char bash_env[4300];
    char bash_hist[4300];
    char fish_dir[4300];
    char fish_xdg[4400];
    char resources_dir[4400];
} ShellEnvPaths;

static bool shell_basename_is(const char *path, const char *name) {
    if (!path || !name) return false;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    return strstr(base, name) != NULL;
}

static bool shell_basename_equals(const char *path, const char *name) {
    if (!path || !name) return false;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    return strcmp(base, name) == 0;
}

static int build_env_vars(ghostty_env_var_s *env_vars, int max,
                          char *zdotdir_buf, size_t zdotdir_cap,
                          ShellEnvPaths *paths) {
    int n = 0;
    const char *shell_home = "/storage/Users/currentUser";
    if (access(shell_home, X_OK) != 0) shell_home = working_directory;
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "HOME", shell_home };
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "PWD", working_directory };
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "SHELL", shell_path };
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "TERM", "xterm-256color" };
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "COLORTERM", "truecolor" };
    if (n < max) env_vars[n++] = (ghostty_env_var_s){ "PATH",
        "/storage/Users/currentUser/.harmonybrew/bin:/storage/Users/currentUser/.harmonybrew/sbin:"
        "/storage/Users/currentUser/.local/bin:/storage/Users/currentUser/usr/local/bin:"
        "/usr/local/bin:/usr/bin:/bin:/system/bin:/vendor/bin:/data/app/bin:/data/service/hnp/bin" };
    if (shell_integration_enabled && n < max) {
        env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_SHELL_FEATURES", shell_features_env };
    }
    if (shell_integration_enabled && paths) {
        snprintf(paths->resources_dir, sizeof(paths->resources_dir),
                 "%s/ghostty-resources", working_directory);
        if (n < max) env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_RESOURCES_DIR", paths->resources_dir };
    }
    if (shell_integration_enabled && shell_basename_is(shell_path, "zsh") && zdotdir_buf && zdotdir_cap > 0) {
        snprintf(zdotdir_buf, zdotdir_cap,
                 "%s/ghostty-resources/shell-integration/zsh", working_directory);
        char probe[4400];
        snprintf(probe, sizeof(probe), "%s/.zshenv", zdotdir_buf);
        if (access(probe, R_OK) == 0 && n < max) {
            env_vars[n++] = (ghostty_env_var_s){ "ZDOTDIR", zdotdir_buf };
        }
    } else if (shell_integration_enabled && shell_basename_is(shell_path, "bash") && paths) {
        snprintf(paths->bash_env, sizeof(paths->bash_env),
                 "%s/ghostty-resources/shell-integration/bash/ghostty.bash", working_directory);
        if (access(paths->bash_env, R_OK) == 0) {
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "ENV", paths->bash_env };
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_BASH_INJECT", "1" };
            snprintf(paths->bash_hist, sizeof(paths->bash_hist), "%s/.bash_history", shell_home);
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "HISTFILE", paths->bash_hist };
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_BASH_UNEXPORT_HISTFILE", "1" };
        }
    } else if (shell_integration_enabled && shell_basename_is(shell_path, "fish") && paths) {
        snprintf(paths->fish_dir, sizeof(paths->fish_dir),
                 "%s/ghostty-resources/shell-integration", working_directory);
        char probe[4400];
        snprintf(probe, sizeof(probe), "%s/fish/vendor_conf.d/ghostty-shell-integration.fish", paths->fish_dir);
        if (access(probe, R_OK) == 0) {
            const char *existing = getenv("XDG_DATA_DIRS");
            if (existing && existing[0]) {
                snprintf(paths->fish_xdg, sizeof(paths->fish_xdg), "%s:%s", paths->fish_dir, existing);
            } else {
                snprintf(paths->fish_xdg, sizeof(paths->fish_xdg), "%s:/usr/local/share:/usr/share", paths->fish_dir);
            }
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "XDG_DATA_DIRS", paths->fish_xdg };
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_SHELL_INTEGRATION_XDG_DIR", paths->fish_dir };
        }
    } else if (shell_integration_enabled &&
               (shell_basename_equals(shell_path, "elvish") ||
                shell_basename_equals(shell_path, "nu")) && paths) {
        snprintf(paths->fish_dir, sizeof(paths->fish_dir),
                 "%s/ghostty-resources/shell-integration", working_directory);
        char probe[4400];
        if (shell_basename_equals(shell_path, "elvish")) {
            snprintf(probe, sizeof(probe), "%s/elvish/lib/ghostty-integration.elv", paths->fish_dir);
        } else {
            snprintf(probe, sizeof(probe), "%s/nushell/vendor/autoload/ghostty.nu", paths->fish_dir);
        }
        if (access(probe, R_OK) == 0) {
            const char *existing = getenv("XDG_DATA_DIRS");
            if (existing && existing[0]) {
                snprintf(paths->fish_xdg, sizeof(paths->fish_xdg), "%s:%s", paths->fish_dir, existing);
            } else {
                snprintf(paths->fish_xdg, sizeof(paths->fish_xdg), "%s:/usr/local/share:/usr/share", paths->fish_dir);
            }
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "XDG_DATA_DIRS", paths->fish_xdg };
            if (n < max) env_vars[n++] = (ghostty_env_var_s){ "GHOSTTY_SHELL_INTEGRATION_XDG_DIR", paths->fish_dir };
        }
    }
    if (shell_lib_path[0] && n < max) {
        env_vars[n++] = (ghostty_env_var_s){ "LD_LIBRARY_PATH", shell_lib_path };
    }
    return n;
}

static bool dir_accessible(const char *path) {
    return path && path[0] == '/' && access(path, X_OK) == 0;
}

static Pane *create_pane_for_surface_ex(Pane *source, ghostty_surface_context_e context,
                                       const char *cwd_override) {
    if (!app) return NULL;
    Pane *pane = calloc(1, sizeof(Pane));
    if (!pane) return NULL;
    pane->id = next_pane_id++;
    pane->mouse_shape = 0;
    pane->search_total = -1;
    pane->search_selected = -1;

    const char *title_source = shell_path;
    const char *slash = strrchr(shell_path, '/');
    if (slash && slash[1]) title_source = slash + 1;
    set_string(pane->title, sizeof(pane->title), title_source);
    char wd[4096];
    if (cwd_override && dir_accessible(cwd_override)) {
        set_string(wd, sizeof(wd), cwd_override);
    } else if (source && dir_accessible(source->pwd)) {
        set_string(wd, sizeof(wd), source->pwd);
    } else if (context == GHOSTTY_SURFACE_CONTEXT_WINDOW && window_inherit_cwd &&
               inherited_window_cwd[0] && dir_accessible(inherited_window_cwd)) {
        set_string(wd, sizeof(wd), inherited_window_cwd);
    } else if (context == GHOSTTY_SURFACE_CONTEXT_WINDOW &&
               configured_working_directory[0] && dir_accessible(configured_working_directory)) {
        set_string(wd, sizeof(wd), configured_working_directory);
    } else if (context == GHOSTTY_SURFACE_CONTEXT_WINDOW &&
               access("/storage/Users/currentUser", X_OK) == 0) {
        set_string(wd, sizeof(wd), "/storage/Users/currentUser");
    } else if (dir_accessible(working_directory)) {
        set_string(wd, sizeof(wd), working_directory);
    } else {
        set_string(wd, sizeof(wd), "/data/storage/el2/base/haps/entry/files");
    }
    set_string(pane->pwd, sizeof(pane->pwd), wd);

    ghostty_surface_config_s cfg;
    if (source && source->surface) {
        cfg = ghostty_surface_inherited_config(source->surface, context);
        if (cfg.font_size <= 0.0f) cfg.font_size = base_font_px;
    } else {
        cfg = ghostty_surface_config_new();
        cfg.font_size = base_font_px;
    }
    ghostty_env_var_s env_vars[20];
    char zdotdir_buf[4300];
    zdotdir_buf[0] = '\0';
    ShellEnvPaths env_paths;
    memset(&env_paths, 0, sizeof(env_paths));
    int env_count = build_env_vars(env_vars, 20, zdotdir_buf, sizeof(zdotdir_buf), &env_paths);

    cfg.platform_tag = GHOSTTY_PLATFORM_OHOS;
    cfg.platform = (ghostty_platform_u){ .macos = { NULL } };
    cfg.userdata = pane;
    cfg.scale_factor = (double)surface_content_scale();
    cfg.working_directory = wd;
    const char *selected_command = shell_command;
    if (!initial_command_used && configured_initial_command[0]) {
        selected_command = configured_initial_command;
        initial_command_used = true;
    } else if (configured_command[0]) {
        selected_command = configured_command;
    }
    cfg.command = selected_command;
    /* zdotdir_buf must outlive the surface_new call below. */
    cfg.env_vars = env_vars;
    cfg.env_var_count = (size_t)env_count;
    cfg.initial_input = NULL;
    cfg.wait_after_command = false;
    cfg.context = context;

    pane->surface = ghostty_surface_new(app, &cfg);
    if (!pane->surface) {
        const char *reason = ghostty_surface_last_error();
        snprintf(last_error, sizeof(last_error), "Surface error=%s", reason ? reason : "unknown");
        ohos_log(last_error);
        free(pane);
        return NULL;
    }
    pane->focus_state = true;
    ghostty_surface_set_color_scheme(
        pane->surface,
        rgb_luma(theme_bg[0], theme_bg[1], theme_bg[2]) < 40000u
            ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT);
    ghostty_surface_refresh(pane->surface);
    return pane;
}

static Tab *active_tab_ptr(void) {
    if (active_tab < 0 || active_tab >= tab_count) return NULL;
    return &tabs[active_tab];
}

static const char *effective_window_title(void) {
    if (window_title[0]) return window_title;
    Tab *tab = active_tab_ptr();
    if (tab) {
        if (tab->tab_title[0]) return tab->tab_title;
        if (tab->active && tab->active->title[0]) return tab->active->title;
    }
    return "Ghostty";
}

static Pane *create_pane_for_surface(Pane *source, ghostty_surface_context_e context) {
    return create_pane_for_surface_ex(source, context, NULL);
}

static void free_quick_pane(void) {
    Pane *p = quick_pane;
    quick_pane = NULL;
    quick_visible = false;
    quick_anim_active = false;
    quick_anim_progress = 0.0;
    quick_anim_target = false;
    if (!p) return;
    Node *n = p->node;
    p->node = NULL;
    free_pane(p);
    free(n);
}

static uint64_t quick_size_to_px(const QuickTerminalSizeC *size, uint64_t parent) {
    if (size->tag == 1) {
        double pct = (double)size->value.percentage;
        if (pct < 1.0) pct = 1.0;
        if (pct > 100.0) pct = 100.0;
        return (uint64_t)((double)parent * pct / 100.0);
    }
    if (size->tag == 2) return (uint64_t)size->value.pixels;
    return 0;
}

static void quick_terminal_rect(uint64_t w, uint64_t h,
                                uint64_t *qx, uint64_t *qy, uint64_t *qw, uint64_t *qh) {
    uint64_t x = 0, y = 0, width = w, height = h;
    if (strcmp(quick_position, "left") == 0 || strcmp(quick_position, "right") == 0) {
        width = quick_primary.tag ? quick_size_to_px(&quick_primary, w) : 400;
        height = quick_secondary.tag ? quick_size_to_px(&quick_secondary, h) : h;
        if (width < 120) width = 120;
        if (width > w) width = w;
        if (height < 120) height = 120;
        if (height > h) height = h;
        x = strcmp(quick_position, "right") == 0 ? (w > width ? w - width : 0) : 0;
        y = quick_secondary.tag && h > height ? (h - height) / 2 : 0;
    } else if (strcmp(quick_position, "center") == 0) {
        bool landscape = w >= h;
        width = landscape
            ? (quick_primary.tag ? quick_size_to_px(&quick_primary, w) : 800)
            : (quick_secondary.tag ? quick_size_to_px(&quick_secondary, w) : 400);
        height = landscape
            ? (quick_secondary.tag ? quick_size_to_px(&quick_secondary, h) : 400)
            : (quick_primary.tag ? quick_size_to_px(&quick_primary, h) : 800);
        if (width < 120) width = 120;
        if (width > w) width = w;
        if (height < 120) height = 120;
        if (height > h) height = h;
        x = w > width ? (w - width) / 2 : 0;
        y = h > height ? (h - height) / 2 : 0;
    } else {
        width = quick_secondary.tag ? quick_size_to_px(&quick_secondary, w) : w;
        height = quick_primary.tag ? quick_size_to_px(&quick_primary, h) : 400;
        if (width < 120) width = 120;
        if (width > w) width = w;
        if (height < 120) height = 120;
        if (height > h) height = h;
        x = w > width ? (w - width) / 2 : 0;
        y = strcmp(quick_position, "bottom") == 0 ? (h > height ? h - height : 0) : 0;
    }
    *qx = x; *qy = y; *qw = width; *qh = height;
}

static void prepare_quick_pane(uint64_t w, uint64_t h) {
    if (!quick_pane || !quick_pane->surface || w == 0 || h == 0) return;
    if (!quick_pane->node) quick_pane->node = node_new_leaf(quick_pane);
    Node *n = quick_pane->node;
    if (!n) return;
    quick_terminal_rect(w, h, &n->rx, &n->ry, &n->rw, &n->rh);
    if (!quick_visible || n->rw == 0 || n->rh == 0) return;
    if (quick_pane->last_w != (uint32_t)n->rw || quick_pane->last_h != (uint32_t)n->rh ||
        quick_pane->last_w == 0 || quick_pane->last_h == 0) {
        quick_pane->last_w = (uint32_t)n->rw;
        quick_pane->last_h = (uint32_t)n->rh;
        ghostty_surface_set_size(quick_pane->surface, (uint32_t)n->rw, (uint32_t)n->rh);
        ghostty_surface_set_content_scale(quick_pane->surface, (double)surface_content_scale(), (double)surface_content_scale());
        ghostty_surface_refresh(quick_pane->surface);
    }
}

static long long quick_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000ll + ts.tv_nsec / 1000000ll;
}

static void quick_anim_begin(bool target) {
    quick_anim_from = quick_anim_progress;
    quick_anim_target = target;
    quick_anim_start_ms = quick_now_ms();
    quick_anim_active = quick_animation_duration > 0.001;
    if (!quick_anim_active) {
        quick_anim_progress = target ? 1.0 : 0.0;
    }
}

static void update_quick_animation(void) {
    if (!quick_anim_active) return;
    long long now = quick_now_ms();
    double elapsed = (double)(now - quick_anim_start_ms) / 1000.0;
    double t = quick_animation_duration > 0.001 ? elapsed / quick_animation_duration : 1.0;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    if (quick_anim_target) {
        quick_anim_progress = quick_anim_from + (1.0 - quick_anim_from) * t;
    } else {
        quick_anim_progress = quick_anim_from * (1.0 - t);
    }
    if (t >= 1.0) {
        quick_anim_active = false;
        quick_anim_progress = quick_anim_target ? 1.0 : 0.0;
        if (!quick_anim_target && quick_visible) {
            quick_visible = false;
            drag_split = NULL;
            reset_pane_drag();
            divider_hover = 0;
            apply_focus_states();
        }
    }
}

static void set_quick_terminal_visible(bool visible) {
    if (!running || !app) return;
    if (visible) {
        if (quick_visible && (quick_anim_target || !quick_anim_active)) return;
        if (!quick_pane) {
            quick_pane = create_pane_for_surface_ex(NULL, GHOSTTY_SURFACE_CONTEXT_WINDOW, NULL);
            if (!quick_pane) return;
            Node *n = node_new_leaf(quick_pane);
            if (!n) {
                free_pane(quick_pane);
                quick_pane = NULL;
                return;
            }
            quick_anim_progress = 0.0;
        }
        if (!quick_visible) {
            quick_anim_progress = 0.0;
        }
        quick_visible = true;
        uint64_t w = last_surface_width, h = last_surface_height;
        uint64_t rw = 0, rh = 0;
        if (renderer_surface_size(&rw, &rh) && rw > 0 && rh > 0) {
            w = rw; h = rh;
            last_surface_width = w;
            last_surface_height = h;
        }
        prepare_quick_pane(w, h);
        if (quick_pane && quick_pane->surface) ghostty_surface_refresh(quick_pane->surface);
        for (int t = 0; t < tab_count; t++) {
            Pane *tleaves[MAX_LEAVES];
            int tn = collect_leaves(tabs[t].root, tleaves, MAX_LEAVES);
            for (int i = 0; i < tn; i++) {
                if (tleaves[i] && tleaves[i]->surface) ghostty_surface_refresh(tleaves[i]->surface);
            }
        }
        apply_focus_states();
        quick_anim_begin(true);
    } else {
        if (!quick_visible || !quick_anim_active && quick_anim_progress <= 0.0) return;
        if (quick_anim_active && !quick_anim_target) return;
        drag_split = NULL;
        reset_pane_drag();
        divider_hover = 0;
        apply_focus_states();
        quick_anim_begin(false);
        if (!quick_anim_active) {
            quick_visible = false;
        }
    }
    event_start("quick-terminal");
    event_bool("visible", visible);
    event_end();
}

static bool toggle_quick_terminal_state(void) {
    if (!running || !app) return false;
    bool want_visible = !quick_visible || (quick_anim_active && !quick_anim_target);
    set_quick_terminal_visible(want_visible);
    return want_visible;
}

static bool create_new_tab(Pane *source, const char *title) {
    if (tab_count >= MAX_TABS || !app) return false;
    const char *cwd_override = (!source || !tab_inherit_cwd) ? default_shell_cwd() : NULL;
    Pane *pane = create_pane_for_surface_ex(source, GHOSTTY_SURFACE_CONTEXT_TAB, cwd_override);
    if (!pane) return false;
    Node *leaf = node_new_leaf(pane);
    if (!leaf) {
        free_pane(pane);
        return false;
    }
    int insert = tab_count;
    if (!window_new_tab_at_end && active_tab >= 0 &&
        active_tab + 1 < tab_count) {
        insert = active_tab + 1;
    }
    if (insert < tab_count) {
        memmove(&tabs[insert + 1], &tabs[insert],
                sizeof(Tab) * (size_t)(tab_count - insert));
    }
    Tab *tab = &tabs[insert];
    memset(tab, 0, sizeof(*tab));
    tab->root = leaf;
    tab->active = pane;
    tab->zoomed = false;
    tab->progress = -1;
    if (title) set_string(tab->tab_title, sizeof(tab->tab_title), title);
    active_tab = insert;
    tab_count++;
    apply_focus_states();
    return true;
}

static Node *split_child_of(Node *parent, Node *target) {
    if (!parent || parent->kind != NODE_SPLIT) return NULL;
    if (target->parent == parent) return target;
    return NULL;
}

static bool split_pane(Pane *target, ghostty_action_split_direction_e dir) {
    if (!target) target = focused_pane();
    if (!target || !target->surface) return false;
    int tab_idx = find_tab_index_for_pane(target);
    if (tab_idx < 0) return false;
    Tab *tab = &tabs[tab_idx];

    if (dir == GHOSTTY_SPLIT_DIRECTION_RIGHT || dir == GHOSTTY_SPLIT_DIRECTION_LEFT) {
        /* horizontal side-by-side */
    }

    Pane *newp = create_pane_for_surface_ex(target, GHOSTTY_SURFACE_CONTEXT_SPLIT,
                                            split_inherit_cwd ? NULL : default_shell_cwd());
    if (!newp) return false;
    Node *leaf = node_new_leaf(newp);
    Node *old = target->node;
    if (!leaf || !old) {
        if (leaf) free(leaf);
        free_pane(newp);
        return false;
    }
    Node *split = calloc(1, sizeof(Node));
    if (!split) {
        free(leaf);
        free_pane(newp);
        return false;
    }
    split->kind = NODE_SPLIT;
    split->ratio = 0.5;
    bool horizontal = (dir == GHOSTTY_SPLIT_DIRECTION_RIGHT ||
                       dir == GHOSTTY_SPLIT_DIRECTION_LEFT);
    if (dir == GHOSTTY_SPLIT_DIRECTION_UP ||
        dir == GHOSTTY_SPLIT_DIRECTION_DOWN) {
        horizontal = false;
    } else if (dir == GHOSTTY_SPLIT_DIRECTION_RIGHT ||
               dir == GHOSTTY_SPLIT_DIRECTION_LEFT) {
        horizontal = true;
    }
    split->horizontal = horizontal;

    Node *parent = old->parent;
    if (dir == GHOSTTY_SPLIT_DIRECTION_RIGHT || dir == GHOSTTY_SPLIT_DIRECTION_DOWN) {
        split->a = old;
        split->b = leaf;
    } else {
        split->a = leaf;
        split->b = old;
    }
    split->parent = parent;
    old->parent = split;
    leaf->parent = split;
    if (!parent) {
        tab->root = split;
    } else if (parent->a == old) {
        parent->a = split;
    } else if (parent->b == old) {
        parent->b = split;
    } else {
        /* Should not happen. */
        tab->root = split;
    }
    (void)split_child_of;
    tab->active = newp;
    tab->zoomed = false;
    tab->progress = -1;
    apply_focus_states();
    return true;
}

static void close_pane(Pane *pane) {
    if (!pane || pane->closing) return;
    if (pane == direct_egl_pane || pane == direct_egl_disabling_pane) {
        if (pane->surface) ghostty_surface_ohos_set_native_window(pane->surface, NULL);
        if (pane == direct_egl_pane) direct_egl_pane = NULL;
        if (pane == direct_egl_disabling_pane) direct_egl_disabling_pane = NULL;
        direct_egl_wait_frames = 0;
    }
    if (drag_pane == pane || drag_drop_target == pane || drag_handle_hover == pane) {
        reset_pane_drag();
        drag_handle_hover = NULL;
    }
    if (pane == quick_pane) {
        free_quick_pane();
        apply_focus_states();
        return;
    }
    int tab_idx = find_tab_index_for_pane(pane);
    if (tab_idx < 0) return;
    Tab *tab = &tabs[tab_idx];
    Node *leaf = pane->node;
    if (!leaf || leaf->kind != NODE_LEAF) return;

    Pane *replacement_active = NULL;
    if (leaf == tab->root) {
        /* Last pane in the tab: close the whole tab. */
        pane->closing = true;
        tab->root = NULL;
        tab->active = NULL;
        free_pane(pane);
        free(leaf);
        /* Shift tabs left. */
        for (int i = tab_idx; i < tab_count - 1; i++) tabs[i] = tabs[i + 1];
        memset(&tabs[tab_count - 1], 0, sizeof(Tab));
        tab_count--;
        if (tab_count == 0) {
            active_tab = -1;
        } else if (active_tab == tab_idx) {
            active_tab = tab_idx < tab_count ? tab_idx : tab_count - 1;
            replacement_active = focused_pane();
        } else if (active_tab > tab_idx) {
            active_tab--;
            replacement_active = focused_pane();
        }
        if (replacement_active) {
            replacement_active = NULL;
            apply_focus_states();
        }
        return;
    }

    Node *parent = leaf->parent;
    if (!parent || parent->kind != NODE_SPLIT) return;
    Node *sibling = (parent->a == leaf) ? parent->b : parent->a;
    Node *grand = parent->parent;
    if (sibling) sibling->parent = grand;
    if (!grand) {
        tab->root = sibling;
    } else if (grand->a == parent) {
        grand->a = sibling;
    } else if (grand->b == parent) {
        grand->b = sibling;
    }

    bool was_active = (tab->active == pane);
    Pane *fallback = sibling ? last_leaf_pane(sibling) : NULL;
    pane->closing = true;
    free_pane(pane);
    free(leaf);
    free(parent);
    if (was_active) {
        if (!fallback) fallback = first_leaf_pane(tab->root);
        tab->active = fallback;
        apply_focus_states();
    }
}

#define MAX_UNDO_ENTRIES 16

typedef struct UndoNode {
    bool leaf;
    bool horizontal;
    bool active;
    double ratio;
    char cwd[1024];
    char title[512];
    struct UndoNode *a;
    struct UndoNode *b;
} UndoNode;

typedef struct {
    UndoNode *root;
    char tab_title[512];
    char color[16];
    bool zoomed;
    int tab_index;
    long long expires_ms;
} TabSnapshot;

static TabSnapshot undo_stack[MAX_UNDO_ENTRIES];
static int undo_stack_count = 0;
static TabSnapshot redo_stack[MAX_UNDO_ENTRIES];
static int redo_stack_count = 0;

static long long undo_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000ll + ts.tv_nsec / 1000000ll;
}

static void free_undo_node(UndoNode *n) {
    if (!n) return;
    if (!n->leaf) {
        free_undo_node(n->a);
        free_undo_node(n->b);
    }
    free(n);
}

static void free_tab_snapshot(TabSnapshot *snap) {
    if (!snap) return;
    free_undo_node(snap->root);
    memset(snap, 0, sizeof(*snap));
}

static UndoNode *snapshot_tree_node(Node *n, int active_index, int *counter) {
    if (!n) return NULL;
    UndoNode *out = calloc(1, sizeof(UndoNode));
    if (!out) return NULL;
    if (n->kind == NODE_SPLIT) {
        out->leaf = false;
        out->horizontal = n->horizontal;
        out->ratio = n->ratio;
        out->a = snapshot_tree_node(n->a, active_index, counter);
        out->b = snapshot_tree_node(n->b, active_index, counter);
        if (!out->a || !out->b) {
            free_undo_node(out);
            return NULL;
        }
        return out;
    }
    out->leaf = true;
    if (n->pane) {
        set_string(out->cwd, sizeof(out->cwd), n->pane->pwd);
        set_string(out->title, sizeof(out->title), n->pane->title);
        out->active = ((*counter) == active_index);
    }
    (*counter)++;
    return out;
}

static bool create_tab_snapshot(Tab *tab, int tab_idx, TabSnapshot *out) {
    if (!tab || !tab->root || !out) return false;
    memset(out, 0, sizeof(*out));
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    int active_index = 0;
    for (int i = 0; i < count; i++) {
        if (leaves[i] == tab->active) { active_index = i; break; }
    }
    int counter = 0;
    out->root = snapshot_tree_node(tab->root, active_index, &counter);
    if (!out->root) return false;
    set_string(out->tab_title, sizeof(out->tab_title), tab->tab_title);
    set_string(out->color, sizeof(out->color), tab->color);
    out->zoomed = tab->zoomed;
    out->tab_index = tab_idx;
    return true;
}

static void clear_redo_stack(void) {
    for (int i = 0; i < redo_stack_count; i++) free_tab_snapshot(&redo_stack[i]);
    redo_stack_count = 0;
}

static void clear_undo_stacks(void) {
    for (int i = 0; i < undo_stack_count; i++) free_tab_snapshot(&undo_stack[i]);
    undo_stack_count = 0;
    clear_redo_stack();
}

static void purge_expired_snapshots(void) {
    long long now = undo_now_ms();
    int keep = 0;
    for (int i = 0; i < undo_stack_count; i++) {
        if (undo_stack[i].expires_ms > now) {
            if (keep != i) undo_stack[keep] = undo_stack[i];
            keep++;
        } else {
            free_tab_snapshot(&undo_stack[i]);
        }
    }
    undo_stack_count = keep;
    keep = 0;
    for (int i = 0; i < redo_stack_count; i++) {
        if (redo_stack[i].expires_ms > now) {
            if (keep != i) redo_stack[keep] = redo_stack[i];
            keep++;
        } else {
            free_tab_snapshot(&redo_stack[i]);
        }
    }
    redo_stack_count = keep;
}

static void push_undo_snapshot(TabSnapshot *snap) {
    clear_redo_stack();
    if (!snap || !snap->root) return;
    if (undo_timeout_ms <= 0) {
        free_tab_snapshot(snap);
        return;
    }
    purge_expired_snapshots();
    if (undo_stack_count >= MAX_UNDO_ENTRIES) {
        free_tab_snapshot(&undo_stack[0]);
        if (undo_stack_count > 1) {
            memmove(&undo_stack[0], &undo_stack[1],
                    sizeof(TabSnapshot) * (size_t)(undo_stack_count - 1));
        }
        undo_stack_count--;
    }
    snap->expires_ms = undo_now_ms() + undo_timeout_ms;
    undo_stack[undo_stack_count++] = *snap;
    memset(snap, 0, sizeof(*snap));
}

static Node *restore_snapshot_node(UndoNode *un, Node *parent, Pane **active_out) {
    if (!un) return NULL;
    if (un->leaf) {
        const char *cwd = (un->cwd[0] && dir_accessible(un->cwd)) ? un->cwd : default_shell_cwd();
        Pane *pane = create_pane_for_surface_ex(NULL, GHOSTTY_SURFACE_CONTEXT_TAB, cwd);
        if (!pane) return NULL;
        if (un->title[0]) set_string(pane->title, sizeof(pane->title), un->title);
        Node *leaf = node_new_leaf(pane);
        if (!leaf) {
            free_pane(pane);
            return NULL;
        }
        leaf->parent = parent;
        if (un->active && active_out) *active_out = pane;
        return leaf;
    }
    Node *split = calloc(1, sizeof(Node));
    if (!split) return NULL;
    split->kind = NODE_SPLIT;
    split->horizontal = un->horizontal;
    split->ratio = un->ratio;
    split->parent = parent;
    split->a = restore_snapshot_node(un->a, split, active_out);
    if (!split->a) {
        free(split);
        return NULL;
    }
    split->b = restore_snapshot_node(un->b, split, active_out);
    if (!split->b) {
        node_free_tree(split->a);
        free(split);
        return NULL;
    }
    return split;
}

static bool insert_tab_from_snapshot(TabSnapshot *snap) {
    if (!snap || !snap->root || tab_count >= MAX_TABS) return false;
    Pane *active_pane = NULL;
    Node *root = restore_snapshot_node(snap->root, NULL, &active_pane);
    if (!root) return false;
    int insert = snap->tab_index;
    if (insert < 0) insert = 0;
    if (insert > tab_count) insert = tab_count;
    if (insert < tab_count) {
        memmove(&tabs[insert + 1], &tabs[insert],
                sizeof(Tab) * (size_t)(tab_count - insert));
    }
    Tab *tab = &tabs[insert];
    memset(tab, 0, sizeof(*tab));
    tab->root = root;
    if (!active_pane) active_pane = first_leaf_pane(root);
    tab->active = active_pane;
    tab->zoomed = snap->zoomed;
    tab->progress = -1;
    set_string(tab->tab_title, sizeof(tab->tab_title), snap->tab_title);
    set_string(tab->color, sizeof(tab->color), snap->color);
    active_tab = insert;
    tab_count++;
    apply_focus_states();
    return true;
}

static void undo_last_tab(void) {
    purge_expired_snapshots();
    if (undo_stack_count <= 0) return;
    TabSnapshot snap = undo_stack[--undo_stack_count];
    memset(&undo_stack[undo_stack_count], 0, sizeof(TabSnapshot));
    if (!insert_tab_from_snapshot(&snap)) {
        free_tab_snapshot(&snap);
        return;
    }
    TabSnapshot redo_snap;
    if (create_tab_snapshot(&tabs[active_tab], active_tab, &redo_snap)) {
        if (undo_timeout_ms > 0) {
            if (redo_stack_count >= MAX_UNDO_ENTRIES) {
                free_tab_snapshot(&redo_stack[0]);
                if (redo_stack_count > 1) {
                    memmove(&redo_stack[0], &redo_stack[1],
                            sizeof(TabSnapshot) * (size_t)(redo_stack_count - 1));
                }
                redo_stack_count--;
            }
            redo_snap.expires_ms = undo_now_ms() + undo_timeout_ms;
            redo_stack[redo_stack_count++] = redo_snap;
        } else {
            free_tab_snapshot(&redo_snap);
        }
    }
    free_tab_snapshot(&snap);
}

static void close_tab_index_internal(int idx, bool record_undo);

static void redo_last_tab(void) {
    purge_expired_snapshots();
    if (redo_stack_count <= 0) return;
    TabSnapshot snap = redo_stack[--redo_stack_count];
    memset(&redo_stack[redo_stack_count], 0, sizeof(TabSnapshot));
    int idx = snap.tab_index;
    if (idx < 0 || idx >= tab_count) {
        free_tab_snapshot(&snap);
        return;
    }
    TabSnapshot undo_snap;
    bool have_undo = create_tab_snapshot(&tabs[idx], idx, &undo_snap);
    close_tab_index_internal(idx, false);
    if (have_undo) {
        if (undo_timeout_ms > 0) {
            undo_snap.expires_ms = undo_now_ms() + undo_timeout_ms;
            if (undo_stack_count >= MAX_UNDO_ENTRIES) {
                free_tab_snapshot(&undo_stack[0]);
                if (undo_stack_count > 1) {
                    memmove(&undo_stack[0], &undo_stack[1],
                            sizeof(TabSnapshot) * (size_t)(undo_stack_count - 1));
                }
                undo_stack_count--;
            }
            undo_stack[undo_stack_count++] = undo_snap;
        } else {
            free_tab_snapshot(&undo_snap);
        }
    }
    free_tab_snapshot(&snap);
}

static void close_tab_index(int idx) {
    if (idx < 0 || idx >= tab_count) return;
    TabSnapshot snap;
    if (create_tab_snapshot(&tabs[idx], idx, &snap)) {
        push_undo_snapshot(&snap);
    } else {
        clear_redo_stack();
    }
    close_tab_index_internal(idx, false);
}

static void close_tab_index_internal(int idx, bool record_undo) {
    (void)record_undo;
    if (idx < 0 || idx >= tab_count) return;
    Tab *tab = &tabs[idx];
    node_free_tree(tab->root);
    tab->root = NULL;
    for (int i = idx; i < tab_count - 1; i++) tabs[i] = tabs[i + 1];
    memset(&tabs[tab_count - 1], 0, sizeof(Tab));
    tab_count--;
    if (tab_count == 0) {
        active_tab = -1;
    } else if (active_tab == idx) {
        active_tab = idx < tab_count ? idx : tab_count - 1;
        apply_focus_states();
    } else if (active_tab > idx) {
        active_tab--;
        apply_focus_states();
    }
}

static void close_all_tabs(void) {
    for (int i = tab_count - 1; i >= 0; i--) {
        node_free_tree(tabs[i].root);
        memset(&tabs[i], 0, sizeof(Tab));
    }
    tab_count = 0;
    active_tab = -1;
}

static bool pane_needs_close_confirm(Pane *pane) {
    return pane && pane->surface && !pane->closing &&
           ghostty_surface_needs_confirm_quit(pane->surface);
}

static bool tab_needs_close_confirm(Tab *tab) {
    if (!tab) return false;
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    for (int i = 0; i < count; i++) {
        if (pane_needs_close_confirm(leaves[i])) return true;
    }
    return false;
}

static bool any_tab_needs_close_confirm(void) {
    for (int i = 0; i < tab_count; i++) {
        if (tab_needs_close_confirm(&tabs[i])) return true;
    }
    return false;
}

static void emit_quit(void);

static void reset_pending_close(void) {
    memset(&pending_close, 0, sizeof(pending_close));
}

static void emit_close_confirm(const char *kind, const char *title) {
    event_start("confirm-close");
    event_str("kind", kind ? kind : "pane");
    event_str("title", title ? title : "");
    event_end();
}

static void execute_close_tab(int idx, int mode) {
    if (idx < 0 || idx >= tab_count) idx = active_tab;
    if (idx < 0 || idx >= tab_count) return;
    if (mode == GHOSTTY_ACTION_CLOSE_TAB_MODE_OTHER) {
        for (int i = tab_count - 1; i >= 0; i--) {
            if (i != idx) close_tab_index(i);
        }
    } else if (mode == GHOSTTY_ACTION_CLOSE_TAB_MODE_RIGHT) {
        while (tab_count > idx + 1) close_tab_index(tab_count - 1);
    } else {
        close_tab_index(idx);
    }
}

static void request_close_pane(Pane *pane) {
    if (!pane || pane->closing) return;
    if (pane_needs_close_confirm(pane)) {
        reset_pending_close();
        pending_close.kind = PENDING_CLOSE_PANE;
        pending_close.pane_id = pane->id;
        emit_close_confirm("pane", pane->title);
        return;
    }
    close_pane(pane);
}

static void request_close_tab_index(int idx, int mode) {
    if (idx < 0 || idx >= tab_count) idx = active_tab;
    if (idx < 0 || idx >= tab_count) return;
    bool need_confirm = false;
    if (mode == GHOSTTY_ACTION_CLOSE_TAB_MODE_OTHER) {
        for (int i = 0; i < tab_count; i++) {
            if (i != idx && tab_needs_close_confirm(&tabs[i])) { need_confirm = true; break; }
        }
    } else if (mode == GHOSTTY_ACTION_CLOSE_TAB_MODE_RIGHT) {
        for (int i = idx + 1; i < tab_count; i++) {
            if (tab_needs_close_confirm(&tabs[i])) { need_confirm = true; break; }
        }
    } else {
        need_confirm = tab_needs_close_confirm(&tabs[idx]);
    }
    if (need_confirm) {
        reset_pending_close();
        pending_close.kind = PENDING_CLOSE_TAB;
        pending_close.tab_index = idx;
        pending_close.close_mode = mode;
        const char *title = tabs[idx].tab_title[0] ? tabs[idx].tab_title :
                            (tabs[idx].active && tabs[idx].active->title[0] ? tabs[idx].active->title : "");
        emit_close_confirm("tab", title);
        return;
    }
    execute_close_tab(idx, mode);
}

static void request_close_tab(Pane *pane, int mode) {
    int idx = pane ? find_tab_index_for_pane(pane) : active_tab;
    request_close_tab_index(idx, mode);
}

static void request_close_window(int kind) {
    if (any_tab_needs_close_confirm()) {
        reset_pending_close();
        pending_close.kind = kind;
        emit_close_confirm(kind == PENDING_CLOSE_QUIT ? "quit" : "window",
                           kind == PENDING_CLOSE_QUIT ? "Quit Ghostty" : "Close Window");
        return;
    }
    close_all_tabs();
    emit_quit();
}

void terminal_platform_surface_size(uint64_t width, uint64_t height) {
    if (width == 0 || height == 0) return;
    last_surface_width = width;
    last_surface_height = height;
}

void terminal_platform_surface_destroyed(void) {
    if (direct_egl_pane && direct_egl_pane->surface) {
        ghostty_surface_ohos_set_native_window(direct_egl_pane->surface, NULL);
    }
    direct_egl_pane = NULL;
    direct_egl_disabling_pane = NULL;
    direct_egl_wait_frames = 0;
}

void terminal_platform_surface_created(void) {
    direct_egl_pane = NULL;
    direct_egl_disabling_pane = NULL;
    direct_egl_wait_frames = 0;
    if (!running || !app) return;
    for (int t = 0; t < tab_count; t++) {
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tabs[t].root, leaves, MAX_LEAVES);
        for (int i = 0; i < count; i++) {
            Pane *p = leaves[i];
            if (p && p->surface && !p->closing) ghostty_surface_refresh(p->surface);
        }
    }
    if (quick_pane && quick_pane->surface && !quick_pane->closing) {
        ghostty_surface_refresh(quick_pane->surface);
    }
}

static void free_surface(void) {
    clear_undo_stacks();
    if (direct_egl_pane && direct_egl_pane->surface) {
        ghostty_surface_ohos_set_native_window(direct_egl_pane->surface, NULL);
    }
    direct_egl_pane = NULL;
    direct_egl_disabling_pane = NULL;
    direct_egl_wait_frames = 0;
    close_all_tabs();
    free_quick_pane();
    if (app) {
        ghostty_app_free(app);
        app = NULL;
    }
    if (current_config) {
        ghostty_config_free(current_config);
        current_config = NULL;
    }
    for (int i = 0; i < pending_action_count; i++) free_pending_action(&pending_actions[i]);
    pending_action_count = 0;
    for (int i = 0; i < MAX_PENDING_CLIPBOARD; i++) {
        PendingClipboard *p = &pending_clipboard[i];
        if (p->used) {
            free_pending_clipboard(p);
        }
    }
    free(canvas_pixels);
    canvas_pixels = NULL;
    canvas_width = 0;
    canvas_height = 0;
    drag_split = NULL;
    drag_handle_hover = NULL;
    reset_pane_drag();
    divider_hover = 0;
    reset_pending_close();
    clear_palette_commands();
    running = false;
}

/* ------------------------------------------------------------------ */
/* Layout and rendering                                                */
/* ------------------------------------------------------------------ */

static uint64_t split_a_size(uint64_t total, double ratio) {
    if (total <= 1) return total;
    if (ratio < 0.05) ratio = 0.05;
    if (ratio > 0.95) ratio = 0.95;
    uint64_t s = (uint64_t)((double)total * ratio);
    if (s < 1) s = 1;
    if (s >= total) s = total - 1;
    return s;
}

static uint64_t divider_visible_px(void) {
    double density = display_density > 0.0f ? (double)display_density : 1.0;
    long px = lround(density);
    if (px < 1) px = 1;
    if (px > 4) px = 4;
    return (uint64_t)px;
}

static void split_axis_rects(uint64_t total, double ratio, uint64_t *a_size, uint64_t *gap) {
    uint64_t gap_px = divider_visible_px();
    if (total <= gap_px + 2) {
        *a_size = total > 1 ? total / 2 : total;
        *gap = 0;
        return;
    }
    uint64_t center = split_a_size(total, ratio);
    uint64_t half = gap_px / 2;
    if (center < half + 1) center = half + 1;
    uint64_t max_center = total - (gap_px - half) - 1;
    if (center > max_center) center = max_center;
    *a_size = center - half;
    *gap = gap_px;
}

static void layout_node(Node *n, uint64_t x, uint64_t y, uint64_t w, uint64_t h) {
    if (!n) return;
    n->rx = x;
    n->ry = y;
    n->rw = w;
    n->rh = h;
    if (n->kind == NODE_SPLIT) {
        if (n->horizontal) {
            uint64_t wa = 0, gap = 0;
            split_axis_rects(w, n->ratio, &wa, &gap);
            layout_node(n->a, x, y, wa, h);
            layout_node(n->b, x + wa + gap, y, w - wa - gap, h);
        } else {
            uint64_t ha = 0, gap = 0;
            split_axis_rects(h, n->ratio, &ha, &gap);
            layout_node(n->a, x, y, w, ha);
            layout_node(n->b, x, y + ha + gap, w, h - ha - gap);
        }
    }
}

static void layout_tab(Tab *tab, uint64_t w, uint64_t h, bool apply_zoom) {
    if (!tab || !tab->root) return;
    layout_node(tab->root, 0, 0, w, h);
    if (apply_zoom && tab->zoomed && tab->active && tab->active->node) {
        Node *n = tab->active->node;
        n->rx = 0;
        n->ry = 0;
        n->rw = w;
        n->rh = h;
    }
}

static void on_frame_pixels_for_pane(void *userdata, const uint8_t *pixels, uint32_t width, uint32_t height) {
    Pane *pane = (Pane *)userdata;
    if (!pane || !pixels || width == 0 || height == 0 || pane->closing) return;
    size_t size = (size_t)width * (size_t)height * 4u;
    if (size == 0 || size > (size_t)128 * 1024 * 1024) return;
    uint8_t *copy = malloc(size);
    if (!copy) return;
    memcpy(copy, pixels, size);
    free(pane->frame);
    pane->frame = copy;
    pane->frame_w = width;
    pane->frame_h = height;
}

static bool direct_frame_presented = false;

static void on_frame_pixels_direct(void *userdata, const uint8_t *pixels,
                                   uint32_t width, uint32_t height) {
    (void)userdata;
    if (!pixels || width == 0 || height == 0) return;
    if (renderer_present_frame(pixels, width, height)) direct_frame_presented = true;
}

static Pane *pane_at_pixel(uint64_t x, uint64_t y) {
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root) return NULL;
    if (tab->zoomed && tab->active && tab->active->node) {
        Node *n = tab->active->node;
        if (x >= n->rx && x < n->rx + n->rw && y >= n->ry && y < n->ry + n->rh) return tab->active;
        return NULL;
    }
    Node *stack[512];
    int sp = 0;
    if (tab->root) stack[sp++] = tab->root;
    while (sp > 0) {
        Node *n = stack[--sp];
        if (!n) continue;
        if (n->kind == NODE_LEAF) {
            if (n->pane && x >= n->rx && x < n->rx + n->rw && y >= n->ry && y < n->ry + n->rh) return n->pane;
        } else {
            if (n->a && sp < 512) stack[sp++] = n->a;
            if (n->b && sp < 512) stack[sp++] = n->b;
        }
    }
    return NULL;
}

static Node *find_divider_at(Node *n, uint64_t x, uint64_t y, bool *out_horizontal) {
    if (!n || n->kind != NODE_SPLIT) return NULL;
    Node *child = find_divider_at(n->b, x, y, out_horizontal);
    if (child) return child;
    child = find_divider_at(n->a, x, y, out_horizontal);
    if (child) return child;
    if (n->horizontal) {
        uint64_t wa = 0, gap = 0;
        split_axis_rects(n->rw, n->ratio, &wa, &gap);
        uint64_t px0 = n->rx + wa;
        uint64_t px1 = px0 + (gap > 0 ? gap : 1);
        uint64_t lo = px0 > 4 ? px0 - 4 : n->rx;
        uint64_t hi = px1 + 4;
        if (x >= lo && x < hi && y >= n->ry && y < n->ry + n->rh) {
            if (out_horizontal) *out_horizontal = true;
            return n;
        }
    } else {
        uint64_t ha = 0, gap = 0;
        split_axis_rects(n->rh, n->ratio, &ha, &gap);
        uint64_t py0 = n->ry + ha;
        uint64_t py1 = py0 + (gap > 0 ? gap : 1);
        uint64_t lo = py0 > 4 ? py0 - 4 : n->ry;
        uint64_t hi = py1 + 4;
        if (y >= lo && y < hi && x >= n->rx && x < n->rx + n->rw) {
            if (out_horizontal) *out_horizontal = false;
            return n;
        }
    }
    return NULL;
}

static void draw_divider(uint8_t *canvas, uint32_t cw, uint32_t ch, Node *n, uint8_t r, uint8_t g, uint8_t b) {
    if (!n) return;
    if (n->kind == NODE_SPLIT) {
        draw_divider(canvas, cw, ch, n->a, r, g, b);
        draw_divider(canvas, cw, ch, n->b, r, g, b);
        if (n->horizontal) {
            uint64_t wa = 0, gap = 0;
            split_axis_rects(n->rw, n->ratio, &wa, &gap);
            if (gap == 0) gap = 1;
            uint64_t px0 = n->rx + wa;
            uint64_t y0 = n->ry;
            uint64_t y1 = n->ry + n->rh;
            if (y1 > ch) y1 = ch;
            for (uint64_t y = y0; y < y1; y++) {
                if (y >= ch) break;
                size_t row = (size_t)(ch - 1 - y);
                for (uint64_t x = px0; x < px0 + gap; x++) {
                    if (x >= cw) break;
                    size_t idx = (row * cw + (size_t)x) * 4;
                    canvas[idx + 0] = r;
                    canvas[idx + 1] = g;
                    canvas[idx + 2] = b;
                    canvas[idx + 3] = 255;
                }
            }
        } else {
            uint64_t ha = 0, gap = 0;
            split_axis_rects(n->rh, n->ratio, &ha, &gap);
            if (gap == 0) gap = 1;
            uint64_t py0 = n->ry + ha;
            uint64_t x0 = n->rx;
            uint64_t x1 = n->rx + n->rw;
            if (x1 > cw) x1 = cw;
            for (uint64_t y = py0; y < py0 + gap; y++) {
                if (y >= ch) break;
                size_t row = (size_t)(ch - 1 - y);
                for (uint64_t x = x0; x < x1; x++) {
                    if (x >= cw) break;
                    size_t idx = (row * cw + (size_t)x) * 4;
                    canvas[idx + 0] = r;
                    canvas[idx + 1] = g;
                    canvas[idx + 2] = b;
                    canvas[idx + 3] = 255;
                }
            }
        }
    }
}

static void prepare_visible_surfaces(uint64_t w, uint64_t h) {
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root) return;
    layout_tab(tab, w, h, true);
    Pane *leaves[MAX_LEAVES];
    int count;
    if (tab->zoomed && tab->active && tab->active->node) {
        leaves[0] = tab->active;
        count = 1;
    } else {
        count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    }
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || !p->surface || p->closing || !p->node) continue;
        Node *n = p->node;
        if (n->rw == 0 || n->rh == 0) continue;
        if (p->last_w != (uint32_t)n->rw || p->last_h != (uint32_t)n->rh || p->last_w == 0 || p->last_h == 0) {
            p->last_w = (uint32_t)n->rw;
            p->last_h = (uint32_t)n->rh;
            /* Keep the previous frame as a preview until the resized surface
               produces a matching frame; this avoids blanking the whole
               window during split-divider drags. */
            ghostty_surface_set_size(p->surface, (uint32_t)n->rw, (uint32_t)n->rh);
            ghostty_surface_set_content_scale(p->surface, (double)surface_content_scale(), (double)surface_content_scale());
            ghostty_surface_refresh(p->surface);
        }
    }
}

static void blit_scaled_frame(uint8_t *canvas, uint32_t w, uint32_t h,
                              const uint8_t *frame, uint32_t fw, uint32_t fh,
                              uint64_t dst_x, uint64_t dst_y, uint64_t dw, uint64_t dh) {
    if (!canvas || !frame || fw == 0 || fh == 0 || dw == 0 || dh == 0) return;
    uint64_t dst_top_row = h > dst_y + dh ? h - dst_y - dh : 0;
    for (uint64_t dy = 0; dy < dh; dy++) {
        uint64_t row_y = dst_y + dy;
        if (row_y >= h) break;
        uint64_t sy = dy * fh / dh;
        if (sy >= fh) sy = fh - 1;
        const uint32_t *src_row = (const uint32_t *)(frame + (size_t)sy * fw * 4u);
        uint32_t *dst_row = (uint32_t *)(canvas + ((size_t)(dst_top_row + dy) * w + dst_x) * 4u);
        for (uint64_t dx = 0; dx < dw; dx++) {
            if (dst_x + dx >= w) break;
            uint64_t sx = dx * fw / dw;
            if (sx >= fw) sx = fw - 1;
            dst_row[dx] = src_row[sx];
        }
    }
}

static void blit_signed_frame(uint8_t *canvas, uint32_t w, uint32_t h,
                              const uint8_t *frame, uint32_t fw, uint32_t fh,
                              int64_t dst_x, int64_t dst_y, uint64_t dw, uint64_t dh) {
    if (!canvas || !frame || fw == 0 || fh == 0 || dw == 0 || dh == 0) return;
    int64_t x1 = dst_x + (int64_t)dw;
    int64_t y1 = dst_y + (int64_t)dh;
    if (x1 <= 0 || y1 <= 0 || dst_x >= (int64_t)w || dst_y >= (int64_t)h) return;
    uint64_t start_x = dst_x < 0 ? (uint64_t)(-dst_x) : 0;
    for (uint64_t dy = 0; dy < dh; dy++) {
        int64_t canvas_row = (int64_t)h - dst_y - (int64_t)dh + (int64_t)dy;
        if (canvas_row < 0 || canvas_row >= (int64_t)h) continue;
        uint64_t sy = dy * fh / dh;
        if (sy >= fh) sy = fh - 1;
        const uint32_t *src_row = (const uint32_t *)(frame + (size_t)sy * fw * 4u);
        uint32_t *dst_row = (uint32_t *)(canvas + ((size_t)canvas_row * w) * 4u);
        for (uint64_t dx = start_x; dx < dw; dx++) {
            int64_t screen_x = dst_x + (int64_t)dx;
            if (screen_x < 0) continue;
            if (screen_x >= (int64_t)w) break;
            uint64_t sx = dx * fw / dw;
            if (sx >= fw) sx = fw - 1;
            dst_row[screen_x] = src_row[sx];
        }
    }
}

static void macos_split_divider_color(uint8_t *r, uint8_t *g, uint8_t *b) {
    if (theme_divider_set) {
        *r = theme_divider[0];
        *g = theme_divider[1];
        *b = theme_divider[2];
        return;
    }
    /* High-contrast black default, matching the visible macOS divider while
       remaining clearly distinguishable from the default dark background. */
    *r = 0;
    *g = 0;
    *b = 0;
}

static void blend_canvas_rect(uint8_t *canvas, uint32_t cw, uint32_t ch,
                              uint64_t rx, uint64_t ry, uint64_t rw, uint64_t rh,
                              uint8_t fr, uint8_t fg, uint8_t fb, double alpha) {
    if (!canvas || alpha <= 0.0) return;
    if (rx >= cw || ry >= ch) return;
    if (rx + rw > cw) rw = cw - rx;
    if (ry + rh > ch) rh = ch - ry;
    for (uint64_t y = ry; y < ry + rh; y++) {
        size_t row = (size_t)(ch - 1 - y);
        for (uint64_t x = rx; x < rx + rw; x++) {
            size_t idx = (row * cw + (size_t)x) * 4u;
            canvas[idx + 0] = (uint8_t)lround((double)canvas[idx + 0] * (1.0 - alpha) + (double)fr * alpha);
            canvas[idx + 1] = (uint8_t)lround((double)canvas[idx + 1] * (1.0 - alpha) + (double)fg * alpha);
            canvas[idx + 2] = (uint8_t)lround((double)canvas[idx + 2] * (1.0 - alpha) + (double)fb * alpha);
            canvas[idx + 3] = 255;
        }
    }
}

static bool drag_handles_visible_for_tab(Tab *tab) {
    if (strcmp(drag_handle_mode, "never") == 0) return false;
    if (!tab || !tab->root) return false;
    if (strcmp(drag_handle_mode, "always") == 0) return true;
    return count_leaves(tab->root) > 1;
}

static Pane *find_pane_drag_handle(Tab *tab, uint64_t px, uint64_t py) {
    if (!tab || !tab->root || tab->zoomed) return NULL;
    if (count_leaves(tab->root) <= 1) return NULL;
    if (!drag_handles_visible_for_tab(tab)) return NULL;
    double density = display_density > 0.0f ? (double)display_density : 1.0;
    uint64_t hit_w = (uint64_t)lround(48.0 * density);
    uint64_t hit_h = (uint64_t)lround(24.0 * density);
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || !p->surface || p->closing || !p->node) continue;
        Node *n = p->node;
        if (n->rw < hit_w * 2 || n->rh < hit_h * 2) continue;
        uint64_t hx = n->rx + (n->rw - hit_w) / 2;
        uint64_t hy = n->ry + (uint64_t)lround(2.0 * density);
        if (px >= hx && px < hx + hit_w && py >= hy && py < hy + hit_h) return p;
    }
    return NULL;
}

static void reset_pane_drag(void) {
    drag_pane = NULL;
    drag_drop_target = NULL;
    drag_drop_dir = -1;
    drag_dragging = false;
    drag_start_x = 0.0;
    drag_start_y = 0.0;
}

static int calc_drop_dir(Pane *target, uint64_t px, uint64_t py) {
    if (!target || !target->node) return -1;
    Node *n = target->node;
    double rw = (double)(n->rw > 0 ? n->rw : 1);
    double rh = (double)(n->rh > 0 ? n->rh : 1);
    double l = (px > n->rx ? (double)(px - n->rx) : 0.0) / rw;
    double t = (py > n->ry ? (double)(py - n->ry) : 0.0) / rh;
    if (l < 0.0) l = 0.0;
    if (l > 1.0) l = 1.0;
    if (t < 0.0) t = 0.0;
    if (t > 1.0) t = 1.0;
    double r = 1.0 - l;
    double b = 1.0 - t;
    double min_dist = l;
    int dir = DROP_LEFT;
    if (r < min_dist) { min_dist = r; dir = DROP_RIGHT; }
    if (t < min_dist) { min_dist = t; dir = DROP_UP; }
    if (b < min_dist) { dir = DROP_DOWN; }
    return dir;
}

static void update_pane_drag_target(Tab *tab, uint64_t px, uint64_t py) {
    drag_drop_target = NULL;
    drag_drop_dir = -1;
    if (!tab || !tab->root || !drag_pane) return;
    layout_tab(tab, last_surface_width, last_surface_height, true);
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || p == drag_pane || !p->node) continue;
        Node *n = p->node;
        if (px >= n->rx && px < n->rx + n->rw && py >= n->ry && py < n->ry + n->rh) {
            drag_drop_target = p;
            drag_drop_dir = calc_drop_dir(p, px, py);
            return;
        }
    }
}

static Node *detach_leaf_node(Tab *tab, Node *leaf) {
    if (!tab || !tab->root || !leaf || leaf->kind != NODE_LEAF) return NULL;
    if (tab->root == leaf) {
        tab->root = NULL;
        leaf->parent = NULL;
        return leaf;
    }
    Node *parent = leaf->parent;
    if (!parent || parent->kind != NODE_SPLIT) return NULL;
    Node *sibling = (parent->a == leaf) ? parent->b : parent->a;
    if (!sibling) return NULL;
    Node *grand = parent->parent;
    sibling->parent = grand;
    if (!grand) {
        tab->root = sibling;
    } else if (grand->a == parent) {
        grand->a = sibling;
    } else if (grand->b == parent) {
        grand->b = sibling;
    }
    parent->a = NULL;
    parent->b = NULL;
    free(parent);
    leaf->parent = NULL;
    return leaf;
}

static bool move_pane_between(Tab *tab, Pane *source, Pane *target, int dir) {
    if (!tab || !source || !target || source == target || dir < 0 || dir > 3) return false;
    if (source->closing || target->closing) return false;
    Node *source_leaf = source->node;
    Node *target_leaf = target->node;
    if (!source_leaf || !target_leaf || source_leaf->kind != NODE_LEAF ||
        target_leaf->kind != NODE_LEAF || source_leaf == target_leaf) return false;
    Node *split = calloc(1, sizeof(Node));
    if (!split) return false;
    split->kind = NODE_SPLIT;
    split->ratio = 0.5;
    split->horizontal = (dir == DROP_LEFT || dir == DROP_RIGHT);
    detach_leaf_node(tab, source_leaf);
    if (dir == DROP_LEFT || dir == DROP_UP) {
        split->a = source_leaf;
        split->b = target_leaf;
    } else {
        split->a = target_leaf;
        split->b = source_leaf;
    }
    Node *parent = target_leaf->parent;
    split->parent = parent;
    target_leaf->parent = split;
    source_leaf->parent = split;
    if (!parent) {
        tab->root = split;
    } else if (parent->a == target_leaf) {
        parent->a = split;
    } else if (parent->b == target_leaf) {
        parent->b = split;
    } else {
        free(split);
        return false;
    }
    tab->active = source;
    tab->zoomed = false;
    tab->progress = -1;
    divider_hover = 0;
    drag_split = NULL;
    apply_focus_states();
    return true;
}

static void draw_pane_drag_overlay(uint8_t *canvas, uint32_t cw, uint32_t ch, Tab *tab) {
    if (!canvas || !tab || !drag_dragging || !drag_pane || !drag_drop_target ||
        !drag_drop_target->node || quick_visible) return;
    if (find_tab_index_for_pane(drag_pane) != find_tab_index_for_pane(drag_drop_target)) return;
    Node *n = drag_drop_target->node;
    if (n->rw == 0 || n->rh == 0) return;
    uint64_t rx = n->rx, ry = n->ry, rw = n->rw, rh = n->rh;
    switch (drag_drop_dir) {
        case DROP_LEFT:
            rw = rw / 2;
            break;
        case DROP_RIGHT:
            rx += rw / 2;
            rw -= rw / 2;
            break;
        case DROP_UP:
            rh = rh / 2;
            break;
        case DROP_DOWN:
            ry += rh / 2;
            rh -= rh / 2;
            break;
        default:
            return;
    }
    blend_canvas_rect(canvas, cw, ch, rx, ry, rw, rh, 0x5a, 0xa7, 0xff, 0.30);
    uint64_t edge = 2;
    if (drag_drop_dir == DROP_LEFT) {
        blend_canvas_rect(canvas, cw, ch, n->rx, n->ry, edge, n->rh, 0x5a, 0xa7, 0xff, 0.85);
    } else if (drag_drop_dir == DROP_RIGHT) {
        blend_canvas_rect(canvas, cw, ch, n->rx + n->rw - edge, n->ry, edge, n->rh, 0x5a, 0xa7, 0xff, 0.85);
    } else if (drag_drop_dir == DROP_UP) {
        blend_canvas_rect(canvas, cw, ch, n->rx, n->ry, n->rw, edge, 0x5a, 0xa7, 0xff, 0.85);
    } else if (drag_drop_dir == DROP_DOWN) {
        blend_canvas_rect(canvas, cw, ch, n->rx, n->ry + n->rh - edge, n->rw, edge, 0x5a, 0xa7, 0xff, 0.85);
    }
}

static void draw_pane_drag_handles(uint8_t *canvas, uint32_t cw, uint32_t ch, Tab *tab) {
    if (!canvas || !tab || !tab->root || tab->zoomed || quick_visible) return;
    if (!drag_handles_visible_for_tab(tab)) return;
    double density = display_density > 0.0f ? (double)display_density : 1.0;
    uint64_t hw = (uint64_t)lround(28.0 * density);
    uint64_t hh = (uint64_t)lround(3.0 * density);
    if (hw < 16) hw = 16;
    if (hh < 2) hh = 2;
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || !p->node || !p->surface || p->closing) continue;
        Node *n = p->node;
        if (n->rw < hw * 2 || n->rh < hh * 4) continue;
        uint64_t x = n->rx + (n->rw - hw) / 2;
        uint64_t y = n->ry + (uint64_t)lround(7.0 * density);
        double alpha = (p == drag_handle_hover || p == drag_pane) ? 0.58 : 0.28;
        blend_canvas_rect(canvas, cw, ch, x, y, hw, hh,
                          theme_fg[0], theme_fg[1], theme_fg[2], alpha);
    }
}

static Pane *direct_egl_candidate(uint64_t w, uint64_t h) {
    if (!renderer_native_window() || quick_visible || !running || !app) return NULL;
    if (background_opacity_config < 0.999) return NULL;
    if (strcmp(drag_handle_mode, "always") == 0) return NULL;
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root) return NULL;
    Pane *leaves[MAX_LEAVES];
    int count = 1;
    if (tab->zoomed && tab->active && tab->active->node) {
        leaves[0] = tab->active;
    } else {
        count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    }
    if (count != 1 || !leaves[0] || !leaves[0]->surface || leaves[0]->closing || !leaves[0]->node) {
        return NULL;
    }
    Node *n = leaves[0]->node;
    if (n->rx != 0 || n->ry != 0 || n->rw != w || n->rh != h) return NULL;
    if (!tab->zoomed && tab->root->kind != NODE_LEAF) return NULL;
    if (leaves[0]->last_w != (uint32_t)w || leaves[0]->last_h != (uint32_t)h) return NULL;
    ghostty_surface_size_s sz = ghostty_surface_size(leaves[0]->surface);
    if (sz.width_px != (uint32_t)w || sz.height_px != (uint32_t)h) return NULL;
    return leaves[0];
}

static void update_direct_egl(uint64_t w, uint64_t h) {
    if (!running || !app) {
        direct_egl_pane = NULL;
        direct_egl_disabling_pane = NULL;
        direct_egl_wait_frames = 0;
        return;
    }
    if (direct_egl_disabling_pane) {
        Pane *p = direct_egl_disabling_pane;
        if (!p->surface || p->closing ||
            !ghostty_surface_ohos_direct_active(p->surface)) {
            direct_egl_disabling_pane = NULL;
        }
    }
    Pane *want = direct_egl_candidate(w, h);
    if (want == direct_egl_pane) {
        if (direct_egl_pane && direct_egl_pane->surface &&
            !ghostty_surface_ohos_direct_active(direct_egl_pane->surface)) {
            direct_egl_wait_frames++;
            if (direct_egl_wait_frames > 90) {
                ghostty_surface_ohos_set_native_window(direct_egl_pane->surface, NULL);
                direct_egl_disabling_pane = direct_egl_pane;
                direct_egl_pane = NULL;
                direct_egl_wait_frames = 0;
            }
        } else {
            direct_egl_wait_frames = 0;
        }
        return;
    }
    if (direct_egl_pane) {
        if (direct_egl_pane->surface) {
            ghostty_surface_ohos_set_native_window(direct_egl_pane->surface, NULL);
            direct_egl_disabling_pane = direct_egl_pane;
        }
    }
    direct_egl_pane = want;
    direct_egl_wait_frames = 0;
    if (want && want->surface) {
        ghostty_surface_ohos_set_native_window(want->surface, renderer_native_window());
        ghostty_surface_refresh(want->surface);
    }
}

static void render_visible(uint64_t w, uint64_t h) {
    if (direct_egl_pane || direct_egl_disabling_pane) return;
    Tab *tab = active_tab_ptr();
    bool have_tab = tab && tab->root != NULL;
    bool quick_active = quick_visible && quick_pane && quick_pane->surface && quick_pane->node &&
                        quick_pane->node->rw > 0 && quick_pane->node->rh > 0;
    if ((!have_tab && !quick_active) || w == 0 || h == 0) return;
    Pane *leaves[MAX_LEAVES];
    int count = 0;
    if (have_tab) {
        if (tab->zoomed && tab->active && tab->active->node) {
            leaves[0] = tab->active;
            count = 1;
        } else {
            count = collect_leaves(tab->root, leaves, MAX_LEAVES);
        }
    }
    bool direct_single = (have_tab && !quick_visible && strcmp(drag_handle_mode, "always") != 0 &&
                          count == 1 && leaves[0] && leaves[0]->surface &&
                          !leaves[0]->closing && leaves[0]->node &&
                          leaves[0]->node->rx == 0 && leaves[0]->node->ry == 0 &&
                          leaves[0]->node->rw == w && leaves[0]->node->rh == h &&
                          leaves[0]->node->rw == leaves[0]->last_w &&
                          leaves[0]->node->rh == leaves[0]->last_h &&
                          (!tab->root || tab->root->kind == NODE_LEAF || tab->zoomed));
    if (direct_single) {
        direct_frame_presented = false;
        ghostty_ohos_take_frame(leaves[0]->surface, on_frame_pixels_direct, NULL);
        if (direct_frame_presented) return;
        if (leaves[0]->frame &&
            leaves[0]->frame_w == (uint32_t)w && leaves[0]->frame_h == (uint32_t)h) {
            renderer_present_frame(leaves[0]->frame, leaves[0]->frame_w, leaves[0]->frame_h);
        }
        return;
    }
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || !p->surface || p->closing || !p->node) continue;
        if (p->node->rw != p->last_w || p->node->rh != p->last_h) continue;
        if (ghostty_ohos_take_frame(p->surface, on_frame_pixels_for_pane, p)) {
            /* frame stored on pane */
        }
    }
    if (quick_visible && quick_pane && quick_pane->surface && !quick_pane->closing &&
        quick_pane->node && quick_pane->node->rw > 0 && quick_pane->node->rh > 0) {
        ghostty_ohos_take_frame(quick_pane->surface, on_frame_pixels_for_pane, quick_pane);
    }
    bool single_full = (have_tab && !quick_visible && strcmp(drag_handle_mode, "always") != 0 &&
                        count == 1 && leaves[0] && leaves[0]->frame &&
                        leaves[0]->frame_w == (uint32_t)w && leaves[0]->frame_h == (uint32_t)h &&
                        leaves[0]->node && leaves[0]->node->rx == 0 && leaves[0]->node->ry == 0 &&
                        leaves[0]->node->rw == w && leaves[0]->node->rh == h &&
                        (!tab->root || tab->root->kind == NODE_LEAF || tab->zoomed));
    if (single_full) {
        renderer_present_frame(leaves[0]->frame, leaves[0]->frame_w, leaves[0]->frame_h);
        return;
    }

    if (canvas_width != (uint32_t)w || canvas_height != (uint32_t)h || !canvas_pixels) {
        uint8_t *next = realloc(canvas_pixels, (size_t)w * (size_t)h * 4u);
        if (!next) return;
        canvas_pixels = next;
        canvas_width = (uint32_t)w;
        canvas_height = (uint32_t)h;
    }
    uint8_t br = theme_bg[0], bg = theme_bg[1], bb = theme_bg[2];
    for (size_t i = 0; i < (size_t)w * h; i++) {
        canvas_pixels[i * 4 + 0] = br;
        canvas_pixels[i * 4 + 1] = bg;
        canvas_pixels[i * 4 + 2] = bb;
        canvas_pixels[i * 4 + 3] = 255;
    }
    for (int i = 0; i < count; i++) {
        Pane *p = leaves[i];
        if (!p || !p->frame || !p->node || p->frame_w == 0 || p->frame_h == 0) continue;
        Node *n = p->node;
        if (n->rw == 0 || n->rh == 0) continue;
        if (n->rw == p->frame_w && n->rh == p->frame_h) {
            uint64_t dst_top_row = (uint64_t)h - n->ry - n->rh;
            for (uint64_t sy = 0; sy < n->rh; sy++) {
                uint64_t dy = dst_top_row + sy;
                if (dy >= h) break;
                const uint8_t *src = p->frame + (size_t)sy * (size_t)n->rw * 4u;
                uint8_t *dst = canvas_pixels + ((size_t)dy * (size_t)w + (size_t)n->rx) * 4u;
                memcpy(dst, src, (size_t)n->rw * 4u);
            }
        } else {
            blit_scaled_frame(canvas_pixels, (uint32_t)w, (uint32_t)h,
                              p->frame, p->frame_w, p->frame_h,
                              n->rx, n->ry, n->rw, n->rh);
        }
    }
    if (have_tab && !tab->zoomed && tab->root && tab->root->kind == NODE_SPLIT) {
        if (unfocused_split_opacity < 0.999) {
            double alpha = 1.0 - unfocused_split_opacity;
            uint8_t fr = theme_unfocused_fill_set ? theme_unfocused_fill[0] : theme_bg[0];
            uint8_t fg = theme_unfocused_fill_set ? theme_unfocused_fill[1] : theme_bg[1];
            uint8_t fb = theme_unfocused_fill_set ? theme_unfocused_fill[2] : theme_bg[2];
            for (int i = 0; i < count; i++) {
                Pane *p = leaves[i];
                if (!p || !p->node || p->focus_state) continue;
                Node *n = p->node;
                if (n->rw == 0 || n->rh == 0) continue;
                blend_canvas_rect(canvas_pixels, (uint32_t)w, (uint32_t)h,
                                  n->rx, n->ry, n->rw, n->rh, fr, fg, fb, alpha);
            }
        }
        uint8_t dr = 0, dg = 0, db = 0;
        macos_split_divider_color(&dr, &dg, &db);
        draw_divider(canvas_pixels, (uint32_t)w, (uint32_t)h, tab->root, dr, dg, db);
    }
    if (tab) {
        draw_pane_drag_overlay(canvas_pixels, (uint32_t)w, (uint32_t)h, tab);
        draw_pane_drag_handles(canvas_pixels, (uint32_t)w, (uint32_t)h, tab);
    }
    if (quick_visible && quick_pane && quick_pane->frame && quick_pane->node &&
        quick_pane->frame_w > 0 && quick_pane->frame_h > 0) {
        Node *qn = quick_pane->node;
        if (qn->rw > 0 && qn->rh > 0) {
            int64_t qdx = 0, qdy = 0;
            double remaining = 1.0 - quick_anim_progress;
            if (remaining > 0.001) {
                if (strcmp(quick_position, "bottom") == 0) {
                    qdy = (int64_t)lround((double)qn->rh * remaining);
                } else if (strcmp(quick_position, "left") == 0) {
                    qdx = -(int64_t)lround((double)qn->rw * remaining);
                } else if (strcmp(quick_position, "right") == 0) {
                    qdx = (int64_t)lround((double)qn->rw * remaining);
                } else if (strcmp(quick_position, "center") == 0) {
                    qdy = -(int64_t)lround((double)(qn->ry + qn->rh) * remaining);
                } else {
                    qdy = -(int64_t)lround((double)qn->rh * remaining);
                }
            }
            blit_signed_frame(canvas_pixels, (uint32_t)w, (uint32_t)h,
                              quick_pane->frame, quick_pane->frame_w, quick_pane->frame_h,
                              (int64_t)qn->rx + qdx, (int64_t)qn->ry + qdy, qn->rw, qn->rh);
            uint64_t edge = 2;
            if (remaining <= 0.001) {
                blend_canvas_rect(canvas_pixels, (uint32_t)w, (uint32_t)h,
                                  qn->rx, qn->ry, qn->rw, edge, 0, 0, 0, 1.0);
                if (qn->rh > edge) {
                    blend_canvas_rect(canvas_pixels, (uint32_t)w, (uint32_t)h,
                                      qn->rx, qn->ry + qn->rh - edge, qn->rw, edge, 0, 0, 0, 1.0);
                }
                blend_canvas_rect(canvas_pixels, (uint32_t)w, (uint32_t)h,
                                  qn->rx, qn->ry, edge, qn->rh, 0, 0, 0, 1.0);
                if (qn->rw > edge) {
                    blend_canvas_rect(canvas_pixels, (uint32_t)w, (uint32_t)h,
                                      qn->rx + qn->rw - edge, qn->ry, edge, qn->rh, 0, 0, 0, 1.0);
                }
            }
        }
    }
    renderer_present_frame(canvas_pixels, (uint32_t)w, (uint32_t)h);
}

/* ------------------------------------------------------------------ */
/* Clipboard callbacks                                                 */
/* ------------------------------------------------------------------ */

static void free_pending_clipboard(PendingClipboard *p) {
    if (!p) return;
    if (p->contents) {
        for (size_t i = 0; i < p->contents_len; i++) {
            free(p->contents[i].mime);
            free(p->contents[i].data);
        }
        free(p->contents);
    }
    free(p->mime);
    free(p->data);
    free(p->html);
    free(p->name);
    memset(p, 0, sizeof(*p));
}

static void add_pending_clipboard(PendingClipboard *item) {
    for (int i = 0; i < MAX_PENDING_CLIPBOARD; i++) {
        if (!pending_clipboard[i].used) {
            pending_clipboard[i] = *item;
            pending_clipboard[i].id = next_clipboard_id++;
            pending_clipboard[i].used = true;
            event_start("clipboard-confirm");
            event_int("id", pending_clipboard[i].id);
            event_str("kind", pending_clipboard[i].is_write ? "write" : "read");
            const char *reason = "read";
            if (pending_clipboard[i].is_write) reason = "write";
            else if (pending_clipboard[i].request == GHOSTTY_CLIPBOARD_REQUEST_PASTE) reason = "unsafe-paste";
            else if (pending_clipboard[i].request == GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ) reason = "kitty-read";
            else if (pending_clipboard[i].request == GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE) reason = "kitty-write";
            else if (pending_clipboard[i].request == GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ) reason = "osc52-read";
            else if (pending_clipboard[i].request == GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE) reason = "osc52-write";
            event_str("reason", reason);
            if (pending_clipboard[i].name && pending_clipboard[i].name[0]) {
                event_str("name", pending_clipboard[i].name);
            }
            event_bool("canRemember", pending_clipboard[i].can_remember);
            event_nstr("preview", pending_clipboard[i].data ? pending_clipboard[i].data : "",
                       pending_clipboard[i].len);
            event_end();
            return;
        }
    }
    free_pending_clipboard(item);
}

static ghostty_clipboard_read_result_e read_clipboard_cb(
    void *userdata, ghostty_clipboard_e clipboard, void *state,
    const char *const *mimes, size_t mimes_len, bool list) {
    (void)clipboard;
    Pane *pane = (Pane *)userdata;
    if (!pane || !pane->surface) return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED;

    size_t text_len = 0;
    char *text = clipboard_read_text(&text_len);
    bool wants_text = (mimes_len == 0);
    for (size_t i = 0; i < mimes_len; i++) {
        if (mimes && mimes[i] && strstr(mimes[i], "text/") != NULL) {
            wants_text = true;
            break;
        }
    }
    if (!text && !list) return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE;
    if (!text && list) {
        /* Provide an empty representation list with available text type. */
        const char *available[] = { "text/plain" };
        ghostty_clipboard_complete_s complete;
        memset(&complete, 0, sizeof(complete));
        complete.available = available;
        complete.available_len = 1;
        ghostty_surface_complete_clipboard_request(pane->surface, &complete, state);
        return GHOSTTY_CLIPBOARD_READ_STARTED;
    }
    if (!wants_text) {
        /* We only serve text/plain. */
        const char *mime = "text/plain";
        ghostty_clipboard_content_s content = {
            .mime = mime,
            .data = text,
            .len = text_len,
        };
        const char *available[] = { "text/plain" };
        ghostty_clipboard_complete_s complete;
        memset(&complete, 0, sizeof(complete));
        complete.contents = &content;
        complete.contents_len = 1;
        if (list) {
            complete.available = available;
            complete.available_len = 1;
        }
        ghostty_surface_complete_clipboard_request(pane->surface, &complete, state);
        free(text);
        return GHOSTTY_CLIPBOARD_READ_STARTED;
    } else {
        const char *mime = "text/plain";
        ghostty_clipboard_content_s content = {
            .mime = mime,
            .data = text,
            .len = text_len,
        };
        const char *available[] = { "text/plain" };
        ghostty_clipboard_complete_s complete;
        memset(&complete, 0, sizeof(complete));
        complete.contents = &content;
        complete.contents_len = 1;
        if (list) {
            complete.available = available;
            complete.available_len = 1;
        }
        ghostty_surface_complete_clipboard_request(pane->surface, &complete, state);
        free(text);
        return GHOSTTY_CLIPBOARD_READ_STARTED;
    }
}

static void confirm_read_clipboard_cb(
    void *userdata, const ghostty_clipboard_confirm_s *confirm,
    void *state, ghostty_clipboard_request_e request) {
    Pane *pane = (Pane *)userdata;
    if (!pane || !pane->surface || !confirm) {
        if (pane && pane->surface) ghostty_surface_deny_clipboard_request(pane->surface, state);
        return;
    }
    const char *mime = "text/plain";
    const char *data = "";
    size_t len = 0;
    for (size_t i = 0; i < confirm->contents_len; i++) {
        const ghostty_clipboard_content_s *c = &confirm->contents[i];
        if (c->mime && strcmp(c->mime, "text/plain") == 0) {
            mime = "text/plain";
            data = c->data ? c->data : "";
            len = c->data ? c->len : 0;
            break;
        }
        if (i == 0 && c->mime) {
            mime = c->mime;
            data = c->data ? c->data : "";
            len = c->data ? c->len : 0;
        }
    }
    PendingClipboard item;
    memset(&item, 0, sizeof(item));
    item.is_read = true;
    item.is_write = false;
    item.pane_id = pane->id;
    item.surface = pane->surface;
    item.state = state;
    item.mime = dup_str(mime);
    item.data = dup_n(data, len);
    item.len = len;
    item.name = confirm->name ? dup_str(confirm->name) : NULL;
    item.can_remember = confirm->can_remember;
    item.request = request;
    if (!item.mime || !item.data) {
        free(item.mime);
        free(item.data);
        free(item.name);
        ghostty_surface_deny_clipboard_request(pane->surface, state);
        return;
    }
    add_pending_clipboard(&item);
}

static void write_clipboard_cb(
    void *userdata, ghostty_clipboard_e clipboard,
    const ghostty_clipboard_content_s *content, size_t content_len, bool confirm) {
    (void)userdata;
    (void)clipboard;
    if (!content || content_len == 0) return;
    if (!confirm) {
        clipboard_write_contents(content, content_len);
        return;
    }

    size_t valid_len = 0;
    for (size_t i = 0; i < content_len; i++) {
        if (content[i].mime && content[i].data) valid_len++;
    }
    if (valid_len == 0) return;

    PendingClipboard item;
    memset(&item, 0, sizeof(item));
    item.is_write = true;
    item.is_read = false;
    /* Preserve every MIME representation until the user confirms. */
    item.contents = calloc(valid_len, sizeof(ghostty_clipboard_content_s));
    if (!item.contents) return;
    item.contents_len = valid_len;

    const char *first_mime = NULL;
    const char *preview_data = NULL;
    size_t preview_len = 0;
    size_t out_index = 0;
    for (size_t i = 0; i < content_len; i++) {
        const ghostty_clipboard_content_s *entry = &content[i];
        if (!entry->mime || !entry->data) continue;
        ghostty_clipboard_content_s *dst = &item.contents[out_index];
        dst->mime = dup_str(entry->mime);
        dst->data = dup_n(entry->data, entry->len);
        dst->len = entry->len;
        if (!dst->mime || !dst->data) {
            item.contents_len = out_index + 1;
            free_pending_clipboard(&item);
            return;
        }
        out_index++;
        if (!first_mime) first_mime = entry->mime;
        bool is_plain = strcmp(entry->mime, "text/plain") == 0;
        bool is_text = strncmp(entry->mime, "text/", 5) == 0;
        if (is_plain) {
            preview_data = entry->data;
            preview_len = entry->len;
        } else if (is_text && !preview_data) {
            preview_data = entry->data;
            preview_len = entry->len;
        }
    }
    item.mime = dup_str(first_mime ? first_mime : "text/plain");
    if (preview_data) {
        item.data = dup_n(preview_data, preview_len);
        item.len = preview_len;
    } else if (first_mime) {
        char label[512];
        snprintf(label, sizeof(label), "[%s, %zu bytes]", first_mime,
                 item.contents_len > 0 ? item.contents[0].len : (size_t)0);
        item.data = dup_str(label);
        item.len = item.data ? strlen(item.data) : 0;
    }
    if (!item.mime || !item.data) {
        free_pending_clipboard(&item);
        return;
    }
    add_pending_clipboard(&item);
}
static void close_surface_cb(void *userdata, bool process_alive) {
    Pane *pane = (Pane *)userdata;
    if (!pane || pane->closing) return;
    PendingAction a;
    memset(&a, 0, sizeof(a));
    a.tag = PEND_CLOSE_SURFACE;
    a.pane_id = pane->id;
    a.flag = process_alive;
    queue_action(&a);
}

/* ------------------------------------------------------------------ */
/* Action callback                                                     */
/* ------------------------------------------------------------------ */

static void direct_set_pwd(Pane *pane, const char *pwd) {
    if (!pane || !pwd) return;
    set_string(pane->pwd, sizeof(pane->pwd), pwd);
}

static bool action_cb(ghostty_app_t app_handle, ghostty_target_s target, ghostty_action_s action) {
    (void)app_handle;
    Pane *pane = NULL;
    int pane_id = 0;
    if (target.tag == GHOSTTY_TARGET_SURFACE && target.target.surface) {
        pane_id = pane_id_from_surface(target.target.surface);
        pane = find_pane_by_id(pane_id);
    }
    PendingAction a;
    memset(&a, 0, sizeof(a));
    a.tag = (int)action.tag;
    a.pane_id = pane_id;
    if (action.tag == GHOSTTY_ACTION_SECURE_INPUT &&
        target.tag == GHOSTTY_TARGET_SURFACE &&
        !macos_auto_secure_input) {
        return true;
    }

    switch (action.tag) {
        case GHOSTTY_ACTION_SET_TITLE:
            if (pane && action.action.set_title.title) {
                set_string(pane->title, sizeof(pane->title), action.action.set_title.title);
            }
            return true;

        case GHOSTTY_ACTION_PWD:
            if (pane && action.action.pwd.pwd) direct_set_pwd(pane, action.action.pwd.pwd);
            return true;

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            if (pane) pane->mouse_shape = (int)action.action.mouse_shape;
            return true;

        case GHOSTTY_ACTION_MOUSE_VISIBILITY:
            if (pane) pane->mouse_hidden = action.action.mouse_visibility == GHOSTTY_MOUSE_HIDDEN;
            return true;

        case GHOSTTY_ACTION_SCROLLBAR:
            if (pane) {
                pane->sb_total = action.action.scrollbar.total;
                pane->sb_offset = action.action.scrollbar.offset;
                pane->sb_len = action.action.scrollbar.len;
            }
            return true;

        case GHOSTTY_ACTION_MOUSE_OVER_LINK:
            if (pane) {
                set_string_n(pane->hover_url, sizeof(pane->hover_url),
                             action.action.mouse_over_link.url ? action.action.mouse_over_link.url : "",
                             action.action.mouse_over_link.url ? action.action.mouse_over_link.len : 0);
            }
            return true;

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            if (pane) pane->search_total = (long long)action.action.search_total.total;
            return true;

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            if (pane) pane->search_selected = (long long)action.action.search_selected.selected;
            return true;

        case GHOSTTY_ACTION_SELECTION_CHANGED:
            return true;

        case GHOSTTY_ACTION_PROGRESS_REPORT:
            if (pane) {
                pane->progress_state = (int)action.action.progress_report.state;
                pane->progress = (int)action.action.progress_report.progress;
            }
            return true;

        case GHOSTTY_ACTION_READONLY:
            if (pane) pane->readonly = action.action.readonly == GHOSTTY_READONLY_ON;
            return true;

        case GHOSTTY_ACTION_SIZE_LIMIT:
            min_window_width = action.action.size_limit.min_width;
            min_window_height = action.action.size_limit.min_height;
            return true;

        case GHOSTTY_ACTION_INITIAL_SIZE:
            initial_window_width = action.action.initial_size.width;
            initial_window_height = action.action.initial_size.height;
            return true;

        case GHOSTTY_ACTION_RENDER:
        case GHOSTTY_ACTION_CELL_SIZE:
            return true;

        case GHOSTTY_ACTION_QUIT:
        case GHOSTTY_ACTION_NEW_WINDOW:
        case GHOSTTY_ACTION_NEW_TAB:
        case GHOSTTY_ACTION_CLOSE_TAB:
        case GHOSTTY_ACTION_NEW_SPLIT:
        case GHOSTTY_ACTION_CLOSE_ALL_WINDOWS:
        case GHOSTTY_ACTION_CLOSE_WINDOW:
        case GHOSTTY_ACTION_TOGGLE_MAXIMIZE:
        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
        case GHOSTTY_ACTION_TOGGLE_TAB_OVERVIEW:
        case GHOSTTY_ACTION_TOGGLE_WINDOW_DECORATIONS:
        case GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE:
        case GHOSTTY_ACTION_TOGGLE_VISIBILITY:
        case GHOSTTY_ACTION_TOGGLE_QUICK_TERMINAL:
        case GHOSTTY_ACTION_TOGGLE_BACKGROUND_OPACITY:
        case GHOSTTY_ACTION_FLOAT_WINDOW:
        case GHOSTTY_ACTION_QUIT_TIMER:
        case GHOSTTY_ACTION_SHOW_ON_SCREEN_KEYBOARD:
        case GHOSTTY_ACTION_PRESENT_TERMINAL:
        case GHOSTTY_ACTION_RENDERER_HEALTH:
        case GHOSTTY_ACTION_SECURE_INPUT:
        case GHOSTTY_ACTION_INSPECTOR:
        case GHOSTTY_ACTION_UNDO:
        case GHOSTTY_ACTION_REDO:
        case GHOSTTY_ACTION_RESET_WINDOW_SIZE:
        case GHOSTTY_ACTION_RESIZE_WINDOW:
        case GHOSTTY_ACTION_KEY_TABLE:
        case GHOSTTY_ACTION_MOVE_TAB:
        case GHOSTTY_ACTION_MOVE_TAB_TO_NEW_WINDOW:
        case GHOSTTY_ACTION_GOTO_TAB:
        case GHOSTTY_ACTION_GOTO_SPLIT:
        case GHOSTTY_ACTION_GOTO_WINDOW:
        case GHOSTTY_ACTION_RESIZE_SPLIT:
        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
        case GHOSTTY_ACTION_SET_TAB_TITLE:
        case GHOSTTY_ACTION_SET_WINDOW_TITLE:
        case GHOSTTY_ACTION_PROMPT_TITLE:
        case GHOSTTY_ACTION_OPEN_CONFIG:
        case GHOSTTY_ACTION_KEY_SEQUENCE:
        case GHOSTTY_ACTION_COLOR_CHANGE:
        case GHOSTTY_ACTION_RELOAD_CONFIG:
        case GHOSTTY_ACTION_RING_BELL:
        case GHOSTTY_ACTION_CHECK_FOR_UPDATES:
        case GHOSTTY_ACTION_OPEN_URL:
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
        case GHOSTTY_ACTION_COMMAND_FINISHED:
        case GHOSTTY_ACTION_EXPORT_TERMINAL_IO:
        case GHOSTTY_ACTION_START_SEARCH:
        case GHOSTTY_ACTION_END_SEARCH:
        case GHOSTTY_ACTION_COPY_TITLE_TO_CLIPBOARD:
        case GHOSTTY_ACTION_CONFIG_CHANGE:
            break;

        default:
            return false;
    }

    switch (action.tag) {
        case GHOSTTY_ACTION_CLOSE_TAB:
            a.close_mode = action.action.close_tab_mode;
            break;
        case GHOSTTY_ACTION_NEW_SPLIT:
            a.split_dir = action.action.new_split;
            break;
        case GHOSTTY_ACTION_MOVE_TAB:
            a.i1 = (int)action.action.move_tab.amount;
            break;
        case GHOSTTY_ACTION_GOTO_TAB:
            a.goto_tab = action.action.goto_tab;
            break;
        case GHOSTTY_ACTION_GOTO_SPLIT:
            a.goto_split = action.action.goto_split;
            break;
        case GHOSTTY_ACTION_RESIZE_SPLIT:
            a.resize_split = action.action.resize_split;
            break;
        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            a.s1 = action.action.desktop_notification.title ? dup_str(action.action.desktop_notification.title) : dup_str("");
            a.s2 = action.action.desktop_notification.body ? dup_str(action.action.desktop_notification.body) : dup_str("");
            break;
        case GHOSTTY_ACTION_SET_TAB_TITLE:
        case GHOSTTY_ACTION_SET_WINDOW_TITLE:
            if (action.action.set_tab_title.title) a.s1 = dup_str(action.action.set_tab_title.title);
            break;
        case GHOSTTY_ACTION_PROMPT_TITLE:
            a.i1 = (int)action.action.prompt_title;
            break;
        case GHOSTTY_ACTION_OPEN_CONFIG:
            a.i1 = (int)action.action.open_config;
            break;
        case GHOSTTY_ACTION_KEY_SEQUENCE:
            a.flag = action.action.key_sequence.active;
            break;
        case GHOSTTY_ACTION_RESIZE_WINDOW:
            a.i1 = (int)action.action.resize_window.width;
            a.i2 = (int)action.action.resize_window.height;
            break;
        case GHOSTTY_ACTION_QUIT_TIMER:
            a.flag = action.action.quit_timer == GHOSTTY_QUIT_TIMER_START;
            break;
        case GHOSTTY_ACTION_SECURE_INPUT:
            a.i1 = (int)action.action.secure_input;
            break;
        case GHOSTTY_ACTION_FLOAT_WINDOW:
            a.i1 = (int)action.action.float_window;
            break;
        case GHOSTTY_ACTION_INSPECTOR:
            a.i1 = (int)action.action.inspector;
            break;
        case GHOSTTY_ACTION_RENDERER_HEALTH:
            a.i1 = (int)action.action.renderer_health;
            break;
        case GHOSTTY_ACTION_KEY_TABLE:
            a.i1 = (int)action.action.key_table.tag;
            if (action.action.key_table.tag == GHOSTTY_KEY_TABLE_ACTIVATE &&
                action.action.key_table.value.activate.name) {
                a.s1 = dup_n(action.action.key_table.value.activate.name,
                             action.action.key_table.value.activate.len);
            }
            break;
        case GHOSTTY_ACTION_COLOR_CHANGE:
            a.i1 = (int)action.action.color_change.kind;
            a.i2 = action.action.color_change.r << 16 | action.action.color_change.g << 8 | action.action.color_change.b;
            break;
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            a.flag = action.action.reload_config.soft;
            break;
        case GHOSTTY_ACTION_OPEN_URL:
            a.url_kind = action.action.open_url.kind;
            a.s1 = action.action.open_url.url ? dup_n(action.action.open_url.url, action.action.open_url.len) : dup_str("");
            break;
        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            a.child_exited = action.action.child_exited;
            break;
        case GHOSTTY_ACTION_START_SEARCH:
            a.s1 = action.action.start_search.needle ? dup_str(action.action.start_search.needle) : NULL;
            break;
        case GHOSTTY_ACTION_COMMAND_FINISHED:
            a.command_finished = action.action.command_finished;
            break;
        case GHOSTTY_ACTION_EXPORT_TERMINAL_IO:
            a.export_len = action.action.export_terminal_io.len;
            if (action.action.export_terminal_io.contents && a.export_len > 0) {
                a.export_contents = malloc(a.export_len + 1);
                if (!a.export_contents) return false;
                memcpy(a.export_contents, action.action.export_terminal_io.contents, a.export_len);
                a.export_contents[a.export_len] = '\0';
            }
            break;
        case GHOSTTY_ACTION_CONFIG_CHANGE:
            a.has_theme = action.action.config_change.config != NULL;
            if (action.action.config_change.config) {
                a.config_clone = ghostty_config_clone(action.action.config_change.config);
                ghostty_config_color_s bg;
                ghostty_config_color_s fg;
                float font = 0.0f;
                ghostty_config_t cfg = action.action.config_change.config;
                if (ghostty_config_get(cfg, &bg, "background", strlen("background"))) {
                    a.bg[0] = bg.r; a.bg[1] = bg.g; a.bg[2] = bg.b;
                } else {
                    a.has_theme = false;
                }
                if (ghostty_config_get(cfg, &fg, "foreground", strlen("foreground"))) {
                    a.fg[0] = fg.r; a.fg[1] = fg.g; a.fg[2] = fg.b;
                }
                if (ghostty_config_get(cfg, &font, "font-size", strlen("font-size"))) {
                    a.config_font_points = font;
                }
                ghostty_config_color_s divider;
                if (ghostty_config_get(cfg, &divider, "split-divider-color", strlen("split-divider-color"))) {
                    a.has_divider = true;
                    a.divider[0] = divider.r;
                    a.divider[1] = divider.g;
                    a.divider[2] = divider.b;
                } else {
                    a.has_divider = false;
                }
                double uopacity = 0.7;
                if (ghostty_config_get(cfg, &uopacity, "unfocused-split-opacity",
                                       strlen("unfocused-split-opacity"))) {
                    if (uopacity < 0.15) uopacity = 0.15;
                    if (uopacity > 1.0) uopacity = 1.0;
                } else {
                    uopacity = 0.7;
                }
                a.unfocused_opacity = (float)uopacity;
                ghostty_config_color_s ufill;
                if (ghostty_config_get(cfg, &ufill, "unfocused-split-fill",
                                       strlen("unfocused-split-fill"))) {
                    a.has_unfocused_fill = true;
                    a.unfocused_fill[0] = ufill.r;
                    a.unfocused_fill[1] = ufill.g;
                    a.unfocused_fill[2] = ufill.b;
                } else {
                    a.has_unfocused_fill = false;
                }
                uint32_t sfeatures = 5u;
                ghostty_config_get(cfg, &sfeatures, "shell-integration-features",
                                   strlen("shell-integration-features"));
                a.shell_features = sfeatures;
                const char *sintegration = NULL;
                if (ghostty_config_get(cfg, &sintegration, "shell-integration",
                                       strlen("shell-integration")) && sintegration &&
                    strcmp(sintegration, "none") == 0) {
                    a.shell_integration_enabled = false;
                } else {
                    a.shell_integration_enabled = true;
                }
                const char *wsave = NULL;
                if (ghostty_config_get(cfg, &wsave, "window-save-state",
                                       strlen("window-save-state")) && wsave &&
                    strcmp(wsave, "never") == 0) {
                    a.window_save_state = false;
                } else {
                    a.window_save_state = true;
                }
                uint32_t preserve_bits = 0;
                if (ghostty_config_get(cfg, &preserve_bits, "split-preserve-zoom", strlen("split-preserve-zoom"))) {
                    a.preserve_zoom = (preserve_bits & 1u) != 0;
                } else {
                    a.preserve_zoom = false;
                }
                uint32_t bell_bits = 12u;
                ghostty_config_get(cfg, &bell_bits, "bell-features", strlen("bell-features"));
                a.bell_features = bell_bits;
                load_palette_commands(cfg);
            }
            break;
        default:
            break;
    }
    queue_action(&a);
    return true;
}

/* ------------------------------------------------------------------ */
/* Action dispatch                                                     */
/* ------------------------------------------------------------------ */

static void emit_quit(void) {
    event_start("quit");
    event_end();
}

static void reload_config_for_pane(Pane *pane) {
    if (!app) return;
    apply_configured_command();
    ghostty_config_t cfg = load_config_from_files();
    if (!cfg) return;
    set_theme_from_config(cfg);
    if (pane && pane->surface) {
        ghostty_surface_update_config(pane->surface, cfg);
        /* Propagate the reloaded theme/options to the other open surfaces too. */
        for (int t = 0; t < tab_count; t++) {
            Pane *leaves[MAX_LEAVES];
            int n = collect_leaves(tabs[t].root, leaves, MAX_LEAVES);
            for (int i = 0; i < n; i++) {
                Pane *p = leaves[i];
                if (p && p->surface && p != pane) ghostty_surface_update_config(p->surface, cfg);
            }
        }
    } else {
        ghostty_app_update_config(app, cfg);
    }
    ghostty_config_free(cfg);
}

static void gotoTab(int arg) {
    if (tab_count <= 0) return;
    int idx = active_tab;
    if (arg == GHOSTTY_GOTO_TAB_PREVIOUS) {
        idx = (active_tab - 1 + tab_count) % tab_count;
    } else if (arg == GHOSTTY_GOTO_TAB_NEXT) {
        idx = (active_tab + 1) % tab_count;
    } else if (arg == GHOSTTY_GOTO_TAB_LAST) {
        idx = tab_count - 1;
    } else if (arg >= 1) {
        idx = arg - 1;
        if (idx >= tab_count) idx = tab_count - 1;
    }
    if (idx < 0) idx = 0;
    active_tab = idx;
    tabs[active_tab].bell = false;
    divider_hover = 0;
    apply_focus_states();
}

static void moveActiveTab(int amount) {
    if (tab_count <= 1 || active_tab < 0 || active_tab >= tab_count || amount == 0) return;
    int target = active_tab + amount;
    while (target < 0) target += tab_count;
    while (target >= tab_count) target -= tab_count;
    Tab temp = tabs[active_tab];
    if (target > active_tab) {
        for (int i = active_tab; i < target; i++) tabs[i] = tabs[i + 1];
    } else {
        for (int i = active_tab; i > target; i--) tabs[i] = tabs[i - 1];
    }
    tabs[target] = temp;
    active_tab = target;
    apply_focus_states();
}

static void reorderTab(int from, int to) {
    if (from == to || from < 0 || to < 0 || from >= tab_count || to >= tab_count) return;
    Tab temp = tabs[from];
    if (from < to) {
        for (int i = from; i < to; i++) tabs[i] = tabs[i + 1];
    } else {
        for (int i = from; i > to; i--) tabs[i] = tabs[i - 1];
    }
    tabs[to] = temp;
    if (active_tab == from) {
        active_tab = to;
    } else if (from < active_tab && active_tab <= to) {
        active_tab--;
    } else if (from > active_tab && active_tab >= to) {
        active_tab++;
    }
    apply_focus_states();
}

static void gotoSplit(Pane *from, ghostty_action_goto_split_e direction) {
    if (!from) from = focused_pane();
    if (!from) return;
    int tab_idx = find_tab_index_for_pane(from);
    if (tab_idx < 0) return;
    Tab *tab = &tabs[tab_idx];
    uint64_t w = last_surface_width ? last_surface_width : 1000;
    uint64_t h = last_surface_height ? last_surface_height : 640;
    layout_tab(tab, w, h, false);
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    if (count <= 1) return;
    int cur = -1;
    for (int i = 0; i < count; i++) if (leaves[i] == from) { cur = i; break; }
    if (cur < 0) return;
    Pane *target = NULL;
    if (direction == GHOSTTY_GOTO_SPLIT_PREVIOUS) {
        target = leaves[(cur - 1 + count) % count];
    } else if (direction == GHOSTTY_GOTO_SPLIT_NEXT) {
        target = leaves[(cur + 1) % count];
    } else {
        Node *cn = from->node;
        if (!cn) return;
        double ccx = (double)cn->rx + (double)cn->rw * 0.5;
        double ccy = (double)cn->ry + (double)cn->rh * 0.5;
        double best = 1e30;
        for (int i = 0; i < count; i++) {
            if (i == cur) continue;
            Node *nn = leaves[i]->node;
            if (!nn) continue;
            double ncx = (double)nn->rx + (double)nn->rw * 0.5;
            double ncy = (double)nn->ry + (double)nn->rh * 0.5;
            double dx = ncx - ccx;
            double dy = ncy - ccy;
            double score = 0;
            bool ok = false;
            switch (direction) {
                case GHOSTTY_GOTO_SPLIT_LEFT:
                    if (dx < -1.0) { score = -dx + 3.0 * fabs(dy); ok = true; }
                    break;
                case GHOSTTY_GOTO_SPLIT_RIGHT:
                    if (dx > 1.0) { score = dx + 3.0 * fabs(dy); ok = true; }
                    break;
                case GHOSTTY_GOTO_SPLIT_UP:
                    if (dy < -1.0) { score = -dy + 3.0 * fabs(dx); ok = true; }
                    break;
                case GHOSTTY_GOTO_SPLIT_DOWN:
                    if (dy > 1.0) { score = dy + 3.0 * fabs(dx); ok = true; }
                    break;
                default:
                    break;
            }
            if (ok && score < best) {
                best = score;
                target = leaves[i];
            }
        }
    }
    if (target) {
        if (tab->zoomed && !preserve_zoom_navigation) {
            tab->zoomed = false;
        }
        tab->active = target;
        tab->bell = false;
        if (tab_idx == active_tab) apply_focus_states();
    }
}

static void resizeSplit(Pane *from, ghostty_action_resize_split_s resize) {
    if (!from) from = focused_pane();
    if (!from || !from->node) return;
    int tab_idx = find_tab_index_for_pane(from);
    if (tab_idx < 0) return;
    bool want_horizontal = (resize.direction == GHOSTTY_RESIZE_SPLIT_LEFT ||
                            resize.direction == GHOSTTY_RESIZE_SPLIT_RIGHT);
    Node *n = from->node;
    Node *ancestor = n->parent;
    while (ancestor) {
        if (ancestor->kind == NODE_SPLIT && ancestor->horizontal == want_horizontal) break;
        ancestor = ancestor->parent;
    }
    if (!ancestor) return;
    double amount = resize.amount > 0 ? (double)resize.amount : 10.0;
    if (want_horizontal) {
        double dim = (double)(ancestor->rw ? ancestor->rw : last_surface_width);
        if (dim <= 0) dim = 800;
        double delta = amount / dim;
        if (resize.direction == GHOSTTY_RESIZE_SPLIT_RIGHT) ancestor->ratio += delta;
        else ancestor->ratio -= delta;
    } else {
        double dim = (double)(ancestor->rh ? ancestor->rh : last_surface_height);
        if (dim <= 0) dim = 600;
        double delta = amount / dim;
        if (resize.direction == GHOSTTY_RESIZE_SPLIT_DOWN) ancestor->ratio += delta;
        else ancestor->ratio -= delta;
    }
    if (ancestor->ratio < 0.05) ancestor->ratio = 0.05;
    if (ancestor->ratio > 0.95) ancestor->ratio = 0.95;
}

static void equalizeNode(Node *n) {
    if (!n) return;
    if (n->kind == NODE_SPLIT) {
        n->ratio = 0.5;
        equalizeNode(n->a);
        equalizeNode(n->b);
    }
}

static void equalizeSplits(Pane *from) {
    Tab *tab = from ? tab_for_pane(from) : active_tab_ptr();
    if (tab) equalizeNode(tab->root);
}

static void toggleSplitZoom(Pane *from) {
    Tab *tab = from ? tab_for_pane(from) : active_tab_ptr();
    if (!tab || count_leaves(tab->root) <= 1) return;
    if (from) tab->active = from;
    tab->zoomed = !tab->zoomed;
    apply_focus_states();
}

static long long quit_timer_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000ll + ts.tv_nsec / 1000000ll;
}

static void check_quit_timer(void) {
    if (!quit_timer_active) return;
    if (quit_timer_now_ms() < quit_timer_deadline_ms) return;
    quit_timer_active = false;
    if (tab_count <= 0 && !quick_pane) emit_quit();
}

static void handle_action(PendingAction *a) {
    Pane *pane = a->pane_id ? find_pane_by_id(a->pane_id) : NULL;
    Tab *tab = pane ? tab_for_pane(pane) : NULL;
    switch (a->tag) {
        case PEND_CLOSE_SURFACE:
            if (pane) {
                if (a->flag) request_close_pane(pane);
                else close_pane(pane);
            }
            break;

        case GHOSTTY_ACTION_QUIT:
            request_close_window(PENDING_CLOSE_QUIT);
            break;

        case GHOSTTY_ACTION_QUIT_TIMER:
            if (a->flag) {
                quit_timer_active = quit_after_last_window_closed;
                if (quit_timer_active) {
                    long long delay = quit_after_last_window_closed_delay_ms;
                    if (delay < 0) delay = 0;
                    quit_timer_deadline_ms = quit_timer_now_ms() + delay;
                    if (delay == 0) {
                        quit_timer_active = false;
                        if (tab_count <= 0 && !quick_pane) emit_quit();
                    }
                }
            } else {
                quit_timer_active = false;
            }
            break;

        case GHOSTTY_ACTION_NEW_WINDOW:
            event_start("new-window");
            event_end();
            break;

        case GHOSTTY_ACTION_NEW_TAB:
            create_new_tab(pane ? pane : focused_pane(), NULL);
            break;

        case GHOSTTY_ACTION_NEW_SPLIT:
            split_pane(pane ? pane : focused_pane(), a->split_dir);
            break;

        case GHOSTTY_ACTION_CLOSE_TAB: {
            int idx = pane ? find_tab_index_for_pane(pane) : active_tab;
            request_close_tab_index(idx, (int)a->close_mode);
            break;
        }

        case GHOSTTY_ACTION_CLOSE_WINDOW:
            request_close_window(PENDING_CLOSE_WINDOW);
            break;

        case GHOSTTY_ACTION_CLOSE_ALL_WINDOWS:
            request_close_window(PENDING_CLOSE_QUIT);
            break;

        case GHOSTTY_ACTION_GOTO_TAB:
            gotoTab((int)a->goto_tab);
            break;

        case GHOSTTY_ACTION_MOVE_TAB:
            moveActiveTab(a->i1);
            break;

        case GHOSTTY_ACTION_MOVE_TAB_TO_NEW_WINDOW:
            event_start("move-tab-to-new-window");
            event_end();
            break;

        case GHOSTTY_ACTION_GOTO_SPLIT:
            gotoSplit(pane ? pane : focused_pane(), a->goto_split);
            break;

        case GHOSTTY_ACTION_GOTO_WINDOW:
            event_start("goto-window");
            event_end();
            break;

        case GHOSTTY_ACTION_RESIZE_SPLIT:
            resizeSplit(pane ? pane : focused_pane(), a->resize_split);
            break;

        case GHOSTTY_ACTION_EQUALIZE_SPLITS:
            equalizeSplits(pane);
            break;

        case GHOSTTY_ACTION_TOGGLE_SPLIT_ZOOM:
            toggleSplitZoom(pane);
            break;

        case GHOSTTY_ACTION_TOGGLE_FULLSCREEN:
            event_start("toggle-fullscreen");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_MAXIMIZE:
            event_start("toggle-maximize");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_WINDOW_DECORATIONS:
            event_start("toggle-window-decorations");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_TAB_OVERVIEW:
            event_start("toggle-tab-overview");
            event_end();
            break;

        case GHOSTTY_ACTION_RESET_WINDOW_SIZE: {
            uint32_t rw = initial_window_width;
            uint32_t rh = initial_window_height;
            if (rw == 0 || rh == 0) {
                Pane *fp = focused_pane();
                if (fp && fp->surface) {
                    ghostty_surface_size_s sz = ghostty_surface_size(fp->surface);
                    if (sz.cell_width_px > 0 && sz.cell_height_px > 0) {
                        rw = sz.cell_width_px * 80;
                        rh = sz.cell_height_px * 24;
                    }
                }
            }
            event_start("reset-window-size");
            event_int("width", (long long)rw);
            event_int("height", (long long)rh);
            event_end();
            break;
        }

        case GHOSTTY_ACTION_RESIZE_WINDOW:
            event_start("resize-window");
            event_int("width", (long long)a->i1);
            event_int("height", (long long)a->i2);
            event_end();
            break;

        case GHOSTTY_ACTION_KEY_TABLE:
            event_start("key-table");
            event_int("state", (long long)a->i1);
            event_str("name", a->s1 ? a->s1 : "");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_COMMAND_PALETTE:
            event_start("command-palette");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_VISIBILITY:
            event_start("toggle-visibility");
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_QUICK_TERMINAL:
            toggle_quick_terminal_state();
            break;

        case GHOSTTY_ACTION_SHOW_ON_SCREEN_KEYBOARD:
            event_start("show-on-screen-keyboard");
            event_end();
            break;

        case GHOSTTY_ACTION_SECURE_INPUT:
            if (a->i1 == GHOSTTY_SECURE_INPUT_ON) secure_input_enabled = true;
            else if (a->i1 == GHOSTTY_SECURE_INPUT_OFF) secure_input_enabled = false;
            else secure_input_enabled = !secure_input_enabled;
            event_start("secure-input");
            event_bool("enabled", secure_input_enabled);
            event_end();
            break;

        case GHOSTTY_ACTION_FLOAT_WINDOW:
            if (a->i1 == GHOSTTY_FLOAT_WINDOW_ON) float_on_top = true;
            else if (a->i1 == GHOSTTY_FLOAT_WINDOW_OFF) float_on_top = false;
            else float_on_top = !float_on_top;
            event_start("float-window");
            event_bool("enabled", float_on_top);
            event_end();
            break;

        case GHOSTTY_ACTION_INSPECTOR:
            event_start("inspector");
            event_int("state", (long long)a->i1);
            event_end();
            break;

        case GHOSTTY_ACTION_TOGGLE_BACKGROUND_OPACITY:
            event_start("toggle-background-opacity");
            event_end();
            break;

        case GHOSTTY_ACTION_PRESENT_TERMINAL:
            event_start("present-terminal");
            event_end();
            break;

        case GHOSTTY_ACTION_RENDERER_HEALTH:
            event_start("renderer-health");
            event_bool("healthy", a->i1 == GHOSTTY_RENDERER_HEALTH_HEALTHY);
            event_end();
            break;

        case GHOSTTY_ACTION_UNDO:
            undo_last_tab();
            break;

        case GHOSTTY_ACTION_REDO:
            redo_last_tab();
            break;

        case GHOSTTY_ACTION_EXPORT_TERMINAL_IO: {
            char export_path[4400];
            const char *name = "ghostty-terminal-io.txt";
            snprintf(export_path, sizeof(export_path), "%s/%s", working_directory, name);
            bool written = false;
            FILE *ef = fopen(export_path, "wb");
            if (ef) {
                if (a->export_len == 0 ||
                    (a->export_contents && fwrite(a->export_contents, 1, a->export_len, ef) == a->export_len)) {
                    written = true;
                }
                fclose(ef);
            }
            if (written) {
                event_start("export-terminal-io");
                event_str("path", export_path);
                event_str("name", name);
                event_end();
            } else {
                event_start("notification");
                event_str("title", "Export Terminal IO");
                event_str("body", "Unable to prepare terminal IO export.");
                event_end();
            }
            break;
        }

        case GHOSTTY_ACTION_SET_TAB_TITLE:
            if (tab && a->s1) set_string(tab->tab_title, sizeof(tab->tab_title), a->s1);
            break;

        case GHOSTTY_ACTION_SET_WINDOW_TITLE:
            if (a->s1) set_string(window_title, sizeof(window_title), a->s1);
            break;

        case GHOSTTY_ACTION_PROMPT_TITLE: {
            const char *kind = "surface";
            const char *current = "";
            if (a->i1 == GHOSTTY_PROMPT_TITLE_TAB) {
                kind = "tab";
                if (tab) {
                    current = tab->tab_title[0] ? tab->tab_title :
                              (tab->active ? tab->active->title : "");
                }
            } else if (a->i1 == GHOSTTY_PROMPT_TITLE_WINDOW) {
                kind = "window";
                current = effective_window_title();
            } else if (pane) {
                current = pane->title;
            }
            event_start("prompt-title");
            event_str("kind", kind);
            event_str("current", current);
            event_end();
            break;
        }

        case GHOSTTY_ACTION_PWD:
            if (pane && a->s1) direct_set_pwd(pane, a->s1);
            break;

        case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
            if (a->s1 && a->s2) {
                event_start("notification");
                event_str("title", a->s1);
                event_str("body", a->s2);
                event_end();
            }
            break;

        case GHOSTTY_ACTION_RING_BELL:
            if (tab && bell_title) tab->bell = true;
            event_start("bell");
            event_str("title", tab && tab->active ? tab->active->title : "Ghostty");
            event_bool("system", bell_system);
            event_bool("attention", bell_attention);
            event_bool("border", bell_border);
            event_bool("audio", bell_audio);
            event_end();
            break;

        case GHOSTTY_ACTION_COLOR_CHANGE:
            if (a->i1 == GHOSTTY_ACTION_COLOR_KIND_BACKGROUND) {
                theme_bg[0] = (uint8_t)((a->i2 >> 16) & 0xff);
                theme_bg[1] = (uint8_t)((a->i2 >> 8) & 0xff);
                theme_bg[2] = (uint8_t)(a->i2 & 0xff);
                update_theme_hex();
            }
            break;

        case GHOSTTY_ACTION_CONFIG_CHANGE:
            if (a->config_clone) {
                if (current_config) ghostty_config_free(current_config);
                current_config = a->config_clone;
                a->config_clone = NULL;
                parse_layout_config(current_config);
                parse_drag_handle_config(current_config);
                parse_quick_config(current_config);
                parse_behavior_config(current_config);
            }
            unfocused_split_opacity = a->unfocused_opacity > 0.0f ? (double)a->unfocused_opacity : 0.7;
            theme_unfocused_fill_set = a->has_unfocused_fill;
            apply_shell_feature_bits(a->shell_features ? a->shell_features : 5u);
            shell_integration_enabled = a->shell_integration_enabled;
            window_save_state_enabled = a->window_save_state;
            if (a->has_unfocused_fill) {
                theme_unfocused_fill[0] = a->unfocused_fill[0];
                theme_unfocused_fill[1] = a->unfocused_fill[1];
                theme_unfocused_fill[2] = a->unfocused_fill[2];
            }
            if (a->has_theme) {
                theme_bg[0] = a->bg[0]; theme_bg[1] = a->bg[1]; theme_bg[2] = a->bg[2];
                theme_fg[0] = a->fg[0]; theme_fg[1] = a->fg[1]; theme_fg[2] = a->fg[2];
                theme_divider_set = a->has_divider;
                if (a->has_divider) {
                    theme_divider[0] = a->divider[0];
                    theme_divider[1] = a->divider[1];
                    theme_divider[2] = a->divider[2];
                }
                preserve_zoom_navigation = a->preserve_zoom;
                apply_bell_features(a->bell_features);
                event_start("config-changed");
                event_end();
                if (a->config_font_points > 0.0f) {
                    config_font_points = a->config_font_points;
                    base_font_px = config_font_points;
                }
                update_theme_hex();
            }
            break;

        case GHOSTTY_ACTION_RELOAD_CONFIG:
            reload_config_for_pane(pane);
            break;

        case GHOSTTY_ACTION_OPEN_CONFIG:
            event_start("open-config");
            event_str("kind", a->i1 == GHOSTTY_ACTION_OPEN_CONFIG_NEW_WINDOW ? "new-window" : "os-open");
            event_end();
            break;

        case GHOSTTY_ACTION_OPEN_URL:
            event_start("open-url");
            event_str("kind",
                      a->url_kind == GHOSTTY_ACTION_OPEN_URL_KIND_OSC8 ? "osc8" :
                      a->url_kind == GHOSTTY_ACTION_OPEN_URL_KIND_TEXT ? "text" :
                      a->url_kind == GHOSTTY_ACTION_OPEN_URL_KIND_HTML ? "html" : "unknown");
            event_str("url", a->s1 ? a->s1 : "");
            event_end();
            break;

        case GHOSTTY_ACTION_COPY_TITLE_TO_CLIPBOARD: {
            const char *title = NULL;
            if (pane) title = pane->title;
            else if (tab) title = tab->tab_title[0] ? tab->tab_title : (tab->active ? tab->active->title : "");
            else title = effective_window_title();
            if (title && title[0]) clipboard_write_plain(title, strlen(title));
            break;
        }

        case GHOSTTY_ACTION_START_SEARCH:
            if (pane) {
                pane->search_active = true;
                if (a->s1 && a->s1[0]) set_string(pane->search_needle, sizeof(pane->search_needle), a->s1);
                if (!a->s1 || !a->s1[0]) {
                    pane->search_total = -1;
                    pane->search_selected = -1;
                    pane->search_needle[0] = '\0';
                }
                event_start("start-search");
                event_str("needle", a->s1 ? a->s1 : "");
                event_end();
            }
            break;

        case GHOSTTY_ACTION_END_SEARCH:
            if (pane) {
                pane->search_active = false;
                pane->search_needle[0] = '\0';
                pane->search_total = -1;
                pane->search_selected = -1;
                event_start("end-search");
                event_end();
            }
            break;

        case GHOSTTY_ACTION_KEY_SEQUENCE:
            event_start("key-sequence");
            event_bool("active", a->flag);
            event_end();
            break;

        case GHOSTTY_ACTION_CHECK_FOR_UPDATES:
            event_start("notification");
            event_str("title", "Ghostty");
            event_str("body", "Updates are managed by Homebrew.");
            event_end();
            break;

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            if (pane) {
                pane->exited = true;
                pane->exit_code = a->child_exited.exit_code;
                pane->exit_runtime_ms = a->child_exited.timetime_ms;
            }
            break;

        case GHOSTTY_ACTION_COMMAND_FINISHED: {
            int exit_code = a->command_finished.exit_code;
            uint64_t duration_ns = a->command_finished.duration;
            if (notify_command_finish_mode == 0) break;
            if (notify_command_finish_mode == 1 && pane && pane->focus_state) break;
            if (duration_ns < (uint64_t)notify_command_finish_after_ms * 1000000ull) break;
            if (notify_command_finish_bell) {
                if (tab && bell_title) tab->bell = true;
                event_start("bell");
                event_str("title", tab && tab->active ? tab->active->title : "Ghostty");
                event_bool("system", bell_system);
                event_bool("attention", bell_attention);
                event_bool("border", bell_border);
                event_bool("audio", bell_audio);
                event_end();
            }
            if (notify_command_finish_notify) {
                const char *title = "Command Finished";
                if (exit_code == 0) title = "Command Succeeded";
                else if (exit_code > 0) title = "Command Failed";
                long long ms = (long long)(duration_ns / 1000000ull);
                char duration_text[64];
                long long hours = ms / 3600000ll;
                long long minutes = (ms % 3600000ll) / 60000ll;
                long long seconds = (ms % 60000ll) / 1000ll;
                long long millis = ms % 1000ll;
                if (hours > 0) snprintf(duration_text, sizeof(duration_text), "%lldh %lldm", hours, minutes);
                else if (minutes > 0) snprintf(duration_text, sizeof(duration_text), "%lldm %llds", minutes, seconds);
                else if (seconds > 0) snprintf(duration_text, sizeof(duration_text), "%llds", seconds);
                else snprintf(duration_text, sizeof(duration_text), "%lldms", millis);
                char body[256];
                if (exit_code < 0) {
                    snprintf(body, sizeof(body), "Command took %s.", duration_text);
                } else {
                    snprintf(body, sizeof(body), "Command took %s and exited with code %d.",
                             duration_text, exit_code);
                }
                event_start("notification");
                event_str("title", title);
                event_str("body", body);
                event_end();
            }
            break;
        }

        default:
            break;
    }
}

static bool has_direct_action_event(PendingAction *a) {
    (void)a;
    return true;
}

static void drain_actions(void) {
    int guard = 0;
    while (pending_action_count > 0 && guard++ < 2048) {
        PendingAction a = pending_actions[0];
        if (pending_action_count > 1) {
            memmove(&pending_actions[0], &pending_actions[1],
                    sizeof(PendingAction) * (size_t)(pending_action_count - 1));
        }
        pending_action_count--;
        handle_action(&a);
        free_pending_action(&a);
    }
}

/* ------------------------------------------------------------------ */
/* Input helpers                                                       */
/* ------------------------------------------------------------------ */

static const struct { const char *name; uint32_t keycode; } name_keycodes[] = {
    { "a", 38 }, { "b", 56 }, { "c", 54 }, { "d", 40 }, { "e", 26 },
    { "f", 41 }, { "g", 42 }, { "h", 43 }, { "i", 31 }, { "j", 44 },
    { "k", 45 }, { "l", 46 }, { "m", 58 }, { "n", 57 }, { "o", 32 },
    { "p", 33 }, { "q", 24 }, { "r", 27 }, { "s", 39 }, { "t", 28 },
    { "u", 30 }, { "v", 55 }, { "w", 25 }, { "x", 53 }, { "y", 29 },
    { "z", 52 },
    { "0", 19 }, { "1", 10 }, { "2", 11 }, { "3", 12 }, { "4", 13 },
    { "5", 14 }, { "6", 15 }, { "7", 16 }, { "8", 17 }, { "9", 18 },
    { "f1", 67 }, { "f2", 68 }, { "f3", 69 }, { "f4", 70 }, { "f5", 71 },
    { "f6", 72 }, { "f7", 73 }, { "f8", 74 }, { "f9", 75 }, { "f10", 76 },
    { "f11", 95 }, { "f12", 96 },
    { "backspace", 22 }, { "enter", 36 }, { "space", 65 }, { "tab", 23 },
    { "comma", 59 }, { "period", 60 }, { "grave", 49 }, { "minus", 20 },
    { "equals", 21 }, { "left_bracket", 34 }, { "right_bracket", 35 },
    { "backslash", 51 }, { "semicolon", 47 }, { "apostrophe", 48 },
    { "slash", 61 }, { "escape", 9 }, { "delete", 119 }, { "insert", 118 },
    { "home", 110 }, { "end", 115 }, { "page_up", 112 }, { "page_down", 117 },
    { "up", 111 }, { "down", 116 }, { "left", 113 }, { "right", 114 },
    { "numpad_0", 90 }, { "numpad_1", 87 }, { "numpad_2", 88 }, { "numpad_3", 89 },
    { "numpad_4", 83 }, { "numpad_5", 84 }, { "numpad_6", 85 }, { "numpad_7", 79 },
    { "numpad_8", 80 }, { "numpad_9", 81 }, { "numpad_add", 86 }, { "numpad_subtract", 82 },
    { "numpad_multiply", 63 }, { "numpad_divide", 106 }, { "numpad_decimal", 91 },
    { "numpad_enter", 104 }, { "numpad_equal", 117 },
    { "numpad_comma", 129 }, { "numpad_paren_left", 187 }, { "numpad_paren_right", 188 },
    { "f13", 191 }, { "f14", 192 }, { "f15", 193 }, { "f16", 194 },
    { "f17", 195 }, { "f18", 196 }, { "f19", 197 }, { "f20", 198 },
    { "f21", 199 }, { "f22", 200 }, { "f23", 201 }, { "f24", 202 },
    { "media_play_pause", 172 }, { "media_stop", 174 },
    { "media_track_next", 171 }, { "media_track_previous", 173 },
    { "audio_volume_up", 123 }, { "audio_volume_down", 122 }, { "audio_volume_mute", 121 },
    { "eject", 169 }, { "power", 124 }, { "sleep", 150 }, { "wake_up", 151 },
    { "print_screen", 107 }, { "scroll_lock", 78 },
};

static uint32_t keycode_for_name(const char *name) {
    if (!name) return 0;
    for (size_t i = 0; i < sizeof(name_keycodes) / sizeof(name_keycodes[0]); i++) {
        if (strcmp(name, name_keycodes[i].name) == 0) return name_keycodes[i].keycode;
    }
    return 0;
}

static void send_surface_text(const char *data, size_t length) {
    Pane *pane = focused_pane();
    if (!pane || !pane->surface || length == 0) return;
    ghostty_surface_text(pane->surface, data, length);
}

static void send_named_key_action(Pane *pane, const char *name, const char *utf8,
                                  uint32_t mods, ghostty_input_action_e action) {
    if (!pane || !pane->surface) return;
    uint32_t keycode = keycode_for_name(name);
    if (keycode == 0) {
        if (action != GHOSTTY_ACTION_RELEASE && utf8 && utf8[0]) {
            ghostty_surface_text(pane->surface, utf8, strlen(utf8));
        }
        return;
    }
    uint32_t unshifted = 0;
    const bool press = action != GHOSTTY_ACTION_RELEASE;
    if (press && utf8 && utf8[0]) {
        unsigned char c = (unsigned char)utf8[0];
        if (utf8[1] == '\0' && c >= 'A' && c <= 'Z') c = (unsigned char)(c - 'A' + 'a');
        if (utf8[1] == '\0') unshifted = c;
    }
    ghostty_input_key_s event;
    memset(&event, 0, sizeof(event));
    event.action = action;
    event.mods = (ghostty_input_mods_e)mods;
    event.consumed_mods = GHOSTTY_MODS_NONE;
    event.keycode = keycode;
    event.text = (press && utf8 && utf8[0]) ? utf8 : NULL;
    event.unshifted_codepoint = unshifted;
    event.composing = false;
    ghostty_surface_key(pane->surface, event);
}

static void send_named_key(Pane *pane, const char *name, const char *utf8, uint32_t mods) {
    send_named_key_action(pane, name, utf8, mods, GHOSTTY_ACTION_PRESS);
    send_named_key_action(pane, name, NULL, mods, GHOSTTY_ACTION_RELEASE);
}

static const char *physical_key_label(ghostty_input_key_e key) {
    switch (key) {
        case GHOSTTY_KEY_A: return "A";
        case GHOSTTY_KEY_B: return "B";
        case GHOSTTY_KEY_C: return "C";
        case GHOSTTY_KEY_D: return "D";
        case GHOSTTY_KEY_E: return "E";
        case GHOSTTY_KEY_F: return "F";
        case GHOSTTY_KEY_G: return "G";
        case GHOSTTY_KEY_H: return "H";
        case GHOSTTY_KEY_I: return "I";
        case GHOSTTY_KEY_J: return "J";
        case GHOSTTY_KEY_K: return "K";
        case GHOSTTY_KEY_L: return "L";
        case GHOSTTY_KEY_M: return "M";
        case GHOSTTY_KEY_N: return "N";
        case GHOSTTY_KEY_O: return "O";
        case GHOSTTY_KEY_P: return "P";
        case GHOSTTY_KEY_Q: return "Q";
        case GHOSTTY_KEY_R: return "R";
        case GHOSTTY_KEY_S: return "S";
        case GHOSTTY_KEY_T: return "T";
        case GHOSTTY_KEY_U: return "U";
        case GHOSTTY_KEY_V: return "V";
        case GHOSTTY_KEY_W: return "W";
        case GHOSTTY_KEY_X: return "X";
        case GHOSTTY_KEY_Y: return "Y";
        case GHOSTTY_KEY_Z: return "Z";
        case GHOSTTY_KEY_DIGIT_0: return "0";
        case GHOSTTY_KEY_DIGIT_1: return "1";
        case GHOSTTY_KEY_DIGIT_2: return "2";
        case GHOSTTY_KEY_DIGIT_3: return "3";
        case GHOSTTY_KEY_DIGIT_4: return "4";
        case GHOSTTY_KEY_DIGIT_5: return "5";
        case GHOSTTY_KEY_DIGIT_6: return "6";
        case GHOSTTY_KEY_DIGIT_7: return "7";
        case GHOSTTY_KEY_DIGIT_8: return "8";
        case GHOSTTY_KEY_DIGIT_9: return "9";
        case GHOSTTY_KEY_COMMA: return ",";
        case GHOSTTY_KEY_PERIOD: return ".";
        case GHOSTTY_KEY_EQUAL: return "=";
        case GHOSTTY_KEY_MINUS: return "-";
        case GHOSTTY_KEY_SLASH: return "/";
        case GHOSTTY_KEY_BACKSLASH: return "\\";
        case GHOSTTY_KEY_BRACKET_LEFT: return "[";
        case GHOSTTY_KEY_BRACKET_RIGHT: return "]";
        case GHOSTTY_KEY_BACKQUOTE: return "`";
        case GHOSTTY_KEY_SEMICOLON: return ";";
        case GHOSTTY_KEY_QUOTE: return "'";
        case GHOSTTY_KEY_SPACE: return "Space";
        case GHOSTTY_KEY_TAB: return "Tab";
        case GHOSTTY_KEY_ENTER: return "⏎";
        case GHOSTTY_KEY_ESCAPE: return "Esc";
        case GHOSTTY_KEY_BACKSPACE: return "⌫";
        case GHOSTTY_KEY_DELETE: return "⌦";
        case GHOSTTY_KEY_INSERT: return "Ins";
        case GHOSTTY_KEY_HOME: return "Home";
        case GHOSTTY_KEY_END: return "End";
        case GHOSTTY_KEY_PAGE_UP: return "PgUp";
        case GHOSTTY_KEY_PAGE_DOWN: return "PgDn";
        case GHOSTTY_KEY_ARROW_UP: return "↑";
        case GHOSTTY_KEY_ARROW_DOWN: return "↓";
        case GHOSTTY_KEY_ARROW_LEFT: return "←";
        case GHOSTTY_KEY_ARROW_RIGHT: return "→";
        case GHOSTTY_KEY_F1: return "F1";
        case GHOSTTY_KEY_F2: return "F2";
        case GHOSTTY_KEY_F3: return "F3";
        case GHOSTTY_KEY_F4: return "F4";
        case GHOSTTY_KEY_F5: return "F5";
        case GHOSTTY_KEY_F6: return "F6";
        case GHOSTTY_KEY_F7: return "F7";
        case GHOSTTY_KEY_F8: return "F8";
        case GHOSTTY_KEY_F9: return "F9";
        case GHOSTTY_KEY_F10: return "F10";
        case GHOSTTY_KEY_F11: return "F11";
        case GHOSTTY_KEY_F12: return "F12";
        case GHOSTTY_KEY_NUMPAD_0: return "Num0";
        case GHOSTTY_KEY_NUMPAD_1: return "Num1";
        case GHOSTTY_KEY_NUMPAD_2: return "Num2";
        case GHOSTTY_KEY_NUMPAD_3: return "Num3";
        case GHOSTTY_KEY_NUMPAD_4: return "Num4";
        case GHOSTTY_KEY_NUMPAD_5: return "Num5";
        case GHOSTTY_KEY_NUMPAD_6: return "Num6";
        case GHOSTTY_KEY_NUMPAD_7: return "Num7";
        case GHOSTTY_KEY_NUMPAD_8: return "Num8";
        case GHOSTTY_KEY_NUMPAD_9: return "Num9";
        case GHOSTTY_KEY_NUMPAD_ADD: return "Num+";
        case GHOSTTY_KEY_NUMPAD_SUBTRACT: return "Num-";
        case GHOSTTY_KEY_NUMPAD_MULTIPLY: return "Num*";
        case GHOSTTY_KEY_NUMPAD_DIVIDE: return "Num/";
        case GHOSTTY_KEY_NUMPAD_DECIMAL: return "Num.";
        case GHOSTTY_KEY_NUMPAD_COMMA: return "Num,";
        case GHOSTTY_KEY_NUMPAD_EQUAL: return "Num=";
        case GHOSTTY_KEY_NUMPAD_ENTER: return "Num⏎";
        default: return "";
    }
}

static napi_value binding_label_napi(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *action = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &action, &len) || len == 0 || !current_config) {
        free(action);
        return text(env, "");
    }
    ghostty_input_trigger_s trigger = ghostty_config_trigger(current_config, action, len);
    free(action);
    char out[64];
    size_t pos = 0;
    if (trigger.tag == GHOSTTY_TRIGGER_CATCH_ALL) {
        return text(env, "");
    }
    uint32_t mods = (uint32_t)trigger.mods;
    if (mods & (GHOSTTY_MODS_SUPER | GHOSTTY_MODS_SUPER_RIGHT)) {
        const char *glyph = "⌘";
        size_t n = strlen(glyph);
        if (pos + n < sizeof(out)) { memcpy(out + pos, glyph, n); pos += n; }
    }
    if (mods & (GHOSTTY_MODS_CTRL | GHOSTTY_MODS_CTRL_RIGHT)) {
        const char *glyph = "⌃";
        size_t n = strlen(glyph);
        if (pos + n < sizeof(out)) { memcpy(out + pos, glyph, n); pos += n; }
    }
    if (mods & (GHOSTTY_MODS_ALT | GHOSTTY_MODS_ALT_RIGHT)) {
        const char *glyph = "⌥";
        size_t n = strlen(glyph);
        if (pos + n < sizeof(out)) { memcpy(out + pos, glyph, n); pos += n; }
    }
    if (mods & (GHOSTTY_MODS_SHIFT | GHOSTTY_MODS_SHIFT_RIGHT)) {
        const char *glyph = "⇧";
        size_t n = strlen(glyph);
        if (pos + n < sizeof(out)) { memcpy(out + pos, glyph, n); pos += n; }
    }
    if (trigger.tag == GHOSTTY_TRIGGER_PHYSICAL) {
        const char *label = physical_key_label(trigger.key.physical);
        size_t n = strlen(label);
        if (n > 0 && pos + n < sizeof(out)) { memcpy(out + pos, label, n); pos += n; }
    } else if (trigger.tag == GHOSTTY_TRIGGER_UNICODE) {
        uint32_t cp = trigger.key.unicode;
        if (cp >= 32 && cp < 127) {
            if (pos + 1 < sizeof(out)) out[pos++] = (char)cp;
        } else if (cp > 0 && pos + 8 < sizeof(out)) {
            int n = snprintf(out + pos, sizeof(out) - pos, "U+%04X", cp);
            if (n > 0) pos += (size_t)n;
        }
    }
    out[pos] = '\0';
    return text_n(env, out, pos);
}

/* ------------------------------------------------------------------ */
/* NAPI implementation                                                 */
/* ------------------------------------------------------------------ */

static void session_file_path(char *out, size_t cap) {
    if (window_slot[0]) {
        snprintf(out, cap, "%s/ghostty-session-%s.txt", working_directory, window_slot);
    } else {
        snprintf(out, cap, "%s/ghostty-session.txt", working_directory);
    }
}

static int window_slot_number(const char *slot) {
    if (!slot || !slot[0]) return 0;
    const char *p = slot + strlen(slot);
    while (p > slot && p[-1] >= '0' && p[-1] <= '9') p--;
    if (!*p) return 0;
    int n = atoi(p);
    if (n < 1 || n > MAX_EXTRA_WINDOWS) return 0;
    return n;
}

static void window_slot_marker_path(int number, char *out, size_t cap) {
    snprintf(out, cap, "%s/window-slot-%d.pid", working_directory, number);
}

static bool window_pid_alive(int pid) {
    if (pid <= 0) return false;
    if (kill((pid_t)pid, 0) == 0) return true;
    return errno == EPERM;
}

static void write_window_slot_marker(void) {
    int number = window_slot_number(window_slot);
    if (number <= 0 || !working_directory[0]) return;
    char path[4300];
    window_slot_marker_path(number, path, sizeof(path));
    FILE *f = fopen(path, "wb");
    if (!f) return;
    fprintf(f, "%d\n", (int)getpid());
    fclose(f);
}

static void remove_window_slot_marker(void) {
    int number = window_slot_number(window_slot);
    if (number <= 0 || !working_directory[0]) return;
    char path[4300];
    window_slot_marker_path(number, path, sizeof(path));
    unlink(path);
}

static void session_hex_encode(Buf *b, const char *text) {
    if (!text || !text[0]) {
        buf_puts(b, "-");
        return;
    }
    const unsigned char *p = (const unsigned char *)text;
    while (*p) {
        buf_printf(b, "%02x", *p++);
    }
}

static int session_hex_val(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static bool session_hex_decode(const char *hex, char *out, size_t cap) {
    if (!hex || strcmp(hex, "-") == 0) {
        if (cap > 0) out[0] = '\0';
        return true;
    }
    size_t len = strlen(hex);
    if ((len & 1u) != 0 || len / 2 + 1 > cap) return false;
    size_t o = 0;
    for (size_t i = 0; i < len; i += 2) {
        int hi = session_hex_val(hex[i]);
        int lo = session_hex_val(hex[i + 1]);
        if (hi < 0 || lo < 0) return false;
        out[o++] = (char)((hi << 4) | lo);
    }
    out[o] = '\0';
    return true;
}

static void session_serialize_node(Buf *b, Node *n) {
    if (!n) {
        buf_puts(b, "L -");
        return;
    }
    if (n->kind == NODE_SPLIT) {
        buf_puts(b, n->horizontal ? "H " : "V ");
        buf_printf(b, "%.6f ", n->ratio);
        session_serialize_node(b, n->a);
        buf_puts(b, " ");
        session_serialize_node(b, n->b);
    } else {
        buf_puts(b, "L ");
        session_hex_encode(b, n->pane ? n->pane->pwd : "");
    }
}

static bool save_session_snapshot(void) {
    if (!window_save_state_enabled) return true;
    char path[4400];
    session_file_path(path, sizeof(path));
    if (tab_count <= 0 && !quick_visible) {
        unlink(path);
        return true;
    }
    Buf b;
    buf_init(&b);
    buf_puts(&b, "GSESS1\n");
    buf_printf(&b, "active=%d\n", active_tab);
    if (quick_visible) buf_puts(&b, "quick=1\n");
    for (int i = 0; i < tab_count; i++) {
        if (tabs[i].color[0] && strcmp(tabs[i].color, "none") != 0) {
            buf_printf(&b, "tabcolor=%d:%s\n", i, tabs[i].color);
        }
    }
    for (int i = 0; i < tab_count; i++) {
        Tab *tab = &tabs[i];
        if (!tab->root) continue;
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
        int active_idx = 0;
        for (int j = 0; j < count; j++) {
            if (leaves[j] == tab->active) { active_idx = j; break; }
        }
        buf_printf(&b, "tab=%d ", active_idx);
        session_serialize_node(&b, tab->root);
        buf_puts(&b, "\n");
    }
    FILE *f = fopen(path, "wb");
    if (!f) {
        buf_free(&b);
        return false;
    }
    bool ok = fwrite(b.data ? b.data : "", 1, b.len, f) == b.len;
    fclose(f);
    buf_free(&b);
    return ok;
}

typedef struct {
    const char *p;
} SessionParser;

static bool session_next_token(SessionParser *sp, char *out, size_t cap) {
    while (*sp->p == ' ' || *sp->p == '\t' || *sp->p == '\r' || *sp->p == '\n') sp->p++;
    if (!*sp->p) return false;
    size_t n = 0;
    while (*sp->p && *sp->p != ' ' && *sp->p != '\t' && *sp->p != '\r' && *sp->p != '\n') {
        if (n + 1 < cap) out[n++] = *sp->p;
        sp->p++;
    }
    out[n] = '\0';
    return true;
}

static Node *session_parse_node(SessionParser *sp) {
    char tok[64];
    if (!session_next_token(sp, tok, sizeof(tok))) return NULL;
    if (strcmp(tok, "L") == 0) {
        char hex[9000];
        if (!session_next_token(sp, hex, sizeof(hex))) return NULL;
        char cwd[4400];
        if (!session_hex_decode(hex, cwd, sizeof(cwd))) return NULL;
        Pane *pane = create_pane_for_surface_ex(NULL, GHOSTTY_SURFACE_CONTEXT_TAB,
                                                cwd[0] ? cwd : NULL);
        if (!pane) return NULL;
        Node *leaf = node_new_leaf(pane);
        if (!leaf) {
            free_pane(pane);
            return NULL;
        }
        return leaf;
    }
    if (strcmp(tok, "H") == 0 || strcmp(tok, "V") == 0) {
        char ratio_tok[64];
        if (!session_next_token(sp, ratio_tok, sizeof(ratio_tok))) return NULL;
        double ratio = strtod(ratio_tok, NULL);
        if (ratio < 0.05) ratio = 0.05;
        if (ratio > 0.95) ratio = 0.95;
        Node *split = calloc(1, sizeof(Node));
        if (!split) return NULL;
        split->kind = NODE_SPLIT;
        split->horizontal = tok[0] == 'H';
        split->ratio = ratio;
        split->a = session_parse_node(sp);
        if (!split->a) {
            free(split);
            return NULL;
        }
        split->b = session_parse_node(sp);
        if (!split->b) {
            node_free_tree(split->a);
            free(split);
            return NULL;
        }
        split->a->parent = split;
        split->b->parent = split;
        return split;
    }
    return NULL;
}

static bool consume_transfer_session_for_slot(void) {
    int number = window_slot_number(window_slot);
    if (number <= 0) return false;
    char src[4400];
    snprintf(src, sizeof(src), "%s/tab-transfer-%d.txt", working_directory, number);
    if (access(src, R_OK) != 0) return false;
    char dst[4400];
    session_file_path(dst, sizeof(dst));
    if (rename(src, dst) != 0) {
        unlink(src);
        return false;
    }
    return true;
}

static bool restore_session_from_disk(void) {
    if (!window_save_state_enabled && !restoring_transfer_session) return false;
    char path[4400];
    session_file_path(path, sizeof(path));
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return false; }
    long size = ftell(f);
    if (size <= 0 || size > 2 * 1024 * 1024) { fclose(f); return false; }
    rewind(f);
    char *data = malloc((size_t)size + 1);
    if (!data) { fclose(f); return false; }
    size_t got = fread(data, 1, (size_t)size, f);
    fclose(f);
    data[got] = '\0';

    bool ok = true;
    int desired_active = -1;
    int desired_quick_visible = 0;
    char restored_colors[MAX_TABS][16];
    memset(restored_colors, 0, sizeof(restored_colors));
    char *saveptr = NULL;
    bool first_line = true;
    quick_restore_visible = false;
    tab_count = 0;
    active_tab = -1;
    for (char *line = strtok_r(data, "\n", &saveptr); line; line = strtok_r(NULL, "\n", &saveptr)) {
        if (first_line) {
            first_line = false;
            if (strcmp(line, "GSESS1") != 0) { ok = false; break; }
            continue;
        }
        if (strncmp(line, "active=", 7) == 0) {
            desired_active = atoi(line + 7);
            continue;
        }
        if (strncmp(line, "quick=", 6) == 0) {
            desired_quick_visible = atoi(line + 6) != 0;
            continue;
        }
        if (strncmp(line, "tabcolor=", 9) == 0) {
            const char *colon = strchr(line + 9, ':');
            if (colon) {
                int idx = atoi(line + 9);
                if (idx >= 0 && idx < MAX_TABS && valid_tab_color(colon + 1)) {
                    set_string(restored_colors[idx], sizeof(restored_colors[idx]), colon + 1);
                }
            }
            continue;
        }
        if (strncmp(line, "tab=", 4) == 0 && tab_count < MAX_TABS) {
            char *endp = NULL;
            long aidx = strtol(line + 4, &endp, 10);
            if (!endp) { ok = false; break; }
            SessionParser sp = { endp };
            Node *root = session_parse_node(&sp);
            if (!root) { ok = false; break; }
            Tab *tab = &tabs[tab_count];
            memset(tab, 0, sizeof(*tab));
            tab->root = root;
            tab->progress = -1;
            Pane *leaves[MAX_LEAVES];
            int count = collect_leaves(root, leaves, MAX_LEAVES);
            if (count <= 0) { node_free_tree(root); ok = false; break; }
            if (aidx < 0 || aidx >= count) aidx = 0;
            tab->active = leaves[aidx];
            tab_count++;
        }
    }
    free(data);
    if (ok && (tab_count > 0 || desired_quick_visible)) {
        if (tab_count > 0) {
            if (desired_active < 0 || desired_active >= tab_count) desired_active = 0;
            active_tab = desired_active;
            for (int i = 0; i < tab_count; i++) {
                if (restored_colors[i][0]) {
                    set_string(tabs[i].color, sizeof(tabs[i].color), restored_colors[i]);
                }
            }
        } else {
            active_tab = -1;
        }
        quick_restore_visible = desired_quick_visible != 0;
        return true;
    }
    for (int i = 0; i < tab_count; i++) {
        node_free_tree(tabs[i].root);
        memset(&tabs[i], 0, sizeof(Tab));
    }
    tab_count = 0;
    active_tab = -1;
    return false;
}

static napi_value save_session_napi(napi_env env, napi_callback_info info) {
    (void)info;
    return text(env, save_session_snapshot() ? "" : "Unable to save session");
}

static napi_value start_session(napi_env env, napi_callback_info info) {
    (void)info;
    if (running) free_surface();
    initial_command_used = false;
    clear_undo_stacks();
    last_error[0] = '\0';

    if (access(working_directory, X_OK) != 0) {
        set_string(working_directory, sizeof(working_directory),
                   "/data/storage/el2/base/haps/entry/files");
    }
    const char host_home[] = "/storage/Users/currentUser";
    bool host_ok = access(host_home, X_OK) == 0;
    if (host_ok && access("/storage/Users/currentUser/.config", X_OK) == 0) {
        setenv("XDG_CONFIG_HOME", "/storage/Users/currentUser/.config", 1);
    }
    /* App-level HOME stays in the sandbox; the shell gets the host HOME explicitly. */
    setenv("HOME", working_directory, 1);
    write_compat_config();
    write_fontconfig();
    resolve_config_path();
    apply_configured_command();

    if (!ghostty_initialized) {
        char argv0[] = "ghostty";
        char *argv[] = { argv0, NULL };
        if (ghostty_init(1, argv) != 0) {
            return text(env, "Unable to initialize libghostty");
        }
        ghostty_initialized = true;
    }

    ghostty_config_t config = load_config_from_files();
    if (!config) return text(env, "Unable to create the libghostty config");
    if (current_config) ghostty_config_free(current_config);
    current_config = ghostty_config_clone(config);
    set_theme_from_config(config);
    if (window_inherit_font_size && inherited_window_font_points > 0.0) {
        double pts = inherited_window_font_points;
        if (pts < 8.0) pts = 8.0;
        if (pts > 80.0) pts = 80.0;
        config_font_points = (float)pts;
        base_font_px = config_font_points;
    }
    load_palette_commands(config);

    ghostty_runtime_config_s runtime;
    memset(&runtime, 0, sizeof(runtime));
    runtime.userdata = NULL;
    runtime.supports_selection_clipboard = true;
    runtime.wakeup_cb = wakeup_cb;
    runtime.action_cb = action_cb;
    runtime.read_clipboard_cb = read_clipboard_cb;
    runtime.confirm_read_clipboard_cb = confirm_read_clipboard_cb;
    runtime.write_clipboard_cb = write_clipboard_cb;
    runtime.close_surface_cb = close_surface_cb;

    app = ghostty_app_new(&runtime, config);
    ghostty_config_free(config);
    if (!app) return text(env, "Unable to create the libghostty app");
    ghostty_app_set_focus(app, true);
    ghostty_app_tick(app);

    if (access(shell_path, X_OK) != 0) {
        set_string(shell_path, sizeof(shell_path), "/system/bin/sh");
        shell_lib_path[0] = '\0';
    }
    if (shell_basename_is(shell_path, "bash")) {
        snprintf(shell_command, sizeof(shell_command), "exec %s --posix -l -i", shell_path);
    } else if (shell_basename_is(shell_path, "zsh") || shell_basename_is(shell_path, "fish")) {
        snprintf(shell_command, sizeof(shell_command), "exec %s -l -i", shell_path);
    } else if (shell_basename_equals(shell_path, "nu")) {
        snprintf(shell_command, sizeof(shell_command), "exec %s --execute 'use ghostty *'", shell_path);
    } else {
        snprintf(shell_command, sizeof(shell_command), "exec %s -i", shell_path);
    }

    if (consume_transfer_session_for_slot()) {
        restoring_transfer_session = true;
    }
    quick_restore_visible = false;
    bool restored = restore_session_from_disk();
    restoring_transfer_session = false;
    if (restored) {
        apply_focus_states();
        uint64_t rw = 0, rh = 0;
        if (renderer_surface_size(&rw, &rh) && rw > 0 && rh > 0) {
            last_surface_width = rw;
            last_surface_height = rh;
        }
        if (last_surface_width > 0 && last_surface_height > 0) {
            Tab *atab = active_tab_ptr();
            if (atab) layout_tab(atab, last_surface_width, last_surface_height, true);
            prepare_visible_surfaces(last_surface_width, last_surface_height);
            Pane *ap = focused_pane();
            if (ap && ap->surface) ghostty_surface_set_focus(ap->surface, true);
        }
        inherited_window_cwd[0] = '\0';
        inherited_window_font_points = 0.0;
        running = true;
        if (quick_restore_visible) {
            quick_restore_visible = false;
            set_quick_terminal_visible(true);
        }
        return text(env, "");
    }

    if (!initial_window_enabled && window_slot[0] == '\0') {
        running = true;
        tab_count = 0;
        active_tab = -1;
        if (quit_after_last_window_closed) {
            quit_timer_active = true;
            long long delay = quit_after_last_window_closed_delay_ms;
            if (delay < 0) delay = 0;
            quit_timer_deadline_ms = quit_timer_now_ms() + delay;
            if (delay == 0) {
                quit_timer_active = false;
                emit_quit();
            }
        }
        return text(env, "");
    }

    Pane *pane = create_pane_for_surface(NULL, GHOSTTY_SURFACE_CONTEXT_WINDOW);
    if (!pane) {
        free_surface();
        return text(env, last_error[0] ? last_error : "Unable to create the terminal surface");
    }
    Node *leaf = node_new_leaf(pane);
    if (!leaf) {
        free_pane(pane);
        free_surface();
        return text(env, "Unable to create the terminal layout");
    }
    memset(&tabs[0], 0, sizeof(Tab));
    tabs[0].root = leaf;
    tabs[0].active = pane;
    tabs[0].progress = -1;
    tab_count = 1;
    active_tab = 0;
    pane->search_total = -1;
    pane->search_selected = -1;
    apply_focus_states();
    ghostty_surface_set_focus(pane->surface, true);
    pane->focus_state = true;
    ghostty_surface_set_content_scale(pane->surface, (double)surface_content_scale(), (double)surface_content_scale());

    uint64_t w = 0, h = 0;
    if (renderer_surface_size(&w, &h) && w > 0 && h > 0) {
        last_surface_width = w;
        last_surface_height = h;
        ghostty_surface_set_size(pane->surface, (uint32_t)w, (uint32_t)h);
    } else {
        ghostty_surface_set_size(pane->surface, (uint32_t)last_surface_width, (uint32_t)last_surface_height);
    }
    ghostty_surface_refresh(pane->surface);
    inherited_window_cwd[0] = '\0';
    inherited_window_font_points = 0.0;
    running = true;
    return text(env, "");
}

static napi_value start(napi_env env, napi_callback_info info) {
    return start_session(env, info);
}

static napi_value stop(napi_env env, napi_callback_info info) {
    (void)info;
    free_surface();
    return undefined_value(env);
}

static void layout_and_size_visible(void) {
    uint64_t w = 0, h = 0;
    if (renderer_surface_size(&w, &h) && w > 0 && h > 0) {
        last_surface_width = w;
        last_surface_height = h;
    } else {
        w = last_surface_width;
        h = last_surface_height;
    }
    if (w == 0 || h == 0) return;
    prepare_visible_surfaces(w, h);
    prepare_quick_pane(w, h);
}

static napi_value frame(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "");
    drain_actions();
    check_quit_timer();
    update_quick_animation();
    layout_and_size_visible();
    ghostty_app_tick(app);
    drain_actions();
    check_quit_timer();
    layout_and_size_visible();
    apply_focus_states();
    uint64_t w = 0, h = 0;
    if (renderer_surface_size(&w, &h) && w > 0 && h > 0) {
        last_surface_width = w;
        last_surface_height = h;
    } else {
        w = last_surface_width;
        h = last_surface_height;
    }
    update_direct_egl(w, h);
    render_visible(w, h);
    return text(env, "");
}

static napi_value send_input(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *input = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &input, &len)) {
        return text(env, "Expected input text");
    }
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) {
        free(input);
        return text(env, "No active terminal. Open a new tab with +.");
    }
    if (pane->exited) {
        free(input);
        close_pane(pane);
        return text(env, "");
    }
    if (len > 0 && input[len - 1] == '\n') {
        if (len > 1) ghostty_surface_text(pane->surface, input, len - 1);
        send_named_key(pane, "enter", "", 0);
    } else if (len > 0) {
        ghostty_surface_text(pane->surface, input, len);
    }
    free(input);
    return text(env, "");
}

static napi_value send_key(napi_env env, napi_callback_info info) {
    napi_value args[3];
    size_t argc = 3;
    char *name = NULL;
    char *utf8 = NULL;
    uint32_t mods = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 3 ||
        !read_napi_string(env, args[0], &name, NULL) ||
        !read_napi_string(env, args[1], &utf8, NULL) ||
        napi_get_value_uint32(env, args[2], &mods) != napi_ok) {
        free(name);
        free(utf8);
        return text(env, "Expected a key name, UTF-8 text and modifier mask");
    }
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) {
        free(name);
        free(utf8);
        return text(env, "No active terminal. Open a new tab with +.");
    }
    if (pane->exited) {
        free(name);
        free(utf8);
        close_pane(pane);
        return text(env, "");
    }
    current_mods = mods;
    if (mouse_hide_while_typing) typing_mouse_hidden = true;
    send_named_key(pane, name, utf8, mods);
    free(name);
    free(utf8);
    return text(env, "");
}

static napi_value send_key_event(napi_env env, napi_callback_info info) {
    napi_value args[4];
    size_t argc = 4;
    char *name = NULL;
    char *utf8 = NULL;
    uint32_t mods = 0;
    int32_t action = GHOSTTY_ACTION_PRESS;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 4 ||
        !read_napi_string(env, args[0], &name, NULL) ||
        !read_napi_string(env, args[1], &utf8, NULL) ||
        napi_get_value_uint32(env, args[2], &mods) != napi_ok ||
        napi_get_value_int32(env, args[3], &action) != napi_ok) {
        free(name);
        free(utf8);
        return text(env, "Expected a key name, UTF-8 text, modifier mask and action");
    }
    if (action < GHOSTTY_ACTION_RELEASE || action > GHOSTTY_ACTION_REPEAT) {
        action = GHOSTTY_ACTION_PRESS;
    }
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) {
        free(name);
        free(utf8);
        return text(env, "No active terminal. Open a new tab with +.");
    }
    if (pane->exited) {
        free(name);
        free(utf8);
        if (action != GHOSTTY_ACTION_RELEASE) close_pane(pane);
        return text(env, "");
    }
    current_mods = mods;
    if (mouse_hide_while_typing && action != GHOSTTY_ACTION_RELEASE) {
        typing_mouse_hidden = true;
    }
    send_named_key_action(pane, name, utf8, mods, (ghostty_input_action_e)action);
    free(name);
    free(utf8);
    return text(env, "");
}

static napi_value preedit(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *input = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &input, &len)) {
        return text(env, "Expected preedit text");
    }
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_preedit(pane->surface, input, len);
    }
    free(input);
    return text(env, "");
}

static napi_value ime_point_napi(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) return text(env, "{}");
    Tab *tab = active_tab_ptr();
    if (tab && tab->root && last_surface_width > 0 && last_surface_height > 0) {
        layout_tab(tab, last_surface_width, last_surface_height, true);
    }
    double x = 0.0, y = 0.0, width = 0.0, height = 0.0;
    ghostty_surface_ime_point(pane->surface, &x, &y, &width, &height);
    Node *node = pane->node;
    double ox = node ? (double)node->rx : 0.0;
    double oy = node ? (double)node->ry : 0.0;
    double density = display_density > 0.0f ? (double)display_density : 1.0;
    char json[256];
    snprintf(json, sizeof(json),
             "{\"x\":%.1f,\"y\":%.1f,\"width\":%.1f,\"height\":%.1f}",
             (ox + x) / density, (oy + y) / density,
             width / density, height / density);
    return text(env, json);
}

static napi_value session_size(napi_env env, napi_callback_info info) {
    (void)info;
    char result[64] = "0x0";
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_size_s size = ghostty_surface_size(pane->surface);
        snprintf(result, sizeof(result), "%ux%u", size.columns, size.rows);
    }
    return text(env, result);
}

static napi_value metrics(napi_env env, napi_callback_info info) {
    (void)info;
    char result[160] = "0x0";
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_size_s size = ghostty_surface_size(pane->surface);
        snprintf(result, sizeof(result), "%ux%u · %ux%u px · cell %ux%u",
                 size.columns, size.rows, size.width_px, size.height_px,
                 size.cell_width_px, size.cell_height_px);
    }
    return text(env, result);
}

static napi_value scroll(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    int32_t delta = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_int32(env, arg, &delta) != napi_ok) {
        return text(env, "Expected a signed scroll delta");
    }
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_mouse_scroll(pane->surface, 0.0, (double)delta, 0);
    }
    return text(env, "");
}

static napi_value density(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    double value = 1.0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_double(env, arg, &value) != napi_ok || value <= 0.0) {
        return text(env, "Expected a positive display density");
    }
    display_density = (float)value;
    for (int t = 0; t < tab_count; t++) {
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tabs[t].root, leaves, MAX_LEAVES);
        for (int i = 0; i < count; i++) {
            Pane *p = leaves[i];
            if (p && p->surface) {
                ghostty_surface_set_content_scale(p->surface, value, value);
            }
        }
    }
    if (quick_pane && quick_pane->surface) {
        ghostty_surface_set_content_scale(quick_pane->surface, value, value);
    }
    return text(env, "");
}

static napi_value set_inherited_window_state(napi_env env, napi_callback_info info) {
    napi_value args[2];
    size_t argc = 2;
    char *cwd = NULL;
    size_t len = 0;
    double points = 0.0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc < 1) {
        return text(env, "Expected inherited working directory and font size");
    }
    if (!read_napi_string(env, args[0], &cwd, &len)) {
        free(cwd);
        cwd = NULL;
    }
    if (cwd && cwd[0] == '/' && strlen(cwd) < sizeof(inherited_window_cwd)) {
        set_string(inherited_window_cwd, sizeof(inherited_window_cwd), cwd);
    } else {
        inherited_window_cwd[0] = '\0';
    }
    free(cwd);
    if (argc >= 2 && napi_get_value_double(env, args[1], &points) == napi_ok &&
        points > 0.0) {
        inherited_window_font_points = points;
    } else {
        inherited_window_font_points = 0.0;
    }
    return text(env, "");
}

static napi_value set_working_directory(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *path = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &path, &len) || len == 0 || len >= sizeof(working_directory)) {
        free(path);
        return text(env, "Expected an accessible working directory");
    }
    set_string(working_directory, sizeof(working_directory), path);
    free(path);
    return text(env, "");
}

static napi_value set_shell(napi_env env, napi_callback_info info) {
    napi_value args[2];
    size_t argc = 2;
    char *sh = NULL;
    char *libs = NULL;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        !read_napi_string(env, args[0], &sh, NULL) ||
        !read_napi_string(env, args[1], &libs, NULL)) {
        free(sh);
        free(libs);
        return text(env, "Expected a shell path and library directory");
    }
    if (strlen(sh) > 0 && strlen(sh) < sizeof(shell_path) && access(sh, X_OK) == 0) {
        set_string(shell_path, sizeof(shell_path), sh);
        set_string(shell_lib_path, sizeof(shell_lib_path), libs);
    } else {
        set_string(shell_path, sizeof(shell_path), "/system/bin/sh");
        shell_lib_path[0] = '\0';
    }
    if (strstr(shell_path, "zsh") != NULL) {
        char zshrc[4200];
        const char *shell_home = "/storage/Users/currentUser";
        if (access(shell_home, X_OK) != 0) shell_home = working_directory;
        snprintf(zshrc, sizeof(zshrc), "%s/.zshrc", shell_home);
        int fd = open(zshrc, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (fd >= 0) {
            static const char defaults[] =
                "PROMPT='%# '\nHISTFILE=~/.zsh_history\n[ -f ~/.profile ] && . ~/.profile\n";
            size_t offset = 0;
            while (offset < sizeof(defaults) - 1) {
                ssize_t written = write(fd, defaults + offset, sizeof(defaults) - 1 - offset);
                if (written < 0 && errno == EINTR) continue;
                if (written <= 0) break;
                offset += (size_t)written;
            }
            close(fd);
        }
    }
    free(sh);
    free(libs);
    return text(env, "");
}

static napi_value binding_action(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *action = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &action, &len) || len == 0) {
        free(action);
        return text(env, "Expected an action name");
    }
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) {
        free(action);
        return text(env, "No active terminal");
    }
    bool ok = ghostty_surface_binding_action(pane->surface, action, len);
    free(action);
    return text(env, ok ? "" : "Action failed");
}

static napi_value new_tab(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "No active session");
    if (!create_new_tab(focused_pane(), NULL)) {
        return text(env, last_error[0] ? last_error : "Unable to create a new tab");
    }
    return text(env, "");
}

static napi_value close_tab(napi_env env, napi_callback_info info) {
    (void)info;
    if (active_tab < 0 || active_tab >= tab_count) return text(env, "No active tab");
    request_close_tab(focused_pane(), GHOSTTY_ACTION_CLOSE_TAB_MODE_THIS);
    return text(env, "");
}

static napi_value close_tab_at(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    int32_t index = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_int32(env, arg, &index) != napi_ok) {
        return text(env, "Expected a tab index");
    }
    if (index < 0 || index >= tab_count) return text(env, "No such tab");
    request_close_tab_index(index, GHOSTTY_ACTION_CLOSE_TAB_MODE_THIS);
    return text(env, "");
}

static napi_value switch_tab(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    int32_t index = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_int32(env, arg, &index) != napi_ok) {
        return text(env, "Expected a tab index");
    }
    if (index >= 0 && index < tab_count) {
        active_tab = index;
        tabs[active_tab].bell = false;
        divider_hover = 0;
        drag_handle_hover = NULL;
        reset_pane_drag();
        apply_focus_states();
    }
    return text(env, "");
}

static napi_value move_tab(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    int32_t delta = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_int32(env, arg, &delta) != napi_ok) {
        return text(env, "Expected a signed tab offset");
    }
    moveActiveTab(delta);
    return text(env, "");
}

static napi_value move_tab_to(napi_env env, napi_callback_info info) {
    napi_value args[2];
    size_t argc = 2;
    int32_t from = 0;
    int32_t to = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        napi_get_value_int32(env, args[0], &from) != napi_ok ||
        napi_get_value_int32(env, args[1], &to) != napi_ok) {
        return text(env, "Expected tab indices");
    }
    reorderTab(from, to);
    return text(env, "");
}

static napi_value split_view(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "No active session");
    if (!split_pane(focused_pane(), GHOSTTY_SPLIT_DIRECTION_RIGHT)) {
        return text(env, last_error[0] ? last_error : "Unable to split the terminal");
    }
    return text(env, "");
}

static napi_value split_pane_direction(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *dir = NULL;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &dir, NULL)) {
        free(dir);
        return text(env, "Expected a split direction");
    }
    ghostty_action_split_direction_e direction = GHOSTTY_SPLIT_DIRECTION_RIGHT;
    if (strcmp(dir, "left") == 0) direction = GHOSTTY_SPLIT_DIRECTION_LEFT;
    else if (strcmp(dir, "up") == 0) direction = GHOSTTY_SPLIT_DIRECTION_UP;
    else if (strcmp(dir, "down") == 0) direction = GHOSTTY_SPLIT_DIRECTION_DOWN;
    free(dir);
    if (!split_pane(focused_pane(), direction)) {
        return text(env, last_error[0] ? last_error : "Unable to split the terminal");
    }
    return text(env, "");
}

static napi_value close_pane_napi(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (!pane) return text(env, "No active pane");
    request_close_pane(pane);
    return text(env, "");
}

static napi_value confirm_close(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    bool allow = false;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, arg, &allow) != napi_ok) {
        return text(env, "Expected a close confirmation decision");
    }
    if (!allow) {
        reset_pending_close();
        return text(env, "");
    }
    int kind = pending_close.kind;
    int pane_id = pending_close.pane_id;
    int tab_index = pending_close.tab_index;
    int close_mode = pending_close.close_mode;
    reset_pending_close();
    switch (kind) {
        case PENDING_CLOSE_PANE: {
            Pane *pane = find_pane_by_id(pane_id);
            if (pane) close_pane(pane);
            break;
        }
        case PENDING_CLOSE_TAB:
            execute_close_tab(tab_index, close_mode);
            break;
        case PENDING_CLOSE_WINDOW:
        case PENDING_CLOSE_QUIT:
            close_all_tabs();
            emit_quit();
            break;
        default:
            break;
    }
    return text(env, "");
}

static napi_value focus_pane(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    int32_t index = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_int32(env, arg, &index) != napi_ok) {
        return text(env, "Expected a pane index");
    }
    Tab *tab = active_tab_ptr();
    if (!tab) return text(env, "No active tab");
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    if (index >= 0 && index < count) {
        tab->active = leaves[index];
        tab->bell = false;
        apply_focus_states();
    }
    return text(env, "");
}

static napi_value equalize_splits_napi(napi_env env, napi_callback_info info) {
    (void)info;
    equalizeSplits(focused_pane());
    return text(env, "");
}

static napi_value toggle_split_zoom_napi(napi_env env, napi_callback_info info) {
    (void)info;
    toggleSplitZoom(focused_pane());
    return text(env, "");
}

static napi_value state_json(napi_env env, napi_callback_info info) {
    (void)info;
    Buf b;
    buf_init(&b);
    buf_puts(&b, "{");
    buf_puts(&b, "\"tabs\":[");
    for (int i = 0; i < tab_count; i++) {
        Tab *tab = &tabs[i];
        if (i > 0) buf_puts(&b, ",");
        buf_puts(&b, "{");
        const char *title = "";
        if (tab->tab_title[0]) title = tab->tab_title;
        else if (tab->active && tab->active->title[0]) title = tab->active->title;
        else title = "Shell";
        buf_kv_str(&b, "title", title);
        buf_kv_str(&b, "pwd", tab->active ? tab->active->pwd : "");
        buf_kv_bool(&b, "bell", tab->bell);
        int progress_state = 0;
        int progress = -1;
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
        for (int j = 0; j < count; j++) {
            if (leaves[j] && leaves[j]->progress_state != 0) {
                progress_state = leaves[j]->progress_state;
                progress = leaves[j]->progress;
                break;
            }
        }
        if (progress_state == 0 && tab->active) {
            progress = tab->active->progress;
            progress_state = tab->active->progress_state;
        }
        buf_kv_int(&b, "progressState", progress_state);
        buf_kv_int(&b, "progress", progress);
        buf_kv_str(&b, "color", tab->color[0] ? tab->color : "none");
        buf_kv_int(&b, "panes", count);
        buf_kv_bool(&b, "zoomed", tab->zoomed);
        buf_puts(&b, "}");
    }
    buf_puts(&b, "]");
    buf_kv_int(&b, "activeTab", active_tab);
    buf_kv_int(&b, "tabCount", tab_count);

    Tab *atab = active_tab_ptr();
    Pane *apane = focused_pane();
    Pane *leaves[MAX_LEAVES];
    int leaf_count = atab ? collect_leaves(atab->root, leaves, MAX_LEAVES) : 0;
    int active_pane_index = 0;
    for (int i = 0; i < leaf_count; i++) {
        if (leaves[i] == apane) { active_pane_index = i; break; }
    }
    buf_kv_int(&b, "paneCount", leaf_count);
    buf_kv_int(&b, "activePane", active_pane_index);

    const char *pane_title = (apane && apane->title[0]) ? apane->title : "Shell";
    const char *tab_title = (atab && atab->tab_title[0]) ? atab->tab_title : pane_title;
    buf_kv_str(&b, "paneTitle", pane_title);
    buf_kv_str(&b, "tabTitle", tab_title);
    buf_kv_str(&b, "windowTitle", effective_window_title());
    buf_kv_str(&b, "pwd", apane ? apane->pwd : "");
    buf_kv_str(&b, "hoverUrl", apane ? apane->hover_url : "");
    buf_kv_str(&b, "background", theme_bg_hex);
    buf_kv_str(&b, "foreground", theme_fg_hex);
    buf_kv_str(&b, "configPath", config_file_path);
    buf_kv_int(&b, "configErrorCount", config_errors_count);
    buf_kv_str(&b, "configErrors", config_errors_text);
    bool search_active = apane && apane->search_active;
    long long search_total = apane ? apane->search_total : -1;
    long long search_selected = apane ? apane->search_selected : -1;
    buf_puts(&b, ",\"search\":{");
    buf_kv_bool(&b, "active", search_active);
    buf_kv_str(&b, "needle", apane ? apane->search_needle : "");
    buf_kv_int(&b, "total", search_total);
    buf_kv_int(&b, "selected", search_selected);
    buf_puts(&b, "}");

    uint64_t sb_total = apane ? apane->sb_total : 0;
    uint64_t sb_offset = apane ? apane->sb_offset : 0;
    uint64_t sb_len = apane ? apane->sb_len : 0;
    buf_puts(&b, ",\"scrollbar\":{");
    buf_kv_int(&b, "total", (long long)sb_total);
    buf_kv_int(&b, "offset", (long long)sb_offset);
    buf_kv_int(&b, "len", (long long)sb_len);
    buf_puts(&b, "}");

    buf_puts(&b, ",\"cells\":{");
    uint32_t cols = 0, rows = 0, width_px = 0, height_px = 0, cell_w = 0, cell_h = 0;
    if (apane && apane->surface) {
        ghostty_surface_size_s sz = ghostty_surface_size(apane->surface);
        cols = sz.columns; rows = sz.rows;
        width_px = sz.width_px; height_px = sz.height_px;
        cell_w = sz.cell_width_px; cell_h = sz.cell_height_px;
    }
    buf_kv_int(&b, "columns", cols);
    buf_kv_int(&b, "rows", rows);
    buf_kv_int(&b, "width", width_px);
    buf_kv_int(&b, "height", height_px);
    buf_kv_int(&b, "cellWidth", cell_w);
    buf_kv_int(&b, "cellHeight", cell_h);
    buf_puts(&b, "}");

    buf_kv_bool(&b, "hasSelection", apane && apane->surface ? ghostty_surface_has_selection(apane->surface) : false);
    buf_kv_bool(&b, "readonly", apane ? apane->readonly : false);
    buf_kv_bool(&b, "exited", apane ? apane->exited : false);
    buf_kv_int(&b, "exitCode", apane ? (long long)apane->exit_code : 0);
    buf_kv_int(&b, "exitRuntimeMs", apane ? (long long)apane->exit_runtime_ms : 0);
    int effective_mouse_shape = apane ? apane->mouse_shape : 0;
    if (drag_dragging) {
        effective_mouse_shape = 16;
    } else if (drag_pane || drag_handle_hover) {
        effective_mouse_shape = 15;
    }
    buf_kv_int(&b, "mouseShape", effective_mouse_shape);
    buf_kv_int(&b, "dividerHover", divider_hover);
    buf_kv_bool(&b, "mouseHidden", (apane && apane->mouse_hidden) || typing_mouse_hidden);
    buf_kv_int(&b, "fontPoints", (long long)(config_font_points * 100.0f));
    buf_kv_int(&b, "initialWidth", (long long)initial_window_width);
    buf_kv_int(&b, "initialHeight", (long long)initial_window_height);
    buf_kv_int(&b, "minWindowWidth", (long long)min_window_width);
    buf_kv_int(&b, "minWindowHeight", (long long)min_window_height);
    buf_kv_bool(&b, "hasWindowPosition", has_window_pos);
    buf_kv_int(&b, "windowPosX", (long long)window_pos_x);
    buf_kv_int(&b, "windowPosY", (long long)window_pos_y);
    buf_kv_bool(&b, "inheritWindowCwd", window_inherit_cwd);
    buf_kv_bool(&b, "inheritWindowFontSize", window_inherit_font_size);
    buf_kv_bool(&b, "windowDecorationsVisible", window_decorations_config);
    buf_kv_str(&b, "rightClickAction", right_click_action);
    buf_kv_str(&b, "middleClickAction", middle_click_action);
    buf_kv_bool(&b, "mouseHideWhileTyping", mouse_hide_while_typing);
    buf_kv_str(&b, "bellAudioPath", bell_audio_path);
    buf_kv_double(&b, "bellAudioVolume", bell_audio_volume);
    buf_kv_str(&b, "configuredCommand", configured_command);
    buf_kv_str(&b, "configuredInitialCommand", configured_initial_command);
    buf_kv_str(&b, "configuredWorkingDirectory", configured_working_directory);
    buf_kv_int(&b, "undoTimeoutMs", undo_timeout_ms);
    purge_expired_snapshots();
    buf_kv_bool(&b, "undoAvailable", undo_stack_count > 0);
    buf_kv_bool(&b, "redoAvailable", redo_stack_count > 0);
    buf_kv_bool(&b, "quickTerminalAutohide", quick_autohide);
    buf_kv_double(&b, "quickTerminalAnimationDuration", quick_animation_duration);
    buf_kv_str(&b, "windowTheme", window_theme_mode);
    buf_kv_str(&b, "windowTitlebarBackground", window_titlebar_bg);
    buf_kv_str(&b, "windowTitlebarForeground", window_titlebar_fg);
    buf_kv_str(&b, "windowShowTabBar", window_show_tab_bar_mode);
    buf_kv_str(&b, "gtkTitlebarStyle", gtk_titlebar_style_mode);
    buf_kv_str(&b, "windowColorspace", window_colorspace_mode);
    buf_kv_bool(&b, "windowStepResize", window_step_resize);
    buf_kv_bool(&b, "initialWindow", initial_window_enabled);
    buf_kv_bool(&b, "quitAfterLastWindowClosed", quit_after_last_window_closed);
    buf_kv_int(&b, "quitAfterLastWindowClosedDelayMs", quit_after_last_window_closed_delay_ms);
    buf_kv_str(&b, "quickTerminalScreen", quick_screen_mode);
    buf_kv_bool(&b, "focusFollowsMouse", focus_follows_mouse);
    buf_kv_str(&b, "windowTitleFontFamily", window_title_font_family);
    const char *notify_mode_name = notify_command_finish_mode == 2 ? "always" :
                                   notify_command_finish_mode == 1 ? "unfocused" : "never";
    buf_kv_str(&b, "notifyOnCommandFinish", notify_mode_name);
    buf_kv_bool(&b, "notifyOnCommandFinishBell", notify_command_finish_bell);
    buf_kv_bool(&b, "notifyOnCommandFinishNotify", notify_command_finish_notify);
    buf_kv_int(&b, "notifyOnCommandFinishAfterMs", notify_command_finish_after_ms);
    buf_kv_str(&b, "macosWindowButtons", macos_window_buttons);
    buf_kv_str(&b, "macosTitlebarStyle", macos_titlebar_style);
    buf_kv_str(&b, "macosTitlebarProxyIcon", macos_titlebar_proxy_icon);
    buf_kv_bool(&b, "macosWindowShadow", macos_window_shadow);
    buf_kv_str(&b, "macosNonNativeFullscreen", macos_non_native_fullscreen);
    buf_kv_bool(&b, "windowVsync", window_vsync_config);
    buf_kv_str(&b, "macosOptionAsAlt", macos_option_as_alt);
    buf_kv_str(&b, "quickTerminalSpaceBehavior", quick_space_behavior);
    buf_kv_bool(&b, "macosSecureInputIndication", macos_secure_input_indication);
    buf_kv_bool(&b, "macosAutoSecureInput", macos_auto_secure_input);
    buf_kv_bool(&b, "secureInput", secure_input_enabled);
    buf_kv_bool(&b, "floatOnTop", float_on_top);
    buf_kv_double(&b, "backgroundOpacity", background_opacity_config);
    buf_puts(&b, ",\"resizeOverlay\":[");
    if (drag_split && atab && !atab->zoomed) {
        Pane *overlay_leaves[MAX_LEAVES];
        int overlay_count = collect_leaves(drag_split, overlay_leaves, MAX_LEAVES);
        bool first_overlay = true;
        double density = display_density > 0.0f ? display_density : 1.0;
        for (int i = 0; i < overlay_count; i++) {
            Pane *p = overlay_leaves[i];
            if (!p || !p->surface || !p->node) continue;
            Node *n = p->node;
            if (n->rw == 0 || n->rh == 0) continue;
            ghostty_surface_size_s sz = ghostty_surface_size(p->surface);
            if (sz.columns == 0 || sz.rows == 0) continue;
            if (!first_overlay) buf_puts(&b, ",");
            first_overlay = false;
            buf_puts(&b, "{");
            buf_kv_int(&b, "columns", sz.columns);
            buf_kv_int(&b, "rows", sz.rows);
            buf_kv_int(&b, "x", (long long)lround((double)n->rx / density));
            buf_kv_int(&b, "y", (long long)lround((double)n->ry / density));
            buf_kv_int(&b, "width", (long long)lround((double)n->rw / density));
            buf_kv_int(&b, "height", (long long)lround((double)n->rh / density));
            buf_puts(&b, "}");
        }
    }
    buf_puts(&b, "]");
    buf_puts(&b, "}");
    napi_value result = text_n(env, b.data ? b.data : "{}", b.len);
    buf_free(&b);
    return result;
}

static napi_value poll_events(napi_env env, napi_callback_info info) {
    (void)info;
    Buf b;
    buf_init(&b);
    buf_puts(&b, "[");
    if (event_buf.data && event_buf.len > 0) buf_append(&b, event_buf.data, event_buf.len);
    buf_puts(&b, "]");
    napi_value result = text_n(env, b.data, b.len);
    buf_free(&b);
    if (event_buf.data) event_buf.len = 0;
    has_events = false;
    return result;
}

static napi_value confirm_clipboard(napi_env env, napi_callback_info info) {
    napi_value args[3];
    size_t argc = 3;
    int32_t id = 0;
    bool allow = false;
    bool remember = false;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc < 2 ||
        napi_get_value_int32(env, args[0], &id) != napi_ok ||
        napi_get_value_bool(env, args[1], &allow) != napi_ok) {
        return text(env, "Expected clipboard id and decision");
    }
    if (argc >= 3 && napi_get_value_bool(env, args[2], &remember) != napi_ok) {
        remember = false;
    }
    for (int i = 0; i < MAX_PENDING_CLIPBOARD; i++) {
        PendingClipboard *p = &pending_clipboard[i];
        if (!p->used || p->id != id) continue;
        if (p->is_write) {
            if (allow) {
                if (p->contents && p->contents_len > 0) {
                    clipboard_write_contents(p->contents, p->contents_len);
                } else if (p->data) {
                    clipboard_write_rich(p->data, p->len, p->html, p->html_len);
                }
            }
        } else if (p->is_read) {
            Pane *pane = find_pane_by_id(p->pane_id);
            if (pane && pane->surface && pane->surface == p->surface) {
                if (allow && p->data) {
                    ghostty_clipboard_content_s content = {
                        .mime = p->mime ? p->mime : "text/plain",
                        .data = p->data,
                        .len = p->len,
                    };
                    ghostty_clipboard_complete_s complete;
                    memset(&complete, 0, sizeof(complete));
                    complete.contents = &content;
                    complete.contents_len = 1;
                    complete.confirmed = true;
                    complete.remember = remember && p->can_remember;
                    ghostty_surface_complete_clipboard_request(pane->surface, &complete, p->state);
                } else {
                    ghostty_surface_deny_clipboard_request(pane->surface, p->state);
                }
            }
        }
        free_pending_clipboard(p);
        break;
    }
    return text(env, "");
}

static void trigger_clipboard_action(Pane *pane, const char *action) {
    if (!pane || !pane->surface || !action) return;
    ghostty_surface_binding_action(pane->surface, action, strlen(action));
}

static void handle_unhandled_mouse_click(Pane *pane, int button, bool press,
                                         bool handled, double x_px, double y_px) {
    if (!press || handled || !pane || !pane->surface) return;
    if (button == 2) {
        if (strcmp(right_click_action, "paste") == 0) {
            trigger_clipboard_action(pane, "paste_from_clipboard");
        } else if (strcmp(right_click_action, "copy") == 0) {
            trigger_clipboard_action(pane, "copy_to_clipboard:mixed");
        } else if (strcmp(right_click_action, "copy-or-paste") == 0) {
            if (ghostty_surface_has_selection(pane->surface)) {
                trigger_clipboard_action(pane, "copy_to_clipboard:mixed");
            } else {
                trigger_clipboard_action(pane, "paste_from_clipboard");
            }
        } else if (strcmp(right_click_action, "ignore") == 0) {
            return;
        } else {
            double vx = display_density > 0.0f ? x_px / display_density : x_px;
            double vy = display_density > 0.0f ? y_px / display_density : y_px;
            event_start("context-menu");
            event_int("x", (long long)vx);
            event_int("y", (long long)vy);
            event_end();
        }
    } else if (button == 3) {
        if (strcmp(middle_click_action, "clipboard-paste") == 0) {
            trigger_clipboard_action(pane, "paste_from_clipboard");
        }
    }
}

static void pointer_move_px(double x_px, double y_px, uint32_t mods) {
    typing_mouse_hidden = false;
    if (x_px < 0.0) x_px = 0.0;
    if (y_px < 0.0) y_px = 0.0;
    uint64_t px = (uint64_t)x_px;
    uint64_t py = (uint64_t)y_px;
    if (quick_visible && quick_pane && quick_pane->surface && quick_pane->node) {
        Node *qn = quick_pane->node;
        divider_hover = 0;
        if (px >= qn->rx && px < qn->rx + qn->rw && py >= qn->ry && py < qn->ry + qn->rh) {
            ghostty_surface_mouse_pos(quick_pane->surface,
                                      (double)(px - qn->rx), (double)(py - qn->ry), (int)mods);
        }
        return;
    }
    if (drag_pane) {
        if (drag_pane->closing) {
            reset_pane_drag();
            return;
        }
        double dx = x_px - drag_start_x;
        double dy = y_px - drag_start_y;
        if (!drag_dragging && dx * dx + dy * dy > 36.0) drag_dragging = true;
        if (drag_dragging) {
            Tab *drag_tab = tab_for_pane(drag_pane);
            if (drag_tab && last_surface_width > 0 && last_surface_height > 0) {
                update_pane_drag_target(drag_tab, px, py);
            } else {
                drag_drop_target = NULL;
                drag_drop_dir = -1;
            }
        }
        divider_hover = 0;
        return;
    }
    if (drag_split) {
        double ratio;
        if (drag_split->horizontal) {
            uint64_t rx = px > drag_split->rx ? px - drag_split->rx : 0;
            ratio = drag_split->rw ? (double)rx / (double)drag_split->rw : 0.5;
        } else {
            uint64_t ry = py > drag_split->ry ? py - drag_split->ry : 0;
            ratio = drag_split->rh ? (double)ry / (double)drag_split->rh : 0.5;
        }
        if (ratio < 0.05) ratio = 0.05;
        if (ratio > 0.95) ratio = 0.95;
        drag_split->ratio = ratio;
        divider_hover = drag_split->horizontal ? 1 : 2;
        return;
    }
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root) return;
    if (last_surface_width == 0 || last_surface_height == 0) return;
    layout_tab(tab, last_surface_width, last_surface_height, true);
    if (!tab->zoomed && tab->root->kind == NODE_SPLIT) {
        bool on_horizontal = true;
        if (find_divider_at(tab->root, px, py, &on_horizontal)) {
            divider_hover = on_horizontal ? 1 : 2;
            return;
        }
    }
    drag_handle_hover = find_pane_drag_handle(tab, px, py);
    divider_hover = 0;
    Pane *pane = pane_at_pixel(px, py);
    if (!pane && tab->active) pane = tab->active;
    if (focus_follows_mouse && pane && pane != tab->active && !drag_handle_hover) {
        tab->active = pane;
        tab->bell = false;
        apply_focus_states();
    }
    if (pane && pane->surface && pane->node) {
        double lx = (double)(px > pane->node->rx ? px - pane->node->rx : 0);
        double ly = (double)(py > pane->node->ry ? py - pane->node->ry : 0);
        ghostty_surface_mouse_pos(pane->surface, lx, ly, (int)mods);
    }
}

static void pointer_button_px(double x_px, double y_px, int button, int action, uint32_t mods) {
    typing_mouse_hidden = false;
    if (!running || !app) return;
    if (x_px < 0.0) x_px = 0.0;
    if (y_px < 0.0) y_px = 0.0;
    uint64_t px = (uint64_t)x_px;
    uint64_t py = (uint64_t)y_px;
    bool press = action != 0;
    if (quick_visible && quick_pane && quick_pane->surface && quick_pane->node) {
        Node *qn = quick_pane->node;
        bool inside = px >= qn->rx && px < qn->rx + qn->rw &&
                      py >= qn->ry && py < qn->ry + qn->rh;
        if (!inside) {
            if (button == 1 && press) toggle_quick_terminal_state();
            return;
        }
        ghostty_input_mouse_state_e qstate = press ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE;
        ghostty_input_mouse_button_e qbutton = GHOSTTY_MOUSE_LEFT;
        if (button == 2) qbutton = GHOSTTY_MOUSE_RIGHT;
        else if (button == 3) qbutton = GHOSTTY_MOUSE_MIDDLE;
        else if (button == 4) qbutton = GHOSTTY_MOUSE_FOUR;
        else if (button == 5) qbutton = GHOSTTY_MOUSE_FIVE;
        ghostty_surface_mouse_pos(quick_pane->surface,
                                  (double)(px - qn->rx), (double)(py - qn->ry), (int)mods);
        bool handled = ghostty_surface_mouse_button(quick_pane->surface, qstate, qbutton, (int)mods);
        handle_unhandled_mouse_click(quick_pane, button, press, handled, x_px, y_px);
        return;
    }
    if (drag_pane) {
        if (!press) {
            if (drag_dragging && drag_drop_target && drag_drop_target != drag_pane && drag_drop_dir >= 0) {
                Tab *drag_tab = tab_for_pane(drag_pane);
                move_pane_between(drag_tab, drag_pane, drag_drop_target, drag_drop_dir);
            }
            reset_pane_drag();
        }
        return;
    }
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root) return;
    if (last_surface_width == 0 || last_surface_height == 0) return;
    layout_tab(tab, last_surface_width, last_surface_height, true);
    if (button == 1 && press && !quick_visible) {
        Pane *handle_pane = find_pane_drag_handle(tab, px, py);
        if (handle_pane) {
            drag_pane = handle_pane;
            drag_start_x = x_px;
            drag_start_y = y_px;
            drag_dragging = false;
            drag_drop_target = NULL;
            drag_drop_dir = -1;
            drag_handle_hover = handle_pane;
            return;
        }
    }
    ghostty_input_mouse_state_e state = press ? GHOSTTY_MOUSE_PRESS : GHOSTTY_MOUSE_RELEASE;
    ghostty_input_mouse_button_e gbutton = GHOSTTY_MOUSE_LEFT;
    if (button == 2) gbutton = GHOSTTY_MOUSE_RIGHT;
    else if (button == 3) gbutton = GHOSTTY_MOUSE_MIDDLE;
    else if (button == 4) gbutton = GHOSTTY_MOUSE_FOUR;
    else if (button == 5) gbutton = GHOSTTY_MOUSE_FIVE;

    if (button == 1 && press && !tab->zoomed) {
        bool horizontal = true;
        Node *split = find_divider_at(tab->root, px, py, &horizontal);
        if (split) {
            drag_split = split;
            divider_hover = horizontal ? 1 : 2;
            return;
        }
    }
    if (drag_split) {
        if (!press) drag_split = NULL;
        return;
    }

    Pane *pane = pane_at_pixel(px, py);
    if (!pane && tab->active) pane = tab->active;
    if (!pane || !pane->surface || !pane->node) return;
    if (press && pane != tab->active) {
        tab->active = pane;
        tab->bell = false;
        apply_focus_states();
    }
    double lx = (double)(px > pane->node->rx ? px - pane->node->rx : 0);
    double ly = (double)(py > pane->node->ry ? py - pane->node->ry : 0);
    ghostty_surface_mouse_pos(pane->surface, lx, ly, (int)mods);
    bool handled = ghostty_surface_mouse_button(pane->surface, state, gbutton, (int)mods);
    handle_unhandled_mouse_click(pane, button, press, handled, x_px, y_px);
}

static double pinch_last_scale = 1.0;

static void apply_font_points_to_surfaces(double points) {
    if (points < 8.0) points = 8.0;
    if (points > 80.0) points = 80.0;
    config_font_points = (float)points;
    base_font_px = config_font_points;
    char action[64];
    snprintf(action, sizeof(action), "set_font_size:%.2f", config_font_points);
    for (int t = 0; t < tab_count; t++) {
        Pane *leaves[MAX_LEAVES];
        int count = collect_leaves(tabs[t].root, leaves, MAX_LEAVES);
        for (int i = 0; i < count; i++) {
            Pane *p = leaves[i];
            if (p && p->surface) {
                ghostty_surface_binding_action(p->surface, action, strlen(action));
            }
        }
    }
    if (quick_pane && quick_pane->surface) {
        ghostty_surface_binding_action(quick_pane->surface, action, strlen(action));
    }
}

void terminal_platform_pointer_pinch(double x_px, double y_px, double scale, int action) {
    (void)x_px;
    (void)y_px;
    if (!running || !app) return;
    if (action == 1) {
        pinch_last_scale = 1.0;
    } else if (action == 3 || action == 4) {
        pinch_last_scale = 1.0;
        return;
    }
    if (!(scale > 0.0)) return;
    if (!(pinch_last_scale > 0.0)) pinch_last_scale = 1.0;
    double ratio = scale / pinch_last_scale;
    pinch_last_scale = scale;
    if (ratio > 2.0) ratio = 2.0;
    if (ratio < 0.5) ratio = 0.5;
    if (fabs(ratio - 1.0) < 0.0005) return;
    apply_font_points_to_surfaces((double)config_font_points * ratio);
}

static void pointer_scroll_px(double x_px, double y_px, double dx, double dy, uint32_t mods) {
    typing_mouse_hidden = false;
    if (x_px < 0.0) x_px = 0.0;
    if (y_px < 0.0) y_px = 0.0;
    uint64_t px = (uint64_t)x_px;
    uint64_t py = (uint64_t)y_px;
    if (quick_visible && quick_pane && quick_pane->surface && quick_pane->node) {
        Node *qn = quick_pane->node;
        if (px >= qn->rx && px < qn->rx + qn->rw && py >= qn->ry && py < qn->ry + qn->rh) {
            ghostty_surface_mouse_pos(quick_pane->surface,
                                      (double)(px - qn->rx), (double)(py - qn->ry), (int)mods);
            ghostty_surface_mouse_scroll(quick_pane->surface, dx, dy, 0);
        }
        return;
    }
    Tab *tab = active_tab_ptr();
    if (!tab || !tab->root || last_surface_width == 0 || last_surface_height == 0) return;
    layout_tab(tab, last_surface_width, last_surface_height, true);
    Pane *pane = pane_at_pixel(px, py);
    if (!pane) pane = tab->active;
    if (pane && pane->surface && pane->node) {
        double lx = (double)(px > pane->node->rx ? px - pane->node->rx : 0);
        double ly = (double)(py > pane->node->ry ? py - pane->node->ry : 0);
        ghostty_surface_mouse_pos(pane->surface, lx, ly, (int)mods);
        ghostty_surface_mouse_scroll(pane->surface, dx, dy, 0);
    }
}

/* Native XComponent pointer callbacks from renderer.cpp. Coordinates are pixels. */
void terminal_platform_pointer_move(double x_px, double y_px, int mods) {
    uint32_t m = mods < 0 ? current_mods : (uint32_t)mods;
    pointer_move_px(x_px, y_px, m);
}

void terminal_platform_pointer_button(double x_px, double y_px, int button, int action, int mods) {
    uint32_t m = mods < 0 ? current_mods : (uint32_t)mods;
    pointer_button_px(x_px, y_px, button, action, m);
}

void terminal_platform_pointer_scroll(double x_px, double y_px, double dx, double dy, int mods) {
    uint32_t m = mods < 0 ? current_mods : (uint32_t)mods;
    pointer_scroll_px(x_px, y_px, dx, dy, m);
}

void terminal_platform_hover(bool is_hover) {
    if (!is_hover && !drag_split) divider_hover = 0;
    if (!is_hover && !drag_pane) drag_handle_hover = NULL;
}

void terminal_platform_context_menu(double x_px, double y_px) {
    double vx = display_density > 0.0f ? x_px / display_density : x_px;
    double vy = display_density > 0.0f ? y_px / display_density : y_px;
    event_start("context-menu");
    event_int("x", (long long)vx);
    event_int("y", (long long)vy);
    event_end();
}

static napi_value pointer_move(napi_env env, napi_callback_info info) {
    napi_value args[3];
    size_t argc = 3;
    double x = 0.0, y = 0.0;
    uint32_t mods = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 3 ||
        napi_get_value_double(env, args[0], &x) != napi_ok ||
        napi_get_value_double(env, args[1], &y) != napi_ok ||
        napi_get_value_uint32(env, args[2], &mods) != napi_ok) {
        return text(env, "Expected pointer coordinates and modifiers");
    }
    pointer_move_px(x * display_density, y * display_density, mods);
    return text(env, "");
}

static napi_value pointer_button(napi_env env, napi_callback_info info) {
    napi_value args[5];
    size_t argc = 5;
    double x = 0.0, y = 0.0;
    int32_t button = 1;
    int32_t action = 0;
    uint32_t mods = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 5 ||
        napi_get_value_double(env, args[0], &x) != napi_ok ||
        napi_get_value_double(env, args[1], &y) != napi_ok ||
        napi_get_value_int32(env, args[2], &button) != napi_ok ||
        napi_get_value_int32(env, args[3], &action) != napi_ok ||
        napi_get_value_uint32(env, args[4], &mods) != napi_ok) {
        return text(env, "Expected pointer button event");
    }
    pointer_button_px(x * display_density, y * display_density, button, action, mods);
    return text(env, "");
}

static napi_value pointer_scroll(napi_env env, napi_callback_info info) {
    napi_value args[5];
    size_t argc = 5;
    double x = 0.0, y = 0.0, dx = 0.0, dy = 0.0;
    uint32_t mods = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 5 ||
        napi_get_value_double(env, args[0], &x) != napi_ok ||
        napi_get_value_double(env, args[1], &y) != napi_ok ||
        napi_get_value_double(env, args[2], &dx) != napi_ok ||
        napi_get_value_double(env, args[3], &dy) != napi_ok ||
        napi_get_value_uint32(env, args[4], &mods) != napi_ok) {
        return text(env, "Expected pointer scroll event");
    }
    pointer_scroll_px(x * display_density, y * display_density, dx, dy, mods);
    return text(env, "");
}

static napi_value set_modifiers(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    uint32_t mods = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) == napi_ok && argc == 1 &&
        napi_get_value_uint32(env, arg, &mods) == napi_ok) {
        current_mods = mods;
    }
    return text(env, "");
}

static napi_value resize(napi_env env, napi_callback_info info) {
    (void)info;
    return text(env, "");
}

static napi_value reload_config_napi(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "No active session");
    reload_config_for_pane(focused_pane());
    return text(env, "");
}

static napi_value config_path_napi(napi_env env, napi_callback_info info) {
    (void)info;
    return text(env, config_file_path);
}

static napi_value toggle_secure_input_napi(napi_env env, napi_callback_info info) {
    (void)info;
    secure_input_enabled = !secure_input_enabled;
    event_start("secure-input");
    event_bool("enabled", secure_input_enabled);
    event_end();
    return text(env, "");
}

static napi_value set_tab_color_napi(napi_env env, napi_callback_info info) {
    napi_value args[2];
    size_t argc = 2;
    int32_t index = -1;
    char *color = NULL;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc != 2 ||
        napi_get_value_int32(env, args[0], &index) != napi_ok ||
        !read_napi_string(env, args[1], &color, NULL)) {
        free(color);
        return text(env, "Expected a tab index and color name");
    }
    if (index < 0) index = active_tab;
    if (index < 0 || index >= tab_count || !valid_tab_color(color)) {
        free(color);
        return text(env, "Expected a tab index and color name");
    }
    set_string(tabs[index].color, sizeof(tabs[index].color), color);
    free(color);
    return text(env, "");
}

static napi_value copy_text_napi(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *content = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &content, &len)) {
        free(content);
        return text(env, "Expected text to copy");
    }
    bool ok = clipboard_write_plain(content ? content : "", len);
    free(content);
    return text(env, ok ? "" : "Unable to update the system clipboard");
}

static napi_value copy_selection(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) return text(env, "No active terminal");
    if (!ghostty_surface_has_selection(pane->surface)) return text(env, "No active selection");
    ghostty_text_s selection;
    memset(&selection, 0, sizeof(selection));
    if (!ghostty_surface_read_selection(pane->surface, &selection)) {
        return text(env, "Unable to read the selection");
    }
    bool ok = clipboard_write_plain(selection.text, selection.text_len);
    ghostty_surface_free_text(pane->surface, &selection);
    return text(env, ok ? "" : "Unable to update the system clipboard");
}

static napi_value paste_text(napi_env env, napi_callback_info info) {
    napi_value args[2];
    size_t argc = 2;
    char *content = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, args, NULL, NULL) != napi_ok || argc < 1 || argc > 2 ||
        !read_napi_string(env, args[0], &content, &len)) {
        free(content);
        return text(env, "Expected paste text");
    }
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) {
        free(content);
        return text(env, "No active terminal");
    }
    ghostty_surface_paste_text(pane->surface, content, len);
    free(content);
    return text(env, "");
}

static napi_value paste_clipboard(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) return text(env, "No active terminal");
    size_t len = 0;
    char *content = clipboard_read_text(&len);
    if (!content) return text(env, "The system clipboard has no plain text");
    ghostty_surface_paste_text(pane->surface, content, len);
    free(content);
    return text(env, "");
}

static napi_value read_screen_text(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (!pane || !pane->surface) return text_n(env, "", 0);
    const ghostty_selection_s selection = {
        .top_left = { .tag = GHOSTTY_POINT_VIEWPORT, .coord = GHOSTTY_POINT_COORD_TOP_LEFT },
        .bottom_right = { .tag = GHOSTTY_POINT_VIEWPORT, .coord = GHOSTTY_POINT_COORD_BOTTOM_RIGHT },
        .rectangle = false,
    };
    ghostty_text_s result;
    memset(&result, 0, sizeof(result));
    if (!ghostty_surface_read_text(pane->surface, selection, &result)) {
        return text_n(env, "", 0);
    }
    napi_value value = text_n(env, result.text ? result.text : "", result.text ? result.text_len : 0);
    ghostty_surface_free_text(pane->surface, &result);
    return value;
}

static napi_value screen_text(napi_env env, napi_callback_info info) {
    return read_screen_text(env, info);
}

static napi_value select_all(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_binding_action(pane->surface, "select_all", strlen("select_all"));
    }
    return text(env, "");
}

static napi_value run_search(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *needle = NULL;
    size_t len = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &needle, &len)) {
        free(needle);
        return text(env, "Expected search text");
    }
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        char *action = malloc(len + 16);
        if (action) {
            snprintf(action, len + 16, "search:%s", needle);
            ghostty_surface_binding_action(pane->surface, action, strlen(action));
            free(action);
        }
        set_string(pane->search_needle, sizeof(pane->search_needle), needle);
    }
    free(needle);
    return text(env, "");
}

static napi_value navigate_search(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    bool forward = true;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, arg, &forward) != napi_ok) {
        return text(env, "Expected search direction");
    }
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        const char *action = forward ? "navigate_search:next" : "navigate_search:previous";
        ghostty_surface_binding_action(pane->surface, action, strlen(action));
    }
    return text(env, "");
}

static napi_value end_search(napi_env env, napi_callback_info info) {
    (void)info;
    Pane *pane = focused_pane();
    if (pane && pane->surface) {
        ghostty_surface_binding_action(pane->surface, "end_search", strlen("end_search"));
    }
    return text(env, "");
}

static napi_value set_window_slot(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *slot = NULL;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &slot, NULL) || !slot || !slot[0] || strlen(slot) >= sizeof(window_slot)) {
        free(slot);
        return text(env, "Expected a window slot name");
    }
    char cleaned[sizeof(window_slot)];
    size_t j = 0;
    for (size_t i = 0; slot[i] && j + 1 < sizeof(cleaned); i++) {
        unsigned char c = (unsigned char)slot[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
            (c >= '0' && c <= '9') || c == '_' || c == '-') {
            cleaned[j++] = (char)c;
        }
    }
    cleaned[j] = '\0';
    free(slot);
    if (cleaned[0] == '\0') return text(env, "Expected a window slot name");
    set_string(window_slot, sizeof(window_slot), cleaned);
    write_window_slot_marker();
    return text(env, "");
}

static napi_value clear_window_slot(napi_env env, napi_callback_info info) {
    (void)info;
    remove_window_slot_marker();
    window_slot[0] = '\0';
    return text(env, "");
}

static long long monotonic_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000ll + ts.tv_nsec / 1000000ll;
}

static napi_value next_window_slot(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "");
    long long now = monotonic_now_ms();
    for (int number = 1; number <= MAX_EXTRA_WINDOWS; number++) {
        if (window_slot_reserved_ms[number] > now) continue;
        char path[4300];
        window_slot_marker_path(number, path, sizeof(path));
        FILE *f = fopen(path, "rb");
        int pid = 0;
        if (f) {
            if (fscanf(f, "%d", &pid) != 1) pid = 0;
            fclose(f);
        }
        if (window_pid_alive(pid)) continue;
        if (pid >= 0) unlink(path);
        window_slot_reserved_ms[number] = now + 5000;
        char ability[32];
        snprintf(ability, sizeof(ability), "WindowAbility%d", number);
        return text(env, ability);
    }
    return text(env, "");
}

static napi_value hide_quick_terminal_napi(napi_env env, napi_callback_info info) {
    (void)info;
    if (quick_visible) set_quick_terminal_visible(false);
    return text(env, "");
}

static bool window_slot_pid_active(int number) {
    if (number <= 0 || number > MAX_EXTRA_WINDOWS) return false;
    char path[4400];
    window_slot_marker_path(number, path, sizeof(path));
    FILE *f = fopen(path, "rb");
    int pid = 0;
    if (f) {
        if (fscanf(f, "%d", &pid) != 1) pid = 0;
        fclose(f);
    }
    return window_pid_alive(pid);
}

static napi_value next_window_ability(napi_env env, napi_callback_info info) {
    (void)info;
    int current = window_slot_number(window_slot);
    if (current <= 0) {
        for (int number = 1; number <= MAX_EXTRA_WINDOWS; number++) {
            if (window_slot_pid_active(number)) {
                char ability[32];
                snprintf(ability, sizeof(ability), "WindowAbility%d", number);
                return text(env, ability);
            }
        }
        return text(env, "");
    }
    for (int number = current + 1; number <= MAX_EXTRA_WINDOWS; number++) {
        if (window_slot_pid_active(number)) {
            char ability[32];
            snprintf(ability, sizeof(ability), "WindowAbility%d", number);
            return text(env, ability);
        }
    }
    return text(env, "EntryAbility");
}

static napi_value move_active_tab_to_new_window(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    char *ability = NULL;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        !read_napi_string(env, arg, &ability, NULL) || !ability) {
        free(ability);
        return text(env, "Expected a target window ability");
    }
    int slot = window_slot_number(ability);
    free(ability);
    if (slot <= 0 || slot > MAX_EXTRA_WINDOWS) {
        return text(env, "Expected a valid target window slot");
    }
    if (tab_count <= 1 || active_tab < 0 || active_tab >= tab_count) {
        return text(env, "Cannot move the only tab to a new window");
    }
    Tab *tab = &tabs[active_tab];
    Pane *leaves[MAX_LEAVES];
    int count = collect_leaves(tab->root, leaves, MAX_LEAVES);
    int active_index = 0;
    for (int i = 0; i < count; i++) {
        if (leaves[i] == tab->active) { active_index = i; break; }
    }
    Buf b;
    buf_init(&b);
    buf_puts(&b, "GSESS1\nactive=0\n");
    buf_printf(&b, "tab=%d ", active_index);
    session_serialize_node(&b, tab->root);
    buf_puts(&b, "\n");
    char path[4400];
    snprintf(path, sizeof(path), "%s/tab-transfer-%d.txt", working_directory, slot);
    FILE *f = fopen(path, "wb");
    bool ok = false;
    if (f) {
        ok = fwrite(b.data ? b.data : "", 1, b.len, f) == b.len;
        fclose(f);
    }
    buf_free(&b);
    if (!ok) {
        unlink(path);
        return text(env, "Unable to prepare tab transfer");
    }
    clear_redo_stack();
    close_tab_index_internal(active_tab, false);
    return text(env, "");
}

static napi_value toggle_quick_terminal_napi(napi_env env, napi_callback_info info) {
    (void)info;
    if (!running || !app) return text(env, "No active session");
    toggle_quick_terminal_state();
    return text(env, "");
}

static napi_value set_font_size(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    double value = 0;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_double(env, arg, &value) != napi_ok || value < 8.0 || value > 80.0) {
        return text(env, "Expected a font size between 8 and 80");
    }
    apply_font_points_to_surfaces(value);
    return text(env, "");
}

static napi_value set_color_scheme(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    bool light = false;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, arg, &light) != napi_ok) {
        return text(env, "Expected a light color scheme flag");
    }
    if (app) {
        ghostty_app_set_color_scheme(app, light ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK);
    }
    return text(env, "");
}

static napi_value set_theme(napi_env env, napi_callback_info info) {
    napi_value arg;
    size_t argc = 1;
    bool light = false;
    if (napi_get_cb_info(env, info, &argc, &arg, NULL, NULL) != napi_ok || argc != 1 ||
        napi_get_value_bool(env, arg, &light) != napi_ok) {
        return text(env, "Expected a light theme flag");
    }
    theme_bg[0] = light ? 0xfa : 0x28;
    theme_bg[1] = light ? 0xf8 : 0x2c;
    theme_bg[2] = light ? 0xf5 : 0x34;
    theme_fg[0] = light ? 0x1e : 0xee;
    theme_fg[1] = light ? 0x1e : 0xee;
    theme_fg[2] = light ? 0x1e : 0xee;
    update_theme_hex();
    for (int t = 0; t < tab_count; t++) {
        Pane *leaves[MAX_LEAVES];
        int n = collect_leaves(tabs[t].root, leaves, MAX_LEAVES);
        for (int i = 0; i < n; i++) {
            if (leaves[i] && leaves[i]->surface) {
                ghostty_surface_set_color_scheme(leaves[i]->surface,
                    light ? GHOSTTY_COLOR_SCHEME_LIGHT : GHOSTTY_COLOR_SCHEME_DARK);
            }
        }
    }
    return text(env, "");
}

static napi_value palette_commands_napi(napi_env env, napi_callback_info info) {
    (void)info;
    Buf b;
    buf_init(&b);
    buf_puts(&b, "[");
    for (int i = 0; i < palette_cmd_count; i++) {
        if (i > 0) buf_puts(&b, ",");
        buf_puts(&b, "{");
        buf_kv_str(&b, "title", palette_cmds[i].title ? palette_cmds[i].title : "");
        buf_kv_str(&b, "description", palette_cmds[i].detail ? palette_cmds[i].detail : "");
        buf_kv_str(&b, "action", palette_cmds[i].action ? palette_cmds[i].action : "");
        buf_kv_str(&b, "actionKey", palette_cmds[i].action_key ? palette_cmds[i].action_key : "");
        buf_puts(&b, "}");
    }
    buf_puts(&b, "]");
    napi_value result = text_n(env, b.data ? b.data : "[]", b.len);
    buf_free(&b);
    return result;
}

static napi_value rect_info(napi_env env, napi_callback_info info) {
    (void)info;
    char result[64];
    snprintf(result, sizeof(result), "%llu x %llu", (unsigned long long)last_surface_width, (unsigned long long)last_surface_height);
    return text(env, result);
}

static napi_value init(napi_env env, napi_value exports) {
    renderer_register_xcomponent(env, exports);
    const napi_property_descriptor properties[] = {
        { .utf8name = "start", .method = start },
        { .utf8name = "stop", .method = stop },
        { .utf8name = "saveSession", .method = save_session_napi },
        { .utf8name = "frame", .method = frame },
        { .utf8name = "write", .method = send_input },
        { .utf8name = "key", .method = send_key },
        { .utf8name = "keyEvent", .method = send_key_event },
        { .utf8name = "preedit", .method = preedit },
        { .utf8name = "imePoint", .method = ime_point_napi },
        { .utf8name = "resize", .method = resize },
        { .utf8name = "size", .method = session_size },
        { .utf8name = "metrics", .method = metrics },
        { .utf8name = "scroll", .method = scroll },
        { .utf8name = "mouseScroll", .method = scroll },
        { .utf8name = "density", .method = density },
        { .utf8name = "setWorkingDirectory", .method = set_working_directory },
        { .utf8name = "setInheritedWindowState", .method = set_inherited_window_state },
        { .utf8name = "setShell", .method = set_shell },
        { .utf8name = "setModifiers", .method = set_modifiers },
        { .utf8name = "bindingAction", .method = binding_action },
        { .utf8name = "bindingLabel", .method = binding_label_napi },
        { .utf8name = "newTab", .method = new_tab },
        { .utf8name = "closeTab", .method = close_tab },
        { .utf8name = "closeTabAt", .method = close_tab_at },
        { .utf8name = "confirmClose", .method = confirm_close },
        { .utf8name = "switchTab", .method = switch_tab },
        { .utf8name = "moveTab", .method = move_tab },
        { .utf8name = "moveTabTo", .method = move_tab_to },
        { .utf8name = "split", .method = split_view },
        { .utf8name = "splitPane", .method = split_pane_direction },
        { .utf8name = "closePane", .method = close_pane_napi },
        { .utf8name = "focusPane", .method = focus_pane },
        { .utf8name = "equalizeSplits", .method = equalize_splits_napi },
        { .utf8name = "toggleSplitZoom", .method = toggle_split_zoom_napi },
        { .utf8name = "state", .method = state_json },
        { .utf8name = "pollEvents", .method = poll_events },
        { .utf8name = "confirmClipboard", .method = confirm_clipboard },
        { .utf8name = "pointerMove", .method = pointer_move },
        { .utf8name = "pointerButton", .method = pointer_button },
        { .utf8name = "pointerScroll", .method = pointer_scroll },
        { .utf8name = "setFontSize", .method = set_font_size },
        { .utf8name = "toggleQuickTerminal", .method = toggle_quick_terminal_napi },
        { .utf8name = "hideQuickTerminal", .method = hide_quick_terminal_napi },
        { .utf8name = "setWindowSlot", .method = set_window_slot },
        { .utf8name = "clearWindowSlot", .method = clear_window_slot },
        { .utf8name = "nextWindowSlot", .method = next_window_slot },
        { .utf8name = "nextWindowAbility", .method = next_window_ability },
        { .utf8name = "moveActiveTabToNewWindow", .method = move_active_tab_to_new_window },
        { .utf8name = "setTheme", .method = set_theme },
        { .utf8name = "setColorScheme", .method = set_color_scheme },
        { .utf8name = "config", .method = rect_info },
        { .utf8name = "paletteCommands", .method = palette_commands_napi },
        { .utf8name = "reloadConfig", .method = reload_config_napi },
        { .utf8name = "configPath", .method = config_path_napi },
        { .utf8name = "selectAll", .method = select_all },
        { .utf8name = "toggleSecureInput", .method = toggle_secure_input_napi },
        { .utf8name = "setTabColor", .method = set_tab_color_napi },
        { .utf8name = "copyText", .method = copy_text_napi },
        { .utf8name = "copy", .method = copy_selection },
        { .utf8name = "paste", .method = paste_clipboard },
        { .utf8name = "pasteText", .method = paste_text },
        { .utf8name = "search", .method = run_search },
        { .utf8name = "navigateSearch", .method = navigate_search },
        { .utf8name = "endSearch", .method = end_search },
        { .utf8name = "screen", .method = read_screen_text },
        { .utf8name = "screenText", .method = screen_text },
    };
    napi_define_properties(env, exports, sizeof(properties) / sizeof(properties[0]), properties);
    return exports;
}

static napi_module module = {
    .nm_version = 1,
    .nm_register_func = init,
    .nm_modname = "ghostty_prototype",
};

__attribute__((constructor)) static void register_module(void) {
    napi_module_register(&module);
}
