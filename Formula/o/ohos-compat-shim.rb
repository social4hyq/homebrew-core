class OhosCompatShim < Formula
  desc "LD_PRELOAD compat shim for HarmonyOS-sandboxed aarch64/musl binaries"
  homepage "https://github.com/social4hyq/ohos-compat-shim"
  url "https://github.com/social4hyq/homebrew-core/archive/4532cab5dea4921ce6b3df9ad4d90a4fb37fe0da.tar.gz"
  version "0.8.4"
  sha256 "cf05490edc7e355d80909cadeaadbbe41ff6c7656f6e12fa0b3c344295f38740"
  license "0BSD"
  revision 3

  livecheck do
    skip "Source lives in this tap"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-compat-shim-v0.8.4-r2"
    rebuild 1
    sha256 cellar: :any_skip_relocation, arm64_ohos: "e9f88e4c59fc93537770d8040eb0c200fa5362e2306c6b434a39cb43a5f9fa61"
  end

  # HarmonyOS sandbox seccomp-filters close_range/fchmodat2 and returns unexpected
  # errno from getpwuid_r/tmpfile/splice. Shim intercepts at libc-symbol level,
  # falls back only on the documented symptom (safe no-op elsewhere).
  depends_on "ohos-sdk" => :build

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/ohos-compat-shim/LICENSE
    Resources/ohos-compat-shim/README.md
    Resources/ohos-compat-shim/bin/ohos-shim
    Resources/ohos-compat-shim/src/checkdep.c
    Resources/ohos-compat-shim/src/ohos_compat_check.c
    Resources/ohos-compat-shim/src/ohos_compat_shim.c
  ].freeze

  def install
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    staged = buildpath/"ohos-compat-shim"
    RESOURCE_FILES.each do |file|
      odie "missing tap resource: #{file}" unless (tap_root/file).exist?
      dst = staged/Pathname(file).relative_path_from(Pathname("Resources/ohos-compat-shim"))
      dst.dirname.mkpath
      cp tap_root/file, dst
    end

    # Bypass superenv cc shim (injects DT_RUNPATH making bottle non-relocatable);
    # this .so only needs libc/libdl from the preloading host.
    clang = formula_opt_bin("ohos-sdk")/"clang"
    system clang, "-shared", "-fPIC",
           "-o", staged/"libohos_compat.so",
           staged/"src/ohos_compat_shim.c",
           "-O2", "-Wall", "-Wextra", "-ldl"
    lib.install staged/"libohos_compat.so"

    # Companion .so for ohos-compat-check's dlopen/.dynsym probe (see src/checkdep.c).
    system clang, "-shared", "-fPIC",
           "-o", staged/"libohos_compat_checkdep.so",
           staged/"src/checkdep.c",
           "-O2", "-Wall", "-Wextra", "-ldl"
    lib.install staged/"libohos_compat_checkdep.so"

    # `ohos-shim check` probes whether each symptom is still reproducible on this device,
    # so HarmonyOS 7.0+ can discover which OHOS_COMPAT_SHIM_DISABLE entries are safe.
    system clang, "-rdynamic", "-pthread",
           "-o", staged/"ohos-compat-check",
           staged/"src/ohos_compat_check.c",
           "-O2", "-Wall", "-Wextra", "-ldl"
    libexec.install staged/"ohos-compat-check"

    # Launcher: `ohos-shim <cmd>` preloads the shim; `ohos-shim check` runs the probe.
    # Resolves .so/check binary via ../lib/../libexec relative to itself.
    bin.install staged/"bin/ohos-shim"

    # Source-only install so check sources can be built on machines without harmonybrew.
    pkgshare.install staged/"src/ohos_compat_check.c", staged/"src/checkdep.c"
  end

  test do
    assert_path_exists lib/"libohos_compat.so"
    assert_path_exists lib/"libohos_compat_checkdep.so"
    assert_path_exists libexec/"ohos-compat-check"
    assert_match "usage: ohos-shim", shell_output("#{bin}/ohos-shim 2>&1", 64)
    # `check` verdicts depend on real device sandbox behavior (CI differs from hardware),
    # so only assert it runs and produces a report.
    assert_match "OHOS_COMPAT_SHIM_DISABLE=", shell_output("#{bin}/ohos-shim check --rounds 1")
  end
end
