class WincDesktop < Formula
  desc "Lightweight native desktop code editor, unsigned OHOS HAP"
  homepage "https://winc.si"
  url "https://github.com/DEEIX-AI/Winc/archive/refs/tags/v0.4.408.tar.gz"
  sha256 "cc852c23a3b918c74ba10641a001bdb9155f13d526018c3aac3ee12eb99410f6"
  license "GPL-3.0-or-later"

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_latest
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "rust" => :build
  depends_on "unzip" => [:build, :test]

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "cpui-render" do
    url "https://static.crates.io/crates/cpui-render/cpui-render-0.5.0.crate"
    sha256 "5891e64ef429becf48aef97e26aa7ba28f3aff24f43b7123f6e5f7e08a13b0bd"
  end

  resource "winit" do
    url "https://static.crates.io/crates/winit/winit-0.30.13.crate"
    sha256 "a6755fa58a9f8350bd1e472d4c3fcc25f824ec358933bba33306d0b63df5978d"
  end

  resource "winit-ohos" do
    url "https://static.crates.io/crates/winit-ohos/winit-ohos-0.31.0-beta.5.crate"
    sha256 "3ffe86822b3d7e7dcd6255a2a5de99dcdff3064690964cde3b78c87141438f9b"
  end

  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.6.crate"
    sha256 "cb0081dff8bbb05e23d56bb0ad7e54a873887b4dc416ea3eb2d4720dc95c3dce"
  end

  patch do
    file "Patches/winc-desktop/0005-winc-ohos.patch"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/winc-desktop/crates/winc_ohos/Cargo.toml
    Resources/winc-desktop/crates/winc_ohos/build.rs
    Resources/winc-desktop/crates/winc_ohos/src/lib.rs
    Resources/winc-desktop/hap/AppScope/app.json5
    Resources/winc-desktop/hap/AppScope/resources/base/element/string.json
    Resources/winc-desktop/hap/AppScope/resources/base/media/app_icon.png
    Resources/winc-desktop/hap/AppScope/resources/en_US/element/string.json
    Resources/winc-desktop/hap/AppScope/resources/zh_CN/element/string.json
    Resources/winc-desktop/hap/build-profile.json5
    Resources/winc-desktop/hap/entry/build-profile.json5
    Resources/winc-desktop/hap/entry/hvigorfile.ts
    Resources/winc-desktop/hap/entry/oh-package.json5
    Resources/winc-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/winc-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/winc-desktop/hap/entry/src/main/module.json5
    Resources/winc-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/winc-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/winc-desktop/hap/entry/src/main/resources/base/media/app_icon.png
    Resources/winc-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/winc-desktop/hap/entry/src/main/resources/en_US/element/string.json
    Resources/winc-desktop/hap/entry/src/main/resources/zh_CN/element/string.json
    Resources/winc-desktop/hap/hvigor/hvigor-config.json5
    Resources/winc-desktop/hap/hvigorfile.ts
    Resources/winc-desktop/hap/oh-package.json5
  ].freeze

  # ohpm fetches packages over the network; retry on transient failures.
  def retrying(attempts = 3)
    tries = 0
    begin
      yield
    rescue BuildError
      tries += 1
      raise if tries >= attempts

      sleep tries * 5
      retry
    end
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/winc-desktop"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
    end

    clt = buildpath/"command-line-tools"
    resource("command-line-tools").stage(clt)

    (buildpath/"vendor").mkpath
    resource("cpui-render").stage do
      system "patch", "-p1", "-i", (tap_root/"Patches/winc-desktop/0001-cpui-render-ohos.patch").to_s
      cp_r ".", buildpath/"vendor/cpui-render"
    end
    resource("winit").stage do
      system "patch", "-p1", "-i", (tap_root/"Patches/winc-desktop/0002-winit-0.30-ohos.patch").to_s
      cp_r ".", buildpath/"vendor/winit"
    end
    resource("winit-ohos").stage do
      system "patch", "-p1", "-i", (tap_root/"Patches/winc-desktop/0003-winit-ohos.patch").to_s
      cp_r ".", buildpath/"vendor/winit-ohos"
    end
    resource("openharmony-ability").stage do
      system "patch", "-p1", "-i", (tap_root/"Patches/winc-desktop/0004-openharmony-ability.patch").to_s
      cp_r ".", buildpath/"vendor/openharmony-ability"
    end

    cp_r res/"crates/winc_ohos", buildpath/"crates/winc_ohos"

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    ENV["OHOS_NDK_HOME"] = ndk.to_s
    ENV["CARGO_BUILD_TARGET"] = "aarch64-unknown-linux-ohos"
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang"
    ENV["CC_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang"
    ENV["CXX_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang++"
    ENV["AR_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/llvm-ar"

    system "cargo", "build", "--lib", "-p", "winc_ohos", "--release",
           "--target", "aarch64-unknown-linux-ohos"

    hap = buildpath/"hap"
    cp_r res/"hap", hap

    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "target/aarch64-unknown-linux-ohos/release/libwinc_ohos.so", libs/"libwinc_ohos.so"
    chmod 0644, libs/"libwinc_ohos.so"

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", clt/"ohpm/bin/pm-cli.js", "install" }
      ability_root = Dir.glob("oh_modules/.ohpm/@ohos-rs+ability@*/oh_modules/@ohos-rs/ability").first
      odie "winc-desktop: missing @ohos-rs/ability package sources" if ability_root.nil?
      system "patch", "-d", ability_root, "-p1", "-i",
             (tap_root/"Patches/winc-desktop/0006-ohos-ability-axis-events.patch").to_s
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install hap/"entry/build/default/outputs/default/entry-default-unsigned.hap" =>
                    "winc-desktop-unsigned.hap"
    hap_file = libexec/"winc-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "winc-desktop: HAP versionName does not match formula"
    end

    (pkgshare/"ohos").mkpath
    hap_sha = Digest::SHA256.file(hap_file).hexdigest
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/winc-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/winc-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "entry", "ability" => "EntryAbility" },
      "variants"       => {
        "default"     => "basic",
        "definitions" => {
          "basic" => {},
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the unsigned HAP on a connected device:
        ohos-app install winc-desktop

      This package renders Winc natively with cpui-render on OHNativeWindow
      and HarmonyOS system fonts (no ArkTS title bar or menu chrome, no
      runtime dependency on harmonybrew), and exposes a Windows-style
      in-window menu bar (File, Edit, Find, View, Help).
    EOS
  end

  test do
    hap = libexec/"winc-desktop-unsigned.hap"
    assert_path_exists hap
    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libwinc_ohos.so", listing

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "si.winc.editor", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    perms = module_json.dig("module", "requestPermissions").map { |p| p["name"] }
    assert_includes perms, "ohos.permission.INTERNET"
    assert_includes perms, "ohos.permission.GET_NETWORK_INFO"
    refute_includes perms, "ohos.permission.ACCESS_USER_FULL_DISK"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal "social4hyq/core/winc-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
  end
end
