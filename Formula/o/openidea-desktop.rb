class OpenideaDesktop < Formula
  desc "Desktop IDE inspired by IntelliJ IDEA, unsigned OHOS HAP"
  homepage "https://github.com/l0ng-ai/openidea"
  url "https://github.com/l0ng-ai/openidea/archive/refs/tags/v0.1.63.tar.gz"
  sha256 "d879399e74cff9d3f451c3f645f83da98d9adcb328f0297b6a894140a274c9b8"
  license "Apache-2.0"
  revision 7

  livecheck do
    url :stable
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/openidea-desktop-v0.1.63-r10"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "94d6e8147418a9222711cb384714240130c781460cedc0a6253e49d4cec87930"
  end

  depends_on "cmake" => :build
  depends_on "node" => :build
  depends_on "ohos-sdk" => :build
  depends_on "pkgconf" => :build
  depends_on "pnpm" => :build
  depends_on "rust" => :build
  depends_on "social4hyq/core/ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]

  patch_root = Pathname(__dir__).parent.parent

  # OHOS support for tauri 2.13.0, tao 0.38.0 and wry 0.58.2, pinned to the exact
  # commits whose package versions match upstream Cargo.lock. All share one
  # openharmony-ability checkout patched to rev 295a276 (the last rev with webview).
  resource "tauri-ohos" do
    url "https://github.com/kk580kk/tauri/archive/02537e62d8e045b31d7960160cf924819ffa1f72.tar.gz"
    sha256 "25edf9ce5bda19a9a6fc9443527c31efa224c99d97640ba2052180908d9f9d8c"

    patch do
      file "Patches/openidea-desktop/tauri-ohos/tauri_runtime_wry_gtk_cfg.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/plugin_mobile_run_command.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/window_desktop_methods_ohos.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/keep_window_target_on_run.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/http_protocol_origin.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/window_plugin_ohos.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-ohos/ohos_window_close_destroy.patch"
    end
  end

  resource "tao-ohos" do
    url "https://github.com/kk580kk/tao/archive/bdc9aa083539302907941c300220fc4f81364f20.tar.gz"
    sha256 "e700d4e24fe8a97a18bc8aabd891393cb8b83482ce28f7adabf99e37b2a57808"

    patch do
      file "Patches/openidea-desktop/tao-ohos/drain_user_events.patch"
    end

    patch do
      file "Patches/openidea-desktop/tao-ohos/window_state_bridge.patch"
    end

    patch do
      file "Patches/openidea-desktop/tao-ohos/unique_window_ids.patch"
    end
  end

  resource "wry-ohos" do
    url "https://github.com/kk580kk/wry/archive/078737773813395f4a6a65afc93d56d5551a3ade.tar.gz"
    sha256 "9ad415263937be170289f987153e621dff951f3258ea2501bd538bce2ca57ff9"

    patch do
      file "Patches/openidea-desktop/wry-ohos/http_custom_protocol_workaround.patch"
    end

    patch do
      file "Patches/openidea-desktop/wry-ohos/webview_close_visibility.patch"
    end
  end

  resource "openharmony-ability" do
    url "https://github.com/harmony-contrib/openharmony-ability/archive/295a276a699ba2352addc69b8cacb6acd3be6ab1.tar.gz"
    sha256 "f88b6f1e52bd57bcbe97d629eb57761924b482920f133557765c942bc099f728"

    patch do
      file "Patches/openidea-desktop/openharmony-ability/panic_log_hook.patch"
    end

    patch do
      file "Patches/openidea-desktop/openharmony-ability/helper_bridge.patch"
    end
  end

  # OHOS uses the desktop Rust filesystem backend in tauri-plugin-fs.
  resource "tauri-plugin-fs" do
    url "https://static.crates.io/crates/tauri-plugin-fs/tauri-plugin-fs-2.7.1.crate"
    sha256 "5d58eb1d4984e535f47a642ffec09a2da6f5c18a12b5902d12126cb7626d628b"

    patch do
      file "Patches/openidea-desktop/tauri-plugin-fs/ohos_desktop_fs.patch"
    end
  end

  # OHOS opener uses the pure-Rust desktop open backend instead of mobile handles.
  resource "tauri-plugin-opener" do
    url "https://static.crates.io/crates/tauri-plugin-opener/tauri-plugin-opener-2.7.2.crate"
    sha256 "53810be1b4fed22bb6ac3f4cab5a2b80d9391d1af436bda145607532bc0bb219"

    patch do
      file "Patches/openidea-desktop/tauri-plugin-opener/ohos_desktop_open.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-plugin-opener/ohos_want_open.patch"
    end
  end

  # OHOS updater reports unsupported install rather than touching AppImage self-replace.
  resource "tauri-plugin-updater" do
    url "https://static.crates.io/crates/tauri-plugin-updater/tauri-plugin-updater-2.14.1.crate"
    sha256 "d957abbcb3f9f6c76d22a3a0f012f30880640d0bccb5634d2b12a9937e4c872b"

    patch do
      file "Patches/openidea-desktop/tauri-plugin-updater/ohos_no_appimage_install.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-plugin-updater/lib_env_ohos.patch"
    end
  end

  # OHOS notification uses the pure-Rust desktop backend without mobile handles.
  resource "tauri-plugin-notification" do
    url "https://static.crates.io/crates/tauri-plugin-notification/tauri-plugin-notification-2.8.1.crate"
    sha256 "14a226bfb8189ec4ab2c1936e66330ad06c44d9f6c54a674338208491dee177f"

    patch do
      file "Patches/openidea-desktop/tauri-plugin-notification/lib_rs.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-plugin-notification/commands_rs.patch"
    end
  end

  # OHOS dialog backend seam; rfd/xdg-portal is not present on OHOS.
  resource "tauri-plugin-dialog" do
    url "https://static.crates.io/crates/tauri-plugin-dialog/tauri-plugin-dialog-2.8.3.crate"
    sha256 "b7461aaacf1901915ea7b9f5cd74f8224a351ed96af0a62c07fce934003cb34b"

    patch do
      file "Patches/openidea-desktop/tauri-plugin-dialog/cargo_toml.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-plugin-dialog/src_mobile_rs.patch"
    end

    patch do
      file "Patches/openidea-desktop/tauri-plugin-dialog/ohos_native_dialogs.patch"
    end
  end

  # lightningcss has no openharmony-arm64 npm binary; build the official
  # lightningcss_node cdylib from source for Vite's default CSS minifier.
  resource "lightningcss-source" do
    url "https://github.com/parcel-bundler/lightningcss/archive/refs/tags/v1.33.0.tar.gz"
    sha256 "3197aa5188b66d0d1e5026cbc8b65c4c0c53fdc949f9ed497fe75df2d13f722a"
  end

  # Publicly mirrored official CLT, matching Formula/o/ohos-hap-clt.rb.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  Dir[(patch_root/"Patches/openidea-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  RESOURCE_FILES = %w[
    Resources/openidea-desktop/app-package.json
    Resources/openidea-desktop/hap/AppScope/app.json5
    Resources/openidea-desktop/hap/AppScope/resources/base/element/string.json
    Resources/openidea-desktop/hap/build-profile.json5
    Resources/openidea-desktop/hap/entry/build-profile.json5
    Resources/openidea-desktop/hap/entry/hvigorfile.ts
    Resources/openidea-desktop/hap/entry/oh-package.json5
    Resources/openidea-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/openidea-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/openidea-desktop/hap/entry/src/main/ets/types/openidea_lib/Index.d.ts
    Resources/openidea-desktop/hap/entry/src/main/ets/types/openidea_lib/oh-package.json5
    Resources/openidea-desktop/hap/entry/src/main/module.json5
    Resources/openidea-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/openidea-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/openidea-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/openidea-desktop/hap/hvigor/hvigor-config.json5
    Resources/openidea-desktop/hap/hvigorfile.ts
    Resources/openidea-desktop/hap/oh-package.json5
    Resources/openidea-desktop/lockfiles/Cargo.lock
    Resources/openidea-desktop/webview-drop-methods.txt
    Resources/openidea-desktop/webview-drop-helpers.txt
  ].freeze

  def retrying(attempts = 3)
    tries = 0
    begin
      yield
    rescue BuildError
      tries += 1
      raise if tries >= attempts

      sleep 30
      retry
    end
  end

  def patch
    super
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    lock = buildpath/"Cargo.lock"
    upstream_lock_sha = "d35e2e954e670e1045fb25696586ac16dd2e2dbe5a28a2d4bf4ad3bc4dd8b675"
    lock_sha = Digest::SHA256.file(lock).hexdigest
    odie "upstream lockfile changed; regenerate the OHOS lockfile" if lock_sha != upstream_lock_sha

    cp tap_root/"Resources/openidea-desktop/lockfiles/Cargo.lock", lock
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/openidea-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    ENV["TMPDIR"] = "/tmp"
    ENV.delete("RUSTC_WRAPPER")
    ENV.delete("NODE_OPTIONS")
    ENV["npm_config_manage_package_manager_versions"] = "false"
    %w[node pnpm].each { |tool| ENV.prepend_path "PATH", formula_opt_bin(tool).to_s }

    sdk = formula_opt_prefix("ohos-sdk")
    ndk = sdk/"native"
    ENV["OHOS_NDK_HOME"] = sdk.to_s
    ENV["LIBCLANG_PATH"] = (ndk/"llvm/lib").to_s
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] =
      (ndk/"llvm/bin/aarch64-unknown-linux-ohos-clang").to_s
    ENV["CC_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang").to_s
    ENV["CXX_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang++").to_s
    ENV["AR_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/llvm-ar").to_s
    ENV["RANLIB_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/llvm-ranlib").to_s
    cflags = "--target=aarch64-linux-ohos --sysroot=#{ndk}/sysroot"
    ENV["CFLAGS_aarch64_unknown_linux_ohos"] = cflags
    ENV["CXXFLAGS_aarch64_unknown_linux_ohos"] = cflags

    # rustc asks the linker for libgcc_s, which the NDK does not ship.
    stubs = buildpath/"target/ohos-stubs"
    stubs.mkpath
    (stubs/"empty.c").write "/* stub */\n"
    system ndk/"llvm/bin/clang", "--target=aarch64-linux-ohos", "--sysroot=#{ndk}/sysroot",
           "-shared", "-fPIC", "-o", stubs/"libgcc_s.so", stubs/"empty.c"
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_RUSTFLAGS"] = "-L native=#{stubs}"

    deps_dir = buildpath/"ohos-deps"
    deps_dir.mkpath
    resource("tauri-ohos").stage(deps_dir/"tauri")
    resource("tao-ohos").stage(deps_dir/"tao")
    resource("wry-ohos").stage(deps_dir/"wry")
    resource("openharmony-ability").stage(deps_dir/"openharmony-ability")
    resource("tauri-plugin-dialog").stage(deps_dir/"tauri-plugin-dialog")
    resource("tauri-plugin-fs").stage(deps_dir/"tauri-plugin-fs")
    resource("tauri-plugin-opener").stage(deps_dir/"tauri-plugin-opener")
    resource("tauri-plugin-updater").stage(deps_dir/"tauri-plugin-updater")
    resource("tauri-plugin-notification").stage(deps_dir/"tauri-plugin-notification")
    resource("lightningcss-source").stage(buildpath/"lightningcss-src")

    retrying do
      system "pnpm", "install", "--frozen-lockfile", "--ignore-scripts",
             "--store-dir", (buildpath/".pnpm-store").to_s
    end

    ENV["CARGO_TARGET_DIR"] = (buildpath/"lightningcss-target").to_s
    system "cargo", "build", "--release", "--locked", "--lib", "-p", "lightningcss_node",
           "--manifest-path", "lightningcss-src/Cargo.toml",
           "--target", "aarch64-unknown-linux-ohos",
           "--config", "profile.release.panic=\"unwind\"",
           "--config", "profile.release.lto=false",
           "--config", "profile.release.codegen-units=16"
    lightningcss_node_so = buildpath/"lightningcss-target/aarch64-unknown-linux-ohos/release/liblightningcss_node.so"
    odie "lightningcss_node build did not produce #{lightningcss_node_so}" unless lightningcss_node_so.file?
    vite_entry = Utils.safe_popen_read("node", "-p", "require.resolve('vite')").strip
    lightningcss_entry = Utils.safe_popen_read(
      "node", "-e",
      "console.log(require.resolve('lightningcss', { paths: [require('node:path').dirname(process.argv[1])] }))",
      vite_entry
    ).strip
    lightningcss_pkg = Pathname(lightningcss_entry).dirname.dirname
    cp lightningcss_node_so, lightningcss_pkg/"lightningcss.openharmony-arm64.node"

    system "pnpm", "build"

    ENV["CARGO_TARGET_DIR"] = (buildpath/"cargo-target").to_s
    # Disable LTO and use 16 codegen units: single-unit ThinLTO OOMed the CI rustc process.
    system "cargo", "build", "--release", "--locked", "--lib", "-p", "openidea",
           "--target", "aarch64-unknown-linux-ohos", "--features", "tauri/custom-protocol",
           "--config", "profile.release.lto=false",
           "--config", "profile.release.codegen-units=16"

    built_lib = buildpath/"cargo-target/aarch64-unknown-linux-ohos/release/libopenidea_lib.so"
    odie "openidea_lib cdylib missing: #{built_lib}" unless built_lib.file?

    hap = buildpath/"hap"
    cp_r res/"hap", hap
    app_json = hap/"AppScope/app.json5"
    app_manifest = JSON.parse(app_json.read)
    app_manifest["app"]["versionName"] = version.to_s
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
    app_manifest["app"]["versionCode"] = version_code
    File.write(app_json, JSON.pretty_generate(app_manifest) + "\n")

    icon = buildpath/"src-tauri/icons/128x128@2x.png"
    %w[AppScope/resources/base/media/startIcon.png entry/src/main/resources/base/media/startIcon.png].each do |rel|
      dest = hap/rel
      dest.dirname.mkpath
      cp icon, dest
    end

    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp built_lib, libs/"libopenharmony_ability.so"
    system ndk/"llvm/bin/llvm-strip", "--strip-unneeded", libs/"libopenharmony_ability.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s
    # The source root is an ES module; pin the CLT subtree to CommonJS so Node does not treat hvigorw.js as ESM.
    (clt/"package.json").write JSON.generate("type" => "commonjs")

    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", (clt/"ohpm/bin/pm-cli.js").to_s, "install" }
      har_pattern = "oh_modules/.ohpm/@ohos-rs+ability@*/oh_modules/@ohos-rs/ability/" \
                    "src/main/ets/webview/DefaultWebview.ets"
      har_webs = Dir[(hap/har_pattern).to_s]
      odie "ability DefaultWebview.ets not found" if har_webs.empty?
      har_webs.each do |file|
        inreplace file, ".javaScriptAccess(data?.javascriptEnable)",
                        ".javaScriptAccess(data?.javascriptEnable)\n    .domStorageAccess(true)"
        inreplace file, "this.rootNode?.removeChild(node.getFrameNode())",
                        "this.rootNode?.removeChild(node.getFrameNode())\n    node.dispose()"
        hdr_import = 'import { WebHeader } from "@kit.ArkUI";'
        udmf_import = 'import unifiedDataChannel from "@ohos.data.unifiedDataChannel";'
        inreplace file, hdr_import, "#{hdr_import}\n#{udmf_import}"
        inreplace file, ".javaScriptOnDocumentStart(data?.initializationScripts)",
                        (res/"webview-drop-methods.txt").read.strip
        inreplace file, "declare class WebviewController extends",
                        (res/"webview-drop-helpers.txt").read
      end
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    hap_built = hap/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    odie "hvigor did not produce #{hap_built}" unless hap_built.file?
    libexec.install hap_built => "openidea-desktop-unsigned.hap"

    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p",
                                                   libexec/"openidea-desktop-unsigned.hap", "module.json"))
    requested = module_json.fetch("module").fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX
       ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.FILE_ACCESS_PERSIST
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    pkgshare.mkpath
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    hap_file = libexec/"openidea-desktop-unsigned.hap"
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/openidea-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/openidea-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap_file).hexdigest,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => module_json.fetch("app").fetch("bundleName"),
        "version_name" => module_json.fetch("app").fetch("versionName"),
        "version_code" => module_json.fetch("app").fetch("versionCode"),
      },
      "launch"         => { "module" => "entry", "ability" => "EntryAbility" },
      "variants"       => {
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => { "module_overlay" => "module-acl.json",
                       "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
        },
      },
    }
    (pkgshare/"ohos").mkpath
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Deploy and launch the unsigned HAP with:
        ohos-app install openidea-desktop
        ohos-app start openidea-desktop

      The default variant requests ACL (weak-sandbox) permissions for native
      code, curl downloads and public directory access. ohos-app deploy signs it
      with a debug profile covering those ACLs (refreshed online via DevEco
      signing when needed, requiring a signed-in Huawei developer account);
      --variant basic installs the minimal-permission variant instead.
      Under basic, picker-granted public folders stay readable for the current
      process lifetime and need re-picking after an app restart; projects in the
      app sandbox persist across restarts. Updates are installed through Homebrew
      (brew upgrade social4hyq/core/openidea-desktop) rather than the in-app
      self-updater, and are then deployed with ohos-app sync.
    EOS
  end

  test do
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/openidea-desktop/app-package.json").read)
    assert_equal "com.social4hyq.openidea", package_spec["bundle_id"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET ohos.permission.NOTIFICATION],
                 package_spec.fetch("sideload_permissions").sort

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/openidea-desktop", descriptor["id"]
    hap = libexec/"openidea-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.openidea", descriptor.dig("artifact", "bundle_id")
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET ohos.permission.NOTIFICATION],
                 manifest.dig("module", "requestPermissions").map { |p| p.fetch("name") }.sort
    envs = manifest.dig("app", "appEnvironments").to_h { |e| [e.fetch("name"), e.fetch("value")] }
    assert_equal "/data/storage/el2/base/haps/entry/files/home", envs["HOME"]
    permissions = JSON.parse((pkgshare/"module-acl.json").read)
                      .dig("module", "requestPermissions").map { |p| p.fetch("name") }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE ohos.permission.READ_PASTEBOARD
       ohos.permission.FILE_ACCESS_PERSIST
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY ohos.permission.ALLOW_EXTERNAL_NATIVE_CODE].each do |name|
      assert_includes permissions, name
    end
    assert_includes permissions, "ohos.permission.ACCESS_USER_FULL_DISK"

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "ets/modules.abc", listing
    assert_match "libs/arm64-v8a/libopenharmony_ability.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing

    entry_ability = (tap_root/"Resources/openidea-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets").read
    assert_includes entry_ability, "setWindowDecorVisible(false)"
    index_ets = (tap_root/"Resources/openidea-desktop/hap/entry/src/main/ets/pages/Index.ets").read
    assert_includes index_ets, "case 'startDrag':"
    assert_includes index_ets, "context.terminateSelf()"
    assert_includes index_ets, "openPermissionOnSetting"
    assert_includes index_ets, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert (tap_root/"Patches/openidea-desktop/ohos/0011-unified-chrome.patch").file?

    native_lib = Utils.safe_popen_read("unzip", "-p", hap.to_s, "libs/arm64-v8a/libopenharmony_ability.so")
    refute_includes native_lib, "libgtk-3.so"
    refute_includes native_lib, "libwebkit2gtk"
    system "unzip", "-tq", hap
  end
end
