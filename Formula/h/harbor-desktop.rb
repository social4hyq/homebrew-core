class HarborDesktop < Formula
  desc "Harbor service-manager HAP: resident tray host for ohos-systemd"
  homepage "https://github.com/social4hyq/homebrew-core"
  url "https://github.com/social4hyq/homebrew-core/archive/b0ffcb655f8367e23c65f5c462a945156213959d.tar.gz"
  version "0.1.0"
  sha256 "1a20463fa218d49e6952a6b2e1fb638ab74263ae7244fc9f2a05d916fc27539a"
  license "MIT"
  revision 47

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/harbor-desktop-v0.1.0-r49"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "c6430a95270270787e3589fb7a92b4d371ae5b56604f1819061412e49a5f5c1b"
  end

  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "ohos-systemd" => :build
  depends_on "unzip" => [:build, :test]

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/harbor-desktop/app-package.json
    Resources/harbor-desktop/hap/AppScope/app.json5
    Resources/harbor-desktop/hap/AppScope/resources/base/element/string.json
    Resources/harbor-desktop/hap/AppScope/resources/en_US/element/string.json
    Resources/harbor-desktop/hap/AppScope/resources/zh_CN/element/string.json
    Resources/harbor-desktop/hap/AppScope/resources/base/media/background.png
    Resources/harbor-desktop/hap/AppScope/resources/base/media/foreground.png
    Resources/harbor-desktop/hap/AppScope/resources/base/media/layered_image.json
    Resources/harbor-desktop/hap/build-profile.json5
    Resources/harbor-desktop/hap/entry/build-profile.json5
    Resources/harbor-desktop/hap/entry/hvigorfile.ts
    Resources/harbor-desktop/hap/entry/obfuscation-rules.txt
    Resources/harbor-desktop/hap/entry/oh-package.json5
    Resources/harbor-desktop/hap/entry/src/main/cpp/systemd_bridge.c
    Resources/harbor-desktop/hap/entry/src/main/cpp/types/libsystemd_bridge/index.d.ts
    Resources/harbor-desktop/hap/entry/src/main/cpp/types/libsystemd_bridge/oh-package.json5
    Resources/harbor-desktop/hap/entry/src/main/ets/daemon/DaemonController.ets
    Resources/harbor-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets
    Resources/harbor-desktop/hap/entry/src/main/ets/i18n/Locale.ets
    Resources/harbor-desktop/hap/entry/src/main/ets/pages/Index.ets
    Resources/harbor-desktop/hap/entry/src/main/ets/statusbar/StatusBarAbility.ets
    Resources/harbor-desktop/hap/entry/src/main/ets/statusbar/StatusBarPage.ets
    Resources/harbor-desktop/hap/entry/src/main/module.json5
    Resources/harbor-desktop/hap/entry/src/main/resources/base/element/color.json
    Resources/harbor-desktop/hap/entry/src/main/resources/base/element/string.json
    Resources/harbor-desktop/hap/entry/src/main/resources/en_US/element/string.json
    Resources/harbor-desktop/hap/entry/src/main/resources/zh_CN/element/string.json
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/background.png
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/foreground.png
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/layered_image.json
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/startIcon.png
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/tray_black.png
    Resources/harbor-desktop/hap/entry/src/main/resources/base/media/tray_white.png
    Resources/harbor-desktop/hap/entry/src/main/resources/base/profile/main_pages.json
    Resources/harbor-desktop/hap/hvigor/hvigor-config.json5
    Resources/harbor-desktop/hap/hvigorfile.ts
    Resources/harbor-desktop/hap/oh-package.json5
  ].freeze

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"tap-resources"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/file
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    runtime_bin = formula_opt_bin("ohos-systemd")/"ohos-systemd"
    odie "harbor-desktop: missing ohos-systemd runtime binary" unless runtime_bin.executable?

    # Build the resident HAP: pure ArkTS UI/tray/keep-alive plus a tiny NAPI
    # bridge that starts the bundled Rust systemd-userd runtime inside the
    # HAP's own cgroup. ohos-systemd is only a build-time dependency; the
    # binary is embedded so no runtime Homebrew ohos-systemd install is needed.
    hap_dir = buildpath/"hap"
    cp_r staged/"Resources/harbor-desktop/hap", hap_dir
    rawfile_dir = hap_dir/"entry/src/main/resources/rawfile"
    rawfile_dir.mkpath
    cp runtime_bin, rawfile_dir/"ohos-systemd.bin"
    chmod 0755, rawfile_dir/"ohos-systemd.bin"
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +2 for Developer ID sideload .app installs so they can replace
    # debug ACL HAPs of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 4
    inreplace hap_dir/"AppScope/app.json5", /"versionCode":\s*\d+/,
              "\"versionCode\": #{version_code}"
    inreplace hap_dir/"AppScope/app.json5", /"versionName":\s*"[^"]+"/,
              "\"versionName\": \"#{version}\""

    ndk = formula_opt_prefix("ohos-sdk")/"native"
    llvm = ndk/"llvm/bin"
    sysroot = ndk/"sysroot"
    libs = hap_dir/"entry/libs/arm64-v8a"
    libs.mkpath
    system llvm/"clang", "--target=aarch64-unknown-linux-ohos", "--sysroot=#{sysroot}",
           "-fPIC", "-shared", "-O2",
           "-I#{sysroot}/usr/include/napi", "-I#{sysroot}/usr/include",
           hap_dir/"entry/src/main/cpp/systemd_bridge.c",
           "-L#{sysroot}/usr/lib/aarch64-linux-ohos", "-lace_napi.z", "-Wl,-z,global",
           "-o", libs/"libsystemd_bridge.so"

    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["LD_LIBRARY_PATH"] = "#{clt}/lib:#{clang_lib}"
    # On HarmonyOS the host es2abc needs the shim HiLogPrint from ohos-hap-clt.
    host_hilog = formula_opt_prefix("ohos-hap-clt")/"libexec/host-libs/libhilog.so"
    ENV["LD_PRELOAD"] = host_hilog.to_s if host_hilog.file?
    ENV.delete("NODE_OPTIONS")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    cd hap_dir do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    built_hap = hap_dir/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    odie "harbor-desktop: HAP build did not produce #{built_hap}" unless built_hap.file?
    libexec.install built_hap => "harbor-desktop-unsigned.hap"
    hap = libexec/"harbor-desktop-unsigned.hap"

    # The base HAP only asks for normal permissions. The ACL variant adds the
    # two system_basic permissions needed to host host-side binaries/files.
    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "harbor-desktop: HAP versionName does not match formula"
    end
    requested = module_json.fetch("module").fetch("requestPermissions")
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    # The base HAP declares ACCESS_USER_FULL_DISK for Developer ID sideload
    # installs, where READ_WRITE_USER_FILE is unavailable. Drop it from the ACL
    # overlay used by debug profiles, which keep READ_WRITE_USER_FILE.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    (pkgshare/"ohos").mkpath
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/harbor-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/harbor-desktop-unsigned.hap",
        "sha256"       => Digest::SHA256.file(hap).hexdigest,
        "api"          => 12,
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
          "acl"   => {
            "module_overlay" => "module-acl.json",
            "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
          },
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Deploy the resident background/tray HAP (keeps systemd-userd alive
      outside HiShell and starts enabled units on launch):
        ohos-app install harbor-desktop --ensure-acl
      To move an already-running shell-hosted daemon into the HAP, run:
        systemctl --user migrate-hap

      On first launch of a Developer ID .app, allow full-disk file access for
      Harbor in System Settings; Harbor then starts normally.
    EOS
  end

  test do
    hap = libexec/"harbor-desktop-unsigned.hap"
    assert_path_exists hap
    listing = Utils.safe_popen_read("unzip", "-l", hap)
    assert_match "module.json", listing
    assert_match "libs/arm64-v8a/libsystemd_bridge.so", listing
    assert_match "resources/rawfile/ohos-systemd.bin", listing
    assert_match "ets/modules.abc", listing

    system "unzip", "-q", "-o", hap, "resources/rawfile/ohos-systemd.bin", "-d", testpath
    runtime = testpath/"resources/rawfile/ohos-systemd.bin"
    chmod 0755, runtime
    assert_match "ohos-systemd 0.1.0", shell_output("#{runtime} --version")

    module_json = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    module_data = module_json.fetch("module")
    assert_equal "com.social4hyq.harbor", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    permissions = module_data.fetch("requestPermissions").map { |permission| permission["name"] }
    assert_includes permissions, "ohos.permission.INTERNET"
    assert_includes permissions, "ohos.permission.KEEP_BACKGROUND_RUNNING"
    assert_includes permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes permissions, "ohos.permission.READ_WRITE_USER_FILE"
    assert_includes permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    full_disk_permission = module_data.fetch("requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    ability = module_data.fetch("abilities").find { |item| item["name"] == "EntryAbility" }
    assert_includes ability.fetch("backgroundModes"), "taskKeeping"
    extension = module_data.fetch("extensionAbilities").find { |item| item["name"] == "StatusBarAbility" }
    assert_equal "statusBarView", extension.fetch("type")

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/harbor-desktop", descriptor["id"]
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.harbor", descriptor.dig("artifact", "bundle_id")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "acl", descriptor.dig("variants", "default")
    overlay = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = overlay.fetch("module").fetch("requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal 1004, descriptor.dig("artifact", "version_code")

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/harbor-desktop/app-package.json").read)
    assert_equal "libexec/harbor-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.INTERNET
      ohos.permission.KEEP_BACKGROUND_RUNNING
    ], package_spec.fetch("sideload_permissions").sort
    ability_source = (tap_root/"Resources/harbor-desktop/hap/entry/src/main/ets/entryability/EntryAbility.ets").read
    assert_match "AUTO_STARTUP", ability_source
    assert_match "startBackgroundRunning", ability_source
    assert_match "addToStatusBar", ability_source
    assert_match "windowStageClose", ability_source
    refute_match "hideRequested && this.trayRegistered", ability_source
    assert_match "updateStatusBarMenu", ability_source
    assert_match "subMenu", ability_source
    assert_match "启动已启用服务", ability_source
    assert_match "autoStartupManager", ability_source
    assert_match "getAutoStartupStatusForSelf", ability_source
    assert_match "application_settings", ability_source
    assert_match "open-autostart", ability_source
    assert_match "scheduleTrayMenuRefresh", ability_source
    assert_match "harborAutoStartupState", ability_source
    assert_match "menuCode: code", ability_source
    assert_match "harborDaemonError", ability_source
    assert_match "ensureBundledRuntime", ability_source
    assert_match "restoreWindowRect", ability_source
    assert_match "want.parameters['hide'] !== false", ability_source
    assert_match "DEFAULT_WINDOW_WIDTH", ability_source
    assert_match "densityPixels", ability_source
    assert_match "isWindowShowing", ability_source
    assert_match "setWindowDecorVisible(false)", ability_source
    assert_match "harborWindowAction", ability_source
    assert_match "win.recover()", ability_source
    assert_match "windowRectChange", ability_source
    assert_match "checkUnitFailures", ability_source
    assert_match "publishServiceFailure", ability_source
    assert_match "getRawFileContentSync", ability_source
    assert_match "installRuntime", ability_source
    assert_match "keepAliveStarting", ability_source
    assert_match "loadContent OK", ability_source
    assert_match "hasWeakSandboxAccess", ability_source
    assert_match "harborPermissionGranted", ability_source
    assert_match "harborPermissionActivated", ability_source
    assert_match "ACCESS_USER_FULL_DISK", ability_source
    assert_match "restartApp", ability_source
    daemon_source = (tap_root/"Resources/harbor-desktop/hap/entry/src/main/ets/daemon/DaemonController.ets").read
    assert_match "errorText", daemon_source
    assert_match "lastError", daemon_source
    assert_match "OHOS_SYSTEMD_OWNER", daemon_source
    assert_match "--autostart", daemon_source
    assert_match "listUnits", daemon_source
    assert_match "readLogTail", daemon_source
    assert_match "readUnitFile", daemon_source
    assert_match "readManagerEnvironmentInfo", daemon_source
    assert_match "clearUnitLog", daemon_source
    assert_match "uptime_seconds", daemon_source
    assert_match "memory_bytes", daemon_source
    assert_match "after", daemon_source
    assert_match "requires", daemon_source
    assert_match "saveEnvironmentFile", daemon_source
    assert_match "saveUnitFile", daemon_source
    assert_match "createUnitFile", daemon_source
    assert_match "deleteUnitFile", daemon_source
    assert_match "template?: boolean", daemon_source
    assert_match "timer_next_seconds", daemon_source
    assert_match "unitStatus", daemon_source
    assert_match "isUnitEditable", daemon_source
    assert_match "listEnvironmentFiles", daemon_source
    assert_match "setRuntimePath", daemon_source
    bridge_source = (tap_root/"Resources/harbor-desktop/hap/entry/src/main/cpp/systemd_bridge.c").read
    assert_match "runCapture", bridge_source
    assert_match "installRuntime", bridge_source
    assert_match "writeTextFile", bridge_source
    assert_match "errno != ESRCH", bridge_source
    index_source = (tap_root/"Resources/harbor-desktop/hap/entry/src/main/ets/pages/Index.ets").read
    assert_match "启动已启用服务", index_source
    assert_match "实时日志", index_source
    assert_match "搜索服务名称", index_source
    assert_match "harborAutoStartupState", index_source
    assert_match "开机自启未开启", index_source
    assert_match "application_settings", index_source
    assert_match "pollDaemonStartup", index_source
    assert_match "正在启动守护进程", index_source
    assert_match "harborDaemonError", index_source
    assert_match "守护进程启动失败", index_source
    assert_match "logExpanded", index_source
    assert_match "copyOption", index_source
    assert_match "expandedLogPane", index_source
    assert_match "unitViewerOpen", index_source
    assert_match "envViewerOpen", index_source
    assert_match "logFontSize", index_source
    assert_match "clearCurrentLog", index_source
    assert_match "uptimeText", index_source
    assert_match "memoryText", index_source
    assert_match "dependencyText", index_source
    assert_match "logLevelFilter", index_source
    assert_match "logLevelChip", index_source
    assert_match "查看异常", index_source
    assert_match "historyOpen", index_source
    assert_match "recordHistory", index_source
    assert_match "dependencyGraphText", index_source
    assert_match "dependencyGraphPane", index_source
    assert_match "logLineColor", index_source
    assert_match "logCollapsed", index_source
    assert_match "saveLogPrefs", index_source
    assert_match "isTemplateUnit", index_source
    assert_match "runTemplateInstance", index_source
    assert_match "isTimerUnit", index_source
    assert_match "timerNextText", index_source
    assert_match "unitSourceLabel", index_source
    assert_match "countReadOnly", index_source
    assert_match "domainCount", index_source
    assert_match "onPageShow", index_source
    assert_match "detailPane()", index_source
    assert_match "actionButtonRealAction", index_source
    assert_match "themeMode", index_source
    assert_match "setThemeMode", index_source
    assert_match "darkColor", index_source
    assert_match "harbor_theme", index_source
    assert_match "detailTab", index_source
    assert_match "配置与依赖", index_source
    assert_match "logToolbarCompact", index_source
    assert_match "logLevelColor", index_source
    assert_match "serviceRowKey", index_source
    assert_match "themeModeLabel", index_source
    assert_match "pendingEnabledCount", index_source
    assert_match "startEnabledButtonLabel", index_source
    assert_match "startingEnabled", index_source
    assert_match "envEditorName", index_source
    assert_match "saveEnvFile", index_source
    assert_match "unitEditorContent", index_source
    assert_match "saveCurrentUnit", index_source
    assert_match "newUnitOpen", index_source
    assert_match "createNewUnit", index_source
    assert_match "unitDeleteConfirm", index_source
    assert_match "deleteCurrentUnit", index_source
    assert_match "topMenuStrip", index_source
    assert_match "winCtrlButton", index_source
    assert_match "commandPalettePane", index_source
    assert_match "handlePaletteInputKey", index_source
    assert_match "togglePin", index_source
    assert_match "restartFailedUnits", index_source
    assert_match "cliCommand", index_source
    assert_match "timerTargetRow", index_source
    assert_match "actionBusy", index_source
    assert_match "extractUnitFailureHint", index_source
    assert_match "openStatusDetail", index_source
    assert_match "actionNoticeBanner", index_source
    assert_match "statusDetailPane", index_source
    refute_match ".animation(", index_source
    refute_match "animateTo(", index_source
    refute_match "curves.springMotion", index_source
    assert_match "inspectorPane", index_source
    assert_match "consoleDrawer", index_source
    refute_match "appContext.setColorMode", index_source
    assert_match "hasWeakSandboxAccess", index_source
    assert_match "harborPermissionGranted", index_source
    assert_match "harborPermissionActivated", index_source
    assert_match "detailMoreMenu", index_source
    assert_match "logMoreMenu", index_source
    assert_match "openPermissionOnSetting", index_source
    assert_match "ACCESS_USER_FULL_DISK", index_source
    assert_match "OHOS_SYSTEMD_CHILD_RUNTIME_DIR", daemon_source
    assert_match "diagnoseFailure", daemon_source
    assert_match "saveOverrideFile", daemon_source
    assert_match "resetFailed", daemon_source
    assert_match "diagnosisCard", index_source
    assert_match "Drop-in 覆写配置", index_source
    assert_match "表单向导", index_source
    assert_match "overflowMenu", index_source
    assert_match "harborSystemZh", index_source
    assert_match "harborLanguageMode", index_source
    assert_match "cycleLanguageMode", index_source
  end
end
