#!/usr/bin/env node
"use strict";

// The HAP shell spawns the host Codex CLI and the host Node terminal helper.
// Those paths belong to the installing machine, so they are written next to the
// shell instead of being baked into the bottle.
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("codex prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const absolute = (label, value) => {
  if (typeof value !== "string" || !path.isAbsolute(value)) {
    throw new Error(`codex prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute("home", request.host.home);
const prefix = absolute("prefix", request.host.prefix);

const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });

const hostPath = `${prefix}/bin:${prefix}/sbin:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`;
const codexHome = path.join(home, ".codex");
const config = {
  home,
  codexCli: path.join(prefix, "opt", "codex", "bin", "codex"),
  codexHome,
  path: hostPath,
  nodeCli: path.join(prefix, "opt", "node", "bin", "node"),
  pythonCli: path.join(prefix, "opt", "python@3.15", "bin", "python3.15"),
  nodePtyDir: path.join(prefix, "opt", "codex-desktop", "libexec", "node_modules", "node-pty"),
};
fs.writeFileSync(path.join(appDir, "chatgpt-host-config.json"), JSON.stringify(config) + "\n");

// Proxy variables for the CLI, the cloud connection and terminals. The HAP
// does not inherit the user's shell, so keep a copy under the host home.
const envFile = path.join(home, ".config", "codex-app", "env.json");
if (!fs.existsSync(envFile)) {
  const env = {};
  for (const name of ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "NO_PROXY", "no_proxy"]) {
    if (typeof process.env[name] === "string" && process.env[name].length > 0) env[name] = process.env[name];
  }
  if (Object.keys(env).length > 0) {
    fs.mkdirSync(path.dirname(envFile), { recursive: true });
    fs.writeFileSync(envFile, JSON.stringify(env, null, 1) + "\n", { flag: "wx", mode: 0o600 });
  }
}

// The app creates <root>/<date>/<chat> under ~/Documents, which the HAP cannot
// write to; point its default workspace at a folder it can reach.
const root = path.join(home, ".cache", "codex-app", "Documents", "Codex");
fs.mkdirSync(root, { recursive: true });
fs.mkdirSync(codexHome, { recursive: true });
const configFile = path.join(codexHome, "config.toml");
const entry = `projectlessWorkspaceRoot = "${root}"\n`;
let lines = fs.existsSync(configFile) ? fs.readFileSync(configFile, "utf8").split(/(?<=\n)/) : [];
if (lines.length > 0 && !fs.existsSync(configFile + ".pre-owl")) {
  fs.copyFileSync(configFile, configFile + ".pre-owl");
}
const out = [];
let inDesktop = false;
let written = false;
for (const line of lines) {
  const trimmed = line.trim();
  if (trimmed.startsWith("[")) {
    inDesktop = trimmed === "[desktop]";
    out.push(line);
    if (inDesktop && !written) { out.push(entry); written = true; }
    continue;
  }
  if (inDesktop && trimmed.startsWith("projectlessWorkspaceRoot")) continue;
  out.push(line);
}
if (!written) {
  if (out.length > 0 && !out[out.length - 1].endsWith("\n")) out[out.length - 1] += "\n";
  out.push("\n[desktop]\n", entry);
}
fs.writeFileSync(configFile + ".owl-tmp", out.join(""));
fs.renameSync(configFile + ".owl-tmp", configFile);
