/*
 * LD_PRELOAD shim for the imported Antigravity language server (glibc).
 *
 * HarmonyOS HAP seccomp kills the process with SIGSYS for newer Linux
 * syscalls instead of returning ENOSYS. The pinned engine, glibc and loader
 * are patched for the syscalls known at this release, and this shim covers
 * both libc's syscall() wrapper and any remaining direct svc instructions by
 * turning trapped syscalls into ENOSYS.
 */
typedef __builtin_va_list va_list;

extern int *__errno_location(void);
extern int sigaction(int, const void *, void *);
extern char *getenv(const char *);
extern int open(const char *, int, ...);
extern int close(int);
extern long write(int, const void *, unsigned long);
extern long read(int, void *, unsigned long);
extern int unsetenv(const char *);
extern int pthread_create(unsigned long *, const void *, void *(*)(void *), void *);
extern int nanosleep(const void *, void *);
extern int pipe(int *);
extern int dup(int);
extern int dup2(int, int);

struct agy_timespec {
  long tv_sec;
  long tv_nsec;
};

typedef struct {
  unsigned long __val[16];
} agy_sigset_t;

struct agy_sigaction {
  void (*sa_sigaction)(int, void *, void *);
  agy_sigset_t sa_mask;
  int sa_flags;
  int __pad;
  void (*sa_restorer)(void);
};

struct agy_mcontext {
  unsigned long long fault_address;
  unsigned long long regs[31];
  unsigned long long sp;
  unsigned long long pc;
  unsigned long long pstate;
  unsigned char __reserved[4096];
} __attribute__((aligned(16)));

struct agy_ucontext {
  unsigned long uc_flags;
  struct agy_ucontext *uc_link;
  struct {
    void *ss_sp;
    int ss_flags;
    unsigned long ss_size;
  } uc_stack;
  unsigned long uc_sigmask[16];
  struct agy_mcontext uc_mcontext;
};

static char agy_trace_path[512];
static int agy_stderr_pipe = -1;
static int agy_stderr_original = -1;
static int agy_is_engine;
static volatile int agy_selftest_mode;
static unsigned char agy_altstack[64 * 1024] __attribute__((aligned(16)));


static long agy_raw_syscall(long number, long a1, long a2, long a3,
                            long a4, long a5, long a6) {
  register long x8 __asm__("x8") = number;
  register long x0 __asm__("x0") = a1;
  register long x1 __asm__("x1") = a2;
  register long x2 __asm__("x2") = a3;
  register long x3 __asm__("x3") = a4;
  register long x4 __asm__("x4") = a5;
  register long x5 __asm__("x5") = a6;
  __asm__ volatile("svc #0"
      : "+r"(x0)
      : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x8)
      : "memory");
  return x0;
}

static unsigned long agy_getpid(void) {
  return (unsigned long)agy_raw_syscall(172, 0, 0, 0, 0, 0, 0);
}

static int contains_bytes(const char *haystack, unsigned long length,
                          const char *needle) {
  unsigned long n = 0;
  while (needle[n]) n++;
  if (n == 0 || length < n) return 0;
  for (unsigned long i = 0; i + n <= length; i++) {
    unsigned long j = 0;
    while (j < n && haystack[i + j] == needle[j]) j++;
    if (j == n) return 1;
  }
  return 0;
}

static unsigned long bounded_length(const char *text, unsigned long limit) {
  unsigned long length = 0;
  while (length < limit && text[length]) length++;
  return length;
}

static int agy_seen_glibc_loader;
static int agy_seen_runtime_libc;

static void scan_maps(void) {
  int fd = open("/proc/self/maps", 0);
  if (fd < 0) return;
  char buf[4096];
  char tail[48];
  unsigned long tail_len = 0;
  for (int chunk = 0; chunk < 32; chunk++) {
    long n = read(fd, buf + tail_len, sizeof(buf) - tail_len - 1);
    if (n <= 0) break;
    unsigned long total = tail_len + (unsigned long)n;
    buf[total] = 0;
    if (contains_bytes(buf, total, "ld-linux-aarch64.so.1")) agy_seen_glibc_loader = 1;
    if (contains_bytes(buf, total, "antigravity-desktop/glibc/libc.so.6")) agy_seen_runtime_libc = 1;
    tail_len = total < sizeof(tail) ? total : sizeof(tail);
    for (unsigned long i = 0; i < tail_len; i++) {
      tail[i] = buf[total - tail_len + i];
    }
    for (unsigned long i = 0; i < tail_len; i++) buf[i] = tail[i];
  }
  close(fd);
}

static void setup_trace_path(void) {
  char *home = getenv("HOME");
  if (!home || home[0] != '/') return;
  const char *suffix = "/.local/share/antigravity-desktop/agy-compat-trace.log";
  unsigned long i = 0;
  for (; home[i] && i + 1 < sizeof(agy_trace_path) - 64; i++) {
    agy_trace_path[i] = home[i];
  }
  if (!home[i]) {
    unsigned long j = 0;
    while (suffix[j] && i + 1 < sizeof(agy_trace_path)) {
      agy_trace_path[i++] = suffix[j++];
    }
    agy_trace_path[i] = 0;
  }
}

static void append_str(char **out, const char *text) {
  while (*text) *(*out)++ = *text++;
}

static void append_dec(char **out, unsigned long value) {
  char digits[24];
  int count = 0;
  if (value == 0) {
    *(*out)++ = '0';
    return;
  }
  while (value) {
    digits[count++] = (char)('0' + (value % 10));
    value /= 10;
  }
  while (count) *(*out)++ = digits[--count];
}

static void append_signed(char **out, long value) {
  if (value < 0) {
    *(*out)++ = '-';
    append_dec(out, (unsigned long)(-value));
  } else {
    append_dec(out, (unsigned long)value);
  }
}

static void agy_raw_trace_pair(const char *label, unsigned long number, long value) {
  if (!agy_trace_path[0]) return;
  char line[192];
  char *p = line;
  append_str(&p, label);
  append_str(&p, " pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " n=");
  append_dec(&p, number);
  append_str(&p, " v=");
  append_signed(&p, value);
  append_str(&p, "\n");
  long fd = agy_raw_syscall(56 /* openat */, -100, (long)agy_trace_path, 0x441, 0600, 0, 0);
  if (fd >= 0) {
    agy_raw_syscall(64 /* write */, fd, (long)line, (long)(p - line), 0, 0, 0);
    agy_raw_syscall(57 /* close */, fd, 0, 0, 0, 0, 0);
  }
}

static void append_hex(char **out, unsigned long value) {
  static const char hex[] = "0123456789abcdef";
  char digits[20];
  int count = 0;
  append_str(out, "0x");
  if (value == 0) {
    *(*out)++ = '0';
    return;
  }
  while (value) {
    digits[count++] = hex[value & 15];
    value >>= 4;
  }
  while (count) *(*out)++ = digits[--count];
}

static void trace_lost(unsigned long iteration) {
  if (!agy_trace_path[0]) return;
  int fd = open(agy_trace_path, 0x441, 0600);
  if (fd < 0) return;
  char line[128];
  char *p = line;
  append_str(&p, "LOST pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " iter=");
  append_dec(&p, iteration);
  append_str(&p, "\n");
  write(fd, line, (unsigned long)(p - line));
  close(fd);
}

static void trace_init(int sigaction_result, int env_lib, int env_preload) {
  if (!agy_trace_path[0]) return;
  int fd = open(agy_trace_path, 0x441 /* O_WRONLY|O_CREAT|O_APPEND */, 0600);
  if (fd < 0) return;
  char line[256];
  char *p = line;
  append_str(&p, "INIT pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " engine=");
  append_dec(&p, (unsigned long)agy_is_engine);
  append_str(&p, " glibc=");
  append_dec(&p, (unsigned long)agy_seen_glibc_loader);
  append_str(&p, " libc_runtime=");
  append_dec(&p, (unsigned long)agy_seen_runtime_libc);
  append_str(&p, " env_lib=");
  append_dec(&p, (unsigned long)env_lib);
  append_str(&p, " env_preload=");
  append_dec(&p, (unsigned long)env_preload);
  append_str(&p, " sigaction=");
  append_dec(&p, (unsigned long)(long)sigaction_result);
  append_str(&p, "\n");
  write(fd, line, (unsigned long)(p - line));
  close(fd);
}

static void trace_rearm(int iteration, int result) {
  if (!agy_trace_path[0]) return;
  int fd = open(agy_trace_path, 0x441, 0600);
  if (fd < 0) return;
  char line[128];
  char *p = line;
  append_str(&p, "REARM pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " iter=");
  append_dec(&p, (unsigned long)iteration);
  append_str(&p, " sigaction=");
  append_dec(&p, (unsigned long)(long)result);
  append_str(&p, "\n");
  write(fd, line, (unsigned long)(p - line));
  close(fd);
}

static void agy_sigsys_handler(int signal_number, void *info, void *context);
static int agy_compat_install_handler(void);

static void trace_text(const char *text) {
  if (!agy_trace_path[0]) return;
  int fd = open(agy_trace_path, 0x441, 0600);
  if (fd < 0) return;
  unsigned long length = bounded_length(text, 512);
  write(fd, text, length);
  close(fd);
}

static void trace_selftest_value(const char *label, long value) {
  if (!agy_trace_path[0]) return;
  int fd = open(agy_trace_path, 0x441, 0600);
  if (fd < 0) return;
  char line[160];
  char *p = line;
  append_str(&p, label);
  append_dec(&p, (unsigned long)value);
  append_str(&p, "\n");
  write(fd, line, (unsigned long)(p - line));
  close(fd);
}

static void agy_test_one_syscall(unsigned long number) {
  int fds[2] = {-1, -1};
  agy_compat_install_handler();
  long pr = agy_raw_syscall(59 /* pipe2 */, (long)fds, 0, 0, 0, 0, 0);
  if (pr != 0) return;
  long child = agy_raw_syscall(220 /* clone */, 17 /* SIGCHLD */, 0, 0, 0, 0, 0);
  if (child == 0) {
    agy_raw_syscall(57 /* close */, (long)fds[0], 0, 0, 0, 0, 0);
    register long x8 __asm__("x8") = (long)number;
    register long x0 __asm__("x0") = 0;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8) : "memory");
    long child_result = x0;
    agy_raw_syscall(64 /* write */, (long)fds[1], (long)&child_result, 8, 0, 0, 0);
    agy_raw_syscall(57 /* close */, (long)fds[1], 0, 0, 0, 0, 0);
    agy_raw_syscall(94 /* exit_group */, 0, 0, 0, 0, 0, 0);
    for (;;) {}
  }
  if (child < 0) {
    agy_raw_syscall(57, (long)fds[0], 0, 0, 0, 0, 0);
    agy_raw_syscall(57, (long)fds[1], 0, 0, 0, 0, 0);
    agy_raw_trace_pair("SCLONE", number, child);
    return;
  }
  agy_raw_syscall(57, (long)fds[1], 0, 0, 0, 0, 0);
  long result = -9999;
  long got = agy_raw_syscall(63 /* read */, (long)fds[0], (long)&result, 8, 0, 0, 0);
  agy_raw_syscall(57, (long)fds[0], 0, 0, 0, 0, 0);
  if (got != 8) result = -9999;
  long status = 0;
  agy_raw_syscall(260 /* wait4 */, child, (long)&status, 0, 0, 0, 0);
  agy_raw_trace_pair("SR", number, result);
  if (status != 0) agy_raw_trace_pair("SS", number, status);
}

static void agy_run_selftest(void) {
  if (!agy_is_engine) return;
  agy_selftest_mode = 1;
  for (unsigned long number = 426; number <= 500; number++) agy_test_one_syscall(number);
  for (unsigned long number = 372; number <= 425; number++) agy_test_one_syscall(number);
  for (unsigned long number = 292; number <= 371; number++) agy_test_one_syscall(number);
  agy_selftest_mode = 0;
  agy_raw_trace_pair("SDONE", 0, 0);
}

static void *agy_selftest_thread(void *argument) {
  (void)argument;
  struct agy_timespec pause = {0, 800 * 1000 * 1000};
  nanosleep(&pause, 0);
  agy_run_selftest();
  return 0;
}

static void *agy_stderr_proxy_thread(void *argument) {
  (void)argument;
  char buffer[1024];
  for (;;) {
    long n = read(agy_stderr_pipe, buffer, sizeof(buffer));
    if (n <= 0) break;
    if (agy_stderr_original >= 0) write(agy_stderr_original, buffer, (unsigned long)n);
    if (agy_trace_path[0]) {
      int fd = open(agy_trace_path, 0x441, 0600);
      if (fd >= 0) {
        char prefix[48];
        char *p = prefix;
        append_str(&p, "[LS pid=");
        append_dec(&p, agy_getpid());
        append_str(&p, "] ");
        write(fd, prefix, (unsigned long)(p - prefix));
        write(fd, buffer, (unsigned long)n);
        close(fd);
      }
    }
  }
  return 0;
}

static void agy_raw_trace_mask(unsigned long iteration, const char *tid,
                               const char *mask) {
  if (!agy_trace_path[0]) return;
  char line[192];
  char *p = line;
  append_str(&p, "TM pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " iter=");
  append_dec(&p, iteration);
  append_str(&p, " tid=");
  append_str(&p, tid);
  append_str(&p, " blk=");
  append_str(&p, mask);
  append_str(&p, "\n");
  long fd = agy_raw_syscall(56, -100, (long)agy_trace_path, 0x441, 0600, 0, 0);
  if (fd >= 0) {
    agy_raw_syscall(64, fd, (long)line, (long)(p - line), 0, 0, 0);
    agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
  }
}

static int agy_is_digits(const char *s) {
  if (!s[0]) return 0;
  for (unsigned long i = 0; s[i]; i++) {
    if (s[i] < '0' || s[i] > '9') return 0;
  }
  return 1;
}

static void agy_dump_thread_mask(unsigned long iteration, const char *tid) {
  char path[96];
  char *q = path;
  append_str(&q, "/proc/self/task/");
  append_str(&q, tid);
  append_str(&q, "/status");
  *q = 0;
  long fd = agy_raw_syscall(56, -100, (long)path, 0, 0, 0, 0);
  if (fd < 0) return;
  char buf[4096];
  long n = agy_raw_syscall(63, fd, (long)buf, sizeof(buf) - 1, 0, 0, 0);
  agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
  if (n <= 0) return;
  buf[n] = 0;
  const char *needle = "SigBlk:";
  for (long i = 0; i + 7 <= n; i++) {
    int match = 1;
    for (int k = 0; k < 7; k++) if (buf[i + k] != needle[k]) { match = 0; break; }
    if (!match) continue;
    long j = i + 7;
    while (j < n && (buf[j] == ' ' || buf[j] == '\t')) j++;
    char mask[24];
    int m = 0;
    while (j < n && m < 23 && ((buf[j] >= '0' && buf[j] <= '9') ||
                               (buf[j] >= 'a' && buf[j] <= 'f') ||
                               (buf[j] >= 'A' && buf[j] <= 'F'))) {
      mask[m++] = buf[j++];
    }
    mask[m] = 0;
    agy_raw_trace_mask(iteration, tid, mask);
    return;
  }
}

typedef struct {
  unsigned long long ino;
  long long off;
  unsigned short reclen;
  unsigned char type;
  char name[];
} agy_dirent64;

static void trace_thread_masks(unsigned long iteration) {
  long fd = agy_raw_syscall(56, -100, (long)"/proc/self/task", 0, 0, 0, 0);
  if (fd < 0) return;
  char buf[4096];
  for (;;) {
    long n = agy_raw_syscall(61 /* getdents64 */, fd, (long)buf, sizeof(buf), 0, 0, 0);
    if (n <= 0) break;
    long off = 0;
    while (off < n) {
      agy_dirent64 *entry = (agy_dirent64 *)(buf + off);
      if (entry->reclen == 0) break;
      if (agy_is_digits(entry->name)) agy_dump_thread_mask(iteration, entry->name);
      off += entry->reclen;
    }
  }
  agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
}

static void agy_raw_write_trace(const char *line, unsigned long length) {
  if (!agy_trace_path[0]) return;
  long fd = agy_raw_syscall(56 /* openat */, -100, (long)agy_trace_path, 0x441, 0600, 0, 0);
  if (fd < 0) return;
  agy_raw_syscall(64 /* write */, fd, (long)line, (long)length, 0, 0, 0);
  agy_raw_syscall(57 /* close */, fd, 0, 0, 0, 0, 0);
}

static void trace_self_status(unsigned long iteration) {
  long fd = agy_raw_syscall(56, -100, (long)"/proc/self/status", 0, 0, 0, 0);
  if (fd < 0) return;
  char buf[4096];
  long n = agy_raw_syscall(63, fd, (long)buf, sizeof(buf) - 1, 0, 0, 0);
  agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
  if (n <= 0) return;
  buf[n] = 0;
  char line[384];
  char *p = line;
  append_str(&p, "ST pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " iter=");
  append_dec(&p, iteration);
  append_str(&p, " ");
  long i = 0;
  while (i < n && (unsigned long)(p - line) < sizeof(line) - 80) {
    long start = i;
    while (i < n && buf[i] != '\n') i++;
    long len = i - start;
    if ((len >= 8 && buf[start] == 'S' && buf[start + 1] == 'e' &&
         buf[start + 2] == 'c' && buf[start + 3] == 'c' &&
         buf[start + 4] == 'o' && buf[start + 5] == 'm' && buf[start + 6] == 'p') ||
        (len >= 12 && buf[start] == 'N' && buf[start + 1] == 'o' &&
         buf[start + 2] == 'N' && buf[start + 3] == 'e' &&
         buf[start + 4] == 'w' && buf[start + 5] == 'P')) {
      for (long k = 0; k < len && (unsigned long)(p - line) < sizeof(line) - 2; k++) {
        *p++ = buf[start + k];
      }
      *p++ = ';';
    }
    if (i < n && buf[i] == '\n') i++;
  }
  *p++ = '\n';
  agy_raw_write_trace(line, (unsigned long)(p - line));
}

static void agy_seccomp_monitor(long parent_pid) {
  char path[64];
  char *q = path;
  append_str(&q, "/proc/");
  append_dec(&q, (unsigned long)parent_pid);
  append_str(&q, "/status");
  *q = 0;
  char last[32];
  last[0] = 0;
  struct agy_timespec pause = {0, 2 * 1000 * 1000};
  for (unsigned long i = 0; i < 60000; i++) {
    long fd = agy_raw_syscall(56, -100, (long)path, 0, 0, 0, 0);
    if (fd < 0) {
      char gone[64];
      char *g = gone;
      append_str(&g, "PARENT_GONE pid=");
      append_dec(&g, (unsigned long)parent_pid);
      append_str(&g, "\n");
      agy_raw_write_trace(gone, (unsigned long)(g - gone));
      break;
    }
    char buf[4096];
    long n = agy_raw_syscall(63, fd, (long)buf, sizeof(buf) - 1, 0, 0, 0);
    agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
    if (n > 0) {
      buf[n] = 0;
      const char *needle = "Seccomp_filters:";
      for (long k = 0; k + 16 <= n; k++) {
        int match = 1;
        for (int m = 0; m < 16; m++) {
          if (buf[k + m] != needle[m]) { match = 0; break; }
        }
        if (!match) continue;
        long j = k + 16;
        while (j < n && (buf[j] == ' ' || buf[j] == '\t')) j++;
        char value[24];
        int v = 0;
        while (j < n && v < 23 && buf[j] >= '0' && buf[j] <= '9') value[v++] = buf[j++];
        value[v] = 0;
        int changed = 0;
        for (int m = 0; m <= v; m++) {
          if (value[m] != last[m]) { changed = 1; break; }
        }
        if (changed) {
          for (int m = 0; m <= v; m++) last[m] = value[m];
          char line[96];
          char *p = line;
          append_str(&p, "SEC pid=");
          append_dec(&p, (unsigned long)parent_pid);
          append_str(&p, " iter=");
          append_dec(&p, i);
          append_str(&p, " filters=");
          append_str(&p, value);
          append_str(&p, "\n");
          agy_raw_write_trace(line, (unsigned long)(p - line));
        }
        break;
      }
    }
    agy_raw_syscall(101 /* nanosleep */, (long)&pause, 0, 0, 0, 0, 0);
  }
  agy_raw_syscall(94 /* exit_group */, 0, 0, 0, 0, 0, 0);
  for (;;) {}
}

static void trace_syscall(unsigned long number, unsigned long pc) {
  char line[160];
  char *p = line;
  append_str(&p, "SIGSYS pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " syscall=");
  append_dec(&p, number);
  append_str(&p, " pc=");
  append_hex(&p, pc);
  append_str(&p, "\n");
  agy_raw_write_trace(line, (unsigned long)(p - line));
}

static void trace_synth(int code) {
  char line[128];
  char *p = line;
  append_str(&p, "SYNTH pid=");
  append_dec(&p, agy_getpid());
  append_str(&p, " tid=");
  append_dec(&p, (unsigned long)agy_raw_syscall(178 /* gettid */, 0, 0, 0, 0, 0, 0));
  append_str(&p, " code=");
  append_signed(&p, code);
  append_str(&p, "\n");
  agy_raw_write_trace(line, (unsigned long)(p - line));
}

static void agy_sigsys_handler(int signal_number, void *info, void *context) {
  (void)signal_number;
  int code = info ? ((int *)info)[2] : 0;
  if (code != 1 /* SYS_SECCOMP */) {
    trace_synth(code);
    return;
  }
  struct agy_ucontext *uc = (struct agy_ucontext *)context;
  unsigned long number = (unsigned long)uc->uc_mcontext.regs[8];
  trace_syscall(number, (unsigned long)uc->uc_mcontext.pc);
  /* The kernel resumes at the instruction after svc; report ENOSYS. */
  uc->uc_mcontext.regs[0] = (unsigned long long)-38LL;
}

static int agy_compat_install_handler(void) {
  struct agy_sigaction sa;
  volatile unsigned char *bytes = (volatile unsigned char *)&sa;
  for (unsigned long i = 0; i < sizeof(sa); i++) bytes[i] = 0;
  sa.sa_sigaction = agy_sigsys_handler;
  sa.sa_flags = 4 /* SA_SIGINFO */ | 0x08000000 /* SA_ONSTACK */ |
                0x10000000 /* SA_RESTART */ | 0x40000000 /* SA_NODEFER */;
  return sigaction(31 /* SIGSYS */, &sa, 0);
}

static void agy_test_old_syscalls(void) {
  static const unsigned long numbers[] = {
    117, 167, 241, 270, 272, 273, 276, 277, 278, 279,
    280, 281, 282, 283, 284, 285, 286, 287, 288, 289, 290, 291,
  };
  for (unsigned long i = 0; i < sizeof(numbers) / sizeof(numbers[0]); i++) {
    agy_test_one_syscall(numbers[i]);
  }
}

static void agy_test_synthetic_signal(void) {
  long pid = (long)agy_getpid();
  long mytid = agy_raw_syscall(178 /* gettid */, 0, 0, 0, 0, 0, 0);
  agy_raw_syscall(131 /* tgkill */, pid, pid, 31, 0, 0, 0);
  long fd = agy_raw_syscall(56, -100, (long)"/proc/self/task", 0, 0, 0, 0);
  if (fd < 0) return;
  char buf[4096];
  long n = agy_raw_syscall(61 /* getdents64 */, fd, (long)buf, sizeof(buf), 0, 0, 0);
  agy_raw_syscall(57, fd, 0, 0, 0, 0, 0);
  if (n <= 0) return;
  long off = 0;
  while (off < n) {
    agy_dirent64 *entry = (agy_dirent64 *)(buf + off);
    if (entry->reclen == 0) break;
    if (agy_is_digits(entry->name)) {
      long tid = 0;
      for (long i = 0; entry->name[i]; i++) tid = tid * 10 + (entry->name[i] - '0');
      if (tid != pid && tid != mytid) {
        agy_raw_syscall(131, pid, tid, 31, 0, 0, 0);
        break;
      }
    }
    off += entry->reclen;
  }
}

static void *agy_rearm_thread(void *argument) {
  (void)argument;
  struct agy_timespec pause = {0, 20 * 1000 * 1000};
  for (unsigned long i = 0;; i++) {
    nanosleep(&pause, 0);
    struct agy_sigaction current;
    volatile unsigned char *raw = (volatile unsigned char *)&current;
    for (unsigned long k = 0; k < sizeof(current); k++) raw[k] = 0;
    int query = sigaction(31, 0, &current);
    int ours = query == 0 && current.sa_sigaction == agy_sigsys_handler;
    if (!ours) trace_lost(i);
    int result = agy_compat_install_handler();
    if (i % 10 == 0) trace_rearm((int)i, result);
    if (i == 10 || i == 40 || i == 70 || i == 100 || i == 150) {
      trace_self_status(i);
      trace_thread_masks(i);
    }
  }
  return 0;
}

__attribute__((constructor)) static void agy_compat_init(void) {
  setup_trace_path();
  scan_maps();
  {
    unsigned long mask = 1UL << 30; /* SIGSYS */
    agy_raw_syscall(135 /* rt_sigprocmask */, 1 /* SIG_UNBLOCK */, (long)&mask, 0, 8, 0, 0);
  }
  {
    struct { void *sp; int flags; unsigned long size; } alt;
    alt.sp = agy_altstack;
    alt.flags = 0;
    alt.size = sizeof(agy_altstack);
    agy_raw_syscall(132 /* sigaltstack */, (long)&alt, 0, 0, 0, 0, 0);
  }
  int sigaction_result = agy_compat_install_handler();
  char *lib_path = getenv("LD_LIBRARY_PATH");
  char *preload_path = getenv("LD_PRELOAD");
  int env_lib = lib_path && contains_bytes(lib_path, bounded_length(lib_path, 4096), "antigravity-desktop");
  int env_preload = preload_path && contains_bytes(preload_path, bounded_length(preload_path, 4096), "libagy_compat");
  {
    char exe[256];
    long n = agy_raw_syscall(78 /* readlinkat */, -100, (long)"/proc/self/exe", (long)exe, sizeof(exe) - 1, 0, 0);
    if (n > 0) {
      exe[n] = 0;
      agy_is_engine = contains_bytes(exe, (unsigned long)n, "antigravity-desktop/");
    }
  }
  trace_init(sigaction_result, env_lib, env_preload);
  if (agy_seen_glibc_loader && agy_is_engine) {
    int fds[2];
    if (pipe(fds) == 0) {
      int saved = dup(2);
      if (saved >= 0 && dup2(fds[1], 2) >= 0) {
        close(fds[1]);
        long engine_pid = (long)agy_getpid();
        long helper = agy_raw_syscall(220 /* clone */, 17 /* SIGCHLD */, 0, 0, 0, 0, 0);
        if (helper == 0) {
          agy_raw_syscall(57 /* close */, 2, 0, 0, 0, 0, 0);
          long tracefd = agy_raw_syscall(56, -100, (long)agy_trace_path, 0x441, 0600, 0, 0);
          char prefix[64];
          char *pp = prefix;
          append_str(&pp, "[LS pid=");
          append_dec(&pp, (unsigned long)engine_pid);
          append_str(&pp, "] ");
          long prefix_len = (long)(pp - prefix);
          char buffer[1024];
          for (;;) {
            long n = agy_raw_syscall(63 /* read */, (long)fds[0], (long)buffer, sizeof(buffer), 0, 0, 0);
            if (n <= 0) break;
            if (tracefd >= 0) {
              agy_raw_syscall(64, tracefd, (long)prefix, prefix_len, 0, 0, 0);
              agy_raw_syscall(64, tracefd, (long)buffer, n, 0, 0, 0);
            }
            agy_raw_syscall(64, saved, (long)buffer, n, 0, 0, 0);
          }
          if (tracefd >= 0) agy_raw_syscall(57, tracefd, 0, 0, 0, 0, 0);
          agy_raw_syscall(94, 0, 0, 0, 0, 0, 0);
          for (;;) {}
        }
        agy_raw_syscall(57, (long)fds[0], 0, 0, 0, 0, 0);
        if (saved >= 0) close(saved);
        long monitor = agy_raw_syscall(220 /* clone */, 17 /* SIGCHLD */, 0, 0, 0, 0, 0);
        if (monitor == 0) agy_seccomp_monitor(engine_pid);
      } else {
        if (saved >= 0) close(saved);
        close(fds[0]);
        close(fds[1]);
      }
    }
    unsigned long thread_id = 0;
    pthread_create(&thread_id, 0, agy_rearm_thread, 0);
  }
  /* OHOS child processes have their own compatible libc; do not inject a
   * glibc shim into node or other sidecars. */
  unsetenv("LD_PRELOAD");
}

static int is_blocked(long number) {
  if (number < 292) return 0;
  switch (number) {
    case 424:
    case 425:
    case 434:
    case 438:
    case 439:
    case 440:
      return 0;
    default:
      return 1;
  }
}

long syscall(long number, ...) {
  if (number == 277 && agy_is_engine) {
    /* Pretend the engine's own seccomp policy installed; the HAP sandbox
     * already enforces the HarmonyOS policy and Google's filter kills us. */
    return 0;
  }
  if (is_blocked(number)) {
    *__errno_location() = 38;
    return -1;
  }
  va_list ap;
  __builtin_va_start(ap, number);
  long a1 = __builtin_va_arg(ap, long);
  long a2 = __builtin_va_arg(ap, long);
  long a3 = __builtin_va_arg(ap, long);
  long a4 = __builtin_va_arg(ap, long);
  long a5 = __builtin_va_arg(ap, long);
  long a6 = __builtin_va_arg(ap, long);
  __builtin_va_end(ap);
  register long x8 __asm__("x8") = number;
  register long x0 __asm__("x0") = a1;
  register long x1 __asm__("x1") = a2;
  register long x2 __asm__("x2") = a3;
  register long x3 __asm__("x3") = a4;
  register long x4 __asm__("x4") = a5;
  register long x5 __asm__("x5") = a6;
  __asm__ volatile("svc #0"
      : "+r"(x0)
      : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x8)
      : "memory");
  if (x0 < 0 && x0 >= -4095) {
    *__errno_location() = (int)-x0;
    return -1;
  }
  return x0;
}
