# Hybrora OBN

Hybrora OBN is an independent third-party compatibility shell. It is not an official Obsidian product and is not sponsored or endorsed by Obsidian.

Install with `ohos-app install obsidian-desktop`. When launching a sideloaded Developer ID `.app`, allow full-disk file access in System Settings on first launch, then return to Hybrora OBN. Download the official Obsidian `.asar.gz` linked in the importer, select it, then reopen Hybrora OBN. The importer verifies the archive against `app/vendor.json` and starts the imported app from private storage on subsequent launches.

To use the CLI in a terminal, open Settings -> General and enable Command line interface. While Obsidian is running, the shell installs a self-contained `obsidian` client into `~/.local/bin` (already on the default terminal PATH, so no shell startup file edits are needed); turning the setting off removes it. You can also click Register in Obsidian's CLI setup dialog. Commands use the official protocol over a token-authenticated loopback bridge, for example `obsidian read file=Note` and `obsidian daily:append content="- [ ] Task"`.

The prototype bundle ID is `com.social4hyq.hybrora.obs`; the previous `com.social4hyq.hybrora.osd` and `com.social4hyq.obsidiandesktop` installations are treated as separate legacy apps. Migration is user-guided: Hybrora OBN does not read, overwrite, or delete the legacy sandbox. Re-import the official package, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.
