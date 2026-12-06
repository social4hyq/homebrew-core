# Patch conventions

Patch files live under `Patches/<formula>/`. The formula is responsible for
staging the source, selecting the patch files and applying them in filename
order.

## Small, cohesive changes

Use a numbered series with a meaningful suffix:

```
Patches/<formula>/0001-ohos-<change>.patch
Patches/<formula>/0002-ohos-<change>.patch
```

Use this when the changes are small and form one feature series, such as
`Patches/avalonia/ohos/` or `Patches/herdr-core/`. The series README records the
base version or commit, the application order and the replay steps.

## Changes across many files

Use one patch per target file, named after its path with `/` replaced by `_`:

```
Patches/snow-shot-desktop/ohos/snow_image_CMakeLists.txt.patch
Patches/zcode/package.json.patch
```

This is the layout used by the large Snow Shot and Zcode series. It keeps each
change traceable and lets an upstream rebase replay or drop individual files.
When several feature layers touch the same file, prefix the later layers with
`zz`, `zzz`, ... so filename order applies them after the base patches; the
series README explains each layer.

## Formula-side application

Apply a directory with the same pattern as the other large series:

```ruby
patch_root = Pathname(__dir__).parent.parent

Dir[(patch_root/"Patches/<formula>/ohos/*.patch").to_s].each do |path|
  patch do
    file Pathname(path).relative_path_from(patch_root).to_s
  end
end
```

Use `cp`/`cp_r` when reading files under `Patches/` or `Resources/` from the tap
checkout: CI mounts the tap read-only.

## Patch headers and READMEs

New and reorganized patches start with either a blank line or a single
`OHOS: ...` line, not a prose paragraph. Existing prose headers are left alone
until the patch is touched for another reason.

Every multi-patch series has a `README.md` next to its patches recording the
base version, the source tree each subdirectory applies to, the application
order and how to replay it. `remove-unused-patches` only deletes `*.patch` and
`*.diff` files, so READMEs are never removed by the weekly audit.
