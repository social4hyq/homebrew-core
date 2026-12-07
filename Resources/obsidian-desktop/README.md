# Hybrora A3

Hybrora A3 is an independent third-party compatibility shell. It is not an official Obsidian product and is not sponsored or endorsed by Obsidian.

Install with `ohos-app install obsidian-desktop`. Download the official Obsidian `.asar.gz` linked in the importer, select it, then reopen Hybrora A3. The importer verifies the archive against `app/vendor.json` and starts the imported app from private storage on subsequent launches.

The prototype bundle ID is `com.social4hyq.hybrora.a3`; the previous `com.social4hyq.obsidiandesktop` installation is treated as a separate legacy app. Migration is user-guided: Hybrora A3 does not read, overwrite, or delete the legacy sandbox. Re-import the official package, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.

Both bundles register the `obsidian://` callback while they coexist. If the system asks which app should open the callback, choose **Hybrora A3**. Uninstall the legacy bundle after migration to remove the chooser.
