# Claude Code desktop patches

Base: [electron-ohos 40.0.1.20261028.2](https://gitcode.com/CPF-Electron/Electron/releases/tag/v40.0.1),
the Electron HAP shell pinned by `Formula/c/claude-code-desktop.rb`.

The series adds a process-local queue for `claude://` launch URIs so deep links
reach the renderer, and stops logging want payloads that can contain
authentication links. Apply the patches to `libelectron/ohos_hap` from the
electron-ohos archive in filename order:

```sh
cd libelectron/ohos_hap
for patch_file in /path/to/homebrew-core/Patches/claude-code-desktop/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

Each patch changes one file; the name is the target path with `/` replaced by `_`.
`web_engine_src_main_ets_utils_ClaudeLaunchQueue.ets.patch` adds the queue; the
other four wire it into the ability, launch helper and JS binding.

For an upstream update, replay the series onto the next electron-ohos tag and
rebuild the HAP. Device acceptance covers launching `claude://` links while the
app runs, starting the app from a link, and signing in through the browser.
