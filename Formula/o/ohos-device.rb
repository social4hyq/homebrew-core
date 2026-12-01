class OhosDevice < Formula
  desc "Device operations for OpenHarmony HAP apps (hdc / sideload, L0 v1)"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Resources-delivered driver: install() copies from the checked-out tap,
  # not the downloaded tarball. The bottle URL pins a fixed commit archive.
  url "https://github.com/social4hyq/homebrew-core/archive/342331101ee41e2ed5d40b6f3f7773fbf7cd5f6f.tar.gz"
  version "1.0.0"
  sha256 "0197591a69264f82f0757fa6ff08754d2911dffb295f709dbedaa50a5d290b3d"
  license "MIT"
  revision 5

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-device-v1.0.0-r6"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "4e6ed30e2403f13a81bc5bc7a471284b7abff86f5b270067b6b127194c07cc02"
  end

  depends_on "node"

  RESOURCE_FILES = %w[
    Resources/ohos-device/ohos-device.cjs
    Resources/ohos-device/test-ohos-device.cjs
    Resources/ohos-device/schemas/v1/backend-capabilities.schema.json
    Resources/ohos-device/schemas/v1/device-contract.schema.json
    Resources/ohos-device/schemas/v1/install-event.schema.json
    Resources/ohos-device/schemas/v1/install-request.schema.json
    Resources/ohos-device/schemas/v1/install-result.schema.json
    Resources/ohos-device/schemas/v1/install-state.schema.json
    Resources/ohos-device/schemas/v1/CONTRACT.sha256
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    (libexec/"ohos-device").mkpath
    RESOURCE_FILES.each do |file|
      dst = libexec/"ohos-device"/Pathname(file).relative_path_from(Pathname("Resources/ohos-device"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end
    (bin/"ohos-device").write_env_script libexec/"ohos-device/ohos-device.cjs",
      PATH: "#{formula_opt_bin("node")}:$PATH"
  end

  def caveats
    <<~EOS
      ohos-device is the only component that talks to devices: hdc/bm/aa and the
      system sideload installer. It never signs, downloads, assembles, reads app
      descriptors, or manages host services.

      Install consumes the L0 InstallRequest contract; events are NDJSON with
      exactly one terminal install_result. --method is hdc|sideload|auto:
        - hdc: explicit, fails if no device; no fallback to sideload
        - sideload: fail-closed until the official system API is published
        - auto: prefers sideload only if available, else hdc; auto selection
          happens BEFORE any install action, never after a user confirmation

      The hdc binary is resolved from $HDC / $OHOS_DEVICE_HDC / PATH. Point $HDC
      at the ohos-sdk-toolchains hdc for real devices. Wait timeout is a local
      wait end, NOT an install failure; install-status is unsupported on the hdc
      backend (no fabricated pending database) — use status --bundle-id.

      query --bundle-id is the read-only bundle inspection used by ohos-app
      state: it reports installed, the on-device versionName/versionCode and
      the process state from bm dump + ps. installed is null with a non-zero
      exit when the answer is ambiguous, so an unreachable device never looks
      like "not installed". It never installs, signs or starts anything.

      Uninstall keeps user data by default (bm uninstall -k); --purge deletes
      only device sandbox data, never host config, tokens or CLI data.

      reconnect is a read-mostly convenience for the local emulator: it reads
      persist.hdc.port from the OHOS system property and runs hdc tconn against
      127.0.0.1:<port> to restore a dropped target. It is idempotent (an
      already-connected target is reported as such) and touches only the local
      emulator target — a USB-connected real device is left untouched. ohos-app
      calls it automatically before device-dependent steps (e.g. an ACL profile
      refresh that needs the device UDID). Use $HDC / $OHOS_DEVICE_HDC to point
      at a different hdc; $OHOS_DEVICE_PARAM overrides the param binary.
    EOS
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/ohos-device --help")
    assert_match "query --bundle-id", shell_output("#{bin}/ohos-device --help")
    # Dual-backend contract tests use a fake hdc; no real device or sideload API.
    system formula_opt_bin("node")/"node", libexec/"ohos-device/test-ohos-device.cjs"
  end
end
