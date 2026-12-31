class ObsidianDesktop < Formula
  desc "Hybrora OBN compatibility shell for user-imported Obsidian"
  homepage "https://obsidian.md"
  url "https://github.com/obsidianmd/obsidian-releases/releases/download/v1.16.2/obsidian-1.16.2.asar.gz"
  sha256 "f0e41f71c74476dee38cd2f10cdf9b69b27e2c2482885007acd9cb8f749aa7f0"
  # Obsidian is proprietary; the HAP also bundles the CPF-Electron runtime
  # (mixed MIT/BSD/LGPL).
  license :cannot_represent

  revision 4
  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/obsidian-desktop-v1.16.2-r4"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "529cd9cde3a2dde8421ac97f72b6e7830cf0e37477636a2f8f814a916a11f07f"
  end

  depends_on "gnu-tar" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "node"

  VERSION_PINS = %w[
    Resources/obsidian-desktop/app/vendor.json
  ].freeze

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/hybrora-import/import-preload.cjs
    Resources/_shared/hybrora-import/import.css
    Resources/_shared/system-theme/electron-system-theme.patch
    Resources/_shared/system-theme/system-theme.cjs
    Resources/_shared/system-theme/system-theme.test.cjs
    Resources/obsidian-desktop/README.md
    Resources/obsidian-desktop/app-package.json
    Resources/obsidian-desktop/app/bootstrap.cjs
    Resources/obsidian-desktop/app/cli-host.cjs
    Resources/obsidian-desktop/app/cli-host.test.cjs
    Resources/obsidian-desktop/app/import-renderer.js
    Resources/obsidian-desktop/app/import.html
    Resources/obsidian-desktop/app/node_modules/@electron/remote/LICENSE
    Resources/obsidian-desktop/app/node_modules/@electron/remote/README.md
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/get-electron-binding.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/get-electron-binding.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/ipc-messages.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/ipc-messages.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/module-names.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/module-names.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/type-utils.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/common/type-utils.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/index.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/index.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/objects-registry.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/objects-registry.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/server.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/main/server.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/callbacks-registry.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/callbacks-registry.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/index.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/index.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/remote.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/dist/src/renderer/remote.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/index.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/main/index.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/main/index.js
    Resources/obsidian-desktop/app/node_modules/@electron/remote/package.json
    Resources/obsidian-desktop/app/node_modules/@electron/remote/renderer/index.d.ts
    Resources/obsidian-desktop/app/node_modules/@electron/remote/renderer/index.js
    Resources/obsidian-desktop/app/package.json
    Resources/obsidian-desktop/app/shell.cjs
    Resources/obsidian-desktop/app/vendor.json
    Resources/obsidian-desktop/assets/icon.png
    Resources/obsidian-desktop/assets/icon32.png
    Resources/obsidian-desktop/ohos/EntryAbility.ets
    Resources/obsidian-desktop/ohos/PermissionGuide.ets
  ].freeze

  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    res = tap_root/"Resources/obsidian-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"
    system "patch", "-p1", "-d", shell, "-i", tap_root/"Resources/_shared/system-theme/electron-system-theme.patch"

    # Only the host payload is packaged into the HAP; the vendor asar is not
    # bundled.
    app = shell/"web_engine/src/main/resources/resfile/resources/app"
    rm_r app if app.exist?
    app.mkpath
    app_files = %w[bootstrap.cjs cli-host.cjs import-renderer.js import.html package.json shell.cjs vendor.json]
    app_files.each do |name|
      cp res/"app"/name, app/name
    end
    cp_r res/"app/node_modules", app/"node_modules"
    cp tap_root/"Resources/_shared/system-theme/system-theme.cjs", app/"system-theme.cjs"
    cp tap_root/"Resources/_shared/hybrora-import/import.css", app/"import.css"
    cp tap_root/"Resources/_shared/hybrora-import/import-preload.cjs", app/"import-preload.cjs"

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.hybrora.obs"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    # The shared Electron template ships version 1.0.1/1000001. Write the real
    # formula version into the HAP so device status and upgrades are meaningful.
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace debug ACL HAPs of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "Hybrora OBN"
        end
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # Use the original Hybrora orbit icon; the template ships Electron icons.
    %w[app_icon.png startIcon.png].each do |name|
      cp res/"assets/icon.png", shell/"AppScope/resources/base/media"/name
    end
    cp res/"assets/icon32.png", shell/"AppScope/resources/base/media/product_logo_32.png"

    # The permission gate replaces the template ability; sideload .app builds
    # wait for full-disk access before Electron starts.
    cp res/"ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    cp res/"ohos/PermissionGuide.ets",
       shell/"electron/src/main/ets/pages/PermissionGuide.ets"
    main_pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    main_pages = JSON.parse(main_pages_file.read)
    unless main_pages.fetch("src").include?("pages/PermissionGuide")
      main_pages.fetch("src") << "pages/PermissionGuide"
    end
    rm main_pages_file
    main_pages_file.write JSON.pretty_generate(main_pages) + "\n"

    # Normalize CRLF so exact replacements and the deep-link insertion match.
    [
      shell/"build-profile.json5",
      shell/"electron/src/main/module.json5",
      shell/"web_engine/src/main/module.json5",
    ].each do |file|
      text = file.read
      file.atomic_write(text.gsub("\r\n", "\n")) if text.include?("\r\n")
    end

    # The CI SDK lacks llvm-strip and local signing material.
    inreplace shell/"build-profile.json5", "        \"signingConfig\": \"default\",\n", ""
    inreplace shell/"electron/src/main/module.json5", "    \"mainElement\": \"EntryAbility\",\n",
              "    \"mainElement\": \"EntryAbility\",\n    \"extractNativeLibs\": true,\n"

    module_file = shell/"electron/src/main/module.json5"
    module_text = module_file.read
    link_skill = [
      "          {",
      "            \"actions\": [",
      "              \"ohos.want.action.viewData\"",
      "            ],",
      "            \"uris\": [",
      "              {",
      "                \"scheme\": \"link\"",
      "              }",
      "            ]",
      "          }",
    ].join("\n")
    obsidian_skill = link_skill.sub("\"scheme\": \"link\"", "\"scheme\": \"obsidian\"")
    needle = link_skill + "\n        ],"
    unless module_text.include?(needle)
      raise "obsidian-desktop: cannot find the link skill in module.json5"
    end

    module_file.atomic_write(module_text.sub(needle, link_skill + ",\n" + obsidian_skill + "\n        ],"))

    # WebAbility: call the hook once the loadContent callback succeeded (the
    # err.code guard above it stays), and provide the base-class stub.
    web_before = [
      "        return;",
      "      }",
      "",
      "      let window: window.Window = windowStage.getMainWindowSync();",
    ].join("\n")
    web_after = [
      "        return;",
      "      }",
      "      this.onContentReady();",
      "",
      "      let window: window.Window = windowStage.getMainWindowSync();",
    ].join("\n")
    inreplace shell/"web_engine/src/main/ets/ability/WebAbility.ets", web_before, web_after
    inreplace shell/"web_engine/src/main/ets/ability/WebAbility.ets",
              "  private checkSingleInstance(): boolean {",
              "  protected onContentReady(): void {\n  }\n\n  private checkSingleInstance(): boolean {"

    # The web_engine module reads the full-disk permission reason from its own
    # resources; add it to every locale override.
    shell.glob("web_engine/src/main/resources/*/element/string.json").each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      unless entries.any? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "Hybrora OBN 需要访问本机用户目录以导入桌面组件、读写笔记库并启动 CLI",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # Base HAP permissions serve Developer ID sideload .app installs, which
    # cannot use debug-profile READ_WRITE_USER_FILE/DOCUMENTS ACLs. Debug ACL
    # installs get those permissions through module-acl.json below.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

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

    libexec.install shell/"electron/build/default/outputs/default/electron-default-unsigned.hap" =>
                    "obsidian-desktop-unsigned.hap"
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v4/embed-unified-chrome.py").to_s,
           (libexec/"obsidian-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "obsidian-desktop"

    # Host-side CLI wrapper: the running app exposes the official Obsidian CLI
    # protocol over a token-authenticated loopback bridge (the sandbox's own
    # .obsidian-cli.sock is unreachable from the host). This wrapper reads the
    # bridge endpoint the app writes to ~/.cache/obsidian-desktop/cli.json,
    # performs the handshake, then pipes stdin/stdout verbatim — all commands
    # run inside the app, exactly like the official CLI client.
    (libexec/"obsidian-cli.js").write <<~JS
      #!/usr/bin/env node
      'use strict';

      const net = require('node:net');
      const fs = require('node:fs');
      const os = require('node:os');
      const path = require('node:path');

      const configPath = path.join(os.homedir(), '.cache', 'obsidian-desktop', 'cli.json');

      let config;
      try {
        config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
      } catch {
        console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
        process.exit(1);
      }
      if (typeof config.port !== 'number' || typeof config.token !== 'string') {
        console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
        process.exit(1);
      }

      const socket = net.connect({ port: config.port, host: '127.0.0.1' }, () => {
        socket.write(config.token + '\\n');
        const argv = process.argv.slice(2);
        const header = JSON.stringify({ argv, tty: Boolean(process.stdin.isTTY), cwd: process.cwd() });
        socket.write(header + '\\n');
        // TUI commands run raw-mode interactive sessions and need stdin piped.
        // For plain commands stdin carries nothing (arguments travel in the
        // header): the official C client keeps the socket fully open regardless
        // of stdin EOF, and piping a non-TTY stdin here would half-close the
        // socket before the response arrives.
        if (process.stdin.isTTY) {
          if (typeof process.stdin.setRawMode === 'function') {
            try { process.stdin.setRawMode(true); } catch {}
          }
          process.stdin.pipe(socket);
        }
      });
      socket.pipe(process.stdout);

      socket.on('error', () => {
        console.error('The CLI is unable to find Obsidian. Please make sure Obsidian is running and try again.');
        process.exit(1);
      });
      process.stdin.on('error', () => {});
      process.on('SIGINT', () => process.exit(0));
    JS
    (libexec/"obsidian-cli.js").chmod 0755
    (bin/"obsidian").write_env_script libexec/"obsidian-cli.js",
      PATH: "#{formula_opt_bin("node")}:$PATH"

    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover. It also adds pasteboard,
    # the two kernel JIT ACLs, and direct write access to the user Documents
    # directory (vaults live there by default); the descriptor exposes it as
    # the default variant.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"obsidian-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION
       ohos.permission.READ_PASTEBOARD
       ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    # The tap checkout is read-only in CI; keep generated files in pkgshare.
    pkgshare.mkpath
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is explicit via
    # `ohos-app install obsidian-desktop`. The upstream CLI stays independent.
    (pkgshare/"ohos").mkpath
    hap = libexec/"obsidian-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "obsidian-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version"  => 1,
      "id"              => "social4hyq/core/obsidian-desktop",
      "signing_profile" => "hybrora-obs",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/obsidian-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "migration"       => {
        "mode"                 => "guided",
        "legacy_bundle_ids"    => ["com.social4hyq.obsidiandesktop", "com.social4hyq.hybrora.a3",
                                   "com.social4hyq.hybrora.forosd", "com.social4hyq.hybrora.osd"],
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
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install obsidian-desktop --ensure-acl

      On first launch of a sideloaded Developer ID .app, allow full-disk file
      access in System Settings, then return to Hybrora OBN.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"obsidian-app"
    assert_path_exists bin/"obsidian"

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/obsidian-desktop", descriptor["id"]
    assert_equal "hybrora-obs", descriptor["signing_profile"]
    hap = libexec/"obsidian-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v4"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.hybrora.obs", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 10_015_000
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "guided", descriptor.dig("migration", "mode")
    assert_equal ["com.social4hyq.obsidiandesktop", "com.social4hyq.hybrora.a3",
                  "com.social4hyq.hybrora.forosd", "com.social4hyq.hybrora.osd"],
                 descriptor.dig("migration", "legacy_bundle_ids")
    assert_equal true, descriptor.dig("migration", "preserve_legacy_data")
    assert_equal true, descriptor.dig("migration", "reimport_vendor")
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/obsidian-desktop/app-package.json").read)
    assert_equal "libexec/obsidian-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE], package_spec.fetch("sideload_permissions").sort

    listing = shell_output("unzip -Z1 #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    assert_match "resources/resfile/resources/app/bootstrap.cjs", listing
    assert_match "resources/resfile/resources/app/import.html", listing
    assert_match "resources/resfile/resources/app/system-theme.cjs", listing
    refute_match(%r{\.asar(?:\s|/)|\.asar\.gz\s}, listing)
    assert_match "resources/resfile/resources/app/node_modules/@electron/remote/main/index.js", listing
    refute_match "obsidian.asar", listing
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "Hybrora OBN", package.fetch("productName")
    importer = shell_output("unzip -p #{hap} resources/resfile/resources/app/import.html")
    assert_match "Hybrora OBN", importer
    assert_match "独立第三方兼容工具", importer
    icon = testpath/"hybrora-a3-icon.png"
    icon.write Utils.safe_popen_read("unzip", "-p", hap, "resources/base/media/app_icon.png")
    assert_equal "f62df52921b3ee811401c5ec44651d0d1c81c1a400c2023e2cd98126686ea88d",
                 Digest::SHA256.file(icon).hexdigest

    # The shell asks for the Documents permission from the Content-ready
    # callback, and remembers a successful grant under this preferences key.
    # It is unique to the shell's own EntryAbility (the template's
    # PermissionManagerAdapter never touches it), and as a data key it survives
    # release builds where console strings may not.
    entry_abc = shell_output("unzip -p #{hap} ets/modules.abc | strings -a").scrub
    assert_match "documentsPermissionGranted", entry_abc
    assert_match "ACCESS_USER_FULL_DISK", entry_abc
    assert_match "CUSTOM_SANDBOX", entry_abc
    assert_match "obsidianPermissionGranted", entry_abc
    assert_match "openPermissionOnSetting", entry_abc
    assert_match "PermissionGuide", entry_abc
    assert_match "selfPermissionStateChange", entry_abc
    assert_match "windowStageEvent", entry_abc

    # The CLI bridge propagates a half-close from the host wrapper, so piped
    # stdin (`echo x | obsidian read`) ends the upstream instead of hanging.
    host_bootstrap = shell_output("unzip -p #{hap} resources/resfile/resources/app/bootstrap.cjs")
    assert_match "client.on('end'", host_bootstrap
    assert_match "clientEnded", host_bootstrap
    assert_match "cli.json", (libexec/"obsidian-cli.js").read
    assert_match "obsidian-cli.js", (bin/"obsidian").read
    assert_match "resources/resfile/resources/app/cli-host.cjs", listing
    assert_match "installCliHost", host_bootstrap
    cli_dir = testpath/"obsidian-cli-host-test"
    cli_dir.mkpath
    system "unzip", "-q", hap, "resources/resfile/resources/app/cli-host.cjs", "-d", cli_dir
    cp tap_root/"Resources/obsidian-desktop/app/cli-host.test.cjs",
       cli_dir/"resources/resfile/resources/app/cli-host.test.cjs"
    system "node", "--test", cli_dir/"resources/resfile/resources/app/cli-host.test.cjs"
    theme_dir = testpath/"obsidian-theme-test"
    theme_dir.mkpath
    system "unzip", "-q", hap, "resources/resfile/resources/app/system-theme.cjs", "-d", theme_dir
    cp tap_root/"Resources/_shared/system-theme/system-theme.test.cjs",
       theme_dir/"resources/resfile/resources/app/system-theme.test.cjs"
    system "node", "--test", theme_dir/"resources/resfile/resources/app/system-theme.test.cjs"
    profile = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.hybrora.obs", profile.dig("app", "bundleName")
    assert_equal version.to_s, profile.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal profile.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    permissions = profile.fetch("module").fetch("requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE],
                 permissions.map { |permission| permission.fetch("name") }.sort
    full_disk_permission = permissions.find do |permission|
      permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK"
    end
    assert_equal "$string:reason_full_disk", full_disk_permission["reason"]
    assert_equal ["EntryAbility"], full_disk_permission.dig("usedScene", "abilities")
    system "unzip", "-tq", hap

    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.fetch("module").fetch("requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.MICROPHONE ohos.permission.READ_PASTEBOARD
                    ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY
                    ohos.permission.READ_WRITE_USER_FILE
                    ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
                    ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].sort,
                 acl_permissions.sort
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"
  end
end
