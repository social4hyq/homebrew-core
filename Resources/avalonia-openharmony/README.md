# Pinned graphics assets for the Avalonia OpenHarmony build

`build_counter.py` only accepts the validated API 26 `arm64-v8a` graphics set. Recreate it with:

```sh
git clone --filter=blob:none https://gitcode.com/OpenHarmonyPCDeveloper/ohos_net-opensource.git /tmp/ohos-net
python3 -I fetch_prebuilt.py --git-dir /tmp/ohos-net --destination /tmp/prebuilt
python3 -I prepare_graphics.py \
  --checkout checkout --sdk /path/to/ohos-clt/sdk/default/openharmony/native \
  --downloads /path/to/nupkg-cache --extractions /tmp/extractions \
  --prebuilt /tmp/prebuilt --destination /tmp/owned-graphics
```

`runtime-libs/` ships the eight font libraries from `prebuilt/native/arm64-v8a` at revision
`9114affc54e9d7d94246708b841ec7f037119ea6`. They are vendored because GitCode's web `raw`
endpoints return an HTML page for these files and its blob endpoint rejects the CI runner.
`fetch_prebuilt.py` recreates the directory from a partial clone with `git cat-file` when the
pinned OpenHarmony runtime moves.

`prepare_graphics.py` checks every source hash against `checkout/scripts/graphics-packages.lock.json`,
rewrites the musl dependency in `.dynstr`, verifies the dependency closure, and writes
`graphics-manifest.json`. `build_counter.py` rejects a manifest whose SHA-256 is not
`553f8b14590cfacb40624fb9604f6e6828ca751f3b13cc6f6c3630261b120502`.

`checkout/scripts` holds the pinning metadata copied from the same revision: the package lock file and
the SDK notice files for the bundled libraries.
