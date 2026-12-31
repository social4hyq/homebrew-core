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
