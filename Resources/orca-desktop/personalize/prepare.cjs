#!/usr/bin/env node
"use strict";

// The shell starts the host `orca serve` runtime on a loopback port. The port,
// the runtime path and the host profile are machine-specific, so they are
// written next to the shell at install time.
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("orca prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const absolute = (label, value) => {
  if (typeof value !== "string" || !path.isAbsolute(value)) {
    throw new Error(`orca prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute("home", request.host.home);
const prefix = absolute("prefix", request.host.prefix);
const orca = path.join(prefix, "bin", "orca");
if (!fs.existsSync(orca)) throw new Error(`orca prepare: missing host runtime ${orca}`);

const probe = (script, args) => spawnSync(process.execPath, ["-e", script, ...args], { stdio: "ignore" }).status === 0;
const free = (port) => probe(
  "const net=require('net');const s=net.createServer();" +
  "s.once('error',()=>process.exit(1));" +
  "s.listen(Number(process.argv[1]),'127.0.0.1',()=>s.close(()=>process.exit(0)))",
  [String(port)],
);
const answers = (port) => probe(
  "const http=require('http');" +
  "const r=http.get({host:'127.0.0.1',port:Number(process.argv[1]),path:'/web-index.html',timeout:1500}," +
  "res=>{res.resume();process.exit(res.statusCode===200?0:1)});" +
  "r.on('timeout',()=>{r.destroy();process.exit(1)});r.on('error',()=>process.exit(1))",
  [String(port)],
);

// Keep the previous port when it is still usable (a live runtime the shell can
// attach to, or a free port). Otherwise take the next free one near 6768.
const hostConfigFile = path.join(home, ".config", "orca-app", "config.json");
let previous = 0;
try {
  const stored = JSON.parse(fs.readFileSync(hostConfigFile, "utf8"));
  if (Number.isInteger(stored.port) && stored.port > 0 && stored.port <= 65535) previous = stored.port;
} catch {}
let port = 0;
for (const candidate of [previous, ...Array.from({ length: 50 }, (_, offset) => 6768 + offset)]) {
  if (candidate > 0 && candidate <= 65535 && (answers(candidate) || free(candidate))) {
    port = candidate;
    break;
  }
}
if (port === 0) throw new Error("orca prepare: no free loopback port near 6768");

const appDir = path.join(request.output_tree, "resources", "resfile", "resources", "app");
fs.mkdirSync(appDir, { recursive: true });
const host = { home, path: request.host.path || "" };
for (const [key, value] of [
  ["xdgConfig", request.host.xdg_config],
  ["xdgData", request.host.xdg_data],
  ["xdgState", request.host.xdg_state],
]) {
  if (typeof value === "string" && path.isAbsolute(value)) host[key] = value;
}
fs.writeFileSync(path.join(appDir, "config.json"),
  JSON.stringify({ port, orca, host, tray: true }) + "\n");
