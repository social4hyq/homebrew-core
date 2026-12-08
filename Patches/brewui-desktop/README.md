# BrewUI desktop patches

Base: [brewo-app 0.3.9](https://github.com/social4hyq/brewo-app/releases/tag/v0.3.9),
the tarball pinned by `Formula/b/brewui-desktop.rb`.

The series rebrands the displayed app as BrewUI, then replaces the Harbor HAP
IPC client with the terminal-owned `brewui-host` service and `brew-services`.
The upstream tarball still names the bridge `scripts/brewo-host.py`; the
installed command, service, token and logs are `brewui-host`. Apply the patches
to a clean checkout in filename order:

```sh
for patch_file in /path/to/homebrew-core/Patches/brewui-desktop/ohos/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

Each patch changes one file; the name is the target path with `/` replaced by `_`.
`entry_src_main_ets_data_HarborIpc.ets.patch` deletes the old IPC client.

For an upstream update, replay the series onto the next tag and rebuild the HAP.
Device acceptance covers the BrewUI launcher label and window title, the
Services page listing and starting/stopping a service, and `brew-services start brewui-desktop`
bringing up `brewui-host.log`.
