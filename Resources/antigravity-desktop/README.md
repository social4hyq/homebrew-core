# Hybrora AGY

Hybrora AGY is an independent third-party compatibility shell. It is not an official Antigravity product and is not sponsored or endorsed by Google.

Install the app with `ohos-app install antigravity-desktop --start`. When launching a sideloaded Developer ID `.app`, allow full-disk file access in System Settings on first launch, then return to Hybrora AGY. On first launch, download the official Linux ARM64 `Antigravity.tar.gz` archive linked in the importer and select it in the file picker. The sideloaded app stores the imported desktop components and engine in its private data directory. If upgrading from a sideloaded build that stored the engine in your home directory, select the official archive again.

For a personalized HAP deployment, you can import ahead of time with:

```sh
antigravity-desktop-import '/path/to/Antigravity.tar.gz'
```

The import command verifies SHA-256, prepares and signs the language server locally, and stores it in Hybrora AGY's host data directory. The HAP carries patchelf, selfsign and the glibc runtime used to prepare and launch the imported server, so the installed app does not depend on Homebrew on the device. The HAP starts the imported server using the independent `com.social4hyq.hybrora.agy` bundle ID and a separate profile directory. Importing does not sign or reinstall the HAP.

The previous `com.social4hyq.antigravity` installation is treated as a separate legacy app. Migration is user-guided: Hybrora AGY does not read, overwrite, or delete the legacy sandbox. Re-import the official archive, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.
