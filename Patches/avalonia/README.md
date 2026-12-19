# Avalonia OpenHarmony patches

Base: [Avalonia 12.2.2](https://github.com/AvaloniaUI/Avalonia/releases/tag/12.2.2).
The formula stages the MIT-licensed [Avalonia.OpenHarmony adapter](https://github.com/maxinglo/Avalonia.OpenHarmony)
at revision `d8eeca6cce85a717cd9a5b771ae937cad5b7bd12` before applying the patches.
Its managed backend, ArkTS host, native bridge, Counter sample and licenses are
copied from the pinned archive into the official Avalonia source tree.

To replay manually, start with a clean Avalonia checkout and an extracted
adapter archive. From the Avalonia checkout:

```sh
adapter=/path/to/extracted/Avalonia.OpenHarmony
mkdir -p src/OpenHarmony samples/OpenHarmony
cp -R "$adapter"/src/Avalonia.OpenHarmony{,.ArkTS,.Native} src/OpenHarmony/
cp -R "$adapter/samples/Counter" samples/OpenHarmony/
cp "$adapter/LICENSE" src/OpenHarmony/LICENSE.Avalonia.OpenHarmony
cp "$adapter/scripts/counter-licenses/MicroCom-LICENSE.txt" src/OpenHarmony/LICENSE.MicroCom
for patch_file in /path/to/homebrew-core/Patches/avalonia/ohos/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

- `0001` adapts managed platform project references and Avalonia API changes.
- `0002` adapts the ArkTS host to the selected SDK interfaces.
- `0003` adjusts the Counter sample project and HAP configuration.
- `0004` adds the ARM64 NativeAOT and unsigned HAP build entry point.

The adapter's license and the MicroCom license are preserved. The graphics
binaries and signing materials live outside the series.

For an upstream update, replay the series onto the next official tag and build the Counter HAP from that tree. The build checks that the pinned native graphics assets match upstream's managed SkiaSharp and HarfBuzzSharp versions. Device acceptance covers the first frame, clicking **Add one**, window resize and minimize/restore, and committing Chinese text through the system IME.
