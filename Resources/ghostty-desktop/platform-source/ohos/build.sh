#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
cd "$script_dir"
prefix=${HOMEBREW_PREFIX:-$(brew --prefix)}
clt=${DEVECO_CLT_ROOT:?Set DEVECO_CLT_ROOT to the staged DevEco command-line tools}
ndk="$prefix/opt/ohos-sdk-native"
core=${GHOSTTY_CORE:-$(cd "$script_dir/.." && pwd)}
core_lib="$core/zig-out/lib/ghostty-internal.a"
if [ ! -f "$core_lib" ]; then
  printf '%s\n' 'Build libghostty before building the HAP.' >&2
  exit 1
fi
libxml2=$(find "$core/.zig-cache/o" -name libxml2.a -print -quit)
if [ -z "$libxml2" ] || [ ! -f "$libxml2" ]; then
  printf '%s\n' 'libxml2.a is missing from the libghostty build tree.' >&2
  exit 1
fi

libs=entry/libs/arm64-v8a
objects=entry/build/ghostty-native
mkdir -p "$libs" "$objects"
zig cc -target aarch64-linux-ohos -fPIC -O2 -DGHOSTTY_STATIC \
  -I"$core/include" -isystem "$ndk/sysroot/usr/include" \
  -c native/terminal.c -o "$objects/terminal.o"
zig c++ -target aarch64-linux-ohos -fPIC -O2 -std=c++20 \
  -isystem "$ndk/sysroot/usr/include" \
  -c native/renderer.cpp -o "$objects/renderer.o"
for unit in gl glad_egl; do
  zig cc -target aarch64-linux-ohos -fPIC -O2 \
    -I"$core/vendor/glad/include" -isystem "$ndk/sysroot/usr/include" \
    -c "$core/vendor/glad/src/$unit.c" -o "$objects/$unit.o"
done
zig c++ -target aarch64-linux-ohos -shared -O2 \
  "$objects/terminal.o" "$objects/renderer.o" "$objects/gl.o" "$objects/glad_egl.o" \
  "$core_lib" "$libxml2" \
  -L"$ndk/sysroot/usr/lib/aarch64-linux-ohos" \
  -l:libace_napi.z.so -l:libace_ndk.z.so -l:libnative_drawing.so -l:libnative_window.so \
  -l:libpasteboard.so -l:libudmf.so -l:libhilog_ndk.z.so -lEGL -lGLESv2 \
  -lc++ -lm -lpthread -ldl \
  -Wl,-soname,libghostty_prototype.so -Wl,--no-undefined \
  -o "$libs/libghostty_prototype.so"

export DEVECO_SDK_HOME="$clt/sdk" HOS_SDK_HOME="$clt/sdk"
set -- "$clt"/sdk/default/openharmony/native/llvm/lib/clang/*/lib/aarch64-linux-ohos
host_libs="$prefix/opt/ohos-hap-clt/libexec/host-libs"
export LD_LIBRARY_PATH="$host_libs:$clt/lib:$1${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export LD_PRELOAD="$host_libs/libhilog.so${LD_PRELOAD:+:$LD_PRELOAD}"
unset NODE_OPTIONS
export OPENSSL_CONF=${OPENSSL_CONF:-/dev/null}
node "$clt/ohpm/bin/pm-cli.js" install
ohos-hap-clt hvigor "$clt" assembleHap --mode module -p product=default --no-daemon
