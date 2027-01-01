class ZedDesktop < Formula
  desc "High-performance multiplayer code editor, unsigned OHOS HAP"
  homepage "https://zed.dev"
  url "https://github.com/zed-industries/zed/archive/26894dd00047bf8ee8eeed0bfb555ea347054986.tar.gz"
  version "1.34.0"
  sha256 "d01cde41672afc89261b5c9e78de8b41206af134eaafac5a39e7c297fa9b8c15"
  license "GPL-3.0-or-later"

  livecheck do
    url "https://github.com/zed-industries/zed.git"
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/zed-desktop-v1.34.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "50c614a6eec533261909b7e4dcf5d2f37ac5291142b860d63c86e9aa162dd7b8"
  end

  depends_on "cmake" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-sdk" => :build
  depends_on "python@3.15" => :build
  depends_on "rust" => :build
  depends_on "sccache" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]

  patch_root = Pathname(__dir__).parent.parent

  # Zed 1.33+ extracted gpui crates into zed-industries/gpui; stage and patch it locally.
  resource "gpui" do
    url "https://github.com/zed-industries/gpui/archive/ae352876787d0f3ec39592b7ba8fc6186eb4700e.tar.gz"
    sha256 "f1e9dfef401a2cbb7250370ea7b1cf4db72f6ec82c7d2f00e8ec3df1bdb94e3e"

    Dir[(patch_root/"Patches/zed-desktop/gpui/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # GPUI's OpenHarmony backend adapted for Zed's GPUI interfaces.
  resource "gpui-ohos" do
    url "https://github.com/ohos-rs/gpui-ohos/archive/9b8abdbbca4562f1520612118cd080ef6624c42a.tar.gz"
    sha256 "676cf26c7adcf285f07d4c334f5cf7377582d32b7970e242662d5882e1f750ed"

    Dir[(patch_root/"Patches/zed-desktop/gpui-ohos/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # The published Ability beta.5 lacks the tap's IME Enter handling fixes;
  # these patches keep physical Enter and IME candidates working in Zed.
  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.5.crate"
    sha256 "c3d65db22273d3afdef8fd8eb9411546243aae365236829e67a8deca79eed5f1"

    Dir[(patch_root/"Patches/zed-desktop/openharmony-ability/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # OHOS seccomp terminates on openat2 instead of returning ENOSYS. Override
  # cap-primitives so WASI extension setup uses its fallback path.
  resource "cap-primitives" do
    url "https://static.crates.io/crates/cap-primitives/cap-primitives-4.0.3.crate"
    sha256 "8b5f74729fd2f44701d1a8eb47e906cdb3ccd9ec0f02baad85a744b791940b18"

    Dir[(patch_root/"Patches/zed-desktop/cap-primitives/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # wasmtime-wasi 48 vendors its own copy of the cap-primitives filesystem
  # code; override it too so WASI extension loading skips openat2 on OHOS.
  resource "wasmtime-wasi" do
    url "https://static.crates.io/crates/wasmtime-wasi/wasmtime-wasi-48.0.7.crate"
    sha256 "3ef0d3ec88f9406bc5e498848489c49ff515577500acc9f03fa93d0883dce435"

    Dir[(patch_root/"Patches/zed-desktop/wasmtime-wasi/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # The OpenHarmony arm64 Node runtime zed-ohos packages into an HNP for the
  # terminal and language servers; package-node.py disables libuv's io_uring
  # setup because OHOS seccomp traps syscall 425 with SIGSYS.
  resource "node-runtime" do
    url "https://ohos-node.com/dist/v24.22.1/node-v24.22.1-openharmony-arm64.tar.xz"
    sha256 "ed7bee632e3a80c6a8df02cab690fef9781b8ae54754fe4ee7137ace5aa56658"
  end

  # The Zed OHOS port maintains the mksh Unicode patch upstream.
  resource "mksh-unicode-patch" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/zed-ohos/script/patches/mksh-unicode.patch"
    sha256 "981f11724326de9d6578a7a121e0ca6787dad39c85dd4b2c06491a34a348667d"
  end

  # Reuse unchanged OpenHarmony source files from the maintained Zed port.
  resource "ohos-audio-input" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/crates/audio/src/audio_pipeline_ohos/input.rs"
    sha256 "4ef44b3388ff0475b1ec5d827888c397a1f070e0c623f60b3a879bdab084e4eb"
  end

  resource "ohos-audio-output" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/crates/audio/src/audio_pipeline_ohos/output.rs"
    sha256 "af74efef8487ee403581d7cd464c80a388ffa8115249c8e2acfe1f975363a96d"
  end

  resource "ohos-pty" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/crates/terminal/src/ohos_pty.rs"
    sha256 "a99b075be4e7b525da8eee073e80fa154042891c1a49f9c2e7a09b816a862221"
  end

  resource "ohos-shell-unicode-test" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/zed-ohos/script/test-shell-unicode.py"
    sha256 "00260b93caf53e8ca9ddb94a52ce826c66169edc3c4138ba133493933ad7336e"
  end

  resource "ohos-native-diagnostics" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/zed-ohos/ohos/entry/src/main/ets/entryability/NativeDiagnostics.ets"
    sha256 "17dc2d7293fc8eac78ccfd4fa8c1e4d9cc31c3b19965f870c634ece60c538624"
  end

  resource "ohos-build-shell" do
    url "https://raw.githubusercontent.com/ohos-rs/zed/1304801243a81565ec596c72210ce268b27e70e1/zed-ohos/script/build-shell.py"
    sha256 "aec6dc06dea9d779ae5f22577a2d0c9f1c500da181981ca4697e0f400771d21d"
  end

  # Publicly mirrored official CLT; ohos-hap-clt verifies the archive digest.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  Dir[(patch_root/"Patches/zed-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The bundled LiveKit client HAR is built from @hxa-atpc/client_sdk 1.0.0
  # with per-track OHOS screen-audio support; libohos_webrtc.so is rebuilt
  # from CPF-ApplicationTPC/ohos_webrtc v1.0.5 source with the matching
  # track routing and playback-queue statistics patches.
  LIVEKIT_ARTIFACTS = {
    "client_sdk.har"          => "43802b39b136723762c45fcd0abdf8c4a941e05a4c8d03547191c01c1b475a9b",
    "client-sdk.patch"        => "8bc8ed748be2784722d3c9b883b142b0807150a070ce5c4d4c13e472b39d1590",
    "libohos_webrtc.so.part1" => "8640f49cb721b6433f6860539665e42411c99bf26a02df78ca39f4889e3db63d",
    "libohos_webrtc.so.part2" => "85998a3618ee0e60fa1794d16651f6d43c5732c106eb1122adf8d682e41c94e8",
    "ohos-webrtc.patch"       => "862db63c1654ae38005eafd71f4e453eb522e9bc1283b6147ff3461ae37a92d8",
  }.freeze

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/zed-desktop/app-package.json
    Resources/zed-desktop/assets/zed_icon.png
    Resources/zed-desktop/lockfiles/Cargo.lock
    Resources/zed-desktop/livekit/client-sdk.patch
    Resources/zed-desktop/livekit/client_sdk.har
    Resources/zed-desktop/livekit/libohos_webrtc.so.part1
    Resources/zed-desktop/livekit/libohos_webrtc.so.part2
    Resources/zed-desktop/livekit/ohos-webrtc.patch
  ].freeze

  # ohpm fetches packages over the network; retry on transient 5xx.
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
    res = tap_root/"Resources/zed-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # This generated lockfile belongs to the independent OHOS workspace.
    # Preserve the exact resolved dependencies for the locked Cargo build.
    lockfile = buildpath/"zed-ohos/Cargo.lock"
    odie "upstream added zed-ohos/Cargo.lock; review the generated lockfile" if lockfile.exist?
    cp res/"lockfiles/Cargo.lock", lockfile

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    resource("gpui").stage(buildpath/"vendor/gpui")
    resource("gpui-ohos").stage(buildpath/"vendor/gpui-ohos")
    resource("openharmony-ability").stage(buildpath/"vendor/openharmony-ability")
    resource("cap-primitives").stage(buildpath/"vendor/cap-primitives")
    resource("wasmtime-wasi").stage(buildpath/"vendor/wasmtime-wasi")
    node_archive = resource("node-runtime")
    node_archive.fetch
    {
      "mksh-unicode-patch"      => "zed-ohos/script/patches/mksh-unicode.patch",
      "ohos-audio-input"        => "crates/audio/src/audio_pipeline_ohos/input.rs",
      "ohos-audio-output"       => "crates/audio/src/audio_pipeline_ohos/output.rs",
      "ohos-pty"                => "crates/terminal/src/ohos_pty.rs",
      "ohos-shell-unicode-test" => "zed-ohos/script/test-shell-unicode.py",
      "ohos-native-diagnostics" => "zed-ohos/ohos/entry/src/main/ets/entryability/NativeDiagnostics.ets",
      "ohos-build-shell"        => "zed-ohos/script/build-shell.py",
    }.each do |name, path|
      source = resource(name)
      source.fetch
      destination = buildpath/path
      odie "upstream added #{path}; review the staged OHOS source" if destination.exist?
      destination.dirname.mkpath
      cp source.cached_download, destination
    end

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk").to_s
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

    # rustc asks the linker for libgcc_s, which the NDK does not have: give it
    # an empty one. Keep the target flags from zed/.cargo/config.toml, which
    # would otherwise be replaced by environment rustflags.
    stubs = buildpath/"target/ohos-stubs"
    stubs.mkpath
    (stubs/"empty.c").write "/* stub */\n"
    system ndk/"llvm/bin/clang", "--target=aarch64-linux-ohos", "--sysroot=#{ndk}/sysroot",
           "-shared", "-fPIC", "-o", stubs/"libgcc_s.so", stubs/"empty.c"
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_RUSTFLAGS"] = [
      "-C", "symbol-mangling-version=v0",
      "--cfg", "tokio_unstable",
      "--cfg", "gles",
      "-C", "target-feature=+fp16",
      "-L", "native=#{stubs}"
    ].join(" ")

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
      cd "zed-ohos" do
        system "cargo", "build", "--release", "--lib", "--locked", "--target", "aarch64-unknown-linux-ohos"
      end
    end
    system formula_opt_prefix("sccache")/"bin/sccache", "--show-stats" if sccache_dir

    hap = buildpath/"zed-ohos/ohos"
    LIVEKIT_ARTIFACTS.each do |name, sha256|
      source = res/"livekit"/name
      odie "LiveKit artifact checksum mismatch: #{name}" if Digest::SHA256.file(source).hexdigest != sha256
    end
    (hap/"hars").mkpath
    cp res/"livekit/client_sdk.har", hap/"hars/client_sdk.har"

    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 8) && minor.between?(0, 249) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace hap/"AppScope/app.json5", '"versionCode": 1', "\"versionCode\": #{version_code}"
    inreplace hap/"AppScope/app.json5", '"versionName": "0.1.0"',
                                         "\"versionName\": \"#{version}\""

    media = [
      hap/"AppScope/resources/base/media",
      hap/"entry/src/main/resources/base/media",
    ]
    media.each do |dir|
      dir.mkpath
      cp res/"assets/zed_icon.png", dir/"zed_icon.png"
    end

    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "zed-ohos/target/aarch64-unknown-linux-ohos/release/libzed.so", libs/"libzed.so"
    system ndk/"llvm/bin/llvm-strip", "--strip-unneeded", libs/"libzed.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", clt/"ohpm/bin/pm-cli.js", "install", "--all" }
      webrtc_dir = hap/"oh_modules/.ohpm/@ohos+webrtc@*/oh_modules/@ohos/webrtc"
      webrtc_libs = Dir[(webrtc_dir/"libs/arm64-v8a/libohos_webrtc.so").to_s]
      odie "missing @ohos/webrtc native library" if webrtc_libs.empty?
      webrtc_parts = %w[libohos_webrtc.so.part1 libohos_webrtc.so.part2]
      webrtc_libs.each do |path|
        File.open(path, "wb") do |out|
          webrtc_parts.each do |part|
            out.write((res/"livekit"/part).binread)
          end
        end
      end
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap_built = hap/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    odie "hvigor did not produce #{hap_built}" unless hap_built.file?
    packaged = buildpath/"zed-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           "zed-ohos/script/package-node.py",
           "--sdk", (clt/"sdk/default/openharmony").to_s,
           "--archive", node_archive.cached_download.to_s,
           "--hap", hap_built.to_s,
           "--output", packaged.to_s

    libexec.install packaged => "zed-desktop-unsigned.hap"
    hap = libexec/"zed-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest

    (pkgshare/"ohos").mkpath
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "zed-desktop: HAP versionName does not match formula"
    end
    # The base HAP declares ACCESS_USER_FULL_DISK for Developer ID sideload
    # installs, where READ_WRITE_USER_FILE is unavailable. Drop it from the ACL
    # overlay used by debug profiles.
    requested = module_json.fetch("module").fetch("requestPermissions", [])
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    (pkgshare/"module-acl.json").write JSON.generate(module_json)
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/zed-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/zed-desktop-unsigned.hap",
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

    zed_cli = <<~SH
      #!/bin/sh
      set -eu
      app="com.social4hyq.zed"
      version="__VERSION__"
      usage() {
        cat <<'EOF'
      Zed for OpenHarmony

      Usage:
        zed [path...]       Open files or folders in Zed
        zed --version       Print the installed Zed version
        zed --help          Show this help

      The command forwards existing paths to the installed HAP through aa start.
      EOF
      }
      case "${1:-}" in
        -h|--help) usage; exit 0 ;;
        -v|--version) echo "zed $version"; exit 0 ;;
        -n|--new-window)
          echo "zed: --new-window is not supported by the HAP launcher" >&2
          exit 2 ;;
        --wait|-w)
          echo "zed: --wait is not supported by the HAP launcher" >&2
          exit 2 ;;
        --) shift ;;
      esac
      if ! command -v aa >/dev/null 2>&1; then
        echo "zed: the OpenHarmony aa command is not available in PATH" >&2
        exit 127
      fi
      if [ "$#" -eq 0 ]; then
        aa start -a EntryAbility -b "$app" -m entry
        exit $?
      fi
      for arg in "$@"; do
        case "$arg" in
          -*) echo "zed: unknown option: $arg" >&2; usage >&2; exit 2 ;;
        esac
        if [ ! -e "$arg" ]; then
          echo "zed: path does not exist: $arg" >&2
          exit 1
        fi
        abs=$(cd "$(dirname "$arg")" && pwd)/$(basename "$arg")
        if command -v python3 >/dev/null 2>&1; then
          uri=$(python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).as_uri())' "$abs")
        else
          uri="file://$abs"
        fi
        aa start -a EntryAbility -b "$app" -m entry -U "$uri"
      done
    SH
    bin.mkpath
    (bin/"zed").write zed_cli.sub("__VERSION__", version.to_s)
    (bin/"zed").chmod 0755
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install zed-desktop --ensure-acl

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to Zed.

      Then launch it from a terminal with `zed` or `zed /path/to/file-or-folder`.

      Zed needs the restricted permissions ALLOW_WRITABLE_CODE_MEMORY and
      ALLOW_EXTERNAL_NATIVE_CODE in the signing profile for its bundled Node;
      --ensure-acl refreshes the profile against the HAP. The weak-sandbox
      permissions expose host-installed toolchains (Git, Rust, Go, Clang,
      Python and others under ~/.harmonybrew/bin) to terminals and language
      tools, so optional runtimes do not need to be bundled in the HAP.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    assert_match "zed #{version}", shell_output("#{bin}/zed --version")
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/zed-desktop", descriptor["id"]
    hap = libexec/"zed-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.zed", descriptor.dig("artifact", "bundle_id")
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
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.READ_PASTEBOARD
      ohos.permission.FILE_ACCESS_PERSIST
      ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
      ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE
    ].each { |name| assert_includes permissions, name }
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    app_spec = JSON.parse((tap_root/"Resources/zed-desktop/app-package.json").read)
    refute app_spec.key?("module_overlay")
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CAMERA
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.FILE_ACCESS_PERSIST
      ohos.permission.GET_NETWORK_INFO
      ohos.permission.INTERNET
      ohos.permission.KEEP_BACKGROUND_RUNNING
      ohos.permission.MICROPHONE
      ohos.permission.PREPARE_APP_TERMINATE
    ], app_spec.fetch("sideload_permissions").sort
    assert_operator descriptor.dig("artifact", "version_code"), :>, 10033000
    assert_equal "com.social4hyq.zed", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "ets/modules.abc", listing
    assert_match "libs/arm64-v8a/libzed.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing
    assert_match "libs/arm64-v8a/libohos_webrtc.so", listing
    assert_match "libs/arm64-v8a/liblivekit_frame_observer.so", listing
    assert_match %r{hnp/arm64-v8a/zed-node\.hnp}, listing
    assert_match %r{hnp/arm64-v8a/zed-shell\.hnp}, listing
    hnp_packages = manifest.dig("module", "hnpPackages")
    assert_equal 2, hnp_packages.length
    assert hnp_packages.all? { |package| package["type"] == "private" }
    assert hnp_packages.all? { |package| package["independentSign"] == true }
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "ACCESS_USER_FULL_DISK"
    assert_includes bytecode, "CUSTOM_SANDBOX"
    assert_includes bytecode, "zedPermissionGranted"
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"
    # Sideload .app profiles cannot grant ALLOW_WRITABLE_CODE_MEMORY, so
    # Wasmtime must run tree-sitter and extensions through Pulley.
    assert_match '"pulley"', (tap_root/"Patches/zed-desktop/ohos/Cargo.toml.patch").read
    assert_match '"pulley64"',
                 (tap_root/"Patches/zed-desktop/ohos/crates_language_src_language.rs.patch").read
    assert_match '"pulley64"',
                 (tap_root/"Patches/zed-desktop/ohos/crates_extension_host_src_wasm_host.rs.patch").read
    pulley_probe = "unzip -p #{hap} libs/arm64-v8a/libzed.so | " \
                   "grep -aq 'Failed to configure Wasmtime Pulley target'"
    assert system("sh", "-c", pulley_probe)
    system "unzip", "-tq", hap
  end
end
