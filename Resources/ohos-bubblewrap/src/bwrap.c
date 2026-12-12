#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <signal.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

#ifndef BWRAP_VERSION
#define BWRAP_VERSION "0.11.0"
#endif

#ifndef SECCOMP_SET_MODE_FILTER
#define SECCOMP_SET_MODE_FILTER 1
#endif

extern char **environ;

#define MAX_MOUNTS 256
#define MAX_SECCOMP_FDS 32
#define MAX_LOCK_FDS 32

struct mount_entry {
    char *dest;
    char *src;
    int ro;
};

static struct mount_entry g_mounts[MAX_MOUNTS];
static int g_mount_count = 0;

static int g_seccomp_fds[MAX_SECCOMP_FDS];
static int g_seccomp_count = 0;

static char *g_lock_paths[MAX_LOCK_FDS];
static int g_lock_count = 0;

static int g_verbose = 0;
static int g_unshare_net = 0;
static int g_new_session = 0;
static int g_die_with_parent = 0;
static int g_info_fd = -1;
static int g_json_fd = -1;
static int g_block_fd = -1;
static int g_userns_block_fd = -1;
static const char *g_argv0 = NULL;
static const char *g_chdir = NULL;
static char g_tmpdir[PATH_MAX] = "";
static int g_tmpdir_created = 0;
static int g_tmp_seq = 0;

static void die(const char *msg) {
    fprintf(stderr, "bwrap: %s\n", msg);
    exit(1);
}

static void die_errno(const char *msg) {
    fprintf(stderr, "bwrap: %s: %s\n", msg, strerror(errno));
    exit(1);
}

static void note(const char *opt) {
    if (g_verbose) fprintf(stderr, "bwrap(ohos): ignored %s\n", opt);
}

static void usage(void) {
    printf(
        "usage: bwrap [OPTIONS...] [--] COMMAND [ARGS...]\n"
        "ohos-bubblewrap %s: seccomp-net + LD_PRELOAD fs shim (partial isolation).\n"
        "    --help  --version  --args FD  --argv0 VALUE\n"
        "    --unshare-all --unshare-user --unshare-user-try --unshare-ipc\n"
        "    --unshare-pid --unshare-net --unshare-uts --unshare-cgroup\n"
        "    --unshare-cgroup-try --share-net --userns FD --userns2 FD --pidns FD\n"
        "    --uid UID --gid GID --hostname NAME --chdir DIR --clearenv\n"
        "    --setenv VAR VALUE --unsetenv VAR --lock-file DEST --sync-fd FD\n"
        "    --bind SRC DEST --bind-try SRC DEST --dev-bind SRC DEST\n"
        "    --dev-bind-try SRC DEST --ro-bind SRC DEST --ro-bind-try SRC DEST\n"
        "    --remount-ro DEST --exec-label LABEL --file-label LABEL\n"
        "    --proc DEST --dev DEST --tmpfs DEST --mqueue DEST --dir DEST\n"
        "    --file FD DEST --bind-data FD DEST --ro-bind-data FD DEST\n"
        "    --symlink SRC DEST --seccomp FD --add-seccomp-fd FD\n"
        "    --block-fd FD --userns-block-fd FD --info-fd FD --json-status-fd FD\n"
        "    --new-session --die-with-parent --as-pid-1 --cap-add CAP\n"
        "    --cap-drop CAP --perms OCTAL --size BYTES --chmod OCTAL PATH\n"
        "    --disable-userns --assert-userns-disabled\n",
        BWRAP_VERSION);
}

static char *normalize_abs(const char *path) {
    if (!path || path[0] != '/') return strdup(path ? path : "/");
    const char *segs[256];
    int lens[256];
    int n = 0;
    const char *p = path;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *s = p;
        while (*p && *p != '/') p++;
        int l = (int)(p - s);
        if (l == 1 && s[0] == '.') continue;
        if (l == 2 && s[0] == '.' && s[1] == '.') {
            if (n > 0) n--;
        } else if (n < 256) {
            segs[n] = s;
            lens[n] = l;
            n++;
        }
    }
    if (n == 0) return strdup("/");
    size_t cap = strlen(path) + 2;
    char *out = malloc(cap);
    size_t pos = 0;
    for (int i = 0; i < n; i++) {
        out[pos++] = '/';
        memcpy(out + pos, segs[i], (size_t)lens[i]);
        pos += (size_t)lens[i];
    }
    out[pos] = '\0';
    return out;
}

static void add_mount(const char *dest, const char *src, int ro) {
    if (g_mount_count >= MAX_MOUNTS) die("too many mount rules");
    g_mounts[g_mount_count].dest = normalize_abs(dest);
    g_mounts[g_mount_count].src = normalize_abs(src);
    g_mounts[g_mount_count].ro = ro;
    g_mount_count++;
}

static int map_dest_rw(const char *dest, char *out, size_t out_sz) {
    char *norm = normalize_abs(dest);
    int best = -1;
    size_t best_len = 0;
    for (int i = 0; i < g_mount_count; i++) {
        size_t dl = strlen(g_mounts[i].dest);
        if ((dl == 1 && g_mounts[i].dest[0] == '/') ||
            (strncmp(norm, g_mounts[i].dest, dl) == 0 && (norm[dl] == '\0' || norm[dl] == '/'))) {
            if (dl >= best_len) {
                best_len = dl;
                best = i;
            }
        }
    }
    if (best < 0 || g_mounts[best].ro) {
        free(norm);
        return -1;
    }
    const char *suf = (strlen(g_mounts[best].dest) == 1 && g_mounts[best].dest[0] == '/')
                          ? norm
                          : norm + strlen(g_mounts[best].dest);
    snprintf(out, out_sz, "%s%s",
             (strcmp(g_mounts[best].src, "/") == 0 && *suf) ? "" : g_mounts[best].src, suf);
    free(norm);
    return 0;
}

static void mkdir_p(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(tmp, mode);
            *p = '/';
        }
    }
    mkdir(tmp, mode);
}

static const char *ensure_tmpdir(void) {
    if (g_tmpdir_created) return g_tmpdir;
    const char *base = getenv("TMPDIR");
    if (!base || !*base) base = "/tmp";
    snprintf(g_tmpdir, sizeof(g_tmpdir), "%s/ohos-bwrap-XXXXXX", base);
    if (!mkdtemp(g_tmpdir)) die_errno("mkdtemp");
    g_tmpdir_created = 1;
    return g_tmpdir;
}

static char *make_sub_dir(const char *prefix) {
    const char *base = ensure_tmpdir();
    char *p = malloc(PATH_MAX);
    snprintf(p, PATH_MAX, "%s/%s_%d", base, prefix, ++g_tmp_seq);
    if (mkdir(p, 0700) != 0) die_errno("mkdir tmpfs");
    return p;
}

static char *materialize_fd(int fd) {
    const char *base = ensure_tmpdir();
    char *p = malloc(PATH_MAX);
    snprintf(p, PATH_MAX, "%s/data_%d", base, ++g_tmp_seq);
    int out = open(p, O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (out < 0) die_errno("create data file");
    char buf[8192];
    ssize_t n;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(out, buf + off, (size_t)(n - off));
            if (w <= 0) die_errno("write data file");
            off += w;
        }
    }
    if (n < 0) die_errno("read data fd");
    close(out);
    return p;
}

static void clear_all_env(void) {
    if (!environ) return;
    int cap = 0;
    while (environ[cap]) cap++;
    char **names = calloc((size_t)cap + 1, sizeof(char *));
    for (int i = 0; i < cap; i++) {
        const char *eq = strchr(environ[i], '=');
        size_t len = eq ? (size_t)(eq - environ[i]) : strlen(environ[i]);
        names[i] = malloc(len + 1);
        memcpy(names[i], environ[i], len);
        names[i][len] = '\0';
    }
    for (int i = 0; i < cap; i++) {
        unsetenv(names[i]);
        free(names[i]);
    }
    free(names);
}

static int parse_fd(const char *s, const char *opt) {
    char *end = NULL;
    long v = strtol(s, &end, 10);
    if (!*s || (end && *end) || v < 0 || v > INT_MAX) {
        fprintf(stderr, "bwrap: Invalid fd for %s: %s\n", opt, s);
        exit(1);
    }
    return (int)v;
}

static int parse_args_array(int argc, char **argv, int *cmd_idx);

static void parse_args_fd(int fd) {
    size_t cap = 4096, len = 0;
    char *buf = malloc(cap);
    for (;;) {
        if (len == cap) {
            cap *= 2;
            buf = realloc(buf, cap);
        }
        ssize_t n = read(fd, buf + len, cap - len);
        if (n < 0) die_errno("read --args fd");
        if (n == 0) break;
        len += (size_t)n;
    }
    if (len == 0) {
        free(buf);
        return;
    }
    int count = 0;
    for (size_t i = 0; i < len; i++) {
        if (buf[i] == '\0') count++;
    }
    if (buf[len - 1] != '\0') {
        buf = realloc(buf, len + 1);
        buf[len++] = '\0';
        count++;
    }
    char **sub_argv = calloc((size_t)count + 1, sizeof(char *));
    int idx = 0;
    size_t pos = 0;
    while (pos < len) {
        sub_argv[idx++] = buf + pos;
        pos += strlen(buf + pos) + 1;
    }
    int dummy = -1;
    parse_args_array(idx, sub_argv, &dummy);
    free(sub_argv);
    free(buf);
}

static int parse_args_array(int argc, char **argv, int *cmd_idx) {
    int i = 0;
    while (i < argc) {
        const char *a = argv[i];
        if (strcmp(a, "--") == 0) {
            i++;
            break;
        }
        if (a[0] != '-') break;

        if (strcmp(a, "--help") == 0) {
            usage();
            exit(0);
        } else if (strcmp(a, "--version") == 0) {
            printf("bubblewrap %s (ohos seccomp+preload shim)\n", BWRAP_VERSION);
            exit(0);
        } else if (strcmp(a, "--args") == 0) {
            if (i + 1 >= argc) die("--args takes one argument");
            int fd = parse_fd(argv[i + 1], "--args");
            parse_args_fd(fd);
            i += 2;
        } else if (strcmp(a, "--unshare-all") == 0 || strcmp(a, "--unshare-net") == 0) {
            g_unshare_net = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--share-net") == 0) {
            g_unshare_net = 0;
            i++;
        } else if (strcmp(a, "--unshare-user") == 0 || strcmp(a, "--unshare-user-try") == 0 ||
                   strcmp(a, "--unshare-ipc") == 0 || strcmp(a, "--unshare-pid") == 0 ||
                   strcmp(a, "--unshare-uts") == 0 || strcmp(a, "--unshare-cgroup") == 0 ||
                   strcmp(a, "--unshare-cgroup-try") == 0 || strcmp(a, "--as-pid-1") == 0 ||
                   strcmp(a, "--disable-userns") == 0 || strcmp(a, "--assert-userns-disabled") == 0) {
            note(a);
            i++;
        } else if (strcmp(a, "--new-session") == 0) {
            g_new_session = 1;
            i++;
        } else if (strcmp(a, "--die-with-parent") == 0) {
            g_die_with_parent = 1;
            i++;
        } else if (strcmp(a, "--clearenv") == 0) {
            clear_all_env();
            i++;
        } else if (strcmp(a, "--setenv") == 0) {
            if (i + 2 >= argc) die("--setenv takes two arguments");
            setenv(argv[i + 1], argv[i + 2], 1);
            i += 3;
        } else if (strcmp(a, "--unsetenv") == 0) {
            if (i + 1 >= argc) die("--unsetenv takes one argument");
            unsetenv(argv[i + 1]);
            i += 2;
        } else if (strcmp(a, "--chdir") == 0) {
            if (i + 1 >= argc) die("--chdir takes one argument");
            g_chdir = argv[i + 1];
            i += 2;
        } else if (strcmp(a, "--argv0") == 0) {
            if (i + 1 >= argc) die("--argv0 takes one argument");
            g_argv0 = argv[i + 1];
            i += 2;
        } else if (strcmp(a, "--info-fd") == 0) {
            if (i + 1 >= argc) die("--info-fd takes one argument");
            g_info_fd = parse_fd(argv[i + 1], "--info-fd");
            i += 2;
        } else if (strcmp(a, "--json-status-fd") == 0) {
            if (i + 1 >= argc) die("--json-status-fd takes one argument");
            g_json_fd = parse_fd(argv[i + 1], "--json-status-fd");
            i += 2;
        } else if (strcmp(a, "--block-fd") == 0) {
            if (i + 1 >= argc) die("--block-fd takes one argument");
            g_block_fd = parse_fd(argv[i + 1], "--block-fd");
            i += 2;
        } else if (strcmp(a, "--userns-block-fd") == 0) {
            if (i + 1 >= argc) die("--userns-block-fd takes one argument");
            g_userns_block_fd = parse_fd(argv[i + 1], "--userns-block-fd");
            i += 2;
        } else if (strcmp(a, "--seccomp") == 0 || strcmp(a, "--add-seccomp-fd") == 0) {
            if (i + 1 >= argc) die("--seccomp takes one argument");
            if (g_seccomp_count >= MAX_SECCOMP_FDS) die("too many seccomp fds");
            g_seccomp_fds[g_seccomp_count++] = parse_fd(argv[i + 1], a);
            i += 2;
        } else if (strcmp(a, "--lock-file") == 0) {
            if (i + 1 >= argc) die("--lock-file takes one argument");
            if (g_lock_count < MAX_LOCK_FDS) g_lock_paths[g_lock_count++] = argv[i + 1];
            i += 2;
        } else if (strcmp(a, "--bind") == 0 || strcmp(a, "--dev-bind") == 0) {
            if (i + 2 >= argc) die("mount option takes two arguments");
            add_mount(argv[i + 2], argv[i + 1], 0);
            i += 3;
        } else if (strcmp(a, "--bind-try") == 0 || strcmp(a, "--dev-bind-try") == 0) {
            if (i + 2 >= argc) die("mount option takes two arguments");
            if (access(argv[i + 1], F_OK) == 0) add_mount(argv[i + 2], argv[i + 1], 0);
            i += 3;
        } else if (strcmp(a, "--ro-bind") == 0) {
            if (i + 2 >= argc) die("--ro-bind takes two arguments");
            add_mount(argv[i + 2], argv[i + 1], 1);
            i += 3;
        } else if (strcmp(a, "--ro-bind-try") == 0) {
            if (i + 2 >= argc) die("--ro-bind-try takes two arguments");
            if (access(argv[i + 1], F_OK) == 0) add_mount(argv[i + 2], argv[i + 1], 1);
            i += 3;
        } else if (strcmp(a, "--remount-ro") == 0) {
            if (i + 1 >= argc) die("--remount-ro takes one argument");
            char *norm = normalize_abs(argv[i + 1]);
            int found = 0;
            for (int m = g_mount_count - 1; m >= 0; m--) {
                if (strcmp(g_mounts[m].dest, norm) == 0) {
                    g_mounts[m].ro = 1;
                    found = 1;
                    break;
                }
            }
            if (!found) add_mount(norm, norm, 1);
            free(norm);
            i += 2;
        } else if (strcmp(a, "--tmpfs") == 0) {
            if (i + 1 >= argc) die("--tmpfs takes one argument");
            char *d = make_sub_dir("tmpfs");
            add_mount(argv[i + 1], d, 0);
            free(d);
            i += 2;
        } else if (strcmp(a, "--mqueue") == 0) {
            if (i + 1 >= argc) die("--mqueue takes one argument");
            char *d = make_sub_dir("mq");
            add_mount(argv[i + 1], d, 0);
            free(d);
            i += 2;
        } else if (strcmp(a, "--proc") == 0) {
            if (i + 1 >= argc) die("--proc takes one argument");
            add_mount(argv[i + 1], "/proc", 0);
            i += 2;
        } else if (strcmp(a, "--dev") == 0) {
            if (i + 1 >= argc) die("--dev takes one argument");
            add_mount(argv[i + 1], "/dev", 0);
            i += 2;
        } else if (strcmp(a, "--dir") == 0) {
            if (i + 1 >= argc) die("--dir takes one argument");
            char mapped[PATH_MAX];
            if (map_dest_rw(argv[i + 1], mapped, sizeof(mapped)) == 0) {
                mkdir_p(mapped, 0755);
            } else {
                note(a);
            }
            i += 2;
        } else if (strcmp(a, "--file") == 0 || strcmp(a, "--bind-data") == 0) {
            if (i + 2 >= argc) die("data mount takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            char *p = materialize_fd(fd);
            add_mount(argv[i + 2], p, 0);
            free(p);
            i += 3;
        } else if (strcmp(a, "--ro-bind-data") == 0) {
            if (i + 2 >= argc) die("--ro-bind-data takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            char *p = materialize_fd(fd);
            add_mount(argv[i + 2], p, 1);
            free(p);
            i += 3;
        } else if (strcmp(a, "--symlink") == 0) {
            if (i + 2 >= argc) die("--symlink takes two arguments");
            char mapped[PATH_MAX];
            if (map_dest_rw(argv[i + 2], mapped, sizeof(mapped)) == 0) {
                char dup[PATH_MAX];
                snprintf(dup, sizeof(dup), "%s", mapped);
                char *slash = strrchr(dup, '/');
                if (slash && slash != dup) {
                    *slash = '\0';
                    mkdir_p(dup, 0755);
                }
                symlink(argv[i + 1], mapped);
            } else {
                note(a);
            }
            i += 3;
        } else if (strcmp(a, "--chmod") == 0) {
            if (i + 2 >= argc) die("--chmod takes two arguments");
            char mapped[PATH_MAX];
            if (map_dest_rw(argv[i + 2], mapped, sizeof(mapped)) == 0) {
                long mode = strtol(argv[i + 1], NULL, 8);
                chmod(mapped, (mode_t)mode);
            } else {
                note(a);
            }
            i += 3;
        } else if (strcmp(a, "--overlay") == 0) {
            if (i + 3 >= argc) die("--overlay takes three arguments");
            note(a);
            i += 4;
        } else if (strcmp(a, "--uid") == 0 || strcmp(a, "--gid") == 0 ||
                   strcmp(a, "--hostname") == 0 || strcmp(a, "--userns") == 0 ||
                   strcmp(a, "--userns2") == 0 || strcmp(a, "--pidns") == 0 ||
                   strcmp(a, "--sync-fd") == 0 || strcmp(a, "--exec-label") == 0 ||
                   strcmp(a, "--file-label") == 0 || strcmp(a, "--cap-add") == 0 ||
                   strcmp(a, "--cap-drop") == 0 || strcmp(a, "--perms") == 0 ||
                   strcmp(a, "--size") == 0 || strcmp(a, "--overlay-src") == 0 ||
                   strcmp(a, "--tmp-overlay") == 0 || strcmp(a, "--ro-overlay") == 0) {
            if (i + 1 >= argc) die("option takes one argument");
            note(a);
            i += 2;
        } else {
            fprintf(stderr, "bwrap: Unknown option %s\n", a);
            exit(1);
        }
    }
    if (cmd_idx) *cmd_idx = i;
    return 0;
}

static void install_net_seccomp(void) {
#ifdef __aarch64__
    struct sock_filter filter[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_AARCH64, 1, 0),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_socket, 0, 5),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AF_INET, 2, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AF_INET6, 1, 0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AF_PACKET, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
    };
    struct sock_fprog prog = {
        .len = (unsigned short)(sizeof(filter) / sizeof(filter[0])),
        .filter = filter,
    };
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, 0, &prog) != 0) {
        if (g_verbose) perror("bwrap(ohos): seccomp net filter");
    }
#endif
}

static void install_user_seccomp_fd(int fd) {
    struct sock_filter insns[4096];
    ssize_t n = read(fd, insns, sizeof(insns));
    if (n <= 0 || (n % (ssize_t)sizeof(struct sock_filter)) != 0) {
        die("invalid seccomp filter from fd");
    }
    struct sock_fprog prog = {
        .len = (unsigned short)(n / (ssize_t)sizeof(struct sock_filter)),
        .filter = insns,
    };
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, 0, &prog) != 0) {
        die_errno("seccomp(SECCOMP_SET_MODE_FILTER)");
    }
    close(fd);
}

static void setup_preload_env(void) {
    if (g_mount_count == 0) return;

    size_t cap = 1024;
    for (int i = 0; i < g_mount_count; i++) {
        cap += strlen(g_mounts[i].dest) + strlen(g_mounts[i].src) + 8;
    }
    char *val = malloc(cap);
    val[0] = '\0';
    size_t pos = 0;
    for (int i = 0; i < g_mount_count; i++) {
        pos += (size_t)snprintf(val + pos, cap - pos, "%s%s\x1f%s\x1f%d",
                                i ? "\x1e" : "", g_mounts[i].dest, g_mounts[i].src, g_mounts[i].ro);
    }
    setenv("OHOS_BWRAP_MOUNTS", val, 1);
    free(val);

    char exe[PATH_MAX];
    ssize_t len = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    if (len > 0) {
        exe[len] = '\0';
        char *slash = strrchr(exe, '/');
        if (slash) {
            *slash = '\0';
            char *parent = strrchr(exe, '/');
            if (parent) {
                *parent = '\0';
                char so_path[PATH_MAX];
                snprintf(so_path, sizeof(so_path), "%s/lib/libohos_bwrap_fs.so", exe);
                if (access(so_path, R_OK) == 0) {
                    setenv("OHOS_BWRAP_SO", so_path, 1);
                    const char *cur = getenv("LD_PRELOAD");
                    if (cur && *cur) {
                        if (!strstr(cur, so_path)) {
                            char *joined = malloc(strlen(so_path) + strlen(cur) + 2);
                            sprintf(joined, "%s:%s", so_path, cur);
                            setenv("LD_PRELOAD", joined, 1);
                            free(joined);
                        }
                    } else {
                        setenv("LD_PRELOAD", so_path, 1);
                    }
                }
            }
        }
    }
}

static void wait_block_fd(int fd) {
    if (fd < 0) return;
    char ch;
    while (read(fd, &ch, 1) < 0 && errno == EINTR) {}
    close(fd);
}

int main(int argc, char **argv) {
    const char *v = getenv("BWRAP_SHIM_VERBOSE");
    if (v && *v) g_verbose = 1;

    int cmd_idx = 0;
    parse_args_array(argc - 1, argv + 1, &cmd_idx);
    cmd_idx += 1;

    if (cmd_idx >= argc) die("No command specified");

    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) {
        die_errno("prctl(PR_SET_NO_NEW_PRIVS)");
    }

    if (g_die_with_parent) {
        pid_t orig_ppid = getppid();
        prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0);
        if (getppid() != orig_ppid) _exit(1);
    }

    if (g_new_session) setsid();

    for (int i = 0; i < g_lock_count; i++) {
        int fd = open(g_lock_paths[i], O_CREAT | O_RDWR, 0600);
        if (fd < 0) die_errno("open --lock-file");
        if (flock(fd, LOCK_EX | LOCK_NB) != 0) die_errno("flock --lock-file");
    }

    setup_preload_env();

    if (g_chdir) {
        const char *target = g_chdir;
        char mapped[PATH_MAX];
        if (g_mount_count > 0) {
            char *norm = normalize_abs(g_chdir);
            int best = -1;
            size_t best_len = 0;
            for (int i = 0; i < g_mount_count; i++) {
                size_t dl = strlen(g_mounts[i].dest);
                if ((dl == 1 && g_mounts[i].dest[0] == '/') ||
                    (strncmp(norm, g_mounts[i].dest, dl) == 0 && (norm[dl] == '\0' || norm[dl] == '/'))) {
                    if (dl >= best_len) {
                        best_len = dl;
                        best = i;
                    }
                }
            }
            if (best >= 0) {
                const char *suf = (strlen(g_mounts[best].dest) == 1 && g_mounts[best].dest[0] == '/')
                                      ? norm
                                      : norm + strlen(g_mounts[best].dest);
                snprintf(mapped, sizeof(mapped), "%s%s",
                         (strcmp(g_mounts[best].src, "/") == 0 && *suf) ? "" : g_mounts[best].src, suf);
                target = mapped;
            }
            free(norm);
        }
        if (chdir(target) != 0) die_errno("chdir");
    }

    pid_t pid = getpid();
    if (g_info_fd >= 0) {
        dprintf(g_info_fd, "{\n    \"child-pid\": %d\n}\n", (int)pid);
        close(g_info_fd);
    }
    if (g_json_fd >= 0) {
        dprintf(g_json_fd, "{ \"child-pid\": %d }\n", (int)pid);
        close(g_json_fd);
    }

    wait_block_fd(g_userns_block_fd);
    wait_block_fd(g_block_fd);

    if (g_unshare_net) install_net_seccomp();
    for (int i = 0; i < g_seccomp_count; i++) {
        install_user_seccomp_fd(g_seccomp_fds[i]);
    }

    char **cmd_argv = argv + cmd_idx;
    if (g_argv0) cmd_argv[0] = (char *)g_argv0;

    execvp(argv[cmd_idx], cmd_argv);
    die_errno("execvp");
    return 1;
}
