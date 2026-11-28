# ChatDock

ChatDock imports the desktop components from a user-provided OpenAI ChatGPT Linux ARM64 Debian package and opens them on HarmonyOS PC. The supported download and SHA-256 are listed in `vendor.json`. ChatDock stores imported files locally and uses its own Electron profile and `CODEX_HOME`.

```sh
brew install social4hyq/core/chatdock-desktop
ohos-app install chatdock-desktop --start
```

Select the `.deb` in ChatDock. After the import finishes, exit and reopen ChatDock to launch the desktop app. If startup stops before the desktop window is ready, the next launch opens the importer so you can retry or replace the import.

The formula builds an unsigned HAP from the Electron-OHOS template and ChatDock sources. Deployment through `ohos-app` uses the ACL variant so the app can read the selected package and run the Harmonybrew Codex CLI. ChatDock uses `com.social4hyq.codeximportlab` to keep compatibility with earlier local builds.
