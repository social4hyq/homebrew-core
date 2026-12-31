class ClaudeCodeDesktop < Formula
  desc "Hybrora CC compatibility shell for user-imported Claude Desktop"
  homepage "https://code.claude.com/docs/en/desktop-linux"
  url "https://downloads.claude.ai/claude-desktop/apt/stable/pool/main/c/claude-desktop/claude-desktop_20.10192.1_arm64.deb"
  version "20.10192.1"
  sha256 "742553fe4c8b27408a54ab02e5e0366e8a3e135188966396da9e48cf98f4273e"
  license :cannot_represent # Anthropic Legal Agreements (Commercial ToS)
  revision 2
  livecheck do
    url "https://downloads.claude.ai/claude-desktop/apt/stable/dists/stable/main/binary-arm64/Packages"
    regex(%r{^Filename: pool/main/c/claude-desktop/claude-desktop_(\d+(?:\.\d+)+)_arm64\.deb$}i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/claude-code-desktop-v20.10192.1-r2"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "bbc22cbc5fd1887fe2d2392d9b7bd8eb3e0b477a6006d5e0eafc7dafb9608dd2"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-compat-shim" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-selfsign" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]

  VERSION_PINS = %w[
    Resources/claude-code-desktop/app/vendor.json
  ].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/claude-code-desktop/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
      directory "libelectron/ohos_hap"
    end
  end

  # windowStageClose hides the ability and returns true, which tells the system
  # not to close the window, so the app stays resident behind the official app's
  # own tray. Returning false lets the system close the window right after the
  # hide: the ability's session is destroyed and the whole app ends, which is
  # what the X button did. The close-handler test executes these lines.
  CLOSE_HANDLER = [
    "    super.onWindowStageCreate(windowStage);",
    "    try {",
    "      windowStage.on('windowStageClose', () => {",
    "        if (CheckEmptyUtils.isEmpty(this.xcomponentId)) {",
    "          return false;",
    "        }",
    "        const widgetId = Number(this.xcomponentId.substring(ConfigData.WINDOW_PREFIX.length));",
    "        Inject.getOrCreate(AppWindowAdapter).hideWindow(widgetId);",
    "        return true;",
    "      });",
    "    } catch (exception) {",
    "      LogUtil.error(TAG, 'Failed to register window close handler: ' + JSON.stringify(exception));",
    "    }",
    "",
  ].join("\n").freeze

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/claude-code-desktop/app-package.json
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/_shared/embed-hap-files.py
    Resources/_shared/hybrora-import/import-preload.cjs
    Resources/_shared/hybrora-import/import.css
    Resources/_shared/system-theme/system-theme.cjs
    Resources/_shared/system-theme/system-theme.test.cjs
    Resources/claude-code-desktop/README.md
    Resources/claude-code-desktop/assets/icon.png
    Resources/claude-code-desktop/ohos/EntryAbility.ets
    Resources/claude-code-desktop/ohos/PermissionGuide.ets
    Resources/claude-code-desktop/personalize/prepare.cjs
    Resources/claude-code-desktop/app/claude-bootstrap.cjs
    Resources/claude-code-desktop/app/claude-host-config.cjs
    Resources/claude-code-desktop/app/claude-asar-patch.cjs
    Resources/claude-code-desktop/app/claude-import.cjs
    Resources/claude-code-desktop/app/package.json
    Resources/claude-code-desktop/app/package-lock.json
    Resources/claude-code-desktop/app/claude-google-auth.cjs
    Resources/claude-code-desktop/app/claude-desktop-signin.cjs
    Resources/claude-code-desktop/app/claude-code-platform-patch.cjs
    Resources/claude-code-desktop/app/claude-launch-bridge.cjs
    Resources/claude-code-desktop/app/claude-ohos-config.cjs
    Resources/claude-code-desktop/app/import-renderer.js
    Resources/claude-code-desktop/app/import.html
    Resources/claude-code-desktop/app/shell.cjs
    Resources/claude-code-desktop/app/vendor.json
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/claude-code-desktop/tests/claude-bootstrap.test.cjs
    Resources/claude-code-desktop/tests/close-handler.test.cjs
    Resources/claude-code-desktop/tests/claude-code-platform-patch.test.cjs
    Resources/claude-code-desktop/tests/claude-desktop-signin.test.cjs
    Resources/claude-code-desktop/tests/claude-google-auth.test.cjs
    Resources/claude-code-desktop/tests/claude-launch-bridge.test.cjs
    Resources/claude-code-desktop/tests/claude-ohos-config.test.cjs
  ].freeze

  def patch
    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/claude-code-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    shell = buildpath/"libelectron/ohos_hap"
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/system-theme/electron-system-theme.patch"

    inreplace shell/"AppScope/app.json5", '"com.huawei.ohos_electron"', '"com.social4hyq.hybrora.cc"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # 18.57950.2 overflowed %04d into 1857950000; offset from 1_860_000_000 stays
    # monotonic above it while fitting under INT32_MAX for hundreds of majors.
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier builds of the same upstream version.
    version_code = 1_860_000_000 + ((major - 19) * 1_000_000) + (minor * 10) + patch + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    module_file = shell/"electron/src/main/module.json5"
    inreplace module_file, '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'
    # A third-party browser must be able to route the claude:// OAuth callback
    # back to this app. The template's second skill declares the custom scheme
    # without the browsable entity, so aa/browser launches of claude:// never
    # reach onNewWant (only explicit aa start -U did). Add the entity.
    old_scheme_skill = [
      "          {",
      '            "actions": [',
      '              "ohos.want.action.viewData"',
      "            ],",
      '            "uris": [',
      "              {",
      '                "scheme": "link"',
      "              }",
      "            ]",
      "          }",
    ].join("\n")
    new_scheme_skill = [
      "          {",
      '            "entities": [',
      '              "entity.system.browsable"',
      "            ],",
      '            "actions": [',
      '              "ohos.want.action.viewData"',
      "            ],",
      '            "uris": [',
      "              {",
      '                "scheme": "claude"',
      "              }",
      "            ]",
      "          }",
    ].join("\n")
    inreplace module_file, old_scheme_skill, new_scheme_skill

    # Guide a Developer ID sideload install to grant full-disk file access
    # before Electron starts; debug ACL HAPs start directly.
    cp res/"ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    cp res/"ohos/PermissionGuide.ets",
       shell/"electron/src/main/ets/pages/PermissionGuide.ets"
    pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    pages = JSON.parse(pages_file.read)
    unless pages.fetch("src").include?("pages/PermissionGuide")
      pages.fetch("src") << "pages/PermissionGuide"
    end
    rm pages_file
    pages_file.write JSON.pretty_generate(pages) + "\n"

    # Base HAP permissions serve Developer ID sideload .app installs, which
    # cannot use debug-profile READ_WRITE_USER_FILE ACLs. Debug ACL installs
    # get READ_WRITE_USER_FILE through the module overlay generated below.
    microphone = '{ "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": ' \
                 '{ "abilities": ["EntryAbility"], "when": "inuse" } }'
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      #{microphone},
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json") +
     shell.glob("web_engine/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      entries.each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "Hybrora CC"
        when "reason_full_disk"
          entry["value"] = "Hybrora CC 需要访问本机用户目录以读取导入的 Claude 组件并启动内置 CLI"
        end
      end
      if file.to_s.include?("/web_engine/") &&
         entries.none? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "Hybrora CC 需要访问本机用户目录以读取导入的 Claude 组件并启动内置 CLI",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end
    %w[app_icon.png icon.png].each do |name|
      cp res/"assets/icon.png", shell/"AppScope/resources/base/media"/name
    end

    # windowStageClose hides the ability and returns true, which tells the system
    # not to close the window, so the app stays resident behind the official
    # app's own tray (its close handler hides the main window while the tray is
    # enabled). Returning false lets the system close the window right after the
    # hide: the ability's session is destroyed and the whole app ends, which is
    # what the X button did.
    inreplace shell/"web_engine/src/main/ets/ability/WebAbility.ets",
              "    super.onWindowStageCreate(windowStage);\n", CLOSE_HANDLER

    # Diagnostic-only: expose the OS HTTP proxy to the Electron main process so
    # a startup probe can persist it for host-side verification. inreplace is
    # string-based, avoiding line-number conflicts with the launch-bridge patch
    # that also edits this file.
    proxy_probe_ets = <<~ETS
      import connection from '@ohos.net.connection';

      let systemProxyProbeResult: string = 'pending';

      function probeSystemProxy(): void {
        systemProxyProbeResult = 'pending';
        connection.getDefaultHttpProxy().then((proxy) => {
          systemProxyProbeResult = proxy.host ? `${proxy.host}:${proxy.port}` : 'none';
        }).catch((error: Error) => {
          systemProxyProbeResult = `error:${error.message}`;
        });
      }

      function getSystemProxyProbeResult(): string {
        return systemProxyProbeResult;
      }

      // Apply the OS-configured HTTP proxy to this application. setAppHttpProxy
      // routes all of the app's WebEngine and socket traffic through the proxy,
      // independent of Electron's own (unsupported) proxy APIs on OHOS.
      function applySystemProxy(): void {
        connection.getDefaultHttpProxy().then((proxy) => {
          if (proxy && proxy.host && proxy.port > 0) {
            connection.setAppHttpProxy(proxy);
          }
        }).catch((error: Error) => {
          systemProxyProbeResult = `apply-error:${error.message}`;
        });
      }

    ETS
    ets_bind = shell/"web_engine/src/main/ets/jsbindings/EtsBridgeAdapterBind.ets"
    ets_import = "import lazy { EtsBridgeAdapter } from \"../adapter/EtsBridgeAdapter\";\n"
    inreplace ets_bind, ets_import, ets_import + proxy_probe_ets, audit_result: false
    proxy_probe_bindings = <<~ETS
      JsBindingUtils.bindFunction("EtsBridge.ProbeSystemProxy", probeSystemProxy);
      JsBindingUtils.bindFunction("EtsBridge.GetSystemProxyProbeResult", getSystemProxyProbeResult);
      JsBindingUtils.bindFunction("EtsBridge.ApplySystemProxy", applySystemProxy);
    ETS
    inreplace ets_bind, "  static bind() {\n", "  static bind() {\n#{proxy_probe_bindings}", audit_result: false

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    RESOURCE_FILES.grep(%r{/app/}).each { |file| cp tap_root/file, app/File.basename(file) }
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", app
    cp tap_root/"Resources/_shared/hybrora-import/import.css", app
    cp tap_root/"Resources/_shared/hybrora-import/import-preload.cjs", app
    # In-app importers run with Electron's Node and these JavaScript modules.
    app_deps = buildpath/"claude-app-deps"
    app_deps.mkpath
    cp res/"app/package.json", app_deps/"package.json"
    cp res/"app/package-lock.json", app_deps/"package-lock.json"
    cd app_deps do
      system "npm", "ci", "--ignore-scripts", "--no-audit", "--no-fund"
    end
    Dir.glob((app_deps/"node_modules/**/.bin").to_s, File::FNM_DOTMATCH).each { |dir| rm_r dir }
    cp_r app_deps/"node_modules", app/"node_modules"

    # The proprietary CLT is supplied by the CI image, not distributed by the tap.
    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # ohpm and ohos_packing_tool need the staged SDK libraries on the search
    # path; the hvigor wrapper extends this same value for the assemble step.
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    # The hvigor wrapper patches OHOS Node detection and HiLog logging that
    # were previously baked into the private image.
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    system "patch", "--fuzz=0", "-p1", "-d", shell.to_s,
           "-i", (tap_root/"Resources/_shared/unified-chrome/unified-titlebar.patch").to_s

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    shell_hap = shell/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    encrypted_hap = buildpath/"electron-default-cookie-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/hap-app/enable-cookie-encryption.py", shell_hap, encrypted_hap

    # Ship the CLI signing tool and compat preload library with the HAP so the
    # in-app importer never calls a Homebrew installation on the device.
    embed_spec = buildpath/"claude-embed.json"
    embed_spec.write JSON.pretty_generate(
      "files" => [
        { "source" => (formula_opt_bin("ohos-selfsign")/"selfsign").to_s,
          "target" => "libs/arm64-v8a/selfsign.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_prefix("ohos-compat-shim")/"lib/libohos_compat.so").to_s,
          "target" => "libs/arm64-v8a/libohos_compat.so", "mode" => 0644 },
      ],
    )
    embedded_hap = buildpath/"claude-code-desktop-embedded-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/embed-hap-files.py",
           encrypted_hap, embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "claude-code-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v6/embed-unified-chrome.py").to_s,
           (libexec/"claude-code-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "claude-code-desktop"

    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    pkgshare.mkpath
    module_json = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", libexec/"claude-code-desktop-unsigned.hap", "module.json"),
    )
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install claude-code-desktop`. The upstream CLI stays independent.
    (pkgshare/"ohos").mkpath
    hap = libexec/"claude-code-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "claude-code-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/claude-code-desktop",
      "signing_profile" => "hybrora-cc",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/claude-code-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
      "migration"       => {
        "mode"                 => "guided",
        "legacy_bundle_ids"    => ["com.social4hyq.claudecode", "com.social4hyq.hybrora.a1",
                                   "com.social4hyq.hybrora.forcc"],
        "preserve_legacy_data" => true,
        "reimport_vendor"      => true,
      },
      "variants"        => {
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => { "module_overlay" => "module-acl.json",
                       "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
        },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    cp tap_root/"Resources/claude-code-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install claude-code-desktop --ensure-acl

      On first launch of a sideloaded Developer ID .app, allow full-disk file
      access in System Settings, then return to Hybrora CC.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"claude-code-app"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/claude-code-desktop", descriptor["id"]
    assert_equal "hybrora-cc", descriptor["signing_profile"]
    hap = libexec/"claude-code-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v6"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.hybrora.cc", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
    assert_equal "guided", descriptor.dig("migration", "mode")
    assert_equal ["com.social4hyq.claudecode", "com.social4hyq.hybrora.a1",
                  "com.social4hyq.hybrora.forcc"],
                 descriptor.dig("migration", "legacy_bundle_ids")
    assert_equal true, descriptor.dig("migration", "preserve_legacy_data")
    assert_equal true, descriptor.dig("migration", "reimport_vendor")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    test_sources = testpath/"claude-code-desktop-tests"
    test_sources.mkpath
    RESOURCE_FILES.grep(%r{/app/|/tests/}).each do |file|
      cp tap_root/file, test_sources/File.basename(file)
    end
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", test_sources
    cp tap_root/"Resources/_shared/hybrora-import/import.css", test_sources
    cp tap_root/"Resources/_shared/hybrora-import/import-preload.cjs", test_sources
    cp tap_root/"Resources/_shared/system-theme/system-theme.test.cjs", test_sources
    # The close handler test executes the block the formula injects into
    # WebAbility.ets; the staged ArkTS only exists inside the HAP.
    (test_sources/"close-handler.ets").write CLOSE_HANDLER
    with_env("CLAUDE_CLOSE_HANDLER" => (test_sources/"close-handler.ets").to_s) do
      system "node", "--test", *test_sources.glob("*.test.cjs")
    end
    system "node", "--check", tap_root/"Resources/claude-code-desktop/personalize/prepare.cjs"
    system "node", "--check", tap_root/"Resources/claude-code-desktop/app/claude-import.cjs"
    system "node", "--check", tap_root/"Resources/claude-code-desktop/app/claude-asar-patch.cjs"

    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/system-theme.cjs"
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.hybrora.cc", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # 18.57950.2 overflowed %04d into 1857950000; offset from 1_860_000_000 stays
    # monotonic above it while fitting under INT32_MAX for hundreds of majors.
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier builds of the same upstream version.
    version_code = 1_860_000_000 + ((major - 19) * 1_000_000) + (minor * 10) + patch + 3
    assert_equal version_code, module_json.dig("app", "versionCode")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 1_860_000_000
    permissions = module_json.dig("module", "requestPermissions").map { |entry| entry.fetch("name") }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], permissions.sort
    full_disk_permission = module_json.dig("module", "requestPermissions").find do |entry|
      entry["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |entry| entry.fetch("name") }
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.MICROPHONE
                    ohos.permission.READ_PASTEBOARD ohos.permission.READ_WRITE_USER_FILE
                    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
                    ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].sort, acl_permissions.sort
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    package_spec = JSON.parse((tap_root/"Resources/claude-code-desktop/app-package.json").read)
    assert_equal "libexec/claude-code-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort
    assert_equal true, module_json.dig("module", "extractNativeLibs")
    executable_paths = module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    assert_includes executable_paths, "libs/arm64-v8a/selfsign.bin"

    resource_strings = shell_output("unzip -p #{hap} resources.index | strings")
    assert_match "Hybrora CC", resource_strings
    refute_match "Claude Code", resource_strings
    refute_match "Claude PoC", resource_strings
    system "unzip", "-q", hap, "resources/resfile/resources/app/import.html"
    importer = (testpath/"resources/resfile/resources/app/import.html").read
    assert_match "Hybrora CC", importer
    assert_match "独立第三方兼容工具", importer
    icon = testpath/"hybrora-a1-icon.png"
    icon.write Utils.safe_popen_read("unzip", "-p", hap, "resources/base/media/app_icon.png")
    assert_equal "e766c2f9a9e51fc628e973377dfc1ccefeb612717716a3d7c37541bed9d26bb4",
                 Digest::SHA256.file(icon).hexdigest

    listing = shell_output("unzip -l #{hap}")
    assert_includes listing, "resources/resfile/resources/app/claude-import.cjs"
    assert_includes listing, "resources/resfile/resources/app/claude-asar-patch.cjs"
    assert_includes listing, "resources/resfile/resources/app/node_modules/tar-stream/package.json"
    assert_includes listing, "libs/arm64-v8a/selfsign.bin"
    assert_includes listing, "libs/arm64-v8a/libohos_compat.so"
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "claudePermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    refute_match(/import-local\.py|import-cli\.py/, listing)
    assert_match "import.html", listing
    refute_match(%r{\.asar(?:\s|/)|\.deb\s}, listing)
    refute_match "claude-host-config.json", listing
    refute_match "claude-code-probe.bin", listing
    system "unzip", "-tq", hap, "module.json"
  end
end
