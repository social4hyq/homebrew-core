class AntigravityCli < Formula
  desc "Google Antigravity CLI"
  homepage "https://antigravity.google/product/antigravity-cli"
  url "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.7-6098544143237120/linux-arm/cli_linux_arm64.tar.gz"
  version "1.6.7"
  sha256 "64e6b4a11b351e6b9a7bdd17763671cc0ed1bb49a439c2d0395d6057981b1200"
  license :cannot_represent # Google Terms of Service; the CLI is a closed-source native binary
  revision 1

  livecheck do
    url "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
    regex(/"version"\s*:\s*"(\d+(?:\.\d+)+)"/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/antigravity-cli-v1.6.7-r3"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "c458b63c6e9c4a81b14cd61d3d082fe3df0bb8d70bd922d715d83e2f918ddc5c"
  end

  depends_on "ohos-sdk" => :build
  depends_on "glibc"
  depends_on "ohos-selfsign"
  depends_on "patchelf"

  RESOURCE_FILES = %w[
    Resources/antigravity-cli/support/agy-compat.c
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    # The bottle ships no vendor binary: the official CLI is downloaded and
    # prepared on the user's device by the install step below.
    rm_r buildpath.children

    libexec.mkpath
    compat_so = libexec/"libagy_compat.so"
    system formula_opt_bin("ohos-sdk")/"clang", "--target=aarch64-linux-gnu", "-nostdlib",
           "-fno-builtin", "-fno-stack-protector", "-fPIC", "-shared",
           "-Wl,-soname,libagy_compat.so", "-o", compat_so.to_s,
           (tap_root/"Resources/antigravity-cli/support/agy-compat.c").to_s

    (bin/"agy").write <<~SH
      #!/bin/sh
      set -eu
      # The CLI self-updates in the background and would replace the signed
      # binary with an unsigned one, which OHOS refuses to execute.
      export AGY_CLI_DISABLE_AUTO_UPDATE="${AGY_CLI_DISABLE_AUTO_UPDATE:-true}"
      export TMPDIR="${TMPDIR:-/data/storage/el2/base/cache}"
      vroot="$HOMEBREW_PREFIX/var/#{name}"
      exe=""
      if [ -L "$vroot/current" ]; then
        rel=$(readlink "$vroot/current" 2>/dev/null || true)
        case "$rel" in
          */agy) if [ -x "$vroot/$rel" ]; then exe="$vroot/$rel"; fi ;;
        esac
      fi
      if [ -z "$exe" ]; then
        for d in "$vroot"/*/; do
          if [ -x "${d}agy" ]; then exe="${d%/}/agy"; fi
        done
      fi
      if [ -z "$exe" ]; then
        echo "agy: runtime is not installed; run 'brew postinstall antigravity-cli'" >&2
        exit 1
      fi
      compat="${exe%/*}/libagy_compat.so"
      if [ -f "$compat" ]; then
        compat="$compat${LD_PRELOAD:+:$LD_PRELOAD}"
      else
        compat="${LD_PRELOAD:-}"
      fi
      exec "#{HOMEBREW_PREFIX}/opt/#{name}/libexec/agy-resume" "#{HOMEBREW_PREFIX}/bin/agy" "$compat" "$exe" "$@"
    SH
    chmod 0755, bin/"agy"

    # OSC 7577 resume reporter: tracks the active conversation of this Agy
    # child and emits an authenticated `agy --conversation <id>` command, so
    # kept terminals recover without hooks in herdr-app or herdr-core.
    (buildpath/"agy-resume.c").write <<~'C'
      #define _POSIX_C_SOURCE 200809L
      #include <ctype.h>
      #include <errno.h>
      #include <fcntl.h>
      #include <poll.h>
      #include <signal.h>
      #include <stdint.h>
      #include <stdio.h>
      #include <stdlib.h>
      #include <string.h>
      #include <sys/stat.h>
      #include <sys/types.h>
      #include <sys/wait.h>
      #include <time.h>
      #include <unistd.h>

      typedef struct {
        uint32_t state[8];
        uint64_t bits;
        unsigned char buf[64];
        size_t used;
      } Sha256;

      static uint32_t ror32(uint32_t x, unsigned n) { return (x >> n) | (x << (32 - n)); }

      static void sha256_block(Sha256 *s, const unsigned char *p) {
        static const uint32_t k[64] = {
            0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u, 0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
            0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u, 0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
            0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu, 0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
            0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u, 0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
            0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u, 0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
            0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u, 0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
            0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u, 0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
            0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u, 0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u};
        uint32_t w[64];
        for (int i = 0; i < 16; i++)
          w[i] = ((uint32_t)p[i * 4] << 24) | ((uint32_t)p[i * 4 + 1] << 16) | ((uint32_t)p[i * 4 + 2] << 8) | p[i * 4 + 3];
        for (int i = 16; i < 64; i++) {
          uint32_t s0 = ror32(w[i - 15], 7) ^ ror32(w[i - 15], 18) ^ (w[i - 15] >> 3);
          uint32_t s1 = ror32(w[i - 2], 17) ^ ror32(w[i - 2], 19) ^ (w[i - 2] >> 10);
          w[i] = w[i - 16] + s0 + w[i - 7] + s1;
        }
        uint32_t a = s->state[0], b = s->state[1], c = s->state[2], d = s->state[3];
        uint32_t e = s->state[4], f = s->state[5], g = s->state[6], h = s->state[7];
        for (int i = 0; i < 64; i++) {
          uint32_t s1 = ror32(e, 6) ^ ror32(e, 11) ^ ror32(e, 25);
          uint32_t ch = (e & f) ^ (~e & g);
          uint32_t t1 = h + s1 + ch + k[i] + w[i];
          uint32_t s0 = ror32(a, 2) ^ ror32(a, 13) ^ ror32(a, 22);
          uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
          uint32_t t2 = s0 + maj;
          h = g; g = f; f = e; e = d + t1; d = c; c = b; b = a; a = t1 + t2;
        }
        s->state[0] += a; s->state[1] += b; s->state[2] += c; s->state[3] += d;
        s->state[4] += e; s->state[5] += f; s->state[6] += g; s->state[7] += h;
      }

      static void sha256_init(Sha256 *s) {
        static const uint32_t h0[8] = {0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
                                       0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u};
        memcpy(s->state, h0, sizeof(h0));
        s->bits = 0;
        s->used = 0;
      }

      static void sha256_update(Sha256 *s, const void *data, size_t len) {
        const unsigned char *p = data;
        s->bits += (uint64_t)len * 8;
        while (len > 0) {
          size_t take = 64 - s->used;
          if (take > len) take = len;
          memcpy(s->buf + s->used, p, take);
          s->used += take;
          p += take;
          len -= take;
          if (s->used == 64) {
            sha256_block(s, s->buf);
            s->used = 0;
          }
        }
      }

      static void sha256_final(Sha256 *s, unsigned char out[32]) {
        uint64_t bits = s->bits;
        unsigned char pad = 0x80;
        sha256_update(s, &pad, 1);
        unsigned char zero = 0;
        while (s->used != 56) sha256_update(s, &zero, 1);
        unsigned char lenb[8];
        for (int i = 0; i < 8; i++) lenb[i] = (unsigned char)(bits >> (56 - i * 8));
        sha256_update(s, lenb, 8);
        for (int i = 0; i < 8; i++) {
          out[i * 4] = (unsigned char)(s->state[i] >> 24);
          out[i * 4 + 1] = (unsigned char)(s->state[i] >> 16);
          out[i * 4 + 2] = (unsigned char)(s->state[i] >> 8);
          out[i * 4 + 3] = (unsigned char)(s->state[i]);
        }
      }

      static void sha256_hex_of(const char *body, const char *token, char hex_out[65]) {
        Sha256 s;
        unsigned char digest[32];
        static const char hexd[] = "0123456789abcdef";
        sha256_init(&s);
        sha256_update(&s, body, strlen(body));
        sha256_update(&s, ":", 1);
        sha256_update(&s, token, strlen(token));
        sha256_final(&s, digest);
        for (int i = 0; i < 32; i++) {
          hex_out[i * 2] = hexd[digest[i] >> 4];
          hex_out[i * 2 + 1] = hexd[digest[i] & 15];
        }
        hex_out[64] = '\0';
      }

      static size_t base64_encode(const char *in, char *out, size_t cap) {
        static const char tbl[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        size_t n = strlen(in), pos = 0;
        for (size_t i = 0; i < n; i += 3) {
          unsigned v = (unsigned char)in[i] << 16;
          int rem = (int)(n - i);
          if (rem > 1) v |= (unsigned char)in[i + 1] << 8;
          if (rem > 2) v |= (unsigned char)in[i + 2];
          if (pos + 4 >= cap) return 0;
          out[pos++] = tbl[(v >> 18) & 63];
          out[pos++] = tbl[(v >> 12) & 63];
          out[pos++] = rem > 1 ? tbl[(v >> 6) & 63] : '=';
          out[pos++] = rem > 2 ? tbl[v & 63] : '=';
        }
        out[pos] = '\0';
        return pos;
      }

      static int valid_uuid(const char *s) {
        for (int i = 0; i < 36; i++) {
          char c = s[i];
          if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != '-') return 0;
          } else if (!isxdigit((unsigned char)c)) {
            return 0;
          }
        }
        return 1;
      }

      static void write_pty(const char *data, size_t len) {
        size_t off = 0;
        while (off < len) {
          ssize_t n = write(STDOUT_FILENO, data + off, len - off);
          if (n > 0) {
            off += (size_t)n;
          } else if (n < 0 && errno == EINTR) {
            continue;
          } else {
            break;
          }
        }
      }

      static void emit_report(pid_t child, const char *wrapper, const char *uuid, const char *cwd, const char *token) {
        char b0[1024], b1[128], b2[64], bc[1024], body[4096], hex[65], seq[4200];
        if (!base64_encode(wrapper, b0, sizeof(b0))) return;
        if (!base64_encode("--conversation", b1, sizeof(b1))) return;
        if (!base64_encode(uuid, b2, sizeof(b2))) return;
        int bn;
        if (cwd && *cwd) {
          if (!base64_encode(cwd, bc, sizeof(bc))) return;
          bn = snprintf(body, sizeof(body), "pid=%d:time=%ld:argv=%s,%s,%s:cwd=%s", (int)child, (long)time(NULL), b0, b1, b2, bc);
        } else {
          bn = snprintf(body, sizeof(body), "pid=%d:time=%ld:argv=%s,%s,%s", (int)child, (long)time(NULL), b0, b1, b2);
        }
        if (bn <= 0 || (size_t)bn >= sizeof(body)) return;
        sha256_hex_of(body, token, hex);
        int sn = snprintf(seq, sizeof(seq), "\033]7577;%s:mac=%s\033\\", body, hex);
        if (sn > 0 && (size_t)sn < sizeof(seq)) write_pty(seq, (size_t)sn);
      }

      static void emit_clear(pid_t child, const char *token) {
        char body[128], hex[65], seq[256];
        int bn = snprintf(body, sizeof(body), "pid=%d:time=%ld:clear=1", (int)child, (long)time(NULL));
        if (bn <= 0 || (size_t)bn >= sizeof(body)) return;
        sha256_hex_of(body, token, hex);
        int sn = snprintf(seq, sizeof(seq), "\033]7577;%s:mac=%s\033\\", body, hex);
        if (sn > 0 && (size_t)sn < sizeof(seq)) write_pty(seq, (size_t)sn);
      }

      /* Read the last active conversation from the child's own CLI log. Only
       * markers tied to starting, streaming or messaging a conversation are used. */
      static int find_in_log(pid_t pid, char uuid[37]) {
        static const char *markers[] = {
            "Created conversation ",
            "Streaming conversation ",
            "Starting conversation update stream for ",
            "Forwarding user message to conversation ",
        };
        char fdpath[64], logpath[1024];
        snprintf(fdpath, sizeof(fdpath), "/proc/%d/fd/1", (int)pid);
        ssize_t n = readlink(fdpath, logpath, sizeof(logpath) - 1);
        if (n <= 0) {
          snprintf(fdpath, sizeof(fdpath), "/proc/%d/fd/2", (int)pid);
          n = readlink(fdpath, logpath, sizeof(logpath) - 1);
        }
        if (n <= 0) return 0;
        logpath[n] = '\0';
        if (!strstr(logpath, "cli-")) return 0;
        size_t plen = strlen(logpath);
        if (plen < 4 || strcmp(logpath + plen - 4, ".log") != 0) return 0;
        int fd = open(logpath, O_RDONLY | O_CLOEXEC);
        if (fd < 0) return 0;
        struct stat st;
        if (fstat(fd, &st) != 0 || st.st_size <= 0) {
          close(fd);
          return 0;
        }
        off_t tail = st.st_size > (256 * 1024) ? st.st_size - (256 * 1024) : 0;
        if (lseek(fd, tail, SEEK_SET) < 0) {
          close(fd);
          return 0;
        }
        size_t cap = (size_t)(st.st_size - tail);
        char *buf = malloc(cap + 1);
        if (!buf) {
          close(fd);
          return 0;
        }
        size_t got = 0;
        while (got < cap) {
          ssize_t r = read(fd, buf + got, cap - got);
          if (r > 0) {
            got += (size_t)r;
          } else if (r < 0 && errno == EINTR) {
            continue;
          } else {
            break;
          }
        }
        close(fd);
        buf[got] = '\0';

        const char *last = NULL;
        size_t best_pos = 0;
        for (size_t m = 0; m < sizeof(markers) / sizeof(markers[0]); m++) {
          size_t mlen = strlen(markers[m]);
          const char *p = buf;
          while (p < buf + got) {
            const char *hit = strstr(p, markers[m]);
            if (!hit || hit >= buf + got) break;
            const char *u = hit + mlen;
            if (u + 36 <= buf + got && valid_uuid(u) && (size_t)(hit - buf) >= best_pos) {
              last = u;
              best_pos = (size_t)(hit - buf);
            }
            p = hit + mlen;
          }
        }
        int ok = last != NULL;
        if (ok) {
          memcpy(uuid, last, 36);
          uuid[36] = '\0';
        }
        free(buf);
        return ok;
      }

      static int64_t mono_ms(void) {
        struct timespec ts;
        clock_gettime(CLOCK_MONOTONIC, &ts);
        return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
      }

      static volatile sig_atomic_t pending_sig = 0;

      static void on_forward_signal(int sig) { pending_sig = sig; }

      int main(int argc, char **argv) {
        /* argv: self, public_wrapper, compat_so, real_exe, real_args... */
        if (argc < 4) {
          fprintf(stderr, "usage: agy-resume <wrapper> <compat_so> <exe> [args...]\n");
          return 2;
        }
        const char *wrapper = argv[1];
        const char *compat = argv[2];
        const char *exe = argv[3];
        char **child_argv = argv + 3;

        const char *tok = getenv("OSC7577_TOKEN");
        if (!tok || !*tok || !isatty(STDOUT_FILENO)) {
          if (*compat) {
            setenv("LD_PRELOAD", compat, 1);
          } else {
            unsetenv("LD_PRELOAD");
          }
          execv(exe, child_argv);
          perror("agy");
          return 127;
        }

        char *token = strdup(tok);
        if (!token) {
          if (*compat) setenv("LD_PRELOAD", compat, 1);
          execv(exe, child_argv);
          perror("agy");
          return 127;
        }
        unsetenv("OSC7577_TOKEN");

        pid_t child = fork();
        if (child < 0) {
          perror("agy: fork");
          free(token);
          return 127;
        }
        if (child == 0) {
          signal(SIGINT, SIG_DFL);
          signal(SIGTERM, SIG_DFL);
          signal(SIGHUP, SIG_DFL);
          signal(SIGTSTP, SIG_DFL);
          signal(SIGPIPE, SIG_DFL);
          if (*compat) {
            setenv("LD_PRELOAD", compat, 1);
          } else {
            unsetenv("LD_PRELOAD");
          }
          execv(exe, child_argv);
          perror("agy");
          _exit(127);
        }

        signal(SIGINT, SIG_IGN);
        signal(SIGTSTP, SIG_IGN);
        signal(SIGPIPE, SIG_IGN);
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_handler = on_forward_signal;
        sigemptyset(&sa.sa_mask);
        sigaction(SIGHUP, &sa, NULL);
        sigaction(SIGTERM, &sa, NULL);

        char last_uuid[37] = {0};
        int64_t hup_at = 0, term_at = 0;
        int status = 0;
        for (;;) {
          pid_t r = waitpid(child, &status, WNOHANG);
          if (r == child) break;
          if (r < 0 && errno != EINTR) break;
          if (pending_sig) {
            int s = (int)pending_sig;
            pending_sig = 0;
            kill(child, s);
            if (s == SIGHUP && !hup_at) hup_at = mono_ms();
            if (s == SIGTERM && !term_at) term_at = mono_ms();
          }
          int64_t now = mono_ms();
          if (hup_at > 0 && now - hup_at >= 800) kill(child, SIGKILL);
          if (term_at > 0 && now - term_at >= 5000) kill(child, SIGKILL);
          char uuid[37];
          if (find_in_log(child, uuid) && strcmp(uuid, last_uuid) != 0) {
            char cwd[1024], ppath[64];
            snprintf(ppath, sizeof(ppath), "/proc/%d/cwd", (int)child);
            ssize_t cn = readlink(ppath, cwd, sizeof(cwd) - 1);
            if (cn > 0) {
              cwd[cn] = '\0';
            } else if (getcwd(cwd, sizeof(cwd)) == NULL) {
              cwd[0] = '\0';
            }
            emit_report(child, wrapper, uuid, cwd, token);
            memcpy(last_uuid, uuid, sizeof(last_uuid));
          }
          struct pollfd zero = {0, 0, 0};
          poll(&zero, 0, hup_at > 0 ? 100 : 2000);
        }

        if (WIFEXITED(status)) {
          if (last_uuid[0]) emit_clear(child, token);
          free(token);
          return WEXITSTATUS(status);
        }
        if (WIFSIGNALED(status)) {
          int sig = WTERMSIG(status);
          free(token);
          signal(sig, SIG_DFL);
          raise(sig);
          return 128 + sig;
        }
        free(token);
        return 1;
      }
    C
    system formula_opt_bin("ohos-sdk")/"clang", "-O2", "-Wall", "-o",
           (libexec/"agy-resume").to_s, (buildpath/"agy-resume.c").to_s

    (libexec/"install-agy.sh").write <<~SH
      set -eu
      prefix="$1"
      override="${3:-}"
      case "$0" in */*) script_dir=${0%/*} ;; *) script_dir=. ;; esac
      work=$(mktemp -d "$2/agy-install.XXXXXX")
      stage=""
      old_dest=""
      tmp_link=""
      cleanup() {
        rm -rf "$work"
        [ -z "$stage" ] || rm -rf "$stage"
        [ -z "$old_dest" ] || rm -rf "$old_dest"
        [ -z "$tmp_link" ] || rm -f "$tmp_link"
      }
      trap cleanup EXIT
      trap 'exit 1' HUP INT TERM
      cd "$work"
      found=""
      for url in "#{stable.url}" "https://github.com/google-antigravity/antigravity-cli/releases/download/#{version}/agy_cli_linux_arm64.tar.gz"; do
        rm -f payload.tar.gz
        if curl -fsSL --retry 5 --retry-all-errors --connect-timeout 30 -o payload.tar.gz "$url" &&
           echo "#{stable.checksum}  payload.tar.gz" | sha256sum -c - >/dev/null 2>&1; then
          found="$url"
          break
        fi
      done
      [ -n "$found" ] || { echo "failed to download the official Antigravity CLI" >&2; exit 1; }
      tar -xzf payload.tar.gz
      "$prefix/opt/patchelf/bin/patchelf" --set-interpreter "$prefix/opt/glibc/lib/ld-linux-aarch64.so.1" "$work/antigravity"
      "$prefix/opt/ohos-selfsign/bin/selfsign" "$work/antigravity"
      chmod 0755 "$work/antigravity"
      if [ -n "$override" ]; then
        mkdir -p "$override"
        cp "$work/antigravity" "$override/.agy.new.$$"
        chmod 0755 "$override/.agy.new.$$"
        mv -f "$override/.agy.new.$$" "$override/agy"
        cp "$script_dir/libagy_compat.so" "$override/libagy_compat.so"
        chmod 0644 "$override/libagy_compat.so"
        exit 0
      fi
      vroot="$prefix/var/#{name}"
      versions="$vroot/versions"
      mkdir -p "$versions"
      stage=$(mktemp -d "$versions/.stage.XXXXXX")
      cp "$work/antigravity" "$stage/agy"
      chmod 0755 "$stage/agy"
      cp "$script_dir/libagy_compat.so" "$stage/libagy_compat.so"
      chmod 0644 "$stage/libagy_compat.so"
      dest="$versions/#{pkg_version}"
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        old_dest="$versions/.old.$$"
        rm -rf "$old_dest"
        mv "$dest" "$old_dest"
      fi
      mv "$stage" "$dest"
      stage=""
      tmp_link="$vroot/.current.$$"
      ln -s "versions/#{pkg_version}/agy" "$tmp_link"
      mv -f "$tmp_link" "$vroot/current"
      tmp_link=""
      if [ -n "$old_dest" ]; then
        rm -rf "$old_dest"
        old_dest=""
      fi
      find "$versions" -mindepth 1 -maxdepth 1 -type d \
        ! -name "#{pkg_version}" -exec rm -rf {} +
      find "$vroot" -mindepth 1 -maxdepth 1 -type d \
        ! -name versions -exec rm -rf {} +
    SH
  end

  post_install_steps do
    run "/usr/bin/sh",
        args: ["{{libexec}}/install-agy.sh", "{{HOMEBREW_PREFIX}}", "{{temp}}"],
        writable_paths: ["{{var}}/{{formula_name}}", "{{temp}}"], network_access: true
  end

  def caveats
    <<~EOS
      On HarmonyOS, Antigravity's terminal sandbox is unavailable because the
      system blocks Linux namespace syscalls (SIGSYS), so `auto` mode is not
      offered.

      To run commands without sandbox errors and reduce confirmation prompts,
      configure ~/.gemini/antigravity-cli/settings.json (or /config and
      /permissions in the TUI):
        - Set "enableTerminalSandbox": false and "agentMode": "accept-edits".
        - Keep "toolPermission": "request-review" with `permissions.allow`
          rules for routine commands, or set "toolPermission": "always-proceed"
          paired with `permissions.deny` and `permissions.ask` guardrails
          (rule precedence: deny > ask > allow).

      Commands executed this way run with the host user's permissions and
      without Antigravity's OS-level terminal isolation.
    EOS
  end

  test do
    assert_path_exists libexec/"libagy_compat.so"
    system "/usr/bin/sh", libexec/"install-agy.sh", HOMEBREW_PREFIX, testpath, testpath/"runtime"
    assert_path_exists testpath/"runtime/libagy_compat.so"
    assert_match version.to_s, shell_output("#{testpath}/runtime/agy --version")
    assert_path_exists libexec/"agy-resume"
    assert_match version.to_s,
                 shell_output("#{libexec}/agy-resume #{bin}/agy #{testpath}/runtime/libagy_compat.so " \
                              "#{testpath}/runtime/agy --version")
  end
end
