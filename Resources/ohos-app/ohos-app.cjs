#!/usr/bin/env node
"use strict";

// ohos-app: orchestration layer. It reads a desktop formula's app.json
// descriptor and drives ohos-hap (sign) + ohos-device (install) via their L0
// process contracts. It never implements signing, device I/O, arbitrary app
// assembly, or host-service management; only typed module overlays are handled
// by the bundled assembler. It never calls <app> install (no loopback).
// Commands are explicit and synchronous; failures are non-zero with no pending
// queue and no background retry.

const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

// sync is human-facing by default, like `brew upgrade`. Other commands keep
// their JSON-only contract; `sync --json` switches back to JSON lines.
let humanOutput = false;

function fail(code, msg) {
  if (humanOutput) {
    process.stderr.write(`Error: ${msg}\n`);
    process.exit(1);
  }
  process.stdout.write(JSON.stringify({ protocol_version: 1, type: "error", error: { code, detail: msg } }) + "\n");
  process.exit(1);
}
function out(obj) { process.stdout.write(JSON.stringify(obj) + "\n"); }
function progress(msg) { process.stdout.write(`${msg}\n`); }
function usage() {
  process.stdout.write(`Usage:
  ohos-app list [--json]
  ohos-app info <id> [--json]
  ohos-app state [<id>] [--device SEL] [--json]
  ohos-app sync [<id>...] [--device SEL] [--dry-run] [--json]
  ohos-app configure <id>
  ohos-app install <id> [--device SEL] [--variant NAME] [--signing-profile NAME]
                 [--method hdc|sideload|auto] [--start] [--ensure-acl] [--json]
  ohos-app uninstall <id> [--device SEL] [--purge]
  ohos-app start|stop|status <id> [--device SEL] [--json]
  ohos-app logs <id> [--device SEL]
  ohos-app doctor [<id>] [--json]
  ohos-app cache list|prune
`);
}

function parseArgs(args) {
  const o = { _: [] };
  for (let i = 0; i < args.length; i += 1) {
    const k = args[i];
    if (k === "--help" || k === "-h") { o.help = true; continue; }
    if (["--start", "--purge", "--json", "--ensure-acl", "--dry-run"].includes(k)) { o[k.slice(2).replaceAll("-", "_")] = true; continue; }
    if (k.startsWith("--")) {
      const v = args[++i];
      if (!v) fail("ERR_INVALID_REQUEST", `missing value for ${k}`);
      o[k.slice(2).replaceAll("-", "_")] = v;
    } else o._.push(k);
  }
  return o;
}

function prefix() { return process.env.HOMEBREW_PREFIX || "/opt/homebrew"; }
function canonicalIdFromDir(dir) {
  // dir looks like <prefix>/opt/<formula>/share/<formula>/ohos/app.json
  const m = dir.match(/\/opt\/([^/]+)\/share\/[^/]+\/ohos\/app\.json$/);
  return m ? `social4hyq/core/${m[1]}` : null;
}
function enumerateDescriptors() {
  const opt = path.join(prefix(), "opt");
  const found = [];
  if (!fs.existsSync(opt)) return found;
  for (const formula of fs.readdirSync(opt)) {
    const candidate = path.join(opt, formula, "share", formula, "ohos", "app.json");
    if (fs.existsSync(candidate)) found.push({ formula, path: candidate });
  }
  return found;
}
function shortToId(short) {
  if (short.includes("/")) return short; // already canonical
  return `social4hyq/core/${short}`;
}
function readDescriptorEntry(e) {
  let doc;
  try { doc = JSON.parse(fs.readFileSync(e.path, "utf8")); }
  catch (err) { fail("ERR_INVALID_REQUEST", `cannot parse app.json: ${err.message}`); }
  if (doc.schema_version !== 1) fail("ERR_UNSUPPORTED_PROTOCOL", `schema_version ${doc.schema_version}`);
  if (doc.id !== shortToId(e.formula)) fail("ERR_INVALID_REQUEST", `descriptor id mismatch: ${doc.id}`);
  return { doc, dir: path.dirname(e.path) };
}
function loadDescriptor(id) {
  const entries = enumerateDescriptors();
  const e = entries.find((x) => shortToId(x.formula) === id || x.formula === id);
  if (!e) fail("ERR_INVALID_REQUEST", `no installed desktop formula for id: ${id}`);
  return readDescriptorEntry(e);
}
function resolvePath(base, rel) {
  // allow only paths that resolve inside the canonical keg (prefix/opt/<formula>)
  const p = path.resolve(base, rel);
  const optRoot = path.resolve(prefix(), "opt");
  if (!p.startsWith(optRoot + path.sep)) fail("ERR_PATH_ESCAPE", `path escapes opt root: ${rel}`);
  return p;
}
function sha256File(p) {
  if (!fs.existsSync(p) || !fs.statSync(p).isFile()) fail("ERR_INVALID_REQUEST", `file not found: ${p}`);
  return crypto.createHash("sha256").update(fs.readFileSync(p)).digest("hex");
}

function deploymentLedgerPath() {
  const config = process.env.XDG_CONFIG_HOME || path.join(os.homedir(), ".config");
  return path.join(config, "ohos-app", "deployed.json");
}

function readDeploymentLedger(file) {
  let ledger;
  try { ledger = JSON.parse(fs.readFileSync(file, "utf8")); }
  catch (err) {
    if (err.code === "ENOENT") return {};
    throw err;
  }
  if (!ledger || typeof ledger !== "object" || Array.isArray(ledger)) {
    throw new Error("expected an object keyed by formula id");
  }
  return ledger;
}

function loadDeploymentLedger() {
  const file = deploymentLedgerPath();
  try { return readDeploymentLedger(file); }
  catch (err) { fail("ERR_INVALID_REQUEST", `cannot read deployment ledger ${file}: ${err.message}`); }
}

function updateDeploymentLedger(id, record, operation) {
  const file = deploymentLedgerPath();
  const lock = `${file}.lock`;
  const temporary = `${file}.${process.pid}-${crypto.randomBytes(6).toString("hex")}.tmp`;
  try {
    if (!record && !fs.existsSync(path.dirname(file))) return;
    fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
    // Serialize read-modify-write so parallel commands preserve other entries.
    const deadline = Date.now() + 5000;
    for (;;) {
      try { fs.mkdirSync(lock, { mode: 0o700 }); break; }
      catch (err) {
        if (err.code !== "EEXIST" || Date.now() >= deadline) throw err;
        sleep(25);
      }
    }
    try {
      const ledger = readDeploymentLedger(file);
      if (record) ledger[id] = record;
      else if (Object.hasOwn(ledger, id)) delete ledger[id];
      else return;
      fs.writeFileSync(temporary, `${JSON.stringify(ledger, null, 2)}\n`, { mode: 0o600, flag: "wx" });
      fs.renameSync(temporary, file);
    } finally {
      try { fs.rmSync(temporary, { force: true }); }
      finally { fs.rmdirSync(lock); }
    }
  } catch (err) {
    fail("ERR_INVALID_REQUEST", `device ${operation} succeeded, but cannot update deployment ledger ${file}: ${err.message}`);
  }
}

function hapIdentity(hapPath, expectedBundleId) {
  const result = spawnSync("unzip", ["-p", hapPath, "module.json"], {
    encoding: "utf8", timeout: 30000, maxBuffer: 16 * 1024 * 1024,
  });
  if (result.error || result.status !== 0) {
    fail("ERR_INVALID_REQUEST", `cannot read module.json from HAP (${result.status})`);
  }
  let manifest;
  try { manifest = JSON.parse(result.stdout); }
  catch { fail("ERR_INVALID_REQUEST", "HAP module.json is not valid JSON"); }
  const app = manifest.app || {};
  if (typeof app.bundleName !== "string" || !app.bundleName ||
      typeof app.versionName !== "string" || !app.versionName ||
      !Number.isInteger(app.versionCode) || app.versionCode < 1) {
    fail("ERR_INVALID_REQUEST", "HAP module.json is missing bundleName, versionName, or versionCode");
  }
  if (expectedBundleId && app.bundleName !== expectedBundleId) {
    fail("ERR_INVALID_REQUEST", "HAP bundleName does not match app.json");
  }
  return { bundle_id: app.bundleName, version_name: app.versionName, version_code: app.versionCode };
}

function stripHapDirectoryEntries(hapPath, stage) {
  const listing = spawnSync("unzip", ["-Z1", hapPath], {
    encoding: "utf8", timeout: 30000, maxBuffer: 16 * 1024 * 1024,
  });
  if (listing.error || listing.status !== 0) {
    fail("ERR_INVALID_REQUEST", `cannot list HAP entries (${listing.status})`);
  }
  if (!(listing.stdout || "").split("\n").some((entry) => entry.endsWith("/"))) return hapPath;

  const normalized = path.join(stage, "signable.hap");
  fs.copyFileSync(hapPath, normalized, fs.constants.COPYFILE_EXCL);
  const stripped = spawnSync("zip", ["-q", "-d", normalized, "*/"], {
    encoding: "utf8", timeout: 300000,
  });
  if (stripped.error || stripped.status !== 0) {
    fail("ERR_INVALID_REQUEST", `cannot remove HAP directory entries (${stripped.status})`);
  }
  const verified = spawnSync("unzip", ["-Z1", normalized], {
    encoding: "utf8", timeout: 30000, maxBuffer: 16 * 1024 * 1024,
  });
  if (verified.error || verified.status !== 0 ||
      (verified.stdout || "").split("\n").some((entry) => entry.endsWith("/"))) {
    fail("ERR_INVALID_REQUEST", "HAP still contains ZIP directory entries after normalization");
  }
  return normalized;
}

function runPlugin(dir, relativePath, requestPath, role) {
  const plugin = resolvePath(dir, relativePath);
  if (!fs.existsSync(plugin) || !fs.statSync(plugin).isFile()) {
    fail("ERR_INVALID_REQUEST", `${role} plugin not found: ${relativePath}`);
  }
  const result = spawnSync(process.execPath, [plugin, "--protocol", "1", "--request", requestPath], {
    stdio: "inherit", timeout: 300000,
    env: { PATH: process.env.PATH || "", HOME: process.env.HOME || "" },
  });
  if (result.error || result.status !== 0) {
    fail("ERR_INVALID_REQUEST", `${role} plugin failed (${result.status})`);
  }
}

function runModuleOverlayAssembler(requestPath) {
  const assembler = path.join(__dirname, "module-overlay.cjs");
  const result = spawnSync(process.execPath, [assembler, "--protocol", "1", "--request", requestPath], {
    stdio: "inherit", timeout: 300000,
    env: { PATH: process.env.PATH || "", HOME: process.env.HOME || "" },
  });
  if (result.error || result.status !== 0) {
    fail("ERR_INVALID_REQUEST", `module overlay assembly failed (${result.status})`);
  }
}

function sleep(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function deviceProcessRunning(devBin, bundle, device) {
  const args = ["status", "--bundle-id", bundle];
  if (device) args.push("--device", device);
  const r = spawnSync(devBin, args, { encoding: "utf8", timeout: 30000 });
  if (r.status !== 0) return null;
  const event = (r.stdout || "").trim().split("\n").filter(Boolean).map((line) => {
    try { return JSON.parse(line); } catch { return null; }
  }).filter((item) => item && item.command === "status").pop();
  return event ? event.running === true : null;
}

// `aa start` reports success even when the app aborts while starting (for
// example under transient memory pressure). Confirm the main process exists and
// retry once before telling the caller the app is up.
function startApp(devBin, doc, device) {
  const bundle = doc.artifact.bundle_id;
  const args = ["start", "--bundle-id", bundle,
    "--module", doc.launch.module, "--ability", doc.launch.ability];
  if (device) args.push("--device", device);
  const timeoutMs = Number(process.env.OHOS_APP_START_TIMEOUT_MS || 15000);
  const retryDelayMs = Number(process.env.OHOS_APP_START_RETRY_DELAY_MS || 2000);
  for (let attempt = 1; attempt <= 2; attempt += 1) {
    const started = spawnSync(devBin, args, { stdio: "inherit", timeout: 120000 });
    if (started.status === 0) {
      const deadline = Date.now() + timeoutMs;
      do {
        if (deviceProcessRunning(devBin, bundle, device) === true) return true;
        sleep(500);
      } while (Date.now() < deadline);
    }
    if (attempt === 1) sleep(retryDelayMs);
  }
  return false;
}

// Host directories captured from the installing shell can point into that
// shell's own app sandbox: HiShell exports its files directory as
// XDG_CONFIG_HOME/XDG_CACHE_HOME (/data/storage/el2/base/haps/entry/files) and
// may use its sandbox cache as TMPDIR. That alias is per-app; in the installed
// app the same path would resolve to the app's own sandbox, not the host home.
// TMPDIR under $HOME is also unusable: HiShell starts with TMPDIR=$HOME on the
// HMDFS user mount, which refuses socket nodes, so tools that bind a Unix
// socket fail. Treat sandbox-internal, $HOME-rooted and non-absolute values as
// unset so personalizers fall back to $HOME/.config, $HOME/.local/share,
// $HOME/.local/state and the app's own temp directory.
const SANDBOX_ROOTS = ["/data/storage/el1/bundle", "/data/storage/el2/base"];
const SANDBOX_REAL = /^\/data\/app\/el[0-9]+\/[0-9]+\/(?:base|bundle)\/[^/]+(?:\/|$)/;

function hostEnvPath(name, { rejectHome = false } = {}) {
  const value = process.env[name] || "";
  if (!path.posix.isAbsolute(value)) return "";
  const normalized = path.posix.normalize(value);
  if (SANDBOX_ROOTS.some((root) => normalized === root || normalized.startsWith(`${root}/`))) return "";
  if (SANDBOX_REAL.test(normalized)) return "";
  if (rejectHome && process.env.HOME) {
    const home = path.posix.normalize(process.env.HOME);
    if (home !== "/" && (normalized === home || normalized.startsWith(`${home}/`))) return "";
  }
  return value;
}

function hostContext() {
  return {
    home: process.env.HOME || "",
    path: process.env.PATH || "",
    xdg_config: hostEnvPath("XDG_CONFIG_HOME"),
    xdg_data: hostEnvPath("XDG_DATA_HOME"),
    xdg_state: hostEnvPath("XDG_STATE_HOME"),
    tmpdir: hostEnvPath("TMPDIR", { rejectHome: true }),
    prefix: prefix(),
  };
}

function deviceList(devBin) {
  const result = spawnSync(devBin, ["list", "--json"], { encoding: "utf8", timeout: 30000 });
  if (result.error || result.status !== 0) fail("ERR_BACKEND_UNAVAILABLE", "cannot enumerate devices");
  let doc;
  try { doc = JSON.parse((result.stdout || "").trim().split("\n").pop()); }
  catch { fail("ERR_BACKEND_UNAVAILABLE", "device list returned invalid JSON"); }
  return Array.isArray(doc.devices) ? doc.devices : [];
}

// A local-emulator hdc target can drop off `hdc list targets` (e.g. after the
// emulator restarts). ohos-device reconnect restores it idempotently via
// persist.hdc.port. Only attempt it when no device is currently visible; an
// explicit --device or an already-connected target is left untouched.
function ensureDeviceConnected(devBin) {
  if (deviceList(devBin).length > 0) return;
  const r = spawnSync(devBin, ["reconnect", "--json"], { encoding: "utf8", timeout: 60000 });
  if (r.error || r.status !== 0) return; // reconnect reporting is advisory; downstream still fails closed
  if (deviceList(devBin).length === 0) return;
}

function selectDevice(devBin, requested) {
  if (requested) return requested;
  const devices = deviceList(devBin);
  if (devices.length === 0) return "local";
  if (devices.length > 1) fail("ERR_INVALID_REQUEST", `multiple devices connected; pass --device (found ${devices.length})`);
  return devices[0];
}

function hapSigningEnv(hapBin, profileName) {
  const env = { ...process.env };
  if (env.HAP_SIGN_TOOL) return env;

  // Let ohos-hap's profile-specific signer take precedence over auto-discovery.
  const profileResult = spawnSync(hapBin, ["profile", "show", profileName], {
    encoding: "utf8", timeout: 30000, env,
  });
  if (profileResult.status === 0) {
    try {
      if (JSON.parse(profileResult.stdout || "null")?.signer_path) return env;
    } catch {}
  }

  const bundledSigner = path.join(prefix(), "opt", "ohos-sdk-toolchains", "lib", "hap-sign-tool");
  if (fs.existsSync(bundledSigner) && fs.statSync(bundledSigner).isFile()) {
    env.HAP_SIGN_TOOL = bundledSigner;
  }
  return env;
}

function lastNdjson(stdout) {
  return (stdout || "").trim().split("\n").filter(Boolean).map((line) => {
    try { return JSON.parse(line); } catch { return null; }
  }).filter(Boolean).pop() || null;
}

// Make sure the signing profile allows every ACL-level permission the assembled
// HAP requests. Delegates the ACL-level judgement to ohos-hap (which reads the
// SDK's PermissionDefinitions and the profile's p7b) — ohos-app does not read
// p7b internals itself. If the profile is missing or insufficient, refresh it
// against the assembled HAP, which carries the ACL permissions in its module.json.
function ensureAclProfile(hapBin, profileName, assembledHap, bundleId, doc, { onRefresh, capture } = {}) {
  const env = { ...process.env };
  const covered = () => {
    const r = spawnSync(hapBin, ["profile", "acl-covers", profileName, "--hap", assembledHap], {
      encoding: "utf8", timeout: 30000, env,
    });
    return r.status === 0 ? lastNdjson(r.stdout) : null;
  };
  // A profile generated for another bundle can still cover every ACL while
  // failing the signature check ("bundle_id does not match signing profile").
  const profileBundle = () => {
    const r = spawnSync(hapBin, ["profile", "show", profileName], {
      encoding: "utf8", timeout: 30000, env,
    });
    if (r.status !== 0) return null;
    try { return JSON.parse(r.stdout || "null")?.bundle_id ?? null; } catch { return null; }
  };

  let verdict = covered();
  if (verdict && verdict.covers === true && profileBundle() === bundleId) return;

  const projectDir = process.env.OHOS_APP_SIGN_PROJECT ||
    path.join(process.env.HOME || "", "opencode", `${profileName}-sign-project`);
  if (onRefresh) onRefresh();
  const rr = spawnSync(hapBin, ["profile", "refresh", profileName, "--hap", assembledHap,
    "--bundle-id", bundleId, "--project", projectDir],
    capture ? { encoding: "utf8", timeout: 600000, env }
      : { stdio: "inherit", timeout: 600000, env });
  if (capture && rr.status !== 0) {
    if (rr.stdout) process.stdout.write(rr.stdout);
    if (rr.stderr) process.stderr.write(rr.stderr);
  }
  if (rr.status !== 0) fail("ERR_SIGN_FAILED", `ohos-hap profile refresh failed for ACL permissions (${profileName})`);

  verdict = covered();
  if (!verdict || verdict.covers !== true || profileBundle() !== bundleId) {
    fail("ERR_SIGN_FAILED", `signing profile ${profileName} still does not match ${bundleId} after refresh`);
  }
}

function cmdList() {
  const items = enumerateDescriptors().map((e) => {
    const d = JSON.parse(fs.readFileSync(e.path, "utf8"));
    return { id: d.id, version_name: d.artifact?.version_name, bundle_id: d.artifact?.bundle_id };
  });
  out({ protocol_version: 1, apps: items });
}
function cmdInfo(o) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", "info needs <id>");
  const { doc, dir } = loadDescriptor(shortToId(id));
  const identity = hapIdentity(resolvePath(dir, doc.artifact.path), doc.artifact.bundle_id);
  out({ protocol_version: 1, id: doc.id, artifact: doc.artifact,
    hap_identity: identity,
    signing_profile: doc.signing_profile || doc.id.split("/").pop(),
    variants: doc.variants, requires: doc.requires });
}
// Read-only variant of hapIdentity for reporting: a missing or unreadable HAP
// yields null instead of aborting the whole state listing.
function probeHapIdentity(hapPath, expectedBundleId) {
  if (!fs.existsSync(hapPath)) return null;
  const result = spawnSync("unzip", ["-p", hapPath, "module.json"], {
    encoding: "utf8", timeout: 30000, maxBuffer: 16 * 1024 * 1024,
  });
  if (result.error || result.status !== 0) return null;
  let manifest;
  try { manifest = JSON.parse(result.stdout); } catch { return null; }
  const app = manifest.app || {};
  if (app.bundleName !== expectedBundleId) return null;
  if (typeof app.versionName !== "string" || !Number.isInteger(app.versionCode)) return null;
  return { bundle_id: app.bundleName, version_name: app.versionName, version_code: app.versionCode };
}

// L4 query is the only device access here. A non-zero exit, a missing event or
// a non-boolean `installed` all mean "unknown" — never "not installed".
function deviceQuery(devBin, bundle, device) {
  const args = ["query", "--bundle-id", bundle];
  if (device) args.push("--device", device);
  const r = spawnSync(devBin, args, { encoding: "utf8", timeout: 30000 });
  const event = (r.stdout || "").trim().split("\n").filter(Boolean).map((line) => {
    try { return JSON.parse(line); } catch { return null; }
  }).filter((item) => item && item.command === "query").pop();
  if (r.status !== 0 || !event || typeof event.installed !== "boolean") {
    return { installed: null, version_name: null, version_code: null, running: null,
      error: event && event.error ? event.error
        : { code: "ERR_BACKEND_UNAVAILABLE", detail: "device query failed" } };
  }
  return event;
}

// Deployment report: what the delivered HAP carries versus what the device
// actually runs. The device version is compared with the delivered HAP's own
// module.json identity, NOT the descriptor's formula version — a HAP's
// versionName/versionCode is independent of the formula version.
function deploymentState(doc, dir, devBin, device, deployed) {
  const bundle = doc.artifact.bundle_id;
  const delivered = probeHapIdentity(resolvePath(dir, doc.artifact.path), bundle);
  const query = deviceQuery(devBin, bundle, device);
  const deviceVersion = query.installed === true
    ? { version_name: query.version_name, version_code: query.version_code } : null;
  const recordedSha = deployed?.artifact_sha256;
  const artifactMatched = typeof recordedSha === "string" ? doc.artifact.sha256 === recordedSha : null;
  let state = "unknown";
  let reason = null;
  if (query.installed === false) {
    state = "not_installed";
    reason = "not_installed";
  } else if (query.installed === true) {
    state = "installed";
    if (delivered && deviceVersion.version_code !== null) {
      if (deviceVersion.version_code !== delivered.version_code ||
          deviceVersion.version_name !== delivered.version_name) reason = "version_changed";
      else if (artifactMatched === false) reason = "artifact_changed";
      if (reason) state = "update_available";
    }
  }
  return { id: doc.id, bundle_id: bundle,
    delivered: delivered ? { version_name: delivered.version_name, version_code: delivered.version_code } : null,
    installed: query.installed, device: deviceVersion,
    running: typeof query.running === "boolean" ? query.running : null,
    variant: doc.variants ? doc.variants.default : null,
    state, reason, artifact_matched: artifactMatched, error: query.error || null };
}

function cmdState(o) {
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  const requested = o._[1];
  const entries = requested ? [loadDescriptor(shortToId(requested))]
    : enumerateDescriptors().map(readDescriptorEntry);
  const ledger = entries.length ? loadDeploymentLedger() : {};
  const apps = entries.map(({ doc, dir }) => deploymentState(doc, dir, devBin, o.device, ledger[doc.id]));
  const pending = apps.filter((a) => a.state === "not_installed" || a.state === "update_available").length;
  out({ protocol_version: 1, command: "state", apps, pending });
}

// Batch deployment for installed desktop formulae. It compares each delivered
// HAP with the device and installs only what is missing or outdated. Device
// selection is explicit: a missing or ambiguous target fails instead of
// guessing "local". --dry-run reports the plan without signing or installing.
function cmdSync(o) {
  const requested = o._.slice(1);
  const entries = requested.length
    ? requested.map((id) => loadDescriptor(shortToId(id)))
    : enumerateDescriptors().map(readDescriptorEntry);
  if (entries.length === 0) {
    if (!o.json) {
      progress("==> No installed desktop apps");
      return;
    }
    const empty = { protocol_version: 1, command: "sync", dry_run: o.dry_run === true,
      device: o.device || null, apps: [], pending: 0 };
    if (!o.dry_run) Object.assign(empty, { installed: 0, skipped: 0 });
    out(empty);
    return;
  }

  const ledger = loadDeploymentLedger();
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  if (!fs.existsSync(devBin)) fail("ERR_BACKEND_UNAVAILABLE", `ohos-device not found: ${devBin}`);
  // Restore a dropped local-emulator target before listing devices. An
  // explicit --device is left untouched, matching install.
  if (!o.json) progress("==> Checking for a connected device...");
  ensureDeviceConnected(devBin);

  let device = o.device;
  if (!device) {
    const devices = deviceList(devBin);
    if (devices.length === 0) {
      fail("ERR_DEVICE_UNAVAILABLE", "no device connected; connect one or pass --device");
    }
    if (devices.length > 1) {
      fail("ERR_INVALID_REQUEST", `multiple devices connected; pass --device (found ${devices.length})`);
    }
    device = devices[0];
  }
  if (!o.json) progress(`==> Using device ${device}`);

  const apps = [];
  const seen = new Set();
  for (const { doc, dir } of entries) {
    if (seen.has(doc.id)) continue;
    seen.add(doc.id);
    const app = deploymentState(doc, dir, devBin, device, ledger[doc.id]);
    if (!app.delivered) fail("ERR_INVALID_REQUEST", `cannot read delivered HAP for ${app.id}`);
    if (app.installed === null) {
      const detail = app.error?.detail || "device query failed";
      fail("ERR_BACKEND_UNAVAILABLE", `cannot query device state for ${app.id}: ${detail}`);
    }
    const action = (app.state === "not_installed" || app.state === "update_available")
      ? "install" : "skip";
    apps.push({ id: app.id, state: app.state, action, reason: app.reason,
      artifact_matched: app.artifact_matched, delivered: app.delivered, device: app.device });
  }

  const pending = apps.filter((app) => app.action === "install").length;
  const pendingApps = apps.filter((app) => app.action === "install");
  const short = (id) => id.split("/").pop();
  const detail = (app) => {
    if (app.reason === "artifact_changed") return " (artifact_changed)";
    if (app.reason === "version_changed") {
      const from = app.device?.version_name || "?";
      const to = app.delivered?.version_name || "?";
      return ` (${from} -> ${to}, version_changed)`;
    }
    if (app.state === "not_installed") return " (not installed)";
    return "";
  };

  if (!o.json) {
    const noun = apps.length === 1 ? "app" : "apps";
    if (o.dry_run) {
      progress(`==> Syncing ${apps.length} installed desktop ${noun} (dry run)`);
      progress(`==> ${pending} pending, ${apps.length - pending} up to date`);
      if (pending > 0) progress(`==> Pending: ${pendingApps.map((app) => short(app.id)).join(", ")}`);
      if (pending === 0) progress("==> Everything is up to date");
      let index = 0;
      for (const app of apps) {
        if (app.action !== "install") continue;
        index += 1;
        const verb = app.state === "update_available" ? "Would update" : "Would install";
        progress(`==> [${index}/${pending}] ${verb} ${short(app.id)}${detail(app)}`);
      }
      progress(`==> Dry run: ${pending} pending, ${apps.length - pending} up to date`);
      return;
    }

    progress(`==> Syncing ${apps.length} installed desktop ${noun}`);
    progress(`==> ${pending} pending, ${apps.length - pending} up to date`);
    if (pending > 0) progress(`==> Pending: ${pendingApps.map((app) => short(app.id)).join(", ")}`);
    if (pending === 0) {
      progress("==> Everything is up to date");
    } else {
      let index = 0;
      for (const app of apps) {
        if (app.action !== "install") continue;
        index += 1;
        const verb = app.state === "update_available" ? "Updating" : "Installing";
        progress(`==> [${index}/${pending}] ${verb} ${short(app.id)}${detail(app)}`);
        cmdInstall({ _: ["install", app.id], device, ensure_acl: true,
          human: true, progress_prefix: `[${index}/${pending}]` });
        app.action = "installed";
      }
    }
    const installed = apps.filter((app) => app.action === "installed").length;
    const skipped = apps.filter((app) => app.action === "skip").length;
    progress(`==> Summary: ${installed} installed, ${skipped} skipped`);
    return;
  }

  if (o.dry_run) {
    out({ protocol_version: 1, command: "sync", dry_run: true, device, apps, pending });
    return;
  }

  for (const app of apps) {
    if (app.action !== "install") continue;
    // sync is the ACL path: refresh the profile against the assembled HAP when
    // needed. Basic variants carry no module overlay, so this is a no-op.
    cmdInstall({ _: ["install", app.id], device, ensure_acl: true });
    app.action = "installed";
  }
  const installed = apps.filter((app) => app.action === "installed").length;
  const skipped = apps.filter((app) => app.action === "skip").length;
  out({ protocol_version: 1, command: "sync", dry_run: false, device, apps,
    installed, skipped, pending: 0 });
}

function cmdConfigure(o) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", "configure needs <id>");
  const { doc, dir } = loadDescriptor(shortToId(id));
  const plugin = doc.host_integration || (doc.hooks?.host_integration);
  if (!plugin) fail("ERR_INVALID_REQUEST", `${doc.id} has no host-integration plugin`);
  const exec = plugin.exec || (Array.isArray(plugin) ? plugin : null);
  if (!exec) fail("ERR_INVALID_REQUEST", "host-integration plugin has no exec array");
  const r = spawnSync(exec[0], exec.slice(1), { stdio: "inherit", timeout: 120000 });
  if (r.status !== 0) fail("ERR_INVALID_REQUEST", `configure plugin failed (${r.status})`);
  out({ protocol_version: 1, command: "configure", id: doc.id, ok: true });
}
function cmdInstall(o) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", "install needs <id>");
  const { doc, dir } = loadDescriptor(shortToId(id));
  const human = o.human === true;
  const label = o.progress_prefix ? `==> ${o.progress_prefix} ` : "==> ";
  const status = (msg) => { if (human) progress(`${label}${msg}`); };

  // variant selection: default unless --variant; must be declared
  const variant = o.variant || doc.variants?.default || "basic";
  if (!doc.variants?.definitions?.[variant]) fail("ERR_INVALID_REQUEST", `undeclared variant: ${variant}`);
  const unsigned = resolvePath(dir, doc.artifact.path);
  const unsignedSha = sha256File(unsigned);
  if (unsignedSha !== doc.artifact.sha256) fail("ERR_INVALID_REQUEST", "unsigned HAP sha256 mismatch (bottle altered?)");
  const identity = hapIdentity(unsigned, doc.artifact.bundle_id);

  const hapBin = process.env.OHOS_APP_HAP_BIN || path.join(prefix(), "bin/ohos-hap");
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  if (!fs.existsSync(hapBin)) fail("ERR_BACKEND_UNAVAILABLE", `ohos-hap not found: ${hapBin}`);
  if (!fs.existsSync(devBin)) fail("ERR_BACKEND_UNAVAILABLE", `ohos-device not found: ${devBin}`);
  // Restore a dropped local-emulator target before anything needs the device
  // (device selection and, for --ensure-acl, the UDID-based profile refresh).
  ensureDeviceConnected(devBin);
  const selectedDevice = selectDevice(devBin, o.device);

  const variantDef = doc.variants.definitions[variant];
  let moduleOverlay = null;
  if (variantDef.module_overlay) {
    moduleOverlay = resolvePath(dir, variantDef.module_overlay);
    // Older desktop formulas placed module-acl.json beside ohos/app.json while
    // storing a bare filename in the descriptor. Accept that layout during the
    // transition; new descriptors should use an explicit relative path.
    if (!fs.existsSync(moduleOverlay) && !variantDef.module_overlay.includes("/")) {
      const adjacent = resolvePath(path.dirname(dir), variantDef.module_overlay);
      if (fs.existsSync(adjacent)) moduleOverlay = adjacent;
    }
    const overlaySha = sha256File(moduleOverlay);
    if (!variantDef.sha256 || overlaySha !== variantDef.sha256) {
      fail("ERR_INVALID_REQUEST", `variant module_overlay sha256 mismatch: ${variant}`);
    }
  }
  const stage = path.join(dir, `.ohos-app-stage-${process.pid}-${crypto.randomBytes(6).toString("hex")}`);
  fs.mkdirSync(stage, { recursive: true, mode: 0o700 });
  process.on("exit", () => { try { fs.rmSync(stage, { recursive: true, force: true }); } catch {} });
  const host = hostContext();
  let personalizedTree = null;
  if (doc.personalization?.plugin) {
    personalizedTree = path.join(stage, "personalized");
    fs.mkdirSync(personalizedTree, { mode: 0o700 });
    const stateRoot = host.xdg_state || path.join(host.home, ".local", "state");
    const declaredConfigRoot = doc.personalization.config_root || "$XDG_STATE_HOME/ohos-app/integrations/" +
      doc.id.replaceAll("/", "_");
    const configRoot = path.resolve(declaredConfigRoot.replaceAll("$XDG_STATE_HOME", stateRoot));
    const personalizeReq = {
      protocol_version: 1, variant, config_root: configRoot,
      output_tree: personalizedTree, host,
    };
    const requestPath = path.join(stage, "personalization-request.json");
    fs.writeFileSync(requestPath, JSON.stringify(personalizeReq), { mode: 0o600 });
    runPlugin(dir, doc.personalization.plugin, requestPath, "personalizer");
  }

  // L2 assembly uses the app's plugin when declared; otherwise a module overlay
  // uses the bundled typed assembler. Only verified paths and selected variant
  // data cross the process boundary.
  let toSign = unsigned;
  if (doc.assembly?.plugin || moduleOverlay || personalizedTree) {
    const req = {
      protocol_version: 1,
      unsigned_hap: unsigned,
      out_hap: path.join(stage, "assembled.hap"),
      variant,
      variant_definition: { module_overlay: moduleOverlay, sha256: variantDef.sha256 || null },
      abi: doc.artifact?.abis?.[0] || "arm64-v8a",
      api: doc.artifact?.api || null,
      tree: path.join(stage, "tree"),
      personalized_tree: personalizedTree,
      config: doc.assembly?.config || {},
    };
    fs.mkdirSync(req.tree, { mode: 0o700 });
    const rf = path.join(stage, "assembly-request.json");
    fs.writeFileSync(rf, JSON.stringify(req), { mode: 0o600 });
    if (doc.assembly?.plugin) runPlugin(dir, doc.assembly.plugin, rf, "assembler");
    else runModuleOverlayAssembler(rf);
    toSign = req.out_hap;
    if (!fs.existsSync(toSign)) fail("ERR_INVALID_REQUEST", "assembler produced no output");
  }
  toSign = stripHapDirectoryEntries(toSign, stage);

  // Optional --ensure-acl: when the selected variant carries a module overlay
  // (the usual way ACL permissions enter a HAP), make sure the signing profile
  // actually allows those ACL permissions before signing. A profile generated
  // against the unsigned/base HAP has an empty allowed-acls list and the device
  // rejects the install with 9568289. Explicit opt-in only: this never logs in
  // by itself. If the profile is missing or does not cover the ACL permissions,
  // refresh it against the assembled HAP (which carries the ACL permissions).
  const signingProfileName = o.signing_profile || doc.signing_profile || doc.id.split("/").pop();
  if (o.ensure_acl && moduleOverlay) {
    ensureAclProfile(hapBin, signingProfileName, toSign, identity.bundle_id, doc, {
      onRefresh: () => status("Refreshing ACL signing profile"),
      capture: human,
    });
  }

  // L3 sign: build SigningRequest, call ohos-hap.
  const signedOut = path.join(dir, `.ohos-app-signed-${process.pid}.hap`);
  const signReq = { protocol_version: 1, input_hap: toSign,
    input_sha256: sha256File(toSign), output_path: signedOut,
    signing_profile_name: signingProfileName,
    expected: { bundle_id: identity.bundle_id, version_code: identity.version_code } };
  const signReqFile = path.join(dir, `.ohos-app-signreq-${process.pid}.json`);
  const signResFile = path.join(dir, `.ohos-app-signres-${process.pid}.json`);
  const instReqFile = path.join(dir, `.ohos-app-instreq-${process.pid}.json`);
  const ephemeralFiles = [signReqFile, signResFile, instReqFile, signedOut];
  process.on("exit", () => {
    for (const file of ephemeralFiles) { try { fs.rmSync(file, { force: true }); } catch {} }
  });
  fs.writeFileSync(signReqFile, JSON.stringify(signReq), { mode: 0o600 });
  status("Signing HAP");
  const sr = spawnSync(hapBin, ["sign", "--request", signReqFile, "--result", signResFile],
    human ? { encoding: "utf8", timeout: 300000, env: hapSigningEnv(hapBin, signingProfileName) }
      : { stdio: "inherit", timeout: 300000, env: hapSigningEnv(hapBin, signingProfileName) });
  if (human && sr.status !== 0) {
    if (sr.stdout) process.stdout.write(sr.stdout);
    if (sr.stderr) process.stderr.write(sr.stderr);
  }
  if (sr.status !== 0) fail("ERR_SIGN_FAILED", "ohos-hap sign failed");
  if (!fs.existsSync(signedOut)) fail("ERR_SIGN_FAILED", "no signed HAP from ohos-hap");

  // L4 install: build InstallRequest, call ohos-device, stream its NDJSON.
  const instReq = { protocol_version: 1, method: o.method || "auto", device: selectedDevice,
    hap_path: signedOut, hap_sha256: sha256File(signedOut),
    expected: identity, wait: true };
  fs.writeFileSync(instReqFile, JSON.stringify(instReq), { mode: 0o600 });
  status(`Installing on ${selectedDevice}`);
  const ir = spawnSync(devBin, ["install", "--request", instReqFile], { encoding: "utf8", timeout: 600000 });
  if (human) {
    if (ir.status !== 0) {
      if (ir.stdout) process.stdout.write(ir.stdout);
      if (ir.stderr) process.stderr.write(ir.stderr);
    }
  } else {
    if (ir.stdout) process.stdout.write(ir.stdout);
    if (ir.stderr) process.stderr.write(ir.stderr);
  }
  if (ir.status !== 0) fail("ERR_INSTALL_FAILED", "ohos-device install failed");

  const terminal = (ir.stdout || "").trim().split("\n").filter(Boolean).map((l) => {
    try { return JSON.parse(l); } catch { return null; }
  }).filter((x) => x && x.type === "install_result").pop();
  if (!terminal || terminal.state !== "installed") fail("ERR_INSTALL_FAILED", "no successful install_result from device");
  updateDeploymentLedger(doc.id, {
    artifact_sha256: doc.artifact.sha256,
    ...identity,
    variant,
    installed_at: new Date().toISOString(),
  }, "install");
  status("Installed");

  // optional --start: device aa start only, after success
  if (o.start && !startApp(devBin, doc, selectedDevice)) {
    fail("ERR_INSTALL_FAILED", "device start did not leave the app running (install succeeded)");
  }
  if (o.start) status("Started");
  // cleanup temp artifacts
  for (const f of [signReqFile, signResFile, instReqFile]) { try { fs.unlinkSync(f); } catch {} }
  try { fs.unlinkSync(signedOut); } catch {}
  try { fs.rmSync(stage, { recursive: true, force: true }); } catch {}
  if (!human) out({ protocol_version: 1, command: "install", id: doc.id, variant, state: "installed" });
}
function cmdUninstall(o) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", "uninstall needs <id>");
  const { doc } = loadDescriptor(shortToId(id));
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  const args = ["uninstall", "--bundle-id", doc.artifact.bundle_id];
  if (o.device) args.push("--device", o.device);
  if (o.purge) args.push("--purge");
  const r = spawnSync(devBin, args, { stdio: "inherit" });
  if (r.status !== 0) fail("ERR_INSTALL_FAILED", "device uninstall failed");
  updateDeploymentLedger(doc.id, null, "uninstall");
  out({ protocol_version: 1, command: "uninstall", id: doc.id, ok: true });
}
function cmdLifecycle(o, cmd) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", `${cmd} needs <id>`);
  const { doc } = loadDescriptor(shortToId(id));
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  if (cmd === "start") {
    if (!startApp(devBin, doc, o.device)) {
      fail("ERR_INSTALL_FAILED", "device start did not leave the app running");
    }
    out({ protocol_version: 1, command: "start", id: doc.id, ok: true });
    return;
  }
  const args = [cmd, "--bundle-id", doc.artifact.bundle_id];
  if (o.device) args.push("--device", o.device);
  const r = spawnSync(devBin, args, { stdio: "inherit" });
  if (r.status !== 0) fail("ERR_INVALID_REQUEST", `device ${cmd} failed`);
}
function cmdDoctor(o) {
  const bins = { "ohos-hap": process.env.OHOS_APP_HAP_BIN || path.join(prefix(), "bin/ohos-hap"),
    "ohos-device": process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device") };
  const status = {};
  for (const [k, v] of Object.entries(bins)) status[k] = fs.existsSync(v);
  out({ protocol_version: 1, tools: status, apps: enumerateDescriptors().length });
}
function cmdCache(o) {
  const sub = o._[1];
  if (sub === "list") out({ protocol_version: 1, entries: [] });
  else if (sub === "prune") out({ protocol_version: 1, pruned: 0 });
  else fail("ERR_INVALID_REQUEST", "cache needs list|prune");
}

function main() {
  const argv = process.argv.slice(2);
  const cmd = argv[0] || "help";
  if (cmd === "help" || cmd === "--help" || cmd === "-h") { usage(); return; }
  const o = parseArgs(argv.slice(1));
  o._ = [cmd, ...o._];
  // sync is human-facing unless --json is passed; other commands stay JSON.
  if (cmd === "sync") humanOutput = !o.json;
  switch (cmd) {
    case "list": return cmdList();
    case "info": return cmdInfo(o);
    case "state": return cmdState(o);
    case "sync": return cmdSync(o);
    case "configure": return cmdConfigure(o);
    case "install": return cmdInstall(o);
    case "uninstall": return cmdUninstall(o);
    case "start": case "stop": case "status": case "logs": return cmdLifecycle(o, cmd);
    case "doctor": return cmdDoctor(o);
    case "cache": return cmdCache(o);
    default: fail("ERR_INVALID_REQUEST", `unknown command: ${cmd}`);
  }
}
if (require.main === module) main();
module.exports = { enumerateDescriptors, loadDescriptor, resolvePath, shortToId };
