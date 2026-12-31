class BrunoDesktop < Formula
  desc "Bruno API client desktop shell for OpenHarmony/HarmonyOS PC"
  homepage "https://www.usebruno.com/"
  url "https://github.com/usebruno/bruno/archive/refs/tags/v4.4.0.tar.gz"
  sha256 "886aa85000119b6c204ed93c5416b1272491dc7b1acd46466db24ce82163eb13"
  # Tap-authored shell scripts and MIT-licensed Bruno on the CPF-Electron
  # runtime (mixed MIT/BSD/LGPL).
  license :cannot_represent
  revision 23

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/bruno-desktop-v4.4.0-r33"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "56b0d807dda4c78081018cbf0a02bed770231aeded1a97de0eec1aa92589ccbc"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/bruno-desktop/app-package.json
    Resources/_shared/hap-app/enable-cookie-encryption.py
    Resources/bruno-desktop/app/bruno-bootstrap.cjs
    Resources/bruno-desktop/assets/icon.png
    Resources/bruno-desktop/ohos/EntryAbility.ets
    Resources/bruno-desktop/ohos/PermissionGuide.ets
    Resources/bruno-desktop/support/stage-vendor.py
    Resources/bruno-desktop/tests/bruno-bootstrap.test.cjs
    Resources/bruno-desktop/tests/sideload.test.cjs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/bruno-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    ENV.delete("NODE_OPTIONS")
    system "npm", "ci", "--legacy-peer-deps", "--ignore-scripts"

    # On OpenHarmony Node (`process.platform === "openharmony"`), @rspack/binding
    # has no prebuilt native addon; fall back to its official wasm32-wasi
    # binding scoped to the build directory so uvwasi_init succeeds.
    unless quiet_system("node", "-e", "require('@rspack/binding')")
      system "npm", "install", *std_npm_args(prefix: false), "--no-save", "--force",
             "@rspack/binding-wasm32-wasi@1.7.12"
      wasi_dir = buildpath/"node_modules/@rspack/binding-wasm32-wasi"
      %w[rspack.wasi.cjs wasi-worker.mjs].each do |file|
        target = wasi_dir/file
        content = target.read
        content.gsub!("__nodePath.parse(process.cwd()).root", buildpath.to_s.inspect)
        content.gsub!("parse(process.cwd()).root", buildpath.to_s.inspect)
        target.atomic_write(content)
      end
    end

    %w[
      build:graphql-docs
      build:bruno-query
      build:bruno-common
      build:bruno-converters
      build:bruno-requests
      build:schema-types
      build:bruno-filestore
      build:bruno-io
      build:bruno-sqlite
    ].each do |script|
      system "npm", "run", script
    end
    system "npm", "run", "sandbox:bundle-libraries", "--workspace=packages/bruno-js"
    system "npm", "run", "build:web"

    ohos_shell = buildpath/"ohos-shell"
    ohos_shell.mkpath
    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", ohos_shell
    system "tar", "-xzf", ohos_shell/"libelectron_144.tar.gz", "-C", ohos_shell
    shell = ohos_shell/"libelectron/ohos_hap"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.bruno"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace debug ACL HAPs and prior sideload builds of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'

    # The base HAP declares the Developer ID sideload sandbox permissions:
    # Bruno runs under the weak sandbox, where it reads and writes the host
    # home and execs host binaries. The ACL variant adds debug-profile
    # READ_WRITE_USER_FILE access and drops the manual full-disk permission.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "Bruno"
        end
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end
    shell.glob("web_engine/src/main/resources/*/element/string.json").each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      unless entries.any? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "Bruno 需要访问本机用户目录以读写本地配置并运行",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end
    %w[app_icon.png icon.png].each do |name|
      cp res/"assets/icon.png", shell/"AppScope/resources/base/media"/name
    end

    # Guide a Developer ID sideload install to grant full-disk file access
    # before Electron starts; debug ACL HAPs start directly.
    cp res/"ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    cp res/"ohos/PermissionGuide.ets",
       shell/"electron/src/main/ets/pages/PermissionGuide.ets"
    pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    pages = JSON.parse(pages_file.read)
    unless pages.fetch("src").include?("pages/PermissionGuide")
      pages.fetch("src") << "pages/PermissionGuide"
    end
    rm pages_file
    pages_file.write JSON.pretty_generate(pages) + "\n"

    # Bruno has no tray and its own BrowserWindow "close" handler already runs
    # the unsaved-drafts quit flow (or clean exit cleanup). Do not intercept
    # windowStageClose to hide the window: that bypasses the modal and strands
    # the app in the background with no status bar icon.

    resfile_resources = shell/"web_engine/src/main/resources/resfile/resources"
    app = resfile_resources/"app"
    rm_r app if app.exist?
    app.mkpath
    cp res/"app/bruno-bootstrap.cjs", app/"bruno-bootstrap.cjs"
    (app/"package.json").write JSON.generate(
      "name"        => "bruno-desktop",
      "productName" => "Bruno",
      "version"     => version.to_s,
      "main"        => "bruno-bootstrap.cjs",
    )
    system formula_opt_bin("python@3.15")/"python3.15",
           res/"support/stage-vendor.py", buildpath.to_s, resfile_resources.to_s, version.to_s

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"ohos-clt"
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
    system "python3", tap_root/"Resources/_shared/hap-app/enable-cookie-encryption.py", shell_hap, encrypted_hap

    libexec.install encrypted_hap => "bruno-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v4/embed-unified-chrome.py").to_s,
           (libexec/"bruno-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "bruno-desktop"
    pkgshare.mkpath

    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover. READ_PASTEBOARD is
    # user_grant and needs a reason string in module.json5, which would fail
    # the build, so it goes into the overlay only.
    shell_module = JSON.parse(
      Utils.safe_popen_read("unzip", "-p", libexec/"bruno-desktop-unsigned.hap", "module.json"),
    )
    requested = shell_module.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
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

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install bruno-desktop --ensure-acl

      On first launch of a Developer ID .app, allow full-disk file access in
      System Settings; Bruno then starts normally.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"bruno-app"

    hap = libexec/"bruno-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v4"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s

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
    assert_operator descriptor.dig("artifact", "version_code"), :>, 40_004_001
    permissions = module_json.dig("module", "requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 permissions.map { |item| item.fetch("name") }.sort
    full_disk_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |item| item.fetch("name") }
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.READ_PASTEBOARD
                    ohos.permission.READ_WRITE_USER_FILE], acl_permissions.sort
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    # READ_PASTEBOARD is user_grant; the ACL variant carries it because a
    # reason string in module.json5 would fail the build.
    assert_includes acl_permissions, "ohos.permission.READ_PASTEBOARD"
    assert_equal module_json.fetch("module").except("requestPermissions"),
                 acl.fetch("module").except("requestPermissions")
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "brunoPermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    system "unzip", "-tq", hap

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/bruno-desktop/app-package.json").read)
    assert_equal "libexec/bruno-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET],
                 package_spec.fetch("sideload_permissions").sort
    listing = shell_output("unzip -Z1 #{hap}")
    assert_includes listing, "resources/resfile/resources/app/bruno-bootstrap.cjs"
    assert_includes listing, "resources/resfile/resources/vendor/src/index.js"
    assert_includes listing, "resources/resfile/resources/vendor/web/index.html"
    assert_includes listing, "resources/resfile/resources/data/sample-collection.json"
    refute_match(/\.node(?:\s|$)|\.deb(?:\s|$)|import-local\.py/, listing)

    system "node", "--test", tap_root/"Resources/bruno-desktop/tests/bruno-bootstrap.test.cjs"
    system "node", "--test", tap_root/"Resources/bruno-desktop/tests/sideload.test.cjs"
  end
end
