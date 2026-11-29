class GravityIdeDockDesktop < Formula
  desc "Google Antigravity IDE shell for OpenHarmony/HarmonyOS PC"
  homepage "https://antigravity.google/download"
  url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip",
      using: :nounzip
  version "2.8.0"
  sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  license :cannot_represent
  revision 1

  livecheck do
    skip "The import manifest pins the supported Antigravity IDE package"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/gravity-ide-dock-desktop-v2.8.0-r2"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "a9b42e03148f969f090dc828057e9a28cf2edcb8da159d2cf0ecb150101ccb4d"
  end

  depends_on "ohos-hap-clt" => :build
  depends_on "node"
  depends_on "ohos-sdk-native"
  depends_on "ohos-sdk-toolchains"
  depends_on "python@3.15"
  depends_on "unzip"
  depends_on "zip"

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # OHOS-native replacements for the vendor's glibc addons.
  resource "ohos-sqlite3" do
    url "https://registry.npmjs.org/@ohos-ports/sqlite3/-/sqlite3-5.1.7-beta.0.tgz"
    sha256 "a689384f0106b49b9bb1ee32499f756bd4c22e1d89290a61fd38c24ea33aef3e"
  end
  resource "ohos-native-watchdog" do
    url "https://registry.npmjs.org/@ohos-ports/native-watchdog/-/native-watchdog-1.4.2-beta.3.tgz"
    sha256 "2e10d3065834c23c81bab57cdbfeb333168c17bbe671689964b2f576b7c4458c"
  end
  resource "ohos-parcel-watcher" do
    url "https://registry.npmjs.org/@ohos-ports/parcel-watcher/-/parcel-watcher-2.6.0-beta.1.tgz"
    sha256 "55f6aa03957d0616c4fe40f3c1b56eb3831a8e47359feee18f71e8a64a78c60d"
  end

  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/gravity-ide-dock-desktop/README.md
    Resources/gravity-ide-dock-desktop/app/antigravity-ide-app-bootstrap.cjs
    Resources/gravity-ide-dock-desktop/app/import-preload.cjs
    Resources/gravity-ide-dock-desktop/app/import-renderer.js
    Resources/gravity-ide-dock-desktop/app/import.html
    Resources/gravity-ide-dock-desktop/app/shell.cjs
    Resources/gravity-ide-dock-desktop/assets/icon.png
    Resources/gravity-ide-dock-desktop/scripts/stage-ohos-shell.sh
    Resources/gravity-ide-dock-desktop/support/assemble_local_payload.py
    Resources/gravity-ide-dock-desktop/support/import-local.py
    Resources/gravity-ide-dock-desktop/support/package-native.py
    Resources/gravity-ide-dock-desktop/support/vendor.json
    Resources/gravity-ide-dock-desktop/support/ohos_compat.py
  ].freeze

  def patch
    system "unzip", "-o", cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    super
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/gravity-ide-dock-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    shell = buildpath/"libelectron/ohos_hap"
    project = buildpath/"gravity-ide-dock-desktop-ohos-shell"
    system "bash", tap_root/"Resources/gravity-ide-dock-desktop/scripts/stage-ohos-shell.sh",
           shell, project, version.to_s
    app = project/"web_engine/src/main/resources/resfile/resources/app"
    %w[import-preload.cjs import-renderer.js import.html shell.cjs].each { |name| cp res/"app"/name, app/name }
    %w[assemble_local_payload.py import-local.py ohos_compat.py vendor.json].each do |name|
      cp res/"support"/name, app/name
    end
    (app/"host.json").write JSON.generate("pythonCli" => (formula_opt_bin("python@3.15")/"python3.15").to_s)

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

    native = buildpath/"native"
    native.mkpath
    addons = {
      "ohos-sqlite3"         => ["node_sqlite3.node", "sqlite3.node"],
      "ohos-native-watchdog" => ["watchdog.node", "watchdog.node"],
      "ohos-parcel-watcher"  => ["watcher.node", "watcher.node"],
    }
    addons.each do |resource_name, (source, target)|
      resource(resource_name).stage do
        cp "build/Release/#{source}", native/target
      end
    end
    libcxx = formula_opt_prefix("ohos-sdk-native")/"llvm/lib/aarch64-linux-ohos/c++/libc++_shared.so"
    cp libcxx, native/"libc++_shared.so"
    packaged_hap = buildpath/"gravity-ide-dock-desktop-unsigned.hap"
    system "python3", res/"support/package-native.py", encrypted_hap, packaged_hap, native
    libexec.install packaged_hap

    pkgshare.mkpath
    module_json = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", libexec/"gravity-ide-dock-desktop-unsigned.hap", "module.json"),
    )
    requested = module_json.fetch("module").fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |permission|
      requested << { "name" => permission } unless requested.any? { |entry| entry["name"] == permission }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install gravity-ide-dock-desktop`.
    (pkgshare/"ohos").mkpath
    hap = libexec/"gravity-ide-dock-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/gravity-ide-dock-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/gravity-ide-dock-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => "com.social4hyq.gravityidedock",
        "version_name" => version.to_s,
        "version_code" => 1,
      },
      "launch"         => { "module" => "electron", "ability" => "EntryAbility" },
      "variants"       => {
        "default"     => "acl",
        "definitions" => {
          "acl" => { "module_overlay" => "module-acl.json",
                     "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"antigravity-ide-app"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/gravity-ide-dock-desktop", descriptor["id"]
    hap = libexec/"gravity-ide-dock-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.gravityidedock", descriptor.dig("artifact", "bundle_id")
    assert_equal "electron", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    listing = shell_output("unzip -l #{hap}")
    assert_match "resources/resfile/resources/app/antigravity-ide-app-bootstrap.cjs", listing
    refute_match "resources/resfile/resources/app/vendor/out/main.js", listing
    refute descriptor.key?("assembly")
    assert_match "resources/resfile/resources/app/import-local.py", listing
    %w[sqlite3.node watchdog.node watcher.node libc++_shared.so].each do |name|
      assert_match "libs/arm64-v8a/#{name}", listing
    end
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal version.to_s, package["version"]
    assert_includes listing, "resources/resfile/resources/app/#{package.fetch("main")}"

    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |permission|
      assert_includes acl_permissions, permission
    end
  end
end
