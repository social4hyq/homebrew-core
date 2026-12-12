class HerdrBridge < Formula
  desc "Host bridge service connecting Herdr desktop to herdr-core"
  homepage "https://herdr.dev"
  url "https://github.com/social4hyq/homebrew-core/archive/b0ffcb655f8367e23c65f5c462a945156213959d.tar.gz"
  version "0.1.0"
  sha256 "1a20463fa218d49e6952a6b2e1fb638ab74263ae7244fc9f2a05d916fc27539a"
  license "Apache-2.0"

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/herdr-bridge-v0.1.0-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "722095dfbc509142879b5a0e8dcb5b4a064397aea3d3075522aa778b6c7d0488"
  end

  depends_on "python@3.15"
  depends_on "social4hyq/core/herdr-core"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/herdr-bridge/herdr-bridge
    Resources/herdr-bridge/herdr-bridge-service
    Resources/herdr-bridge/herdr-bridge.py
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"herdr-bridge"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/herdr-bridge"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    libexec.mkpath
    cp staged/"herdr-bridge.py", libexec/"herdr-bridge.py"
    cp staged/"herdr-bridge", libexec/"herdr-bridge"
    cp staged/"herdr-bridge-service", libexec/"herdr-bridge-service.sh"
    chmod 0755, [libexec/"herdr-bridge.py", libexec/"herdr-bridge", libexec/"herdr-bridge-service.sh"]

    (var/"log").mkpath
    py = formula_opt_bin("python@3.15")/"python3"
    hc = formula_opt_bin("herdr-core")/"hc"
    (libexec/"herdr-bridge-service").write_env_script libexec/"herdr-bridge-service.sh",
      HERDR_BRIDGE_PYTHON: py,
      HERDR_BRIDGE_SCRIPT: libexec/"herdr-bridge.py",
      HERDR_BRIDGE_HC:     hc
    (bin/"herdr-bridge").write_env_script libexec/"herdr-bridge",
      HERDR_BRIDGE_PYTHON: py,
      HERDR_BRIDGE_SCRIPT: libexec/"herdr-bridge.py",
      HERDR_BRIDGE_HC:     hc
  end

  service do
    run [opt_libexec/"herdr-bridge-service"]
    keep_alive true
    working_dir var
    log_path var/"log/herdr-bridge.log"
    error_log_path var/"log/herdr-bridge.log"
    environment_variables HOMEBREW_PREFIX: HOMEBREW_PREFIX
  end

  def caveats
    <<~EOS
      Start the host bridge as a user service:
        systemctl --user enable --now herdr-bridge
    EOS
  end

  test do
    assert_match "herdr-bridge", shell_output("#{bin}/herdr-bridge --help 2>&1", 2)
    with_env("HOME" => testpath.to_s) do
      assert_match "herdr-bridge: stopped", shell_output("#{bin}/herdr-bridge status", 1)
    end
  end
end
