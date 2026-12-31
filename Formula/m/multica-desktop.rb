class MulticaDesktop < Formula
  desc "Desktop shell for the Multica AI agent workspace (Electron HAP for OpenHarmony)"
  homepage "https://multica.ai"
  url "https://github.com/multica-ai/multica/archive/refs/tags/v0.18.0.tar.gz"
  sha256 "b13158b76ddd03b42c02d747391cb6c865ded29b01839dd8aaf69f15233b4939"
  license :cannot_represent # Multica License (Apache-2.0 plus additional conditions)

  revision 4
  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/multica-desktop-v0.18.0-r5"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "45d51dc458cb2f99a1faf0eed5b1b8eb892d40b61b2bccfbe206db3bf0a4690b"
  end

  depends_on "gnu-tar" => :build
  depends_on "multica" => :build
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

  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/multica-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/multica-desktop/platform-source/apps/desktop/src/main/ohos-tray.ts
    Resources/multica-desktop/platform-source/libelectron/ohos_hap/electron/src/main/ets/pages/PermissionGuide.ets
    Resources/_shared/hap-app/electron-tray-close.patch
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/_shared/system-theme/system-theme.cjs
    Resources/_shared/system-theme/system-theme.test.cjs
    Resources/_shared/embed-hap-files.py
    Resources/multica-desktop/app-package.json
    Resources/multica-desktop/assets/tray-icon.png
    Resources/multica-desktop/embedded/main.cjs
    Resources/multica-desktop/tests/close-handler.test.cjs
    Resources/multica-desktop/tests/sideload.test.cjs
  ].freeze

  def patch
    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath

    # Normalize CRLF to LF so patches match the template lines consistently.
    %w[
      libelectron/ohos_hap/build-profile.json5
      libelectron/ohos_hap/electron/src/main/ets/entryability/EntryAbility.ets
      libelectron/ohos_hap/electron/src/main/module.json5
      libelectron/ohos_hap/electron/src/main/resources/base/element/string.json
      libelectron/ohos_hap/electron/src/main/resources/base/profile/main_pages.json
      libelectron/ohos_hap/electron/src/main/resources/en_US/element/string.json
      libelectron/ohos_hap/electron/src/main/resources/zh_CN/element/string.json
      libelectron/ohos_hap/web_engine/src/main/module.json5
    ].each do |relative_path|
      path = buildpath/relative_path
      path.binwrite(path.binread.gsub("\r\n", "\n")) if path.exist?
    end

    super

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    upstream_lock_sha = "7a34aa770c26897ede2775e4cc01ea472422f681ee0890d232dbff7666b7c1a9"
    if Digest::SHA256.file(buildpath/"pnpm-lock.yaml").hexdigest != upstream_lock_sha
      odie "upstream lockfile changed; regenerate the OHOS lockfile"
    end

    source_root = tap_root/"Resources/multica-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/multica-desktop/platform-source/}).each do |file|
      source = tap_root/file
      relative = source.relative_path_from(source_root)
      destination = buildpath/relative
      odie "upstream added #{relative}; review the platform source" if destination.exist?
      destination.dirname.mkpath
      cp source, destination
    end
  end

  def install
    tap_root = Pathname(__dir__).parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # The Multica License is Apache-2.0 plus conditions and requires the full
    # license (and NOTICE, if present) to travel with redistributed binaries.
    pkgshare.install "LICENSE" => "MULTICA-LICENSE"
    cp "NOTICE", pkgshare/"MULTICA-NOTICE" if File.exist?("NOTICE")

    shell = buildpath/"libelectron/ohos_hap"

    # Give this app its own bundle name: the vendor template's is shared, so
    # two Electron apps installed from it would displace each other.
    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                           '"bundleName": "com.social4hyq.multica"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    inreplace shell/"electron/src/main/resources/base/profile/shortcuts_config.json",
              '"bundleName": "com.huawei.ohos_electron"',
              '"bundleName": "com.social4hyq.multica"'

    system "patch", "--fuzz=0", "-p1", "-d", shell, "-i",
           tap_root/"Resources/_shared/hap-app/electron-tray-close.patch"
    system "patch", "--fuzz=0", "-p1", "-d", shell, "-i",
           tap_root/"Resources/_shared/system-theme/electron-system-theme.patch"

    ENV["CI"] = "true"
    pnpm = ["npm", "exec", "--yes", "--", "pnpm@10.28.2"]
    system(*pnpm, "install", "--lockfile-only", "--no-frozen-lockfile",
           "--ignore-scripts", "--reporter=append-only")
    # pnpm varies peer suffixes and optional transitive peers across regenerations;
    # the resolved package versions and integrity hashes in packages stay fixed.
    lines = Pathname("pnpm-lock.yaml").readlines
    packages_start = lines.index("packages:\n")
    snapshots_start = lines.index("snapshots:\n")
    odie "pnpm lockfile missing packages or snapshots section" if packages_start.nil? || snapshots_start.nil?
    packages = lines[packages_start...snapshots_start]
               .reject { |line| line.start_with?("    deprecated: ") }.join
    ohos_packages_sha = "df7198ddd230fb22eeeb37343e34446fbe0ea16886c673091dd577ae07663040"
    if Digest::SHA256.hexdigest(packages) != ohos_packages_sha
      odie "OHOS pnpm resolved packages changed"
    end
    system(*pnpm, "install", "--ignore-scripts", "--frozen-lockfile", "--reporter=append-only")
    if OS.ohos?
      # Sign .node bindings so electron-vite can dlopen them on device.
      system(*pnpm, "run", "postinstall")
    end
    cd "apps/desktop" do
      ENV["VITE_API_URL"] = "https://api.multica.ai"
      ENV["VITE_WS_URL"] = "wss://api.multica.ai/ws"
      ENV["VITE_APP_URL"] = "https://multica.ai"
      system "node", "--input-type=module", "-e",
             'import {build} from "electron-vite"; await build({server:{host:"127.0.0.1"}})'
    end

    %w[app_icon.png startIcon.png].each do |name|
      cp buildpath/"apps/desktop/build/icon.png", shell/"AppScope/resources/base/media"/name
    end

    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    cp tap_root/"Resources/multica-desktop/embedded/main.cjs", app
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", app
    rm_r app/"out" if (app/"out").exist?
    cp_r buildpath/"apps/desktop/out", app/"out"
    cp tap_root/"Resources/multica-desktop/assets/tray-icon.png", app/"out/main/tray-icon.png"
    rm_r app/"node_modules" if (app/"node_modules").exist?
    package = JSON.parse((buildpath/"apps/desktop/package.json").read)
    package = package.slice("name", "productName", "version", "description", "main", "private", "type")
    package["main"] = "main.cjs"
    package["dependencies"] = %w[@electron-toolkit/utils electron-updater].to_h do |name|
      dependency = JSON.parse((buildpath/"apps/desktop/node_modules"/name/"package.json").read)
      [name, dependency.fetch("version")]
    end
    rm app/"package.json"
    (app/"package.json").write JSON.generate(package)
    cd app do
      system "npm", "install", *std_npm_args(prefix: false), "--omit=dev"
    end
    system "node", "-e", <<~'JS', app.to_s
      const fs = require("node:fs");
      const path = require("node:path");
      const { createRequire, builtinModules } = require("node:module");
      const root = process.argv[1];
      for (const entry of ["main", "preload"]) {
        const dir = path.join(root, "out", entry);
        for (const name of fs.readdirSync(dir)) {
          if (!name.endsWith(".js")) continue;
          const file = path.join(dir, name);
          const code = fs.readFileSync(file, "utf8");
          const runtime = createRequire(file);
          for (const match of code.matchAll(/require\(["']([^"']+)["']\)/g)) {
            const target = match[1];
            if (target === "electron" || target.startsWith("node:") || builtinModules.includes(target)) continue;
            runtime.resolve(target);
          }
        }
      }
    JS

    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    # The source root is an ES module; pin the CLT subtree back to CommonJS so
    # Node does not treat hvigorw.js as ESM.
    (clt/"package.json").write JSON.generate("type" => "commonjs")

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

    embed_spec = buildpath/"multica-embed.json"
    embed_spec.write JSON.generate("files" => [
      { "source" => (formula_opt_libexec("multica")/"multica-cli").to_s,
        "target" => "libs/arm64-v8a/multica.bin", "mode" => 0755,
        "stored" => true, "executable" => true },
    ])
    embedded_hap = buildpath/"multica-desktop-unsigned.hap"
    system "python3", tap_root/"Resources/_shared/embed-hap-files.py",
           shell/"electron/build/default/outputs/default/electron-default-unsigned.hap", embedded_hap,
           "--spec", embed_spec
    libexec.install embedded_hap
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v4/embed-unified-chrome.py").to_s,
           (libexec/"multica-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "multica-desktop"

    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"multica-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.MICROPHONE].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install multica-desktop`. The upstream CLI stays independent.
    (pkgshare/"ohos").mkpath
    hap = libexec/"multica-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "multica-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/multica-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/multica-desktop-unsigned.hap",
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
        ohos-app install multica-desktop --ensure-acl

      On first launch of a Developer ID .app, allow full-disk file access in
      System Settings; Multica then starts normally.
    EOS
  end

  test do
    # The HAP includes the CLI; no host bridge or service is installed.
    refute_path_exists bin/"multica-app"
    refute_path_exists libexec/"multica-desktop-bridge"
    refute_path_exists libexec/"multica-desktop-bridge-service"
    refute_path_exists libexec/"multica-desktop-bridge-service.sh"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/multica-desktop", descriptor["id"]
    hap = libexec/"multica-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v4"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.multica", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 17000
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_nil descriptor["personalization"]
    refute_path_exists pkgshare/"ohos/personalize"

    listing = shell_output("unzip -l #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--test", tap_root/"Resources/multica-desktop/tests/close-handler.test.cjs"
    system "node", "--test", tap_root/"Resources/multica-desktop/tests/sideload.test.cjs"
    system "node", "--test", tap_root/"Resources/_shared/system-theme/system-theme.test.cjs"
    assert_includes (tap_root/"Resources/multica-desktop/embedded/main.cjs").read, "installSystemThemeBridge"
    assert_match "resources/resfile/resources/app/out/main/index.js", listing
    assert_match "resources/resfile/resources/app/main.cjs", listing
    assert_match "resources/resfile/resources/app/system-theme.cjs", listing
    assert_match "libs/arm64-v8a/multica.bin", listing
    refute_match "multica-desktop-bridge", listing
    refute_match "node_modules/typescript/", listing
    refute_match "node_modules/@multica/eslint-config/", listing
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_empty package.fetch("devDependencies", {})
    assert_equal "unified-chrome-entry.cjs", package.fetch("main")
    profile = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    # The vendor bundle name is shared; installing under it would displace
    # another app.
    assert_equal "com.social4hyq.multica", profile.fetch("app").fetch("bundleName")
    assert_equal version.to_s, profile.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "social4hyq", profile.fetch("app").fetch("vendor")
    # ArkTS records embed the bundle name: the compiled payload and the
    # manifest must match.
    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "com.social4hyq.multica"
    # hvigor reformats the JSON (tabs instead of spaces), so match loosely.
    assert_match(/"bundleName":\s*"com\.social4hyq\.multica"/,
                 shell_output("unzip -p #{hap} resources/base/profile/shortcuts_config.json"))
    # The launcher label comes from string resources, not productName.
    resource_index = Utils.safe_popen_read("unzip", "-p", hap, "resources.index")
    resource_index = resource_index.force_encoding(Encoding::BINARY)
    assert_includes resource_index, "Multica"
    refute_includes resource_index, "multica"
    assert profile.fetch("module").fetch("extractNativeLibs")
    assert_includes profile.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/multica.bin"
    schemes = profile.fetch("module").fetch("abilities").flat_map do |ability|
      ability.fetch("skills", []).flat_map { |skill| skill.fetch("uris", []).map { |uri| uri["scheme"] } }
    end
    assert_includes schemes, "multica"
    permissions = profile.fetch("module").fetch("requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], permissions.sort
    full_disk_permission = profile.dig("module", "requestPermissions").find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.fetch("module").fetch("requestPermissions").map do |permission|
      permission.fetch("name")
    end
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.READ_WRITE_USER_FILE], acl_permissions.sort
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
    assert_equal profile.fetch("module").except("requestPermissions"),
                 acl_module.fetch("module").except("requestPermissions")
    assert_equal %w[@electron-toolkit/utils electron-updater], package.fetch("dependencies").keys.sort

    # The side-loaded package uses the same sandbox entry and embedded CLI.
    system "node", "--check", tap_root/"Resources/multica-desktop/embedded/main.cjs"
    package_spec = JSON.parse((tap_root/"Resources/multica-desktop/app-package.json").read)
    assert_equal "libexec/multica-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal "main.cjs", package_spec.fetch("main")
    assert_equal %w[multica.bin],
                 package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    assert_equal %w[main.cjs], package_spec.fetch("app_files").map { |entry| entry.fetch("target") }
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "multicaPermissionGranted"
    assert_includes listing, "libs/arm64-v8a/multica.bin"

    system "unzip", "-tq", hap
  end
end
