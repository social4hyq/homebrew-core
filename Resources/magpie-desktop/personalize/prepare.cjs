#!/usr/bin/env node
"use strict";

// The Magpie shell starts the host `magpie` binary and passes it the user's
// environment. Both are device-specific, so they are written at install time.
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("magpie prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });

const host = { HOME: request.host.home, PATH: request.host.path };
for (const [key, value] of [
  ["XDG_CONFIG_HOME", request.host.xdg_config],
  ["XDG_DATA_HOME", request.host.xdg_data],
  ["XDG_STATE_HOME", request.host.xdg_state],
]) {
  if (value) host[key] = value;
}

// The basic variant has no weak-sandbox ACL, so it cannot spawn the host CLI.
// It asks the user for a key from an existing `magpie web` instead.
const backend = request.variant === "basic" ? false : path.join(request.host.prefix, "bin", "magpie");
fs.writeFileSync(path.join(appDir, "config.json"), JSON.stringify({ backend, host }) + "\n");
