class T3CodeDesktop < Formula
  desc "OpenHarmony web client for a local T3 Code server"
  homepage "https://github.com/pingdotgg/t3code"
  url "https://github.com/pingdotgg/t3code/archive/refs/tags/v0.1.18.tar.gz"
  sha256 "45d356f07dbad7db6ab1e25adcba296fa3895f819643e7ef7a8f619396209a90"
  # The unsigned HAP combines the MIT-licensed client shell with CPF-Electron.
  license :cannot_represent

  revision 9
  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/t3-code-desktop-v0.1.18-r9"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "d0d967036d72935fafff7c9b23e3c16837806f5d66f79b2996c20352f38184ea"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "t3-code-cli" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zip" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/electron-ohos-kit/v1/PermissionGuide.ets
    Resources/_shared/electron-ohos-kit/v1/SystemProxy.ets
    Resources/_shared/electron-ohos-kit/v1/system-proxy.cjs
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/spawn-env/v1/spawn-env.cjs
    Resources/_shared/hap-app/window-tray.cjs
    Resources/_shared/hap-app/window-tray.test.cjs
    Resources/_shared/window-chrome/window-chrome-main.cjs
    Resources/_shared/window-chrome/window-chrome-preload.cjs
    Resources/_shared/window-chrome/window-chrome.test.cjs
    Resources/t3-code-desktop/app-package.json
    Resources/t3-code-desktop/app/backend.cjs
    Resources/t3-code-desktop/app/main.cjs
    Resources/t3-code-desktop/app/package.json
    Resources/t3-code-desktop/app/pairing.cjs
    Resources/t3-code-desktop/app/waiting.html
    Resources/t3-code-desktop/embedded/native-preload.cjs
    Resources/t3-code-desktop/ohos/EntryAbility.ets
    Resources/t3-code-desktop/tests/backend.test.cjs
    Resources/t3-code-desktop/tests/pairing.test.cjs
    Resources/t3-code-desktop/tests/sideload.test.cjs
  ].freeze
  APP_LABELS = %w[app_name EntryAbility_label].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Stage the publicly mirrored official CLT; do not rely on a private CI image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/t3-code-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[backend.cjs main.cjs package.json pairing.cjs waiting.html].each do |name|
      cp res/"app"/name, app/name
    end
    package = JSON.parse((res/"app/package.json").read)
    package_file = app/"package.json"
    rm package_file
    package_file.write JSON.generate(package.merge("version" => version.to_s))
    cp buildpath/"apps/web/public/icon-512x512.png", app/"app-icon.png"
    cp tap_root/"Resources/_shared/spawn-env/v1/spawn-env.cjs", app
    cp tap_root/"Resources/_shared/hap-app/window-tray.cjs", app
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    cp tap_root/"Resources/_shared/window-chrome/window-chrome-main.cjs", app
    cp tap_root/"Resources/_shared/window-chrome/window-chrome-preload.cjs", app
    cp res/"embedded/native-preload.cjs", app/"native-preload.cjs"

    # Bundle the production CLI tree and native runtime inside the HAP so the
    # desktop app never needs an external t3-code-cli installation at runtime.
    cli_libexec = formula_opt_prefix("t3-code-cli")/"libexec"
    odie "missing bundled t3 server entry" unless (cli_libexec/"dist/bin.mjs").file?
    t3_tree = app/"t3"
    t3_tree.mkpath
    Find.find(cli_libexec.to_s) do |entry|
      next if entry == cli_libexec.to_s || File.symlink?(entry)

      destination = t3_tree/Pathname(entry).relative_path_from(cli_libexec)
      if File.directory?(entry)
        destination.mkpath
      else
        cp entry, destination
        chmod 0644, destination
      end
    end

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.t3code"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 8) && minor.between?(0, 249) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp buildpath/"apps/web/public/icon-512x512.png", shell/"AppScope/resources/base/media"/name
    end

    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        entry["value"] = "T3 Code" if APP_LABELS.include?(entry["name"])
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # Guide a Developer ID sideload install to grant full-disk file access
    # before Electron starts; debug ACL HAPs start directly.
    cp res/"ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    guide = (tap_root/"Resources/_shared/electron-ohos-kit/v1/PermissionGuide.ets").read
    labels = {
      "__APP_NAME__"         => "T3 Code",
      "__RESTART_REQUIRED__" => "t3RestartRequired",
      "__PERMISSION_GRANTED__" => "t3codePermissionGranted",
      "__RESTART_APP__"      => "t3RestartApp",
      "__PERMISSION_REASON__" => "T3 Code 需要访问本机用户目录以读写本地配置并启动内置运行时。",
      "__BUTTON_COLOR__"     => "#2563eb",
      "__LINK_COLOR__"       => "#60a5fa",
    }
    (shell/"electron/src/main/ets/pages/PermissionGuide.ets").write guide.gsub(/__[A-Z_]+__/, labels)
    cp tap_root/"Resources/_shared/electron-ohos-kit/v1/SystemProxy.ets",
       shell/"electron/src/main/ets/entryability/SystemProxy.ets"
    cp tap_root/"Resources/_shared/electron-ohos-kit/v1/system-proxy.cjs", app
    pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    pages = JSON.parse(pages_file.read)
    pages.fetch("src") << "pages/PermissionGuide" unless pages.fetch("src").include?("pages/PermissionGuide")
    rm pages_file
    pages_file.write JSON.pretty_generate(pages) + "\n"
    shell.glob("web_engine/src/main/resources/*/element/string.json").each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      unless entries.any? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "T3 Code 需要访问本机用户目录以读写本地配置并启动内置运行时",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # The CI SDK has no signing profile; the HAP remains unsigned in the bottle.
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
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

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    (clt/"package.json").write JSON.generate("type" => "commonjs")
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap = shell/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    # Inject executables after hvigor: DoNativeStrip breaks both node.bin and
    # the .node addons. The sideload .app packer uses this same libs layout.
    inject = buildpath/"hap-libs-inject"
    (inject/"libs/arm64-v8a").mkpath
    cp formula_opt_bin("node")/"node", inject/"libs/arm64-v8a/node.bin"
    cp cli_libexec/"node_modules/node-pty/prebuilds/openharmony-arm64/pty.node",
       inject/"libs/arm64-v8a/pty.node"
    cp cli_libexec/"node_modules/@ohos-ports/yuuang-ffi-rs-openharmony-arm64/ffi-rs.openharmony-arm64.node",
       inject/"libs/arm64-v8a/ffi-rs.openharmony-arm64.node"
    chmod 0755, inject/"libs/arm64-v8a/node.bin"
    chmod 0644, inject/"libs/arm64-v8a/pty.node"
    chmod 0644, inject/"libs/arm64-v8a/ffi-rs.openharmony-arm64.node"
    built_module = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    built_module.fetch("module")["executableBinaryPaths"] = [{ "path" => "libs/arm64-v8a/node.bin" }]
    (inject/"module.json").write JSON.generate(built_module)
    chmod 0644, inject/"module.json"
    cd inject do
      system "zip", "-q", "-0", hap, "libs/arm64-v8a/node.bin"
      system "zip", "-q", hap, "libs/arm64-v8a/pty.node",
             "libs/arm64-v8a/ffi-rs.openharmony-arm64.node", "module.json"
    end
    libexec.install hap => "t3-code-desktop-unsigned.hap"
    manifest_json = Utils.safe_popen_read("unzip", "-p", libexec/"t3-code-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(manifest_json)
    app_manifest = module_json.fetch("app")
    (pkgshare/"ohos").mkpath
    acl_module_json = JSON.parse(manifest_json)
    acl_permissions = acl_module_json.fetch("module").fetch("requestPermissions")
    # Drop the manual full-disk permission reserved for Developer ID sideload
    # installs, which the debug signing profile does not cover.
    acl_permissions.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE].each do |name|
      acl_permissions << { "name" => name } unless acl_permissions.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"ohos/module-acl.json").write JSON.generate(acl_module_json)

    if app_manifest.fetch("versionName") != version.to_s
      odie "t3-code-desktop: HAP versionName does not match formula"
    end

    hap_path = libexec/"t3-code-desktop-unsigned.hap"
    launch = { "module" => "electron", "ability" => "EntryAbility" }
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/t3-code-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/t3-code-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_path).hexdigest,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
    }
    descriptor["launch"] = launch
    descriptor["variants"] = {
      "default"     => "acl",
      "definitions" => {
        "basic" => {},
        "acl"   => {
          "module_overlay" => "module-acl.json",
          "sha256"         => Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install t3-code-desktop --ensure-acl

      The T3 server runtime is embedded in the package; an external
      t3-code-cli installation is not required.

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to T3 Code.
    EOS
  end

  test do
    refute_path_exists bin/"t3-code-desktop"
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"t3-code-desktop-unsigned.hap"
    app_pkg_json = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "main.cjs", app_pkg_json.fetch("main")
    refute_includes app_pkg_json.fetch("main"), "unified-chrome"
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))

    assert_equal "social4hyq/core/t3-code-desktop", descriptor["id"]
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_nil descriptor["personalization"]
    acl_overlay = JSON.parse((pkgshare/"ohos/module-acl.json").read)
    acl_permissions = acl_overlay.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    assert_equal Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.t3code", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 1000
    assert_equal "electron", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")

    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/libelectron.so
      libs/arm64-v8a/node.bin
      libs/arm64-v8a/pty.node
      libs/arm64-v8a/ffi-rs.openharmony-arm64.node
      resources/resfile/resources/app/backend.cjs
      resources/resfile/resources/app/main.cjs
      resources/resfile/resources/app/pairing.cjs
      resources/resfile/resources/app/waiting.html
      resources/resfile/resources/app/app-icon.png
      resources/resfile/resources/app/window-tray.cjs
      resources/resfile/resources/app/quit-confirmation.cjs
      resources/resfile/resources/app/window-chrome-main.cjs
      resources/resfile/resources/app/window-chrome-preload.cjs
      resources/resfile/resources/app/native-preload.cjs
      resources/resfile/resources/app/t3/dist/bin.mjs
      resources/resfile/resources/app/t3/dist/client/index.html
      resources/resfile/resources/app/t3/node_modules/node-pty/package.json
    ].each { |entry| assert_match entry, listing }
    refute_includes listing, "host-config.json"
    module_data = module_json.fetch("module")
    assert_includes module_data.fetch("executableBinaryPaths"),
                    { "path" => "libs/arm64-v8a/node.bin" }
    permissions = module_data.fetch("requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 permissions.map { |permission| permission.fetch("name") }.sort
    full_disk_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.READ_WRITE_USER_FILE],
                 acl_permissions.sort
    assert_equal module_data.except("requestPermissions"),
                 acl_overlay.fetch("module").except("requestPermissions")

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/t3-code-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/t3-code-desktop/embedded/native-preload.cjs"
    system "unzip", "-q", hap, "resources/resfile/resources/app/window-tray.cjs"
    system "node", tap_root/"Resources/_shared/hap-app/window-tray.test.cjs",
           testpath/"resources/resfile/resources/app/window-tray.cjs"
    system "node", "--check", tap_root/"Resources/t3-code-desktop/app/backend.cjs"
    %w[backend pairing sideload].each do |test_file|
      system "node", "--test", tap_root/"Resources/t3-code-desktop/tests/#{test_file}.test.cjs"
    end
    refute_includes (tap_root/"Resources/t3-code-desktop/app/main.cjs").read, "host-config.json"

    # The base HAP already embeds node.bin, native addons and the CLI tree;
    # the sideload .app reuses that HAP without staging external formula trees.
    package_spec = JSON.parse((tap_root/"Resources/t3-code-desktop/app-package.json").read)
    assert_equal "libexec/t3-code-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    %w[cli libs trees app_files].each { |key| assert_nil package_spec[key] }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 package_spec.fetch("sideload_permissions").sort

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "t3codePermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"

    system "unzip", "-tq", hap
  end
end
