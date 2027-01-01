#!/bin/bash
# Build the self-contained deliverable for a desktop formula that has an
# app-package spec (Resources/<formula>/app-package.json):
#
#   - embedded unsigned HAP: the formula's HAP with its CLI(s) staged under
#     libs/<abi>/ and the embedded entry files injected. Always produced.
#   - developer-signed HAP and sideloadable .app: produced when the signing
#     secrets below are configured. Without them the step succeeds with the
#     unsigned HAP only; an unsigned HAP cannot be installed.
#
# Signing material comes from the APP_SIGN_MATERIAL_JSON secret as gzip+base64
# or plain JSON. The object is keyed by formula name (one profile per bundle):
#   {"opencode-desktop": {
#      "keystore_b64": "...", "keystore_password": "...", "key_alias": "...",
#      "key_password": "...",        # optional, defaults to keystore_password
#      "cert_b64": "...", "profile_b64": "...",
#      "sign_alg": "SHA256withECDSA" # optional
#   }}
# The flat APP_SIGN_KEYSTORE_B64/... variables are accepted as a single-app
# fallback; an entry in the JSON takes precedence.
#
# Signing runs on the runner with the upstream Java hap-sign-tool: the SDK's
# native hap-sign-tool is an OHOS executable and needs OHOS system libraries
# (libsec_shared.z.so, memcpy_s, ...) that the Linux container does not ship.
# Staging and .app wrapping also run on the runner with the host python3.
source "$(dirname "$0")/lib.sh"

: "${FORMULA:?FORMULA is required}"
: "${GITHUB_OUTPUT:=/dev/null}"
GITHUB_WORKSPACE="${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
SPEC="$GITHUB_WORKSPACE/Resources/$FORMULA/app-package.json"
OUT=app-out
WORK=app-work
mkdir -p "$OUT"
echo "packaged=false" >> "$GITHUB_OUTPUT"

if [ ! -f "$SPEC" ]; then
  echo "::notice::$FORMULA has no app-package spec; skipping embedded packaging"
  exit 0
fi

cleanup() {
  rm -rf "$WORK/sign"
}
trap cleanup EXIT

KEG=$(cbrew "--prefix $FORMULA")
BASE=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("base_hap", ""))' "$SPEC")
if [ -z "$BASE" ]; then
  echo "::error::$SPEC does not declare base_hap"
  exit 1
fi
HAP_IN_CONTAINER="$KEG/$BASE"
if ! docker exec "$CONTAINER" test -f "$HAP_IN_CONTAINER"; then
  echo "::error::base HAP not found in container: $HAP_IN_CONTAINER"
  exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK/cli" "$WORK/stage" "$WORK/final"

# Validate the ELF metadata of staged host binaries before upload. Shared
# libraries must carry the SONAME promised by the spec, and every declared
# DT_NEEDED entry (plus every staged ELF when `needed` is set) must actually be
# present in the binary's dynamic section.
validate_elf() {
  local host_path="$1" label="$2" name="$3" needed="$4" require_soname="$5"
  local magic dynamic actual_needed soname lib
  magic=$(LC_ALL=C od -An -tx1 -N4 "$host_path" | tr -d ' \n')
  if [ "$magic" != "7f454c46" ]; then
    if [ "$require_soname" = 1 ]; then
      echo "::error::Shared library $label is not an ELF file"
      exit 1
    fi
    return 0
  fi
  if ! dynamic=$(LC_ALL=C readelf -W -d "$host_path" 2>&1); then
    echo "::error::cannot read dynamic section of $label: $dynamic"
    exit 1
  fi
  if [ "$require_soname" = 1 ]; then
    soname=$(printf '%s\n' "$dynamic" | sed -n 's/.*(SONAME).*\[\([^]]*\)\].*/\1/p')
    if [ "$soname" != "$name" ]; then
      echo "::error::Shared library $label has SONAME '$soname', expected '$name'"
      exit 1
    fi
  fi
  actual_needed=$(printf '%s\n' "$dynamic" | sed -n 's/.*(NEEDED).*\[\([^]]*\)\].*/\1/p')
  if [ -n "$needed" ]; then
    local old_ifs="$IFS"
    IFS=','
    for lib in $needed; do
      IFS="$old_ifs"
      [ -n "$lib" ] || continue
      if ! printf '%s\n' "$actual_needed" | grep -Fxq "$lib"; then
        echo "::error::$label is missing DT_NEEDED entry $lib"
        exit 1
      fi
      IFS=','
    done
    IFS="$old_ifs"
  fi
}

# Some CLI formulae defer downloading their executable to a post-install
# script. A side-load package may need that runtime even when bottle install
# did not run the user-facing post-install hook, so allow an app spec to
# request deterministic build-time preparation before resolving its files.
jq -r '.prepare[]? | [.formula, .script, .output] | @tsv' "$SPEC" > "$WORK/prepare.tsv"
while IFS=$'\t' read -r formula script output; do
  [ -n "$formula" ] || continue
  prefix=$(cbrew "--prefix $formula")
  global_prefix=$(cbrew "--prefix")
  temp_path="$global_prefix/var/tmp"
  docker exec "$CONTAINER" mkdir -p "$temp_path"
  if [[ "$script" == Resources/* ]]; then
    source_script="$GITHUB_WORKSPACE/$script"
    script_path="$temp_path/$(basename "$script")"
    [ -f "$source_script" ] || { echo "::error::prepare script not found: $source_script"; exit 1; }
    docker cp "$source_script" "$CONTAINER:$script_path"
  else
    script_path="$prefix/$script"
  fi
  output_path=$(docker exec "$CONTAINER" realpath -m "$prefix/$output")
  docker exec "$CONTAINER" test -f "$script_path" || {
    echo "::error::prepare script not found in container: $formula -> $script_path"
    exit 1
  }
  if ! docker exec "$CONTAINER" test -f "$output_path"; then
    echo "== preparing $formula runtime for the side-load package =="
    docker exec "$CONTAINER" /usr/bin/sh "$script_path" "$global_prefix" "$temp_path" "$output_path"
  fi
  docker exec "$CONTAINER" test -f "$output_path" || {
    echo "::error::prepared runtime was not created: $formula -> $output_path"
    exit 1
  }
done < "$WORK/prepare.tsv"

# The weak-sandbox/ACL variant is a module.json overlay produced by the
# formula (share/<formula>/module-acl.json). Resolve it in the container and
# let the host packager apply it while staging.
OVERLAY=$(python3 -c 'import json,sys; o=json.load(open(sys.argv[1])).get("module_overlay"); print(o if isinstance(o, str) else (o or {}).get("path", ""))' "$SPEC")
OVERLAY_FORMULA=$(python3 -c 'import json,sys; o=json.load(open(sys.argv[1])).get("module_overlay"); print((o or {}).get("formula", "") if isinstance(o, dict) else "")' "$SPEC")
OVERLAY_HOST=""
if [ -n "$OVERLAY" ]; then
  OVERLAY_PREFIX=$(cbrew "--prefix ${OVERLAY_FORMULA:-$FORMULA}")
  OVERLAY_IN_CONTAINER="$OVERLAY_PREFIX/$OVERLAY"
  if ! docker exec "$CONTAINER" test -f "$OVERLAY_IN_CONTAINER"; then
    echo "::error::module overlay not found in container: $OVERLAY_IN_CONTAINER"
    exit 1
  fi
  docker cp "$CONTAINER:$OVERLAY_IN_CONTAINER" "$WORK/module-overlay.json"
  OVERLAY_HOST="$GITHUB_WORKSPACE/$WORK/module-overlay.json"
fi

echo "== staging $FORMULA from $HAP_IN_CONTAINER =="
docker cp "$CONTAINER:$HAP_IN_CONTAINER" "$WORK/base.hap"

# Resolve each CLI inside the container (brew --prefix), copy it to the host,
# and rewrite the spec so the host packager sees only absolute paths.
jq -r '.cli[]? | [(.formula // ""), .path, .name, ((.needed // []) | join(","))] | join("\u001f")' "$SPEC" > "$WORK/clis.tsv"
: > "$WORK/cli-map.tsv"
while IFS=$'\x1f' read -r formula path name needed; do
  [ -n "$name" ] || continue
  if [ -n "$formula" ]; then
    prefix=$(cbrew "--prefix $formula")
    src="$prefix/$path"
    if ! docker exec "$CONTAINER" test -f "$src"; then
      echo "::error::CLI not found in container: $formula -> $src"
      exit 1
    fi
    src=$(docker exec "$CONTAINER" realpath "$src")
    docker cp "$CONTAINER:$src" "$WORK/cli/$name"
    host_path="$GITHUB_WORKSPACE/$WORK/cli/$name"
  else
    host_path="$GITHUB_WORKSPACE/Resources/$FORMULA/$path"
    [ -f "$host_path" ] || { echo "::error::CLI not found: $host_path"; exit 1; }
  fi
  validate_elf "$host_path" "CLI $path" "$name" "$needed" 0
  printf '%s\t%s\t%s\n' "$formula" "$path" "$host_path" >> "$WORK/cli-map.tsv"
done < "$WORK/clis.tsv"

# Shared libraries are small; resolve and copy them the same way as CLIs.
mkdir -p "$WORK/lib"
jq -r '.libs[]? | [(.formula // ""), .path, .name, ((.needed // []) | join(","))] | join("\u001f")' "$SPEC" > "$WORK/libs.tsv"
: > "$WORK/lib-map.tsv"
while IFS=$'\x1f' read -r formula path name needed; do
  [ -n "$name" ] || continue
  if [ -n "$formula" ]; then
    prefix=$(cbrew "--prefix $formula")
    src="$prefix/$path"
    if ! docker exec "$CONTAINER" test -f "$src"; then
      echo "::error::shared library not found in container: $formula -> $src"
      exit 1
    fi
    src=$(docker exec "$CONTAINER" realpath "$src")
    docker cp "$CONTAINER:$src" "$WORK/lib/$name"
    host_path="$GITHUB_WORKSPACE/$WORK/lib/$name"
  else
    host_path="$GITHUB_WORKSPACE/Resources/$FORMULA/$path"
    [ -f "$host_path" ] || { echo "::error::shared library not found: $host_path"; exit 1; }
  fi
  local_soname=0
  [[ "$name" == *.so.* ]] && local_soname=1
  validate_elf "$host_path" "Shared library $path" "$name" "$needed" "$local_soname"
  printf '%s\t%s\t%s\n' "$formula" "$path" "$host_path" >> "$WORK/lib-map.tsv"
done < "$WORK/libs.tsv"

# Trees can be large (a desktop app may embed a whole CLI runtime), but the
# packer runs on the runner host, so copy each formula-provided tree out of
# the container first. Local (formula-less) trees stay relative to the spec.
tree_index=0
: > "$WORK/tree-map.tsv"
while IFS=$'\t' read -r formula path; do
  [ -n "$path" ] || continue
  [ -n "$formula" ] || continue
  prefix=$(cbrew "--prefix $formula")
  src="$prefix/$path"
  if ! docker exec "$CONTAINER" test -d "$src"; then
    echo "::error::tree not found in container: $formula -> $src"
    exit 1
  fi
  dest="$WORK/tree/$tree_index"
  mkdir -p "$dest"
  echo "== copying tree $formula:$path =="
  docker cp "$CONTAINER:$src/." "$dest"
  printf '%s\t%s\t%s\n' "$formula" "$path" "$GITHUB_WORKSPACE/$dest" >> "$WORK/tree-map.tsv"
  tree_index=$((tree_index + 1))
done < <(jq -r '.trees[]? | [.formula // "", .path] | @tsv' "$SPEC")

python3 - "$SPEC" "$WORK/cli-map.tsv" "$WORK/lib-map.tsv" "$WORK/tree-map.tsv" \
  "$WORK/host-spec.json" "$OVERLAY_HOST" <<'PY'
import json
import os
import sys

spec = json.load(open(sys.argv[1]))


def resolved_map(path):
    table = {}
    for line in open(path):
        formula, rel, host_path = line.rstrip("\n").split("\t")
        table[(formula, rel)] = host_path
    return table


cli_map = resolved_map(sys.argv[2])
lib_map = resolved_map(sys.argv[3])
tree_map = resolved_map(sys.argv[4])
for cli in spec.get("cli", []):
    cli["path"] = cli_map[(cli.get("formula", ""), cli["path"])]
    cli.pop("formula", None)
for lib in spec.get("libs", []):
    lib["path"] = lib_map[(lib.get("formula", ""), lib["path"])]
    lib.pop("formula", None)
for tree in spec.get("trees", []):
    key = (tree.get("formula", ""), tree["path"])
    if key in tree_map:
        tree["path"] = tree_map[key]
        tree.pop("formula", None)
spec_dir = os.path.dirname(os.path.abspath(sys.argv[1]))
for item in spec.get("app_files", []):
    item["source"] = os.path.join(spec_dir, item["source"])
overlay = sys.argv[6]
if overlay:
    spec["module_overlay"] = overlay
else:
    spec.pop("module_overlay", None)
with open(sys.argv[5], "w") as out:
    json.dump(spec, out, indent=1)
PY

PACKAGER="$GITHUB_WORKSPACE/.github/scripts/pack_app.py"
python3 -I "$PACKAGER" --hap "$WORK/base.hap" --spec "$WORK/host-spec.json" \
  --out-dir "$WORK/stage" ${VERSION_CODE:+--version-code "$VERSION_CODE"} \
  | tee "$WORK/stage/report.json"
UNSIGNED=$(jq -r .unsigned_hap "$WORK/stage/report.json")
[ -f "$UNSIGNED" ] || { echo "::error::staging produced no unsigned HAP"; exit 1; }

SIGN_ENTRY=""
if [ -n "${APP_SIGN_MATERIAL_JSON:-}" ]; then
  SIGN_ENTRY=$(python3 -I - "$FORMULA" <<'PY'
import base64
import gzip
import json
import os
import sys
import zlib

raw = os.environ["APP_SIGN_MATERIAL_JSON"]
try:
    payload = gzip.decompress(base64.b64decode("".join(raw.split()), validate=True))
except (ValueError, OSError, EOFError, zlib.error):
    payload = raw

try:
    entries = json.loads(payload)
except ValueError:
    sys.exit("::error::APP_SIGN_MATERIAL_JSON must be valid JSON or gzip+base64 JSON")
if not isinstance(entries, dict):
    sys.exit("::error::APP_SIGN_MATERIAL_JSON must contain a JSON object keyed by formula name")

entry = entries.get(sys.argv[1])
if entry is not None and entry is not False:
    print(json.dumps(entry, separators=(",", ":")))
PY
  )
fi
if [ -z "$SIGN_ENTRY" ] && [ -n "${APP_SIGN_KEYSTORE_B64:-}" ]; then
  SIGN_ENTRY=$(jq -cn \
    --arg keystore_b64 "$APP_SIGN_KEYSTORE_B64" \
    --arg keystore_password "${APP_SIGN_KEYSTORE_PASSWORD:-}" \
    --arg key_alias "${APP_SIGN_KEY_ALIAS:-}" \
    --arg key_password "${APP_SIGN_KEY_PASSWORD:-}" \
    --arg cert_b64 "${APP_SIGN_CERT_B64:-}" \
    --arg profile_b64 "${APP_SIGN_PROFILE_B64:-}" \
    --arg sign_alg "${APP_SIGN_SIGN_ALG:-}" \
    '{keystore_b64:$keystore_b64, keystore_password:$keystore_password, key_alias:$key_alias,
      key_password:$key_password, cert_b64:$cert_b64, profile_b64:$profile_b64, sign_alg:$sign_alg}')
fi

if [ -z "$SIGN_ENTRY" ] || [ "$SIGN_ENTRY" = "null" ]; then
  echo "::notice::no signing material for $FORMULA; publishing the unsigned embedded HAP only (not installable)"
  cp "$UNSIGNED" "$OUT/"
  jq 'del(.signed_hap)' "$WORK/stage/report.json" > "$OUT/report.json"
  {
    echo "packaged=true"
    echo "signed=false"
    echo "unsigned_hap=$(basename "$UNSIGNED")"
  } >> "$GITHUB_OUTPUT"
  exit 0
fi

material() { printf '%s' "$SIGN_ENTRY" | jq -r --arg k "$1" '.[$k] // empty'; }
KEYSTORE_B64=$(material keystore_b64)
KEYSTORE_PASSWORD=$(material keystore_password)
KEY_ALIAS=$(material key_alias)
KEY_PASSWORD=$(material key_password)
CERT_B64=$(material cert_b64)
PROFILE_B64=$(material profile_b64)
ALG=$(material sign_alg)
ALG=${ALG:-SHA256withECDSA}
KEY_PASSWORD=${KEY_PASSWORD:-$KEYSTORE_PASSWORD}
echo "::add-mask::$KEYSTORE_PASSWORD"
echo "::add-mask::$KEY_PASSWORD"
for pair in "keystore_b64:$KEYSTORE_B64" "keystore_password:$KEYSTORE_PASSWORD" \
            "key_alias:$KEY_ALIAS" "cert_b64:$CERT_B64" "profile_b64:$PROFILE_B64"; do
  if [ -z "${pair#*:}" ]; then
    echo "::error::signing material for $FORMULA is missing ${pair%%:*}"
    exit 1
  fi
done

# The Java implementation of hap-sign-tool from the OpenHarmony hapsigner
# project is platform-neutral; pin both the commit URL and the jar digest.
SIGNER_JAR_URL="https://raw.githubusercontent.com/openharmony/developtools_hapsigner/24ef0c843d94f68d16975cac42e377f31def48c6/dist/hap-sign-tool.jar"
SIGNER_JAR_SHA256="9cee965bb292080a0d29fb48450091f5dcc9d010bb18da39175f581ffed7c4f4"
mkdir -p "$WORK/sign"
SIGNER_JAR="$WORK/sign/hap-sign-tool.jar"
if [ ! -f "$SIGNER_JAR" ]; then
  curl --fail --silent --show-error --location --retry 3 \
    --output "$SIGNER_JAR" "$SIGNER_JAR_URL"
fi
ACTUAL_SHA256=$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())' "$SIGNER_JAR")
if [ "$ACTUAL_SHA256" != "$SIGNER_JAR_SHA256" ]; then
  echo "::error::hap-sign-tool.jar SHA-256 mismatch: $ACTUAL_SHA256"
  exit 1
fi

printf '%s' "$KEYSTORE_B64" | base64 -d > "$WORK/sign/keystore.p12"
printf '%s' "$CERT_B64" | base64 -d > "$WORK/sign/app.cer"
printf '%s' "$PROFILE_B64" | base64 -d > "$WORK/sign/profile.p7b"
chmod 600 "$WORK/sign"/*

# bottle-build.yml installs a JRE with actions/setup-java before this step
# whenever the formula has an app-package spec.
if ! command -v java >/dev/null; then
  echo "::error::java not found; actions/setup-java is required for embedded HAP signing"
  exit 1
fi

echo "== signing with the Java hap-sign-tool =="
SIGN_INPUT="$UNSIGNED"
if jq -e '.sideload_permissions | type == "array"' "$WORK/host-spec.json" >/dev/null; then
  echo "== preparing the DeveloperID HAP with the configured permission set =="
  SIGN_INPUT="$WORK/sign/sideload-unsigned.hap"
  python3 -I - "$UNSIGNED" "$SIGN_INPUT" "$WORK/host-spec.json" <<'PY'
import json
import sys
from zipfile import ZipFile

source, destination, spec_path = sys.argv[1:]
spec = json.load(open(spec_path, encoding="utf-8"))
permission_names = spec["sideload_permissions"]
if not permission_names or not all(isinstance(name, str) for name in permission_names):
    raise SystemExit("sideload_permissions must be a non-empty array of names")
allowed = set(permission_names)
with ZipFile(source) as original, ZipFile(destination, "w", allowZip64=True) as output:
    for entry in original.infolist():
        data = original.read(entry.filename)
        if entry.filename == "module.json":
            module = json.loads(data)
            module["module"]["requestPermissions"] = [
                permission for permission in module["module"].get("requestPermissions", [])
                if permission["name"] in allowed
            ]
            actual = {permission["name"] for permission in module["module"]["requestPermissions"]}
            if actual != allowed:
                raise SystemExit(f"sideload permissions differ from the configured set: {sorted(actual)}")
            data = json.dumps(module, separators=(",", ":")).encode()
        output.writestr(entry, data)
PY
fi
java -jar "$SIGNER_JAR" sign-app -mode localSign -compatibleVersion 26 -signCode 1 \
  -keyAlias "$KEY_ALIAS" -keyPwd "$KEY_PASSWORD" -keystorePwd "$KEYSTORE_PASSWORD" \
  -appCertFile "$WORK/sign/app.cer" -profileFile "$WORK/sign/profile.p7b" \
  -keystoreFile "$WORK/sign/keystore.p12" -signAlg "$ALG" \
  -inFile "$SIGN_INPUT" -outFile "$WORK/signed.hap"
java -jar "$SIGNER_JAR" verify-app -inFile "$WORK/signed.hap" \
  -outCertChain "$WORK/sign/verify-chain.cer" -outProfile "$WORK/sign/verify-profile.p7b"

python3 -I "$PACKAGER" --hap "$WORK/signed.hap" --spec "$WORK/host-spec.json" \
  --out-dir "$WORK/final" --wrap-only | tee "$WORK/final/report.json"
SIGNED=$(jq -r .signed_hap "$WORK/final/report.json")
APP=$(jq -r .app "$WORK/final/report.json")
[ -f "$SIGNED" ] && [ -f "$APP" ] || { echo "::error::signing produced no HAP/.app"; exit 1; }

echo "== signing the outer .app for the system installer =="
OUTER_APP="$WORK/sign/$(basename "$APP")"
java -jar "$SIGNER_JAR" sign-app -mode localSign -compatibleVersion 26 -signCode 0 \
  -keyAlias "$KEY_ALIAS" -keyPwd "$KEY_PASSWORD" -keystorePwd "$KEYSTORE_PASSWORD" \
  -appCertFile "$WORK/sign/app.cer" -profileFile "$WORK/sign/profile.p7b" \
  -keystoreFile "$WORK/sign/keystore.p12" -signAlg "$ALG" \
  -inFile "$APP" -outFile "$OUTER_APP"
java -jar "$SIGNER_JAR" verify-app -inFile "$OUTER_APP" \
  -outCertChain "$WORK/sign/verify-app-chain.cer" -outProfile "$WORK/sign/verify-app-profile.p7b"
APP_SHA256=$(sha256sum "$OUTER_APP" | cut -d ' ' -f 1)

cp "$UNSIGNED" "$OUTER_APP" "$OUT/"
jq -s --arg app_sha256 "$APP_SHA256" '(.[0] | del(.signed_hap)) + {signed_sha256: .[1].signed_sha256,
                                   app: .[1].app, app_sha256: $app_sha256,
                                   manifest: .[1].manifest}' \
  "$WORK/stage/report.json" "$WORK/final/report.json" > "$OUT/report.json"
{
  echo "packaged=true"
  echo "signed=true"
  echo "unsigned_hap=$(basename "$UNSIGNED")"
  echo "app=$(basename "$APP")"
} >> "$GITHUB_OUTPUT"
echo "::notice::embedded deliverables: $(basename "$UNSIGNED"), $(basename "$APP")"
