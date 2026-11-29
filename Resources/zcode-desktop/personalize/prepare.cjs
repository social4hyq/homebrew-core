#!/usr/bin/env node
"use strict";

// The shell runs `<launcher> serve` on the host and polls the same port. Write
// the launcher, port and host environment at install time; also keep a copy of
// the port/workspace for the host launcher itself.
const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("zcode prepare: missing --request\n");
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

const port = crypto.randomInt(40000, 60000);
const workspace = request.host.home;
const launcher = path.join(request.host.prefix, "opt", "zcode-desktop", "libexec", "zcode-serve");
fs.writeFileSync(path.join(appDir, "config.json"), JSON.stringify({
  port,
  workspace,
  launcher,
  host,
}) + "\n");

const stateDir = path.join(request.host.home, ".config", "zcode-desktop");
fs.mkdirSync(stateDir, { recursive: true });
fs.writeFileSync(path.join(stateDir, "serve.json"), JSON.stringify({ port, workspace }) + "\n");
