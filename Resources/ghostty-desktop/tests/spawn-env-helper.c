#include <stdio.h>
#include <string.h>

#include "../platform-source/ohos/native/spawn_env.h"

int main(int argc, char **argv) {
    char out[4096];
    if (argc >= 2 && strcmp(argv[1], "path") == 0 && argc >= 5) {
        const char *name = argv[2];
        const char *value = argv[3];
        const char *home = argv[4];
        if (!gse_host_path(name, value, home[0] ? home : NULL, out, sizeof(out))) return 1;
        puts(out);
        return 0;
    }
    if (argc >= 3 && strcmp(argv[1], "libs") == 0) {
        const char *dirs[64];
        size_t count = 0;
        for (int i = 3; i < argc && count < 64; i++) dirs[count++] = argv[i];
        if (!gse_host_library_path(argv[2], dirs, count, out, sizeof(out))) return 1;
        puts(out);
        return 0;
    }
    return 2;
}
