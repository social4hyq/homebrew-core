"use strict";

// Shared ~/.config/magpie-app/{web.json,web-key} protocol for `magpie web` and magpie-desktop.
const { randomBytes } = require("node:crypto");
const fs = require("node:fs");
const { join } = require("node:path");

const KEY = /^[A-Za-z0-9._~-]{16,128}$/;
const DEFAULT_PORT = 3431;
const configDir = (home) => join(home, ".config", "magpie-app");
const targetFile = (home) => join(configDir(home), "web.json");
const keyFile = (home) => join(configDir(home), "web-key");
const validPort = (value) => {
  const port = Number(value);
  return Number.isInteger(port) && port >= 1 && port <= 65535 ? port : 0;
};

function readTarget(home, fileSystem = fs) {
  if (typeof home !== "string" || !home) return;
  try {
    const data = JSON.parse(fileSystem.readFileSync(targetFile(home), "utf8"));
    const key = fileSystem.readFileSync(keyFile(home), "utf8").trim();
    const port = data && validPort(data.port);
    if (port && KEY.test(key)) return { url: new URL(`http://127.0.0.1:${port}/?k=${encodeURIComponent(key)}`) };
  } catch {}
}

function preferredPort(home, fileSystem = fs) {
  try {
    return validPort(JSON.parse(fileSystem.readFileSync(targetFile(home), "utf8")).port) || DEFAULT_PORT;
  } catch { return DEFAULT_PORT; }
}

function saveKey(home, key, fileSystem = fs) {
  const dir = configDir(home), file = keyFile(home);
  fileSystem.mkdirSync(dir, { recursive: true, mode: 0o700 });
  fileSystem.chmodSync?.(dir, 0o700);
  fileSystem.writeFileSync(file, key + "\n", { mode: 0o600 });
  fileSystem.chmodSync?.(file, 0o600);
}

function ensureKey(home, fileSystem = fs) {
  try {
    const key = fileSystem.readFileSync(keyFile(home), "utf8").trim();
    if (KEY.test(key)) return key;
  } catch {}
  const key = randomBytes(32).toString("hex");
  saveKey(home, key, fileSystem);
  return key;
}

const register = (home, port, pid, fileSystem = fs) =>
  fileSystem.writeFileSync(targetFile(home), JSON.stringify({ version: 1, port, pid }) + "\n", { mode: 0o600 });

function unregister(home, pid, fileSystem = fs) {
  try {
    if (JSON.parse(fileSystem.readFileSync(targetFile(home), "utf8")).pid === pid) fileSystem.unlinkSync(targetFile(home));
  } catch {}
}

async function probe(target, { timeoutMs = 2000 } = {}) {
  try {
    const res = await fetch(target.url, { redirect: "manual", signal: AbortSignal.timeout(timeoutMs) });
    res.body?.cancel();
    return res.status === 303 || res.status === 200;
  } catch { return false; }
}

module.exports = { DEFAULT_PORT, ensureKey, keyFile, preferredPort, probe, readTarget, register, saveKey, targetFile, unregister };
