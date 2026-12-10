class Antigravity < Formula
  desc "Google Antigravity CLI"
  homepage "https://antigravity.google/product/antigravity-cli"
  url "https://storage.googleapis.com/antigravity-public/antigravity-cli/" \
      "1.5.25-4542227695927296/linux-arm/cli_linux_arm64.tar.gz"
  version "1.5.25"
  sha256 "b0b2245872d8d1663d62567ecb8c58138c92597aca8ebaabcdfa30b03bfb9115"
  license :cannot_represent # Google Terms of Service; the CLI is a closed-source native binary

  livecheck do
    url "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
    regex(/"version"\s*:\s*"(\d+(?:\.\d+)+)"/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/antigravity-v1.5.25-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "0829ce8c908bda237c0b98e0b9120c5f4c5e6a56e020b73a924bd5ff0895e4c2"
  end

  depends_on "glibc"
  depends_on "ohos-selfsign"
  depends_on "patchelf"

  def install
    # The bottle ships no vendor binary: the official CLI is downloaded and
    # prepared on the user's device by the install step below.
    rm_r buildpath.children

    (bin/"agy").write <<~SH
      #!/bin/sh
      set -eu
      # The CLI self-updates in the background and would replace the signed
      # binary with an unsigned one, which OHOS refuses to execute.
      export AGY_CLI_DISABLE_AUTO_UPDATE="${AGY_CLI_DISABLE_AUTO_UPDATE:-true}"
      export TMPDIR="${TMPDIR:-/data/storage/el2/base/cache}"
      exec "$HOMEBREW_PREFIX/var/#{name}/#{pkg_version}/agy" "$@"
    SH
    chmod 0755, bin/"agy"

    (libexec/"install-agy.sh").write <<~SH
      set -eu
      prefix="$1"
      target="${3:-$prefix/var/#{name}/#{pkg_version}}"
      work=$(mktemp -d "$2/agy-install.XXXXXX")
      pending=""
      trap 'rm -rf "$work"; [ -z "$pending" ] || rm -f "$pending"' EXIT
      trap 'exit 1' HUP INT TERM
      cd "$work"
      found=""
      for url in "#{stable.url}" "https://github.com/google-antigravity/antigravity-cli/releases/download/#{version}/agy_cli_linux_arm64.tar.gz"; do
        rm -f payload.tar.gz
        if curl -fsSL --retry 5 --retry-all-errors --connect-timeout 30 -o payload.tar.gz "$url" &&
           echo "#{stable.checksum}  payload.tar.gz" | sha256sum -c - >/dev/null 2>&1; then
          found="$url"
          break
        fi
      done
      [ -n "$found" ] || { echo "failed to download the official Antigravity CLI" >&2; exit 1; }
      tar -xzf payload.tar.gz
      mkdir -p "$target"
      pending=$(mktemp "$target/.agy.XXXXXX")
      cp antigravity "$pending"
      "$prefix/opt/patchelf/bin/patchelf" --set-interpreter "$prefix/opt/glibc/lib/ld-linux-aarch64.so.1" "$pending"
      "$prefix/opt/ohos-selfsign/bin/selfsign" "$pending"
      chmod +x "$pending"
      mv -f "$pending" "$target/agy"
      if [ -z "${3:-}" ]; then
        find "$prefix/var/#{name}" -mindepth 1 -maxdepth 1 -type d \
          ! -name "#{pkg_version}" -exec rm -rf {} +
      fi
    SH
  end

  post_install_steps do
    run "/usr/bin/sh",
        args: ["{{libexec}}/install-agy.sh", "{{HOMEBREW_PREFIX}}", "{{temp}}"],
        writable_paths: ["{{var}}/{{formula_name}}", "{{temp}}"], network_access: true
  end

  def caveats
    <<~EOS
      On HarmonyOS, Antigravity's terminal sandbox may invoke Linux namespace
      syscalls that the system blocks with SIGSYS. To try shell commands, merge
      these settings into ~/.gemini/antigravity-cli/settings.json, or change
      them in /config:

      python3 - <<'PY'
      import json
      import os
      import pathlib
      import tempfile

      path = pathlib.Path.home() / ".gemini/antigravity-cli/settings.json"
      settings = json.loads(path.read_text()) if path.exists() else {}
      path.parent.mkdir(parents=True, exist_ok=True)
      settings.update(
          agentMode="",
          enableTerminalSandbox=False,
          toolPermission="strict",
      )
      fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=".settings.json.")
      with os.fdopen(fd, "w") as stream:
          json.dump(settings, stream, indent=2)
          stream.write("\\n")
          stream.flush()
          os.fsync(stream.fileno())
      os.replace(temporary, path)
      PY

      agentMode must be empty because the CLI otherwise defaults to auto, which
      requires the terminal sandbox. Strict tool permission keeps approval
      prompts, but approved commands run with the host user's permissions and
      without Antigravity's OS-level terminal isolation. This workaround has
      not been verified end to end on HarmonyOS.
    EOS
  end

  test do
    system "/usr/bin/sh", libexec/"install-agy.sh", HOMEBREW_PREFIX, testpath, testpath/"runtime"
    assert_match version.to_s, shell_output("#{testpath}/runtime/agy --version")
  end
end
