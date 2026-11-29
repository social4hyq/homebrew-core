class ChatdockDesktop < Formula
  desc "Import and run the ChatGPT desktop app on HarmonyOS PC"
  homepage "https://github.com/social4hyq/homebrew-core/tree/main/Resources/chatdock-desktop"
  url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
  version "0.1.13"
  sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  license :cannot_represent
  revision 2

  livecheck do
    skip "ChatDock releases are maintained in the tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/chatdock-desktop-v0.1.13-r2"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "99487787d8f30e5fa729871746c3e978a80dbcd080a37301518c31d258e496d1"
  end

  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk-native" => :build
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

  resource "node-pty" do
    url "https://registry.npmjs.org/node-pty/-/node-pty-1.1.0.tgz"
    sha256 "c7517f19083ddcb05f276904680eb2b11a6b5ecab778b8e4e5685a6d645b3f60"
  end

  resource "node-addon-api" do
    url "https://registry.npmjs.org/node-addon-api/-/node-addon-api-7.1.1.tgz"
    sha256 "b10455d15a977c0cd17a1cb0eb679e03d939f8ef8d4302eb33e1f78dacc71f82"
  end

  RESOURCE_FILES = %w[
    Resources/chatdock-desktop/README.md
    Resources/chatdock-desktop/assets/icon.png
    Resources/chatdock-desktop/build.sh
    Resources/chatdock-desktop/compat/owl-codex-bridge.cjs
    Resources/chatdock-desktop/compat/owl-compat.cjs
    Resources/chatdock-desktop/compat/owl-host-shim.cjs
    Resources/chatdock-desktop/compat/owl-pty-host.cjs
    Resources/chatdock-desktop/compat/owl-pty-shim.cjs
    Resources/chatdock-desktop/compat/owl-share.cjs
    Resources/chatdock-desktop/compat/owl-sqlite-shim.cjs
    Resources/chatdock-desktop/compat/owl-utility-entry.cjs
    Resources/chatdock-desktop/desktop.cjs
    Resources/chatdock-desktop/import.cjs
    Resources/chatdock-desktop/index.html
    Resources/chatdock-desktop/main.cjs
    Resources/chatdock-desktop/personalize/prepare.cjs
    Resources/chatdock-desktop/package-lock.json
    Resources/chatdock-desktop/package.json
    Resources/chatdock-desktop/preload.cjs
    Resources/chatdock-desktop/probe.cjs
    Resources/chatdock-desktop/renderer.js
    Resources/chatdock-desktop/stage.py
    Resources/chatdock-desktop/vendor.json
    Resources/chatdock-desktop/test/import.test.cjs
    Resources/chatdock-desktop/test/personalize.test.cjs
  ].freeze

  def build_node_pty(sdk, output)
    (buildpath/"node-pty").mkpath
    resource("node-pty").stage do
      (buildpath/"node-pty").install Dir["*"]
    end
    (buildpath/"node-pty/node_modules/node-addon-api").mkpath
    resource("node-addon-api").stage do
      (buildpath/"node-pty/node_modules/node-addon-api").install Dir["*"]
    end
    # The node-gyp tarball has no bundled dependencies, so install the pinned
    # CLI into its own prefix instead of staging only the package source.
    system "npm", "install", "--prefix", (buildpath/"node-gyp").to_s,
           "--ignore-scripts", "--no-audit", "--no-fund", "node-gyp@12.4.0"

    ENV["CC_target"] = (sdk/"llvm/bin/aarch64-unknown-linux-ohos-clang").to_s
    ENV["CXX_target"] = (sdk/"llvm/bin/aarch64-unknown-linux-ohos-clang++").to_s
    ENV["LINK_target"] = (sdk/"llvm/bin/aarch64-unknown-linux-ohos-clang++").to_s
    ENV["AR_target"] = (sdk/"llvm/bin/llvm-ar").to_s
    ENV["PYTHON"] = (formula_opt_bin("python@3.15")/"python3.15").to_s
    cd buildpath/"node-pty" do
      system formula_opt_bin("node")/"node",
             buildpath/"node-gyp/node_modules/node-gyp/bin/node-gyp.js", "rebuild",
             "--nodedir=#{formula_opt_prefix("node")}", "--arch=arm64"
    end
    odie "node-pty did not build the OpenHarmony addon" unless output.exist?
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).file? }
    source = buildpath/"chatdock"
    cp_r tap_root/"Resources/chatdock-desktop", source

    node_pty = libexec/"node-pty"
    build_node_pty(formula_opt_prefix("ohos-sdk-native"), buildpath/"node-pty/build/Release/pty.node")
    node_pty.mkpath
    cp_r (buildpath/"node-pty").children, node_pty

    shell = [buildpath/"libelectron/ohos_hap", buildpath/"ohos_hap"].find(&:directory?)
    odie "Electron-OHOS template missing from staged source" unless shell
    clt = buildpath/"command-line-tools"
    archive = resource("command-line-tools")
    archive.fetch
    system "ohos-hap-clt", "stage", clt, archive.cached_download

    ENV["CODEX_IMPORT_LAB_CLI"] = (formula_opt_bin("codex")/"codex").to_s
    cd source do
      system "npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"
      system "bash", "build.sh", shell, clt
    end

    libexec.install source/"dist/codex-import-lab-unsigned.hap" => "chatdock-desktop-unsigned.hap"
    hap = libexec/"chatdock-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    manifest = module_json.fetch("app")
    odie "unexpected ChatDock version" if manifest.fetch("versionName") != version.to_s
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
      "schema_version"  => 1,
      "id"              => "social4hyq/core/chatdock-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/chatdock-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => manifest.fetch("bundleName"),
        "version_name" => manifest.fetch("versionName"),
        "version_code" => manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "signing_profile" => "chatdock-desktop-acl",
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
      "variants"        => {
        "default"     => "acl",
        "definitions" => {
          "acl" => { "module_overlay" => "module-acl.json", "sha256" => Digest::SHA256.file(overlay).hexdigest },
        },
      },
    }
    (descriptor_dir/"personalize").mkpath
    cp tap_root/"Resources/chatdock-desktop/personalize/prepare.cjs",
       descriptor_dir/"personalize/prepare.cjs"
    (descriptor_dir/"app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  test do
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"chatdock-desktop-unsigned.hap"
    assert_equal "social4hyq/core/chatdock-desktop", descriptor.fetch("id")
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.codeximportlab", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    entries = Utils.safe_popen_read("unzip", "-Z1", hap).lines.map(&:strip)
    assert_includes entries, "libs/arm64-v8a/libelectron.so"
    refute entries.any? { |entry| entry.end_with?(".asar", ".deb") }, "vendor payload in HAP"
    system "unzip", "-q", hap, "resources/resfile/resources/app/*"
    app = testpath/"resources/resfile/resources/app"
    assert_equal "ChatDock", JSON.parse((app/"package.json").read).fetch("productName")
    system "node", "--check", app/"desktop.cjs"

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    (app/"test").mkpath
    cp tap_root/"Resources/chatdock-desktop/test/import.test.cjs", app/"test/import.test.cjs"
    system "node", "--test", app/"test/import.test.cjs"

    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "CHATDOCK_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node",
             tap_root/"Resources/chatdock-desktop/test/personalize.test.cjs"
    end

    pty_probe = testpath/"pty-probe.cjs"
    pty_probe.write <<~JS
      const pty = require(#{(libexec/"node-pty").to_s.inspect});
      const child = pty.spawn("/bin/sh", ["-c", "echo pty-ok"], {});
      let out = "";
      child.onData((data) => { out += data; });
      child.onExit(() => {
        process.stdout.write(out);
        process.exit(out.includes("pty-ok") ? 0 : 1);
      });
      setTimeout(() => process.exit(2), 15000);
    JS
    assert_match "pty-ok", shell_output("#{formula_opt_bin("node")}/node #{pty_probe}")
  end
end
