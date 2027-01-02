class HerdrAppDesktop < Formula
  desc "Herdr terminal multiplexer desktop app, unsigned OHOS HAP"
  homepage "https://herdr.dev"
  url "https://github.com/herdrdev/herdr-app/archive/refs/tags/v0.1.21.tar.gz"
  sha256 "b0fe88db76621014b5a55cb7028c694b8ab090d2f37c63c70fcffac546e591a4"
  license "Apache-2.0"
  revision 52

  livecheck do
    url "https://github.com/herdrdev/herdr-app.git"
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/herdr-app-desktop-v0.1.21-r60"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "fe8627186197d32b683ec2c314a662bdb2065ae38a16b5983d29b7d259fbd8d0"
  end

  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "python@3.15" => [:build, :test]
  depends_on "rust" => :build
  depends_on "social4hyq/core/herdr-core" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zig@0.16" => :build

  patch_root = Pathname(__dir__).parent.parent

  # libghostty-vt builds from the ghostty submodule (GitHub archives omit it);
  # simdutf needs PIC for OHOS.
  resource "ghostty" do
    url "https://github.com/ghostty-org/ghostty/archive/291fd050b9e9c293c8adb6a140742649b7e42d3a.tar.gz"
    sha256 "f35b464f1aee22ffda9f6359038b9ad18a784342b4a4fa1cb97a79fb9ade79a4"

    Dir[(patch_root/"Patches/herdr-app-desktop/ghostty/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.5.crate"
    sha256 "c3d65db22273d3afdef8fd8eb9411546243aae365236829e67a8deca79eed5f1"

    Dir[(patch_root/"Patches/herdr-app-desktop/openharmony-ability/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  resource "gpui-ohos" do
    url "https://static.crates.io/crates/gpui-ohos/gpui-ohos-0.0.1-beta.0.crate"
    sha256 "77231f68750da0ae969c9b6d8054a82376ebcc522d0baff57a4a2bd434f331ce"

    Dir[(patch_root/"Patches/herdr-app-desktop/gpui-ohos/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # The clipboard plugin only recognizes UDMF general.file-uri; Files app
  # publishes legacy text/uri records, so vendor it to read those as file URIs.
  resource "openharmony-ability-plugin-clipboard" do
    url "https://static.crates.io/crates/openharmony-ability-plugin-clipboard/openharmony-ability-plugin-clipboard-1.0.0-beta.5.crate"
    sha256 "4fe85fd55b752976b979461953c313e554eacd17a0d19115fde2cd5e603ec008"

    Dir[(patch_root/"Patches/herdr-app-desktop/openharmony-ability-plugin-clipboard/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # The JS runtime's sys crate has no OHOS bindings; Cargo.toml points the
  # quickjs-jit crates at this checkout and install adds the file.
  resource "quickjs-jit" do
    url "https://github.com/longbridge/quickjs-jit/archive/96593cd7a54440ac060a391b8baea7e9a3cf1393.tar.gz"
    sha256 "6c11680bff4b74ca55288a34ca00b6a55bcb68a6b63688c84211aaa7aefc94ec"
  end

  # quickjs-jit-sys builds QuickJS from the sys/quickjs submodule (also omitted
  # from GitHub archives).
  resource "quickjs-ng" do
    url "https://github.com/quickjs-ng/quickjs/archive/fd0a0210b7be00957751871e7e01b8291268fc29.tar.gz"
    sha256 "39d931489e99f80b496f900f88d67d7aad6b5f25ce83810a408eb42f6af6839e"
  end

  Dir[(patch_root/"Patches/herdr-app-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/herdr-app-desktop/platform-source/defaults/mods/app-menu/main.js
    Resources/herdr-app-desktop/platform-source/defaults/mods/app-menu/mod.json
    Resources/herdr-app-desktop/platform-source/src/badge_ohos.rs
    Resources/herdr-app-desktop/platform-source/src/bridge_auth.rs
    Resources/herdr-app-desktop/platform-source/src/clipboard_permission.rs
    Resources/herdr-app-desktop/platform-source/src/doc_control.rs
    Resources/herdr-app-desktop/platform-source/src/harbor.rs
    Resources/herdr-app-desktop/platform-source/src/ohos_entry.rs
    Resources/herdr-app-desktop/platform-source/src/ohos_exec.rs
    Resources/herdr-app-desktop/platform-source/src/ohos_menus.rs
    Resources/herdr-app-desktop/platform-source/src/provider_client.rs
    Resources/herdr-app-desktop/platform-source/src/sound_ohos.rs
    Resources/herdr-app-desktop/app-package.json
    Resources/herdr-app-desktop/hap/AppScope/app.json5
    Resources/herdr-app-desktop/hap/AppScope/resources/base/element/string.json
    Resources/herdr-app-desktop/hap/AppScope/resources/base/media/example_icon.png
    Resources/herdr-app-desktop/hap/AppScope/resources/base/profile/configuration.json
    Resources/herdr-app-desktop/hap/build-profile.json5
    Resources/herdr-app-desktop/hap/entry/build-profile.json5
    Resources/herdr-app-desktop/hap/entry/hvigorfile.ts
    Resources/herdr-app-desktop/hap/entry/oh-package-lock.json5
    Resources/herdr-app-desktop/hap/entry/oh-package.json5
    Resources/herdr-app-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/herdr-app-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/herdr-app-desktop/hap/entry/src/main/ets/plugins/AudioPlugin.ets
    Resources/herdr-app-desktop/hap/entry/src/main/ets/plugins/BadgePlugin.ets
    Resources/herdr-app-desktop/hap/entry/src/main/ets/types/herdr_app/Index.d.ts
    Resources/herdr-app-desktop/hap/entry/src/main/ets/types/herdr_app/oh-package.json5
    Resources/herdr-app-desktop/hap/entry/src/main/module.json5
    Resources/herdr-app-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/herdr-app-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/herdr-app-desktop/hap/entry/src/main/resources/base/media/example_icon.png
    Resources/herdr-app-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/herdr-app-desktop/hap/hvigor/hvigor-config.json5
    Resources/herdr-app-desktop/hap/hvigorfile.ts
    Resources/herdr-app-desktop/hap/oh-package-lock.json5
    Resources/herdr-app-desktop/hap/oh-package.json5
    Resources/herdr-app-desktop/personalize/prepare.cjs
    Resources/herdr-app-desktop/tests/personalize.test.cjs
    Resources/herdr-app-desktop/tests/recovery.test.cjs
    Resources/herdr-app-desktop/scripts/herdr-app
    Resources/herdr-app-desktop/scripts/herdr-app-control.py
    Resources/herdr-app-desktop/scripts/harbor-bridge.py
  ].freeze

  # zig and ohpm fetch packages over the network; retry on transient 5xx.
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

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  def patch
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    source_root = tap_root/"Resources/herdr-app-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/herdr-app-desktop/platform-source/}).each do |file|
      source = tap_root/file
      relative = source.relative_path_from(source_root)
      destination = buildpath/relative
      odie "upstream added #{relative}; review the platform source" if destination.exist?
      destination.dirname.mkpath
      cp source, destination
    end
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/herdr-app-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    resource("ghostty").stage(buildpath/"vendor/ghostty")
    resource("openharmony-ability").stage(buildpath/"vendor/openharmony-ability")
    resource("openharmony-ability-plugin-clipboard").stage(buildpath/"vendor/openharmony-ability-plugin-clipboard")
    resource("gpui-ohos").stage(buildpath/"vendor/gpui-ohos")
    quickjs = buildpath/"vendor/quickjs-jit-src/96593cd"
    resource("quickjs-jit").stage(quickjs)
    resource("quickjs-ng").stage(quickjs/"sys/quickjs")
    # Same ABI as the aarch64 Linux bindings, byte for byte.
    cp quickjs/"sys/src/bindings/aarch64-unknown-linux-gnu.rs",
       quickjs/"sys/src/bindings/aarch64-unknown-linux-ohos.rs"

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    ENV["OHOS_NDK_HOME"] = ndk.to_s
    # rustc asks the linker for libgcc_s, which the NDK does not have: give it an empty one.
    stubs = buildpath/"target/ohos-stubs"
    stubs.mkpath
    (stubs/"empty.c").write "/* stub */\n"
    system ndk/"llvm/bin/clang", "--target=aarch64-linux-ohos", "--sysroot=#{ndk}/sysroot",
           "-shared", "-fPIC", "-o", stubs/"libgcc_s.so", stubs/"empty.c"
    ENV.append "RUSTFLAGS", "-L native=#{stubs}", " "

    # Cargo uses the host libgit2. Verify its llhttp dependency against the
    # installed library and expose that library's directory only to the build.
    readelf = ndk/"llvm/bin/llvm-readelf"
    libgit2 = HOMEBREW_PREFIX/"opt/libgit2/lib/libgit2.so"
    if libgit2.exist?
      entries = Utils.safe_popen_read(readelf, "-d", libgit2)
      llhttp_needed = entries[/\(NEEDED\).*\[(libllhttp\.so[^\]]*)\]/, 1]
      if llhttp_needed
        llhttp_libs = HOMEBREW_PREFIX/"opt/llhttp/lib"
        library = llhttp_libs/llhttp_needed
        odie "libgit2 requires #{llhttp_needed}; rebuild the host libgit2 dependency" unless library.file?
        dynamic = Utils.safe_popen_read(readelf, "-d", library)
        soname = dynamic[/\(SONAME\).*\[([^\]]+)\]/, 1]
        odie "#{library} does not declare #{llhttp_needed}" if soname != llhttp_needed
        ENV.prepend_path "LD_LIBRARY_PATH", llhttp_libs.to_s
      end
    end

    retrying do
      system "cargo", "build", "--lib", "--release", "--locked", "--target", "aarch64-unknown-linux-ohos"
    end

    hap = buildpath/"hap"
    cp_r res/"hap", hap
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    valid_version = major.between?(0, 8) && minor.between?(0, 249) &&
                    patch.between?(0, 9_999) && code_revision.between?(0, 99)
    odie "versionCode component out of range" unless valid_version

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace hap/"AppScope/app.json5", '"versionCode": 1', "\"versionCode\": #{version_code}"
    inreplace hap/"AppScope/app.json5", '"versionName": "0.1.0"',
                                         "\"versionName\": \"#{version}\""
    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "target/aarch64-unknown-linux-ohos/release/libherdr_app.so", libs/"libopenharmony_ability.so"
    system ndk/"llvm/bin/llvm-strip", "--strip-unneeded", libs/"libopenharmony_ability.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs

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

    cd hap do
      retrying { system "node", clt/"ohpm/bin/pm-cli.js", "install" }
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    built_hap = hap/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    embed_spec = buildpath/"herdr-core-embed.json"
    embed_spec.write JSON.generate("files" => [
      { "source" => (formula_opt_bin("herdr-core")/"herdr-core").to_s,
        "target" => "libs/arm64-v8a/herdr-core.bin", "mode" => 0755,
        "stored" => true, "executable" => true },
    ])
    embedded_hap = buildpath/"herdr-app-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           built_hap, embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "herdr-app-desktop-unsigned.hap"
    cp res/"scripts/herdr-app", libexec/"herdr-app.sh"
    cp res/"scripts/herdr-app-control.py", libexec/"herdr-app-control.py"
    cp res/"scripts/harbor-bridge.py", libexec/"harbor-bridge.py"
    cp buildpath/"src/SKILL.md", libexec/"SKILL.md"
    chmod 0755, [libexec/"herdr-app.sh", libexec/"herdr-app-control.py"]
    (bin/"herdr-app").write_env_script libexec/"herdr-app.sh",
      HERDR_APP_CONTROL: libexec/"herdr-app-control.py",
      HERDR_APP_SKILL:   libexec/"SKILL.md",
      HERDR_APP_PYTHON:  formula_opt_bin("python@3.15")/"python3"

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install herdr-app-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"herdr-app-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    # The base module is also the overlay for `ohos-app` ACL customization.
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "herdr-app-desktop: HAP versionName does not match formula"
    end
    acl_variant = { "module_overlay" => "module-acl.json",
                    "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest }
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/herdr-app-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/herdr-app-desktop-unsigned.hap",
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
          "basic"      => {},
          "acl"        => acl_variant,
          "acl-harbor" => acl_variant,
        },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    cp res/"personalize/prepare.cjs", pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Herdr runs its bundled herdr-core by default and does not need the
      herdr-core Homebrew formula at runtime. Deploy the HAP with:
        ohos-app install herdr-app-desktop --ensure-acl
        ohos-app start herdr-app-desktop

      To connect to a host Harbor-supervised herdr-core instead, deploy with:
        ohos-app install herdr-app-desktop --variant acl-harbor

      Follow docs/ohos-service-migration.md before switching modes.

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to Herdr.
    EOS
  end

  service do
    run [HOMEBREW_PREFIX/"opt/python@3.15/bin/python3", opt_libexec/"harbor-bridge.py",
         "/data/storage/el2/base/cache/herdr-core-service/core.sock"]
    keep_alive true
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    assert_path_exists bin/"herdr-app"
    assert_match "Usage: herdr-app", shell_output("#{bin}/herdr-app --help")

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/herdr-app-desktop", descriptor["id"]
    hap = libexec/"herdr-app-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.herdrapp", descriptor.dig("artifact", "bundle_id")
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    overlay = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = overlay.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    package_spec = JSON.parse((tap_root/"Resources/herdr-app-desktop/app-package.json").read)
    assert_equal "libexec/herdr-app-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.INTERNET
      ohos.permission.PREPARE_APP_TERMINATE
      ohos.permission.READ_PASTEBOARD
      ohos.permission.SET_WINDOW_TRANSPARENT
    ], package_spec.fetch("sideload_permissions").sort
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"
    personalizer_source = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                           "Resources/herdr-app-desktop/personalize/prepare.cjs").read
    refute_match "spawnSync", personalizer_source
    refute_match "zshrc", personalizer_source
    refute_match "harborBin", personalizer_source
    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "HERDR_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node",
             Pathname(__FILE__).expand_path.dirname.parent.parent/
             "Resources/herdr-app-desktop/tests/personalize.test.cjs"
    end
    system formula_opt_bin("node")/"node",
           Pathname(__FILE__).expand_path.dirname.parent.parent/
           "Resources/herdr-app-desktop/tests/recovery.test.cjs"
    assert_path_exists libexec/"harbor-bridge.py"
    assert_match "#{opt_libexec}/harbor-bridge.py", service.to_systemd_unit

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "entry", manifest.dig("module", "name")
    assert manifest.dig("module", "extractNativeLibs")
    assert_includes manifest.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/herdr-core.bin"
    permissions = manifest.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes permissions, "ohos.permission.INTERNET"
    assert_includes permissions, "ohos.permission.PREPARE_APP_TERMINATE"
    # Backdrop blur layouts need the main window container to accept the
    # transparent background color; without this grant setWindowContainerColor
    # fails and window_blur never takes effect.
    assert_includes permissions, "ohos.permission.SET_WINDOW_TRANSPARENT"
    assert_includes permissions, "ohos.permission.READ_PASTEBOARD"
    assert_includes permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    full_disk_permission = manifest.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    assert_equal "com.social4hyq.herdrapp", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 1000
    # The Rust side bridges permission requests through PermissionPlugin; without
    # registering it, READ_PASTEBOARD is declared but never prompts for access.
    ability_source = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Resources/herdr-app-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets").read
    assert_match "new PermissionPlugin()", ability_source
    # Attention sounds cannot spawn a player in the HAP sandbox; ArkTS plays them
    # through an AVPlayer the Rust side feeds over the ability bridge.
    assert_match "new LazyPlugin(() => new AudioPlugin())", ability_source
    assert_path_exists Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Resources/herdr-app-desktop/hap/entry/src/main/ets/plugins/AudioPlugin.ets"
    # The native entry points HERDR_APP_HOME at the host config; the ArkTS side
    # hands it the host home through the sandbox at every start.
    assert_match "publishHostHome", ability_source
    assert_match '"host-home"', ability_source
    assert_match "publishResourceDir", ability_source
    assert_match "hasWeakSandboxAccess", ability_source
    assert_match "herdrPermissionGranted", ability_source
    assert_match "ACCESS_USER_FULL_DISK", ability_source
    assert_match "selfPermissionStateChange", ability_source
    assert_match "windowStageEvent", ability_source
    assert_includes shell_output("unzip -Z1 #{hap}"), "libs/arm64-v8a/herdr-core.bin"
    refute_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/herdr-core"
    # OHOS apps only report the system font scale in Ability configuration when
    # they opt in to followSystem; first_zoom depends on that value.
    app_config = Pathname(__FILE__).expand_path.dirname.parent.parent/
                 "Resources/herdr-app-desktop/hap/AppScope/app.json5"
    assert_match '"configuration": "$profile:configuration"', app_config.read
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/base/profile/configuration.json"
    font_config = Pathname(__FILE__).expand_path.dirname.parent.parent/
                  "Resources/herdr-app-desktop/hap/AppScope/resources/base/profile/configuration.json"
    assert_match '"fontSizeScale": "followSystem"', font_config.read
    # The core may reset TMPDIR for terminals, so the hc wrapper must not derive
    # a different client socket from the one selected through XDG_RUNTIME_DIR.
    entry_source = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                    "Resources/herdr-app-desktop/platform-source/src/ohos_entry.rs").read
    assert_match 'std::env::set_var("HC_SOCKET", format!("{runtime_dir}/herdr-core/default.sock"));',
                 entry_source
    # herdr-core needs a private state folder for OSC 7577 resume; keep it in
    # the app sandbox while passing the host state folder to terminal programs.
    assert_match 'std::env::set_var("XDG_STATE_HOME", &private_state);', entry_source
    assert_match "HERDR_APP_HOST_STATE_HOME", entry_source
    assert_match "migrate_core_state", entry_source
    assert_match "configured_user_shell", entry_source
    hc_source_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Patches/herdr-app-desktop/ohos/src_hc.rs.patch").read
    assert_match 'env["XDG_STATE_HOME"] = json!(state)', hc_source_patch
    window_source_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                           "Patches/herdr-app-desktop/ohos/src_window.rs.patch").read
    assert_match 'cfg!(all(target_os = "linux", target_env = "ohos"))', window_source_patch
    programs_source_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                             "Patches/herdr-app-desktop/ohos/src_programs.rs.patch").read
    assert_match 'cfg!(all(target_os = "linux", target_env = "ohos"))', programs_source_patch
    # Files app copies files as legacy text/uri clipboard records; read them as
    # file URIs and paste every copied file path.
    clipboard_plugin_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                              "Patches/herdr-app-desktop/openharmony-ability-plugin-clipboard/src_mime.rs.patch").read
    assert_match 'if mime == "text/uri"', clipboard_plugin_patch
    assert_match 'return "general.file-uri";', clipboard_plugin_patch
    clipboard_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Patches/herdr-app-desktop/gpui-ohos/src_ohos_clipboard.rs.patch").read
    assert_match "copied_paths", clipboard_patch
    # A late text edit must not consume Enter; only an actual EnterEvent or a
    # committed candidate may.
    queue_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                   "Patches/herdr-app-desktop/openharmony-ability/src_input_queue.rs.patch").read
    assert_match "fn late_edit_does_not_consume_enter_press()", queue_patch
    # An unanswered Enter must still reach the app, without a duplicate EnterEvent.
    assert_match "fn unanswered_enter_down_is_delivered_without_a_duplicate_ime_enter()", queue_patch
    # Selecting a Chinese IME candidate commits text on Enter without an EnterEvent.
    assert_match "fn committed_ime_text_consumes_enter_press()", queue_patch
    ime_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                 "Patches/herdr-app-desktop/openharmony-ability/src_input_ime.rs.patch").read
    assert_match "self.queue.ime_enter(&self.owner)", ime_patch
    assert_match "self.queue.ime_commit(&self.owner)", ime_patch
    # OHOS window controls are flat HarmonyOS-style icons with wider hit targets.
    titlebar_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Patches/herdr-app-desktop/ohos/defaults_mods_sheet-tabs_main.js.patch").read
    assert_match 'const ohos = w?.platform === "ohos"', titlebar_patch
    assert_match "captionGap", titlebar_patch
    tabs_test_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Patches/herdr-app-desktop/ohos/scripts_tabs.test.ts.patch").read
    assert_match "OHOS window buttons use flat", tabs_test_patch
    assert_match "OHOS tab bar hosts an application menu button", tabs_test_patch
    assert_match "app menu switches sections on hover", tabs_test_patch
    assert_match "app menu shows terminal shortcuts", tabs_test_patch
    assert_match 'command: "mod.open", args: { name: "app-menu" }', tabs_test_patch
    # The OHOS app menu is hosted by the GPUI tab bar: the native menu row is
    # hidden and the menu button toggles the Herdr-themed popup mod.
    assert_match "new MenuPlugin({ showMenuBar: false })", ability_source
    assert_match 'run("mod.open", { name: "app-menu" })', titlebar_patch
    app_menu_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Resources/herdr-app-desktop/platform-source/defaults/mods/app-menu/main.js").read
    assert_match "export default class AppMenu", app_menu_patch
    assert_match "menu()", app_menu_patch
    assert_match "HOVER_DELAY_MS = 120", app_menu_patch
    assert_match "ROW_HEIGHT = 28", app_menu_patch
    assert_match "run(item.cmd, item.args)", app_menu_patch
    app_menu_manifest = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                         "Resources/herdr-app-desktop/platform-source/defaults/mods/app-menu/mod.json").read
    assert_match '"frame": "none"', app_menu_manifest
    assert_match '"width": 428', app_menu_manifest
    assert_match "function menu()", (Pathname(__FILE__).expand_path.dirname.parent.parent/
                                     "Patches/herdr-app-desktop/ohos/defaults_herdr.d.ts.patch").read

    system "unzip", "-o", hap, "resources/base/media/example_icon.png", "-d", testpath/"icon"
    assert_equal "66be46ebed8e540bb023dbf71db04c758b2de14b64b643d7cafbcc31268fbd4c",
                 (testpath/"icon/resources/base/media/example_icon.png").sha256

    index = shell_output("unzip -p #{hap} resources.index").b
    refute_includes index, "GPUI OHOS Example".b
    assert_includes index, "Herdr".b

    # The OHOS menu bar, permission guidance and platform link opener are compiled into the HAP.
    library = shell_output("unzip -p #{hap} libs/arm64-v8a/libopenharmony_ability.so").b
    assert_includes library, "App Permissions".b
    assert_includes library, "Clipboard access needed".b
    assert_includes library, "window.fullscreen".b
    links_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                   "Patches/herdr-app-desktop/ohos/src_links.rs.patch").read
    assert_match "app.open_url(url)", links_patch
    assert_match "app.open_with_system(path)", links_patch
    # OHOS window placement is persisted with the native geometry snapshot so
    # content bounds survive the system title-bar offset across restarts.
    place_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                   "Patches/herdr-app-desktop/ohos/src_place.rs.patch").read
    assert_match "pub fn restore_ohos", place_patch
    assert_match "restore_native_window_state(&bytes)", place_patch
    # Setup's Update on OHOS refreshes a remembered custom core choice to the
    # bundled herdr-core in libs/arm64, so the next start does not reopen Setup.
    core_bin_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Patches/herdr-app-desktop/ohos/src_core_bin.rs.patch").read
    assert_match "remember_core(bin.to_string_lossy().as_ref())", core_bin_patch
    bundled_idx = core_bin_patch.index("if let Some(bundled) = bundled_ohos()")
    path_idx = core_bin_patch.index('let path = std::env::var_os("PATH")')
    assert_operator bundled_idx, :<, path_idx
    assert_includes core_bin_patch, "libopenharmony_ability.so"
    assert_includes core_bin_patch, "libs/arm64/herdr-core.bin"
    refute_includes core_bin_patch, "std::fs::copy"
    # OHOS app-icon badges use a bridge plugin in the HAP; keyboard defaults add
    # desktop window shortcuts; remote hc put goes through the host channel.
    assert_match "new LazyPlugin(() => new BadgePlugin())", ability_source
    assert_path_exists Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Resources/herdr-app-desktop/hap/entry/src/main/ets/plugins/BadgePlugin.ets"
    badge_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                   "Resources/herdr-app-desktop/platform-source/src/badge_ohos.rs").read
    assert_match "ohos.badge", badge_patch
    keys_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                  "Patches/herdr-app-desktop/ohos/src_keys.rs.patch").read
    assert_match "keys.ohos.json", keys_patch
    terminal_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Patches/herdr-app-desktop/ohos/src_terminal.rs.patch").read
    assert_match "fn hc_put", terminal_patch
    # Background agent alerts post system notifications when enabled in Settings > Alerts.
    window_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                    "Patches/herdr-app-desktop/ohos/src_window.rs.patch").read
    assert_match "show_system_notification", window_patch
    # Popups restore a focused input, and the Edit menu routes copy/paste to it.
    assert_match "previous_focus: Option<FocusHandle>", window_patch
    assert_match "dispatch_edit(&ShellAction::new(name.to_owned())", window_patch
    settings_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Patches/herdr-app-desktop/ohos/src_settings.rs.patch").read
    assert_match "pub notifications: bool", settings_patch
    # OHOS closes to the background like macOS; Quit exits after confirming busy
    # agents, and held close requests hide instead of raising the window again.
    assert_match "Terminals and agents keep running in Harbor", window_patch
    assert_match "cx.hide();", window_patch
    ohos_window_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                         "Patches/herdr-app-desktop/gpui-ohos/src_ohos_window.rs.patch").read
    assert_match "hidden_window_ids", ohos_window_patch
    commands_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                      "Patches/herdr-app-desktop/ohos/src_commands.rs.patch").read
    assert_match "OHOS hides Herdr to the background", commands_patch
    # A permission-gated clipboard read reports a native OH_Pasteboard failure;
    # treat it as denied so the Clipboard access needed toast can open Settings.
    clipboard_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                       "Patches/herdr-app-desktop/gpui-ohos/src_ohos_clipboard.rs.patch").read
    assert_match "native clipboard read failed", clipboard_patch
    assert_match "ClipboardReadError::Denied(message)", clipboard_patch
    # READ_PASTEBOARD is user_grant: declaring it is not enough. The terminal
    # paste path asks PermissionPlugin through the bridge on a denied read, and
    # Ctrl+V (terminal.paste_image) shares the full paste path on OHOS.
    clipboard_permission_source = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                                   "Resources/herdr-app-desktop/platform-source/src/clipboard_permission.rs").read
    assert_match "ohos.permission.READ_PASTEBOARD", clipboard_permission_source
    assert_match "BridgeCallOptions::for_user_interaction()", clipboard_permission_source
    assert_match "crate::clipboard_permission::init(&app)", entry_source
    terminal_source_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                             "Patches/herdr-app-desktop/ohos/src_terminal.rs.patch").read
    assert_match "crate::clipboard_permission::request_pasteboard()", terminal_source_patch
    # ArkUI's pinch recognizer feeds GPUI PinchEvents through openharmony-ability.
    pinch_input_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                         "Patches/herdr-app-desktop/openharmony-ability/src_input_mod.rs.patch").read
    assert_match "PinchGestureEvent", pinch_input_patch
    pinch_render_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                          "Patches/herdr-app-desktop/openharmony-ability/src_render_xcomponent.rs.patch").read
    assert_match "create_pinch_gesture", pinch_render_patch
    # HarmonyOS mirrors mouse/touchpad clicks as XComponent touch events with an
    # unknown tool type; filter them by source type so single clicks do not emit
    # a second MouseDown/MouseUp on release.
    assert_match "OH_NativeXComponent_GetTouchEventSourceType", pinch_render_patch
    assert_match "is_pointer_touch_source", pinch_render_patch
    ohos_platform_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                           "Patches/herdr-app-desktop/gpui-ohos/src_ohos_platform.rs.patch").read
    assert_match "pinch: true", ohos_platform_patch
    assert_match "GestureEvent::Pinch", ohos_window_patch
    # OHOS samples color atlas images as Rgba8Unorm (Bgra8Unorm samples return
    # zero on OHOS GPUs), so the polychrome atlas swaps BGRA pixels on upload.
    atlas_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                   "Patches/herdr-app-desktop/gpui-ohos/src_ohos_wgpu_atlas.rs.patch").read
    assert_match "AtlasTextureKind::Polychrome => wgpu::TextureFormat::Rgba8Unorm", atlas_patch
    assert_match "pixel.swap(0, 2)", atlas_patch
    # Monochrome and subpixel sprite shaders decode the vertex color attribute as
    # HSLA, so instance packing must forward HSLA channels rather than RGB.
    wgpu_renderer_patch = (Pathname(__FILE__).expand_path.dirname.parent.parent/
                           "Patches/herdr-app-desktop/gpui-ohos/src_ohos_wgpu_renderer.rs.patch").read
    assert_match "color_h: color.h,", wgpu_renderer_patch
    refute_match "color.to_rgb()", wgpu_renderer_patch
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "herdrPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    assert_includes library, "Terminals and agents keep running in Harbor".b
  end
end
