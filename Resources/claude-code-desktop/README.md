# Hybrora for CC

Hybrora for CC is an independent third-party compatibility shell. It is not an official Claude Desktop product and is not sponsored or endorsed by Anthropic.

Install the shell with `ohos-app install claude-code-desktop`. On first launch, download the official Linux ARM64 Debian package linked in the importer and select it in the file picker. The importer checks the package against `app/vendor.json`, applies the local OpenHarmony compatibility patch, and stores the desktop components in the app's private directory. Reopen the app to run the imported Claude Desktop. An interrupted startup returns to the importer, where you can retry.

The shell runs the Harmonybrew Claude Code CLI while keeping Electron cookies and application state in its private directory. The prototype bundle ID is `com.social4hyq.hybrora.cc`; the previous `com.social4hyq.claudecode` installation is treated as a separate legacy app.

Migration is user-guided. Hybrora for CC does not read, overwrite, or delete the legacy sandbox. Re-import the official package, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.

Google sign-in from claude.ai opens Google Identity Services in a popup. The shell keeps that popup inside the app (instead of handing it to the system browser) so its `window.opener` result can finish the session, and admits only the popup's Google/Claude navigation through the session request gate.
