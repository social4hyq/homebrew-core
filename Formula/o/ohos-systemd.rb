class OhosSystemd < Formula
  desc "User-mode systemd, systemctl, and journalctl layer for HarmonyOS PC"
  homepage "https://github.com/social4hyq/homebrew-core"
  url "https://github.com/social4hyq/homebrew-core/archive/b0ffcb655f8367e23c65f5c462a945156213959d.tar.gz"
  version "0.1.0"
  sha256 "1a20463fa218d49e6952a6b2e1fb638ab74263ae7244fc9f2a05d916fc27539a"
  license "MIT"
  revision 12

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-systemd-v0.1.0-r13"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "7751ae9700b71abb924be50346ef197d795a12ede84de4dcd2ad49b925630a97"
  end

  depends_on "rust" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/ohos-systemd/Cargo.toml
    Resources/ohos-systemd/Cargo.lock
    Resources/ohos-systemd/src/common.rs
    Resources/ohos-systemd/src/daemon.rs
    Resources/ohos-systemd/src/diag.rs
    Resources/ohos-systemd/src/journalctl.rs
    Resources/ohos-systemd/src/main.rs
    Resources/ohos-systemd/src/provider.rs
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
    chmod 0755, bin/"ohos-systemd"
    bin.install_symlink bin/"ohos-systemd" => "systemctl"
    bin.install_symlink bin/"ohos-systemd" => "journalctl"
    bin.install_symlink bin/"ohos-systemd" => "systemd-userd"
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

      (testpath/".config/systemd/user/echo-worker@.service").write <<~INI
        [Unit]
        Description=Worker %i

        [Service]
        ExecStart=/bin/sh -c "echo worker-%i; sleep 30"
        Restart=no
      INI
      system bin/"systemctl", "--user", "daemon-reload"
      assert_match "Template=yes", shell_output("#{bin}/systemctl --user show echo-worker@.service -p Template")
      system bin/"systemctl", "--user", "start", "echo-worker@one"
      assert_equal "active", shell_output("#{bin}/systemctl --user is-active echo-worker@one").strip
      assert_match "Worker one", shell_output("#{bin}/systemctl --user show echo-worker@one -p Description")
      assert_match "Template=no", shell_output("#{bin}/systemctl --user show echo-worker@one -p Template")
      sleep 0.3
      assert_match "worker-one", shell_output("#{bin}/journalctl --user -u echo-worker@one -n 10")
      system bin/"systemctl", "--user", "enable", "echo-worker@one"
      assert_equal "enabled", shell_output("#{bin}/systemctl --user is-enabled echo-worker@one").strip
      system bin/"systemctl", "--user", "stop", "echo-worker@one"
      assert_equal "inactive", shell_output("#{bin}/systemctl --user is-active echo-worker@one", 3).strip

      (testpath/".config/systemd/user/echo-timer.service").write <<~INI
        [Service]
        ExecStart=/bin/sh -c "echo timer-target-running; sleep 30"
        Restart=no
      INI
      (testpath/".config/systemd/user/echo-timer.timer").write <<~INI
        [Unit]
        Description=Test Timer

        [Timer]
        OnActiveSec=0.2
        OnUnitActiveSec=0.3
        Unit=echo-timer.service

        [Install]
        WantedBy=timers.target
      INI
      system bin/"systemctl", "--user", "daemon-reload"
      assert_match "Kind=timer", shell_output("#{bin}/systemctl --user show echo-timer.timer -p Kind")
      system bin/"systemctl", "--user", "start", "echo-timer.timer"
      assert_equal "active", shell_output("#{bin}/systemctl --user is-active echo-timer.timer").strip
      sleep 0.5
      assert_equal "active", shell_output("#{bin}/systemctl --user is-active echo-timer").strip
      assert_match "timer-target-running", shell_output("#{bin}/journalctl --user -u echo-timer -n 10")
      assert_match "TimerUnit=echo-timer.service",
                   shell_output("#{bin}/systemctl --user show echo-timer.timer -p TimerUnit")
      system bin/"systemctl", "--user", "stop", "echo-timer.timer"
      assert_equal "inactive", shell_output("#{bin}/systemctl --user is-active echo-timer.timer", 3).strip
      system bin/"systemctl", "--user", "stop", "echo-timer"

      # Drop-in override + ExecStart= reset + StandardError fallback
      (testpath/".config/systemd/user/override-test.service").write <<~INI
        [Service]
        ExecStart=/bin/sh -c "echo base-msg; sleep 30"
        StandardError=append:#{testpath}/override-err.log
      INI
      (testpath/".config/systemd/user/override-test.service.d").mkpath
      (testpath/".config/systemd/user/override-test.service.d/override.conf").write <<~INI
        [Service]
        ExecStartPre=/bin/sh -c "echo pre-hook >&2"
        ExecStart=
        ExecStart=/bin/sh -c "echo overridden-msg >&2; sleep 30"
      INI
      system bin/"systemctl", "--user", "daemon-reload"
      assert_match "override.conf", shell_output("#{bin}/systemctl --user show override-test -p OverridePath")
      system bin/"systemctl", "--user", "start", "override-test"
      sleep 0.3
      err_log = (testpath/"override-err.log").read
      assert_match "pre-hook", err_log
      assert_match "overridden-msg", err_log
      system bin/"systemctl", "--user", "stop", "override-test"

      # Type=oneshot + RemainAfterExit=yes
      (testpath/".config/systemd/user/once.service").write <<~INI
        [Service]
        Type=oneshot
        RemainAfterExit=yes
        ExecStart=/bin/sh -c "echo oneshot-ran"
      INI
      system bin/"systemctl", "--user", "daemon-reload"
      system bin/"systemctl", "--user", "start", "once"
      assert_equal "active", shell_output("#{bin}/systemctl --user is-active once").strip
      assert_match "SubState=exited", shell_output("#{bin}/systemctl --user show once -p SubState")
      system bin/"systemctl", "--user", "stop", "once"

      # StartLimitBurst circuit breaker + reset-failed
      (testpath/".config/systemd/user/crasher.service").write <<~INI
        [Unit]
        StartLimitIntervalSec=30
        StartLimitBurst=2

        [Service]
        ExecStart=/bin/sh -c "exit 2"
        Restart=on-failure
        RestartSec=0.1
      INI
      system bin/"systemctl", "--user", "daemon-reload"
      system bin/"systemctl", "--user", "start", "crasher"
      sleep 1.2
      assert_match "ActiveState=failed", shell_output("#{bin}/systemctl --user show crasher -p ActiveState")
      assert_match "SubState=start-limit-hit", shell_output("#{bin}/systemctl --user show crasher -p SubState")
      assert_match "StartLimitHit=yes", shell_output("#{bin}/systemctl --user show crasher -p StartLimitHit")
      system bin/"systemctl", "--user", "reset-failed", "crasher"
      assert_match "ActiveState=inactive", shell_output("#{bin}/systemctl --user show crasher -p ActiveState")
      assert_match "StartLimitHit=no", shell_output("#{bin}/systemctl --user show crasher -p StartLimitHit")
    ensure
      pid_file = testpath/".run/ohos-systemd/systemd-userd.pid"
      system bin/"systemctl", "--user", "shutdown" if pid_file.exist?
    end
  end
end
