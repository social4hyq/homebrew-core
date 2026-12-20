# Herdr desktop patches

Base: [herdr-app 0.1.21](https://github.com/herdrdev/herdr-app/releases/tag/v0.1.21), the
tarball pinned by `Formula/h/herdr-app-desktop.rb`.

Each directory applies to a different source tree staged by the formula:

| Directory | Source |
| --- | --- |
| `ghostty/` | ghostty commit `291fd050b9e9c293c8adb6a140742649b7e42d3a`, staged as `vendor/ghostty` |
| `openharmony-ability/` | `openharmony-ability` 1.0.0-beta.5 crate, staged as `vendor/openharmony-ability` |
| `gpui-ohos/` | `gpui-ohos` 0.0.1-beta.0 crate, staged as `vendor/gpui-ohos` |
| `openharmony-ability-plugin-clipboard/` | `openharmony-ability-plugin-clipboard` 1.0.0-beta.5 crate, staged as `vendor/openharmony-ability-plugin-clipboard` |
| `ohos/` | herdr-app itself |

Apply a directory to a clean checkout in filename order:

```sh
for patch_file in /path/to/homebrew-core/Patches/herdr-app-desktop/ohos/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

`zz_` patches must stay last: they extend files that earlier path-named patches also
touch, and the `zz_` prefix keeps them after their prerequisites in filename order.
The formula adds the generated `quickjs-jit/sys/src/bindings/aarch64-unknown-linux-ohos.rs`
binding itself; it is not part of this series.

The formula stages OHOS platform modules from
`Resources/herdr-app-desktop/platform-source/`. The upstream `src/main.rs`
is also the library entry used for the HAP.

The series targets the 0.1.21 interfaces. For an upstream update, replay it onto the next
tag and rebuild the HAP. Device acceptance covers startup, opening and closing tabs,
window resize, system IME input, audio and the host CLI control.
