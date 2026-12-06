class HishellFont < Formula
  desc "Install and configure a Nerd Font (nerd-fonts.com) for hishell's terminal"
  homepage "https://github.com/social4hyq/ohos-hishell-font"
  url "https://github.com/social4hyq/homebrew-core/archive/97695315840cf9f5598bcb8be779c24125367d88.tar.gz"
  version "0.1.0"
  sha256 "8faf9036505fb709d91dfa6ee99748be7b4e6a4c760d7c9c1e9f26eb21b43beb"
  license "MIT"
  revision 3

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/hishell-font-v0.1.0-r6"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "efbee3ea1f93332c1b67631307c7b6f8eafdb3ba01ffe2f31427e285aa001203"
  end

  # hishell (Alacritty OHOS port) resolves fonts via bundled fontconfig — there's no
  # UI-level font picker, the toml [font.normal] regex only matches digits. This tool
  # installs a Nerd Font and writes the fontconfig conf.d rule. fc-match/gnu-tar/xz
  # are runtime deps (this formula only builds a JS bundle).
  depends_on "bun"
  depends_on "fontconfig"
  depends_on "gnu-tar"
  depends_on "xz"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/hishell-font/LICENSE
    Resources/hishell-font/package.json
    Resources/hishell-font/src/cli-args.ts
    Resources/hishell-font/src/cli.ts
    Resources/hishell-font/src/doctor.ts
    Resources/hishell-font/src/download.ts
    Resources/hishell-font/src/fcconfig.ts
    Resources/hishell-font/src/fontinstall.ts
    Resources/hishell-font/src/nerdfonts-release-v3.5.0.json
    Resources/hishell-font/src/paths.ts
    Resources/hishell-font/src/release.ts
    Resources/hishell-font/src/theme.ts
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"hishell-font"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/hishell-font"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    system "bun", "build", "--target=bun", "--outfile", staged/"hishell-font.js", staged/"src/cli.ts"
    libexec.install staged/"hishell-font.js"

    bin_paths = [formula_opt_bin("fontconfig"), formula_opt_bin("gnu-tar"), formula_opt_bin("xz")].join(":") +
                ":$PATH"
    (bin/"hishell-font").write_env_script(
      formula_opt_bin("bun")/"bun",
      opt_libexec/"hishell-font.js",
      "PATH" => bin_paths,
    )
    chmod 0755, bin/"hishell-font"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/hishell-font --version 2>&1")
    # `doctor` is local-only (no network). Exit code varies by machine,
    # so only assert the header line.
    assert_match "hishell-font doctor", shell_output("#{bin}/hishell-font doctor 2>&1", 1)
  end
end
