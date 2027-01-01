class AvaloniaOpenharmony < Formula
  desc "Avalonia UI backend for OpenHarmony with the Counter sample HAP"
  homepage "https://github.com/AvaloniaUI/Avalonia"
  url "https://github.com/AvaloniaUI/Avalonia/archive/refs/tags/12.2.2.tar.gz"
  sha256 "462bbc286e32067f3c2635abc54ee9c66af6b375f3b5c5fd41c020ba9edad6ea"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/avalonia-openharmony-v12.2.2-r2"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "b4825b283fed1e7054ffe81a40b223a553b525970fe9181af0aedebbd95b954e"
  end

  # The build loads openssl@4 and zlib-ng-compat for dotnet's native host;
  # declare them directly instead of relying on dotnet's transitive set.
  depends_on "dotnet" => :build
  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "openssl@4" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zlib-ng-compat" => :build
  depends_on "ohos-app"

  # The weekly remove-unused-patches job keeps Resources/ directories only
  # while the formula names them literally.
  RESOURCE_FILES = %w[
    Resources/avalonia-openharmony/README.md
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/Brotli-1.1.0.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/Expat-COPYING.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/Fontconfig-2.15.0.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/FreeType-2.13.3.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/THIRD-PARTY.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/bzip2-1.0.8.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/libpng-1.6.44.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-licenses/zlib-1.3.1.txt
    Resources/avalonia-openharmony/checkout/scripts/graphics-packages.lock.json
    Resources/avalonia-openharmony/fetch_prebuilt.py
    Resources/avalonia-openharmony/runtime-libs/libbrotlicommon.so.1
    Resources/avalonia-openharmony/runtime-libs/libbrotlidec.so.1
    Resources/avalonia-openharmony/runtime-libs/libbz2.so.1
    Resources/avalonia-openharmony/runtime-libs/libexpat.so.1
    Resources/avalonia-openharmony/runtime-libs/libfontconfig.so.1
    Resources/avalonia-openharmony/runtime-libs/libfreetype.so.6
    Resources/avalonia-openharmony/runtime-libs/libpng16.so.16
    Resources/avalonia-openharmony/runtime-libs/libz.so.1
    Resources/avalonia-openharmony/prepare_graphics.py
  ].freeze
  GRAPHICS_LIBRARIES = {
    "libbrotlicommon.so.1" => "76e1cde10b619e61a52d8810fb42b9cba3c234512a84126752e270f9dba503e8",
    "libbrotlidec.so.1"    => "ba6d48bc134716296c56f41ff104ab88ae46ec0f275b258a90c198e4314875d3",
    "libbz2.so.1"          => "04107dc756b37a31187f9339f9a373a74ddcae4f4d7db2d63f1c3b59ab9d45b2",
    "libexpat.so.1"        => "4d410ad96a68c5ad83fba46ee8f09a53e62cb5d282bb5c59d91490bcc5786182",
    "libfontconfig.so.1"   => "7d94417ca0c9d3519eb514d52e8095377f53a3cb64450878c25ebe4fd339b648",
    "libfreetype.so.6"     => "61cb529ccce6d00f03f0b10ecd319a9c85bbd6480b9a7a5f2cebe0b8e94c672c",
    "libpng16.so.16"       => "7fc4142a1f4c679681450c6e0b7b6263d2a660e1dc0e293a5cf50c220a6d9d9c",
    "libz.so.1"            => "883c6293c73ab3fcb7cbbacf14000b9d20a72f656340a73391ca6506190612dd",
  }.freeze

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # Reuse the original MIT-licensed OpenHarmony adapter at its pinned revision.
  resource "openharmony-adapter" do
    url "https://github.com/maxinglo/Avalonia.OpenHarmony/archive/d8eeca6cce85a717cd9a5b771ae937cad5b7bd12.tar.gz"
    sha256 "1fcc2639a32b49df13732eddabf4e4e6e76612422ce58f53fa45409f899028ac"
  end

  # Submodules of the source tarball; the XAML compiler and DBus sources are
  # compiled into the build tasks and generators.
  resource "xamlx" do
    url "https://github.com/kekekeks/XamlX.git",
        revision: "f28a1415b91e1161e78f3caeee4705ba38e4f730"
  end

  resource "avalonia-dbus" do
    url "https://github.com/AvaloniaUI/Avalonia.DBus.git",
        revision: "cada3ecfc153a9efbc8d64f530136d737c1a7eec"
  end

  # Skia and HarfBuzz runtime binaries built for the OpenHarmony NDK.
  resource "skiasharp-native" do
    url "https://api.nuget.org/v3-flatcontainer/skiasharp.nativeassets.linux/3.119.4/skiasharp.nativeassets.linux.3.119.4.nupkg"
    sha256 "fae0554059b1107ef7888e46c20bdfb548401ef7a7a6f7391ad4fadc7432d50a"
  end

  resource "harfbuzzsharp-native" do
    url "https://api.nuget.org/v3-flatcontainer/harfbuzzsharp.nativeassets.linux/8.3.1.3/harfbuzzsharp.nativeassets.linux.8.3.1.3.nupkg"
    sha256 "7de58e9daffc9dcbe6aeaec2c670dccefd5f69c576a68655e51f8ec82b687295"
  end

  # Font dependencies of libSkiaSharp.so from the OpenHarmony runtime revision
  # 9114affc54e9d7d94246708b841ec7f037119ea6. They are vendored under
  # Resources/ because GitCode's blob endpoint rejects the CI runner; the
  # hashes above are still checked before each file enters the build.

  # Apply the compatibility changes after staging the pinned adapter sources.
  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/avalonia/ohos/*.patch").to_s].each do |path|
    patch :p1 do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  def patch
    resource("openharmony-adapter").stage do
      platform = buildpath/"src/OpenHarmony"
      samples = buildpath/"samples/OpenHarmony"
      platform.mkpath
      samples.mkpath
      %w[Avalonia.OpenHarmony Avalonia.OpenHarmony.ArkTS Avalonia.OpenHarmony.Native].each do |name|
        cp_r "src/#{name}", platform
      end
      cp_r "samples/Counter", samples
      cp "LICENSE", platform/"LICENSE.Avalonia.OpenHarmony"
      cp "scripts/counter-licenses/MicroCom-LICENSE.txt", platform/"LICENSE.MicroCom"
    end
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/avalonia-openharmony"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("xamlx").stage(buildpath/"external/XamlX")
    resource("avalonia-dbus").stage(buildpath/"external/Avalonia.DBus")

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    prebuilt = buildpath/"prebuilt"
    prebuilt.mkpath
    GRAPHICS_LIBRARIES.each do |library, sha256|
      source = res/"runtime-libs"/library
      if Digest::SHA256.file(source).hexdigest != sha256
        odie "graphics library checksum mismatch: #{library}"
      end
      cp source, prebuilt/library
    end
    downloads = buildpath/"downloads"
    (downloads/"skiasharp").mkpath
    (downloads/"harfbuzzsharp").mkpath
    %w[skiasharp-native harfbuzzsharp-native].each { |name| resource(name).fetch }
    cp resource("skiasharp-native").cached_download,
       downloads/"skiasharp/skiasharp.nativeassets.linux.3.119.4.nupkg"
    cp resource("harfbuzzsharp-native").cached_download,
       downloads/"harfbuzzsharp/harfbuzzsharp.nativeassets.linux.8.3.1.3.nupkg"

    # Rewrite the musl dependency, verify the symbol closure and emit the
    # manifest the build script validates.
    extractions = buildpath/"extractions"
    extractions.mkpath
    graphics = buildpath/"graphics"
    system formula_opt_bin("python@3.15")/"python3.15", res/"prepare_graphics.py",
           "--checkout", res/"checkout",
           "--sdk", (clt/"sdk/default/openharmony/native").to_s,
           "--downloads", downloads.to_s,
           "--extractions", extractions.to_s,
           "--prebuilt", prebuilt.to_s,
           "--destination", graphics.to_s

    # The sample HAP takes the formula version so descriptor version_name and
    # version_code stay monotonic across Avalonia upgrades.
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 39) && minor.between?(0, 99) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = (major * 50_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    app_json = buildpath/"samples/OpenHarmony/Counter/Hap/AppScope/app.json5"
    inreplace app_json, '"versionCode": 1000000', "\"versionCode\": #{version_code}"
    inreplace app_json, '"versionName": "1.0.0"', "\"versionName\": \"#{version}\""

    # The CI build container has no system libssl and bin/dotnet only injects
    # ICU, so point the CLI at the kegs it depends on before publishing.
    ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("openssl@4")/"lib"
    ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("zlib-ng-compat")/"lib"

    # The checkout's NuGet.Config maps every package to nuget.org, which hides
    # the SDK's implicit library-packs feed carrying the 12.0.0-dev ILCompiler
    # and ILLink packages. Restore through a config that keeps both feeds.
    library_packs = formula_opt_libexec("dotnet")/"library-packs"
    odie "dotnet library-packs directory missing" unless library_packs.directory?
    nuget_config = buildpath/"NuGet.ci.config"
    nuget_config.write <<~XML
      <?xml version="1.0" encoding="utf-8"?>
      <configuration>
        <packageSources>
          <clear />
          <add key="api.nuget.org" value="https://api.nuget.org/v3/index.json" />
          <add key="library-packs" value="#{library_packs}" />
        </packageSources>
        <packageSourceMapping>
          <clear />
          <packageSource key="api.nuget.org">
            <package pattern="*" />
          </packageSource>
          <packageSource key="library-packs">
            <package pattern="*" />
          </packageSource>
        </packageSourceMapping>
        <auditSources>
          <clear />
        </auditSources>
      </configuration>
    XML

    packs = formula_opt_libexec("dotnet")/"packs/Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64"
    odie "dotnet NativeAOT openharmony-arm64 pack missing" unless packs.directory?
    runtime_pack = packs.children.find { |path| (path/"LICENSE.TXT").exist? }
    odie "dotnet NativeAOT openharmony-arm64 pack has no runtime payload" if runtime_pack.nil?

    # The publish resolves the SDK from the script's working directory (one
    # level above the checkout), so the upstream global.json SDK pin does not
    # apply. ohos-hap-clt hvigor supplies the container's host environment.
    out = buildpath/"out"
    system formula_opt_bin("python@3.15")/"python3.15", "build/openharmony/build_counter.py",
           "--clt", clt.to_s,
           "--graphics", graphics.to_s,
           "--runtime-pack", runtime_pack.to_s,
           "--nuget-config", nuget_config.to_s,
           "--output", out.to_s,
           "--hvigor-clt", hap_clt.to_s

    hap = libexec/"avalonia-openharmony-unsigned.hap"
    libexec.install out/"Counter-openharmony-arm64-unsigned.hap" => hap.basename.to_s
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "avalonia-openharmony: HAP versionName does not match formula"
    end

    # The HAP is delivered through app.json; deployment stays an explicit
    # `ohos-app install social4hyq/core/avalonia-openharmony`.
    (pkgshare/"ohos").mkpath
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/avalonia-openharmony",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/avalonia-openharmony-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "entry", "ability" => "EntryAbility" },
      "variants"       => {
        "default"     => "basic",
        "definitions" => { "basic" => {} },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install avalonia-openharmony --ensure-acl
    EOS
  end

  test do
    refute_path_exists bin/"avalonia-openharmony"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/avalonia-openharmony", descriptor["id"]
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "basic", descriptor.dig("variants", "default")
    assert_equal({}, descriptor.dig("variants", "definitions", "basic"))

    hap = libexec/"avalonia-openharmony-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "org.avalonia.openharmony.upstreamcounter", descriptor.dig("artifact", "bundle_id")
    assert_equal module_json.dig("app", "bundleName"), descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")

    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/libavalonia_ohos_app.so
      libs/arm64-v8a/libavalonia_ohos_bridge.so
      libs/arm64-v8a/libSkiaSharp.so
      libs/arm64-v8a/libHarfBuzzSharp.so
      libs/arm64-v8a/libfontconfig.so.1
    ].each { |entry| assert_match entry, listing }
    system "unzip", "-tq", hap
  end
end
