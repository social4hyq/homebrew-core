class VscodiumDesktop < Formula
  desc "VSCodium code editor HAP for OpenHarmony PC"
  homepage "https://github.com/VSCodium/vscodium"
  url "https://github.com/VSCodium/vscodium/archive/refs/tags/1.143.17232.tar.gz"
  sha256 "5cc688b22f09bc08a20dfbcec862f3e4625ac8ce4a59f0b23c80743322e17912"
  # VSCodium (MIT) application payload running on the CPF-Electron runtime
  # (mixed MIT/BSD/LGPL) with prebuilt OHOS ARM64 Node-API addons.
  license :cannot_represent
  revision 11

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/vscodium-desktop-v1.143.17232-r22"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "e2f43c6e7a382e764d105c4f5ada950b5b564ae89bf25fcad8dc3ea5b72d7e79"
  end

  depends_on "bash" => :build
  depends_on "findutils" => :build
  depends_on "go" => :build
  depends_on "jq" => :build
  depends_on "node@24" => [:build, :test]
  depends_on "python@3.15" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "ripgrep"
  depends_on "unzip"

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "vscode" do
    url "https://github.com/microsoft/vscode/archive/refs/tags/1.143.1.tar.gz"
    sha256 "d0aa0fe95602998ecdab87a1f51139455b43486a3a8b50f7f62f6b459ffd31a8"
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

  # Official VSCodium release payload used for built-in extensions and pure JS modules.
  resource "vscodium-deb" do
    url "https://github.com/VSCodium/vscodium/releases/download/1.143.17232/codium_1.143.17232_amd64.deb"
    sha256 "988330df203f4d2dbfb9ee0052a0356a27af7c0a2a7ff606424c531ae4a7b538"
  end

  # Source for the build-time esbuild binary matching build/package.json (0.27.2).
  resource "esbuild-source" do
    url "https://github.com/evanw/esbuild/archive/refs/tags/v0.27.2.tar.gz"
    sha256 "d16527a0b29c747d80afaa1cd362d7eee5814c0569af6cc2080e7343482b28d2"
  end

  RESOURCE_FILES = %w[
    Resources/vscodium-desktop/app-package.json
    Resources/vscodium-desktop/codium-cli.js
    Resources/vscodium-desktop/package_app.py
  ].freeze

  OHOS_PATCHES = %w[
    Patches/vscodium-desktop/ohos/0001-ohos-platform-identification.patch
    Patches/vscodium-desktop/ohos/0002-ohos-runtime-bootstrap.patch
    Patches/vscodium-desktop/ohos/0003-ohos-unpacked-modules-and-gallery.patch
    Patches/vscodium-desktop/ohos/0004-ohos-window-dialog-theme.patch
    Patches/vscodium-desktop/ohos/0005-ohos-update-service-registration.patch
    Patches/vscodium-desktop/ohos/0006-ohos-skip-shell-env-probe.patch
    Patches/vscodium-desktop/ohos/0007-ohos-fallback-keyboard-layout.patch
    Patches/vscodium-desktop/ohos/0008-ohos-in-process-pty-host.patch
    Patches/vscodium-desktop/ohos/0009-ohos-shared-process-ipc-relay.patch
    Patches/vscodium-desktop/ohos/0010-ohos-child-process-node-fallback.patch
    Patches/vscodium-desktop/ohos/0011-ohos-system-color-mode.patch
    Patches/vscodium-desktop/ohos/0012-ohos-cli-open-bridge.patch
    Patches/vscodium-desktop/ohos/0013-ohos-desktop-parity.patch
    Patches/vscodium-desktop/ohos/0014-ohos-runtime-and-dialog-parity.patch
    Patches/vscodium-desktop/ohos/0015-ohos-disable-smartshell-ghost.patch
    Patches/vscodium-desktop/ohos/0016-ohos-toolchain-update-keyboard-parity.patch
    Patches/vscodium-desktop/ohos/0017-ohos-terminal-ime-input.patch
  ].freeze

  NATIVE_ADDON_FILES = {
    "native-watcher"        => "@parcel/watcher/build/Release/watcher.node",
    "native-watchdog"       => "@vscode/native-watchdog/build/Release/watchdog.node",
    "native-spdlog"         => "@vscode/spdlog/build/Release/spdlog.node",
    "native-sqlite3"        => "@vscode/sqlite3/build/Release/vscode-sqlite3.node",
    "native-policy-watcher" => "@vscodium/policy-watcher/build/Release/vscodium-policy-watcher.node",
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

      sleep 20
      retry
    end
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
    end

    # Prepare the Code OSS tree with VSCodium's official MIT preparation script,
    # skipping its npm/electron desktop dependency section.
    resource("vscode").stage(buildpath/"vscode")
    script = (buildpath/"prepare_vscode.sh").read.lines
    start_idx = script.index { |line| line.include?("# {{{ install dependencies") }
    end_idx = script[start_idx..].index { |line| line.start_with?("# }}}") }
    odie "VSCodium prepare script dependency markers changed" if start_idx.nil? || end_idx.nil?
    app_prepare = script[0...start_idx] + script[(start_idx + end_idx + 1)..]
    (buildpath/"prepare-app.sh").write app_prepare.join

    ENV.prepend_path "PATH", formula_opt_bin("findutils").to_s
    ENV.prepend_path "PATH", formula_opt_bin("bash").to_s
    ENV.prepend_path "PATH", formula_opt_bin("jq").to_s
    ENV.prepend_path "PATH", formula_opt_bin("node@24").to_s
    ENV["DISABLE_UPDATE"] = "yes"
    ENV["RELEASE_VERSION"] = version.to_s
    ENV["VSCODE_QUALITY"] = "stable"
    ENV["OS_NAME"] = "linux"
    ENV["VSCODE_ARCH"] = "arm64"
    ENV["CI_BUILD"] = "no"
    ENV["APP_NAME"] = "VSCodium"
    ENV["BINARY_NAME"] = "codium"
    ENV["MAX_OLD_SPACE_SIZE"] = "4096"
    system formula_opt_bin("bash")/"bash", "prepare-app.sh"

    # Build a static OHOS esbuild matching build/package.json (0.27.2); npm's
    # prebuilt esbuild is a glibc binary and cannot execute here.
    resource("esbuild-source").stage(buildpath/"esbuild-src")
    cd "esbuild-src" do
      ENV["CGO_ENABLED"] = "0"
      ENV["GOCACHE"] = (buildpath/"go-cache").to_s
      ENV["GOPATH"] = (buildpath/"go-path").to_s
      system formula_opt_bin("go")/"go", "build", "-o", (buildpath/"esbuild-bin/esbuild").to_s, "./cmd/esbuild"
    end
    esbuild_bin = (buildpath/"esbuild-bin/esbuild").to_s
    odie "unexpected esbuild binary version" if Utils.safe_popen_read(esbuild_bin, "--version").strip != "0.27.2"

    ENV["ELECTRON_SKIP_BINARY_DOWNLOAD"] = "1"
    ENV["PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD"] = "1"
    ENV["VSCODE_SKIP_NODE_VERSION_CHECK"] = "1"
    npm = formula_opt_bin("node@24")/"npm"
    cd "vscode" do
      %w[. build].each do |subdir|
        cd subdir do
          retrying do
            system npm.to_s, "ci", "--legacy-peer-deps", "--ignore-scripts", "--no-audit", "--no-fund",
                   "--registry=https://registry.npmmirror.com", "--fetch-retries=5"
          end
        end
      end

      OHOS_PATCHES.each do |patch_file|
        system "patch", "-p1", "--fuzz=0", "-i", (tap_root/patch_file).to_s
      end
      odie "ohosRuntime.ts was not created by patches" unless (Pathname.pwd/"src/ohosRuntime.ts").file?

      cp "node_modules/@vscode/codicons/dist/codicon.ttf", "src/vs/base/browser/ui/codicons/codicon/"
      ENV["ESBUILD_BINARY_PATH"] = esbuild_bin
      ENV["BUILD_SOURCEVERSION"] = "c072cf642cbbadabefa22f39c58cc902a8b7427f"
      ENV["VSCODE_MINIFY_CONCURRENCY"] = "2"
      ENV["NODE_OPTIONS"] = "--max-old-space-size=4096"
      system formula_opt_bin("node@24")/"node", "build/next/index.ts", "bundle",
             "--out", "out-vscode-min", "--target", "desktop", "--minify", "--nls"
      ENV.delete("NODE_OPTIONS")
    end

    # Extract the CPF-Electron shell and assemble VSCodium into resources/app.
    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download.to_s, "-d", buildpath/"cpf-electron"
    system "tar", "-xzf", (buildpath/"cpf-electron/libelectron_144.tar.gz").to_s,
           "-C", buildpath/"cpf-electron", "--exclude=libelectron/lib.unstripped"
    shell_dir = buildpath/"cpf-electron/libelectron/ohos_hap"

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
    cxx_shared = (clt/"sdk/default/openharmony/native/llvm/lib/aarch64-linux-ohos/libc++_shared.so")

    system formula_opt_bin("python@3.15")/"python3.15",
           (tap_root/"Resources/vscodium-desktop/package_app.py").to_s,
           "--shell", shell_dir.to_s,
           "--out-min", (buildpath/"vscode/out-vscode-min").to_s,
           "--deb", resource("vscodium-deb").cached_download.to_s,
           "--icon", (buildpath/"vscode/resources/linux/code.png").to_s,
           "--native-dir", native_dir.to_s,
           "--libcxx", cxx_shared.to_s,
           "--version", version.to_s,
           "--version-code", version_code.to_s,
           "--revision", revision.to_s

    (clt/"package.json").write JSON.generate("type" => "commonjs")
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    system "patch", "--fuzz=0", "-p1", "-d", shell_dir.to_s,
           "-i", (tap_root/"Resources/_shared/unified-chrome/unified-titlebar.patch").to_s

    cd shell_dir do
      retrying { system formula_opt_bin("node@24")/"node", (clt/"ohpm/bin/pm-cli.js").to_s, "install" }
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap_built = shell_dir/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    odie "hvigor did not produce #{hap_built}" unless hap_built.file?
    libexec.install hap_built => "vscodium-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v6/embed-unified-chrome.py").to_s,
           (libexec/"vscodium-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node@24")/"node").to_s,
           "--formula", "vscodium-desktop"
    hap_file = libexec/"vscodium-desktop-unsigned.hap"
    manifest = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, "module.json"))
    app_manifest = manifest.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "vscodium-desktop: HAP versionName does not match formula"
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
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/vscodium-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/vscodium-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_file).hexdigest,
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
          "acl"   => {
            "module_overlay" => "module-acl.json",
            "sha256"         => Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
          },
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"

    product_json_path = "resources/resfile/resources/app/product.json"
    product_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap_file, product_json_path))
    cli_source = (tap_root/"Resources/vscodium-desktop/codium-cli.js").read
                 .gsub("@@VERSION@@", version.to_s)
                 .gsub("@@COMMIT@@", product_json.fetch("commit"))
    (pkgshare/"codium-cli.js").write(cli_source)
    (bin/"codium").write <<~SH
      #!/bin/sh
      NODE_BIN="$HOME/.harmonybrew/bin/node"
      if [ ! -x "$NODE_BIN" ]; then
        NODE_BIN="$(command -v node)"
      fi
      exec "$NODE_BIN" "#{opt_prefix}/share/vscodium-desktop/codium-cli.js" "$@"
    SH
    chmod 0755, bin/"codium"
  end

  def caveats
    <<~EOS
      Install and start the VSCodium HAP on a connected OpenHarmony PC:
        ohos-app install vscodium-desktop --start

      Apply future HAP updates with:
        brew upgrade vscodium-desktop
        ohos-app sync vscodium-desktop

      Open files or folders from a terminal with the codium command, for example:
        codium . or codium path/to/file.txt:10
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/vscodium-desktop/app-package.json").read)
    assert_equal "com.social4hyq.vscodium", package_spec["bundle_id"]
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 package_spec.fetch("sideload_permissions").sort

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/vscodium-desktop", descriptor["id"]
    hap = libexec/"vscodium-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v6"
    system formula_opt_bin("node@24")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal({ "module" => "electron", "ability" => "EntryAbility" }, descriptor["launch"])

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.vscodium", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal true, manifest.dig("module", "extractNativeLibs")
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 manifest.dig("module", "requestPermissions").map { |p| p["name"] }.sort

    acl_overlay = JSON.parse((pkgshare/"ohos/module-acl.json").read)
    assert_equal Digest::SHA256.file(pkgshare/"ohos/module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    acl_permissions = acl_overlay.dig("module", "requestPermissions").map { |p| p["name"] }
    assert_equal manifest.dig("module", "requestPermissions").size + 3, acl_permissions.size
    acl_copy = JSON.parse(JSON.generate(acl_overlay))
    base_copy = JSON.parse(JSON.generate(manifest))
    acl_copy["module"].delete("requestPermissions")
    base_copy["module"].delete("requestPermissions")
    assert_equal base_copy, acl_copy

    listing = shell_output("unzip -Z1 #{hap}")
    %w[
      libs/arm64-v8a/libelectron.so
      libs/arm64-v8a/libadapter.so
      libs/arm64-v8a/libffmpeg.so
      libs/arm64-v8a/libc++_shared.so
      libs/arm64-v8a/node_modules/node-pty/build/Release/pty.node
      libs/arm64-v8a/node_modules/@parcel/watcher/build/Release/watcher.node
      libs/arm64-v8a/node_modules/@vscode/native-watchdog/build/Release/watchdog.node
      libs/arm64-v8a/node_modules/@vscode/spdlog/build/Release/spdlog.node
      libs/arm64-v8a/node_modules/@vscode/sqlite3/build/Release/vscode-sqlite3.node
      libs/arm64-v8a/node_modules/@vscodium/policy-watcher/build/Release/vscodium-policy-watcher.node
      libs/arm64-v8a/node_modules/native-is-elevated/build/Release/iselevated.node
      resources/resfile/resources/app/package.json
      resources/resfile/resources/app/product.json
      resources/resfile/resources/app/out/mainImpl.js
      resources/resfile/resources/app/out/bootstrap-fork.js
      resources/resfile/resources/app/out/vs/workbench/workbench.desktop.main.js
      resources/resfile/resources/app/extensions/git/dist/main.js
    ].each { |entry| assert_includes listing, entry }

    node_entries = listing.lines.map(&:strip).select { |line| line.end_with?(".node") }
    assert_equal 7, node_entries.size
    refute_includes listing, "hnp/arm64-v8a"
    app_maps = listing.lines.map(&:strip).select do |line|
      line.include?("resources/resfile/resources/app/") && line.end_with?(".map")
    end
    assert_empty app_maps

    unpack = testpath/"unpack"
    system "unzip", "-q", hap, "resources/resfile/resources/app/*", "-d", unpack
    app_dir = unpack/"resources/resfile/resources/app"
    product = JSON.parse((app_dir/"product.json").read)
    package = JSON.parse((app_dir/"package.json").read)
    assert_equal "VSCodium", product["nameShort"]
    assert_equal "codium", product["applicationName"]
    assert_equal version.to_s, product["version"]
    assert_equal revision.to_i, product["ohosRevision"]
    assert_equal version.to_s, package["version"]
    refute product.key?("updateUrl")
    assert_match %r{\Ahttps://open-vsx\.org/}, product.dig("extensionsGallery", "serviceUrl")

    product.fetch("checksums").each do |rel, expected|
      actual = [Digest::SHA256.digest(File.binread(app_dir/"out"/rel))].pack("m0").delete_suffix("=")
      assert_equal expected, actual, "checksum mismatch for #{rel}"
    end
    nls_hash = Digest::SHA256.hexdigest(
      product["commit"] + "\0" + File.binread(app_dir/"out/nls.keys.json") +
      "\0" + File.binread(app_dir/"out/nls.messages.json"),
    )
    assert_equal product["nlsMetadataHash"], nls_hash

    %w[out/mainImpl.js out/bootstrap-fork.js].each do |bundle|
      content = File.binread(app_dir/bundle)
      assert_includes content, "--ohos-utility-env="
      assert_includes content, "/data/storage/el1/bundle/libs/arm64/node_modules"
    end
    deviceid_loader = File.read(app_dir/"node_modules/@vscode/deviceid/dist/index.js")
    assert_includes deviceid_loader, "openharmony"
    rg_loader = File.read(app_dir/"node_modules/@vscode/ripgrep-universal/lib/index.js")
    assert_includes rg_loader, "openharmony"
    assert_includes rg_loader, ".harmonybrew"

    elf_files = Dir.glob("#{app_dir}/**/*").select do |file|
      File.file?(file) && !File.symlink?(file) && File.open(file, "rb") { |io| io.read(4) == "\x7fELF".b }
    end
    assert_empty elf_files

    cli_script = pkgshare/"codium-cli.js"
    assert_path_exists cli_script
    assert_path_exists bin/"codium"
    assert_predicate (bin/"codium"), :executable?
    assert_includes cli_script.read, version.to_s
    assert_equal "#{version}\n#{product["commit"]}\narm64\n", shell_output("#{bin}/codium --version")
    assert_includes shell_output("#{bin}/codium --help"), "--status"
    assert_includes shell_output("#{bin}/codium tunnel 2>&1", 2), "not supported on OpenHarmony"
    assert_includes cli_script.read, "kind: 'status'"

    abilities = manifest.dig("module", "abilities")
    skill_uris = abilities.flat_map { |a| a["skills"] || [] }.flat_map { |s| s["uris"] || [] }
    has_txt_assoc = skill_uris.any? do |u|
      u["scheme"] == "file" && u["type"] == "text/plain" && u["linkFeature"] == "FileOpen"
    end
    assert has_txt_assoc, "expected text/plain file association in HAP manifest"

    main_impl = File.binread(app_dir/"out/mainImpl.js")
    assert_includes main_impl, "ohos-cli"
    assert_includes main_impl, "ohos-open"
    assert_includes main_impl, ".ohos-system-color-mode"
    assert_includes main_impl, "Refusing to move filesystem root to trash"
    assert_includes main_impl, "Integrated Terminal"
    assert_includes main_impl, "PID,PPID,%CPU,%MEM,ARGS"
    assert_includes main_impl, "file://docs/"
    assert_includes main_impl, "/usr/bin/zsh"
    assert_includes main_impl, "_SMARTSHELL_PREDICTION_DISABLED"
    assert_includes main_impl, "claude-homebrew-wrapper.sh"
    assert_includes main_impl, "chatgpt.cliExecutable"
    assert_includes main_impl, "claudeCode.claudeProcessWrapper"
    assert_includes main_impl, "vscodium-reh-${os}-${arch}-${version}"
    assert_includes main_impl, "Formula/v/vscodium-desktop.rb"
    assert_includes main_impl, "brew upgrade social4hyq/core/vscodium-desktop"
    workbench_bundle = File.binread(app_dir/"out/vs/workbench/workbench.desktop.main.js")
    assert_includes workbench_bundle, "ohos-keyboard-dynamic"
    assert_includes workbench_bundle, "__ohosTextInputInstalled"
    assert_includes File.read(app_dir/"out/nls.messages.json"), "Install Update via Homebrew..."

    system "unzip", "-tq", hap
  end
end
