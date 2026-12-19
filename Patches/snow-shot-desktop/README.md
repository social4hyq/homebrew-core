# Snow Shot desktop patches

The application patches target the [Snow Shot 1.9.0 release][release] pinned in
`Formula/s/snow-shot-desktop.rb`. `ohos/` contains one patch for each changed
source file. Each filename is the target path with `/` replaced by `_`, and
every patch starts with one `OHOS:` description line. A file belongs to exactly
one patch, so the patches are independent of filename order. New OHOS platform
source files are maintained directly under
`Resources/snow-shot-desktop/platform-source/`; the formula stages them at
their original paths after the patches apply and refuses upstream collisions.

`Patches/snow-shot-desktop/snow-shot-ocr-rs/src_runtime.rs.patch` targets the
`simd-paddle-ocr-rs` commit `3a9d9215c132d5a9f9a0232e7f8fec659e7dd5a3`
staged by the formula's `snow-shot-ocr-rs` resource. The formula applies it only
on OHOS.

For a release update, regenerate one patch per changed source file against the
corresponding clean release. Verify every patch with `patch -p1 --fuzz=0`, then
compare the replayed source tree byte-for-byte with the tested tree. Build and
test the formula before checking static capture, scrolling capture, OCR,
recording export, tray actions, and restart behavior on the device.

[release]: https://github.com/mg-chao/snow-shot/releases/tag/v1.9.0_snow-shot
