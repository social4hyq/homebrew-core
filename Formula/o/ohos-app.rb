class OhosApp < Formula
  desc "Orchestrate explicit OpenHarmony HAP app deployment (L0 v1)"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Resources-delivered driver: install() copies from the checked-out tap,
  # not the downloaded tarball. The bottle URL pins a fixed commit archive.
  url "https://github.com/social4hyq/homebrew-core/archive/977e355d9b424e8fa404eacd3cc9ca8427d99161.tar.gz"
  version "1.0.0"
  sha256 "0f37124f93b2431ebba47ba7f8f91ceb8ec2324c02ae6689399aa5359e9b3a7e"
  license "MIT"
  revision 18

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-app-v1.0.0-r19"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "e96cd152c457bb7f99f8bf1e62378b37efbb5f36d3f873de5fe13a3bd44aa346"
  end

  depends_on "node"
  depends_on "ohos-device"
  depends_on "ohos-hap"
  depends_on "zip"

  # 20 L0 schemas projected from the single authoritative contract root,
  # plus the driver, helper, tests, and contract fingerprint. Literal paths are
  # required by the tap's check-hap-formulae.py (orphan-resource audit).
  RESOURCE_FILES = %w[
    Resources/ohos-app/ohos-app.cjs
    Resources/ohos-app/module-overlay.cjs
    Resources/ohos-app/test-ohos-app.cjs
    Resources/ohos-app/schemas/v1/CONTRACT.sha256
    Resources/ohos-app/schemas/v1/app.schema.json
    Resources/ohos-app/schemas/v1/assembler.schema.json
    Resources/ohos-app/schemas/v1/assembly-request.schema.json
    Resources/ohos-app/schemas/v1/assembly-result.schema.json
    Resources/ohos-app/schemas/v1/backend-capabilities.schema.json
    Resources/ohos-app/schemas/v1/device-contract.schema.json
    Resources/ohos-app/schemas/v1/fetch-request.schema.json
    Resources/ohos-app/schemas/v1/fetch-result.schema.json
    Resources/ohos-app/schemas/v1/host-integration.schema.json
    Resources/ohos-app/schemas/v1/inspect-result.schema.json
    Resources/ohos-app/schemas/v1/install-event.schema.json
    Resources/ohos-app/schemas/v1/install-request.schema.json
    Resources/ohos-app/schemas/v1/install-result.schema.json
    Resources/ohos-app/schemas/v1/install-state.schema.json
    Resources/ohos-app/schemas/v1/personalizer.schema.json
    Resources/ohos-app/schemas/v1/plugin-descriptor.schema.json
    Resources/ohos-app/schemas/v1/request.schema.json
    Resources/ohos-app/schemas/v1/result.schema.json
    Resources/ohos-app/schemas/v1/sources-lock.schema.json
    Resources/ohos-app/schemas/v1/typed-assembly-config.schema.json
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = libexec/"ohos-app"/Pathname(file).relative_path_from(Pathname("Resources/ohos-app"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end
    (bin/"ohos-app").write_env_script libexec/"ohos-app/ohos-app.cjs",
      PATH: "#{formula_opt_bin("node")}:$PATH"
  end

  def caveats
    <<~EOS
      ohos-app is the explicit deployment entry point — it never runs from brew
      post-install. `brew install <name>-desktop` only delivers files; run
        ohos-app install <name>-desktop
      to sign and deploy the HAP to a device. It does not launch the app unless
      --start is passed, and failures are non-zero (no pending queue, no retry).

      ohos-app orchestrates: it reads the desktop formula's app.json descriptor,
      runs any declared personalization/assembly plugins, then drives ohos-hap
      (sign) and ohos-device (install/uninstall/lifecycle) through their
      versioned process contracts. The engine does not implement signing,
      device I/O, assembly, or host-service management, and never calls an
      <app> install command — there is no loopback.

      `ohos-app state [<id>]` is the read-only counterpart: for each delivered
      descriptor it reports the HAP's own version, whether the bundle is on the
      device, the on-device version, and a summary state of installed /
      not_installed / update_available / unknown. `pending` counts only the
      not_installed and update_available entries, so it answers "what did I
      install with brew but never deploy". It compares the device against the
      delivered HAP's module.json identity, not the formula version, and it
      never signs, installs or starts anything. An unreachable device yields
      unknown rather than not_installed, and an ohos-device without the query
      command degrades the same way.

      Descriptors are discovered from $HOMEBREW_PREFIX/opt/*/share/*/ohos/app.json
      (no central registry). Uninstall keeps device data by default; --purge
      clears only device sandbox data.

      Each desktop needs its own local signing profile. `ohos-app install` uses
      the descriptor's signing_profile, or the formula name when omitted; it
      never creates or refreshes signing credentials automatically.

      For apps whose default variant carries ACL permissions (CUSTOM_SANDBOX,
      READ_WRITE_USER_FILE, etc.), a profile generated against the unsigned base
      HAP has empty allowed-acls and the device rejects the install with
      "grant request permissions failed" (9568289). Pass `--ensure-acl` to have
      ohos-app check the profile with `ohos-hap profile acl-covers` and, when it
      does not cover the assembled HAP's ACL permissions, refresh that profile
      against the assembled HAP before signing. This is explicit opt-in: it
      still never logs in by itself, and the refresh needs an active vendor CLI
      session. The signing project defaults to $HOME/opencode/<formula>-sign-project
      and can be overridden with OHOS_APP_SIGN_PROJECT.

      Device-dependent steps tolerate a dropped local-emulator hdc target:
      install calls `ohos-device reconnect` automatically when no device is
      visible (it is a no-op when a device is already connected). This restores
      the local emulator via persist.hdc.port; USB-connected real devices are
      never touched. It matters most for --ensure-acl, whose profile refresh
      needs the device UDID. A device that cannot be recovered still fails
      closed through the normal backend error.
    EOS
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/ohos-app --help")
    assert_match "state [<id>]", shell_output("#{bin}/ohos-app --help")
    assert_match "--ensure-acl", shell_output("#{bin}/ohos-app --help")
    # Every installed schema projection must match the shipped contract digest.
    schema_dir = libexec/"ohos-app/schemas/v1"
    (schema_dir/"CONTRACT.sha256").read.each_line do |line|
      digest, relative = line.chomp.split(/\s+/, 2)
      projected = schema_dir/File.basename(relative)
      next unless projected.exist?

      assert_equal digest, Digest::SHA256.file(projected).hexdigest, relative
    end
    # Orchestration contract tests use fake L3/L4 drivers; no device or signing.
    system formula_opt_bin("node")/"node", libexec/"ohos-app/test-ohos-app.cjs"
  end
end
