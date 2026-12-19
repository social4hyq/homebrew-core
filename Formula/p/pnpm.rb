class Pnpm < Formula
  desc "Fast, disk space efficient package manager"
  homepage "https://pnpm.io/"
  url "https://github.com/pnpm/pnpm/archive/refs/tags/v12.29.0.tar.gz"
  sha256 "b625af82df0424c4e5ce68de25417c2b35de4fba5980d70112e00bac04a2f946"
  license "MIT"
  revision 2
  compatibility_version 1
  head "https://github.com/pnpm/pnpm.git", branch: "main"

  livecheck do
    url "https://registry.npmjs.org/pnpm/latest"
    strategy :json do |json|
      json["version"]
    end
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/pnpm-v12.29.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "ad63b03e98fd127ac122384ec4094a7c56e4cd4e6c41a704479a1f173854beea"
  end

  # OpenHarmony: aws-lc-sys in pnpm's dependency tree builds via cmake and
  # probes system libs, so these have to be declared explicitly here.
  depends_on "cmake" => :build if OS.ohos?
  depends_on "node" => :build
  depends_on "pkgconf" => :build if OS.ohos?
  depends_on "rust" => :build

  conflicts_with "corepack", because: "both install `pnpm` and `pnpx` binaries" unless OS.ohos?

  if OS.ohos?
    # OpenHarmony is "linux" to Rust but "openharmony" to Node. Report Node's
    # platform name so pnpm's default platform selection matches napi-rs loaders.
    patch do
      file "Patches/pnpm/0001-host-platform-openharmony.patch"
    end

    # OpenHarmony mounts /tmp read-only, so process-shared lock directories must
    # live in the per-application cache directory instead.
    patch do
      file "Patches/pnpm/0002-use-ohos-tempdir.patch"
    end
  end

  deny_network_access!

  def fetch
    rm ".cargo/config.toml"
    system "cargo", "fetch", *std_cargo_fetch_args
    cd "pnpm/esm-loader" do
      inreplace "package.json" do |s|
        s.gsub! '"enhanced-resolve": "catalog:"', '"enhanced-resolve": "5.26.0"'
        s.gsub! '"esbuild": "catalog:"', '"esbuild": "0.28.2"'
      end
      # OpenHarmony has no esbuild formula, so keep npm's optional
      # @esbuild/openharmony-arm64 binary instead of omitting it.
      system "npm", "install", "--workspaces=false",
                    *std_npm_args(prefix: false)
    end
  end

  def install
    # Work around superenv breaking aws-lc-sys `-O0` needed to build CPU Jitter RNG
    ENV["AWS_LC_SYS_NO_JITTER_ENTROPY"] = "1" if OS.ohos?

    system "node", "pnpm/esm-loader/scripts/bundle-runtime.mjs"

    system "cargo", "install", *std_cargo_args(path: "pnpm/crates/cli")

    # Upstream ships these beside the binary as shell scripts rather than
    # symlinks: the `dlx` injection for `pnpx`/`pnx` matches on the name of
    # the resolved `current_exe`, which a symlink would report as `pnpm`.
    { "pn" => [], "pnpx" => ["dlx"], "pnx" => ["dlx"] }.each do |name, args|
      (bin/name).write_env_script opt_bin/"pnpm", *args, {}
    end

    generate_completions_from_executable(bin/"pnpm", "completion")
  end

  test do
    # `pnpm init` writes a `packageManager` pin naming this exact pnpm, and
    # every later invocation resolves that pin against the registry, so
    # anything that must run without network has to come first.
    assert_match version.to_s, shell_output("#{bin}/pn --version")

    system bin/"pnpm", "init"
    assert_path_exists testpath/"package.json", "package.json must exist"
  end
end
