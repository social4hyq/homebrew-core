# Snow Shot desktop patches

Base: [snow-shot 1.7.9](https://github.com/mg-chao/snow-shot/releases/tag/v1.7.9_snow-shot),
the tarball pinned by `Formula/s/snow-shot-desktop.rb`.

| Directory | Source tree |
| --- | --- |
| `ohos/` | snow-shot itself |
| `ocr/` | `simd-paddle-ocr-rs` commit `3a9d9215c132d5a9f9a0232e7f8fec659e7dd5a3`, staged by the `snow-shot-ocr-rs` resource |

Apply `ohos/` in filename order:

```sh
for patch_file in /path/to/homebrew-core/Patches/snow-shot-desktop/ohos/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

Each patch changes one file; the name is the target path with `/` replaced by
`_`. Names without a `z` prefix are the base port. The prefixed groups are
feature layers, ordered by the number of `z`s because later layers also touch
files changed by earlier ones:

| Layer | Features |
| --- | --- |
| `zz_` | avoid custom cursors, clipboard pin cache, pinned-window OHOS type |
| `zzz_` | recording user-file export, scroll translation, shortcut first-use |
| `zzzz_` | scrolling overlay, smart selection |
| `zzzzz_` | tray-on-startup, tray residency |

The `ocr/src_runtime.rs.patch` is applied to the separate OCR resource, not to
`snow-shot`.

For an upstream update, replay the base patches and then each layer onto the next
tag and rebuild the HAP. Device acceptance covers capture, scrolling capture,
OCR, recording export, the tray menu and restart residency.
