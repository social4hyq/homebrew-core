#ifndef GHOSTTY_OHOS_SPAWN_ENV_H
#define GHOSTTY_OHOS_SPAWN_ENV_H

#include <stdbool.h>
#include <stddef.h>
#include <string.h>

/* Shared rules for terminal child environments on HarmonyOS PC.
 * Keep in sync with Resources/_shared/spawn-env/v1/spawn-env.cjs and its
 * test-vectors.json (the native test runner feeds that file to this code). */

static bool gse_inside(const char *path, const char *root) {
    size_t n = strlen(root);
    if (n == 0) return false;
    if (root[n - 1] == '/') return strncmp(path, root, n) == 0;
    return strncmp(path, root, n) == 0 && (path[n] == '\0' || path[n] == '/');
}

static bool gse_normalize(const char *value, char *out, size_t cap) {
    if (!value || value[0] != '/' || cap < 2) return false;
    const char *segments[256];
    size_t lens[256];
    int count = 0;
    const char *p = value;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != '/') p++;
        size_t len = (size_t)(p - start);
        if (len == 1 && start[0] == '.') continue;
        if (len == 2 && start[0] == '.' && start[1] == '.') {
            if (count > 0) count--;
            continue;
        }
        if (count >= 256) return false;
        segments[count] = start;
        lens[count] = len;
        count++;
    }
    size_t total = 1;
    for (int i = 0; i < count; i++) total += (i ? 1 : 0) + lens[i];
    if (total + 1 > cap) return false;
    char *o = out;
    *o++ = '/';
    for (int i = 0; i < count; i++) {
        if (i) *o++ = '/';
        memcpy(o, segments[i], lens[i]);
        o += lens[i];
    }
    *o = '\0';
    return true;
}

static bool gse_sandbox_alias(const char *path) {
    const char *prefix = "/data/storage/el";
    size_t n = strlen(prefix);
    if (strncmp(path, prefix, n) != 0) return false;
    const char *p = path + n;
    if (*p < '0' || *p > '9') return false;
    while (*p >= '0' && *p <= '9') p++;
    if (*p != '/') return false;
    p++;
    size_t rest = strlen(p);
    const char *parts[] = { "base", "bundle" };
    for (size_t i = 0; i < 2; i++) {
        size_t len = strlen(parts[i]);
        if (rest == len && strncmp(p, parts[i], len) == 0) return true;
        if (rest > len && strncmp(p, parts[i], len) == 0 && p[len] == '/') return true;
    }
    return false;
}

static bool gse_sandbox_physical(const char *path) {
    const char *prefix = "/data/app/el";
    size_t n = strlen(prefix);
    if (strncmp(path, prefix, n) != 0) return false;
    const char *p = path + n;
    if (*p < '0' || *p > '9') return false;
    while (*p >= '0' && *p <= '9') p++;
    if (*p != '/') return false;
    p++;
    if (*p < '0' || *p > '9') return false;
    while (*p >= '0' && *p <= '9') p++;
    if (*p != '/') return false;
    p++;
    size_t rest = strlen(p);
    const char *parts[] = { "base", "bundle" };
    for (size_t i = 0; i < 2; i++) {
        size_t len = strlen(parts[i]);
        if (rest == len && strncmp(p, parts[i], len) == 0) return true;
        if (rest > len && strncmp(p, parts[i], len) == 0 && p[len] == '/') return true;
    }
    return false;
}

static bool gse_sandbox_path(const char *norm) {
    return gse_inside(norm, "/data/storage/el2/base")
        || gse_inside(norm, "/data/storage/el1/bundle")
        || gse_sandbox_alias(norm)
        || gse_sandbox_physical(norm);
}

static bool gse_host_path(const char *name, const char *value, const char *home,
                          char *out, size_t cap) {
    char norm[4096];
    if (!gse_normalize(value, norm, sizeof(norm))) return false;
    if (gse_sandbox_path(norm)) return false;
    if (name && (strcmp(name, "TMPDIR") == 0 || strcmp(name, "XDG_RUNTIME_DIR") == 0)) {
        char hnorm[4096];
        if (home && gse_normalize(home, hnorm, sizeof(hnorm))
            && strcmp(hnorm, "/") != 0 && gse_inside(norm, hnorm)) {
            return false;
        }
    }
    if (strlen(norm) >= cap) return false;
    strcpy(out, norm);
    return true;
}

static bool gse_host_library_path(const char *value, const char *const *bundle_dirs,
                                  size_t bundle_count, char *out, size_t cap) {
    if (!value || cap < 1) return false;
    char result[4096];
    size_t used = 0;
    const char *p = value;
    while (true) {
        const char *end = strchr(p, ':');
        size_t len = end ? (size_t)(end - p) : strlen(p);
        if (len > 0 && len < 4000) {
            char entry[4096];
            memcpy(entry, p, len);
            entry[len] = '\0';
            char norm[4096];
            if (gse_normalize(entry, norm, sizeof(norm)) && !gse_sandbox_path(norm)) {
                bool skipped = false;
                for (size_t i = 0; i < bundle_count; i++) {
                    char root[4096];
                    if (gse_normalize(bundle_dirs[i], root, sizeof(root))
                        && gse_inside(norm, root)) {
                        skipped = true;
                        break;
                    }
                }
                size_t n = strlen(norm);
                if (!skipped && used + (used ? 1 : 0) + n + 1 <= sizeof(result)) {
                    if (used) result[used++] = ':';
                    memcpy(result + used, norm, n);
                    used += n;
                }
            }
        }
        if (!end) break;
        p = end + 1;
    }
    if (used == 0 || used + 1 > cap) return false;
    result[used] = '\0';
    memcpy(out, result, used + 1);
    return true;
}

#endif
