#!/usr/bin/env node
"use strict";

// ohos-device: the ONLY component that talks to devices (hdc/bm/aa) and the
// system sideload installer. Consumes L0 InstallRequest; emits NDJSON events
// (install-event.schema.json) with exactly one terminal install_result.
// It NEVER signs, downloads, assembles, reads app descriptors, or manages
// host services. A sideload backend is fail-closed until the official API is published.

const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

function emit(obj) { process.stdout.write(JSON.stringify(obj) + "\n"); }
function fail(code, message) {
  emit({ protocol_version: 1, type: "install_result", operation_id: "", backend: "unknown",
    state: "failed", error: { code, detail: message } });
  process.exit(1);
}
function usage() {
  process.stdout.write(`Usage:
  ohos-device backends list [--json]
  ohos-device list [--json]
  ohos-device reconnect [--json]
  ohos-device install --hap SIGNED [--device SEL] [--method hdc|sideload|auto] [--json]
  ohos-device install-status --operation-id ID [--json]
  ohos-device uninstall --bundle-id ID [--device SEL] [--purge] [--json]
  ohos-device start --bundle-id ID --module M --ability A [--device SEL]
  ohos-device stop --bundle-id ID [--device SEL]
  ohos-device status --bundle-id ID [--device SEL] [--json]
  ohos-device query --bundle-id ID [--device SEL] [--json]
  ohos-device permissions|logs --bundle-id ID [--device SEL] [--json]
`);
}

function parseArgs(args) {
  const o = { _: [] };
  for (let i = 0; i < args.length; i += 1) {
    const k = args[i];
    if (k === "--help" || k === "-h") { o.help = true; continue; }
    if (k === "--purge" || k === "--json") { o[k.slice(2)] = true; continue; }
    if (k.startsWith("--")) {
      const v = args[++i];
      if (!v) fail("ERR_INVALID_REQUEST", `missing value for ${k}`);
      o[k.slice(2).replaceAll("-", "_")] = v; // --bundle-id -> bundle_id
    } else o._.push(k);
  }
  return o;
}

function hdcBin() { return process.env.HDC || process.env.OHOS_DEVICE_HDC || "hdc"; }
function hdc(args) {
  const r = spawnSync(hdcBin(), args, { encoding: "utf8", timeout: 60000 });
  return { status: r.status, stdout: r.stdout || "", stderr: r.stderr || "" };
}

// The local emulator advertises its hdc listening port through the OHOS system
// property persist.hdc.port. When `hdc list targets` returns no devices, a TCP
// reconnect restores the local target. tconn is idempotent: an already-connected
// target returns "Target is connected, repeat operation". Only local-emulator
// targets (127.0.0.1:<port>) are touched; visible USB devices are unaffected.
function paramBin() { return process.env.OHOS_DEVICE_PARAM || "param"; }
function localHdcPort() {
  const r = spawnSync(paramBin(), ["get", "persist.hdc.port"], { encoding: "utf8", timeout: 10000 });
  if (r.status !== 0) return null;
  const m = /(?:^|\s)(\d{2,5})\b/.exec(r.stdout || "");
  return m ? m[1] : null;
}
function cmdReconnect(o) {
  const port = localHdcPort();
  if (!port) fail("ERR_BACKEND_UNAVAILABLE", "persist.hdc.port unavailable (not a local-emulator host?)");
  const target = `127.0.0.1:${port}`;
  const before = readTargets();
  const r = hdc(["tconn", target]);
  const text = `${r.stdout || ""}${r.stderr || ""}`;
  // tconn fails closed on a wrong address; treat non-zero as unavailable.
  if (r.status !== 0) fail("ERR_BACKEND_UNAVAILABLE", `hdc tconn ${target} failed: ${text.trim()}`);
  const after = readTargets();
  emit({ protocol_version: 1, command: "reconnect", target,
    already_connected: before.includes(target),
    connected: after.includes(target),
    devices: after });
}

function readTargets() {
  const r = hdc(["list", "targets"]);
  if (r.status !== 0) return [];
  return r.stdout.split("\n").map((x) => x.trim()).filter((x) => x && !/empty/i.test(x));
}
function targets() {
  const current = readTargets();
  if (current.length > 0) return current;

  // Recover the local emulator before callers conclude that no device exists.
  // Do not disturb a visible USB or TCP target; tconn only runs for an empty list.
  const port = localHdcPort();
  if (!port) return current;
  const target = `127.0.0.1:${port}`;
  const reconnect = hdc(["tconn", target]);
  if (reconnect.status !== 0) return current;
  return readTargets();
}
function pickDevice(sel) {
  const ts = targets();
  if (sel) {
    if (!ts.includes(sel)) fail("ERR_INVALID_REQUEST", `device not found: ${sel}`);
    return sel;
  }
  if (ts.length === 0) fail("ERR_BACKEND_UNAVAILABLE", "no device connected");
  if (ts.length > 1) fail("ERR_INVALID_REQUEST", "multiple devices; pass --device");
  return ts[0];
}

// ---- backends: capabilities ----
function backendCapabilities(backend) {
  if (backend === "hdc") {
    const devices = targets();
    return { backend: "hdc", available: devices.length > 0, targets: devices,
      features: ["bundle_verify", "certificate_verify", "permission_verify"] };
  }
  if (backend === "sideload") {
    // Official API not published yet → always unavailable, fail closed.
    return { backend: "sideload", available: false, targets: ["local"],
      features: ["interactive_confirmation"], unavailable_reason: "system sideload API not published" };
  }
  fail("ERR_INVALID_REQUEST", `unknown backend: ${backend}`);
}

function chooseMethod(requested) {
  if (requested === "hdc") {
    if (targets().length === 0) fail("ERR_BACKEND_UNAVAILABLE", "hdc backend unavailable");
    return "hdc";
  }
  if (requested === "sideload") {
    // fail closed before any signing/upload side effect
    fail("ERR_BACKEND_UNAVAILABLE", "sideload backend unavailable (system API not published)");
  }
  if (requested === "auto" || !requested) {
    // auto prefers sideload only if available AND compatible; current SDK: hdc.
    const sl = backendCapabilities("sideload");
    if (sl.available) return "sideload";
    if (targets().length > 0) return "hdc";
    fail("ERR_BACKEND_UNAVAILABLE", "no install backend available");
  }
  fail("ERR_INVALID_REQUEST", `invalid --method: ${requested}`);
}

function sha256File(p) { return crypto.createHash("sha256").update(fs.readFileSync(p)).digest("hex"); }

// ---- hdc backend: upload + bm install + post verification ----
function installHdc(req, dev) {
  const signed = path.resolve(req.hap_path);
  if (!fs.existsSync(signed) || !fs.statSync(signed).isFile()) fail("ERR_INVALID_REQUEST", `file not found: ${signed}`);
  if (sha256File(signed) !== req.hap_sha256) fail("ERR_INVALID_REQUEST", "signed HAP sha256 mismatch");

  const op = `hdc-${Date.now()}`;
  emit({ protocol_version: 1, type: "install_state", operation_id: op, backend: "hdc",
    device: dev, state: "installing", observed_at: new Date().toISOString() });

  const remote = `/data/local/tmp/${path.basename(signed)}`;
  const send = hdc(["-t", dev, "file", "send", signed, remote]);
  if (send.status !== 0) fail("ERR_INSTALL_FAILED", `hdc file send failed: ${send.stderr}`);

  const inst = hdc(["-t", dev, "shell", "bm", "install", "-p", remote]);
  // hdc exits 0 even when bm install rejects the bundle (grant-request
  // failures, bad signatures): the verdict is only in the output. Require the
  // success line and treat any `error:` diagnostic as a failure, so a rejected
  // install is never mistaken for one that replaced the previous bundle.
  const verdict = `${inst.stdout || ""}${inst.stderr || ""}`;
  if (inst.status !== 0 || !/install bundle successfully/.test(verdict) || /error:/i.test(verdict)) {
    fail("ERR_INSTALL_FAILED", `bm install failed: ${verdict.trim().split("\n").slice(-4).join(" | ")}`);
  }

  // post-install verification via bm dump — the authoritative success signal
  const bundle = req.expected?.bundle_id;
  const dump = hdc(["-t", dev, "shell", "bm", "dump", "-n", bundle]);
  const verification = { bundle_matched: null, version_matched: null,
    certificate_matched: null, permissions_matched: null, unsupported: [] };
  if (dump.status === 0 && dump.stdout.includes(bundle)) verification.bundle_matched = true;
  else verification.bundle_matched = false;
  if (req.expected?.version_code != null && dump.stdout.includes(String(req.expected.version_code))) {
    verification.version_matched = true;
  } else if (req.expected?.version_code != null) verification.version_matched = false;
  verification.certificate_matched = null; verification.unsupported.push("certificate_verify");
  verification.permissions_matched = null; verification.unsupported.push("permission_verify");

  const ok = verification.bundle_matched === true && (verification.version_matched !== false);
  emit({ protocol_version: 1, type: "install_result", operation_id: op, backend: "hdc",
    state: ok ? "installed" : "failed",
    bundle: { bundle_id: bundle, version_code: req.expected?.version_code },
    verification, error: ok ? null : { code: "ERR_POST_INSTALL_VERIFY_FAILED", detail: "post-install verification mismatch" } });
  if (!ok) process.exit(1);
}

// ---- sideload backend: fail-closed stub (no official API yet) ----
function installSideload() {
  fail("ERR_BACKEND_UNAVAILABLE", "sideload backend not implemented: system API not published");
}

function cmdInstall(o) {
  let req;
  if (o.request) {
    try { req = JSON.parse(fs.readFileSync(o.request, "utf8")); }
    catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse request: ${e.message}`); }
    if (req.protocol_version !== 1) fail("ERR_UNSUPPORTED_PROTOCOL", `protocol_version ${req.protocol_version}`);
  } else if (o.hap) {
    req = { protocol_version: 1, method: o.method || "auto", device: o.device || "local",
      hap_path: o.hap, hap_sha256: sha256File(path.resolve(o.hap)),
      expected: { bundle_id: o.bundle_id || "", version_code: o.version_code ? Number(o.version_code) : undefined },
      wait: true };
  } else fail("ERR_INVALID_REQUEST", "--request or --hap is required");

  // capability preflight happens BEFORE any install action; no cross-backend fallback once started
  const method = chooseMethod(req.method);
  const dev = method === "hdc" ? pickDevice(req.device || o.device) : "local";
  if (method === "sideload") return installSideload();
  return installHdc(req, dev);
}

function cmdUninstall(o) {
  if (!o.bundle_id) fail("ERR_INVALID_REQUEST", "--bundle-id is required");
  const dev = pickDevice(o.device);
  const args = ["-t", dev, "shell", "bm", "uninstall", "-n", o.bundle_id];
  if (!o.purge) args.push("-k"); // keep user data by default (zap semantics only with --purge)
  const r = hdc(args);
  if (/not found|does not exist|not installed/i.test(r.stdout)) {
    emit({ protocol_version: 1, type: "install_result", operation_id: "", backend: "hdc",
      state: "unknown", bundle: { bundle_id: o.bundle_id }, verification: {}, error: null });
    return; // idempotent
  }
  if (r.status !== 0 || !/success/i.test(r.stdout)) fail("ERR_INSTALL_FAILED", `bm uninstall: ${r.stdout}${r.stderr}`);
  emit({ protocol_version: 1, type: "install_result", operation_id: "", backend: "hdc",
    state: "installed", bundle: { bundle_id: o.bundle_id }, verification: {}, error: null });
}

// `ps -ef` echoes the checking command itself, whose arguments include the
// bundle id, so matching any field reports every app as running. Compare the
// process-name column only: field 8 in the device's `ps -ef` output (the
// compact form used by tests has no header columns, so use its last field).
function processRunning(stdout, bundle) {
  return (stdout || "").split("\n").some((line) => {
    const fields = line.trim().split(/\s+/).filter(Boolean);
    if (fields.length === 0) return false;
    const name = fields.length >= 8 ? fields[7] : fields[fields.length - 1];
    return name === bundle;
  });
}

// `bm dump -n` prints "<bundleName>:" followed by a pretty-printed JSON document
// whose version fields are top-level and whose bundle name lives in
// applicationInfo.bundleName. An unknown bundle prints
// "error: failed to get information ..." and STILL EXITS 0, so absence is
// detected from the payload, never from the exit status.
function parseBundleDump(raw) {
  const start = raw.indexOf("{");
  if (start < 0) return null;
  try { return JSON.parse(raw.slice(start)); } catch { return null; }
}

// Read-only bundle inspection: install state, on-device version and process
// state in one call. installed is true/false when the device answered
// unambiguously and null (with a non-zero exit) when it could not be
// determined — an unreachable device must never look like "not installed".
function cmdQuery(o) {
  if (!o.bundle_id) fail("ERR_INVALID_REQUEST", "--bundle-id is required");
  const dev = pickDevice(o.device);
  const r = hdc(["-t", dev, "shell", "bm", "dump", "-n", o.bundle_id]);
  const report = (installed, extra = {}) => {
    emit({ protocol_version: 1, command: "query", bundle_id: o.bundle_id,
      installed, version_name: null, version_code: null, running: null, ...extra });
  };
  const doc = parseBundleDump(r.stdout);
  if (!doc) {
    if (/failed to get information|not found|does not exist|not installed/i.test(r.stdout)) {
      report(false, { running: false }); // confirmed absent, so it cannot be running
      return;
    }
    report(null, { error: { code: "ERR_BACKEND_UNAVAILABLE",
      detail: `unrecognized bm dump output: ${(r.stdout + r.stderr).slice(0, 200)}` } });
    process.exit(1);
  }
  const name = (doc.applicationInfo || {}).bundleName || doc.bundleName || null;
  if (name !== o.bundle_id) {
    report(null, { error: { code: "ERR_BUNDLE_MISMATCH", detail: `bm dump reported bundle ${name}` } });
    process.exit(1);
  }
  const ps = hdc(["-t", dev, "shell", "ps", "-ef"]);
  report(true, {
    version_name: typeof doc.versionName === "string" ? doc.versionName : null,
    version_code: Number.isInteger(doc.versionCode) ? doc.versionCode : null,
    running: processRunning(ps.stdout, o.bundle_id),
  });
}

function cmdLifecycle(o, cmd) {
  if (!o.bundle_id) fail("ERR_INVALID_REQUEST", "--bundle-id is required");
  const dev = pickDevice(o.device);
  if (cmd === "start") {
    if (!o.module || !o.ability) fail("ERR_INVALID_REQUEST", "start needs --module and --ability");
    const r = hdc(["-t", dev, "shell", "aa", "start", "-a", o.ability, "-b", o.bundle_id, "-m", o.module]);
    if (r.status !== 0) fail("ERR_INSTALL_FAILED", `aa start failed: ${r.stderr}`);
    emit({ protocol_version: 1, command: "start", bundle_id: o.bundle_id, ok: true });
  } else if (cmd === "stop") {
    const r = hdc(["-t", dev, "shell", "aa", "force-stop", o.bundle_id]);
    if (r.status !== 0) fail("ERR_INSTALL_FAILED", `aa force-stop failed: ${r.stderr}`);
    emit({ protocol_version: 1, command: "stop", bundle_id: o.bundle_id, ok: true });
  } else if (cmd === "status") {
    const r = hdc(["-t", dev, "shell", "ps", "-ef"]);
    emit({ protocol_version: 1, command: "status", bundle_id: o.bundle_id,
      running: processRunning(r.stdout, o.bundle_id) });
  } else if (cmd === "permissions") {
    const r = hdc(["-t", dev, "shell", "bm", "dump", "-n", o.bundle_id]);
    emit({ protocol_version: 1, command: "permissions", bundle_id: o.bundle_id, raw: r.stdout.slice(0, 4000) });
  } else if (cmd === "logs") {
    const r = hdc(["-t", dev, "shell", "hilog", "-D", "01d00", "-T", o.bundle_id, "-n", "1"]);
    emit({ protocol_version: 1, command: "logs", bundle_id: o.bundle_id, raw: r.stdout.slice(0, 4000) });
  }
}

function cmdInstallStatus(o) {
  // No stable operation ID in hdc backend → declare unsupported; never fabricate a pending DB.
  fail("ERR_STATUS_QUERY_UNSUPPORTED", "install-status not supported by hdc backend; use status --bundle-id");
}

function main() {
  const argv = process.argv.slice(2);
  const cmd = argv[0] || "help";
  if (cmd === "help" || cmd === "--help" || cmd === "-h") { usage(); return; }
  const o = parseArgs(argv.slice(1));
  o._ = [cmd, ...o._];
  switch (cmd) {
    case "backends": return emit({ protocol_version: 1,
      backends: [backendCapabilities("hdc"), backendCapabilities("sideload")] });
    case "list": return emit({ protocol_version: 1, devices: targets() });
    case "reconnect": return cmdReconnect(o);
    case "install": return cmdInstall(o);
    case "install-status": return cmdInstallStatus(o);
    case "uninstall": return cmdUninstall(o);
    case "query": return cmdQuery(o);
    case "start": case "stop": case "status": case "permissions": case "logs":
      return cmdLifecycle(o, cmd);
    default: fail("ERR_INVALID_REQUEST", `unknown command: ${cmd}`);
  }
}

if (require.main === module) main();
module.exports = { backendCapabilities, chooseMethod, sha256File };
