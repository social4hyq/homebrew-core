#!/usr/bin/env node
"use strict";

// The shell spawns `dsh web --port <n>` on the host. The binary path, port and
// environment are device-specific, so they are written at install time.
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("deepseek prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });

const host = { home: request.host.home, path: request.host.path };
for (const [key, value] of [
  ["xdgConfig", request.host.xdg_config],
  ["xdgData", request.host.xdg_data],
  ["xdgState", request.host.xdg_state],
]) {
  if (typeof value === "string") host[key] = value;
}

const config = {
  port: crypto.randomInt(40000, 60000),
  dsh: path.join(request.host.prefix, "bin", "dsh"),
  host,
};
fs.writeFileSync(path.join(appDir, "config.json"), JSON.stringify(config) + "\n");
