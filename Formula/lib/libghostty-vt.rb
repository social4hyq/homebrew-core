class LibghosttyVt < Formula
  desc "Virtual terminal emulation library from Ghostty"
  homepage "https://ghostty.org/"
  url "https://github.com/ghostty-org/ghostty/archive/refs/tags/v1.4.0.tar.gz"
  sha256 "2e2a2516f9bea89a4991ad7c9401b77682eed366387a5b1d7c629472b5d11a43"
  license "MIT"

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/libghostty-vt-v1.4.0-r3"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "ac11c5e1b34903e527d4d343168ea1aadde5f2692b06a09613454707cb94c05c"
  end

  depends_on "zig" => :build

  resource "aro" do
    url "https://codeberg.org/ziglang/arocc/archive/d0c8c4d9c55daa7ef6e40cf0f630a5b5e900989b.tar.gz"
    sha256 "42f5ac4d1fb7c55ad4073dc462b02d485ace4da6d7fc29b35acfa99e28f2cb7d"
  end

  resource "pixels" do
    url "https://deps.files.ghostty.org/pixels-12207ff340169c7d40c570b4b6a97db614fe47e0d83b5801a932dcd44917424c8806.tar.gz"
    sha256 "55e83b16d091082502bf149bf457f31f42092c5982650e3ffbae7b48871bf11a"
  end

  resource "translate-c" do
    url "https://deps.files.ghostty.org/translate_c-02ff0c523fb92a38939b04d0145c4a9602a74d56.tar.gz"
    sha256 "e344433bcce14759529e58ea600e67d7c39846b1775b122f88db7cb4dad58591"
  end

  resource "uucode" do
    url "https://deps.files.ghostty.org/uucode-ea62149739404a73c202b48a33bf6dd2af4bd9b0.tar.gz"
    sha256 "f37c4071a217853450d084cb9c12b6d4b68f887eb9cb42fe77a84f86056eacbf"
  end

  resource "wuffs" do
    url "https://deps.files.ghostty.org/wuffs-7411f488fe2e2c205c3d3b3d28638b7356522930.tar.gz"
    sha256 "17877d346f7988651d6c62e45b2e3b05c86809a6442c5e34612374b2a9719a1c"
  end

  def install
    package_cache = buildpath/"zig-packages"
    {
      "aro"         => "aro-0.0.0-JSD1QtuBNwCASyBtNF3pqTl_W3oAJQGEVyFAtrBSE_Pa",
      "pixels"      => "N-V-__8AADYiAAB_80AWnH1AxXC0tql9thT-R-DYO1gBqTLc",
      "translate-c" => "translate_c-2.0.0-Q_BUWltOBwBYABF84EUL208pIFeUIwbBs29FmVBaafN5",
      "uucode"      => "uucode-0.2.0-ZZjBPoGFVgCiflJNFc6Io8xzC67B6PA5bUkk4LT0kCxg",
      "wuffs"       => "N-V-__8AAP5JWgCGP_AD0teWpa4krRvE9VPZzvviGdbmN4jI",
    }.each do |name, package_hash|
      resource(name).stage package_cache/package_hash
    end

    ENV["ZIG_GLOBAL_CACHE_DIR"] = buildpath/"zig-cache"
    system "zig", "build", "--system", package_cache, "-Demit-lib-vt", "-Dsimd=false", "-Demit-themes=false",
           "-Dtarget=aarch64-linux-ohos", "-Doptimize=ReleaseFast", "--prefix", prefix
  end

  test do
    (testpath/"terminal.c").write <<~'C'
      #include <assert.h>
      #include <stdio.h>
      #include <ghostty/vt.h>

      int main(void) {
        GhosttyTerminal terminal;
        assert(ghostty_terminal_new(NULL, &terminal, 80, 24) == GHOSTTY_SUCCESS);
        const char input[] = "\033[3;5H\033[31m\xe4\xb8\xad\033[0m";
        ghostty_terminal_vt_write(terminal, (const uint8_t *)input, sizeof(input) - 1);
        uint16_t column, row;
        assert(ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_X, &column) == GHOSTTY_SUCCESS);
        assert(ghostty_terminal_get(terminal, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &row) == GHOSTTY_SUCCESS);
        assert(column == 6 && row == 2);

        GhosttyFormatterTerminalOptions options = GHOSTTY_INIT_SIZED(GhosttyFormatterTerminalOptions);
        options.emit = GHOSTTY_FORMATTER_FORMAT_VT;
        options.trim = true;
        GhosttyFormatter formatter;
        assert(ghostty_formatter_terminal_new(NULL, &formatter, terminal, options) == GHOSTTY_SUCCESS);
        uint8_t *output;
        size_t length;
        assert(ghostty_formatter_format_alloc(formatter, NULL, &output, &length) == GHOSTTY_SUCCESS);
        assert(fwrite(output, 1, length, stdout) == length);
        ghostty_free(NULL, output, length);
        ghostty_formatter_free(formatter);
        ghostty_terminal_free(terminal);
      }
    C
    system ENV.cc, "terminal.c", "-I#{include}", "-L#{lib}", "-Wl,-rpath,#{lib}", "-lghostty-vt", "-o", "terminal"
    assert_equal "\r\n\r\n\e[4C\e[0m\e[38;5;1m中\e[0m", shell_output("./terminal")
  end
end
