# ChatGPT Desktop

ChatGPT Desktop imports the desktop components from a user-provided OpenAI ChatGPT Linux ARM64 Debian package and opens them on HarmonyOS PC. The supported download and SHA-256 are listed in `vendor.json`. Imported files and the Electron profile stay in the app's private storage.

```sh
brew install social4hyq/core/codex-desktop
# The user-facing alias:
brew install social4hyq/core/chatgpt-desktop
ohos-app install codex-desktop --start
```

Select the `.deb` in ChatGPT. After the import finishes, exit and reopen ChatGPT to launch the desktop app. If startup stops before the desktop window is ready, the next launch opens the importer so you can retry or replace the import.

The formula builds an unsigned HAP from the Electron-OHOS template and the importer sources. Deployment through `ohos-app` uses the ACL variant so the app can read the selected package and run the Harmonybrew Codex CLI. The application keeps the established `com.social4hyq.chatgpt` bundle ID.
