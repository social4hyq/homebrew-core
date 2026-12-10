class OpencodeDesktop < Formula
  desc "Desktop shell for the OpenCode agent (Electron window on opencode service)"
  homepage "https://opencode.ai"
  url "https://github.com/anomalyco/opencode/archive/refs/tags/v2.4.5.tar.gz"
  sha256 "053bcf461a4a9e9fdaa61a78e3b184689da1dbf91bded696b6dc29cd4843a20f"
  # Tap-authored shell sources (MIT) on the CPF-Electron runtime (mixed
  # MIT/BSD/LGPL).
  license :cannot_represent
  revision 3

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    throttle days: 1
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/opencode-desktop-v2.4.5-r4"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "f28db5312709caecf2afa3f154f6484ffadb70e7fd74fdd59d5ae8fb4cfb19b9"
  end

  depends_on "gnu-tar" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "curl"
  depends_on "node"
  depends_on "ohos-sdk-toolchains"
  depends_on "opencode"
  depends_on "unzip"
  depends_on "zip"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/hap-app/quit-confirmation.test.cjs
    Resources/_shared/waiting-page/render-waiting.cjs
    Resources/_shared/waiting-page/waiting.html.in
    Resources/opencode-desktop/app-package.json
    Resources/opencode-desktop/app/config.json
    Resources/opencode-desktop/app/main.cjs
    Resources/opencode-desktop/app/personalize.cjs
    Resources/opencode-desktop/app/package.json
    Resources/opencode-desktop/app/tray.cjs
    Resources/opencode-desktop/app/waiting.json
    Resources/opencode-desktop/assets/icon.png
    Resources/opencode-desktop/assets/tray-icon.png
    Resources/opencode-desktop/embedded/backend.cjs
    Resources/opencode-desktop/embedded/main.cjs
    Resources/opencode-desktop/tests/close-handler.test.cjs
    Resources/opencode-desktop/tests/personalize.test.cjs
    Resources/opencode-desktop/tests/tray.test.cjs
  ].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image;
  # ohos-hap-clt stage verifies the SHA-256 and lays it out for the build.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/opencode-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[main.cjs tray.cjs config.json].each do |name|
      cp res/"app"/name, app/name
    end
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    package = JSON.parse((res/"app/package.json").read)
    (app/"package.json").write JSON.generate(package.merge("version" => version.to_s))
    system "node", tap_root/"Resources/_shared/waiting-page/render-waiting.cjs",
           tap_root/"Resources/_shared/waiting-page/waiting.html.in",
           res/"app/waiting.json", app/"waiting.html"

    cp res/"assets/icon.png", app/"app-icon.png"
    cp res/"assets/tray-icon.png", app/"tray-icon.png"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.opencode"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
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
        when "app_name", "EntryAbility_label" then entry["value"] = "OpenCode"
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
                      {
                        "name": "ohos.permission.MICROPHONE",
                        "reason": "$string:microphone",
                        "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" },
                      }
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

    # The opencode source root is an ES module ("type": "module"). The staged
    # CLT sits under that root, so Node would treat the CommonJS hvigorw.js as
    # ESM. Pin the CLT subtree back to CommonJS with a nearest package.json.
    (clt/"package.json").write JSON.generate("type" => "commonjs")

    # ohpm and ohos_packing_tool need the staged SDK libraries on the search
    # path; the hvigor wrapper extends this same value for the assemble step.
    # Resolve the clang runtime by glob so the pinned CLT's version may differ.
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    # The hvigor wrapper patches OHOS Node detection and HiLog logging that
    # were previously baked into the private image.
    # An oversized RLIMIT_NOFILE breaks the musl FD table in hvigor.
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install shell/"electron/build/default/outputs/default/electron-default-unsigned.hap" =>
                    "opencode-desktop-unsigned.hap"

    # The ACL variant also requests the two ACL-gated permissions; install swaps
    # it in when it can prepare an ACL-capable profile, so the shell may start
    # `opencode serve` and reach host user files.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"opencode-desktop-unsigned.hap", "module.json")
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

    # The HAP is delivered through app.json; deployment is explicit via
    # `ohos-app install opencode-desktop`.
    (pkgshare/"ohos").mkpath
    hap = libexec/"opencode-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "opencode-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/opencode-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/opencode-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "signing_profile" => "opencode-desktop-acl",
      "personalization" => {
        "protocol"    => 1,
        "plugin"      => "personalize.cjs",
        "config_root" => "$XDG_STATE_HOME/ohos-app/integrations/opencode-desktop",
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
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
    cp res/"app/personalize.cjs", pkgshare/"ohos/personalize.cjs"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install opencode-desktop --ensure-acl
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"opencode-app"

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/opencode-desktop", descriptor["id"]
    hap = libexec/"opencode-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.opencode", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal "opencode-desktop-acl", descriptor["signing_profile"]
    assert_equal "personalize.cjs", descriptor.dig("personalization", "plugin")
    assert_nil descriptor["assembly"]
    assert_path_exists pkgshare/"ohos/personalize.cjs"
    command = JSON.parse((tap_root/"Resources/opencode-desktop/app/waiting.json").read).fetch("command")
    assert_equal "ohos-app install opencode-desktop", command
    # The shared waiting page derives status/start commands from the last token.
    assert_equal "opencode-desktop", command.split.last
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    assert_match "libs/arm64-v8a/libelectron.so", shell_output("unzip -Z1 #{hap}")
    assert_match "onQuitRequest", shell_output("unzip -p #{hap} resources/resfile/resources/app/tray.cjs")
    assert_match "createQuitConfirmation",
                 shell_output("unzip -p #{hap} resources/resfile/resources/app/quit-confirmation.cjs")
    system "node", "--check", tap_root/"Resources/opencode-desktop/app/main.cjs"
    system "node", "--check", tap_root/"Resources/opencode-desktop/app/personalize.cjs"
    system "node", "--check", tap_root/"Resources/opencode-desktop/embedded/main.cjs"
    system "node", "--check", tap_root/"Resources/opencode-desktop/embedded/backend.cjs"
    package_spec = JSON.parse((tap_root/"Resources/opencode-desktop/app-package.json").read)
    assert_equal "libexec/opencode-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal "opencode.bin", package_spec.fetch("cli").first.fetch("name")
    assert_equal "share/opencode-desktop/module-acl.json",
                 package_spec.dig("module_overlay", "path")
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort
    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "OPENCODE_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node",
             tap_root/"Resources/opencode-desktop/tests/personalize.test.cjs"
    end
    system "node", "--test", tap_root/"Resources/opencode-desktop/tests/tray.test.cjs"
    system "node", "--test", tap_root/"Resources/opencode-desktop/tests/close-handler.test.cjs"
    system "node", "--test", tap_root/"Resources/_shared/hap-app/quit-confirmation.test.cjs"
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal version.to_s, package.fetch("version")
    profile = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal version.to_s, profile.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    permissions = profile.fetch("module").fetch("requestPermissions")
                         .map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], permissions.sort
    system "unzip", "-tq", hap
  end
end
