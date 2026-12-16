class OhosSystemd < Formula
  desc "User-mode systemd, systemctl, and journalctl layer for HarmonyOS PC"
  homepage "https://github.com/social4hyq/homebrew-core"
  url "https://github.com/social4hyq/homebrew-core/archive/b0ffcb655f8367e23c65f5c462a945156213959d.tar.gz"
  version "0.1.0"
  sha256 "1a20463fa218d49e6952a6b2e1fb638ab74263ae7244fc9f2a05d916fc27539a"
  license "MIT"
  revision 8

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-systemd-v0.1.0-r8"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "c68735a74855396514e64e7ba3d736bad6bdcdb9d259c3d903b35daeed595383"
  end

  depends_on "rust" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/ohos-systemd/Cargo.toml
    Resources/ohos-systemd/Cargo.lock
    Resources/ohos-systemd/src/common.rs
    Resources/ohos-systemd/src/daemon.rs
    Resources/ohos-systemd/src/journalctl.rs
    Resources/ohos-systemd/src/main.rs
    Resources/ohos-systemd/src/systemctl.rs
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"ohos-systemd"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/ohos-systemd"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    cd staged do
      system "cargo", "install", *std_cargo_args
    end
    %w[systemctl journalctl systemd-userd].each do |cmd|
      cp bin/"ohos-systemd", bin/cmd
      chmod 0755, bin/cmd
    end
  end

  def caveats
    <<~EOS
      ohos-systemd provides user-mode systemd compatibility on HarmonyOS PC:
        systemctl --user list-unit-files
        systemctl --user start <service>
        systemctl --user enable --now <service>
        journalctl --user -u <service> -f

      Service environment variables (proxy/CA certificates, etc.) can be
      declared in ~/.config/environment.d/*.conf (KEY=VALUE, sorted by name)
      or imported once from the current shell:
        systemctl --user import-environment SSL_CERT_FILE HTTPS_PROXY
      Inspect the manager environment with:
        systemctl --user show-environment

      For the resident background/tray HAP that keeps systemd-userd alive
      outside HiShell and starts enabled units on boot, also install:
        brew install harbor-desktop
        ohos-app install harbor-desktop --ensure-acl
    EOS
  end

  test do
    assert_match "ohos-systemd", shell_output("#{bin}/systemctl --help")
    assert_match "journalctl", shell_output("#{bin}/journalctl --help")
    assert_match "migrate-hap", shell_output("#{bin}/systemctl --help")
    assert_match "import-environment", shell_output("#{bin}/systemctl --help")
    assert_match "show-environment", shell_output("#{bin}/systemctl --help")

    (testpath/".config/environment.d").mkpath
    (testpath/".config/environment.d/50-test.conf").write <<~CONF
      OHOS_SYSTEMD_TEST_CERT=/tmp/test-ca.pem
    CONF
    (testpath/".config/systemd/user").mkpath
    (testpath/".config/systemd/user/hello.service").write <<~INI
      [Unit]
      Description=Test Unit
      Requires=foo.service
      After=network.target

      [Service]
      ExecStart=/bin/sh -c "echo hello-ohos-systemd; sleep 30"
      Restart=always
      RestartSec=0.2

      [Install]
      WantedBy=default.target
    INI

    env = {
      "HOME"            => testpath.to_s,
      "XDG_CONFIG_HOME" => (testpath/".config").to_s,
      "XDG_STATE_HOME"  => (testpath/".local/state").to_s,
      "XDG_RUNTIME_DIR" => (testpath/".run").to_s,
      "HOMEBREW_PREFIX" => HOMEBREW_PREFIX.to_s,
    }
    with_env(env) do
      system bin/"systemctl", "--user", "enable", "hello"
      assert_match "OHOS_SYSTEMD_TEST_CERT=/tmp/test-ca.pem",
                   shell_output("#{bin}/systemctl --user show-environment")
      with_env(env.merge("OHOS_IMPORT_TEST" => "imported-cert")) do
        system bin/"systemctl", "--user", "import-environment", "OHOS_IMPORT_TEST"
      end
      assert_match "OHOS_IMPORT_TEST=imported-cert",
                   shell_output("#{bin}/systemctl --user show-environment")
      assert_equal "enabled", shell_output("#{bin}/systemctl --user is-enabled hello").strip
      system bin/"systemctl", "--user", "start", "hello"
      assert_equal "active", shell_output("#{bin}/systemctl --user is-active hello").strip
      assert_match "ActiveState=active", shell_output("#{bin}/systemctl --user show hello -p ActiveState")
      assert_match "UptimeSeconds=", shell_output("#{bin}/systemctl --user show hello -p UptimeSeconds")
      assert_match "MemoryBytes=", shell_output("#{bin}/systemctl --user show hello -p MemoryBytes")
      assert_match "Requires=foo.service", shell_output("#{bin}/systemctl --user show hello -p Requires")
      assert_match "After=network.target", shell_output("#{bin}/systemctl --user show hello -p After")
      sleep 0.3
      assert_match "hello-ohos-systemd", shell_output("#{bin}/journalctl --user -u hello -n 10")
      system bin/"systemctl", "--user", "stop", "hello"
      assert_equal "inactive", shell_output("#{bin}/systemctl --user is-active hello", 3).strip
    ensure
      pid_file = testpath/".run/ohos-systemd/systemd-userd.pid"
      system bin/"systemctl", "--user", "shutdown" if pid_file.exist?
    end
  end
end
