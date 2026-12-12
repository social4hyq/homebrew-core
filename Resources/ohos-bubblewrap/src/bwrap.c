#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/audit.h>
#include <linux/capability.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <poll.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef BWRAP_VERSION
#define BWRAP_VERSION "0.11.0"
#endif

#ifndef SECCOMP_SET_MODE_FILTER
#define SECCOMP_SET_MODE_FILTER 1
#endif
#ifndef SECCOMP_RET_KILL_PROCESS
#define SECCOMP_RET_KILL_PROCESS 0x80000000U
#endif
#ifndef PR_CAP_AMBIENT
#define PR_CAP_AMBIENT 47
#define PR_CAP_AMBIENT_RAISE 2
#define PR_CAP_AMBIENT_CLEAR_ALL 4
#endif
#ifndef PR_SET_CHILD_SUBREAPER
#define PR_SET_CHILD_SUBREAPER 36
#endif
#ifndef SYS_io_uring_setup
#define SYS_io_uring_setup 425
#endif
#ifndef SYS_io_uring_enter
#define SYS_io_uring_enter 426
#endif
#ifndef SYS_io_uring_register
#define SYS_io_uring_register 427
#endif
#ifndef SYS_kcmp
#define SYS_kcmp 272
#endif
#ifndef TIOCSTI
#define TIOCSTI 0x5412
#endif
#ifndef TIOCLINUX
#define TIOCLINUX 0x541C
#endif

extern char **environ;

#define MAX_MOUNTS 256
#define MAX_OVERLAY_LOWERS 32
#define MAX_SECCOMP_FDS 32
#define MAX_LOCK_FDS 32
#define MAX_CAPS 64

enum mount_type {
    MOUNT_RW = 0,
    MOUNT_RO = 1,
    MOUNT_OVERLAY_RW = 2,
    MOUNT_OVERLAY_RO = 3,
};

struct mount_entry {
    char *dest;
    char *src; /* normal mount src, or overlay upperdir (empty for ro-overlay) */
    int type;
    char *lowers[MAX_OVERLAY_LOWERS];
    int lower_count;
};

static struct mount_entry g_mounts[MAX_MOUNTS];
static int g_mount_count = 0;

static char *g_pending_overlay_srcs[MAX_OVERLAY_LOWERS];
static int g_pending_overlay_count = 0;

static int g_seccomp_fds[MAX_SECCOMP_FDS];
static int g_seccomp_count = 0;

static char *g_lock_paths[MAX_LOCK_FDS];
static int g_lock_fds[MAX_LOCK_FDS];
static int g_lock_count = 0;

static int g_verbose = 0;
static int g_level_prefix = 0;
static int g_unshare_net = 0;
static int g_unshare_pid = 0;
static int g_unshare_uts = 0;
static int g_unshare_ipc = 0;
static int g_unshare_user = 0;
static int g_unshare_cgroup = 0;
static int g_new_session = 0;
static int g_die_with_parent = 0;
static int g_info_fd = -1;
static int g_json_fd = -1;
static int g_block_fd = -1;
static int g_userns_block_fd = -1;
static int g_sync_fd = -1;
static const char *g_argv0 = NULL;
static const char *g_chdir = NULL;
static const char *g_hostname = NULL;
static long g_next_perms = -1;
static long long g_next_size = -1;
static int g_has_proc_mount = 0;

static uint64_t g_cap_add_mask = 0;
static uint64_t g_cap_drop_mask = 0;
static int g_cap_add_all = 0;

static char g_tmpdir[PATH_MAX] = "";
static int g_tmpdir_created = 0;
static int g_tmp_seq = 0;

static int g_sigchld_pipe[2] = {-1, -1};
static volatile sig_atomic_t g_term_sig = 0;

static void die(const char *msg) {
    if (g_level_prefix)
        fprintf(stderr, "<3>bwrap: %s\n", msg);
    else
        fprintf(stderr, "bwrap: %s\n", msg);
    exit(1);
}

static void die_errno(const char *msg) {
    if (g_level_prefix)
        fprintf(stderr, "<3>bwrap: %s: %s\n", msg, strerror(errno));
    else
        fprintf(stderr, "bwrap: %s: %s\n", msg, strerror(errno));
    exit(1);
}

static void note(const char *opt) {
    if (g_verbose) {
        if (g_level_prefix)
            fprintf(stderr, "<4>bwrap(ohos): emulated/limited %s\n", opt);
        else
            fprintf(stderr, "bwrap(ohos): emulated/limited %s\n", opt);
    }
}

static void usage(void) {
    printf(
        "usage: bwrap [OPTIONS...] [--] COMMAND [ARGS...]\n"
        "ohos-bubblewrap %s: seccomp+caps+LD_PRELOAD bwrap shim for HarmonyOS PC.\n"
        "    --help  --version  --level-prefix  --args FD  --argv0 VALUE\n"
        "    --unshare-all --unshare-user --unshare-user-try --unshare-ipc\n"
        "    --unshare-pid --unshare-net --unshare-uts --unshare-cgroup\n"
        "    --unshare-cgroup-try --share-net --userns FD --userns2 FD --pidns FD\n"
        "    --uid UID --gid GID --hostname NAME --chdir DIR --clearenv\n"
        "    --setenv VAR VALUE --unsetenv VAR --lock-file DEST --sync-fd FD\n"
        "    --bind SRC DEST --bind-try SRC DEST --dev-bind SRC DEST\n"
        "    --dev-bind-try SRC DEST --ro-bind SRC DEST --ro-bind-try SRC DEST\n"
        "    --bind-fd FD DEST --ro-bind-fd FD DEST --remount-ro DEST\n"
        "    --overlay-src SRC --overlay RWSRC WORKDIR DEST\n"
        "    --tmp-overlay DEST --ro-overlay DEST\n"
        "    --exec-label LABEL --file-label LABEL\n"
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
    if (!path || !*path) return strdup("/");
    char raw[PATH_MAX * 2];
    if (path[0] == '/') {
        snprintf(raw, sizeof(raw), "%s", path);
    } else {
        char cwd[PATH_MAX];
        if (!getcwd(cwd, sizeof(cwd))) strcpy(cwd, "/");
        snprintf(raw, sizeof(raw), "%s/%s", cwd, path);
    }
    const char *segs[256];
    int lens[256];
    int n = 0;
    const char *p = raw;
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
    size_t cap = strlen(raw) + 2;
    char *out = malloc(cap);
    if (!out) die("out of memory");
    size_t pos = 0;
    for (int i = 0; i < n; i++) {
        out[pos++] = '/';
        memcpy(out + pos, segs[i], (size_t)lens[i]);
        pos += (size_t)lens[i];
    }
    out[pos] = '\0';
    return out;
}

static void add_mount(const char *dest, const char *src, int type) {
    if (g_mount_count >= MAX_MOUNTS) die("too many mount rules");
    struct mount_entry *m = &g_mounts[g_mount_count++];
    memset(m, 0, sizeof(*m));
    m->dest = normalize_abs(dest);
    m->src = src ? normalize_abs(src) : strdup("");
    m->type = type;
}

static void add_overlay_mount(const char *dest, const char *upper, int ro) {
    if (g_pending_overlay_count == 0) {
        die("overlay mount requires at least one --overlay-src");
    }
    if (g_mount_count >= MAX_MOUNTS) die("too many mount rules");
    struct mount_entry *m = &g_mounts[g_mount_count++];
    memset(m, 0, sizeof(*m));
    m->dest = normalize_abs(dest);
    m->src = upper ? normalize_abs(upper) : strdup("");
    m->type = ro ? MOUNT_OVERLAY_RO : MOUNT_OVERLAY_RW;
    m->lower_count = g_pending_overlay_count;
    for (int i = 0; i < g_pending_overlay_count; i++) {
        m->lowers[i] = g_pending_overlay_srcs[i];
        g_pending_overlay_srcs[i] = NULL;
    }
    g_pending_overlay_count = 0;
}

static int find_best_mount_idx(const char *norm) {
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
    return best;
}

static int map_dest_path(const char *dest, int require_rw, char *out, size_t out_sz, int *out_ro) {
    char *norm = normalize_abs(dest);
    int best = find_best_mount_idx(norm);
    if (best < 0) {
        free(norm);
        return -1;
    }
    struct mount_entry *m = &g_mounts[best];
    int is_ro = (m->type == MOUNT_RO || m->type == MOUNT_OVERLAY_RO);
    if (out_ro) *out_ro = is_ro;
    if (require_rw && is_ro) {
        free(norm);
        return -1;
    }
    const char *base = m->src;
    if (m->type == MOUNT_OVERLAY_RO && m->lower_count > 0) {
        base = m->lowers[0];
    }
    if (!base || !*base) {
        free(norm);
        return -1;
    }
    const char *suf = (strlen(m->dest) == 1 && m->dest[0] == '/')
                          ? norm
                          : norm + strlen(m->dest);
    int n;
    if (strcmp(base, "/") == 0 && *suf) {
        n = snprintf(out, out_sz, "%s", suf);
    } else if (!*suf) {
        n = snprintf(out, out_sz, "%s", base);
    } else if (suf[0] == '/') {
        n = snprintf(out, out_sz, "%s%s", base, suf);
    } else {
        n = snprintf(out, out_sz, "%s/%s", base, suf);
    }
    free(norm);
    if (n < 0 || (size_t)n >= out_sz) return -1;
    return 0;
}

static void mkdir_p(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    snprintf(tmp, sizeof(tmp), "%s", path);
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(tmp, 0755);
            *p = '/';
        }
    }
    if (mkdir(tmp, mode) == 0) {
        chmod(tmp, mode);
    }
}

static const char *ensure_tmpdir(void) {
    if (g_tmpdir_created) return g_tmpdir;
    const char *base = getenv("TMPDIR");
    if (!base || !*base) base = "/tmp";
    snprintf(g_tmpdir, sizeof(g_tmpdir), "%s/ohos-bwrap-XXXXXX", base);
    if (!mkdtemp(g_tmpdir)) die_errno("mkdtemp");
    chmod(g_tmpdir, 0755);
    g_tmpdir_created = 1;
    return g_tmpdir;
}

static char *make_sub_dir(const char *prefix, mode_t mode) {
    const char *base = ensure_tmpdir();
    char *p = malloc(PATH_MAX);
    if (!p) die("out of memory");
    snprintf(p, PATH_MAX, "%s/%s_%d", base, prefix, ++g_tmp_seq);
    if (mkdir(p, mode) != 0) die_errno("mkdir tmpfs");
    chmod(p, mode);
    return p;
}

static void rm_rf_recursive(const char *path) {
    struct stat st;
    if (lstat(path, &st) != 0) return;
    if (!S_ISDIR(st.st_mode)) {
        unlink(path);
        return;
    }
    DIR *d = opendir(path);
    if (d) {
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
            char child[PATH_MAX];
            int n = snprintf(child, sizeof(child), "%s/%s", path, ent->d_name);
            if (n > 0 && (size_t)n < sizeof(child)) {
                rm_rf_recursive(child);
            }
        }
        closedir(d);
    }
    rmdir(path);
}

static mode_t consume_perms(mode_t def_mode) {
    if (g_next_perms >= 0) {
        mode_t m = (mode_t)g_next_perms;
        g_next_perms = -1;
        return m;
    }
    return def_mode;
}

static char *materialize_fd(int fd, mode_t mode) {
    const char *base = ensure_tmpdir();
    char *p = malloc(PATH_MAX);
    if (!p) die("out of memory");
    snprintf(p, PATH_MAX, "%s/data_%d", base, ++g_tmp_seq);
    int out = open(p, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (out < 0) die_errno("create data file");
    char buf[8192];
    for (;;) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n < 0) {
            if (errno == EINTR) continue;
            die_errno("read data fd");
        }
        if (n == 0) break;
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(out, buf + off, (size_t)(n - off));
            if (w < 0) {
                if (errno == EINTR) continue;
                die_errno("write data file");
            }
            off += w;
        }
    }
    fchmod(out, mode);
    close(out);
    close(fd);
    return p;
}

static char *materialize_string(const char *str, mode_t mode) {
    const char *base = ensure_tmpdir();
    char *p = malloc(PATH_MAX);
    if (!p) die("out of memory");
    snprintf(p, PATH_MAX, "%s/str_%d", base, ++g_tmp_seq);
    int out = open(p, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode);
    if (out < 0) die_errno("create string file");
    size_t len = strlen(str);
    size_t off = 0;
    while (off < len) {
        ssize_t w = write(out, str + off, len - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            die_errno("write string file");
        }
        off += (size_t)w;
    }
    fchmod(out, mode);
    close(out);
    return p;
}

static void clear_all_env(void) {
    if (!environ) return;
    int cap = 0;
    while (environ[cap]) cap++;
    char **names = calloc((size_t)cap + 1, sizeof(char *));
    if (!names) die("out of memory");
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
    errno = 0;
    long v = strtol(s, &end, 10);
    if (!*s || (end && *end) || errno != 0 || v < 0 || v > INT_MAX) {
        fprintf(stderr, "bwrap: Invalid fd for %s: %s\n", opt, s);
        exit(1);
    }
    return (int)v;
}

static long parse_octal_mode(const char *s, const char *opt) {
    char *end = NULL;
    errno = 0;
    long v = strtol(s, &end, 8);
    if (!*s || (end && *end) || errno != 0 || v < 0 || v > 07777) {
        fprintf(stderr, "bwrap: Invalid octal mode for %s: %s\n", opt, s);
        exit(1);
    }
    return v;
}

struct cap_entry {
    const char *name;
    int num;
};

static const struct cap_entry g_cap_table[] = {
    {"CAP_CHOWN", 0}, {"CAP_DAC_OVERRIDE", 1}, {"CAP_DAC_READ_SEARCH", 2},
    {"CAP_FOWNER", 3}, {"CAP_FSETID", 4}, {"CAP_KILL", 5},
    {"CAP_SETGID", 6}, {"CAP_SETUID", 7}, {"CAP_SETPCAP", 8},
    {"CAP_LINUX_IMMUTABLE", 9}, {"CAP_NET_BIND_SERVICE", 10}, {"CAP_NET_BROADCAST", 11},
    {"CAP_NET_ADMIN", 12}, {"CAP_NET_RAW", 13}, {"CAP_IPC_LOCK", 14},
    {"CAP_IPC_OWNER", 15}, {"CAP_SYS_MODULE", 16}, {"CAP_SYS_RAWIO", 17},
    {"CAP_SYS_CHROOT", 18}, {"CAP_SYS_PTRACE", 19}, {"CAP_SYS_PACCT", 20},
    {"CAP_SYS_ADMIN", 21}, {"CAP_SYS_BOOT", 22}, {"CAP_SYS_NICE", 23},
    {"CAP_SYS_RESOURCE", 24}, {"CAP_SYS_TIME", 25}, {"CAP_SYS_TTY_CONFIG", 26},
    {"CAP_MKNOD", 27}, {"CAP_LEASE", 28}, {"CAP_AUDIT_WRITE", 29},
    {"CAP_AUDIT_CONTROL", 30}, {"CAP_SETFCAP", 31}, {"CAP_MAC_OVERRIDE", 32},
    {"CAP_MAC_ADMIN", 33}, {"CAP_SYSLOG", 34}, {"CAP_WAKE_ALARM", 35},
    {"CAP_BLOCK_SUSPEND", 36}, {"CAP_AUDIT_READ", 37}, {"CAP_PERFMON", 38},
    {"CAP_BPF", 39}, {"CAP_CHECKPOINT_RESTORE", 40},
    {NULL, -1},
};

static int parse_cap_name(const char *s) {
    char up[64];
    size_t len = strlen(s);
    if (len >= sizeof(up)) return -1;
    for (size_t i = 0; i <= len; i++) up[i] = (char)toupper((unsigned char)s[i]);
    for (int i = 0; g_cap_table[i].name; i++) {
        if (strcmp(up, g_cap_table[i].name) == 0 ||
            strcmp(up, g_cap_table[i].name + 4) == 0) {
            return g_cap_table[i].num;
        }
    }
    return -1;
}

static int parse_args_array(int argc, char **argv, int *cmd_idx);

static void parse_args_fd(int fd) {
    size_t cap = 4096, len = 0;
    char *buf = malloc(cap);
    if (!buf) die("out of memory");
    for (;;) {
        if (len == cap) {
            cap *= 2;
            buf = realloc(buf, cap);
            if (!buf) die("out of memory");
        }
        ssize_t n = read(fd, buf + len, cap - len);
        if (n < 0) {
            if (errno == EINTR) continue;
            die_errno("read --args fd");
        }
        if (n == 0) break;
        len += (size_t)n;
    }
    close(fd);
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
    if (!sub_argv) die("out of memory");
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
        } else if (strcmp(a, "--level-prefix") == 0) {
            g_level_prefix = 1;
            i++;
        } else if (strcmp(a, "--args") == 0) {
            if (i + 1 >= argc) die("--args takes one argument");
            int fd = parse_fd(argv[i + 1], "--args");
            parse_args_fd(fd);
            i += 2;
        } else if (strcmp(a, "--unshare-all") == 0) {
            g_unshare_net = 1;
            g_unshare_pid = 1;
            g_unshare_uts = 1;
            g_unshare_ipc = 1;
            g_unshare_user = 1;
            g_unshare_cgroup = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--unshare-net") == 0) {
            g_unshare_net = 1;
            i++;
        } else if (strcmp(a, "--share-net") == 0) {
            g_unshare_net = 0;
            i++;
        } else if (strcmp(a, "--unshare-pid") == 0) {
            g_unshare_pid = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--unshare-uts") == 0) {
            g_unshare_uts = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--unshare-ipc") == 0) {
            g_unshare_ipc = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--unshare-user") == 0 || strcmp(a, "--unshare-user-try") == 0) {
            g_unshare_user = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--unshare-cgroup") == 0 || strcmp(a, "--unshare-cgroup-try") == 0) {
            g_unshare_cgroup = 1;
            note(a);
            i++;
        } else if (strcmp(a, "--as-pid-1") == 0 ||
                   strcmp(a, "--disable-userns") == 0 ||
                   strcmp(a, "--assert-userns-disabled") == 0) {
            /* On HongMeng Kernel 1.13, userns is already blocked by kernel seccomp. */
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
        } else if (strcmp(a, "--hostname") == 0) {
            if (i + 1 >= argc) die("--hostname takes one argument");
            g_hostname = argv[i + 1];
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
        } else if (strcmp(a, "--sync-fd") == 0) {
            if (i + 1 >= argc) die("--sync-fd takes one argument");
            g_sync_fd = parse_fd(argv[i + 1], "--sync-fd");
            i += 2;
        } else if (strcmp(a, "--seccomp") == 0 || strcmp(a, "--add-seccomp-fd") == 0) {
            if (i + 1 >= argc) die("--seccomp takes one argument");
            if (g_seccomp_count >= MAX_SECCOMP_FDS) die("too many seccomp fds");
            g_seccomp_fds[g_seccomp_count++] = parse_fd(argv[i + 1], a);
            i += 2;
        } else if (strcmp(a, "--lock-file") == 0) {
            if (i + 1 >= argc) die("--lock-file takes one argument");
            if (g_lock_count >= MAX_LOCK_FDS) die("too many --lock-file options");
            g_lock_paths[g_lock_count++] = argv[i + 1];
            i += 2;
        } else if (strcmp(a, "--perms") == 0) {
            if (i + 1 >= argc) die("--perms takes one argument");
            g_next_perms = parse_octal_mode(argv[i + 1], "--perms");
            i += 2;
        } else if (strcmp(a, "--size") == 0) {
            if (i + 1 >= argc) die("--size takes one argument");
            char *end = NULL;
            g_next_size = strtoll(argv[i + 1], &end, 10);
            if (!*argv[i + 1] || (end && *end) || g_next_size < 0) die("invalid --size");
            note(a);
            i += 2;
        } else if (strcmp(a, "--cap-add") == 0) {
            if (i + 1 >= argc) die("--cap-add takes one argument");
            if (strcasecmp(argv[i + 1], "ALL") == 0) {
                g_cap_add_all = 1;
            } else {
                int c = parse_cap_name(argv[i + 1]);
                if (c < 0) die("unknown capability in --cap-add");
                g_cap_add_mask |= (1ULL << c);
            }
            i += 2;
        } else if (strcmp(a, "--cap-drop") == 0) {
            if (i + 1 >= argc) die("--cap-drop takes one argument");
            if (strcasecmp(argv[i + 1], "ALL") == 0) {
                g_cap_add_all = 0;
                g_cap_add_mask = 0;
                g_cap_drop_mask = ~0ULL;
            } else {
                int c = parse_cap_name(argv[i + 1]);
                if (c < 0) die("unknown capability in --cap-drop");
                g_cap_drop_mask |= (1ULL << c);
                g_cap_add_mask &= ~(1ULL << c);
            }
            i += 2;
        } else if (strcmp(a, "--bind") == 0 || strcmp(a, "--dev-bind") == 0) {
            if (i + 2 >= argc) die("mount option takes two arguments");
            struct stat st;
            if (lstat(argv[i + 1], &st) != 0) die_errno(argv[i + 1]);
            add_mount(argv[i + 2], argv[i + 1], MOUNT_RW);
            i += 3;
        } else if (strcmp(a, "--bind-try") == 0 || strcmp(a, "--dev-bind-try") == 0) {
            if (i + 2 >= argc) die("mount option takes two arguments");
            struct stat st;
            if (lstat(argv[i + 1], &st) == 0) add_mount(argv[i + 2], argv[i + 1], MOUNT_RW);
            i += 3;
        } else if (strcmp(a, "--ro-bind") == 0) {
            if (i + 2 >= argc) die("--ro-bind takes two arguments");
            struct stat st;
            if (lstat(argv[i + 1], &st) != 0) die_errno(argv[i + 1]);
            add_mount(argv[i + 2], argv[i + 1], MOUNT_RO);
            i += 3;
        } else if (strcmp(a, "--ro-bind-try") == 0) {
            if (i + 2 >= argc) die("--ro-bind-try takes two arguments");
            struct stat st;
            if (lstat(argv[i + 1], &st) == 0) add_mount(argv[i + 2], argv[i + 1], MOUNT_RO);
            i += 3;
        } else if (strcmp(a, "--bind-fd") == 0 || strcmp(a, "--ro-bind-fd") == 0) {
            if (i + 2 >= argc) die("--bind-fd takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            char fdlink[64], target[PATH_MAX];
            snprintf(fdlink, sizeof(fdlink), "/proc/self/fd/%d", fd);
            ssize_t n = readlink(fdlink, target, sizeof(target) - 1);
            if (n <= 0) die_errno("readlink --bind-fd");
            target[n] = '\0';
            close(fd);
            add_mount(argv[i + 2], target, strcmp(a, "--ro-bind-fd") == 0 ? MOUNT_RO : MOUNT_RW);
            i += 3;
        } else if (strcmp(a, "--remount-ro") == 0) {
            if (i + 1 >= argc) die("--remount-ro takes one argument");
            char *norm = normalize_abs(argv[i + 1]);
            int found = 0;
            for (int m = g_mount_count - 1; m >= 0; m--) {
                if (strcmp(g_mounts[m].dest, norm) == 0) {
                    if (g_mounts[m].type == MOUNT_OVERLAY_RW)
                        g_mounts[m].type = MOUNT_OVERLAY_RO;
                    else
                        g_mounts[m].type = MOUNT_RO;
                    found = 1;
                    break;
                }
            }
            if (!found) {
                char mapped[PATH_MAX];
                if (map_dest_path(norm, 0, mapped, sizeof(mapped), NULL) == 0) {
                    add_mount(norm, mapped, MOUNT_RO);
                } else {
                    add_mount(norm, norm, MOUNT_RO);
                }
            }
            free(norm);
            i += 2;
        } else if (strcmp(a, "--overlay-src") == 0) {
            if (i + 1 >= argc) die("--overlay-src takes one argument");
            struct stat st;
            if (stat(argv[i + 1], &st) != 0 || !S_ISDIR(st.st_mode))
                die_errno("--overlay-src");
            if (g_pending_overlay_count >= MAX_OVERLAY_LOWERS)
                die("too many --overlay-src layers");
            g_pending_overlay_srcs[g_pending_overlay_count++] = normalize_abs(argv[i + 1]);
            i += 2;
        } else if (strcmp(a, "--overlay") == 0) {
            if (i + 3 >= argc) die("--overlay takes three arguments");
            struct stat st;
            if (stat(argv[i + 1], &st) != 0 || !S_ISDIR(st.st_mode))
                die_errno("--overlay rwsrc");
            if (stat(argv[i + 2], &st) != 0 || !S_ISDIR(st.st_mode))
                die_errno("--overlay workdir");
            add_overlay_mount(argv[i + 3], argv[i + 1], 0);
            i += 4;
        } else if (strcmp(a, "--tmp-overlay") == 0) {
            if (i + 1 >= argc) die("--tmp-overlay takes one argument");
            char *upper = make_sub_dir("ovl", 0755);
            add_overlay_mount(argv[i + 1], upper, 0);
            free(upper);
            i += 2;
        } else if (strcmp(a, "--ro-overlay") == 0) {
            if (i + 1 >= argc) die("--ro-overlay takes one argument");
            add_overlay_mount(argv[i + 1], NULL, 1);
            i += 2;
        } else if (strcmp(a, "--tmpfs") == 0) {
            if (i + 1 >= argc) die("--tmpfs takes one argument");
            mode_t mode = consume_perms(0755);
            g_next_size = -1;
            char *d = make_sub_dir("tmpfs", mode);
            add_mount(argv[i + 1], d, MOUNT_RW);
            free(d);
            i += 2;
        } else if (strcmp(a, "--mqueue") == 0) {
            if (i + 1 >= argc) die("--mqueue takes one argument");
            mode_t mode = consume_perms(0755);
            char *d = make_sub_dir("mq", mode);
            add_mount(argv[i + 1], d, MOUNT_RW);
            free(d);
            i += 2;
        } else if (strcmp(a, "--proc") == 0) {
            if (i + 1 >= argc) die("--proc takes one argument");
            add_mount(argv[i + 1], "/proc", MOUNT_RW);
            g_has_proc_mount = 1;
            i += 2;
        } else if (strcmp(a, "--dev") == 0) {
            if (i + 1 >= argc) die("--dev takes one argument");
            add_mount(argv[i + 1], "/dev", MOUNT_RW);
            i += 2;
        } else if (strcmp(a, "--dir") == 0) {
            if (i + 1 >= argc) die("--dir takes one argument");
            mode_t mode = consume_perms(0755);
            char mapped[PATH_MAX];
            if (map_dest_path(argv[i + 1], 1, mapped, sizeof(mapped), NULL) == 0) {
                mkdir_p(mapped, mode);
            } else if (map_dest_path(argv[i + 1], 0, mapped, sizeof(mapped), NULL) == 0) {
                struct stat st;
                if (stat(mapped, &st) == 0 && S_ISDIR(st.st_mode)) {
                    /* Already exists on read-only mount; idempotent per bubblewrap. */
                } else {
                    note(a);
                }
            } else {
                note(a);
            }
            i += 2;
        } else if (strcmp(a, "--file") == 0) {
            if (i + 2 >= argc) die("--file takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            mode_t mode = consume_perms(0666);
            char mapped[PATH_MAX];
            if (map_dest_path(argv[i + 2], 1, mapped, sizeof(mapped), NULL) == 0) {
                char dup[PATH_MAX];
                snprintf(dup, sizeof(dup), "%s", mapped);
                char *slash = strrchr(dup, '/');
                if (slash && slash != dup) {
                    *slash = '\0';
                    mkdir_p(dup, 0755);
                }
                int out = open(mapped, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, mode);
                if (out < 0) die_errno("--file create");
                char buf[8192];
                for (;;) {
                    ssize_t n = read(fd, buf, sizeof(buf));
                    if (n < 0) {
                        if (errno == EINTR) continue;
                        die_errno("--file read");
                    }
                    if (n == 0) break;
                    ssize_t off = 0;
                    while (off < n) {
                        ssize_t w = write(out, buf + off, (size_t)(n - off));
                        if (w < 0) {
                            if (errno == EINTR) continue;
                            die_errno("--file write");
                        }
                        off += w;
                    }
                }
                fchmod(out, mode);
                close(out);
                close(fd);
            } else {
                char *p = materialize_fd(fd, mode);
                add_mount(argv[i + 2], p, MOUNT_RW);
                free(p);
            }
            i += 3;
        } else if (strcmp(a, "--bind-data") == 0) {
            if (i + 2 >= argc) die("--bind-data takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            mode_t mode = consume_perms(0600);
            char *p = materialize_fd(fd, mode);
            add_mount(argv[i + 2], p, MOUNT_RW);
            free(p);
            i += 3;
        } else if (strcmp(a, "--ro-bind-data") == 0) {
            if (i + 2 >= argc) die("--ro-bind-data takes two arguments");
            int fd = parse_fd(argv[i + 1], a);
            mode_t mode = consume_perms(0600);
            char *p = materialize_fd(fd, mode);
            add_mount(argv[i + 2], p, MOUNT_RO);
            free(p);
            i += 3;
        } else if (strcmp(a, "--symlink") == 0) {
            if (i + 2 >= argc) die("--symlink takes two arguments");
            char mapped[PATH_MAX];
            if (map_dest_path(argv[i + 2], 1, mapped, sizeof(mapped), NULL) == 0) {
                char existing[PATH_MAX];
                ssize_t rlen = readlink(mapped, existing, sizeof(existing) - 1);
                if (rlen > 0) {
                    existing[rlen] = '\0';
                    if (strcmp(existing, argv[i + 1]) == 0) {
                        i += 3;
                        continue;
                    }
                }
                char dup[PATH_MAX];
                snprintf(dup, sizeof(dup), "%s", mapped);
                char *slash = strrchr(dup, '/');
                if (slash && slash != dup) {
                    *slash = '\0';
                    mkdir_p(dup, 0755);
                }
                if (symlink(argv[i + 1], mapped) != 0 && errno != EEXIST) {
                    die_errno("--symlink");
                }
            } else if (map_dest_path(argv[i + 2], 0, mapped, sizeof(mapped), NULL) == 0) {
                char existing[PATH_MAX];
                ssize_t rlen = readlink(mapped, existing, sizeof(existing) - 1);
                if (rlen <= 0 || strncmp(existing, argv[i + 1], (size_t)rlen) != 0 ||
                    argv[i + 1][rlen] != '\0') {
                    note(a);
                }
            } else {
                note(a);
            }
            i += 3;
        } else if (strcmp(a, "--chmod") == 0) {
            if (i + 2 >= argc) die("--chmod takes two arguments");
            long mode = parse_octal_mode(argv[i + 1], "--chmod");
            char mapped[PATH_MAX];
            if (map_dest_path(argv[i + 2], 1, mapped, sizeof(mapped), NULL) == 0) {
                if (chmod(mapped, (mode_t)mode) != 0) die_errno("--chmod");
            } else {
                note(a);
            }
            i += 3;
        } else if (strcmp(a, "--uid") == 0 || strcmp(a, "--gid") == 0 ||
                   strcmp(a, "--userns") == 0 || strcmp(a, "--userns2") == 0 ||
                   strcmp(a, "--pidns") == 0 || strcmp(a, "--exec-label") == 0 ||
                   strcmp(a, "--file-label") == 0) {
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

static void drop_capabilities(void) {
    struct __user_cap_header_struct hdr = { _LINUX_CAPABILITY_VERSION_3, 0 };
    struct __user_cap_data_struct cur[2];
    memset(cur, 0, sizeof(cur));
    if (syscall(SYS_capget, &hdr, cur) != 0) {
        if (g_verbose) perror("bwrap(ohos): capget");
        return;
    }

    uint64_t permitted = (uint64_t)cur[0].permitted | ((uint64_t)cur[1].permitted << 32);
    uint64_t keep = 0;
    if (g_cap_add_all) {
        keep = permitted & ~g_cap_drop_mask;
    } else {
        keep = permitted & g_cap_add_mask & ~g_cap_drop_mask;
    }

    prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_CLEAR_ALL, 0, 0, 0);

    struct __user_cap_data_struct next[2];
    memset(next, 0, sizeof(next));
    next[0].effective = (uint32_t)(keep & 0xffffffffULL);
    next[1].effective = (uint32_t)(keep >> 32);
    next[0].permitted = next[0].effective;
    next[1].permitted = next[1].effective;
    next[0].inheritable = next[0].effective;
    next[1].inheritable = next[1].effective;

    if (syscall(SYS_capset, &hdr, next) != 0) {
        if (g_verbose) perror("bwrap(ohos): capset");
        return;
    }

    /* Raise kept caps into ambient set so --cap-add survives execve for non-root. */
    for (int c = 0; c < MAX_CAPS; c++) {
        if (keep & (1ULL << c)) {
            prctl(PR_CAP_AMBIENT, PR_CAP_AMBIENT_RAISE, (unsigned long)c, 0, 0);
        }
    }
}

static void install_hardening_seccomp(void) {
#ifdef __aarch64__
    struct sock_filter filter[64];
    int n = 0;

    /* Validate architecture strictly (fail-closed: KILL_PROCESS on mismatch). */
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch));
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_AARCH64, 1, 0);
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_KILL_PROCESS);

    /* Load syscall number. */
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr));

    /* Block io_uring_* -> ENOSYS (prevents bypassing seccomp & LD_PRELOAD on OHOS). */
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_io_uring_setup, 2, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_io_uring_enter, 1, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_io_uring_register, 0, 1);
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | ENOSYS);

    /* Block ptrace, process_vm_readv, process_vm_writev, kcmp -> EPERM. */
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_ptrace, 3, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_process_vm_readv, 2, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_process_vm_writev, 1, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_kcmp, 0, 1);
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);

    /* Block ioctl(TIOCSTI) and ioctl(TIOCLINUX) -> EPERM. */
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_ioctl, 0, 4);
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[1]));
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, TIOCSTI, 1, 0);
    filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, TIOCLINUX, 0, 1);
    filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);

    if (g_unshare_net) {
        /* Reload nr in case we fell through from ioctl check. */
        filter[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr));
        /* Allowlist AF_UNIX only for socket() and socketpair(); deny all other address families. */
        filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_socket, 1, 0);
        filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_socketpair, 0, 3);
        filter[n++] = (struct sock_filter)BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0]));
        filter[n++] = (struct sock_filter)BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AF_UNIX, 1, 0);
        filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM);
    }

    filter[n++] = (struct sock_filter)BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW);

    struct sock_fprog prog = {
        .len = (unsigned short)n,
        .filter = filter,
    };
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, 0, &prog) != 0) {
        if (g_verbose) perror("bwrap(ohos): seccomp hardening filter");
    }
#endif
}

static void install_user_seccomp_fd(int fd) {
    struct sock_filter insns[4096];
    size_t total = 0;
    size_t max_bytes = sizeof(insns);
    for (;;) {
        if (total == max_bytes) {
            char extra;
            ssize_t r = read(fd, &extra, 1);
            if (r > 0) die("seccomp filter exceeds BPF_MAXINSNS (4096)");
            break;
        }
        ssize_t n = read(fd, ((char *)insns) + total, max_bytes - total);
        if (n < 0) {
            if (errno == EINTR) continue;
            die_errno("read seccomp fd");
        }
        if (n == 0) break;
        total += (size_t)n;
    }
    close(fd);
    if (total == 0 || (total % sizeof(struct sock_filter)) != 0) {
        die("invalid seccomp filter from fd");
    }
    struct sock_fprog prog = {
        .len = (unsigned short)(total / sizeof(struct sock_filter)),
        .filter = insns,
    };
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, 0, &prog) != 0) {
        die_errno("seccomp(SECCOMP_SET_MODE_FILTER)");
    }
}

/* Returns 1 if file is a statically linked ELF (no PT_INTERP), 0 otherwise. */
static int is_static_elf_file(const char *path, int depth) {
    if (!path || depth > 4) return 0;
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;

    unsigned char hdr[256];
    ssize_t n = read(fd, hdr, sizeof(hdr));
    if (n >= 2 && hdr[0] == '#' && hdr[1] == '!') {
        close(fd);
        size_t pos = 2;
        while (pos < (size_t)n && (hdr[pos] == ' ' || hdr[pos] == '\t')) pos++;
        size_t start = pos;
        while (pos < (size_t)n && hdr[pos] != ' ' && hdr[pos] != '\t' &&
               hdr[pos] != '\r' && hdr[pos] != '\n' && hdr[pos] != '\0') {
            pos++;
        }
        if (pos > start && pos - start < PATH_MAX) {
            char interp[PATH_MAX];
            memcpy(interp, hdr + start, pos - start);
            interp[pos - start] = '\0';
            char mapped[PATH_MAX];
            if (g_mount_count > 0 && map_dest_path(interp, 0, mapped, sizeof(mapped), NULL) == 0) {
                return is_static_elf_file(mapped, depth + 1);
            }
            return is_static_elf_file(interp, depth + 1);
        }
        return 0;
    }

    if (n < (ssize_t)sizeof(Elf64_Ehdr) ||
        hdr[0] != ELFMAG0 || hdr[1] != ELFMAG1 || hdr[2] != ELFMAG2 || hdr[3] != ELFMAG3 ||
        hdr[EI_CLASS] != ELFCLASS64) {
        close(fd);
        return 0;
    }

    Elf64_Ehdr eh;
    memcpy(&eh, hdr, sizeof(eh));
    if (eh.e_phnum == 0 || eh.e_phentsize < sizeof(Elf64_Phdr) || eh.e_phnum > 128) {
        close(fd);
        return 0;
    }

    int has_interp = 0;
    for (uint16_t i = 0; i < eh.e_phnum; i++) {
        Elf64_Phdr ph;
        off_t off = (off_t)(eh.e_phoff + (uint64_t)i * eh.e_phentsize);
        if (pread(fd, &ph, sizeof(ph), off) != (ssize_t)sizeof(ph)) break;
        if (ph.p_type == PT_INTERP) {
            has_interp = 1;
            break;
        }
    }
    close(fd);
    return !has_interp;
}

static int resolve_cmd_host_path(const char *cmd, char *out, size_t out_sz) {
    if (!cmd || !*cmd) return -1;
    if (strchr(cmd, '/')) {
        if (g_mount_count > 0 && map_dest_path(cmd, 0, out, out_sz, NULL) == 0) {
            return access(out, X_OK) == 0 ? 0 : -1;
        }
        snprintf(out, out_sz, "%s", cmd);
        return access(out, X_OK) == 0 ? 0 : -1;
    }
    const char *path_env = getenv("PATH");
    if (!path_env) path_env = "/bin:/usr/bin";
    char *copy = strdup(path_env);
    if (!copy) return -1;
    char *save = NULL;
    for (char *dir = strtok_r(copy, ":", &save); dir; dir = strtok_r(NULL, ":", &save)) {
        char cand[PATH_MAX];
        snprintf(cand, sizeof(cand), "%s/%s", *dir ? dir : ".", cmd);
        if (g_mount_count > 0 && map_dest_path(cand, 0, out, out_sz, NULL) == 0) {
            if (access(out, X_OK) == 0) {
                free(copy);
                return 0;
            }
        } else if (access(cand, X_OK) == 0) {
            snprintf(out, out_sz, "%s", cand);
            free(copy);
            return 0;
        }
    }
    free(copy);
    return -1;
}

static void check_static_binary_policy(const char *cmd) {
    if (g_mount_count == 0) return;
    char host_bin[PATH_MAX];
    if (resolve_cmd_host_path(cmd, host_bin, sizeof(host_bin)) != 0) return;
    if (!is_static_elf_file(host_bin, 0)) return;

    const char *pol = getenv("OHOS_BWRAP_STATIC_POLICY");
    if (pol && strcmp(pol, "allow") == 0) return;
    if (pol && strcmp(pol, "deny") == 0) {
        fprintf(stderr,
                "bwrap(ohos): refusing static ELF binary (bypasses LD_PRELOAD fs policy): %s\n",
                host_bin);
        exit(126);
    }
    /* Default policy ("warn" or unset): warn transparently to stderr. */
    fprintf(stderr,
            "bwrap(ohos): warning: static ELF binary bypasses LD_PRELOAD fs policy "
            "(seccomp/caps still enforced): %s\n",
            host_bin);
}

static void setup_preload_env(const char *vcwd) {
    int need_preload = (g_mount_count > 0) || (g_hostname != NULL) || g_unshare_pid || g_unshare_net;
    if (!need_preload) return;

    if (g_mount_count > 0) {
        size_t cap = 1024;
        for (int i = 0; i < g_mount_count; i++) {
            cap += strlen(g_mounts[i].dest) + strlen(g_mounts[i].src) + 16;
            for (int k = 0; k < g_mounts[i].lower_count; k++) {
                cap += strlen(g_mounts[i].lowers[k]) + 2;
            }
        }
        char *val = malloc(cap);
        if (!val) die("out of memory");
        val[0] = '\0';
        size_t pos = 0;
        for (int i = 0; i < g_mount_count; i++) {
            struct mount_entry *m = &g_mounts[i];
            pos += (size_t)snprintf(val + pos, cap - pos, "%s%s\x1f%s\x1f%d",
                                    i ? "\x1e" : "", m->dest, m->src, m->type);
            if (m->type == MOUNT_OVERLAY_RW || m->type == MOUNT_OVERLAY_RO) {
                pos += (size_t)snprintf(val + pos, cap - pos, "\x1f");
                for (int k = 0; k < m->lower_count; k++) {
                    pos += (size_t)snprintf(val + pos, cap - pos, "%s%s",
                                            k ? "\x1d" : "", m->lowers[k]);
                }
            }
        }
        setenv("OHOS_BWRAP_MOUNTS", val, 1);
        free(val);
    } else {
        unsetenv("OHOS_BWRAP_MOUNTS");
    }

    if (vcwd && *vcwd) setenv("OHOS_BWRAP_VCWD", vcwd, 1);
    if (g_hostname && *g_hostname) setenv("OHOS_BWRAP_HOSTNAME", g_hostname, 1);
    if (g_unshare_net) setenv("OHOS_BWRAP_UNSHARE_NET", "1", 1);
    if (g_unshare_pid) setenv("OHOS_BWRAP_UNSHARE_PID", "1", 1);
    if (g_verbose) setenv("OHOS_BWRAP_VERBOSE", "1", 1);

    char pidbuf[32];
    snprintf(pidbuf, sizeof(pidbuf), "%d", (int)getpid());
    setenv("OHOS_BWRAP_ROOT_PID", pidbuf, 1);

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
                if (access(so_path, R_OK) != 0) {
                    /* Fallback for standalone /tmp test builds: sibling libohos_bwrap_fs.so */
                    snprintf(so_path, sizeof(so_path), "%s/libohos_bwrap_fs.so", exe);
                }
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

static void on_sigchld(int sig) {
    (void)sig;
    int saved = errno;
    char b = 1;
    if (g_sigchld_pipe[1] >= 0) {
        ssize_t r = write(g_sigchld_pipe[1], &b, 1);
        (void)r;
    }
    errno = saved;
}

static void on_term_sig(int sig) {
    g_term_sig = sig;
    int saved = errno;
    char b = 2;
    if (g_sigchld_pipe[1] >= 0) {
        ssize_t r = write(g_sigchld_pipe[1], &b, 1);
        (void)r;
    }
    errno = saved;
}

static void acquire_locks(void) {
    for (int i = 0; i < g_lock_count; i++) {
        char mapped[PATH_MAX];
        const char *target = g_lock_paths[i];
        if (g_mount_count > 0 && map_dest_path(target, 0, mapped, sizeof(mapped), NULL) == 0) {
            target = mapped;
        }
        int fd = open(target, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
        if (fd < 0) die_errno("open --lock-file");
        if (flock(fd, LOCK_EX | LOCK_NB) != 0) die_errno("flock --lock-file");
        g_lock_fds[i] = fd;
    }
}

static void exec_sandbox_child(int argc, char **argv, int cmd_idx, const char *vcwd) {
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) {
        die_errno("prctl(PR_SET_NO_NEW_PRIVS)");
    }

    if (g_new_session) setsid();

    if (g_chdir) {
        const char *target = g_chdir;
        char mapped[PATH_MAX];
        if (g_mount_count > 0 && map_dest_path(g_chdir, 0, mapped, sizeof(mapped), NULL) == 0) {
            target = mapped;
        }
        if (chdir(target) != 0) die_errno("chdir");
    }

    setup_preload_env(vcwd);
    check_static_binary_policy(argv[cmd_idx]);

    drop_capabilities();

    install_hardening_seccomp();
    for (int i = 0; i < g_seccomp_count; i++) {
        install_user_seccomp_fd(g_seccomp_fds[i]);
    }

    char **cmd_argv = argv + cmd_idx;
    if (g_argv0) cmd_argv[0] = (char *)g_argv0;

    execvp(argv[cmd_idx], cmd_argv);
    die_errno("execvp");
    (void)argc;
}

int main(int argc, char **argv) {
    const char *v = getenv("BWRAP_SHIM_VERBOSE");
    if (v && *v) g_verbose = 1;

    int cmd_idx = 0;
    parse_args_array(argc - 1, argv + 1, &cmd_idx);
    cmd_idx += 1;

    if (cmd_idx >= argc) die("No command specified");
    if (g_pending_overlay_count > 0) {
        die("--overlay-src specified without a matching --overlay/--tmp-overlay/--ro-overlay");
    }

    /* If --hostname is set and /proc is mounted, materialize /proc/sys/kernel/hostname. */
    if (g_hostname && g_has_proc_mount) {
        char hbuf[256];
        snprintf(hbuf, sizeof(hbuf), "%s\n", g_hostname);
        char *hf = materialize_string(hbuf, 0444);
        add_mount("/proc/sys/kernel/hostname", hf, MOUNT_RO);
        free(hf);
    }

    char *vcwd = NULL;
    if (g_chdir) {
        vcwd = normalize_abs(g_chdir);
    } else {
        char cur[PATH_MAX];
        if (getcwd(cur, sizeof(cur))) vcwd = strdup(cur);
    }

    acquire_locks();

    int need_supervisor = g_tmpdir_created || (g_sync_fd >= 0) || (g_json_fd >= 0) ||
                          (g_lock_count > 0) || g_unshare_pid;

    if (!need_supervisor) {
        if (g_die_with_parent) {
            pid_t orig_ppid = getppid();
            prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0);
            if (getppid() != orig_ppid) _exit(1);
        }
        pid_t pid = getpid();
        if (g_info_fd >= 0) {
            dprintf(g_info_fd, "{\n    \"child-pid\": %d\n}\n", (int)pid);
            close(g_info_fd);
        }
        wait_block_fd(g_userns_block_fd);
        wait_block_fd(g_block_fd);
        exec_sandbox_child(argc, argv, cmd_idx, vcwd);
        return 1;
    }

    /* Supervisor mode: holds locks, sync-fd, subreaper, json-status exit-code, and tmpdir cleanup. */
    prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0);
    if (g_sync_fd >= 0) {
        int fl = fcntl(g_sync_fd, F_GETFD);
        if (fl >= 0) fcntl(g_sync_fd, F_SETFD, fl | FD_CLOEXEC);
    }

    if (pipe2(g_sigchld_pipe, O_CLOEXEC | O_NONBLOCK) != 0) die_errno("pipe2 sigchld");
    int start_pipe[2];
    if (pipe2(start_pipe, O_CLOEXEC) != 0) die_errno("pipe2 start");

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_sigchld;
    sa.sa_flags = SA_RESTART | SA_NOCLDSTOP;
    sigaction(SIGCHLD, &sa, NULL);

    sa.sa_handler = on_term_sig;
    sa.sa_flags = 0;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sigaction(SIGHUP, &sa, NULL);

    if (g_die_with_parent) {
        pid_t orig_ppid = getppid();
        prctl(PR_SET_PDEATHSIG, SIGTERM, 0, 0, 0);
        if (getppid() != orig_ppid) {
            if (g_tmpdir_created) rm_rf_recursive(g_tmpdir);
            _exit(1);
        }
    }

    pid_t sup_pid = getpid();
    pid_t child = fork();
    if (child < 0) {
        if (g_tmpdir_created) rm_rf_recursive(g_tmpdir);
        die_errno("fork");
    }

    if (child == 0) {
        /* Child resets signal handlers and dies if supervisor dies. */
        signal(SIGCHLD, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        signal(SIGHUP, SIG_DFL);

        prctl(PR_SET_PDEATHSIG, SIGKILL, 0, 0, 0);
        if (getppid() != sup_pid) _exit(1);

        close(start_pipe[1]);
        close(g_sigchld_pipe[0]);
        close(g_sigchld_pipe[1]);
        if (g_info_fd >= 0) close(g_info_fd);
        if (g_json_fd >= 0) close(g_json_fd);
        if (g_sync_fd >= 0) close(g_sync_fd);
        if (g_block_fd >= 0) close(g_block_fd);
        if (g_userns_block_fd >= 0) close(g_userns_block_fd);
        for (int i = 0; i < g_lock_count; i++) {
            if (g_lock_fds[i] >= 0) close(g_lock_fds[i]);
        }

        /* Wait until supervisor reports child-pid and clears block-fds. */
        char go;
        while (read(start_pipe[0], &go, 1) < 0 && errno == EINTR) {}
        close(start_pipe[0]);

        exec_sandbox_child(argc, argv, cmd_idx, vcwd);
        _exit(127);
    }

    /* Supervisor closes child-only fds. */
    close(start_pipe[0]);
    for (int i = 0; i < g_seccomp_count; i++) close(g_seccomp_fds[i]);

    if (g_info_fd >= 0) {
        dprintf(g_info_fd, "{\n    \"child-pid\": %d\n}\n", (int)child);
        close(g_info_fd);
        g_info_fd = -1;
    }
    if (g_json_fd >= 0) {
        dprintf(g_json_fd, "{ \"child-pid\": %d }\n", (int)child);
    }

    wait_block_fd(g_userns_block_fd);
    wait_block_fd(g_block_fd);

    /* Release child to exec. */
    char go = 1;
    ssize_t wr = write(start_pipe[1], &go, 1);
    (void)wr;
    close(start_pipe[1]);

    int child_exited = 0;
    int child_status = 0;

    while (!child_exited) {
        struct pollfd pfds[2];
        int nfds = 0;
        pfds[nfds].fd = g_sigchld_pipe[0];
        pfds[nfds].events = POLLIN;
        nfds++;
        if (g_sync_fd >= 0) {
            pfds[nfds].fd = g_sync_fd;
            pfds[nfds].events = POLLIN | POLLHUP | POLLERR;
            nfds++;
        }

        int pr = poll(pfds, (nfds_t)nfds, -1);
        if (pr < 0 && errno != EINTR) break;

        if (pfds[0].revents & POLLIN) {
            char drain[64];
            while (read(g_sigchld_pipe[0], drain, sizeof(drain)) > 0) {}
        }

        if (g_term_sig) {
            int sig = g_term_sig;
            g_term_sig = 0;
            kill(child, sig);
        }

        if (g_sync_fd >= 0 && nfds > 1 && (pfds[1].revents & (POLLIN | POLLHUP | POLLERR | POLLNVAL))) {
            char tmp;
            ssize_t n = read(g_sync_fd, &tmp, 1);
            if (n <= 0 && errno != EAGAIN && errno != EINTR) {
                /* Peer closed sync-fd: terminate sandbox. */
                kill(child, SIGKILL);
                close(g_sync_fd);
                g_sync_fd = -1;
            }
        }

        for (;;) {
            int st = 0;
            pid_t p = waitpid(-1, &st, WNOHANG);
            if (p <= 0) break;
            if (p == child) {
                child_exited = 1;
                child_status = st;
            }
        }
    }

    /* Reap and terminate any orphaned descendants reparented via PR_SET_CHILD_SUBREAPER. */
    if (g_unshare_pid) {
        pid_t my_pid = getpid();
        for (int pass = 0; pass < 4; pass++) {
            int killed_any = 0;
            DIR *pd = opendir("/proc");
            if (pd) {
                struct dirent *ent;
                while ((ent = readdir(pd)) != NULL) {
                    if (!isdigit((unsigned char)ent->d_name[0])) continue;
                    pid_t p = (pid_t)atoi(ent->d_name);
                    if (p <= 1 || p == my_pid) continue;
                    char sp[64];
                    snprintf(sp, sizeof(sp), "/proc/%d/stat", (int)p);
                    int sfd = open(sp, O_RDONLY | O_CLOEXEC);
                    if (sfd < 0) continue;
                    char sbuf[512];
                    ssize_t sn = read(sfd, sbuf, sizeof(sbuf) - 1);
                    close(sfd);
                    if (sn <= 0) continue;
                    sbuf[sn] = '\0';
                    char *rp = strrchr(sbuf, ')');
                    if (!rp || !rp[1]) continue;
                    char stc = 0;
                    int ppid = 0;
                    if (sscanf(rp + 2, "%c %d", &stc, &ppid) == 2 && ppid == (int)my_pid) {
                        kill(p, SIGKILL);
                        killed_any = 1;
                    }
                }
                closedir(pd);
            }
            int st = 0;
            while (waitpid(-1, &st, WNOHANG) > 0) {}
            if (!killed_any) break;
            usleep(10000);
        }
        int st = 0;
        while (waitpid(-1, &st, WNOHANG) > 0) {}
    }

    int exit_code = 0;
    if (WIFEXITED(child_status)) {
        exit_code = WEXITSTATUS(child_status);
    } else if (WIFSIGNALED(child_status)) {
        exit_code = 128 + WTERMSIG(child_status);
    } else {
        exit_code = 1;
    }

    if (g_json_fd >= 0) {
        dprintf(g_json_fd, "{ \"exit-code\": %d }\n", exit_code);
        close(g_json_fd);
    }
    if (g_sync_fd >= 0) close(g_sync_fd);
    for (int i = 0; i < g_lock_count; i++) {
        if (g_lock_fds[i] >= 0) close(g_lock_fds[i]);
    }
    close(g_sigchld_pipe[0]);
    close(g_sigchld_pipe[1]);

    if (g_tmpdir_created) {
        rm_rf_recursive(g_tmpdir);
    }
    free(vcwd);

    if (WIFSIGNALED(child_status)) {
        int sig = WTERMSIG(child_status);
        signal(sig, SIG_DFL);
        raise(sig);
    }
    return exit_code;
}
