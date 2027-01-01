class OpencodeDesktop < Formula
  desc "Native Rune desktop client for the OpenCode coding agent"
  homepage "https://opencode.ai"
  url "https://github.com/anomalyco/opencode/archive/refs/tags/v2.7.0.tar.gz"
  sha256 "80e40681572056ebcd9e2edd1b28723935b49781c58af0b6734e77730503e344"
  license "MIT"
  revision 5

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    throttle days: 1
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/opencode-desktop-v2.7.0-r6"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "c6c19d5c9e49b6bf363247bbf00c715d49029dbb7948314c96209687df2d78c0"
  end

  depends_on "cmake" => :build
  depends_on "ninja" => :build
  depends_on "node" => :build
  depends_on "ohos-sdk" => :build
  depends_on "python@3.15" => :build
  depends_on "rust" => :build
  depends_on "social4hyq/core/libghostty-vt" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "social4hyq/core/opencode" => :build
  depends_on "unzip" => [:build, :test]

  patch_root = Pathname(__dir__).parent.parent

  # Publicly mirrored official CLT; ohos-hap-clt verifies and stages it.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # OpenCode pins Rune at this revision in Cargo.toml. The OHOS Vulkan and
  # windowing backend lives in Patches/opencode-desktop/rune.
  resource "rune" do
    url "https://github.com/anomalyco/rune/archive/68bbb641ccfa3d4f0539004b57fbacc8cc7c52cd.tar.gz"
    sha256 "293a0685623afcb275658c2c22672e08494761bf06678c8ef1befeba006a5569"

    Dir[(patch_root/"Patches/opencode-desktop/rune/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # OHOS Hex speech engine matching Hex's Chinese recommendation on desktop:
  # transcribe.cpp runs Qwen3-ASR 0.6B locally, with Silero VAD gating and OpenCC
  # Simplified Chinese formatting after decoding.
  resource "transcribe-cpp" do
    url "https://github.com/anomalyco/transcribe.cpp/archive/e5570b1e4584eacfb075d245366dc22a940e0f6e.tar.gz"
    sha256 "bf3057dfcc8f30fb6a65037429923876ac93822a171c4ad92f56b2a7b1fd0b96"

    Dir[(patch_root/"Patches/opencode-desktop/hex/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  Dir[(patch_root/"Patches/opencode-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/opencode-desktop/Cargo.lock
    Resources/opencode-desktop/app-package.json
    Resources/opencode-desktop/assets/icon.png
    Resources/opencode-desktop/hex/main.cpp
    Resources/opencode-desktop/hex-cjk/Cargo.lock
    Resources/opencode-desktop/hex-cjk/Cargo.toml
    Resources/opencode-desktop/hex-cjk/src/lib.rs
    Resources/opencode-desktop/licenses/apache-2.0.txt
    Resources/opencode-desktop/licenses/hex.txt
    Resources/opencode-desktop/licenses/transcribe-cpp.txt
    Resources/opencode-desktop/ohos/hap/AppScope/app.json5
    Resources/opencode-desktop/ohos/hap/AppScope/resources/base/element/string.json
    Resources/opencode-desktop/ohos/hap/build-profile.json5
    Resources/opencode-desktop/ohos/hap/entry/build-profile.json5
    Resources/opencode-desktop/ohos/hap/entry/hvigorfile.ts
    Resources/opencode-desktop/ohos/hap/entry/oh-package-lock.json5
    Resources/opencode-desktop/ohos/hap/entry/oh-package.json5
    Resources/opencode-desktop/ohos/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/opencode-desktop/ohos/hap/entry/src/main/ets/pages/Index.ets
    Resources/opencode-desktop/ohos/hap/entry/src/main/ets/pages/RuneMain.ets
    Resources/opencode-desktop/ohos/hap/entry/src/main/ets/types/libopencode_desktop_ohos/Index.d.ts
    Resources/opencode-desktop/ohos/hap/entry/src/main/ets/types/libopencode_desktop_ohos/oh-package.json5
    Resources/opencode-desktop/ohos/hap/entry/src/main/module.json5
    Resources/opencode-desktop/ohos/hap/entry/src/main/resources/base/element/color.json
    Resources/opencode-desktop/ohos/hap/entry/src/main/resources/base/element/float.json
    Resources/opencode-desktop/ohos/hap/entry/src/main/resources/base/element/string.json
    Resources/opencode-desktop/ohos/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/opencode-desktop/ohos/hap/hvigor/hvigor-config.json5
    Resources/opencode-desktop/ohos/hap/hvigorfile.ts
    Resources/opencode-desktop/ohos/hap/oh-package.json5
    Resources/opencode-desktop/ohos/native/Cargo.toml
    Resources/opencode-desktop/ohos/native/build.rs
    Resources/opencode-desktop/ohos/native/src/lib.rs
  ].freeze

  # ohpm and cargo fetch over the network; retry on transient failures.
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
    res = tap_root/"Resources/opencode-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # Stage the publicly mirrored CLI tools used by hvigor/ohpm.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("social4hyq/core/ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s
    # Node 26 resolves the staged opencode package.json ("type": "module") as the
    # nearest package scope for CLT scripts; keep the CLT's own scripts CommonJS.
    (clt/"package.json").write "{\"type\":\"commonjs\"}\n"

    # Stage the patched Rune source and the NAPI host crate.
    rune_root = buildpath/"rune-src"
    resource("rune").stage(rune_root)

    crate_dir = buildpath/"packages/desktop/apps/desktop-ohos"
    odie "upstream added #{crate_dir.relative_path_from(buildpath)}; review the OHOS host crate" if crate_dir.exist?
    cp_r res/"ohos/native", crate_dir
    cp res/"Cargo.lock", buildpath/"packages/desktop/Cargo.lock"

    # libghostty-vt's Zig archive carries weak calloc/free stubs that override
    # libc and break zstd; strip them before linking the static archive.
    ndk = formula_opt_prefix("ohos-sdk")/"native"
    llvm = ndk/"llvm/bin"
    ghostty_src = formula_opt_prefix("social4hyq/core/libghostty-vt")/"lib/libghostty-vt.a"
    odie "missing libghostty-vt static archive" unless ghostty_src.file?
    ghostty_list = Utils.safe_popen_read(llvm/"llvm-ar", "t", ghostty_src.to_s)
    ghostty_members = ghostty_list.lines.map(&:strip).reject(&:empty?)
    ghostty_dir = buildpath/"ghostty-archive"
    ghostty_dir.mkpath
    cd ghostty_dir do
      system (llvm/"llvm-ar").to_s, "x", ghostty_src.to_s
    end
    zcu = ghostty_dir/"ghostty-vt-static_zcu.o"
    odie "libghostty-vt archive layout changed" unless zcu.file?
    system (llvm/"llvm-objcopy").to_s, "--strip-symbol=calloc", "--strip-symbol=free", zcu.to_s
    members = ghostty_members.map { |member| ghostty_dir/File.basename(member) }
    members.each { |member| odie "missing libghostty-vt member #{member.basename}" unless member.file? }
    ghostty_archive = buildpath/"libghostty-vt-fixed.a"
    system (llvm/"llvm-ar").to_s, "rcs", ghostty_archive.to_s, *members.map(&:to_s)

    ENV["GHOSTTY_VT_LIB"] = ghostty_archive.to_s
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk").to_s
    ENV.prepend_path "PATH", llvm.to_s
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] =
      (llvm/"aarch64-unknown-linux-ohos-clang").to_s
    ENV["CC_aarch64_unknown_linux_ohos"] = (llvm/"aarch64-unknown-linux-ohos-clang").to_s
    ENV["CXX_aarch64_unknown_linux_ohos"] = (llvm/"aarch64-unknown-linux-ohos-clang++").to_s
    ENV["AR_aarch64_unknown_linux_ohos"] = (llvm/"llvm-ar").to_s
    ENV["RANLIB_aarch64_unknown_linux_ohos"] = (llvm/"llvm-ranlib").to_s
    ENV["OPENCODE_RUNE_BUILD_CHANNEL"] = "stable"
    ENV["OPENCODE_RUNE_VERSION"] = version.to_s
    ENV["OPENCODE_RUNE_BUNDLE_ID"] = "com.social4hyq.opencode"
    ENV["OPENCODE_RUNE_WINDOW_TITLE"] = "OpenCode"

    cd "packages/desktop" do
      retrying do
        # Upstream's release-thin profile keeps near-release performance while avoiding
        # fat LTO's ~10 GB single-rustc link that gets OOM-killed on CI builders.
        system "cargo", "build", "--lib", "--profile", "release-thin", "--locked",
               "--target", "aarch64-unknown-linux-ohos", "-p", "opencode-desktop-ohos"
      end
    end

    built = buildpath.glob("packages/desktop/target/**/libopencode_desktop_ohos.so").max_by(&:mtime)
    odie "cargo did not produce libopencode_desktop_ohos.so" if built.nil?

    # Build the bundled OHOS Hex capture service and Qwen3-ASR engine.
    transcribe_src = buildpath/"transcribe.cpp"
    resource("transcribe-cpp").stage(transcribe_src)
    transcribe_build = buildpath/"transcribe-build"
    cmake = formula_opt_bin("cmake")/"cmake"
    ninja = formula_opt_bin("ninja")/"ninja"
    system cmake.to_s, "-S", transcribe_src.to_s, "-B", transcribe_build.to_s,
           "-G", "Ninja",
           "-DCMAKE_TOOLCHAIN_FILE=#{ndk}/build/cmake/ohos.toolchain.cmake",
           "-DCMAKE_MAKE_PROGRAM=#{ninja}",
           "-DCMAKE_BUILD_TYPE=Release",
           "-DCMAKE_C_FLAGS=-march=armv8.2-a+dotprod+fp16",
           "-DCMAKE_CXX_FLAGS=-march=armv8.2-a+dotprod+fp16",
           "-DCMAKE_POSITION_INDEPENDENT_CODE=ON",
           "-DTRANSCRIBE_BUILD_TESTS=OFF",
           "-DTRANSCRIBE_BUILD_EXAMPLES=OFF",
           "-DTRANSCRIBE_BUILD_TOOLS=OFF",
           "-DTRANSCRIBE_METAL=OFF",
           "-DTRANSCRIBE_VULKAN=OFF",
           "-DTRANSCRIBE_CUDA=OFF",
           "-DTRANSCRIBE_BUILD_SHARED=OFF",
           "-DTRANSCRIBE_INSTALL=OFF",
           "-DTRANSCRIBE_LTO=OFF",
           "-DTRANSCRIBE_CPU_DISPATCH=OFF",
           "-DTRANSCRIBE_USE_OPENMP=OFF",
           "-DGGML_NATIVE=OFF",
           "-DGGML_OPENMP=OFF",
           "-DGGML_BLAS=OFF",
           "-DGGML_LLAMAFILE=OFF"
    system cmake.to_s, "--build", transcribe_build.to_s, "--target", "transcribe",
           "--parallel", ENV.make_jobs.to_s

    cjk_src = buildpath/"hex-cjk-src"
    cp_r res/"hex-cjk", cjk_src
    cjk_target = buildpath/"hex-cjk-target"
    cd cjk_src do
      retrying do
        system "cargo", "build", "--lib", "--release", "--locked",
               "--target", "aarch64-unknown-linux-ohos",
               "--target-dir", cjk_target.to_s
      end
    end
    cjk_lib = cjk_target/"aarch64-unknown-linux-ohos/release/libhex_cjk_post.a"
    odie "cjk postprocessor staticlib was not built" unless cjk_lib.file?

    hex_library = buildpath/"libopencode_hex.so"
    system (llvm/"aarch64-unknown-linux-ohos-clang++").to_s,
           "-std=c++17", "-O2", "-DNDEBUG", "-fPIC", "-shared", "-fvisibility=hidden",
           "-Wl,--exclude-libs,ALL", "-Wl,-soname,libopencode_hex.so", "-Wl,--gc-sections",
           "-I#{transcribe_src}/include",
           (res/"hex/main.cpp").to_s,
           "-Wl,--start-group",
           (transcribe_build/"src/libtranscribe.a").to_s,
           (transcribe_build/"ggml/src/libggml.a").to_s,
           (transcribe_build/"ggml/src/libggml-cpu.a").to_s,
           (transcribe_build/"ggml/src/libggml-base.a").to_s,
           cjk_lib.to_s,
           "-Wl,--end-group",
           "-lohaudio", "-ldl", "-lm", "-lpthread",
           "-o", hex_library.to_s
    system (llvm/"llvm-strip").to_s, "--strip-unneeded", hex_library.to_s

    hap = buildpath/"hap"
    cp_r res/"ohos/hap", hap
    notices = hap/"entry/src/main/resources/rawfile/licenses"
    notices.mkpath
    %w[transcribe-cpp.txt hex.txt apache-2.0.txt].each do |name|
      cp res/"licenses"/name, notices/name
    end

    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 8) && minor.between?(0, 249) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace hap/"AppScope/app.json5", '"versionCode": 1', "\"versionCode\": #{version_code}"
    inreplace hap/"AppScope/app.json5", '"versionName": "0.1.0"', "\"versionName\": \"#{version}\""

    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp built, libs/"libopencode_desktop_ohos.so"
    cp hex_library, libs
    system llvm/"llvm-strip", "--strip-unneeded", libs/"libopencode_desktop_ohos.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs
    %w[
      AppScope/resources/base/media
      entry/src/main/resources/base/media
    ].each do |dir|
      (hap/dir).mkpath
      cp res/"assets/icon.png", hap/dir/"icon.png"
    end

    # ohpm and ohos_packing_tool need the staged SDK libraries on the search
    # path; the hvigor wrapper extends this same value for the assemble step.
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    # An oversized RLIMIT_NOFILE breaks the musl FD table in hvigor.
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", (clt/"ohpm/bin/pm-cli.js").to_s, "install", "--all" }
      begin
        system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
               "--mode", "module", "-p", "product=default", "--no-daemon"
      rescue BuildError
        # The wrapper prepends its host libhilog stub. On a real device the system
        # loader provides libhilog itself and rejects the stub, so retry hvigor
        # directly with the same CLT environment and its system-util patch.
        hap_clt_libexec = formula_opt_prefix("social4hyq/core/ohos-hap-clt")/"libexec"
        ENV["OHOS_HAP_CLT_HVIGOR_ROOT"] = (clt/"hvigor").to_s
        system "node", "--require", (hap_clt_libexec/"hvigor-host.cjs").to_s,
               (clt/"hvigor/bin/hvigorw.js").to_s, "assembleHap",
               "--mode", "module", "-p", "product=default", "--no-daemon"
      end
    end

    built_hap = hap/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    odie "hvigor did not produce #{built_hap}" unless built_hap.file?
    embed_spec = buildpath/"opencode-embed.json"
    embed_spec.write JSON.generate("files" => [
      { "source" => (formula_opt_bin("opencode")/"opencode").to_s,
        "target" => "libs/arm64-v8a/opencode.bin", "mode" => 0755,
        "stored" => true, "executable" => true },
    ])
    embedded_hap = buildpath/"opencode-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           built_hap, embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap => "opencode-desktop-unsigned.hap"

    hap_file = libexec/"opencode-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "opencode-desktop: HAP versionName does not match formula"
    end

    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    (pkgshare/"ohos").mkpath
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/opencode-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/opencode-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_file).hexdigest,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "entry", "ability" => "EntryAbility" },
      "signing_profile" => "opencode-desktop-acl",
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
      Install the HAP on a connected device:
        ohos-app install opencode-desktop --ensure-acl
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/opencode-desktop", descriptor["id"]
    hap = libexec/"opencode-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.opencode", descriptor.dig("artifact", "bundle_id")
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal "opencode-desktop-acl", descriptor["signing_profile"]
    assert_nil descriptor["personalization"]
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "entry", manifest.dig("module", "name")
    assert_equal "com.social4hyq.opencode", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal 26, descriptor.dig("artifact", "api")
    assert_equal ["arm64-v8a"], descriptor.dig("artifact", "abis")

    assert_operator descriptor.dig("artifact", "version_code"), :>, 20006000

    permissions = manifest.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], permissions.sort
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |permission| permission["name"] }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      assert_includes acl_permissions, name
    end
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_equal manifest.fetch("module").except("requestPermissions"),
                 acl.fetch("module").except("requestPermissions")

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/opencode.bin", listing
    assert manifest.fetch("module").fetch("extractNativeLibs")
    assert_includes manifest.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/opencode.bin"
    assert_includes acl.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/opencode.bin"
    assert_match "libs/arm64-v8a/libopencode_desktop_ohos.so", listing
    assert_match "libs/arm64-v8a/libopencode_hex.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing
    assert_match "ets/modules.abc", listing
    assert_match "resources/base/media/icon.png", listing
    assert_match "resources/rawfile/licenses/transcribe-cpp.txt", listing
    assert_match "resources/rawfile/licenses/hex.txt", listing
    assert_match "resources/rawfile/licenses/apache-2.0.txt", listing
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"
    assert_includes bytecode, "pages/RuneMain"
    assert_includes bytecode, "opencode-uc-menu-"
    assert_includes bytecode, "requestUcMenuModel"
    assert_includes bytecode, "requestUcTheme"

    package_spec = JSON.parse((tap_root/"Resources/opencode-desktop/app-package.json").read)
    assert_equal "libexec/opencode-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["cli"]
    assert_nil package_spec["trees"]
    assert_nil package_spec["app_files"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort

    ohos_patch = (tap_root/"Patches/opencode-desktop/rune/ohos.patch").read
    assert_match "crates/rune-window/src/ohos.rs", ohos_patch
    assert_match "update_window_geometry", ohos_patch
    assert_match "set_ime_cursor_area", ohos_patch
    assert_match "Box::leak", ohos_patch
    cli_patch_name = "packages_desktop_apps_desktop_src_workspace_servers_sidecar_cli.rs.patch"
    cli_patch = (tap_root/"Patches/opencode-desktop/ohos"/cli_patch_name).read
    uc_menu_patch_name = "packages_desktop_apps_desktop_src_uc_menu_bar.rs.patch"
    uc_menu_patch = (tap_root/"Patches/opencode-desktop/ohos"/uc_menu_patch_name).read
    assert_match "ohos_menu_pick", uc_menu_patch
    assert_match "ohos_menu_json", uc_menu_patch
    theme_patch = (tap_root/"Patches/opencode-desktop/ohos/packages_desktop_zz_ohos_theme_bridge.rs.patch").read
    assert_match "ohos_theme_json", theme_patch
    rune_theme_patch = (tap_root/"Patches/opencode-desktop/rune/zz_ohos_system_dark_mirror.patch").read
    assert_match "RUNTIME_SYSTEM_DARK", rune_theme_patch
    assert_match 'target_env = "ohos"', cli_patch
    assert_match "OPENCODE_DESKTOP_BUNDLED_CLI", cli_patch
    assert_match "opencode.bin", cli_patch
    refute_match "hex-model", listing
    hex_install_name = "packages_desktop_crates_hex-client_src_install.rs.patch"
    hex_install_patch = (tap_root/"Patches/opencode-desktop/ohos"/hex_install_name).read
    assert_match "enable_bundled", hex_install_patch
    assert_match "OPENCODE_DESKTOP_BUNDLED_HEX", hex_install_patch
    assert_match "opencode_hex_start", hex_install_patch
    assert_match "Install Hex", hex_install_patch
    assert_match "Qwen3-ASR-0.6B-Q8_0.gguf", hex_install_patch
    transcribe_patch = (tap_root/"Patches/opencode-desktop/hex/transcribe-ohos.patch").read
    assert_match "__OHOS__", transcribe_patch
    hex_source = (tap_root/"Resources/opencode-desktop/hex/main.cpp").read
    assert_match "transcribe_run", hex_source
    assert_match "transcribe_vad_run", hex_source
    assert_match "hex_cjk_format_simplified", hex_source
    assert_match "Qwen3-ASR-0.6B-Q8_0.gguf", hex_source
    assert_match "Phase::Finished", hex_source
    system "unzip", "-tq", hap
  end
end
