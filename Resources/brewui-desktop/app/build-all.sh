#!/usr/bin/env bash
# 一键：编译 native .so -> hvigor 构建 HAP -> 注入 .so -> 签名安装
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
cd "$HERE"

CLT="${BREWUI_CLT:-/opt/electron-ohos-clt}"
[ -d "$CLT" ] || CLT="$HOME/HarmonyPC/Myspace/build-test/electron-ohos-clt"
SDK="${BREWUI_SDK:-$CLT/sdk}"
HVIGOR="${BREWUI_HVIGOR:-$CLT/hvigor/bin/hvigorw}"
SP="${BREWUI_SIGN_PROJECT:-$HOME/.app-installer/projects/com.social4hyq.brewui}"

export DEVECO_SDK_HOME="$SDK" HOS_SDK_HOME="$SDK" OHOS_BASE_SDK_HOME="$SDK"

echo "==> [1/4] 编译 native .so"
bash build-so.sh

echo "==> [2/4] hvigor 构建 HAP"
bash "$HVIGOR" --mode module -p product=default assembleHap --no-daemon

HAP="$HERE/entry/build/default/outputs/default/entry-default-unsigned.hap"
SO_DIR="$HERE/entry/src/main/cpp/libs/arm64-v8a"

echo "==> [3/4] 注入 .so 到 HAP"
STAGE=/data/storage/el2/base/cache/brewui-so-stage
rm -rf "$STAGE"; mkdir -p "$STAGE/libs/arm64-v8a"
found=0
for so in "$SO_DIR"/*.so; do
  [ -f "$so" ] || continue
  cp "$so" "$STAGE/libs/arm64-v8a/"
  found=$((found + 1)); echo "    + $(basename "$so")"
done
[ "$found" -gt 0 ] || { echo "ERROR: no .so found" >&2; exit 1; }
zip -q -d "$HAP" 'libs/*' 2>/dev/null || true
(cd "$STAGE" && zip -q -r "$HAP" libs)

echo "==> [4/4] 签名安装"
mkdir -p "$HERE/dist"
INSTALL_ARGS=()
if [[ "${BREWUI_REGISTER_HARBOR:-0}" == 1 ]]; then INSTALL_ARGS+=(--no-start); fi
app-installer install --hap "$HAP" \
  --bundle-id com.social4hyq.brewui --app-name BrewUI \
  --module entry --ability EntryAbility \
  --profile "$SP/build-profile.json5" \
  --signed-hap "$HERE/dist/brewui-signed.hap" ${INSTALL_ARGS[@]+"${INSTALL_ARGS[@]}"}

if [[ "${BREWUI_REGISTER_HARBOR:-0}" == 1 ]]; then
  HOST_BIN="${BREWUI_HOST_BIN:-$HERE/host/target/release/brewui-host}"
  if [[ ! -x "$HOST_BIN" ]]; then
    (cd "$HERE/host" && unset RUSTC_WRAPPER && cargo build --release)
  fi
  SERVICE_DIR="$HOME/.config/brewui"
  mkdir -p "$SERVICE_DIR"
  UNIT="$SERVICE_DIR/sh.brew.brewui-app.service"
  cat > "$UNIT" <<EOF
[Unit]
Description=BrewUI Homebrew command service

[Service]
Type=simple
ExecStart="$HOST_BIN" "--harbor"
Restart=on-failure
Environment="HOME=$HOME"
Environment="USER=${USER:-currentUser}"
Environment="TMPDIR=/data/storage/el2/base/cache"
StandardOutput=append:$HOME/.harmonybrew/var/log/brewui-host.log
StandardError=append:$HOME/.harmonybrew/var/log/brewui-host.log
EOF
  "$HOST_BIN" --register-harbor --development-unit "$UNIT" --launch-app
fi

echo "DONE. HAP size: $(du -h "$HAP" | cut -f1)"
