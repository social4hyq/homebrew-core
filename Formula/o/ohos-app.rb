class OhosApp < Formula
  desc "Orchestrate explicit OpenHarmony HAP app deployment (L0 v1)"
  homepage "https://github.com/social4hyq/homebrew-core"
  # Resources-delivered driver: install() copies from the checked-out tap,
  # not the downloaded tarball. The bottle URL pins a fixed commit archive.
  url "https://github.com/social4hyq/homebrew-core/archive/977e355d9b424e8fa404eacd3cc9ca8427d99161.tar.gz"
  version "1.0.0"
  sha256 "0f37124f93b2431ebba47ba7f8f91ceb8ec2324c02ae6689399aa5359e9b3a7e"
  license "MIT"
  revision 19

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-app-v1.0.0-r20"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "f953a5e16bfd233f6bced3ad6201e69e8843da3b6c6b2ef878607c9a16ca0bba"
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
      Install a desktop app's HAP on a connected device:
        ohos-app install <name>-desktop --ensure-acl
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
