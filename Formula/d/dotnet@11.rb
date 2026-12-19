class DotnetAT11 < Formula
  OHOS_SOURCE_REVISION = "d203efbcc95e6e682202de9bfe890a1bfd20a3f9".freeze

  desc ".NET Core"
  homepage "https://dotnet.microsoft.com/"
  license "MIT"
  revision 1
  version_scheme 1
  compatibility_version 9

  stable do
    if OS.ohos?
      url "https://github.com/dotnet/dotnet/archive/d203efbcc95e6e682202de9bfe890a1bfd20a3f9.tar.gz"
      sha256 "d639e309529b1f635d173bf4083143ebe0a3bafda8c24b0e148229aab74a0ebc"
      version "11.0.101"
      patch do
        url "https://github.com/dotnet/runtime/commit/d89205572858c883d9ab16a3089a13782e7f4d7e.patch?full_index=1"
        sha256 "9228a8475b8e6e2b21b007ef86fc059d0885f52cef456781a2b223e6767e6b36"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/136435"
      end
      patch do
        url "https://github.com/dotnet/arcade/commit/fff3b6bbfb248b9e0da90f46a45a1a6be2ab286a.patch?full_index=1"
        sha256 "707f64192bece3d161a0c1c90bb31ef67b5110968a55882b87a12e6846f3b5c6"
        type :backport
        resolves "https://github.com/dotnet/arcade/pull/17608"
      end
      patch do
        url "https://github.com/dotnet/arcade/commit/b24cfcebe19aa2ef5241d2580debed1bca211981.patch?full_index=1"
        sha256 "97e8a74edade0d3d5d2d64d05123265326b7d58574b549c5b8111b99ee464d9a"
        type :backport
        resolves "https://github.com/dotnet/arcade/pull/17723"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/14399016e4c8f63262af521ecd8197f9d38dbb29.patch?full_index=1"
        sha256 "3ca76a7204e2032337283b8e594d06b81079cad5716cb873b801cfcb79d7fe14"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/132953"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/7408c77328c2a188ef73dc3b577eed5176cfef60.patch?full_index=1"
        sha256 "a0cb58e5a1397451552bfca061a6f8a18c67e9911c1dc8faa2a3139faaac7f1f"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/134670"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/5b3285fb8158c7c721dd329bcdff997ea5a0a0f8.patch?full_index=1"
        sha256 "7f65675c96675063cb4c4bdf6a5b79c3c5e01db460d13e78d0f24552b0691357"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/135321"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/f586103dc36f38cb2e95ebebe390e6b629315039.patch?full_index=1"
        sha256 "7ba87c30ae50fd5a96b0fa9b36c35a69aa1483b95845447ba3f5453f6df21e54"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/135808"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/345da8f18d3296efc78703a0b5a60529955aeb06.patch?full_index=1"
        sha256 "bb0303e8493427cd58727e685729018c43286a1253ef865aae83b00953d7f21a"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/135838"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/207ab0e5cfd10137f55be0b2ea8e8c493d0865fd.patch?full_index=1"
        sha256 "40c3b53484634de8af2f80b7eb53d105efe3d306e76e6d17f6ff70255953dab3"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/135839"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/b37852e7e2cb894426fc122e9b3fae46667552a8.patch?full_index=1"
        sha256 "dd825ec88f53a35edc94959b2546b7aa14ece01b94be31cb76816aa9c25d7a6b"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/135863"
      end
      patch do
        url "https://github.com/dotnet/runtime/commit/d260b5c598ab285046e217c012f6d7126947b06a.patch?full_index=1"
        sha256 "3b3f4597118d0cf4b3450d850f5ec85d48244f9e252f7f8ed2fbf931e639830b"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/136131"
      end
      patch do
        url "https://github.com/dotnet/msbuild/commit/782417e68a7a1b889fe6369e21380c04fe8c3609.patch?full_index=1"
        sha256 "7501d2bb240f1b85fbed87d08dd812362359393a5374de57bf0e9f50f5772a2f"
        directory "src/msbuild"
        type :backport
        resolves "https://github.com/dotnet/msbuild/pull/15342"
      end
      patch do
        file "Patches/dotnet@11/0001-build-infrastructure.patch"
      end
      patch do
        file "Patches/dotnet@11/0002-runtime.patch"
      end
      patch do
        file "Patches/dotnet@11/0003-sdk.patch"
      end
      patch do
        file "Patches/dotnet@11/0004-aspnetcore.patch"
      end
      next
    end

    # Source-build tag announced at https://github.com/dotnet/source-build/discussions
    url "https://github.com/dotnet/dotnet/releases/download/v11.0.100/release.json"
    sha256 "007b0ad9b0cf567e35fab4db99fd01310e906e8566f57b437141ca314edc30cd"

    resource "src" do
      url "https://github.com/dotnet/dotnet/archive/refs/tags/v11.0.100.tar.gz"
      sha256 "d133a74d6bb0b7eccdbfc96bf81950767691c08f88f9e25a374de92ab4d31b34"

      livecheck do
        formula :parent
      end

      on_macos do
        # FIXME: Workaround for brew sandbox. See if upstream can add support to override /tmp
        patch do
          file "Patches/dotnet/brew-sandbox-workaround.diff"
          type :unofficial
        end
      end
    end

    resource "1xx" do
      url "https://github.com/dotnet/dotnet/archive/refs/tags/v11.0.100.tar.gz"
      sha256 "d133a74d6bb0b7eccdbfc96bf81950767691c08f88f9e25a374de92ab4d31b34"

      livecheck do
        url "https://github.com/dotnet/dotnet/releases/download/v#{LATEST_VERSION}/release.json"
        regex(/^v?(\d+\.\d+\.1\d\d)$/i)
        strategy :json do |json, regex|
          channel_url = "https://builds.dotnet.microsoft.com/dotnet/release-metadata/#{json["channel"]}/releases.json"
          channel_json = JSON.parse(Homebrew::Livecheck::Strategy.page_content(channel_url)[:content])
          latest_release = channel_json["releases"]&.find { |release| release["release-version"] == json["release"] }
          next if latest_release.blank?

          latest_release["sdks"]&.filter_map do |sdk|
            sdk["version"]&.[](regex, 1)
          end
        end
      end

      on_macos do
        # FIXME: Workaround for brew sandbox. See if upstream can add support to override /tmp
        patch do
          file "Patches/dotnet/brew-sandbox-workaround.diff"
          type :unofficial
        end

        # FIXME: Skip installer build on macOS - prevents CreatePkg target errors
        patch do
          file "Patches/dotnet/skipinstallerbuild.diff"
          type :unofficial
          resolves "https://github.com/dotnet/runtime/issues/122832"
        end
      end

      # Avoid OpenSSL APIs missing from the shim with OpenSSL 4.1
      patch do
        url "https://github.com/dotnet/runtime/commit/d89205572858c883d9ab16a3089a13782e7f4d7e.patch?full_index=1"
        sha256 "9228a8475b8e6e2b21b007ef86fc059d0885f52cef456781a2b223e6767e6b36"
        directory "src/runtime"
        type :backport
        resolves "https://github.com/dotnet/runtime/pull/136435"
      end
    end

    resource "1xx-manifest" do
      url "https://github.com/dotnet/dotnet/releases/download/v11.0.100/release.json"
      sha256 "007b0ad9b0cf567e35fab4db99fd01310e906e8566f57b437141ca314edc30cd"

      livecheck do
        url "https://github.com/dotnet/dotnet/releases/download/v#{LATEST_VERSION}/release.json"
        regex(/^v?(\d+\.\d+\.1\d\d)$/i)
        strategy :json do |json, regex|
          channel_url = "https://builds.dotnet.microsoft.com/dotnet/release-metadata/#{json["channel"]}/releases.json"
          channel_json = JSON.parse(Homebrew::Livecheck::Strategy.page_content(channel_url)[:content])
          latest_release = channel_json["releases"]&.find { |release| release["release-version"] == json["release"] }
          next if latest_release.blank?

          latest_release["sdks"]&.filter_map do |sdk|
            sdk["version"]&.[](regex, 1)
          end
        end
      end
    end
  end

  if OS.ohos?
    livecheck do
      skip "OpenHarmony uses a pinned .NET 11.0.100 source tag"
    end
  else
    # Check blob storage JSON so that resources' livechecks work during version bump
    livecheck do
      url "https://builds.dotnet.microsoft.com/dotnet/release-metadata/releases-index.json"
      regex(/^v?(\d+\.\d+\.\d{3})$/i)
      strategy :json do |json, regex|
        json["releases-index"]&.filter_map do |channel|
          next if channel["support-phase"] != "active"

          channel["latest-sdk"]&.[](regex, 1)
        end
      end
    end
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/dotnet@11-v11.0.101-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "44879ac761c4481699c8cc09c56d628f39023bdec9f6ea6cdd26cbea34c46ce7"
  end

  head do
    url "https://github.com/dotnet/dotnet.git", branch: "release/11.0.1xx"

    on_macos do
      depends_on xcode: :build # for xcodebuild
    end
  end

  depends_on "cmake" => :build
  depends_on "ninja" => :build
  depends_on "pkgconf" => :build
  depends_on "rapidjson" => :build
  depends_on "brotli"
  depends_on "icu4c@79"
  depends_on "openssl@4"
  depends_on "zstd"

  uses_from_macos "cpio" => :build
  uses_from_macos "python" => :build
  uses_from_macos "krb5"

  on_macos do
    depends_on "bash" => :build
    depends_on "grep" => :build # grep: invalid option -- P
  end

  if OS.ohos?
    depends_on "binutils" => :build
    depends_on "patchelf" => :build
    depends_on "xz" => :build
    depends_on "ohos-selfsign"

    # The v11.0.100 tag's global.json pins the bootstrap SDK to
    # 11.0.100-rc.2.26504.105. Use the official linux-musl-arm64 build: it is the
    # v11 compiler and, being musl, runs natively on OpenHarmony without any glibc
    # shim. Rebuilding source-build externals with this SDK keeps them on
    # System.Runtime 11 (a newer SDK produces 12 references and CS1705).
    resource "bootstrap-sdk" do
      url "https://builds.dotnet.microsoft.com/dotnet/Sdk/11.0.100/" \
          "dotnet-sdk-11.0.100-linux-musl-arm64.tar.gz"
      sha256 "693ecb58eecdfb2ebc31dd5310e2b897ff51e76c9ac2ac4ddf43f4ddcce1f9db"
    end

    # v11 source-build assets from the official .NET feed.
    resource "bootstrap-artifacts" do
      url "https://builds.dotnet.microsoft.com/dotnet/source-build/" \
          "Private.SourceBuilt.Artifacts.11.0.100-rtm.26529.118.centos.10-x64.tar.gz"
      sha256 "61aa98655e3c023899b08099c453072470b2f9692824296e898886fe06294da0"
    end

    # The official linux-musl SDK is built for Alpine. OpenHarmony's musl is not
    # binary-compatible with it (it lacks libstdc++, libgcc and robust-mutex
    # entry points), so stage Alpine's musl loader + runtime libraries from
    # official Alpine Linux packages and point the SDK binaries at them with
    # patchelf. Everything the bootstrap SDK loads then stays in Alpine's ABI
    # instead of mixing with OpenHarmony's libc.
    resource "bootstrap-alpine-musl" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/musl-1.2.5-r4.apk", using: :nounzip
      sha256 "71d53cd568d014bf71fa3f76819ddcd68d4f2ec5d9e9203e8ad4dd44667b9e9f"
    end

    resource "bootstrap-alpine-libgcc" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/libgcc-13.2.1_git20240309-r1.apk", using: :nounzip
      sha256 "0d6aabf922c91c8bfc62cf625366a6669d67048c3a4fef2318a1246f152de2c0"
    end

    resource "bootstrap-alpine-libstdcxx" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/libstdc++-13.2.1_git20240309-r1.apk", using: :nounzip
      sha256 "ee68ab3af02350f2135b6c0de393a55be88fbb20171e6182cdda6517c38b60a0"
    end

    resource "bootstrap-alpine-libssl" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/libssl3-3.3.7-r0.apk", using: :nounzip
      sha256 "7074e5b8fa4560e4bfd1566da365f2cf33c76be91eeeaf27d95a99fe00552164"
    end

    resource "bootstrap-alpine-libcrypto" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/libcrypto3-3.3.7-r0.apk", using: :nounzip
      sha256 "2831d5455f72447b266be24800b51dbadcbadf6628611cbb0e7c81f467552967"
    end

    resource "bootstrap-alpine-zlib" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/zlib-1.3.2-r0.apk", using: :nounzip
      sha256 "08057738baed0c0e2e98a0c064abaa658974915e874664fc78694999bec37609"
    end

    resource "bootstrap-alpine-icu-libs" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/icu-libs-74.2-r1.apk", using: :nounzip
      sha256 "193583994519ca266a7b8e768483dc0d361868b5f22a2a1345bdabd3fbd04ee0"
    end

    resource "bootstrap-alpine-icu-data" do
      url "https://dl-cdn.alpinelinux.org/alpine/v3.20/main/aarch64/icu-data-full-74.2-r1.apk", using: :nounzip
      sha256 "44cc57b656eed1666b70928434fa0507994c37dbf09b38dd5e3183e69626e340"
    end

    # The OpenHarmony Bash crashes on nested command substitutions in script files.
    resource "bootstrap-bash" do
      url "https://deb.debian.org/debian/pool/main/b/bash/bash-static_5.2.37-2+b10_arm64.deb", using: :nounzip
      sha256 "7353d15a7160940496204ca38b6c00495995c389b4c3946d9b1f83b1b0b7a06e"
    end
  end

  on_linux do
    depends_on "libunwind"
    depends_on "lttng-ust" unless OS.ohos? # CoreCLR disables the LTTng event source on OpenHarmony.
    depends_on "zlib-ng-compat"

    on_intel do
      depends_on "llvm" => :build

      fails_with :gcc do
        cause "Illegal instruction when running crossgen2"
      end
    end
  end

  resource "docfx", :test do
    url "https://github.com/dotnet/docfx/archive/refs/tags/v2.81.0.tar.gz"
    sha256 "55b492cab70a7f883ea5e9a7a134a23d25d70e97153b61d1083ad6b5fa6e2d68"

    livecheck do
      url "https://formulae.brew.sh/api/formula/docfx.json"
      strategy :json do |json|
        json.dig("versions", "stable")
      end
    end
  end

  # Perform "1xx" or "2xx/3xx/4xx" Band Bootstrap. Skipping stage 2 as didn't work via documented steps
  # https://github.com/dotnet/source-build/blob/main/Documentation/feature-band-source-building.md
  def bootstrap_build(with_shared_components: nil)
    prep_args = %w[--no-shared-components] if with_shared_components
    args = %w[
      --clean-while-building
      --source-only
    ]
    # CoreCLR's source-build config cannot find liblttng-ust on OpenHarmony and the
    # LTTng event source is unavailable there. Use system libs but disable LTTng.
    # Keep the option and value as separate argv elements.
    args += OS.ohos? ? %w[--with-system-libs all-lttng] : %w[--with-system-libs all]
    args += ["--release-manifest", "release.json"] if build.stable? && !OS.ohos?
    args += ["--with-shared-components", with_shared_components] if with_shared_components
    on_linux do
      args << "-p:PortableBuild=true"
    end

    if OS.ohos?
      prepare_ohos_bash
      prepare_ohos_bootstrap
      sdk = buildpath/"bootstrap-sdk"
      feed = buildpath/"bootstrap-feed"
      resource("bootstrap-artifacts").stage { feed.install Pathname.pwd.children }
      prep_args = [
        "--no-sdk",
        "--no-artifacts",
        "--no-bootstrap",
        "--with-sdk", sdk.to_s,
        "--with-packages", feed.to_s
      ]
      args += %w[--os openharmony --arch arm64 --rid openharmony-arm64]
      args += ["--source-repository", "https://github.com/dotnet/dotnet", "--source-version", OHOS_SOURCE_REVISION]
      args += ["--with-sdk", sdk.to_s, "--with-packages", feed.to_s]
      args << "-p:WarningsNotAsErrors=CS8602"
    end

    # FIXME: Workaround for brew sandbox. See if upstream can add support to override /tmp
    on_macos do
      # `prep-source-build.sh` runs binary detection with the prebuilt SDK, so patch its MSBuild first
      system "./prep-source-build.sh", "--no-binary-removal", *prep_args
      # Avoid worker nodes and the task hosts of `Directory.Build.rsp`'s `/mt`,
      # which the unpatched bootstrap MSBuild cannot reach
      system ".dotnet/dotnet", "build", "src/msbuild/src/MSBuild/MSBuild.csproj", "--configuration", "Release",
             "-maxcpucount:1", "-noAutoResponse"
      # Replace the bootstrap SDK's MSBuild with the patched one
      cp Dir["src/msbuild/artifacts/bin/MSBuild/Release/net*/{MSBuild,Microsoft.Build*}.dll"],
         Dir[".dotnet/sdk/*"].first
      # `build.sh` builds MSBuild again into the same directory
      rm_r "src/msbuild/artifacts"
    end
    system "./prep-source-build.sh", *prep_args
    if OS.ohos?
      prepare_ohos_il_tools
      build_ohos_sdk(args)
    else
      system "./build.sh", *args
      buildpath.install "artifacts/assets/Release"
    end
  end

  def build_ohos_sdk(args)
    ohai "Building the OpenHarmony SDK with #{args.join(" ")}"
    # A subprocess can retain build.sh's log descriptor after build.sh exits.
    # Check the direct child's exit status independently of its output.
    File.open(logs/"vmr-build.log", "w+") do |log|
      pid = Process.spawn("./build.sh", *args, out: log.path, err: [:child, :out], pgroup: true)
      packaged = false
      exit_deadline = nil
      loop do
        log.each_line do |line|
          print line
          packaged ||= line.include?("Packaged source-built artifacts to ")
          if packaged && exit_deadline.nil? && line.start_with?("Time Elapsed ")
            exit_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 120
          end
        end
        $stdout.flush

        if (result = Process.wait2(pid, Process::WNOHANG))
          pid = nil
          print log.read
          status = result.last
          odie "The OpenHarmony SDK build failed (#{status})" unless status.success?

          break
        end

        if exit_deadline && Process.clock_gettime(Process::CLOCK_MONOTONIC) >= exit_deadline
          IO.popen(["ps", "-A", "-o", "PID,PPID,PGID,STAT,WCHAN,COMM"]) do |processes|
            print processes.gets
            processes.each_line { |line| print line if line.split[2] == pid.to_s }
          end
          odie "The OpenHarmony SDK build did not exit after its MSBuild summary"
        end

        sleep 1
      end
    ensure
      if pid
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH
          # The build can exit while diagnostics are being printed.
        end
        Process.wait(pid)
      end
    end
  end

  def prepare_ohos_bootstrap
    sdk = buildpath/"bootstrap-sdk"
    alpine = buildpath/"bootstrap-alpine"
    alpine.mkpath
    resource("bootstrap-sdk").stage { sdk.install Pathname.pwd.children }
    %w[
      bootstrap-alpine-musl
      bootstrap-alpine-libgcc
      bootstrap-alpine-libstdcxx
      bootstrap-alpine-libssl
      bootstrap-alpine-libcrypto
      bootstrap-alpine-zlib
      bootstrap-alpine-icu-libs
      bootstrap-alpine-icu-data
    ].each do |res|
      resource(res).stage do
        apk = Pathname.glob("*.apk").fetch(0)
        system "tar", "-xzf", apk.to_s, "-C", alpine.to_s
      end
    end
    # Merge Alpine /usr/lib/*.so* into /lib so a single rpath dir resolves all libraries.
    usr_lib = alpine/"usr/lib"
    if usr_lib.directory?
      Pathname.glob("#{usr_lib}/*.so*").each do |lib|
        target = alpine/"lib"/lib.basename
        next if target.exist? || target.symlink?

        cp_r lib, target
      end
    end

    # The official linux-musl SDK has no OpenHarmony apphost pack. Self-contained
    # build tools (e.g. ILCompiler) need one to resolve; the bootstrap can reuse
    # the SDK's own musl apphost. The real target apphost pack is built by the
    # installer from source and shipped in the final SDK.
    musl_pack = sdk/"packs/Microsoft.NETCore.App.Host.linux-musl-arm64"
    apphost_src = Pathname.glob("#{musl_pack}/*/runtimes/linux-musl-arm64/native").first
    if apphost_src
      versions = musl_pack.children.map { |v| v.basename.to_s } + ["11.0.0-dev"]
      versions.uniq.each do |ver|
        dst = sdk/"packs/Microsoft.NETCore.App.Host.openharmony-arm64"/ver/"runtimes/openharmony-arm64/native"
        dst.mkpath
        cp_r apphost_src.children, dst
      end
    end

    patchelf = formula_opt_bin("patchelf")/"patchelf"
    readelf = which("readelf") || (formula_opt_bin("binutils")/"readelf")
    # Homebrew's Resource#stage chdirs into the archive when it has a single
    # top-level directory, so locate the staged files instead of assuming a
    # layout.
    loader = Pathname.glob("#{alpine}/**/ld-musl-aarch64.so.1").first
    odie "The staged Alpine musl loader is missing" if loader.nil?
    libdir = loader.dirname
    icu_data = Pathname.glob("#{alpine}/**/icudt*.dat").first
    odie "The staged Alpine ICU data is missing" if icu_data.nil?

    # Point every bootstrap SDK binary at the staged Alpine loader/libraries.
    # Using an rpath keeps the bootstrap's Alpine ABI isolated from the
    # OpenHarmony tools that share LD_LIBRARY_PATH during the build.
    script = <<~SH
      find "#{sdk}" -type f | while read -r file; do
        if "#{readelf}" -l "$file" 2>/dev/null | grep -q "Requesting program interpreter"; then
          "#{patchelf}" --set-interpreter "#{loader}" --force-rpath --set-rpath "#{libdir}" "$file" || true
        elif "#{readelf}" -h "$file" 2>/dev/null | grep -q "DYN"; then
          "#{patchelf}" --force-rpath --set-rpath "#{libdir}" "$file" || true
        fi
      done
    SH
    system "bash", "-c", script

    ENV["DOTNET_ROOT"] = sdk.to_s
    # The linux-musl SDK links against Alpine's ICU; point its runtime data
    # loader at the staged copy. OpenHarmony's ICU lives at a different version
    # path, so this does not affect target tools.
    ENV["ICU_DATA"] = icu_data.dirname.to_s
    # Keep the bootstrap SDK on its Alpine libraries: OpenHarmony's openssl in
    # LD_LIBRARY_PATH has the same soname but an incompatible ABI, which makes
    # the SDK abort with "No usable version of libssl was found".
    ENV.prepend_path "LD_LIBRARY_PATH", libdir.to_s
    system sdk/"dotnet", "--version"
  end

  def prepare_ohos_bash
    bootstrap_bin = buildpath/"bootstrap-bin"
    resource("bootstrap-bash").stage do
      system formula_opt_bin("binutils")/"ar", "x", Pathname.glob("*.deb").fetch(0)
      system "tar", "-I", formula_opt_bin("xz")/"xz", "-xf", "data.tar.xz"
      bootstrap_bin.install "usr/bin/bash-static" => "bash"
    end
    ENV.prepend_path "PATH", bootstrap_bin
  end

  def prepare_ohos_il_tools
    # Source-build-assets needs ILAsm and ILDasm before the runtime build. Build
    # just those native tools from this source tree in a separate directory.
    system "src/runtime/src/coreclr/build-runtime.sh",
           "-arm64", "-release", "-os", "openharmony", "-hostos", "openharmony",
           "-ninja", "-targetrid", "openharmony-arm64", "-component", "iltools", "-subdir", "bootstrap-iltools",
           "-cmakeargs", "-DCLR_CMAKE_TARGET_ARCH=arm64",
           "-cmakeargs", "-DCLR_DOTNET_RID=openharmony-arm64",
           "-cmakeargs", "-DCMAKE_FIND_ROOT_PATH=#{HOMEBREW_PREFIX}",
           "-cmakeargs", "-DCMAKE_EXECUTABLE_FORMAT=ELF",
           "-cmakeargs", "-DCLR_CMAKE_USE_SYSTEM_RAPIDJSON=true",
           "-cmakeargs", "-DRAPIDJSON_INCLUDE_DIR=#{formula_opt_include("rapidjson")}",
           "-cmakeargs", "-DFEATURE_EVENTSOURCE_XPLAT=0",
           "-cmakeargs", "-DOHOS_STL=c++_static"
    native = Pathname.pwd/"src/runtime/artifacts/bin/coreclr/openharmony.arm64.Release/bootstrap-iltools"
    %w[ilasm ildasm].each { |tool| odie "Missing built OpenHarmony #{tool}" unless (native/tool).executable? }
    ENV["ILAsmToolPath"] = native.to_s
    ENV["ILDAsmToolPath"] = native.to_s
  end

  def find_ohos_nativeaot_package(packages, pack_id)
    package = packages.select do |path|
      name = path.basename.to_s
      name.start_with?("#{pack_id}.") && name.end_with?(".nupkg") && !name.end_with?(".symbols.nupkg")
    end.min
    odie "NativeAOT package #{pack_id} missing from the runtime build output" if package.nil?

    package
  end

  def install
    odie "Use the pinned source version on OpenHarmony" if OS.ohos? && build.head?

    # Make sure CoreCLR builds with our compiler shims
    ENV["CLR_CC"] = which(ENV.cc)
    ENV["CLR_CXX"] = which(ENV.cxx)
    ENV["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"

    if OS.mac?
      # Need GNU grep (Perl regexp support) to use release manifest rather than git repo
      ENV.prepend_path "PATH", formula_opt_libexec("grep")/"gnubin"

      # Avoid mixing CLT and Xcode.app when building CoreCLR component which can
      # cause undefined symbols, e.g. __swift_FORCE_LOAD_$_swift_Builtin_float
      ENV["SDKROOT"] = MacOS.sdk_for_formula(self).path
    elsif OS.ohos?
      ENV["OHOS_NDK_HOME"] = "/opt/ohos-sdk/ohos"
      ENV["DotNetOhosSystemRoot"] = HOMEBREW_PREFIX.to_s
      # The MSBuild server hangs inside the OHOS (musl) container during the
      # SDK build. Force in-process builds and no node reuse.
      ENV["DOTNET_CLI_USE_MSBUILD_SERVER"] = "0"
      ENV["MSBUILDDISABLENODEREUSE"] = "1"
      ENV["UseSharedCompilation"] = "false"
      # The staged OHOS bootstrap SDK is launched directly by prep/build; it
      # needs the ICU/OpenSSL/zlib search paths that bin/dotnet provides at runtime.
      ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("icu4c@79")/"lib"
      ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("openssl@3")/"lib"
      ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("zlib-ng-compat")/"lib"
      %w[brotli icu4c@79 krb5 libunwind openssl@4 rapidjson zlib-ng-compat zstd].each do |name|
        ENV.prepend_path "CMAKE_PREFIX_PATH", formula_opt_prefix(name)
      end
    else
      ENV.append_path "LD_LIBRARY_PATH", dep("icu4c").opt_lib
    end

    if build.head? || OS.ohos?
      (buildpath/"dotnet").install buildpath.children
    else
      odie "Update src resource to #{version}!" if version != resource("src").version
      odie "Update 1xx resource to #{version}!" if version != resource("1xx").version && version.patch.to_i < 200
      odie "Update 1xx and/or 1xx-manifest resource!" if resource("1xx").version != resource("1xx-manifest").version
      (buildpath/"dotnet").install resource("1xx"), resource("1xx-manifest")

      release = JSON.parse(File.read("release.json"))["release"]
      release_1xx = JSON.parse(File.read("dotnet/release.json"))["release"]
      odie "1xx resource uses .NET Runtime #{release_1xx} but was expecting #{release}!" if release != release_1xx
    end

    cd "dotnet" do
      if OS.ohos?
        # Propagate the patched root Arcade eng/common/native files into subrepos.
        %w[src/arcade src/runtime src/sdk].each do |subrepo|
          cp %w[eng/common/native/init-distro-rid.sh eng/common/native/init-os-and-arch.sh],
             "#{subrepo}/eng/common/native"
        end
        %w[src/arcade src/aspnetcore src/runtime src/sdk].each do |subrepo|
          cp "eng/common/native/NativeAotSupported.props", "#{subrepo}/eng/common/native"
        end
      end
      bootstrap_build
    end

    if build.stable? && !OS.ohos? && version.patch.to_i >= 200
      mkdir "1xx-artifacts"
      system "tar", "-ozxvf", Dir["Release/Private.SourceBuilt.Artifacts.*.tar.gz"].first, "-C", "1xx-artifacts"
      rm_r(["Release", "dotnet"])
      (buildpath/"dotnet").install resource("src"), "release.json"

      cd "dotnet" do
        bootstrap_build with_shared_components: buildpath/"1xx-artifacts"
      end
    end

    libexec.mkpath
    if OS.ohos?
      # Reuse the SDK already extracted by the VMR source build.
      extracted = buildpath/"dotnet/artifacts/obj/extracted-dotnet-sdk"
      odie "No extracted SDK directory found at #{extracted}" unless extracted.directory?
    else
      sdk_archive = "Release/dotnet-sdk-*.tar.gz"
      tarball = buildpath.glob(sdk_archive).first
      odie "No SDK archive found matching #{sdk_archive}" if tarball.nil?
      system "tar", "--extract", "--file", tarball, "--directory", libexec
    end

    if OS.ohos?
      ohai "Staging OpenHarmony NativeAOT packs"
      packages = (buildpath/"dotnet/artifacts/packages/Release/Shipping/runtime").children
      # On-device NativeAOT (enabled by Patches/dotnet@11/0002-runtime.patch): stage the
      # ILCompiler and NativeAOT runtime packs where the SDK discovers them
      # (DOTNET_ROOT/packs/<id>/<version>, see ProcessFrameworkReferences'
      # GetPackPath) so restores use them instead of downloading. The two
      # RID-agnostic packages go to library-packs/, which the SDK appends as
      # a restore source automatically (Microsoft.NET.NuGetOfflineCache.targets).
      {
        "runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler"     => true,
        "Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64" => false,
      }.each do |pack_id, sign_tools|
        nupkg = find_ohos_nativeaot_package(packages, pack_id)
        pack_version = nupkg.basename.to_s.delete_prefix("#{pack_id}.").delete_suffix(".nupkg")
        dest = extracted/"packs"/pack_id/pack_version
        ohai "Creating #{dest}"
        dest.mkpath
        system "unzip", "-q", "-o", nupkg.to_s, "-d", dest.to_s
        next unless sign_tools

        # NuGet restores would re-extract unsigned, non-executable copies, so
        # publish uses this keg copy via the packs layout. Sign after all
        # other binary processing; selfsign digests survive bottling.
        (dest/"tools").children.each do |tool|
          next unless tool.file?
          next unless BinaryPathname.wrap(tool).elf?

          tool.chmod(0755)
          system formula_opt_bin("ohos-selfsign")/"selfsign", "--force", tool.to_s
        end
      end
      library_packs = extracted/"library-packs"
      ohai "Creating #{library_packs}"
      library_packs.mkpath
      %w[Microsoft.DotNet.ILCompiler Microsoft.NET.ILLink.Tasks].each do |pkg|
        nupkg = find_ohos_nativeaot_package(packages, pkg)
        ohai "Installing #{nupkg.basename}"
        cp nupkg, library_packs
      end

      # Tool shims for the AOT link step: locate the OHOS NDK (DevEco CLT) at
      # use time and drop linker flags its lld rejects. /bin/sh is toybox, so
      # keep these POSIX (no arrays).
      aot_bin = extracted/"aot-bin"
      ohai "Creating #{aot_bin}"
      aot_bin.mkpath
      ndk_probe = <<~SH
        NDK=""
        for base in "$DEVECO_SDK_HOME" "$HOME/ohos-clt/sdk" /opt/ohos-sdk; do
          [ -n "$base" ] || continue
          for sub in default/openharmony/native llvm/native native; do
            if [ -x "$base/$sub/llvm/bin/aarch64-unknown-linux-ohos-clang" ]; then
              NDK="$base/$sub"
              break 2
            fi
          done
        done
        if [ -z "$NDK" ]; then
          echo "error: OHOS NDK not found; set DEVECO_SDK_HOME or install DevEco CLT to ~/ohos-clt" >&2
          exit 1
        fi
      SH
      clang_shim = <<~'SH'
        #!/bin/sh
        __NDK_PROBE__
        i=0
        for a in "$@"; do
          case "$a" in
            --target=*-musl*|--target=*-gnu*) continue ;;
            --gcc-toolchain=*) continue ;;
            -fuse-ld=*) continue ;;
            --discard-all|--discard-all=*) continue ;;
            -Wl,--discard-all|-Wl,--discard-all=*) continue ;;
            -Wl,--gc-sections) continue ;;
            -Wl,--compress-debug-sections=*|-gz*) continue ;;
            -Wl,-e,0x0|-Wl,-e,0x0,*) continue ;;
            -pie|-Wl,-pie|-Wl,-pie,*) continue ;;
          esac
          i=$((i+1)); eval "arg_$i=\$a"
        done
        set --
        j=0
        while [ "$j" -lt "$i" ]; do
          j=$((j+1)); eval 'set -- "$@" "$arg_'"$j"'"'
        done
        exec "$NDK/llvm/bin/aarch64-unknown-linux-ohos-clang" -L__PREFIX__/lib "$@"
      SH
      tool_shim = <<~SH
        #!/bin/sh
        __NDK_PROBE__
        exec "$NDK/llvm/bin/__TOOL__" "$@"
      SH
      {
        "clang"        => clang_shim.gsub("__NDK_PROBE__", ndk_probe)
                                    .gsub("__PREFIX__", HOMEBREW_PREFIX.to_s),
        "llvm-objcopy" => tool_shim.gsub("__NDK_PROBE__", ndk_probe).gsub("__TOOL__", "llvm-objcopy"),
        "ar"           => tool_shim.gsub("__NDK_PROBE__", ndk_probe).gsub("__TOOL__", "llvm-ar"),
      }.each do |name, body|
        shim = aot_bin/name
        shim.write body
        shim.chmod(0555)
      end

      ohai "Installing the extracted OpenHarmony SDK"
      # Rename is O(1) on the same filesystem; fall back for cross-device.
      extracted.children.each do |entry|
        target = libexec/entry.basename
        begin
          entry.rename(target)
        rescue Errno::EXDEV
          ohai "Copying #{entry.basename} across filesystems"
          cp_r entry, target
        end
      end
    end

    if OS.linux?
      # Source-only builds default `KeepNativeSymbols` to true, so the native
      # binaries keep their DWARF. That leaves build paths in the binaries and
      # adds hundreds of MB to the x86_64 bottle. Upstream asks packagers to
      # strip downstream rather than flip that switch, see
      # https://github.com/dotnet/source-build/blob/main/Documentation/debugging-support.md
      # `--strip-debug` keeps `.symtab`, so native frames still symbolise, and
      # unlike an `--only-keep-debug` split it leaves no `.dbg` files behind.
      ohai "Finding native binaries to strip" if OS.ohos?
      entries = OS.ohos? ? libexec.find : libexec.glob("**/*")
      native_binaries = entries.select { |path| path.file? && BinaryPathname.wrap(path).elf? }
      # ilc and crossgen2 are single-file bundles: their managed payload lives
      # in an overlay appended past the ELF image, which strip discards when
      # rewriting the file from its sections, leaving the tool broken at
      # runtime ("Arithmetic overflow while reading bundle").
      native_binaries.reject! { |path| %w[crossgen2 ilc].include?(path.basename.to_s) }
      system "strip", "--strip-debug", "--preserve-dates", *native_binaries
    end

    doc.install libexec.glob("*.txt")
    dotnet_env = { DOTNET_ROOT: libexec }
    if OS.ohos?
      # aot-bin first so the AOT link step's clang/llvm-objcopy/ar resolve to
      # the NDK shims; ICU path lets both dotnet and the keg ilc find ICU.
      dotnet_env[:PATH] = "#{libexec}/aot-bin:#{formula_opt_bin("ohos-selfsign")}:$PATH"
      dotnet_env[:LD_LIBRARY_PATH] = "#{formula_opt_prefix("icu4c@79")}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      # The CLI's MSBuild server fails to start on OHOS when ~/.dotnet is empty,
      # exiting silently after first-run banners; force in-process builds.
      dotnet_env[:DOTNET_CLI_USE_MSBUILD_SERVER] = "0"
    end
    (bin/"dotnet").write_env_script libexec/"dotnet", dotnet_env

    bash_completion.install "dotnet/src/sdk/scripts/register-completions.bash" => "dotnet"
    zsh_completion.install "dotnet/src/sdk/scripts/register-completions.zsh" => "_dotnet"
    man1.install Utils::Gzip.compress(*buildpath.glob("dotnet/src/sdk/documentation/manpages/sdk/*.1"))
    man7.install Utils::Gzip.compress(*buildpath.glob("dotnet/src/sdk/documentation/manpages/sdk/*.7"))
  end

  def caveats
    <<~EOS
      For other software to find dotnet you may need to set:
        export DOTNET_ROOT="#{opt_libexec}"

      NativeAOT publishing (`dotnet publish -r openharmony-arm64 -p:PublishAot=true`)
      additionally needs the OHOS NDK from DevEco CLT: set DEVECO_SDK_HOME or
      install it to ~/ohos-clt. AOT binaries dlopen ICU at runtime; bundle
      icu4c@79's libicuuc/libicui18n/libicudata (or another ICU >= 73) with
      your app, and selfsign the produced executable before running it.
    EOS
  end

  test do
    ENV["XDG_RUNTIME_DIR"] = testpath

    if OS.ohos?
      assert_match(/^\s*RID:\s+openharmony(?:\.\d+)?-arm64\s*$/, shell_output("#{bin}/dotnet --info"))
      runtimes = shell_output("#{bin}/dotnet --list-runtimes")
      assert_match "Microsoft.NETCore.App #{version.major_minor}.", runtimes
      assert_match "Microsoft.AspNetCore.App #{version.major_minor}.", runtimes
    else
      assert_match version.to_s, shell_output("#{bin}/dotnet --version")
    end

    target_framework = "net#{version.major_minor}"

    (testpath/"test.cs").write <<~CS
      using System;

      namespace Homebrew
      {
        public class Dotnet
        {
          public static void Main(string[] args)
          {
            var joined = String.Join(",", args);
            Console.WriteLine(joined);
          }
        }
      }
    CS

    (testpath/"test.csproj").write <<~XML
      <Project Sdk="Microsoft.NET.Sdk">
        <PropertyGroup>
          <OutputType>Exe</OutputType>
          <TargetFrameworks>#{target_framework}</TargetFrameworks>
          <PlatformTarget>AnyCPU</PlatformTarget>
          <RootNamespace>Homebrew</RootNamespace>
          <PackageId>Homebrew.Dotnet</PackageId>
          <Title>Homebrew.Dotnet</Title>
          <Product>$(AssemblyName)</Product>
          <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
        </PropertyGroup>
        <ItemGroup>
          <Compile Include="test.cs" />
        </ItemGroup>
      </Project>
    XML

    system bin/"dotnet", "build", "--framework", target_framework, "--output", testpath, testpath/"test.csproj"
    output = shell_output("#{bin}/dotnet run --framework #{target_framework} #{testpath}/test.dll a b c")
    assert_equal "#{testpath}/test.dll,a,b,c\n", output

    if OS.ohos?
      ENV["DOTNET_ROOT"] = libexec.to_s
      assert_equal "a,b,c\n", shell_output("#{testpath}/test a b c")

      # NativeAOT wiring: assert the staged keg ilc kept its exec bit and ELF
      # shape, and that a PublishAot restore resolves entirely from packs/ and
      # library-packs/ without downloading the big packs. ilc is not executed
      # here: the CI container's seccomp profile kills it with SIGSYS (exit
      # 159) although the same binary runs fine on-device.
      ilc = Dir[libexec/"packs/runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler/*/tools/ilc"].first
      assert ilc, "ILCompiler pack not staged in keg"
      assert_predicate Pathname(ilc), :executable?, "keg ilc lost its exec bit"
      assert_equal "\x7fELF".b, File.open(ilc, "rb") { |f| f.read(4) }, "keg ilc is not an ELF binary"
      # A stripped single-file bundle keeps its ~10 MB apphost but loses the
      # managed payload overlay, so size is the cheap CI-visible signal for
      # the strip damage described in install().
      assert_operator File.size(ilc), :>, 50_000_000, "keg ilc lost its single-file bundle overlay"
      assert_includes File.binread(ilc), "runtimepack.Microsoft.NETCore.App.Runtime.openharmony-arm64".b,
                      "keg ilc single-file bundle is missing Microsoft.NETCore.App.Runtime.openharmony-arm64"
      crossgen2 = Dir[libexec/"packs/Microsoft.NETCore.App.Crossgen2.openharmony-arm64/*/tools/crossgen2"].first
      assert crossgen2, "Crossgen2 pack not staged in keg"
      assert_operator File.size(crossgen2), :>, 50_000_000, "keg crossgen2 lost its single-file bundle overlay"
      assert_includes File.binread(crossgen2), "runtimepack.Microsoft.NETCore.App.Runtime.openharmony-arm64".b,
                      "keg crossgen2 single-file bundle is missing Microsoft.NETCore.App.Runtime.openharmony-arm64"

      (testpath/"aot").mkpath
      (testpath/"aot/NuGet.config").write <<~XML
        <?xml version="1.0" encoding="utf-8"?>
        <configuration>
          <packageSources>
            <clear />
          </packageSources>
        </configuration>
      XML
      (testpath/"aot/aot.csproj").write <<~XML
        <Project Sdk="Microsoft.NET.Sdk">
          <PropertyGroup>
            <OutputType>Exe</OutputType>
            <TargetFramework>#{target_framework}</TargetFramework>
            <PublishAot>true</PublishAot>
          </PropertyGroup>
        </Project>
      XML
      (testpath/"aot/Program.cs").write "System.Console.WriteLine(\"aot\");\n"
      with_env(NUGET_PACKAGES: testpath/"nuget-cache") do
        system bin/"dotnet", "restore", "-r", "openharmony-arm64", testpath/"aot/aot.csproj"
      end
      refute Dir[testpath/"nuget-cache/runtime.openharmony-arm64*"].any?,
             "host ILCompiler pack should resolve from keg packs, not NuGet"
      refute Dir[testpath/"nuget-cache/microsoft.netcore.app.runtime.nativeaot*"].any?,
             "NativeAOT runtime pack should resolve from keg packs, not NuGet"
    end

    # Test to avoid uploading broken bottle, see https://github.com/Homebrew/homebrew-core/issues/197546
    resource("docfx").stage do
      restore_args = %w[--disable-build-servers --no-cache]
      restore_args << "-p:UseAppHost=false" if OS.ohos?
      system bin/"dotnet", "restore", "src/docfx", *restore_args
    end
  end
end
