class HerdrCore < Formula
  desc "Terminal and agent core behind the Herdr desktop app"
  homepage "https://herdr.dev"
  url "https://github.com/herdrdev/herdr-core/archive/refs/tags/v0.1.23.tar.gz"
  sha256 "1f37912409e40df1214345201cd7cbe74cc6e429ed093864125cbde6d10595cd"
  license "Apache-2.0"
  revision 1
  head "https://github.com/herdrdev/herdr-core.git", branch: "master"

  livecheck do
    url :head
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/herdr-core-v0.1.23-r2"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "d2c0c7cd89c328dd082c1c7c15468978571488636643475356c621c520aca6e6"
  end

  depends_on "rust" => :build
  depends_on "zig@0.16" => :build

  # The ghostty-vt crate builds libghostty-vt from the vendor/ghostty submodule,
  # which GitHub archives leave out; its simdutf package only requests PIC for
  # musl/android/freebsd, so the OHOS ABI fails to link the shared vt library
  # with R_AARCH64_ABS64 relocation errors.
  resource "ghostty" do
    url "https://github.com/ghostty-org/ghostty/archive/1e5cdb865807abc990181efb8ebfa9122955cce2.tar.gz"
    sha256 "3157b5a1ddc11040763a772a154b709ed7939a9626c3d1cd9207ebbab3fd2811"

    patch do
      file "Patches/herdr-core/0002-simdutf-pic-ohos.patch"
    end
  end

  # OHOS: the user-storage mount holding $HOME refuses socket nodes and there is
  # no /run/user/<uid>, so the core cannot bind its socket until it falls back
  # to $TMPDIR (an app data dir).
  patch do
    file "Patches/herdr-core/0001-endpoints-ohos-tmpdir.patch"
  end

  # OHOS: the kernel accepts TIOCSWINSZ but never delivers SIGWINCH to the
  # foreground process group, so a pane resize leaves Node/Python programs and
  # TUIs drawing for the old size. Signal the foreground group after resizing.
  patch do
    file "Patches/herdr-core/0003-pty-resize-notify-winch.patch"
  end

  # OHOS: the kernel's edge-triggered epoll can drop a socket's readable event,
  # so tokio stops reading a client: a viewer's CREDIT frames go unread and its
  # output stream stalls for good after a burst of terminal output. Read client
  # sockets on a thread that waits with poll(2) instead.
  patch do
    file "Patches/herdr-core/0004-client-read-without-epoll-edge.patch"
  end

  # OHOS: the same edge-triggered epoll can drop a socket's writable event, so
  # a write to a viewer that reads slower than the core sends waits forever
  # once the socket fills, and that viewer's output stream stops. Write client
  # sockets directly and wait for room with poll(2) on a thread instead.
  patch do
    file "Patches/herdr-core/0005-client-write-without-epoll-edge.patch"
  end

  def install
    resource("ghostty").stage(buildpath/"vendor/ghostty")
    system "cargo", "install", *std_cargo_args(path: "crates/herdr-core")
    # `hc` and the HAP bridge are both host processes: the bridge service is
    # started from the shell (brew services or herdr-bridge), so it inherits
    # the same TMPDIR and the two only need to derive the same socket path.
    # An unset TMPDIR, or one under $HOME (that user-storage mount refuses
    # socket nodes), falls back to /tmp. The core creates the directory and
    # binds the socket itself.
    (bin/"hc").write <<~SH
      #!/bin/sh
      if [ -z "${HC_SOCKET:-}" ]; then
        : "${TMPDIR:=/tmp}"
        case "$TMPDIR" in
          "$HOME"|"$HOME"/*) TMPDIR=/tmp ;;
        esac
        HC_SOCKET="${TMPDIR}/herdr-core/${HC_SESSION:-default}.sock"
        export TMPDIR HC_SOCKET
      fi
      exec "#{bin}/herdr-core" "$@"
    SH
    chmod 0755, bin/"hc"
  end

  def caveats
    <<~EOS
      The core and `hc` share $TMPDIR. The HAP bridge is a host process and
      inherits the TMPDIR of the shell that starts it: start `brew services` or
      `herdr-bridge` from a shell with the same TMPDIR as your terminals, and
      restart it after changing TMPDIR. An unset $TMPDIR, or one under $HOME
      (that user-storage mount cannot hold socket files), falls back to /tmp.
      Set HC_SOCKET to override the socket.
      Terminals keep running after the shell that started them closes;
      `hc server stop` ends them.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/hc --version")

    ENV["HOME"] = (testpath/"home").to_s
    ENV["XDG_STATE_HOME"] = (testpath/"state").to_s
    ENV["XDG_CONFIG_HOME"] = (testpath/"config").to_s
    ENV["HC_SESSION"] = "brew-test"
    ENV.delete("XDG_RUNTIME_DIR")
    ENV.delete("HC_SOCKET")
    ENV["TMPDIR"] = (testpath/"tmp").to_s if ENV["TMPDIR"].to_s.empty?
    tmpdir = Pathname(ENV.fetch("TMPDIR"))

    assert_equal "hi", shell_output("#{bin}/hc run echo hi").strip
    # The core's socket follows $TMPDIR: the OHOS user-storage mount cannot hold
    # socket nodes and /run/user/<uid> does not exist.
    assert_path_exists tmpdir/"herdr-core/brew-test.sock"
    # hc derives HC_SOCKET from TMPDIR on every call, so a later
    # XDG_RUNTIME_DIR must not move it away from the core started above.
    (testpath/"run").mkpath
    ENV["XDG_RUNTIME_DIR"] = (testpath/"run").to_s
    ENV.delete("HC_SOCKET")
    assert_match version.to_s, shell_output("#{bin}/hc server status")

    # Stop the first core before changing the environment: sessions are
    # independent cores, and the fallback case below uses its own session.
    system bin/"hc", "server", "stop"

    # OHOS: the user-storage mount holding $HOME refuses socket nodes. With
    # no live core, the wrapper must fall back to /tmp when TMPDIR sits under
    # HOME; refuting the HOME path while the core starts proves it.
    ENV["HOME"] = (testpath/"home2").to_s
    ENV["TMPDIR"] = (testpath/"home2/sub").to_s # under HOME -> must fall back
    ENV["HC_SESSION"] = "brew-test-fallback"
    ENV.delete("XDG_RUNTIME_DIR")
    ENV.delete("HC_SOCKET")
    assert_equal "hi", shell_output("#{bin}/hc run echo hi").strip
    refute_path_exists(testpath/"home2/sub/herdr-core/brew-test-fallback.sock")
  ensure
    system bin/"hc", "server", "stop"
  end
end
