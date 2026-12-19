class T3CodeDesktop < Formula
  desc "OpenHarmony web client for a local T3 Code server"
  homepage "https://github.com/pingdotgg/t3code"
  url "https://github.com/pingdotgg/t3code/archive/refs/tags/v0.1.16.tar.gz"
  sha256 "420cd72c3da43248364146d874b0e537da1f7a6cb2173c6d98a9dad488e0cf1d"
  # The unsigned HAP combines the MIT-licensed client shell with CPF-Electron.
  license :cannot_represent
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/t3-code-desktop-v0.1.16-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "6c9f56bcf9983771f0034b34f38277dabc5335f1d476ca33f923a01fe7e6464c"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zip" => :build
  depends_on "ohos-app"
  depends_on "ohos-sdk-toolchains"
  depends_on "t3-code-cli"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/hap-app/electron-tray-close.ets
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/hap-app/window-tray.cjs
    Resources/_shared/hap-app/window-tray.test.cjs
    Resources/t3-code-desktop/app-package.json
    Resources/t3-code-desktop/app/backend.cjs
    Resources/t3-code-desktop/app/main.cjs
    Resources/t3-code-desktop/app/package.json
    Resources/t3-code-desktop/app/pairing.cjs
    Resources/t3-code-desktop/app/waiting.html
    Resources/t3-code-desktop/embedded/main.cjs
    Resources/t3-code-desktop/embedded/native-preload.cjs
    Resources/t3-code-desktop/embedded/waiting.html
    Resources/t3-code-desktop/personalize/prepare.cjs
    Resources/t3-code-desktop/tests/backend.test.cjs
    Resources/t3-code-desktop/tests/pairing.test.cjs
    Resources/t3-code-desktop/tests/personalize.test.cjs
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
    tray_handler = shell/"web_engine/src/main/ets/utils/TrayCloseHandler.ets"
    odie "upstream added TrayCloseHandler; review the shared handler" if tray_handler.exist?
    cp tap_root/"Resources/_shared/hap-app/electron-tray-close.ets", tray_handler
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
    cp tap_root/"Resources/_shared/hap-app/window-tray.cjs", app
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.t3code"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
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

    # The CI SDK has no signing profile; the HAP remains unsigned in the bottle.
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" }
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
    libexec.install hap => "t3-code-desktop-unsigned.hap"
    manifest_json = Utils.safe_popen_read("unzip", "-p", libexec/"t3-code-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(manifest_json)
    app_manifest = module_json.fetch("app")
    (pkgshare/"ohos").mkpath
    acl_module_json = JSON.parse(manifest_json)
    acl_permissions = acl_module_json.fetch("module").fetch("requestPermissions")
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
    descriptor["personalization"] = { "protocol" => 1, "plugin" => "personalize/prepare.cjs" }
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
    (pkgshare/"ohos/personalize").mkpath
    cp res/"personalize/prepare.cjs", pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install t3-code-desktop --ensure-acl
    EOS
  end

  test do
    refute_path_exists bin/"t3-code-desktop"
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"t3-code-desktop-unsigned.hap"
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))

    assert_equal "social4hyq/core/t3-code-desktop", descriptor["id"]
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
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
    assert_equal "electron", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")

    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/libelectron.so
      resources/resfile/resources/app/backend.cjs
      resources/resfile/resources/app/main.cjs
      resources/resfile/resources/app/pairing.cjs
      resources/resfile/resources/app/waiting.html
      resources/resfile/resources/app/app-icon.png
      resources/resfile/resources/app/window-tray.cjs
      resources/resfile/resources/app/quit-confirmation.cjs
    ].each { |entry| assert_match entry, listing }
    module_data = module_json.fetch("module")
    permissions = module_data.fetch("requestPermissions").map do |permission|
      permission.fetch("name")
    end
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET], permissions.sort

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/t3-code-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/t3-code-desktop/embedded/main.cjs"
    system "node", "--check", tap_root/"Resources/t3-code-desktop/embedded/native-preload.cjs"
    system "unzip", "-q", hap, "resources/resfile/resources/app/window-tray.cjs"
    system "node", tap_root/"Resources/_shared/hap-app/window-tray.test.cjs",
           testpath/"resources/resfile/resources/app/window-tray.cjs"
    system "node", "--check", tap_root/"Resources/t3-code-desktop/app/backend.cjs"
    %w[backend pairing personalize].each do |test_file|
      system "node", "--test", tap_root/"Resources/t3-code-desktop/tests/#{test_file}.test.cjs"
    end
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    # The embedded package stages the hoisted CLI tree from the dependency keg
    # and copies the two native addons into the signed libs directory; make
    # sure those packer inputs exist in the installed keg.
    package_spec = JSON.parse((tap_root/"Resources/t3-code-desktop/app-package.json").read)
    assert_equal "libexec/t3-code-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal "share/t3-code-desktop/ohos/module-acl.json",
                 package_spec.dig("module_overlay", "path")
    assert_equal %w[node.bin], package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    assert_equal %w[pty.node ffi-rs.openharmony-arm64.node],
                 package_spec.fetch("libs").map { |entry| entry.fetch("name") }
    assert_equal "t3", package_spec.fetch("trees").first.fetch("target")
    assert_equal %w[backend.cjs main.cjs native-preload.cjs waiting.html],
                 package_spec.fetch("app_files").map { |entry| entry.fetch("target") }
    cli_prefix = formula_opt_prefix("t3-code-cli")
    package_spec.fetch("libs").each do |entry|
      assert_path_exists cli_prefix/entry.fetch("path")
    end

    system "unzip", "-tq", hap
  end
end
