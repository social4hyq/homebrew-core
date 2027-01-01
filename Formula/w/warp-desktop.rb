class WarpDesktop < Formula
  desc "Warp agentic development environment desktop app, unsigned OHOS HAP"
  homepage "https://github.com/warpdotdev/warp"
  url "https://github.com/warpdotdev/warp/archive/8bf2b55477e2449fe34adbfa03e774706fa45a86.tar.gz"
  version "0.2026.12.13.dev-8bf2b55"
  sha256 "5fcb9fcd922930248afae517bcd117340b09073ffca46cc11c19cd6b03a98490"
  license "AGPL-3.0-only"
  revision 48

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/warp-desktop-v0.2026.12.13.dev-8bf2b55-r51"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "55613134c211670b9c1f5ff119a3849dfa275c13bfc78a1425763f203e129ffc"
  end

  depends_on "cmake" => :build
  depends_on "gettext" => :build
  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "zlib-ng-compat" => :build

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "bert-tiny-v3" do
    url "https://media.githubusercontent.com/media/warpdotdev/warp/8bf2b55477e2449fe34adbfa03e774706fa45a86/crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
    sha256 "d649a9cf72bb8c188cea7f290290f12e3a3ac4031469cd5144f17a500b46b166"
  end

  resource "candle-core" do
    url "https://static.crates.io/crates/candle-core/candle-core-0.11.1.crate"
    sha256 "d11c8be87cfbaef9ebb62fb3f850d1fc8e00cc1d11d393fdbe55a4d5c2cdb325"
  end

  resource "winit-ohos" do
    url "https://static.crates.io/crates/winit-ohos/winit-ohos-0.31.0-beta.5.crate"
    sha256 "3ffe86822b3d7e7dcd6255a2a5de99dcdff3064690964cde3b78c87141438f9b"
  end

  resource "openharmony-ability" do
    url "https://static.crates.io/crates/openharmony-ability/openharmony-ability-1.0.0-beta.6.crate"
    sha256 "cb0081dff8bbb05e23d56bb0ad7e54a873887b4dc416ea3eb2d4720dc95c3dce"
  end

  patch do
    file "Patches/warp-desktop/0001-warp-ohos-desktop.patch"
  end

  patch do
    file "Patches/warp-desktop/0005-warp-ohos-default-working-dir.patch"
  end

  patch do
    file "Patches/warp-desktop/0008-warp-ohos-shell-home.patch"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/warp-desktop/lockfiles/Cargo.lock
    Resources/warp-desktop/tests/spawn-env-helper.rs
    Resources/warp-desktop/platform-source/app/src/ohos_app_menu.rs
    Resources/warp-desktop/platform-source/app/src/terminal/audible_bell/ohos.rs
    Resources/warp-desktop/platform-source/crates/voice_input/src/ohos_audio.rs
    Resources/warp-desktop/platform-source/crates/warp_ohos/Cargo.toml
    Resources/warp-desktop/platform-source/crates/warp_ohos/build.rs
    Resources/warp-desktop/platform-source/crates/warp_ohos/src/lib.rs
    Resources/warp-desktop/platform-source/crates/warp_ohos/src/spawn_env.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/platform/ohos.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/fonts/ohos.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/notifications/ohos.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/ohos.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/ohos_accessibility.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/ohos_display.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/ohos_host.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/ohos_system.rs
    Resources/warp-desktop/platform-source/crates/warpui/src/windowing/winit/proxy.rs
    Resources/warp-desktop/platform-source/crates/warpui_extras/src/secure_storage/ohos.rs
    Resources/warp-desktop/app-package.json
    Resources/warp-desktop/hap/AppScope/app.json5
    Resources/warp-desktop/hap/AppScope/resources/base/element/string.json
    Resources/warp-desktop/hap/AppScope/resources/base/media/app_icon.svg
    Resources/warp-desktop/hap/build-profile.json5
    Resources/warp-desktop/hap/entry/build-profile.json5
    Resources/warp-desktop/hap/entry/hvigorfile.ts
    Resources/warp-desktop/hap/entry/oh-package-lock.json5
    Resources/warp-desktop/hap/entry/oh-package.json5
    Resources/warp-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/warp-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/warp-desktop/hap/entry/src/main/ets/plugin/WarpSystemPlugin.ets
    Resources/warp-desktop/hap/entry/src/main/ets/statusbar/StatusBarAbility.ets
    Resources/warp-desktop/hap/entry/src/main/ets/statusbar/StatusBarPage.ets
    Resources/warp-desktop/hap/entry/src/main/module.json5
    Resources/warp-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/warp-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/warp-desktop/hap/entry/src/main/resources/base/media/app_icon.svg
    Resources/warp-desktop/hap/entry/src/main/resources/base/media/tray_black.png
    Resources/warp-desktop/hap/entry/src/main/resources/base/media/tray_white.png
    Resources/warp-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/warp-desktop/hap/hvigor/hvigor-config.json5
    Resources/warp-desktop/hap/hvigorfile.ts
    Resources/warp-desktop/hap/oh-package.json5
  ].freeze

  # ohpm fetches packages over the network; retry on transient failures.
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
    upstream_lock_sha = "001cf014306b7a3caa6cad326cfdb549532047b70b11fb8a5bf6bfb30c623920"
    if Digest::SHA256.file(buildpath/"Cargo.lock").hexdigest != upstream_lock_sha
      odie "upstream lockfile changed; regenerate the OHOS lockfile"
    end
    cp tap_root/"Resources/warp-desktop/lockfiles/Cargo.lock", buildpath/"Cargo.lock"

    source_root = tap_root/"Resources/warp-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/warp-desktop/platform-source/}).each do |file|
      source = tap_root/file
      relative = source.relative_path_from(source_root)
      destination = buildpath/relative
      odie "upstream added #{relative}; review the platform source" if destination.exist?
      destination.dirname.mkpath
      cp source, destination
    end
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/warp-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    (buildpath/"vendor").mkpath
    resource("candle-core").stage do
      system "patch", "-p1", "-i", tap_root/"Patches/warp-desktop/0002-candle-core-ohos-affinity.patch"
      cp_r ".", buildpath/"vendor/candle-core"
    end
    resource("winit-ohos").stage do
      system "patch", "-p1", "-i", tap_root/"Patches/warp-desktop/0004-winit-ohos-window-drag.patch"
      system "patch", "-p1", "-i",
             tap_root/"Patches/warp-desktop/0007-winit-ohos-enter-text.patch"
      cp_r ".", buildpath/"vendor/winit-ohos"
    end
    resource("openharmony-ability").stage do
      system "patch", "-p1", "-i",
             tap_root/"Patches/warp-desktop/0006-openharmony-ability-pre-ime-key-consume.patch"
      cp_r ".", buildpath/"vendor/openharmony-ability"
    end
    resource("bert-tiny-v3").stage do
      cp "bert_tiny_v3.onnx", buildpath/"crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
    end

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk").to_s
    ENV["GETTEXT_DIR"] = formula_opt_prefix("gettext").to_s
    ENV["CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER"] = (ndk/"llvm/bin/clang").to_s
    ENV["CC_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang").to_s
    ENV["CXX_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/clang++").to_s
    ENV["AR_aarch64_unknown_linux_ohos"] = (ndk/"llvm/bin/llvm-ar").to_s
    ENV["CFLAGS_aarch64_unknown_linux_ohos"] = "--target=aarch64-linux-ohos --sysroot=#{ndk}/sysroot"
    ENV["CXXFLAGS_aarch64_unknown_linux_ohos"] = "--target=aarch64-linux-ohos --sysroot=#{ndk}/sysroot"
    if OS.ohos?
      # Keep rustc memory bounded in the OHOS CI container. The monolithic
      # Warp app crate is built unoptimized via the workspace profile override;
      # small codegen units keep parallel LLVM backend memory low.
      ENV["CARGO_PROFILE_RELEASE_OPT_LEVEL"] = "s"
      ENV["CARGO_PROFILE_RELEASE_LTO"] = "off"
      ENV["CARGO_PROFILE_RELEASE_DEBUG"] = "false"
      ENV["CARGO_PROFILE_RELEASE_CODEGEN_UNITS"] = "16"
      ENV["CARGO_PROFILE_RELEASE_INCREMENTAL"] = "false"
      ENV["CARGO_BUILD_JOBS"] = "2"
    end
    system "cargo", "build", "--lib", "-p", "warp_ohos", "--release", "--locked",
           "--target", "aarch64-unknown-linux-ohos"

    hap = buildpath/"hap"
    cp_r res/"hap", hap
    bundled = hap/"entry/src/main/resources/rawfile/warp-resources/bundled"
    bundled.mkpath
    (buildpath/"resources/bundled").children.each do |resource|
      cp_r resource, bundled
    end
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 1) && minor.between?(0, 9_999) &&
                                                     patch.between?(0, 999) && code_revision.between?(0, 99)

    version_code = (major * 1_000_000_000) + (minor * 100_000) + (patch * 100) + code_revision
    inreplace hap/"AppScope/app.json5", '"versionCode": 1', "\"versionCode\": #{version_code}"
    inreplace hap/"AppScope/app.json5", '"versionName": "0.1.0"',
                                         "\"versionName\": \"#{version}\""
    libs = hap/"entry/libs/arm64-v8a"
    libs.mkpath
    cp "target/aarch64-unknown-linux-ohos/release/libwarp_ohos.so", libs/"libwarp_ohos.so"
    cp ndk/"llvm/lib/aarch64-linux-ohos/libc++_shared.so", libs/"libc++_shared.so"
    cp (formula_opt_prefix("gettext")/"lib/libintl.so.8").realpath, libs/"libintl.so.8"
    cp (formula_opt_prefix("zlib-ng-compat")/"lib/libz.so.1").realpath, libs/"libz.so"
    chmod 0644, [libs/"libwarp_ohos.so", libs/"libc++_shared.so", libs/"libintl.so.8", libs/"libz.so"]

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap do
      retrying { system "node", clt/"ohpm/bin/pm-cli.js", "install" }
      ability_root = Dir.glob("oh_modules/.ohpm/@ohos-rs+ability@*/oh_modules/@ohos-rs/ability").first
      odie "warp-desktop: missing @ohos-rs/ability package sources" if ability_root.nil?
      system "patch", "-d", ability_root, "-p1", "-i",
             (tap_root/"Patches/warp-desktop/0003-ohos-ability-axis-events.patch").to_s
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install hap/"entry/build/default/outputs/default/entry-default-unsigned.hap" =>
                    "warp-desktop-unsigned.hap"
    hap = libexec/"warp-desktop-unsigned.hap"
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "warp-desktop: HAP versionName does not match formula"
    end

    (pkgshare/"ohos").mkpath
    requested = module_json.fetch("module").fetch("requestPermissions")
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    acl_permissions = [
      { "name" => "ohos.permission.CUSTOM_SANDBOX" },
      { "name" => "ohos.permission.READ_WRITE_USER_FILE" },
      {
        "name"      => "ohos.permission.READ_PASTEBOARD",
        "reason"    => "$string:clipboard_permission_reason",
        "usedScene" => { "abilities" => ["EntryAbility"], "when" => "inuse" },
      },
      {
        "name"      => "ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY",
        "reason"    => "$string:reason_writable_code",
        "usedScene" => { "abilities" => ["EntryAbility"], "when" => "inuse" },
      },
    ]
    acl_permissions.each do |permission|
      unless requested.any? { |entry| entry["name"] == permission["name"] }
        requested << permission
      end
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    hap_sha = Digest::SHA256.file(hap).hexdigest
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/warp-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/warp-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 26,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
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
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install warp-desktop

      The default ACL variant needs a signing profile covering CUSTOM_SANDBOX,
      READ_WRITE_USER_FILE, READ_PASTEBOARD and ALLOW_WRITABLE_CODE_MEMORY.

      On first launch of a Developer ID .app, allow full-disk file access in
      System Settings; Warp then starts normally.

      Experimental port: the local terminal launches the Harmonybrew zsh inside
      the device ACL sandbox. System clipboard, external URL opening, native file/folder
      pickers, desktop notifications (including click-to-focus), system theme following,
      bundled resources,
      system IME input, CJK/emoji rendering, multi-window management, multi-display
      window placement and per-display DPI scaling, session/window restore, file
      drag-and-drop, sandbox diagnostic/panic logs, Warp account sign-in
      (warposs:// browser redirect and OHOS Asset Store credential storage), cloud
      preference/Warp Drive sync, system tray with close-to-tray background residency,
      auto-startup status/settings entry, system-wide global hotkeys (activation hotkey /
      quake mode via OHOS InputKit), screen-reader announcements via AccessibilityKit and a
      virtual XComponent accessibility tree exposing the current/recent Warp announcements
      plus New window/New tab/Open settings/Quit actions (full per-control canvas navigation
      and editing is not supported), microphone permission and local OHAudio voice capture,
      native OHAudio audible terminal bell, Ctrl+V paste, mouse-wheel/touchpad scrolling
      via ArkUI AxisEvent forwarding, a compact title-bar menu button opening an in-app
      Warp-themed application menu using the same WarpUI Menu component as the Linux
      build, mirroring the macOS Warp/File/Edit/View/Tab/Blocks/AI/Drive/Window/Help
      menus (same items, order, nested submenus, shortcuts and dynamic checkmarks;
      Hide Others is disabled because OpenHarmony exposes no public API to hide other
      applications), deferred system-font enumeration/settings import scanning and
      startup timing diagnostics to keep the first frame fast, and
      user-configured custom inference endpoints (configured in Warp settings with your own
      API key) are enabled; cloud voice transcription still requires Warp's online voice
      service; paid cloud/AI features are not verified yet.
    EOS
  end

  test do
    refute_path_exists bin/"warp"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/warp-desktop", descriptor["id"]
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "EntryAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal({}, descriptor.dig("variants", "definitions", "basic"))
    assert_equal "module-acl.json", descriptor.dig("variants", "definitions", "acl", "module_overlay")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")

    hap = libexec/"warp-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal 26, descriptor.dig("artifact", "api")
    assert_equal ["arm64-v8a"], descriptor.dig("artifact", "abis")
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.warp", descriptor.dig("artifact", "bundle_id")
    assert_equal module_json.dig("app", "bundleName"), descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "social4hyq", module_json.dig("app", "vendor")
    assert module_json.fetch("module").fetch("extractNativeLibs")
    assert_equal %w[
      ohos.permission.INTERNET
      ohos.permission.KEEP_BACKGROUND_RUNNING
      ohos.permission.MICROPHONE
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.ACCESS_USER_FULL_DISK
    ], module_json.dig("module", "requestPermissions").map { |permission| permission["name"] }
    microphone_permission = module_json.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.MICROPHONE"
    end
    assert_equal "$string:microphone_permission_reason", microphone_permission["reason"]
    assert_equal ["EntryAbility"], microphone_permission.dig("usedScene", "abilities")
    full_disk_permission = module_json.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 2026000
    entry_ability = module_json.dig("module", "abilities").find do |ability|
      ability["name"] == "EntryAbility"
    end
    assert_includes entry_ability.fetch("backgroundModes"), "taskKeeping"
    status_bar_extension = module_json.dig("module", "extensionAbilities").find do |extension|
      extension["name"] == "StatusBarAbility"
    end
    assert_equal "statusBarView", status_bar_extension.fetch("type")
    auth_skill = entry_ability.fetch("skills").find do |skill|
      skill.fetch("actions", []).member?("ohos.want.action.viewData") &&
        Array(skill["uris"]).any? { |uri| uri["scheme"] == "warposs" }
    end
    assert auth_skill
    file_skill = entry_ability.fetch("skills").find do |skill|
      skill.fetch("actions", []).member?("ohos.want.action.viewData") &&
        Array(skill["uris"]).any? do |uri|
          uri["scheme"] == "file" && uri["type"] == "text/markdown" && uri["linkFeature"] == "FileOpen"
        end
    end
    assert file_skill
    assert Array(file_skill["uris"]).any? do |uri|
      uri["scheme"] == "file" && uri["type"] == "inode/directory"
    end

    overlay_json = JSON.parse((pkgshare/"module-acl.json").read)
    overlay_permissions = overlay_json.dig("module", "requestPermissions")
    %w[
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.READ_PASTEBOARD
      ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
    ].each { |name| assert overlay_permissions.any? { |permission| permission["name"] == name } }
    pasteboard_permission = overlay_permissions.find do |permission|
      permission["name"] == "ohos.permission.READ_PASTEBOARD"
    end
    assert_equal "$string:clipboard_permission_reason", pasteboard_permission["reason"]
    assert_equal ["EntryAbility"], pasteboard_permission.dig("usedScene", "abilities")
    overlay_microphone = overlay_permissions.find do |permission|
      permission["name"] == "ohos.permission.MICROPHONE"
    end
    assert_equal "$string:microphone_permission_reason", overlay_microphone["reason"]
    refute_includes overlay_permissions.map { |permission| permission["name"] },
                    "ohos.permission.ACCESS_USER_FULL_DISK"

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/warp-desktop/app-package.json").read)
    assert_equal "libexec/warp-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.INTERNET
      ohos.permission.KEEP_BACKGROUND_RUNNING
      ohos.permission.MICROPHONE
    ], package_spec.fetch("sideload_permissions").sort

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "ets/modules.abc", listing
    assert_match "libs/arm64-v8a/libwarp_ohos.so", listing
    assert_match "libs/arm64-v8a/libintl.so.8", listing
    assert_match "libs/arm64-v8a/libz.so", listing
    assert_match "libs/arm64-v8a/libc++_shared.so", listing
    assert_match "resources/rawfile/warp-resources/bundled/skills/modify-settings/SKILL.md", listing
    resource_index = Utils.safe_popen_read("unzip", "-p", hap, "resources.index")
    resource_index = resource_index.force_encoding(Encoding::BINARY)
    assert_includes resource_index, "Warp"
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "DefaultXComponent"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "warp.system"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "dispatchAxisScroll"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "show-window"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "warpPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    library = Utils.safe_popen_read("unzip", "-p", hap, "libs/arm64-v8a/libwarp_ohos.so")
    assert_includes library.force_encoding(Encoding::BINARY), "warp-oss.log.diagnostics"
    assert_includes library.force_encoding(Encoding::BINARY),
                    "OHOS IME app key consumption enabled"
    assert_includes library.force_encoding(Encoding::BINARY),
                    "OHOS pre-IME key delivery: hardware keys consumed"
    refute_includes library.force_encoding(Encoding::BINARY),
                    "OHOS IME hardware key consumption disabled"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS Asset Store error"
    assert_includes library.force_encoding(Encoding::BINARY), "warp.system"
    assert_includes library.force_encoding(Encoding::BINARY), "warp.system.AnnounceRequest"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS displays"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS microphone permission granted"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS accessibility provider"
    assert_includes library.force_encoding(Encoding::BINARY), "root_view:minimize_window"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS axis scroll"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS notification response received"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS audible bell renderer started"
    assert_includes library.force_encoding(Encoding::BINARY), "OH_AudioCapturer_Start failed"
    assert_includes library.force_encoding(Encoding::BINARY), "OHOS in-app application menu opened"
    assert_includes library.force_encoding(Encoding::BINARY), "startup timing:"
    assert_includes library.force_encoding(Encoding::BINARY),
                    "OHOS using default shell working directory"
    system "unzip", "-tq", hap
  end
end
