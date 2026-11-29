# Claude Code Desktop

Install the shell with `ohos-app install claude-code-desktop`. On first launch, download the official Linux ARM64 Debian package linked in the importer and select it in the file picker. The importer checks the package against `app/vendor.json`, applies the local OpenHarmony compatibility patch, and stores the desktop components in the app's private directory. Reopen the app to launch Claude Desktop. An interrupted startup returns to the importer, where you can retry.

When upgrading from a release that bundled the desktop payload, import the package once after updating. The bundle ID and desktop data directory remain the same. The shell still runs the Harmonybrew Claude Code CLI with the host profile.
