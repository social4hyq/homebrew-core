#!/usr/bin/env node
"use strict";

// Write the device-specific host config next to the shell entry.
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("antigravity prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });
const pin = require('../support/vendor.json');
const engine = path.join(request.host.home, '.local/share/antigravity-desktop', `${pin.sha256}.bin`);
if (!fs.existsSync(engine)) throw new Error('Run antigravity-desktop-import with the official archive before installing');
// The official language server launches OAuth URLs with xdg-open. HarmonyOS PC
// has no xdg-open, so install a small shim into the host PATH that starts the
// system browser through `aa`.
const binDir = path.join(request.host.home, '.local/share/antigravity-desktop/bin');
fs.mkdirSync(binDir, { recursive: true, mode: 0o700 });
const opener = path.join(binDir, 'xdg-open');
fs.copyFileSync(path.join(__dirname, 'xdg-open'), opener);
fs.chmodSync(opener, 0o700);
const hostPath = `${binDir}:${process.env.PATH || '/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin'}`;
fs.writeFileSync(path.join(appDir, "antigravity-host-config.json"),
  JSON.stringify({ home: request.host.home, engine, path: hostPath }));
