class BrewServices < Formula
  desc "Drop-in brew services replacement for HarmonyOS PC: pure-CLI service manager"
  homepage "https://github.com/social4hyq/homebrew-core"
  url "https://github.com/social4hyq/homebrew-core/archive/b0ffcb655f8367e23c65f5c462a945156213959d.tar.gz"
  version "0.1.0"
  sha256 "1a20463fa218d49e6952a6b2e1fb638ab74263ae7244fc9f2a05d916fc27539a"
  license "MIT"
  revision 4

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/brew-services-v0.1.0-r7"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "0713adb0b711108bf0d17d60b5c94b00533c34e3298aceb441f2cb6882367f36"
  end

  # The manager is a tap-owned Python CLI shipped in Resources/: it needs no
  # HAP build (the host shell spawns the services directly).
  depends_on "ohos-systemd"
  depends_on "python@3.15"

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/brew-services/brew-services.py
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"brew-services"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/brew-services"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    (libexec/"brew-services").mkpath
    cp staged/"brew-services.py", libexec/"brew-services/brew-services.py"
    chmod 0755, libexec/"brew-services/brew-services.py"

    (bin/"brew-services").write_env_script formula_opt_bin("python@3.15")/"python3",
                                           opt_libexec/"brew-services/brew-services.py",
                                           OHOS_SYSTEMCTL: formula_opt_bin("ohos-systemd")/"systemctl"
    chmod 0755, bin/"brew-services"
  end

  test do
    assert_match "brew services", shell_output("#{bin}/brew-services --help")
    assert_match "discover", shell_output("#{bin}/brew-services --help")
    # A real start/stop cycle against a throwaway unit proves the manager,
    # not just the help text. HOME points at testpath to isolate state.
    (testpath/".config/brew-services/exec.d").mkpath
    (testpath/".config/brew-services/exec.d/hello.json").write <<~JSON
      {"name":"hello","bin":"/bin/sh","args":["-c","echo hello-brew-services; sleep 30"]}
    JSON
    with_env("HOME" => testpath.to_s) do
      shell_output("#{bin}/brew-services start hello")
      assert_match "started", shell_output("#{bin}/brew-services status hello")
      service = JSON.parse(shell_output("#{bin}/brew-services list --json")).find { |row| row["name"] == "hello" }
      assert_equal "started", service.fetch("status")
      assert_operator service.fetch("pid"), :>, 0
      system bin/"brew-services", "stop", "hello"
      assert_match "stopped", shell_output("#{bin}/brew-services status hello")
    ensure
      pid_file = testpath/".local/state/ohos-systemd/systemd-userd.pid"
      if pid_file.exist?
        system formula_opt_bin("python@3.15")/"python3", "-c",
               "import sys; sys.path.insert(0, sys.argv[1]); " \
               "from systemd_common import rpc; rpc('shutdown')",
               (formula_opt_libexec("ohos-systemd")/"ohos-systemd").to_s
      end
    end
  end
end
