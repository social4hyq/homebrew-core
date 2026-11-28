#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
  printf 'Usage: bash build.sh ELECTRON_OHOS_TEMPLATE STAGED_CLT\n' >&2
  exit 2
fi

source_dir=$(cd -- "$(dirname -- "$0")" && pwd)
template=$(cd -- "$1" && pwd)
toolchain=$(cd -- "$2" && pwd)
cache=${TMPDIR:-/data/storage/el2/base/cache/opencode}
work=$(mktemp -d "$cache/codex-import-build.XXXXXX")
mkdir -p "$source_dir/logs" "$source_dir/dist"
python3 "$source_dir/stage.py" "$template" "$work/project"

cd "$work/project"
limit=$(ulimit -Sn)
if [[ "$limit" == unlimited || "$limit" -gt 65536 ]]; then
  ulimit -Sn 65536
fi
unset NODE_OPTIONS
export DEVECO_SDK_HOME="$toolchain/sdk"
export HOS_SDK_HOME="$toolchain/sdk"
if ! {
  node "$toolchain/ohpm/bin/pm-cli.js" install &&
    ohos-hap-clt hvigor "$toolchain" assembleHap --mode module -p product=default --no-daemon
} > "$source_dir/logs/build.log" 2>&1; then
  printf 'Build failed. See %s/logs/build.log\n' "$source_dir" >&2
  exit 1
fi
out="$source_dir/dist/codex-import-lab-unsigned.hap"
hap=electron/build/default/outputs/default/electron-default-unsigned.hap
python3 - "$hap" <<'PY'
import json
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as package:
    manifest = json.loads(package.read('module.json'))
    root = 'resources/resfile/resources/app/'
    assert manifest['app']['bundleName'] == 'com.social4hyq.codeximportlab', 'unexpected bundle ID'
    assert json.loads(package.read(root + 'package.json'))['main'] == 'main.cjs', 'incorrect HAP boot entry'
    assert not any(name.endswith(('.asar', '.deb')) for name in package.namelist()), 'vendor payload in HAP'
    dependencies = root + 'node_modules/'
    binary_suffixes = ('.node', '.so', '.dll', '.dylib', '.exe', '.wasm')
    assert not any(name.startswith(dependencies) and name.lower().endswith(binary_suffixes)
                   for name in package.namelist()), 'unexpected binary in JavaScript dependencies'
PY
cp "$hap" "$out"
printf '%s\n' "$out"
