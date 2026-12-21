class HerdrCore < Formula
  desc "Terminal and agent core behind the Herdr desktop app"
  homepage "https://herdr.dev"
  url "https://github.com/herdrdev/herdr-core/archive/refs/tags/v0.1.23.tar.gz"
  sha256 "1f37912409e40df1214345201cd7cbe74cc6e429ed093864125cbde6d10595cd"
  license "Apache-2.0"
  revision 10
  head "https://github.com/herdrdev/herdr-core.git", branch: "master"

  livecheck do
    url :head
    regex(/^v?(\d+(?:\.\d+)+)$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/herdr-core-v0.1.23-r11"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "63ce168fdddff08ff4df2a230cf81a142d2f733dd7ebd9a1ec1a07e40cf40550"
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

  # OHOS: edge-triggered epoll can drop socket readable/writable events and
  # poll(2) wakeups can also go missing, stalling CREDIT frames or slow viewers
  # for good. Wrap both client socket halves with direct non-blocking recv/send
  # and a 100ms tokio sleep watchdog instead of spawning per-connection threads.
  patch do
    file "Patches/herdr-core/0004-client-io-without-epoll-edge.patch"
  end

  # A holder in Harbor hands supervision back to the service manager.
  patch do
    file "Patches/herdr-core/0005-harbor-holder-supervision.patch"
  end

  patch do
    file "Patches/herdr-core/0006-harbor-import-resume-state.patch"
  end

  patch do
    file "Patches/herdr-core/0007-harbor-provider-support.patch"
  end

  # OHOS: Harbor runs the managed core with umask 077 so its state stays
  # private, and terminal children inherited it. On user storage a 0700/0600
  # file or directory is owned by 20001006:file_manager and cannot be reopened
  # by the Harbor UID that created it (OpenCode locks, agy/Kimi session dirs).
  # Give PTY children the platform's normal group-writable umask.
  patch do
    file "Patches/herdr-core/0008-ohos-terminal-umask.patch"
  end

  # OHOS: procfs mounted with hidepid=invisible hides non-dumpable processes
  # from the Harbor UID, so the core could not verify OSC 7577 resume reports
  # from hardened CLIs. Fall back to the kernel's session and liveness checks
  # when a process is hidden from /proc.
  patch do
    file "Patches/herdr-core/0009-ohos-resume-hidden-process.patch"
  end

  # A kept terminal's OSC 7577 record is consumed when the program is
  # restored. Programs without native reporting then have no record for the
  # next loss, so the resume helper announces itself before exec'ing them.
  patch do
    file "Patches/herdr-core/0010-ohos-resume-helper-reannounce.patch"
  end

  RESOURCE_FILES = %w[
    Resources/herdr-core/herdr-core-service
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }

    resource("ghostty").stage(buildpath/"vendor/ghostty")
    system "cargo", "install", *std_cargo_args(path: "crates/herdr-core")
    libexec.mkpath
    RESOURCE_FILES.each { |file| cp tap_root/file, libexec }
    chmod 0755, libexec/"herdr-core-service"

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

  service do
    run [opt_libexec/"herdr-core-service", "/data/storage/el2/base/files/herdr-core-service",
         "/data/storage/el2/base/cache/herdr-core-service"]
    keep_alive true
    restart_delay 1
  end

  def caveats
    <<~EOS
      The core binds its socket under $TMPDIR; set HC_SOCKET to override it.
      `hc server stop` ends terminals kept alive by the core.

      To run a dedicated core with the Harbor desktop service manager:
        brew-services start herdr-core

      Restart the managed core with `brew-services restart herdr-core`.
      The holder keeps live terminals available while the core is stopped.
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/hc --version")
    assert_predicate libexec/"herdr-core-service", :executable?
    assert_match "ExecStart=\"#{opt_libexec}/herdr-core-service\"", service.to_systemd_unit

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
