class OrcaDesktop < Formula
  desc "Desktop shell for the Orca agent runtime (Electron window on its web client)"
  homepage "https://github.com/stablyai/orca"
  # Version follows the Orca release; shell sources live in Resources/orca-desktop
  # and the embedded runtime is staged from the `orca` formula (same upstream tag).
  url "https://github.com/stablyai/orca/archive/refs/tags/v1.4.326.tar.gz"
  sha256 "11c3b986cc600765eb3ef4559ae05ca4f45d818e249d08bf25963dabb47b0519"
  # Tap-authored shell scripts (MIT) on the CPF-Electron runtime (mixed
  # MIT/BSD/LGPL).
  license :cannot_represent

  revision 10

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/orca-desktop-v1.4.326-r12"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "39cdf64400e5012b262cf6aec09dc02552431464fdc3c16e4356b394f4cdbe48"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "openjdk" => :build
  depends_on "orca" => :build
  depends_on "pcre2" => :build
  depends_on "python@3.15" => :build
  depends_on "ripgrep" => :build
  depends_on "unzip" => [:build, :test]

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/electron-tray-close.test.cjs
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/waiting-page/render-waiting.cjs
    Resources/_shared/waiting-page/waiting.html.in
    Resources/_shared/web-shell/tray.cjs
    Resources/orca-desktop/app-package.json
    Resources/orca-desktop/app/attach.cjs
    Resources/orca-desktop/app/cloud-auth-client.cjs
    Resources/orca-desktop/app/cloud-auth.cjs
    Resources/orca-desktop/app/config.json
    Resources/orca-desktop/app/main.cjs
    Resources/orca-desktop/app/package.json
    Resources/orca-desktop/app/ready.cjs
    Resources/orca-desktop/app/waiting.json
    Resources/orca-desktop/app/window-chrome.cjs
    Resources/orca-desktop/assets/icon.png
    Resources/orca-desktop/assets/tray-icon.png
    Resources/orca-desktop/embedded/native-preload.cjs
    Resources/orca-desktop/ohos/EntryAbility.ets
    Resources/orca-desktop/ohos/PermissionGuide.ets
    Resources/orca-desktop/personalize/prepare.cjs
    Resources/orca-desktop/tests/attach.test.cjs
    Resources/orca-desktop/tests/cloud-auth.test.cjs
    Resources/orca-desktop/tests/embedded-readiness.test.cjs
    Resources/orca-desktop/tests/fake-orca.cjs
    Resources/orca-desktop/tests/shell-flow.test.cjs
    Resources/orca-desktop/tests/shell-harness.cjs
    Resources/orca-desktop/tests/window-chrome.test.cjs
  ].freeze

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/orca-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[
      main.cjs attach.cjs ready.cjs package.json config.json window-chrome.cjs cloud-auth.cjs
      cloud-auth-client.cjs
    ].each do |name|
      cp res/"app"/name, app/name
    end
    inreplace app/"main.cjs", "const ORCA_RELEASE_VERSION = '';",
              "const ORCA_RELEASE_VERSION = '#{version}';"

    system "node", tap_root/"Resources/_shared/waiting-page/render-waiting.cjs",
           tap_root/"Resources/_shared/waiting-page/waiting.html.in",
           res/"app/waiting.json", app/"waiting.html"
    cp tap_root/"Resources/_shared/web-shell/tray.cjs", app
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app

    cp res/"assets/icon.png", app/"app-icon.png"
    cp res/"assets/tray-icon.png", app/"tray-icon.png"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.orca"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +4 for local Developer ID sideload .app installs so they can
    # replace earlier builds of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 4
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
        when "app_name", "EntryAbility_label" then entry["value"] = "Orca"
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
          "value" => "Orca 需要访问本机用户目录以启动运行时并打开项目",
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

    # The shell only talks to the runtime over loopback. READ_PASTEBOARD is
    # user_grant with Developer ID sideload ACL bypass, so declaring it in the base
    # HAP lets sideload installs prompt and show a Settings > Clipboard entry.
    # Restricted debug ACL permissions go into module-acl.json.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.READ_PASTEBOARD", "reason": "$string:access_pasteboard", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # hvigor's PackageHap runs the SDK's hap-sign-tool through `java`.
    ENV["JAVA_HOME"] = formula_opt_prefix("openjdk").to_s
    ENV.prepend_path "PATH", formula_opt_bin("openjdk")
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

    orca_libexec = formula_opt_prefix("orca")/"libexec/orcad"
    embed_spec = buildpath/"orca-embed.json"
    embed_spec.write JSON.generate(
      "files" => [
        { "source" => (formula_opt_bin("node")/"node").to_s,
          "target" => "libs/arm64-v8a/node.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_bin("ripgrep")/"rg").to_s,
          "target" => "libs/arm64-v8a/rg.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (orca_libexec/"node_modules/node-pty/build/orca-napi-openharmony-arm64/pty.node").to_s,
          "target" => "libs/arm64-v8a/pty.node", "mode" => 0644 },
        { "source" => (orca_libexec/"node_modules/@parcel/watcher/build/Release/watcher.node").to_s,
          "target" => "libs/arm64-v8a/watcher.node", "mode" => 0644 },
        { "source" => (formula_opt_prefix("pcre2")/"lib/libpcre2-8.so.0.17.0").to_s,
          "target" => "libs/arm64-v8a/libpcre2-8.so.0", "mode" => 0644 },
        { "source" => (res/"embedded/native-preload.cjs").to_s,
          "target" => "resources/resfile/resources/app/native-preload.cjs", "mode" => 0644 },
      ],
      "trees" => [
        { "source" => orca_libexec.to_s,
          "target" => "resources/resfile/resources/app/orca", "mode" => 0644 },
      ],
    )
    embedded_hap = buildpath/"orca-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           shell/"electron/build/default/outputs/default/electron-default-unsigned.hap",
           embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "orca-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v5/embed-unified-chrome.py").to_s,
           (libexec/"orca-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "orca-desktop"

    # ACL variant runs the bundled Orca runtime; the kernel ACLs keep WebAssembly
    # working and READ_PASTEBOARD makes paste work. Drop the manual full-disk permission
    # reserved for Developer ID sideload installs, which the debug signing
    # profile does not cover.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"orca-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX
       ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION
       ohos.permission.READ_PASTEBOARD].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    pkgshare.mkpath
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install orca-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"orca-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "orca-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/orca-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/orca-desktop-unsigned.hap",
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
    cp tap_root/"Resources/orca-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install orca-desktop --ensure-acl

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to Orca.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"orca-app"

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/orca-desktop", descriptor["id"]
    hap = libexec/"orca-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v5"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.orca", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    system "node", "--check", tap_root/"Resources/orca-desktop/personalize/prepare.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/embedded/native-preload.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/app/ready.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/app/window-chrome.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/app/cloud-auth.cjs"
    system "node", "--check", tap_root/"Resources/orca-desktop/app/cloud-auth-client.cjs"
    package_spec = JSON.parse((tap_root/"Resources/orca-desktop/app-package.json").read)
    assert_equal "libexec/orca-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD],
                 package_spec.fetch("sideload_permissions").sort
    assert_equal %w[node.bin rg.bin], package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    # The addons live in the signed libs directory; the preload redirects their
    # loads there because app resources are mounted noexec. Ripgrep and its
    # pcre2 dependency are staged there for the same reason.
    assert_equal %w[pty.node watcher.node libpcre2-8.so.0],
                 package_spec.fetch("libs").map { |entry| entry.fetch("name") }
    assert_equal "orca", package_spec.fetch("trees").first.fetch("target")
    assert_equal ["native-preload.cjs"],
                 package_spec.fetch("app_files").map { |entry| entry.fetch("target") }

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    %w[
      libs/arm64-v8a/node.bin
      libs/arm64-v8a/rg.bin
      libs/arm64-v8a/pty.node
      libs/arm64-v8a/watcher.node
      libs/arm64-v8a/libpcre2-8.so.0
      resources/resfile/resources/app/native-preload.cjs
      resources/resfile/resources/app/orca/orcad-server.js
      resources/resfile/resources/app/orca/web/web-index.html
    ].each { |entry| assert_includes listing, entry }
    assert_match "resources/resfile/resources/app/attach.cjs", listing
    assert_match "resources/resfile/resources/app/ready.cjs", listing
    assert_match "resources/resfile/resources/app/tray.cjs", listing
    assert_match "resources/resfile/resources/app/quit-confirmation.cjs", listing
    assert_match "resources/resfile/resources/app/window-chrome.cjs", listing
    assert_match "resources/resfile/resources/app/cloud-auth.cjs", listing
    assert_match "resources/resfile/resources/app/cloud-auth-client.cjs", listing
    main_cjs = Utils.safe_popen_read("unzip", "-p", hap, "resources/resfile/resources/app/main.cjs")
    assert_match "titleBarStyle: 'hidden'", main_cjs
    assert_match "unified-chrome-preload.cjs", main_cjs
    assert_match "orca-shell:window-chrome", main_cjs
    assert_match "'--bind', '0.0.0.0'", main_cjs
    assert_match "cloudAuth.CLOUD_IPC_CHANNEL", main_cjs
    cloud_auth_cjs = Utils.safe_popen_read("unzip", "-p", hap, "resources/resfile/resources/app/cloud-auth.cjs")
    assert_match "orca-shell:cloud-auth", cloud_auth_cjs
    assert_match "const ORCA_RELEASE_VERSION = '#{version}';", main_cjs
    menu_js = Utils.safe_popen_read("unzip", "-p", hap, "resources/resfile/resources/app/window-chrome.cjs")
    assert_match "orca-shell:window-chrome", menu_js
    assert_match "orca-ohos-app-menu-button", menu_js
    assert_includes menu_js, "installCaptionAvoidance"
    assert_match "resolveSystemProxyUrl", main_cjs
    assert_includes main_cjs, "stagedRuntimePath"
    refute_includes main_cjs, "--jitless"
    assert_match "orca-shell:cloud-auth", menu_js

    placeholder = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/config.json"))
    assert_equal 0, placeholder.fetch("port")
    refute placeholder.key?("url")

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 10_004_003
    permissions = module_json.fetch("module").fetch("requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD],
                 permissions.map { |permission| permission.fetch("name") }.sort
    full_disk_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    pasteboard_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.READ_PASTEBOARD"
    end
    assert_equal "$string:access_pasteboard", pasteboard_permission["reason"]
    assert_equal ["EntryAbility"], pasteboard_permission.dig("usedScene", "abilities")

    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_requested = acl.fetch("module").fetch("requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD ohos.permission.READ_WRITE_USER_FILE
                    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
                    ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].sort,
                 acl_requested.sort
    refute_includes acl_requested, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_equal module_json.fetch("module").except("requestPermissions"),
                 acl.fetch("module").except("requestPermissions")
    exec_paths = %w[node.bin rg.bin].map { |name| "libs/arm64-v8a/#{name}" }
    module_exec = module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    acl_exec = acl.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    exec_paths.each do |target|
      assert_includes module_exec, target
      assert_includes acl_exec, target
    end

    req_file = testpath/"personalize-req.json"
    out_dir = testpath/"personalize-out"
    req_file.write JSON.generate("protocol_version" => 1, "variant" => "acl", "output_tree" => out_dir.to_s,
                                 "host" => { "prefix" => (testpath/"no-brew").to_s, "home" => testpath.to_s,
                                             "path" => "" })
    system formula_opt_bin("node")/"node",
           tap_root/"Resources/orca-desktop/personalize/prepare.cjs", "--request", req_file.to_s
    rendered = JSON.parse((out_dir/"resources/resfile/resources/app/config.json").read)
    assert_equal true, rendered.fetch("embedded")
    refute rendered.key?("orca")
    system "unzip", "-tq", hap

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "orcaPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"

    tests = tap_root/"Resources/orca-desktop/tests"
    system "node", "--test", tests/"attach.test.cjs", tap_root/"Resources/_shared/electron-tray-close.test.cjs",
           tests/"cloud-auth.test.cjs", tests/"embedded-readiness.test.cjs",
           tests/"shell-flow.test.cjs", tests/"window-chrome.test.cjs"
  end
end
