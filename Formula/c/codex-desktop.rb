class CodexDesktop < Formula
  desc "Hybrora GPT compatibility shell for user-imported ChatGPT Desktop"
  homepage "https://learn.chatgpt.com/docs/linux/linux-app"
  url "https://persistent.oaistatic.com/codex-app-prod/linux/deb/pool/main/c/chatgpt/chatgpt_26.1218.102019_arm64.deb"
  version "26.1218.102019"
  sha256 "d4ff99652f15abe1568dbf296e83f65ed5098fdb70950005725a44de2df73965"
  license :cannot_represent # OpenAI service and software terms

  revision 12
  livecheck do
    url "https://persistent.oaistatic.com/codex-app-prod/linux/deb/dists/stable/main/binary-arm64/Packages"
    regex(%r{^Filename: pool/main/c/chatgpt/chatgpt_(\d+(?:\.\d+)+)_arm64\.deb$}i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/codex-desktop-v26.1218.102019-r12"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "21d52c0c7d3ce69df478a3e99b09203c41cb611910749bb026157e5176cf3c70"
  end

  depends_on "bzip2" => :build
  depends_on "codex" => :build
  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk-native" => :build
  depends_on "ohos-selfsign" => :build
  depends_on "openssl@3" => :build
  depends_on "patchelf" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "xz" => :test

  VERSION_PINS = %w[
    Resources/codex-desktop/package.json
    Resources/codex-desktop/vendor.json
  ].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The vendor terminal uses node-pty, which ships no OpenHarmony prebuild.
  # Build the same pinned module against the host Node used by the shims.
  resource "node-pty" do
    url "https://registry.npmjs.org/node-pty/-/node-pty-1.1.0.tgz"
    sha256 "c7517f19083ddcb05f276904680eb2b11a6b5ecab778b8e4e5685a6d645b3f60"
  end

  resource "node-addon-api" do
    url "https://registry.npmjs.org/node-addon-api/-/node-addon-api-7.1.1.tgz"
    sha256 "b10455d15a977c0cd17a1cb0eb679e03d939f8ef8d4302eb33e1f78dacc71f82"
  end

  RESOURCE_FILES = %w[
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/spawn-env/v1/spawn-env.cjs
    Resources/_shared/embed-hap-files.py
    Resources/_shared/system-theme/system-theme.cjs
    Resources/_shared/system-theme/system-theme.test.cjs
    Resources/_shared/window-chrome/window-chrome-main.cjs
    Resources/_shared/window-chrome/window-chrome-preload.cjs
    Resources/_shared/window-chrome/window-chrome.test.cjs
    Resources/_shared/hap-app/window-tray.cjs
    Resources/_shared/hap-app/window-tray.test.cjs
    Resources/codex-desktop/README.md
    Resources/codex-desktop/app-package.json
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
    Resources/codex-desktop/ohos/EntryAbility.ets
    Resources/codex-desktop/ohos/PermissionGuide.ets
    Resources/codex-desktop/runtime-paths.cjs
    Resources/codex-desktop/package-lock.json
    Resources/codex-desktop/package.json
    Resources/codex-desktop/preload.cjs
    Resources/codex-desktop/renderer.js
    Resources/codex-desktop/stage.py
    Resources/codex-desktop/vendor.json
    Resources/codex-desktop/test/desktop-quit.test.cjs
    Resources/codex-desktop/test/import.test.cjs
    Resources/codex-desktop/test/sideload.test.cjs
    Resources/codex-desktop/test/system-proxy.test.cjs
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
    # The node-gyp tarball has no bundled dependencies (env-paths, glob, ...),
    # so install the pinned CLI into its own prefix instead of staging only the
    # package source.
    (buildpath/"node-gyp").mkpath
    cd buildpath/"node-gyp" do
      system "npm", "install", *std_npm_args(prefix: false), "node-gyp@12.4.0"
    end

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
    source = buildpath/"chatgpt"
    cp_r tap_root/"Resources/codex-desktop", source
    inreplace source/"index.html", "__VENDOR_VERSION__", version.to_s
    %w[window-tray.cjs].each do |name|
      cp tap_root/"Resources/_shared/hap-app"/name, source
    end
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", source
    cp tap_root/"Resources/_shared/window-chrome/window-chrome-main.cjs", source
    cp tap_root/"Resources/_shared/window-chrome/window-chrome-preload.cjs", source
    cp tap_root/"Resources/_shared/spawn-env/v1/spawn-env.cjs", source/"spawn-env.cjs"

    node_pty = libexec/"node-pty"
    build_node_pty(formula_opt_prefix("ohos-sdk-native"), buildpath/"node-pty/build/Release/pty.node")
    node_pty.mkpath
    cp_r (buildpath/"node-pty").children, node_pty

    # Keep a stripped, self-signed copy of Codex for the DeveloperID app
    # artifact. Homebrew signs keg ELF files only after install, so sign the
    # copies that are embedded into the HAP here.
    system formula_opt_prefix("ohos-sdk-native")/"llvm/bin/llvm-strip", "--strip-debug",
           "-o", libexec/"codex-embedded", formula_opt_bin("codex")/"codex"
    # Resolve libssl/libcrypto/libbz2 from the embedded HAP libs, never from
    # the build machine's Homebrew Cellar paths.
    embed_libs = buildpath/"codex-embed-libs"
    embed_libs.mkpath
    cp formula_opt_prefix("openssl@3")/"lib/libssl.so.3", embed_libs/"libssl.so.3"
    cp formula_opt_prefix("openssl@3")/"lib/libcrypto.so.3", embed_libs/"libcrypto.so.3"
    cp formula_opt_prefix("bzip2")/"lib/libbz2.so.1.0", embed_libs/"libbz2.so.1.0"
    patchelf = formula_opt_bin("patchelf")/"patchelf"
    embedded_elfs = [
      libexec/"codex-embedded",
      embed_libs/"libssl.so.3",
      embed_libs/"libcrypto.so.3",
      embed_libs/"libbz2.so.1.0",
    ]
    embedded_elfs.each { |file| system patchelf, "--set-rpath", "$ORIGIN", file }
    signer = formula_opt_bin("ohos-selfsign")/"selfsign"
    (embedded_elfs + [node_pty/"build/Release/pty.node"]).each do |file|
      system signer, "--force", file
    end

    shell = buildpath/"libelectron/ohos_hap"

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/system-theme/electron-system-theme.patch"
    # Apply the OHOS system proxy to WebEngine and expose it to the Codex CLI.
    proxy_ets = <<~ETS
      import connection from '@ohos.net.connection';

      let systemProxyResult: string = '';
      let readingSystemProxy: boolean = false;

      function readSystemProxy(): string {
        if (!readingSystemProxy) {
          readingSystemProxy = true;
          connection.getDefaultHttpProxy().then((proxy) => {
            if (!proxy || !proxy.host || proxy.port <= 0) {
              systemProxyResult = 'null';
              return;
            }
            const exclusions = proxy.exclusionList ?? [];
            if (exclusions.length === 1 && exclusions[0] === '*') {
              systemProxyResult = 'null';
              return;
            }
            const settings: connection.HttpProxy = {
              host: proxy.host,
              port: proxy.port,
              username: proxy.username,
              password: proxy.password,
              exclusionList: exclusions.filter((host: string) => host !== '*').concat(['localhost', '127.0.0.1', '::1'])
            };
            systemProxyResult = JSON.stringify(settings);
            connection.setAppHttpProxy(settings);
          }).catch(() => {
            if (systemProxyResult === '') {
              systemProxyResult = 'null';
            }
          });
        }
        return systemProxyResult;
      }

    ETS
    ets_bind = shell/"web_engine/src/main/ets/jsbindings/EtsBridgeAdapterBind.ets"
    ets_import = "import lazy { EtsBridgeAdapter } from '../adapter/EtsBridgeAdapter';\n"
    inreplace ets_bind, ets_import, ets_import + proxy_ets
    proxy_binding = <<~ETS
      JsBindingUtils.bindFunction("EtsBridge.ReadCodexSystemProxy", readSystemProxy);
    ETS
    inreplace ets_bind, "  static bind() {\n", "  static bind() {\n#{proxy_binding}"
    odie "Electron-OHOS template missing from staged source" unless shell.directory?
    clt = buildpath/"command-line-tools"
    archive = resource("command-line-tools")
    archive.fetch
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    system hap_clt.to_s, "stage", clt, archive.cached_download

    ENV["CODEX_DESKTOP_COMPAT_DIR"] = (source/"app").to_s
    cd source do
      system "npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"
      system "bash", "build.sh", shell, clt
    end

    # Ship the runtime with the HAP so installed apps do not need Homebrew's
    # codex, node, OpenSSL or bzip2 on the device.
    embed_spec = buildpath/"codex-embed.json"
    embed_spec.write JSON.pretty_generate(
      "files" => [
        { "source" => (libexec/"codex-embedded").to_s, "target" => "libs/arm64-v8a/codex.bin",
          "mode" => 0755, "stored" => true, "executable" => true },
        { "source" => (formula_opt_bin("node")/"node").to_s, "target" => "libs/arm64-v8a/node.bin",
          "mode" => 0755, "stored" => true, "executable" => true },
        { "source" => (embed_libs/"libssl.so.3").to_s,
          "target" => "libs/arm64-v8a/libssl.so.3", "mode" => 0644, "soname" => "libssl.so.3" },
        { "source" => (embed_libs/"libcrypto.so.3").to_s,
          "target" => "libs/arm64-v8a/libcrypto.so.3", "mode" => 0644, "soname" => "libcrypto.so.3" },
        { "source" => (embed_libs/"libbz2.so.1.0").to_s,
          "target" => "libs/arm64-v8a/libbz2.so.1.0", "mode" => 0644, "soname" => "libbz2.so.1.0" },
      ],
      "trees" => [
        { "source" => (libexec/"node-pty").to_s,
          "target" => "resources/resfile/resources/app/embedded-node-pty", "mode" => 0644 },
      ],
    )
    embedded_hap = buildpath/"codex-desktop-embedded-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/embed-hap-files.py",
           source/"dist/codex-desktop-unsigned.hap", embedded_hap, "--spec", embed_spec,
           "--readelf", formula_opt_prefix("ohos-sdk-native")/"llvm/bin/llvm-readelf"

    libexec.install embedded_hap => "codex-desktop-unsigned.hap"
    hap = libexec/"codex-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    manifest = module_json.fetch("app")
    odie "unexpected ChatGPT version" if manifest.fetch("versionName") != version.to_s
    requested = module_json.fetch("module").fetch("requestPermissions")
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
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
      "id"              => "social4hyq/core/codex-desktop",
      "signing_profile" => "hybrora-gpt",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/codex-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => "com.social4hyq.hybrora.gpt",
        "version_name" => manifest.fetch("versionName"),
        "version_code" => manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "migration"       => {
        "mode"                 => "guided",
        "legacy_bundle_ids"    => ["com.social4hyq.chatgpt", "com.social4hyq.hybrora.a2",
                                   "com.social4hyq.hybrora.forgpt"],
        "preserve_legacy_data" => true,
        "reimport_vendor"      => true,
      },
      "variants"        => {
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

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install codex-desktop --ensure-acl

      On first launch of a sideloaded Developer ID .app, allow full-disk file
      access in System Settings, then return to Hybrora GPT.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"codex-desktop-unsigned.hap"
    app_pkg_json = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "main.cjs", app_pkg_json.fetch("main")
    refute_includes app_pkg_json.fetch("main"), "unified-chrome"
    assert_equal 1, descriptor.fetch("schema_version")
    assert_equal "social4hyq/core/codex-desktop", descriptor.fetch("id")
    assert_equal "hybrora-gpt", descriptor.fetch("signing_profile")
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.hybrora.gpt", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    major, minor, build = version.to_s.split(".").map(&:to_i)
    code = (major * 10_000_000) + (minor * 1_000) + (build / 1_000) + 4
    assert_operator code, :<=, (2**31) - 1
    assert_equal code, descriptor.dig("artifact", "version_code")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal %w[basic acl], descriptor.dig("variants", "definitions").keys
    assert_equal Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_nil descriptor["personalization"]
    assert_equal "guided", descriptor.dig("migration", "mode")
    assert_equal ["com.social4hyq.chatgpt", "com.social4hyq.hybrora.a2",
                  "com.social4hyq.hybrora.forgpt"],
                 descriptor.dig("migration", "legacy_bundle_ids")
    assert_equal true, descriptor.dig("migration", "preserve_legacy_data")
    assert_equal true, descriptor.dig("migration", "reimport_vendor")

    pins = JSON.parse((tap_root/"Resources/codex-desktop/vendor.json").read)
    assert_equal [version.to_s], pins.map { |pin| pin.fetch("version") }.uniq.sort
    pin = pins.first
    assert_equal stable.url, pin.fetch("url")
    assert_equal stable.checksum, pin.fetch("sha256")
    entries = Utils.safe_popen_read("unzip", "-Z1", hap).lines.map(&:strip)
    assert_includes entries, "libs/arm64-v8a/libelectron.so"
    %w[codex.bin node.bin libssl.so.3 libcrypto.so.3 libbz2.so.1.0].each do |name|
      assert_includes entries, "libs/arm64-v8a/#{name}"
    end
    assert_includes entries, "resources/resfile/resources/app/embedded-node-pty/build/Release/pty.node"
    embedded_module = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    assert_equal true, embedded_module.dig("module", "extractNativeLibs")
    permissions = embedded_module.dig("module", "requestPermissions")
    permission_names = permissions.map { |permission| permission.fetch("name") }
    %w[ohos.permission.INTERNET ohos.permission.GET_NETWORK_INFO
       ohos.permission.CUSTOM_SANDBOX ohos.permission.ACCESS_USER_FULL_DISK].each do |name|
      assert_includes permission_names, name
    end
    full_disk = permissions.find { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    assert_equal "$string:reason_full_disk", full_disk["reason"]
    assert_equal ["EntryAbility"], full_disk.dig("usedScene", "abilities")
    acl_module = JSON.parse((pkgshare/"ohos/module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      assert_includes acl_permissions, name
    end
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "codexPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    executable_paths = embedded_module.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    assert_includes executable_paths, "libs/arm64-v8a/codex.bin"
    assert_includes executable_paths, "libs/arm64-v8a/node.bin"
    refute entries.any? { |entry| entry.end_with?(".asar", ".deb") }, "vendor payload in HAP"
    system "unzip", "-q", hap, "resources/resfile/resources/app/*"
    app = testpath/"resources/resfile/resources/app"
    package = JSON.parse((app/"package.json").read)
    assert_equal "Hybrora GPT", package.fetch("productName")
    assert_equal version.to_s, package.fetch("version")
    package_spec = JSON.parse((tap_root/"Resources/codex-desktop/app-package.json").read)
    assert_equal "libexec/codex-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 package_spec.fetch("sideload_permissions").sort
    system "node", "--check", app/"desktop.cjs"
    system "node", "--check", app/"runtime-paths.cjs"
    system "node", "--check", app/"system-theme.cjs"
    system "node", "--check", app/"window-chrome-main.cjs"
    system "node", "--check", app/"window-chrome-preload.cjs"
    system "node", "--check", app/"compat/window-chrome-main.cjs"
    system "node", "--check", app/"compat/window-chrome-preload.cjs"
    importer = (app/"index.html").read
    assert_match "Hybrora GPT", importer
    assert_match "独立第三方兼容工具", importer
    assert_equal "3f162205b55114e13a05a4ba720a0d5b547fc0d826179fba2b410b7ca0ed0581",
                 Digest::SHA256.file(app/"app-icon.png").hexdigest
    system "node", tap_root/"Resources/_shared/hap-app/window-tray.test.cjs", app/"window-tray.cjs"

    (app/"test").mkpath
    cp tap_root/"Resources/codex-desktop/test/import.test.cjs", app/"test/import.test.cjs"
    system "node", "--test", app/"test/import.test.cjs"
    cp tap_root/"Resources/codex-desktop/test/system-proxy.test.cjs", app/"test/system-proxy.test.cjs"
    system "node", "--test", app/"test/system-proxy.test.cjs"
    system "node", "--test", tap_root/"Resources/codex-desktop/test/sideload.test.cjs"
    system "node", "--test", tap_root/"Resources/codex-desktop/test/desktop-quit.test.cjs"
    cp tap_root/"Resources/_shared/system-theme/system-theme.test.cjs", app/"system-theme.test.cjs"
    system "node", "--test", app/"system-theme.test.cjs"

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
