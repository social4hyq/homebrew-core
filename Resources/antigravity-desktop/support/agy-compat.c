/*
 * LD_PRELOAD shim for the imported Antigravity language server (glibc).
 *
 * HarmonyOS HAP seccomp kills the process with SIGSYS for newer Linux
 * syscalls instead of returning ENOSYS. The shim reports ENOSYS to callers
 * that reach the blocked syscalls through libc's syscall() wrapper.
 */
typedef __builtin_va_list va_list;

extern int *__errno_location(void);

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
