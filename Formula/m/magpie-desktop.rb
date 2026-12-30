class MagpieDesktop < Formula
  desc "Desktop shell for the Magpie model gateway"
  homepage "https://github.com/yetone/magpie"
  url "https://github.com/yetone/magpie/archive/refs/tags/v0.1.6658.tar.gz"
  sha256 "56f6a2947bac60789c1f6622588ecea65198d236d5a377cca783e944febd1c23"
  # The unsigned HAP combines the MIT-licensed Magpie UI with the
  # CPF-Electron runtime (mixed MIT/BSD/LGPL).
  license :cannot_represent
  revision 9

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/magpie-desktop-v0.1.6658-r16"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "adcf1749a4a2f85c689d5ed9bbc04e2e91f29e40e4e409e0f76b51b915ec424d"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "social4hyq/core/magpie" => :build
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
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/electron-tray-close.test.cjs
    Resources/_shared/magpie-web/shared-web.cjs
    Resources/_shared/web-shell/tray.cjs
    Resources/magpie-desktop/app-package.json
    Resources/magpie-desktop/app/active-sessions.cjs
    Resources/magpie-desktop/app/config.json
    Resources/magpie-desktop/app/connect.html
    Resources/magpie-desktop/app/main.cjs
    Resources/magpie-desktop/app/package.json
    Resources/magpie-desktop/embedded/config.json
    Resources/magpie-desktop/personalize/prepare.cjs
    Resources/magpie-desktop/tests/fake-magpie.cjs
    Resources/magpie-desktop/tests/personalize.test.cjs
    Resources/magpie-desktop/tests/shared-web.test.cjs
    Resources/magpie-desktop/tests/shell-harness.cjs
    Resources/magpie-desktop/tests/shell-start.test.cjs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/magpie-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[active-sessions.cjs main.cjs config.json connect.html].each do |name|
      cp res/"app"/name, app/name
    end
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    cp tap_root/"Resources/_shared/magpie-web/shared-web.cjs", app
    cp tap_root/"Resources/_shared/web-shell/tray.cjs", app
    package = JSON.parse((res/"app/package.json").read)
    (app/"package.json").write JSON.generate(package.merge("version" => version.to_s))

    icon = buildpath/"internal/gui/icon-256.png"
    cp icon, app/"app-icon.png"
    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                           '"bundleName": "com.social4hyq.magpie"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    # The Electron template version is not useful on a device: write the
    # upstream tag version and a monotonic versionCode into the HAP.
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 so this revision replaces earlier sideload .app and debug ACL
    # HAP installs of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp icon, shell/"AppScope/resources/base/media"/name
    end
    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "Magpie"
        end
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # The CI SDK lacks llvm-strip and local signing material.
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'

    # The shell starts its embedded runtime and only talks to it over loopback.
    # Keep the base HAP self-contained with minimal permissions; restricted
    # debug ACL permissions go into module-acl.json.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"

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

    embed_spec = buildpath/"magpie-embed.json"
    embed_spec.write JSON.generate("files" => [
      { "source" => (formula_opt_prefix("social4hyq/core/magpie")/"libexec/bin/magpie").to_s,
        "target" => "libs/arm64-v8a/magpie.bin", "mode" => 0755,
        "stored" => true, "executable" => true },
      { "source" => (res/"embedded/config.json").to_s,
        "target" => "resources/resfile/resources/app/config.json", "mode" => 0644 },
    ])
    embedded_hap = buildpath/"magpie-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           shell/"electron/build/default/outputs/default/electron-default-unsigned.hap",
           embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "magpie-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v2/embed-unified-chrome.py").to_s,
           (libexec/"magpie-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "magpie-desktop"

    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"magpie-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    # ACL variant: CUSTOM_SANDBOX and READ_WRITE_USER_FILE let the shell spawn
    # `magpie.bin` and read runtime config; the kernel ACLs keep WebAssembly and
    # READ_PASTEBOARD makes paste work.
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install magpie-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"magpie-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "magpie-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/magpie-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/magpie-desktop-unsigned.hap",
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
    cp tap_root/"Resources/magpie-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install magpie-desktop --ensure-acl
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"magpie-app"

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/magpie-desktop", descriptor["id"]
    hap = libexec/"magpie-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v2"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.magpie", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    system "unzip", "-tq", hap
    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    assert_match "libs/arm64-v8a/magpie.bin", listing
    entry = "resources/resfile/resources/app"
    config = JSON.parse(shell_output("unzip -p #{hap} #{entry}/config.json"))
    assert_equal true, config.fetch("embedded")
    refute config.key?("backend")
    assert_match "#{entry}/connect.html", listing
    assert_match "#{entry}/shared-web.cjs", listing
    assert_match "#{entry}/tray.cjs", listing
    assert_match "#{entry}/active-sessions.cjs", listing
    assert_match "#{entry}/quit-confirmation.cjs", listing
    package = JSON.parse(shell_output("unzip -p #{hap} #{entry}/package.json"))
    assert_equal version.to_s, package.fetch("version")

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.magpie", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 1_068
    permissions = module_json.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }.sort
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE],
                 permissions
    refute_includes permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    refute_includes permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_includes module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/magpie.bin"

    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
       ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |permission|
      assert_includes acl_permissions, permission
    end
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_equal module_json.fetch("module").except("requestPermissions"),
                 acl_module.fetch("module").except("requestPermissions")

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    refute_includes bytecode, "ACCESS_USER_FULL_DISK"
    refute_includes bytecode, "PermissionGuide"

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/magpie-desktop/app/main.cjs"
    package_spec = JSON.parse((tap_root/"Resources/magpie-desktop/app-package.json").read)
    assert_equal "libexec/magpie-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal "magpie.bin", package_spec.fetch("cli").first.fetch("name")
    assert_nil package_spec["module_overlay"]
    sideload_permissions = package_spec.fetch("sideload_permissions").sort
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE],
                 sideload_permissions
    refute_includes sideload_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    tests = tap_root/"Resources/magpie-desktop/tests"
    system "node", "--test", tap_root/"Resources/_shared/electron-tray-close.test.cjs",
           tests/"shared-web.test.cjs", tests/"shell-start.test.cjs"
    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "MAGPIE_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node", tests/"personalize.test.cjs"
    end
  end
end
