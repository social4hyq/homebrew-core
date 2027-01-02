class GrokDesktop < Formula
  desc "SpaceX/xAI Grok Build desktop app, unsigned OHOS HAP without ArkTS shell UI"
  homepage "https://grok.com/product"
  url "https://downloads.cursor.com/production/b7b4243f6016b72ab537fdd4a5a646f1efb5997d/linux/arm64/Cursor-3.37.16-aarch64.AppImage",
      using: :nounzip
  version "3.37.16"
  sha256 "8fb794f46435ec9f98c5ab61f20b0bc3491cb588b8fc8874a81a721b82c4940f"
  # Proprietary SpaceX/xAI Grok Build payload running on CPF-Electron runtime
  # (mixed MIT/BSD/LGPL) with prebuilt OHOS ARM64 Node-API addons.
  license :cannot_represent

  livecheck do
    url "https://api2.cursor.sh/updates/api/update/linux-arm64/cursor/0.0.0/stable"
    strategy :json do |json|
      json["productVersion"] || json["version"] || json["name"]
    end
  end

  depends_on "node@24" => :build
  depends_on "python@3.15" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "squashfs" => :build
  depends_on "unzip" => [:build, :test]

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The Node-API addons run inside Electron-OH 40 and must be OHOS musl builds.
  resource "native-watcher" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/@parcel/watcher/build/Release/watcher.node"
    sha256 "6492488b7e6edff86acf6f908c33394f8f90c231d30c247a38235d05fa024e50"
  end

  resource "native-watchdog" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/@vscode/native-watchdog/build/Release/watchdog.node"
    sha256 "fc7ba129950c9e4e397e43de37e2cce82dd64a758c2218ef541a7610d24fe6b0"
  end

  resource "native-spdlog" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/@vscode/spdlog/build/Release/spdlog.node"
    sha256 "8b416c88e9a4e825de879e5dc38dfedccf91898cab6b2edf8a25a9c9cc2bfa53"
  end

  resource "native-sqlite3" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/@vscode/sqlite3/build/Release/vscode-sqlite3.node"
    sha256 "e74c5e86de66b4908e1a60e0045a0e98673a76f95cf65446b091417816f9efeb"
  end

  resource "native-policy-watcher" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/@vscodium/policy-watcher/build/Release/vscodium-policy-watcher.node"
    sha256 "aba78ded121f7cd1d98bf5aeed3efe1677d492807f8aa5b368f78b21e64b17de"
  end

  resource "native-is-elevated" do
    url "https://media.githubusercontent.com/media/Xinkun-WANG/VSCode2theMoon/v1.143.1-h1.2.012/ohos_hap/electron/libs/arm64-v8a/node_modules/native-is-elevated/build/Release/iselevated.node"
    sha256 "5b178078d7a79b06f64dfb87560b5850d9c706b8eb7700ff1137efcbc675803b"
  end

  resource "native-node-pty" do
    url "https://registry.npmjs.org/@ohos-npm-ports/node-pty/-/node-pty-1.1.0-1.tgz"
    sha256 "56620596ffa3f888844e1ab630e83dd550fc50339e62b46ced20c8b77ad73cd8"
  end

  RESOURCE_FILES = %w[
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/grok-desktop/grok-ohos-main.mjs
    Resources/grok-desktop/package_app.py
  ].freeze

  NATIVE_ADDON_FILES = {
    "native-watcher"        => "@parcel/watcher/build/Release/watcher.node",
    "native-watchdog"       => "native-watchdog/build/Release/watchdog.node",
    "native-spdlog"         => "@vscode/spdlog/build/Release/spdlog.node",
    "native-sqlite3"        => "@vscode/sqlite3/build/Release/vscode-sqlite3.node",
    "native-policy-watcher" => "@anysphere/policy-watcher/build/Release/vscode-policy-watcher.node",
    "native-is-elevated"    => "native-is-elevated/build/Release/iselevated.node",
    "native-node-pty"       => "node-pty/build/Release/pty.node",
  }.freeze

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
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download.to_s, "-d", buildpath/"cpf-electron"
    system "tar", "-xzf", (buildpath/"cpf-electron/libelectron_144.tar.gz").to_s,
           "-C", buildpath/"cpf-electron", "--exclude=libelectron/lib.unstripped"
    shell_dir = buildpath/"cpf-electron/libelectron/ohos_hap"

    system "patch", "-p1", "-d", shell_dir.to_s,
           "-i", (tap_root/"Resources/_shared/system-theme/electron-system-theme.patch").to_s
    system "patch", "-p1", "-d", shell_dir.to_s,
           "-i", (tap_root/"Resources/_shared/hap-app/electron-tray-close.patch").to_s

    native_dir = buildpath/"native-addons"
    NATIVE_ADDON_FILES.each do |resource_name, relative_path|
      res = resource(resource_name)
      res.fetch
      dest = native_dir/relative_path
      dest.dirname.mkpath
      if resource_name == "native-node-pty"
        pty_pkg = buildpath/"native-node-pty-pkg"
        pty_pkg.mkpath
        pty_member = "package/prebuilds/openharmony-arm64/pty.node"
        system "tar", "-xf", res.cached_download.to_s, "-C", pty_pkg.to_s, pty_member
        cp pty_pkg/"package/prebuilds/openharmony-arm64/pty.node", dest
      else
        cp res.cached_download, dest
      end
    end

    major, minor, patch_num = version.to_s.split(".").map(&:to_i)
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch_num).to_i / 100) + revision.to_i
    archive = resource("command-line-tools")
    archive.fetch
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    system hap_clt.to_s, "stage", (buildpath/"command-line-tools").to_s, archive.cached_download.to_s
    clt = buildpath/"command-line-tools"
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    cxx_shared = clt/"sdk/default/openharmony/native/llvm/lib/aarch64-linux-ohos/libc++_shared.so"

    system formula_opt_bin("python@3.15")/"python3.15",
           (tap_root/"Resources/grok-desktop/package_app.py").to_s,
           "--shell", shell_dir.to_s,
           "--appimage", cached_download.to_s,
           "--unsquashfs", (formula_opt_bin("squashfs")/"unsquashfs").to_s,
           "--bootstrap", (tap_root/"Resources/grok-desktop/grok-ohos-main.mjs").to_s,
           "--native-dir", native_dir.to_s,
           "--libcxx", cxx_shared.to_s,
           "--version", version.to_s,
           "--version-code", version_code.to_s,
           "--revision", revision.to_i.to_s

    (clt/"package.json").write JSON.generate("type" => "commonjs")
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd shell_dir do
      retrying { system formula_opt_bin("node@24")/"node", (clt/"ohpm/bin/pm-cli.js").to_s, "install" }
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap_built = shell_dir/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    odie "hvigor did not produce #{hap_built}" unless hap_built.file?
    libexec.install hap_built => "grok-desktop-unsigned.hap"

    hap_file = libexec/"grok-desktop-unsigned.hap"
    manifest = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = manifest.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "grok-desktop: HAP versionName does not match formula"
    end

    acl_manifest = JSON.parse(JSON.generate(manifest))
    requested = acl_manifest.fetch("module").fetch("requestPermissions")
    %w[
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
    ].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end

    (pkgshare/"ohos").mkpath
    (pkgshare/"ohos/module-acl.json").write JSON.generate(acl_manifest)
  end

  def caveats
    <<~EOS
      Unsigned HAP installed at:
        #{opt_libexec}/grok-desktop-unsigned.hap

      Sign and install it with your own HarmonyOS signing profile (for example via hap-installer):
        hap-installer install #{opt_libexec}/grok-desktop-unsigned.hap

      Once installed, Grok Build runs directly from the HAP with no runtime dependency on harmonybrew
      and no custom ArkTS shell UI.
    EOS
  end

  test do
    hap = libexec/"grok-desktop-unsigned.hap"
    assert_path_exists hap
    system "unzip", "-tq", hap

    manifest = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    assert_equal "com.social4hyq.grokbuild", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    perms = manifest.dig("module", "requestPermissions").map { |p| p["name"] }
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET], perms.sort

    listing = Utils.safe_popen_read("unzip", "-Z1", hap)
    assert_includes listing, "resources/resfile/resources/app/grok-ohos-main.mjs"
    assert_includes listing, "resources/resfile/resources/app/package.json"
    assert_includes listing, "resources/resfile/resources/app/product.json"
    assert_includes listing, "resources/resfile/resources/app/out/main.js"
    refute_includes listing, "hnp/arm64-v8a"
    refute_includes listing, "PermissionGuide"

    node_entries = listing.lines.map(&:strip).select { |line| line.end_with?(".node") }
    assert_equal 7, node_entries.size

    unpack = testpath/"unpack"
    system "unzip", "-q", hap, "resources/resfile/resources/app/package.json",
           "resources/resfile/resources/app/product.json",
           "resources/resfile/resources/app/grok-ohos-main.mjs", "-d", unpack
    app_dir = unpack/"resources/resfile/resources/app"
    product = JSON.parse((app_dir/"product.json").read)
    package = JSON.parse((app_dir/"package.json").read)
    assert_equal "Grok Build", product["nameShort"]
    assert_equal "Grok Build", product["nameDisplay"]
    refute product.key?("updateUrl")
    assert_equal "./grok-ohos-main.mjs", package["main"]
    refute_includes (app_dir/"grok-ohos-main.mjs").read, ".harmonybrew"
    assert_includes (app_dir/"grok-ohos-main.mjs").read, "window.menuBarVisibility"
  end
end
