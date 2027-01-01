class PhotocraftDesktop < Formula
  desc "PhotoCraft open-source image editor, unsigned OHOS HAP"
  homepage "https://github.com/storytold/photocraft"
  url "https://github.com/storytold/photocraft/archive/refs/tags/v0.25.0.tar.gz"
  sha256 "7e19198dbe861d37eab1e6db35108c2bedc435091d3cf21a90c3b317886935d5"
  license any_of: ["MIT", "Apache-2.0"]
  revision 2

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/photocraft-desktop-v0.25.0-r3"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "0388259d7e028b2f0eaeeee32d2c53c3df62a0f0823a628aa1887af02049313a"
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "rust" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "social4hyq/core/photocraft"

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "craft-i18n" do
    url "https://github.com/storytold/craft-i18n/archive/3cce58e1cf01573ef18ab2d80680fa1678045cbb.tar.gz"
    sha256 "09fd64e3b053e510bc442aa375274278eb3cfb1a9c251107cc7e0c70f7940ba0"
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
    file "Patches/photocraft-desktop/0001-menu-language-in-window.patch"
  end

  patch do
    file "Patches/photocraft-desktop/0002-workspace-members-ohos.patch"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/photocraft-desktop/crates/photocraft_ohos/Cargo.toml
    Resources/photocraft-desktop/crates/photocraft_ohos/build.rs
    Resources/photocraft-desktop/crates/photocraft_ohos/src/lib.rs
    Resources/photocraft-desktop/hap/AppScope/app.json5
    Resources/photocraft-desktop/hap/AppScope/resources/base/element/string.json
    Resources/photocraft-desktop/hap/AppScope/resources/en_US/element/string.json
    Resources/photocraft-desktop/hap/AppScope/resources/zh_CN/element/string.json
    Resources/photocraft-desktop/hap/build-profile.json5
    Resources/photocraft-desktop/hap/entry/build-profile.json5
    Resources/photocraft-desktop/hap/entry/hvigorfile.ts
    Resources/photocraft-desktop/hap/entry/oh-package.json5
    Resources/photocraft-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/photocraft-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/photocraft-desktop/hap/entry/src/main/module.json5
    Resources/photocraft-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/photocraft-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/photocraft-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/photocraft-desktop/hap/entry/src/main/resources/en_US/element/string.json
    Resources/photocraft-desktop/hap/entry/src/main/resources/zh_CN/element/string.json
    Resources/photocraft-desktop/hap/hvigor/hvigor-config.json5
    Resources/photocraft-desktop/hap/hvigorfile.ts
    Resources/photocraft-desktop/hap/oh-package.json5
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
    res = tap_root/"Resources/photocraft-desktop"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
    end

    clt = buildpath/"command-line-tools"
    resource("command-line-tools").stage(clt)
    i18n_dir = buildpath/"craft-i18n"
    resource("craft-i18n").stage(i18n_dir)

    (buildpath/"vendor").mkpath
    resource("winit-ohos").stage do
      system "patch", "-p1", "-i", tap_root/"Patches/photocraft-desktop/0004-winit-ohos-window-drag.patch"
      system "patch", "-p1", "-i", tap_root/"Patches/photocraft-desktop/0007-winit-ohos-enter-text.patch"
      cp_r ".", buildpath/"vendor/winit-ohos"
    end
    resource("openharmony-ability").stage do
      system "patch", "-p1", "-i",
             tap_root/"Patches/photocraft-desktop/0006-openharmony-ability-pre-ime-key-consume.patch"
      cp_r ".", buildpath/"vendor/openharmony-ability"
    end

    cp_r res/"crates/photocraft_ohos", buildpath/"crates/photocraft_ohos"

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    ENV["OHOS_NDK_HOME"] = ndk.to_s
    ENV["CRAFT_I18N_DIR"] = i18n_dir.to_s
    ENV["CRAFT_I18N_REQUIRED"] = "1"
    ENV["CARGO_BUILD_TARGET"] = "aarch64-unknown-linux-ohos"
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang"
    ENV["CC_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang"
    ENV["CXX_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/aarch64-unknown-linux-ohos-clang++"
    ENV["AR_aarch64_unknown_linux_ohos"] = "#{ndk}/llvm/bin/llvm-ar"

    system "cargo", "build", "--lib", "-p", "photocraft_ohos", "--release", "--features", "heif",
           "--target", "aarch64-unknown-linux-ohos"

    hap = buildpath/"hap"
    cp_r res/"hap", hap
    icon_src = buildpath/"assets/app-icon/hicolor/256x256/apps/ai.storyteller.photocraft.png"
    [
      hap/"AppScope/resources/base/media",
      hap/"entry/src/main/resources/base/media",
    ].each do |media_dir|
      media_dir.mkpath
      cp icon_src, media_dir/"app_icon.png"
    end

    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "target/aarch64-unknown-linux-ohos/release/libphotocraft_ohos.so", libs/"libphotocraft_ohos.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs/"libc++_shared.so"
    chmod 0644, [libs/"libphotocraft_ohos.so", libs/"libc++_shared.so"]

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
      odie "photocraft-desktop: missing @ohos-rs/ability package sources" if ability_root.nil?
      system "patch", "-d", ability_root, "-p1", "-i",
             (tap_root/"Patches/photocraft-desktop/0003-ohos-ability-axis-events.patch").to_s
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install hap/"entry/build/default/outputs/default/entry-default-unsigned.hap" =>
                    "photocraft-desktop-unsigned.hap"
    hap_file = libexec/"photocraft-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "photocraft-desktop: HAP versionName does not match formula"
    end

    (pkgshare/"ohos").mkpath
    hap_sha = Digest::SHA256.file(hap_file).hexdigest
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/photocraft-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/photocraft-desktop-unsigned.hap",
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
        ohos-app install photocraft-desktop

      This package enables HEIC/HEIF decoding (--features heif), embeds the
      craft-i18n translation catalogs, and uses the Linux/Windows-style
      in-window menu bar with the Language submenu exposed.
    EOS
  end

  test do
    hap = libexec/"photocraft-desktop-unsigned.hap"
    assert_path_exists hap
    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libphotocraft_ohos.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "ai.storyteller.photocraft", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    perms = module_json.dig("module", "requestPermissions").map { |p| p["name"] }
    assert_includes perms, "ohos.permission.INTERNET"
    assert_includes perms, "ohos.permission.GET_NETWORK_INFO"
    refute_includes perms, "ohos.permission.ACCESS_USER_FULL_DISK"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal "social4hyq/core/photocraft-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
  end
end
