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
// their JSON-only contract for pipes/automation; install/doctor on an
// interactive terminal also print a human checklist (or when --human is given).
let humanOutput = false;

function formatFix(fix, write) {
  if (!fix) return;
  if (fix.command) write(`  执行: ${fix.command}\n`);
  for (const [index, step] of (fix.steps || []).entries()) {
    write(`  ${index + 1}. ${step}\n`);
  }
}

function failDetailed(code, msg, extra = {}) {
  if (humanOutput) {
    process.stderr.write(`Error: ${msg}\n`);
    formatFix(extra.fix, (line) => process.stderr.write(line));
    process.exit(1);
  }
  const error = { code, detail: msg };
  if (extra.fix) error.fix = extra.fix;
  if (extra.checks) error.checks = extra.checks;
  if (extra.stage) error.stage = extra.stage;
  process.stdout.write(JSON.stringify({ protocol_version: 1, type: "error", error }) + "\n");
  process.exit(1);
}

function fail(code, msg) { failDetailed(code, msg); }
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
                 [--method hdc|sideload|auto] [--start] [--ensure-acl] [--json] [--human] [--no-prompt]
  ohos-app uninstall <id> [--device SEL] [--purge]
  ohos-app start|stop|status <id> [--device SEL] [--json]
  ohos-app logs <id> [--device SEL]
  ohos-app doctor [<id>] [--device SEL] [--json] [--human]
  ohos-app cache list|prune
`);
}

function parseArgs(args) {
  const o = { _: [] };
  for (let i = 0; i < args.length; i += 1) {
    const k = args[i];
    if (k === "--help" || k === "-h") { o.help = true; continue; }
    if (["--start", "--purge", "--json", "--ensure-acl", "--dry-run", "--human", "--no-prompt"].includes(k)) { o[k.slice(2).replaceAll("-", "_")] = true; continue; }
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
function findDescriptor(id) {
  const entries = enumerateDescriptors();
  const e = entries.find((x) => shortToId(x.formula) === id || x.formula === id);
  return e ? readDescriptorEntry(e) : null;
}
function loadDescriptor(id) {
  const entry = findDescriptor(id);
  if (!entry) fail("ERR_INVALID_REQUEST", `no installed desktop formula for id: ${id}`);
  return entry;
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

function hostConfigRoot() {
  return hostEnvPath("XDG_CONFIG_HOME") || path.join(process.env.HOME || os.homedir(), ".config");
}

function sanitizedEnv(extra = {}) {
  const env = { ...process.env };
  for (const key of ["XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME"]) {
    if (!hostEnvPath(key)) delete env[key];
  }
  if (env.TMPDIR && !hostEnvPath("TMPDIR")) delete env.TMPDIR;
  return { ...env, ...extra };
}

function deploymentLedgerPath() {
  return path.join(hostConfigRoot(), "ohos-app", "deployed.json");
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

function deploymentOn(record, device) {
  if (!record || !device || !record.device || device === record.device) return record;
  return Object.hasOwn(record.additional_devices || {}, device) ? record.additional_devices[device] : null;
}

function updateDeploymentLedger(id, record, operation, device = record?.device) {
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
      const previous = ledger[id];
      if (!record && !deploymentOn(previous, device)) return;
      const others = { ...previous?.additional_devices };
      if (previous?.device && previous.device !== device) {
        const { additional_devices, ...lastDeployment } = previous;
        Object.defineProperty(others, previous.device, {
          value: lastDeployment, enumerable: true, configurable: true, writable: true,
        });
      }
      delete others[device];
      const replacementDevice = Object.keys(others)[0];
      const replacement = record || others[replacementDevice];
      if (replacement) {
        if (!record) delete others[replacementDevice];
        ledger[id] = Object.keys(others).length ? { ...replacement, additional_devices: others } : replacement;
      } else {
        delete ledger[id];
      }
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
const sharedSpawnEnv = path.join(__dirname, "spawn-env.cjs");
const { hostPath } = require(fs.existsSync(sharedSpawnEnv) ? sharedSpawnEnv
  : "../_shared/spawn-env/v1/spawn-env.cjs");

function hostEnvPath(name) {
  return hostPath(process.env, name);
}

function hostContext() {
  return {
    home: process.env.HOME || "",
    path: process.env.PATH || "",
    xdg_config: hostEnvPath("XDG_CONFIG_HOME"),
    xdg_data: hostEnvPath("XDG_DATA_HOME"),
    xdg_state: hostEnvPath("XDG_STATE_HOME"),
    tmpdir: hostEnvPath("TMPDIR"),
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

function isTransientDeviceQueryError(error) {
  if (!error) return false;
  if (error.code === "DEVICE_UNAUTHORIZED") return true;
  return /unauthor|DAEMON_UNAUTH|授权|unrecognized bm dump output/i.test(String(error.detail || ""));
}

// A freshly started host-side hdc server can see the target before the device
// finishes authorizing its new key (the handshake may take a few seconds).
// Wait for a bounded window so a cold `state` refresh does not report unknown.
function waitForDeviceReady(devBin, requested) {
  const rawBudget = process.env.OHOS_APP_DEVICE_WAIT_MS;
  const parsedBudget = rawBudget === undefined || rawBudget === "" ? 8000 : Number(rawBudget);
  const budgetMs = Number.isFinite(parsedBudget) ? parsedBudget : 8000;
  if (budgetMs <= 0) return false;
  const parsedDelay = Number(process.env.OHOS_APP_DEVICE_RETRY_DELAY_MS);
  const delayMs = Number.isFinite(parsedDelay) ? Math.max(10, parsedDelay) : 400;
  const deadline = Date.now() + budgetMs;
  for (;;) {
    const args = ["diagnose", "--json"];
    if (requested) args.push("--device", requested);
    const result = spawnSync(devBin, args, { encoding: "utf8", timeout: 30000 });
    let diag = null;
    try { diag = JSON.parse((result.stdout || "").trim().split("\n").pop()); } catch {}
    if (result.status === 0 && diag && diag.ok === true) return true;
    const code = String((diag && diag.code) || "");
    const text = `${(diag && diag.summary) || ""} ${(diag && diag.detail) || ""}`;
    const waitable = /^(?:DEVICE_UNAUTHORIZED|DEVICE_AUTHORIZATION_PENDING|HDC_LOCAL_CONNECT_FAILED|HDC_LOCAL_CONNECT_TIMEOUT|HDC_TIMEOUT)$/.test(code) ||
      /unauthor|授权/i.test(text);
    if (!waitable || (diag && diag.retryable === false)) return false;
    const remaining = deadline - Date.now();
    if (remaining <= 0) return false;
    sleep(Math.min(delayMs, remaining));
  }
}

function selectDevice(devBin, requested) {
  if (requested) return requested;
  const devices = deviceList(devBin);
  if (devices.length === 0) return "local";
  if (devices.length > 1) fail("ERR_INVALID_REQUEST", `multiple devices connected; pass --device (found ${devices.length})`);
  return devices[0];
}

function hapSigningEnv(hapBin, profileName) {
  const env = sanitizedEnv();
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

function executableOnPath(command) {
  if (!command) return false;
  if (command.includes("/") || path.isAbsolute(command)) {
    try { fs.accessSync(command, fs.constants.X_OK); return fs.statSync(command).isFile(); }
    catch { return false; }
  }
  for (const dir of (process.env.PATH || "").split(path.delimiter)) {
    if (!dir) continue;
    const candidate = path.join(dir, command);
    try { fs.accessSync(candidate, fs.constants.X_OK); if (fs.statSync(candidate).isFile()) return true; }
    catch { /* keep searching */ }
  }
  return false;
}

function writableDirectory(dir) {
  let probe = path.resolve(dir);
  while (!fs.existsSync(probe)) {
    const parent = path.dirname(probe);
    if (parent === probe || parent === path.parse(probe).root) return true;
    probe = parent;
  }
  try { fs.accessSync(probe, fs.constants.W_OK); return true; }
  catch { return false; }
}

function makeCheck(id, title, status, summary, extra = {}) {
  const item = { id, title, status, summary };
  if (extra.code) item.code = extra.code;
  if (extra.detail) item.detail = extra.detail;
  if (extra.fix) item.fix = extra.fix;
  if (extra.retryable !== undefined) item.retryable = extra.retryable;
  return item;
}

function runDeviceDiagnose(devBin, device) {
  if (!fs.existsSync(devBin)) return null;
  const args = ["diagnose", "--json"];
  if (device) args.push("--device", device);
  const res = spawnSync(devBin, args, { encoding: "utf8", timeout: 120000, env: sanitizedEnv() });
  if (res.error) return null;
  const doc = lastNdjson(res.stdout);
  if (!doc || doc.command !== "diagnose" || typeof doc.ok !== "boolean") return null;
  return doc;
}

function runHapDoctor(hapBin, profileName) {
  if (!fs.existsSync(hapBin) || !profileName) return null;
  const res = spawnSync(hapBin, ["doctor", "--profile", profileName, "--check-auth"], {
    encoding: "utf8", timeout: 60000, env: sanitizedEnv(),
  });
  if (res.error) return null;
  const doc = lastNdjson(res.stdout);
  if (!doc || doc.protocol_version !== 1 || !Object.hasOwn(doc, "profile")) return null;
  return doc;
}

const DEFAULT_AUTH_FIX = {
  kind: "command", command: "ohos-hap auth login",
  steps: [
    "首次安装需要登录华为开发者账号并生成调试签名 profile",
    "在终端运行 ohos-hap auth login，按提示在浏览器完成登录",
    "登录后重新运行 ohos-app install <应用>",
  ],
};

function deviceCheckFromDiagnose(diag) {
  const status = diag.ok ? "ok" : (diag.status === "failed" ? "failed" : "action_required");
  let summary = diag.summary || (diag.ok ? "设备连接正常" : "设备连接异常");
  if (diag.ok && diag.device) {
    summary = `设备 ${diag.device} 已连接${diag.target_kind === "local" ? "（本机）" : ""}`;
  }
  return makeCheck("device.connect", "调试设备连接", status, summary, {
    code: diag.code || null,
    detail: diag.detail || null,
    fix: diag.fix || null,
    retryable: diag.retryable !== false,
  });
}

function signingChecksFromDoctor(hapDoc, profileName) {
  const checks = [];
  const tools = hapDoc.tools || {};
  for (const tool of ["node", "unzip", "bash"]) {
    if (tools[tool] === false) {
      checks.push(makeCheck(`toolchain.hap-${tool}`, `签名工具 ${tool}`, "failed", "签名组件缺少必需工具", {
        code: "HAP_TOOL_MISSING",
        fix: { kind: "command", command: "brew reinstall social4hyq/core/ohos-hap", steps: [`重新安装 ohos-hap 以补齐 ${tool}`] },
        retryable: true,
      }));
    }
  }
  const profile = hapDoc.profile;
  const auth = hapDoc.auth || { state: "not-checked" };
  let profileMissing = false;
  let profileExpired = false;
  if (profile) {
    if (!profile.exists) {
      profileMissing = true;
      const authFix = auth.fix || DEFAULT_AUTH_FIX;
      if (auth.state === "logged-in") {
        checks.push(makeCheck("signing.profile", "签名 Profile", "ok", "登录状态正常，将在安装时自动创建签名 profile"));
      } else if (auth.code === "HAP_AUTH_REQUIRED" || auth.state === "not-logged-in") {
        checks.push(makeCheck("signing.auth", "华为开发者账号登录", "action_required",
          "首次安装需要登录华为开发者账号", {
            code: "HAP_AUTH_REQUIRED", detail: auth.detail || "尚未登录华为开发者账号",
            fix: authFix, retryable: true,
          }));
      } else if (auth.state === "unavailable" || auth.code === "HAP_AUTH_UNAVAILABLE") {
        checks.push(makeCheck("signing.auth", "华为开发者账号登录", "action_required",
          "无法检查华为开发者账号登录状态", {
            code: "HAP_AUTH_UNAVAILABLE", detail: auth.detail || null,
            fix: auth.fix || null, retryable: true,
          }));
      } else {
        checks.push(makeCheck("signing.profile", "签名 Profile", "action_required",
          "尚未配置签名 profile", {
            code: "HAP_PROFILE_MISSING", detail: `未找到签名 profile「${profileName}」`,
            fix: authFix, retryable: true,
          }));
      }
    } else if (profile.p7b_expired === true) {
      profileExpired = true;
      const first = (profile.problems || []).find((p) => p.code === "HAP_PROFILE_EXPIRED") ||
        (profile.problems || [])[0] || {};
      if (profile.kind === "vendor-debug") {
        if (auth.state === "logged-in") {
          checks.push(makeCheck("signing.profile", "签名 Profile", "ok",
            `profile ${profileName} 调试证书已过期，将在安装时自动刷新`));
        } else if (auth.code === "HAP_AUTH_REQUIRED" || auth.state === "not-logged-in") {
          checks.push(makeCheck("signing.auth", "华为开发者账号登录", "action_required",
            `profile ${profileName} 调试证书已过期，刷新前需要先登录华为开发者账号`, {
              code: "HAP_AUTH_REQUIRED", detail: auth.detail || "尚未登录华为开发者账号",
              fix: auth.fix || DEFAULT_AUTH_FIX, retryable: true,
            }));
        } else {
          checks.push(makeCheck("signing.profile", "签名 Profile", "action_required",
            `profile ${profileName} 调试证书已过期`, {
              code: "HAP_PROFILE_EXPIRED", detail: first.detail || null,
              fix: first.fix || DEFAULT_AUTH_FIX, retryable: true,
            }));
        }
      } else {
        checks.push(makeCheck("signing.profile", "签名 Profile", "action_required",
          `profile ${profileName} 签名证书（p7b）已过期`, {
            code: "HAP_PROFILE_EXPIRED", detail: first.detail || null,
            fix: first.fix || null, retryable: true,
          }));
      }
    } else if (profile.ready) {
      checks.push(makeCheck("signing.profile", "签名 Profile", "ok", `profile ${profileName} 就绪`));
      if (typeof profile.p7b_expires_in_days === "number" && profile.p7b_expires_in_days >= 0 && profile.p7b_expires_in_days <= 7) {
        checks.push(makeCheck("signing.expiry", "签名 Profile 有效期", "warn",
          `profile ${profileName} 将在 ${profile.p7b_expires_in_days} 天内过期`));
      }
      if (auth.state === "not-logged-in") {
        checks.push(makeCheck("signing.auth", "华为开发者账号登录", "warn",
          "未登录华为开发者账号（当前签名材料可用；刷新 ACL 权限时需要登录）", {
            code: "HAP_AUTH_REQUIRED", detail: auth.detail || null,
            fix: auth.fix || DEFAULT_AUTH_FIX, retryable: true,
          }));
      } else if (auth.state === "unavailable") {
        checks.push(makeCheck("signing.auth", "华为开发者账号登录", "warn",
          "暂时无法确认华为开发者账号登录状态", {
            code: "HAP_AUTH_UNAVAILABLE", detail: auth.detail || null, fix: auth.fix || null,
          }));
      }
    } else {
      const first = (profile.problems || [])[0] || {};
      checks.push(makeCheck("signing.profile", "签名 Profile", "action_required",
        `profile ${profileName} 配置不完整`, {
          code: first.code || profile.code || "HAP_PROFILE_INVALID",
          detail: first.detail || null, fix: first.fix || null, retryable: true,
        }));
    }
  }
  return { checks, profileMissing, profileExpired, profileKind: profile?.kind || null };
}

function descriptorPermissionNames(doc, dir, variant) {
  const names = new Set();
  const variantName = variant || doc.variants?.default || "basic";
  const variantDef = doc.variants?.definitions?.[variantName];
  // module-overlay.cjs replaces module.json wholesale with the overlay, so
  // the selected variant's permissions are the overlay's (not a union with base).
  if (variantDef?.module_overlay) {
    try {
      let overlay = resolvePath(dir, variantDef.module_overlay);
      if (!fs.existsSync(overlay) && !variantDef.module_overlay.includes("/")) {
        const adjacent = resolvePath(path.dirname(dir), variantDef.module_overlay);
        if (fs.existsSync(adjacent)) overlay = adjacent;
      }
      if (fs.existsSync(overlay)) {
        const manifest = JSON.parse(fs.readFileSync(overlay, "utf8"));
        const moduleDoc = manifest.module || manifest;
        if (Array.isArray(moduleDoc.requestPermissions)) {
          for (const p of moduleDoc.requestPermissions) if (p && p.name) names.add(p.name);
          return [...names];
        }
      }
    } catch { /* fall back to base module.json below */ }
  }
  try {
    const unsigned = resolvePath(dir, doc.artifact.path);
    const res = spawnSync("unzip", ["-p", unsigned, "module.json"], {
      encoding: "utf8", timeout: 30000, maxBuffer: 16 * 1024 * 1024,
    });
    if (res.status === 0) {
      const manifest = JSON.parse(res.stdout);
      for (const p of manifest.module?.requestPermissions || []) if (p && p.name) names.add(p.name);
    }
  } catch { /* best effort for diagnostics */ }
  return [...names];
}

function aclCoverageCheck(hapBin, profileName, profileKind, authState, doc, dir, variant) {
  const permissions = descriptorPermissionNames(doc, dir, variant);
  const res = spawnSync(hapBin, ["profile", "acl-covers", profileName, "--permissions", permissions.join(",")], {
    encoding: "utf8", timeout: 30000, env: sanitizedEnv(),
  });
  if (res.status !== 0) return null;
  const verdict = lastNdjson(res.stdout);
  if (!verdict || typeof verdict.covers !== "boolean") return null;
  if (verdict.covers) {
    const required = verdict.acl_required || [];
    return makeCheck("signing.acl", "ACL 权限覆盖", "ok",
      required.length > 0 ? `profile ${profileName} 已覆盖所需 ACL 权限` : "应用无需额外 ACL 权限");
  }
  const missing = (verdict.missing_acls || []).join(", ");
  if (profileKind === "external-material") {
    return makeCheck("signing.acl", "ACL 权限覆盖", "action_required",
      "外置签名 profile 未覆盖所需 ACL 权限", {
        code: "HAP_PROFILE_ACL_MISSING",
        detail: missing ? `缺少：${missing}` : "外置签名 profile 的 allowed-acls 不足",
        fix: {
          kind: "manual",
          steps: [
            `更新 p7b Provisioning Profile，使 acls.allowed-acls 包含${missing ? `：${missing}` : " HAP 所需的 ACL 权限"}`,
            "external-material 模式不会自动替换你的证书与 p7b",
            "完成后重新运行 ohos-app install <应用>",
          ],
        },
        retryable: true,
      });
  }
  if (authState === "logged-in") {
    return makeCheck("signing.acl", "ACL 权限覆盖", "ok",
      "将在安装时自动刷新签名 profile 的 ACL 权限", {
        detail: missing ? `当前缺少：${missing}` : null,
      });
  }
  return makeCheck("signing.acl", "ACL 权限覆盖", "action_required",
    "需要刷新 ACL 签名 profile，请先登录华为开发者账号", {
      code: "HAP_AUTH_REQUIRED", detail: missing ? `缺少：${missing}` : null,
      fix: DEFAULT_AUTH_FIX, retryable: true,
    });
}

function hdcVersionProbe() {
  const bin = process.env.HDC || process.env.OHOS_DEVICE_HDC || "hdc";
  const res = spawnSync(bin, ["-v"], { encoding: "utf8", timeout: 5000 });
  if (res.error && (res.error.code === "ENOENT" || /not found/i.test(res.error.message || ""))) return false;
  return !res.error;
}

function collectDoctorChecks({ id, device, hapBin, devBin, variant }) {
  const checks = [];
  const tools = {
    "ohos-hap": fs.existsSync(hapBin),
    "ohos-device": fs.existsSync(devBin),
    hdc: hdcVersionProbe(),
    node: true,
    zip: executableOnPath("zip"),
    unzip: executableOnPath("unzip"),
  };
  if (!tools["ohos-hap"]) {
    checks.push(makeCheck("toolchain.ohos-hap", "ohos-hap 签名组件", "failed", "未找到 ohos-hap", {
      code: "OHOS_HAP_MISSING", detail: hapBin,
      fix: { kind: "command", command: "brew reinstall social4hyq/core/ohos-hap" }, retryable: true,
    }));
  }
  if (!tools["ohos-device"]) {
    checks.push(makeCheck("toolchain.ohos-device", "ohos-device 设备组件", "failed", "未找到 ohos-device", {
      code: "OHOS_DEVICE_MISSING", detail: devBin,
      fix: { kind: "command", command: "brew reinstall social4hyq/core/ohos-device" }, retryable: true,
    }));
  }
  if (!tools.zip) {
    checks.push(makeCheck("toolchain.zip", "zip 工具", "failed", "未找到 zip", {
      code: "TOOL_MISSING", fix: { kind: "command", command: "brew install zip" }, retryable: true,
    }));
  }
  if (!tools.unzip) {
    checks.push(makeCheck("toolchain.unzip", "unzip 工具", "failed", "未找到 unzip", {
      code: "TOOL_MISSING", fix: { kind: "command", command: "brew install unzip" }, retryable: true,
    }));
  }
  const configRoot = hostConfigRoot();
  const configOk = writableDirectory(configRoot);
  const sandboxXdg = process.env.XDG_CONFIG_HOME && !hostEnvPath("XDG_CONFIG_HOME");
  checks.push(makeCheck("config.path", "配置目录", configOk ? "ok" : "failed",
    configOk ? `${configRoot} 可写` : `${configRoot} 不可写`, {
      code: configOk ? null : "CONFIG_UNWRITABLE",
      detail: sandboxXdg ? `已忽略沙箱内的 XDG_CONFIG_HOME=${process.env.XDG_CONFIG_HOME}，使用 ${configRoot}` : null,
      fix: configOk ? null : {
        kind: "manual",
        steps: [`确认目录 ${configRoot} 存在且当前用户有写权限`, `或设置 XDG_CONFIG_HOME 指向可写目录后重试`],
      },
      retryable: true,
    }));

  let devDiag = null;
  if (tools["ohos-device"]) {
    devDiag = runDeviceDiagnose(devBin, device);
    if (devDiag) checks.push(deviceCheckFromDiagnose(devDiag));
    else checks.push(makeCheck("device.connect", "调试设备连接", "skipped",
      "当前 ohos-device 不支持 diagnose，请更新 ohos-device 后重试", { retryable: false }));
  }

  let hapDoc = null;
  let signing = { checks: [], profileMissing: false, profileKind: null };
  let profileName = null;
  if (id) {
    const { doc, dir } = loadDescriptor(shortToId(id));
    profileName = doc.signing_profile || doc.id.split("/").pop();
    if (tools["ohos-hap"]) {
      hapDoc = runHapDoctor(hapBin, profileName);
      if (hapDoc) {
        signing = signingChecksFromDoctor(hapDoc, profileName);
        if (hapDoc.profile?.exists && hapDoc.profile.ready) {
          const aclCheck = aclCoverageCheck(hapBin, profileName, hapDoc.profile.kind,
            hapDoc.auth?.state, doc, dir, variant);
          if (aclCheck) signing.checks.push(aclCheck);
        }
      } else {
        checks.push(makeCheck("signing.profile", "签名 Profile", "skipped",
          "当前 ohos-hap 不支持 doctor，请更新 ohos-hap 后重试", { retryable: false }));
      }
    }
  }
  checks.push(...signing.checks);
  const ready = checks.every((c) => c.status === "ok" || c.status === "skipped" || c.status === "warn");
  return { checks, tools, devDiag, hapDoc, profileName, profileMissing: signing.profileMissing,
    profileExpired: signing.profileExpired, profileKind: signing.profileKind, configRoot, ready };
}

function printChecklist(checks, write = (line) => process.stdout.write(line)) {
  for (const c of checks) {
    const icon = c.status === "ok" ? "✓" : c.status === "warn" ? "!" : c.status === "skipped" ? "-" : "✗";
    write(`[${icon}] ${c.title}${c.summary ? `：${c.summary}` : ""}\n`);
    if (c.status !== "ok") {
      if (c.detail) write(`    ${c.detail}\n`);
      formatFix(c.fix, write);
    }
  }
}

function waitForLine(prompt) {
  process.stderr.write(prompt);
  const buf = Buffer.alloc(1);
  const bytes = [];
  try {
    for (let i = 0; i < 4096; i += 1) {
      const n = fs.readSync(0, buf, 0, 1, null);
      if (n <= 0) break;
      if (buf[0] === 10) break;
      if (buf[0] !== 13) bytes.push(buf[0]);
    }
    return Buffer.from(bytes).toString("utf8").trim();
  } catch { return null; }
}

// Make sure the signing profile allows every ACL-level permission the assembled
// HAP requests. Delegates the ACL-level judgement to ohos-hap (which reads the
// SDK's PermissionDefinitions and the profile's p7b) — ohos-app does not read
// p7b internals itself. If the profile is missing or insufficient, refresh it
// against the assembled HAP, which carries the ACL permissions in its module.json.
function ensureAclProfile(hapBin, profileName, assembledHap, bundleId, doc, { onRefresh, profileKind, forceRefresh } = {}) {
  const env = sanitizedEnv();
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
  if (!forceRefresh && verdict && verdict.covers === true && profileBundle() === bundleId) return;

  if (profileKind === "external-material") {
    const missing = (verdict && verdict.missing_acls) || [];
    failDetailed("HAP_PROFILE_ACL_MISSING",
      `签名 profile ${profileName} 不包含 HAP 所需的 ACL 权限${missing.length ? `：${missing.join(", ")}` : ""}`, {
        stage: "sign",
        fix: {
          kind: "manual",
          steps: [
            "当前使用 external-material 签名材料，自动刷新不会替换你的证书与 p7b",
            `更新 p7b Provisioning Profile，使 acls.allowed-acls 包含所需的 ACL 权限${missing.length ? `（${missing.join(", ")}）` : ""}`,
            "或重新执行 ohos-hap profile add <名称> 配置覆盖 ACL 的签名材料",
            "完成后重新运行 ohos-app install <应用>",
          ],
        },
      });
  }

  const projectDir = process.env.OHOS_APP_SIGN_PROJECT ||
    path.join(process.env.HOME || "", "opencode", `${profileName}-sign-project`);
  if (onRefresh) onRefresh();
  const rr = spawnSync(hapBin, ["profile", "refresh", profileName, "--hap", assembledHap,
    "--bundle-id", bundleId, "--project", projectDir],
    { encoding: "utf8", timeout: 600000, env });
  const refreshText = `${rr.stdout || ""}${rr.stderr || ""}`;
  if (rr.status !== 0) {
    if (humanOutput) {
      if (rr.stdout) process.stdout.write(rr.stdout);
      if (rr.stderr) process.stderr.write(rr.stderr);
    }
    if (/login required|not logged in|未登录|ERR_VENDOR_AUTH_REQUIRED/i.test(refreshText)) {
      failDetailed("HAP_AUTH_REQUIRED", `刷新签名 profile ${profileName} 需要先登录华为开发者账号`, {
        stage: "sign", fix: DEFAULT_AUTH_FIX,
      });
    }
    const tail = refreshText.trim().split("\n").slice(-4).join(" | ");
    failDetailed("ERR_SIGN_FAILED",
      `ohos-hap profile refresh failed for ACL permissions (${profileName})${tail ? `：${tail}` : ""}`, {
        stage: "sign",
        fix: {
          kind: "manual",
          steps: [
            "检查网络连接与系统时间是否正确",
            `运行 ohos-hap auth status 确认登录状态，必要时执行 ohos-hap auth login`,
            `运行 ohos-hap doctor --profile ${profileName} --check-auth 查看签名环境`,
            "完成后重新运行 ohos-app install <应用>",
          ],
        },
      });
  }

  verdict = covered();
  if (!verdict || verdict.covers !== true || profileBundle() !== bundleId) {
    failDetailed("ERR_SIGN_FAILED", `signing profile ${profileName} still does not match ${bundleId} after refresh`, {
      stage: "sign",
      fix: {
        kind: "manual",
        steps: [
          `运行 ohos-hap profile acl-covers ${profileName} --hap <HAP> 检查 ACL 覆盖情况`,
          "确认 bundle id 与签名 profile 一致后重试",
        ],
      },
    });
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
function compareVersionNames(left, right) {
  const parse = (value) => {
    if (typeof value !== "string") return null;
    const trimmed = value.trim();
    if (!trimmed) return null;
    const parts = trimmed.split(".");
    if (parts.some((part) => !/^\d+$/.test(part))) return null;
    return parts.map((part) => Number(part));
  };
  const a = parse(left);
  const b = parse(right);
  if (!a || !b) return 0;
  const length = Math.max(a.length, b.length);
  for (let i = 0; i < length; i += 1) {
    const diff = (a[i] || 0) - (b[i] || 0);
    if (diff !== 0) return diff > 0 ? 1 : -1;
  }
  return 0;
}

// Order the on-device build against the delivered HAP: 1 when the device is
// newer, -1 when it is older or differs ambiguously, 0 when identical.
// versionCode is authoritative; versionName only breaks ties or orders builds
// whose versionCode is missing.
function compareDeploymentVersion(device, delivered) {
  const deviceCode = Number.isInteger(device.version_code) ? device.version_code : null;
  const deliveredCode = Number.isInteger(delivered.version_code) ? delivered.version_code : null;
  if (deviceCode !== null && deliveredCode !== null && deviceCode !== deliveredCode) {
    return deviceCode > deliveredCode ? 1 : -1;
  }
  const byName = compareVersionNames(device.version_name, delivered.version_name);
  if (byName !== 0) return byName;
  if (deviceCode !== deliveredCode || device.version_name !== delivered.version_name) return -1;
  return 0;
}

function deploymentVariant(doc, deployed, device, requested) {
  const defaultVariant = doc.variants?.default || "basic";
  if (requested === "default") return defaultVariant;
  if (requested) return requested;
  return deploymentOn(deployed, device)?.variant || defaultVariant;
}

function deploymentState(doc, dir, devBin, device, deployed) {
  const bundle = doc.artifact.bundle_id;
  const delivered = probeHapIdentity(resolvePath(dir, doc.artifact.path), bundle);
  const query = deviceQuery(devBin, bundle, device);
  const deviceVersion = query.installed === true
    ? { version_name: query.version_name, version_code: query.version_code } : null;
  const distributionType = typeof query.distribution_type === "string" ? query.distribution_type : null;
  const provisionType = typeof query.provision_type === "string" ? query.provision_type : null;
  const isSideloadRelease = distributionType === "developer_id" || provisionType === "release";
  const recordedSha = deploymentOn(deployed, device)?.artifact_sha256;
  const artifactMatched = typeof recordedSha === "string" ? doc.artifact.sha256 === recordedSha : null;
  let state = "unknown";
  let reason = null;
  if (query.installed === false) {
    state = "not_installed";
    reason = "not_installed";
  } else if (query.installed === true) {
    if (isSideloadRelease) {
      state = "sideload_installed";
      reason = "sideload_installed";
    } else {
      state = "installed";
      if (delivered && deviceVersion.version_code !== null) {
        const order = compareDeploymentVersion(deviceVersion, delivered);
        if (order > 0) {
          state = "device_newer";
          reason = "device_newer";
        } else if (order < 0) {
          state = "update_available";
          reason = "version_changed";
        } else if (artifactMatched === false) {
          state = "update_available";
          reason = "artifact_changed";
        }
      }
    }
  }
  return { id: doc.id, bundle_id: bundle,
    delivered: delivered ? { version_name: delivered.version_name, version_code: delivered.version_code } : null,
    installed: query.installed, device: deviceVersion,
    distribution_type: distributionType, provision_type: provisionType,
    running: typeof query.running === "boolean" ? query.running : null,
    variant: doc.variants ? deploymentVariant(doc, deployed, device) : null,
    state, reason, artifact_matched: artifactMatched, error: query.error || null };
}

function cmdState(o) {
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  const requested = o._[1];
  const entries = requested ? [loadDescriptor(shortToId(requested))]
    : enumerateDescriptors().map(readDescriptorEntry);
  const ledger = entries.length ? loadDeploymentLedger() : {};
  if (entries.length > 0) ensureDeviceConnected(devBin);
  let warmed = false;
  const apps = [];
  for (const { doc, dir } of entries) {
    let app = deploymentState(doc, dir, devBin, o.device, ledger[doc.id]);
    if (!warmed && app.installed === null && isTransientDeviceQueryError(app.error)) {
      warmed = true;
      if (waitForDeviceReady(devBin, o.device)) {
        app = deploymentState(doc, dir, devBin, o.device, ledger[doc.id]);
      }
    }
    apps.push(app);
  }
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
      variant: deploymentVariant(doc, ledger[doc.id], device, o.variant),
      artifact_matched: app.artifact_matched, delivered: app.delivered, device: app.device });
  }

  const pending = apps.filter((app) => app.action === "install").length;
  const pendingApps = apps.filter((app) => app.action === "install");
  const newerApps = apps.filter((app) => app.state === "device_newer");
  const sideloadApps = apps.filter((app) => app.state === "sideload_installed");
  const upToDate = apps.filter((app) => app.action === "skip" && app.state !== "device_newer" && app.state !== "sideload_installed").length;
  const summarySuffix = `${newerApps.length ? `, ${newerApps.length} device newer` : ""}${sideloadApps.length ? `, ${sideloadApps.length} sideload` : ""}`;
  const short = (id) => id.split("/").pop();
  const detail = (app) => {
    if (app.reason === "artifact_changed") return " (artifact_changed)";
    if (app.reason === "version_changed") {
      const from = app.device?.version_name || "?";
      const to = app.delivered?.version_name || "?";
      return ` (${from} -> ${to}, version_changed)`;
    }
    if (app.reason === "device_newer") {
      const delivered = app.delivered?.version_name || "?";
      const installed = app.device?.version_name || "?";
      return ` (${installed} on device, delivered ${delivered}, device_newer)`;
    }
    if (app.state === "not_installed") return " (not installed)";
    return "";
  };

  if (!o.json) {
    const noun = apps.length === 1 ? "app" : "apps";
    if (o.dry_run) {
      progress(`==> Syncing ${apps.length} installed desktop ${noun} (dry run)`);
      progress(`==> ${pending} pending, ${upToDate} up to date${summarySuffix}`);
      if (pending > 0) progress(`==> Pending: ${pendingApps.map((app) => short(app.id)).join(", ")}`);
      if (newerApps.length > 0) {
        progress(`==> Device newer (skipped): ${newerApps.map((app) => short(app.id)).join(", ")}`);
      }
      if (sideloadApps.length > 0) {
        progress(`==> Sideload installed (skipped): ${sideloadApps.map((app) => short(app.id)).join(", ")}`);
      }
      if (pending === 0) {
        if (newerApps.length > 0) {
          progress("==> Upgrade the local formula for device-newer apps");
        } else if (sideloadApps.length > 0) {
          progress("==> Update sideload apps via .app package (or uninstall before switching to ohos-app)");
        } else {
          progress("==> Everything is up to date");
        }
      }
      let index = 0;
      for (const app of apps) {
        if (app.action !== "install") continue;
        index += 1;
        const verb = app.state === "update_available" ? "Would update" : "Would install";
        progress(`==> [${index}/${pending}] ${verb} ${short(app.id)}${detail(app)}`);
      }
      progress(`==> Dry run: ${pending} pending, ${upToDate} up to date${summarySuffix}`);
      return;
    }

    progress(`==> Syncing ${apps.length} installed desktop ${noun}`);
    progress(`==> ${pending} pending, ${upToDate} up to date${summarySuffix}`);
    if (pending > 0) progress(`==> Pending: ${pendingApps.map((app) => short(app.id)).join(", ")}`);
    if (newerApps.length > 0) {
      progress(`==> Device newer (skipped): ${newerApps.map((app) => short(app.id)).join(", ")}`);
    }
    if (sideloadApps.length > 0) {
      progress(`==> Sideload installed (skipped): ${sideloadApps.map((app) => short(app.id)).join(", ")}`);
    }
    if (pending === 0) {
      if (newerApps.length > 0) {
        progress("==> Upgrade the local formula for device-newer apps");
      } else if (sideloadApps.length > 0) {
        progress("==> Update sideload apps via .app package (or uninstall before switching to ohos-app)");
      } else {
        progress("==> Everything is up to date");
      }
    } else {
      let index = 0;
      const interactiveSync = !o.no_prompt &&
        !!(process.stdin && process.stdin.isTTY) && !!(process.stdout && process.stdout.isTTY);
      for (const app of apps) {
        if (app.action !== "install") continue;
        index += 1;
        const verb = app.state === "update_available" ? "Updating" : "Installing";
        progress(`==> [${index}/${pending}] ${verb} ${short(app.id)}${detail(app)}`);
        cmdInstall({ _: ["install", app.id], device, variant: app.variant, ensure_acl: true,
          human: true, guided: interactiveSync, no_prompt: o.no_prompt,
          progress_prefix: `[${index}/${pending}]` });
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
    cmdInstall({ _: ["install", app.id], device, variant: app.variant, ensure_acl: true });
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
function classifySignFailure(text, profileName, status) {
  const raw = (text || "").trim();
  const tail = raw.split("\n").slice(-4).join(" | ");
  if (/no signing profiles at/i.test(raw)) {
    return {
      code: "HAP_PROFILE_MISSING",
      detail: `尚未配置签名 profile「${profileName}」`,
      fix: DEFAULT_AUTH_FIX,
    };
  }
  if (/unknown signing profile/i.test(raw)) {
    return {
      code: "HAP_PROFILE_MISSING",
      detail: `未找到签名 profile「${profileName}」`,
      fix: DEFAULT_AUTH_FIX,
    };
  }
  if (/ERR_VENDOR_AUTH_REQUIRED|Huawei Developer login required|not logged in|未登录/i.test(raw)) {
    return {
      code: "HAP_AUTH_REQUIRED", detail: "签名需要先登录华为开发者账号", fix: DEFAULT_AUTH_FIX,
    };
  }
  if (/no hap-sign-tool configured/i.test(raw)) {
    return {
      code: "HAP_SIGNER_MISSING", detail: "找不到 hap-sign-tool 可执行文件",
      fix: {
        kind: "command", command: "brew reinstall social4hyq/core/ohos-hap",
        steps: [
          "重新安装 ohos-hap 以恢复签名工具",
          "或设置环境变量 HAP_SIGN_TOOL=/path/to/hap-sign-tool 后重试",
        ],
      },
    };
  }
  if (/file not found|password env var not set|secret file not found|no password ref/i.test(raw)) {
    return {
      code: "HAP_PROFILE_INVALID", detail: `签名 profile「${profileName}」不完备${tail ? `：${tail}` : ""}`,
      fix: {
        kind: "manual",
        steps: [
          `运行 ohos-hap doctor --profile ${profileName} --check-auth 查看缺失的签名材料或密码引用`,
          "修复 profile 材料、密码环境变量或文件后重试",
        ],
      },
    };
  }
  return {
    code: "ERR_SIGN_FAILED",
    detail: `ohos-hap sign failed${tail ? `：${tail}` : `（status=${status}）`}`,
    fix: {
      kind: "manual",
      steps: [
        `运行 ohos-hap doctor --profile ${profileName} --check-auth 查看签名环境`,
        "确认登录状态、网络、系统时间与签名材料后重试",
      ],
    },
  };
}

function classifyInstallFailure(detail, appShort) {
  const text = detail || "";
  if (/grant request permissions|9568289|CUSTOM_SANDBOX|READ_WRITE_USER_FILE/i.test(text)) {
    return {
      code: "ERR_ACL_NOT_GRANTED",
      detail: `设备拒绝安装：签名 profile 缺少 HAP 所需的 ACL 权限（${text}）`,
      fix: {
        kind: "command", command: `ohos-app install ${appShort}`,
        steps: [
          "当前签名 profile 未覆盖 HAP 的 ACL 权限（如 CUSTOM_SANDBOX / READ_WRITE_USER_FILE）",
          "重新运行 ohos-app install 会自动刷新签名 profile",
          "如果刷新失败，先执行 ohos-hap auth login 登录华为开发者账号",
        ],
      },
    };
  }
  if (/signature|sign.*(fail|error)|certificate|verify code|9568393/i.test(text)) {
    return {
      code: "ERR_SIGNATURE_MISMATCH",
      detail: `设备签名校验失败：${text}`,
      fix: {
        kind: "manual",
        steps: [
          "设备上可能已安装同 bundle 但使用不同签名（如侧载 .app 与本机 debug 证书）的版本",
          "跨渠道切换会清除沙箱内的应用数据（userData），请先确认或备份重要数据",
          `确认可以清除旧版数据后，先执行 ohos-app uninstall ${appShort} --purge 再重试`,
          "或继续使用与设备上已有应用相同渠道/相同的签名材料安装",
        ],
      },
    };
  }
  if (/downgrade|version.*(lower|too low)|versioncode/i.test(text)) {
    return {
      code: "ERR_VERSION_DOWNGRADE",
      detail: `设备拒绝降级安装：${text}`,
      fix: {
        kind: "manual",
        steps: [
          "设备上已安装更高 versionCode 的同一应用",
          `升级 formula 后重试，或先执行 ohos-app uninstall ${appShort} 再安装`,
        ],
      },
    };
  }
  if (/no space|insufficient|storage|disk full|空间不足/i.test(text)) {
    return {
      code: "ERR_STORAGE_FULL",
      detail: `设备存储空间不足：${text}`,
      fix: { kind: "manual", steps: ["清理设备存储空间后重新执行 ohos-app install <应用>"] },
    };
  }
  if (/not allow|not permitted|policy|纯净|仅允许|sideload|enterprise|mdm|安装管控/i.test(text)) {
    return {
      code: "ERR_INSTALL_POLICY",
      detail: `设备安装策略阻止了安装：${text}`,
      fix: {
        kind: "manual",
        steps: [
          "检查设备是否开启纯净模式/未知来源安装限制，按系统提示允许本次安装",
          "企业设备请联系 IT 管理员确认应用安装管控策略允许该 HAP",
          "完成后重新执行 ohos-app install <应用>",
        ],
      },
    };
  }
  return {
    code: "ERR_INSTALL_FAILED",
    detail: text ? `设备安装失败：${text}` : "ohos-device install failed",
    fix: {
      kind: "manual",
      steps: [
        `运行 ohos-app doctor ${appShort} 查看环境检查结果`,
        "检查设备存储空间、系统版本与安装管控策略后重试",
      ],
    },
  };
}

function cmdInstall(o) {
  const id = o._[1]; if (!id) fail("ERR_INVALID_REQUEST", "install needs <id>");
  const human = o.human === true;
  const label = o.progress_prefix ? `==> ${o.progress_prefix} ` : "==> ";
  const status = (msg) => { if (human) progress(`${label}${msg}`); };
  const canonicalId = shortToId(id);
  let entry = findDescriptor(canonicalId);
  if (!entry && human) {
    const formulaName = canonicalId.split("/").pop();
    const brewBin = process.env.OHOS_APP_BREW_BIN || path.join(prefix(), "bin/brew");
    if (/^[a-z0-9][a-z0-9._-]*-desktop$/.test(formulaName) && fs.existsSync(brewBin)) {
      status(`Formula ${canonicalId} not installed; running brew install ${canonicalId}`);
      const br = spawnSync(brewBin, ["install", canonicalId], {
        stdio: "inherit", env: sanitizedEnv(), timeout: 600000,
      });
      if (br.status !== 0) {
        failDetailed("ERR_FORMULA_INSTALL_FAILED", `brew install ${canonicalId} failed (status=${br.status})`, {
          stage: "preflight",
          fix: {
            kind: "command", command: `brew install ${canonicalId}`,
            steps: [`手动运行 brew install ${canonicalId} 查看安装失败原因`, "成功后重新运行 ohos-app install"],
          },
        });
      }
      entry = findDescriptor(canonicalId);
    }
  }
  if (!entry) fail("ERR_INVALID_REQUEST", `no installed desktop formula for id: ${canonicalId}`);
  const { doc, dir } = entry;

  const unsigned = resolvePath(dir, doc.artifact.path);
  const unsignedSha = sha256File(unsigned);
  if (unsignedSha !== doc.artifact.sha256) fail("ERR_INVALID_REQUEST", "unsigned HAP sha256 mismatch (bottle altered?)");
  const identity = hapIdentity(unsigned, doc.artifact.bundle_id);

  const hapBin = process.env.OHOS_APP_HAP_BIN || path.join(prefix(), "bin/ohos-hap");
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  if (!fs.existsSync(hapBin)) fail("ERR_BACKEND_UNAVAILABLE", `ohos-hap not found: ${hapBin}`);
  if (!fs.existsSync(devBin)) fail("ERR_BACKEND_UNAVAILABLE", `ohos-device not found: ${devBin}`);

  ensureDeviceConnected(devBin);
  const selectedDevice = selectDevice(devBin, o.device);
  const deployed = o.variant ? null : loadDeploymentLedger()[doc.id];
  const variant = deploymentVariant(doc, deployed, selectedDevice, o.variant);
  if (!Object.hasOwn(doc.variants?.definitions || {}, variant)) {
    fail("ERR_INVALID_REQUEST", `undeclared variant: ${variant}; select --variant default to use the current default`);
  }

  const profileName = o.signing_profile || doc.signing_profile || doc.id.split("/").pop();
  const interactive = o.guided !== false && human && !o.no_prompt &&
    !!(process.stdin && process.stdin.isTTY) && !!(process.stdout && process.stdout.isTTY);
  let report;
  for (;;) {
    report = collectDoctorChecks({ id: doc.id, device: o.device, hapBin, devBin, variant });
    if (human) {
      status("正在检查安装环境");
      printChecklist(report.checks, (line) => process.stdout.write(o.progress_prefix ? `${label}${line}` : line));
    }
    const blocking = report.checks.filter((c) => c.status === "action_required" || c.status === "failed");
    if (blocking.length === 0) break;
    const first = blocking[0];
    if (interactive && first.code === "HAP_AUTH_REQUIRED") {
      const answer = waitForLine("是否现在运行 ohos-hap auth login 登录华为开发者账号？[Y/n] ");
      if (answer !== null && (answer === "" || /^y(es)?$/i.test(answer))) {
        const login = spawnSync(hapBin, ["auth", "login"], { stdio: "inherit", env: sanitizedEnv() });
        if (login.status === 0) continue;
      }
    }
    if (interactive && first.retryable !== false) {
      const line = waitForLine("请按上面的提示处理完成后按回车重试（Ctrl+C 退出）...");
      if (line !== null) continue;
    }
    const checkId = String(first.id || "");
    const stage = checkId.startsWith("device") ? "device"
      : checkId.startsWith("signing") ? "sign"
        : checkId.startsWith("toolchain") ? "environment" : "preflight";
    failDetailed(first.code || "ERR_PREFLIGHT_FAILED",
      `${first.summary}${first.detail ? `：${first.detail}` : ""}`, {
        stage, fix: first.fix, checks: report.checks,
      });
  }
  const profileMissing = report.profileMissing === true;
  const profileExpired = report.profileExpired === true;
  const profileKind = report.profileKind || null;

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

  // Ensure the signing profile exists and covers ACL permissions. A module
  // overlay always carries ACL permissions, so verify it automatically instead
  // of relying on the user remembering --ensure-acl. --ensure-acl stays
  // accepted for compatibility. A completely missing profile also triggers a
  // refresh after login so every variant can self-heal.
  const signingProfileName = profileName;
  if (moduleOverlay || profileMissing || profileExpired) {
    ensureAclProfile(hapBin, signingProfileName, toSign, identity.bundle_id, doc, {
      onRefresh: () => status(profileExpired ? "Refreshing expired signing profile" : "Refreshing ACL signing profile"),
      profileKind,
      forceRefresh: profileExpired,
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
  const signEnv = hapSigningEnv(hapBin, signingProfileName);
  const sr = spawnSync(hapBin, ["sign", "--request", signReqFile, "--result", signResFile], {
    encoding: "utf8", timeout: 300000, env: signEnv,
  });
  const signText = `${sr.stdout || ""}${sr.stderr || ""}`;
  if (sr.status !== 0 || !fs.existsSync(signedOut)) {
    if (human) {
      if (sr.stdout) process.stdout.write(sr.stdout);
      if (sr.stderr) process.stderr.write(sr.stderr);
    }
    const failure = sr.status !== 0
      ? classifySignFailure(signText, signingProfileName, sr.status)
      : { code: "ERR_SIGN_FAILED", detail: "no signed HAP from ohos-hap", fix: null };
    failDetailed(failure.code, failure.detail, { stage: "sign", fix: failure.fix });
  }

  // L4 install: build InstallRequest, call ohos-device, stream its NDJSON.
  const instReq = { protocol_version: 1, method: o.method || "auto", device: selectedDevice,
    hap_path: signedOut, hap_sha256: sha256File(signedOut),
    expected: identity, wait: true };
  fs.writeFileSync(instReqFile, JSON.stringify(instReq), { mode: 0o600 });
  status(`Installing on ${selectedDevice}`);
  const ir = spawnSync(devBin, ["install", "--request", instReqFile], {
    encoding: "utf8", timeout: 600000, env: sanitizedEnv(),
  });
  if (human) {
    if (ir.status !== 0) {
      if (ir.stdout) process.stdout.write(ir.stdout);
      if (ir.stderr) process.stderr.write(ir.stderr);
    }
  } else {
    if (ir.stdout) process.stdout.write(ir.stdout);
    if (ir.stderr) process.stderr.write(ir.stderr);
  }
  const terminal = (ir.stdout || "").trim().split("\n").filter(Boolean).map((l) => {
    try { return JSON.parse(l); } catch { return null; }
  }).filter((x) => x && x.type === "install_result").pop();
  if (ir.status !== 0) {
    const detail = terminal?.error?.detail || ir.stderr?.trim() || "";
    if (!detail) failDetailed("ERR_INSTALL_FAILED", "ohos-device install failed", { stage: "install" });
    let failure = classifyInstallFailure(detail, signingProfileName);
    if (failure.code === "ERR_INSTALL_FAILED") {
      const existing = deviceQuery(devBin, identity.bundle_id, selectedDevice);
      if (existing.installed === true &&
          (existing.distribution_type === "developer_id" || existing.provision_type === "release")) {
        failure = classifyInstallFailure(
          `${detail} (signature mismatch: device has ${existing.distribution_type || "sideload"}/${existing.provision_type || "release"} build installed)`,
          signingProfileName,
        );
      }
    }
    failDetailed(failure.code, failure.detail, { stage: "install", fix: failure.fix });
  }
  if (!terminal || terminal.state !== "installed") {
    if (terminal?.error?.detail) {
      const failure = classifyInstallFailure(terminal.error.detail, signingProfileName);
      failDetailed(failure.code, failure.detail, { stage: "install", fix: failure.fix });
    }
    fail("ERR_INSTALL_FAILED", "no successful install_result from device");
  }
  updateDeploymentLedger(doc.id, {
    artifact_sha256: doc.artifact.sha256,
    ...identity,
    variant,
    device: selectedDevice,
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
  const selectedDevice = selectDevice(devBin, o.device);
  args.push("--device", selectedDevice);
  if (o.purge) args.push("--purge");
  const r = spawnSync(devBin, args, { stdio: "inherit" });
  if (r.status !== 0) fail("ERR_INSTALL_FAILED", "device uninstall failed");
  updateDeploymentLedger(doc.id, null, "uninstall", selectedDevice);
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
  const id = o._[1] || null;
  const hapBin = process.env.OHOS_APP_HAP_BIN || path.join(prefix(), "bin/ohos-hap");
  const devBin = process.env.OHOS_APP_DEVICE_BIN || path.join(prefix(), "bin/ohos-device");
  const report = collectDoctorChecks({ id, device: o.device, hapBin, devBin });
  if (humanOutput) {
    progress(`==> 环境检查${id ? `：${id}` : ""}`);
    printChecklist(report.checks);
    progress(report.ready ? "==> 全部就绪" : "==> 存在需要处理的问题，请按上面的提示操作后重试");
    return;
  }
  out({
    protocol_version: 1,
    tools: report.tools,
    apps: enumerateDescriptors().length,
    ready: report.ready,
    checks: report.checks,
    config: {
      root: report.configRoot,
      xdg_config_home: hostEnvPath("XDG_CONFIG_HOME") || null,
    },
    device: report.devDiag ? {
      status: report.devDiag.status, code: report.devDiag.code,
      summary: report.devDiag.summary, detail: report.devDiag.detail,
      device: report.devDiag.device, targets: report.devDiag.targets,
      target_kind: report.devDiag.target_kind, fix: report.devDiag.fix,
    } : null,
    signing: report.hapDoc ? { profile: report.hapDoc.profile, auth: report.hapDoc.auth } : null,
  });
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
  // sync is human-facing unless --json is passed. install/doctor print a human
  // checklist on an interactive terminal (or with --human); pipes stay JSON.
  if (cmd === "sync") humanOutput = !o.json;
  if (cmd === "install" || cmd === "doctor") {
    const human = o.human === true || (o.human !== false && !o.json && !!(process.stdout && process.stdout.isTTY));
    if (cmd === "install") o.human = human;
    humanOutput = human;
  }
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
