class T3CodeDesktop < Formula
  desc "OpenHarmony web client for a local T3 Code server"
  homepage "https://github.com/pingdotgg/t3code"
  url "https://github.com/pingdotgg/t3code/archive/refs/tags/v0.1.13.tar.gz"
  sha256 "4a4de056c9f9dd4424a5cf6e7914e62ae76c5dbfa0cbeef117f6ea5a185a0b95"
  # The unsigned HAP combines the MIT-licensed client shell with CPF-Electron.
  license :cannot_represent

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/t3-code-desktop-v0.1.13-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "d1aaf8408cd4608dadbd8f5640d707637a19ffcd095381a964e25a146268cab9"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "unzip" => :build
  depends_on "zip" => :build
  depends_on "ohos-app"
  depends_on "ohos-sdk-toolchains"
  depends_on "t3-code-cli"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/t3-code-desktop/app/main.cjs
    Resources/t3-code-desktop/app/package.json
    Resources/t3-code-desktop/app/pairing.cjs
    Resources/t3-code-desktop/app/waiting.html
    Resources/t3-code-desktop/tests/pairing.test.cjs
  ].freeze
  APP_LABELS = %w[app_name EntryAbility_label].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Stage the publicly mirrored official CLT; do not rely on a private CI image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/t3-code-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    %w[main.cjs package.json pairing.cjs waiting.html].each do |name|
      cp res/"app"/name, app/name
    end
    package = JSON.parse((res/"app/package.json").read)
    package_file = app/"package.json"
    rm package_file
    package_file.write JSON.generate(package.merge("version" => version.to_s))
    cp buildpath/"apps/web/public/icon-512x512.png", app/"app-icon.png"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.t3codedesktop"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp buildpath/"apps/web/public/icon-512x512.png", shell/"AppScope/resources/base/media"/name
    end

    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        entry["value"] = "T3 Code" if APP_LABELS.include?(entry["name"])
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # The CI SDK has no signing profile; the HAP remains unsigned in the bottle.
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" }
                    ],
              JSON5

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    (clt/"package.json").write JSON.generate("type" => "commonjs")
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap = shell/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    libexec.install hap => "t3-code-desktop-unsigned.hap"
    manifest_json = Utils.safe_popen_read("unzip", "-p", libexec/"t3-code-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(manifest_json)
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "t3-code-desktop: HAP versionName does not match formula"
    end

    (pkgshare/"ohos").mkpath
    hap_path = libexec/"t3-code-desktop-unsigned.hap"
    launch = { "module" => "electron", "ability" => "EntryAbility" }
    variants = { "default" => "basic", "definitions" => { "basic" => {} } }
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/t3-code-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/t3-code-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_path).hexdigest,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
    }
    descriptor["launch"] = launch
    descriptor["variants"] = variants
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      This HAP is a web client for the local T3 Code server. It does not start the
      host CLI from the app sandbox.

      Start the server in a terminal with `t3 serve`, then copy its Pairing URL
      into T3 Code Desktop. The pairing URL must point to this device's loopback
      address. Keep the terminal session running while using the app.

      Install and sign the HAP with `ohos-app install t3-code-desktop`.
    EOS
  end

  test do
    refute_path_exists bin/"t3-code-desktop"
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    hap = libexec/"t3-code-desktop-unsigned.hap"
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))

    assert_equal "social4hyq/core/t3-code-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.t3codedesktop", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal "electron", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")

    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/libelectron.so
      resources/resfile/resources/app/main.cjs
      resources/resfile/resources/app/pairing.cjs
      resources/resfile/resources/app/waiting.html
      resources/resfile/resources/app/app-icon.png
    ].each { |entry| assert_match entry, listing }
    module_data = module_json.fetch("module")
    permissions = module_data.fetch("requestPermissions").map do |permission|
      permission.fetch("name")
    end
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET], permissions.sort

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--check", tap_root/"Resources/t3-code-desktop/app/main.cjs"
    system "node", "--test", tap_root/"Resources/t3-code-desktop/tests/pairing.test.cjs"
    system "unzip", "-tq", hap
  end
end
