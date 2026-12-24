# Hybrora CC

Hybrora CC is an independent third-party compatibility shell. It is not an official Claude Desktop product and is not sponsored or endorsed by Anthropic.

Install the shell with `ohos-app install claude-code-desktop`. When launching a sideloaded Developer ID `.app`, allow full-disk file access in System Settings on first launch, then return to Hybrora CC. On first launch, download the official Linux ARM64 Debian package and Linux ARM64 Claude Code CLI linked in the importer and select them in the file picker. The importer checks the desktop package against `app/vendor.json`, signs the CLI locally, applies the OpenHarmony compatibility patch, and stores the sideloaded desktop components and CLI in the app’s private data directory. If upgrading from a sideloaded build that stored the CLI in your home directory, select the CLI package again. Reopen the app to run the imported Claude Desktop. An interrupted startup returns to the importer, where you can retry.

The shell runs the imported Linux ARM64 Claude Code CLI while keeping Electron cookies and application state in its private directory. The importer and CLI launcher use signing tools, the OpenHarmony compatibility preload library and JavaScript modules shipped inside the HAP, so the installed app does not depend on Homebrew on the device. The prototype bundle ID is `com.social4hyq.hybrora.cc`; the previous `com.social4hyq.claudecode` installation is treated as a separate legacy app.

Migration is user-guided. Hybrora CC does not read, overwrite, or delete the legacy sandbox. Re-import the official package, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.

Google sign-in from claude.ai opens Google Identity Services in a popup. The shell keeps that popup inside the app (instead of handing it to the system browser) so its `window.opener` result can finish the session, and admits only the popup's Google/Claude navigation through the session request gate.
