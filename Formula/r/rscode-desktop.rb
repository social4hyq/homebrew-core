class RscodeDesktop < Formula
  desc "GPUI-based code editor, unsigned OHOS HAP"
  homepage "https://github.com/rokartur/rscode"
  url "https://github.com/rokartur/rscode/archive/refs/tags/v1.151.0.6.tar.gz"
  sha256 "cd9d9a6c828cc1e5b8993d1100b367a7f4fa562cdf3261f6afb9da99062b4bcf"
  license "Apache-2.0"
  revision 6

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/rscode-desktop-v1.151.0.6-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "97c7484845b4759fa2b2cb2e00d6183f514daa9c3344227eccb8cd3c59a57f3b"
  end

  depends_on "bash" => :build
  depends_on "bun" => :build
  depends_on "cmake" => :build
  depends_on "curl" => :build
  depends_on "jq" => :build
  depends_on "node" => :build
  depends_on "ohos-sdk" => :build
  depends_on "pcre2" => :build
  depends_on "pkgconf" => :build
  depends_on "pnpm" => :build
  depends_on "python@3.15" => :build
  depends_on "ripgrep" => :build
  depends_on "rust" => :build
  depends_on "sccache" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "sqlite" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zig" => :build
  depends_on "zlib-ng-compat" => :build

  patch_root = Pathname(__dir__).parent.parent

  # The VS Code 1.151.0 tree RSCode's port tools read.
  resource "vscode" do
    url "https://github.com/microsoft/vscode/archive/refs/tags/1.151.0.tar.gz"
    sha256 "18e6f578b9aa6f225dd84fdba87ce6b021ce439226c3d7c7fb4de4a5a2f866ba"
  end

  # The published Ability beta.5 consumes physical Enter without delivering it.
  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.5.crate"
    sha256 "c3d65db22273d3afdef8fd8eb9411546243aae365236829e67a8deca79eed5f1"

    Dir[(patch_root/"Patches/rscode-desktop/openharmony-ability/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # OpenHarmony mksh, packaged as rscode-shell.hnp for terminals and tasks.
  resource "mksh" do
    url "https://github.com/openharmony/third_party_mksh/archive/88b0a4a12f2c219c1421ce5a3b90b97b785a08ad.tar.gz"
    sha256 "3b9e70fa43e8f8369ef8223f3e475279c071c442bfe22fda286f703c6904135d"

    patch do
      url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/zed-ohos/script/patches/mksh-unicode.patch"
      sha256 "981f11724326de9d6578a7a121e0ca6787dad39c85dd4b2c06491a34a348667d"
    end

    patch do
      file "Patches/rscode-desktop/mksh/mksh-ohos-exec.patch"
    end
  end

  # Ghostty VT source built by libghostty-vt-sys; the VS16 and simdutf OHOS
  # patches make Zig build the Terminfo parser and simdutf for aarch64-ohos.
  resource "ghostty" do
    url "https://github.com/ghostty-org/ghostty/archive/573c4a21e02311ae87844af26b6a7a179f82858e.tar.gz"
    sha256 "cf514fe054ed8abe849a0e136eb82e036fadeb7ed48f24127d85f801341c5642"

    Dir[(patch_root/"Patches/rscode-desktop/ghostty/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # GPUI's OpenHarmony backend adapted to gpui-fast 0.3.0.
  resource "gpui-ohos" do
    url "https://github.com/ohos-rs/gpui-ohos/archive/9b8abdbbca4562f1520612118cd080ef6624c42a.tar.gz"
    sha256 "676cf26c7adcf285f07d4c334f5cf7377582d32b7970e242662d5882e1f750ed"

    Dir[(patch_root/"Patches/rscode-desktop/gpui-ohos/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # Publicly mirrored official CLT; ohos-hap-clt verifies the archive digest.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  Dir[(patch_root/"Patches/rscode-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/rscode-desktop/lockfiles/native-Cargo.lock
    Resources/rscode-desktop/platform-source/native/crates/app/src/file_dialog/ohos.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/keyboard_layout/ohos.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/lib.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/ohos_entry.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/ohos_platform.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/power/ohos.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/system_wide_keybindings/ohos.rs
    Resources/rscode-desktop/platform-source/native/crates/app/src/webview/ohos.rs
    Resources/rscode-desktop/app-package.json
    Resources/rscode-desktop/hap/AppScope/app.json5
    Resources/rscode-desktop/hap/AppScope/resources/base/element/string.json
    Resources/rscode-desktop/hap/AppScope/resources/base/media/rscode_icon.png
    Resources/rscode-desktop/hap/build-profile.json5
    Resources/rscode-desktop/hap/entry/build-profile.json5
    Resources/rscode-desktop/hap/entry/hvigorfile.ts
    Resources/rscode-desktop/hap/entry/oh-package-lock.json5
    Resources/rscode-desktop/hap/entry/oh-package.json5
    Resources/rscode-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/rscode-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/rscode-desktop/hap/entry/src/main/ets/plugins/PlatformStatePlugin.ets
    Resources/rscode-desktop/hap/entry/src/main/ets/plugins/WebviewLayoutPlugin.ets
    Resources/rscode-desktop/hap/entry/src/main/ets/types/librscode_app/Index.d.ts
    Resources/rscode-desktop/hap/entry/src/main/ets/types/librscode_app/oh-package.json5
    Resources/rscode-desktop/hap/entry/src/main/module.json5
    Resources/rscode-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/rscode-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/rscode-desktop/hap/entry/src/main/resources/base/media/rscode_icon.png
    Resources/rscode-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/rscode-desktop/hap/hvigor/hvigor-config.json5
    Resources/rscode-desktop/hap/hvigorfile.ts
    Resources/rscode-desktop/hap/oh-package-lock.json5
    Resources/rscode-desktop/hap/oh-package.json5
    Resources/rscode-desktop/scripts/build-app.ts
    Resources/rscode-desktop/scripts/build-shell.py
    Resources/rscode-desktop/scripts/package-ohos.py
    Resources/rscode-desktop/scripts/patch-ohos-app.py
    Resources/rscode-desktop/scripts/rscode-cli.js
  ].freeze

  # ohpm and pnpm fetch packages over the network; retry on transient 5xx.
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

  def patch
    super

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    upstream_lock_sha = "cc3cdf2307afa4e7703a36cfdf324893b3b4619ef9fbe365babde8e2f950814c"
    if Digest::SHA256.file(buildpath/"native/Cargo.lock").hexdigest != upstream_lock_sha
      odie "upstream lockfile changed; regenerate the OHOS lockfile"
    end
    cp tap_root/"Resources/rscode-desktop/lockfiles/native-Cargo.lock", buildpath/"native/Cargo.lock"

    source_root = tap_root/"Resources/rscode-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/rscode-desktop/platform-source/}).each do |file|
      source = tap_root/file
      relative = source.relative_path_from(source_root)
      destination = buildpath/relative
      odie "upstream added #{relative}; review the platform source" if destination.exist?
      destination.dirname.mkpath
      cp source, destination
    end
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/rscode-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # Node/tsx binds Unix sockets in TMPDIR; the home storage mount rejects
    # socket binds on OpenHarmony, while /tmp allows them.
    ENV["TMPDIR"] = "/tmp"
    # Homebrew's rustc_wrapper uses a /bin/bash shebang, which OpenHarmony lacks.
    ENV.delete("RUSTC_WRAPPER")

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    resource("vscode").stage(buildpath/"upstream")
    resource("openharmony-ability").stage(buildpath/"native/vendor/openharmony-ability")
    resource("mksh").stage(buildpath/"vendor/mksh")
    resource("ghostty").stage(buildpath/"vendor/ghostty")
    resource("gpui-ohos").stage(buildpath/"native/vendor/gpui-ohos")

    # pnpm 12.26 pins an engine version without an openharmony-arm64 binary;
    # align packageManager pins and lockfile templates with the 12.31.0 formula.
    %w[package.json build/package.json remote/package.json].each do |manifest|
      inreplace "upstream/#{manifest}",
                '"packageManager": "pnpm@12.26.0"',
                '"packageManager": "pnpm@12.31.0"'
    end
    system "patch", "-p1", "-d", "upstream",
           "-i", (tap_root/"Patches/rscode-desktop/vscode/tsgo.patch").to_s
    system "patch", "-p1", "-d", "upstream",
           "-i", (tap_root/"Patches/rscode-desktop/vscode/compile-extensions-esbuild.patch").to_s
    system "patch", "-p1", "-d", "upstream",
           "-i", (tap_root/"Patches/rscode-desktop/vscode/pnpm-12.31.patch").to_s
    system "patch", "-p1", "-d", "upstream",
           "-i", (tap_root/"Patches/rscode-desktop/vscode/webview-localhost.patch").to_s
    system "patch", "-p1", "-d", "upstream",
           "-i", (tap_root/"Patches/rscode-desktop/vscode/webview-pre-resize-observer.patch").to_s

    %w[bash bun curl jq node pnpm unzip].each do |tool|
      ENV.prepend_path "PATH", formula_opt_bin(tool).to_s
    end

    cd "upstream" do
      retrying do
        system "pnpm", "install", "--registry=https://registry.npmmirror.com",
               "--ignore-scripts", "--package-import-method=copy"
      end
      cd "build" do
        retrying do
          system "pnpm", "install", "--registry=https://registry.npmmirror.com",
                 "--ignore-scripts", "--package-import-method=copy"
        end
      end
      cd "remote" do
        retrying do
          system "pnpm", "install", "--registry=https://registry.npmmirror.com",
                 "--ignore-scripts", "--package-import-method=copy"
        end
      end
      system "pnpm", "run", "compile"
    end

    system "bun", "port/tools/build/build-exthost"
    cp res/"scripts/build-app.ts", "build-app.ts"
    ENV["OUT"] = (buildpath/"app").to_s
    system "bun", "build-app.ts"
    system formula_opt_bin("python@3.15")/"python3",
           (res/"scripts/patch-ohos-app.py").to_s,
           (buildpath/"app").to_s

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    # aws-lc-sys (via rustls) and napi-build-ohos resolve their NDK paths as
    # $OHOS_NDK_HOME/native/..., so OHOS_NDK_HOME is the SDK root; keep the
    # native-only path in OHOS_SDK_NATIVE too.
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk").to_s
    ENV["OHOS_SDK_NATIVE"] = ndk.to_s
    ENV.prepend_path "PATH", (ndk/"llvm/bin").to_s
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] =
      (ndk/"llvm/bin/aarch64-unknown-linux-ohos-clang").to_s
    ENV["CC_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang").to_s
    ENV["CXX_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang++").to_s
    ENV["AR_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/llvm-ar").to_s
    ENV["RANLIB_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/llvm-ranlib").to_s
    cflags = "--target=aarch64-linux-ohos --sysroot=#{ndk}/sysroot"
    ENV["CFLAGS_aarch64_unknown_linux_ohos"] = cflags
    ENV["CXXFLAGS_aarch64_unknown_linux_ohos"] = cflags
    ENV["SQLITE3_LIB_DIR"] = (formula_opt_prefix("sqlite")/"lib").to_s
    ENV["GHOSTTY_SOURCE_DIR"] = (buildpath/"vendor/ghostty").to_s
    zig_cache_dir = [ENV.fetch("OHOS_ZIG_CACHE_DIR", ""), "/var/cache/ohos-build/zig"]
                    .reject(&:empty?)
                    .map { |path| Pathname(path) }
                    .find(&:directory?)
    ENV["ZIG_GLOBAL_CACHE_DIR"] = (zig_cache_dir || (buildpath/"zig-global-cache")).to_s
    ENV["CARGO_TARGET_DIR"] = (buildpath/"target").to_s
    ENV["CARGO_PROFILE_RELEASE_DEBUG"] = "0"

    system "bash", "port/tools/build/fetch-ghostty-zig-packages"
    system formula_opt_bin("python@3.15")/"python3",
           (res/"scripts/build-shell.py").to_s,
           "--source", (buildpath/"vendor/mksh").to_s,
           "--sdk", (clt/"sdk/default/openharmony").to_s,
           "--output", (buildpath/"rscode-shell-bin").to_s,
           "--workdir", (buildpath/"shell-build").to_s
    sccache_dir = [ENV.fetch("OHOS_SCCACHE_DIR", ""), "/var/cache/ohos-build/sccache"]
                  .reject(&:empty?)
                  .map { |path| Pathname(path) }
                  .find(&:directory?)
    if sccache_dir
      ENV["SCCACHE_DIR"] = sccache_dir.to_s
      ENV["SCCACHE_CACHE_SIZE"] = "4G"
      ENV["RUSTC_WRAPPER"] = (formula_opt_prefix("sccache")/"bin/sccache").to_s
    end
    retrying do
      cd "native" do
        system "cargo", "build", "--release", "--locked",
               "--config", "profile.release.lto=false",
               "--config", "profile.release.codegen-units=16",
               "-p", "app", "--lib", "--target", "aarch64-unknown-linux-ohos"
      end
    end
    system formula_opt_prefix("sccache")/"bin/sccache", "--show-stats" if sccache_dir

    hap = buildpath/"hap"
    cp_r res/"hap", hap
    # Reserve +4 for local Developer ID sideload .app installs so they can
    # replace debug ACL HAPs of the same upstream version.
    version_code = version.to_s.delete(".").to_i + 10
    inreplace hap/"AppScope/app.json5", '"versionCode": 1', "\"versionCode\": #{version_code}"
    inreplace hap/"AppScope/app.json5", '"versionName": "0.1.0"', "\"versionName\": \"#{version}\""
    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "target/aarch64-unknown-linux-ohos/release/librscode_app.so", libs/"librscode_app.so"
    system ndk/"llvm/bin/llvm-strip", "--strip-unneeded", libs/"librscode_app.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs
    cp formula_opt_prefix("sqlite")/"lib/libsqlite3.so.0", libs
    cp formula_opt_prefix("zlib-ng-compat")/"lib/libz.so.1", libs

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    hvigor_libs = [
      (clt/"sdk/default/hms/toolchains/lib").to_s,
      (clt/"sdk/default/openharmony/toolchains/lib").to_s,
      clang_lib.to_s,
    ]
    # The CI container lacks the device's system libhilog; its stub is ignored
    # on HarmonyOS, where the system library is already on the loader path.
    unless %w[/lib64/platformsdk/libhilog.so /system/lib64/libhilog.so].any? { |path| File.exist?(path) }
      hvigor_libs.unshift((formula_opt_libexec("ohos-hap-clt")/"host-libs").to_s)
    end
    ENV["LD_LIBRARY_PATH"] = hvigor_libs.join(":")
    ENV["OHOS_HAP_CLT_HVIGOR_ROOT"] = (clt/"hvigor").to_s
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", (clt/"ohpm/bin/pm-cli.js").to_s, "install", "--all" }
      # The beta.5 WebView plugin drops response headers; ArkWeb needs CORS on resource responses.
      system "patch", "-p1", "-d", "entry/oh_modules/@ohos-rs/ability-plugin-webview",
             "-i", (tap_root/"Patches/rscode-desktop/ohos-modules/webview-response-headers.patch").to_s
      # AVPlayer resolves fd sources by path in the media service; play HNP media from an app-cache copy.
      system "patch", "-p1", "-d", "entry/oh_modules/@ohos-rs/ability-plugin-audio",
             "-i", (tap_root/"Patches/rscode-desktop/ohos-modules/audio-cache-copy.patch").to_s
      system "node", "--require", (formula_opt_libexec("ohos-hap-clt")/"hvigor-host.cjs").to_s,
             (clt/"hvigor/bin/hvigorw.js").to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap_built = hap/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    odie "hvigor did not produce #{hap_built}" unless hap_built.file?
    packaged = buildpath/"rscode-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           (res/"scripts/package-ohos.py").to_s,
           "--app", (buildpath/"app").to_s,
           "--shell", (buildpath/"rscode-shell-bin").to_s,
           "--bun", (formula_opt_bin("bun")/"bun").to_s,
           "--rg", (formula_opt_bin("ripgrep")/"rg").to_s,
           "--pcre2", (formula_opt_prefix("pcre2")/"lib/libpcre2-8.so.0").to_s,
           "--sdk", (clt/"sdk/default/openharmony").to_s,
           "--hap", hap_built.to_s,
           "--output", packaged.to_s,
           "--version", version.to_s

    libexec.install packaged => "rscode-desktop-unsigned.hap"
    hap_file = libexec/"rscode-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap_file).hexdigest

    (pkgshare/"ohos").mkpath
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "rscode-desktop: HAP versionName does not match formula"
    end
    # The base HAP declares ACCESS_USER_FULL_DISK for Developer ID sideload
    # installs, where READ_WRITE_USER_FILE is unavailable. Drop it from the ACL
    # overlay used by debug profiles, which keep READ_WRITE_USER_FILE.
    requested = module_json.fetch("module").fetch("requestPermissions", [])
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    (pkgshare/"module-acl.json").write JSON.generate(module_json)
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/rscode-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/rscode-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "entry", "ability" => "EntryAbility" },
      "variants"       => {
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
      Install the HAP on a connected device:
        ohos-app install rscode-desktop --ensure-acl

      RSCode needs the restricted permissions ALLOW_WRITABLE_CODE_MEMORY and
      ALLOW_EXTERNAL_NATIVE_CODE in the signing profile for its bundled Bun
      runtime and WebAssembly grammars; --ensure-acl refreshes the profile
      against the HAP. The weak-sandbox permissions expose host-installed
      toolchains (Git, Rust, Go, Clang, Python and others under
      ~/.harmonybrew/bin) to terminals and language tools.

      On first launch of a Developer ID .app, allow full-disk file access for
      RSCode in System Settings; RSCode then opens the workbench.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/rscode-desktop", descriptor["id"]
    hap = libexec/"rscode-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.rscode", descriptor.dig("artifact", "bundle_id")
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "entry", manifest.dig("module", "name")
    permissions = manifest.dig("module", "requestPermissions").map { |permission| permission["name"] }
    %w[
      ohos.permission.INTERNET
      ohos.permission.GET_NETWORK_INFO
      ohos.permission.READ_PASTEBOARD
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.WINDOW_TOPMOST
      ohos.permission.FILE_ACCESS_PERSIST
      ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
      ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE
    ].each { |name| assert_includes permissions, name }
    full_disk_permission = manifest.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl_manifest = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_manifest.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    assert_includes acl_permissions, "ohos.permission.READ_PASTEBOARD"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    uris = manifest.dig("module", "abilities").flat_map do |ability|
      (ability["skills"] || []).flat_map { |skill| skill["uris"] || [] }
    end
    assert uris.any? { |uri| uri["scheme"] == "rscode" }
    assert uris.any? { |uri| uri["scheme"] == "file" && uri["linkFeature"] == "FileOpen" }
    assert_equal "com.social4hyq.rscode", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal version.to_s.delete(".").to_i + 10, descriptor.dig("artifact", "version_code")

    package_spec = JSON.parse((tap_root/"Resources/rscode-desktop/app-package.json").read)
    assert_equal "libexec/rscode-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.FILE_ACCESS_PERSIST
      ohos.permission.GET_NETWORK_INFO
      ohos.permission.INTERNET
      ohos.permission.WINDOW_TOPMOST
      ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
    ], package_spec.fetch("sideload_permissions").sort

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "ACCESS_USER_FULL_DISK"
    assert_includes bytecode, "hasWeakSandboxAccess"
    assert_includes bytecode, "rscodePermissionGranted"
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "startDesktop"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/librscode_app.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing
    assert_match "libs/arm64-v8a/libsqlite3.so.0", listing
    assert_match "libs/arm64-v8a/libz.so.1", listing
    assert_match %r{hnp/arm64-v8a/rscode-app\.hnp}, listing
    assert_match %r{hnp/arm64-v8a/rscode-shell\.hnp}, listing
    assert_match %r{hnp/arm64-v8a/rscode-bun\.hnp}, listing
    assert_match %r{hnp/arm64-v8a/rscode-rg\.hnp}, listing
    hnp_packages = manifest.dig("module", "hnpPackages")
    assert_equal 4, hnp_packages.length
    assert hnp_packages.all? { |package| package["type"] == "private" }
    assert hnp_packages.all? { |package| package["independentSign"] == true }
    system "unzip", "-tq", hap
  end
end
