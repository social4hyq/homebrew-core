/*
 * systemd_bridge.c - minimal NAPI bridge for hosting ohos-systemd inside the
 * Harbor HAP's own cgroup (double-forked + setsid).
 */
#include <errno.h>
#include <fcntl.h>
#include <napi/native_api.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_ITEMS 64
#define ITEM_CAP 4096

static void get_str(napi_env env, napi_value v, char *out, size_t cap) {
  size_t len = 0;
  out[0] = '\0';
  napi_get_value_string_utf8(env, v, out, cap, &len);
}

static int get_str_array(napi_env env, napi_value arr, char out[][ITEM_CAP], int max) {
  bool is_arr = false;
  if (napi_is_array(env, arr, &is_arr) != napi_ok || !is_arr) return 0;
  uint32_t len = 0;
  napi_get_array_length(env, arr, &len);
  int n = 0;
  for (uint32_t i = 0; i < len && n < max; i++) {
    napi_value elem = NULL;
    if (napi_get_element(env, arr, i, &elem) != napi_ok) break;
    get_str(env, elem, out[n], ITEM_CAP);
    n++;
  }
  return n;
}

static void mkdir_p(const char *path) {
  char tmp[1024];
  size_t n = strlen(path);
  if (n == 0 || n >= sizeof(tmp)) return;
  memcpy(tmp, path, n + 1);
  for (char *p = tmp + 1; *p; p++) {
    if (*p == '/') {
      *p = '\0';
      mkdir(tmp, 0775);
      *p = '/';
    }
  }
  mkdir(tmp, 0775);
}

static void ensure_parent_dir(const char *filepath) {
  char dir[1024];
  size_t n = strlen(filepath);
  if (n == 0 || n >= sizeof(dir)) return;
  memcpy(dir, filepath, n + 1);
  char *slash = strrchr(dir, '/');
  if (slash && slash != dir) {
    *slash = '\0';
    mkdir_p(dir);
  }
}

static void apply_envs(char envs[][ITEM_CAP], int nenv) {
  for (int i = 0; i < nenv; i++) {
    char *eq = strchr(envs[i], '=');
    if (!eq) continue;
    *eq = '\0';
    setenv(envs[i], eq + 1, 1);
    *eq = '=';
  }
}

static napi_value Spawn(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value args[5];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 5) {
    napi_throw_error(env, NULL, "spawn needs (binPath, args, logPath, pidfile, envs)");
    return NULL;
  }
  char bin[1024], log_path[1024], pidfile[1024];
  get_str(env, args[0], bin, sizeof(bin));
  get_str(env, args[2], log_path, sizeof(log_path));
  get_str(env, args[3], pidfile, sizeof(pidfile));

  static char argv_buf[MAX_ITEMS][ITEM_CAP];
  static char env_buf[MAX_ITEMS][ITEM_CAP];
  int nargs = get_str_array(env, args[1], argv_buf, MAX_ITEMS - 2);
  int nenv = get_str_array(env, args[4], env_buf, MAX_ITEMS);

  if (access(bin, X_OK) != 0) {
    napi_value r;
    napi_create_int32(env, -errno, &r);
    return r;
  }

  pid_t pid = fork();
  if (pid < 0) {
    napi_value r;
    napi_create_int32(env, -errno, &r);
    return r;
  }
  if (pid == 0) {
    setsid();
    pid_t grand = fork();
    if (grand < 0) _exit(127);
    if (grand > 0) _exit(0);

    int devnull = open("/dev/null", O_RDONLY);
    if (devnull >= 0) { dup2(devnull, STDIN_FILENO); close(devnull); }
    if (log_path[0]) {
      ensure_parent_dir(log_path);
      int lfd = open(log_path, O_WRONLY | O_CREAT | O_APPEND, 0664);
      if (lfd >= 0) { dup2(lfd, STDOUT_FILENO); dup2(lfd, STDERR_FILENO); close(lfd); }
    }
    if (pidfile[0]) {
      ensure_parent_dir(pidfile);
      int pfd = open(pidfile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (pfd >= 0) {
        char buf[32];
        int len = snprintf(buf, sizeof(buf), "%d\n", (int)getpid());
        if (len > 0) (void)write(pfd, buf, (size_t)len);
        close(pfd);
      }
    }
    apply_envs(env_buf, nenv);
    char *exec_argv[MAX_ITEMS];
    exec_argv[0] = bin;
    for (int i = 0; i < nargs; i++) exec_argv[i + 1] = argv_buf[i];
    exec_argv[nargs + 1] = NULL;
    execv(bin, exec_argv);
    _exit(127);
  }
  int status = 0;
  waitpid(pid, &status, 0);
  napi_value r;
  napi_create_int32(env, 0, &r);
  return r;
}

static napi_value PidFromPidfile(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  char path[1024];
  get_str(env, args[0], path, sizeof(path));
  int32_t alive = 0;
  int fd = open(path, O_RDONLY);
  if (fd >= 0) {
    char buf[32] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n > 0) {
      pid_t p = (pid_t)atoi(buf);
      if (p > 1 && (kill(p, 0) == 0 || errno != ESRCH)) alive = (int32_t)p;
    }
  }
  napi_value r;
  napi_create_int32(env, alive, &r);
  return r;
}

static napi_value KillAndWait(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  int32_t pid = 0, sig = 15, timeout_ms = 2000;
  napi_get_value_int32(env, args[0], &pid);
  napi_get_value_int32(env, args[1], &sig);
  napi_get_value_int32(env, args[2], &timeout_ms);
  napi_value r;
  if (pid <= 1) { napi_create_int32(env, -1, &r); return r; }
  if (kill((pid_t)pid, sig) != 0 && errno == ESRCH) { napi_create_int32(env, 0, &r); return r; }
  struct timespec ts = {0, 20000000};
  for (int elapsed = 0; elapsed < timeout_ms; elapsed += 20) {
    if (kill((pid_t)pid, 0) != 0 && errno == ESRCH) { napi_create_int32(env, 0, &r); return r; }
    nanosleep(&ts, NULL);
  }
  napi_create_int32(env, -1, &r);
  return r;
}

static napi_value RunCapture(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value args[4];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  char bin[1024];
  int32_t timeout_ms = 5000;
  get_str(env, args[0], bin, sizeof(bin));
  napi_get_value_int32(env, args[3], &timeout_ms);
  if (timeout_ms < 100) timeout_ms = 100;

  static char argv_buf[MAX_ITEMS][ITEM_CAP];
  static char env_buf[MAX_ITEMS][ITEM_CAP];
  int nargs = get_str_array(env, args[1], argv_buf, MAX_ITEMS - 2);
  int nenv = get_str_array(env, args[2], env_buf, MAX_ITEMS);

  int pipefd[2];
  if (pipe(pipefd) != 0) {
    napi_value r;
    napi_create_string_utf8(env, "-1\npipe failed", NAPI_AUTO_LENGTH, &r);
    return r;
  }
  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]); close(pipefd[1]);
    napi_value r;
    napi_create_string_utf8(env, "-1\nfork failed", NAPI_AUTO_LENGTH, &r);
    return r;
  }
  if (pid == 0) {
    close(pipefd[0]);
    int devnull = open("/dev/null", O_RDONLY);
    if (devnull >= 0) { dup2(devnull, STDIN_FILENO); close(devnull); }
    dup2(pipefd[1], STDOUT_FILENO);
    dup2(pipefd[1], STDERR_FILENO);
    close(pipefd[1]);
    apply_envs(env_buf, nenv);
    char *exec_argv[MAX_ITEMS];
    exec_argv[0] = bin;
    for (int i = 0; i < nargs; i++) exec_argv[i + 1] = argv_buf[i];
    exec_argv[nargs + 1] = NULL;
    execv(bin, exec_argv);
    _exit(127);
  }
  close(pipefd[1]);
  fcntl(pipefd[0], F_SETFL, O_NONBLOCK);

  size_t cap = 8192, len = 0;
  char *out = (char *)malloc(cap);
  if (out) out[0] = '\0';
  int exit_code = -1, child_done = 0, eof = 0;
  struct timespec start_ts, now;
  clock_gettime(CLOCK_MONOTONIC, &start_ts);

  while (!eof || !child_done) {
    struct pollfd pfd = { pipefd[0], POLLIN, 0 };
    if (!eof && poll(&pfd, 1, 40) > 0) {
      char chunk[4096];
      for (;;) {
        ssize_t n = read(pipefd[0], chunk, sizeof(chunk));
        if (n > 0 && out) {
          if (len + (size_t)n + 1 > cap && cap < 262144) {
            size_t nc = cap * 2 > 262144 ? 262144 : cap * 2;
            char *g = (char *)realloc(out, nc);
            if (g) { out = g; cap = nc; }
          }
          if (len + (size_t)n + 1 <= cap) {
            memcpy(out + len, chunk, (size_t)n);
            len += (size_t)n;
            out[len] = '\0';
          }
        } else if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
          eof = 1;
          break;
        } else {
          break;
        }
      }
    }
    if (!child_done) {
      int st = 0;
      if (waitpid(pid, &st, WNOHANG) == pid) {
        child_done = 1;
        exit_code = WIFEXITED(st) ? WEXITSTATUS(st) : (WIFSIGNALED(st) ? 128 + WTERMSIG(st) : -1);
      }
    }
    clock_gettime(CLOCK_MONOTONIC, &now);
    long ms = (now.tv_sec - start_ts.tv_sec) * 1000L + (now.tv_nsec - start_ts.tv_nsec) / 1000000L;
    if (ms >= timeout_ms) {
      if (!child_done) { kill(pid, SIGKILL); waitpid(pid, NULL, 0); exit_code = 124; child_done = 1; }
      break;
    }
  }
  close(pipefd[0]);
  char prefix[32];
  int plen = snprintf(prefix, sizeof(prefix), "%d\n", exit_code);
  size_t total = (size_t)plen + len;
  char *res = (char *)malloc(total + 1);
  if (res) {
    memcpy(res, prefix, (size_t)plen);
    if (out && len > 0) memcpy(res + plen, out, len);
    res[total] = '\0';
  }
  napi_value ret;
  napi_create_string_utf8(env, res ? res : "-1\n", res ? total : 3, &ret);
  free(res);
  free(out);
  return ret;
}

static int write_atomic(const char *path, const void *data, size_t len, mode_t mode) {
  ensure_parent_dir(path);
  char tmp[1088];
  snprintf(tmp, sizeof(tmp), "%s.tmp.%d", path, (int)getpid());
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode);
  if (fd < 0) return -errno;
  const char *p = (const char *)data;
  size_t rem = len;
  while (rem > 0) {
    ssize_t w = write(fd, p, rem);
    if (w < 0) {
      if (errno == EINTR) continue;
      int e = errno; close(fd); unlink(tmp); return -e;
    }
    p += w; rem -= (size_t)w;
  }
  fchmod(fd, mode);
  close(fd);
  if (rename(tmp, path) != 0) { int e = errno; unlink(tmp); return -e; }
  return 0;
}

static napi_value InstallRuntime(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  char path[1024];
  void *data = NULL;
  size_t len = 0;
  get_str(env, args[0], path, sizeof(path));
  napi_get_arraybuffer_info(env, args[1], &data, &len);
  int rc = write_atomic(path, data, len, 0755);
  napi_value r;
  napi_create_int32(env, rc, &r);
  return r;
}

static napi_value WriteTextFile(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  char path[1024];
  int32_t mode = 0644;
  size_t len = 0;
  get_str(env, args[0], path, sizeof(path));
  napi_get_value_string_utf8(env, args[1], NULL, 0, &len);
  char *buf = (char *)malloc(len + 1);
  if (!buf) { napi_value r; napi_create_int32(env, -ENOMEM, &r); return r; }
  napi_get_value_string_utf8(env, args[1], buf, len + 1, &len);
  napi_get_value_int32(env, args[2], &mode);
  int rc = write_atomic(path, buf, len, (mode_t)mode);
  free(buf);
  napi_value r;
  napi_create_int32(env, rc, &r);
  return r;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    { "spawn", NULL, Spawn, NULL, NULL, NULL, napi_default, NULL },
    { "pidFromPidfile", NULL, PidFromPidfile, NULL, NULL, NULL, napi_default, NULL },
    { "killAndWait", NULL, KillAndWait, NULL, NULL, NULL, napi_default, NULL },
    { "runCapture", NULL, RunCapture, NULL, NULL, NULL, napi_default, NULL },
    { "installRuntime", NULL, InstallRuntime, NULL, NULL, NULL, napi_default, NULL },
    { "writeTextFile", NULL, WriteTextFile, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
EXTERN_C_END

static napi_module systemdModule = { 1, 0, NULL, Init, "libsystemd_bridge.so", NULL, { 0 } };
__attribute__((constructor)) void RegisterSystemdModule(void) { napi_module_register(&systemdModule); }
