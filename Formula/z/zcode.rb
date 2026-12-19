class Zcode < Formula
  desc "AI coding workbench: terminal agent with TUI and web IDE"
  homepage "https://github.com/zai-org/ZCode"
  # Pin the v4.0.0 release tag and its commit; the version also appears in
  # package.json.
  url "https://github.com/zai-org/ZCode.git",
      revision: "82a618d43999f50b22115cfba5d602ec2c6b9e8b"
  version "4.2.0"
  license "Apache-2.0"
  revision 2
  livecheck do
    url "https://raw.githubusercontent.com/zai-org/ZCode/main/package.json"
    strategy :json do |json|
      json["version"]
    end
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/zcode-v4.2.0-r4"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "0e61628665aa6a92a1d706edb9b84a0f7d9426205ce273d86cdbea4c21bbe49e"
  end

  depends_on "node" => :build
  depends_on "pnpm@10" => :build
  depends_on "bun"

  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/zcode/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  deny_network_access! :test

  def install
    # Keep the resolved OHOS dependencies pinned to the upstream lockfile.
    upstream_lock_sha = "8b5308e01bbc9f73a3cac898dbab573592e7042f48968422e51262e7ac4b8977"
    if Digest::SHA256.file("pnpm-lock.yaml").hexdigest != upstream_lock_sha
      odie "upstream pnpm lockfile changed; regenerate the OHOS lockfile"
    end

    ENV["npm_config_manage_package_manager_versions"] = "false"
    ENV["ELECTRON_SKIP_BINARY_DOWNLOAD"] = "1"
    pnpm = formula_opt_bin("pnpm@10")/"pnpm"

    system pnpm, "install", "--lockfile-only", "--no-frozen-lockfile", "--ignore-scripts"
    ohos_lock_sha = "4983dee2fd5c3217f8e763e5fb151bc4fe9773337099e25f16b09011431e4549"
    if Digest::SHA256.file("pnpm-lock.yaml").hexdigest != ohos_lock_sha
      odie "OHOS pnpm lockfile resolution changed"
    end
    system pnpm, "install", "--frozen-lockfile", "--ignore-scripts"

    # turbo ships no openharmony binary; run the build steps in order.
    system pnpm, "--filter", "@zcode/cli...", "--filter", "@zcode/server",
           "--filter", "@zcode/web", "--filter", "!@zcode/cli", "build"
    cd "apps/zcode-cli/packages/cli" do
      system "node", "scripts/build.mjs"
    end
    # packages/shared has no build script; SEA staging requires its dist.
    system "node_modules/.bin/tsc", "-p", "packages/shared"

    system "node", "scripts/build-zcode.mjs", "--skip-build",
           "--base-url", "https://example.invalid/zcode/"

    staging = buildpath/"staging"
    staging.mkpath
    system "tar", "-xzf", "dist/zcode/releases/#{version}/zcode-#{version}.tar.gz", "-C", staging
    app = staging/"zcode"

    # One physical opentui copy, or the react reconciler's instanceof
    # checks fail across the two override-resolved module trees.
    rm_r app/"agent/node_modules/@opentui/core"
    (app/"agent/node_modules/@opentui/core").make_symlink "../@mbears/opentui-core"

    # The cross-platform release scripts restore other native prebuilds; ship only OHOS.
    rm_r Dir[app/"node_modules/node-pty/prebuilds/{darwin-*,linux-*,win32-*}"]

    libexec.install app
    (bin/"zcode").write_env_script formula_opt_bin("bun")/"bun", libexec/"zcode/bin/zcode.mjs", {}
  end

  def caveats
    <<~EOS
      Runs on bun; the web IDE terminal, browser automation and CUA capture
      are unavailable on OpenHarmony.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/zcode --version")
    assert_match "Usage:", shell_output("#{bin}/zcode --help")
    doctor = shell_output("#{bin}/zcode doctor")
    assert_match "platform: openharmony/arm64", doctor
    assert_match "default artifact: node-bundle", doctor
    assert_path_exists libexec/"zcode/node_modules/node-pty/prebuilds/openharmony-arm64/pty.node"
    refute_path_exists libexec/"zcode/node_modules/node-pty/prebuilds/linux-x64/pty.node"
  end
end
