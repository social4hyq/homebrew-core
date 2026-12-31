class BrewuiDesktop < Formula
  desc "BrewUI Homebrew GUI for HarmonyOS PC, built with GPUI"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Tap-owned GPUI interface and ArkTS shell under Resources/brewui-desktop:
  # install() copies from the checked-out tap without external GitHub repositories.
  url "https://github.com/social4hyq/homebrew-core/archive/14e87df0dc801e445c30bcc1f9583dc26e816f7e.tar.gz"
  version "0.4.0"
  sha256 "885654691d14b1d52517f70c91704a72f064a7b2328d8dc99711ec7176d2e181"
  license "MIT"
  revision 57

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/brewui-desktop-v0.4.0-r60"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "ec88cc81d488462c325ee555b09393389e4deed53cc8cb1066c7518ad9fa201d"
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "rust" => [:build, :test]
  depends_on "unzip" => [:build, :test]
  depends_on "brew-services"
  depends_on "ohos-app"

  patch_root = Pathname(__dir__).parent.parent

  # GPUI + OHOS platform crates pinned to the Herdr-proven versions. The patches
  # carry the OHOS input/IME/text/renderer fixes for this crate set.
  resource "gpui-pre" do
    url "https://static.crates.io/crates/gpui-pre/gpui-pre-0.3.14.crate"
    sha256 "ab22c23c1304a0b3f34f64568f59a4ce2abbfab3727273a90c66b37924d31089"

    Dir[(patch_root/"Patches/brewui-desktop/gpui-pre/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  resource "gpui-ohos" do
    url "https://static.crates.io/crates/gpui-ohos/gpui-ohos-0.0.1-beta.0.crate"
    sha256 "77231f68750da0ae969c9b6d8054a82376ebcc522d0baff57a4a2bd434f331ce"

    Dir[(patch_root/"Patches/brewui-desktop/gpui-ohos/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.5.crate"
    sha256 "c3d65db22273d3afdef8fd8eb9411546243aae365236829e67a8deca79eed5f1"

    Dir[(patch_root/"Patches/brewui-desktop/openharmony-ability/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  RESOURCE_FILES = %w[
    Resources/brewui-desktop/app-package.json
    Resources/brewui-desktop/app/.gitignore
    Resources/brewui-desktop/app/AppScope/app.json5
    Resources/brewui-desktop/app/AppScope/resources/base/element/string.json
    Resources/brewui-desktop/app/AppScope/resources/base/media/background.png
    Resources/brewui-desktop/app/AppScope/resources/base/media/foreground.png
    Resources/brewui-desktop/app/AppScope/resources/base/media/layered_image.json
    Resources/brewui-desktop/app/AppScope/resources/base/media/startIcon.png
    Resources/brewui-desktop/app/README.md
    Resources/brewui-desktop/app/build-profile.json5
    Resources/brewui-desktop/app/code-linter.json5
    Resources/brewui-desktop/app/entry/.gitignore
    Resources/brewui-desktop/app/entry/build-profile.json5
    Resources/brewui-desktop/app/entry/hvigorfile.ts
    Resources/brewui-desktop/app/entry/obfuscation-rules.txt
    Resources/brewui-desktop/app/entry/oh-package.json5
    Resources/brewui-desktop/app/entry/oh-package-lock.json5
    Resources/brewui-desktop/app/entry/src/main/cpp/brewui_bridge.c
    Resources/brewui-desktop/app/entry/src/main/cpp/types/libbrewui_bridge/index.d.ts
    Resources/brewui-desktop/app/entry/src/main/cpp/types/libbrewui_bridge/oh-package.json5
    Resources/brewui-desktop/app/entry/src/main/ets/entryability/BrewUiMenuBar.ets
    Resources/brewui-desktop/app/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/brewui-desktop/app/entry/src/main/ets/entrybackupability/EntryBackupAbility.ets
    Resources/brewui-desktop/app/entry/src/main/ets/pages/Index.ets
    Resources/brewui-desktop/app/entry/src/main/ets/types/brewui_ui/Index.d.ts
    Resources/brewui-desktop/app/entry/src/main/ets/types/brewui_ui/oh-package.json5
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
    Resources/brewui-desktop/host/Cargo.lock
    Resources/brewui-desktop/host/Cargo.toml
    Resources/brewui-desktop/host/src/main.rs
    Resources/brewui-desktop/personalize/prepare.cjs
    Resources/brewui-desktop/ui/Cargo.lock
    Resources/brewui-desktop/ui/assets/app-icon.png
    Resources/brewui-desktop/ui/Cargo.toml
    Resources/brewui-desktop/ui/build.rs
    Resources/brewui-desktop/ui/src/app.rs
    Resources/brewui-desktop/ui/src/commands.rs
    Resources/brewui-desktop/ui/src/console.rs
    Resources/brewui-desktop/ui/src/desktop.rs
    Resources/brewui-desktop/ui/src/edit.rs
    Resources/brewui-desktop/ui/src/host.rs
    Resources/brewui-desktop/ui/src/icons.rs
    Resources/brewui-desktop/ui/src/inventory.rs
    Resources/brewui-desktop/ui/src/layout.rs
    Resources/brewui-desktop/ui/src/l10n.rs
    Resources/brewui-desktop/ui/src/lib.rs
    Resources/brewui-desktop/ui/src/links.rs
    Resources/brewui-desktop/ui/src/model_tests.rs
    Resources/brewui-desktop/ui/src/pages.rs
    Resources/brewui-desktop/ui/src/proxy.rs
    Resources/brewui-desktop/ui/src/render.rs
    Resources/brewui-desktop/ui/src/save_path.rs
    Resources/brewui-desktop/ui/src/terminal.rs
    Resources/brewui-desktop/ui/src/theme.rs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    ui_src = buildpath/"brewui-ui-src"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      if file.start_with?("Resources/brewui-desktop/app/")
        dst = buildpath/Pathname(file).relative_path_from(Pathname("Resources/brewui-desktop/app"))
      elsif file.start_with?("Resources/brewui-desktop/ui/")
        dst = ui_src/Pathname(file).relative_path_from(Pathname("Resources/brewui-desktop/ui"))
      else
        next
      end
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
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 14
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

    # The HAP embeds its own host under libs for sideload .app builds; debug
    # installs launch the formula-installed host directly.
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

    # Build the tiny NAPI bridge used by the weak-sandbox entry point.
    ndk = formula_opt_prefix("ohos-sdk")/"native"
    llvm = ndk/"llvm/bin"
    sysroot = ndk/"sysroot"
    libs = buildpath/"entry/libs/arm64-v8a"
    libs.mkpath
    system llvm/"clang", "--target=aarch64-unknown-linux-ohos", "--sysroot=#{sysroot}",
           "-fPIC", "-shared", "-O2",
           "-I#{sysroot}/usr/include/napi", "-I#{sysroot}/usr/include",
           buildpath/"entry/src/main/cpp/brewui_bridge.c",
           "-L#{sysroot}/usr/lib/aarch64-linux-ohos", "-lace_napi.z", "-Wl,-z,global",
           "-o", libs/"libbrewui_bridge.so"

    # Build the GPUI interface as an OHOS cdylib and install the patched crate
    # sources into its vendor directory.
    (ui_src/"vendor").mkpath
    resource("gpui-pre").stage(ui_src/"vendor/gpui-pre")
    resource("gpui-ohos").stage(ui_src/"vendor/gpui-ohos")
    resource("openharmony-ability").stage(ui_src/"vendor/openharmony-ability")

    ENV["OHOS_NDK_HOME"] = ndk.to_s
    stubs = buildpath/"target/ohos-stubs"
    stubs.mkpath
    (stubs/"empty.c").write "/* stub */\n"
    system llvm/"clang", "--target=aarch64-linux-ohos", "--sysroot=#{sysroot}",
           "-shared", "-fPIC", "-o", stubs/"libgcc_s.so", stubs/"empty.c"
    ENV.append "RUSTFLAGS", "-L native=#{stubs}", " "
    ENV.delete("RUSTC_WRAPPER")
    cd ui_src do
      system "cargo", "build", "--lib", "--release", "--locked",
             "--target", "aarch64-unknown-linux-ohos"
    end
    (pkgshare/"tests/src").mkpath
    %w[commands console desktop edit inventory layout l10n links model_tests proxy save_path terminal].each do |name|
      cp ui_src/"src/#{name}.rs", pkgshare/"tests/src/#{name}.rs"
    end
    cp ui_src/"target/aarch64-unknown-linux-ohos/release/libbrewui_ui.so",
       libs/"libopenharmony_ability.so"
    system llvm/"llvm-strip", "--strip-unneeded", libs/"libopenharmony_ability.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs/"libc++_shared.so"

    system "node", clt/"ohpm/bin/pm-cli.js", "install"
    system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
           "--mode", "module", "-p", "product=default", "--no-daemon"

    hap = Pathname("entry/build/default/outputs/default/entry-default-unsigned.hap").expand_path

    libexec.install hap => "brewui-desktop-unsigned.hap"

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
    # The embedded host needs weak-sandbox user-file access. Keep the base
    # variant for inspection, but make the ACL variant the default.
    module_data = module_json.fetch("module")
    requested = module_data.fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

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
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => {
            "module_overlay" => "module-acl.json",
            "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
          },
        },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    cp tap_root/"Resources/brewui-desktop/personalize/prepare.cjs", pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Check the device and signing prerequisites first:
        ohos-app doctor brewui-desktop
      Install the weak-sandbox HAP on a connected device (ACL signing
      profile refreshes automatically when needed):
        ohos-app install brewui-desktop

      Sideload .app packages are available from:
        https://hybrora.com/hmapp/

      On first launch of a Developer ID .app, allow full-disk file access in
      System Settings; BrewUI then starts its embedded host directly.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/brewui-desktop/app-package.json").read)
    host_cli = package_spec.fetch("cli").find { |item| item["name"] == "brewui-host.bin" }
    assert_equal "brewui-desktop", host_cli.fetch("formula")
    assert_equal "bin/brewui-host", host_cli.fetch("path")
    assert_equal %w[ohos.permission.ACCESS_CERT_MANAGER ohos.permission.ACCESS_USER_FULL_DISK
                    ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.READ_PASTEBOARD
                    ohos.permission.SET_WINDOW_TRANSPARENT
                    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY],
                 package_spec.fetch("sideload_permissions").sort

    hap = libexec/"brewui-desktop-unsigned.hap"
    assert_path_exists hap
    listing = Utils.safe_popen_read("unzip", "-l", hap)
    refute_includes listing, "resources/rawfile/brewui-host"
    assert_match "libs/arm64-v8a/libbrewui_bridge.so", listing
    assert_match "libs/arm64-v8a/libopenharmony_ability.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"
    assert_includes bytecode, "brewui-system-locale"
    refute_includes bytecode, "brewui-sideload-token"
    refute_includes bytecode, "HOMEBREW_XDG_CONFIG_HOME"
    assert_includes bytecode, "XDG_CONFIG_HOME"
    ui_lib = Utils.safe_popen_read("unzip", "-p", hap, "libs/arm64-v8a/libopenharmony_ability.so").force_encoding(Encoding::BINARY)
    assert_includes ui_lib, "https://hybrora.com/hmapp/index.json"
    assert_includes ui_lib, "https://harmonybrew-dl.pages.dev/hit"
    assert_includes ui_lib, "version_published_at"
    assert_includes ui_lib, "brewui-icons-v1"
    assert_includes ui_lib, "command-palette-results"
    assert_includes ui_lib, "cleanup-sheet-panel"
    assert_includes ui_lib, "brewui-inventory-snapshot-v1.json"
    assert_includes ui_lib, "/installed-info"

    assert_includes bytecode, "handleKeyboardShortcuts"
    assert_includes ui_lib, "brewui-gpui-menubar"
    assert_includes ui_lib, "brewui-win-min"
    assert_includes ui_lib, "brewui-win-zoom"
    assert_includes ui_lib, "brewui-win-close"

    host = bin/"brewui-host"
    host_help = shell_output("#{host} --help")
    assert_match "BREWUI_HOST_TOKEN", host_help
    assert_match "Allowlisted Homebrew", host_help
    refute_includes host_help, "--pair"

    model_tests = testpath/"brewui-model-tests"
    system "rustc", "--edition", "2024", "--test",
           pkgshare/"tests/src/model_tests.rs", "-o", model_tests
    system model_tests

    # Descriptor schema, id, digest and ACL variant must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/brewui-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.brewui", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"
    assert_path_exists pkgshare/"module-acl.json"

    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    assert_equal ["ohos.permission.INTERNET", "ohos.permission.GET_NETWORK_INFO",
                  "ohos.permission.ACCESS_CERT_MANAGER",
                  "ohos.permission.SET_WINDOW_TRANSPARENT",
                  "ohos.permission.READ_PASTEBOARD",
                  "ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY",
                  "ohos.permission.CUSTOM_SANDBOX",
                  "ohos.permission.ACCESS_USER_FULL_DISK"],
                 module_json.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal "com.social4hyq.brewui", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 4013

    overlay = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = overlay.fetch("module").fetch("requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
  end
end
