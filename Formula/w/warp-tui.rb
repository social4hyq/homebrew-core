class WarpTui < Formula
  desc "Warp agent TUI (experimental development snapshot)"
  homepage "https://github.com/warpdotdev/warp"
  url "https://github.com/warpdotdev/warp/archive/8bf2b55477e2449fe34adbfa03e774706fa45a86.tar.gz"
  version "0.2026.12.13.dev-8bf2b55"
  sha256 "5fcb9fcd922930248afae517bcd117340b09073ffca46cc11c19cd6b03a98490"
  license "AGPL-3.0-only"
  revision 1

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/warp-tui-v0.2026.12.13.dev-8bf2b55-r2"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "58d8b72ebbe834e46394d00b12b0e91d177c47f0392073f8de4ae2484a4cc6d5"
  end

  depends_on "cmake" => :build
  depends_on "ohos-sdk" => :build
  depends_on "protobuf" => :build
  depends_on "rust" => :build
  depends_on "gettext"

  resource "bert-tiny-v3" do
    url "https://media.githubusercontent.com/media/warpdotdev/warp/8bf2b55477e2449fe34adbfa03e774706fa45a86/crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
    sha256 "d649a9cf72bb8c188cea7f290290f12e3a3ac4031469cd5144f17a500b46b166"
  end

  resource "candle-core" do
    url "https://static.crates.io/crates/candle-core/candle-core-0.11.1.crate"
    sha256 "d11c8be87cfbaef9ebb62fb3f850d1fc8e00cc1d11d393fdbe55a4d5c2cdb325"
  end

  resource "nix" do
    url "https://static.crates.io/crates/nix/nix-0.26.4.crate"
    sha256 "598beaf3cc6fdd9a5dfb1630c2800c7acd31df7aaf0f565796fba2b53ca1af1b"
  end

  patch do
    file "Patches/warp-tui/0001-nix-0.26-source.patch"
  end

  patch do
    file "Patches/warp-tui/0003-candle-core-source.patch"
  end

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    (buildpath/"vendor").mkpath
    resource("candle-core").stage do
      system "patch", "-p1", "-i", tap_root/"Patches/warp-tui/0004-candle-core-ohos-affinity.patch"
      cp_r ".", buildpath/"vendor/candle-core"
    end
    resource("nix").stage do
      system "patch", "-p1", "-i", tap_root/"Patches/warp-tui/0002-nix-0.26-ohos.patch"
      cp_r ".", buildpath/"vendor/nix"
    end
    resource("bert-tiny-v3").stage do
      cp "bert_tiny_v3.onnx", buildpath/"crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
    end
    ENV["GIT_RELEASE_TAG"] = "v#{version}"
    ENV["GETTEXT_DIR"] = formula_opt_prefix("gettext")
    ENV["OHOS_NDK_HOME"] = formula_opt_prefix("ohos-sdk")
    if OS.ohos?
      # Limit compiler memory in the OHOS CI container.
      ENV["CARGO_PROFILE_RELEASE_CLI_CODEGEN_UNITS"] = "2"
      ENV["CARGO_PROFILE_RELEASE_CLI_DEBUG"] = "false"
      ENV["CARGO_PROFILE_RELEASE_CLI_LTO"] = "off"
    end
    system "cargo", "install", *std_cargo_args(path: "crates/warp_tui", features: "standalone"),
           "--bin", "warp-tui-oss", "--profile", "release-cli"

    libexec.install bin/"warp-tui-oss"
    (libexec/"resources").mkpath
    cp_r "resources/bundled", libexec/"resources/bundled"
    system libexec/"warp-tui-oss", "dump-settings-schema", libexec/"resources/settings_schema.json"
    bin.install_symlink "../libexec/warp-tui-oss" => "warp-tui"
  end

  test do
    assert_equal "v#{version}", shell_output("#{bin}/warp-tui --version").strip
    assert_path_exists libexec/"resources/bundled"
    assert_path_exists libexec/"resources/settings_schema.json"
  end
end
