class DeepseekHarnessDesktop < Formula
  desc "Desktop shell for the DeepSeek Harness agent (Electron window on local dsh web)"
  homepage "https://github.com/deepseek-ai/deepseek-harness"
  url "https://github.com/deepseek-ai/deepseek-harness/archive/refs/tags/dsh-v0.4.1-alpha.1.tar.gz"
  sha256 "3379e70bfe75a80e1bce0a9b346d258f8f8c5bb63393dae81f680171e08fa993"
  # The unsigned HAP combines the MIT-licensed harness UI with the
  # CPF-Electron runtime (mixed MIT/BSD/LGPL).
  license :cannot_represent
  revision 4

  livecheck do
    url "https://github.com/deepseek-ai/deepseek-harness.git"
    regex(/^dsh-v(\d+\.\d+\.\d+(?:-(?:alpha|rc)\.\d+)?)$/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/deepseek-harness-desktop-v0.4.1-alpha.1-r5"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "74b5b80e8f7d4f564dbe07b7cbb0cca3ea6a8d244c7f53b736da557b06bb6aaa"
  end

  depends_on "bash" => :build
  depends_on "deepseek-harness" => :build
  depends_on "gnu-tar" => :build
  depends_on "ncurses" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "pcre2" => :build
  depends_on "python@3.15" => :build
  depends_on "readline" => :build
  depends_on "ripgrep" => :build
  depends_on "unzip" => [:build, :test]

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/electron-tray-close.test.cjs
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/waiting-page/render-waiting.cjs
    Resources/_shared/waiting-page/waiting.html.in
    Resources/_shared/web-shell/tray.cjs
    Resources/deepseek-harness-desktop/app-package.json
    Resources/deepseek-harness-desktop/app/active-tasks.cjs
    Resources/deepseek-harness-desktop/app/config.json
    Resources/deepseek-harness-desktop/app/main.cjs
    Resources/deepseek-harness-desktop/app/package.json
    Resources/deepseek-harness-desktop/app/proxy-preload.cjs
    Resources/deepseek-harness-desktop/app/proxy.cjs
    Resources/deepseek-harness-desktop/app/startup.cjs
    Resources/deepseek-harness-desktop/app/waiting.json
    Resources/deepseek-harness-desktop/assets/icon.png
    Resources/deepseek-harness-desktop/assets/tray-icon.png
    Resources/deepseek-harness-desktop/embedded/config.json
    Resources/deepseek-harness-desktop/embedded/waiting.html
    Resources/deepseek-harness-desktop/ohos/EntryAbility.ets
    Resources/deepseek-harness-desktop/ohos/PermissionGuide.ets
    Resources/deepseek-harness-desktop/personalize/prepare.cjs
    Resources/deepseek-harness-desktop/tests/test-active-tasks.cjs
    Resources/deepseek-harness-desktop/tests/test-proxy.cjs
    Resources/deepseek-harness-desktop/tests/test-startup.cjs
  ].freeze

  VERSION_PINS = %w[
    Resources/deepseek-harness-desktop/app/package.json
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/deepseek-harness-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    cp res/"app/main.cjs", app
    cp res/"app/active-tasks.cjs", app
    cp res/"app/proxy-preload.cjs", app
    cp res/"app/proxy.cjs", app
    cp res/"app/startup.cjs", app
    cp tap_root/"Resources/_shared/web-shell/tray.cjs", app
    cp res/"app/package.json", app
    cp res/"app/config.json", app
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    system "node", tap_root/"Resources/_shared/waiting-page/render-waiting.cjs",
           tap_root/"Resources/_shared/waiting-page/waiting.html.in",
           res/"app/waiting.json", app/"waiting.html"

    cp res/"assets/icon.png", app/"app-icon.png"
    cp res/"assets/tray-icon.png", app/"tray-icon.png"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.deepseekharness"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier HAPs of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp res/"assets/icon.png", shell/"AppScope/resources/base/media"/name
    end
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "DeepSeek Harness"
        end
      end
      File.write(file.to_s, JSON.pretty_generate(strings) + "\n")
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
          "value" => "DeepSeek Harness 需要访问本机用户目录以读写本地配置并启动内置运行时",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    inreplace shell/"build-profile.json5", /[ \t]*"signingConfig": "default",[ \t]*\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'
    # The shell only talks to the runtime over loopback. The base HAP declares
    # the Developer ID sideload sandbox permissions; restricted debug ACL
    # permissions go into module-acl.json.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"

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

    embed_spec = buildpath/"dsh-embed.json"
    embed_spec.write JSON.generate(
      "files" => [
        { "source" => (formula_opt_bin("node")/"node").to_s,
          "target" => "libs/arm64-v8a/node.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_bin("bash")/"bash").to_s,
          "target" => "libs/arm64-v8a/bash.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_bin("ripgrep")/"rg").to_s,
          "target" => "libs/arm64-v8a/rg.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_prefix("readline")/"lib/libreadline.so.8.3").to_s,
          "target" => "libs/arm64-v8a/libreadline.so.8", "mode" => 0644 },
        { "source" => (formula_opt_prefix("readline")/"lib/libhistory.so.8.3").to_s,
          "target" => "libs/arm64-v8a/libhistory.so.8", "mode" => 0644 },
        { "source" => (formula_opt_prefix("ncurses")/"lib/libncursesw.so.6.6").to_s,
          "target" => "libs/arm64-v8a/libncursesw.so.6", "mode" => 0644 },
        { "source" => (formula_opt_prefix("pcre2")/"lib/libpcre2-8.so.0.17.0").to_s,
          "target" => "libs/arm64-v8a/libpcre2-8.so.0", "mode" => 0644 },
        { "source" => (res/"embedded/config.json").to_s,
          "target" => "resources/resfile/resources/app/config.json", "mode" => 0644 },
      ],
      "trees" => [
        { "source" => (formula_opt_prefix("deepseek-harness")/"libexec").to_s,
          "target" => "resources/resfile/resources/app/dsh", "mode" => 0644,
          "exclude" => [
            "node_modules/node-pty/prebuilds/*",
            "node_modules/koffi/build/koffi/openharmony_arm64/v26.13.1_native/Release/CMakeFiles/*",
            "node_modules/@deepseek-ai/*/src/*",
            "node_modules/@deepseek-ai/*/tests/*",
            "node_modules/@deepseek-ai/*/docs/*",
            "*.d.ts",
            "*.d.mts",
            "*.d.cts",
            "*.map",
          ] },
      ],
    )
    embedded_hap = buildpath/"deepseek-harness-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           shell/"electron/build/default/outputs/default/electron-default-unsigned.hap",
           embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "deepseek-harness-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v3/embed-unified-chrome.py").to_s,
           (libexec/"deepseek-harness-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "deepseek-harness-desktop"

    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"deepseek-harness-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    # READ_PASTEBOARD is required for pasting into the shell.
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install deepseek-harness-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"deepseek-harness-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "deepseek-harness-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/deepseek-harness-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/deepseek-harness-desktop-unsigned.hap",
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
    cp tap_root/"Resources/deepseek-harness-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install deepseek-harness-desktop --ensure-acl

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to DeepSeek Harness.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"deepseek-harness-app"

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/deepseek-harness-desktop", descriptor["id"]
    hap = libexec/"deepseek-harness-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v3"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.deepseekharness", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    assert_match "libs/arm64-v8a/libelectron.so", shell_output("unzip -Z1 #{hap}")
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/deepseek-harness-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/deepseek-harness-desktop/app/active-tasks.cjs"
    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/node.bin
      libs/arm64-v8a/bash.bin
      libs/arm64-v8a/rg.bin
      libs/arm64-v8a/libreadline.so.8
      libs/arm64-v8a/libhistory.so.8
      libs/arm64-v8a/libncursesw.so.6
      libs/arm64-v8a/libpcre2-8.so.0
      resources/resfile/resources/app/dsh/node_modules/@deepseek-ai/dsh/lib/bin.js
    ].each { |entry| assert_includes listing, entry }
    assert_includes listing, "resources/resfile/resources/app/active-tasks.cjs"
    package_spec = JSON.parse((tap_root/"Resources/deepseek-harness-desktop/app-package.json").read)
    assert_equal "libexec/deepseek-harness-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal %w[node.bin bash.bin rg.bin], package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    assert_equal "libpcre2-8.so.0", package_spec.fetch("libs").last.fetch("name")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 package_spec.fetch("sideload_permissions").sort
    assert_equal "dsh", package_spec.fetch("trees").first.fetch("target")
    assert_equal %w[config.json waiting.html], package_spec.fetch("app_files").map { |entry| entry.fetch("target") }
    system "node", "--test", tap_root/"Resources/_shared/electron-tray-close.test.cjs",
           tap_root/"Resources/deepseek-harness-desktop/tests/test-proxy.cjs",
           tap_root/"Resources/deepseek-harness-desktop/tests/test-startup.cjs",
           tap_root/"Resources/deepseek-harness-desktop/tests/test-active-tasks.cjs"
    waiting_source = shell_output("unzip -p #{hap} resources/resfile/resources/app/waiting.html")
    assert_match "createQuitConfirmation",
                 shell_output("unzip -p #{hap} resources/resfile/resources/app/quit-confirmation.cjs")
    assert_match "ohos-app install deepseek-harness-desktop", waiting_source
    refute_match "{{", waiting_source
    embedded_config = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/config.json"))
    assert_equal true, embedded_config.fetch("embedded")
    refute embedded_config.key?("dsh")
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal version.to_s, package.fetch("version")
    profile = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.deepseekharness", profile.fetch("app").fetch("bundleName")
    assert_equal version.to_s, profile.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 300
    permissions = profile.fetch("module").fetch("requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 permissions.map { |permission| permission.fetch("name") }.sort
    full_disk_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert profile.fetch("module").fetch("extractNativeLibs")
    expected_exec = %w[node.bin bash.bin rg.bin].map { |name| "libs/arm64-v8a/#{name}" }
    profile_exec = profile.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    acl_exec = acl_module.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    expected_exec.each do |target|
      assert_includes profile_exec, target
      assert_includes acl_exec, target
    end

    req_file = testpath/"personalize-req.json"
    out_dir = testpath/"personalize-out"
    req_file.write JSON.generate("protocol_version" => 1, "variant" => "acl", "output_tree" => out_dir.to_s,
                                 "host" => { "prefix" => (testpath/"no-brew").to_s, "home" => testpath.to_s })
    system formula_opt_bin("node")/"node",
           tap_root/"Resources/deepseek-harness-desktop/personalize/prepare.cjs", "--request", req_file.to_s
    rendered = JSON.parse((out_dir/"resources/resfile/resources/app/config.json").read)
    assert_equal true, rendered.fetch("embedded")
    refute rendered.key?("dsh")
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "deepseekPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    system "unzip", "-tq", hap
  end
end
