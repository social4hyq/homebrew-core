class AntigravityDesktop < Formula
  desc "Hybrora AGY compatibility shell for user-imported Antigravity"
  homepage "https://antigravity.google/download"
  url "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.43.1-4643048328658944/linux-arm/Antigravity.tar.gz",
      using: :nounzip
  sha256 "78a736776174209c47cc000b524e0adf69bf3eb577178630a58adcfc170bd311"
  license :cannot_represent # Google Terms of Service; closed-source prebuilt desktop app

  revision 5
  livecheck do
    url :homepage
    regex(%r{antigravity-hub/(\d+(?:\.\d+)+)-\d+/linux-arm/}i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/antigravity-desktop-v2.43.1-r6"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "b8be7e0272b44b12d86df0d741460fd85b502c9580607e1bf70b07cc7af0b584"
  end

  depends_on "glibc" => :build
  depends_on "gnu-tar" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk" => :build
  depends_on "ohos-selfsign" => :build
  depends_on "patchelf" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "node"

  VERSION_PINS = %w[
    Resources/antigravity-desktop/support/vendor.json
  ].freeze

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  RESOURCE_FILES = %w[
    Resources/antigravity-desktop/app-package.json
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/_shared/embed-hap-files.py
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/_shared/hybrora-import/import-preload.cjs
    Resources/_shared/hybrora-import/import.css
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/_shared/system-theme/system-theme.cjs
    Resources/_shared/system-theme/system-theme.test.cjs
    Resources/antigravity-desktop/README.md
    Resources/antigravity-desktop/app/antigravity-bootstrap.cjs
    Resources/antigravity-desktop/app/import-renderer.js
    Resources/antigravity-desktop/app/oauth-opener.cjs
    Resources/antigravity-desktop/app/sideload-waiting.html
    Resources/antigravity-desktop/app/system-proxy.cjs
    Resources/antigravity-desktop/assets/icon.png
    Resources/antigravity-desktop/ohos/EntryAbility.ets
    Resources/antigravity-desktop/ohos/PermissionGuide.ets
    Resources/antigravity-desktop/personalize/prepare.cjs
    Resources/antigravity-desktop/personalize/xdg-open
    Resources/antigravity-desktop/support/agy-compat.c
    Resources/antigravity-desktop/support/import-local.cjs
    Resources/antigravity-desktop/support/vendor.json
    Resources/antigravity-desktop/tests/oauth-opener.test.cjs
    Resources/antigravity-desktop/tests/system-proxy.test.cjs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    compat_so = buildpath/"libagy_compat.so"
    system formula_opt_bin("ohos-sdk")/"clang", "--target=aarch64-linux-gnu", "-nostdlib",
           "-fno-builtin", "-fno-stack-protector", "-fPIC", "-shared",
           "-Wl,-soname,libagy_compat.so", "-o", compat_so.to_s,
           (tap_root/"Resources/antigravity-desktop/support/agy-compat.c").to_s
    glibc_files = %w[ld-linux-aarch64.so.1 libc.so.6 libm.so.6 libpthread.so.0
                     libdl.so.2 librt.so.1 libresolv.so.2 libnss_files.so.2 libnss_dns.so.2]

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/system-theme/electron-system-theme.patch"
    cp tap_root/"Resources/antigravity-desktop/ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    cp tap_root/"Resources/antigravity-desktop/ohos/PermissionGuide.ets",
       shell/"electron/src/main/ets/pages/PermissionGuide.ets"
    main_pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    main_pages = JSON.parse(main_pages_file.read)
    main_pages.fetch("src") << "pages/PermissionGuide" unless
      main_pages.fetch("src").include?("pages/PermissionGuide")
    rm main_pages_file
    main_pages_file.write JSON.pretty_generate(main_pages) + "\n"

    inreplace shell/"AppScope/app.json5", '"com.huawei.ohos_electron"', '"com.social4hyq.hybrora.agy"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +6 so Developer ID sideload .app installs supersede earlier
    # builds of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 6
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""

    module_file = shell/"electron/src/main/module.json5"
    %w[claude link].each do |scheme|
      inreplace module_file, "\"scheme\": \"#{scheme}\"", '"scheme": "antigravity"' \
                 if module_file.read.include?(scheme)
    end
    unless module_file.read.include?('"antigravity"')
      inreplace module_file, '"scheme": "electron"',
                 "\"scheme\": \"electron\",\n              {\"scheme\": \"antigravity\"}"
    end

    # Base HAP permissions serve Developer ID sideload .app installs, which
    # cannot use debug-profile READ_WRITE_USER_FILE ACLs. Debug ACL installs
    # get READ_WRITE_USER_FILE through the module overlay generated below.
    shell_permissions = <<~JSON5.chomp
      "requestPermissions": [
        { "name": "ohos.permission.INTERNET" },
        { "name": "ohos.permission.GET_NETWORK_INFO" },
        { "name": "ohos.permission.CUSTOM_SANDBOX" },
        {
          "name": "ohos.permission.ACCESS_USER_FULL_DISK",
          "reason": "$string:reason_full_disk",
          "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" }
        }
      ],
    JSON5
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              shell_permissions

    proxy_ets = <<~ETS
      import connection from '@ohos.net.connection';

      let antigravityProxyResult: string = '';
      let readingAntigravityProxy: boolean = false;

      function readAntigravityProxy(): string {
        if (!readingAntigravityProxy) {
          readingAntigravityProxy = true;
          connection.getDefaultHttpProxy().then((proxy) => {
            antigravityProxyResult = proxy?.host ? JSON.stringify(proxy) : 'null';
          }).catch(() => { antigravityProxyResult = 'null'; });
        }
        return antigravityProxyResult;
      }

    ETS
    ets_bind = shell/"web_engine/src/main/ets/jsbindings/EtsBridgeAdapterBind.ets"
    ets_import = "import lazy { EtsBridgeAdapter } from '../adapter/EtsBridgeAdapter';\n"
    inreplace ets_bind, ets_import, ets_import + proxy_ets
    proxy_binding = '    JsBindingUtils.bindFunction("EtsBridge.ReadAntigravityProxy", readAntigravityProxy);'
    inreplace ets_bind, "  static bind() {\n", "  static bind() {\n#{proxy_binding}\n"

    # Locale overrides would otherwise keep the Electron launcher label.
    string_files = shell.glob("AppScope/resources/*/element/string.json") +
                   shell.glob("electron/src/main/resources/*/element/string.json") +
                   shell.glob("web_engine/src/main/resources/*/element/string.json")
    string_files.each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "Hybrora AGY"
        when "reason_full_disk"
          entry["value"] = "Hybrora AGY 需要访问本机用户目录以启动引擎并读取项目"
        end
      end
      if file.to_s.include?("/web_engine/") &&
         strings.fetch("string").none? { |entry| entry["name"] == "reason_full_disk" }
        strings.fetch("string") << {
          "name"  => "reason_full_disk",
          "value" => "Hybrora AGY 需要访问本机用户目录以启动引擎并读取项目",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end
    %w[app_icon.png icon.png].each do |name|
      cp tap_root/"Resources/antigravity-desktop/assets/icon.png",
         shell/"AppScope/resources/base/media"/name
    end

    # Only the host payload is packaged into the HAP; the vendor archive is not
    # bundled.
    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    RESOURCE_FILES.grep(%r{/app/}).each { |file| cp tap_root/file, app }
    cp tap_root/"Resources/antigravity-desktop/support/import-local.cjs", app/"import-local.cjs"
    cp tap_root/"Resources/antigravity-desktop/support/vendor.json", app/"engine-pin.json"
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", app
    cp tap_root/"Resources/_shared/hybrora-import/import.css", app
    cp tap_root/"Resources/_shared/hybrora-import/import-preload.cjs", app
    (app/"package.json").write JSON.generate("name" => "hybrora-agy-shell", "productName" => "Hybrora AGY",
                                            "version" => version.to_s, "main" => "antigravity-bootstrap.cjs") + "\n"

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

    system "patch", "--fuzz=0", "-p1", "-d", shell.to_s,
           "-i", (tap_root/"Resources/_shared/unified-chrome/unified-titlebar.patch").to_s

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    shell_hap = shell/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    encrypted_hap = buildpath/"electron-default-cookie-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/hap-app/enable-cookie-encryption.py",
           shell_hap, encrypted_hap

    # Embed the ELF tools and glibc runtime so imports never depend on the
    # Homebrew prefix on the device.
    glibc_lib = formula_opt_prefix("glibc")/"lib"
    embed_spec = buildpath/"agy-embed.json"
    embed_spec.write JSON.pretty_generate(
      "files" => [
        { "source" => (formula_opt_bin("patchelf")/"patchelf").to_s,
          "target" => "libs/arm64-v8a/patchelf.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => (formula_opt_bin("ohos-selfsign")/"selfsign").to_s,
          "target" => "libs/arm64-v8a/selfsign.bin", "mode" => 0755,
          "stored" => true, "executable" => true },
        { "source" => compat_so.to_s,
          "target" => "libs/arm64-v8a/libagy_compat.so", "mode" => 0644 },
      ] + glibc_files.map { |name|
        { "source" => (glibc_lib/name).to_s,
          "target" => "libs/arm64-v8a/#{name}", "mode" => 0644 }
      },
    )
    embedded_hap = buildpath/"antigravity-desktop-embedded-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/embed-hap-files.py",
           encrypted_hap, embedded_hap, "--spec", embed_spec

    hap = libexec/"antigravity-desktop-unsigned.hap"
    libexec.install embedded_hap => "antigravity-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v5/embed-unified-chrome.py").to_s,
           (libexec/"antigravity-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "antigravity-desktop"

    support = pkgshare/"ohos/support"
    support.mkpath
    %w[import-local.cjs vendor.json].each do |file|
      cp tap_root/"Resources/antigravity-desktop/support"/file, support/file
    end
    support_tools = support/"tools"
    support_tools.mkpath
    cp formula_opt_bin("patchelf")/"patchelf", support_tools/"patchelf.bin"
    cp formula_opt_bin("ohos-selfsign")/"selfsign", support_tools/"selfsign.bin"
    cp compat_so, support_tools/"libagy_compat.so"
    chmod 0755, support_tools/"patchelf.bin"
    chmod 0755, support_tools/"selfsign.bin"
    chmod 0644, support_tools/"libagy_compat.so"
    glibc_files.each { |name| cp glibc_lib/name, support_tools/name }
    (bin/"antigravity-desktop-import").write <<~SH
      #!/bin/sh
      exec "#{formula_opt_bin("node")}/node" "#{opt_pkgshare}/ohos/support/import-local.cjs" --tools-dir "#{opt_pkgshare}/ohos/support/tools" "$@"
    SH
    chmod 0755, bin/"antigravity-desktop-import"

    module_json = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", hap, "module.json"),
    )
    requested = module_json.fetch("module").fetch("requestPermissions")
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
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
      "signing_profile" => "hybrora-agy",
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
      "migration"       => {
        "mode"                 => "guided",
        "legacy_bundle_ids"    => ["com.social4hyq.antigravity", "com.social4hyq.hybrora.a4",
                                   "com.social4hyq.hybrora.foragy"],
        "preserve_legacy_data" => true,
        "reimport_vendor"      => true,
      },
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

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install antigravity-desktop --ensure-acl

      On first launch of a sideloaded Developer ID .app, allow full-disk file
      access in System Settings, then return to Hybrora AGY.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"antigravity-app"

    vendor = JSON.parse((pkgshare/"ohos/support/vendor.json").read)
    assert_equal version.to_s, vendor.fetch("version")
    assert_equal stable.url, vendor.fetch("url")
    assert_equal stable.checksum, vendor.fetch("sha256")

    assert_path_exists bin/"antigravity-desktop-import"
    assert_path_exists pkgshare/"ohos/personalize/xdg-open"
    assert_path_exists pkgshare/"ohos/support/import-local.cjs"
    assert_path_exists pkgshare/"ohos/support/tools/selfsign.bin"
    assert_path_exists pkgshare/"ohos/support/tools/ld-linux-aarch64.so.1"
    assert_path_exists pkgshare/"ohos/support/tools/libagy_compat.so"
    refute_path_exists libexec/"engine"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/antigravity-desktop", descriptor["id"]
    assert_equal "hybrora-agy", descriptor["signing_profile"]
    hap = libexec/"antigravity-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v5"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.hybrora.agy", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "guided", descriptor.dig("migration", "mode")
    assert_equal ["com.social4hyq.antigravity", "com.social4hyq.hybrora.a4",
                  "com.social4hyq.hybrora.foragy"],
                 descriptor.dig("migration", "legacy_bundle_ids")
    assert_equal true, descriptor.dig("migration", "preserve_legacy_data")
    assert_equal true, descriptor.dig("migration", "reimport_vendor")

    listing = shell_output("unzip -Z1 #{hap}")
    assert_includes listing, "resources/resfile/resources/app/antigravity-bootstrap.cjs"
    assert_includes listing, "resources/resfile/resources/app/import-local.cjs"
    assert_includes listing, "resources/resfile/resources/app/oauth-opener.cjs"
    assert_includes listing, "resources/resfile/resources/app/system-proxy.cjs"
    assert_includes listing, "resources/resfile/resources/app/system-theme.cjs"
    assert_includes listing, "libs/arm64-v8a/patchelf.bin"
    assert_includes listing, "libs/arm64-v8a/selfsign.bin"
    assert_includes listing, "libs/arm64-v8a/libagy_compat.so"
    assert_includes listing, "libs/arm64-v8a/ld-linux-aarch64.so.1"
    assert_includes listing, "libs/arm64-v8a/libc.so.6"
    refute_match(/import-local\.py/, listing)
    app_files = %w[
      antigravity-bootstrap.cjs
      import-local.cjs
      oauth-opener.cjs
      quit-confirmation.cjs
      system-proxy.cjs
      system-theme.cjs
    ]
    system "unzip", "-q", hap, *app_files.map { |name| "resources/resfile/resources/app/#{name}" }
    app = testpath/"resources/resfile/resources/app"
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    cp tap_root/"Resources/antigravity-desktop/tests/system-proxy.test.cjs", app
    system formula_opt_bin("node")/"node", "--test", app/"system-proxy.test.cjs"
    cp tap_root/"Resources/antigravity-desktop/tests/oauth-opener.test.cjs", app
    system formula_opt_bin("node")/"node", "--test", app/"oauth-opener.test.cjs"
    cp tap_root/"Resources/_shared/system-theme/system-theme.test.cjs", app
    system formula_opt_bin("node")/"node", "--test", app/"system-theme.test.cjs"
    system formula_opt_bin("node")/"node", "--check",
           tap_root/"Resources/antigravity-desktop/support/import-local.cjs"
    assert_includes (app/"antigravity-bootstrap.cjs").read, "shell.openExternal(pin.url)"
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "Hybrora AGY", package["productName"]
    assert_equal version.to_s, package["version"]
    assert_equal "unified-chrome-entry.cjs", package["main"]
    icon = testpath/"hybrora-a4-icon.png"
    icon.write Utils.safe_popen_read("unzip", "-p", hap, "resources/base/media/app_icon.png")
    assert_equal "d5ceeb368e3dd6aff39d690aa184a9aa05fdfffc8036fa018ebc9ac60c4361dc",
                 Digest::SHA256.file(icon).hexdigest
    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal true, module_json.dig("module", "extractNativeLibs")
    executable_paths = module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") }
    assert_includes executable_paths, "libs/arm64-v8a/patchelf.bin"
    assert_includes executable_paths, "libs/arm64-v8a/selfsign.bin"
    assert_equal "com.social4hyq.hybrora.agy", module_json.dig("app", "bundleName")
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 20_042_000

    permissions = module_json.dig("module", "requestPermissions")
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.GET_NETWORK_INFO
      ohos.permission.INTERNET
    ], permissions.map { |permission| permission.fetch("name") }.sort
    full_disk = permissions.find { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    assert_equal "$string:reason_full_disk", full_disk["reason"]
    assert_equal ["EntryAbility"], full_disk.dig("usedScene", "abilities")

    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |permission| permission["name"] }
    assert_includes acl_permissions, "ohos.permission.CUSTOM_SANDBOX"
    assert_includes acl_permissions, "ohos.permission.READ_WRITE_USER_FILE"
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"

    package_spec = JSON.parse((tap_root/"Resources/antigravity-desktop/app-package.json").read)
    assert_equal "libexec/antigravity-desktop-unsigned.hap", package_spec.fetch("base_hap")
    refute package_spec.key?("module_overlay")
    assert_equal %w[
      ohos.permission.ACCESS_USER_FULL_DISK
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.GET_NETWORK_INFO
      ohos.permission.INTERNET
    ], package_spec.fetch("sideload_permissions").sort

    assert_includes listing, "ets/modules.abc"
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc").force_encoding(Encoding::BINARY)
    assert_includes bytecode, "ACCESS_USER_FULL_DISK"
    assert_includes bytecode, "CUSTOM_SANDBOX"
    assert_includes bytecode, "agyPermissionGranted"
    assert_includes bytecode, "openPermissionOnSetting"
    assert_includes bytecode, "selfPermissionStateChange"
    assert_includes bytecode, "windowStageEvent"
    assert_includes bytecode, "PermissionGuide"
  end
end
