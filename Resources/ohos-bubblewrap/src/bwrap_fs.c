#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <dlfcn.h>
#include <elf.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>
#include <utime.h>

extern char **environ;

#ifndef SYS_openat2
#define SYS_openat2 437
#endif
#ifndef SYS_faccessat2
#define SYS_faccessat2 439
#endif
#ifndef SYS_statx
#define SYS_statx 291
#endif
#ifndef RESOLVE_NO_SYMLINKS
#define RESOLVE_NO_SYMLINKS 0x04
#endif

struct statx;

struct bwrap_open_how {
    uint64_t flags;
    uint64_t mode;
    uint64_t resolve;
};

#define MAX_MOUNTS 256
#define MAX_OVERLAY_LOWERS 32
#define MAX_TRACKED_FDS 1024
#define MAX_OVL_DIRS 64
#define MAX_SYMLINK_DEPTH 40
#define BWRAP_RESOLVE_NO_MUTATE 0x40000000

enum mount_type {
    MOUNT_RW = 0,
    MOUNT_RO = 1,
    MOUNT_OVERLAY_RW = 2,
    MOUNT_OVERLAY_RO = 3,
};

struct mount_rule {
    char *dest;
    size_t dest_len;
    char *src;      /* normal src, or overlay upperdir */
    size_t src_len;
    char *real_src; /* canonicalized src / upperdir */
    size_t real_src_len;
    int type;
    int ro;
    char *lowers[MAX_OVERLAY_LOWERS];
    size_t lower_lens[MAX_OVERLAY_LOWERS];
    char *real_lowers[MAX_OVERLAY_LOWERS];
    size_t real_lower_lens[MAX_OVERLAY_LOWERS];
    int lower_count;
};

struct synth_dir_state {
    DIR *dirp;
    struct dirent *entries;
    size_t count;
    size_t pos;
};

static struct mount_rule g_rules[MAX_MOUNTS];
static int g_rule_count = 0;
static int g_active = 0;
static int g_any_policy = 0;
static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;
static __thread int g_in_hook = 0;

static char *g_mounts_env = NULL;
static char *g_so_path = NULL;
static char *g_hostname = NULL;
static int g_unshare_net = 0;
static int g_unshare_pid = 0;
static pid_t g_root_pid = 0;
static int g_verbose = 0;
static char *g_static_policy = NULL;

static pthread_mutex_t g_vcwd_mu = PTHREAD_MUTEX_INITIALIZER;
static char g_vcwd[PATH_MAX] = "";
static int g_vcwd_valid = 0;

static pthread_mutex_t g_vfd_mu = PTHREAD_MUTEX_INITIALIZER;
static char *g_vfd_paths[MAX_TRACKED_FDS];

static pthread_mutex_t g_sdir_mu = PTHREAD_MUTEX_INITIALIZER;
static struct synth_dir_state g_sdirs[MAX_OVL_DIRS];
static int g_sdir_count = 0;

/* Real libc function pointers */
static int (*real_open)(const char *, int, ...) = NULL;
static int (*real_openat)(int, const char *, int, ...) = NULL;
static FILE *(*real_fopen)(const char *, const char *) = NULL;
static FILE *(*real_freopen)(const char *, const char *, FILE *) = NULL;
static int (*real_unlink)(const char *) = NULL;
static int (*real_unlinkat)(int, const char *, int) = NULL;
static int (*real_rmdir)(const char *) = NULL;
static int (*real_mkdir)(const char *, mode_t) = NULL;
static int (*real_mkdirat)(int, const char *, mode_t) = NULL;
static int (*real_rename)(const char *, const char *) = NULL;
static int (*real_renameat)(int, const char *, int, const char *) = NULL;
static int (*real_renameat2)(int, const char *, int, const char *, unsigned int) = NULL;
static int (*real_chmod)(const char *, mode_t) = NULL;
static int (*real_fchmodat)(int, const char *, mode_t, int) = NULL;
static int (*real_chown)(const char *, uid_t, gid_t) = NULL;
static int (*real_lchown)(const char *, uid_t, gid_t) = NULL;
static int (*real_fchownat)(int, const char *, uid_t, gid_t, int) = NULL;
static int (*real_truncate)(const char *, off_t) = NULL;
static int (*real_symlink)(const char *, const char *) = NULL;
static int (*real_symlinkat)(const char *, int, const char *) = NULL;
static int (*real_link)(const char *, const char *) = NULL;
static int (*real_linkat)(int, const char *, int, const char *, int) = NULL;
static int (*real_stat)(const char *, struct stat *) = NULL;
static int (*real_lstat)(const char *, struct stat *) = NULL;
static int (*real_fstatat)(int, const char *, struct stat *, int) = NULL;
static int (*real_statx)(int, const char *, int, unsigned int, void *) = NULL;
static int (*real_access)(const char *, int) = NULL;
static int (*real_faccessat)(int, const char *, int, int) = NULL;
static ssize_t (*real_readlink)(const char *, char *, size_t) = NULL;
static ssize_t (*real_readlinkat)(int, const char *, char *, size_t) = NULL;
static char *(*real_realpath)(const char *, char *) = NULL;
static DIR *(*real_opendir)(const char *) = NULL;
static struct dirent *(*real_readdir)(DIR *) = NULL;
static void (*real_rewinddir)(DIR *) = NULL;
static int (*real_closedir)(DIR *) = NULL;
static int (*real_chdir)(const char *) = NULL;
static int (*real_fchdir)(int) = NULL;
static char *(*real_getcwd)(char *, size_t) = NULL;
static int (*real_close)(int) = NULL;
static int (*real_dup)(int) = NULL;
static int (*real_dup2)(int, int) = NULL;
static int (*real_dup3)(int, int, int) = NULL;
static int (*real_fcntl)(int, int, ...) = NULL;
static int (*real_mknod)(const char *, mode_t, dev_t) = NULL;
static int (*real_mknodat)(int, const char *, mode_t, dev_t) = NULL;
static int (*real_mkfifo)(const char *, mode_t) = NULL;
static int (*real_mkfifoat)(int, const char *, mode_t) = NULL;
static int (*real_utime)(const char *, const struct utimbuf *) = NULL;
static int (*real_utimes)(const char *, const struct timeval[2]) = NULL;
static int (*real_lutimes)(const char *, const struct timeval[2]) = NULL;
static int (*real_futimesat)(int, const char *, const struct timeval[2]) = NULL;
static int (*real_utimensat)(int, const char *, const struct timespec[2], int) = NULL;
static int (*real_statfs)(const char *, struct statfs *) = NULL;
static int (*real_statvfs)(const char *, struct statvfs *) = NULL;
static ssize_t (*real_getxattr)(const char *, const char *, void *, size_t) = NULL;
static ssize_t (*real_lgetxattr)(const char *, const char *, void *, size_t) = NULL;
static int (*real_setxattr)(const char *, const char *, const void *, size_t, int) = NULL;
static int (*real_lsetxattr)(const char *, const char *, const void *, size_t, int) = NULL;
static ssize_t (*real_listxattr)(const char *, char *, size_t) = NULL;
static ssize_t (*real_llistxattr)(const char *, char *, size_t) = NULL;
static int (*real_removexattr)(const char *, const char *) = NULL;
static int (*real_lremovexattr)(const char *, const char *) = NULL;
static int (*real_mkstemp)(char *) = NULL;
static int (*real_mkostemp)(char *, int) = NULL;
static int (*real_mkstemps)(char *, int) = NULL;
static int (*real_mkostemps)(char *, int, int) = NULL;
static char *(*real_mkdtemp)(char *) = NULL;
static int (*real_execve)(const char *, char *const[], char *const[]) = NULL;
static int (*real_execveat)(int, const char *, char *const[], char *const[], int) = NULL;
static int (*real_posix_spawn)(pid_t *, const char *, const posix_spawn_file_actions_t *,
                               const posix_spawnattr_t *, char *const[], char *const[]) = NULL;
static int (*real_posix_spawnp)(pid_t *, const char *, const posix_spawn_file_actions_t *,
                                const posix_spawnattr_t *, char *const[], char *const[]) = NULL;
static int (*real_addopen)(posix_spawn_file_actions_t *, int, const char *, int, mode_t) = NULL;
static int (*real_addchdir_np)(posix_spawn_file_actions_t *, const char *) = NULL;
static FILE *(*real_popen)(const char *, const char *) = NULL;
static void *(*real_dlopen)(const char *, int) = NULL;
static int (*real_bind)(int, const struct sockaddr *, socklen_t) = NULL;
static int (*real_connect)(int, const struct sockaddr *, socklen_t) = NULL;
static int (*real_gethostname)(char *, size_t) = NULL;
static int (*real_uname)(struct utsname *) = NULL;
static int (*real_kill)(pid_t, int) = NULL;
static long (*real_syscall)(long, ...) = NULL;

static void resolve_reals_once(void) {
    real_open = dlsym(RTLD_NEXT, "open");
    real_openat = dlsym(RTLD_NEXT, "openat");
    real_fopen = dlsym(RTLD_NEXT, "fopen");
    real_freopen = dlsym(RTLD_NEXT, "freopen");
    real_unlink = dlsym(RTLD_NEXT, "unlink");
    real_unlinkat = dlsym(RTLD_NEXT, "unlinkat");
    real_rmdir = dlsym(RTLD_NEXT, "rmdir");
    real_mkdir = dlsym(RTLD_NEXT, "mkdir");
    real_mkdirat = dlsym(RTLD_NEXT, "mkdirat");
    real_rename = dlsym(RTLD_NEXT, "rename");
    real_renameat = dlsym(RTLD_NEXT, "renameat");
    real_renameat2 = dlsym(RTLD_NEXT, "renameat2");
    real_chmod = dlsym(RTLD_NEXT, "chmod");
    real_fchmodat = dlsym(RTLD_NEXT, "fchmodat");
    real_chown = dlsym(RTLD_NEXT, "chown");
    real_lchown = dlsym(RTLD_NEXT, "lchown");
    real_fchownat = dlsym(RTLD_NEXT, "fchownat");
    real_truncate = dlsym(RTLD_NEXT, "truncate");
    real_symlink = dlsym(RTLD_NEXT, "symlink");
    real_symlinkat = dlsym(RTLD_NEXT, "symlinkat");
    real_link = dlsym(RTLD_NEXT, "link");
    real_linkat = dlsym(RTLD_NEXT, "linkat");
    real_stat = dlsym(RTLD_NEXT, "stat");
    real_lstat = dlsym(RTLD_NEXT, "lstat");
    real_fstatat = dlsym(RTLD_NEXT, "fstatat");
    real_statx = dlsym(RTLD_NEXT, "statx");
    real_access = dlsym(RTLD_NEXT, "access");
    real_faccessat = dlsym(RTLD_NEXT, "faccessat");
    real_readlink = dlsym(RTLD_NEXT, "readlink");
    real_readlinkat = dlsym(RTLD_NEXT, "readlinkat");
    real_realpath = dlsym(RTLD_NEXT, "realpath");
    real_opendir = dlsym(RTLD_NEXT, "opendir");
    real_readdir = dlsym(RTLD_NEXT, "readdir");
    real_rewinddir = dlsym(RTLD_NEXT, "rewinddir");
    real_closedir = dlsym(RTLD_NEXT, "closedir");
    real_chdir = dlsym(RTLD_NEXT, "chdir");
    real_fchdir = dlsym(RTLD_NEXT, "fchdir");
    real_getcwd = dlsym(RTLD_NEXT, "getcwd");
    real_close = dlsym(RTLD_NEXT, "close");
    real_dup = dlsym(RTLD_NEXT, "dup");
    real_dup2 = dlsym(RTLD_NEXT, "dup2");
    real_dup3 = dlsym(RTLD_NEXT, "dup3");
    real_fcntl = dlsym(RTLD_NEXT, "fcntl");
    real_mknod = dlsym(RTLD_NEXT, "mknod");
    real_mknodat = dlsym(RTLD_NEXT, "mknodat");
    real_mkfifo = dlsym(RTLD_NEXT, "mkfifo");
    real_mkfifoat = dlsym(RTLD_NEXT, "mkfifoat");
    real_utime = dlsym(RTLD_NEXT, "utime");
    real_utimes = dlsym(RTLD_NEXT, "utimes");
    real_lutimes = dlsym(RTLD_NEXT, "lutimes");
    real_futimesat = dlsym(RTLD_NEXT, "futimesat");
    real_utimensat = dlsym(RTLD_NEXT, "utimensat");
    real_statfs = dlsym(RTLD_NEXT, "statfs");
    real_statvfs = dlsym(RTLD_NEXT, "statvfs");
    real_getxattr = dlsym(RTLD_NEXT, "getxattr");
    real_lgetxattr = dlsym(RTLD_NEXT, "lgetxattr");
    real_setxattr = dlsym(RTLD_NEXT, "setxattr");
    real_lsetxattr = dlsym(RTLD_NEXT, "lsetxattr");
    real_listxattr = dlsym(RTLD_NEXT, "listxattr");
    real_llistxattr = dlsym(RTLD_NEXT, "llistxattr");
    real_removexattr = dlsym(RTLD_NEXT, "removexattr");
    real_lremovexattr = dlsym(RTLD_NEXT, "lremovexattr");
    real_mkstemp = dlsym(RTLD_NEXT, "mkstemp");
    real_mkostemp = dlsym(RTLD_NEXT, "mkostemp");
    real_mkstemps = dlsym(RTLD_NEXT, "mkstemps");
    real_mkostemps = dlsym(RTLD_NEXT, "mkostemps");
    real_mkdtemp = dlsym(RTLD_NEXT, "mkdtemp");
    real_execve = dlsym(RTLD_NEXT, "execve");
    real_execveat = dlsym(RTLD_NEXT, "execveat");
    real_posix_spawn = dlsym(RTLD_NEXT, "posix_spawn");
    real_posix_spawnp = dlsym(RTLD_NEXT, "posix_spawnp");
    real_addopen = dlsym(RTLD_NEXT, "posix_spawn_file_actions_addopen");
    real_addchdir_np = dlsym(RTLD_NEXT, "posix_spawn_file_actions_addchdir_np");
    real_popen = dlsym(RTLD_NEXT, "popen");
    real_dlopen = dlsym(RTLD_NEXT, "dlopen");
    real_bind = dlsym(RTLD_NEXT, "bind");
    real_connect = dlsym(RTLD_NEXT, "connect");
    real_gethostname = dlsym(RTLD_NEXT, "gethostname");
    real_uname = dlsym(RTLD_NEXT, "uname");
    real_kill = dlsym(RTLD_NEXT, "kill");
    real_syscall = dlsym(RTLD_NEXT, "syscall");
}

static int path_prefix_match(const char *path, const char *prefix, size_t plen) {
    if (plen == 0) return 0;
    if (plen == 1 && prefix[0] == '/') return path[0] == '/';
    return strncmp(path, prefix, plen) == 0 && (path[plen] == '\0' || path[plen] == '/');
}

static int host_to_virtual(const char *host_path, char *virt_out, size_t sz) {
    if (!host_path || !*host_path) return -1;
    int best_idx = -1;
    size_t best_len = 0;

    for (int i = 0; i < g_rule_count; i++) {
        struct mount_rule *r = &g_rules[i];
        if (r->real_src_len > 0 && path_prefix_match(host_path, r->real_src, r->real_src_len)) {
            if (r->real_src_len >= best_len) {
                best_len = r->real_src_len;
                best_idx = i;
            }
        }
        if (r->src_len > 0 && path_prefix_match(host_path, r->src, r->src_len)) {
            if (r->src_len >= best_len) {
                best_len = r->src_len;
                best_idx = i;
            }
        }
        for (int k = 0; k < r->lower_count; k++) {
            if (r->real_lower_lens[k] > 0 &&
                path_prefix_match(host_path, r->real_lowers[k], r->real_lower_lens[k])) {
                if (r->real_lower_lens[k] >= best_len) {
                    best_len = r->real_lower_lens[k];
                    best_idx = i;
                }
            }
            if (r->lower_lens[k] > 0 &&
                path_prefix_match(host_path, r->lowers[k], r->lower_lens[k])) {
                if (r->lower_lens[k] >= best_len) {
                    best_len = r->lower_lens[k];
                    best_idx = i;
                }
            }
        }
    }

    if (best_idx < 0) return -1;
    struct mount_rule *best = &g_rules[best_idx];
    const char *suf = (best_len == 1 && host_path[0] == '/') ? host_path : host_path + best_len;
    int n;
    if (best->dest_len == 1 && best->dest[0] == '/') {
        n = snprintf(virt_out, sz, "%s", suf[0] ? suf : "/");
    } else if (!*suf) {
        n = snprintf(virt_out, sz, "%s", best->dest);
    } else if (suf[0] == '/') {
        n = snprintf(virt_out, sz, "%s%s", best->dest, suf);
    } else {
        n = snprintf(virt_out, sz, "%s/%s", best->dest, suf);
    }
    return (n >= 0 && (size_t)n < sz) ? 0 : -1;
}

static void init_bwrap_fs_once(void) {
    resolve_reals_once();

    const char *so = getenv("OHOS_BWRAP_SO");
    if (so && *so) g_so_path = strdup(so);
    const char *hn = getenv("OHOS_BWRAP_HOSTNAME");
    if (hn && *hn) g_hostname = strdup(hn);
    const char *unet = getenv("OHOS_BWRAP_UNSHARE_NET");
    if (unet && unet[0] == '1') g_unshare_net = 1;
    const char *upid = getenv("OHOS_BWRAP_UNSHARE_PID");
    if (upid && upid[0] == '1') g_unshare_pid = 1;
    const char *rpid = getenv("OHOS_BWRAP_ROOT_PID");
    if (rpid && *rpid) g_root_pid = (pid_t)atoi(rpid);
    const char *vb = getenv("OHOS_BWRAP_VERBOSE");
    if (vb && vb[0] == '1') g_verbose = 1;
    const char *sp = getenv("OHOS_BWRAP_STATIC_POLICY");
    if (sp && *sp) g_static_policy = strdup(sp);

    const char *env = getenv("OHOS_BWRAP_MOUNTS");
    if (env && *env) {
        g_mounts_env = strdup(env);
        char *copy = strdup(env);
        if (copy) {
            g_in_hook++;
            char *rec_save = NULL;
            char *rec = strtok_r(copy, "\x1e", &rec_save);
            while (rec && g_rule_count < MAX_MOUNTS) {
                char *f1 = rec;
                char *sep1 = strchr(f1, '\x1f');
                if (sep1) {
                    *sep1 = '\0';
                    char *f2 = sep1 + 1;
                    char *sep2 = strchr(f2, '\x1f');
                    if (sep2) {
                        *sep2 = '\0';
                        char *f3 = sep2 + 1;
                        char *sep3 = strchr(f3, '\x1f');
                        char *f4 = NULL;
                        if (sep3) {
                            *sep3 = '\0';
                            f4 = sep3 + 1;
                        }
                        struct mount_rule *r = &g_rules[g_rule_count++];
                        memset(r, 0, sizeof(*r));
                        r->dest = strdup(f1);
                        r->dest_len = strlen(r->dest);
                        r->src = strdup(f2);
                        r->src_len = strlen(r->src);
                        if (r->src_len > 0) {
                            r->real_src = real_realpath ? real_realpath(r->src, NULL) : realpath(r->src, NULL);
                            if (!r->real_src) r->real_src = strdup(r->src);
                            r->real_src_len = strlen(r->real_src);
                        } else {
                            r->real_src = strdup("");
                            r->real_src_len = 0;
                        }
                        r->type = atoi(f3);
                        r->ro = (r->type == MOUNT_RO || r->type == MOUNT_OVERLAY_RO);
                        if (f4 && *f4 && (r->type == MOUNT_OVERLAY_RW || r->type == MOUNT_OVERLAY_RO)) {
                            char *lsave = NULL;
                            for (char *lt = strtok_r(f4, "\x1d", &lsave);
                                 lt && r->lower_count < MAX_OVERLAY_LOWERS;
                                 lt = strtok_r(NULL, "\x1d", &lsave)) {
                                int k = r->lower_count++;
                                r->lowers[k] = strdup(lt);
                                r->lower_lens[k] = strlen(lt);
                                r->real_lowers[k] = real_realpath ? real_realpath(lt, NULL) : realpath(lt, NULL);
                                if (!r->real_lowers[k]) r->real_lowers[k] = strdup(lt);
                                r->real_lower_lens[k] = strlen(r->real_lowers[k]);
                            }
                        }
                    }
                }
                rec = strtok_r(NULL, "\x1e", &rec_save);
            }
            g_in_hook--;
            free(copy);
        }
        if (g_rule_count > 0) g_active = 1;
    }

    const char *vcwd_env = getenv("OHOS_BWRAP_VCWD");
    if (vcwd_env && vcwd_env[0] == '/') {
        snprintf(g_vcwd, sizeof(g_vcwd), "%s", vcwd_env);
        g_vcwd_valid = 1;
    } else if (g_active && real_getcwd) {
        char hcwd[PATH_MAX];
        g_in_hook++;
        if (real_getcwd(hcwd, sizeof(hcwd))) {
            if (host_to_virtual(hcwd, g_vcwd, sizeof(g_vcwd)) == 0) {
                g_vcwd_valid = 1;
            }
        }
        g_in_hook--;
    }

    g_any_policy = g_active || (g_hostname != NULL) || g_unshare_net || g_unshare_pid;
}

__attribute__((constructor))
static void ctor_init(void) {
    pthread_once(&g_init_once, init_bwrap_fs_once);
}

static void ensure_init(void) {
    pthread_once(&g_init_once, init_bwrap_fs_once);
}

/* Virtual FD tracking */
static void vfd_set(int fd, const char *vpath) {
    if (fd < 0 || fd >= MAX_TRACKED_FDS || !vpath) return;
    char *copy = strdup(vpath);
    if (!copy) return;
    pthread_mutex_lock(&g_vfd_mu);
    free(g_vfd_paths[fd]);
    g_vfd_paths[fd] = copy;
    pthread_mutex_unlock(&g_vfd_mu);
}

static void vfd_clear(int fd) {
    if (fd < 0 || fd >= MAX_TRACKED_FDS) return;
    pthread_mutex_lock(&g_vfd_mu);
    free(g_vfd_paths[fd]);
    g_vfd_paths[fd] = NULL;
    pthread_mutex_unlock(&g_vfd_mu);
}

static void vfd_dup(int oldfd, int newfd) {
    if (oldfd < 0 || oldfd >= MAX_TRACKED_FDS || newfd < 0 || newfd >= MAX_TRACKED_FDS) return;
    if (oldfd == newfd) return;
    pthread_mutex_lock(&g_vfd_mu);
    free(g_vfd_paths[newfd]);
    g_vfd_paths[newfd] = g_vfd_paths[oldfd] ? strdup(g_vfd_paths[oldfd]) : NULL;
    pthread_mutex_unlock(&g_vfd_mu);
}

static int vfd_get(int fd, char *out, size_t sz) {
    if (fd < 0 || fd >= MAX_TRACKED_FDS) return -1;
    int ok = -1;
    pthread_mutex_lock(&g_vfd_mu);
    if (g_vfd_paths[fd]) {
        int n = snprintf(out, sz, "%s", g_vfd_paths[fd]);
        if (n >= 0 && (size_t)n < sz) ok = 0;
    }
    pthread_mutex_unlock(&g_vfd_mu);
    return ok;
}

static int get_virtual_cwd(char *out, size_t sz) {
    pthread_mutex_lock(&g_vcwd_mu);
    if (g_vcwd_valid) {
        int n = snprintf(out, sz, "%s", g_vcwd);
        pthread_mutex_unlock(&g_vcwd_mu);
        return (n >= 0 && (size_t)n < sz) ? 0 : -1;
    }
    pthread_mutex_unlock(&g_vcwd_mu);

    char hcwd[PATH_MAX];
    g_in_hook++;
    char *r = real_getcwd ? real_getcwd(hcwd, sizeof(hcwd)) : NULL;
    g_in_hook--;
    if (!r) return -1;

    char vbuf[PATH_MAX];
    if (g_active && host_to_virtual(hcwd, vbuf, sizeof(vbuf)) == 0) {
        pthread_mutex_lock(&g_vcwd_mu);
        snprintf(g_vcwd, sizeof(g_vcwd), "%s", vbuf);
        g_vcwd_valid = 1;
        pthread_mutex_unlock(&g_vcwd_mu);
        int n = snprintf(out, sz, "%s", vbuf);
        return (n >= 0 && (size_t)n < sz) ? 0 : -1;
    }
    int n = snprintf(out, sz, "%s", hcwd);
    return (n >= 0 && (size_t)n < sz) ? 0 : -1;
}

static void set_virtual_cwd(const char *vpath) {
    if (!vpath || vpath[0] != '/') return;
    pthread_mutex_lock(&g_vcwd_mu);
    snprintf(g_vcwd, sizeof(g_vcwd), "%s", vpath);
    g_vcwd_valid = 1;
    pthread_mutex_unlock(&g_vcwd_mu);
}

/* PID sandbox membership check (used under --unshare-pid) */
static int is_sandbox_pid(pid_t target) {
    if (!g_unshare_pid || g_root_pid <= 0) return 1;
    if (target <= 0) return 0;
    pid_t self = getpid();
    if (target == self || target == g_root_pid) return 1;

    pid_t cur = target;
    g_in_hook++;
    for (int depth = 0; depth < 64; depth++) {
        if (cur == g_root_pid) {
            g_in_hook--;
            return 1;
        }
        if (cur <= 1) break;
        char stat_path[64];
        snprintf(stat_path, sizeof(stat_path), "/proc/%d/stat", (int)cur);
        int fd = real_open ? real_open(stat_path, O_RDONLY | O_CLOEXEC) : -1;
        if (fd < 0) break;
        char buf[512];
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        if (real_close) real_close(fd);
        else close(fd);
        if (n <= 0) break;
        buf[n] = '\0';
        char *rparen = strrchr(buf, ')');
        if (!rparen || !rparen[1]) break;
        char state = 0;
        int ppid = 0;
        if (sscanf(rparen + 2, "%c %d", &state, &ppid) != 2) break;
        if (ppid <= 1 || ppid == (int)cur) break;
        cur = (pid_t)ppid;
    }
    g_in_hook--;
    return 0;
}

static int check_proc_pid_path(const char *vnorm) {
    if (!g_unshare_pid || g_root_pid <= 0) return 0;
    if (strncmp(vnorm, "/proc/", 6) != 0) return 0;
    const char *p = vnorm + 6;
    if (!isdigit((unsigned char)*p)) return 0;
    char *end = NULL;
    long v = strtol(p, &end, 10);
    if (end && (*end == '\0' || *end == '/') && v > 0) {
        if (!is_sandbox_pid((pid_t)v)) {
            errno = ENOENT;
            return -1;
        }
    }
    return 0;
}

static int normalize_abs_str(const char *raw, char *out, size_t out_sz) {
    const char *segs[256];
    int seg_lens[256];
    int nseg = 0;
    const char *p = raw;
    while (*p) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *start = p;
        while (*p && *p != '/') p++;
        int len = (int)(p - start);
        if (len == 1 && start[0] == '.') {
            continue;
        } else if (len == 2 && start[0] == '.' && start[1] == '.') {
            if (nseg > 0) nseg--;
        } else if (nseg < 256) {
            segs[nseg] = start;
            seg_lens[nseg] = len;
            nseg++;
        } else {
            return -1;
        }
    }
    if (nseg == 0) {
        if (out_sz < 2) return -1;
        out[0] = '/';
        out[1] = '\0';
        return 0;
    }
    size_t pos = 0;
    for (int i = 0; i < nseg; i++) {
        if (pos + 1 + (size_t)seg_lens[i] >= out_sz) return -1;
        out[pos++] = '/';
        memcpy(out + pos, segs[i], (size_t)seg_lens[i]);
        pos += (size_t)seg_lens[i];
    }
    out[pos] = '\0';
    return 0;
}

static int normalize_path(int dirfd, const char *path, char *out, size_t out_sz) {
    if (!path || !*path) {
        errno = ENOENT;
        return -1;
    }
    char raw[PATH_MAX * 2];
    if (path[0] == '/') {
        int n = snprintf(raw, sizeof(raw), "%s", path);
        if (n < 0 || (size_t)n >= sizeof(raw)) {
            errno = ENAMETOOLONG;
            return -1;
        }
    } else {
        char base[PATH_MAX];
        if (dirfd == AT_FDCWD) {
            if (get_virtual_cwd(base, sizeof(base)) != 0) {
                errno = EACCES;
                return -1;
            }
        } else {
            if (vfd_get(dirfd, base, sizeof(base)) != 0) {
                char fdlink[64], hbase[PATH_MAX];
                snprintf(fdlink, sizeof(fdlink), "/proc/self/fd/%d", dirfd);
                g_in_hook++;
                ssize_t n = real_readlink ? real_readlink(fdlink, hbase, sizeof(hbase) - 1) : -1;
                g_in_hook--;
                if (n <= 0) {
                    errno = EBADF;
                    return -1;
                }
                hbase[n] = '\0';
                if (host_to_virtual(hbase, base, sizeof(base)) != 0) {
                    snprintf(base, sizeof(base), "%s", hbase);
                }
            }
        }
        int n = snprintf(raw, sizeof(raw), "%s/%s", base, path);
        if (n < 0 || (size_t)n >= sizeof(raw)) {
            errno = ENAMETOOLONG;
            return -1;
        }
    }
    if (normalize_abs_str(raw, out, out_sz) != 0) {
        errno = ENAMETOOLONG;
        return -1;
    }
    return 0;
}

/* Recursively canonicalize host path including dangling symlinks (prevents escape). */
static int resolve_host_target(const char *path, int follow_leaf, char *out, size_t out_sz, int depth) {
    if (depth > MAX_SYMLINK_DEPTH) {
        errno = ELOOP;
        return -1;
    }
    if (!path || path[0] != '/') {
        errno = EACCES;
        return -1;
    }
    if (strcmp(path, "/") == 0) {
        if (out_sz < 2) { errno = ENAMETOOLONG; return -1; }
        out[0] = '/';
        out[1] = '\0';
        return 0;
    }

    if (follow_leaf && real_realpath) {
        char rp[PATH_MAX];
        if (real_realpath(path, rp)) {
            int n = snprintf(out, out_sz, "%s", rp);
            if (n < 0 || (size_t)n >= out_sz) { errno = ENAMETOOLONG; return -1; }
            return 0;
        }
        if (errno == ELOOP) return -1;
    }

    /* Split into parent and leaf */
    char dup[PATH_MAX];
    int dn = snprintf(dup, sizeof(dup), "%s", path);
    if (dn < 0 || (size_t)dn >= sizeof(dup)) { errno = ENAMETOOLONG; return -1; }
    size_t len = (size_t)dn;
    while (len > 1 && dup[len - 1] == '/') dup[--len] = '\0';

    char *slash = strrchr(dup, '/');
    const char *leaf = slash ? slash + 1 : dup;
    char parent[PATH_MAX];
    if (!slash || slash == dup) {
        strcpy(parent, "/");
    } else {
        size_t plen = (size_t)(slash - dup);
        memcpy(parent, dup, plen);
        parent[plen] = '\0';
    }

    char real_parent[PATH_MAX];
    if (resolve_host_target(parent, 1, real_parent, sizeof(real_parent), depth + 1) != 0) {
        return -1;
    }

    char cand[PATH_MAX];
    int cn = (strcmp(real_parent, "/") == 0)
                 ? snprintf(cand, sizeof(cand), "/%s", leaf)
                 : snprintf(cand, sizeof(cand), "%s/%s", real_parent, leaf);
    if (cn < 0 || (size_t)cn >= sizeof(cand)) { errno = ENAMETOOLONG; return -1; }

    if (follow_leaf && real_lstat && real_readlink) {
        struct stat st;
        if (real_lstat(cand, &st) == 0 && S_ISLNK(st.st_mode)) {
            char target[PATH_MAX];
            ssize_t rlen = real_readlink(cand, target, sizeof(target) - 1);
            if (rlen > 0) {
                target[rlen] = '\0';
                char next[PATH_MAX * 2];
                if (target[0] == '/') {
                    snprintf(next, sizeof(next), "%s", target);
                } else {
                    snprintf(next, sizeof(next), "%s/%s", real_parent, target);
                }
                char norm_next[PATH_MAX];
                if (normalize_abs_str(next, norm_next, sizeof(norm_next)) != 0) {
                    errno = ENAMETOOLONG;
                    return -1;
                }
                return resolve_host_target(norm_next, 1, out, out_sz, depth + 1);
            }
        }
    }

    int on = snprintf(out, out_sz, "%s", cand);
    if (on < 0 || (size_t)on >= out_sz) { errno = ENAMETOOLONG; return -1; }
    return 0;
}

static int check_real_host_path(const char *mapped, int need_write, int follow_leaf) {
    char resolved[PATH_MAX];
    g_in_hook++;
    int rc = resolve_host_target(mapped, follow_leaf, resolved, sizeof(resolved), 0);
    int saved_err = errno;
    g_in_hook--;
    if (rc != 0) {
        errno = saved_err ? saved_err : EACCES;
        return -1;
    }

    int best_ro = -1;
    size_t best_len = 0;
    for (int i = 0; i < g_rule_count; i++) {
        struct mount_rule *r = &g_rules[i];
        if (r->real_src_len > 0 && path_prefix_match(resolved, r->real_src, r->real_src_len)) {
            if (r->real_src_len >= best_len) {
                best_len = r->real_src_len;
                best_ro = r->ro;
            }
        }
        for (int k = 0; k < r->lower_count; k++) {
            if (r->real_lower_lens[k] > 0 &&
                path_prefix_match(resolved, r->real_lowers[k], r->real_lower_lens[k])) {
                if (r->real_lower_lens[k] >= best_len) {
                    best_len = r->real_lower_lens[k];
                    best_ro = 1; /* Overlay lowerdirs are ALWAYS read-only */
                }
            }
        }
    }
    if (best_ro < 0) {
        errno = EACCES;
        return -1;
    }
    if (need_write && best_ro) {
        errno = EROFS;
        return -1;
    }
    return 0;
}

/* ==================== User-Space Overlayfs Engine ==================== */

static int join_path(const char *base, const char *rel, char *out, size_t out_sz) {
    int n;
    if (!rel || !*rel) {
        n = snprintf(out, out_sz, "%s", base);
    } else if (strcmp(base, "/") == 0) {
        n = snprintf(out, out_sz, "%s%s", rel[0] == '/' ? "" : "/", rel);
    } else if (rel[0] == '/') {
        n = snprintf(out, out_sz, "%s%s", base, rel);
    } else {
        n = snprintf(out, out_sz, "%s/%s", base, rel);
    }
    if (n < 0 || (size_t)n >= out_sz) {
        errno = ENAMETOOLONG;
        return -1;
    }
    return 0;
}

static void mkdir_p_raw(const char *path, mode_t mode) {
    char tmp[PATH_MAX];
    int n = snprintf(tmp, sizeof(tmp), "%s", path);
    if (n < 0 || (size_t)n >= sizeof(tmp)) return;
    for (char *p = tmp + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            if (real_mkdir) real_mkdir(tmp, 0755);
            *p = '/';
        }
    }
    if (real_mkdir) real_mkdir(tmp, mode);
}

static void make_whiteout_path(const char *upper, const char *rel, char *wh_out, size_t sz) {
    const char *r = (rel[0] == '/') ? rel + 1 : rel;
    const char *slash = strrchr(r, '/');
    if (!slash) {
        snprintf(wh_out, sz, "%s/.wh.%s", upper, r);
    } else {
        char parent[PATH_MAX];
        size_t plen = (size_t)(slash - r);
        if (plen >= sizeof(parent)) plen = sizeof(parent) - 1;
        memcpy(parent, r, plen);
        parent[plen] = '\0';
        snprintf(wh_out, sz, "%s/%s/.wh.%s", upper, parent, slash + 1);
    }
}

/* Returns 1 if `rel` is hidden from lowerdirs by a whiteout or opaque parent in upperdir. */
static int overlay_is_whited_out_raw(const struct mount_rule *r, const char *rel) {
    if (!r->src_len || !rel || !*rel) return 0;
    const char *p = (rel[0] == '/') ? rel + 1 : rel;
    if (!*p) return 0;

    char cur[PATH_MAX] = "";
    size_t cur_len = 0;
    struct stat st;

    while (*p) {
        const char *slash = strchr(p, '/');
        size_t seglen = slash ? (size_t)(slash - p) : strlen(p);

        /* Check opaque marker on parent dir before descending */
        char opq[PATH_MAX];
        if (cur_len == 0)
            snprintf(opq, sizeof(opq), "%s/.wh..wh..opq", r->src);
        else
            snprintf(opq, sizeof(opq), "%s/%s/.wh..wh..opq", r->src, cur);
        if (real_lstat && real_lstat(opq, &st) == 0) return 1;

        /* Check whiteout marker for this component */
        char wh[PATH_MAX];
        char seg[NAME_MAX + 1];
        if (seglen > NAME_MAX) seglen = NAME_MAX;
        memcpy(seg, p, seglen);
        seg[seglen] = '\0';
        if (cur_len == 0)
            snprintf(wh, sizeof(wh), "%s/.wh.%s", r->src, seg);
        else
            snprintf(wh, sizeof(wh), "%s/%s/.wh.%s", r->src, cur, seg);
        if (real_lstat && real_lstat(wh, &st) == 0) return 1;

        if (!slash) break;
        if (cur_len + 1 + seglen >= sizeof(cur)) break;
        if (cur_len > 0) cur[cur_len++] = '/';
        memcpy(cur + cur_len, seg, seglen);
        cur_len += seglen;
        cur[cur_len] = '\0';
        p = slash + 1;
    }
    return 0;
}

static int overlay_find_lower_raw(const struct mount_rule *r, const char *rel, char *out, size_t out_sz) {
    if (overlay_is_whited_out_raw(r, rel)) return -1;
    struct stat st;
    for (int k = 0; k < r->lower_count; k++) {
        char cand[PATH_MAX];
        if (join_path(r->lowers[k], rel, cand, sizeof(cand)) != 0) continue;
        if (real_lstat && real_lstat(cand, &st) == 0) {
            snprintf(out, out_sz, "%s", cand);
            return k;
        }
    }
    return -1;
}

static int overlay_copy_up_raw(const struct mount_rule *r, const char *rel,
                               const char *lower_path, int skip_contents) {
    char up[PATH_MAX];
    if (join_path(r->src, rel, up, sizeof(up)) != 0) return -1;

    char up_dup[PATH_MAX];
    snprintf(up_dup, sizeof(up_dup), "%s", up);
    char *slash = strrchr(up_dup, '/');
    if (slash && slash != up_dup) {
        *slash = '\0';
        mkdir_p_raw(up_dup, 0755);
    }

    /* Remove whiteout if re-creating */
    if (rel && *rel) {
        char wh[PATH_MAX];
        make_whiteout_path(r->src, rel, wh, sizeof(wh));
        if (real_unlink) real_unlink(wh);
    }

    struct stat st;
    if (!real_lstat || real_lstat(lower_path, &st) != 0) return -1;

    if (S_ISDIR(st.st_mode)) {
        if (real_mkdir) real_mkdir(up, st.st_mode & 07777);
        return 0;
    }
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t n = real_readlink ? real_readlink(lower_path, target, sizeof(target) - 1) : -1;
        if (n < 0) return -1;
        target[n] = '\0';
        return real_symlink ? real_symlink(target, up) : -1;
    }
    if (S_ISREG(st.st_mode)) {
        int dst = real_open(up, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, st.st_mode & 07777);
        if (dst < 0) return -1;
        if (!skip_contents) {
            int src = real_open(lower_path, O_RDONLY | O_CLOEXEC);
            if (src < 0) {
                if (real_close) real_close(dst);
                return -1;
            }
            char buf[8192];
            for (;;) {
                ssize_t n = read(src, buf, sizeof(buf));
                if (n < 0) {
                    if (errno == EINTR) continue;
                    break;
                }
                if (n == 0) break;
                ssize_t off = 0;
                while (off < n) {
                    ssize_t w = write(dst, buf + off, (size_t)(n - off));
                    if (w < 0) {
                        if (errno == EINTR) continue;
                        break;
                    }
                    off += w;
                }
            }
            if (real_close) real_close(src);
        }
        fchmod(dst, st.st_mode & 07777);
        if (real_close) real_close(dst);
        return 0;
    }
    return 0;
}

static int overlay_resolve(const struct mount_rule *r, const char *rel,
                           int need_write, int open_flags, char *mapped, size_t mapped_sz) {
    if (need_write && r->type == MOUNT_OVERLAY_RO) {
        errno = EROFS;
        return -1;
    }
    if (open_flags & BWRAP_RESOLVE_NO_MUTATE) {
        if (r->src_len > 0) return join_path(r->src, rel, mapped, mapped_sz);
        if (r->lower_count > 0) return join_path(r->lowers[0], rel, mapped, mapped_sz);
        errno = ENOENT;
        return -1;
    }

    g_in_hook++;
    struct stat st;
    if (r->src_len > 0) {
        char up[PATH_MAX];
        if (join_path(r->src, rel, up, sizeof(up)) != 0) {
            g_in_hook--;
            return -1;
        }
        if (real_lstat && real_lstat(up, &st) == 0) {
            snprintf(mapped, mapped_sz, "%s", up);
            g_in_hook--;
            return 0;
        }
        if (need_write) {
            char lower_path[PATH_MAX];
            int has_lower = overlay_find_lower_raw(r, rel, lower_path, sizeof(lower_path)) >= 0;
            if ((open_flags & (O_CREAT | O_EXCL)) == (O_CREAT | O_EXCL) && has_lower) {
                g_in_hook--;
                errno = EEXIST;
                return -1;
            }
            /* Ensure parent directory exists in upperdir */
            char up_dup[PATH_MAX];
            snprintf(up_dup, sizeof(up_dup), "%s", up);
            char *slash = strrchr(up_dup, '/');
            if (slash && slash != up_dup) {
                *slash = '\0';
                mkdir_p_raw(up_dup, 0755);
            }
            if (has_lower) {
                int skip = (open_flags & O_TRUNC) != 0;
                if (overlay_copy_up_raw(r, rel, lower_path, skip) != 0) {
                    int e = errno;
                    g_in_hook--;
                    errno = e;
                    return -1;
                }
            } else if (rel && *rel) {
                char wh[PATH_MAX];
                make_whiteout_path(r->src, rel, wh, sizeof(wh));
                if (real_unlink) real_unlink(wh);
            }
            snprintf(mapped, mapped_sz, "%s", up);
            g_in_hook--;
            return 0;
        }
    }

    /* Read path: search lowers (respecting whiteouts) */
    char lower_path[PATH_MAX];
    if (overlay_find_lower_raw(r, rel, lower_path, sizeof(lower_path)) >= 0) {
        snprintf(mapped, mapped_sz, "%s", lower_path);
        g_in_hook--;
        return 0;
    }

    /* Not found anywhere: map to upper (or lower[0]) so syscall yields ENOENT */
    if (r->src_len > 0) {
        join_path(r->src, rel, mapped, mapped_sz);
    } else if (r->lower_count > 0) {
        join_path(r->lowers[0], rel, mapped, mapped_sz);
    } else {
        g_in_hook--;
        errno = ENOENT;
        return -1;
    }
    g_in_hook--;
    return 0;
}

static int find_best_rule(const char *norm) {
    int best_idx = -1;
    size_t best_len = 0;
    for (int i = 0; i < g_rule_count; i++) {
        struct mount_rule *r = &g_rules[i];
        if (path_prefix_match(norm, r->dest, r->dest_len) && r->dest_len >= best_len) {
            best_len = r->dest_len;
            best_idx = i;
        }
    }
    return best_idx;
}

/* Full resolver returning virtual norm, matched rule index, and mapped host path. */
static int resolve_path_depth(int dirfd, const char *path, int need_write, int follow_leaf,
                              int open_flags, char *mapped, size_t mapped_sz,
                              char *vnorm_out, size_t vnorm_sz, int *rule_idx_out, int depth) {
    ensure_init();
    if (depth > MAX_SYMLINK_DEPTH) {
        errno = ELOOP;
        return -1;
    }
    if (!g_active || g_in_hook) {
        if (vnorm_out && vnorm_sz > 0) snprintf(vnorm_out, vnorm_sz, "%s", path ? path : "");
        if (rule_idx_out) *rule_idx_out = -1;
        int n = snprintf(mapped, mapped_sz, "%s", path ? path : "");
        if (n < 0 || (size_t)n >= mapped_sz) {
            errno = ENAMETOOLONG;
            return -1;
        }
        return 0;
    }

    char norm[PATH_MAX];
    if (normalize_path(dirfd, path, norm, sizeof(norm)) != 0) {
        /* Fail closed! */
        return -1;
    }
    if (vnorm_out && vnorm_sz > 0) snprintf(vnorm_out, vnorm_sz, "%s", norm);

    if (check_proc_pid_path(norm) != 0) return -1;

    int best_idx = find_best_rule(norm);
    if (rule_idx_out) *rule_idx_out = best_idx;
    if (best_idx < 0) {
        errno = EACCES;
        return -1;
    }

    struct mount_rule *best = &g_rules[best_idx];
    const char *suffix = (best->dest_len == 1 && best->dest[0] == '/')
                             ? norm
                             : norm + best->dest_len;

    if (best->type == MOUNT_OVERLAY_RW || best->type == MOUNT_OVERLAY_RO) {
        if (overlay_resolve(best, suffix, need_write, open_flags, mapped, mapped_sz) != 0) {
            return -1;
        }
    } else {
        if (need_write && best->ro) {
            errno = EROFS;
            return -1;
        }
        if (join_path(best->src, suffix, mapped, mapped_sz) != 0) return -1;
    }

    /* Follow absolute virtual symlinks through the sandbox mount table so symlinks
       pointing to relocated mounts (e.g. /vtmp/target) resolve cleanly.
       Skip /proc/ magic symlinks (/proc/self/fd/N, /proc/self/exe, etc.). */
    if (follow_leaf && strncmp(norm, "/proc/", 6) != 0 && real_lstat && real_readlink) {
        struct stat st;
        g_in_hook++;
        int is_lnk = (real_lstat(mapped, &st) == 0 && S_ISLNK(st.st_mode));
        char link_target[PATH_MAX];
        ssize_t rlen = -1;
        if (is_lnk) {
            rlen = real_readlink(mapped, link_target, sizeof(link_target) - 1);
        }
        g_in_hook--;
        if (is_lnk && rlen > 0) {
            link_target[rlen] = '\0';
            if (link_target[0] == '/') {
                return resolve_path_depth(AT_FDCWD, link_target, need_write, 1, open_flags,
                                          mapped, mapped_sz, vnorm_out, vnorm_sz,
                                          rule_idx_out, depth + 1);
            }
        }
    }

    if (check_real_host_path(mapped, need_write, follow_leaf) != 0) {
        return -1;
    }
    return 0;
}

static int resolve_path_ex(int dirfd, const char *path, int need_write, int follow_leaf,
                           int open_flags, char *mapped, size_t mapped_sz,
                           char *vnorm_out, size_t vnorm_sz, int *rule_idx_out) {
    return resolve_path_depth(dirfd, path, need_write, follow_leaf, open_flags,
                              mapped, mapped_sz, vnorm_out, vnorm_sz, rule_idx_out, 0);
}

static int resolve_path(int dirfd, const char *path, int need_write, int follow_leaf,
                        char *mapped, size_t mapped_sz, int *is_ro) {
    int ridx = -1;
    int r = resolve_path_ex(dirfd, path, need_write, follow_leaf, 0,
                            mapped, mapped_sz, NULL, 0, &ridx);
    if (r == 0 && is_ro) {
        *is_ro = (ridx >= 0) ? g_rules[ridx].ro : 0;
    }
    return r;
}

static int is_write_flags(int flags) {
    if (flags & (O_WRONLY | O_RDWR | O_CREAT | O_TRUNC | O_APPEND)) return 1;
#ifdef O_TMPFILE
    if ((flags & O_TMPFILE) == O_TMPFILE) return 1;
#endif
    return 0;
}

static int is_write_mode(const char *mode) {
    if (!mode) return 0;
    for (const char *p = mode; *p; p++) {
        if (*p == 'w' || *p == 'a' || *p == '+') return 1;
    }
    return 0;
}

/* ==================== Synthetic Directory Merging (Overlay + /proc + Mounts) ==================== */

static int synth_contains(const struct dirent *arr, size_t n, const char *name) {
    for (size_t i = 0; i < n; i++) {
        if (strcmp(arr[i].d_name, name) == 0) return 1;
    }
    return 0;
}

static int synth_append(struct dirent **arr, size_t *count, size_t *cap, const struct dirent *ent) {
    if (synth_contains(*arr, *count, ent->d_name)) return 0;
    if (*count == *cap) {
        size_t ncap = (*cap == 0) ? 32 : (*cap * 2);
        struct dirent *narr = realloc(*arr, ncap * sizeof(struct dirent));
        if (!narr) return -1;
        *arr = narr;
        *cap = ncap;
    }
    (*arr)[(*count)++] = *ent;
    return 0;
}

static int is_wh_list_contains(char **whs, size_t n, const char *name) {
    for (size_t i = 0; i < n; i++) {
        if (strcmp(whs[i], name) == 0) return 1;
    }
    return 0;
}

static void collect_dir_entries(const char *host_dir, struct dirent **arr, size_t *count, size_t *cap,
                                char ***whs, size_t *wh_count, size_t *wh_cap,
                                int is_upper, int *is_opaque, int filter_proc_pids) {
    DIR *d = real_opendir ? real_opendir(host_dir) : NULL;
    if (!d) return;
    struct dirent *ent;
    while ((ent = real_readdir(d)) != NULL) {
        if (is_upper && strcmp(ent->d_name, ".wh..wh..opq") == 0) {
            if (is_opaque) *is_opaque = 1;
            continue;
        }
        if (strncmp(ent->d_name, ".wh.", 4) == 0) {
            if (is_upper && whs && wh_count && wh_cap) {
                const char *target = ent->d_name + 4;
                if (*wh_count == *wh_cap) {
                    size_t nc = (*wh_cap == 0) ? 16 : (*wh_cap * 2);
                    char **nw = realloc(*whs, nc * sizeof(char *));
                    if (nw) { *whs = nw; *wh_cap = nc; }
                }
                if (*wh_count < *wh_cap) (*whs)[(*wh_count)++] = strdup(target);
            }
            continue;
        }
        if (!is_upper && whs && is_wh_list_contains(*whs, *wh_count, ent->d_name)) {
            continue;
        }
        if (filter_proc_pids && isdigit((unsigned char)ent->d_name[0])) {
            char *end = NULL;
            long pid = strtol(ent->d_name, &end, 10);
            if (end && *end == '\0' && pid > 0 && !is_sandbox_pid((pid_t)pid)) {
                continue;
            }
        }
        synth_append(arr, count, cap, ent);
    }
    real_closedir(d);
}

static int has_child_mounts(const char *vnorm) {
    size_t vlen = strlen(vnorm);
    for (int i = 0; i < g_rule_count; i++) {
        const char *d = g_rules[i].dest;
        if (vlen == 1 && vnorm[0] == '/') {
            if (d[0] == '/' && d[1] != '\0') return 1;
        } else if (strncmp(d, vnorm, vlen) == 0 && d[vlen] == '/' && d[vlen + 1] != '\0') {
            return 1;
        }
    }
    return 0;
}

static void inject_child_mounts(const char *vnorm, struct dirent **arr, size_t *count, size_t *cap) {
    size_t vlen = strlen(vnorm);
    for (int i = 0; i < g_rule_count; i++) {
        const char *d = g_rules[i].dest;
        const char *sub = NULL;
        if (vlen == 1 && vnorm[0] == '/') {
            if (d[0] == '/' && d[1] != '\0') sub = d + 1;
        } else if (strncmp(d, vnorm, vlen) == 0 && d[vlen] == '/' && d[vlen + 1] != '\0') {
            sub = d + vlen + 1;
        }
        if (!sub) continue;
        const char *slash = strchr(sub, '/');
        size_t nlen = slash ? (size_t)(slash - sub) : strlen(sub);
        if (nlen == 0 || nlen >= sizeof(((struct dirent *)0)->d_name)) continue;
        struct dirent fake;
        memset(&fake, 0, sizeof(fake));
        memcpy(fake.d_name, sub, nlen);
        fake.d_name[nlen] = '\0';
        fake.d_type = slash ? DT_DIR : DT_UNKNOWN;
        fake.d_ino = 1;
        synth_append(arr, count, cap, &fake);
    }
}

static void register_synth_dir(DIR *d, struct dirent *entries, size_t count) {
    pthread_mutex_lock(&g_sdir_mu);
    if (g_sdir_count < MAX_OVL_DIRS) {
        g_sdirs[g_sdir_count].dirp = d;
        g_sdirs[g_sdir_count].entries = entries;
        g_sdirs[g_sdir_count].count = count;
        g_sdirs[g_sdir_count].pos = 0;
        g_sdir_count++;
    } else {
        free(entries);
    }
    pthread_mutex_unlock(&g_sdir_mu);
}

/* ==================== Overlay Mutation Helpers ==================== */

static int overlay_dir_is_empty_raw(const struct mount_rule *r, const char *rel) {
    struct dirent *arr = NULL;
    size_t count = 0, cap = 0;
    char **whs = NULL;
    size_t wh_count = 0, wh_cap = 0;
    int opaque = 0;

    if (r->src_len > 0) {
        char up[PATH_MAX];
        if (join_path(r->src, rel, up, sizeof(up)) == 0) {
            collect_dir_entries(up, &arr, &count, &cap, &whs, &wh_count, &wh_cap, 1, &opaque, 0);
        }
    }
    if (!opaque) {
        for (int k = 0; k < r->lower_count; k++) {
            char lp[PATH_MAX];
            if (join_path(r->lowers[k], rel, lp, sizeof(lp)) == 0) {
                collect_dir_entries(lp, &arr, &count, &cap, &whs, &wh_count, &wh_cap, 0, NULL, 0);
            }
        }
    }
    int empty = 1;
    for (size_t i = 0; i < count; i++) {
        if (strcmp(arr[i].d_name, ".") != 0 && strcmp(arr[i].d_name, "..") != 0) {
            empty = 0;
            break;
        }
    }
    for (size_t i = 0; i < wh_count; i++) free(whs[i]);
    free(whs);
    free(arr);
    return empty;
}

static int overlay_remove_entry(const struct mount_rule *r, const char *rel, int is_dir) {
    if (r->type == MOUNT_OVERLAY_RO) {
        errno = EROFS;
        return -1;
    }
    if (!rel || !*rel) {
        errno = EBUSY;
        return -1;
    }

    g_in_hook++;
    char up[PATH_MAX];
    if (join_path(r->src, rel, up, sizeof(up)) != 0) {
        g_in_hook--;
        return -1;
    }
    struct stat ust;
    int in_upper = (real_lstat && real_lstat(up, &ust) == 0);
    char lp[PATH_MAX];
    int in_lower = (overlay_find_lower_raw(r, rel, lp, sizeof(lp)) >= 0);

    if (!in_upper && !in_lower) {
        g_in_hook--;
        errno = ENOENT;
        return -1;
    }
    if (is_dir && !overlay_dir_is_empty_raw(r, rel)) {
        g_in_hook--;
        errno = ENOTEMPTY;
        return -1;
    }

    if (in_upper) {
        if (is_dir && S_ISDIR(ust.st_mode)) {
            /* Clean any leftover .wh.* marker files inside upper dir before rmdir */
            DIR *d = real_opendir ? real_opendir(up) : NULL;
            if (d) {
                struct dirent *ent;
                while ((ent = real_readdir(d)) != NULL) {
                    if (strncmp(ent->d_name, ".wh.", 4) == 0) {
                        char child[PATH_MAX];
                        snprintf(child, sizeof(child), "%s/%s", up, ent->d_name);
                        if (real_unlink) real_unlink(child);
                    }
                }
                real_closedir(d);
            }
            if (real_rmdir(up) != 0) {
                int e = errno;
                g_in_hook--;
                errno = e;
                return -1;
            }
        } else {
            if (real_unlink(up) != 0) {
                int e = errno;
                g_in_hook--;
                errno = e;
                return -1;
            }
        }
    }

    if (in_lower) {
        char wh[PATH_MAX];
        make_whiteout_path(r->src, rel, wh, sizeof(wh));
        char wh_dup[PATH_MAX];
        snprintf(wh_dup, sizeof(wh_dup), "%s", wh);
        char *slash = strrchr(wh_dup, '/');
        if (slash && slash != wh_dup) {
            *slash = '\0';
            mkdir_p_raw(wh_dup, 0755);
        }
        int fd = real_open(wh, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (fd >= 0 && real_close) real_close(fd);
    }

    g_in_hook--;
    return 0;
}

static int overlay_mkdir_entry(const struct mount_rule *r, const char *rel, mode_t mode) {
    if (r->type == MOUNT_OVERLAY_RO) {
        errno = EROFS;
        return -1;
    }
    if (!rel || !*rel) {
        errno = EEXIST;
        return -1;
    }

    g_in_hook++;
    char up[PATH_MAX];
    if (join_path(r->src, rel, up, sizeof(up)) != 0) {
        g_in_hook--;
        return -1;
    }
    struct stat st;
    if (real_lstat && real_lstat(up, &st) == 0) {
        g_in_hook--;
        errno = EEXIST;
        return -1;
    }
    char lp[PATH_MAX];
    if (overlay_find_lower_raw(r, rel, lp, sizeof(lp)) >= 0) {
        g_in_hook--;
        errno = EEXIST;
        return -1;
    }

    char wh[PATH_MAX];
    make_whiteout_path(r->src, rel, wh, sizeof(wh));
    int had_wh = (real_lstat && real_lstat(wh, &st) == 0);

    char up_dup[PATH_MAX];
    snprintf(up_dup, sizeof(up_dup), "%s", up);
    char *slash = strrchr(up_dup, '/');
    if (slash && slash != up_dup) {
        *slash = '\0';
        mkdir_p_raw(up_dup, 0755);
    }
    if (had_wh && real_unlink) real_unlink(wh);

    int rc = real_mkdir(up, mode);
    int saved = errno;
    if (rc == 0 && had_wh) {
        char opq[PATH_MAX];
        snprintf(opq, sizeof(opq), "%s/.wh..wh..opq", up);
        int fd = real_open(opq, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
        if (fd >= 0 && real_close) real_close(fd);
    }
    g_in_hook--;
    errno = saved;
    return rc;
}

/* ==================== Static Binary Detection ==================== */

static int is_static_elf_raw(const char *host_path, int depth) {
    if (!host_path || depth > 4 || !real_open) return 0;
    g_in_hook++;
    int fd = real_open(host_path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        g_in_hook--;
        return 0;
    }
    unsigned char hdr[256];
    ssize_t n = read(fd, hdr, sizeof(hdr));
    if (n >= 2 && hdr[0] == '#' && hdr[1] == '!') {
        if (real_close) real_close(fd);
        else close(fd);
        g_in_hook--;
        size_t pos = 2;
        while (pos < (size_t)n && (hdr[pos] == ' ' || hdr[pos] == '\t')) pos++;
        size_t start = pos;
        while (pos < (size_t)n && hdr[pos] != ' ' && hdr[pos] != '\t' &&
               hdr[pos] != '\r' && hdr[pos] != '\n' && hdr[pos] != '\0') pos++;
        if (pos > start && pos - start < PATH_MAX) {
            char interp[PATH_MAX], mapped[PATH_MAX];
            memcpy(interp, hdr + start, pos - start);
            interp[pos - start] = '\0';
            if (resolve_path(AT_FDCWD, interp, 0, 1, mapped, sizeof(mapped), NULL) == 0) {
                return is_static_elf_raw(mapped, depth + 1);
            }
        }
        return 0;
    }
    if (n < (ssize_t)sizeof(Elf64_Ehdr) ||
        hdr[0] != ELFMAG0 || hdr[1] != ELFMAG1 || hdr[2] != ELFMAG2 || hdr[3] != ELFMAG3 ||
        hdr[EI_CLASS] != ELFCLASS64) {
        if (real_close) real_close(fd);
        else close(fd);
        g_in_hook--;
        return 0;
    }
    Elf64_Ehdr eh;
    memcpy(&eh, hdr, sizeof(eh));
    int has_interp = 0;
    if (eh.e_phnum > 0 && eh.e_phnum <= 128 && eh.e_phentsize >= sizeof(Elf64_Phdr)) {
        for (uint16_t i = 0; i < eh.e_phnum; i++) {
            Elf64_Phdr ph;
            off_t off = (off_t)(eh.e_phoff + (uint64_t)i * eh.e_phentsize);
            if (pread(fd, &ph, sizeof(ph), off) != (ssize_t)sizeof(ph)) break;
            if (ph.p_type == PT_INTERP) {
                has_interp = 1;
                break;
            }
        }
    }
    if (real_close) real_close(fd);
    else close(fd);
    g_in_hook--;
    return !has_interp;
}

static int check_exec_static_policy(const char *host_path) {
    if (!g_active) return 0;
    if (!is_static_elf_raw(host_path, 0)) return 0;
    if (g_static_policy && strcmp(g_static_policy, "allow") == 0) return 0;
    if (g_static_policy && strcmp(g_static_policy, "deny") == 0) {
        fprintf(stderr,
                "bwrap(ohos): refusing static ELF binary (bypasses LD_PRELOAD fs policy): %s\n",
                host_path);
        errno = EACCES;
        return -1;
    }
    fprintf(stderr,
            "bwrap(ohos): warning: static ELF binary bypasses LD_PRELOAD fs policy "
            "(seccomp/caps still enforced): %s\n",
            host_path);
    return 0;
}

/* ==================== File Open / Create / Stat / Mutate Hooks ==================== */

int open(const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    int need_mode = (flags & O_CREAT) != 0;
#ifdef O_TMPFILE
    if ((flags & O_TMPFILE) == O_TMPFILE) need_mode = 1;
#endif
    if (need_mode) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int follow = (flags & O_NOFOLLOW) == 0;
    if (resolve_path_ex(AT_FDCWD, path, is_write_flags(flags), follow, flags,
                        mapped, sizeof(mapped), vnorm, sizeof(vnorm), NULL) != 0)
        return -1;
    int fd = need_mode ? real_open(mapped, flags, mode) : real_open(mapped, flags);
    if (fd >= 0 && g_active && !g_in_hook) vfd_set(fd, vnorm);
    return fd;
}

int openat(int dirfd, const char *path, int flags, ...) {
    ensure_init();
    mode_t mode = 0;
    int need_mode = (flags & O_CREAT) != 0;
#ifdef O_TMPFILE
    if ((flags & O_TMPFILE) == O_TMPFILE) need_mode = 1;
#endif
    if (need_mode) {
        va_list ap;
        va_start(ap, flags);
        mode = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int follow = (flags & O_NOFOLLOW) == 0;
    if (resolve_path_ex(dirfd, path, is_write_flags(flags), follow, flags,
                        mapped, sizeof(mapped), vnorm, sizeof(vnorm), NULL) != 0)
        return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    int fd = need_mode ? real_openat(target_fd, mapped, flags, mode)
                       : real_openat(target_fd, mapped, flags);
    if (fd >= 0 && g_active && !g_in_hook) vfd_set(fd, vnorm);
    return fd;
}

int creat(const char *path, mode_t mode) {
    return open(path, O_CREAT | O_WRONLY | O_TRUNC, mode);
}

FILE *fopen(const char *path, const char *mode) {
    ensure_init();
    char mapped[PATH_MAX];
    int w = is_write_mode(mode);
    int fl = w ? (O_WRONLY | O_CREAT | (mode && mode[0] == 'w' ? O_TRUNC : 0)) : O_RDONLY;
    if (resolve_path_ex(AT_FDCWD, path, w, 1, fl, mapped, sizeof(mapped), NULL, 0, NULL) != 0)
        return NULL;
    return real_fopen(mapped, mode);
}

FILE *freopen(const char *path, const char *mode, FILE *stream) {
    ensure_init();
    if (!path) return real_freopen(path, mode, stream);
    char mapped[PATH_MAX];
    int w = is_write_mode(mode);
    int fl = w ? (O_WRONLY | O_CREAT | (mode && mode[0] == 'w' ? O_TRUNC : 0)) : O_RDONLY;
    if (resolve_path_ex(AT_FDCWD, path, w, 1, fl, mapped, sizeof(mapped), NULL, 0, NULL) != 0)
        return NULL;
    return real_freopen(mapped, mode, stream);
}

int unlink(const char *path) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(AT_FDCWD, path, 1, 0, BWRAP_RESOLVE_NO_MUTATE, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return -1;
    if (g_active && !g_in_hook && ridx >= 0 &&
        (g_rules[ridx].type == MOUNT_OVERLAY_RW || g_rules[ridx].type == MOUNT_OVERLAY_RO)) {
        const char *suf = (g_rules[ridx].dest_len == 1 && g_rules[ridx].dest[0] == '/')
                              ? vnorm : vnorm + g_rules[ridx].dest_len;
        return overlay_remove_entry(&g_rules[ridx], suf, 0);
    }
    return real_unlink(mapped);
}

int unlinkat(int dirfd, const char *path, int flags) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(dirfd, path, 1, 0, BWRAP_RESOLVE_NO_MUTATE, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return -1;
    if (g_active && !g_in_hook && ridx >= 0 &&
        (g_rules[ridx].type == MOUNT_OVERLAY_RW || g_rules[ridx].type == MOUNT_OVERLAY_RO)) {
        const char *suf = (g_rules[ridx].dest_len == 1 && g_rules[ridx].dest[0] == '/')
                              ? vnorm : vnorm + g_rules[ridx].dest_len;
        return overlay_remove_entry(&g_rules[ridx], suf, (flags & AT_REMOVEDIR) != 0);
    }
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_unlinkat(target_fd, mapped, flags);
}

int rmdir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(AT_FDCWD, path, 1, 0, BWRAP_RESOLVE_NO_MUTATE, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return -1;
    if (g_active && !g_in_hook && ridx >= 0 &&
        (g_rules[ridx].type == MOUNT_OVERLAY_RW || g_rules[ridx].type == MOUNT_OVERLAY_RO)) {
        const char *suf = (g_rules[ridx].dest_len == 1 && g_rules[ridx].dest[0] == '/')
                              ? vnorm : vnorm + g_rules[ridx].dest_len;
        return overlay_remove_entry(&g_rules[ridx], suf, 1);
    }
    return real_rmdir(mapped);
}

int mkdir(const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(AT_FDCWD, path, 1, 0, BWRAP_RESOLVE_NO_MUTATE, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return -1;
    if (g_active && !g_in_hook && ridx >= 0 &&
        (g_rules[ridx].type == MOUNT_OVERLAY_RW || g_rules[ridx].type == MOUNT_OVERLAY_RO)) {
        const char *suf = (g_rules[ridx].dest_len == 1 && g_rules[ridx].dest[0] == '/')
                              ? vnorm : vnorm + g_rules[ridx].dest_len;
        return overlay_mkdir_entry(&g_rules[ridx], suf, mode);
    }
    return real_mkdir(mapped, mode);
}

int mkdirat(int dirfd, const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(dirfd, path, 1, 0, BWRAP_RESOLVE_NO_MUTATE, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return -1;
    if (g_active && !g_in_hook && ridx >= 0 &&
        (g_rules[ridx].type == MOUNT_OVERLAY_RW || g_rules[ridx].type == MOUNT_OVERLAY_RO)) {
        const char *suf = (g_rules[ridx].dest_len == 1 && g_rules[ridx].dest[0] == '/')
                              ? vnorm : vnorm + g_rules[ridx].dest_len;
        return overlay_mkdir_entry(&g_rules[ridx], suf, mode);
    }
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_mkdirat(target_fd, mapped, mode);
}

static int do_rename_common(int olddirfd, const char *oldpath,
                            int newdirfd, const char *newpath,
                            unsigned int flags, int use_at2) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX], v_old[PATH_MAX], v_new[PATH_MAX];
    int r_old = -1, r_new = -1;
    if (resolve_path_ex(olddirfd, oldpath, 1, 0, 0, m_old, sizeof(m_old),
                        v_old, sizeof(v_old), &r_old) != 0)
        return -1;
    if (resolve_path_ex(newdirfd, newpath, 1, 0, 0, m_new, sizeof(m_new),
                        v_new, sizeof(v_new), &r_new) != 0)
        return -1;

    int f1 = (oldpath && oldpath[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : olddirfd;
    int f2 = (newpath && newpath[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : newdirfd;

    int rc = use_at2 ? real_renameat2(f1, m_old, f2, m_new, flags)
                     : ((f1 == AT_FDCWD && f2 == AT_FDCWD) ? real_rename(m_old, m_new)
                                                           : real_renameat(f1, m_old, f2, m_new));

    /* If oldpath lived in an overlay lowerdir too, drop a whiteout at oldpath. */
    if (rc == 0 && g_active && !g_in_hook && r_old >= 0 &&
        g_rules[r_old].type == MOUNT_OVERLAY_RW) {
        const char *suf = (g_rules[r_old].dest_len == 1 && g_rules[r_old].dest[0] == '/')
                              ? v_old : v_old + g_rules[r_old].dest_len;
        char lp[PATH_MAX];
        g_in_hook++;
        if (overlay_find_lower_raw(&g_rules[r_old], suf, lp, sizeof(lp)) >= 0) {
            char wh[PATH_MAX];
            make_whiteout_path(g_rules[r_old].src, suf, wh, sizeof(wh));
            int fd = real_open(wh, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0600);
            if (fd >= 0 && real_close) real_close(fd);
        }
        g_in_hook--;
    }
    return rc;
}

int rename(const char *oldpath, const char *newpath) {
    return do_rename_common(AT_FDCWD, oldpath, AT_FDCWD, newpath, 0, 0);
}

int renameat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath) {
    return do_rename_common(olddirfd, oldpath, newdirfd, newpath, 0, 0);
}

int renameat2(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, unsigned int flags) {
    return do_rename_common(olddirfd, oldpath, newdirfd, newpath, flags, 1);
}

int chmod(const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_chmod(mapped, mode);
}

int fchmodat(int dirfd, const char *path, mode_t mode, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, 1, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_fchmodat(target_fd, mapped, mode, flags);
}

int chown(const char *path, uid_t owner, gid_t group) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_chown(mapped, owner, group);
}

int lchown(const char *path, uid_t owner, gid_t group) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lchown(mapped, owner, group);
}

int fchownat(int dirfd, const char *path, uid_t owner, gid_t group, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, 1, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_fchownat(target_fd, mapped, owner, group, flags);
}

int truncate(const char *path, off_t length) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_truncate(mapped, length);
}

int symlink(const char *target, const char *linkpath) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, linkpath, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_symlink(target, mapped);
}

int symlinkat(const char *target, int newdirfd, const char *linkpath) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(newdirfd, linkpath, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (linkpath && linkpath[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : newdirfd;
    return real_symlinkat(target, target_fd, mapped);
}

/* Hardlinks require oldpath to be writable too (blocks RO->RW hardlink write escape!). */
int link(const char *oldpath, const char *newpath) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    if (resolve_path(AT_FDCWD, oldpath, 1, 0, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(AT_FDCWD, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    return real_link(m_old, m_new);
}

int linkat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, int flags) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    int follow = (flags & AT_SYMLINK_FOLLOW) != 0;
    if (resolve_path(olddirfd, oldpath, 1, follow, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(newdirfd, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    int f1 = (oldpath && oldpath[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : olddirfd;
    int f2 = (newpath && newpath[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : newdirfd;
    return real_linkat(f1, m_old, f2, m_new, flags);
}

int mknod(const char *path, mode_t mode, dev_t dev) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_mknod(mapped, mode, dev);
}

int mknodat(int dirfd, const char *path, mode_t mode, dev_t dev) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_mknodat(target_fd, mapped, mode, dev);
}

int mkfifo(const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_mkfifo(mapped, mode);
}

int mkfifoat(int dirfd, const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_mkfifoat(target_fd, mapped, mode);
}

int stat(const char *path, struct stat *buf) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_stat(mapped, buf);
}

int lstat(const char *path, struct stat *buf) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lstat(mapped, buf);
}

int fstatat(int dirfd, const char *path, struct stat *buf, int flags) {
    ensure_init();
    if (!path || (!*path && (flags & AT_EMPTY_PATH))) {
        return real_fstatat(dirfd, path, buf, flags);
    }
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, 0, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_fstatat(target_fd, mapped, buf, flags);
}

int statx(int dirfd, const char *path, int flags, unsigned int mask, struct statx *buf) {
    ensure_init();
    if (!real_statx) {
        errno = ENOSYS;
        return -1;
    }
    if (!path || (!*path && (flags & AT_EMPTY_PATH))) {
        return real_statx(dirfd, path, flags, mask, buf);
    }
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, 0, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_statx(target_fd, mapped, flags, mask, buf);
}

int access(const char *path, int mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, (mode & W_OK) != 0, 1, mapped, sizeof(mapped), NULL) != 0)
        return -1;
    return real_access(mapped, mode);
}

int faccessat(int dirfd, const char *path, int mode, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, (mode & W_OK) != 0, follow, mapped, sizeof(mapped), NULL) != 0)
        return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_faccessat(target_fd, mapped, mode, flags);
}

ssize_t readlink(const char *path, char *buf, size_t bufsiz) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_readlink(mapped, buf, bufsiz);
}

ssize_t readlinkat(int dirfd, const char *path, char *buf, size_t bufsiz) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 0, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_readlinkat(target_fd, mapped, buf, bufsiz);
}

char *realpath(const char *path, char *resolved_path) {
    ensure_init();
    if (!g_active || g_in_hook) return real_realpath(path, resolved_path);
    if (!path) {
        errno = EINVAL;
        return NULL;
    }
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return NULL;
    char host_real[PATH_MAX];
    g_in_hook++;
    char *r = real_realpath(mapped, host_real);
    int saved = errno;
    g_in_hook--;
    if (!r) {
        errno = saved;
        return NULL;
    }
    if (check_real_host_path(host_real, 0, 1) != 0) return NULL;

    char virt[PATH_MAX];
    const char *final_str = (host_to_virtual(host_real, virt, sizeof(virt)) == 0) ? virt : host_real;
    if (resolved_path) {
        snprintf(resolved_path, PATH_MAX, "%s", final_str);
        return resolved_path;
    }
    return strdup(final_str);
}

int statfs(const char *path, struct statfs *buf) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_statfs(mapped, buf);
}

int statvfs(const char *path, struct statvfs *buf) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_statvfs(mapped, buf);
}

int utime(const char *path, const struct utimbuf *times) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_utime(mapped, times);
}

int utimes(const char *path, const struct timeval times[2]) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_utimes(mapped, times);
}

int lutimes(const char *path, const struct timeval times[2]) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lutimes(mapped, times);
}

int futimesat(int dirfd, const char *path, const struct timeval times[2]) {
    ensure_init();
    if (!path) return real_futimesat(dirfd, path, times);
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_futimesat(target_fd, mapped, times);
}

int utimensat(int dirfd, const char *path, const struct timespec times[2], int flags) {
    ensure_init();
    if (!path) return real_utimensat(dirfd, path, times, flags);
    char mapped[PATH_MAX];
    int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, 1, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path[0] != '/' && g_active && !g_in_hook) ? AT_FDCWD : dirfd;
    return real_utimensat(target_fd, mapped, times, flags);
}

ssize_t getxattr(const char *path, const char *name, void *value, size_t size) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_getxattr(mapped, name, value, size);
}

ssize_t lgetxattr(const char *path, const char *name, void *value, size_t size) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lgetxattr(mapped, name, value, size);
}

int setxattr(const char *path, const char *name, const void *value, size_t size, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_setxattr(mapped, name, value, size, flags);
}

int lsetxattr(const char *path, const char *name, const void *value, size_t size, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lsetxattr(mapped, name, value, size, flags);
}

ssize_t listxattr(const char *path, char *list, size_t size) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_listxattr(mapped, list, size);
}

ssize_t llistxattr(const char *path, char *list, size_t size) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_llistxattr(mapped, list, size);
}

int removexattr(const char *path, const char *name) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_removexattr(mapped, name);
}

int lremovexattr(const char *path, const char *name) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_lremovexattr(mapped, name);
}

/* mkstemp / mkostemp / mkstemps / mkostemps / mkdtemp (musl bypasses open() PLT) */
static int mktemp_copy_suffix(char *orig, const char *mapped, int suffixlen) {
    size_t olen = strlen(orig);
    size_t mlen = strlen(mapped);
    if (olen < (size_t)(6 + suffixlen) || mlen < (size_t)(6 + suffixlen)) return -1;
    memcpy(orig + olen - 6 - suffixlen, mapped + mlen - 6 - suffixlen, 6);
    return 0;
}

int mkstemp(char *tmpl) {
    ensure_init();
    if (!g_active || g_in_hook) return real_mkstemp(tmpl);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, tmpl, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int fd = real_mkstemp(mapped);
    if (fd >= 0) mktemp_copy_suffix(tmpl, mapped, 0);
    return fd;
}

int mkostemp(char *tmpl, int flags) {
    ensure_init();
    if (!g_active || g_in_hook) return real_mkostemp(tmpl, flags);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, tmpl, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int fd = real_mkostemp(mapped, flags);
    if (fd >= 0) mktemp_copy_suffix(tmpl, mapped, 0);
    return fd;
}

int mkstemps(char *tmpl, int suffixlen) {
    ensure_init();
    if (!g_active || g_in_hook) return real_mkstemps(tmpl, suffixlen);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, tmpl, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int fd = real_mkstemps(mapped, suffixlen);
    if (fd >= 0) mktemp_copy_suffix(tmpl, mapped, suffixlen);
    return fd;
}

int mkostemps(char *tmpl, int suffixlen, int flags) {
    ensure_init();
    if (!g_active || g_in_hook) return real_mkostemps(tmpl, suffixlen, flags);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, tmpl, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int fd = real_mkostemps(mapped, suffixlen, flags);
    if (fd >= 0) mktemp_copy_suffix(tmpl, mapped, suffixlen);
    return fd;
}

char *mkdtemp(char *tmpl) {
    ensure_init();
    if (!g_active || g_in_hook) return real_mkdtemp(tmpl);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, tmpl, 1, 0, mapped, sizeof(mapped), NULL) != 0) return NULL;
    char *r = real_mkdtemp(mapped);
    if (!r) return NULL;
    mktemp_copy_suffix(tmpl, mapped, 0);
    return tmpl;
}

/* ==================== Directory & CWD & FD Hooks ==================== */

DIR *opendir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    int ridx = -1;
    if (resolve_path_ex(AT_FDCWD, path, 0, 1, 0, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), &ridx) != 0)
        return NULL;

    DIR *d = real_opendir(mapped);
    if (!d || !g_active || g_in_hook) return d;

    int is_overlay = (ridx >= 0 && (g_rules[ridx].type == MOUNT_OVERLAY_RW ||
                                    g_rules[ridx].type == MOUNT_OVERLAY_RO));
    int is_proc_root = (g_unshare_pid && g_root_pid > 0 && strcmp(vnorm, "/proc") == 0);
    int child_mnts = has_child_mounts(vnorm);

    if (is_overlay || is_proc_root || child_mnts) {
        struct dirent *arr = NULL;
        size_t count = 0, cap = 0;
        char **whs = NULL;
        size_t wh_count = 0, wh_cap = 0;
        int opaque = 0;

        g_in_hook++;
        if (is_overlay) {
            struct mount_rule *r = &g_rules[ridx];
            const char *suf = (r->dest_len == 1 && r->dest[0] == '/')
                                  ? vnorm : vnorm + r->dest_len;
            if (r->src_len > 0) {
                char up[PATH_MAX];
                if (join_path(r->src, suf, up, sizeof(up)) == 0) {
                    collect_dir_entries(up, &arr, &count, &cap, &whs, &wh_count, &wh_cap, 1, &opaque, 0);
                }
            }
            if (!opaque) {
                for (int k = 0; k < r->lower_count; k++) {
                    char lp[PATH_MAX];
                    if (join_path(r->lowers[k], suf, lp, sizeof(lp)) == 0) {
                        collect_dir_entries(lp, &arr, &count, &cap, &whs, &wh_count, &wh_cap, 0, NULL, 0);
                    }
                }
            }
        } else {
            collect_dir_entries(mapped, &arr, &count, &cap, NULL, NULL, NULL, 0, NULL, is_proc_root);
        }
        if (child_mnts) {
            inject_child_mounts(vnorm, &arr, &count, &cap);
        }
        g_in_hook--;

        for (size_t i = 0; i < wh_count; i++) free(whs[i]);
        free(whs);
        register_synth_dir(d, arr, count);
    }
    return d;
}

struct dirent *readdir(DIR *dirp) {
    ensure_init();
    if (g_active && !g_in_hook && dirp) {
        pthread_mutex_lock(&g_sdir_mu);
        for (int i = 0; i < g_sdir_count; i++) {
            if (g_sdirs[i].dirp == dirp) {
                struct dirent *res = NULL;
                if (g_sdirs[i].pos < g_sdirs[i].count) {
                    res = &g_sdirs[i].entries[g_sdirs[i].pos++];
                }
                pthread_mutex_unlock(&g_sdir_mu);
                return res;
            }
        }
        pthread_mutex_unlock(&g_sdir_mu);
    }
    return real_readdir(dirp);
}

void rewinddir(DIR *dirp) {
    ensure_init();
    if (g_active && !g_in_hook && dirp) {
        pthread_mutex_lock(&g_sdir_mu);
        for (int i = 0; i < g_sdir_count; i++) {
            if (g_sdirs[i].dirp == dirp) {
                g_sdirs[i].pos = 0;
                pthread_mutex_unlock(&g_sdir_mu);
                return;
            }
        }
        pthread_mutex_unlock(&g_sdir_mu);
    }
    real_rewinddir(dirp);
}

int closedir(DIR *dirp) {
    ensure_init();
    if (g_active && !g_in_hook && dirp) {
        pthread_mutex_lock(&g_sdir_mu);
        for (int i = 0; i < g_sdir_count; i++) {
            if (g_sdirs[i].dirp == dirp) {
                free(g_sdirs[i].entries);
                g_sdirs[i] = g_sdirs[g_sdir_count - 1];
                g_sdir_count--;
                break;
            }
        }
        pthread_mutex_unlock(&g_sdir_mu);
    }
    return real_closedir(dirp);
}

int chdir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX], vnorm[PATH_MAX];
    if (resolve_path_ex(AT_FDCWD, path, 0, 1, 0, mapped, sizeof(mapped),
                        vnorm, sizeof(vnorm), NULL) != 0)
        return -1;
    int r = real_chdir(mapped);
    if (r == 0 && g_active && !g_in_hook) {
        set_virtual_cwd(vnorm);
    }
    return r;
}

int fchdir(int fd) {
    ensure_init();
    int r = real_fchdir(fd);
    if (r == 0 && g_active && !g_in_hook) {
        char vbuf[PATH_MAX];
        if (vfd_get(fd, vbuf, sizeof(vbuf)) == 0) {
            set_virtual_cwd(vbuf);
        } else {
            char hcwd[PATH_MAX];
            g_in_hook++;
            if (real_getcwd && real_getcwd(hcwd, sizeof(hcwd))) {
                if (host_to_virtual(hcwd, vbuf, sizeof(vbuf)) == 0) {
                    set_virtual_cwd(vbuf);
                } else {
                    set_virtual_cwd(hcwd);
                }
            }
            g_in_hook--;
        }
    }
    return r;
}

char *getcwd(char *buf, size_t size) {
    ensure_init();
    if (!g_active || g_in_hook) return real_getcwd(buf, size);
    char vbuf[PATH_MAX];
    if (get_virtual_cwd(vbuf, sizeof(vbuf)) != 0) return real_getcwd(buf, size);
    size_t len = strlen(vbuf) + 1;
    if (!buf) {
        size_t alloc_sz = (size > len) ? size : len;
        char *out = malloc(alloc_sz);
        if (!out) { errno = ENOMEM; return NULL; }
        memcpy(out, vbuf, len);
        return out;
    }
    if (size < len) {
        errno = ERANGE;
        return NULL;
    }
    memcpy(buf, vbuf, len);
    return buf;
}

int close(int fd) {
    if (!real_close) real_close = dlsym(RTLD_NEXT, "close");
    if (g_active && !g_in_hook) vfd_clear(fd);
    return real_close(fd);
}

int dup(int oldfd) {
    ensure_init();
    int nfd = real_dup(oldfd);
    if (nfd >= 0 && g_active && !g_in_hook) vfd_dup(oldfd, nfd);
    return nfd;
}

int dup2(int oldfd, int newfd) {
    ensure_init();
    int nfd = real_dup2(oldfd, newfd);
    if (nfd >= 0 && g_active && !g_in_hook) vfd_dup(oldfd, nfd);
    return nfd;
}

int dup3(int oldfd, int newfd, int flags) {
    ensure_init();
    int nfd = real_dup3(oldfd, newfd, flags);
    if (nfd >= 0 && g_active && !g_in_hook) vfd_dup(oldfd, nfd);
    return nfd;
}

int fcntl(int fd, int cmd, ...) {
    if (!real_fcntl) real_fcntl = dlsym(RTLD_NEXT, "fcntl");
    va_list ap;
    va_start(ap, cmd);
    unsigned long arg = va_arg(ap, unsigned long);
    va_end(ap);
    int r = real_fcntl(fd, cmd, arg);
    if (r >= 0 && g_active && !g_in_hook &&
        (cmd == F_DUPFD || cmd == F_DUPFD_CLOEXEC)) {
        vfd_dup(fd, r);
    }
    return r;
}

/* ==================== Socket / UTS / PID Hooks ==================== */

int bind(int sockfd, const struct sockaddr *addr, socklen_t addrlen) {
    ensure_init();
    if (g_any_policy && !g_in_hook && addr && addr->sa_family == AF_UNIX &&
        addrlen > (socklen_t)offsetof(struct sockaddr_un, sun_path)) {
        const struct sockaddr_un *un = (const struct sockaddr_un *)addr;
        if (un->sun_path[0] == '\0') {
            if (g_unshare_net) {
                errno = EPERM;
                return -1;
            }
        } else if (g_active) {
            char spath[sizeof(un->sun_path) + 1];
            size_t maxlen = (size_t)addrlen - offsetof(struct sockaddr_un, sun_path);
            if (maxlen > sizeof(un->sun_path)) maxlen = sizeof(un->sun_path);
            memcpy(spath, un->sun_path, maxlen);
            spath[maxlen] = '\0';
            char mapped[PATH_MAX];
            if (resolve_path(AT_FDCWD, spath, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
            if (strlen(mapped) >= sizeof(un->sun_path)) {
                errno = ENAMETOOLONG;
                return -1;
            }
            struct sockaddr_un mod;
            memset(&mod, 0, sizeof(mod));
            mod.sun_family = AF_UNIX;
            strcpy(mod.sun_path, mapped);
            return real_bind(sockfd, (const struct sockaddr *)&mod,
                             (socklen_t)(offsetof(struct sockaddr_un, sun_path) + strlen(mapped) + 1));
        }
    }
    return real_bind(sockfd, addr, addrlen);
}

int connect(int sockfd, const struct sockaddr *addr, socklen_t addrlen) {
    ensure_init();
    if (g_any_policy && !g_in_hook && addr && addr->sa_family == AF_UNIX &&
        addrlen > (socklen_t)offsetof(struct sockaddr_un, sun_path)) {
        const struct sockaddr_un *un = (const struct sockaddr_un *)addr;
        if (un->sun_path[0] == '\0') {
            if (g_unshare_net) {
                errno = EPERM;
                return -1;
            }
        } else if (g_active) {
            char spath[sizeof(un->sun_path) + 1];
            size_t maxlen = (size_t)addrlen - offsetof(struct sockaddr_un, sun_path);
            if (maxlen > sizeof(un->sun_path)) maxlen = sizeof(un->sun_path);
            memcpy(spath, un->sun_path, maxlen);
            spath[maxlen] = '\0';
            char mapped[PATH_MAX];
            if (resolve_path(AT_FDCWD, spath, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
            if (strlen(mapped) >= sizeof(un->sun_path)) {
                errno = ENAMETOOLONG;
                return -1;
            }
            struct sockaddr_un mod;
            memset(&mod, 0, sizeof(mod));
            mod.sun_family = AF_UNIX;
            strcpy(mod.sun_path, mapped);
            return real_connect(sockfd, (const struct sockaddr *)&mod,
                                (socklen_t)(offsetof(struct sockaddr_un, sun_path) + strlen(mapped) + 1));
        }
    }
    return real_connect(sockfd, addr, addrlen);
}

int gethostname(char *name, size_t len) {
    ensure_init();
    if (g_hostname && !g_in_hook) {
        size_t hlen = strlen(g_hostname);
        if (len == 0) { errno = ENAMETOOLONG; return -1; }
        if (hlen >= len) {
            memcpy(name, g_hostname, len);
            errno = ENAMETOOLONG;
            return -1;
        }
        memcpy(name, g_hostname, hlen + 1);
        return 0;
    }
    return real_gethostname(name, len);
}

int uname(struct utsname *buf) {
    ensure_init();
    int r = real_uname(buf);
    if (r == 0 && g_hostname && !g_in_hook && buf) {
        snprintf(buf->nodename, sizeof(buf->nodename), "%s", g_hostname);
    }
    return r;
}

int kill(pid_t pid, int sig) {
    ensure_init();
    if (g_unshare_pid && g_root_pid > 0 && !g_in_hook) {
        if (pid == -1) {
            errno = EPERM;
            return -1;
        }
        if (pid > 0 && !is_sandbox_pid(pid)) {
            errno = ESRCH;
            return -1;
        }
        if (pid < -1 && !is_sandbox_pid(-pid)) {
            errno = ESRCH;
            return -1;
        }
    }
    return real_kill(pid, sig);
}

void *dlopen(const char *filename, int flags) {
    ensure_init();
    if (g_active && !g_in_hook && filename && strchr(filename, '/')) {
        char mapped[PATH_MAX];
        if (resolve_path(AT_FDCWD, filename, 0, 1, mapped, sizeof(mapped), NULL) != 0) {
            return NULL;
        }
        return real_dlopen(mapped, flags);
    }
    return real_dlopen(filename, flags);
}

/* ==================== Execution & Environment Preservation Hooks ==================== */

static char *make_kv(const char *k, const char *v) {
    size_t len = strlen(k) + 1 + strlen(v) + 1;
    char *s = malloc(len);
    if (s) snprintf(s, len, "%s=%s", k, v);
    return s;
}

static int is_protected_env_key(const char *entry) {
    return strncmp(entry, "OHOS_BWRAP_MOUNTS=", 18) == 0 ||
           strncmp(entry, "OHOS_BWRAP_SO=", 14) == 0 ||
           strncmp(entry, "OHOS_BWRAP_VCWD=", 16) == 0 ||
           strncmp(entry, "OHOS_BWRAP_HOSTNAME=", 20) == 0 ||
           strncmp(entry, "OHOS_BWRAP_UNSHARE_NET=", 23) == 0 ||
           strncmp(entry, "OHOS_BWRAP_UNSHARE_PID=", 23) == 0 ||
           strncmp(entry, "OHOS_BWRAP_ROOT_PID=", 20) == 0 ||
           strncmp(entry, "OHOS_BWRAP_STATIC_POLICY=", 25) == 0 ||
           strncmp(entry, "OHOS_BWRAP_VERBOSE=", 19) == 0;
}

/* Preserve all sandbox env vars and LD_PRELOAD across execve/posix_spawn. */
static char **build_sandbox_envp(char *const envp[], int *allocated) {
    ensure_init();
    *allocated = 0;
    if (!g_any_policy) return (char **)envp;

    int count = 0;
    if (envp) {
        while (envp[count]) count++;
    }
    char **out = calloc((size_t)count + 12, sizeof(char *));
    if (!out) return (char **)envp;

    int j = 0;
    int has_preload = 0;
    for (int i = 0; i < count; i++) {
        if (is_protected_env_key(envp[i])) {
            continue; /* Re-injected from immutable internal state below */
        }
        if (strncmp(envp[i], "LD_PRELOAD=", 11) == 0 && g_so_path) {
            const char *cur = envp[i] + 11;
            if (strstr(cur, g_so_path)) {
                out[j++] = strdup(envp[i]);
            } else {
                size_t len = 11 + strlen(g_so_path) + 1 + strlen(cur) + 1;
                out[j] = malloc(len);
                if (*cur)
                    snprintf(out[j], len, "LD_PRELOAD=%s:%s", g_so_path, cur);
                else
                    snprintf(out[j], len, "LD_PRELOAD=%s", g_so_path);
                j++;
            }
            has_preload = 1;
        } else {
            out[j++] = strdup(envp[i]);
        }
    }

    if (g_mounts_env) out[j++] = make_kv("OHOS_BWRAP_MOUNTS", g_mounts_env);
    if (g_so_path) out[j++] = make_kv("OHOS_BWRAP_SO", g_so_path);
    char vcwd[PATH_MAX];
    if (g_active && get_virtual_cwd(vcwd, sizeof(vcwd)) == 0) {
        out[j++] = make_kv("OHOS_BWRAP_VCWD", vcwd);
    }
    if (g_hostname) out[j++] = make_kv("OHOS_BWRAP_HOSTNAME", g_hostname);
    if (g_unshare_net) out[j++] = make_kv("OHOS_BWRAP_UNSHARE_NET", "1");
    if (g_unshare_pid) out[j++] = make_kv("OHOS_BWRAP_UNSHARE_PID", "1");
    if (g_root_pid > 0) {
        char pbuf[32];
        snprintf(pbuf, sizeof(pbuf), "%d", (int)g_root_pid);
        out[j++] = make_kv("OHOS_BWRAP_ROOT_PID", pbuf);
    }
    if (g_static_policy) out[j++] = make_kv("OHOS_BWRAP_STATIC_POLICY", g_static_policy);
    if (g_verbose) out[j++] = make_kv("OHOS_BWRAP_VERBOSE", "1");
    if (!has_preload && g_so_path) out[j++] = make_kv("LD_PRELOAD", g_so_path);

    out[j] = NULL;
    *allocated = 1;
    return out;
}

static void free_envp(char **envp, int allocated) {
    if (!allocated || !envp) return;
    for (int i = 0; envp[i]; i++) free(envp[i]);
    free(envp);
}

int execve(const char *path, char *const argv[], char *const envp[]) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    if (check_exec_static_policy(mapped) != 0) return -1;
    int alloc = 0;
    char **new_envp = build_sandbox_envp(envp, &alloc);
    int r = real_execve(mapped, argv, new_envp);
    int saved = errno;
    free_envp(new_envp, alloc);
    errno = saved;
    return r;
}

int execveat(int dirfd, const char *path, char *const argv[], char *const envp[], int flags) {
    ensure_init();
    if (!real_execveat) {
        errno = ENOSYS;
        return -1;
    }
    char mapped[PATH_MAX];
    int target_fd = dirfd;
    if (path && *path) {
        int follow = (flags & AT_SYMLINK_NOFOLLOW) == 0;
        if (resolve_path(dirfd, path, 0, follow, mapped, sizeof(mapped), NULL) != 0) return -1;
        if (check_exec_static_policy(mapped) != 0) return -1;
        if (path[0] != '/' && g_active && !g_in_hook) target_fd = AT_FDCWD;
    } else {
        mapped[0] = '\0';
        char fdlink[64], ftarget[PATH_MAX];
        snprintf(fdlink, sizeof(fdlink), "/proc/self/fd/%d", dirfd);
        g_in_hook++;
        ssize_t n = real_readlink ? real_readlink(fdlink, ftarget, sizeof(ftarget) - 1) : -1;
        g_in_hook--;
        if (n > 0) {
            ftarget[n] = '\0';
            if (check_exec_static_policy(ftarget) != 0) return -1;
        }
    }
    int alloc = 0;
    char **new_envp = build_sandbox_envp(envp, &alloc);
    int r = real_execveat(target_fd, (path && *path) ? mapped : path, argv, new_envp, flags);
    int saved = errno;
    free_envp(new_envp, alloc);
    errno = saved;
    return r;
}

int execv(const char *path, char *const argv[]) {
    return execve(path, argv, environ);
}

int execvpe(const char *file, char *const argv[], char *const envp[]) {
    ensure_init();
    if (strchr(file, '/')) return execve(file, argv, envp);
    const char *path_env = getenv("PATH");
    if (!path_env) path_env = "/bin:/usr/bin";
    char *copy = strdup(path_env);
    char *save = NULL;
    int last_err = ENOENT;
    for (char *dir = strtok_r(copy, ":", &save); dir; dir = strtok_r(NULL, ":", &save)) {
        char cand[PATH_MAX];
        int n = snprintf(cand, sizeof(cand), "%s/%s", *dir ? dir : ".", file);
        if (n < 0 || (size_t)n >= sizeof(cand)) continue;
        execve(cand, argv, envp);
        if (errno != ENOENT && errno != ENOTDIR) last_err = errno;
    }
    free(copy);
    errno = last_err;
    return -1;
}

int execvp(const char *file, char *const argv[]) {
    return execvpe(file, argv, environ);
}

int execl(const char *path, const char *arg, ...) {
    va_list ap;
    int cap = 16, n = 0;
    char **argv = malloc((size_t)cap * sizeof(char *));
    if (!argv) { errno = ENOMEM; return -1; }
    argv[n++] = (char *)arg;
    va_start(ap, arg);
    while (arg) {
        arg = va_arg(ap, const char *);
        if (n >= cap) {
            cap *= 2;
            argv = realloc(argv, (size_t)cap * sizeof(char *));
        }
        argv[n++] = (char *)arg;
    }
    va_end(ap);
    int r = execve(path, argv, environ);
    int saved = errno;
    free(argv);
    errno = saved;
    return r;
}

int execlp(const char *file, const char *arg, ...) {
    va_list ap;
    int cap = 16, n = 0;
    char **argv = malloc((size_t)cap * sizeof(char *));
    if (!argv) { errno = ENOMEM; return -1; }
    argv[n++] = (char *)arg;
    va_start(ap, arg);
    while (arg) {
        arg = va_arg(ap, const char *);
        if (n >= cap) {
            cap *= 2;
            argv = realloc(argv, (size_t)cap * sizeof(char *));
        }
        argv[n++] = (char *)arg;
    }
    va_end(ap);
    int r = execvpe(file, argv, environ);
    int saved = errno;
    free(argv);
    errno = saved;
    return r;
}

int execle(const char *path, const char *arg, ...) {
    va_list ap;
    int cap = 16, n = 0;
    char **argv = malloc((size_t)cap * sizeof(char *));
    if (!argv) { errno = ENOMEM; return -1; }
    argv[n++] = (char *)arg;
    va_start(ap, arg);
    while (arg) {
        arg = va_arg(ap, const char *);
        if (n >= cap) {
            cap *= 2;
            argv = realloc(argv, (size_t)cap * sizeof(char *));
        }
        argv[n++] = (char *)arg;
    }
    char *const *envp = va_arg(ap, char *const *);
    va_end(ap);
    int r = execve(path, argv, envp);
    int saved = errno;
    free(argv);
    errno = saved;
    return r;
}

int posix_spawn_file_actions_addopen(posix_spawn_file_actions_t *fa, int fd,
                                     const char *path, int oflag, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    int follow = (oflag & O_NOFOLLOW) == 0;
    if (resolve_path_ex(AT_FDCWD, path, is_write_flags(oflag), follow, oflag,
                        mapped, sizeof(mapped), NULL, 0, NULL) != 0)
        return errno ? errno : EACCES;
    return real_addopen(fa, fd, mapped, oflag, mode);
}

int posix_spawn_file_actions_addchdir_np(posix_spawn_file_actions_t *fa, const char *path) {
    ensure_init();
    if (!real_addchdir_np) return ENOSYS;
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0)
        return errno ? errno : EACCES;
    return real_addchdir_np(fa, mapped);
}

int posix_spawn(pid_t *pid, const char *path,
                const posix_spawn_file_actions_t *file_actions,
                const posix_spawnattr_t *attrp,
                char *const argv[], char *const envp[]) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0)
        return errno ? errno : EACCES;
    if (check_exec_static_policy(mapped) != 0) return errno ? errno : EACCES;
    int alloc = 0;
    char **new_envp = build_sandbox_envp(envp, &alloc);
    int r = real_posix_spawn(pid, mapped, file_actions, attrp, argv, new_envp);
    free_envp(new_envp, alloc);
    return r;
}

int posix_spawnp(pid_t *pid, const char *file,
                 const posix_spawn_file_actions_t *file_actions,
                 const posix_spawnattr_t *attrp,
                 char *const argv[], char *const envp[]) {
    ensure_init();
    if (strchr(file, '/')) {
        return posix_spawn(pid, file, file_actions, attrp, argv, envp);
    }
    const char *path_env = getenv("PATH");
    if (!path_env) path_env = "/bin:/usr/bin";
    char *copy = strdup(path_env);
    char *save = NULL;
    int last_err = ENOENT;
    for (char *dir = strtok_r(copy, ":", &save); dir; dir = strtok_r(NULL, ":", &save)) {
        char cand[PATH_MAX], mapped[PATH_MAX];
        int n = snprintf(cand, sizeof(cand), "%s/%s", *dir ? dir : ".", file);
        if (n < 0 || (size_t)n >= sizeof(cand)) continue;
        if (resolve_path(AT_FDCWD, cand, 0, 1, mapped, sizeof(mapped), NULL) != 0) {
            if (errno != ENOENT) last_err = errno;
            continue;
        }
        g_in_hook++;
        int ok = (real_access && real_access(mapped, X_OK) == 0);
        g_in_hook--;
        if (ok) {
            free(copy);
            return posix_spawn(pid, cand, file_actions, attrp, argv, envp);
        }
    }
    free(copy);
    return last_err;
}

int system(const char *cmd) {
    ensure_init();
    if (!cmd) return 1;
    char *argv[] = {"sh", "-c", (char *)cmd, NULL};
    pid_t pid = -1;
    int err = posix_spawn(&pid, "/bin/sh", NULL, NULL, argv, environ);
    if (err != 0) {
        errno = err;
        return -1;
    }
    int st = 0;
    while (waitpid(pid, &st, 0) < 0 && errno == EINTR) {}
    return st;
}

FILE *popen(const char *cmd, const char *type) {
    ensure_init();
    if (g_any_policy && !g_in_hook) {
        /* Restore sandbox env vars in case caller cleared/unset LD_PRELOAD. */
        if (g_mounts_env) setenv("OHOS_BWRAP_MOUNTS", g_mounts_env, 1);
        if (g_so_path) {
            setenv("OHOS_BWRAP_SO", g_so_path, 1);
            const char *cur = getenv("LD_PRELOAD");
            if (!cur || !strstr(cur, g_so_path)) {
                if (cur && *cur) {
                    char *j = malloc(strlen(g_so_path) + strlen(cur) + 2);
                    if (j) {
                        sprintf(j, "%s:%s", g_so_path, cur);
                        setenv("LD_PRELOAD", j, 1);
                        free(j);
                    }
                } else {
                    setenv("LD_PRELOAD", g_so_path, 1);
                }
            }
        }
        char vcwd[PATH_MAX];
        if (g_active && get_virtual_cwd(vcwd, sizeof(vcwd)) == 0) {
            setenv("OHOS_BWRAP_VCWD", vcwd, 1);
        }
        if (g_hostname) setenv("OHOS_BWRAP_HOSTNAME", g_hostname, 1);
        if (g_unshare_net) setenv("OHOS_BWRAP_UNSHARE_NET", "1", 1);
        if (g_unshare_pid) setenv("OHOS_BWRAP_UNSHARE_PID", "1", 1);
        if (g_root_pid > 0) {
            char pbuf[32];
            snprintf(pbuf, sizeof(pbuf), "%d", (int)g_root_pid);
            setenv("OHOS_BWRAP_ROOT_PID", pbuf, 1);
        }
        if (g_static_policy) setenv("OHOS_BWRAP_STATIC_POLICY", g_static_policy, 1);
    }
    return real_popen(cmd, type);
}

/* ==================== libc syscall() Wrapper Interception ==================== */

long syscall(long number, ...) {
    if (!real_syscall) real_syscall = dlsym(RTLD_NEXT, "syscall");
    va_list ap;
    va_start(ap, number);
    long a1 = va_arg(ap, long);
    long a2 = va_arg(ap, long);
    long a3 = va_arg(ap, long);
    long a4 = va_arg(ap, long);
    long a5 = va_arg(ap, long);
    long a6 = va_arg(ap, long);
    va_end(ap);

    ensure_init();
    if (!g_any_policy || g_in_hook) {
        return real_syscall(number, a1, a2, a3, a4, a5, a6);
    }

    switch (number) {
        case SYS_openat:
            return openat((int)a1, (const char *)a2, (int)a3, (mode_t)a4);
        case SYS_openat2: {
            /* HongMeng Kernel 1.13 kills SYS_openat2 with SIGSYS; safely emulate basic flags. */
            const struct bwrap_open_how *how = (const struct bwrap_open_how *)a3;
            size_t sz = (size_t)a4;
            if (!how || sz < sizeof(struct bwrap_open_how)) {
                errno = EINVAL;
                return -1;
            }
            if (how->resolve & ~((uint64_t)RESOLVE_NO_SYMLINKS)) {
                errno = ENOSYS;
                return -1;
            }
            int fl = (int)how->flags;
            if (how->resolve & RESOLVE_NO_SYMLINKS) fl |= O_NOFOLLOW;
            return openat((int)a1, (const char *)a2, fl, (mode_t)how->mode);
        }
        case SYS_faccessat:
            return faccessat((int)a1, (const char *)a2, (int)a3, 0);
        case SYS_faccessat2:
            return faccessat((int)a1, (const char *)a2, (int)a3, (int)a4);
        case SYS_statx:
            return statx((int)a1, (const char *)a2, (int)a3, (unsigned int)a4, (struct statx *)a5);
        case SYS_newfstatat:
            return fstatat((int)a1, (const char *)a2, (struct stat *)a3, (int)a4);
        case SYS_unlinkat:
            return unlinkat((int)a1, (const char *)a2, (int)a3);
        case SYS_mkdirat:
            return mkdirat((int)a1, (const char *)a2, (mode_t)a3);
        case SYS_renameat:
            return renameat((int)a1, (const char *)a2, (int)a3, (const char *)a4);
        case SYS_renameat2:
            return renameat2((int)a1, (const char *)a2, (int)a3, (const char *)a4, (unsigned int)a5);
        case SYS_fchmodat:
            return fchmodat((int)a1, (const char *)a2, (mode_t)a3, (int)a4);
        case SYS_fchownat:
            return fchownat((int)a1, (const char *)a2, (uid_t)a3, (gid_t)a4, (int)a5);
        case SYS_symlinkat:
            return symlinkat((const char *)a1, (int)a2, (const char *)a3);
        case SYS_linkat:
            return linkat((int)a1, (const char *)a2, (int)a3, (const char *)a4, (int)a5);
        case SYS_readlinkat:
            return readlinkat((int)a1, (const char *)a2, (char *)a3, (size_t)a4);
        case SYS_utimensat:
            return utimensat((int)a1, (const char *)a2, (const struct timespec *)a3, (int)a4);
        case SYS_chdir:
            return chdir((const char *)a1);
        case SYS_fchdir:
            return fchdir((int)a1);
        case SYS_execve:
            return execve((const char *)a1, (char *const *)a2, (char *const *)a3);
        case SYS_execveat:
            return execveat((int)a1, (const char *)a2, (char *const *)a3, (char *const *)a4, (int)a5);
        case SYS_kill:
            return kill((pid_t)a1, (int)a2);
        default:
            return real_syscall(number, a1, a2, a3, a4, a5, a6);
    }
}

/* ==================== 64-bit Symbol Aliases ==================== */

#undef open64
#undef openat64
#undef creat64
#undef fopen64
#undef freopen64
#undef truncate64
#undef stat64
#undef lstat64
#undef fstatat64
#undef statfs64
#undef statvfs64
#undef readdir64
#undef mkstemp64
#undef mkostemp64
#undef mkstemps64
#undef mkostemps64
#undef fcntl64
extern __typeof(open) open64 __attribute__((alias("open")));
extern __typeof(openat) openat64 __attribute__((alias("openat")));
extern __typeof(creat) creat64 __attribute__((alias("creat")));
extern __typeof(fopen) fopen64 __attribute__((alias("fopen")));
extern __typeof(freopen) freopen64 __attribute__((alias("freopen")));
extern __typeof(truncate) truncate64 __attribute__((alias("truncate")));
extern __typeof(stat) stat64 __attribute__((alias("stat")));
extern __typeof(lstat) lstat64 __attribute__((alias("lstat")));
extern __typeof(fstatat) fstatat64 __attribute__((alias("fstatat")));
extern __typeof(statfs) statfs64 __attribute__((alias("statfs")));
extern __typeof(statvfs) statvfs64 __attribute__((alias("statvfs")));
extern __typeof(readdir) readdir64 __attribute__((alias("readdir")));
extern __typeof(mkstemp) mkstemp64 __attribute__((alias("mkstemp")));
extern __typeof(mkostemp) mkostemp64 __attribute__((alias("mkostemp")));
extern __typeof(mkstemps) mkstemps64 __attribute__((alias("mkstemps")));
extern __typeof(mkostemps) mkostemps64 __attribute__((alias("mkostemps")));
extern __typeof(fcntl) fcntl64 __attribute__((alias("fcntl")));
