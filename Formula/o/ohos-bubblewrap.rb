class OhosBubblewrap < Formula
  desc "Argument-compatible bwrap shim for HarmonyOS PC (no isolation)"
  homepage "https://github.com/containers/bubblewrap"
  url "https://github.com/containers/bubblewrap/releases/download/v0.11.0/bubblewrap-0.11.0.tar.xz"
  sha256 "988fd6b232dafa04b8b8198723efeaccdb3c6aa9c1c7936219d5791a8b7a8646"
  license "LGPL-2.0-or-later"

  livecheck do
    skip "Compatibility shim, version tracks the emulated bubblewrap release"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-bubblewrap-v0.11.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "276b4ced9e415f888c4eaf373eb1cc2f98a48ca699b371cde4b5b733a1dcf8c6"
  end

  conflicts_with "bubblewrap", because: "both install a `bwrap` executable"

  # The HarmonyOS seccomp filter kills unshare/clone(CLONE_NEW*) with SIGSYS,
  # so real bubblewrap cannot run. This shim parses bwrap's command line and
  # execs the target command directly. It provides NO sandboxing.
  def install
    (bin/"bwrap").write <<~'SH'.gsub("@VERSION@", version.to_s)
      #!/bin/sh
      # ohos-bubblewrap: bwrap-compatible launcher WITHOUT any isolation.
      # Honours --setenv/--unsetenv/--clearenv/--chdir/--new-session; every
      # namespace, mount and seccomp option is accepted and ignored.
      # Set BWRAP_SHIM_VERBOSE=1 to log ignored options to stderr.
      version="@VERSION@"
      verbose="${BWRAP_SHIM_VERBOSE:-}"
      newsession=
      infofd=
      jsonfd=
      chdir=

      note() { [ -n "$verbose" ] && echo "bwrap(ohos shim): ignored $*" >&2; return 0; }
      die() { echo "bwrap: $*" >&2; exit 1; }

      usage() {
        cat <<EOT
      usage: bwrap [OPTIONS...] [--] COMMAND [ARGS...]
      ohos-bubblewrap @VERSION@: compatibility shim, performs NO sandboxing.
          --help  --version  --args FD  --argv0 VALUE
          --unshare-all --unshare-user --unshare-user-try --unshare-ipc
          --unshare-pid --unshare-net --unshare-uts --unshare-cgroup
          --unshare-cgroup-try --share-net --userns FD --userns2 FD --pidns FD
          --uid UID --gid GID --hostname NAME --chdir DIR --clearenv
          --setenv VAR VALUE --unsetenv VAR --lock-file DEST --sync-fd FD
          --bind SRC DEST --bind-try SRC DEST --dev-bind SRC DEST
          --dev-bind-try SRC DEST --ro-bind SRC DEST --ro-bind-try SRC DEST
          --remount-ro DEST --exec-label LABEL --file-label LABEL
          --proc DEST --dev DEST --tmpfs DEST --mqueue DEST --dir DEST
          --file FD DEST --bind-data FD DEST --ro-bind-data FD DEST
          --symlink SRC DEST --seccomp FD --add-seccomp-fd FD
          --block-fd FD --userns-block-fd FD --info-fd FD --json-status-fd FD
          --new-session --die-with-parent --as-pid-1 --cap-add CAP
          --cap-drop CAP --perms OCTAL --size BYTES --chmod OCTAL PATH
          --disable-userns --assert-userns-disabled
      EOT
      }

      while [ $# -gt 0 ]; do
        case "$1" in
          --help) usage; exit 0 ;;
          --version) echo "bubblewrap $version (ohos no-isolation shim)"; exit 0 ;;
          --) shift; break ;;
          --args) die "--args is not supported by the ohos shim" ;;
          --unshare-*|--share-net|--die-with-parent|--as-pid-1|--disable-userns|--assert-userns-disabled)
            note "$1"; shift ;;
          --new-session) newsession=1; shift ;;
          --clearenv)
            for v in $(env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p'); do
              unset "$v"
            done
            shift ;;
          --setenv)
            [ $# -ge 3 ] || die "--setenv takes two arguments"
            export "$2=$3"; shift 3 ;;
          --unsetenv)
            [ $# -ge 2 ] || die "--unsetenv takes one argument"
            unset "$2"; shift 2 ;;
          --chdir)
            [ $# -ge 2 ] || die "--chdir takes one argument"
            chdir="$2"; shift 2 ;;
          --info-fd) infofd="$2"; shift 2 ;;
          --json-status-fd) jsonfd="$2"; shift 2 ;;
          --bind|--bind-try|--dev-bind|--dev-bind-try|--ro-bind|--ro-bind-try)
            [ $# -ge 3 ] || die "$1 takes two arguments"
            [ "$2" = "$3" ] || note "$1 $2 $3 (source differs from destination)"
            shift 3 ;;
          --symlink|--file|--bind-data|--ro-bind-data|--chmod)
            [ $# -ge 3 ] || die "$1 takes two arguments"
            note "$1 $2 $3"; shift 3 ;;
          --overlay) note "$1"; shift 4 ;;
          --argv0|--uid|--gid|--hostname|--userns|--userns2|--pidns|--lock-file|\
          --sync-fd|--block-fd|--userns-block-fd|--exec-label|--file-label|\
          --remount-ro|--proc|--dev|--tmpfs|--mqueue|--dir|--seccomp|\
          --add-seccomp-fd|--cap-add|--cap-drop|--perms|--size|--overlay-src|\
          --tmp-overlay|--ro-overlay)
            [ $# -ge 2 ] || die "$1 takes one argument"
            note "$1 $2"; shift 2 ;;
          -*) die "Unknown option $1" ;;
          *) break ;;
        esac
      done

      [ $# -gt 0 ] || die "No command specified"

      if [ -n "$chdir" ]; then
        cd "$chdir" || die "Can't chdir to $chdir"
      fi
      emit() { # emit FD TEXT
        eval "printf '%s\\n' \"\$2\" >&$1"
      }
      pid=$$
      [ -n "$infofd" ] && emit "$infofd" "{
          \"child-pid\": $pid
      }"
      [ -n "$jsonfd" ] && emit "$jsonfd" "{ \"child-pid\": $pid }"
      if [ -n "$newsession" ] && command -v setsid >/dev/null 2>&1; then
        exec setsid "$@"
      fi
      exec "$@"
    SH
    chmod 0555, bin/"bwrap"
  end

  def caveats
    <<~EOS
      This is NOT bubblewrap. HarmonyOS blocks unshare/clone(CLONE_NEW*) with
      seccomp, so bwrap cannot create namespaces here. `bwrap` only applies
      --setenv/--unsetenv/--clearenv/--chdir/--new-session and then execs the
      command. No filesystem, process or network isolation is provided; do not
      rely on it as a security boundary.
    EOS
  end

  test do
    assert_match "ohos no-isolation shim", shell_output("#{bin}/bwrap --version")
    assert_match "--argv0", shell_output("#{bin}/bwrap --help")
    out = shell_output("#{bin}/bwrap --unshare-all --ro-bind / / --dev /dev --proc /proc " \
                       "--setenv BWRAP_T ok --chdir / -- sh -c 'echo $BWRAP_T; pwd'")
    assert_equal "ok\n/\n", out
    assert_equal 3, shell_output("#{bin}/bwrap --ro-bind / / -- sh -c 'exit 3'; echo $?", 0).to_i
  end
end
