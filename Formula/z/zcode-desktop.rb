class ZcodeDesktop < Formula
  desc "Desktop shell for the ZCode agent (Electron window on a local zcode --web)"
  homepage "https://zcode.z.ai"
  # Same upstream pin as `zcode`: the shell only provides the window, the
  # workbench comes from the installed CLI.
  url "https://github.com/zai-org/ZCode.git",
      revision: "82a618d43999f50b22115cfba5d602ec2c6b9e8b"
  version "4.2.0"
  # Tap-authored shell scripts (MIT) on the CPF-Electron runtime (mixed
  # MIT/BSD/LGPL).
  license :cannot_represent
  revision 16

  livecheck do
    url "https://raw.githubusercontent.com/zai-org/ZCode/main/package.json"
    strategy :json do |json|
      json["version"]
    end
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/zcode-desktop-v4.2.0-r20"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "dc54fa6e4cc5df63f088516044e7bd0af949cb63842bbf89a77c7e823c2d037f"
  end

  depends_on "bun" => :build
  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zcode" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/web-shell/tray.cjs
    Resources/_shared/waiting-page/render-waiting.cjs
    Resources/_shared/waiting-page/waiting.html.in
    Resources/zcode-desktop/app-package.json
    Resources/zcode-desktop/app/active-sessions.cjs
    Resources/zcode-desktop/app/config.json
    Resources/zcode-desktop/app/lifecycle.cjs
    Resources/zcode-desktop/app/main.cjs
    Resources/zcode-desktop/app/startup.cjs
    Resources/zcode-desktop/personalize/prepare.cjs
    Resources/zcode-desktop/scripts/zcode-serve
    Resources/zcode-desktop/app/package.json
    Resources/zcode-desktop/app/server-auth.cjs
    Resources/zcode-desktop/app/waiting.json
    Resources/zcode-desktop/assets/icon.png
    Resources/zcode-desktop/assets/tray-icon.png
    Resources/zcode-desktop/ohos/EntryAbility.ets
    Resources/zcode-desktop/ohos/PermissionGuide.ets
    Resources/zcode-desktop/tests/active-sessions.test.cjs
    Resources/zcode-desktop/tests/close-handler.test.cjs
    Resources/zcode-desktop/tests/embedded-startup.test.cjs
    Resources/zcode-desktop/tests/lifecycle.test.cjs
    Resources/zcode-desktop/tests/quit-cleanup.test.cjs
    Resources/zcode-desktop/tests/server-auth.test.cjs
    Resources/zcode-desktop/tests/sideload.test.cjs
    Resources/zcode-desktop/tests/tray.test.cjs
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

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/zcode-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[main.cjs active-sessions.cjs lifecycle.cjs server-auth.cjs startup.cjs package.json config.json].each do |name|
      cp res/"app"/name, app/name
    end
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    cp tap_root/"Resources/_shared/web-shell/tray.cjs", app
    system "node", tap_root/"Resources/_shared/waiting-page/render-waiting.cjs",
           tap_root/"Resources/_shared/waiting-page/waiting.html.in",
           res/"app/waiting.json", app/"waiting.html"

    cp res/"assets/icon.png", app/"app-icon.png"
    cp res/"assets/tray-icon.png", app/"tray-icon.png"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.zcode"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier HAP and .app builds of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp res/"assets/icon.png", shell/"AppScope/resources/base/media"/name
    end
    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "ZCode"
        end
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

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
    shell.glob("web_engine/src/main/resources/*/element/string.json").each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      unless entries.any? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "ZCode 需要访问本机用户目录以启动 zcode 服务并打开工作区",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # Remove template signing settings and select the shared toolchain's SDK;
    # this profile is strict JSON.
    profile = JSON.parse((shell/"build-profile.json5").read)
    profile.fetch("app").fetch("products").each do |product|
      product.delete("signingConfig")
      product["compatibleSdkVersion"] = "6.0.0(20)"
    end
    profile.fetch("app").delete("signingConfigs")
    profile_file = shell/"build-profile.json5"
    rm profile_file
    profile_file.write JSON.pretty_generate(profile) + "\n"
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'

    # The shell only talks to the host service over loopback. The base HAP
    # declares the Developer ID sideload sandbox permissions; restricted debug
    # ACL permissions go into module-acl.json.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    # windowStageClose hides the ability and returns true, which tells the system
    # not to close the window, so the window goes to the tray. Returning false let
    # the system close it right after the hide: the ability's session was destroyed
    # and the whole app was killed and relaunched. The tray quit calls app.exit()
    # to bypass this handler.
    close_handler = [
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
    ].join("\n")
    inreplace shell/"web_engine/src/main/ets/ability/WebAbility.ets",
              "    super.onWindowStageCreate(windowStage);\n", close_handler

    # The proprietary CLT is supplied by the CI image, not distributed by the tap.
    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # The source root is an ES module; pin the CLT subtree back to CommonJS so
    # Node does not treat hvigorw.js as ESM.
    (clt/"package.json").write JSON.generate("type" => "commonjs")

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

    embed_spec = buildpath/"zcode-embed.json"
    embed_spec.write JSON.generate(
      "files" => [
        { "source" => (formula_opt_bin("bun")/"bun").to_s,
          "target" => "libs/arm64-v8a/bun.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
      ],
      "trees" => [
        { "source" => (formula_opt_prefix("zcode")/"libexec/zcode").to_s,
          "target" => "resources/resfile/resources/app/zcode", "mode" => 0644 },
      ],
    )
    embedded_hap = buildpath/"zcode-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           shell/"electron/build/default/outputs/default/electron-default-unsigned.hap",
           embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "zcode-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v5/embed-unified-chrome.py").to_s,
           (libexec/"zcode-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "zcode-desktop"

    # ACL variant runs the bundled zcode runtime; kernel ACLs keep WebAssembly
    # (previews, diff worker) working and READ_PASTEBOARD makes paste work. Drop
    # the manual full-disk permission reserved for Developer ID sideload
    # installs, which the debug signing profile does not cover.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"zcode-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION
       ohos.permission.READ_PASTEBOARD].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    # Register zcode://<host>/callback so the browser OAuth handoff opens the
    # shell; the web client finishes the login through the server poll.
    entry = module_json.fetch("module").fetch("abilities").find { |ability| ability["name"] == "EntryAbility" }
    skills = entry["skills"] ||= []
    unless skills.any? { |skill| Array(skill["uris"]).any? { |uri| uri["scheme"] == "zcode" } }
      skills << {
        "actions" => ["ohos.want.action.viewData"],
        "uris"    => [{ "scheme" => "zcode" }],
      }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install zcode-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"zcode-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "zcode-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/zcode-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/zcode-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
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
    cp tap_root/"Resources/zcode-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    cp tap_root/"Resources/zcode-desktop/scripts/zcode-serve", libexec/"zcode-serve"
    chmod 0755, libexec/"zcode-serve"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install zcode-desktop --ensure-acl

      On first launch of a Developer ID .app, allow full-disk file access in
      System Settings; ZCode then starts normally.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"zcode-app"

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/zcode-desktop", descriptor["id"]
    hap = libexec/"zcode-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v5"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.zcode", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 40_002_000
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    listing = shell_output("unzip -l #{hap}")
    %w[
      libs/arm64-v8a/libelectron.so
      libs/arm64-v8a/bun.bin
      resources/resfile/resources/app/zcode/bin/zcode.mjs
      resources/resfile/resources/app/active-sessions.cjs
      resources/resfile/resources/app/lifecycle.cjs
      resources/resfile/resources/app/server-auth.cjs
      resources/resfile/resources/app/startup.cjs
    ].each { |entry| assert_match entry, listing }
    assert_match "onQuitRequest", shell_output("unzip -p #{hap} resources/resfile/resources/app/tray.cjs")
    assert_includes listing, "resources/resfile/resources/app/quit-confirmation.cjs"
    waiting_source = shell_output("unzip -p #{hap} resources/resfile/resources/app/waiting.html")
    assert_match "ohos-app install zcode-desktop", waiting_source
    refute_match "{{", waiting_source
    placeholder = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/config.json"))
    assert_equal 0, placeholder.fetch("port")
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    module_permissions = module_json.fetch("module").fetch("requestPermissions")
    permissions = module_permissions.map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], permissions.sort
    full_disk_permission = module_permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_requested = acl.fetch("module").fetch("requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD
                    ohos.permission.READ_WRITE_USER_FILE
                    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
                    ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].sort,
                 acl_requested.sort
    refute_includes acl_requested, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_includes module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/bun.bin"
    assert_includes acl.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/bun.bin"
    assert acl.dig("module", "extractNativeLibs")

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    req_file = testpath/"personalize-req.json"
    out_dir = testpath/"personalize-out"
    req_file.write JSON.generate("protocol_version" => 1, "variant" => "acl", "output_tree" => out_dir.to_s,
                                 "host" => { "prefix" => (testpath/"no-brew").to_s, "home" => testpath.to_s })
    system formula_opt_bin("node")/"node",
           tap_root/"Resources/zcode-desktop/personalize/prepare.cjs", "--request", req_file.to_s
    rendered = JSON.parse((out_dir/"resources/resfile/resources/app/config.json").read)
    refute rendered.key?("launcher")
    refute rendered.key?("host")

    system "node", "--check", tap_root/"Resources/zcode-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/zcode-desktop/app/active-sessions.cjs"
    system "node", "--check", tap_root/"Resources/zcode-desktop/app/startup.cjs"
    package_spec = JSON.parse((tap_root/"Resources/zcode-desktop/app-package.json").read)
    assert_equal "libexec/zcode-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort
    assert_equal %w[bun.bin], package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    assert_equal "zcode", package_spec.fetch("trees").first.fetch("target")
    assert_empty package_spec.fetch("app_files")
    assert_match "frame: false", shell_output("unzip -p #{hap} resources/resfile/resources/app/main.cjs")
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "zcodePermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/active-sessions.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/lifecycle.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/quit-cleanup.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/server-auth.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/tray.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/close-handler.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/embedded-startup.test.cjs"
    system "node", "--test", tap_root/"Resources/zcode-desktop/tests/sideload.test.cjs"
    system "unzip", "-tq", hap
  end
end
