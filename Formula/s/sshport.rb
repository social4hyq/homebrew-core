class Sshport < Formula
  desc "Forward a remote dev server's ports to identical local ports over SSH"
  homepage "https://github.com/social4hyq/ohos-sshport"
  url "https://github.com/social4hyq/homebrew-core/archive/67640cb32d7b30a9a13b9520f281642a7e890fcd.tar.gz"
  version "0.2.1"
  sha256 "6a1a3b2f5740aa22007a8dc334af1ee621dea98a01e0dc1b56cc020d75a122b4"
  license "MIT"
  revision 3

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/sshport-v0.2.1-r8"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "b9163a3d7c4bf73c272548d2780c597b149531dd4ab6b85e0915c52f9f1ac43f"
  end

  # Auto-forwards a remote dev server's ports to identical local ports.
  # Pure TypeScript, zero runtime npm deps — bun build --target=bun produces a
  # single JS bundle with no native .so, so nothing to codesign.
  depends_on "bun"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/sshport/LICENSE
    Resources/sshport/README.md
    Resources/sshport/package.json
    Resources/sshport/src/auth.ts
    Resources/sshport/src/backoff.ts
    Resources/sshport/src/cli-args.ts
    Resources/sshport/src/cli.ts
    Resources/sshport/src/config.ts
    Resources/sshport/src/portguard.ts
    Resources/sshport/src/ss-parser.ts
    Resources/sshport/src/state.ts
    Resources/sshport/src/statestore.ts
    Resources/sshport/src/supervisor.ts
    Resources/sshport/src/theme.ts
    Resources/sshport/src/tui.ts
    Resources/sshport/src/tunnel.ts
    Resources/sshport/src/types.ts
    Resources/sshport/src/watcher.ts
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"sshport"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/sshport"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    system "bun", "build", "--target=bun", "--outfile", staged/"sshport.js", staged/"src/cli.ts"
    libexec.install staged/"sshport.js"

    (bin/"sshport").write_env_script(formula_opt_bin("bun")/"bun", opt_libexec/"sshport.js", {})
    chmod 0755, bin/"sshport"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/sshport --version 2>&1")
    # `doctor` is local-only (bind probe, no network); safe in brew test.
    system bin/"sshport", "doctor"
  end
end
