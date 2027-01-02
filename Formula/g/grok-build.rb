class GrokBuild < Formula
  desc "SpaceXAI's terminal-based AI coding agent harness and TUI"
  homepage "https://github.com/xai-org/grok-build"
  url "https://github.com/xai-org/grok-build/archive/2bdd1d6a6369de0e8c68132ea4539e9abd9e14a8.tar.gz"
  version "1.0.45"
  sha256 "c473efb5868aaeefe536548109f90f025393376637dd41821c1e9aa86837acb8"
  license "Apache-2.0"

  depends_on "cmake" => :build
  depends_on "ohos-sdk" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build

  resource "nix" do
    url "https://static.crates.io/crates/nix/nix-0.26.4.crate"
    sha256 "598beaf3cc6fdd9a5dfb1630c2800c7acd31df7aaf0f565796fba2b53ca1af1b"

    patch do
      file "Patches/grok-build/0002-nix-0.26-ohos.patch"
    end
  end

  resource "sqlite-vec" do
    url "https://static.crates.io/crates/sqlite-vec/sqlite-vec-0.1.7-alpha.2.crate"
    sha256 "2388d9b97b32baa48a059df2f15a9bb49217fa1f9fb076e98c89e8fc02c8f2c4"

    patch do
      file "Patches/grok-build/0003-sqlite-vec-ohos.patch"
    end
  end

  # OHOS: redirect nix 0.26 and sqlite-vec to patched vendored copies.
  patch do
    file "Patches/grok-build/0001-vendor-ohos-crates.patch"
  end

  # OHOS: open URLs via /bin/aa browser ability instead of xdg-open.
  patch do
    file "Patches/grok-build/0004-link-opener-ohos.patch"
  end

  def install
    resource("nix").stage(buildpath/"vendor/nix")
    resource("sqlite-vec").stage(buildpath/"vendor/sqlite-vec")

    ENV["PROTOC"] = formula_opt_prefix("protobuf")/"bin/protoc"
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk")

    # Disable jemalloc on OHOS (use system malloc) while keeping stock + sandbox-enforce.
    system "cargo", "install",
           "--no-default-features",
           "--features", "stock,sandbox-enforce",
           *std_cargo_args(path: "crates/codegen/xai-grok-pager-bin")

    libexec.install bin/"xai-grok-pager"
    bin.install_symlink "../libexec/xai-grok-pager" => "grok"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/grok --version")
    assert_match "grok", shell_output("#{bin}/grok --help")
  end
end
