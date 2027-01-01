class AntigravityCli < Formula
  desc "Google Antigravity CLI"
  homepage "https://antigravity.google/product/antigravity-cli"
  url "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.7-6098544143237120/linux-arm/cli_linux_arm64.tar.gz"
  version "1.6.7"
  sha256 "64e6b4a11b351e6b9a7bdd17763671cc0ed1bb49a439c2d0395d6057981b1200"
  license :cannot_represent # Google Terms of Service; the CLI is a closed-source native binary
  revision 3

  livecheck do
    url "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
    regex(/"version"\s*:\s*"(\d+(?:\.\d+)+)"/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/antigravity-cli-v1.6.7-r4"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "407d7de222a9ced364c0c31b49de2c43e1c1c202a4878018b016cb615716c5eb"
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
    compat_c = tap_root/RESOURCE_FILES.first
    rm_r buildpath.children
    libexec.mkpath
    compat_so = libexec/"libagy_compat.so"
    system formula_opt_bin("ohos-sdk")/"clang", "--target=aarch64-linux-gnu", "-nostdlib", "-fno-builtin",
           "-fno-stack-protector", "-fPIC", "-shared", "-Wl,-soname,libagy_compat.so",
           "-o", compat_so.to_s, compat_c.to_s
    (bin/"agy").write <<~SH
      #!/bin/sh
      set -eu
      export AGY_CLI_DISABLE_AUTO_UPDATE="${AGY_CLI_DISABLE_AUTO_UPDATE:-true}"
      export TMPDIR="${TMPDIR:-/data/storage/el2/base/cache}"
      vroot="#{HOMEBREW_PREFIX}/var/#{name}"; exe=""
      if [ -L "$vroot/current" ]; then
        rel=$(readlink "$vroot/current" 2>/dev/null || true)
        case "$rel" in */agy) if [ -x "$vroot/$rel" ]; then exe="$vroot/$rel"; fi ;; esac
      fi
      if [ -z "$exe" ]; then
        for d in "$vroot"/*/; do if [ -x "${d}agy" ]; then exe="${d%/}/agy"; break; fi; done
      fi
      if [ -z "$exe" ]; then echo "agy: runtime is not installed; run 'brew postinstall antigravity-cli'" >&2; exit 1; fi
      compat="${exe%/*}/libagy_compat.so"
      if [ -f "$compat" ]; then compat="$compat${LD_PRELOAD:+:$LD_PRELOAD}"; else compat="${LD_PRELOAD:-}"; fi
      if [ -z "${OSC7577_TOKEN:-}" ] || [ ! -t 1 ]; then
        if [ -n "$compat" ]; then LD_PRELOAD="$compat"; export LD_PRELOAD; fi
        exec "$exe" "$@"
      fi
      b64() { printf %s "$1" | base64 | tr -d '\n'; }
      p=$$; tok=$OSC7577_TOKEN; unset OSC7577_TOKEN
      bp=$(b64 "#{HOMEBREW_PREFIX}/bin/agy"); bf=$(b64 --conversation)
      (
        set +e; unset LD_PRELOAD
        trap 'kill -9 "$p" 2>/dev/null; exit 0' HUP
        last=""
        while :; do
          IFS= read -r l < /proc/self/stat || exit 0; set -f; set -- $l
          [ "$4" = "$p" ] || exit 0; sleep 2
          log=$(readlink "/proc/$p/fd/1" 2>/dev/null || true)
          case "$log" in *cli-*.log) ;; *) continue ;; esac
          line=$(tail -c 65536 "$log" 2>/dev/null | grep -aE 'Created conversation |Streaming conversation |Forwarding user message to conversation ' | tail -n 1)
          u=${line##*conversation }; u=${u%% *}
          [ "${#u}" -eq 36 ] && [ "$u" != "$last" ] || continue
          body="pid=$p:time=$(date +%s):argv=$bp,$bf,$(b64 "$u"):cwd=$(b64 "$(readlink "/proc/$p/cwd" 2>/dev/null || pwd)")"
          h=$(printf '%s' "$body:$tok" | sha256sum)
          printf '\033]7577;%s:mac=%s\033\\' "$body" "${h%% *}"; last=$u
        done
      ) &
      if [ -n "$compat" ]; then LD_PRELOAD="$compat"; export LD_PRELOAD; fi
      exec "$exe" "$@"
    SH
    chmod 0755, bin/"agy"
    (libexec/"install-agy.sh").write <<~SH
      set -eu
      prefix="$1"; override="${3:-}"
      case "$0" in */*) script_dir=${0%/*} ;; *) script_dir=. ;; esac
      work=$(mktemp -d "$2/agy-install.XXXXXX"); stage=""; old_dest=""; tmp_link=""
      cleanup() { rm -rf "$work"; [ -z "$stage" ] || rm -rf "$stage"; [ -z "$old_dest" ] || rm -rf "$old_dest"; [ -z "$tmp_link" ] || rm -f "$tmp_link"; }
      trap cleanup EXIT; trap 'exit 1' HUP INT TERM
      cd "$work"; found=""
      for url in "#{stable.url}" "https://github.com/google-antigravity/antigravity-cli/releases/download/#{version}/agy_cli_linux_arm64.tar.gz"; do
        rm -f payload.tar.gz
        if curl -fsSL --retry 5 --retry-all-errors --connect-timeout 30 -o payload.tar.gz "$url" && echo "#{stable.checksum}  payload.tar.gz" | sha256sum -c - >/dev/null 2>&1; then found=1; break; fi
      done
      [ -n "$found" ] || { echo "failed to download the official Antigravity CLI" >&2; exit 1; }
      tar -xzf payload.tar.gz
      "$prefix/opt/patchelf/bin/patchelf" --set-interpreter "$prefix/opt/glibc/lib/ld-linux-aarch64.so.1" antigravity
      "$prefix/opt/ohos-selfsign/bin/selfsign" antigravity; chmod 0755 antigravity
      if [ -n "$override" ]; then
        mkdir -p "$override"; cp antigravity "$override/.agy.new.$$"; mv -f "$override/.agy.new.$$" "$override/agy"
        cp "$script_dir/libagy_compat.so" "$override/libagy_compat.so"; chmod 0644 "$override/libagy_compat.so"; exit 0
      fi
      vroot="$prefix/var/#{name}"; versions="$vroot/versions"; mkdir -p "$versions"; stage=$(mktemp -d "$versions/.stage.XXXXXX")
      cp antigravity "$stage/agy"; chmod 0755 "$stage/agy"; cp "$script_dir/libagy_compat.so" "$stage/libagy_compat.so"; chmod 0644 "$stage/libagy_compat.so"
      dest="$versions/#{pkg_version}"; if [ -e "$dest" ] || [ -L "$dest" ]; then old_dest="$versions/.old.$$"; rm -rf "$old_dest"; mv "$dest" "$old_dest"; fi
      mv "$stage" "$dest"; stage=""; tmp_link="$vroot/.current.$$"
      ln -s "versions/#{pkg_version}/agy" "$tmp_link"; mv -f "$tmp_link" "$vroot/current"; tmp_link=""
      if [ -n "$old_dest" ]; then rm -rf "$old_dest"; old_dest=""; fi
      find "$versions" -mindepth 1 -maxdepth 1 -type d ! -name "#{pkg_version}" -exec rm -rf {} +
      find "$vroot" -mindepth 1 -maxdepth 1 -type d ! -name versions -exec rm -rf {} +
    SH
  end

  post_install_steps do
    run "/usr/bin/sh",
        args: ["{{libexec}}/install-agy.sh", "{{HOMEBREW_PREFIX}}", "{{temp}}"],
        writable_paths: ["{{var}}/{{formula_name}}", "{{temp}}"], network_access: true
  end

  def caveats
    <<~EOS
      Antigravity's terminal sandbox is unavailable on HarmonyOS (namespace syscalls are trapped),
      so `auto` mode is not offered. Configure ~/.gemini/antigravity-cli/settings.json (or /config):
        - "enableTerminalSandbox": false and "agentMode": "accept-edits"
        - "toolPermission": "request-review" with allow rules, or "always-proceed" with deny/ask rules.
      Commands then run with your user permissions without Antigravity's OS-level isolation.
    EOS
  end

  test do
    assert_path_exists libexec/"libagy_compat.so"
    system "/usr/bin/sh", libexec/"install-agy.sh", HOMEBREW_PREFIX, testpath, testpath/"runtime"
    assert_path_exists testpath/"runtime/libagy_compat.so"
    assert_match version.to_s, shell_output("#{testpath}/runtime/agy --version")
  end
end
