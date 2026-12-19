class MulticaDesktop < Formula
  desc "Desktop shell for the Multica AI agent workspace (Electron HAP for OpenHarmony)"
  homepage "https://multica.ai"
  url "https://github.com/multica-ai/multica/archive/refs/tags/v0.17.0.tar.gz"
  sha256 "a194796ab2d1d295d70f1a976b2a46ca7e0afd9c8d12ef5ec494f49b4e78ef21"
  license :cannot_represent # Multica License (Apache-2.0 plus additional conditions)

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/multica-desktop-v0.17.0-r3"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "050e10a748677594ef49c06d05d071932eb23c3d810772949b339614647abcf6"
  end

  depends_on "gnu-tar" => :build
  depends_on "go" => :build
  depends_on "node" => [:build, :test]
  depends_on "ohos-hap-clt" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "multica"
  depends_on "ohos-sdk-toolchains"
  depends_on "zip"

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  # The host side of the desktop is an explicitly managed service. It only
  # starts when the user asks for it; personalization never starts a process.
  service do
    run [opt_libexec/"multica-desktop-bridge-service"]
    keep_alive true
    working_dir var
    log_path var/"log/multica-desktop-bridge.log"
    error_log_path var/"log/multica-desktop-bridge.log"
  end

  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/multica-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/multica-desktop/lockfiles/pnpm-lock.yaml
    Resources/multica-desktop/platform-source/apps/desktop/src/main/ohos-host.ts
    Resources/multica-desktop/platform-source/apps/desktop/src/main/ohos-tray.ts
    Resources/multica-desktop/platform-source/server/cmd/multica-desktop-bridge/bridge.go
    Resources/multica-desktop/platform-source/server/cmd/multica-desktop-bridge/main.go
    Resources/_shared/hap-app/quit-confirmation.cjs
    Resources/multica-desktop/app-package.json
    Resources/multica-desktop/assets/tray-icon.png
    Resources/multica-desktop/embedded/main.cjs
    Resources/multica-desktop/personalize/prepare.cjs
    Resources/multica-desktop/scripts/multica-desktop-bridge-service
    Resources/multica-desktop/tests/close-handler.test.cjs
    Resources/multica-desktop/tests/personalize.test.cjs
  ].freeze

  def patch
    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath

    # Normalize CRLF to LF so patches match the template lines consistently.
    %w[
      libelectron/ohos_hap/build-profile.json5
      libelectron/ohos_hap/electron/src/main/module.json5
      libelectron/ohos_hap/electron/src/main/resources/base/element/string.json
      libelectron/ohos_hap/electron/src/main/resources/en_US/element/string.json
      libelectron/ohos_hap/electron/src/main/resources/zh_CN/element/string.json
      libelectron/ohos_hap/web_engine/src/main/module.json5
    ].each do |relative_path|
      path = buildpath/relative_path
      path.binwrite(path.binread.gsub("\r\n", "\n")) if path.exist?
    end

    super

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    upstream_lock_sha = "594ce5991b11a282313fb66d04cb66c9f3c56beab018a6cf37a7c27faeb2eca9"
    if Digest::SHA256.file(buildpath/"pnpm-lock.yaml").hexdigest != upstream_lock_sha
      odie "upstream lockfile changed; regenerate the OHOS lockfile"
    end
    cp tap_root/"Resources/multica-desktop/lockfiles/pnpm-lock.yaml", buildpath/"pnpm-lock.yaml"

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

    # Build the host-side bridge from the patched source. The desktop HAP can
    # neither read ~/.multica nor execute the CLI, so it reaches both through
    # this authenticated loopback service.
    ENV["CGO_ENABLED"] = "0"
    libexec.mkpath
    cd "server" do
      system "go", "build", *std_go_args(
        output:  libexec/"multica-desktop-bridge",
        ldflags: "-s -w -X main.version=#{version}",
      ), "./cmd/multica-desktop-bridge"
    end
    cp tap_root/"Resources/multica-desktop/scripts/multica-desktop-bridge-service",
       libexec/"multica-desktop-bridge-service.sh"
    chmod 0755, libexec/"multica-desktop-bridge-service.sh"
    (libexec/"multica-desktop-bridge-service").write_env_script libexec/"multica-desktop-bridge-service.sh",
      MULTICA_DESKTOP_BRIDGE_BIN: libexec/"multica-desktop-bridge",
      MULTICA_REAL_CLI:           formula_opt_bin("multica")/"multica",
      MULTICA_AGENT_TEMP_BASE:    "${MULTICA_AGENT_TEMP_BASE:-/data/storage/el2/base/cache}"

    shell = buildpath/"libelectron/ohos_hap"

    # Give this app its own bundle name: the vendor template's is shared, so
    # two Electron apps installed from it would displace each other.
    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                           '"bundleName": "com.social4hyq.multica"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    version_code = format("%<major>02d%<minor>04d%<patch>05d",
                          major: major, minor: minor, patch: patch).to_i / 100
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    inreplace shell/"electron/src/main/resources/base/profile/shortcuts_config.json",
              '"bundleName": "com.huawei.ohos_electron"',
              '"bundleName": "com.social4hyq.multica"'

    # windowStageClose hides the ability and returns true, which tells the system
    # not to close the window, so the window goes to the tray. Returning false let
    # the system close it right after the hide: the ability's session was destroyed
    # and the whole app was killed and relaunched. The tray quit calls app.exit()
    # to bypass this handler.
    close_handler = [
      "    super.onWindowStageCreate(windowStage);",
      "    try {",
      "      windowStage.on('windowStageClose', () => {",
      "        if (CheckEmptyUtils.isEmpty(this.xcomponentId)) {",
      "          return false;",
      "        }",
      "        const widgetId = Number(this.xcomponentId.substring(ConfigData.WINDOW_PREFIX.length));",
      "        Inject.getOrCreate(AppWindowAdapter).hideWindow(widgetId);",
      "        return true;",
      "      });",
      "    } catch (exception) {",
      "      LogUtil.error(TAG, 'Failed to register window close handler: ' + JSON.stringify(exception));",
      "    }",
      "",
    ].join("\n")
    inreplace shell/"web_engine/src/main/ets/ability/WebAbility.ets",
              "    super.onWindowStageCreate(windowStage);\n", close_handler

    ENV["CI"] = "true"
    system "npm", "exec", "--yes", "--", "pnpm@10.28.2", "install",
           "--ignore-scripts", "--frozen-lockfile", "--reporter=append-only"
    if OS.ohos?
      # Sign .node bindings so electron-vite can dlopen them on device.
      system "npm", "exec", "--yes", "--", "pnpm@10.28.2", "run", "postinstall"
    end
    cd "apps/desktop" do
      inreplace "src/main/ohos-tray.ts", "            quitting = true;",
                "            if (app.emit(\"multica-shell-quit-request\")) return;\n            quitting = true;"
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
    cp tap_root/"Resources/_shared/hap-app/quit-confirmation.cjs", app
    rm_r app/"out" if (app/"out").exist?
    cp_r buildpath/"apps/desktop/out", app/"out"
    cp tap_root/"Resources/multica-desktop/assets/tray-icon.png", app/"out/main/tray-icon.png"
    rm_r app/"node_modules" if (app/"node_modules").exist?
    package = JSON.parse((buildpath/"apps/desktop/package.json").read)
    package = package.slice("name", "productName", "version", "description", "main", "private", "type")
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
      const { createRequire, builtinModules } = require("node:module");
      const root = process.argv[1];
      const runtime = createRequire(root + "/package.json");
      for (const entry of ["main", "preload"]) {
        const code = fs.readFileSync(root + "/out/" + entry + "/index.js", "utf8");
        for (const match of code.matchAll(/require\(["']([^"']+)["']\)/g)) {
          const name = match[1];
          if (name === "electron" || name.startsWith("node:") || builtinModules.includes(name)) continue;
          runtime.resolve(name);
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

    cd shell do
      system "node", clt/"ohpm/bin/pm-cli.js", "install"
      system hap_clt.to_s, "hvigor", clt.to_s, "assembleHap",
             "--mode", "module", "-p", "product=default", "--no-daemon"
    end

    libexec.install shell/"electron/build/default/outputs/default/electron-default-unsigned.hap" =>
                    "multica-desktop-unsigned.hap"

    # The ACL variant also requests the ACL-gated permissions; the descriptor
    # makes it the default.
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"multica-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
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
      "schema_version"  => 1,
      "id"              => "social4hyq/core/multica-desktop",
      "artifact"        => {
        "format"       => "hap",
        "path"         => "../../../libexec/multica-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"          => { "module" => "electron", "ability" => "EntryAbility" },
      "personalization" => { "protocol" => 1, "plugin" => "personalize/prepare.cjs" },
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
    cp tap_root/"Resources/multica-desktop/personalize/prepare.cjs",
       pkgshare/"ohos/personalize/prepare.cjs"
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install multica-desktop --ensure-acl
    EOS
  end

  test do
    # Only the HAP, descriptor and host bridge are delivered; no app-level
    # install command and no implicit bridge lifecycle.
    refute_path_exists bin/"multica-app"
    assert_predicate libexec/"multica-desktop-bridge", :executable?
    assert_predicate libexec/"multica-desktop-bridge-service", :executable?
    assert_match "multica-desktop-bridge", (libexec/"multica-desktop-bridge-service").read
    assert_match "MULTICA_REAL_CLI", (libexec/"multica-desktop-bridge-service").read
    assert_match "social4hyq_core_multica-desktop", (libexec/"multica-desktop-bridge-service.sh").read

    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/multica-desktop", descriptor["id"]
    hap = libexec/"multica-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.multica", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    assert_equal "personalize/prepare.cjs", descriptor.dig("personalization", "plugin")
    assert_path_exists pkgshare/"ohos/personalize/prepare.cjs"

    listing = shell_output("unzip -l #{hap}")
    assert_match "libs/arm64-v8a/libelectron.so", listing
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    system "node", "--test", tap_root/"Resources/multica-desktop/tests/close-handler.test.cjs"
    with_env("HOMEBREW_PREFIX" => HOMEBREW_PREFIX, "MULTICA_TEST_TMP" => testpath.to_s) do
      system formula_opt_bin("node")/"node",
             tap_root/"Resources/multica-desktop/tests/personalize.test.cjs"
    end
    assert_match "resources/resfile/resources/app/out/main/index.js", listing
    assert_match "resources/resfile/resources/app/quit-confirmation.cjs", listing
    assert_match "multica-shell-quit-request",
                 shell_output("unzip -p #{hap} resources/resfile/resources/app/out/main/index.js")
    refute_match "node_modules/typescript/", listing
    refute_match "node_modules/@multica/eslint-config/", listing
    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_empty package.fetch("devDependencies", {})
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
    schemes = profile.fetch("module").fetch("abilities").flat_map do |ability|
      ability.fetch("skills", []).flat_map { |skill| skill.fetch("uris", []).map { |uri| uri["scheme"] } }
    end
    assert_includes schemes, "multica"
    permissions = profile.fetch("module").fetch("requestPermissions").map { |permission| permission.fetch("name") }
    assert_equal %w[ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET], permissions.sort
    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.fetch("module").fetch("requestPermissions").map do |permission|
      permission.fetch("name")
    end
    assert_equal %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.READ_WRITE_USER_FILE], acl_permissions.sort
    assert_equal profile.fetch("module").except("requestPermissions"),
                 acl_module.fetch("module").except("requestPermissions")
    assert_equal %w[@electron-toolkit/utils electron-updater], package.fetch("dependencies").keys.sort

    # The embedded package stages the host bridge and the CLI as executables
    # and loads the upstream main through a sandboxed shell entry.
    system "node", "--check", tap_root/"Resources/multica-desktop/embedded/main.cjs"
    package_spec = JSON.parse((tap_root/"Resources/multica-desktop/app-package.json").read)
    assert_equal "libexec/multica-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_equal "share/multica-desktop/module-acl.json",
                 package_spec.dig("module_overlay", "path")
    assert_equal "main.cjs", package_spec.fetch("main")
    assert_equal %w[multica-desktop-bridge.bin multica.bin],
                 package_spec.fetch("cli").map { |entry| entry.fetch("name") }
    assert_equal %w[main.cjs], package_spec.fetch("app_files").map { |entry| entry.fetch("target") }
    assert_path_exists formula_opt_libexec("multica-desktop")/"multica-desktop-bridge"
    assert_path_exists formula_opt_libexec("multica")/"multica-cli"

    system "unzip", "-tq", hap
  end
end
