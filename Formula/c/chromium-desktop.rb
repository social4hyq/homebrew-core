class ChromiumDesktop < Formula
  desc "Chromium 158 desktop browser with CDP for Playwright"
  homepage "https://github.com/nimmi114514/chromium-desktop-ohos"
  url "https://github.com/nimmi114514/chromium-desktop-ohos/archive/refs/tags/v1.1.3.tar.gz"
  sha256 "96725c5992a1b68d03f6d07bae170e992e9c8ae9b328400a5763e852e5a866ca"
  license "BSD-3-Clause"
  revision 5

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    throttle days: 1
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/chromium-desktop-v1.1.3-r8"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "b8cec5ae9f03576712b77584e0d8492581a34dd6524a7660500df6af6611d3d9"
  end

  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zip" => [:build, :test]
  depends_on "node"

  # The HarmonyOS native port compiles Chromium's C++ engine separately; the
  # matching v1.1.3 unsigned release HAP supplies only the prebuilt native
  # libraries and resource paks, while the HAP itself is built from source.
  resource "chromium-runtime" do
    url "https://github.com/nimmi114514/chromium-desktop-ohos/releases/download/v1.1.3/Chromium_desktop_unsigned.hap"
    sha256 "cbd9365c7510cd890376aae4b668fd293ac5f3ac3b66a4038d30c3c7c882e975"
  end

  # Publicly mirrored official CLT; ohos-hap-clt verifies and stages it.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  patch do
    file "Patches/chromium-desktop/ohos/bundle-name.patch"
  end

  patch do
    file "Patches/chromium-desktop/ohos/cdp-default-args.patch"
  end

  patch do
    file "Patches/chromium-desktop/ohos/headless-support.patch"
  end

  # system_basic permissions that require an ACL-bearing provisioning profile.
  # basic keeps them out so an ordinary debug profile can sign and install it;
  # module-acl.json carries the full manifest for the acl variant.
  ACL_PERMISSIONS = %w[
    ohos.permission.ACCESS_FIDO2_ONLINEAUTH
    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
    ohos.permission.READ_PASTEBOARD
    ohos.permission.SYSTEM_FLOAT_WINDOW
    ohos.permission.WEB_NATIVE_MESSAGING
  ].freeze

  RESOURCE_FILES = %w[
    Resources/chromium-desktop/app-package.json
    Resources/chromium-desktop/playwright/install-launcher.cjs
    Resources/chromium-desktop/playwright/pw-ohos-shim.cjs
    Resources/chromium-desktop/playwright/pw-pipe-bridge.cjs
  ].freeze

  def retrying(attempts = 3)
    tries = 0
    begin
      yield
    rescue BuildError
      tries += 1
      raise if tries >= attempts

      sleep 30
      retry
    end
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/chromium-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("social4hyq/core/ohos-hap-clt")/"ohos-hap-clt"
    clt_archive = resource("command-line-tools")
    clt_archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, clt_archive.cached_download.to_s
    (clt/"package.json").write "{\"type\":\"commonjs\"}\n"

    runtime_hap = resource("chromium-runtime")
    runtime_hap.fetch
    runtime_dir = buildpath/"chromium-runtime-hap"
    runtime_dir.mkpath
    system "unzip", "-q", runtime_hap.cached_download.to_s,
           "libs/arm64-v8a/*.so", "resources/resfile/*", "-d", runtime_dir.to_s

    lib_dir = buildpath/"chromium/libs/arm64-v8a"
    lib_dir.mkpath
    %w[libadapter.so libchrome_main_web.so].each do |name|
      src_lib = runtime_dir/"libs/arm64-v8a"/name
      odie "runtime HAP missing #{name}" unless src_lib.file?
      cp src_lib, lib_dir/name
    end
    resfile_target = buildpath/"web_engine/src/main/resources/resfile"
    resfile_target.mkpath
    cp_r "#{runtime_dir}/resources/resfile/.", resfile_target

    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 8) && minor.between?(0, 249) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace "AppScope/app.json5", /"versionCode": \d+/, "\"versionCode\": #{version_code}"
    inreplace "AppScope/app.json5", /"versionName": "[^"]+"/, "\"versionName\": \"#{version}\""

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    # An oversized RLIMIT_NOFILE breaks the musl FD table in hvigor.
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    retrying do
      system "node", (clt/"ohpm/bin/pm-cli.js").to_s, "install", "--all"
    end
    system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
           "--mode", "module", "-p", "module=chromium@default",
           "-p", "product=default", "-p", "buildMode=release", "--no-daemon"

    built_hap = buildpath/"chromium/build/default/outputs/default/chromium-default-unsigned.hap"
    odie "hvigor did not produce #{built_hap}" unless built_hap.file?

    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", built_hap.to_s, "module.json"))
    pkgshare.mkpath
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    basic_module = JSON.parse(JSON.generate(module_json))
    basic_module.fetch("module").fetch("requestPermissions")
                .reject! { |permission| ACL_PERMISSIONS.include?(permission["name"]) }
    libexec.mkpath
    hap_file = libexec/"chromium-desktop-unsigned.hap"
    cp built_hap, hap_file
    manifest_dir = buildpath/"basic-manifest"
    manifest_dir.mkpath
    (manifest_dir/"module.json").write JSON.generate(basic_module)
    cd manifest_dir do
      system "zip", "-q", hap_file.to_s, "module.json"
    end

    playwright_share = pkgshare/"playwright"
    playwright_share.mkpath
    Dir[(res/"playwright/*").to_s].each { |path| cp path, playwright_share }

    (bin/"chromium-pw-setup").write <<~SH
      #!/bin/sh
      export PATH="#{formula_opt_bin("node")}:$HOME/.harmonybrew/bin:$PATH"
      exec "#{formula_opt_bin("node")}/node" "#{opt_pkgshare}/playwright/install-launcher.cjs" "$@"
    SH
    chmod 0755, bin/"chromium-pw-setup"

    (bin/"chromium-pw").write <<~SH
      #!/bin/sh
      export PATH="#{formula_opt_bin("node")}:$PATH"
      export NODE_OPTIONS="--require #{opt_pkgshare}/playwright/pw-ohos-shim.cjs${NODE_OPTIONS:+ $NODE_OPTIONS}"
      export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
      export PW_OHOS_BUNDLE_ID="${PW_OHOS_BUNDLE_ID:-com.social4hyq.chromium}"
      if [ "${1:-}" = "node" ]; then
        shift
        exec "#{formula_opt_bin("node")}/node" "$@"
      fi
      if [ -x ./node_modules/.bin/playwright ]; then
        exec ./node_modules/.bin/playwright "$@"
      fi
      if command -v playwright >/dev/null 2>&1; then
        exec playwright "$@"
      fi
      echo "playwright CLI not found; run: npm install -D playwright" >&2
      exit 127
    SH
    chmod 0755, bin/"chromium-pw"

    app_manifest = basic_module.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "chromium-desktop: HAP versionName does not match formula"
    end
    (pkgshare/"ohos").mkpath
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/chromium-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/chromium-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_file).hexdigest,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "chromium", "ability" => "EntryAbility" },
      "signing_profile" => "chromium-desktop",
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
  end

  def caveats
    <<~EOS
      Install the HAP (requires social4hyq/core/ohos-app):
        ohos-app install chromium-desktop --start    # default acl variant (full JIT/Wasm/Playwright)
        ohos-app install chromium-desktop --variant basic  # basic variant, no ACL needed

      The default acl variant includes the 5 ACL permissions (WebAssembly/JIT,
      restricted clipboard/FIDO2, etc.) and refreshes the signing profile
      automatically; use --variant basic if you cannot grant ACL permissions.
      CDP listens on 127.0.0.1:9222.

      To use a DeveloperID profile for com.social4hyq.chromium without Huawei login:
        ohos-hap profile add chromium-desktop --keystore <p12> --cert <cer> --p7b <p7b> \\
          --alias <alias> --store-password-ref env:<VAR> --bundle-id com.social4hyq.chromium
        ohos-app install chromium-desktop --signing-profile chromium-desktop --variant acl

      Playwright (official npm playwright / @playwright/test, unmodified):
        cd your-project && npm install -D playwright @playwright/test
        chromium-pw-setup                  # install launch shims for this Playwright's revisions
        chromium-pw test                   # run @playwright/test via upstream CLI
        chromium-pw screenshot <url> out.png
        chromium-pw node script.js         # run a library script using chromium.launch()
      For plain "node script.js" or IDE terminals, source the env shim first:
        source ~/.config/chromium-desktop/pw-env.sh

      chromium.launch() and the test runner use the pipe bridge (with downloads
      relayed over CDP); connectOverCDP("http://127.0.0.1:9222") also works directly.
      headless: true and headless: false launches run in dedicated slot processes
      (separate profiles; headed launches get their own visible window) leased via
      a loopback control service inside the HAP, with background warm prewarming
      for fast repeat launches. Set PW_OHOS_HEADED_SHARED_GUI=1 for the old shared
      9222 GUI behavior. launchPersistentContext warm-reuses its per-userDataDir
      profile slot and stores profile data inside the HAP sandbox. On PCs without
      developer mode (no aa / hdc), set PW_OHOS_NO_DEV_MODE=1 and open Chromium
      from the desktop launcher once if prompted; the bridge never calls aa or hdc.
    EOS
  end

  test do
    node_bin = formula_opt_bin("node")/"node"
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/chromium-desktop", descriptor["id"]
    hap = libexec/"chromium-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.chromium", descriptor.dig("artifact", "bundle_id")
    assert_equal "chromium", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal "chromium-desktop", descriptor["signing_profile"]
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "chromium", manifest.dig("module", "name")
    assert_equal "com.social4hyq.chromium", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 1010003

    permissions = manifest.dig("module", "requestPermissions").map { |permission| permission["name"] }
    ACL_PERMISSIONS.each { |name| refute_includes permissions, name }
    assert_includes permissions, "ohos.permission.INTERNET"
    assert_includes permissions, "ohos.permission.RUNNING_LOCK"
    abilities = manifest.dig("module", "abilities")
    hl_abilities = abilities.select { |a| a["name"].to_s.start_with?("HeadlessAbility") }
    assert_equal 8, hl_abilities.length
    hl1 = abilities.find { |a| a["name"] == "HeadlessAbility1" }
    assert_equal ":pw_hl_1", hl1["process"]
    refute hl1["exported"]
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |permission| permission["name"] }
    ACL_PERMISSIONS.each { |name| assert_includes acl_permissions, name }
    assert_equal acl_permissions.uniq.length, acl_permissions.length

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    spec = JSON.parse((tap_root/"Resources/chromium-desktop/app-package.json").read)
    assert_equal "libexec/chromium-desktop-unsigned.hap", spec.fetch("base_hap")
    assert_equal "com.social4hyq.chromium", spec.fetch("bundle_id")
    assert_equal "share/chromium-desktop/module-acl.json", spec.fetch("module_overlay")
    spec.fetch("sideload_permissions").each do |name|
      assert_includes acl_permissions, name
    end

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libadapter.so", listing
    assert_match "libs/arm64-v8a/libchrome_main_web.so", listing
    assert_match "ets/modules.abc", listing
    assert_match "resources/resfile/icudtl.dat", listing
    assert_match "resources/resfile/snapshot_blob.bin", listing
    bytecode = Utils.safe_popen_read("unzip", "-p", hap.to_s, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "remote-debugging-port=9222"
    assert_includes bytecode, "chromium-pw-headless-ctrl"
    assert_includes bytecode, "lease-renew"
    assert_includes bytecode, "pwHeaded"
    assert_includes (pkgshare/"playwright/pw-pipe-bridge.cjs").read, "chromium-pw-headless-ctrl"
    assert_includes (pkgshare/"playwright/pw-pipe-bridge.cjs").read, "/lease"
    assert_includes spec.fetch("sideload_permissions"), "ohos.permission.RUNNING_LOCK"

    Dir[(pkgshare/"playwright/*.cjs").to_s].each do |script|
      system node_bin.to_s, "--check", script
    end
    platform = shell_output("#{node_bin} --require #{pkgshare}/playwright/pw-ohos-shim.cjs -p process.platform").strip
    assert_includes %w[linux darwin], platform

    fixture_browsers = testpath/"browsers.json"
    fixture_browsers.write <<~JSON
      {"browsers":[{"name":"chromium","revision":"1111"},
       {"name":"chromium-headless-shell","revision":"2222"},
       {"name":"ffmpeg","revision":"3333"}]}
    JSON
    fake_ffmpeg = testpath/"ffmpeg"
    fake_ffmpeg.write "#!/bin/sh\nexit 0\n"
    fake_ffmpeg.chmod 0755
    registry_dir = testpath/"registry"
    env_file = testpath/"env.sh"
    ENV["PLAYWRIGHT_BROWSERS_PATH"] = registry_dir.to_s
    ENV["PW_OHOS_FFMPEG_BIN"] = fake_ffmpeg.to_s
    system bin/"chromium-pw-setup", "--browsers-json", fixture_browsers.to_s, "--env-out", env_file.to_s
    ENV.delete("PLAYWRIGHT_BROWSERS_PATH")
    ENV.delete("PW_OHOS_FFMPEG_BIN")

    chrome_stub = registry_dir/"chromium-1111/chrome-linux-arm64/chrome"
    shell_stub = registry_dir/"chromium_headless_shell-2222/chrome-headless-shell-linux-arm64/chrome-headless-shell"
    assert_predicate chrome_stub, :executable?
    assert_predicate shell_stub, :executable?
    assert_includes chrome_stub.read, (opt_pkgshare/"playwright/pw-pipe-bridge.cjs").to_s
    assert_path_exists registry_dir/"ffmpeg-3333/ffmpeg-linux"
    assert_includes env_file.read, (opt_pkgshare/"playwright/pw-ohos-shim.cjs").to_s
    assert_equal "linux", shell_output("#{bin}/chromium-pw node -p process.platform").strip

    auto_proj = testpath/"auto-proj"
    (auto_proj/"node_modules/playwright-core").mkpath
    (auto_proj/"node_modules/playwright-core/browsers.json").write fixture_browsers.read
    (auto_proj/"sub/dir").mkpath
    auto_registry = testpath/"auto-registry"
    auto_env = testpath/"auto-env.sh"
    ENV["PLAYWRIGHT_BROWSERS_PATH"] = auto_registry.to_s
    ENV["PW_OHOS_FFMPEG_BIN"] = fake_ffmpeg.to_s
    cd auto_proj/"sub/dir" do
      system bin/"chromium-pw-setup", "--env-out", auto_env.to_s
    end
    ENV.delete("PLAYWRIGHT_BROWSERS_PATH")
    ENV.delete("PW_OHOS_FFMPEG_BIN")
    assert_predicate auto_registry/"chromium-1111/chrome-linux-arm64/chrome", :executable?

    fake_pw_dir = testpath/"pw-bin"
    fake_pw_dir.mkpath
    (fake_pw_dir/"playwright").write <<~SH
      #!/bin/sh
      echo "$PW_OHOS_BUNDLE_ID|$PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD|$NODE_OPTIONS"
    SH
    (fake_pw_dir/"playwright").chmod 0755
    probe = shell_output("PATH=#{fake_pw_dir}:$PATH #{bin}/chromium-pw --version")
    assert_includes probe, "com.social4hyq.chromium|1|--require #{opt_pkgshare}/playwright/pw-ohos-shim.cjs"
  end
end
