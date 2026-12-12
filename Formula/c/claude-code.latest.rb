class ClaudeCodeLatest < Formula
  desc "Anthropic Claude Code CLI (latest release channel)"
  homepage "https://code.claude.com/docs/en/overview"
  url "https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64/-/claude-code-linux-arm64-2.1.345.tgz"
  sha256 "fe9128735b7bf48acf0871e7b1be3b34db93a8f9728940d9ee8fdb7de622fa04"
  license :cannot_represent # Anthropic Legal Agreements (Commercial ToS)
  revision 1

  livecheck do
    url "https://downloads.claude.ai/claude-code-releases/latest"
    regex(/(\d+(?:\.\d+)+)/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/claude-code.latest-v2.1.345-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "2b5df0e4d067efbd42282c0e75336f2716beba6cdce97f088681595327ebbbc1"
  end

  depends_on "glibc"
  depends_on "ohos-selfsign"
  depends_on "patchelf"
  depends_on "pnpm"

  conflicts_with "claude-code", because: "both install the `claude` binary"

  def install
    rm_r buildpath.children # keep the official README/LICENSE out of the bottle
    (bin/"claude").write_env_script var/name/pkg_version/"claude",
                                  CLAUDE_CODE_TMPDIR: "${CLAUDE_CODE_TMPDIR:-/data/storage/el2/base/cache}"

    package = "@anthropic-ai/claude-code-linux-arm64"
    (libexec/"package.json").write JSON.generate({
      private: true, dependencies: { package => version.to_s }
    })
    (libexec/"pnpm-lock.yaml").write <<~YAML
      lockfileVersion: '9.0'

      settings:
        autoInstallPeers: true
        excludeLinksFromLockfile: false

      importers:
        .:
          dependencies:
            '#{package}':
              specifier: #{version}
              version: #{version}

      packages:
        '#{package}@#{version}':
          resolution: {integrity: sha256-#{[[stable.checksum.to_s].pack("H*")].pack("m0")}}
          cpu: [arm64]
          os: [linux]

      snapshots:
        '#{package}@#{version}': {}
    YAML
    (libexec/"pnpm-workspace.yaml").write <<~YAML
      minimumReleaseAgeExclude:
        - '#{package}@#{version}'
    YAML
    (libexec/"install-claude.sh").write <<~SH
      set -eu
      prefix="$1"
      target="${3:-$prefix/var/#{name}/#{pkg_version}}"
      work=$(mktemp -d "$2/claude-install.XXXXXX")
      pending=""
      trap 'rm -rf "$work"; [ -z "$pending" ] || rm -f "$pending"' EXIT
      trap 'exit 1' HUP INT TERM
      cd "$work"
      cp "$(dirname "$0")/package.json" "$(dirname "$0")/pnpm-lock.yaml" "$(dirname "$0")/pnpm-workspace.yaml" .
      "$prefix/opt/pnpm/bin/pnpm" install --frozen-lockfile \
        --os=linux --cpu=arm64 --libc=glibc --ignore-scripts \
        --store-dir "$work/store"
      mkdir -p "$target"
      pending=$(mktemp "$target/.claude.XXXXXX")
      cp node_modules/#{package}/claude "$pending"
      "$prefix/opt/patchelf/bin/patchelf" --set-interpreter "$prefix/opt/glibc/lib/ld-linux-aarch64.so.1" "$pending"
      "$prefix/opt/ohos-selfsign/bin/selfsign" "$pending"
      chmod +x "$pending"
      mv -f "$pending" "$target/claude"
      if [ -z "${3:-}" ]; then find "$prefix/var/#{name}" -mindepth 1 -maxdepth 1 -type d ! -name "#{pkg_version}" -exec rm -rf {} +; fi
    SH
  end

  post_install_steps do
    run "/usr/bin/sh",
        args: ["{{libexec}}/install-claude.sh", "{{HOMEBREW_PREFIX}}", "{{temp}}"],
        # pnpm 12 puts its store operation locks under $XDG_RUNTIME_DIR and
        # falls back to /tmp. The image bakes a device path there that the
        # post-install sandbox cannot write, so point it at Homebrew's temp.
        env: { "XDG_RUNTIME_DIR" => "{{temp}}" },
        writable_paths: ["{{var}}/{{formula_name}}", "{{temp}}"], network_access: true
  end

  test do
    system "/usr/bin/sh", libexec/"install-claude.sh", HOMEBREW_PREFIX, testpath, testpath/"runtime"
    assert_match "#{version} (Claude Code)", shell_output("#{testpath}/runtime/claude --version")
  end
end
