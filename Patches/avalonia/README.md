# Avalonia OpenHarmony patches

Base: [Avalonia 12.2.1](https://github.com/AvaloniaUI/Avalonia/releases/tag/12.2.1), commit `f82550b9cd828c89a362de308cf57e433b6f147f`.

Apply the patches to a clean official Avalonia checkout in filename order:

```sh
git checkout --detach f82550b9cd828c89a362de308cf57e433b6f147f
git submodule update --init --recursive
for patch_file in /path/to/homebrew-core/Patches/avalonia/ohos/*.patch; do
  git apply --check "$patch_file" && git apply "$patch_file" || exit 1
done
```

- `0001` adds the managed backend. Its Avalonia dependencies are source project references.
- `0002` adds the ArkUI XComponent host and C++ N-API bridge.
- `0003` adds a Counter fixture for rendering, window lifecycle and system IME checks.
- `0004` adds the .NET 12 ARM64 NativeAOT and unsigned HAP build entry point. See `src/OpenHarmony/README.md` after applying the patches.

The adapter and Counter derive from the MIT-licensed `maxinglo/Avalonia.OpenHarmony` revision `d8eeca6cce85a717cd9a5b771ae937cad5b7bd12`. The patches include its copyright and license. The graphics binaries and signing materials live outside the series.

The series targets the 12.2.1 interfaces. Compared with the 12.1.6 baseline the original adapter used, it adapts to `ITopLevelImpl.Paint` taking `PaintOptions`, `IPlatformRenderInterface.CreateStreamGeometryBuilder` replacing `CreateStreamGeometry`, and the binding `Start`/`Stop` lifecycle becoming internal (called through `UnsafeAccessor`).

For an upstream update, replay the series onto the next official tag and build the Counter HAP from that tree. The build checks that the pinned native graphics assets match upstream's managed SkiaSharp and HarfBuzzSharp versions. Device acceptance covers the first frame, clicking **Add one**, window resize and minimize/restore, and committing Chinese text through the system IME.
