#!/usr/bin/env node
"use strict";

// The HAP cannot spawn `hc connect`, so it reaches herdr-core through
// herdr-bridge on the host. The bridge runs `hc connect`, which starts the
// core on demand, the same thing the desktop app does directly. Write the
// token both sides use, start the host bridge, and keep it started from zsh.
const crypto = require("node:crypto");
const fs = require("node:fs");
const net = require("node:net");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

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
const bridgeCli = path.join(prefix, "bin", "herdr-bridge");
const harborBin = path.join(prefix, "bin", "harbor");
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
  throw new Error("herdr prepare: no free loopback port near " + start);
}

function stopOldBridges() {
  if (fs.existsSync(harborBin)) {
    // Older bottles started the bridge inside Harbor. It would own 8765 and
    // keep the app on a sandboxed core; stop it before the host bridge starts.
    for (const args of [["stop", "herdr-desktop"], ["reload"]]) {
      try {
        spawnSync(harborBin, args, { stdio: "ignore", timeout: 30000 });
      } catch {}
    }
  }
  const ps = spawnSync("ps", ["-ef"], { encoding: "utf8" });
  for (const line of (ps.stdout || "").split("\n")) {
    if (!line.includes("herdr-bridge.py")) continue;
    const pid = Number(line.trim().split(/\s+/)[1]);
    if (!Number.isInteger(pid) || pid <= 0 || pid === process.pid) continue;
    try {
      process.kill(pid, "SIGTERM");
    } catch {}
  }
}

function startHostBridge() {
  if (!fs.existsSync(bridgeCli)) {
    throw new Error(`herdr prepare: missing ${bridgeCli}`);
  }
  const result = spawnSync(bridgeCli, ["start"], {
    env: { ...process.env, HOME: home },
    encoding: "utf8",
    timeout: 30000,
  });
  if (result.status !== 0) {
    throw new Error(
      "herdr prepare: host bridge did not start: " +
        ((result.stderr || result.stdout || "").trim() || `exit ${result.status}`)
    );
  }
}

function ensureZshrcHook() {
  const zshrc = path.join(home, ".zshrc");
  const marker = "# >>> herdr-desktop host bridge >>>";
  let text = "";
  try {
    text = fs.readFileSync(zshrc, "utf8");
  } catch {}
  if (text.includes(marker)) {
    return;
  }
  fs.appendFileSync(
    zshrc,
    [
      "",
      marker,
      `if [ -x "${bridgeCli}" ]; then`,
      `  "${bridgeCli}" start >/dev/null 2>&1`,
      "fi",
      "# <<< herdr-desktop host bridge <<<",
      "",
    ].join("\n")
  );
}

(async () => {
  let config = readConfig();
  if (!config) {
    config = { port: await freePort(8765), token: crypto.randomBytes(32).toString("hex") };
    writeConfig(config);
  } else {
    writeConfig(config);
  }
  stopOldBridges();
  startHostBridge();
  ensureZshrcHook();

  const raw = path.join(request.output_tree, "resources", "rawfile");
  fs.mkdirSync(raw, { recursive: true });
  fs.writeFileSync(
    path.join(raw, "bridge.conf"),
    `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`,
    { mode: 0o600 }
  );
  fs.writeFileSync(path.join(raw, "host-home"), `${home}\n`);
})().catch((error) => {
  process.stderr.write(`herdr prepare: ${error.message}\n`);
  process.exit(1);
});
