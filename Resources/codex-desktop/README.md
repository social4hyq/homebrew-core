# ChatGPT Desktop

Install the shell with `ohos-app install codex-desktop`. On first launch, download the official Linux ARM64 Debian package linked in the importer and select it in the file picker. The importer checks the package against `app/vendor.json` and stores the desktop components in private app storage. Reopen the app to launch ChatGPT. An interrupted startup returns to the importer, where you can retry.

After upgrading from a release that bundled the desktop payload, import the package once. The bundle ID, desktop data directory, host Codex profile, and tray integration are retained.
