class Photocraft < Formula
  desc "Headless CLI for PhotoCraft image editor"
  homepage "https://github.com/storytold/photocraft"
  url "https://github.com/storytold/photocraft/archive/refs/tags/v0.25.0.tar.gz"
  sha256 "7e19198dbe861d37eab1e6db35108c2bedc435091d3cf21a90c3b317886935d5"
  license any_of: ["MIT", "Apache-2.0"]

  livecheck do
    url :stable
    strategy :github_latest
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/photocraft-v0.25.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "90ec3e7ab46a41b5fa13df69ec23a02f55dfcaf53e65b1c040d3233e972abd7f"
  end

  depends_on "rust" => :build

  def install
    # Official macOS and Linux builds enable the optional heif decoder.
    system "cargo", "install", *std_cargo_args(path: "apps/photocraft-cli"), "--features", "heif"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/photocraft-cli --version")
    assert_match "commands", shell_output("#{bin}/photocraft-cli --help")
  end
end
