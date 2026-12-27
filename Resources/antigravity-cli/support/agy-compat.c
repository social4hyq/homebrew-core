/*
 * LD_PRELOAD compatibility shim for the imported Antigravity CLI (glibc).
 *
 * HarmonyOS seccomp policies trap newer Linux syscalls with SIGSYS instead of
 * returning ENOSYS. The pinned CLI binary is patched to run with the Homebrew
 * glibc loader; this shim turns trapped syscalls into ENOSYS and keeps Go's
 * fork signal mask from blocking SIGSYS, which would otherwise bypass our
 * handler and terminate the process with SIGSYS.
 */
typedef __builtin_va_list va_list;

extern int *__errno_location(void);
extern int sigaction(int, const void *, void *);
extern int unsetenv(const char *);
extern int pthread_create(unsigned long *, const void *, void *(*)(void *), void *);
extern int nanosleep(const void *, void *);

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

static int agy_is_engine;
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

static int agy_contains(const char *haystack, unsigned long length,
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

static unsigned long agy_parse_hex_token(const char *s, long len) {
  unsigned long value = 0;
  for (long i = 0; i < len; i++) {
    int digit;
    if (s[i] >= '0' && s[i] <= '9') digit = s[i] - '0';
    else if (s[i] >= 'a' && s[i] <= 'f') digit = s[i] - 'a' + 10;
    else if (s[i] >= 'A' && s[i] <= 'F') digit = s[i] - 'A' + 10;
    else break;
    value = (value << 4) | (unsigned long)digit;
  }
  return value;
}

static unsigned long agy_find_engine_base(const char *exe, unsigned long exe_len) {
  unsigned long base_start = exe_len;
  while (base_start > 0 && exe[base_start - 1] != '/') base_start--;
  const char *basename = exe + base_start;
  long fd = agy_raw_syscall(56 /* openat */, -100, (long)"/proc/self/maps", 0, 0, 0, 0);
  if (fd < 0) return 0;
  char line[512];
  long line_len = 0;
  char chunk[1024];
  unsigned long found = 0;
  for (;;) {
    long n = agy_raw_syscall(63 /* read */, fd, (long)chunk, sizeof(chunk), 0, 0, 0);
    if (n <= 0) break;
    long pos = 0;
    while (pos < n) {
      char c = chunk[pos++];
      if (c != '\n' && line_len < (long)sizeof(line) - 1) {
        line[line_len++] = c;
        continue;
      }
      if (c == '\n') {
        line[line_len] = 0;
        long dash = 0;
        while (dash < line_len && line[dash] != '-') dash++;
        unsigned long start = agy_parse_hex_token(line, dash);
        long i = dash + 1;
        while (i < line_len && line[i] != ' ') i++;
        while (i < line_len && line[i] == ' ') i++;
        while (i < line_len && line[i] != ' ') i++; /* perms */
        while (i < line_len && line[i] == ' ') i++;
        unsigned long offset = agy_parse_hex_token(line + i, line_len - i);
        if (offset == 0 && agy_contains(line, (unsigned long)line_len, basename)) {
          found = start;
          break;
        }
      }
      line_len = 0;
    }
    if (found) break;
  }
  agy_raw_syscall(57 /* close */, fd, 0, 0, 0, 0, 0);
  return found;
}

/* Before fork, Go's BeforeFork blocks all signals with runtime.sigset_all
 * (a static 32-bit word of 0xffffffff on arm64). If SIGSYS is blocked, a
 * HarmonyOS seccomp TRAP (e.g. clone3, syscall 435, is always trapped) kills
 * the process without invoking our handler, so leave SIGSYS unblocked.
 *
 * Locate sigset_all dynamically so version bumps do not break a hardcoded
 * offset: find the rt_sigprocmask syscall stub ("mov x8, #135; svc #0"),
 * find "bl" callers to it, and resolve an "adrp x0; add x0, x0, #imm" pair
 * within the preceding instructions whose target is a static 0xffffffff
 * word inside a writable PT_LOAD segment. */
static void agy_patch_go_fork_sigset(const char *exe, unsigned long exe_len) {
  unsigned long base = agy_find_engine_base(exe, exe_len);
  if (!base || *(unsigned int *)base != 0x464c457fU) return;

  unsigned long phoff = *(unsigned long *)((char *)base + 32);
  unsigned short phentsize = *(unsigned short *)((char *)base + 54);
  unsigned short phnum = *(unsigned short *)((char *)base + 56);
  if (phentsize < 56 || phnum == 0 || phnum > 1024) return;

  char *phdrs = (char *)base + phoff;
  for (int i = 0; i < phnum; i++) {
    char *ph = phdrs + i * phentsize;
    if (*(unsigned int *)ph != 1 || !(*(unsigned int *)(ph + 4) & 1)) continue;
    unsigned long rx_lo = base + *(unsigned long *)(ph + 16);
    unsigned long words = *(unsigned long *)(ph + 32) / 4;
    unsigned int *code = (unsigned int *)rx_lo;
    unsigned long sigproc_svc = 0;

    for (unsigned long w = 0; w + 1 < words; w++) {
      if (code[w] == 0xd28010e8U && code[w + 1] == 0xd4000001U) {
        sigproc_svc = rx_lo + w * 4;
        break;
      }
    }
    if (!sigproc_svc) continue;

    unsigned long found = 0;
    for (unsigned long w = 0; w < words && !found; w++) {
      unsigned int ins = code[w];
      if ((ins & 0xfc000000U) != 0x94000000U) continue; /* bl imm26 */
      long off26 = (long)(ins & 0x03ffffffU);
      if (off26 & (1L << 25)) off26 |= ~0x3ffffffL;
      unsigned long pc = rx_lo + w * 4;
      unsigned long target_fn = (unsigned long)((long)pc + (off26 << 2));
      if (target_fn > sigproc_svc ||
          target_fn + 64 < sigproc_svc) continue;

      for (long j = (long)w - 1; j >= (long)w - 16 && j >= 0; j--) {
        unsigned int a = code[j], b = code[j + 1];
        if ((a & 0x9f00001fU) != 0x90000000U) continue; /* adrp x0 */
        if ((b & 0xffc003ffU) != 0x91000000U) continue; /* add x0, x0, #imm */
        long immlo = (a >> 29) & 3, immhi = (a >> 5) & 0x7ffff;
        long imm21 = (immhi << 2) | immlo;
        if (imm21 & (1L << 20)) imm21 |= ~0x1fffffL;
        unsigned long pcj = pc + (j - (long)w) * 4;
        unsigned long addr = (pcj & ~0xfffUL) + (unsigned long)(imm21 << 12) +
                             ((b >> 10) & 0xfff);

        for (int k = 0; k < phnum; k++) {
          char *rwph = phdrs + k * phentsize;
          if (*(unsigned int *)rwph != 1 ||
              !(*(unsigned int *)(rwph + 4) & 2)) continue;
          unsigned long rlo = base + *(unsigned long *)(rwph + 16);
          unsigned long rhi = rlo + *(unsigned long *)(rwph + 32);
          if (addr >= rlo && addr + 8 <= rhi) {
            volatile unsigned int *m = (volatile unsigned int *)addr;
            if (m[0] == 0xffffffffU) {
              found = addr;
              break;
            }
          }
        }
        if (found) break;
      }
    }
    if (found) {
      volatile unsigned int *m = (volatile unsigned int *)found;
      m[0] &= ~(1u << 30); /* SIGSYS = 31 */
      return;
    }
  }
}

static void agy_sigsys_handler(int signal_number, void *info, void *context) {
  (void)signal_number;
  int code = info ? ((int *)info)[2] : 0;
  if (code != 1 /* SYS_SECCOMP */) return;
  struct agy_ucontext *uc = (struct agy_ucontext *)context;
  /* The kernel resumes at the instruction after svc; report ENOSYS. */
  uc->uc_mcontext.regs[0] = (unsigned long long)-38LL;
}

static int agy_install_sigsys_handler(void) {
  struct agy_sigaction sa;
  volatile unsigned char *bytes = (volatile unsigned char *)&sa;
  for (unsigned long i = 0; i < sizeof(sa); i++) bytes[i] = 0;
  sa.sa_sigaction = agy_sigsys_handler;
  sa.sa_flags = 4 /* SA_SIGINFO */ | 0x08000000 /* SA_ONSTACK */ |
                0x10000000 /* SA_RESTART */ | 0x40000000 /* SA_NODEFER */;
  return sigaction(31 /* SIGSYS */, &sa, 0);
}

static void *agy_rearm_thread(void *argument) {
  (void)argument;
  struct agy_timespec fast = {0, 1 * 1000 * 1000};
  struct agy_timespec slow = {0, 20 * 1000 * 1000};
  for (unsigned long i = 0;; i++) {
    struct agy_sigaction current;
    volatile unsigned char *raw = (volatile unsigned char *)&current;
    for (unsigned long k = 0; k < sizeof(current); k++) raw[k] = 0;
    int query = sigaction(31 /* SIGSYS */, 0, &current);
    if (query != 0 || current.sa_sigaction != agy_sigsys_handler) {
      agy_install_sigsys_handler();
    }
    nanosleep(i < 500 ? &fast : &slow, 0);
  }
  return 0;
}

__attribute__((constructor)) static void agy_compat_init(void) {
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
  agy_install_sigsys_handler();
  {
    char exe[256];
    long n = agy_raw_syscall(78 /* readlinkat */, -100, (long)"/proc/self/exe", (long)exe, sizeof(exe) - 1, 0, 0);
    if (n > 0) {
      exe[n] = 0;
      agy_is_engine = agy_contains(exe, (unsigned long)n, "antigravity-cli/");
      if (agy_is_engine) agy_patch_go_fork_sigset(exe, (unsigned long)n);
    }
  }
  if (agy_is_engine) {
    unsigned long thread_id = 0;
    pthread_create(&thread_id, 0, agy_rearm_thread, 0);
  }
  /* OHOS child processes have their own compatible libc; do not inject a
   * glibc shim into shells or tools spawned by the CLI. */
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
