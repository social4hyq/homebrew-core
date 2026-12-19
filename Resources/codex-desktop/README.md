# Hybrora GPT

Hybrora GPT is an independent third-party compatibility shell. It is not an official ChatGPT Desktop product and is not sponsored or endorsed by OpenAI.

It imports desktop components from a user-provided OpenAI ChatGPT Linux ARM64 Debian package and runs them on HarmonyOS PC. The supported download and SHA-256 are listed in `vendor.json`. Imported files and the Electron profile stay in the app's private storage.

```sh
brew install social4hyq/core/codex-desktop
# The user-facing alias:
brew install social4hyq/core/chatgpt-desktop
ohos-app install codex-desktop --start
```

Select the `.deb` in Hybrora GPT. After the import finishes, exit and reopen Hybrora GPT to run the imported desktop app. If startup stops before the desktop window is ready, the next launch opens the importer so you can retry or replace the import.

The formula embeds the Codex CLI, Node runtime, native libraries and node-pty into the HAP, so the installed app does not depend on a Homebrew Codex CLI or Node installation on the device. Deployment through `ohos-app` uses the ACL variant so the app can read the selected package. The prototype bundle ID is `com.social4hyq.hybrora.gpt`; the previous `com.social4hyq.chatgpt` installation is treated as a separate legacy app.

Migration is user-guided. Hybrora GPT does not read, overwrite, or delete the legacy sandbox. Re-import the official package, verify the new app, and uninstall the legacy app manually only after confirming that anything you need has been preserved.
