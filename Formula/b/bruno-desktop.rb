class BrunoDesktop < Formula
  desc "Bruno API client desktop shell for OpenHarmony/HarmonyOS PC"
  homepage "https://www.usebruno.com/"
  url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip",
      using: :nounzip
  version "4.4.0"
  sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  license "MIT"
  revision 9

  livecheck do
    skip "The import manifest pins the supported Bruno package"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/bruno-desktop-v4.4.0-r6"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "8b028f4639d82c252acb2bb0a5f52e24c45c2510b6f067e5d8183155c7c24304"
  end

  depends_on "ohos-hap-clt" => :build
  depends_on "node"
  depends_on "ohos-sdk-toolchains"
  depends_on "python@3.15"
  depends_on "unzip"
  depends_on "zip"

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/bruno-desktop/app/bruno-bootstrap.cjs
    Resources/bruno-desktop/app/import-preload.cjs
    Resources/bruno-desktop/app/import-renderer.js
    Resources/bruno-desktop/app/import.html
    Resources/bruno-desktop/app/shell.cjs
    Resources/bruno-desktop/app/vendor.json
    Resources/bruno-desktop/assets/icon.png
    Resources/bruno-desktop/scripts/stage-ohos-shell.sh
    Resources/bruno-desktop/support/assemble-local-hap.py
    Resources/bruno-desktop/support/import-local.py
    Resources/bruno-desktop/tests/assemble-local-hap.test.py
    Resources/bruno-desktop/tests/bruno-bootstrap.test.cjs
  ].freeze

  def patch
    system "unzip", "-o", cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/bruno-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    support = buildpath/"bruno-support"
    support.mkpath
    RESOURCE_FILES.each do |file|
      cp tap_root/file, support/File.basename(file)
    end

    shell = buildpath/"libelectron/ohos_hap"
    project = buildpath/"bruno-ohos-shell"
    ENV["BRUNO_APP_VERSION"] = version.to_s
    system "bash", res/"scripts/stage-ohos-shell.sh", shell, project

    app = project/"web_engine/src/main/resources/resfile/resources/app"
    RESOURCE_FILES.grep(%r{/app/|/support/}).each { |file| cp tap_root/file, app/File.basename(file) }
    pin = JSON.parse((app/"vendor.json").read)
    odie "import manifest version must match formula" if pin.fetch("version") != version.to_s
    (app/"host-config.json").write JSON.generate("pythonCli" => (formula_opt_bin("python@3.15")/"python3.15").to_s)

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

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

    cd project do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    shell_hap = project/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    encrypted_hap = buildpath/"electron-default-cookie-unsigned.hap"
    system "python3", support/"enable-cookie-encryption.py", shell_hap, encrypted_hap

    libexec.install encrypted_hap => "bruno-desktop-unsigned.hap"
    (libexec/"vendor.json").write JSON.generate(pin)
    pkgshare.mkpath

    # The ACL variant grants the weak-sandbox permissions used for host file
    # access. READ_PASTEBOARD is user_grant and needs a reason string in
    # module.json5, which would fail the build; add it to the overlay only.
    shell_module = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", libexec/"bruno-desktop-unsigned.hap", "module.json"),
    )
    requested = shell_module.fetch("module").fetch("requestPermissions")
    unless requested.any? { |permission| permission["name"] == "ohos.permission.READ_PASTEBOARD" }
      requested << { "name" => "ohos.permission.READ_PASTEBOARD" }
    end
    (pkgshare/"module-acl.json").write JSON.generate(shell_module)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install bruno-desktop`.
    (pkgshare/"ohos").mkpath
    hap = libexec/"bruno-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = shell_module.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "bruno-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/bruno-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/bruno-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "electron", "ability" => "EntryAbility" },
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

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"bruno-app"

    hap = libexec/"bruno-desktop-unsigned.hap"
    vendor = JSON.parse((libexec/"vendor.json").read)
    assert_equal version.to_s, vendor.fetch("version")
    assert_match(/\A[0-9a-f]{64}\z/, vendor.fetch("sha256"))
    assert_match(%r{\Ahttps://}, vendor.fetch("url"))

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/bruno-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.bruno", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.bruno", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    permissions = module_json.dig("module", "requestPermissions").map { |item| item.fetch("name") }
    assert_includes permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes permissions, "ohos.permission.READ_WRITE_USER_FILE"
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |item| item.fetch("name") }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    # READ_PASTEBOARD is user_grant; the ACL variant carries it because a
    # reason string in module.json5 would fail the build.
    assert_includes acl_permissions, "ohos.permission.READ_PASTEBOARD"
    system "unzip", "-tq", hap
    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "import-local.py", listing
    refute_match(%r{\.asar(?:\s|/)|\.deb\s}, listing)

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "python3", tap_root/"Resources/bruno-desktop/tests/assemble-local-hap.test.py"
    system "node", "--test", tap_root/"Resources/bruno-desktop/tests/bruno-bootstrap.test.cjs"
  end
end
