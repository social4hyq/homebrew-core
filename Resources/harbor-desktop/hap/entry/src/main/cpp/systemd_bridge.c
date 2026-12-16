/*
 * systemd_bridge.c - tiny NAPI bridge for launching the ohos-systemd daemon
 * inside the HAP's own process group/cgroup.
 *
 * The daemon is double-forked (setsid + fork) so it is reparented to init, but
 * it stays in the HAP's cgroup.  That cgroup survives HiShell closing as long
 * as this HAP is resident (background task + tray icon).
 */
#include <napi/native_api.h>
#include <poll.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

#define MAX_ARGS 64
#define ARG_CAP  4096
#define MAX_ENVS 64

static void get_str(napi_env env, napi_value v, char *out, size_t cap) {
  size_t len = 0;
  out[0] = '\0';
  napi_get_value_string_utf8(env, v, out, cap, &len);
}

static const char *skip_ws(const char *p) {
  while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
  return p;
}

/* Parse one JSON string literal starting at *pp (which points at '"'). */
static int parse_json_string(const char **pp, char *out, size_t cap) {
  const char *p = *pp;
  if (*p != '"') return -1;
  p++;
  size_t n = 0;
  while (*p && *p != '"') {
    if (*p == '\\' && p[1]) {
      p++;
      char c = *p;
      if (c == 'n') c = '\n';
      else if (c == 't') c = '\t';
      else if (c == 'r') c = '\r';
      else if (c == 'b') c = '\b';
      else if (c == 'f') c = '\f';
      else if (c == 'u' && p[1] && p[2] && p[3] && p[4]) {
        /* Only ASCII escapes are needed for our own arguments/env. */
        unsigned int code = 0;
        for (int i = 1; i <= 4; i++) {
          char h = p[i];
          code <<= 4;
          if (h >= '0' && h <= '9') code |= (unsigned int)(h - '0');
          else if (h >= 'a' && h <= 'f') code |= (unsigned int)(h - 'a' + 10);
          else if (h >= 'A' && h <= 'F') code |= (unsigned int)(h - 'A' + 10);
        }
        p += 4;
        c = (char)(code & 0xff);
      }
      if (n + 1 < cap) out[n++] = c;
      p++;
    } else {
      if (n + 1 < cap) out[n++] = *p;
      p++;
    }
  }
  if (*p != '"') return -1;
  out[n] = '\0';
  *pp = p + 1;
  return 0;
}

static int parse_args_json(const char *json, char argv[][ARG_CAP], int max) {
  int n = 0;
  const char *p = skip_ws(json);
  if (*p != '[') return 0;
  p++;
  while (*p && n < max) {
    p = skip_ws(p);
    if (*p == ']') break;
    if (*p == ',') { p++; continue; }
    if (*p != '"') break;
    if (parse_json_string(&p, argv[n], ARG_CAP) != 0) break;
    n++;
    p = skip_ws(p);
    if (*p == ',') p++;
  }
  return n;
}

static int parse_env_json(const char *json, char envp[][ARG_CAP], int max) {
  int n = 0;
  const char *p = skip_ws(json);
  if (*p != '{') return 0;
  p++;
  while (*p && n < max) {
    p = skip_ws(p);
    if (*p == '}') break;
    if (*p == ',') { p++; continue; }
    char key[512] = {0};
    char val[ARG_CAP] = {0};
    if (*p != '"') break;
    if (parse_json_string(&p, key, sizeof(key)) != 0) break;
    p = skip_ws(p);
    if (*p != ':') break;
    p++;
    p = skip_ws(p);
    if (*p != '"') break;
    if (parse_json_string(&p, val, sizeof(val)) != 0) break;
    int written = snprintf(envp[n], ARG_CAP, "%s=%s", key, val);
    if (written > 0 && written < ARG_CAP) n++;
    p = skip_ws(p);
    if (*p == ',') p++;
  }
  return n;
}

static int pidfile_alive(const char *pidfile) {
  if (!pidfile || !pidfile[0]) return 0;
  int fd = open(pidfile, O_RDONLY);
  if (fd < 0) return 0;
  char buf[32] = {0};
  ssize_t n = read(fd, buf, sizeof(buf) - 1);
  close(fd);
  if (n <= 0) return 0;
  pid_t old = (pid_t)atoi(buf);
  if (old <= 1) return 0;
  if (kill(old, 0) == 0) return 1;
  return errno != ESRCH ? 1 : 0;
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

static void write_pidfile(const char *pidfile) {
  ensure_parent_dir(pidfile);
  int fd = open(pidfile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) return;
  char buf[32];
  int len = snprintf(buf, sizeof(buf), "%d\n", (int)getpid());
  if (len > 0) (void)write(fd, buf, (size_t)len);
  close(fd);
}

/* spawn(binPath, argsJson, logPath, pidfile, envJson?) -> number
 * Returns 1 when a new detached process was spawned, 0 when pidfile points at
 * an already-live process. */
static napi_value Spawn(napi_env env, napi_callback_info info) {
  size_t argc = 5;
  napi_value args[5];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 4) {
    napi_throw_error(env, NULL, "spawn needs (binPath, argsJson, logPath, pidfile[, envJson])");
    return NULL;
  }
  char bin[1024], args_json[8192], log_path[1024], pidfile[1024], env_json[16384] = {0};
  get_str(env, args[0], bin, sizeof(bin));
  get_str(env, args[1], args_json, sizeof(args_json));
  get_str(env, args[2], log_path, sizeof(log_path));
  get_str(env, args[3], pidfile, sizeof(pidfile));
  if (argc >= 5) get_str(env, args[4], env_json, sizeof(env_json));

  if (pidfile_alive(pidfile)) {
    napi_value ret;
    napi_create_int32(env, 0, &ret);
    return ret;
  }

  if (access(bin, X_OK) != 0) {
    char msg[1200];
    snprintf(msg, sizeof(msg), "not executable: %s errno=%d", bin, errno);
    napi_throw_error(env, NULL, msg);
    return NULL;
  }

  char argv_buf[MAX_ARGS][ARG_CAP];
  int args_n = parse_args_json(args_json, argv_buf, MAX_ARGS);
  char *argvp[MAX_ARGS + 2];
  argvp[0] = bin;
  for (int i = 0; i < args_n; i++) argvp[i + 1] = argv_buf[i];
  argvp[args_n + 1] = NULL;

  char env_buf[MAX_ENVS][ARG_CAP];
  int env_n = env_json[0] ? parse_env_json(env_json, env_buf, MAX_ENVS) : 0;
  char *envp[MAX_ENVS + 1];
  if (env_n > 0) {
    for (int i = 0; i < env_n; i++) envp[i] = env_buf[i];
    envp[env_n] = NULL;
  } else {
    envp[0] = NULL;
    char **e = environ;
    int i = 0;
    while (e && *e && i < MAX_ENVS) envp[i++] = *e++;
    envp[i] = NULL;
  }

  int errpipe[2] = {-1, -1};
  if (pipe(errpipe) != 0) {
    napi_throw_error(env, NULL, "pipe failed");
    return NULL;
  }
  fcntl(errpipe[1], F_SETFD, FD_CLOEXEC);
  pid_t pid = fork();
  if (pid < 0) {
    close(errpipe[0]);
    close(errpipe[1]);
    napi_throw_error(env, NULL, "fork failed");
    return NULL;
  }
  if (pid == 0) {
    close(errpipe[0]);
    setsid();
    pid_t pid2 = fork();
    if (pid2 < 0) {
      int err = errno ? errno : 1;
      (void)write(errpipe[1], &err, sizeof(err));
      _exit(1);
    }
    if (pid2 > 0) _exit(0);
    if (pidfile[0]) write_pidfile(pidfile);
    int null_fd = open("/dev/null", O_RDONLY);
    if (null_fd >= 0) {
      dup2(null_fd, 0);
      if (null_fd > 2) close(null_fd);
    }
    if (log_path[0]) {
      ensure_parent_dir(log_path);
      int fd = open(log_path, O_WRONLY | O_CREAT | O_APPEND, 0664);
      if (fd >= 0) {
        dup2(fd, 1);
        dup2(fd, 2);
        if (fd > 2) close(fd);
      }
    }
    execve(bin, argvp, envp);
    int err = errno ? errno : 1;
    (void)write(errpipe[1], &err, sizeof(err));
    if (pidfile[0]) unlink(pidfile);
    _exit(127);
  }
  close(errpipe[1]);
  int status;
  waitpid(pid, &status, 0);
  int exec_err = 0;
  ssize_t nread = read(errpipe[0], &exec_err, sizeof(exec_err));
  close(errpipe[0]);
  napi_value ret;
  if (nread == (ssize_t)sizeof(exec_err) && exec_err > 0) {
    napi_create_int32(env, -exec_err, &ret);
  } else {
    napi_create_int32(env, 1, &ret);
  }
  return ret;
}

/* writeTextFile(path, text, mode) -> 0 on success, negative errno on failure. */
static napi_value WriteTextFile(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 3) {
    napi_throw_error(env, NULL, "writeTextFile needs (path, text, mode)");
    return NULL;
  }
  char path[1024];
  int32_t mode = 0644;
  get_str(env, args[0], path, sizeof(path));
  napi_get_value_int32(env, args[2], &mode);
  size_t len = 0;
  if (napi_get_value_string_utf8(env, args[1], NULL, 0, &len) != napi_ok) {
    napi_value ret;
    napi_create_int32(env, -EINVAL, &ret);
    return ret;
  }
  char *text = (char *)malloc(len + 1);
  if (!text) {
    napi_value ret;
    napi_create_int32(env, -ENOMEM, &ret);
    return ret;
  }
  size_t copied = 0;
  napi_get_value_string_utf8(env, args[1], text, len + 1, &copied);
  ensure_parent_dir(path);
  char tmp[1100];
  snprintf(tmp, sizeof(tmp), "%s.tmp", path);
  unlink(tmp);
  errno = 0;
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, mode);
  if (fd < 0) {
    int err = errno ? errno : 1;
    free(text);
    napi_value ret;
    napi_create_int32(env, -err, &ret);
    return ret;
  }
  size_t written = 0;
  int failed = 0;
  while (written < copied) {
    ssize_t n = write(fd, text + written, copied - written);
    if (n < 0) {
      if (errno == EINTR) continue;
      failed = errno ? errno : 1;
      break;
    }
    written += (size_t)n;
  }
  fsync(fd);
  close(fd);
  free(text);
  if (failed == 0 && chmod(tmp, (mode_t)mode) != 0) {
    failed = errno ? errno : 1;
  }
  if (failed == 0 && rename(tmp, path) != 0) {
    failed = errno ? errno : 1;
  }
  if (failed != 0) unlink(tmp);
  napi_value ret;
  napi_create_int32(env, failed == 0 ? 0 : -failed, &ret);
  return ret;
}

/* installRuntime(path, data) -> 0 on success, negative errno on failure. */
static napi_value InstallRuntime(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 2) {
    napi_throw_error(env, NULL, "installRuntime needs (path, buffer)");
    return NULL;
  }
  char path[1024];
  get_str(env, args[0], path, sizeof(path));
  void *data = NULL;
  size_t len = 0;
  if (napi_get_arraybuffer_info(env, args[1], &data, &len) != napi_ok) {
    napi_value ret;
    napi_create_int32(env, -9999, &ret);
    return ret;
  }
  ensure_parent_dir(path);
  char tmp[1100];
  snprintf(tmp, sizeof(tmp), "%s.tmp", path);
  unlink(tmp);
  errno = 0;
  int fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0755);
  if (fd < 0) {
    int err = errno ? errno : 1;
    napi_value ret;
    napi_create_int32(env, -err, &ret);
    return ret;
  }
  const unsigned char *p = (const unsigned char *)data;
  size_t written = 0;
  int failed = 0;
  while (written < len) {
    ssize_t n = write(fd, p + written, len - written);
    if (n < 0) {
      if (errno == EINTR) continue;
      failed = errno ? errno : 1;
      break;
    }
    written += (size_t)n;
  }
  fsync(fd);
  close(fd);
  if (failed == 0 && chmod(tmp, 0755) != 0) {
    failed = errno ? errno : 1;
  }
  if (len == 0) failed = failed ? failed : 1;
  if (failed == 0 && rename(tmp, path) != 0) {
    failed = errno ? errno : 1;
  }
  if (failed != 0) unlink(tmp);
  napi_value ret;
  napi_create_int32(env, failed == 0 ? 0 : -failed, &ret);
  return ret;
}

/* pidFromPidfile(pidfile) -> pid, or 0 when dead/invalid. */
static napi_value PidFromPidfile(napi_env env, napi_callback_info info) {
  size_t argc = 1;
  napi_value args[1];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 1) {
    napi_throw_error(env, NULL, "pidFromPidfile needs pidfile");
    return NULL;
  }
  char pidfile[1024];
  get_str(env, args[0], pidfile, sizeof(pidfile));
  int pid = 0;
  int fd = open(pidfile, O_RDONLY);
  if (fd >= 0) {
    char buf[32] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n > 0) {
      int p = atoi(buf);
      if (p > 1) {
        if (kill((pid_t)p, 0) == 0 || errno != ESRCH) pid = p;
      }
    }
  }
  napi_value ret;
  napi_create_int32(env, pid, &ret);
  return ret;
}

/* killPid(pid, signal) -> 0 on success, -1 on error. */
static napi_value KillPid(napi_env env, napi_callback_info info) {
  size_t argc = 2;
  napi_value args[2];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 2) {
    napi_throw_error(env, NULL, "killPid needs (pid, signal)");
    return NULL;
  }
  int32_t pid = 0;
  int32_t sig = 15;
  napi_get_value_int32(env, args[0], &pid);
  napi_get_value_int32(env, args[1], &sig);
  int r = (pid > 1) ? kill((pid_t)pid, sig) : -1;
  napi_value ret;
  napi_create_int32(env, r, &ret);
  return ret;
}

/* runCapture(binPath, argsJson, envJson, timeoutMs) -> "<exitCode>\n<output>".
 * Runs a short-lived command and captures merged stdout/stderr.  Used by the
 * ArkTS UI to query systemctl/journalctl without a terminal.
 */
static napi_value RunCapture(napi_env env, napi_callback_info info) {
  size_t argc = 4;
  napi_value args[4];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 4) {
    napi_throw_error(env, NULL, "runCapture needs (binPath, argsJson, envJson, timeoutMs)");
    return NULL;
  }
  char bin[1024], args_json[8192], env_json[16384] = {0};
  int32_t timeout_ms = 8000;
  get_str(env, args[0], bin, sizeof(bin));
  get_str(env, args[1], args_json, sizeof(args_json));
  get_str(env, args[2], env_json, sizeof(env_json));
  napi_get_value_int32(env, args[3], &timeout_ms);
  if (timeout_ms <= 0) timeout_ms = 8000;

  if (access(bin, X_OK) != 0) {
    char msg[1200];
    snprintf(msg, sizeof(msg), "not executable: %s errno=%d", bin, errno);
    napi_throw_error(env, NULL, msg);
    return NULL;
  }

  char argv_buf[MAX_ARGS][ARG_CAP];
  int args_n = parse_args_json(args_json, argv_buf, MAX_ARGS);
  char *argvp[MAX_ARGS + 2];
  argvp[0] = bin;
  for (int i = 0; i < args_n; i++) argvp[i + 1] = argv_buf[i];
  argvp[args_n + 1] = NULL;

  char env_buf[MAX_ENVS][ARG_CAP];
  int env_n = env_json[0] ? parse_env_json(env_json, env_buf, MAX_ENVS) : 0;
  char *envp[MAX_ENVS + 1];
  if (env_n > 0) {
    for (int i = 0; i < env_n; i++) envp[i] = env_buf[i];
    envp[env_n] = NULL;
  } else {
    char **e = environ;
    int i = 0;
    while (e && *e && i < MAX_ENVS) envp[i++] = *e++;
    envp[i] = NULL;
  }

  int pipefd[2];
  if (pipe(pipefd) != 0) {
    napi_throw_error(env, NULL, "pipe failed");
    return NULL;
  }
  pid_t pid = fork();
  if (pid < 0) {
    close(pipefd[0]);
    close(pipefd[1]);
    napi_throw_error(env, NULL, "fork failed");
    return NULL;
  }
  if (pid == 0) {
    close(pipefd[0]);
    dup2(pipefd[1], 1);
    dup2(pipefd[1], 2);
    if (pipefd[1] > 2) close(pipefd[1]);
    int null_fd = open("/dev/null", O_RDONLY);
    if (null_fd >= 0) {
      dup2(null_fd, 0);
      if (null_fd > 2) close(null_fd);
    }
    execve(bin, argvp, envp);
    _exit(127);
  }

  close(pipefd[1]);
  int flags = fcntl(pipefd[0], F_GETFL, 0);
  if (flags >= 0) fcntl(pipefd[0], F_SETFL, flags | O_NONBLOCK);

  size_t cap = 16384;
  size_t len = 0;
  char *output = (char *)malloc(cap);
  if (!output) {
    close(pipefd[0]);
    waitpid(pid, NULL, 0);
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }
  output[0] = '\0';
  int exit_code = -1;
  int child_done = 0;
  int eof = 0;
  struct timespec start_ts;
  clock_gettime(CLOCK_MONOTONIC, &start_ts);
  while (!(child_done && eof)) {
    struct pollfd pfd;
    pfd.fd = pipefd[0];
    pfd.events = POLLIN;
    pfd.revents = 0;
    int pr = poll(&pfd, 1, 40);
    if (pr > 0) {
      char chunk[4096];
      for (;;) {
        ssize_t n = read(pipefd[0], chunk, sizeof(chunk));
        if (n > 0) {
          if (len + (size_t)n + 1 > cap) {
            size_t new_cap = cap * 2;
            if (new_cap > 262144) new_cap = 262144;
            if (new_cap > len + (size_t)n + 1) {
              char *grown = (char *)realloc(output, new_cap);
              if (grown) { output = grown; cap = new_cap; }
            }
          }
          if (len + (size_t)n + 1 <= cap) {
            memcpy(output + len, chunk, (size_t)n);
            len += (size_t)n;
            output[len] = '\0';
          }
        } else if (n == 0) {
          eof = 1;
          break;
        } else if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
          eof = 1;
          break;
        } else {
          break;
        }
      }
    } else if (pr == 0) {
      /* timeout tick */
    } else if (errno != EINTR) {
      eof = 1;
    }
    if (!child_done) {
      int status = 0;
      pid_t w = waitpid(pid, &status, WNOHANG);
      if (w == pid) {
        child_done = 1;
        if (WIFEXITED(status)) exit_code = WEXITSTATUS(status);
        else if (WIFSIGNALED(status)) exit_code = 128 + WTERMSIG(status);
      }
    }
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    long elapsed_ms = (now.tv_sec - start_ts.tv_sec) * 1000L + (now.tv_nsec - start_ts.tv_nsec) / 1000000L;
    if (elapsed_ms >= timeout_ms) {
      if (!child_done) {
        kill(pid, SIGKILL);
        waitpid(pid, NULL, 0);
        exit_code = 124;
        child_done = 1;
      }
      break;
    }
  }
  if (!child_done) {
    kill(pid, SIGKILL);
    waitpid(pid, NULL, 0);
    if (exit_code < 0) exit_code = 124;
  }
  /* Flush any remaining buffered bytes without blocking. */
  if (!eof) {
    char chunk[4096];
    for (;;) {
      ssize_t n = read(pipefd[0], chunk, sizeof(chunk));
      if (n > 0 && len + (size_t)n + 1 <= cap) {
        memcpy(output + len, chunk, (size_t)n);
        len += (size_t)n;
        output[len] = '\0';
      } else {
        break;
      }
    }
  }
  close(pipefd[0]);

  char prefix[32];
  int plen = snprintf(prefix, sizeof(prefix), "%d\n", exit_code);
  size_t total = (size_t)plen + len;
  char *result = (char *)malloc(total + 1);
  if (!result) {
    free(output);
    napi_throw_error(env, NULL, "out of memory");
    return NULL;
  }
  memcpy(result, prefix, (size_t)plen);
  memcpy(result + plen, output, len);
  result[total] = '\0';
  napi_value ret;
  napi_create_string_utf8(env, result, total, &ret);
  free(result);
  free(output);
  return ret;
}

/* killAndWait(pid, signal, timeoutMs) -> 0 exited, -1 timeout/failure. */
static napi_value KillAndWait(napi_env env, napi_callback_info info) {
  size_t argc = 3;
  napi_value args[3];
  napi_get_cb_info(env, info, &argc, args, NULL, NULL);
  if (argc < 3) {
    napi_throw_error(env, NULL, "killAndWait needs (pid, signal, timeoutMs)");
    return NULL;
  }
  int32_t pid = 0, sig = 15, timeout_ms = 2000;
  napi_get_value_int32(env, args[0], &pid);
  napi_get_value_int32(env, args[1], &sig);
  napi_get_value_int32(env, args[2], &timeout_ms);
  if (pid <= 1) {
    napi_value r;
    napi_create_int32(env, -1, &r);
    return r;
  }
  if (kill((pid_t)pid, sig) != 0 && errno == ESRCH) {
    napi_value r;
    napi_create_int32(env, 0, &r);
    return r;
  }
  struct timespec ts = {0, 20000000};
  int elapsed = 0;
  while (elapsed < timeout_ms) {
    if (kill((pid_t)pid, 0) != 0 && errno == ESRCH) {
      napi_value r;
      napi_create_int32(env, 0, &r);
      return r;
    }
    nanosleep(&ts, NULL);
    elapsed += 20;
  }
  napi_value r;
  napi_create_int32(env, -1, &r);
  return r;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
  napi_property_descriptor desc[] = {
    { "spawn", NULL, Spawn, NULL, NULL, NULL, napi_default, NULL },
    { "pidFromPidfile", NULL, PidFromPidfile, NULL, NULL, NULL, napi_default, NULL },
    { "killPid", NULL, KillPid, NULL, NULL, NULL, napi_default, NULL },
    { "killAndWait", NULL, KillAndWait, NULL, NULL, NULL, napi_default, NULL },
    { "runCapture", NULL, RunCapture, NULL, NULL, NULL, napi_default, NULL },
    { "installRuntime", NULL, InstallRuntime, NULL, NULL, NULL, napi_default, NULL },
    { "writeTextFile", NULL, WriteTextFile, NULL, NULL, NULL, napi_default, NULL },
  };
  napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
  return exports;
}
EXTERN_C_END

static napi_module systemdModule = {
  1, 0, NULL, Init, "libsystemd_bridge.so", NULL, { 0, 0, 0, 0 }
};

__attribute__((constructor)) void RegisterSystemdModule(void) {
  napi_module_register(&systemdModule);
}
