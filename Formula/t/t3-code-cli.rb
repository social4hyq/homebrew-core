class T3CodeCli < Formula
  desc "CLI and local server for the T3 Code coding agent"
  homepage "https://github.com/pingdotgg/t3code"
  url "https://github.com/pingdotgg/t3code/archive/refs/tags/v0.1.17.tar.gz"
  sha256 "e30678dde4d3831b7133cf6e26f00b3b90298a079a415601725c13644d5cfbd2"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/t3-code-cli-v0.1.16-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "ed5b7286aa76df5bb16ec1c587b7fd21776082e2ae00b6760d76af90cc83844c"
  end

  depends_on "pnpm@10" => :build
  depends_on "node"

  resource "vite-plus-ohos" do
    url "https://registry.npmjs.org/@ohos-npm-ports/vite-plus/-/vite-plus-1.6.0-1.tgz"
    sha256 "12a059ca4a84ffe49cfc86f4ab7ad718cff6bf6e2e90a430377f807ca8b3de16"
  end

  # vite-plus-core bundles rolldown 1.2.19, while the workspace also installs
  # rc.17/1.3.4 for other apps, so package resolution finds a mismatched OHOS
  # binding. Stage the matching binding next to the loader.
  resource "rolldown-ohos" do
    url "https://registry.npmjs.org/@rolldown/binding-openharmony-arm64/-/binding-openharmony-arm64-1.2.19.tgz"
    sha256 "4d1579cfc81cdb8c0f652fdc1c5d7f98339ef5d1882c64a01d39d2ab5ace6ce7"
  end

  patch do
    file "Patches/t3-code-cli/0001-ohos-workspace-dependencies.patch"
  end

  deny_network_access! :test

  def install
    ENV["CI"] = "true"
    ENV["npm_config_manage_package_manager_versions"] = "false"
    ENV["T3CODE_WEB_SOURCEMAP"] = "0"
    pnpm = formula_opt_bin("pnpm@10")/"pnpm"

    # The workspace patch swaps packages for OHOS ports, so the checked-in
    # lockfile no longer matches; let pnpm resolve the patched workspace.
    system pnpm, "install", "--filter", "t3...", "--filter", "@t3tools/web...",
           "--no-frozen-lockfile", "--ignore-scripts", "--strict-peer-dependencies=false",
           "--reporter=append-only", "--store-dir", buildpath/".pnpm-store"

    cd "apps/web" do
      vite_plus = Pathname(Utils.safe_popen_read("node", "-p", "require.resolve('vite-plus/package.json')")).dirname
      resource("vite-plus-ohos").stage do
        cp "binding/vite-plus.openharmony-arm64.node", vite_plus/"binding/vite-plus.openharmony-arm64.node"
        Pathname.glob(buildpath/"node_modules/.pnpm/vite-plus@*/node_modules/vite-plus/binding").each do |binding_dir|
          cp "binding/vite-plus.openharmony-arm64.node", binding_dir/"vite-plus.openharmony-arm64.node"
        end
      end

      # The bundled rolldown loader tries this path before resolving the
      # package from node_modules, which points at another rolldown version.
      vite_core = Pathname(Utils.safe_popen_read("node", "-p", "require.resolve('vite/package.json')")).dirname
      resource("rolldown-ohos").stage do
        cp "rolldown-binding.openharmony-arm64.node",
           vite_core/"dist/rolldown/shared/rolldown-binding.openharmony-arm64.node"
      end
    end

    system "npm", "exec", "--yes", "--package=ohos-signpost@1.3.0", "--", "ohos-signpost"
    system pnpm, "--filter", "@t3tools/web", "build"
    system pnpm, "--filter", "t3", "build:bundle"

    client = buildpath/"apps/server/dist/client"
    client.mkpath
    cp_r (buildpath/"apps/web/dist").children, client

    # A hoisted node linker turns every package into a real directory instead
    # of the symlink farm the isolated linker creates; the deployed tree is
    # copied into an app package, and symlinks cannot survive that. The legacy
    # deploy re-resolves the workspace, so the shared workspace's patches that
    # do not belong to the t3 subgraph must not fail the check.
    staging = buildpath/"t3-deploy"
    system pnpm, "--filter", "t3", "deploy", "--prod", "--ignore-scripts", "--legacy",
           "--strict-peer-dependencies=false", "--node-linker=hoisted",
           "--config.allow-unused-patches=true", staging
    libexec.mkpath
    cp_r staging.children, libexec

    (bin/"t3").write <<~SH
      #!/bin/sh
      exec "#{formula_opt_bin("node")}/node" "#{libexec}/dist/bin.mjs" "$@"
    SH
    chmod 0755, bin/"t3"
  end

  test do
    assert_match "DESCRIPTION", shell_output("#{bin}/t3 --help")
    assert_path_exists libexec/"dist/client/index.html"
    assert_path_exists libexec/"node_modules/node-pty"
    assert_path_exists libexec/"node_modules/ffi-rs"
    # The deploy must be symlink-free so it can be copied into an app package;
    # only the conventional `.bin` shims may stay links (the packer skips them).
    assert_predicate libexec/"node_modules/node-pty", :directory?
    refute_predicate libexec/"node_modules/node-pty", :symlink?
    refute_predicate libexec/"node_modules/ffi-rs", :symlink?
    links = Pathname.glob("#{libexec}/**/*", File::FNM_DOTMATCH).select(&:symlink?)
    stray_links = links.reject { |path| path.parent.basename.to_s == ".bin" }
    assert_empty stray_links
  end
end
