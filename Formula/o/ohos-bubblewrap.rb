class OhosBubblewrap < Formula
  desc "Seccomp-net and LD_PRELOAD bwrap shim for HarmonyOS PC"
  homepage "https://github.com/containers/bubblewrap"
  url "https://github.com/containers/bubblewrap/releases/download/v0.11.0/bubblewrap-0.11.0.tar.xz"
  sha256 "988fd6b232dafa04b8b8198723efeaccdb3c6aa9c1c7936219d5791a8b7a8646"
  license "LGPL-2.0-or-later"
  revision 3

  livecheck do
    skip "Compatibility shim, version tracks the emulated bubblewrap release"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-bubblewrap-v0.11.0-r3"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "195f35d73190f77f2a248633879c33c79a9e0b30f868a2b494d5efc18ad9ac42"
  end

  depends_on "ohos-sdk" => :build

  conflicts_with "bubblewrap", because: "both install a `bwrap` executable"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/ohos-bubblewrap/src/bwrap.c
    Resources/ohos-bubblewrap/src/bwrap_fs.c
  ].freeze

  # HarmonyOS seccomp blocks unshare/clone(CLONE_NEW*), setns, chroot, mount,
  # and landlock with SIGSYS, and blocks ptrace with EACCES, so real Linux
  # namespaces cannot be created. This shim enforces what HongMeng Kernel
  # allows (PR_SET_NO_NEW_PRIVS, PR_SET_PDEATHSIG, PR_SET_CHILD_SUBREAPER,
  # capset/PR_CAP_AMBIENT capability dropping, --seccomp/--add-seccomp-fd,
  # seccomp-BPF blocking of io_uring/ptrace/process_vm_*/kcmp/TIOCSTI, and an
  # AF_UNIX-only socket allowlist for --unshare-net) plus an LD_PRELOAD policy
  # library (bind/ro-bind/tmpfs/overlayfs, virtual cwd, UTS hostname, /proc PID
  # filtering, and static ELF detection) for dynamically linked binaries.
  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"ohos-bubblewrap"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/ohos-bubblewrap"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    clang = formula_opt_bin("ohos-sdk")/"clang"
    system clang, "-O2", "-Wall", "-Wextra",
           "-DBWRAP_VERSION=\"#{version}\"",
           "-o", staged/"bwrap",
           staged/"src/bwrap.c"
    bin.install staged/"bwrap"

    system clang, "-shared", "-fPIC", "-O2", "-Wall", "-Wextra", "-pthread",
           "-o", staged/"libohos_bwrap_fs.so",
           staged/"src/bwrap_fs.c",
           "-ldl"
    lib.install staged/"libohos_bwrap_fs.so"
  end

  def caveats
    <<~EOS
      This is NOT full bubblewrap. HarmonyOS blocks unshare/clone(CLONE_NEW*),
      setns, chroot, mount, landlock, and ptrace, so kernel mount/PID/user/UTS
      namespaces cannot be created.
      Kernel-enforced here: PR_SET_NO_NEW_PRIVS, PR_SET_PDEATHSIG (--die-with-parent),
      PR_SET_CHILD_SUBREAPER, capset/PR_CAP_AMBIENT capability dropping (--cap-add/
      --cap-drop), --seccomp/--add-seccomp-fd, seccomp-BPF blocking of io_uring/
      ptrace/process_vm_*/kcmp/TIOCSTI, and AF_UNIX-only socket allowlisting for
      --unshare-net.
      User-space enforced (LD_PRELOAD): --ro-bind, --bind, --tmpfs, --overlay/
      --tmp-overlay/--ro-overlay, --bind-data/--ro-bind-data/--file, virtual cwd,
      --hostname, /proc PID filtering for --unshare-pid, and path denial for
      unmounted paths. Static binaries or raw syscalls bypass LD_PRELOAD (set
      OHOS_BWRAP_STATIC_POLICY=deny to refuse static ELF execution), so do not
      rely on filesystem rules against untrusted binaries.
    EOS
  end

  test do
    assert_path_exists lib/"libohos_bwrap_fs.so"
    assert_match "ohos seccomp+preload shim", shell_output("#{bin}/bwrap --version")
    assert_match "--argv0", shell_output("#{bin}/bwrap --help")

    rw_dir = testpath/"rw"
    ro_dir = testpath/"ro"
    lower_dir = testpath/"lower"
    rw_dir.mkpath
    ro_dir.mkpath
    lower_dir.mkpath
    (ro_dir/"keep").write("ok")
    (lower_dir/"base.txt").write("base\n")
    (lower_dir/"drop.txt").write("drop\n")

    out = shell_output(
      "#{bin}/bwrap --unshare-all --ro-bind / / --dev /dev --ro-bind #{ro_dir} #{ro_dir} " \
      "--bind #{rw_dir} #{rw_dir} --tmpfs /vtmp --setenv BWRAP_T ok --chdir /vtmp -- " \
      "sh -c 'echo $BWRAP_T; pwd; echo w > #{rw_dir}/out; echo t > t.txt; cat t.txt'",
    )
    assert_equal "ok\n/vtmp\nt\n", out
    assert_equal "w\n", (rw_dir/"out").read

    ro_rc = shell_output(
      "#{bin}/bwrap --ro-bind / / --dev /dev --ro-bind #{ro_dir} #{ro_dir} -- " \
      "sh -c 'echo bad > #{ro_dir}/fail 2>/dev/null'; echo $?",
    ).strip
    assert_equal "1", ro_rc
    refute_path_exists ro_dir/"fail"

    # Symlink, dangling symlink, and hardlink escapes to RO mount must fail.
    ln_s ro_dir/"keep", rw_dir/"ro_link"
    ln_s ro_dir/"dangling_target", rw_dir/"dangling_link"
    esc_rc = shell_output(
      "#{bin}/bwrap --ro-bind / / --dev /dev --ro-bind #{ro_dir} #{ro_dir} --bind #{rw_dir} #{rw_dir} -- " \
      "sh -c '(echo pwn > #{rw_dir}/ro_link 2>/dev/null && exit 10); " \
      "(echo pwn > #{rw_dir}/dangling_link 2>/dev/null && exit 11); " \
      "(ln #{ro_dir}/keep #{rw_dir}/ro_hl 2>/dev/null && exit 12); exit 0'; echo $?",
    ).strip
    assert_equal "0", esc_rc
    assert_equal "ok", (ro_dir/"keep").read
    refute_path_exists ro_dir/"dangling_target"
    refute_path_exists rw_dir/"ro_hl"

    # Capability dropping (CapEff must be zeroed by default).
    cap_out = shell_output(
      "#{bin}/bwrap --ro-bind / / -- sh -c \"grep '^CapEff:' /proc/self/status\"",
    ).strip
    assert_match(/0000000000000000$/, cap_out)

    # User-space --tmp-overlay copy-up and whiteout without mutating lowerdir.
    ovl_out = shell_output(
      "#{bin}/bwrap --ro-bind / / --overlay-src #{lower_dir} --tmp-overlay /ovl -- " \
      "sh -c 'echo up >> /ovl/base.txt; rm /ovl/drop.txt; test ! -e /ovl/drop.txt && cat /ovl/base.txt'",
    )
    assert_equal "base\nup\n", ovl_out
    assert_equal "base\n", (lower_dir/"base.txt").read
    assert_path_exists lower_dir/"drop.txt"

    # UTS hostname emulation.
    uts_out = shell_output(
      "#{bin}/bwrap --unshare-uts --hostname ohos-box --ro-bind / / --proc /proc -- " \
      "sh -c 'cat /proc/sys/kernel/hostname'",
    ).strip
    assert_equal "ohos-box", uts_out
  end
end
