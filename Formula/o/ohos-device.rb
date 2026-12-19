class OhosDevice < Formula
  desc "Device operations for OpenHarmony HAP apps (hdc / sideload, L0 v1)"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Resources-delivered driver: install() copies from the checked-out tap,
  # not the downloaded tarball. The bottle URL pins a fixed commit archive.
  url "https://github.com/social4hyq/homebrew-core/archive/39438dbb76ed1eb14369657a91cb68f6f18b324a.tar.gz"
  version "1.0.0"
  sha256 "110172bfa6840fe87338df06bb8da474d0962025723dab791006d67675be2466"
  license "MIT"
  revision 8

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-device-v1.0.0-r10"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "26a5b21ebeb9c6d460b9cb1ce542f2544c76f44ac71d01d69bf8de98ae31cb2e"
  end

  depends_on "node"
  depends_on "ohos-hdc"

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
      PATH:            "#{formula_opt_bin("node")}:$PATH",
      OHOS_DEVICE_HDC: formula_opt_bin("ohos-hdc")/"ohos-hdc"
  end

  def caveats
    <<~EOS
      Uses the bundled host-mode ohos-hdc by default. To use another hdc,
      set $HDC to its path.

      Diagnose connection problems without touching the device:
        ohos-device diagnose --json

      When the local emulator disappears from hdc's target list, ohos-device
      reads persist.hdc.port and reconnects it with hdc tconn before reporting
      that no device is available. Visible devices are left untouched.
    EOS
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/ohos-device --help")
    assert_match "query --bundle-id", shell_output("#{bin}/ohos-device --help")
    # Dual-backend contract tests use a fake hdc; no real device or sideload API.
    system formula_opt_bin("node")/"node", libexec/"ohos-device/test-ohos-device.cjs"
  end
end
