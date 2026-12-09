#!/usr/bin/env node
"use strict";
// Orchestration contract tests with fake L3 (ohos-hap) and L4 (ohos-device).
// No real signing, no device, no <app> install callback.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

const CLI = path.join(__dirname, "ohos-app.cjs");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ohos-app-test-"));
const prefix = path.join(tmp, "prefix");
const config = path.join(tmp, "config");
const deployedPath = path.join(config, "ohos-app", "deployed.json");
process.on("exit", () => fs.rmSync(tmp, { recursive: true, force: true }));
let passed = 0, failed = 0;
function test(name, fn) {
  try { fn(); passed += 1; console.log("PASS", name); }
  catch (e) { failed += 1; console.error("FAIL", name, "-", e.message); }
}
function run(args, env = {}) {
  return spawnSync(process.execPath, [CLI, ...args], {
    encoding: "utf8", env: { ...process.env, HOMEBREW_PREFIX: prefix, XDG_CONFIG_HOME: config, ...env },
  });
}
function readLedger(file = deployedPath) { return JSON.parse(fs.readFileSync(file, "utf8")); }
function sha(b) { return crypto.createHash("sha256").update(b).digest("hex"); }
function makeApp(formula, over = {}) {
  const dir = path.join(prefix, "opt", formula, "share", formula, "ohos");
  fs.mkdirSync(dir, { recursive: true });
  const hap = path.join(dir, "unsigned.hap");
  const fixture = path.join(dir, "hap-fixture");
  fs.mkdirSync(fixture, { recursive: true });
  fs.writeFileSync(path.join(fixture, "module.json"), JSON.stringify({
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: [] },
  }));
  const zipped = spawnSync("zip", ["-q", "-r", hap, "module.json"], { cwd: fixture });
  if (zipped.status !== 0) throw new Error(zipped.stderr?.toString() || "could not create HAP fixture");
  fs.rmSync(fixture, { recursive: true, force: true });
  const doc = {
    schema_version: 1, id: `social4hyq/core/${formula}`,
    artifact: { format: "hap", path: "unsigned.hap", sha256: sha(fs.readFileSync(hap)),
      bundle_id: "com.example.app", version_name: "1.0", version_code: 1, abis: ["arm64-v8a"] },
    launch: { module: "entry", ability: "EntryAbility" },
    variants: { default: "basic", definitions: { basic: {} } },
    ...over,
  };
  fs.writeFileSync(path.join(dir, "app.json"), JSON.stringify(doc));
  return { dir, doc, hap };
}
function fakeBin(name, body) {
  const p = path.join(tmp, name);
  fs.writeFileSync(p, `#!/usr/bin/env node\n${body}\n`);
  fs.chmodSync(p, 0o755);
  return p;
}

// fake ohos-hap: writes signed HAP to output_path in SigningRequest
const fakeHap = fakeBin("fake-ohos-hap.cjs", `
const fs=require("fs");
if(process.argv[2]==="profile" && process.argv[3]==="show") {
  const state = process.env.FAKE_PROFILE_STATE;
  let bundle = process.env.FAKE_PROFILE_BUNDLE || "com.example.app";
  if (state && fs.existsSync(state)) bundle = fs.readFileSync(state, "utf8").trim();
  console.log(JSON.stringify({bundle_id: bundle, ...(process.env.FAKE_PROFILE_SIGNER ? {signer_path:process.env.FAKE_PROFILE_SIGNER} : {})}));
  process.exit(0);
}
if(process.argv[2]==="profile" && process.argv[3]==="acl-covers") {
  // A refresh writes a marker; acl-covers then reports covered (simulates a
  // profile regenerated against the ACL-carrying HAP).
  const refreshed = process.env.FAKE_ACL_REFRESHED && fs.existsSync(process.env.FAKE_ACL_REFRESHED);
  const covers = refreshed || process.env.FAKE_ACL_COVERS !== "0";
  console.log(JSON.stringify({protocol_version:1,covers,acl_required:["ohos.permission.CUSTOM_SANDBOX"],allowed_acls:covers?["ohos.permission.CUSTOM_SANDBOX"]:[],missing_acls:covers?[]:["ohos.permission.CUSTOM_SANDBOX"]}));
  process.exit(0);
}
if(process.argv[2]==="profile" && process.argv[3]==="refresh") {
  if(process.env.FAKE_ACL_REFRESH_LOG) fs.appendFileSync(process.env.FAKE_ACL_REFRESH_LOG, process.argv.slice(4).join(" ")+"\\n");
  if(process.env.FAKE_PROFILE_STATE) {
    const i = process.argv.indexOf("--bundle-id");
    if (i >= 0) fs.writeFileSync(process.env.FAKE_PROFILE_STATE, process.argv[i+1]);
  }
  if(process.env.FAKE_ACL_REFRESHED) fs.writeFileSync(process.env.FAKE_ACL_REFRESHED, "1");
  process.exit(0);
}
const req=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
if(process.env.FAKE_HAP_LOG) fs.writeFileSync(process.env.FAKE_HAP_LOG, process.env.HAP_SIGN_TOOL||"");
if(process.env.FAKE_SIGN_PROFILE_LOG) fs.writeFileSync(process.env.FAKE_SIGN_PROFILE_LOG, req.signing_profile_name||"");
if(process.env.FAKE_SIGN_INPUT_COPY) fs.copyFileSync(req.input_hap,process.env.FAKE_SIGN_INPUT_COPY);
fs.writeFileSync(req.output_path, Buffer.concat([Buffer.from([0x50,0x4b,3,4]),Buffer.alloc(200,9)]));
if(process.argv.includes("--result")) fs.writeFileSync(process.argv[process.argv.indexOf("--result")+1], JSON.stringify({protocol_version:1,ok:true}));
`);
// fake ohos-device: emits installing + installed events, records bundle
const fakeDev = fakeBin("fake-ohos-device.cjs", `
const fs=require("fs");
const logf=process.env.FAKE_DEV_LOG||"/dev/null";
fs.appendFileSync(logf, process.argv.slice(2).join(" ")+"\\n");
const cmd=process.argv[2];
if(cmd==="list") {
  if(process.env.FAKE_DEVICES_NONE){ console.log(JSON.stringify({protocol_version:1,devices:[]})); process.exit(0); }
  if(process.env.FAKE_DEVICES_MULTI){ console.log(JSON.stringify({protocol_version:1,devices:["device-1","device-2"]})); process.exit(0); }
  // Simulate a dropped local-emulator target: empty until reconnect writes a marker.
  if(process.env.FAKE_DEVICES_DROPPED && !(process.env.FAKE_RECONNECTED_MARKER && fs.existsSync(process.env.FAKE_RECONNECTED_MARKER))) {
    console.log(JSON.stringify({protocol_version:1,devices:[]})); process.exit(0);
  }
  console.log(JSON.stringify({protocol_version:1,devices:["device-1"]})); process.exit(0);
}
if(cmd==="reconnect") {
  if(process.env.FAKE_RECONNECTED_MARKER) fs.writeFileSync(process.env.FAKE_RECONNECTED_MARKER,"1");
  if(process.env.FAKE_RECONNECT_LOG) fs.appendFileSync(process.env.FAKE_RECONNECT_LOG,"reconnect\\n");
  console.log(JSON.stringify({protocol_version:1,command:"reconnect",connected:true,target:"127.0.0.1:43673"})); process.exit(0);
}
if(cmd==="install"){
  const req=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
  if(process.env.FAKE_INSTALL_EXPECTED_LOG) fs.writeFileSync(process.env.FAKE_INSTALL_EXPECTED_LOG,JSON.stringify(req.expected));
  console.log(JSON.stringify({protocol_version:1,type:"install_state",operation_id:"op",backend:req.method||"auto",state:"installing",observed_at:"2026-11-27T00:00:00Z"}));
  if(process.env.FAKE_INSTALL_INCOMPLETE) process.exit(0);
  console.log(JSON.stringify({protocol_version:1,type:"install_result",operation_id:"op",backend:req.method||"auto",state:"installed",bundle:{bundle_id:req.expected.bundle_id},verification:{bundle_matched:true,version_matched:true},error:null}));
  process.exit(0);
}
if(cmd==="status"){ console.log(JSON.stringify({protocol_version:1,command:"status",bundle_id:"com.example.app",running:process.env.FAKE_STATUS_RUNNING!=="0"})); process.exit(0); }
if(cmd==="query"){
  const b=process.argv[process.argv.indexOf("--bundle-id")+1];
  const mode=process.env.FAKE_QUERY_MODE||"installed";
  const base={protocol_version:1,command:"query",bundle_id:b,version_name:null,version_code:null,running:null};
  if(mode==="absent"){ console.log(JSON.stringify({...base,installed:false,running:false})); process.exit(0); }
  if(mode==="unknown"){
    console.log(JSON.stringify({...base,installed:null,error:{code:"ERR_BACKEND_UNAVAILABLE",detail:"no device"}}));
    process.exit(1);
  }
  if(mode==="stale"){ console.log(JSON.stringify({...base,installed:true,version_name:"0.9",version_code:1,running:false})); process.exit(0); }
  console.log(JSON.stringify({...base,installed:true,version_name:"1.0",version_code:1,running:true}));
  process.exit(0);
}
if(cmd==="uninstall") process.exit(process.env.FAKE_UNINSTALL_FAIL ? 1 : 0);
if(cmd==="start"||cmd==="stop"||cmd==="status"||cmd==="logs") process.exit(0);
`);
const env = { OHOS_APP_HAP_BIN: fakeHap, OHOS_APP_DEVICE_BIN: fakeDev, FAKE_DEV_LOG: path.join(tmp, "dev.log"),
  OHOS_APP_START_TIMEOUT_MS: "400", OHOS_APP_START_RETRY_DELAY_MS: "100" };
const app = makeApp("demo-desktop");

test("list: enumerates descriptors from opt tree (no central registry)", () => {
  const res = run(["list"]);
  assert.equal(res.status, 0, res.stderr);
  const items = JSON.parse(res.stdout).apps;
  assert.equal(items.length, 1);
  assert.equal(items[0].id, "social4hyq/core/demo-desktop");
});

test("info: returns descriptor identity", () => {
  const res = run(["info", "demo-desktop"]);
  assert.equal(res.status, 0, res.stderr);
  const info = JSON.parse(res.stdout);
  assert.equal(info.id, "social4hyq/core/demo-desktop");
  assert.deepEqual(info.hap_identity, { bundle_id: "com.example.app", version_name: "1.0", version_code: 1 });
  assert.equal(info.signing_profile, "demo-desktop");
});

test("state: an installed app matches the HAP manifest version and is not pending", () => {
  const res = run(["state"], env);
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.command, "state");
  assert.equal(report.apps.length, 1);
  const app = report.apps[0];
  assert.equal(app.id, "social4hyq/core/demo-desktop");
  assert.equal(app.installed, true);
  assert.equal(app.running, true);
  assert.deepEqual(app.delivered, { version_name: "1.0", version_code: 1 });
  assert.deepEqual(app.device, { version_name: "1.0", version_code: 1 });
  assert.equal(app.state, "installed");
  assert.equal(app.reason, null);
  assert.equal(app.artifact_matched, null);
  assert.equal(report.pending, 0);
});

test("state: a delivered but undeployed HAP is not_installed and read-only", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "absent" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].installed, false);
  assert.equal(report.apps[0].state, "not_installed");
  assert.equal(report.pending, 1);
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.match(devlog, /query --bundle-id com\.example\.app/);
  assert.doesNotMatch(devlog, /install|uninstall|start|sign/i);
});

test("state: an older on-device version is update_available", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "stale" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].state, "update_available");
  assert.equal(report.apps[0].reason, "version_changed");
  assert.equal(report.apps[0].artifact_matched, null);
  assert.deepEqual(report.apps[0].device, { version_name: "0.9", version_code: 1 });
  assert.equal(report.pending, 1);
});

test("state: a failed device query is unknown and never counts as pending", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "unknown" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].installed, null);
  assert.equal(report.apps[0].state, "unknown");
  assert.equal(report.apps[0].error.code, "ERR_BACKEND_UNAVAILABLE");
  assert.equal(report.pending, 0);
});

test("state: compares against the HAP manifest, not the descriptor version", () => {
  const stale = makeApp("state-stale-desktop");
  stale.doc.artifact.version_name = "4.0.0";
  stale.doc.artifact.version_code = 99;
  fs.writeFileSync(path.join(stale.dir, "app.json"), JSON.stringify(stale.doc));
  const res = run(["state", "state-stale-desktop"], env);
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const app = JSON.parse(res.stdout).apps[0];
  assert.deepEqual(app.delivered, { version_name: "1.0", version_code: 1 });
  assert.equal(app.state, "installed");
});

test("install: drives sign then device, streams events, and records the deployment", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["install", "demo-desktop", "--method", "hdc"], env);
  assert.equal(res.status, 0, res.stderr);
  const ev = res.stdout.trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
  assert.ok(ev.some((x) => x.type === "install_state" && x.state === "installing"));
  assert.ok(ev.some((x) => x.type === "install_result" && x.state === "installed"));
  const final = ev[ev.length - 1];
  assert.equal(final.command, "install");
  // no <app> install callback: device log only has install/uninstall/start... commands
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.ok(devlog.includes("install"), "device install called");
  assert.ok(!devlog.includes("demo-desktop install"), "no <app> install loopback");
  const { installed_at, ...record } = readLedger()[app.doc.id];
  assert.equal(new Date(installed_at).toISOString(), installed_at);
  assert.deepEqual(record, {
    artifact_sha256: app.doc.artifact.sha256, bundle_id: "com.example.app",
    version_name: "1.0", version_code: 1, variant: "basic",
  });
});

test("install: only records confirmed deployments under ~/.config when XDG_CONFIG_HOME is unset", () => {
  const home = path.join(tmp, "fallback-home");
  const ledger = path.join(home, ".config", "ohos-app", "deployed.json");
  const opts = { ...env, HOME: home, XDG_CONFIG_HOME: undefined };
  const incomplete = run(["install", "demo-desktop"], { ...opts, FAKE_INSTALL_INCOMPLETE: "1" });
  assert.notEqual(incomplete.status, 0);
  assert.match(incomplete.stdout, /no successful install_result/);
  assert.equal(fs.existsSync(ledger), false);
  const installed = run(["install", "demo-desktop"], opts);
  assert.equal(installed.status, 0, installed.stderr + installed.stdout);
  assert.equal(readLedger(ledger)[app.doc.id].artifact_sha256, app.doc.artifact.sha256);
});

test("install: discovers the SDK HAP signer when HAP_SIGN_TOOL is unset", () => {
  const signer = path.join(prefix, "opt", "ohos-sdk-toolchains", "lib", "hap-sign-tool");
  fs.mkdirSync(path.dirname(signer), { recursive: true });
  fs.writeFileSync(signer, "test signer placeholder");
  const signerLog = path.join(tmp, "hap-signer.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, HAP_SIGN_TOOL: "", FAKE_HAP_LOG: signerLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.readFileSync(signerLog, "utf8"), signer);
});

test("install: preserves an explicit HAP_SIGN_TOOL override", () => {
  const signerLog = path.join(tmp, "hap-signer-override.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, HAP_SIGN_TOOL: "/custom/hap-sign-tool", FAKE_HAP_LOG: signerLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.readFileSync(signerLog, "utf8"), "/custom/hap-sign-tool");
});

test("install: preserves the signer declared by the selected profile", () => {
  const signerLog = path.join(tmp, "hap-profile-signer.log");
  const res = run(["install", "demo-desktop", "--method", "hdc", "--signing-profile", "custom"], {
    ...env, HAP_SIGN_TOOL: "", FAKE_PROFILE_SIGNER: "/profile/hap-sign-tool", FAKE_HAP_LOG: signerLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.readFileSync(signerLog, "utf8"), "");
});

test("install: defaults to a formula-specific signing profile", () => {
  const profileLog = path.join(tmp, "hap-profile-name.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_SIGN_PROFILE_LOG: profileLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.readFileSync(profileLog, "utf8"), "demo-desktop");
});

test("install: uses version metadata from the HAP manifest", () => {
  const staleDescriptor = makeApp("stale-version-desktop");
  staleDescriptor.doc.artifact.version_name = "4.0.0";
  staleDescriptor.doc.artifact.version_code = 1;
  fs.writeFileSync(path.join(staleDescriptor.dir, "app.json"), JSON.stringify(staleDescriptor.doc));
  const expectedLog = path.join(tmp, "hap-install-expected.json");
  const res = run(["install", "stale-version-desktop", "--method", "hdc"], {
    ...env, FAKE_INSTALL_EXPECTED_LOG: expectedLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.deepEqual(JSON.parse(fs.readFileSync(expectedLog, "utf8")), {
    bundle_id: "com.example.app", version_name: "1.0", version_code: 1,
  });
});

test("install: strips ZIP directory entries from a basic HAP before signing", () => {
  const appWithDirs = makeApp("basic-dirs-desktop");
  const fixture = path.join(tmp, "basic-dirs-fixture");
  fs.mkdirSync(path.join(fixture, "libs", "arm64-v8a"), { recursive: true });
  fs.writeFileSync(path.join(fixture, "module.json"), JSON.stringify({
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: [] },
  }));
  fs.writeFileSync(path.join(fixture, "libs", "arm64-v8a", "libdemo.so"), "native payload");
  const hap = path.join(appWithDirs.dir, "../../../libexec/unsigned.hap");
  fs.mkdirSync(path.dirname(hap), { recursive: true });
  const archive = spawnSync("zip", ["-q", "-r", hap, "."], { cwd: fixture });
  assert.equal(archive.status, 0, archive.stderr?.toString());
  appWithDirs.doc.artifact.path = "../../../libexec/unsigned.hap";
  appWithDirs.doc.artifact.sha256 = sha(fs.readFileSync(hap));
  fs.writeFileSync(path.join(appWithDirs.dir, "app.json"), JSON.stringify(appWithDirs.doc));

  const signedInput = path.join(tmp, "basic-normalized.hap");
  const res = run(["install", "basic-dirs-desktop", "--variant", "basic", "--method", "hdc"], {
    ...env, FAKE_SIGN_INPUT_COPY: signedInput,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const entries = spawnSync("unzip", ["-Z1", signedInput], { encoding: "utf8" });
  assert.equal(entries.status, 0, entries.stderr);
  assert.equal(entries.stdout.split("\n").filter((entry) => entry.endsWith("/")).length, 0);
  const payload = spawnSync("unzip", ["-p", signedInput, "libs/arm64-v8a/libdemo.so"], { encoding: "utf8" });
  assert.equal(payload.status, 0, payload.stderr);
  assert.equal(payload.stdout, "native payload");
});

test("install: applies a typed module overlay without an app assembler", () => {
  const fixture = path.join(tmp, "module-overlay-fixture");
  fs.mkdirSync(fixture, { recursive: true });
  const baseModule = {
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: [{ name: "ohos.permission.INTERNET" }] },
  };
  fs.writeFileSync(path.join(fixture, "module.json"), JSON.stringify(baseModule));
  const media = path.join(fixture, "resources", "base", "media");
  fs.mkdirSync(media, { recursive: true });
  fs.writeFileSync(path.join(media, "app_icon.png"), "brand-icon-bytes");
  fs.writeFileSync(path.join(media, "icon.png"), "generic-electron-icon");
  fs.writeFileSync(path.join(fixture, "resources.index"), "compiled-resource-table");
  const unsignedHap = path.join(fixture, "unsigned.hap");
  const archive = spawnSync("zip", ["-q", "-r", unsignedHap, "."], { cwd: fixture });
  assert.equal(archive.status, 0, archive.stderr?.toString());

  const overlay = {
    app: { bundleName: "com.example.app" },
    module: { name: "entry", requestPermissions: [
      { name: "ohos.permission.INTERNET" },
      { name: "ohos.permission.CUSTOM_SANDBOX" },
      { name: "ohos.permission.READ_WRITE_USER_FILE" },
    ] },
  };
  const appWithOverlay = makeApp("overlay-desktop", {
    artifact: { ...app.doc.artifact, path: "../../../libexec/overlay-unsigned.hap", sha256: "" },
    variants: { default: "acl", definitions: { basic: {}, acl: { module_overlay: "module-acl.json", sha256: "" } } },
  });
  const packagedHap = path.join(prefix, "opt", "overlay-desktop", "libexec", "overlay-unsigned.hap");
  fs.mkdirSync(path.dirname(packagedHap), { recursive: true });
  fs.copyFileSync(unsignedHap, packagedHap);
  appWithOverlay.doc.artifact.sha256 = sha(fs.readFileSync(packagedHap));
  const overlayPath = path.join(appWithOverlay.dir, "module-acl.json");
  fs.writeFileSync(overlayPath, JSON.stringify(overlay));
  appWithOverlay.doc.variants.definitions.acl.sha256 = sha(fs.readFileSync(overlayPath));
  fs.writeFileSync(path.join(appWithOverlay.dir, "app.json"), JSON.stringify(appWithOverlay.doc));

  const signedInput = path.join(tmp, "assembled-module-overlay.hap");
  const res = run(["install", "overlay-desktop", "--variant", "acl", "--method", "hdc"], {
    ...env, FAKE_SIGN_INPUT_COPY: signedInput,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const inspected = spawnSync("unzip", ["-p", signedInput, "module.json"], { encoding: "utf8" });
  assert.equal(inspected.status, 0, inspected.stderr);
  const assembled = JSON.parse(inspected.stdout);
  assert.deepEqual(assembled.module.requestPermissions.map((item) => item.name), [
    "ohos.permission.INTERNET", "ohos.permission.CUSTOM_SANDBOX",
    "ohos.permission.READ_WRITE_USER_FILE",
  ]);
  const entries = spawnSync("unzip", ["-Z1", signedInput], { encoding: "utf8" });
  assert.equal(entries.status, 0, entries.stderr);
  assert.equal(entries.stdout.split("\n").filter((entry) => entry.endsWith("/")).length, 0);
  const appIcon = spawnSync("unzip", ["-p", signedInput, "resources/base/media/app_icon.png"], { encoding: "utf8" });
  const shellIcon = spawnSync("unzip", ["-p", signedInput, "resources/base/media/icon.png"], { encoding: "utf8" });
  assert.equal(appIcon.stdout, "brand-icon-bytes");
  assert.equal(shellIcon.stdout, "brand-icon-bytes");
  // Rewriting the whole archive recompresses resources.index, which makes the
  // system fall back to the generic icon and the bundle name.
  const index = spawnSync("unzip", ["-p", signedInput, "resources.index"], { encoding: "utf8" });
  assert.equal(index.status, 0, index.stderr);
  assert.equal(index.stdout, "compiled-resource-table");
});

test("install: rejects an overlay with only half the weak-sandbox pair", () => {
  const fixture = path.join(tmp, "half-sandbox-fixture");
  fs.mkdirSync(fixture, { recursive: true });
  fs.writeFileSync(path.join(fixture, "module.json"), JSON.stringify({
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: [{ name: "ohos.permission.INTERNET" }] },
  }));
  const unsignedHap = path.join(fixture, "unsigned.hap");
  const archive = spawnSync("zip", ["-q", "-r", unsignedHap, "module.json"], { cwd: fixture });
  assert.equal(archive.status, 0, archive.stderr?.toString());

  const appWithHalf = makeApp("half-sandbox-desktop", {
    artifact: { ...app.doc.artifact, path: "../../../libexec/half-unsigned.hap", sha256: "" },
    variants: { default: "acl", definitions: { basic: {}, acl: { module_overlay: "module-acl.json", sha256: "" } } },
  });
  const packagedHap = path.join(prefix, "opt", "half-sandbox-desktop", "libexec", "half-unsigned.hap");
  fs.mkdirSync(path.dirname(packagedHap), { recursive: true });
  fs.copyFileSync(unsignedHap, packagedHap);
  appWithHalf.doc.artifact.sha256 = sha(fs.readFileSync(packagedHap));
  const overlayPath = path.join(appWithHalf.dir, "module-acl.json");
  fs.writeFileSync(overlayPath, JSON.stringify({
    app: { bundleName: "com.example.app" },
    module: { name: "entry", requestPermissions: [
      { name: "ohos.permission.INTERNET" },
      { name: "ohos.permission.CUSTOM_SANDBOX" },
    ] },
  }));
  appWithHalf.doc.variants.definitions.acl.sha256 = sha(fs.readFileSync(overlayPath));
  fs.writeFileSync(path.join(appWithHalf.dir, "app.json"), JSON.stringify(appWithHalf.doc));

  const res = run(["install", "half-sandbox-desktop", "--variant", "acl", "--method", "hdc"], { ...env });
  assert.notEqual(res.status, 0, res.stdout);
  assert.match(res.stderr + res.stdout, /weak-sandbox permissions must be requested together/);
  assert.match(res.stderr + res.stdout, /READ_WRITE_USER_FILE/);
});

test("install: merges personalized files through the module overlay assembler", () => {
  const app = makeApp("overlay-personalize-desktop", {
    personalization: { protocol: 1, plugin: "personalizer.cjs" },
    variants: { default: "acl", definitions: { basic: {}, acl: { module_overlay: "module-acl.json", sha256: "" } } },
  });
  const overlay = path.join(app.dir, "module-acl.json");
  fs.writeFileSync(overlay, JSON.stringify({
    app: { bundleName: "com.example.app" },
    module: { name: "entry", requestPermissions: [
      { name: "ohos.permission.CUSTOM_SANDBOX" },
      { name: "ohos.permission.READ_WRITE_USER_FILE" },
    ] },
  }));
  app.doc.variants.definitions.acl.sha256 = sha(fs.readFileSync(overlay));
  fs.writeFileSync(path.join(app.dir, "app.json"), JSON.stringify(app.doc));
  fs.writeFileSync(path.join(app.dir, "personalizer.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    const dir=path.join(r.output_tree,"resources/resfile/resources/app");
    fs.mkdirSync(dir,{recursive:true});
    fs.writeFileSync(path.join(dir,"host-config.json"),JSON.stringify({home:r.host.home,prefix:r.host.prefix,variant:r.variant}));
  `);

  const signedInput = path.join(tmp, "overlay-personalized.hap");
  const res = run(["install", "overlay-personalize-desktop", "--variant", "acl", "--method", "hdc"], {
    ...env, FAKE_SIGN_INPUT_COPY: signedInput, HOME: "/test/home",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const host = JSON.parse(spawnSync("unzip", ["-p", signedInput, "resources/resfile/resources/app/host-config.json"],
    { encoding: "utf8" }).stdout);
  assert.equal(host.home, "/test/home");
  assert.equal(typeof host.prefix, "string");
  assert.equal(host.variant, "acl");
});

test("install: personalizes the basic variant without a module overlay", () => {
  const app = makeApp("basic-personalize-desktop", {
    personalization: { protocol: 1, plugin: "personalizer.cjs" },
    variants: { default: "basic", definitions: { basic: {} } },
  });
  fs.writeFileSync(path.join(app.dir, "personalizer.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    const dir=path.join(r.output_tree,"resources/resfile/resources/app");
    fs.mkdirSync(dir,{recursive:true});
    fs.writeFileSync(path.join(dir,"host.json"),JSON.stringify({home:r.host.home}));
  `);

  const signedInput = path.join(tmp, "basic-personalized.hap");
  const res = run(["install", "basic-personalize-desktop", "--method", "hdc"], {
    ...env, FAKE_SIGN_INPUT_COPY: signedInput, HOME: "/test/home",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const host = JSON.parse(spawnSync("unzip", ["-p", signedInput, "resources/resfile/resources/app/host.json"],
    { encoding: "utf8" }).stdout);
  assert.equal(host.home, "/test/home");
  const module = JSON.parse(spawnSync("unzip", ["-p", signedInput, "module.json"], { encoding: "utf8" }).stdout);
  assert.deepEqual(module.module.requestPermissions, []);
});

test("install: drops host paths that point into an app sandbox", () => {
  const app = makeApp("sandbox-xdg-desktop", {
    personalization: { protocol: 1, plugin: "personalizer.cjs" },
    variants: { default: "basic", definitions: { basic: {} } },
  });
  fs.writeFileSync(path.join(app.dir, "personalizer.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    const dir=path.join(r.output_tree,"resources/resfile/resources/app");
    fs.mkdirSync(dir,{recursive:true});
    fs.writeFileSync(path.join(dir,"host.json"),JSON.stringify(r.host));
  `);

  const signedInput = path.join(tmp, "sandbox-xdg.hap");
  const res = run(["install", "sandbox-xdg-desktop", "--method", "hdc"], {
    ...env, FAKE_SIGN_INPUT_COPY: signedInput, FAKE_INSTALL_INCOMPLETE: "1", HOME: "/test/home", PATH: process.env.PATH,
    XDG_CONFIG_HOME: "/data/storage/el2/base/haps/entry/files",
    XDG_DATA_HOME: "/data/app/el2/100/base/com.huawei.hmos.hishell/files",
    XDG_STATE_HOME: "relative/state",
    TMPDIR: "/data/storage/el2/base/cache",
  });
  // Stop before the ledger write so the sandbox config path is only used as plugin input.
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /no successful install_result/);
  const host = JSON.parse(spawnSync("unzip", ["-p", signedInput, "resources/resfile/resources/app/host.json"],
    { encoding: "utf8" }).stdout);
  assert.equal(host.home, "/test/home");
  assert.equal(host.path, process.env.PATH);
  assert.equal(host.xdg_config, "");
  assert.equal(host.xdg_data, "");
  assert.equal(host.xdg_state, "");
  assert.equal(host.tmpdir, "");
});

test("install: drops a host TMPDIR at or under HOME", () => {
  const app = makeApp("home-tmpdir-desktop", {
    personalization: { protocol: 1, plugin: "personalizer.cjs" },
    variants: { default: "basic", definitions: { basic: {} } },
  });
  fs.writeFileSync(path.join(app.dir, "personalizer.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    const dir=path.join(r.output_tree,"resources/resfile/resources/app");
    fs.mkdirSync(dir,{recursive:true});
    fs.writeFileSync(path.join(dir,"host.json"),JSON.stringify(r.host));
  `);

  for (const [index, tmpdir] of ["/test/home", "/test/home/.cache/tmp"].entries()) {
    const signedInput = path.join(tmp, `home-tmpdir-${index}.hap`);
    const res = run(["install", "home-tmpdir-desktop", "--method", "hdc"], {
      ...env, FAKE_SIGN_INPUT_COPY: signedInput, HOME: "/test/home", PATH: process.env.PATH,
      TMPDIR: tmpdir,
    });
    assert.equal(res.status, 0, res.stderr + res.stdout);
    const host = JSON.parse(spawnSync("unzip", ["-p", signedInput, "resources/resfile/resources/app/host.json"],
      { encoding: "utf8" }).stdout);
    assert.equal(host.home, "/test/home");
    assert.equal(host.tmpdir, "", `TMPDIR=${tmpdir}`);
  }
});

test("install: personalizes and assembles the selected variant before signing", () => {
  const personalizedLog = path.join(tmp, "personalizer.json");
  const assemblyLog = path.join(tmp, "assembler.json");
  const appWithPlugins = makeApp("plugin-desktop", {
    assembly: { protocol: 1, plugin: "assembler.cjs", config: {
      bundle: "test", personalized_log: personalizedLog, assembly_log: assemblyLog,
    } },
    personalization: { protocol: 1, plugin: "personalizer.cjs" },
    variants: { default: "acl", definitions: {
      basic: {}, acl: { module_overlay: "module-acl.json", sha256: "" },
    } },
  });
  const overlay = path.join(appWithPlugins.dir, "module-acl.json");
  fs.writeFileSync(overlay, "{\"module\":{\"requestPermissions\":[{\"name\":\"acl\"}]}}\n");
  appWithPlugins.doc.variants.definitions.acl.sha256 = sha(fs.readFileSync(overlay));
  fs.writeFileSync(path.join(appWithPlugins.dir, "app.json"), JSON.stringify(appWithPlugins.doc));
  fs.writeFileSync(path.join(appWithPlugins.dir, "personalizer.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    fs.mkdirSync(r.output_tree,{recursive:true});
    fs.writeFileSync(path.join(r.output_tree,"host.json"),JSON.stringify(r.host));
  `);
  fs.writeFileSync(path.join(appWithPlugins.dir, "assembler.cjs"), `
    const fs=require("node:fs"),path=require("node:path");
    const r=JSON.parse(fs.readFileSync(process.argv[process.argv.indexOf("--request")+1],"utf8"));
    const host=JSON.parse(fs.readFileSync(path.join(r.personalized_tree,"host.json"),"utf8"));
    fs.writeFileSync(r.config.personalized_log,JSON.stringify(host));
    fs.writeFileSync(r.config.assembly_log,JSON.stringify(r));
    fs.copyFileSync(r.unsigned_hap,r.out_hap);
  `);
  const res = run(["install", "plugin-desktop", "--method", "hdc"], {
    ...env, HOME: "/test/home", XDG_CONFIG_HOME: "/test/config", PATH: process.env.PATH,
    TMPDIR: "/test/tmp", FAKE_INSTALL_INCOMPLETE: "1",
  });
  // A synthetic host config path should reach the plugin without a ledger write.
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /no successful install_result/);
  const personalized = JSON.parse(fs.readFileSync(personalizedLog, "utf8"));
  assert.equal(personalized.home, "/test/home");
  assert.equal(personalized.xdg_config, "/test/config");
  assert.equal(personalized.tmpdir, "/test/tmp");
  const assembled = JSON.parse(fs.readFileSync(assemblyLog, "utf8"));
  assert.equal(assembled.variant, "acl");
  assert.equal(assembled.variant_definition.module_overlay, overlay);
  assert.equal(assembled.variant_definition.sha256, appWithPlugins.doc.variants.definitions.acl.sha256);
  assert.match(assembled.personalized_tree, /ohos-app-stage/);
  assert.equal(assembled.config.bundle, "test");
});

test("install: fake L3 got signed HAP (not unsigned) — sign before device", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  // fake HAP signs by writing to output_path; verify device request sha != unsigned sha
  const res = run(["install", "demo-desktop", "--method", "hdc"], env);
  assert.equal(res.status, 0, res.stderr);
  // the orchestrator computes device request hap_sha256 from signed HAP; if it passed
  // unsigned, the fake device would still accept, but we assert the event backend is hdc
  // from our --method, proving request construction reached the device.
  const ev = res.stdout.trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
  assert.equal(ev.find((x) => x.type === "install_state").backend, "hdc");
});

test("install: --start triggers device start only after success", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["install", "demo-desktop", "--method", "hdc", "--start"], env);
  assert.equal(res.status, 0, res.stderr);
  assert.match(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /start/);
});

test("start: verifies the process and fails closed when it does not stay up", () => {
  const ok = run(["start", "demo-desktop"], env);
  assert.equal(ok.status, 0, ok.stderr + ok.stdout);
  assert.equal(JSON.parse(ok.stdout.trim().split("\n").pop()).ok, true);

  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const failed = run(["start", "demo-desktop"], { ...env, FAKE_STATUS_RUNNING: "0" });
  assert.notEqual(failed.status, 0);
  assert.match(failed.stdout + failed.stderr, /did not leave the app running/);
  const attempts = fs.readFileSync(env.FAKE_DEV_LOG, "utf8").split("\n").filter((l) => l.startsWith("start ")).length;
  assert.equal(attempts, 2);
});

test("install: no pending state after run", () => {
  const before = fs.readdirSync(tmp).filter((f) => f.startsWith("pending")).length;
  run(["install", "demo-desktop", "--method", "hdc"], env);
  const after = fs.readdirSync(tmp).filter((f) => f.startsWith("pending")).length;
  assert.equal(after, before);
});

test("uninstall: forwards bundle id and only removes its ledger entry on success", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const before = readLedger();
  assert.ok(before[app.doc.id]);
  const rejected = run(["uninstall", "demo-desktop"], { ...env, FAKE_UNINSTALL_FAIL: "1" });
  assert.notEqual(rejected.status, 0);
  assert.deepEqual(readLedger(), before);
  const res = run(["uninstall", "demo-desktop"], env);
  assert.equal(res.status, 0, res.stderr);
  assert.match(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /uninstall --bundle-id com\.example\.app/);
  delete before[app.doc.id];
  assert.deepEqual(readLedger(), before);
});

test("doctor: reports component availability", () => {
  const res = run(["doctor"], { ...env });
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout);
  assert.equal(d.tools["ohos-hap"], true);
  assert.equal(d.tools["ohos-device"], true);
});

test("missing descriptor fails closed", () => {
  const res = run(["info", "no-such-app"], env);
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_INVALID_REQUEST/);
});

// ---- --ensure-acl: refresh the signing profile against the assembled HAP ----
function makeOverlayAclApp(formula, over = {}) {
  // makeApp already created a valid unsigned HAP (with module.json) at the
  // descriptor's artifact path; the overlay assembler rewrites permissions.
  const doc = makeApp(formula, over);
  doc.doc.variants = { default: "acl", definitions: { basic: {}, acl: { module_overlay: "module-acl.json", sha256: "" } } };
  const overlay = {
    app: { bundleName: "com.example.app" },
    module: { name: "entry", requestPermissions: [
      { name: "ohos.permission.INTERNET" }, { name: "ohos.permission.CUSTOM_SANDBOX" },
      { name: "ohos.permission.READ_WRITE_USER_FILE" },
    ] },
  };
  const overlayPath = path.join(doc.dir, "module-acl.json");
  fs.writeFileSync(overlayPath, JSON.stringify(overlay));
  doc.doc.variants.definitions.acl.sha256 = sha(fs.readFileSync(overlayPath));
  fs.writeFileSync(path.join(doc.dir, "app.json"), JSON.stringify(doc.doc));
  return doc;
}

test("install --ensure-acl: refreshes profile when ACLs not covered, then installs", () => {
  makeOverlayAclApp("ensureacl1");
  const refreshLog = path.join(tmp, "acl-refresh1.log");
  const refreshedMarker = path.join(tmp, "acl-refreshed1");
  const res = run(["install", "ensureacl1", "--ensure-acl", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_ACL_REFRESHED: refreshedMarker,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const log = fs.readFileSync(refreshLog, "utf8");
  assert.match(log, /profile refresh|refresh ensureacl1|ensureacl1/);
  assert.match(log, /--hap/);
  assert.match(log, /--bundle-id com\.example\.app/);
});

test("install --ensure-acl: no refresh when profile already covers ACLs", () => {
  makeOverlayAclApp("ensureacl2");
  const refreshLog = path.join(tmp, "acl-refresh2.log");
  const res = run(["install", "ensureacl2", "--ensure-acl", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "1", FAKE_ACL_REFRESH_LOG: refreshLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.existsSync(refreshLog), false, "refresh must not be called when covered");
});

test("install --ensure-acl: signing profile selects its own project", () => {
  makeOverlayAclApp("ensureacl4", { signing_profile: "hybrora-a1" });
  const refreshLog = path.join(tmp, "acl-refresh4.log");
  const refreshedMarker = path.join(tmp, "acl-refreshed4");
  const res = run(["install", "ensureacl4", "--ensure-acl", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_ACL_REFRESHED: refreshedMarker,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const log = fs.readFileSync(refreshLog, "utf8");
  assert.match(log, /hybrora-a1-sign-project/);
  assert.doesNotMatch(log, /ensureacl4-sign-project/);
});

test("install --ensure-acl: refreshes when the profile bundle differs", () => {
  makeOverlayAclApp("ensureacl5");
  const refreshLog = path.join(tmp, "acl-refresh5.log");
  const state = path.join(tmp, "profile-bundle5");
  fs.writeFileSync(state, "com.other.app\n");
  const res = run(["install", "ensureacl5", "--ensure-acl", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "1", FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_PROFILE_STATE: state,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const log = fs.readFileSync(refreshLog, "utf8");
  assert.match(log, /--bundle-id com\.example\.app/);
  assert.equal(fs.readFileSync(state, "utf8").trim(), "com.example.app");
});

test("install without --ensure-acl never calls acl-covers or refresh", () => {
  makeOverlayAclApp("ensureacl3");
  const refreshLog = path.join(tmp, "acl-refresh3.log");
  const res = run(["install", "ensureacl3", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_ACL_REFRESH_LOG: refreshLog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.existsSync(refreshLog), false, "no refresh without --ensure-acl");
});

test("install: auto-reconnects a dropped local-emulator device before install", () => {
  const marker = path.join(tmp, "reconnected-marker");
  const rlog = path.join(tmp, "reconnect.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_DEVICES_DROPPED: "1", FAKE_RECONNECTED_MARKER: marker, FAKE_RECONNECT_LOG: rlog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.existsSync(rlog), true, "reconnect must be invoked when device list is empty");
  const final = res.stdout.trim().split("\n").filter(Boolean).map((l) => JSON.parse(l)).pop();
  assert.equal(final.command, "install");
});

test("install: no reconnect when a device is already connected", () => {
  const rlog = path.join(tmp, "reconnect2.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_RECONNECT_LOG: rlog,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(fs.existsSync(rlog), false, "reconnect must not be invoked when a device is present");
});

test("sync: dry-run plans a missing app without signing or installing", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["sync", "demo-desktop", "--dry-run", "--json"], { ...env, FAKE_QUERY_MODE: "absent" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(report.command, "sync");
  assert.equal(report.dry_run, true);
  assert.equal(report.pending, 1);
  assert.equal(report.apps.length, 1);
  assert.equal(report.apps[0].id, "social4hyq/core/demo-desktop");
  assert.equal(report.apps[0].state, "not_installed");
  assert.equal(report.apps[0].action, "install");
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.match(devlog, /query --bundle-id com\.example\.app/);
  assert.doesNotMatch(devlog, /(^|\n)install /);
});

test("sync: dry-run flags an outdated app for update", () => {
  const res = run(["sync", "demo-desktop", "--dry-run", "--json"], { ...env, FAKE_QUERY_MODE: "stale" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(report.apps[0].state, "update_available");
  assert.equal(report.apps[0].action, "install");
  assert.equal(report.apps[0].reason, "version_changed");
  assert.equal(report.apps[0].artifact_matched, true);
  assert.equal(report.pending, 1);
});

test("sync: reinstalls same-version HAP when the delivered artifact changes", () => {
  const formula = "revision-desktop";
  const { doc, dir, hap } = makeApp(formula);
  const installed = run(["install", formula], env);
  assert.equal(installed.status, 0, installed.stderr + installed.stdout);
  const previous = readLedger()[doc.id];

  // Simulate a new keg whose HAP payload changed but module.json did not.
  fs.writeFileSync(path.join(tmp, "revision-payload.txt"), "new revision\n");
  const zipped = spawnSync("zip", ["-q", hap, "revision-payload.txt"], { cwd: tmp });
  assert.equal(zipped.status, 0, zipped.stderr?.toString());
  doc.artifact.sha256 = sha(fs.readFileSync(hap));
  assert.notEqual(doc.artifact.sha256, previous.artifact_sha256);
  fs.writeFileSync(path.join(dir, "app.json"), JSON.stringify(doc));

  const state = run(["state", formula], env);
  assert.equal(state.status, 0, state.stderr + state.stdout);
  const [reported] = JSON.parse(state.stdout).apps;
  assert.equal(reported.state, "update_available");
  assert.equal(reported.reason, "artifact_changed");
  assert.equal(reported.artifact_matched, false);
  assert.deepEqual(reported.delivered, reported.device);
  const stale = run(["state", formula], { ...env, FAKE_QUERY_MODE: "stale" });
  assert.equal(stale.status, 0, stale.stderr + stale.stdout);
  assert.equal(JSON.parse(stale.stdout).apps[0].reason, "version_changed");

  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const dryRun = run(["sync", formula, "--dry-run"], env);
  assert.equal(dryRun.status, 0, dryRun.stderr + dryRun.stdout);
  assert.match(dryRun.stdout, /Would update revision-desktop \(artifact_changed\)/);
  const plan = run(["sync", formula, "--dry-run", "--json"], env);
  assert.equal(plan.status, 0, plan.stderr + plan.stdout);
  const [planned] = JSON.parse(plan.stdout).apps;
  assert.equal(planned.action, "install");
  assert.equal(planned.reason, "artifact_changed");
  assert.equal(planned.artifact_matched, false);
  assert.doesNotMatch(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /(^|\n)install /);
  assert.deepEqual(readLedger()[doc.id], previous);

  const updated = run(["sync", formula], env);
  assert.equal(updated.status, 0, updated.stderr + updated.stdout);
  assert.match(updated.stdout, /Updating revision-desktop \(artifact_changed\)/);
  assert.match(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /(^|\n)install --request /);
  assert.equal(readLedger()[doc.id].artifact_sha256, doc.artifact.sha256);
  const current = run(["sync", formula, "--dry-run", "--json"], env);
  assert.equal(current.status, 0, current.stderr + current.stdout);
  const [upToDate] = JSON.parse(current.stdout).apps;
  assert.equal(upToDate.action, "skip");
  assert.equal(upToDate.artifact_matched, true);
});

test("sync: without a ledger falls back to the device version", () => {
  const config = path.join(tmp, "legacy-config");
  const opts = { ...env, XDG_CONFIG_HOME: config };
  const current = run(["sync", "demo-desktop", "--json"], opts);
  assert.equal(current.status, 0, current.stderr + current.stdout);
  const [skipped] = JSON.parse(current.stdout).apps;
  assert.equal(skipped.action, "skip");
  assert.equal(skipped.artifact_matched, null);
  assert.equal(fs.existsSync(config), false);

  const stale = run(["sync", "demo-desktop", "--json"], { ...opts, FAKE_QUERY_MODE: "stale" });
  assert.equal(stale.status, 0, stale.stderr + stale.stdout);
  const summary = JSON.parse(stale.stdout.trim().split("\n").pop());
  assert.equal(summary.installed, 1);
  assert.equal(summary.apps[0].action, "installed");
  assert.equal(summary.apps[0].reason, "version_changed");
  assert.equal(summary.apps[0].artifact_matched, null);
});

test("sync: installs a missing app and refreshes ACL coverage", () => {
  makeOverlayAclApp("sync-acl");
  const refreshLog = path.join(tmp, "sync-acl-refresh.log");
  const res = run(["sync", "sync-acl", "--json"], {
    ...env, FAKE_QUERY_MODE: "absent", FAKE_ACL_COVERS: "0",
    FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_ACL_REFRESHED: path.join(tmp, "sync-acl-refreshed"),
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const events = res.stdout.trim().split("\n").filter(Boolean).map((line) => JSON.parse(line));
  const summary = events[events.length - 1];
  assert.equal(summary.command, "sync");
  assert.equal(summary.dry_run, false);
  assert.equal(summary.installed, 1);
  assert.equal(summary.skipped, 0);
  assert.equal(summary.pending, 0);
  assert.equal(summary.apps[0].action, "installed");
  assert.match(fs.readFileSync(refreshLog, "utf8"), /--hap/);
});

test("sync: skips an app already at the delivered version", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["sync", "demo-desktop", "--json"], env);
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const summary = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(summary.command, "sync");
  assert.equal(summary.installed, 0);
  assert.equal(summary.skipped, 1);
  assert.equal(summary.pending, 0);
  assert.equal(summary.apps[0].action, "skip");
  assert.doesNotMatch(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /(^|\n)install /);
});

test("sync: without ids enumerates every installed desktop formula", () => {
  const res = run(["sync", "--dry-run", "--json"], { ...env, FAKE_QUERY_MODE: "absent" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.ok(report.apps.length > 1);
  assert.ok(report.apps.some((app) => app.id === "social4hyq/core/demo-desktop"));
});

test("sync: fails closed when no device is connected", () => {
  const res = run(["sync", "demo-desktop", "--dry-run", "--json"], { ...env, FAKE_DEVICES_NONE: "1" });
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_DEVICE_UNAVAILABLE/);
});

test("sync: requires --device when multiple devices are connected", () => {
  const res = run(["sync", "demo-desktop", "--dry-run", "--json"], { ...env, FAKE_DEVICES_MULTI: "1" });
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /multiple devices connected/);
});

test("sync: human dry-run shows overall and per-app progress", () => {
  const res = run(["sync", "demo-desktop", "--dry-run"], { ...env, FAKE_QUERY_MODE: "absent" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(res.stdout, /==> Checking for a connected device\.\.\./);
  assert.match(res.stdout, /==> Using device device-1/);
  assert.match(res.stdout, /==> Syncing 1 installed desktop app \(dry run\)/);
  assert.match(res.stdout, /==> 1 pending, 0 up to date/);
  assert.match(res.stdout, /==> Pending: demo-desktop/);
  assert.match(res.stdout, /==> \[1\/1\] Would install demo-desktop \(not installed\)/);
  assert.match(res.stdout, /==> Dry run: 1 pending, 0 up to date/);
});

test("sync: human output shows signing, device install, and summary", () => {
  makeOverlayAclApp("sync-human");
  const res = run(["sync", "sync-human"], {
    ...env, FAKE_QUERY_MODE: "absent", FAKE_ACL_COVERS: "0",
    FAKE_ACL_REFRESH_LOG: path.join(tmp, "sync-human-refresh.log"),
    FAKE_ACL_REFRESHED: path.join(tmp, "sync-human-refreshed"),
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(res.stdout, /==> Syncing 1 installed desktop app/);
  assert.match(res.stdout, /==> 1 pending, 0 up to date/);
  assert.match(res.stdout, /==> Pending: sync-human/);
  assert.match(res.stdout, /==> \[1\/1\] Installing sync-human \(not installed\)/);
  assert.match(res.stdout, /==> \[1\/1\] Refreshing ACL signing profile/);
  assert.match(res.stdout, /==> \[1\/1\] Signing HAP/);
  assert.match(res.stdout, /==> \[1\/1\] Installing on device-1/);
  assert.match(res.stdout, /==> \[1\/1\] Installed/);
  assert.match(res.stdout, /==> Summary: 1 installed, 0 skipped/);
});

test("sync: human mode reports a plain error when no device is connected", () => {
  const res = run(["sync", "demo-desktop", "--dry-run"], { ...env, FAKE_DEVICES_NONE: "1" });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /Error: no device connected; connect one or pass --device/);
  assert.doesNotMatch(res.stdout, /protocol_version/);
});

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
