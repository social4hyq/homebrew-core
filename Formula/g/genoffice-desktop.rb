class GenofficeDesktop < Formula
  desc "GenOffice AI office suite (docs, sheets, slides, PDF, Markdown, HTML) as a HAP"
  homepage "https://github.com/genspark-ai/genoffice"
  url "https://github.com/genspark-ai/genoffice/archive/refs/tags/v0.15.893.tar.gz"
  sha256 "204f37e7c3285860f61b0ef9cfecaefd1932607685e7f08fd743d0d1304cb0a4"
  # Apache-2.0 upstream with tap-authored packaging on the CPF-Electron runtime
  # (mixed MIT/BSD/LGPL).
  license :cannot_represent

  revision 14

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/genoffice-desktop-v0.15.893-r17"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "7001d58a14f2e6111c2261e10c426472eb109728790507a8c4ed26982ac6e73d"
  end

  depends_on "gnu-tar" => :build
  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "python@3.15" => :build
  depends_on "unzip" => [:build, :test]

  resource "electron-ohos" do
    url "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"
    sha256 "5268fe3c994ec2ce48a999fd6b5029d9cb0e409b07c0395e2a6072e50cb3e1ac"
  end

  # Pin the embedded xlsx sidecar to the matching genoffice release bottle so an
  # independent `genoffice` CLI formula bump cannot break desktop source builds.
  resource "genoffice-sidecar" do
    url "https://atomgit.com/social4hyq/homebrew-core/releases/download/genoffice-v0.15.893-r1/genoffice-0.15.893.arm64_ohos.bottle.tar.gz"
    sha256 "4a2a53fa8ff06a959678198d291905fda2983f37b974743306de96f5e2b9ab7a"
  end

  # Publicly mirrored official CLT replaces the private electron-ohos-ci image.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  patch_root = Pathname(__dir__).parent.parent
  Dir[(patch_root/"Patches/genoffice-desktop/ohos/*.patch").to_s].each do |path|
    patch do
      file Pathname(path).relative_path_from(patch_root).to_s
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/_shared/embed-hap-files.py
    Resources/genoffice-desktop/app-package.json
    Resources/genoffice-desktop/ohos/EntryAbility.ets
    Resources/genoffice-desktop/ohos/PermissionGuide.ets
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    # OHOS: styles for the caption buttons the tab strip paints itself:
    # full-height hit areas staying out of the strip's drag region, a
    # hover/active wash, and the close button's red hover. Applied here rather
    # than as a tap patch so the build does not depend on how the local patch
    # implementation parses a blank context line in the hunk.
    window_controls_css = <<~CSS
      .window-controls {
        display: flex;
        align-self: stretch;
        flex-shrink: 0;
        -webkit-app-region: no-drag;
      }

      .window-control-btn {
        display: flex;
        align-items: center;
        justify-content: center;
        width: 44px;
        padding: 0;
        border: none;
        background: transparent;
        color: var(--tabstrip-text);
        cursor: pointer;
      }

      .window-control-btn:hover {
        background: rgba(0, 0, 0, 0.08);
      }

      .window-control-btn:active {
        background: rgba(0, 0, 0, 0.14);
      }

      .window-control-close:hover {
        background: #e81123;
        color: #fff;
      }

      .window-control-close:active {
        background: #c50f1f;
        color: #fff;
      }

      [data-theme='dark'] .window-control-btn:hover {
        background: rgba(255, 255, 255, 0.1);
      }

      [data-theme='dark'] .window-control-close:hover,
      [data-theme='dark'] .window-control-close:active {
        background: #e81123;
        color: #fff;
      }

    CSS
    tab_app_menu_anchor = ".tab-app-menu-btn {\n  margin-right: 2px;\n}"
    inreplace "apps/shell/src/renderer/src/tabbar.css",
              tab_app_menu_anchor, window_controls_css + tab_app_menu_anchor

    # Build like `npm run build:all`, skipping the root postinstall (it would
    # download Electron) and using a plain electron-vite build for the shell;
    # the xlsx sidecar is not built here.
    system "npm", "ci", "--ignore-scripts"
    # Keeps the bundled CLI from reporting its package version (0.10.0).
    ENV["GENOFFICE_APP_VERSION"] = version.to_s
    %w[docs slides pdf markdown html cli].each do |name|
      system "npm", "run", "build", "-w", "@genoffice/#{name}"
    end
    cd "apps/sheets" do
      system buildpath/"node_modules/.bin/electron-vite", "build"
    end
    system "npm", "run", "build", "-w", "@genoffice/shell"

    resource("electron-ohos").fetch
    system "unzip", "-o", resource("electron-ohos").cached_download, "-d", buildpath
    system "tar", "-xzf", buildpath/"libelectron_144.tar.gz", "-C", buildpath
    shell = buildpath/"libelectron/ohos_hap"

    # Packaged layout: the shell in app/, resources next to it
    # (process.resourcesPath is the HAP's resfile/resources; app is app/).
    resources = shell/"web_engine/src/main/resources/resfile/resources"
    app = resources/"app"
    rm_r app if app.exist?
    app.mkpath
    cp_r buildpath/"apps/shell/out", app/"out"
    package = JSON.parse((buildpath/"apps/shell/package.json").read)
    package = package.slice("name", "productName", "version", "description", "main", "license", "homepage", "author")
    package["version"] = version.to_s
    (app/"package.json").write JSON.generate(package)

    (resources/"modules").mkpath
    %w[docs sheets slides pdf markdown html].each do |name|
      cp_r buildpath/"apps"/name/"out", resources/"modules"/name
    end

    # PDF text editing and .hwp import engines, resolved under resources/wasm
    (resources/"wasm").mkpath
    cp buildpath/"node_modules/@embedpdf/pdfium/dist/pdfium.wasm", resources/"wasm/pdfium.wasm"
    cp buildpath/"apps/pdf/node_modules/harfbuzzjs/hb-subset.wasm", resources/"wasm/hb-subset.wasm"
    cp buildpath/"node_modules/@rhwp/core/rhwp_bg.wasm", resources/"wasm/rhwp_bg.wasm"

    # The CLI the shell runs on its own Node runtime (layout from
    # packages/cli/src/resources.ts).
    cli = resources/"cli"
    cli.mkpath
    cp buildpath/"packages/cli/dist/genoffice.cjs", cli/"genoffice.cjs"
    cp buildpath/"packages/cli/bin/genoffice", cli/"genoffice"
    cp buildpath/"packages/cli/package.json", cli/"package.json"
    cp_r buildpath/"packages/cli/dist/node_modules", cli/"node_modules"
    (cli/"skills/genoffice").mkpath
    cp buildpath/"skills/genoffice/SKILL.md", cli/"skills/genoffice/SKILL.md"
    cp_r buildpath/"skills/recommended", cli/"skills/recommended"

    # The Genspark login CLI; drop npm's .bin symlinks so no link lands in the
    # HAP.
    gsk = resources/"gsk/node_modules"
    (gsk/"@genspark").mkpath
    cp_r buildpath/"node_modules/@genspark/cli", gsk/"@genspark/cli"
    cp_r buildpath/"node_modules/@genspark/cli/node_modules/commander", gsk/"commander"
    cp_r buildpath/"node_modules/ws", gsk/"ws"
    gsk.find { |path| path.unlink if path.symlink? }

    %w[LICENSE LICENSE-UNICODE.txt NOTICE].each do |name|
      cp buildpath/name, resources/name
    end

    inreplace shell/"AppScope/app.json5", '"bundleName": "com.huawei.ohos_electron"',
                                          '"bundleName": "com.social4hyq.genoffice"'
    inreplace shell/"AppScope/app.json5", '"vendor": "example"', '"vendor": "social4hyq"'
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    # Reserve +3 for local Developer ID sideload .app installs so they can
    # replace earlier builds of the same upstream version.
    version_code = (format("%<major>02d%<minor>04d%<patch>05d",
                           major: major, minor: minor, patch: patch).to_i / 100) + 3
    inreplace shell/"AppScope/app.json5", '"versionCode": 1000001',
                                           "\"versionCode\": #{version_code}"
    inreplace shell/"AppScope/app.json5", '"versionName": "1.0.1"',
                                           "\"versionName\": \"#{version}\""
    %w[app_icon.png startIcon.png].each do |name|
      cp buildpath/"apps/shell/build/icons/512x512.png", shell/"AppScope/resources/base/media"/name
    end
    # Locale overrides would otherwise keep the Electron launcher label.
    (shell.glob("AppScope/resources/*/element/string.json") +
     shell.glob("electron/src/main/resources/*/element/string.json")).each do |file|
      strings = JSON.parse(file.read)
      strings.fetch("string").each do |entry|
        case entry["name"]
        when "app_name", "EntryAbility_label" then entry["value"] = "GenOffice"
        end
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # Guide a Developer ID sideload install to grant full-disk file access
    # before Electron starts; debug ACL HAPs start directly.
    cp tap_root/"Resources/genoffice-desktop/ohos/EntryAbility.ets",
       shell/"electron/src/main/ets/entryability/EntryAbility.ets"
    cp tap_root/"Resources/genoffice-desktop/ohos/PermissionGuide.ets",
       shell/"electron/src/main/ets/pages/PermissionGuide.ets"
    pages_file = shell/"electron/src/main/resources/base/profile/main_pages.json"
    pages = JSON.parse(pages_file.read)
    pages.fetch("src") << "pages/PermissionGuide" unless pages.fetch("src").include?("pages/PermissionGuide")
    rm pages_file
    pages_file.write JSON.pretty_generate(pages) + "\n"
    shell.glob("web_engine/src/main/resources/*/element/string.json").each do |file|
      strings = JSON.parse(file.read)
      entries = strings.fetch("string")
      unless entries.any? { |entry| entry["name"] == "reason_full_disk" }
        entries << {
          "name"  => "reason_full_disk",
          "value" => "GenOffice 需要访问本机用户目录以打开和保存文档、读取配置并启动本地处理引擎",
        }
      end
      rm file
      file.write JSON.pretty_generate(strings) + "\n"
    end

    # The CI SDK lacks llvm-strip and local signing material.
    inreplace shell/"build-profile.json5", /^[ \t]*"signingConfig": "default",\r?\n/, ""
    inreplace shell/"electron/src/main/module.json5", '"mainElement": "EntryAbility",',
              '"mainElement": "EntryAbility", "extractNativeLibs": true,'

    # Base HAP permissions serve Developer ID sideload .app installs, which
    # cannot use debug-profile READ_WRITE_USER_FILE ACLs. Debug ACL installs
    # get the restricted ACL permissions through the module overlay below.
    # FILE_ACCESS_PERSIST is system-granted and still required by the
    # save-dialog adapter. READ_PASTEBOARD is user_grant with Developer ID
    # sideload ACL bypass, so declaring it in the base HAP lets sideload installs
    # prompt for clipboard access and appear in Settings > Clipboard.
    inreplace shell/"web_engine/src/main/module.json5", /"requestPermissions": \[.*?\r?\n    \],/m,
              <<~JSON5.chomp
                "requestPermissions": [
                      { "name": "ohos.permission.INTERNET" },
                      { "name": "ohos.permission.GET_NETWORK_INFO" },
                      { "name": "ohos.permission.FILE_ACCESS_PERSIST" },
                      { "name": "ohos.permission.MICROPHONE", "reason": "$string:microphone", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.CUSTOM_SANDBOX" },
                      { "name": "ohos.permission.ACCESS_USER_FULL_DISK", "reason": "$string:reason_full_disk", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } },
                      { "name": "ohos.permission.READ_PASTEBOARD", "reason": "$string:access_pasteboard", "usedScene": { "abilities": ["EntryAbility"], "when": "inuse" } }
                    ],
              JSON5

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

    # The xlsx sidecar ELF must live under libs/arm64-v8a with an executableBinaryPaths
    # entry: ELFs under resfile fail spawn with EPERM even at mode 0755. Its .bin
    # suffix and stored entry keep it out of the native-library strip pipeline.
    built_hap = shell/"electron/build/default/outputs/default/electron-default-unsigned.hap"
    embed_spec = buildpath/"genoffice-sidecar-embed.json"
    sidecar_dir = buildpath/"sidecar-pin"
    sidecar_dir.mkpath
    resource("genoffice-sidecar").stage sidecar_dir
    sidecar_bin = Dir[sidecar_dir/"**/libexec/native/xlsx-sidecar"].find { |p| File.file?(p) }
    odie "pinned xlsx-sidecar binary missing" if sidecar_bin.nil?
    embed_spec.write JSON.generate("files" => [
      { "source" => sidecar_bin.to_s,
        "target" => "libs/arm64-v8a/xlsx-sidecar.bin", "mode" => 0755,
        "stored" => true, "executable" => true },
    ])
    embedded_hap = buildpath/"genoffice-desktop-unsigned.hap"
    system formula_opt_bin("python@3.15")/"python3",
           tap_root/"Resources/_shared/embed-hap-files.py",
           built_hap, embedded_hap, "--spec", embed_spec
    libexec.install embedded_hap
    system (formula_opt_bin("python@3.15")/"python3").to_s,
           (tap_root/"Resources/_shared/unified-chrome-v6/embed-unified-chrome.py").to_s,
           (libexec/"genoffice-desktop-unsigned.hap").to_s, "--node", (formula_opt_bin("node")/"node").to_s,
           "--formula", "genoffice-desktop"

    # The ACL variant also requests the ACL-gated permissions (user files)
    # and the two kernel ACLs (WebAssembly for pdfium/rhwp).
    hap_module = Utils.safe_popen_read("unzip", "-p", libexec/"genoffice-desktop-unsigned.hap", "module.json")
    module_json = JSON.parse(hap_module)
    requested = module_json.fetch("module").fetch("requestPermissions")
    # The ACL variant uses debug-profile READ_WRITE_USER_FILE access; drop the
    # manual full-disk permission reserved for Developer ID sideload installs,
    # which the debug signing profile does not cover.
    requested.reject! { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE
       ohos.permission.READ_PASTEBOARD
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    (pkgshare/"module-acl.json").write JSON.generate(module_json)

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install genoffice-desktop`. The upstream CLI stays independent.
    # Descriptor is written at build time with the real HAP digest and version.
    (pkgshare/"ohos").mkpath
    hap = libexec/"genoffice-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    app_manifest = module_json.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "genoffice-desktop: HAP versionName does not match formula"
    end
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/genoffice-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/genoffice-desktop-unsigned.hap",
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
        ohos-app install genoffice-desktop --ensure-acl

      On first launch of a sideloaded .app, allow full-disk file access in
      System Settings, then return to GenOffice.
    EOS
  end

  test do
    # Only the HAP and descriptor are delivered; no app-level install command.
    refute_path_exists bin/"genoffice-app"

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/genoffice-desktop", descriptor["id"]
    hap = libexec/"genoffice-desktop-unsigned.hap"
    uc_pkg = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", uc_pkg.fetch("main")
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome.cjs"
    assert_includes shell_output("unzip -Z1 #{hap}"), "resources/resfile/resources/app/unified-chrome-preload.cjs"
    uc_shared_dir = Pathname(__FILE__).expand_path.dirname.parent.parent/"Resources/_shared/unified-chrome-v6"
    system formula_opt_bin("node")/"node", "--test", (uc_shared_dir/"unified-chrome.test.cjs").to_s,
           (uc_shared_dir/"stage-unified-chrome.test.cjs").to_s
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.genoffice", descriptor.dig("artifact", "bundle_id")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/genoffice-desktop/app-package.json").read)
    assert_equal "libexec/genoffice-desktop-unsigned.hap", package_spec.fetch("base_hap")
    refute package_spec.key?("module_overlay")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.FILE_ACCESS_PERSIST ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.MICROPHONE
                    ohos.permission.READ_PASTEBOARD],
                 package_spec.fetch("sideload_permissions").sort

    hap = libexec/"genoffice-desktop-unsigned.hap"
    listing = shell_output("unzip -l #{hap}")
    %w[
      resources/resfile/resources/modules/sheets/renderer/index.html
      resources/resfile/resources/modules/sheets/preload/index.js
      resources/resfile/resources/wasm/pdfium.wasm
      resources/resfile/resources/cli/genoffice.cjs
    ].each { |entry| assert_match entry, listing }

    package = JSON.parse(shell_output("unzip -p #{hap} resources/resfile/resources/app/package.json"))
    assert_equal "unified-chrome-entry.cjs", package.fetch("main")
    main_bundle = "resources/resfile/resources/app/out/main/index.js"
    assert_includes listing, main_bundle
    assert_includes shell_output("unzip -p #{hap} #{main_bundle}"), "/api/tool_cli/me"
    assert_equal version.to_s, package["version"]

    # OHOS system-font scan, CJK font fallback and the File tab label colour
    # override must reach the built docs bundles (filenames carry hashes).
    docs_main = "resources/resfile/resources/modules/docs/main/index.js"
    assert_includes shell_output("unzip -p #{hap} #{docs_main}"), "/system/fonts"
    assets_prefix = "resources/resfile/resources/modules/docs/renderer/assets/index-"
    entries = shell_output("unzip -Z1 #{hap}").lines.map(&:strip)
    docs_css = entries.select { |entry| entry.start_with?(assets_prefix) && entry.end_with?(".css") }
    refute_empty docs_css
    css_bundles = docs_css.map { |entry| shell_output("unzip -p #{hap} #{entry}") }.join
    assert_match(/\.ribbon-tab\.ribbon-tab-file/, css_bundles)
    docs_js = entries.select { |entry| entry.start_with?(assets_prefix) && entry.end_with?(".js") }
    refute_empty docs_js
    js_bundles = docs_js.map { |entry| shell_output("unzip -p #{hap} #{entry}") }.join
    assert_match(/仿宋-简/, js_bundles)
    assert_match(/方正小标宋-简/, js_bundles)
    assert_includes js_bundles, "ohosFontMap"
    docs_main_js = shell_output("unzip -p #{hap} #{docs_main}")
    assert_includes docs_main_js, "docs:installed-font-families"
    assert_includes docs_main_js, "for-all-app/fonts"
    assert_includes docs_main_js, "ohos-font-map.json"
    assert_includes docs_main_js, "docs:ohos-font-map"
    assert_includes docs_main_js, "docs:ohos-font-bytes"
    sheets_main = "resources/resfile/resources/modules/sheets/main/index.js"
    assert_includes shell_output("unzip -p #{hap} #{sheets_main}"), "sheets:ohos-font-map"
    sheets_assets = "resources/resfile/resources/modules/sheets/renderer/assets/"
    sheets_js = entries.select { |entry| entry.start_with?(sheets_assets) && entry.end_with?(".js") }
    refute_empty sheets_js
    sheets_bundles = shell_output("unzip -p #{hap} #{sheets_js.join(" ")}")
    assert_match(/方正小标宋-简/, sheets_bundles)
    slides_main = "resources/resfile/resources/modules/slides/main/index.js"
    slides_main_js = shell_output("unzip -p #{hap} #{slides_main}")
    assert_match(/方正小标宋-简/, slides_main_js)
    assert_includes slides_main_js, "for-all-app/fonts"
    assert_includes slides_main_js, "ohos-font-map.json"

    # An unsigned sidecar cannot be spawned (EACCES); the keg copy carries the
    # code signature. It must sit in libs/arm64-v8a, not resfile (EPERM on spawn).
    assert_includes listing, "libs/arm64-v8a/xlsx-sidecar.bin"
    refute_includes listing, "resources/resfile/resources/native/xlsx-sidecar.bin"
    sidecar = shell_output("unzip -p #{hap} libs/arm64-v8a/xlsx-sidecar.bin")
    assert_includes sidecar.b, ".codesign"

    module_json = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal true, module_json.dig("module", "extractNativeLibs")
    assert_includes module_json.dig("module", "executableBinaryPaths").map { |item| item.fetch("path") },
                    "libs/arm64-v8a/xlsx-sidecar.bin"
    assert_equal version.to_s, module_json.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal module_json.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_operator descriptor.dig("artifact", "version_code"), :>, 14_000
    permissions = module_json.dig("module", "requestPermissions")
    assert_equal %w[ohos.permission.ACCESS_USER_FULL_DISK ohos.permission.CUSTOM_SANDBOX
                    ohos.permission.FILE_ACCESS_PERSIST ohos.permission.GET_NETWORK_INFO
                    ohos.permission.INTERNET ohos.permission.MICROPHONE
                    ohos.permission.READ_PASTEBOARD],
                 permissions.map { |permission| permission.fetch("name") }.sort
    full_disk = permissions.find { |permission| permission["name"] == "ohos.permission.ACCESS_USER_FULL_DISK" }
    assert_equal "$string:reason_full_disk", full_disk["reason"]
    assert_equal ["EntryAbility"], full_disk.dig("usedScene", "abilities")
    pasteboard = permissions.find { |permission| permission["name"] == "ohos.permission.READ_PASTEBOARD" }
    assert_equal "$string:access_pasteboard", pasteboard["reason"]
    assert_equal ["EntryAbility"], pasteboard.dig("usedScene", "abilities")

    acl_module = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl_module.dig("module", "requestPermissions").map { |permission| permission["name"] }
    %w[ohos.permission.CUSTOM_SANDBOX ohos.permission.READ_WRITE_USER_FILE ohos.permission.READ_PASTEBOARD
       ohos.permission.FILE_ACCESS_PERSIST ohos.permission.MICROPHONE
       ohos.permission.kernel.ALLOW_WRITABLE_CODE_MEMORY
       ohos.permission.kernel.DISABLE_CODE_MEMORY_PROTECTION].each do |permission|
      assert_includes acl_permissions, permission
    end
    refute_includes acl_permissions, "ohos.permission.ACCESS_USER_FULL_DISK"

    bytecode = Utils.safe_popen_read("unzip", "-p", hap, "ets/modules.abc")
    assert_includes bytecode.force_encoding(Encoding::BINARY), "ACCESS_USER_FULL_DISK"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "CUSTOM_SANDBOX"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "genofficePermissionGranted"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "openPermissionOnSetting"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "PermissionGuide"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "selfPermissionStateChange"
    assert_includes bytecode.force_encoding(Encoding::BINARY), "windowStageEvent"
  end
end
