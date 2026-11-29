# Gravity Dock

Get the official Antigravity Hub archive from the URL in `support/vendor.json`. Import the archive before installing the app:

```sh
gravity-dock-import '/path/to/Antigravity.tar.gz'
ohos-app install gravity-dock-desktop --start
```

The import command verifies SHA-256, prepares and signs the language server locally, and stores it in Gravity Dock's host data directory. The HAP starts the imported server using an independent bundle ID and profile directory.
