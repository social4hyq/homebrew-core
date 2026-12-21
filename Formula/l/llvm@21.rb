class LlvmAT21 < Formula
  desc "Next-gen compiler infrastructure"
  homepage "https://llvm.org/"
  url "https://github.com/llvm/llvm-project/releases/download/llvmorg-21.1.8/llvm-project-21.1.8.src.tar.xz"
  sha256 "4633a23617fa31a3ea51242586ea7fb1da7140e426bd62fc164261fe036aa142"
  # The LLVM Project is under the Apache License v2.0 with LLVM Exceptions
  license "Apache-2.0" => { with: "LLVM-exception" }
  revision 8
  compatibility_version 1

  livecheck do
    url :stable
    regex(/^llvmorg[._-]v?(21(?:\.\d+)+)$/i)
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/llvm@21-v21.1.8-r7"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "0b52f330ca278a63256b3249ce9a17fc96691bb4d719811ff8f6ebf6d30ced95"
  end

  keg_only :versioned_formula

  conflicts_with "ohos-sdk", because: "both install `clang` binaries" if OS.ohos?

  # https://llvm.org/docs/GettingStarted.html#requirement
  depends_on "cmake" => :build
  depends_on "ninja" => :build
  depends_on "python@3.15" => [:build, :test]
  depends_on "zstd"

  uses_from_macos "libedit"
  uses_from_macos "libffi"

  on_linux do
    depends_on "binutils" => :build # needed for LLVMgold plugin
    depends_on "pkgconf" => :build
    depends_on "ohos-sdk-native" if OS.ohos? # sysroot and libcxx-ohos headers
    depends_on "zlib-ng-compat"
  end

  # Fix triple config loading for clang-cl
  patch do
    url "https://raw.githubusercontent.com/Homebrew/homebrew-core/387bb81ddd33238404a43182d6daf36de73247e9/Patches/llvm/pull-111397.diff"
    sha256 "88357e2d2e355ad1a58f406f046bf3c5985e77bbf4253ba5181adee36869b77a"
    type :unofficial
    resolves "https://github.com/llvm/llvm-project/pull/111397"
  end

  # Apply MacPorts backports of upstream commits needed to fix macOS 27
  patch do
    url "https://raw.githubusercontent.com/macports/macports-ports/437657215603f3ec4801195efa6b80e47b9faeab/lang/llvm-21/files/0140-llvm-no-cmp-spec.patch"
    sha256 "215d00d5ce5854806092dfad4749ff2cb9b061967c481357ac946293c5f01628"
    type :backport
    resolves "https://github.com/llvm/llvm-project/pull/160804"
  end
  patch do
    url "https://raw.githubusercontent.com/macports/macports-ports/437657215603f3ec4801195efa6b80e47b9faeab/lang/llvm-21/files/0141-infinity_nan.patch"
    sha256 "eb483ded080dac022fd2852631ac990549021fb3a525f0f602c5ec84ece93cc0"
    type :backport
    resolves "https://github.com/llvm/llvm-project/pull/164348"
  end

  # Backport commits for macOS 27 SDK
  patch do
    url "https://github.com/llvm/llvm-project/commit/477a65a051ce151895193f8dede1262fdc251132.patch?full_index=1"
    sha256 "4bbdb4ab0eaefce2403fdfa96929026940f153f8e7421feba288cbc3dd8fe6e2"
    type :backport
  end
  patch do
    url "https://raw.githubusercontent.com/Homebrew/homebrew-core/23537830f03578c48c079fc2478147ac458a8375/Patches/llvm/21.x-arm64e.x1-support.patch"
    sha256 "439aa24a87b1d7b03c8b7850d6dc8c9172f54cb4fcbb954d816af5ca40a1ec2e"
    type :backport
    resolves "https://github.com/llvm/llvm-project/pull/222721"
  end

  if OS.ohos?
    # OHOS's cmake 4.x rejects the extra parentheses in LLVM's version check.
    patch do
      file "Patches/llvm@21/0001-cmake4-if-parser-compat.patch"
    end
  end

  if OS.ohos?
    # These triples are used only by the OHOS target-runtime build below.
    TARGET_TRIPLE = "aarch64-linux-ohos".freeze
    HOST_TRIPLE = "aarch64-unknown-linux-ohos".freeze
  end

  def clang_config_file_dir
    etc/"clang"
  end

  def install
    # The clang bindings need a little help finding our libclang.
    inreplace "clang/bindings/python/clang/cindex.py",
              /^(\s*library_path\s*=\s*)None$/,
              "\\1'#{lib}'"

    if OS.ohos?
      # Musl reaches the glibc-shaped locale path before its _l declarations are visible.
      inreplace "libcxx/include/__locale_dir/locale_base_api.h",
                "#  elif defined(__linux__)",
                "#  elif defined(__linux__) && !_LIBCPP_HAS_MUSL_LIBC"
    end

    projects = %w[
      clang
      clang-tools-extra
      mlir
      polly
    ]
    # OHOS builds compiler-rt and the target runtimes separately.
    runtimes = if OS.ohos?
      %w[
        libcxx
        libcxxabi
        libunwind
      ]
    else
      %w[
        compiler-rt
        libcxx
        libcxxabi
        libunwind
      ]
    end

    python_versions = Formula.names
                             .select { |name| name.start_with? "python@" }
                             .map { |py| py.delete_prefix("python@") }

    # compiler-rt has some iOS simulator features that require i386 symbols
    # I'm assuming the rest of clang needs support too for 32-bit compilation
    # to work correctly, but if not, perhaps universal binaries could be
    # limited to compiler-rt. llvm makes this somewhat easier because compiler-rt
    # can almost be treated as an entirely different build from llvm.
    ENV.permit_arch_flags

    if OS.ohos?
      ENV.append_to_cflags "-D__MUSL__"

      ohos_sdk_native = formula_opt_prefix("ohos-sdk-native")
      sysroot         = "#{ohos_sdk_native}/sysroot"
      libcxx_ohos     = "#{ohos_sdk_native}/llvm/include/libcxx-ohos/include/c++/v1"
    end

    args = %W[
      -DLLVM_ENABLE_PROJECTS=#{projects.join(";")}
      -DLLVM_ENABLE_RUNTIMES=#{runtimes.join(";")}
      -DLLVM_POLLY_LINK_INTO_TOOLS=ON
      -DLLVM_BUILD_EXTERNAL_COMPILER_RT=ON
      -DLLVM_LINK_LLVM_DYLIB=ON
      -DLLVM_ENABLE_EH=OFF
      -DLLVM_ENABLE_FFI=ON
      -DLLVM_ENABLE_RTTI=ON
      -DLLVM_INCLUDE_BENCHMARKS=OFF
      -DLLVM_INCLUDE_DOCS=OFF
      -DLLVM_INCLUDE_TESTS=OFF
      -DLLVM_INSTALL_UTILS=ON
      -DLLVM_ENABLE_Z3_SOLVER=OFF
      -DLLVM_OPTIMIZED_TABLEGEN=ON
      -DLLVM_TARGETS_TO_BUILD=all
      -DLLVM_USE_RELATIVE_PATHS_IN_FILES=ON
      -DLLVM_SOURCE_PREFIX=.
      -DLIBCXX_INSTALL_MODULES=ON
      -DCLANG_PYTHON_BINDINGS_VERSIONS=#{python_versions.join(";")}
      -DLLVM_CREATE_XCODE_TOOLCHAIN=OFF
      -DCLANG_FORCE_MATCHING_LIBCLANG_SOVERSION=OFF
      -DCLANG_CONFIG_FILE_SYSTEM_DIR=#{clang_config_file_dir.relative_path_from(bin)}
      -DCLANG_CONFIG_FILE_USER_DIR=~/.config/clang
    ]

    if tap.present?
      args += %W[
        -DPACKAGE_VENDOR=#{tap.user}
        -DBUG_REPORT_URL=#{tap.issues_url}
      ]
      args << "-DCLANG_VENDOR_UTI=sh.brew.clang" if tap.official?
    end

    runtimes_cmake_args = []
    builtins_cmake_args = []

    if OS.mac?
      macos_sdk = MacOS.sdk_path
      args << "-DFFI_INCLUDE_DIR=#{macos_sdk}/usr/include/ffi"
      args << "-DFFI_LIBRARY_DIR=#{macos_sdk}/usr/lib"

      libcxx_install_libdir = lib/"c++"
      libunwind_install_libdir = lib/"unwind"
      libcxx_rpaths = [loader_path, rpath(source: libcxx_install_libdir, target: libunwind_install_libdir)]

      args << "-DLLVM_BUILD_LLVM_C_DYLIB=ON"
      args << "-DLLVM_ENABLE_LIBCXX=ON"
      args << "-DLIBCXX_ENABLE_VENDOR_AVAILABILITY_ANNOTATIONS=ON"
      args << "-DLIBCXX_PSTL_BACKEND=libdispatch"
      args << "-DLIBCXX_INSTALL_LIBRARY_DIR=#{libcxx_install_libdir}"
      args << "-DLIBUNWIND_INSTALL_LIBRARY_DIR=#{libunwind_install_libdir}"
      args << "-DLIBCXXABI_INSTALL_LIBRARY_DIR=#{libcxx_install_libdir}"
      runtimes_cmake_args << "-DCMAKE_INSTALL_RPATH=#{libcxx_rpaths.join("|")}"

      # Disable builds for OSes not supported by the CLT SDK.
      clt_sdk_support_flags = %w[I WATCH TV].map { |os| "-DCOMPILER_RT_ENABLE_#{os}OS=OFF" }
      builtins_cmake_args += clt_sdk_support_flags
    else
      args << "-DFFI_INCLUDE_DIR=#{formula_opt_include("libffi")}"
      args << "-DFFI_LIBRARY_DIR=#{formula_opt_lib("libffi")}"

      # Disable `libxml2` which isn't very useful.
      args << "-DLLVM_ENABLE_LIBXML2=OFF"
      args << "-DLLVM_ENABLE_LIBCXX=#{OS.ohos? ? "ON" : "OFF"}"
      args << "-DCLANG_DEFAULT_CXX_STDLIB=#{OS.ohos? ? "libc++" : "libstdc++"}"
      # Enable llvm gold plugin for LTO
      args << "-DLLVM_BINUTILS_INCDIR=#{formula_opt_include("binutils")}"
      # Parts of Polly fail to correctly build with PIC when being used for DSOs.
      args << "-DCMAKE_POSITION_INDEPENDENT_CODE=ON"

      if OS.ohos?
        args += %W[
          -DCLANG_DEFAULT_RTLIB=compiler-rt
          -DCLANG_DEFAULT_UNWINDLIB=libunwind
          -DDEFAULT_SYSROOT=#{sysroot}
          -DLLVM_HOST_TRIPLE=#{HOST_TRIPLE}
          -DLLVM_DEFAULT_TARGET_TRIPLE=#{HOST_TRIPLE}
          -DLLVM_TARGETS_TO_BUILD=AArch64;X86;WebAssembly
        ]
        runtimes_cmake_args += %w[
          -DLLVM_INCLUDE_TESTS=OFF
          -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
          -DLIBCXX_ENABLE_SHARED=OFF
          -DLIBCXXABI_ENABLE_SHARED=OFF
          -DLIBUNWIND_ENABLE_SHARED=OFF
          -DLIBCXXABI_HAS_CXA_THREAD_ATEXIT_IMPL=OFF
          -DLIBCXX_HAS_MUSL_LIBC=ON
          -DLIBCXX_HAS_PTHREAD_API=ON
          -DLIBCXX_ABI_NAMESPACE=__n1
        ]
      end
      runtimes_cmake_args += %w[
        -DLLVM_ENABLE_PER_TARGET_RUNTIME_DIR=OFF
        -DCMAKE_POSITION_INDEPENDENT_CODE=ON

        -DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=ON
        -DLIBCXX_STATICALLY_LINK_ABI_IN_SHARED_LIBRARY=OFF
        -DLIBCXX_STATICALLY_LINK_ABI_IN_STATIC_LIBRARY=ON
        -DLIBCXX_USE_COMPILER_RT=ON
        -DLIBCXX_HAS_ATOMIC_LIB=OFF

        -DLIBCXXABI_ENABLE_STATIC_UNWINDER=ON
        -DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_SHARED_LIBRARY=OFF
        -DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY=ON
        -DLIBCXXABI_USE_COMPILER_RT=ON
        -DLIBCXXABI_USE_LLVM_UNWINDER=ON

        -DLIBUNWIND_USE_COMPILER_RT=ON
        -DCOMPILER_RT_USE_BUILTINS_LIBRARY=ON
        -DCOMPILER_RT_USE_LLVM_UNWINDER=ON

        -DSANITIZER_CXX_ABI=libc++
        -DSANITIZER_TEST_CXX=libc++
      ]

      unless OS.ohos?
        # Prevent compiler-rt from building i386 targets, as this is not portable.
        builtins_cmake_args << "-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON"
      end
    end

    if ENV.cflags.present?
      args << "-DCMAKE_C_FLAGS=#{ENV.cflags}"
      runtimes_cmake_args << "-DCMAKE_C_FLAGS=#{ENV.cflags}"
      builtins_cmake_args << "-DCMAKE_C_FLAGS=#{ENV.cflags}"
    end

    if ENV.cxxflags.present?
      args << "-DCMAKE_CXX_FLAGS=#{ENV.cxxflags}"
      runtimes_cmake_args << "-DCMAKE_CXX_FLAGS=#{ENV.cxxflags}"
      builtins_cmake_args << "-DCMAKE_CXX_FLAGS=#{ENV.cxxflags}"
    end

    args << "-DRUNTIMES_CMAKE_ARGS=#{runtimes_cmake_args.join(";")}" if runtimes_cmake_args.present?
    args << "-DBUILTINS_CMAKE_ARGS=#{builtins_cmake_args.join(";")}" if builtins_cmake_args.present?

    llvmpath = buildpath/"llvm"
    mkdir llvmpath/"build" do
      system "cmake", "-G", "Ninja", "..", *(std_cmake_args + args)
      system "cmake", "--build", "."
      system "cmake", "--build", ".", "--target", "install"
    end

    if OS.ohos?
      # Install the target-triple runtimes used by clang on OHOS.
      build_ohos_target_runtimes(sysroot: sysroot, libcxx_ohos: libcxx_ohos)
    end

    if OS.mac?
      # Get the version from `llvm-config` to get the correct HEAD or RC version too.
      llvm_version = Utils.safe_popen_read(bin/"llvm-config", "--version").strip
      soversion = Version.new(llvm_version).major.to_s

      # Install versioned symlink, or else `llvm-config` doesn't work properly
      lib.install_symlink "libLLVM.dylib" => "libLLVM-#{soversion}.dylib"

      # Install Xcode toolchain. See:
      # https://github.com/llvm/llvm-project/blob/main/llvm/tools/xcode-toolchain/CMakeLists.txt
      # We do this manually in order to avoid:
      #   1. installing duplicates of files in the prefix
      #   2. requiring an existing Xcode installation
      xctoolchain = prefix/"Toolchains/LLVM#{llvm_version}.xctoolchain"

      system "/usr/libexec/PlistBuddy", "-c", "Add:CFBundleIdentifier string org.llvm.#{llvm_version}", "Info.plist"
      system "/usr/libexec/PlistBuddy", "-c", "Add:CompatibilityVersion integer 2", "Info.plist"
      xctoolchain.install "Info.plist"
      (xctoolchain/"usr").install_symlink [bin, include, lib, libexec, share]

      # Install a major-versioned symlink that can be used across minor/patch version upgrades.
      xctoolchain.parent.install_symlink xctoolchain.basename.to_s => "LLVM#{soversion}.xctoolchain"

      # Write config files for each macOS major version so that this works across OS upgrades.
      MacOSVersion::SYMBOLS.each_value do |v|
        macos_version = MacOSVersion.new(v)
        write_config_files(macos_version, MacOSVersion.kernel_major_version(macos_version), Hardware::CPU.arch)
      end

      # Also write an unversioned config file as fallback
      write_config_files("", "", Hardware::CPU.arch)
    end

    # Install Vim plugins
    %w[ftdetect ftplugin indent syntax].each do |dir|
      (share/"vim/vimfiles"/dir).install Pathname.glob("*/utils/vim/#{dir}/*.vim")
    end

    # Install Emacs modes
    elisp.install llvmpath.glob("utils/emacs/*.el") + share.glob("clang/*.el")
  end

  # We use the extra layer of indirection in `arch` because the FormulaAudit/OnSystemConditionals
  # doesn't want to let us use `Hardware::CPU.arch` outside of `install` or `post_install` blocks.
  def write_config_files(macos_version, kernel_version, arch)
    require "utils/clang"

    Utils::Clang.write_system_config_files(
      config_dir:     clang_config_file_dir,
      macos_version:,
      kernel_version:,
      arch:,
    )
  end

  post_install_steps do
    configure_clang_system
  end

  if OS.ohos?
    def build_ohos_target_runtimes(sysroot:, libcxx_ohos:)
      jobs     = ENV.make_jobs
      cc       = bin/"clang"
      cxx      = bin/"clang++"
      llvm_ar  = bin/"llvm-ar"
      ranlib   = bin/"llvm-ranlib"
      runtimes = buildpath/"runtimes"

      # cc/cxx are invoked by absolute path, bypassing superenv's `cc` shim
      # (which injects -fno-emulated-tls elsewhere) — set it explicitly here
      # too, since native TLS is faster than clang's default emulated-TLS.
      cflags = "--target=#{TARGET_TRIPLE} --sysroot=#{sysroot} -D__MUSL__ -fPIC -fno-emulated-tls"

      build_target_compiler_rt(cc:, cxx:, llvm_ar:, ranlib:, runtimes:, cflags:, jobs:)
      build_target_multiarch_libcxx(cc:, cxx:, llvm_ar:, ranlib:, runtimes:, cflags:, sysroot:, libcxx_ohos:, jobs:)
    end

    def build_target_compiler_rt(cc:, cxx:, llvm_ar:, ranlib:, runtimes:, cflags:, jobs:)
      rt_root = Pathname.glob("#{lib}/clang/*").first
      rt_tgt = rt_root/"lib"/TARGET_TRIPLE
      rt_tgt.mkpath

      mkdir buildpath/"compiler-rt-build" do
        system "cmake", "-G", "Ninja",
               "-DCMAKE_SYSTEM_NAME=Linux",
               "-DCMAKE_SYSTEM_PROCESSOR=aarch64",
               "-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY",
               "-DCMAKE_C_COMPILER=#{cc}",
               "-DCMAKE_CXX_COMPILER=#{cxx}",
               "-DCMAKE_ASM_COMPILER=#{cc}",
               "-DCMAKE_C_COMPILER_TARGET=#{TARGET_TRIPLE}",
               "-DCMAKE_CXX_COMPILER_TARGET=#{TARGET_TRIPLE}",
               "-DCMAKE_ASM_COMPILER_TARGET=#{TARGET_TRIPLE}",
               "-DCMAKE_AR=#{llvm_ar}",
               "-DCMAKE_RANLIB=#{ranlib}",
               "-DCMAKE_C_FLAGS=#{cflags}",
               "-DCMAKE_CXX_FLAGS=#{cflags}",
               "-DCMAKE_ASM_FLAGS=#{cflags}",
               "-DLLVM_ENABLE_RUNTIMES=compiler-rt",
               "-DCOMPILER_RT_DEFAULT_TARGET_ONLY=ON",
               "-DCOMPILER_RT_BUILD_BUILTINS=ON",
               "-DCOMPILER_RT_BUILD_CRT=ON",
               "-DCOMPILER_RT_BUILD_SANITIZERS=OFF",
               "-DCOMPILER_RT_BUILD_LIBFUZZER=OFF",
               "-DCOMPILER_RT_BUILD_PROFILE=OFF",
               "-DCOMPILER_RT_BUILD_MEMPROF=OFF",
               "-DCOMPILER_RT_BUILD_XRAY=OFF",
               "-DCOMPILER_RT_BUILD_ORC=OFF",
               "-DCOMPILER_RT_USE_BUILTINS_LIBRARY=ON",
               "-DCOMPILER_RT_USE_LLVM_UNWINDER=ON",
               "-DCOMPILER_RT_ENABLE_STATIC_UNWINDER=ON",
               runtimes.to_s
        system "ninja", "-j", jobs.to_s, "builtins", "crt"
      end

      Pathname.glob("#{buildpath}/compiler-rt-build/**/*").each do |f|
        next unless f.file?

        base = case f.basename.to_s
        when /\Alibclang_rt\.builtins-.*\.a\z/ then "libclang_rt.builtins.a"
        when /\Aclang_rt\.crtbegin-.*\.o\z/    then "clang_rt.crtbegin.o"
        when /\Aclang_rt\.crtend-.*\.o\z/      then "clang_rt.crtend.o"
        else next
        end
        cp(f, rt_tgt/base)
      end
    end

    def build_target_multiarch_libcxx(cc:, cxx:, llvm_ar:, ranlib:, runtimes:, cflags:, sysroot:, libcxx_ohos:, jobs:)
      libcxxabi_inc = buildpath/"libcxxabi/include"
      cxxflags_unwind = "#{cflags} -I#{sysroot}/usr/include -I#{libcxxabi_inc} -I#{libcxx_ohos} -nostdinc++"
      cflags_full = "#{cflags} -I#{sysroot}/usr/include -funwind-tables -fno-omit-frame-pointer"

      cmake_runtime = %W[
        -DCMAKE_SYSTEM_NAME=Linux
        -DCMAKE_SYSTEM_PROCESSOR=aarch64
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
        -DCMAKE_REQUIRED_FLAGS=--target=#{TARGET_TRIPLE};--sysroot=#{sysroot}
      ]

      stage = buildpath/"multiarch-runtimes-stage"
      (stage/"libunwind").mkpath
      (stage/"libcxx").mkpath

      mkdir buildpath/"multiarch-libunwind" do
        system "cmake", "-G", "Ninja",
               *cmake_runtime,
               "-DCMAKE_C_COMPILER=#{cc}",
               "-DCMAKE_CXX_COMPILER=#{cxx}",
               "-DCMAKE_ASM_COMPILER=#{cc}",
               "-DCMAKE_AR=#{llvm_ar}",
               "-DCMAKE_RANLIB=#{ranlib}",
               "-DCMAKE_C_FLAGS=#{cflags_full}",
               "-DCMAKE_CXX_FLAGS=#{cxxflags_unwind}",
               "-DCMAKE_ASM_FLAGS=#{cflags_full}",
               "-DCMAKE_INSTALL_PREFIX=#{stage}/libunwind",
               "-DLLVM_ENABLE_RUNTIMES=libunwind",
               "-DLIBUNWIND_ENABLE_SHARED=OFF",
               "-DLIBUNWIND_USE_COMPILER_RT=ON",
               "-DLIBUNWIND_ENABLE_THREADS=ON",
               runtimes.to_s
        system "ninja", "-j", jobs.to_s, "install"
      end

      # Build a self-contained `libc++_shared.so` in addition to the static
      # archives. Some OHOS formulas (and the system SDK) link against a shared
      # libc++ runtime, but this tap defaults to static libc++ because
      # `libc++.a` is the linker script below. We deliberately do not install
      # `libc++.so`/`libc++.so.1`: those names are what the clang driver's
      # implicit `-lc++` searches for first, so providing them would silently
      # switch every existing static consumer (and the default `-stdlib=libc++`
      # behaviour) to the shared runtime. `libc++_shared.so` is only picked up
      # when a formula explicitly requests `-lc++_shared`.
      #
      # libc++abi and libunwind stay static-only and their objects are folded
      # into `libc++_shared.so`, so the shared runtime is self-contained as far
      # as possible and does not introduce a libc++abi/libunwind DSO dependency.
      mkdir buildpath/"multiarch-libcxx" do
        system "cmake", "-G", "Ninja",
               *cmake_runtime,
               "-DCMAKE_C_COMPILER=#{cc}",
               "-DCMAKE_CXX_COMPILER=#{cxx}",
               "-DCMAKE_ASM_COMPILER=#{cc}",
               "-DCMAKE_AR=#{llvm_ar}",
               "-DCMAKE_RANLIB=#{ranlib}",
               "-DCMAKE_C_FLAGS=#{cflags_full}",
               "-DCMAKE_CXX_FLAGS=#{cflags_full}",
               "-DCMAKE_INSTALL_PREFIX=#{stage}/libcxx",
               "-DLLVM_ENABLE_RUNTIMES=libunwind;libcxxabi;libcxx",
               "-DLIBCXX_ENABLE_SHARED=ON",
               "-DLIBCXX_ENABLE_STATIC=ON",
               "-DLIBCXX_SHARED_OUTPUT_NAME=c++_shared",
               "-DLIBCXX_ENABLE_ABI_LINKER_SCRIPT=OFF",
               "-DLIBUNWIND_ENABLE_SHARED=OFF",
               "-DLIBUNWIND_USE_COMPILER_RT=ON",
               "-DLIBCXXABI_ENABLE_SHARED=OFF",
               "-DLIBCXXABI_USE_COMPILER_RT=ON",
               "-DLIBCXXABI_USE_LLVM_UNWINDER=ON",
               "-DLIBCXX_CXX_ABI=libcxxabi",
               "-DLIBCXX_ABI_NAMESPACE=__n1",
               "-DLIBCXX_HAS_MUSL_LIBC=ON",
               "-DLIBCXX_HAS_PTHREAD_API=ON",
               "-DLIBCXX_CXX_ABI_INCLUDE_PATHS=#{libcxxabi_inc}",
               "-DLIBCXX_USE_COMPILER_RT=ON",
               "-DLIBCXX_HAS_ATOMIC_LIB=OFF",
               "-DLIBCXX_ENABLE_STATIC_ABI_LIBRARY=ON",
               "-DLIBCXX_STATICALLY_LINK_ABI_IN_SHARED_LIBRARY=ON",
               "-DLIBCXXABI_ENABLE_STATIC_UNWINDER=ON",
               "-DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_STATIC_LIBRARY=OFF",
               "-DLIBCXXABI_STATICALLY_LINK_UNWINDER_IN_SHARED_LIBRARY=ON",
               # CMake's default VERSION/SOVERSION makes a versioned
               # `libc++_shared.so.1.0` with SONAME `libc++_shared.so.1`. We
               # install a single unversioned `libc++_shared.so`, so make the
               # linker record that name as the SONAME. This is appended after
               # CMake's own `-soname` flag, overriding it.
               "-DLIBCXX_ADDITIONAL_LIBRARIES=-Wl,-soname,libc++_shared.so",
               # OHOS libc.so doesn't export __cxa_thread_atexit_impl — keep libcxxabi's own list.
               "-DLIBCXXABI_HAS_CXA_THREAD_ATEXIT_IMPL=OFF",
               runtimes.to_s
        system "ninja", "-j", jobs.to_s, "install"
      end

      target_libdir = lib/TARGET_TRIPLE
      target_incdir = include/TARGET_TRIPLE/"c++/v1"
      target_libdir.mkpath
      target_incdir.dirname.mkpath

      mv("#{stage}/libcxx/lib/libc++.a",             target_libdir/"libc++_static.a")
      mv("#{stage}/libcxx/lib/libc++abi.a",          target_libdir/"libc++abi.a")
      mv("#{stage}/libcxx/lib/libc++experimental.a", target_libdir/"libc++experimental.a")
      # CMake produces `libc++_shared.so.1.0` plus `.so.1`/`.so` symlinks.
      # Install only the real file under the unversioned name; the build above
      # already forces that name as the SONAME. Do not install the symlinks.
      shared_lib = stage/"libcxx/lib/libc++_shared.so"
      cp(shared_lib.realpath, target_libdir/"libc++_shared.so")
      # `libc++.so` (or `.so.1`) must never exist here: the clang driver's
      # implicit `-lc++` would prefer it over the static `libc++.a` linker
      # script and silently turn the default libc++ into the shared runtime.
      target_libdir.glob("libc++.so*").each(&:unlink)
      modules_json = stage/"libcxx/lib/libc++.modules.json"
      if modules_json.exist?
        target_modules_json = target_libdir/"libc++.modules.json"
        mv(modules_json, target_modules_json)
        # Moving from lib/ into lib/<triple>/ adds one directory level.
        inreplace target_modules_json, '"../share/libc++/v1', '"../../share/libc++/v1'
      end
      mv("#{stage}/libunwind/lib/libunwind.a", target_libdir/"libunwind.a")
      rm_r(target_incdir) if target_incdir.exist?
      mv("#{stage}/libcxx/include/c++/v1", target_incdir)

      # The clang driver always searches both include/c++/v1 (host) and this
      # target dir, even for a plain host compile. libc++'s C-header
      # wrappers chain to the real musl header via __has_include_next — with
      # an identical wrapper sitting in this second dir too, the chain
      # resolves to *that* wrapper instead (include guard already set,
      # silent no-op) and never reaches the real header, breaking
      # FP_NORMAL/isdigit_l/wint_t. Host and target headers are otherwise
      # byte-identical; drop just the chaining wrapper files here so both
      # paths fall through to the sysroot.
      target_incdir.glob("**/*.h").each do |f|
        f.unlink if f.read.include?("__has_include_next")
      end

      (target_libdir/"libc++.a").write <<~LDSCRIPT
        INPUT(-lc++_static -lc++abi -lunwind)
      LDSCRIPT

      # The host libc++ headers installed by the main build carry the default
      # configuration (`std::__2`, no musl rune table). Overwrite it with the
      # OHOS target configuration so that every consumer of these headers gets
      # the same ABI namespace (`__n1`) and musl rune tables as the libc++
      # archives built here.
      host_config = include/"c++/v1/__config_site"
      target_config = target_incdir/"__config_site"
      host_config.atomic_write(target_config.read) if target_config.exist?
      odie "libc++.so must not be installed" if target_libdir.glob("libc++.so*").any?
    end

  end

  def caveats
    s = <<~EOS
      CLANG_CONFIG_FILE_SYSTEM_DIR: #{clang_config_file_dir}
      CLANG_CONFIG_FILE_USER_DIR:   ~/.config/clang

      LLD is now provided in a separate formula:
        brew install lld@21
    EOS

    on_macos do
      s += <<~EOS

        Using `clang`, `clang++`, etc., requires a CLT installation at `/Library/Developer/CommandLineTools`.
        If you don't want to install the CLT, you can write appropriate configuration files pointing to your
        SDK at ~/.config/clang.

        To use the bundled libunwind please use the following LDFLAGS:
          LDFLAGS="-L#{opt_lib}/unwind -lunwind"

        To use the bundled libc++ please use the following LDFLAGS:
          LDFLAGS="-L#{opt_lib}/c++ -L#{opt_lib}/unwind -lunwind"
        Features newer than system libc++ will require the following define to enable:
          CPPFLAGS="-D_LIBCPP_DISABLE_AVAILABILITY"

        NOTE: You probably want to use the libunwind and libc++ provided by macOS unless you know what you're doing.
      EOS
    end

    s
  end

  test do
    alt_location_libs = [
      shared_library("libc++", "*"),
      shared_library("libc++abi", "*"),
      shared_library("libunwind", "*"),
    ]
    assert_empty lib.glob(alt_location_libs) if OS.mac?

    llvm_version = Utils.safe_popen_read(bin/"llvm-config", "--version").strip
    llvm_version_major = Version.new(llvm_version).major.to_s
    soversion = llvm_version_major.dup
    assert_equal version, llvm_version

    assert_equal prefix.to_s, shell_output("#{bin}/llvm-config --prefix").chomp
    assert_equal "-lLLVM-#{soversion}", shell_output("#{bin}/llvm-config --libs").chomp
    assert_equal (lib/shared_library("libLLVM-#{soversion}")).to_s,
                 shell_output("#{bin}/llvm-config --libfiles").chomp

    (testpath/"test.c").write <<~C
      #include <stdio.h>
      int main()
      {
        printf("Hello World!\\n");
        return 0;
      }
    C

    (testpath/"test.cpp").write <<~CPP
      #include <iostream>
      #include <string>
      int main()
      {
        std::string str = "Hello World!";
        std::size_t str_hash = std::hash<std::string>{}(str);
        std::cout << str << std::endl;
        return 0;
      }
    CPP

    system bin/"clang-cpp", "-v", "test.c"
    system bin/"clang-cpp", "-v", "test.cpp"

    # Testing default toolchain and SDK location.
    system bin/"clang++", "-v",
           "-std=c++11", "test.cpp", "-o", "test++"
    assert_includes MachO::Tools.dylibs("test++"), "/usr/lib/libc++.1.dylib" if OS.mac?
    assert_equal "Hello World!", shell_output("./test++").chomp
    system bin/"clang", "-v", "test.c", "-o", "test"
    assert_equal "Hello World!", shell_output("./test").chomp

    # These tests should ignore the usual SDK includes
    with_env(CPATH: nil) do
      # Testing Command Line Tools
      if OS.mac? && MacOS::CLT.installed?
        toolchain_path = "/Library/Developer/CommandLineTools"
        cpp_base = (MacOS.version >= :big_sur) ? MacOS::CLT.sdk_path : toolchain_path
        system bin/"clang++", "-v",
               "--no-default-config",
               "-isysroot", MacOS::CLT.sdk_path,
               "-isystem", "#{cpp_base}/usr/include/c++/v1",
               "-isystem", "#{MacOS::CLT.sdk_path}/usr/include",
               "-isystem", "#{toolchain_path}/usr/include",
               "-std=c++11", "test.cpp", "-o", "testCLT++"
        assert_includes MachO::Tools.dylibs("testCLT++"), "/usr/lib/libc++.1.dylib"
        assert_equal "Hello World!", shell_output("./testCLT++").chomp
        system bin/"clang", "-v", "test.c", "-o", "testCLT"
        assert_equal "Hello World!", shell_output("./testCLT").chomp

        targets = ["#{Hardware::CPU.arch}-apple-macosx#{MacOS.full_version}"]

        # The test tends to time out on Intel, so let's do these only for ARM macOS.
        if Hardware::CPU.arm?
          old_macos_version = HOMEBREW_MACOS_OLDEST_SUPPORTED.to_i - 1
          targets << "#{Hardware::CPU.arch}-apple-macosx#{old_macos_version}"

          old_kernel_version = MacOSVersion.kernel_major_version(MacOSVersion.new(old_macos_version.to_s))
          targets << "#{Hardware::CPU.arch}-apple-darwin#{old_kernel_version}"
        end

        targets.each do |target|
          system bin/"clang-cpp", "-v", "--target=#{target}", "test.c"
          system bin/"clang-cpp", "-v", "--target=#{target}", "test.cpp"

          system bin/"clang", "-v", "--target=#{target}", "test.c", "-o", "test-macosx"
          assert_equal "Hello World!", shell_output("./test-macosx").chomp

          system bin/"clang++", "-v", "--target=#{target}", "-std=c++11", "test.cpp", "-o", "test++-macosx"
          assert_equal "Hello World!", shell_output("./test++-macosx").chomp
        end
      end

      # Testing Xcode
      if OS.mac? && MacOS::Xcode.installed?
        cpp_base = (MacOS::Xcode.version >= "12.5") ? MacOS::Xcode.sdk_path : MacOS::Xcode.toolchain_path
        system bin/"clang++", "-v",
               "--no-default-config",
               "-isysroot", MacOS::Xcode.sdk_path,
               "-isystem", "#{cpp_base}/usr/include/c++/v1",
               "-isystem", "#{MacOS::Xcode.sdk_path}/usr/include",
               "-isystem", "#{MacOS::Xcode.toolchain_path}/usr/include",
               "-std=c++11", "test.cpp", "-o", "testXC++"
        assert_includes MachO::Tools.dylibs("testXC++"), "/usr/lib/libc++.1.dylib"
        assert_equal "Hello World!", shell_output("./testXC++").chomp
        system bin/"clang", "-v",
               "-isysroot", MacOS.sdk_path,
               "test.c", "-o", "testXC"
        assert_equal "Hello World!", shell_output("./testXC").chomp
      end

      # link against installed libc++
      # related to https://github.com/Homebrew/legacy-homebrew/issues/47149
      cxx_libdir = OS.mac? ? opt_lib/"c++" : opt_lib
      system bin/"clang++", "-v",
             "-isystem", "#{opt_include}/c++/v1",
             "-std=c++11", "-stdlib=libc++", "test.cpp", "-o", "testlibc++",
             "-rtlib=compiler-rt", "-L#{cxx_libdir}", "-Wl,-rpath,#{cxx_libdir}"
      if OS.ohos?
        refute_includes (testpath/"testlibc++").dynamically_linked_libraries,
                        (cxx_libdir/shared_library("libc++", "1")).to_s
      else
        assert_includes (testpath/"testlibc++").dynamically_linked_libraries,
                        (cxx_libdir/shared_library("libc++", "1")).to_s
      end
      (testpath/"testlibc++").dynamically_linked_libraries.each do |lib|
        refute_match(/libstdc\+\+/, lib)
        refute_match(/libgcc/, lib)
        refute_match(/libatomic/, lib)
      end
      assert_equal "Hello World!", shell_output("./testlibc++").chomp
    end

    if OS.linux?
      # Link installed libc++, libc++abi, and libunwind archives both into
      # a position independent executable (PIE), as well as into a fully
      # position independent (PIC) DSO for things like plugins that export
      # a C-only API but internally use C++.
      #
      # FIXME: It'd be nice to be able to use flags like `-static-libstdc++`
      # together with `-stdlib=libc++` (the latter one we need anyways for
      # headers) to achieve this but those flags don't set up the correct
      # search paths or handle all of the libraries needed by `libc++` when
      # linking statically.

      system bin/"clang++", "-v", "-o", "test_pie_runtimes",
                   "-pie", "-fPIC", "test.cpp", "-L#{opt_lib}",
                   "-stdlib=libc++", "-rtlib=compiler-rt",
                   "-static-libstdc++", "-lpthread", "-ldl"
      assert_equal "Hello World!", shell_output("./test_pie_runtimes").chomp
      (testpath/"test_pie_runtimes").dynamically_linked_libraries.each do |lib|
        refute_match(/lib(std)?c\+\+/, lib)
        refute_match(/libgcc/, lib)
        refute_match(/libatomic/, lib)
        refute_match(/libunwind/, lib)
      end

      (testpath/"test_plugin.cpp").write <<~CPP
        #include <iostream>
        __attribute__((visibility("default")))
        extern "C" void run_plugin() {
          std::cout << "Hello Plugin World!" << std::endl;
        }
      CPP
      (testpath/"test_plugin_main.c").write <<~C
        extern void run_plugin();
        int main() {
          run_plugin();
        }
      C
      system bin/"clang++", "-v", "-o", "test_plugin.so",
             "-shared", "-fPIC", "test_plugin.cpp", "-L#{opt_lib}",
             "-stdlib=libc++", "-rtlib=compiler-rt",
             "-static-libstdc++", "-lpthread", "-ldl"
      system bin/"clang", "-v",
             "test_plugin_main.c", "-o", "test_plugin_libc++",
             "test_plugin.so", "-Wl,-rpath=#{testpath}", "-rtlib=compiler-rt"
      assert_equal "Hello Plugin World!", shell_output("./test_plugin_libc++").chomp
      (testpath/"test_plugin.so").dynamically_linked_libraries.each do |lib|
        refute_match(/lib(std)?c\+\+/, lib)
        refute_match(/libgcc/, lib)
        refute_match(/libatomic/, lib)
        refute_match(/libunwind/, lib)
      end
    end

    if OS.ohos?
      rt_root = Pathname.glob("#{lib}/clang/*").first
      assert_path_exists rt_root/"lib"/TARGET_TRIPLE/"libclang_rt.builtins.a"
      assert_path_exists rt_root/"lib"/TARGET_TRIPLE/"clang_rt.crtbegin.o"
      assert_path_exists rt_root/"lib"/TARGET_TRIPLE/"clang_rt.crtend.o"
      assert_path_exists lib/TARGET_TRIPLE/"libc++_static.a"
      assert_path_exists lib/TARGET_TRIPLE/"libc++abi.a"
      assert_path_exists lib/TARGET_TRIPLE/"libunwind.a"
      assert_path_exists lib/TARGET_TRIPLE/"libc++.a"
      assert_path_exists lib/TARGET_TRIPLE/"libc++_shared.so"
      refute_path_exists lib/TARGET_TRIPLE/"libc++.so"
      refute_path_exists lib/TARGET_TRIPLE/"libc++.so.1"
      assert_includes (lib/TARGET_TRIPLE/"libc++.a").read,
                      "INPUT(-lc++_static -lc++abi -lunwind)"
      shared_readelf = shell_output("#{bin}/llvm-readelf -d #{lib/TARGET_TRIPLE}/libc++_shared.so")
      assert_includes shared_readelf, "SONAME"
      assert_includes shared_readelf, "[libc++_shared.so]"
      assert_path_exists include/TARGET_TRIPLE/"c++/v1/iostream"
      modules_json = lib/TARGET_TRIPLE/"libc++.modules.json"
      assert_path_exists modules_json
      JSON.parse(modules_json.read).fetch("modules").each do |mod|
        assert_path_exists (lib/TARGET_TRIPLE/mod.fetch("source-path")).cleanpath
      end
      assert_match "X86", shell_output("#{bin}/llvm-config --targets-built")
      assert_match "4__n1", shell_output("#{bin}/llvm-nm #{lib/TARGET_TRIPLE}/libc++_static.a")

      system bin/"clang++", "-stdlib=libc++", "--target=#{TARGET_TRIPLE}",
             "test.cpp", "-o", "test-ohos-target"
      assert_equal "Hello World!", shell_output("./test-ohos-target").chomp
      # The default `-stdlib=libc++` must keep linking the static archives,
      # i.e. adding libc++_shared.so must not change the default behaviour.
      refute_includes shell_output("#{bin}/llvm-readelf -d test-ohos-target"), "libc++_shared"

      # Explicitly linking the shared runtime is opt-in and records its SONAME.
      system bin/"clang++", "-stdlib=libc++", "--target=#{TARGET_TRIPLE}",
             "test.cpp", "-o", "test-ohos-shared",
             "-nostdlib++", "-L#{lib/TARGET_TRIPLE}", "-lc++_shared"
      shared_test_readelf = shell_output("#{bin}/llvm-readelf -d test-ohos-shared")
      assert_includes shared_test_readelf, "NEEDED"
      assert_includes shared_test_readelf, "[libc++_shared.so]"
    end

    # Testing mlir
    (testpath/"test.mlir").write <<~MLIR
      func.func @main() {return}

      // -----

      // expected-note @+1 {{see existing symbol definition here}}
      func.func @foo() { return }

      // ----

      // expected-error @+1 {{redefinition of symbol named 'foo'}}
      func.func @foo() { return }
    MLIR
    system bin/"mlir-opt", "--split-input-file", "--verify-diagnostics", "test.mlir"

    (testpath/"scanbuildtest.cpp").write <<~CPP
      #include <iostream>
      int main() {
        int *i = new int;
        *i = 1;
        delete i;
        std::cout << *i << std::endl;
        return 0;
      }
    CPP
    unless OS.ohos?
      assert_includes shell_output("#{bin}/scan-build make scanbuildtest 2>&1"),
                      "warning: Use of memory after it is freed"
    end

    (testpath/"clangformattest.c").write <<~C
      int    main() {
          printf("Hello world!"); }
    C
    assert_equal "int main() { printf(\"Hello world!\"); }\n",
      shell_output("#{bin}/clang-format -style=google clangformattest.c")

    # This will fail if the clang bindings cannot find `libclang`.
    with_env(PYTHONPATH: prefix/Language::Python.site_packages(python3)) do
      system python3, "-c", <<~PYTHON
        from clang import cindex
        cindex.Config().get_cindex_library()
      PYTHON
    end

    # Ensure LLVM did not regress output of `llvm-config --system-libs` which for a time
    # was known to output incorrect linker flags; e.g., `-llibxml2.tbd` instead of `-lxml2`.
    # On the other hand, note that a fully qualified path to `dylib` or `tbd` is OK, e.g.,
    # `/usr/local/lib/libxml2.tbd` or `/usr/local/lib/libxml2.dylib`.
    abs_path_exts = [".tbd", ".dylib"]
    shell_output("#{bin}/llvm-config --system-libs").chomp.strip.split.each do |lib|
      if lib.start_with?("-l")
        assert !lib.end_with?(".tbd"), "expected abs path when lib reported as .tbd"
        assert !lib.end_with?(".dylib"), "expected abs path when lib reported as .dylib"
      else
        p = Pathname.new(lib)
        if abs_path_exts.include?(p.extname)
          assert p.absolute?, "expected abs path when lib reported as .tbd or .dylib"
        end
      end
    end
  end
end
