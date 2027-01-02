class GhosttyDesktop < Formula
  desc "Fast, native, feature-rich terminal emulator, unsigned OHOS HAP"
  homepage "https://ghostty.org/"
  url "https://github.com/ghostty-org/ghostty/archive/refs/tags/v1.4.0.tar.gz"
  sha256 "2e2a2516f9bea89a4991ad7c9401b77682eed366387a5b1d7c629472b5d11a43"
  license "MIT"
  revision 81

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    throttle days: 1
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ghostty-desktop-v1.4.0-r65"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "8ea5469758ee6c2c7428d6c92117d3aea5ae7e2bd30f58476956d8aa58de3c11"
  end

  depends_on "node" => :build
  depends_on "ohos-sdk-native" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zig" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/ghostty-desktop/platform-source/ohos/AppScope/app.json5
    Resources/ghostty-desktop/platform-source/ohos/AppScope/resources/base/element/string.json
    Resources/ghostty-desktop/platform-source/ohos/build-profile.json5
    Resources/ghostty-desktop/platform-source/ohos/build.sh
    Resources/ghostty-desktop/platform-source/ohos/entry/build-profile.json5
    Resources/ghostty-desktop/platform-source/ohos/entry/hvigorfile.ts
    Resources/ghostty-desktop/platform-source/ohos/entry/oh-package-lock.json5
    Resources/ghostty-desktop/platform-source/ohos/entry/oh-package.json5
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/ets/pages/Index.ets
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/ets/pages/PermissionGuide.ets
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/ets/types/ghostty_prototype/Index.d.ts
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/ets/types/ghostty_prototype/oh-package.json5
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/module.json5
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/resources/base/element/color.json
    Resources/ghostty-desktop/platform-source/ohos/entry/src/main/resources/base/profile/main_pages.json
    Resources/ghostty-desktop/platform-source/ohos/hvigor/hvigor-config.json5
    Resources/ghostty-desktop/platform-source/ohos/hvigorfile.ts
    Resources/ghostty-desktop/platform-source/ohos/native/renderer.cpp
    Resources/ghostty-desktop/platform-source/ohos/native/renderer.h
    Resources/ghostty-desktop/platform-source/ohos/native/spawn_env.h
    Resources/ghostty-desktop/platform-source/ohos/native/terminal.c
    Resources/ghostty-desktop/platform-source/ohos/oh-package.json5
    Resources/ghostty-desktop/tests/spawn-env-helper.c
    Resources/ghostty-desktop/app-package.json
  ].freeze

  # Publicly mirrored official CLT; ohos-hap-clt verifies and stages it.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # Zig dependencies for the full libghostty build, pinned to upstream hashes.
  resource "zig-aro" do
    url "https://codeberg.org/ziglang/arocc/archive/d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b.tar.gz"
    sha256 "42f5ac4d1fb7c55ad4073dc462b02d485ace4da6d7fc29b35acfa99e28f2cb7d"
  end

  resource "zig-bindings" do
    url "https://deps.files.ghostty.org/DearBindings_v0.17_ImGui_v1.92.5-docking.tar.gz"
    sha256 "8bfec500e00926f679853ee23d67cc392d3c3181733ca4704738651d3f70baa3"
  end

  resource "zig-breakpad" do
    url "https://deps.files.ghostty.org/breakpad-b99f444ba5f6b98cac261cbb391d8766b34a5918.tar.gz"
    sha256 "6cca98943d1a990766cef61077c09aff5938063fe17a1efe1228e5412b6d6ad9"
  end

  resource "zig-fontconfig" do
    url "https://deps.files.ghostty.org/N-V-__8AAOgqbADacob-q2_DMQlmgaG4xKHRuW-6PJ4oJzMZ.tar.xz"
    sha256 "4f7b554a38cdf78c033f666c8871f3749e14a094f65a07f630c91ed0b43d35e3"
  end

  resource "zig-freetype" do
    url "https://deps.files.ghostty.org/freetype-1220b81f6ecfb3fd222f76cf9106fecfa6554ab07ec7fdc4124b9bb063ae2adf969d.tar.gz"
    sha256 "427201f5d5151670d05c1f5b45bef5dda1f2e7dd971ef54f0feaaa7ffd2ab90c"
  end

  resource "zig-gettext" do
    url "https://deps.files.ghostty.org/gettext-0.24.tar.gz"
    sha256 "c918503d593d70daf4844d175a13d816afacb667c06fba1ec9dcd5002c1518b7"
  end

  resource "zig-glslang" do
    url "https://deps.files.ghostty.org/glslang-12201278a1a05c0ce0b6eb6026c65cd3e9247aa041b1c260324bf29cee559dd23ba1.tar.gz"
    sha256 "14a2edbb509cb3e51a9a53e3f5e435dbf5971604b4b833e63e6076e8c0a997b5"
  end

  resource "zig-gtk4-layer-shell" do
    url "https://deps.files.ghostty.org/gtk4-layer-shell-1.1.0.tar.gz"
    sha256 "98284281260a5eef5b4f63a55f16c4bf6a788a1020a6db037ecb0f71fa336988"
  end

  resource "zig-harfbuzz" do
    url "https://deps.files.ghostty.org/harfbuzz-11.0.0.tar.xz"
    sha256 "f16351bafe214725fe2c1d5b59f0d93e49905a4b247899fb90d70cff953a2b9b"
  end

  resource "zig-highway" do
    url "https://deps.files.ghostty.org/highway-66486a10623fa0d72fe91260f96c892e41aceb06.tar.gz"
    sha256 "87d4f8893ef4e08f224973608ffebf94268a81380ba79c12e8841968c80aa212"
  end

  resource "zig-imgui" do
    url "https://deps.files.ghostty.org/N-V-__8AAEbOfQBnvcFcCX2W5z7tDaN8vaNZGamEQtNOe0UI.tar.gz"
    sha256 "c816c20e8c75f3e15ae867350e79925502d1a6a85938bb1a73b8927e5f31f9cb"
  end

  resource "zig-iterm2-themes" do
    url "https://deps.files.ghostty.org/ghostty-themes-release-20261019-151001-86a776d.tgz"
    sha256 "ab2513e316372c45c9f86e3e511aebdbfa6c39fa03c210096b19152fe288505b"
  end

  resource "zig-jetbrains-mono" do
    url "https://deps.files.ghostty.org/JetBrainsMono-2.304.tar.gz"
    sha256 "c57a691e8b82ad098b5963f3959032e4038f391087af7715885ba59046105cc4"
  end

  resource "zig-libpng" do
    url "https://deps.files.ghostty.org/libpng-1220aa013f0c83da3fb64ea6d327f9173fa008d10e28bc9349eac3463457723b1c66.tar.gz"
    sha256 "fecc95b46cf05e8e3fc8a414750e0ba5aad00d89e9fdf175e94ff041caf1a03a"
  end

  resource "zig-libxev" do
    url "https://deps.files.ghostty.org/libxev-819ffa180ca20e31c7eded74e2e1aceb1eab557f.tar.gz"
    sha256 "42993af02089811fc26ea90deabbe8a60fb469059dd5947f1debf57c560c3f36"
  end

  resource "zig-libxml2" do
    url "https://deps.files.ghostty.org/libxml2-2.11.5.tar.gz"
    sha256 "6c28059e2e3eeb42b5b4b16489e3916a6346c1095a74fee3bc65cdc5d89a6215"
  end

  resource "zig-nerd-fonts-symbols-only" do
    url "https://deps.files.ghostty.org/NerdFontsSymbolsOnly-3.4.0.tar.gz"
    sha256 "1164d1b956d4bde248d7b2f0998c43cc94f5202431a1564a793895b1e73b0d04"
  end

  resource "zig-oniguruma" do
    url "https://deps.files.ghostty.org/oniguruma-1220c15e72eadd0d9085a8af134904d9a0f5dfcbed5f606ad60edc60ebeccd9706bb.tar.gz"
    sha256 "001aa1202e78448f4c0bf1a48c76e556876b36f16d92ce3207eccfd61d99f2a0"
  end

  resource "zig-pixels" do
    url "https://deps.files.ghostty.org/pixels-12207ff340169c7d40c570b4b6a97db614fe47e0d83b5801a932dcd44917424c8806.tar.gz"
    sha256 "55e83b16d091082502bf149bf457f31f42092c5982650e3ffbae7b48871bf11a"
  end

  resource "zig-plasma-wayland-protocols" do
    url "https://deps.files.ghostty.org/plasma_wayland_protocols-12207e0851c12acdeee0991e893e0132fc87bb763969a585dc16ecca33e88334c566.tar.gz"
    sha256 "5c58ba214acd8e6bca3426dc08b022c46a8dd997b29a1b3e28badf71c20df441"
  end

  resource "zig-sentry" do
    url "https://deps.files.ghostty.org/sentry-1220446be831adcca918167647c06c7b825849fa3fba5f22da394667974537a9c77e.tar.gz"
    sha256 "2ac6497cc8d61a8d31093e47addb8c9b2c45b16b0705bb334a835b6423c318df"
  end

  resource "zig-spirv-cross" do
    url "https://deps.files.ghostty.org/spirv_cross-1220fb3b5586e8be67bc3feb34cbe749cf42a60d628d2953632c2f8141302748c8da.tar.gz"
    sha256 "b52b6fcfc45e7fa69b1f06a1362c155473444e2cc09995556b156c53ba6657e3"
  end

  resource "zig-translate-c" do
    url "https://deps.files.ghostty.org/translate_c-02ff0c523fb92a38939b04d0145c4a9602a74d56.tar.gz"
    sha256 "e344433bcce14759529e58ea600e67d7c39846b1775b122f88db7cb4dad58591"
  end

  resource "zig-uucode" do
    url "https://deps.files.ghostty.org/uucode-ea62149739404a73c202b48a33bf6dd2af4bd9b0.tar.gz"
    sha256 "f37c4071a217853450d084cb9c12b6d4b68f887eb9cb42fe77a84f86056eacbf"
  end

  resource "zig-vaxis" do
    url "https://deps.files.ghostty.org/vaxis-6fd944a27fb3d6f596e981076381a3131f2448b4.tar.gz"
    sha256 "39d50c983da3dc952c9449c5ef7aadd49142758376ab09149d6212a49c37e16a"
  end

  resource "zig-wayland" do
    url "https://deps.files.ghostty.org/wayland-9cb3d7aa9dc995ffafdbdef7ab86a949d0fb0e7d.tar.gz"
    sha256 "ea4191d68e437677e51f3aacde27829810144e931d397a327dc6035e2c39c50d"
  end

  resource "zig-wayland-protocols" do
    url "https://deps.files.ghostty.org/N-V-__8AAFdWDwA0ktbNUi9pFBHCRN4weXIgIfCrVjfGxqgA.tar.gz"
    sha256 "dd2df14ab5f41038257aaedcc4b5fb9ac0ee018f3f0f94af9097028e60d33223"
  end

  resource "zig-wayland-protocols-2" do
    url "https://deps.files.ghostty.org/wayland-protocols-258d8f88f2c8c25a830c6316f87d23ce1a0f12d9.tar.gz"
    sha256 "5cedcadde81b75e60f23e5e83b5dd2b8eb4efb9f8f79bd7a347d148aeb0530f8"
  end

  resource "zig-wuffs" do
    url "https://deps.files.ghostty.org/wuffs-7411f488fe2e2c205c3d3b3d28638b7356522930.tar.gz"
    sha256 "17877d346f7988651d6c62e45b2e3b05c86809a6442c5e34612374b2a9719a1c"
  end

  resource "zig-z2d" do
    url "https://deps.files.ghostty.org/z2d-40af3e84a4e15a9f31d126b3f281f23ce6a3dae5.tar.gz"
    sha256 "fdaca4e2789bb8b781eef2cc76eab5ef3490d8cceec699e40d1cc96b53ad3f74"
  end

  resource "zig-zf" do
    url "https://deps.files.ghostty.org/zf-87153bb86b75d21fbac897b738f316d449f5d0c9.tar.gz"
    sha256 "56174bcd35fbeab7fd5501bdfa7175fd0474c88d733a6455050977075b8da50a"
  end

  resource "zig-zig-js" do
    url "https://deps.files.ghostty.org/zig_js-3c23860e47fdcdc5af805efb7fd0bdac5fd3e9bc.tar.gz"
    sha256 "a2ff488a244301f4e59469a5232aad6869b01acc50f7d7ed2647c029a57d4b3b"
  end

  resource "zig-zigimg" do
    url "https://github.com/sergot/zigimg/archive/c701c9f99779d7ddf594dcc6da8f858fd277d61f.tar.gz"
    sha256 "c716c6f262e03291b3801bfd399aec70f3c65069d4ca462ba7362273f88fea66"
  end

  resource "zig-zlib" do
    url "https://deps.files.ghostty.org/zlib-1220fed0c74e1019b3ee29edae2051788b080cd96e90d56836eea857b0b966742efb.tar.gz"
    sha256 "17e88863f3600672ab49182f217281b6fc4d3c762bde361935e436a95214d05c"
  end

  ZIG_RESOURCES = {
    "zig-aro"                      => "aro-0.0.0-JSD1QtuBNwCASyBtNF3pqTl_W3oAJQGEVyFAtrBSE_Pa",
    "zig-bindings"                 => "N-V-__8AANT61wB--nJ95Gj_ctmzAtcjloZ__hRqNw5lC1Kr",
    "zig-breakpad"                 => "N-V-__8AALw2uwF_03u4JRkZwRLc3Y9hakkYV7NKRR9-RIZJ",
    "zig-fontconfig"               => "N-V-__8AAOgqbADacob-q2_DMQlmgaG4xKHRuW-6PJ4oJzMZ",
    "zig-freetype"                 => "N-V-__8AAKLKpwC4H27Ps_0iL3bPkQb-z6ZVSrB-x_3EEkub",
    "zig-gettext"                  => "N-V-__8AADcZkgn4cMhTUpIz6mShCKyqqB-NBtf_S2bHaTC-",
    "zig-glslang"                  => "N-V-__8AABzkUgISeKGgXAzgtutgJsZc0-kkeqBBscJgMkvy",
    "zig-gtk4-layer-shell"         => "N-V-__8AALiNBAA-_0gprYr92CjrMj1I5bqNu0TSJOnjFNSr",
    "zig-harfbuzz"                 => "N-V-__8AAG02ugUcWec-Ndp-i7JTsJ0dgF8nnJRUInkGLG7G",
    "zig-highway"                  => "N-V-__8AAGmZhABbsPJLfbqrh6JTHsXhY6qCaLAQyx25e0XE",
    "zig-imgui"                    => "N-V-__8AAEbOfQBnvcFcCX2W5z7tDaN8vaNZGamEQtNOe0UI",
    "zig-iterm2-themes"            => "N-V-__8AAJ3vBQAq1fLMh5J8uWLkeDLS6WAdR2x5KcrmEyz6",
    "zig-jetbrains-mono"           => "N-V-__8AAIC5lwAVPJJzxnCAahSvZTIlG-HhtOvnM1uh-66x",
    "zig-libpng"                   => "N-V-__8AAJrvXQCqAT8Mg9o_tk6m0yf5Fz-gCNEOKLyTSerD",
    "zig-libxev"                   => "libxev-0.0.0-86vtc8QQFACz0sVc7U-VDiDIgH-XfBuEY5JpABLjHNpn",
    "zig-libxml2"                  => "N-V-__8AAG3RoQEyRC2Vw7Qoro5SYBf62IHn3HjqtNVY6aWK",
    "zig-nerd-fonts-symbols-only"  => "N-V-__8AAMVLTABmYkLqhZPLXnMl-KyN38R8UVYqGrxqO26s",
    "zig-oniguruma"                => "N-V-__8AAHjwMQDBXnLq3Q2QhaivE0kE2aD138vtX2Bq1g7c",
    "zig-pixels"                   => "N-V-__8AADYiAAB_80AWnH1AxXC0tql9thT-R-DYO1gBqTLc",
    "zig-plasma-wayland-protocols" => "N-V-__8AAKYZBAB-CFHBKs3u4JkeiT4BMvyHu3Y5aaWF3Bbs",
    "zig-sentry"                   => "N-V-__8AAPlZGwBEa-gxrcypGBZ2R8Bse4JYSfo_ul8i2jlG",
    "zig-spirv-cross"              => "N-V-__8AANb6pwD7O1WG6L5nvD_rNMvnSc9Cpg1ijSlTYywv",
    "zig-translate-c"              => "translate_c-2.0.0-Q_BUWltOBwBYABF84EUL208pIFeUIwbBs29FmVBaafN5",
    "zig-uucode"                   => "uucode-0.2.0-ZZjBPoGFVgCiflJNFc6Io8xzC67B6PA5bUkk4LT0kCxg",
    "zig-vaxis"                    => "vaxis-0.6.0-BWNV_MafDAAEzkVUvrW9NFUqnnMUoeHqrs2mecnD6D7w",
    "zig-wayland"                  => "N-V-__8AAKrHGAAs2shYq8UkE6bGcR1QJtLTyOE_lcosMn6t",
    "zig-wayland-protocols"        => "N-V-__8AAFdWDwA0ktbNUi9pFBHCRN4weXIgIfCrVjfGxqgA",
    "zig-wayland-protocols-2"      => "N-V-__8AAKw-DAAaV8bOAAGqA0-oD7o-HNIlPFYKRXSPT03S",
    "zig-wuffs"                    => "N-V-__8AAP5JWgCGP_AD0teWpa4krRvE9VPZzvviGdbmN4jI",
    "zig-z2d"                      => "z2d-0.13.0-j5P_HgsRFABzZDH54gI35P0OSrg7HFyJwS2bXX5uBdU4",
    "zig-zf"                       => "zf-0.11.0-OIRy8XCRAAB6FiMwIrtD6FqlagnFwpI6YyOu7bXeYH5J",
    "zig-zig-js"                   => "zig_js-0.0.0-rjCAV7-GAADvMTBL7lPMuvDk7xgS9PCMIZWiOUXLZSlj",
    "zig-zigimg"                   => "zigimg-0.1.0-8_eo2ri_FwBqF5UYiggLz4IGjHJO_n9-B6gT9Ayqg8G4",
    "zig-zlib"                     => "N-V-__8AAB0eQwD-0MdOEBmz7intriBReIsIDNlukNVoNu6o",
  }.freeze

  # Apply changes to upstream libghostty; stage the new HAP project separately.
  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/ghostty-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  def patch
    super

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    source_root = tap_root/"Resources/ghostty-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/ghostty-desktop/platform-source/}).each do |file|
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
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier HAPs of the same upstream version.
    version_code = (major * 10_000) + (minor * 100) + patch + 4
    app_json = buildpath/"ohos/AppScope/app.json5"
    inreplace app_json, '"versionCode": 10000', "\"versionCode\": #{version_code}"
    inreplace app_json, '"versionName": "0.1.0"', "\"versionName\": \"#{version}\""
    icon_dir = buildpath/"ohos/AppScope/resources/base/media"
    icon_dir.mkpath
    cp buildpath/"images/icons/icon_256.png", icon_dir/"terminal_icon.png"

    package_cache = buildpath/"zig-packages"
    ZIG_RESOURCES.each do |name, package_hash|
      resource(name).stage package_cache/package_hash
    end

    ENV["DEVECO_CLT_ROOT"] = clt.to_s
    ENV["OHOS_NATIVE_ROOT"] = formula_opt_prefix("ohos-sdk-native").to_s
    zig_cache_dir = [ENV.fetch("OHOS_ZIG_CACHE_DIR", ""), "/var/cache/ohos-build/zig"]
                    .reject(&:empty?)
                    .map { |path| Pathname(path) }
                    .find(&:directory?)
    ENV["ZIG_GLOBAL_CACHE_DIR"] = (zig_cache_dir || (buildpath/"zig-cache")).to_s
    ENV["ZIG_LOCAL_CACHE_DIR"] = (buildpath/".zig-cache").to_s
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    system "zig", "build", "--system", package_cache.to_s,
           "-Dtarget=aarch64-linux-ohos",
           "-Dapp-runtime=none",
           "-Doptimize=ReleaseFast",
           "-Demit-docs=false",
           "-Demit-themes=false",
           "-Demit-terminfo=false",
           "-Demit-termcap=false",
           "-fno-sys=freetype",
           "-fno-sys=harfbuzz",
           "-fno-sys=fontconfig",
           "-fno-sys=libpng",
           "-fno-sys=zlib",
           "-fno-sys=oniguruma",
           "-fno-sys=libxml2",
           "-fno-sys=gtk4-layer-shell",
           "-fno-sys=glslang",
           "-fno-sys=spirv-cross",
           "-fno-sys=simdutf",
           "-fno-sys=highway"

    # Package the shell integrations from the pinned Ghostty source release.
    integration = buildpath/"ohos/entry/src/main/resources/rawfile/ghostty-resources/shell-integration"
    %w[
      bash/bash-preexec.sh
      bash/ghostty.bash
      elvish/lib/ghostty-integration.elv
      fish/vendor_conf.d/ghostty-shell-integration.fish
      nushell/vendor/autoload/ghostty.nu
      zsh/ghostty-integration
      zsh/.zshenv
    ].each do |file|
      destination = integration/file.sub("zsh/.zshenv", "zsh/zshenv")
      destination.dirname.mkpath
      cp buildpath/"src/shell-integration"/file, destination
    end

    cd buildpath/"ohos" do
      system "sh", "build.sh"
    end

    hap = libexec/"ghostty-unsigned.hap"
    libexec.install buildpath/"ohos/entry/build/default/outputs/default/entry-default-unsigned.hap" =>
                    hap.basename.to_s
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    odie "ghostty: HAP versionName does not match formula" if app_manifest.fetch("versionName") != version.to_s

    # The base HAP declares ACCESS_USER_FULL_DISK for Developer ID sideload
    # installs, where READ_WRITE_USER_FILE is unavailable. Drop it from the ACL
    # overlay used by debug profiles, and add READ_PASTEBOARD there via the
    # ohos-app module overlay at install time.
    requested = module_json.fetch("module").fetch("requestPermissions", [])
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    unless requested.any? { |permission| permission["name"] == "ohos.permission.READ_PASTEBOARD" }
      requested << {
        "name"      => "ohos.permission.READ_PASTEBOARD",
        "reason"    => "Allow Ghostty to read clipboard contents for paste and clipboard integration",
        "usedScene" => { "abilities" => ["EntryAbility"], "when" => "inuse" },
      }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    (pkgshare/"ohos").mkpath
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/ghostty-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/ghostty-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "entry", "ability" => "EntryAbility" },
      "signing_profile" => "ghostty-prototype",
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

    (bin/"ghostty-desktop").write <<~EOS
      #!/bin/sh
      set -eu

      AA="${AA:-/usr/bin/aa}"
      if [ ! -x "$AA" ]; then
        AA=aa
      fi
      BUNDLE="com.social4hyq.ghostty"
      ABILITY="EntryAbility"

      launch() {
        exec "$AA" start -a "$ABILITY" -b "$BUNDLE" "$@"
      }

      usage() {
        cat <<'EOF'
      Usage:
        ghostty-desktop                         Launch or focus Ghostty
        ghostty-desktop +new-tab                Open a new tab
        ghostty-desktop +new-window             Open a new window
        ghostty-desktop +split <direction>      Split left|right|up|down
        ghostty-desktop +goto-tab <index>       Focus tab (1-based)
        ghostty-desktop +font-size <points>     Set font size (8-80)
        ghostty-desktop +reset-font             Reset font size
        ghostty-desktop +toggle-quick-terminal  Toggle Quick Terminal
        ghostty-desktop +reload-config          Reload configuration
        ghostty-desktop --uri <ghostty-uri>     Send an arbitrary ghostty:// URI
      EOF
      }

      if [ "$#" -eq 0 ]; then
        launch
      fi

      case "$1" in
        -h|--help|help|+help|+list-commands)
          usage
          exit 0
          ;;
        --uri)
          if [ "$#" -lt 2 ]; then
            echo "Missing URI" >&2
            exit 2
          fi
          launch -U "$2"
          ;;
        +*)
          cmd=${1#+}
          shift
          case "$cmd" in
            goto-tab|tab)
              if [ "$#" -lt 1 ]; then echo "Missing tab index" >&2; exit 2; fi
              uri="ghostty://goto-tab/$1"
              ;;
            font-size|set-font-size)
              if [ "$#" -lt 1 ]; then echo "Missing font size" >&2; exit 2; fi
              uri="ghostty://font-size/$1"
              ;;
            split|new-split|split-left|split-right|split-up|split-down)
              if [ "$#" -ge 1 ]; then
                uri="ghostty://split/$1"
              else
                uri="ghostty://$cmd"
              fi
              ;;
            resize-split)
              if [ "$#" -lt 1 ]; then echo "Missing split direction" >&2; exit 2; fi
              uri="ghostty://resize-split/$1"
              if [ "$#" -ge 2 ]; then
                uri="$uri?amount=$2"
              fi
              ;;
            find|search)
              if [ "$#" -lt 1 ]; then
                uri="ghostty://find"
              else
                encoded=$(printf '%s' "$1" | sed 's/ /%20/g')
                uri="ghostty://search?query=$encoded"
              fi
              ;;
            *)
              uri="ghostty://$cmd"
              ;;
          esac
          launch -U "$uri"
          ;;
        ghostty://*|ghostty-desktop://*)
          launch -U "$1"
          ;;
        *)
          echo "Unknown argument: $1" >&2
          usage >&2
          exit 2
          ;;
      esac
    EOS
    chmod 0755, bin/"ghostty-desktop"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install ghostty-desktop --ensure-acl

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to Ghostty.

      Launch or control Ghostty from the host:
        ghostty-desktop
        ghostty-desktop +new-window
        ghostty-desktop --uri "ghostty://new-tab"
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    cli = bin/"ghostty-desktop"
    assert_predicate cli, :executable?
    cli_content = cli.read
    assert_includes cli_content, "com.social4hyq.ghostty"
    assert_includes cli_content, "+toggle-quick-terminal"
    assert_includes cli_content, "ghostty://goto-tab/$1"
    assert_includes cli_content, "ghostty://resize-split/$1"
    assert_match "Launch or focus Ghostty", shell_output("#{cli} +help")

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/ghostty-desktop", descriptor["id"]
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "ghostty-prototype", descriptor["signing_profile"]
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal({}, descriptor.dig("variants", "definitions", "basic"))
    assert_equal "module-acl.json", descriptor.dig("variants", "definitions", "acl", "module_overlay")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    hap = libexec/"ghostty-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal 26, descriptor.dig("artifact", "api")
    assert_equal ["arm64-v8a"], descriptor.dig("artifact", "abis")
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.ghostty", descriptor.dig("artifact", "bundle_id")
    assert_equal module_json.dig("app", "bundleName"), descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "social4hyq", module_json.dig("app", "vendor")
    assert_equal %w[EntryAbility WindowAbility1 WindowAbility2 WindowAbility3 WindowAbility4],
                 module_json.dig("module", "abilities").map { |ability| ability["name"] }
    assert_equal ":window1", module_json.dig("module", "abilities", 1, "process")
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 10400
    expected_permissions = %w[
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.INTERNET
      ohos.permission.SET_WINDOW_TRANSPARENT
      ohos.permission.WINDOW_TOPMOST
    ]
    assert_equal expected_permissions,
                 module_json.fetch("module").fetch("requestPermissions", []).map { |permission| permission["name"] }
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    acl_permission = acl_module.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.READ_PASTEBOARD"
    end
    refute_nil acl_permission
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_includes acl_permission.fetch("reason"), "clipboard"
    assert_equal ["EntryAbility"], acl_permission.dig("usedScene", "abilities")
    app_spec = JSON.parse((tap_root/"Resources/ghostty-desktop/app-package.json").read)
    refute app_spec.key?("module_overlay")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.INTERNET ohos.permission.SET_WINDOW_TRANSPARENT
                    ohos.permission.WINDOW_TOPMOST],
                 app_spec.fetch("sideload_permissions").sort
    assert_equal "singleton", module_json.dig("module", "abilities", 0, "launchType")

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libghostty_prototype.so", listing
    assert_match "ets/modules.abc", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/zsh/ghostty-integration", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/zsh/zshenv", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/bash/ghostty.bash", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/bash/bash-preexec.sh", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/fish/" \
                 "vendor_conf.d/ghostty-shell-integration.fish", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/elvish/lib/ghostty-integration.elv", listing
    assert_match "resources/rawfile/ghostty-resources/shell-integration/nushell/vendor/autoload/ghostty.nu", listing
    resource_index = Utils.safe_popen_read("unzip", "-p", hap, "resources.index")
    resource_index = resource_index.force_encoding(Encoding::BINARY)
    assert_includes resource_index, "Ghostty"
    refute_includes resource_index, "Ghostty Prototype"

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "terminalFocus"
    assert_includes bytecode, "terminalOutput"
    assert_includes bytecode, "newTabButton"
    assert_includes bytecode, "menuButton"
    assert_includes bytecode, "paletteInput"
    assert_includes bytecode, "searchInput"
    assert_includes bytecode, "configTextArea"
    assert_includes bytecode, "clipboardAllowButton"
    assert_includes bytecode, "closeConfirmAllowButton"
    assert_includes bytecode, "childExitCloseButton"
    assert_includes bytecode, "applyCursorShape"
    assert_includes bytecode, "handleScrollbarTouch"
    assert_includes bytecode, "screenText"
    assert_includes bytecode, "isCapsLockOn"
    assert_includes bytecode, "triggerBellFlash"
    assert_includes bytecode, "publishSystemNotification"
    assert_includes bytecode, "paletteCommands"
    assert_includes bytecode, "paletteCatalog"
    assert_includes bytecode, "handleDrop"
    assert_includes bytecode, "writeIntegrationFile"
    assert_includes bytecode, "finishUrlConfirm"
    assert_includes bytecode, "menuKey"
    assert_includes bytecode, "handleTabTouch"
    assert_includes bytecode, "applyPointerStyle"
    assert_includes bytecode, "updateImePoint"
    assert_includes bytecode, "updateModifierSides"
    assert_includes bytecode, "openConfigExternally"
    assert_includes bytecode, "configOpenExternalButton"
    assert_includes bytecode, "handleGhosttyUri"
    assert_includes bytecode, "uriParam"
    assert_includes bytecode, "toggleQuickTerminal"
    assert_includes bytecode, "Toggle Quick Terminal"
    assert_includes bytecode, "pressedKeys"
    assert_includes bytecode, "openNewWindow"
    assert_includes bytecode, "globalHotkeyBindingCount"
    assert_includes bytecode, "displayChangeListener"
    assert_includes bytecode, "toggleWindowDecorations"
    assert_includes bytecode, "focusGhosttyMainWindow"
    assert_includes bytecode, "nextWindowSlot"
    assert_includes bytecode, "setWindowSlot"
    assert_includes bytecode, "Expected a tab index between 1 and"
    assert_includes bytecode, "ghosttyUri"
    assert_includes bytecode, "ghostty://focus"
    assert_includes bytecode, "appBackgroundListener"
    assert_includes bytecode, "saveSession"
    assert_includes bytecode, "saveWindowState"
    assert_includes bytecode, "readSavedWindowState"
    assert_includes bytecode, "applyWindowGeometry"
    assert_includes bytecode, "applyWindowLimits"
    assert_includes bytecode, "loadInheritedWindowState"
    assert_includes bytecode, "setInheritedWindowState"
    assert_includes bytecode, "toggleTabOverview"
    assert_includes bytecode, "Toggle Tab Overview"
    assert_includes bytecode, "tabOverviewVisible"
    assert_includes bytecode, "tabOverviewCloseButton"
    assert_includes bytecode, "resetWindowSize"
    assert_includes bytecode, "resizeWindowFromProgram"
    assert_includes bytecode, "keyTableName"
    assert_includes bytecode, "binding-action"
    assert_includes bytecode, "applyWindowDecorations"
    assert_includes bytecode, "minimizeWindow"
    assert_includes bytecode, "bellAudioPath"
    assert_includes bytecode, "bellAudioVolume"
    assert_includes bytecode, "windowDecorationsVisible"
    assert_includes bytecode, "show-on-screen-keyboard"
    assert_includes bytecode, "setVolume"
    assert_includes bytecode, "hideQuickTerminal"
    assert_includes bytecode, "openConfigInNewWindow"
    assert_includes bytecode, "openConfigAfterLoad"
    assert_includes bytecode, "clipboardRemember"
    assert_includes bytecode, "clipboardHeading"
    assert_includes bytecode, "clipboardRememberButton"
    assert_includes bytecode, "Allow Unsafe Paste?"
    assert_includes bytecode, "gotoNextWindow"
    assert_includes bytecode, "moveTabToNewWindow"
    assert_includes bytecode, "launchWindowAbility"
    assert_includes bytecode, "nextWindowAbility"
    assert_includes bytecode, "moveActiveTabToNewWindow"
    assert_includes bytecode, "tabBarMode"
    assert_includes bytecode, "tabBarVisible"
    assert_includes bytecode, "windowTheme"
    assert_includes bytecode, "titlebarBackground"
    assert_includes bytecode, "windowShowTabBar"
    assert_includes bytecode, "inspectorOverlay"
    assert_includes bytecode, "inspectorCloseButton"
    assert_includes bytecode, "applyWindowColorspace"
    assert_includes bytecode, "applySecureInput"
    assert_includes bytecode, "refreshInspectorText"
    assert_includes bytecode, "Terminal Inspector"
    assert_includes bytecode, "Secure input"
    assert_includes bytecode, "quickTerminalScreen"
    assert_includes bytecode, "reloadQuickTerminalHotkey"
    assert_includes bytecode, "keyCodeForName"
    assert_includes bytecode, "presentWindow"
    assert_includes bytecode, "renderer-health"
    assert_includes bytecode, "present-terminal"
    assert_includes bytecode, "updateBackgroundOpacityView"
    assert_includes bytecode, "applyWindowTransparency"
    assert_includes bytecode, "transparentBackground"
    assert_includes bytecode, "toggle-background-opacity"
    assert_includes bytecode, "Toggle Background Opacity"
    assert_includes bytecode, "bindStepResizeWindow"
    assert_includes bytecode, "applyWindowStepResize"
    assert_includes bytecode, "windowSizeListener"
    assert_includes bytecode, "windowStepResize"
    assert_includes bytecode, "chromeForeground"
    assert_includes bytecode, "applyWindowButtonsVisible"
    assert_includes bytecode, "secureInputIndication"
    assert_includes bytecode, "macosTitlebarStyle"
    assert_includes bytecode, "windowTitleFontFamily"
    assert_includes bytecode, "titlebarFontFamily"
    assert_includes bytecode, "notifyOnCommandFinish"
    assert_includes bytecode, "focusFollowsMouse"
    assert_includes bytecode, "Command finish:"
    assert_includes bytecode, "parseGlobalHotkeys"
    assert_includes bytecode, "handleGlobalHotkeyAction"
    assert_includes bytecode, "globalHotkeyBindings"
    assert_includes bytecode, "Initial window:"
    assert_includes bytecode, "Quick screen:"
    assert_includes bytecode, "Global hotkeys:"
    assert_includes bytecode, "titlebarProxyIcon"
    assert_includes bytecode, "tabColorMenu"
    assert_includes bytecode, "setTabColor"
    assert_includes bytecode, "copyText"
    assert_includes bytecode, "export-terminal-io"
    assert_includes bytecode, "tab-color"
    assert_includes bytecode, "macosTitlebarProxyIcon"
    assert_includes bytecode, "macosAutoSecureInput"
    assert_includes bytecode, "Proxy icon:"
    assert_includes bytecode, "Auto secure input:"
    assert_includes bytecode, "applyWindowShadow"
    assert_includes bytecode, "macosWindowShadow"
    assert_includes bytecode, "macosNonNativeFullscreen"
    assert_includes bytecode, "windowVsync"
    assert_includes bytecode, "macosOptionAsAlt"
    assert_includes bytecode, "quickTerminalSpaceBehavior"
    assert_includes bytecode, "Window shadow:"
    assert_includes bytecode, "Non-native fullscreen:"
    assert_includes bytecode, "Option as alt:"
    assert_includes bytecode, "applyWindowTopmost"
    assert_includes bytecode, "floatOnTop"
    assert_includes bytecode, "float-window"
    assert_includes bytecode, "toggleSecureInput"
    assert_includes bytecode, "Secure Keyboard Entry"
    assert_includes bytecode, "Float on Top"
    assert_includes bytecode, "toggle-secure-input"
    assert_includes bytecode, "toggle-float-on-top"
    assert_includes bytecode, "configErrorsVisible"
    assert_includes bytecode, "configErrorsText"
    assert_includes bytecode, "configErrorCount"
    assert_includes bytecode, "configErrorsOverlay"
    assert_includes bytecode, "configErrorsCloseButton"
    assert_includes bytecode, "Configuration Errors"
    assert_includes bytecode, "config-errors"
    assert_includes bytecode, "openConfigErrors"
    assert_includes bytecode, "closeConfigErrors"
    assert_includes bytecode, "headerBar"
    assert_includes bytecode, "tabBarRow"
    assert_includes bytecode, "gtkTitlebarStyle"
    assert_includes bytecode, "windowChromeVisible"
    assert_includes bytecode, "startWindowMove"
    assert_includes bytecode, "setWindowTitleButtonVisible"
    assert_includes bytecode, "openLinuxMenu"
    assert_includes bytecode, "appMenuDropdown"
    assert_includes bytecode, "menuSubmenu"
    assert_includes bytecode, "hoveredMenuItem"
    assert_includes bytecode, "submenuX"
    assert_includes bytecode, "Change Window Title"
    assert_includes bytecode, "Open Configuration in OS Editor"
    assert_includes bytecode, "requestClipboardPermission"
    assert_includes bytecode, "READ_PASTEBOARD"
    assert_includes bytecode, "hasWeakSandboxAccess"
    assert_includes bytecode, "ACCESS_USER_FULL_DISK"
    assert_includes bytecode, "ghosttyPermissionGranted"
    assert_includes bytecode, "ghosttyRestartRequired"
    assert_includes bytecode, "ghosttyRestartApp"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "PermissionGuide"
    assert_includes bytecode, "elvish/lib/ghostty-integration.elv"
    assert_includes bytecode, "nushell/vendor/autoload/ghostty.nu"
    assert_includes bytecode, "media_play_pause"
    assert_includes bytecode, "numpad_comma"
    assert_includes bytecode, "ensureBellSound"
    assert_includes bytecode, "playBellSound"
    assert_includes bytecode, "urlConfirmOpenButton"
    assert_includes bytecode, "systemColorMode"
    assert_includes bytecode, "setWindowTitle"
    native_library = Utils.safe_popen_read("unzip", "-p", hap, "libs/arm64-v8a/libghostty_prototype.so")
    native_library = native_library.force_encoding(Encoding::BINARY)
    assert_includes native_library, "Unable to initialize libghostty"
    assert_includes native_library, "Expected a key name, UTF-8 text and modifier mask"
    assert_includes native_library, "Expected a key name, UTF-8 text, modifier mask and action"
    assert_includes native_library, "Expected an accessible working directory"
    assert_includes native_library, "Expected a shell path and library directory"
    assert_includes native_library, "Unable to create a new tab"
    assert_includes native_library, "config path=%s diagnostics=%u"
    assert_includes native_library, "keybind = super+t=new_tab"
    assert_includes native_library, "shell-integration-features = cursor,title,no-path"
    assert_includes native_library, "ghostty-resources/shell-integration/zsh"
    assert_includes native_library, "GHOSTTY_BASH_INJECT"
    assert_includes native_library, "GHOSTTY_SHELL_INTEGRATION_XDG_DIR"
    assert_includes native_library, "exec %s --posix -l -i"
    assert_includes native_library, "clipboard-confirm"
    assert_includes native_library, "confirm-close"
    assert_includes native_library, "config-error"
    assert_includes native_library, "Expected a light color scheme flag"
    assert_includes native_library, "split-divider-color"
    assert_includes native_library, "split-preserve-zoom"
    assert_includes native_library, "bell-features"
    assert_includes native_library, "bindingLabel"
    assert_includes native_library, "imePoint"
    assert_includes native_library, "font-size = 13"
    assert_includes native_library, "gtk-titlebar-style"
    assert_includes native_library, "no-cursor,no-title"
    assert_includes native_library, "GSESS1"
    assert_includes native_library, "media_play_pause"
    assert_includes native_library, "audio_volume_up"
    assert_includes native_library, "set_font_size:%.2f"
    assert_includes native_library, "fontconfig-cache"
    assert_includes native_library, "Noto Sans Mono CJK SC"
    assert_includes native_library, "quick-terminal-position"
    assert_includes native_library, "quick-terminal-size"
    assert_includes native_library, "drag-handle"
    assert_includes native_library, "window-new-tab-position"
    assert_includes native_library, "tab-inherit-working-directory"
    assert_includes native_library, "split-inherit-working-directory"
    assert_includes native_library, "window-inherit-working-directory"
    assert_includes native_library, "window-inherit-font-size"
    assert_includes native_library, "window-position-x"
    assert_includes native_library, "window-position-y"
    assert_includes native_library, "setInheritedWindowState"
    assert_includes native_library, "toggle-tab-overview"
    assert_includes native_library, "reset-window-size"
    assert_includes native_library, "resize-window"
    assert_includes native_library, "key-table"
    assert_includes native_library, "minWindowWidth"
    assert_includes native_library, "initialWidth"
    assert_includes native_library, "mouse-hide-while-typing"
    assert_includes native_library, "right-click-action"
    assert_includes native_library, "middle-click-action"
    assert_includes native_library, "window-decoration"
    assert_includes native_library, "bell-audio-path"
    assert_includes native_library, "bell-audio-volume"
    assert_includes native_library, "windowDecorationsVisible"
    assert_includes native_library, "rightClickAction"
    assert_includes native_library, "middleClickAction"
    assert_includes native_library, "bellAudioPath"
    assert_includes native_library, "bellAudioVolume"
    assert_includes native_library, "show-on-screen-keyboard"
    assert_includes native_library, "copy-or-paste"
    assert_includes native_library, "clipboard-paste"
    assert_includes native_library, "initial-command"
    assert_includes native_library, "working-directory"
    assert_includes native_library, "configuredInitialCommand"
    assert_includes native_library, "configuredWorkingDirectory"
    assert_includes native_library, "nushell/vendor/autoload/ghostty.nu"
    assert_includes native_library, "elvish/lib/ghostty-integration.elv"
    assert_includes native_library, "use ghostty *"
    assert_includes native_library, "undo-timeout"
    assert_includes native_library, "undoAvailable"
    assert_includes native_library, "redoAvailable"
    assert_includes native_library, "quick-terminal-autohide"
    assert_includes native_library, "quickTerminalAutohide"
    assert_includes native_library, "unsafe-paste"
    assert_includes native_library, "canRemember"
    assert_includes native_library, "kitty-read"
    assert_includes native_library, "hideQuickTerminal"
    assert_includes native_library, "nextWindowAbility"
    assert_includes native_library, "moveActiveTabToNewWindow"
    assert_includes native_library, "tab-transfer-%d.txt"
    assert_includes native_library, "move-tab-to-new-window"
    assert_includes native_library, "goto-window"
    assert_includes native_library, "Cannot move the only tab to a new window"
    assert_includes native_library, "quick-terminal-animation-duration"
    assert_includes native_library, "quickTerminalAnimationDuration"
    assert_includes native_library, "window-theme"
    assert_includes native_library, "window-titlebar-background"
    assert_includes native_library, "window-titlebar-foreground"
    assert_includes native_library, "window-show-tab-bar"
    assert_includes native_library, "windowTheme"
    assert_includes native_library, "windowShowTabBar"
    assert_includes native_library, "window-colorspace"
    assert_includes native_library, "windowColorspace"
    assert_includes native_library, "secure-input"
    assert_includes native_library, "secureInput"
    assert_includes native_library, "inspector"
    assert_includes native_library, "present-terminal"
    assert_includes native_library, "renderer-health"
    assert_includes native_library, "background-opacity"
    assert_includes native_library, "backgroundOpacity"
    assert_includes native_library, "toggle-background-opacity"
    assert_includes native_library, "window-step-resize"
    assert_includes native_library, "macos-window-buttons"
    assert_includes native_library, "macos-titlebar-style"
    assert_includes native_library, "macos-secure-input-indication"
    assert_includes native_library, "macosWindowButtons"
    assert_includes native_library, "macosSecureInputIndication"
    assert_includes native_library, "focus-follows-mouse"
    assert_includes native_library, "window-title-font-family"
    assert_includes native_library, "notify-on-command-finish"
    assert_includes native_library, "notify-on-command-finish-action"
    assert_includes native_library, "notify-on-command-finish-after"
    assert_includes native_library, "notifyOnCommandFinish"
    assert_includes native_library, "focusFollowsMouse"
    assert_includes native_library, "windowTitleFontFamily"
    assert_includes native_library, "initial-window"
    assert_includes native_library, "quit-after-last-window-closed"
    assert_includes native_library, "quit-after-last-window-closed-delay"
    assert_includes native_library, "quick-terminal-screen"
    assert_includes native_library, "initialWindow"
    assert_includes native_library, "quitAfterLastWindowClosed"
    assert_includes native_library, "quickTerminalScreen"
    assert_includes native_library, "quick="
    assert_includes native_library, "macos-titlebar-proxy-icon"
    assert_includes native_library, "macos-auto-secure-input"
    assert_includes native_library, "macosTitlebarProxyIcon"
    assert_includes native_library, "macosAutoSecureInput"
    assert_includes native_library, "setTabColor"
    assert_includes native_library, "copyText"
    assert_includes native_library, "tabcolor="
    assert_includes native_library, "export-terminal-io"
    assert_includes native_library, "ghostty-terminal-io.txt"
    assert_includes native_library, "macos-window-shadow"
    assert_includes native_library, "macos-non-native-fullscreen"
    assert_includes native_library, "window-vsync"
    assert_includes native_library, "macos-option-as-alt"
    assert_includes native_library, "quick-terminal-space-behavior"
    assert_includes native_library, "macosWindowShadow"
    assert_includes native_library, "macosNonNativeFullscreen"
    assert_includes native_library, "windowVsync"
    assert_includes native_library, "macosOptionAsAlt"
    assert_includes native_library, "quickTerminalSpaceBehavior"
    assert_includes native_library, "toggleSecureInput"
    assert_includes native_library, "float-window"
    assert_includes native_library, "floatOnTop"
    assert_includes native_library, "renderer_set_swap_interval"
    assert_includes native_library, "swap_interval"
    assert_includes native_library, "configErrors"
    assert_includes native_library, "OH_UdmfRecord_AddGeneralEntry"
    assert_includes native_library, "[%s, %zu bytes]"
    assert_includes native_library, "configErrorCount"
    assert_includes native_library, "windowStepResize"
    assert_includes native_library, "GHOSTTY_RESOURCES_DIR"
    assert_includes native_library, "ssh-env"
    assert_includes native_library, "ssh-terminfo"
    assert_includes native_library, "Expected a window slot name"
    assert_includes native_library, "window-slot-%d.pid"
    assert_includes native_library, "ghostty-session.txt"
    assert_includes native_library, "Expected tab indices"
    assert_includes native_library, "dividerHover"
    assert_includes native_library, "resizeOverlay"
    assert_includes native_library, "unfocused-split-opacity"
    assert_includes native_library, "unfocused-split-fill"
    assert_includes native_library, "LD_LIBRARY_PATH"
    assert_includes native_library, ".zshrc"
    assert_includes native_library, ".harmonybrew/bin"
    assert_includes native_library, "exec %s -l -i"
    assert_includes native_library, "Surface error=%s"
    system "unzip", "-tq", hap
  end
end
