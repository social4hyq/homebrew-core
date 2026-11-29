# Gravity IDE Dock

Gravity IDE Dock has its own bundle ID and desktop data directory. Install and open the shell with:

```sh
ohos-app install gravity-ide-dock-desktop --start
```

Select the official Antigravity IDE archive in the importer and reopen the app when import finishes. The importer checks SHA-256 and prepares the IDE in private app storage. The shell's native addons are included in the HAP at build time. Importing a package uses the installed shell and its existing signature.
