#!/usr/bin/env node
"use strict";

// The HAP shell spawns the host Claude Code launcher with the host profile.
// The keg path and the host home belong to the installing machine, so they are
// written next to the shell instead of being baked into the bottle.
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("claude prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const absolute = (label, value) => {
  if (typeof value !== "string" || !path.isAbsolute(value)) {
    throw new Error(`claude prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute("home", request.host.home);
const prefix = absolute("prefix", request.host.prefix);

const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });

// Prefer a user-imported CLI under ~/.local/share/claude-code-desktop/bin/claude;
// fall back to an existing host installation if present, otherwise keep the
// local import target so the runtime importer can prompt the user to provide
// an official Linux ARM64 CLI binary.
const importedCli = path.join(home, ".local", "share", "claude-code-desktop", "bin", "claude");
const candidates = [
  importedCli,
  path.join(prefix, "opt", "claude-code.latest", "bin", "claude"),
  path.join(prefix, "opt", "claude-code", "bin", "claude"),
];
const launcher = candidates.find((candidate) => fs.existsSync(candidate)) || importedCli;

const xdg = {};
for (const [key, value] of [
  ["config", request.host.xdg_config],
  ["data", request.host.xdg_data],
  ["state", request.host.xdg_state],
]) {
  // /data paths belong to another HAP's private sandbox, not this installation.
  if (typeof value === "string" && path.isAbsolute(value) && !value.startsWith("/data/")) {
    xdg[key] = value;
  }
}

const config = {
  home,
  brewPrefix: prefix,
  claude: launcher,
  claudeConfigDir: path.join(home, ".claude"),
  path: `${prefix}/bin:${prefix}/sbin:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`,
  xdg,
  preflightCli: true,
};
fs.writeFileSync(path.join(appDir, "claude-host-config.json"), JSON.stringify(config) + "\n");
