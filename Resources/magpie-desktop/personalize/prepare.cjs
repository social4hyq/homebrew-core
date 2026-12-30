#!/usr/bin/env node
"use strict";

// The HAP already bundles `magpie.bin`, so the ACL variant runs it embedded and
// never depends on a host Homebrew `magpie`. The basic variant asks the user
// for a key from an existing `magpie web` instead.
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

const config = request.variant === "basic" ? { backend: false, host } : { embedded: true };
fs.writeFileSync(path.join(appDir, "config.json"), JSON.stringify(config) + "\n");
