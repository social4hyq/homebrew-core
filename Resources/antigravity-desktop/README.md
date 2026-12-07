# Hybrora A4

Hybrora A4 is an independent third-party compatibility shell. It is not an official Antigravity product and is not sponsored or endorsed by Google.

Get the official Antigravity Hub archive from the URL in `support/vendor.json`. Import the archive before installing the app:

```sh
antigravity-desktop-import '/path/to/Antigravity.tar.gz'
ohos-app install antigravity-desktop --start
```

The import command verifies SHA-256, prepares and signs the language server locally, and stores it in Hybrora A4's host data directory. The HAP starts the imported server using the independent `com.social4hyq.hybrora.a4` bundle ID and a separate profile directory. Importing does not sign or reinstall the HAP.

The previous `com.social4hyq.antigravity` installation is treated as a separate legacy app. Migration is user-guided: Hybrora A4 does not read, overwrite, or delete the legacy sandbox. Re-import the official archive, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.

Both bundles register the `antigravity://` OAuth callback while they coexist. If the system asks which app should open the callback, choose **Hybrora A4**. Uninstall the legacy bundle after migration to remove the chooser.
