class BrewuiDesktop < Formula
  desc "BrewUI Homebrew GUI for HarmonyOS PC, as a pure-ArkTS HAP"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Tap-owned ArkTS source under Resources/brewui-desktop/app: install() copies
  # from the checked-out tap without depending on any external GitHub repository.
  url "https://github.com/social4hyq/homebrew-core/archive/14e87df0dc801e445c30bcc1f9583dc26e816f7e.tar.gz"
  version "0.4.0"
  revision 1
  sha256 "885654691d14b1d52517f70c91704a72f064a7b2328d8dc99711ec7176d2e181"
  license "MIT"

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/brewui-desktop-v0.4.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "cd5e27e3ef309fe91e9565f3814021b38cf4b22b50553d58b237a02364dc25be"
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "brew-services"
  depends_on "ohos-app"
  depends_on "ohos-sdk-toolchains"
  depends_on "rust" => :build

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  RESOURCE_FILES = %w[
    Resources/brewui-desktop/app-package.json
    Resources/brewui-desktop/personalize/prepare.cjs
    Resources/brewui-desktop/app/.gitignore
    Resources/brewui-desktop/app/AppScope/app.json5
    Resources/brewui-desktop/app/AppScope/resources/base/element/string.json
    Resources/brewui-desktop/app/AppScope/resources/base/media/background.png
    Resources/brewui-desktop/app/AppScope/resources/base/media/foreground.png
    Resources/brewui-desktop/app/AppScope/resources/base/media/layered_image.json
    Resources/brewui-desktop/app/AppScope/resources/base/media/startIcon.png
    Resources/brewui-desktop/app/README.md
    Resources/brewui-desktop/app/build-all.sh
    Resources/brewui-desktop/app/build-profile.json5
    Resources/brewui-desktop/app/build-so.sh
    Resources/brewui-desktop/app/code-linter.json5
    Resources/brewui-desktop/app/entry/.gitignore
    Resources/brewui-desktop/app/entry/build-profile.json5
    Resources/brewui-desktop/app/entry/hvigorfile.ts
    Resources/brewui-desktop/app/entry/obfuscation-rules.txt
    Resources/brewui-desktop/app/entry/oh-package.json5
    Resources/brewui-desktop/app/entry/src/main/cpp/CMakeLists.txt
    Resources/brewui-desktop/app/entry/src/main/cpp/brewui_bridge.c
    Resources/brewui-desktop/app/entry/src/main/cpp/types/libbrewui_bridge/index.d.ts
    Resources/brewui-desktop/app/entry/src/main/ets/components/DesktopAppsPage.ets
    Resources/brewui-desktop/app/entry/src/main/ets/components/OtherPages.ets
    Resources/brewui-desktop/app/entry/src/main/ets/components/PackagePages.ets
    Resources/brewui-desktop/app/entry/src/main/ets/components/PageChrome.ets
    Resources/brewui-desktop/app/entry/src/main/ets/components/Shell.ets
    Resources/brewui-desktop/app/entry/src/main/ets/data/BrewCatalogue.ets
    Resources/brewui-desktop/app/entry/src/main/ets/data/BrewDownloads.ets
    Resources/brewui-desktop/app/entry/src/main/ets/data/BrewHost.ets
    Resources/brewui-desktop/app/entry/src/main/ets/data/BrewRunner.ets
    Resources/brewui-desktop/app/entry/src/main/ets/data/I18n.ets
    Resources/brewui-desktop/app/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/brewui-desktop/app/entry/src/main/ets/entrybackupability/EntryBackupAbility.ets
    Resources/brewui-desktop/app/entry/src/main/ets/pages/Index.ets
    Resources/brewui-desktop/app/entry/src/main/ets/theme/Appearance.ets
    Resources/brewui-desktop/app/entry/src/main/ets/theme/Tokens.ets
    Resources/brewui-desktop/app/entry/src/main/module.json5
    Resources/brewui-desktop/app/entry/src/main/resources/base/element/color.json
    Resources/brewui-desktop/app/entry/src/main/resources/base/element/float.json
    Resources/brewui-desktop/app/entry/src/main/resources/base/element/string.json
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/background.png
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/foreground.png
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/layered_image.json
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/startIcon.png
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/tray_black.png
    Resources/brewui-desktop/app/entry/src/main/resources/base/media/tray_white.png
    Resources/brewui-desktop/app/entry/src/main/resources/base/profile/backup_config.json
    Resources/brewui-desktop/app/entry/src/main/resources/base/profile/main_pages.json
    Resources/brewui-desktop/app/entry/src/main/resources/dark/element/color.json
    Resources/brewui-desktop/app/hvigor/hvigor-config.json5
    Resources/brewui-desktop/app/hvigorfile.ts
    Resources/brewui-desktop/app/oh-package-lock.json5
    Resources/brewui-desktop/app/oh-package.json5
    Resources/brewui-desktop/app/scripts/brewui-host-up
    Resources/brewui-desktop/host/Cargo.lock
    Resources/brewui-desktop/host/Cargo.toml
    Resources/brewui-desktop/host/src/main.rs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      next unless file.start_with?("Resources/brewui-desktop/app/")

      dst = buildpath/Pathname(file).relative_path_from(Pathname("Resources/brewui-desktop/app"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # Write the formula version and a monotonic versionCode before assembling the package.
    app_scope = buildpath/"AppScope/app.json5"
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
    inreplace app_scope, /"versionCode":\s*\d+/, "\"versionCode\": #{version_code}"
    inreplace app_scope, /"versionName":\s*"[^"]+"/, "\"versionName\": \"#{version}\""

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

    system "node", clt/"ohpm/bin/pm-cli.js", "install"
    system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
           "--mode", "module", "-p", "product=default", "--no-daemon"

    hap = Pathname("entry/build/default/outputs/default/entry-default-unsigned.hap").expand_path

    libexec.install hap => "brewui-desktop-unsigned.hap"

    # Build the allowlisted execution host as a native Rust binary. The HAP
    # only needs this binary at runtime; Python is not a runtime dependency.
    host_src = buildpath/"brewui-host-src"
    %w[
      Resources/brewui-desktop/host/Cargo.lock
      Resources/brewui-desktop/host/Cargo.toml
      Resources/brewui-desktop/host/src/main.rs
    ].each do |file|
      dst = host_src/Pathname(file).relative_path_from(Pathname("Resources/brewui-desktop/host"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end
    ENV.delete("RUSTC_WRAPPER")
    cd host_src do
      system "cargo", "install", *std_cargo_args
    end

    module_json = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", libexec/"brewui-desktop-unsigned.hap", "module.json"),
    )

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install brewui-desktop`. The host bridge ships separately.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"brewui-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "brewui-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/brewui-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/brewui-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "entry", "ability" => "EntryAbility" },
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
      "variants"        => {
        "default"     => "basic",
        "definitions" => { "basic" => {} },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    cp tap_root/"Resources/brewui-desktop/personalize/prepare.cjs", pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  service do
    run [opt_bin/"brewui-host"]
    environment_variables TMPDIR: "/data/storage/el2/base/cache"
    log_path var/"log/brewui-host.log"
    error_log_path var/"log/brewui-host.log"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install brewui-desktop --ensure-acl
    EOS
  end

  test do
    # Only the HAP, descriptor, and native Rust host bridge are delivered.
    host_help = shell_output("#{bin}/brewui-host --help")
    assert_match "--pair", host_help
    assert_match "--register-harbor", host_help
    refute_path_exists libexec/"brewui-host.py"
    assert_predicate bin/"brewui-host", :executable?

    # Descriptor schema, id and digest must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/brewui-desktop", descriptor["id"]
    hap = libexec/"brewui-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.brewui", descriptor.dig("artifact", "bundle_id")
    assert_equal "basic", descriptor.dig("variants", "default")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    assert_path_exists hap
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    assert_equal ["ohos.permission.INTERNET"],
                 module_json.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal "com.social4hyq.brewui", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
  end
end
