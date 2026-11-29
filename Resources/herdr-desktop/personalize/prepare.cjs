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
const harborBin = path.join(prefix, "bin", "harbor");
const serviceWrapper = path.join(prefix, "opt", "herdr-desktop", "libexec", "herdr-bridge-service");
const sharedDir = "/data/storage/el2/base/cache/herdr-app-harbor";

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
  // The app runs as another uid in the file_manager group: it must be able to
  // read the token and write the live config, and new files must stay in that
  // group so the host can keep editing them.
  try {
    fs.chmodSync(configDir, 0o2775);
  } catch {}
  const text = `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`;
  fs.writeFileSync(configPath, text, { mode: 0o660 });
  try {
    fs.chmodSync(configPath, 0o660);
  } catch {}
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

function ensureSharedDirs() {
  // Harbor runs as its own uid; give it a socket directory it can reach. The
  // dedicated session keeps the app's core separate from a terminal's default
  // `hc` core, so both can coexist.
  for (const [dir, mode] of [["/data/storage/el2/base", 0o711],
                             ["/data/storage/el2/base/cache", 0o711],
                             [sharedDir, 0o777]]) {
    try {
      fs.mkdirSync(dir, { recursive: true });
      fs.chmodSync(dir, mode);
    } catch {}
  }
}

function stopDirectBridges() {
  const ps = spawnSync("ps", ["-ef"], { encoding: "utf8" });
  for (const line of (ps.stdout || "").split("\n")) {
    if (!line.includes("herdr-bridge.py")) continue;
    const pid = Number(line.trim().split(/\s+/)[1]);
    if (!Number.isInteger(pid) || pid <= 0 || pid === process.pid) continue;
    try { process.kill(pid, "SIGTERM"); } catch {}
  }
}

function startHarborBridge() {
  if (!fs.existsSync(serviceWrapper) || !fs.existsSync(harborBin)) return false;
  ensureSharedDirs();
  stopDirectBridges();
  for (const args of [["discover"], ["reload"], ["stop", "herdr-desktop"]]) {
    try { spawnSync(harborBin, args, { stdio: "ignore", timeout: 30000 }); } catch {}
  }
  try {
    const started = spawnSync(harborBin, ["start", "herdr-desktop"], { encoding: "utf8", timeout: 30000 });
    if (started.status !== 0) return false;
  } catch {
    return false;
  }
  return true;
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

// Herdr's core runs in the Harbor sandbox, which cannot see /data/hdc. Put a
// wrapper before the real hdc in the core's PATH; the host-side helper runs
// the real command and returns its output.
function ensureHdcWrapper() {
  const dir = path.join(configDir, "bin");
  const wrapper = path.join(dir, "hdc");
  const target = path.join(prefix, "opt", "herdr-desktop", "libexec", "herdr-hdc");
  fs.mkdirSync(dir, { recursive: true });
  try {
    fs.chmodSync(dir, 0o2775);
  } catch {}
  try {
    fs.unlinkSync(wrapper);
  } catch {}
  try {
    fs.symlinkSync(target, wrapper);
  } catch (error) {
    process.stderr.write(`herdr prepare: cannot link ${wrapper}: ${error.message}\n`);
  }
}

// The helper must run in the host user's shell, not in the HAP sandbox. Start
// it from zsh at login; `--ensure` is a no-op when it is already healthy.
function ensureZshrcHook() {
  const zshrc = path.join(home, ".zshrc");
  const marker = "# >>> herdr-desktop hdc proxy >>>";
  let text = "";
  try {
    text = fs.readFileSync(zshrc, "utf8");
  } catch {}
  if (text.includes(marker)) {
    return;
  }
  const block = [
    "",
    marker,
    `export PATH="${home}/.config/herdr-app/bin:$PATH"`,
    `if [ -x "${prefix}/opt/herdr-desktop/bin/herdr-hdc-proxyd" ]; then`,
    `  "${prefix}/opt/herdr-desktop/bin/herdr-hdc-proxyd" --ensure >/dev/null 2>&1 &`,
    "fi",
    "# <<< herdr-desktop hdc proxy <<<",
    "",
  ].join("\n");
  fs.appendFileSync(zshrc, block);
}

(async () => {
  const tmpdir = await socketTmpdir();
  let config = readConfig();
  if (!config) {
    config = { port: await freePort(8765), token: crypto.randomBytes(32).toString("hex") };
    writeConfig(config);
  }
  ensureHdcWrapper();
  ensureZshrcHook();

  // Keep the Harbor unit current even when an older bridge is already running;
  // it is what starts the bridge at the next login.
  if (fs.existsSync(serviceWrapper) && fs.existsSync(harborBin)) {
    ensureSharedDirs();
    // The formula's `service do` already wrote the unit into the keg; make
    // Harbor pick it up after an upgrade.
    spawnSync(harborBin, ["reload"], { stdio: "ignore", timeout: 30000 });
  }

  let healthy = bridgeHealthy(config, tmpdir);
  if (!healthy && startHarborBridge()) {
    for (let attempt = 0; attempt < 50 && !healthy; attempt += 1) {
      sleep(100);
      healthy = bridgeHealthy(config, tmpdir);
    }
  }
  if (!healthy) {
    // Harbor is not running or could not start the unit: use the direct bridge.
    startBridge(tmpdir);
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
  fs.writeFileSync(path.join(raw, "host-home"), `${home}\n`);
})().catch((error) => {
  process.stderr.write(`herdr prepare: ${error.message}\n`);
  process.exit(1);
});
