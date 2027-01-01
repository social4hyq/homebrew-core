class OhosApp < Formula
  desc "Orchestrate explicit OpenHarmony HAP app deployment (L0 v1)"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Resources-delivered driver: install() copies from the checked-out tap,
  # not the downloaded tarball. The bottle URL pins a fixed commit archive.
  url "https://github.com/social4hyq/homebrew-core/archive/14e87df0dc801e445c30bcc1f9583dc26e816f7e.tar.gz"
  version "1.0.0"
  sha256 "885654691d14b1d52517f70c91704a72f064a7b2328d8dc99711ec7176d2e181"
  license "MIT"
  revision 30

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-app-v1.0.0-r32"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "d33711fccf2e02bfa17909d9163bdfa00cce925ac25e24ace21faccf4feb6c95"
  end

  depends_on "node"
  depends_on "ohos-device"
  depends_on "ohos-hap"
  depends_on "zip"

  # 20 L0 schemas projected from the single authoritative contract root,
  # plus the driver, helper, tests, and contract fingerprint. Literal paths are
  # required by the tap's check-hap-formulae.py (orphan-resource audit).
  RESOURCE_FILES = %w[
    Resources/_shared/spawn-env/v1/spawn-env.cjs
    Resources/_shared/spawn-env/v1/test-vectors.json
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
      relative = if file.start_with?("Resources/ohos-app/")
        Pathname(file).relative_path_from(Pathname("Resources/ohos-app"))
      else
        File.basename(file)
      end
      dst = libexec/"ohos-app"/relative
      dst.dirname.mkpath
      cp tap_root/file, dst
    end
    (bin/"ohos-app").write_env_script libexec/"ohos-app/ohos-app.cjs",
      PATH: "#{formula_opt_bin("node")}:$PATH"
  end

  def caveats
    <<~EOS
      Check the device, signing profile and app prerequisites first:
        ohos-app doctor <name>-desktop
      Install a desktop app's HAP on a connected device (ACL signing
      profiles are refreshed automatically when needed):
        ohos-app install <name>-desktop
      Deploy every installed desktop app that is missing or outdated:
        ohos-app sync
    EOS
  end

  test do
    assert_match "Usage:", shell_output("#{bin}/ohos-app --help")
    assert_match "state [<id>]", shell_output("#{bin}/ohos-app --help")
    assert_match "sync [<id>...]", shell_output("#{bin}/ohos-app --help")
    assert_match "--ensure-acl", shell_output("#{bin}/ohos-app --help")
    # Every installed schema projection must match the shipped contract digest.
    schema_dir = libexec/"ohos-app/schemas/v1"
    # These contract documents are not projected as JSON schemas.
    unprojected = %w[errors.json framing.md]
    (schema_dir/"CONTRACT.sha256").read.each_line do |line|
      digest, relative = line.chomp.split(/\s+/, 2)
      name = File.basename(relative)
      next if unprojected.include?(name)

      projected = schema_dir/name
      assert_path_exists projected, relative
      assert_equal digest, Digest::SHA256.file(projected).hexdigest, relative
    end
    # Orchestration contract tests use fake L3/L4 drivers; no device or signing.
    system formula_opt_bin("node")/"node", libexec/"ohos-app/test-ohos-app.cjs"
  end
end
