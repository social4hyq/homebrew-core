# Claude Code

Install the shell with `ohos-app install claude-code-desktop`. On first launch, download the official Linux ARM64 Debian package linked in the importer and select it in the file picker. The importer checks the package against `app/vendor.json`, applies the local OpenHarmony compatibility patch, and stores the desktop components in the app's private directory. Reopen the app to launch Claude Desktop. An interrupted startup returns to the importer, where you can retry.

Claude Code keeps the established desktop bundle, application data and Claude Code profile. It runs the Harmonybrew Claude Code CLI.
