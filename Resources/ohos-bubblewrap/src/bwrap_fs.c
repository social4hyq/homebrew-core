#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

extern char **environ;

#define MAX_MOUNTS 256

struct mount_rule {
    char *dest;
    size_t dest_len;
    char *src;
    size_t src_len;
    char *real_src;
    size_t real_src_len;
    int ro;
};

static struct mount_rule g_rules[MAX_MOUNTS];
static int g_rule_count = 0;
static int g_active = 0;
static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;
static __thread int g_in_hook = 0;
static char *g_mounts_env = NULL;
static char *g_so_path = NULL;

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
static int (*real_access)(const char *, int) = NULL;
static int (*real_faccessat)(int, const char *, int, int) = NULL;
static ssize_t (*real_readlink)(const char *, char *, size_t) = NULL;
static ssize_t (*real_readlinkat)(int, const char *, char *, size_t) = NULL;
static DIR *(*real_opendir)(const char *) = NULL;
static int (*real_chdir)(const char *) = NULL;
static int (*real_execve)(const char *, char *const[], char *const[]) = NULL;
static int (*real_execveat)(int, const char *, char *const[], char *const[], int) = NULL;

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
    real_access = dlsym(RTLD_NEXT, "access");
    real_faccessat = dlsym(RTLD_NEXT, "faccessat");
    real_readlink = dlsym(RTLD_NEXT, "readlink");
    real_readlinkat = dlsym(RTLD_NEXT, "readlinkat");
    real_opendir = dlsym(RTLD_NEXT, "opendir");
    real_chdir = dlsym(RTLD_NEXT, "chdir");
    real_execve = dlsym(RTLD_NEXT, "execve");
    real_execveat = dlsym(RTLD_NEXT, "execveat");
}

static void init_bwrap_fs_once(void) {
    resolve_reals_once();

    const char *env = getenv("OHOS_BWRAP_MOUNTS");
    if (!env || !*env) return;

    g_mounts_env = strdup(env);
    const char *so = getenv("OHOS_BWRAP_SO");
    if (so && *so) g_so_path = strdup(so);

    char *copy = strdup(env);
    if (!copy) return;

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
                struct mount_rule *r = &g_rules[g_rule_count++];
                r->dest = strdup(f1);
                r->dest_len = strlen(r->dest);
                r->src = strdup(f2);
                r->src_len = strlen(r->src);
                r->real_src = realpath(r->src, NULL);
                if (!r->real_src) r->real_src = strdup(r->src);
                r->real_src_len = strlen(r->real_src);
                r->ro = (f3[0] == '1');
            }
        }
        rec = strtok_r(NULL, "\x1e", &rec_save);
    }
    g_in_hook--;
    free(copy);
    if (g_rule_count > 0) g_active = 1;
}

__attribute__((constructor))
static void ctor_init(void) {
    pthread_once(&g_init_once, init_bwrap_fs_once);
}

static void ensure_init(void) {
    pthread_once(&g_init_once, init_bwrap_fs_once);
}

static int path_prefix_match(const char *path, const char *prefix, size_t plen) {
    if (plen == 1 && prefix[0] == '/') return 1;
    return strncmp(path, prefix, plen) == 0 && (path[plen] == '\0' || path[plen] == '/');
}

static int normalize_path(int dirfd, const char *path, char *out, size_t out_sz) {
    if (!path || !*path) return -1;
    char raw[PATH_MAX * 2];
    if (path[0] == '/') {
        int n = snprintf(raw, sizeof(raw), "%s", path);
        if (n < 0 || (size_t)n >= sizeof(raw)) return -1;
    } else {
        char base[PATH_MAX];
        if (dirfd == AT_FDCWD) {
            if (!getcwd(base, sizeof(base))) return -1;
        } else {
            char fdlink[64];
            snprintf(fdlink, sizeof(fdlink), "/proc/self/fd/%d", dirfd);
            ssize_t n = real_readlink ? real_readlink(fdlink, base, sizeof(base) - 1)
                                      : readlink(fdlink, base, sizeof(base) - 1);
            if (n <= 0) return -1;
            base[n] = '\0';
        }
        int n = snprintf(raw, sizeof(raw), "%s/%s", base, path);
        if (n < 0 || (size_t)n >= sizeof(raw)) return -1;
    }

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

/* Check that a realpath-resolved host path is permitted under the mount rules. */
static int check_real_host_path(const char *mapped, int need_write, int follow_leaf) {
    char real_buf[PATH_MAX];
    char *resolved = NULL;
    g_in_hook++;
    if (follow_leaf) {
        resolved = realpath(mapped, real_buf);
    }
    if (!resolved) {
        char dup[PATH_MAX];
        int n = snprintf(dup, sizeof(dup), "%s", mapped);
        if (n >= 0 && (size_t)n < sizeof(dup)) {
            char *dir = dirname(dup);
            resolved = realpath(dir, real_buf);
        }
    }
    g_in_hook--;
    if (!resolved) return 0;

    int best_idx = -1;
    size_t best_len = 0;
    for (int i = 0; i < g_rule_count; i++) {
        struct mount_rule *r = &g_rules[i];
        if (path_prefix_match(resolved, r->real_src, r->real_src_len)) {
            if (r->real_src_len >= best_len) {
                best_len = r->real_src_len;
                best_idx = i;
            }
        }
    }
    if (best_idx < 0) {
        errno = EACCES;
        return -1;
    }
    if (need_write && g_rules[best_idx].ro) {
        errno = EROFS;
        return -1;
    }
    return 0;
}

/* Returns 0 if allowed (and fills mapped, ro), -1 if denied (sets errno). */
static int resolve_path(int dirfd, const char *path, int need_write, int follow_leaf,
                        char *mapped, size_t mapped_sz, int *is_ro) {
    ensure_init();
    if (!g_active || g_in_hook) {
        int n = snprintf(mapped, mapped_sz, "%s", path ? path : "");
        if (n < 0 || (size_t)n >= mapped_sz) {
            errno = ENAMETOOLONG;
            return -1;
        }
        if (is_ro) *is_ro = 0;
        return 0;
    }

    char norm[PATH_MAX];
    if (normalize_path(dirfd, path, norm, sizeof(norm)) != 0) {
        int n = snprintf(mapped, mapped_sz, "%s", path ? path : "");
        if (n < 0 || (size_t)n >= mapped_sz) {
            errno = ENAMETOOLONG;
            return -1;
        }
        if (is_ro) *is_ro = 0;
        return 0;
    }

    int best_idx = -1;
    size_t best_len = 0;
    for (int i = 0; i < g_rule_count; i++) {
        struct mount_rule *r = &g_rules[i];
        if (path_prefix_match(norm, r->dest, r->dest_len) && r->dest_len >= best_len) {
            best_len = r->dest_len;
            best_idx = i;
        }
    }

    if (best_idx < 0) {
        errno = EACCES;
        return -1;
    }

    struct mount_rule *best = &g_rules[best_idx];
    if (need_write && best->ro) {
        errno = EROFS;
        return -1;
    }

    const char *suffix = (best->dest_len == 1 && best->dest[0] == '/')
                             ? norm
                             : norm + best->dest_len;
    int n;
    if (best->src_len == 1 && best->src[0] == '/') {
        n = snprintf(mapped, mapped_sz, "%s", suffix[0] ? suffix : "/");
    } else if (suffix[0] == '\0') {
        n = snprintf(mapped, mapped_sz, "%s", best->src);
    } else if (suffix[0] == '/') {
        n = snprintf(mapped, mapped_sz, "%s%s", best->src, suffix);
    } else {
        n = snprintf(mapped, mapped_sz, "%s/%s", best->src, suffix);
    }
    if (n < 0 || (size_t)n >= mapped_sz) {
        errno = ENAMETOOLONG;
        return -1;
    }

    if (check_real_host_path(mapped, need_write, follow_leaf) != 0) {
        return -1;
    }

    if (is_ro) *is_ro = best->ro;
    return 0;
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
    char mapped[PATH_MAX];
    int follow = (flags & O_NOFOLLOW) == 0;
    if (resolve_path(AT_FDCWD, path, is_write_flags(flags), follow, mapped, sizeof(mapped), NULL) != 0)
        return -1;
    return need_mode ? real_open(mapped, flags, mode) : real_open(mapped, flags);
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
    char mapped[PATH_MAX];
    int follow = (flags & O_NOFOLLOW) == 0;
    if (resolve_path(dirfd, path, is_write_flags(flags), follow, mapped, sizeof(mapped), NULL) != 0)
        return -1;
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
    return need_mode ? real_openat(target_fd, mapped, flags, mode)
                     : real_openat(target_fd, mapped, flags);
}

int creat(const char *path, mode_t mode) {
    return open(path, O_CREAT | O_WRONLY | O_TRUNC, mode);
}


FILE *fopen(const char *path, const char *mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, is_write_mode(mode), 1, mapped, sizeof(mapped), NULL) != 0)
        return NULL;
    return real_fopen(mapped, mode);
}


FILE *freopen(const char *path, const char *mode, FILE *stream) {
    ensure_init();
    if (!path) return real_freopen(path, mode, stream);
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, is_write_mode(mode), 1, mapped, sizeof(mapped), NULL) != 0)
        return NULL;
    return real_freopen(mapped, mode, stream);
}


int unlink(const char *path) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_unlink(mapped);
}

int unlinkat(int dirfd, const char *path, int flags) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
    return real_unlinkat(target_fd, mapped, flags);
}

int rmdir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_rmdir(mapped);
}

int mkdir(const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_mkdir(mapped, mode);
}

int mkdirat(int dirfd, const char *path, mode_t mode) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(dirfd, path, 1, 0, mapped, sizeof(mapped), NULL) != 0) return -1;
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
    return real_mkdirat(target_fd, mapped, mode);
}

int rename(const char *oldpath, const char *newpath) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    if (resolve_path(AT_FDCWD, oldpath, 1, 0, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(AT_FDCWD, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    return real_rename(m_old, m_new);
}

int renameat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    if (resolve_path(olddirfd, oldpath, 1, 0, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(newdirfd, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    int f1 = (oldpath && oldpath[0] != '/' && g_active) ? AT_FDCWD : olddirfd;
    int f2 = (newpath && newpath[0] != '/' && g_active) ? AT_FDCWD : newdirfd;
    return real_renameat(f1, m_old, f2, m_new);
}

int renameat2(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, unsigned int flags) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    if (resolve_path(olddirfd, oldpath, 1, 0, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(newdirfd, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    int f1 = (oldpath && oldpath[0] != '/' && g_active) ? AT_FDCWD : olddirfd;
    int f2 = (newpath && newpath[0] != '/' && g_active) ? AT_FDCWD : newdirfd;
    return real_renameat2(f1, m_old, f2, m_new, flags);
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
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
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
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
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
    int target_fd = (linkpath && linkpath[0] != '/' && g_active) ? AT_FDCWD : newdirfd;
    return real_symlinkat(target, target_fd, mapped);
}

int link(const char *oldpath, const char *newpath) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    if (resolve_path(AT_FDCWD, oldpath, 0, 0, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(AT_FDCWD, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    return real_link(m_old, m_new);
}

int linkat(int olddirfd, const char *oldpath, int newdirfd, const char *newpath, int flags) {
    ensure_init();
    char m_old[PATH_MAX], m_new[PATH_MAX];
    int follow = (flags & AT_SYMLINK_FOLLOW) != 0;
    if (resolve_path(olddirfd, oldpath, 0, follow, m_old, sizeof(m_old), NULL) != 0) return -1;
    if (resolve_path(newdirfd, newpath, 1, 0, m_new, sizeof(m_new), NULL) != 0) return -1;
    int f1 = (oldpath && oldpath[0] != '/' && g_active) ? AT_FDCWD : olddirfd;
    int f2 = (newpath && newpath[0] != '/' && g_active) ? AT_FDCWD : newdirfd;
    return real_linkat(f1, m_old, f2, m_new, flags);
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
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
    return real_fstatat(target_fd, mapped, buf, flags);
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
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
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
    int target_fd = (path && path[0] != '/' && g_active) ? AT_FDCWD : dirfd;
    return real_readlinkat(target_fd, mapped, buf, bufsiz);
}

DIR *opendir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return NULL;
    return real_opendir(mapped);
}

int chdir(const char *path) {
    ensure_init();
    char mapped[PATH_MAX];
    if (resolve_path(AT_FDCWD, path, 0, 1, mapped, sizeof(mapped), NULL) != 0) return -1;
    return real_chdir(mapped);
}

/* Preserve sandbox env vars across execve so children cannot drop LD_PRELOAD. */
static char **build_sandbox_envp(char *const envp[], int *allocated) {
    ensure_init();
    *allocated = 0;
    if (!g_active || !g_mounts_env) return (char **)envp;

    int count = 0;
    if (envp) {
        while (envp[count]) count++;
    }
    char **out = calloc((size_t)count + 4, sizeof(char *));
    if (!out) return (char **)envp;

    int j = 0;
    int has_preload = 0, has_mounts = 0, has_so = 0;
    for (int i = 0; i < count; i++) {
        if (strncmp(envp[i], "OHOS_BWRAP_MOUNTS=", 18) == 0) {
            if (!has_mounts) {
                size_t len = 18 + strlen(g_mounts_env) + 1;
                out[j] = malloc(len);
                snprintf(out[j], len, "OHOS_BWRAP_MOUNTS=%s", g_mounts_env);
                j++;
                has_mounts = 1;
            }
        } else if (strncmp(envp[i], "OHOS_BWRAP_SO=", 14) == 0 && g_so_path) {
            if (!has_so) {
                size_t len = 14 + strlen(g_so_path) + 1;
                out[j] = malloc(len);
                snprintf(out[j], len, "OHOS_BWRAP_SO=%s", g_so_path);
                j++;
                has_so = 1;
            }
        } else if (strncmp(envp[i], "LD_PRELOAD=", 11) == 0 && g_so_path) {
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
    if (!has_mounts) {
        size_t len = 18 + strlen(g_mounts_env) + 1;
        out[j] = malloc(len);
        snprintf(out[j], len, "OHOS_BWRAP_MOUNTS=%s", g_mounts_env);
        j++;
    }
    if (!has_so && g_so_path) {
        size_t len = 14 + strlen(g_so_path) + 1;
        out[j] = malloc(len);
        snprintf(out[j], len, "OHOS_BWRAP_SO=%s", g_so_path);
        j++;
    }
    if (!has_preload && g_so_path) {
        size_t len = 11 + strlen(g_so_path) + 1;
        out[j] = malloc(len);
        snprintf(out[j], len, "LD_PRELOAD=%s", g_so_path);
        j++;
    }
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
        if (path[0] != '/' && g_active) target_fd = AT_FDCWD;
    } else {
        mapped[0] = '\0';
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

#undef open64
#undef openat64
#undef creat64
#undef fopen64
#undef freopen64
#undef truncate64
#undef stat64
#undef lstat64
#undef fstatat64
extern __typeof(open) open64 __attribute__((alias("open")));
extern __typeof(openat) openat64 __attribute__((alias("openat")));
extern __typeof(creat) creat64 __attribute__((alias("creat")));
extern __typeof(fopen) fopen64 __attribute__((alias("fopen")));
extern __typeof(freopen) freopen64 __attribute__((alias("freopen")));
extern __typeof(truncate) truncate64 __attribute__((alias("truncate")));
extern __typeof(stat) stat64 __attribute__((alias("stat")));
extern __typeof(lstat) lstat64 __attribute__((alias("lstat")));
extern __typeof(fstatat) fstatat64 __attribute__((alias("fstatat")));
