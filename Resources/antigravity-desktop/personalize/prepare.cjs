#!/usr/bin/env node
"use strict";

// Write the device-specific host config next to the shell entry. The engine is
// installed in the keg at a stable opt/ path, so upgrades keep working.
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
const engine = path.join(request.host.prefix, "opt", "antigravity-desktop",
  "libexec", "engine", "language-server.bin");
fs.writeFileSync(path.join(appDir, "antigravity-host-config.json"),
  JSON.stringify({ home: request.host.home, engine }));
