class SnowShotDesktop < Formula
  desc "Screenshot and annotation utility from Snow Apps, unsigned OHOS HAP"
  homepage "https://github.com/mg-chao/snow-shot"
  url "https://github.com/mg-chao/snow-shot/archive/refs/tags/v1.10.2_snow-shot.tar.gz"
  sha256 "11e0958137c4bd597b3277904edbab5feb56b3138b621467467eaa97d6f32f30"
  license "GPL-3.0-or-later"

  livecheck do
    url "https://github.com/mg-chao/snow-shot.git"
    regex(/^v?(\d+(?:\.\d+)+)_snow-shot$/i)
    strategy :git
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/snow-shot-desktop-v1.10.2-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "433a5cbd63e259edbed9e6f6aa73630a45f54cfef3698888b35d629b8db46108"
  end

  # libdeflate and openjph are referenced in the CMake args below; declare
  # them directly instead of relying on libtiff/openjpeg transitively.
  depends_on "brotli" => :build
  depends_on "bzip2" => :build
  depends_on "ccache" => :build
  depends_on "cmake" => :build
  depends_on "expat" => :build
  depends_on "ffmpeg" => :build
  depends_on "fontconfig" => :build
  depends_on "freetype" => :build
  depends_on "gettext" => :build
  depends_on "giflib" => :build
  depends_on "highway" => :build
  depends_on "imath" => :build
  depends_on "jpeg-turbo" => :build
  depends_on "jpeg-xl" => :build
  depends_on "libdeflate" => :build
  depends_on "libheif" => :build
  depends_on "libpng" => :build
  depends_on "libtiff" => :build
  depends_on "little-cms2" => :build
  depends_on "lld@22" => :build
  depends_on "llvm@22" => :build
  depends_on "lunasvg" => :build
  depends_on "minizip-ng" => :build
  depends_on "ninja" => :build
  depends_on "node" => :build
  depends_on "ohos-hap-clt" => :build
  depends_on "ohos-sdk-native" => :build
  depends_on "ohos-sdk-toolchains" => :build
  depends_on "openexr" => :build
  depends_on "openjph" => :build
  depends_on "openssl@4" => :build
  depends_on "patchelf" => :build
  depends_on "pkgconf" => :build
  depends_on "plutovg" => :build
  depends_on "qt-ohos-sdk" => :build
  depends_on "rust" => :build
  depends_on "snow-shot-opencv" => :build
  depends_on "tinyxml2" => :build
  depends_on "unzip" => [:build, :test]
  depends_on "webp" => :build
  depends_on "zlib-ng-compat" => :build
  depends_on "zstd" => :build

  # Publicly mirrored official CLT replaces the private qt-ohos-ci/electron-ohos-ci images.
  resource "command-line-tools" do
    url "https://s3.oheco.org/command-line-tools/26.0.0.201/commandline-tools-harmonyos-26.0.0.201.tar.gz"
    sha256 "60929c00ae486cc038ea48145497ad34dbd4ac6a25c3f2fa895ce74afb4607f5"
  end

  resource "ocr-detection-model" do
    url "https://www.modelscope.cn/models/mgchao/SnowShotOCR/resolve/master/PP-OCRv6/small/PP-OCRv6_det_small.onnx"
    sha256 "090f04abcd9d9a7498bc4ebf677e4cb9bdce1fe4197ddb7e529f1ef44e1ff94f"
  end

  resource "ocr-recognition-model" do
    url "https://www.modelscope.cn/models/mgchao/SnowShotOCR/resolve/master/PP-OCRv6/small/PP-OCRv6_rec_small.onnx"
    sha256 "6f327246b50388f3c176ae304bd95767ea6dc0c9ae92153ef8cbe210b3c14884"
  end

  resource "ocr-dictionary" do
    url "https://www.modelscope.cn/models/mgchao/SnowShotOCR/resolve/master/PP-OCRv6/small/ppocrv6_dict.txt"
    sha256 "b5f2bfe2bdd9448429e3e82b51c789775d9b42f2403d082b00662eb77e401c5d"
  end

  resource "ocr-paragraph-model" do
    url "https://www.modelscope.cn/models/mgchao/SnowShotOCR/resolve/master/line2para/line2para_1_2-epoch12-signed-1.625.onnx"
    sha256 "956253efb9eefe81692b5ba88b2923f1a012427933768acd5657c509b7363ac5"
  end

  resource "snow-shot-ocr-rs" do
    # Keep the crate in sync with the upstream git submodule pinned by this
    # Snow Shot release (v1.7.9 -> 3a9d921): snow-ocr-process builds the
    # in-process engine against the builder API of this exact snapshot.
    url "https://github.com/mg-chao/simd-paddle-ocr-rs/archive/3a9d9215c132d5a9f9a0232e7f8fec659e7dd5a3.tar.gz"
    sha256 "0583ad90bc691d5a608cb81bae5d844ba171bf2bf67c6c3b1334176b604df7bc"

    if OS.ohos?
      patch do
        file "Patches/snow-shot-desktop/snow-shot-ocr-rs/src_runtime.rs.patch"
      end
    end
  end

  resource "snow-shot-updater" do
    url "https://github.com/mg-chao/snow-updater/archive/0af54b5af8ea33134bd5c63b4687a3e0990e639e.tar.gz"
    sha256 "6399c99867ee6b999d8adc481c2ed9b1a66f0188de801f2fa1cd097499b8a70a"
  end

  resource "snow-draw-engine" do
    url "https://github.com/mg-chao/snow-draw-engine/archive/87a9755d67531296b15ae25688f2ece7da4b2440.tar.gz"
    sha256 "6645333055b50638a5fb16161a97b33c1177b26eb056ab0f8759a6a50f1614fb"

    if OS.ohos?
      patch do
        file "Patches/snow-shot-desktop/snow-draw-engine/crates_snow-draw-engine_src_session.rs.patch"
      end
    end
  end

  resource "snow_draw_qt" do
    url "https://github.com/mg-chao/snow_draw_qt/archive/68faf259d3c9cb140c66b1892e16e583c404386e.tar.gz"
    sha256 "7064cd8307e38df9a7502171273eaecf801d4914637906a538729f3a86b0f1ad"

    if OS.ohos?
      patch do
        file "Patches/snow-shot-desktop/snow_draw_qt/src_rendering_snow_canvas_cursor_renderer.cpp.patch"
      end
    end
  end

  resource "qr-model-assets" do
    url "https://github.com/WeChatCV/opencv_3rdparty/archive/a8b69ccc738421293254aec5ddb38bd523503252.tar.gz"
    sha256 "7a16ad6ca511c620c2a4cbef2c7cf1ff5c31bd530ac7b43ee2ea8481683df20a"
  end

  resource "qttranslations" do
    url "https://github.com/qt/qttranslations/archive/ef8d82535484b38a616ff3fb96510172772b85c5.tar.gz"
    sha256 "98a8e2bcde16cff31440db848b2739312c2a2f55fe5174e9a5d5fc0f9a6230af"
  end

  resource "microtex" do
    url "https://github.com/NanoMichael/MicroTeX/archive/0e3707f6dafebb121d98b53c64364d16fefe481d.tar.gz"
    sha256 "47476269d29c41df322bce6bdd2daa7017cc50b9eda841b2bec1767dba28daa6"
  end

  resource "qttools" do
    url "https://github.com/qt/qttools/archive/0768385eee6344768c1312821ae7124f7498aa6a.tar.gz"
    sha256 "0100cea754381ef5839e1565f4f96e328cc3014b75103b4e0d268102e420c29a"
  end

  # The SDK QtNetwork is built with -no-openssl (no QSslSocket): rebuild that
  # qtbase snapshot with the OpenSSL backend and ship it with its TLS plugin.
  resource "qtbase" do
    url "https://github.com/qt/qtbase/archive/45a213e8d07f3823148ee59481e2fe3d7f4ef2df.tar.gz"
    sha256 "b2c167f8f32e5b0ae5347ff368ad2a39edf45a7d72162ac6baf4a4554d3afad3"
  end

  # QtCore/Network need the NAPI headers of the OpenHarmony platform layer.
  resource "node-addon-api" do
    url "https://github.com/nodejs/node-addon-api/archive/refs/tags/v8.9.2.tar.gz"
    sha256 "762e7b50e05b21017776add0811b8bca184276332a7716ad631fea6d3421e269"
  end

  # ffmpeg 9.1 and libheif bottles still link against x265 4.3's API 217
  # (libx265.so.217), while current x265 bottles ship SONAME libx265.so.224.
  # Ship a matching x265 shared library so the bundled codec stack loads.
  resource "x265-compat" do
    url "https://github.com/Multicorewareinc/x265/releases/download/4.3/x265_4.3.tar.gz"
    sha256 "83c53e4c8bbb8f1e33ed59e10a7d621d1d7801ca853910c3eb41f038b8ffb121"
  end

  if OS.ohos?
    patch_root = Pathname(__dir__).parent.parent
    # Each patch owns one file and is based on the release source, so applying
    # the directory does not depend on filename order.
    Dir[(patch_root/"Patches/snow-shot-desktop/ohos/*.patch").to_s].each do |path|
      patch do
        file Pathname(path).relative_path_from(patch_root).to_s
      end
    end
  end

  # The unused-resource audit requires literal tap paths.
  RESOURCE_FILES = %w[
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-audio-recorder/build.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-audio-recorder/native/ohos_audio.cpp
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-audio-recorder/src/platform/ohos.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-capture/native/ohos_capture.cpp
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-capture/src/platform/ohos.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-capture/src/platform/ohos_frame.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-ocr-process/include/snow_ocr_inprocess.h
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-ocr-process/src/lib.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-webcam/build.rs
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-webcam/native/ohos_webcam.cpp
    Resources/snow-shot-desktop/platform-source/snow-crates/crates/snow-webcam/src/ohos.rs
    Resources/snow-shot-desktop/platform-source/snow_shot/include/snow_shot/platform/ohos/recordingfileexport.h
    Resources/snow-shot-desktop/platform-source/snow_shot/include/snow_shot/platform/ohos/userfileexportqueue.h
    Resources/snow-shot-desktop/platform-source/snow_shot/include/snow_shot/platform/ohos/userpaths.h
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/applicationpicker.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/globalmousebackend.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/globalshortcutbackend.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/livewindownative.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/livewindowselection_p.h
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/recordingfileexport.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/scrollinput.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/trayclose_p.h
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/traystate_p.h
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/userfileexportqueue.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/src/platform/ohos/windowregistry_p.h
    Resources/snow-shot-desktop/platform-source/snow_shot/src/presentation/selector/screenshotselectorohos.h
    Resources/snow-shot-desktop/platform-source/snow_shot/tests/ohos_selector_tests.cpp
    Resources/snow-shot-desktop/platform-source/snow_shot/tests/ohos_tray_close_tests.cpp
    Resources/snow-shot-desktop/app-package.json
    Resources/snow-shot-desktop/ohos-template/AppScope/resources/base/media/app_icon.png
    Resources/snow-shot-desktop/ohos-template/assets/README.md
    Resources/snow-shot-desktop/ohos-template/assets/app-icon.svg
    Resources/snow-shot-desktop/ohos-template/assets/app-labels.json
    Resources/snow-shot-desktop/ohos-template/entry/src/main/cpp/types/libsnow_shot/index.d.ts
    Resources/snow-shot-desktop/ohos-template/entry/src/main/ets/qability/QAbility.ets
    Resources/snow-shot-desktop/ohos-template/entry/src/main/ets/statusbar/StatusBarAbility.ets
    Resources/snow-shot-desktop/ohos-template/entry/src/main/ets/statusbar/StatusBarPage.ets
    Resources/snow-shot-desktop/ohos-template/entry/src/main/resources/base/media/background.png
    Resources/snow-shot-desktop/ohos-template/entry/src/main/resources/base/media/foreground.png
    Resources/snow-shot-desktop/ohos-template/entry/src/main/resources/base/media/startIcon.png
    Resources/snow-shot-desktop/support/scripts/add-ohos-module-permissions.py
    Resources/snow-shot-desktop/support/scripts/finalize-ohos-ocr-manifest.py
    Resources/snow-shot-desktop/support/scripts/merge-ohos-translations.py
    Resources/snow-shot-desktop/support/scripts/stage-ohos-app-icon-assets.py
    Resources/snow-shot-desktop/support/scripts/stage-ohos-app-label-assets.py
    Resources/snow-shot-desktop/support/scripts/stage-ohos-ocr-assets.py
    Resources/snow-shot-desktop/support/scripts/test-add-ohos-module-permissions.py
    Resources/snow-shot-desktop/support/scripts/test-finalize-ohos-ocr-manifest.py
    Resources/snow-shot-desktop/support/scripts/test-snow-shot-hap-runtime-closure.py
    Resources/snow-shot-desktop/support/scripts/test-stage-ohos-ocr-assets.py
    Resources/snow-shot-desktop/support/translations.json
  ].freeze

  def patch
    super
    return unless OS.ohos?

    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    source_root = tap_root/"Resources/snow-shot-desktop/platform-source"
    RESOURCE_FILES.grep(%r{\AResources/snow-shot-desktop/platform-source/}).each do |file|
      source = tap_root/file
      relative = source.relative_path_from(source_root)
      destination = buildpath/relative
      odie "upstream added #{relative}; review the platform source" if destination.exist?
      destination.dirname.mkpath
      cp source, destination
    end
  end

  def install
    qt = formula_opt_prefix("qt-ohos-sdk")/"libexec/qt-6.13.0-dev"
    odie "Qt OHOS SDK missing" unless (qt/"lib/cmake/Qt6/Qt6Config.cmake").exist?
    # Stage the publicly mirrored CLI into the build tree: no private image.
    clt = buildpath/"command-line-tools"
    hap_clt = formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt"
    archive = resource("command-line-tools")
    archive.fetch
    system hap_clt.to_s, "stage", clt.to_s, archive.cached_download.to_s

    native_sdk = formula_opt_prefix("ohos-sdk-native")
    llvm22 = formula_opt_prefix("llvm@22")
    lld22 = formula_opt_prefix("lld@22")
    toolchains = formula_opt_prefix("ohos-sdk-toolchains")
    opencv = formula_opt_prefix("snow-shot-opencv")
    ENV.prepend_path "PATH", native_sdk/"llvm/bin"
    ENV.prepend_path "PATH", lld22/"bin"
    ENV.prepend_path "PATH", llvm22/"bin"
    toolchain = buildpath/"ohos-llvm22.toolchain.cmake"
    toolchain.write <<~CMAKE
      include("#{native_sdk}/build/cmake/ohos.toolchain.cmake")
      set(TOOLCHAIN_ROOT_PATH "#{llvm22}")
      set(TOOLCHAIN_BIN_PATH "#{llvm22}/bin")
      set(CMAKE_C_COMPILER "#{llvm22}/bin/clang")
      set(CMAKE_CXX_COMPILER "#{llvm22}/bin/clang++")
      set(CMAKE_ASM_COMPILER "#{llvm22}/bin/clang")
      unset(CMAKE_C_COMPILER_EXTERNAL_TOOLCHAIN)
      unset(CMAKE_CXX_COMPILER_EXTERNAL_TOOLCHAIN)
      unset(CMAKE_ASM_COMPILER_EXTERNAL_TOOLCHAIN)
      set(CMAKE_AR "#{llvm22}/bin/llvm-ar" CACHE FILEPATH "Archiver" FORCE)
      set(CMAKE_RANLIB "#{llvm22}/bin/llvm-ranlib" CACHE FILEPATH "Ranlib" FORCE)
      set(CMAKE_CXX_SCAN_FOR_MODULES OFF CACHE BOOL "Disable C++20 module scanning" FORCE)
      set(CMAKE_CXX_MODULE_STD OFF CACHE BOOL "Disable C++ std module" FORCE)
    CMAKE
    ENV["DEVECO_SDK_HOME"] = (clt/"sdk").to_s
    ENV["HOS_SDK_HOME"] = (clt/"sdk").to_s
    ENV["OPENSSL_DIR"] = formula_opt_prefix("openssl@4").to_s
    clang_lib = (clt/"sdk/default/openharmony/native/llvm/lib").glob("clang/*/lib/aarch64-linux-ohos").first
    odie "staged CLT missing clang runtime" if clang_lib.nil?
    ENV["LD_LIBRARY_PATH"] = [
      "#{qt}/lib",
      "#{llvm22}/lib/aarch64-linux-ohos",
      "#{native_sdk}/sysroot/usr/lib/aarch64-linux-ohos",
      "#{clt}/lib",
      clang_lib.to_s,
      "#{opencv}/lib",
      "#{formula_opt_prefix("zstd")}/lib",
    ].join(":")
    soft_cap, hard_cap = Process.getrlimit(Process::RLIMIT_NOFILE)
    Process.setrlimit(Process::RLIMIT_NOFILE, [soft_cap, 65_536].min, 65_536) if hard_cap > 65_536

    ocr_crate = buildpath/"snow-crates/crates/simd-paddle-ocr-rs"
    resource("snow-shot-updater").stage buildpath/"snow_shot/rust/snow-shot-updater"
    resource("snow-draw-engine").stage buildpath/"snow-draw-engine"
    resource("snow_draw_qt").stage buildpath/"snow_draw_qt"
    mkdir_p ocr_crate
    tap_root = Pathname(__FILE__).parent.parent.parent
    res = tap_root/"Resources/snow-shot-desktop"
    RESOURCE_FILES.each { |file| odie "missing tap resource: #{file}" unless (tap_root/file).exist? }
    system "python3", res/"support/scripts/merge-ohos-translations.py", buildpath/"snow_shot",
           res/"support/translations.json"
    resource("snow-shot-ocr-rs").stage do
      cp_r ".", ocr_crate
    end
    %w[ocr-detection-model ocr-recognition-model ocr-dictionary].each do |name|
      resource(name).stage do
        model_dir = buildpath/"ocr-models/ppocrv6-small-463ea9f"
        mkdir_p model_dir
        filename = Dir.children(".").first
        cp filename, model_dir/filename
      end
    end
    resource("ocr-paragraph-model").stage do
      model_dir = buildpath/"ocr-models/line2para-1-2-956253e"
      mkdir_p model_dir
      filename = Dir.children(".").first
      cp filename, model_dir/filename
    end
    system "python3", res/"support/scripts/stage-ohos-ocr-assets.py",
           "--source-manifest", buildpath/"snow_shot/packaging/snow-shot-ocr-asset-manifest-arm64.json",
           "--model-root", buildpath/"ocr-models", "--verify-models-only"
    qt_translation_dir = buildpath/"qt-translations"
    mkdir_p qt_translation_dir
    resource("qttranslations").stage do
      source = Pathname.new(".")
      unless (source/"translations/qtbase_zh_CN.ts").file?
        source = Dir.children(".").map { |entry| Pathname.new(entry) }
                    .find { |entry| entry.directory? && (entry/"translations/qtbase_zh_CN.ts").file? }
      end
      odie "could not find Qt base translation catalogs" unless source
      %w[zh_CN zh_TW ru].each do |locale|
        system qt/"libexec/lrelease", source/"translations/qtbase_#{locale}.ts",
               "-qm", qt_translation_dir/"qtbase_#{locale}.qm"
      end
    end
    microtex_source_dir = buildpath/"microtex-source"
    mkdir_p microtex_source_dir
    resource("microtex").stage do
      source = Pathname.new(".")
      unless (source/"src").directory?
        source = Dir.children(".").map { |entry| Pathname.new(entry) }
                    .find { |entry| entry.directory? && (entry/"src").directory? }
      end
      odie "could not find MicroTeX source root" unless source
      cp_r source.children, microtex_source_dir
    end
    qr_root = buildpath/"artifacts/qr-models-wechat"
    mkdir_p qr_root
    resource("qr-model-assets").stage do
      qr_source = if (Pathname.new(".")/"detect.prototxt").file?
        Pathname.new(".")
      else
        Dir.children(".").map { |entry| Pathname.new(entry) }
           .find { |entry| entry.directory? && (entry/"detect.prototxt").file? }
      end
      odie "could not find the WeChat QR model root" unless qr_source
      %w[detect.prototxt detect.caffemodel sr.prototxt sr.caffemodel].each do |filename|
        cp qr_source/filename, qr_root/filename
      end
    end

    # Rebuild QtNetwork with OpenSSL first and keep only its two payload files;
    # this also frees the Qt build tree before the larger application build.
    qt_tls = build_qt_tls(qt, native_sdk, toolchain)

    zlib_ng = formula_opt_prefix("zlib-ng-compat")
    qt_module_path = buildpath/"cmake/qt-modules"
    vulkan_include = buildpath/"vulkan-headers/include"
    mkdir_p vulkan_include
    %w[vulkan vk_video].each do |name|
      source = native_sdk/"sysroot/usr/include"/name
      cp_r source, vulkan_include/name if source.directory?
    end
    mkdir_p qt_module_path
    (qt_module_path/"FindGLESv3.cmake").write <<~CMAKE
      # QtGui links to OpenHarmony system EGL/GLES libraries that are not shipped
      # as NDK development stubs in the private build image.
      set(GLESv3_FOUND TRUE)
      if(NOT TARGET GLESv3::GLESv3)
        add_library(GLESv3::GLESv3 INTERFACE IMPORTED GLOBAL)
      endif()
    CMAKE
    qt_component_args = Dir.glob(qt/"lib/cmake/Qt6*").filter_map do |config_dir|
      "-D#{Pathname.new(config_dir).basename}_DIR=#{config_dir}" if Pathname.new(config_dir).directory?
    end
    linguist_cmake = buildpath/"cmake/Qt6LinguistTools"
    mkdir_p linguist_cmake
    resource("qttools").stage do
      source = Pathname.new(".")
      unless (source/"src/linguist/Qt6LinguistToolsMacros.cmake").file?
        source = Dir.children(".").map { |entry| Pathname.new(entry) }
                    .find { |entry| (entry/"src/linguist/Qt6LinguistToolsMacros.cmake").file? }
      end
      odie "could not find Qt LinguistTools macros" unless source
      %w[Qt6LinguistToolsMacros.cmake GenerateLUpdateProject.cmake].each do |name|
        cp source/"src/linguist"/name, linguist_cmake/name
      end
    end
    cp qt/"lib/cmake/Qt6LinguistTools/Qt6LinguistToolsConfigVersion.cmake", linguist_cmake
    (linguist_cmake/"Qt6LinguistToolsConfig.cmake").write <<~CMAKE
      include("#{qt}/lib/cmake/Qt6LinguistTools/Qt6LinguistToolsConfig.cmake")
      set(_Qt6_LINGUIST_TOOLS_DIR "${CMAKE_CURRENT_LIST_DIR}")
      include("${CMAKE_CURRENT_LIST_DIR}/Qt6LinguistToolsMacros.cmake")
    CMAKE
    lcms2_cmake = buildpath/"cmake/lcms2"
    mkdir_p lcms2_cmake
    (lcms2_cmake/"lcms2Config.cmake").write <<~CMAKE
      if(NOT TARGET lcms2::lcms2)
        add_library(lcms2::lcms2 UNKNOWN IMPORTED)
        set_target_properties(lcms2::lcms2 PROPERTIES
          IMPORTED_LOCATION "#{formula_opt_prefix("little-cms2")}/lib/liblcms2.so"
          INTERFACE_INCLUDE_DIRECTORIES "#{formula_opt_prefix("little-cms2")}/include"
        )
      endif()
    CMAKE
    libheif_cmake = buildpath/"cmake/libheif"
    mkdir_p libheif_cmake
    (libheif_cmake/"libheifConfig.cmake").write <<~CMAKE
      if(NOT TARGET heif)
        add_library(heif UNKNOWN IMPORTED)
        set_target_properties(heif PROPERTIES
          IMPORTED_LOCATION "#{formula_opt_lib("libheif")}/libheif.so"
          INTERFACE_INCLUDE_DIRECTORIES "#{formula_opt_include("libheif")}"
        )
      endif()
    CMAKE
    cmake_prefix_path = ([qt, opencv] + recursive_dependencies.filter_map do |dependency|
      prefix = dependency.to_formula.opt_prefix
      prefix if prefix.directory?
    end).uniq.join(";")
    ccache_dir = [ENV.fetch("OHOS_CCACHE_DIR", ""), "/var/cache/ohos-build/ccache"]
                 .reject(&:empty?)
                 .map { |path| Pathname(path) }
                 .find(&:directory?)
    ccache_args = []
    if ccache_dir
      ccache_bin = formula_opt_prefix("ccache")/"bin/ccache"
      ENV["CCACHE_DIR"] = ccache_dir.to_s
      ENV["CCACHE_BASEDIR"] = buildpath.to_s
      ENV["CCACHE_NOHASHDIR"] = "1"
      ENV["CCACHE_MAXSIZE"] = "2G"
      ccache_args = [
        "-DCMAKE_C_COMPILER_LAUNCHER=#{ccache_bin}",
        "-DCMAKE_CXX_COMPILER_LAUNCHER=#{ccache_bin}",
      ]
    end
    linker_flags = "-fuse-ld=#{lld22}/bin/ld.lld -L#{llvm22}/lib/aarch64-linux-ohos -L#{qt}/lib -lc++_shared"
    system "cmake", "-B", "build", "-S", ".", "-G", "Ninja",
           *qt_component_args,
           "-DQt6LinguistTools_DIR=#{linguist_cmake}",
           "-DCMAKE_MODULE_PATH=#{qt_module_path}",
           "-DCMAKE_TOOLCHAIN_FILE=#{qt}/lib/cmake/Qt6/qt.toolchain.cmake",
           "-DCMAKE_MAKE_PROGRAM=#{formula_opt_prefix("ninja")}/bin/ninja",
           "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON",
           "-DQT_INTERNAL_ABSOLUTE_TRANSLATIONS_DIR=#{qt_translation_dir}",
           "-DFETCHCONTENT_SOURCE_DIR_SNOW_MICROTEX_SOURCE=#{microtex_source_dir}",
           "-DQT_CHAINLOAD_TOOLCHAIN_FILE=#{toolchain}",
           "-DOHOS_ARCH=arm64-v8a",
           "-DSNOW_FFMPEG_ROOT=#{formula_opt_prefix("ffmpeg")}",
           "-DVulkanHeaders_DIR=#{qt}/share/vk-shim/lib/cmake/VulkanHeaders",
           "-DVulkan_INCLUDE_DIR=#{vulkan_include}",
           "-DOpenCV_DIR=#{opencv}/lib/cmake/opencv4",
           "-Dlcms2_DIR=#{lcms2_cmake}",
           "-Dlibheif_DIR=#{libheif_cmake}",
           "-Dpkgcfg_lib_JXL_jxl=#{formula_opt_lib("jpeg-xl")}/libjxl.so",
           "-Dpkgcfg_lib_JXL_THREADS_jxl_threads=#{formula_opt_lib("jpeg-xl")}/libjxl_threads.so",
           "-Dlunasvg_DIR=#{formula_opt_prefix("lunasvg")}/lib/cmake/lunasvg",
           "-Dminizip-ng_DIR=#{formula_opt_prefix("minizip-ng")}/lib/cmake/minizip-ng",
           "-Dplutovg_DIR=#{formula_opt_prefix("plutovg")}/lib/cmake/plutovg",
           "-DOpenEXR_DIR=#{formula_opt_prefix("openexr")}/lib/cmake/OpenEXR",
           "-DImath_DIR=#{formula_opt_prefix("imath")}/lib/cmake/Imath",
           "-Dlibdeflate_DIR=#{formula_opt_prefix("libdeflate")}/lib/cmake/libdeflate",
           "-Dopenjph_DIR=#{formula_opt_prefix("openjph")}/lib/cmake/openjph",
           "-Dtinyxml2_DIR=#{formula_opt_prefix("tinyxml2")}/lib/cmake/tinyxml2",
           "-DWebP_DIR=#{formula_opt_prefix("webp")}/share/WebP/cmake",
           "-Dzstd_DIR=#{formula_opt_prefix("zstd")}/lib/cmake/zstd",
           "-Dlibjpeg-turbo_DIR=#{formula_opt_prefix("jpeg-turbo")}/lib/cmake/libjpeg-turbo",
           "-DGIF_INCLUDE_DIR=#{formula_opt_prefix("giflib")}/include",
           "-DGIF_LIBRARY=#{formula_opt_prefix("giflib")}/lib/libgif.so",
           "-DTIFF_INCLUDE_DIR=#{formula_opt_prefix("libtiff")}/include",
           "-DTIFF_LIBRARY=#{formula_opt_prefix("libtiff")}/lib/libtiff.so",
           "-DCMAKE_PREFIX_PATH=#{cmake_prefix_path}",
           "-DZLIB_ROOT=#{zlib_ng}",
           "-DZLIB_INCLUDE_DIR=#{zlib_ng}/include",
           "-DZLIB_LIBRARY=#{zlib_ng}/lib/libz.so",
           "-DPNG_PNG_INCLUDE_DIR=#{formula_opt_prefix("libpng")}/include",
           "-DPNG_LIBRARY=#{formula_opt_prefix("libpng")}/lib/libpng.so",
           "-DCMAKE_CXX_FLAGS=-march=armv8-a+crc",
           "-DCMAKE_EXE_LINKER_FLAGS=#{linker_flags}",
           "-DCMAKE_SHARED_LINKER_FLAGS=#{linker_flags}",
           "-DSNOW_SHOT_ENABLE_STRICT_COMPILE=OFF",
           "-DSNOW_APPS_BUILD_SNOW_SHOT=ON",
           "-DSNOW_APPS_BUILD_SNOW_SHOT_MINI=OFF",
           "-DSNOW_APPS_BUILD_IMAGE_VIEWER=OFF",
           "-DSNOW_APPS_BUILD_TESTS=OFF",
           "-DSNOW_APPS_BUILD_BENCHMARKS=OFF",
           "-DSNOW_APPS_BUILD_DRAW_ENGINE_DEMO=OFF",
           "-DSNOW_APPS_ENABLE_RELEASE_OPTIMIZATION=OFF",
           "-DSNOW_SHOT_BUILD_TESTS=OFF",
           "-DSNOW_SHOT_ENABLE_MCP=ON",
           "-DSNOW_SHOT_QT_STATIC=OFF",
           "-DSNOW_SHOT_OCR_ASSET_MANIFEST=#{buildpath}/snow_shot/packaging/snow-shot-ocr-asset-manifest-arm64.json",
           "-DSNOW_APPS_API_BASE_URL=https://snowshot.top",
           "-DSNOW_APPS_FREE_TRANSLATION_API_BASE_URL=https://index-translate.bilibili.com/v1",
           *ccache_args,
           *std_cmake_args
    system "cmake", "--build", "build", "--target", "snow_shot",
           "snow_ocr_inprocess_build", "--parallel"
    system formula_opt_prefix("ccache")/"bin/ccache", "-s" if ccache_dir

    # Host-side MCP stdio bridge. It talks to the running HAP through the
    # descriptor and Unix socket published under the user's data directory.
    mcp_bridge = buildpath/"build/snow_shot/snow-shot-mcp"
    odie "snow-shot-desktop: MCP bridge was not built" unless mcp_bridge.executable?
    sign_ohos_binary(mcp_bridge, llvm22, toolchains)
    bin.install mcp_bridge => "snow-shot-mcp"

    package_hap(qt, clt, native_sdk, qt_tls, toolchain, llvm22, lld22, toolchains)
    unsigned_hap = "hap-proj/entry/build/default/outputs/default/entry-default-unsigned.hap"
    libexec.install unsigned_hap => "snow-shot-desktop-unsigned.hap"

    # The HAP is delivered through app.json; deployment is an explicit
    # `ohos-app install snow-shot-desktop`. The default ACL variant grants
    # weak-sandbox host file access and global input monitoring.
    (pkgshare/"ohos").mkpath
    hap = libexec/"snow-shot-desktop-unsigned.hap"
    hap_sha = Digest::SHA256.file(hap).hexdigest
    hap_module = JSON.parse(Utils.safe_popen_read("unzip", "-p", hap, "module.json"))
    app_manifest = hap_module.fetch("app")
    if app_manifest.fetch("versionName") != version.to_s
      odie "snow-shot-desktop: HAP versionName does not match formula"
    end
    requested = hap_module.fetch("module").fetch("requestPermissions")
    %w[
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.INPUT_MONITORING
    ].each do |name|
      requested << { "name" => name } unless requested.any? { |permission| permission["name"] == name }
    end
    unless requested.any? { |permission| permission["name"] == "ohos.permission.READ_PASTEBOARD" }
      requested << {
        "name"      => "ohos.permission.READ_PASTEBOARD",
        "reason"    => "Read selected text from the clipboard for translation",
        "usedScene" => { "abilities" => ["QAbility"], "when" => "inuse" },
      }
    end
    (pkgshare/"module-acl.json").write JSON.generate(hap_module)
    descriptor = {
      "schema_version" => 1,
      "id"             => "social4hyq/core/snow-shot-desktop",
      "artifact"       => {
        "format"       => "hap",
        "path"         => "../../../libexec/snow-shot-desktop-unsigned.hap",
        "sha256"       => hap_sha,
        "api"          => 12,
        "abis"         => ["arm64-v8a"],
        "bundle_id"    => app_manifest.fetch("bundleName"),
        "version_name" => app_manifest.fetch("versionName"),
        "version_code" => app_manifest.fetch("versionCode"),
      },
      "launch"         => { "module" => "entry", "ability" => "QAbility" },
      "variants"       => {
        "default"     => "acl",
        "definitions" => {
          "basic" => {},
          "acl"   => { "module_overlay" => "module-acl.json",
                       "sha256"         => Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest },
        },
      },
    }
    (pkgshare/"ohos/app.json").write JSON.pretty_generate(descriptor) + "\n"
  end

  def sign_ohos_binary(binary, llvm22, toolchains)
    sign_tool = toolchains/"lib/binary-sign-tool"
    objcopy = llvm22/"bin/llvm-objcopy"
    odie "snow-shot-desktop: OHOS signing tool is missing" unless sign_tool.executable?
    odie "snow-shot-desktop: llvm-objcopy is missing" unless objcopy.executable?
    system objcopy, "--remove-section=.codesign", binary
    signed = Pathname("#{binary}.signed")
    system sign_tool, "sign", "-selfSign", "1", "-inFile", binary, "-outFile", signed
    mv signed, binary
    chmod 0755, binary
  end

  def build_qt_tls(qt_sdk, native_sdk, toolchain)
    source = buildpath/"qtbase-source"
    mkdir_p source
    resource("qtbase").stage do
      root = Pathname.new(".")
      unless (root/"src/corelib").directory?
        entries = Dir.children(".").map { |entry| Pathname.new(entry) }
        root = entries.find { |entry| (entry/"src/corelib").directory? }
      end
      odie "could not find the qtbase source root" unless root
      cp_r root.children, source
    end
    node_addon_api = buildpath/"qt-node-modules/node-addon-api"
    mkdir_p node_addon_api
    resource("node-addon-api").stage do
      root = Pathname.new(".")
      unless (root/"napi.h").file?
        entries = Dir.children(".").map { |entry| Pathname.new(entry) }
        root = entries.find { |entry| (entry/"napi.h").file? }
      end
      odie "could not find the node-addon-api headers" unless root
      cp_r root.children, node_addon_api
    end
    sdk_root = buildpath/"qt-ohos-sdk-root"
    mkdir_p sdk_root
    ln_sf native_sdk, sdk_root/"native"
    openssl = formula_opt_prefix("openssl@4")
    build_dir = buildpath/"qtbase-build"
    mkdir_p build_dir
    configure = source/"configure"
    cd build_dir do
      # Keep Homebrew's build flags and search paths from leaking into the
      # SDK-only Qt build.
      with_env(CFLAGS: "", CXXFLAGS: "", CPPFLAGS: "", LDFLAGS: "",
               CMAKE_PREFIX_PATH: nil, PKG_CONFIG_PATH: nil,
               OHOS_SDK_ROOT: sdk_root.to_s, OHOS_ARCH: "arm64-v8a",
               QT_HOST_PATH: qt_sdk.to_s) do
        system configure,
               "-release", "-shared", "-openssl-runtime", "-platform", "ohos-clang",
               "-qt-host-path", qt_sdk.to_s,
               "-prefix", (build_dir/"qt-install").to_s,
               "-extprefix", (build_dir/"qt-install").to_s,
               "-nomake", "examples", "-nomake", "tests",
               "-no-gui", "-no-widgets", "-no-dbus",
               "--",
               "-DCMAKE_BUILD_TYPE=Release",
               "-DOPENSSL_ROOT_DIR=#{openssl}",
               "-DOPENSSL_INCLUDE_DIR=#{openssl}/include",
               "-DNODE_ADDON_API_ROOT=#{node_addon_api.parent}",
               "-DNodeAddonApi_INCLUDE_DIR=#{node_addon_api}",
               "-DQT_CHAINLOAD_TOOLCHAIN_FILE=#{toolchain}",
               "-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH"
        system "ninja", "-j#{ENV.make_jobs}", "Core", "Network", "QTlsBackendOpenSSLPlugin"
      end
    end
    library = build_dir/"lib/libQt6Network.so"
    plugin = build_dir/"plugins/tls/libqopensslbackend.so"
    odie "the QtNetwork rebuild did not produce libQt6Network.so" unless library.file?
    odie "the QtNetwork rebuild did not produce the OpenSSL TLS plugin" unless plugin.file?
    payload = buildpath/"qt-tls-payload"
    mkdir_p payload
    cp library, payload/"libQt6Network.so"
    cp plugin, payload/"libqopensslbackend.so"
    rm_r source
    rm_r build_dir
    rm_r node_addon_api.parent
    rm_r sdk_root
    [payload/"libQt6Network.so", payload/"libqopensslbackend.so"]
  end

  def package_qt_tls(qt_tls, stage, llvm22, toolchains)
    library, plugin = qt_tls
    patchelf = formula_opt_prefix("patchelf")/"bin/patchelf"
    network = buildpath/"libQt6Network.so.6"
    cp library, network
    system patchelf, "--set-soname", "libQt6Network.so.6",
           "--replace-needed", "libQt6Core.so", "libQt6Core.so.6",
           "--replace-needed", "libz.so", "libz.so.1",
           "--force-rpath", "--set-rpath", "$ORIGIN", network
    tls_plugin = buildpath/"libqopensslbackend.so"
    cp plugin, tls_plugin
    system patchelf, "--replace-needed", "libQt6Network.so", "libQt6Network.so.6",
           "--replace-needed", "libQt6Core.so", "libQt6Core.so.6",
           "--force-rpath", "--set-rpath", "$ORIGIN:$ORIGIN/..", tls_plugin
    [network, tls_plugin].each do |binary|
      sign_ohos_binary(binary, llvm22, toolchains)
    end
    libs = stage/"entry/libs/arm64-v8a"
    cp network, libs/"libQt6Network.so.6"
    mkdir_p libs/"tls"
    cp tls_plugin, libs/"tls/libqopensslbackend.so"
  end

  def x265_compat_required?
    x265_lib = formula_opt_lib("x265")
    return false unless (x265_lib/"libx265.so").exist?

    patchelf = formula_opt_prefix("patchelf")/"bin/patchelf"
    libraries = [
      formula_opt_lib("ffmpeg")/"libavcodec.so",
      formula_opt_lib("libheif")/"libheif.so",
    ].select(&:exist?)
    libraries.any? do |library|
      needed = Utils.safe_popen_read(patchelf.to_s, "--print-needed", library.to_s).lines.map(&:strip)
      needed.grep(/\Alibx265\.so\.\d+\z/).any? { |name| !(x265_lib/name).exist? }
    end
  end

  def build_x265_compat_library(qt_sdk, toolchain, llvm22, lld22, toolchains)
    source_root = buildpath/"x265-compat-source"
    build_root = buildpath/"x265-compat-build"
    lib_dir = buildpath/"x265-compat/lib"
    library = lib_dir/"libx265.so.217"
    return lib_dir if library.file?

    unless (source_root/"source/CMakeLists.txt").file?
      rm_r source_root if source_root.exist?
      mkdir_p source_root
      resource("x265-compat").stage do
        root = Pathname.new(".")
        unless (root/"source/CMakeLists.txt").file?
          root = Dir.children(".").map { |entry| Pathname.new(entry) }
                    .find { |entry| (entry/"source/CMakeLists.txt").file? }
        end
        odie "could not find x265 4.3 source root" unless root
        cp_r root.children, source_root
      end
    end

    unless (build_root/"8bit/CMakeCache.txt").file?
      rm_r build_root if build_root.exist?
      mkdir_p build_root/"8bit"
      cmake_common = [
        "-G", "Ninja",
        "-DCMAKE_MAKE_PROGRAM=#{formula_opt_prefix("ninja")}/bin/ninja",
        "-DCMAKE_TOOLCHAIN_FILE=#{qt_sdk}/lib/cmake/Qt6/qt.toolchain.cmake",
        "-DQT_CHAINLOAD_TOOLCHAIN_FILE=#{toolchain}",
        "-DOHOS_ARCH=arm64-v8a",
        "-DCMAKE_BUILD_TYPE=Release"
      ]
      high_bit_depth = %w[
        -DHIGH_BIT_DEPTH=ON -DEXPORT_C_API=OFF -DENABLE_SHARED=OFF -DENABLE_CLI=OFF
      ]
      with_env(CFLAGS: "", CXXFLAGS: "", CPPFLAGS: "", LDFLAGS: "",
               CMAKE_PREFIX_PATH: nil, PKG_CONFIG_PATH: nil) do
        x265_source = (source_root/"source").to_s
        system "cmake", "-S", x265_source, "-B", (build_root/"10bit").to_s,
               *cmake_common, "-DENABLE_HDR10_PLUS=ON", *high_bit_depth
        system "cmake", "--build", (build_root/"10bit").to_s, "--parallel"
        cp build_root/"10bit/libx265.a", build_root/"8bit/libx265_main10.a"
        system "cmake", "-S", x265_source, "-B", (build_root/"12bit").to_s,
               *cmake_common, "-DMAIN12=ON", *high_bit_depth
        system "cmake", "--build", (build_root/"12bit").to_s, "--parallel"
        cp build_root/"12bit/libx265.a", build_root/"8bit/libx265_main12.a"
        x265_linker_flags = "-fuse-ld=#{lld22}/bin/ld.lld -L#{llvm22}/lib/aarch64-linux-ohos " \
                            "-L#{qt_sdk}/lib -lc++_shared"
        system "cmake", "-S", x265_source, "-B", (build_root/"8bit").to_s,
               *cmake_common,
               "-DENABLE_SHARED=ON", "-DENABLE_CLI=OFF",
               "-DLINKED_10BIT=ON", "-DLINKED_12BIT=ON",
               "-DEXTRA_LINK_FLAGS=-L.", "-DEXTRA_LIB=x265_main10.a;x265_main12.a",
               "-DCMAKE_SHARED_LINKER_FLAGS=#{x265_linker_flags}"
        system "cmake", "--build", (build_root/"8bit").to_s, "--parallel"
      end
    end

    built = [build_root/"8bit/libx265.so.217", build_root/"8bit/libx265.so"].find(&:file?)
    odie "x265 compatibility build did not produce libx265.so.217" unless built

    rm_r lib_dir if lib_dir.exist?
    mkdir_p lib_dir
    cp built, library
    patchelf = formula_opt_prefix("patchelf")/"bin/patchelf"
    system patchelf, "--set-soname", "libx265.so.217",
           "--force-rpath", "--set-rpath", "$ORIGIN", library
    sign_ohos_binary(library, llvm22, toolchains)
    lib_dir
  end

  def package_hap(qt_sdk, command_line_tools, native_sdk, qt_tls, toolchain, llvm22, lld22, toolchains)
    sdk_overlay = buildpath/"hap-sdk/default/openharmony"
    mkdir_p sdk_overlay
    (command_line_tools/"sdk/default").children.each do |entry|
      next if entry.basename.to_s == "openharmony"

      ln_s entry, sdk_overlay.parent/entry.basename
    end
    (command_line_tools/"sdk/default/openharmony").children.each do |component|
      if component.basename.to_s != "native"
        ln_s component, sdk_overlay/component.basename
        next
      end
      native_overlay = sdk_overlay/"native"
      mkdir_p native_overlay/"llvm"
      component.children.each do |entry|
        next if entry.basename.to_s == "llvm"

        ln_s entry, native_overlay/entry.basename
      end
      (component/"llvm").children.each do |entry|
        next if entry.basename.to_s == "bin"

        ln_s entry, native_overlay/"llvm"/entry.basename
      end
      ln_s native_sdk/"llvm/bin", native_overlay/"llvm/bin"
    end
    ENV["DEVECO_SDK_HOME"] = (buildpath/"hap-sdk").to_s
    ENV["HOS_SDK_HOME"] = (buildpath/"hap-sdk").to_s
    res = Pathname(__FILE__).parent.parent.parent/"Resources/snow-shot-desktop"
    stage = buildpath/"hap-proj"
    app_lib = buildpath/"build/snow_shot/libsnow_shot.so"
    runtime_lib_dirs = [app_lib.dirname.to_s]
    if x265_compat_required?
      runtime_lib_dirs << build_x265_compat_library(qt_sdk, toolchain, llvm22, lld22, toolchains).to_s
    end
    runtime_lib_dirs += recursive_dependencies.filter_map do |dependency|
      library_directory = dependency.to_formula.opt_lib
      library_directory.to_s if library_directory.directory?
    end
    runtime_lib_dirs = runtime_lib_dirs.uniq
    (buildpath/"hd.json").write <<~JSON
      {
        "application-binary": "#{app_lib}",
        "harmonyos-package-source-directory": "#{qt_sdk}/src/harmonyos/templates",
        "harmonyos-app-name": "snow-shot",
        "harmonyos-app-bundle-name": "com.social4hyq.snowshot",
        "ndk-root": "#{native_sdk}",
        "qtLibsDirectory": "#{qt_sdk}/lib",
        "qtPluginsDirectory": "#{qt_sdk}/plugins",
        "qtLibExecsDirectory": "#{qt_sdk}/libexec",
        "qtHostDirectory": "#{qt_sdk}",
        "extra-libs-dirs": #{JSON.generate(runtime_lib_dirs)}
      }
    JSON
    # Let harmonydeployqt write to the build log directly: redirecting it hid
    # failures, and Formula#system raises instead of returning a status.
    system qt_sdk/"bin/harmonydeployqt", "--input", buildpath/"hd.json",
           "--output", stage, "--no-build", "--verbose"

    # The generated Qt template has a fixed HAP version; use the formula version
    # and a monotonic versionCode so device status tracks package upgrades.
    major, minor, patch = version.to_s.split(".").map(&:to_i)
    code_revision = revision.to_i
    odie "versionCode component out of range" unless major.between?(0, 8) && minor.between?(0, 249) &&
                                                     patch.between?(0, 9_999) && code_revision.between?(0, 99)

    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision
    inreplace stage/"AppScope/app.json5", /"versionCode":\s*\d+/, "\"versionCode\": #{version_code}"
    inreplace stage/"AppScope/app.json5", /"versionName":\s*"[^"]+"/,
              "\"versionName\": \"#{version}\""

    system "python3", res/"support/scripts/stage-ohos-app-icon-assets.py",
           "--template", res/"ohos-template", "--stage", stage
    system "python3", res/"support/scripts/stage-ohos-app-label-assets.py",
           "--template", res/"ohos-template", "--stage", stage
    cp res/"ohos-template/entry/src/main/ets/qability/QAbility.ets",
       stage/"entry/src/main/ets/qability/QAbility.ets"
    # The Qt tray plugin requires both the statusBarView extension and quick-panel page.
    mkdir_p stage/"entry/src/main/ets/statusbar"
    %w[StatusBarAbility.ets StatusBarPage.ets].each do |name|
      cp res/"ohos-template/entry/src/main/ets/statusbar"/name,
         stage/"entry/src/main/ets/statusbar"/name
    end
    inreplace stage/"entry/src/main/resources/base/profile/main_pages.json",
              "    \"pages/UiExtensionNativeNode\"\n",
              "    \"pages/UiExtensionNativeNode\",\n    \"statusbar/StatusBarPage\"\n"
    # Anchor on the prefix only: harmonydeployqt may already have filled the
    # %%INSERT_PERMISSIONS%% placeholder by the time this runs.
    extension_declaration = [
      "    \"extensionAbilities\": [",
      "      {",
      "        \"name\": \"StatusBarExtensionAbility\",",
      "        \"srcEntry\": \"./ets/statusbar/StatusBarAbility.ets\",",
      "        \"type\": \"statusBarView\",",
      "        \"exported\": false",
      "      }",
      "    ],",
      "    \"requestPermissions\": [",
    ].join("\n")
    inreplace stage/"entry/src/main/module.json5",
              "    \"requestPermissions\": [", extension_declaration
    mkdir_p stage/"entry/src/main/cpp/types/libsnow_shot"
    cp res/"ohos-template/entry/src/main/cpp/types/libsnow_shot/index.d.ts",
       stage/"entry/src/main/cpp/types/libsnow_shot/index.d.ts"

    libs = stage/"entry/libs/arm64-v8a"
    cp buildpath/"build/snow_shot/libsnow_shot_image_codec_backend.so", libs
    cp formula_opt_prefix("zlib-ng-compat")/"lib/libz.so.1", libs/"libz.so.1"
    libcxx = libs/"libc++_shared.so"
    cp llvm22/"lib/aarch64-linux-ohos/libc++_shared.so", libcxx
    chmod 0755, libcxx
    sign_ohos_binary(libcxx, llvm22, toolchains)
    cp buildpath/"build/cargo/aarch64-unknown-linux-ohos/release/libsnow_ocr_inprocess.so", libs
    package_qt_tls(qt_tls, stage, llvm22, toolchains)
    ocr_output = stage/"entry/src/main/resources/rawfile/ocr"
    system "python3", res/"support/scripts/stage-ohos-ocr-assets.py",
           "--source-manifest", buildpath/"snow_shot/packaging/snow-shot-ocr-asset-manifest-arm64.json",
           "--runtime", libs/"libsnow_ocr_inprocess.so",
           "--model-root", buildpath/"ocr-models",
           "--output-root", ocr_output
    qr_output = stage/"entry/src/main/resources/rawfile/qrcode"
    mkdir_p qr_output
    %w[detect.prototxt detect.caffemodel sr.prototxt sr.caffemodel].each do |name|
      cp buildpath/"artifacts/qr-models-wechat"/name, qr_output/name
    end

    # The generated Qt template includes demo-only dependencies and a dead NAPI
    # sample build; remove them so the shipped HAP contains only QAbility + Qt.
    inreplace stage/"build-profile.json5", '"signingConfig": "default",', ""
    cd stage do
      inreplace "oh-package.json5", /"devDependencies": \{[^}]*\},?/, ""
      inreplace "entry/build-profile.json5", /^  "buildOption": \{.*?^  \},\n/m, ""
      system formula_opt_bin("ohos-hap-clt")/"ohos-hap-clt", "hvigor", command_line_tools.to_s,
             "assembleHap", "--mode", "module", "-p", "product=default", "--no-daemon"
    end
    hap = stage/"entry/build/default/outputs/default/entry-default-unsigned.hap"
    system "python3", (res/"support/scripts/finalize-ohos-ocr-manifest.py").to_s, hap.to_s
    system "python3", (res/"support/scripts/add-ohos-module-permissions.py").to_s, hap.to_s
    sdk_lib_dir = native_sdk/"sysroot/usr/lib/aarch64-linux-ohos"
    clt_lib_dir = command_line_tools/"sdk/default/openharmony/native/sysroot/usr/lib/aarch64-linux-ohos"
    system "python3", res/"support/scripts/test-snow-shot-hap-runtime-closure.py",
           hap, "--readelf", llvm22/"bin/llvm-readelf",
           "--system-lib-dir", sdk_lib_dir, "--system-lib-dir", clt_lib_dir
  end

  def caveats
    <<~EOS
      Install the HAP on a connected device:
        ohos-app install snow-shot-desktop --ensure-acl

      The default ACL variant uses the weak sandbox for host-visible
      Images/Videos folders, MCP and input monitoring. The MCP bridge is
      installed as:
        snow-shot-mcp
    EOS
  end

  test do
    # Only the HAP, MCP bridge and descriptor are delivered; no app-level CLI.
    refute_path_exists bin/"snow-shot-app"
    refute_path_exists bin/"snow-shot"
    assert_path_exists bin/"snow-shot-mcp"
    assert_match "snow-shot-mcp", shell_output("#{bin}/snow-shot-mcp --help 2>&1")

    # Descriptor schema, id, digest and variants must match the HAP.
    descriptor = JSON.parse((pkgshare/"ohos/app.json").read)
    assert_equal 1, descriptor["schema_version"]
    assert_equal "social4hyq/core/snow-shot-desktop", descriptor["id"]
    hap = libexec/"snow-shot-desktop-unsigned.hap"
    assert_equal Digest::SHA256.file(hap).hexdigest, descriptor.dig("artifact", "sha256")
    assert_equal "com.social4hyq.snowshot", descriptor.dig("artifact", "bundle_id")
    assert_equal "entry", descriptor.dig("launch", "module")
    assert_equal "QAbility", descriptor.dig("launch", "ability")
    assert_equal "acl", descriptor.dig("variants", "default")
    assert_equal Digest::SHA256.file(pkgshare/"module-acl.json").hexdigest,
                 descriptor.dig("variants", "definitions", "acl", "sha256")
    tap_root = Pathname(__FILE__).expand_path.dirname.parent.parent
    package_spec = JSON.parse((tap_root/"Resources/snow-shot-desktop/app-package.json").read)
    assert_equal "libexec/snow-shot-desktop-unsigned.hap", package_spec.fetch("base_hap")
    assert_nil package_spec["module_overlay"]
    assert_equal %w[ohos.permission.CAMERA ohos.permission.CUSTOM_SCREEN_CAPTURE
                    ohos.permission.GET_NETWORK_INFO ohos.permission.INTERNET
                    ohos.permission.MICROPHONE ohos.permission.PRIVACY_WINDOW
                    ohos.permission.READ_PASTEBOARD ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY
                    ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY ohos.permission.SET_WINDOW_TRANSPARENT],
                 package_spec.fetch("sideload_permissions").sort

    listing = shell_output("unzip -l #{hap}")
    %w[
      libsnow_shot.so libqohos.so libQt6Widgets.so.6
      rawfile/qrcode/detect.prototxt rawfile/qrcode/detect.caffemodel
      rawfile/qrcode/sr.prototxt rawfile/qrcode/sr.caffemodel
      rawfile/ocr/models/line2para-1-2-956253e/line2para_1_2-epoch12-signed-1.625.onnx
    ].each { |name| assert_match name, listing }
    refute_match "libs/arm64-v8a/libsnow_ocr_process.so", listing
    assert_match "libs/arm64-v8a/tls/libqopensslbackend.so", listing
    network = Utils.safe_popen_read("unzip", "-p", hap,
                                   "libs/arm64-v8a/libQt6Network.so.6").b
    assert_includes network, "QSslSocket".b
    manifest = JSON.parse(shell_output("unzip -p #{hap} module.json"))
    assert_equal "com.social4hyq.snowshot", manifest.dig("app", "bundleName")
    assert_equal version.to_s, manifest.dig("app", "versionName")
    assert_equal version.to_s, descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionName"), descriptor.dig("artifact", "version_name")
    assert_equal manifest.dig("app", "versionCode"), descriptor.dig("artifact", "version_code")
    assert_equal "QAbility", manifest.dig("module", "abilities", 0, "name")
    permissions = manifest.dig("module", "requestPermissions").map { |item| item["name"] }
    assert_includes permissions, "ohos.permission.CUSTOM_SCREEN_CAPTURE"
    assert_includes permissions, "ohos.permission.SET_WINDOW_TRANSPARENT"
    assert_includes permissions, "ohos.permission.MICROPHONE"
    assert_includes permissions, "ohos.permission.CAMERA"
    assert_includes permissions, "ohos.permission.READ_PASTEBOARD"
    assert_includes permissions, "ohos.permission.INTERNET"
    assert_includes permissions, "ohos.permission.GET_NETWORK_INFO"
    assert_includes permissions, "ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY"
    assert_includes permissions, "ohos.permission.READ_WRITE_DOWNLOAD_DIRECTORY"
    assert_equal "$media:app_icon", manifest.dig("module", "abilities", 0, "icon")
    acl = JSON.parse((pkgshare/"module-acl.json").read)
    acl_permissions = acl.dig("module", "requestPermissions").map { |item| item["name"] }
    %w[
      ohos.permission.CUSTOM_SANDBOX
      ohos.permission.READ_WRITE_USER_FILE
      ohos.permission.INPUT_MONITORING
      ohos.permission.READ_PASTEBOARD
    ].each { |name| assert_includes acl_permissions, name }
    system "unzip", "-q", hap, "resources/rawfile/ocr/asset-manifest.json",
           "libs/arm64-v8a/libsnow_ocr_inprocess.so", "-d", testpath/"ocr-check"
    ocr_manifest = JSON.parse((testpath/"ocr-check/resources/rawfile/ocr/asset-manifest.json").read)
    runtime = testpath/"ocr-check/libs/arm64-v8a/libsnow_ocr_inprocess.so"
    ocr_descriptor = ocr_manifest.fetch("runtime").fetch("files").fetch(0)
    assert_equal ocr_descriptor.fetch("size"), runtime.size
    assert_equal ocr_descriptor.fetch("sha256"), Digest::SHA256.file(runtime).hexdigest
    system "unzip", "-tq", hap

    scripts = Pathname(__FILE__).expand_path.dirname.parent.parent/
              "Resources/snow-shot-desktop/support/scripts"
    with_env("PYTHONDONTWRITEBYTECODE" => "1") do
      system "python3", scripts/"test-add-ohos-module-permissions.py"
      system "python3", scripts/"test-finalize-ohos-ocr-manifest.py"
      system "python3", scripts/"test-stage-ohos-ocr-assets.py"
    end
  end
end
