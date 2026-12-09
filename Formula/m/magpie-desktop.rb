class MagpieDesktop < Formula
  desc "Desktop shell for the Magpie model gateway"
  homepage "https://github.com/yetone/magpie"
  url "https://github.com/yetone/magpie/archive/refs/tags/v0.1.5916.tar.gz"
  sha256 "47c4265b0988c508d616890cf30fc4efcf026db2d91f034fef3679f99b3c2996"
  # The unsigned HAP combines the MIT-licensed Magpie UI with the
  # CPF-Electron runtime (mixed MIT/BSD/LGPL).
  license :cannot_represent
  revision 1

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/magpie-desktop-v0.1.5916-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "d2cbfd2c3080cd84dfd14b469c3def79d799bab5b3e1d3be8a7be3f98f46ceec"
  end

  depends_on "gnu-tar" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "node"
  depends_on "ohos-sdk-toolchains"
  depends_on "social4hyq/core/magpie"
  depends_on "unzip"
  depends_on "zip"

  resource "electron-ohos" do
    url "https://github.com/social4hyq/homebrew-core/releases/download/electron-ohos-v37.2.1-20260429.5/v37.2.1-openharmony-arm64.zip"
    sha256 "2a1421f6219ac760092aecb4a82bf5ab49b19918f23edec5a9420d1b41eea9e8"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/magpie-desktop/app-package.json
    Resources/magpie-desktop/app/config.json
    Resources/magpie-desktop/app/connect.html
    Resources/magpie-desktop/app/main.cjs
    Resources/magpie-desktop/app/package.json
    Resources/magpie-desktop/app/shared-web.cjs
    Resources/magpie-desktop/embedded/main.cjs
    Resources/magpie-desktop/embedded/status.html
    Resources/magpie-desktop/personalize/prepare.cjs
    Resources/magpie-desktop/tests/close-handler.test.cjs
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
    system "tar", "-xzf", buildpath/"libelectron_138.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    # CPF-Electron 37.2.1 dispatches child processes through
    # TryStartNativeChildProcess; that native-child sandbox rejects
    # dlopen(libadapter.so) with EACCES. Retarget the call to
    # StartLegacyChildProcess, which takes the same first two arguments.
    adapter = shell/"electron/libs/arm64-v8a/libadapter.so"
    case adapter.binread(4, 0x1fc2d4)
    when "\xEC\x01\x00\x94".b
      # already patched
    when "\xAF\xDB\x01\x94".b
      adapter.open("r+b") do |f|
        f.seek(0x1fc2d4)
        f.write("\xEC\x01\x00\x94".b)
      end
    else
      odie "unexpected libadapter.so build; refresh the legacy-childprocess patch"
    end

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[main.cjs config.json connect.html shared-web.cjs].each do |name|
      cp res/"app"/name, app/name
    end
    package = JSON.parse((res/"app/package.json").read)
    (app/"package.json").write JSON.generate(package.merge("version" => version.to_s))

    icon = buildpath/"internal/gui/icon-256.png"
    cp icon, app/"tray-icon.png"
    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                           '"bundleName": "com.social4hyq.magpie"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    # The Electron template version is not useful on a device: write the
    # upstream tag version and a monotonic versionCode into the HAP.
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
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

    # Trim ACL-gated permissions local auto-signing cannot grant; the shell
    # only needs loopback HTTP.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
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

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install shell/"electron/build/default/outputs/default/electron-default-unsigned.hap" =>
                    "magpie-desktop-unsigned.hap"

    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"magpie-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    # READ_PASTEBOARD is required for pasting into the shell.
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
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.magpie", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    system "unzip", "-tq", hap
    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    entry = "resources/resfile/resources/app"
    assert_match "#{entry}/connect.html", listing
    assert_match "#{entry}/shared-web.cjs", listing
    package = JSON.parse(shell_output("unzip -p #{hap} #{entry}/package.json"))
    assert_equal version.to_s, package.fetch("version")

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.magpie", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE],
                 module_json.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }.sort

    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
       ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |permission|
      assert_includes acl_permissions, permission
    end

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/magpie-desktop/embedded/main.cjs"
    package_spec = JSON.parse((tap_root/"Resources/magpie-desktop/app-package.json").read)
    assert_equal "libexec/magpie-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal "magpie.bin", package_spec.fetch("cli").first.fetch("name")
    assert_equal "share/magpie-desktop/module-acl.json",
                 package_spec.dig("module_overlay", "path")
    tests = tap_root/"Resources/magpie-desktop/tests"
    system "node", "--test", tests/"close-handler.test.cjs", tests/"shared-web.test.cjs",
           tests/"shell-start.test.cjs"
    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "MAGPIE_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node", tests/"personalize.test.cjs"
    end
  end
end
