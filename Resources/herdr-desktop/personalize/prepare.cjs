#!/usr/bin/env node
"use strict";

// The HAP cannot start the host's `hc`, so it reaches herdr-core through
// herdr-bridge on the host. The bridge listens on loopback and only accepts the
// token baked into the HAP as rawfile/bridge.conf. Write both sides at install
// time and start the bridge.
const crypto = require("node:crypto");
const fs = require("node:fs");
const net = require("node:net");
const path = require("node:path");
const { spawn, spawnSync } = require("node:child_process");

const index = process.argv.indexOf("--request");
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write("herdr prepare: missing --request\n");
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], "utf8"));
const absolute = (label, value) => {
  if (typeof value !== "string" || !path.isAbsolute(value)) {
    throw new Error(`herdr prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute("home", request.host.home);
const prefix = absolute("prefix", request.host.prefix);
const python = path.join(prefix, "opt", "python@3.15", "bin", "python3");
const hc = path.join(prefix, "opt", "herdr-core", "bin", "hc");
const bridge = path.join(prefix, "opt", "herdr-desktop", "libexec", "herdr-bridge.py");
const configDir = path.join(home, ".config", "herdr-app");
const configPath = path.join(configDir, "bridge.conf");

function readConfig() {
  try {
    const values = {};
    for (const line of fs.readFileSync(configPath, "utf8").split("\n")) {
      const text = line.trim();
      if (!text || text.startsWith("#") || !text.includes("=")) continue;
      const [key, ...rest] = text.split("=");
      values[key.trim()] = rest.join("=").trim();
    }
    const match = /^127\.0\.0\.1:(\d+)$/.exec(values.addr || "");
    const port = match ? Number(match[1]) : 0;
    const token = values.token || "";
    if (!port || port > 65535 || !/^[0-9a-f]{32,}$/i.test(token)) return null;
    return { port, token };
  } catch {
    return null;
  }
}

function writeConfig(config) {
  fs.mkdirSync(configDir, { recursive: true });
  const text = `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`;
  fs.writeFileSync(configPath, text, { mode: 0o600 });
}

function bindablePort(port) {
  return new Promise((resolve) => {
    const server = net.createServer();
    server.once("error", () => resolve(false));
    server.listen(port, "127.0.0.1", () => server.close(() => resolve(true)));
  });
}

async function freePort(start) {
  for (let port = start; port <= Math.min(start + 49, 65535); port += 1) {
    if (await bindablePort(port)) return port;
  }
  throw new Error(`herdr prepare: no free loopback port near ${start}`);
}

const socketCandidates = () => [
  process.env.TMPDIR,
  path.join(home, ".cache"),
  "/data/storage/el2/base/cache",
  "/data/storage/el2/base/files",
  "/tmp",
];

function socketBindable(dir) {
  return new Promise((resolve) => {
    if (!dir) return resolve(false);
    try {
      fs.mkdirSync(dir, { recursive: true });
    } catch {
      return resolve(false);
    }
    const file = path.join(dir, `.herdr-sock-${process.pid}-${crypto.randomBytes(4).toString("hex")}`);
    const server = net.createServer();
    server.once("error", () => resolve(false));
    server.listen(file, () => server.close(() => {
      try { fs.unlinkSync(file); } catch {}
      resolve(true);
    }));
  });
}

async function socketTmpdir() {
  for (const dir of socketCandidates()) {
    if (await socketBindable(dir)) return dir;
  }
  throw new Error("herdr prepare: no directory that can hold a UNIX socket");
}

function bridgeHealthy(config, tmpdir) {
  const result = spawnSync(python, [bridge, "--check", "--config", configPath], {
    env: { ...process.env, HOME: home, HC_BIN: hc, TMPDIR: tmpdir },
    stdio: "ignore",
    timeout: 5000,
  });
  return result.status === 0;
}

function startBridge(tmpdir) {
  const child = spawn(python, [bridge, "--config", configPath], {
    detached: true,
    stdio: "ignore",
    env: { ...process.env, HOME: home, HC_BIN: hc, TMPDIR: tmpdir },
  });
  try {
    fs.writeFileSync(path.join(configDir, "bridge.pid"), `${child.pid}\n`, { mode: 0o600 });
  } catch {}
  child.unref();
}

function sleep(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

(async () => {
  const tmpdir = await socketTmpdir();
  let config = readConfig();
  if (!config) {
    config = { port: await freePort(8765), token: crypto.randomBytes(32).toString("hex") };
    writeConfig(config);
  }

  if (!bridgeHealthy(config, tmpdir)) {
    startBridge(tmpdir);
    let healthy = false;
    for (let attempt = 0; attempt < 50 && !healthy; attempt += 1) {
      sleep(100);
      healthy = bridgeHealthy(config, tmpdir);
    }
    if (!healthy && !(await bindablePort(config.port))) {
      // The port is held by a bridge with a different token: pick a new one.
      config = { port: await freePort(config.port + 1), token: crypto.randomBytes(32).toString("hex") };
      writeConfig(config);
      startBridge(tmpdir);
      healthy = false;
      for (let attempt = 0; attempt < 50 && !healthy; attempt += 1) {
        sleep(100);
        healthy = bridgeHealthy(config, tmpdir);
      }
    }
    if (!healthy) {
      process.stderr.write("herdr prepare: bridge did not become healthy; run `herdr-bridge start` after install\n");
    }
  }

  const raw = path.join(request.output_tree, "resources", "rawfile");
  fs.mkdirSync(raw, { recursive: true });
  fs.writeFileSync(path.join(raw, "bridge.conf"),
    `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`, { mode: 0o600 });
})().catch((error) => {
  process.stderr.write(`herdr prepare: ${error.message}\n`);
  process.exit(1);
});
