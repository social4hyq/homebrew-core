class AntigravityDesktop < Formula
  desc "Google Antigravity desktop shell for OpenHarmony/HarmonyOS PC"
  homepage "https://antigravity.google/download"
  url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip",
      using: :nounzip
  version "2.34.0"
  sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  license :cannot_represent # Google Terms of Service; closed-source prebuilt desktop app
  revision 20

  livecheck do
    skip "The import manifest pins the supported Antigravity package"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/antigravity-desktop-v2.34.0-r10"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "af60c6c2316d65e2c0d01e55ae4cf8ff55a7b57945da7ff45da82ad4bdefb48e"
  end

  depends_on "ohos-hap-clt" => :build
  depends_on "glibc"
  depends_on "node"
  depends_on "ohos-sdk-toolchains"
  depends_on "ohos-selfsign"
  depends_on "patchelf"
  depends_on "python@3.15"
  depends_on "unzip"
  depends_on "zip"

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/antigravity-desktop/README.md
    Resources/antigravity-desktop/app/antigravity-bootstrap.cjs
    Resources/antigravity-desktop/assets/icon.png
    Resources/antigravity-desktop/personalize/prepare.cjs
    Resources/antigravity-desktop/personalize/xdg-open
    Resources/antigravity-desktop/scripts/stage-ohos-shell.sh
    Resources/antigravity-desktop/support/import-local.py
    Resources/antigravity-desktop/support/vendor.json
  ].freeze

  def patch
    system "unzip", "-o", cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    shell = buildpath/"libelectron/ohos_hap"
    project = buildpath/"antigravity-ohos-shell"
    system "bash", tap_root/"Resources/antigravity-desktop/scripts/stage-ohos-shell.sh",
           shell, project, version.to_s

    # The proprietary CLT is supplied by the CI image, not distributed by the tap.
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
    system "python3", tap_root/"Resources/_shared/hap-app/enable-cookie-encryption.py",
           shell_hap, encrypted_hap

    hap = libexec/"antigravity-desktop-unsigned.hap"
    libexec.install encrypted_hap => "antigravity-desktop-unsigned.hap"

    support = pkgshare/"ohos/support"
    support.mkpath
    res = tap_root/"Resources/antigravity-desktop"
    %w[import-local.py vendor.json].each { |file| cp res/"support"/file, support/file }
    tools = {
      "interpreter" => "#{formula_opt_prefix("glibc")}/lib/ld-linux-aarch64.so.1",
      "patchelf"    => (formula_opt_bin("patchelf")/"patchelf").to_s,
      "signer"      => (formula_opt_bin("ohos-selfsign")/"selfsign").to_s,
    }
    (support/"host.json").write JSON.generate(tools)
    (bin/"antigravity-desktop-import").write <<~SH
      #!/bin/sh
      exec "#{formula_opt_bin("python@3.15")}/python3.15" -B "#{opt_pkgshare}/ohos/support/import-local.py" "$@"
    SH
    chmod 0755, bin/"antigravity-desktop-import"

    module_json = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", hap, "module.json"),
    )
    requested = module_json.fetch("module").fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install antigravity-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "antigravity-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/antigravity-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/antigravity-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
      "variants"        => {
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => { "module_overlay" => "module-acl.json",
                       "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
        },
      },
    }
    (pkgshare/"ohos/personalize").mkpath
    %w[prepare.cjs xdg-open].each do |file|
      cp tap_root/"Resources/antigravity-desktop/personalize"/file,
         pkgshare/"ohos/personalize"/file
    end
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"antigravity-app"

    vendor = JSON.parse((pkgshare/"ohos/support/vendor.json").read)
    assert_equal version.to_s, vendor.fetch("version")
    assert_match(/\A[0-9a-f]{64}\z/, vendor.fetch("sha256"))
    assert_match "https://", vendor.fetch("url")

    assert_path_exists bin/"antigravity-desktop-import"
    assert_path_exists pkgshare/"ohos/personalize/xdg-open"
    refute_path_exists libexec/"engine"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/antigravity-desktop", descriptor["id"]
    hap = libexec/"antigravity-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.antigravity", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    listing = shell_output("unzip -Z1 #{hap}")
    assert_includes listing, "resources/resfile/resources/app/antigravity-bootstrap.cjs"
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal version.to_s, package["version"]
    assert_equal "antigravity-bootstrap.cjs", package["main"]
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.antigravity", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
  end
end
