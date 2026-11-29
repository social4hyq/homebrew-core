class CodexDesktop < Formula
  desc "Import and run the ChatGPT desktop app on HarmonyOS PC"
  homepage "https://learn.chatgpt.com/docs/linux/linux-app"
  url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
  version "26.1120.50957"
  sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  license :cannot_represent # OpenAI service and software terms
  revision 7

  livecheck do
    skip "The import manifest pins the supported ChatGPT package"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/codex-desktop-v26.1120.50957-r10"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "4752dda7ff84c27ff915564738170f1ddc9f5159503bdc3d1a0d68ae2d41afee"
  end

  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "xz" => :test
  depends_on "codex"
  depends_on "node"
  depends_on "ohos-sdk-toolchains"
  depends_on "unzip"

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  RESOURCE_FILES = %w[
    Resources/codex-desktop/README.md
    Resources/codex-desktop/app/owl-codex-bridge.cjs
    Resources/codex-desktop/app/owl-compat.cjs
    Resources/codex-desktop/app/owl-host-shim.cjs
    Resources/codex-desktop/app/owl-pty-host.cjs
    Resources/codex-desktop/app/owl-pty-shim.cjs
    Resources/codex-desktop/app/owl-share.cjs
    Resources/codex-desktop/app/owl-sqlite-shim.cjs
    Resources/codex-desktop/app/owl-utility-entry.cjs
    Resources/codex-desktop/assets/icon.png
    Resources/codex-desktop/build.sh
    Resources/codex-desktop/desktop.cjs
    Resources/codex-desktop/import.cjs
    Resources/codex-desktop/index.html
    Resources/codex-desktop/main.cjs
    Resources/codex-desktop/package-lock.json
    Resources/codex-desktop/package.json
    Resources/codex-desktop/preload.cjs
    Resources/codex-desktop/probe.cjs
    Resources/codex-desktop/renderer.js
    Resources/codex-desktop/stage.py
    Resources/codex-desktop/vendor.json
    Resources/codex-desktop/test/import.test.cjs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).file? }
    source = buildpath/"chatgpt"
    cp_r tap_root/"Resources/codex-desktop", source

    shell = [buildpath/"libelectron/ohos_hap", buildpath/"ohos_hap"].find(&:directory?)
    odie "Electron-OHOS template missing from staged source" unless shell
    clt = buildpath/"command-line-tools"
    archive = resource("command-line-tools")
    archive.fetch
    system "ohos-hap-clt", "stage", clt, archive.cached_download

    ENV["CODEX_DESKTOP_COMPAT_DIR"] = (source/"app").to_s
    ENV["CODEX_DESKTOP_CODEX_CLI"] = (formula_opt_bin("codex")/"codex").to_s
    cd source do
      system "npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"
      system "bash", "build.sh", shell, clt
    end

    libexec.install source/"dist/codex-desktop-unsigned.hap"
    hap = libexec/"codex-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    manifest = module_json.fetch("app")
    odie "unexpected ChatGPT version" if manifest.fetch("versionName") != version.to_s
    requested = module_json.fetch("module").fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end

    descriptor_dir = pkgshare/"ohos"
    descriptor_dir.mkpath
    overlay = descriptor_dir/"module-acl.json"
    overlay.write JSON.generate(module_json)
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/codex-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/codex-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => "com.social4hyq.chatgpt",
        "version_name" => manifest.fetch("versionName"),
        "version_code" => manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "electron", "ability" => "EntryAbility" },
      "variants"       => {
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => { "module_overlay" => "module-acl.json",
                       "sha256"         => Digest::SHA256.file(overlay).hexdigest },
        },
      },
    }
    (descriptor_dir/"app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"codex-desktop-unsigned.hap"
    assert_equal "social4hyq/core/codex-desktop", descriptor.fetch("id")
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.chatgpt", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    major, minor, build = version.to_s.split(".").map(&:to_i)
    code = format("%<major>02d%<minor>04d%<build>05d", major: major, minor: minor, build: build).to_i / 100
    assert_equal code, descriptor.dig("artifact", "version_code")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    pins = JSON.parse((tap_root/"Resources/codex-desktop/vendor.json").read)
    assert pins.any? { |pin| pin["version"] == version.to_s }, "import manifest must support the formula version"
    entries = Utils.safe_popen_read("unzip", "-Z1", hap).lines.map(&:strip)
    assert_includes entries, "libs/arm64-v8a/libelectron.so"
    refute entries.any? { |entry| entry.end_with?(".asar", ".deb") }, "vendor payload in HAP"
    system "unzip", "-q", hap, "resources/resfile/resources/app/*"
    app = testpath/"resources/resfile/resources/app"
    package = JSON.parse((app/"package.json").read)
    assert_equal "ChatGPT", package.fetch("productName")
    assert_equal version.to_s, package.fetch("version")
    system "node", "--check", app/"desktop.cjs"

    (app/"test").mkpath
    cp tap_root/"Resources/codex-desktop/test/import.test.cjs", app/"test/import.test.cjs"
    system "node", "--test", app/"test/import.test.cjs"
  end
end
