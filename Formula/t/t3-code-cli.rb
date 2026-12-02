class T3CodeCli < Formula
  desc "CLI and local server for the T3 Code coding agent"
  homepage "https://github.com/pingdotgg/t3code"
  url "https://github.com/pingdotgg/t3code/archive/refs/tags/v0.1.13.tar.gz"
  sha256 "4a4de056c9f9dd4424a5cf6e7914e62ae76c5dbfa0cbeef117f6ea5a185a0b95"
  license "MIT"

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/t3-code-cli-v0.1.13-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "adc2ed578af91ce56ded0ede6e565cb8b1e27954fdba9064f88d7934c34608d6"
  end

  depends_on "pnpm@10" => :build
  depends_on "node"

  resource "vite-plus-ohos" do
    url "https://registry.npmjs.org/@ohos-npm-ports/vite-plus/-/vite-plus-1.6.0-1.tgz"
    sha256 "12a059ca4a84ffe49cfc86f4ab7ad718cff6bf6e2e90a430377f807ca8b3de16"
  end

  patch do
    file "Patches/t3-code-cli/0001-ohos-workspace-dependencies.patch"
  end

  def install
    ENV["CI"] = "true"
    ENV["npm_config_manage_package_manager_versions"] = "false"
    ENV["T3CODE_WEB_SOURCEMAP"] = "0"
    pnpm = formula_opt_bin("pnpm@10")/"pnpm"

    system pnpm, "install", "--filter", "t3...", "--filter", "@t3tools/web...",
           "--no-frozen-lockfile", "--ignore-scripts", "--strict-peer-dependencies=false",
           "--reporter=append-only", "--store-dir", buildpath/".pnpm-store"

    cd "apps/web" do
      vite_plus = Pathname(Utils.safe_popen_read("node", "-p", "require.resolve('vite-plus/package.json')")).dirname
      resource("vite-plus-ohos").stage do
        cp "binding/vite-plus.openharmony-arm64.node", vite_plus/"binding/vite-plus.openharmony-arm64.node"
      end
    end

    system "npm", "exec", "--yes", "--package=ohos-signpost@1.3.0", "--", "ohos-signpost"
    system pnpm, "--filter", "@t3tools/web", "build"
    system pnpm, "--filter", "t3", "build:bundle"

    client = buildpath/"apps/server/dist/client"
    client.mkpath
    cp_r (buildpath/"apps/web/dist").children, client

    staging = buildpath/"t3-deploy"
    system pnpm, "--filter", "t3", "deploy", "--prod", "--ignore-scripts", "--legacy",
           "--strict-peer-dependencies=false", staging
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
  end
end
