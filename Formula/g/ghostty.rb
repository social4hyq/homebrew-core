class Ghostty < Formula
  desc "Fast, native, feature-rich terminal emulator, unsigned OHOS HAP"
  homepage "https://ghostty.org/"
  url "https://github.com/ghostty-org/ghostty/archive/refs/tags/v1.4.0.tar.gz"
  sha256 "2e2a2516f9bea89a4991ad7c9401b77682eed366387a5b1d7c629472b5d11a43"
  license "MIT"
  revision 5

  livecheck do
    url :stable
    strategy :github_latest
    throttle days: 1
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ghostty-v1.4.0-r6"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "fa31f41a2a3234f81f686c94fbdf84a8ddb713707b1f7a6c1dc7008c036b1a25"
  end

  depends_on "node" => :build
  depends_on "ohos-sdk-native" => :build
  depends_on "social4hyq/core/libghostty-vt" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zig" => :build
  depends_on "social4hyq/core/ohos-app"

  # Publicly mirrored official CLT; ohos-hap-clt verifies and stages it.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The ArkUI/N-API frontend is additive; upstream Zig sources are unchanged.
  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/ghostty/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  def install
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = (major * 10_000) + (minor * 100) + patch
    app_json = buildpath/"ohos/AppScope/app.json5"
    inreplace app_json, '"versionCode": 10000', "\"versionCode\": #{version_code}"
    inreplace app_json, '"versionName": "0.1.0"', "\"versionName\": \"#{version}\""

    ENV["DEVECO_CLT_ROOT"] = clt.to_s
    ENV["OHOS_NATIVE_ROOT"] = formula_opt_prefix("ohos-sdk-native").to_s
    ENV["LIBGHOSTTY_VT_ROOT"] = formula_opt_prefix("libghostty-vt").to_s
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd buildpath/"ohos" do
      system "sh", "build.sh"
    end

    hap = libexec/"ghostty-unsigned.hap"
    libexec.install buildpath/"ohos/entry/build/default/outputs/default/entry-default-unsigned.hap" =>
                    hap.basename.to_s
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    odie "ghostty: HAP versionName does not match formula" if app_manifest.fetch("versionName") != version.to_s

    (pkgshare/"ohos").mkpath
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/ghostty",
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
        "default"     => "basic",
        "definitions" => { "basic" => {} },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install ghostty
    EOS
  end

  test do
    refute_path_exists bin/"ghostty"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/ghostty", descriptor["id"]
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "ghostty-prototype", descriptor["signing_profile"]
    assert_equal "basic", descriptor.dig("variants", "default")
    assert_equal({}, descriptor.dig("variants", "definitions", "basic"))

    hap = libexec/"ghostty-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal 26, descriptor.dig("artifact", "api")
    assert_equal ["arm64-v8a"], descriptor.dig("artifact", "abis")
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.ghosttyprototype", descriptor.dig("artifact", "bundle_id")
    assert_equal module_json.dig("app", "bundleName"), descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "social4hyq", module_json.dig("app", "vendor")
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_equal ["ohos.permission.CUSTOM_SANDBOX", "ohos.permission.READ_WRITE_USER_FILE"],
                 module_json.fetch("module").fetch("requestPermissions", []).map { |permission| permission["name"] }

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libghostty_prototype.so", listing
    assert_match "ets/modules.abc", listing
    resource_index = Utils.safe_popen_read("unzip", "-p", hap, "resources.index")
    resource_index = resource_index.force_encoding(Encoding::BINARY)
    assert_includes resource_index, "Ghostty"
    refute_includes resource_index, "Ghostty Prototype"

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "terminalFocus"
    assert_includes bytecode, "inputModeButton"
    assert_includes bytecode, "splitButton"
    assert_includes bytecode, "scrollUpButton"
    assert_includes bytecode, "configLabel"
    assert_includes bytecode, "menuButton"
    native_library = Utils.safe_popen_read("unzip", "-p", hap, "libs/arm64-v8a/libghostty_prototype.so")
    native_library = native_library.force_encoding(Encoding::BINARY)
    assert_includes native_library, "Unable to encode the terminal key"
    assert_includes native_library, "COLORTERM=truecolor"
    assert_includes native_library, "No slot available for a split pane"
    assert_includes native_library, "Unable to lock the terminal surface"
    assert_includes native_library, "Expected an accessible working directory"
    assert_includes native_library, "Expected a shell path and library directory"
    assert_includes native_library, ".zshrc"
    assert_includes native_library, "LD_LIBRARY_PATH="
    system "unzip", "-tq", hap
  end
end
