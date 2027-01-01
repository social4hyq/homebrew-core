class ClaudeCodeLatest < Formula
  desc "Anthropic Claude Code CLI (latest release channel)"
  homepage "https://code.claude.com/docs/en/overview"
  url "https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64/-/claude-code-linux-arm64-2.1.358.tgz"
  sha256 "481284aeba50821b2ba3dbd10a9e94e348f85ccc3133b9b8b50ac80123693844"
  license :cannot_represent # Anthropic Legal Agreements (Commercial ToS)
  revision 3

  livecheck do
    url "https://downloads.claude.ai/claude-code-releases/latest"
    regex(/(\d+(?:\.\d+)+)/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/claude-code.latest-v2.1.358-r3"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "6a22a9d87d59f837553c164980597fd6167f657ea65411dd6bd16c656a847970"
  end

  depends_on "glibc"
  depends_on "ohos-selfsign"
  depends_on "patchelf"
  depends_on "pnpm"
  conflicts_with "claude-code", because: "both install the `claude` binary"

  def install
    rm_r buildpath.children
    (bin/"claude").write <<~SH
      #!/bin/sh
      set -eu
      export CLAUDE_CODE_TMPDIR="${CLAUDE_CODE_TMPDIR:-/data/storage/el2/base/cache}"
      vroot="#{HOMEBREW_PREFIX}/var/#{name}"; exe=""
      if [ -L "$vroot/current" ]; then
        rel=$(readlink "$vroot/current" 2>/dev/null || true)
        case "$rel" in */claude) if [ -x "$vroot/$rel" ]; then exe="$vroot/$rel"; fi ;; esac
      fi
      if [ -z "$exe" ]; then
        for d in "$vroot/versions"/*/ "$vroot"/*/; do if [ -x "${d}claude" ]; then exe="${d}claude"; break; fi; done
      fi
      if [ -z "$exe" ]; then echo "claude: runtime is not installed; run 'brew postinstall social4hyq/core/#{name}'" >&2; exit 1; fi
      if [ -z "${OSC7577_TOKEN:-}" ] || [ ! -t 1 ]; then exec "$exe" "$@"; fi
      b64() { printf %s "$1" | base64 | tr -d '\n'; }
      p=$$; tok=$OSC7577_TOKEN; unset OSC7577_TOKEN
      bp=$(b64 "#{HOMEBREW_PREFIX}/bin/claude"); bf=$(b64 --resume)
      (
        set +e
        trap 'kill -9 "$p" 2>/dev/null; exit 0' HUP
        last=""
        while :; do
          IFS= read -r l < /proc/self/stat || exit 0; set -f; set -- $l
          [ "$4" = "$p" ] || exit 0; sleep 2
          f="$HOME/.claude/sessions/$p.json"; [ -r "$f" ] || continue; s=$(cat "$f" 2>/dev/null || true)
          case "$s" in *'"sessionId":"'*) u=${s#*'"sessionId":"'}; u=${u%%'"'*} ;; *) continue ;; esac
          [ "${#u}" -eq 36 ] && [ "$u" != "$last" ] || continue
          body="pid=$p:time=$(date +%s):argv=$bp,$bf,$(b64 "$u"):cwd=$(b64 "$(readlink "/proc/$p/cwd" 2>/dev/null || pwd)")"
          h=$(printf '%s' "$body:$tok" | sha256sum)
          printf '\033]7577;%s:mac=%s\033\\' "$body" "${h%% *}"; last=$u
        done
      ) &
      exec "$exe" "$@"
    SH
    chmod 0755, bin/"claude"
    package = "@anthropic-ai/claude-code-linux-arm64"
    (libexec/"package.json").write JSON.generate({ private: true, dependencies: { package => version.to_s } })
    (libexec/"pnpm-lock.yaml").write <<~YAML
      lockfileVersion: '9.0'
      settings: {autoInstallPeers: true, excludeLinksFromLockfile: false}
      importers:
        .:
          dependencies:
            '#{package}': {specifier: #{version}, version: #{version}}
      packages:
        '#{package}@#{version}': {resolution: {integrity: sha256-#{[[stable.checksum.to_s].pack("H*")].pack("m0")}}, cpu: [arm64], os: [linux]}
      snapshots:
        '#{package}@#{version}': {}
    YAML
    (libexec/"pnpm-workspace.yaml").write <<~YAML
      minimumReleaseAgeExclude:
        - '#{package}@#{version}'
    YAML
    (libexec/"install-claude.sh").write <<~SH
      set -eu
      prefix="$1"; override="${3:-}"
      case "$0" in */*) script_dir=${0%/*} ;; *) script_dir=. ;; esac
      work=$(mktemp -d "$2/claude-install.XXXXXX"); stage=""; old_dest=""; tmp_link=""
      cleanup() { rm -rf "$work"; [ -z "$stage" ] || rm -rf "$stage"; [ -z "$old_dest" ] || rm -rf "$old_dest"; [ -z "$tmp_link" ] || rm -f "$tmp_link"; }
      trap cleanup EXIT; trap 'exit 1' HUP INT TERM
      cp "$script_dir/package.json" "$script_dir/pnpm-lock.yaml" "$script_dir/pnpm-workspace.yaml" "$work/"
      printf 'fetch-retries=2\nfetch-timeout=60000\n' > "$work/.npmrc"; cd "$work"; mkdir -p "$work/cache"
      pnpm_install() {
        XDG_RUNTIME_DIR="$work" XDG_CACHE_HOME="$work/cache" "$prefix/opt/pnpm/bin/pnpm" install --frozen-lockfile \
          --registry="$1" --os=linux --cpu=arm64 --libc=glibc --ignore-scripts --store-dir "$work/store"
      }
      ok=""; if [ -n "${CLAUDE_CODE_NPM_REGISTRY:-}" ]; then pnpm_install "$CLAUDE_CODE_NPM_REGISTRY" && ok=1 || true; fi
      if [ -z "$ok" ] && [ -z "${CLAUDE_CODE_NPM_REGISTRY:-}" ]; then
        pnpm_install "https://registry.npmjs.org" && ok=1 || true
      fi
      if [ -z "$ok" ] && [ -z "${CLAUDE_CODE_NPM_REGISTRY:-}" ]; then
        echo "claude: npmjs.org failed; retrying npmmirror.com (no proxy)..." >&2
        if ( unset HTTPS_PROXY HTTP_PROXY ALL_PROXY https_proxy http_proxy all_proxy; pnpm_install "https://registry.npmmirror.com" ); then ok=1; fi
      fi
      if [ -z "$ok" ]; then
        echo "claude: failed to download #{version}; set HTTPS_PROXY or CLAUDE_CODE_NPM_REGISTRY and rerun brew postinstall." >&2
        exit 1
      fi
      src="node_modules/@anthropic-ai/claude-code-linux-arm64/claude"
      [ -s "$src" ] || { echo "claude: package missing binary; retry." >&2; exit 1; }
      cp "$src" "$work/claude"
      "$prefix/opt/patchelf/bin/patchelf" --set-interpreter "$prefix/opt/glibc/lib/ld-linux-aarch64.so.1" "$work/claude"
      "$prefix/opt/ohos-selfsign/bin/selfsign" "$work/claude"; chmod 0755 "$work/claude"
      if [ -n "$override" ]; then
        mkdir -p "$override"; cp "$work/claude" "$override/.claude.new.$$"; mv -f "$override/.claude.new.$$" "$override/claude"; exit 0
      fi
      vroot="$prefix/var/#{name}"; versions="$vroot/versions"; mkdir -p "$versions"; stage=$(mktemp -d "$versions/.stage.XXXXXX")
      cp "$work/claude" "$stage/claude"; chmod 0755 "$stage/claude"; dest="$versions/#{pkg_version}"
      if [ -e "$dest" ] || [ -L "$dest" ]; then old_dest="$versions/.old.$$"; rm -rf "$old_dest"; mv "$dest" "$old_dest"; fi
      mv "$stage" "$dest"; stage=""; tmp_link="$vroot/.current.$$"
      ln -s "versions/#{pkg_version}/claude" "$tmp_link"; mv -f "$tmp_link" "$vroot/current"; tmp_link=""
      if [ -n "$old_dest" ]; then rm -rf "$old_dest"; old_dest=""; fi
      find "$versions" -mindepth 1 -maxdepth 1 -type d ! -name "#{pkg_version}" -exec rm -rf {} +
      find "$vroot" -mindepth 1 -maxdepth 1 -type d ! -name versions -exec rm -rf {} +
    SH
  end

  post_install_steps do
    run "/usr/bin/sh",
        args: ["{{libexec}}/install-claude.sh", "{{HOMEBREW_PREFIX}}", "{{temp}}"],
        writable_paths: ["{{var}}/{{formula_name}}", "{{temp}}"], network_access: true
  end

  test do
    system "/usr/bin/sh", libexec/"install-claude.sh", HOMEBREW_PREFIX, testpath, testpath/"runtime"
    assert_match "#{version} (Claude Code)", shell_output("#{testpath}/runtime/claude --version")
  end
end
