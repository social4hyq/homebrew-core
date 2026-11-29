# Antigravity Desktop

Get the official Antigravity Hub archive from the URL in `support/vendor.json`. Import the archive before installing the app:

```sh
antigravity-desktop-import '/path/to/Antigravity.tar.gz'
ohos-app install antigravity-desktop --start
```

The import command verifies SHA-256, prepares and signs the language server locally, and stores it in Antigravity Desktop's host data directory. The HAP starts the imported server using the established Antigravity bundle ID and a separate profile directory. Importing does not sign or reinstall the HAP.
