class HerdrCore < Formula
  desc "Terminal and agent core behind the Herdr desktop app"
  homepage "https://herdr.dev"
  url "https://github.com/herdrdev/herdr-core/archive/refs/tags/v0.1.22.tar.gz"
  sha256 "f85c123cddca40e8e4fae7ea1b416fe8a022323ea956862759a9750f76154b53"
  license "Apache-2.0"
  revision 2
  head "https://github.com/herdrdev/herdr-core.git", branch: "master"

  livecheck do
    url :head
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/herdr-core-v0.1.22-r2"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "1d2a6b631665cd65734629e69eb3dc552bb4c28e8f6af7d8e4d02e3792f0e696"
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
    # All hc invocations (the control CLI, brew's post_install, and the HAP
    # bridge service) must resolve the same socket. Two OHOS facts drive this:
    #  - the user-storage mount holding $HOME refuses socket nodes (bind fails
    #    with EPERM), and brew-services launches the bridge with TMPDIR=$HOME;
    #  - /run/user/<uid> does not exist, so XDG_RUNTIME_DIR is often unset.
    # Strategy: reuse a socket that already exists (TMPDIR, XDG_RUNTIME_DIR,
    # then /tmp), so a running core is found regardless of the caller's env.
    # When none exists, prefer $TMPDIR unless it sits under $HOME; on OHOS that
    # means /tmp, the one location guaranteed to accept socket nodes. The core
    # creates the directory and binds the socket itself.
    (bin/"hc").write <<~SH
      #!/bin/sh
      if [ -z "${HC_SOCKET:-}" ]; then
        session="${HC_SESSION:-default}"
        rel="herdr-core/${session}.sock"
        socket=""
        for base in "${TMPDIR:-}" "${XDG_RUNTIME_DIR:-}" /tmp; do
          if [ -n "$base" ] && [ -S "$base/$rel" ]; then
            socket="$base/$rel"
            break
          fi
        done
        if [ -z "$socket" ]; then
          base="${TMPDIR:-/tmp}"
          case "$base" in
            "$HOME"|"$HOME"/*) base=/tmp ;;
          esac
          socket="$base/$rel"
        fi
        HC_SOCKET="$socket"
        export HC_SOCKET
      fi
      exec "#{bin}/herdr-core" "$@"
    SH
    chmod 0755, bin/"hc"
  end

  def caveats
    <<~EOS
      The core binds its socket under $TMPDIR: on OHOS the user-storage mount
      holding $HOME cannot hold socket files. `hc` reuses the running core's
      socket and falls back to $TMPDIR; set HC_SOCKET to override it.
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
    # A shell that later gets XDG_RUNTIME_DIR must still find the core that was
    # started without it (brew's post_install has none).
    (testpath/"run").mkpath
    ENV["XDG_RUNTIME_DIR"] = (testpath/"run").to_s
    ENV.delete("HC_SOCKET")
    assert_match version.to_s, shell_output("#{bin}/hc server status")

    # OHOS: the user-storage mount holding $HOME refuses socket nodes, and
    # brew-services launches the HAP bridge with TMPDIR=$HOME. With no live
    # core, the wrapper must fall back to /tmp when TMPDIR sits under HOME.
    script = (bin/"hc").read
    assert_includes script, "base=/tmp"
    assert_includes script, 'for base in "${TMPDIR:-}" "${XDG_RUNTIME_DIR:-}" /tmp'
    assert_includes script, '"$HOME"|"$HOME"/*)'
    ENV["HOME"] = (testpath/"home2").to_s
    ENV["TMPDIR"] = (testpath/"home2/sub").to_s # under HOME -> must fall back
    ENV["HC_SESSION"] = "brew-test-fallback"
    ENV.delete("XDG_RUNTIME_DIR")
    ENV.delete("HC_SOCKET")
    assert_equal "hi", shell_output("#{bin}/hc run echo hi").strip
    # Without the fallback the core would bind under HOME; refuting that path
    # while the core starts proves the socket went to the /tmp fallback.
    refute_path_exists(testpath/"home2/sub/herdr-core/brew-test-fallback.sock")
  ensure
    system bin/"hc", "server", "stop"
  end
end
