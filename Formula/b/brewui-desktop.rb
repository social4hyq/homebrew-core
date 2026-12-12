class BrewuiDesktop < Formula
  desc "BrewUI Homebrew GUI for HarmonyOS PC, as a pure-ArkTS HAP"
  homepage "https://github.com/social4hyq/brewo-app"
  url "https://github.com/social4hyq/brewo-app/archive/refs/tags/v0.3.9.tar.gz"
  sha256 "07f2174a03928b85f2eeea574e8a29d0575e060c77a7a71511747aea00d63e2e"
  license "MIT"
  revision 8

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/brewui-desktop-v0.3.9-r13"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "8e18440533582828a2827bee5581bf30346cd247ea309e171171e1c826923258"
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "brew-services"
  depends_on "ohos-app"
  depends_on "ohos-sdk-toolchains"
  depends_on "python@3.15"

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  patch_root = Pathname(__dir__).parent.parent

  Dir[(patch_root/"Patches/brewui-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  RESOURCE_FILES = %w[
    Resources/brewui-desktop/app-package.json
    Resources/brewui-desktop/personalize/prepare.cjs
    Resources/brewui-desktop/icons/background.png
    Resources/brewui-desktop/icons/foreground.png
    Resources/brewui-desktop/icons/startIcon.png
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # The upstream project ships a fixed HAP version; write the formula version
    # and a monotonic versionCode before assembling the package.
    app_scope = buildpath/"AppScope/app.json5"
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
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

    icon_files = %w[background.png foreground.png startIcon.png]
    %w[AppScope/resources/base/media entry/src/main/resources/base/media].each do |media_dir|
      icon_files.each do |icon|
        cp tap_root/"Resources/brewui-desktop/icons/#{icon}", buildpath/media_dir/icon
      end
    end

    system "node", clt/"ohpm/bin/pm-cli.js", "install"
    system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
           "--mode", "module", "-p", "product=default", "--no-daemon"

    hap = Pathname("entry/build/default/outputs/default/entry-default-unsigned.hap").expand_path

    libexec.install hap => "brewui-desktop-unsigned.hap"
    libexec.install "scripts/brewo-host.py" => "brewui-host.py"
    (bin/"brewui-host").write_env_script formula_opt_bin("python@3.15")/"python3.15",
                                         [opt_libexec/"brewui-host.py"], {}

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
        "default"     => "basic",
        "definitions" => { "basic" => {} },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    cp tap_root/"Resources/brewui-desktop/personalize/prepare.cjs", pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  service do
    run [opt_bin/"brewui-host"]
    environment_variables TMPDIR: "/data/storage/el2/base/cache"
    log_path var/"log/brewui-host.log"
    error_log_path var/"log/brewui-host.log"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install brewui-desktop --ensure-acl

      Start the host bridge as a Homebrew service:
        brew-services start brewui-desktop
    EOS
  end

  test do
    # Only the HAP, descriptor and the brewui-host service are delivered.
    refute_path_exists bin/"brewui-app"
    refute_path_exists bin/"brewui-host-up"

    # brewui-host is the service-run host bridge, not the removed installer CLI.
    assert_match "--pair", shell_output("#{bin}/brewui-host --help")

    # Descriptor schema, id and digest must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/brewui-desktop", descriptor["id"]
    hap = libexec/"brewui-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.brewui", descriptor.dig("artifact", "bundle_id")
    assert_equal "basic", descriptor.dig("variants", "default")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    assert_path_exists hap
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    assert_equal ["ohos.permission.INTERNET"],
                 module_json.dig("module", "requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal "com.social4hyq.brewui", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")

    resource_strings = shell_output("unzip -p #{hap} resources.index | strings")
    assert_match "BrewUI", resource_strings
    refute_match "Brewo", resource_strings
  end
end
