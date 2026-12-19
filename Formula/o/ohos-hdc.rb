class OhosHdc < Formula
  desc "OpenHarmony Device Connector (hdc) host-mode client"
  homepage "https://github.com/openharmony/developtools_hdc"
  url "https://github.com/openharmony/developtools_hdc/archive/8ae22770c5d7758808ef7499b6957fcdb92d7fb4.tar.gz"
  version "3.2.0f"
  sha256 "49f6960dd2e6381028617c745829eace2ff218a8aa7ac802013a601560f50a30"
  license all_of: ["Apache-2.0", "MulanPSL-2.0"]

  livecheck do
    skip "Pinned to an OpenHarmony 7.0 release commit"
  end

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/ohos-hdc-v3.2.0f-r1"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "ce24a2a39fe02c645490b3a58579f3c388288e11aa24bde8d0069588b5a03613"
  end

  depends_on "ohos-sdk" => :build
  depends_on "python@3.15" => :build
  depends_on "libusb"
  depends_on "libuv"
  depends_on "lz4"
  depends_on "openssl@3"

  resource "securec" do
    url "https://github.com/openharmony/third_party_bounds_checking_function/archive/61baa7a3eb9347efca58397d1d0504faa96d79f0.tar.gz"
    sha256 "f0e1539c13812672d52144427eb7ddb0c7db03661aa274b473bdbae44a356dd3"
  end

  COMMON_SOURCES = %w[
    async_cmd auth base channel circle_buffer compress decompress entry file
    file_descriptor forward hdc_statistic_reporter hdc_ssl header heartbeat
    memory_pool server_cmd_log session task tcp tlv transfer uart usb uv_status
  ].freeze

  HOST_SOURCES = %w[
    client host_app host_forward host_shell_option host_ssl host_tcp host_uart
    host_unity host_updater host_usb main runtime_config server
    server_for_client translate
  ].freeze

  def install
    securec = buildpath/"securec"
    resource("securec").stage(securec)

    gen = buildpath/"gen"
    gen.mkpath
    system formula_opt_bin("python@3.15")/"python3",
           "scripts/hdc_hash_gen.py", "-f", "hdc_hash_gen.h",
           "-i", ".", "-o", "#{gen}/"

    # hdc includes <libusb/libusb.h>, while Homebrew installs libusb's headers
    # under include/libusb-1.0.
    libusb_include = buildpath/"include"
    libusb_include.mkpath
    ln_s formula_opt_include("libusb")/"libusb-1.0", libusb_include/"libusb"

    # superenv appends -D__MUSL__; ohos-sdk's sys/socket.h then includes
    # linux-headers' linux/socket.h, which lacks struct sockaddr_storage.
    musl_undef = buildpath/"undef_musl.h"
    musl_undef.write "#undef __MUSL__\n"

    # The OHOS target build requires HiShell's UDS endpoint under /data and
    # rejects TCP listen strings outside HiShell. Undefine __OHOS__ to build
    # the Unix host flavor, which talks TCP to its local server and device
    # daemons from any user session; libc++ needs the musl locale mode then.
    # Without HOST_OHOS the connect-validation branch in server.cpp is
    # unreachable, and -O2, as in upstream release builds, drops its
    # OHOS-only HdcValidation references.
    args = %W[
      -std=c++17
      -O2
      -U__OHOS__
      -D_LIBCPP_HAS_MUSL_LIBC
      -DHDC_HOST
      -DHOST_LINUX
      -DHARMONY_PROJECT
      -DUSE_CONFIG_UV_THREADS
      -DSIZE_THREAD_POOL=16
      -DOPENSSL_SUPPRESS_DEPRECATED
      -DMEMORY_POOL_ENABLE
      -DHDC_SUPPORT_UART
      -DHDC_SUPPORT_ENCRYPT_TCP
      -include#{musl_undef}
      -I#{buildpath}/src/common
      -I#{buildpath}/src/host
      -I#{gen}
      -I#{securec}/include
      -I#{libusb_include}
      -I#{formula_opt_include("libusb")}/libusb-1.0
    ]

    objects = []
    COMMON_SOURCES.each do |source|
      object = "common_#{source}.o"
      system ENV.cxx, *args, "-c", "src/common/#{source}.cpp", "-o", object
      objects << object
    end
    HOST_SOURCES.each do |source|
      object = "host_#{source}.o"
      system ENV.cxx, *args, "-c", "src/host/#{source}.cpp", "-o", object
      objects << object
    end
    Dir["src/host/subserver/*.cpp"].each do |source|
      object = "subserver_#{File.basename(source, ".cpp")}.o"
      system ENV.cxx, *args, "-c", source, "-o", object
      objects << object
    end

    securec_objects = []
    Dir[securec/"src/*.c"].each do |source|
      object = "securec_#{File.basename(source, ".c")}.o"
      system ENV.cc, "-I#{securec}/include", "-c", source, "-o", object
      securec_objects << object
    end
    system formula_opt_bin("ohos-sdk")/"llvm-ar", "rcs", "libsecurec.a", *securec_objects

    system ENV.cxx, "-o", "hdc", *objects, "libsecurec.a",
           "-luv", "-lusb-1.0", "-llz4", "-lssl", "-lcrypto",
           "-ldl", "-lpthread", "-lrt", "-lm"

    libexec.install "hdc"
    (bin/"ohos-hdc").write <<~SH
      #!/bin/sh
      set -e
      uid="$(id -u 2>/dev/null || echo 0)"
      case "$uid" in
        ''|*[!0-9]*) uid=0 ;;
      esac
      state="$HOME/.local/state/ohos-hdc/$uid"
      mkdir -p "$state/tmp"
      chmod 700 "$state" "$state/tmp"
      umask 077
      HOME="$state"
      TMPDIR="$state/tmp"
      OHOS_HDC_SERVER_PORT="${OHOS_HDC_SERVER_PORT:-$((18000 + uid % 10000))}"
      export HOME TMPDIR OHOS_HDC_SERVER_PORT
      exec "#{libexec}/hdc" "$@"
    SH
    chmod 0755, bin/"ohos-hdc"
  end

  def caveats
    <<~EOS
      ohos-hdc is a host-mode build of the OpenHarmony Device Connector. It
      stores keys, logs and the server state under ~/.local/state/ohos-hdc/<uid>,
      separate from the SDK hdc.

      The first connection uses a fresh key and must be approved on the device.
      To attach the local emulator daemon:
        ohos-hdc tconn 127.0.0.1:$(param get persist.hdc.port | tr -d ' ')
        ohos-hdc list targets

      The local server port defaults to 18000 + uid % 10000; set
      OHOS_HDC_SERVER_PORT to override it.
    EOS
  end

  test do
    assert_match "Ver: 3.2.0f", shell_output("#{bin}/ohos-hdc -v")

    with_env("OHOS_HDC_SERVER_PORT" => free_port.to_s) do
      assert_match "[Empty]", shell_output("#{bin}/ohos-hdc list targets")
      assert_path_exists testpath/".local/state/ohos-hdc/#{Process.uid}/tmp/.HDCServer.pid"
      system bin/"ohos-hdc", "kill"
    end
  end
end
