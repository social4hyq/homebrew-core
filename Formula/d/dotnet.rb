class Dotnet < Formula
  OHOS_SOURCE_REVISION = "66faf8f6397977441cfc66db0bc8e2f541bb500a".freeze

  desc ".NET Core"
  homepage "https://dotnet.microsoft.com/"
  license "MIT"
  version_scheme 1
  compatibility_version 9

  stable do
    if OS.ohos?
      # .NET 11 source-build releases do not include OpenHarmony support. Pin the
      # official .NET 12 main commit until a source-build release includes it.
      url "https://github.com/dotnet/dotnet/archive/66faf8f6397977441cfc66db0bc8e2f541bb500a.tar.gz"
      sha256 "7ad657a27914c2a4d9cdf3da5ea637589046e0f5d87dd2a4f8c6fde94abcb118"
      version "12.0.100-alpha"
      patch do
        file "Patches/dotnet/0001-build-infrastructure.patch"
      end
      patch do
        file "Patches/dotnet/0002-runtime.patch"
      end
      patch do
        file "Patches/dotnet/0003-sdk.patch"
      end
      patch do
        file "Patches/dotnet/0004-aspnetcore.patch"
      end
      next
    end

    # Source-build tag announced at https://github.com/dotnet/source-build/discussions
    url "https://github.com/dotnet/dotnet/releases/download/v11.0.101/release.json"
    sha256 "8a7aba83972bfe6e61e9be96e3523c886049a20f4ec62a2522ef699014dcc8c8"

    resource "src" do
      url "https://github.com/dotnet/dotnet/archive/refs/tags/v11.0.101.tar.gz"
      sha256 "9c4b9e31a3246e914aa7a854771981abea6eeb7dd0f635c42fe42694e4a70149"

      livecheck do
        formula :parent
      end

      on_macos do
        # FIXME: Workaround for brew sandbox. See if upstream can add support to override /tmp
        patch do
          url "https://raw.githubusercontent.com/Homebrew/homebrew-core/47931290a8a63ac12024b1f46b48e2d239a825ff/Patches/dotnet/brew-sandbox-workaround.diff"
          sha256 "ea043c6d2acbf68291ffdc8dd607a62f70abfe54515f5ee2f323656762f8cad6"
          type :unofficial
        end
      end
    end

    resource "1xx" do
      url "https://github.com/dotnet/dotnet/archive/refs/tags/v11.0.101.tar.gz"
      sha256 "9c4b9e31a3246e914aa7a854771981abea6eeb7dd0f635c42fe42694e4a70149"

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
          url "https://raw.githubusercontent.com/Homebrew/homebrew-core/47931290a8a63ac12024b1f46b48e2d239a825ff/Patches/dotnet/brew-sandbox-workaround.diff"
          sha256 "ea043c6d2acbf68291ffdc8dd607a62f70abfe54515f5ee2f323656762f8cad6"
          type :unofficial
        end

        # FIXME: Skip installer build on macOS - prevents CreatePkg target errors
        patch do
          url "https://raw.githubusercontent.com/Homebrew/homebrew-core/47931290a8a63ac12024b1f46b48e2d239a825ff/Patches/dotnet/skipinstallerbuild.diff"
          sha256 "f7a4f9af8aca1857fe8faa64e6b9436acf053788747e8fd3a2aa30154d0d3b6c"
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
      url "https://github.com/dotnet/dotnet/releases/download/v11.0.101/release.json"
      sha256 "8a7aba83972bfe6e61e9be96e3523c886049a20f4ec62a2522ef699014dcc8c8"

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

  bottle do
    sha256 cellar: :any, arm64_golden_gate: "132b489bb349470d365f734fa8d12cb408739a61796035dce89373c43a8313f8"
    sha256 cellar: :any, arm64_tahoe:       "be3f339337a98eb16e32621fb2eb5ca25d64a99edf062682942ff4dee0e77718"
    sha256 cellar: :any, arm64_sequoia:     "06a57215dcfaf4a375ad56f364859da4bcb4898a64372ce18db58dfe6228c32d"
    sha256 cellar: :any, arm64_linux:       "438d8c0ec8ada7aa0bd1a046af20bb4edf8ffc75f6ab506b45e34663311456b3"
    sha256 cellar: :any, x86_64_linux:      "df5c6c82b5cafd5d0c0daaa8ac184e14d981c1335b6889b3f8e8059a62eec136"
  end

  if OS.ohos?
    livecheck do
      skip "OpenHarmony uses a pinned .NET 12 main commit"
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

  head do
    url "https://github.com/dotnet/dotnet.git", branch: "main"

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

    # The pinned main commit's global.json pins the bootstrap SDK to
    # 12.0.100-alpha.1.26609.104. Use the official linux-musl-arm64 build: it is
    # the matching v12 compiler and, being musl, runs natively on OpenHarmony
    # without any glibc shim.
    resource "bootstrap-sdk" do
      url "https://ci.dot.net/public/Sdk/12.0.100-alpha.1.26609.104/" \
          "dotnet-sdk-12.0.100-alpha.1.26609.104-linux-musl-arm64.tar.gz"
      sha256 "3b529058fe5dc6519a70242ac705c161bcaae91051430c9f88c89d390119b5e7"
    end

    # v12 source-build assets from the official .NET CI feed.
    resource "bootstrap-artifacts" do
      url "https://ci.dot.net/public/source-build/" \
          "Private.SourceBuilt.Artifacts.12.0.100-alpha.1.26609.104.centos.10-x64.tar.gz"
      sha256 "7a930e3ebb7ec4cd980c4901dc69ec5c222af35f4c617f893e1ddcdd2c05bce8"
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
    url "https://github.com/dotnet/docfx/archive/refs/tags/v2.82.0.tar.gz"
    sha256 "e7aa596c5fc0b5918cda1f427e6559e17aa2d3aa2e5d24af282011d0621ebef7"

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
      versions = musl_pack.children.map { |v| v.basename.to_s } + ["12.0.0-dev"]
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
          "#{patchelf}" --set-interpreter "#{loader}" --force-rpath --set-rpath "#{libdir}" "$file"
        elif "#{readelf}" -h "$file" 2>/dev/null | grep -q "DYN"; then
          "#{patchelf}" --force-rpath --set-rpath "#{libdir}" "$file"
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

  def prepare_ohos_il_tools
    # Source-build-assets needs ILAsm and ILDasm before the runtime build.
    # In .NET 12, ildasm is still built natively by build-runtime.sh while ilasm
    # is a managed tool under src/tools/ilasm.
    system "src/runtime/src/coreclr/build-runtime.sh",
           "-arm64", "-release", "-os", "openharmony", "-hostos", "openharmony",
           "-ninja", "-targetrid", "openharmony-arm64", "-component", "iltools", "-subdir", "bootstrap-iltools",
           "-cmakeargs", "-DCLR_CMAKE_TARGET_ARCH=arm64",
           "-cmakeargs", "-DCLR_DOTNET_RID=openharmony-arm64",
           "-cmakeargs", "-DCMAKE_FIND_ROOT_PATH=#{HOMEBREW_PREFIX}",
           "-cmakeargs", "-DCMAKE_EXECUTABLE_FORMAT=ELF",
           "-cmakeargs", "-DCLR_CMAKE_USE_SYSTEM_RAPIDJSON=true",
           "-cmakeargs", "-DFEATURE_EVENTSOURCE_XPLAT=0",
           "-cmakeargs", "-DOHOS_STL=c++_static"
    native = Pathname.pwd/"src/runtime/artifacts/bin/coreclr/openharmony.arm64.Release/bootstrap-iltools"
    odie "Missing built OpenHarmony ildasm" unless (native/"ildasm").executable?

    ilasm_dir = native/"ilasm-bin"
    system buildpath/"bootstrap-sdk/dotnet", "build",
           "src/runtime/src/tools/ilasm/src/ilasm/ilasm.csproj",
           "-c", "Release",
           "-p:DotNetBuildSourceOnly=true",
           "-p:SelfContained=false",
           "-p:PublishTrimmed=false",
           "-p:AotOrSingleFile=false",
           "-p:UseAppHost=false",
           "-p:RuntimeIdentifier=",
           "-p:RestoreSources=#{buildpath}/bootstrap-feed",
           # The pinned feed carries newer dependencies than the projects' minimum versions.
           "-p:WarningsNotAsErrors=NU1603",
           "-o", ilasm_dir.to_s
    (native/"ilasm").write <<~SH
      #!/bin/sh
      exec "#{buildpath}/bootstrap-sdk/dotnet" "#{ilasm_dir}/ilasm.dll" "$@"
    SH
    (native/"ilasm").chmod(0755)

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
      # needs the ICU/zlib search paths that bin/dotnet provides at runtime.
      ENV.prepend_path "LD_LIBRARY_PATH", formula_opt_prefix("icu4c@79")/"lib"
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

      ohai "Staging OpenHarmony NativeAOT packs"
      packages = (buildpath/"dotnet/artifacts/packages/Release/Shipping/runtime").children
      %w[
        runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler
        Microsoft.NETCore.App.Runtime.NativeAOT.openharmony-arm64
      ].each do |pack_id|
        nupkg = find_ohos_nativeaot_package(packages, pack_id)
        pack_version = nupkg.basename.to_s.delete_prefix("#{pack_id}.").delete_suffix(".nupkg")
        dest = extracted/"packs"/pack_id/pack_version
        ohai "Creating #{dest}"
        dest.mkpath
        system "unzip", "-q", "-o", nupkg.to_s, "-d", dest.to_s
        next unless pack_id.start_with?("runtime.")

        (dest/"tools").children.each do |tool|
          tool.chmod(0755) if tool.file? && BinaryPathname.wrap(tool).elf?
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
      extracted.children.each do |entry|
        target = libexec/entry.basename
        begin
          entry.rename(target)
        rescue Errno::EXDEV
          ohai "Copying #{entry.basename} across filesystems"
          cp_r entry, target
        end
      end
    else
      tarball = buildpath.glob("Release/dotnet-sdk-*.tar.gz").first
      system "tar", "--extract", "--file", tarball, "--directory", libexec
    end

    if OS.linux?
      # Source-only builds default `KeepNativeSymbols` to true, so the native
      # binaries keep their DWARF. That leaves build paths in the binaries and
      # adds hundreds of MB to the x86_64 bottle. Upstream asks packagers to
      # strip downstream rather than flip that switch, see
      # https://github.com/dotnet/source-build/blob/main/Documentation/debugging-support.md
      # `--strip-debug` keeps `.symtab`, so native frames still symbolise, and
      # unlike an `--only-keep-debug` split it leaves no `.dbg` files behind.
      entries = OS.ohos? ? libexec.find : libexec.glob("**/*")
      native_binaries = entries.select { |path| path.file? && BinaryPathname.wrap(path).elf? }
      # ilc and crossgen2 are single-file bundles: their managed payload lives
      # in an overlay appended past the ELF image, which strip discards when
      # rewriting the file from its sections, leaving the tool broken at
      # runtime ("Arithmetic overflow while reading bundle").
      native_binaries.reject! { |path| %w[crossgen2 ilc].include?(path.basename.to_s) } if OS.ohos?
      system "strip", "--strip-debug", "--preserve-dates", *native_binaries
    end

    doc.install libexec.glob("*.txt")
    dotnet_env = { DOTNET_ROOT: libexec }
    if OS.ohos?
      dotnet_env[:PATH] = "#{libexec}/aot-bin:$PATH"
      dotnet_env[:LD_LIBRARY_PATH] = "#{formula_opt_prefix("icu4c@79")}/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
      dotnet_env[:DOTNET_CLI_USE_MSBUILD_SERVER] = "0"
    end
    (bin/"dotnet").write_env_script libexec/"dotnet", dotnet_env

    bash_completion.install "dotnet/src/sdk/scripts/register-completions.bash" => "dotnet"
    zsh_completion.install "dotnet/src/sdk/scripts/register-completions.zsh" => "_dotnet"
    man1.install Utils::Gzip.compress(*buildpath.glob("dotnet/src/sdk/documentation/manpages/sdk/*.1"))
    man7.install Utils::Gzip.compress(*buildpath.glob("dotnet/src/sdk/documentation/manpages/sdk/*.7"))
  end

  def caveats
    <<~CAVEATS
      For other software to find dotnet you may need to set:
        export DOTNET_ROOT="#{opt_libexec}"

      NativeAOT publishing (`dotnet publish -r openharmony-arm64 -p:PublishAot=true`)
      additionally needs the OHOS NDK from DevEco CLT: set DEVECO_SDK_HOME or
      install it to ~/ohos-clt. AOT binaries dlopen ICU at runtime; bundle
      icu4c@79's libicuuc/libicui18n/libicudata (or another ICU >= 73) with
      your app, and selfsign the produced executable before running it.
    CAVEATS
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
      assert_operator File.size(ilc), :>, 50_000_000, "keg ilc lost its single-file bundle overlay"
      assert_includes File.binread(ilc), "runtimepack.Microsoft.NETCore.App.Runtime.openharmony-arm64".b,
                      "keg ilc single-file bundle is missing Microsoft.NETCore.App.Runtime.openharmony-arm64"
      ilcompiler_pack = libexec/"packs/runtime.openharmony-arm64.Microsoft.DotNet.ILCompiler"
      aot_jit = Dir[ilcompiler_pack/"*/tools/libclrjit_universal_arm64_arm64.so"].first
      assert aot_jit, "ILCompiler pack is missing the universal arm64 JIT"
      assert_equal "\x7fELF".b, File.open(aot_jit, "rb") { |f| f.read(4) }, "universal arm64 JIT is not an ELF binary"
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
