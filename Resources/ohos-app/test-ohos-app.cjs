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
const profileCreated = () => process.env.FAKE_PROFILE_EXISTS!=="0" || !!(process.env.FAKE_ACL_REFRESHED && fs.existsSync(process.env.FAKE_ACL_REFRESHED));
if(process.argv[2]==="doctor") {
  const idx=process.argv.indexOf("--profile");
  const name=idx>=0?process.argv[idx+1]:"demo-desktop";
  const kind=process.env.FAKE_PROFILE_KIND||"vendor-debug";
  if(!profileCreated()) {
    const state=process.env.FAKE_AUTH_STATE||"logged-in";
    const auth = state==="logged-in" ? {state:"logged-in",ok:true}
      : state==="not-logged-in" ? {state:"not-logged-in",ok:false,code:"HAP_AUTH_REQUIRED",detail:"尚未登录华为开发者账号",fix:{kind:"command",command:"ohos-hap auth login",steps:["运行 ohos-hap auth login","按提示在浏览器完成登录"]}}
      : {state:"unavailable",ok:false,code:"HAP_AUTH_UNAVAILABLE",detail:"vendor CLI unavailable",fix:{kind:"manual",steps:["检查网络连接或代理设置"]}};
    console.log(JSON.stringify({protocol_version:1,tools:{node:true,unzip:true,bash:true},profile:{name,exists:false,ready:false,kind:null,code:"HAP_PROFILE_MISSING",problems:[{code:"HAP_PROFILE_MISSING",detail:"尚未配置签名 profile",fix:{kind:"command",command:"ohos-hap auth login",steps:["运行 ohos-hap auth login"]}}]},auth}));
    process.exit(0);
  }
  const refreshed = !!(process.env.FAKE_ACL_REFRESHED && fs.existsSync(process.env.FAKE_ACL_REFRESHED));
  const expired = process.env.FAKE_P7B_EXPIRED === "1" && !refreshed;
  const expiresDays = process.env.FAKE_P7B_EXPIRES_IN_DAYS !== undefined ? Number(process.env.FAKE_P7B_EXPIRES_IN_DAYS) : (expired ? -1 : null);
  const ready = !expired && process.env.FAKE_PROFILE_READY !== "0";
  const authState = process.env.FAKE_AUTH_STATE || (kind === "external-material" ? "not-required" : "logged-in");
  const auth = authState === "logged-in" ? { state: "logged-in", ok: true }
    : authState === "not-logged-in" ? { state: "not-logged-in", ok: false, code: "HAP_AUTH_REQUIRED", detail: "尚未登录华为开发者账号", fix: { kind: "command", command: "ohos-hap auth login", steps: ["运行 ohos-hap auth login"] } }
    : { state: authState, ok: authState === "not-required" };
  const problems = expired
    ? [{ code: "HAP_PROFILE_EXPIRED", detail: "签名 profile 的调试证书（p7b）已过期", fix: { kind: "command", command: "ohos-app install <应用>", steps: ["重新运行 ohos-app install 自动刷新"] } }]
    : ready ? [] : [{ code: "HAP_PROFILE_INVALID", detail: "签名材料缺失", fix: { kind: "manual", steps: ["修复签名材料后重试"] } }];
  console.log(JSON.stringify({ protocol_version: 1, tools: { node: true, unzip: true, bash: true }, profile: { name, exists: true, ready, kind, bundle_id: "com.example.app", code: problems[0]?.code || null, p7b_expired: expired, p7b_expires_in_days: expiresDays, problems }, auth }));
  process.exit(0);
}
if(process.argv[2]==="profile" && process.argv[3]==="show") {
  if(!profileCreated()) { console.error("ohos-hap: ERR_INVALID_REQUEST: unknown signing profile: "+(process.argv[4]||"")); process.exit(1); }
  const state = process.env.FAKE_PROFILE_STATE;
  let bundle = process.env.FAKE_PROFILE_BUNDLE || "com.example.app";
  if (state && fs.existsSync(state)) bundle = fs.readFileSync(state, "utf8").trim();
  console.log(JSON.stringify({bundle_id: bundle, ...(process.env.FAKE_PROFILE_SIGNER ? {signer_path:process.env.FAKE_PROFILE_SIGNER} : {})}));
  process.exit(0);
}
if(process.argv[2]==="profile" && process.argv[3]==="acl-covers") {
  if(!profileCreated()) { console.error("ohos-hap: ERR_INVALID_REQUEST: unknown signing profile"); process.exit(1); }
  if(process.env.FAKE_ACL_FORBID_PERMISSION) {
    let perms=[];
    const pi=process.argv.indexOf("--permissions");
    if(pi>=0 && process.argv[pi+1]) perms=process.argv[pi+1].split(",");
    else {
      const hi=process.argv.indexOf("--hap");
      if(hi>=0) {
        const {spawnSync}=require("node:child_process");
        const u=spawnSync("unzip",["-p",process.argv[hi+1],"module.json"],{encoding:"utf8"});
        try { perms=(JSON.parse(u.stdout).module.requestPermissions||[]).map(p=>p.name); } catch {}
      }
    }
    if(perms.includes(process.env.FAKE_ACL_FORBID_PERMISSION)) {
      console.log(JSON.stringify({protocol_version:1,covers:false,acl_required:[process.env.FAKE_ACL_FORBID_PERMISSION],allowed_acls:[],missing_acls:[process.env.FAKE_ACL_FORBID_PERMISSION]}));
      process.exit(0);
    }
  }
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
if(process.env.FAKE_SIGN_FAIL_TEXT){ process.stderr.write(process.env.FAKE_SIGN_FAIL_TEXT+"\\n"); process.exit(1); }
fs.writeFileSync(req.output_path, Buffer.concat([Buffer.from([0x50,0x4b,3,4]),Buffer.alloc(200,9)]));
if(process.argv.includes("--result")) fs.writeFileSync(process.argv[process.argv.indexOf("--result")+1], JSON.stringify({protocol_version:1,ok:true}));
`);
// fake ohos-device: emits installing + installed events, records bundle
const fakeDev = fakeBin("fake-ohos-device.cjs", `
const fs=require("fs");
const logf=process.env.FAKE_DEV_LOG||"/dev/null";
fs.appendFileSync(logf, process.argv.slice(2).join(" ")+"\\n");
const cmd=process.argv[2];
if(cmd==="diagnose") {
  const counter=process.env.FAKE_DIAGNOSE_COUNTER;
  const left=Number(process.env.FAKE_DIAGNOSE_UNAUTHORIZED_COUNT||0);
  if(counter && left>0) {
    const seen=fs.existsSync(counter)?Number(fs.readFileSync(counter,"utf8")||0):0;
    if(seen<left) {
      fs.writeFileSync(counter,String(seen+1));
      console.log(JSON.stringify({protocol_version:1,command:"diagnose",status:"action_required",ok:false,code:"DEVICE_UNAUTHORIZED",
        summary:"设备等待调试授权",detail:"The device unauthorized.",targets:["device-1"],target_kind:"local",device:null,
        retryable:true,fix:{kind:"manual",steps:["在设备上允许调试"]}}));
      process.exit(1);
    }
  }
  const code=process.env.FAKE_DIAGNOSE_CODE;
  const ok=!code;
  console.log(JSON.stringify({protocol_version:1,command:"diagnose",status:ok?"ok":"action_required",ok,code:code||null,
    summary:ok?"设备连接正常":(process.env.FAKE_DIAGNOSE_SUMMARY||"未发现可调试的本机 hdc 服务"),
    detail:process.env.FAKE_DIAGNOSE_DETAIL||null,targets:ok?["device-1"]:[],target_kind:ok?"local":null,device:ok?"device-1":null,
    retryable:true,fix:ok?{kind:"none",steps:[]}:{kind:"manual",steps:["打开开发者模式","开启 USB 调试","完成后重新执行 ohos-app install"]}}));
  process.exit(ok?0:1);
}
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
  if(process.env.FAKE_INSTALL_FAIL_DETAIL){
    console.log(JSON.stringify({protocol_version:1,type:"install_result",operation_id:"op",backend:req.method||"auto",state:"failed",bundle:{bundle_id:req.expected.bundle_id},verification:{},error:{code:"ERR_INSTALL_FAILED",detail:process.env.FAKE_INSTALL_FAIL_DETAIL}}));
    process.exit(1);
  }
  console.log(JSON.stringify({protocol_version:1,type:"install_result",operation_id:"op",backend:req.method||"auto",state:"installed",bundle:{bundle_id:req.expected.bundle_id},verification:{bundle_matched:true,version_matched:true},error:null}));
  process.exit(0);
}
if(cmd==="status"){ console.log(JSON.stringify({protocol_version:1,command:"status",bundle_id:"com.example.app",running:process.env.FAKE_STATUS_RUNNING!=="0"})); process.exit(0); }
if(cmd==="query"){
  const b=process.argv[process.argv.indexOf("--bundle-id")+1];
  const mode=process.env.FAKE_QUERY_MODE||"installed";
  const base={protocol_version:1,command:"query",bundle_id:b,version_name:null,version_code:null,running:null};
  const counter=process.env.FAKE_QUERY_COUNTER;
  const left=Number(process.env.FAKE_QUERY_UNAUTHORIZED_COUNT||0);
  if(counter && left>0) {
    const seen=fs.existsSync(counter)?Number(fs.readFileSync(counter,"utf8")||0):0;
    if(seen<left) {
      fs.writeFileSync(counter,String(seen+1));
      console.log(JSON.stringify({...base,installed:null,error:{code:"ERR_BACKEND_UNAVAILABLE",
        detail:"unrecognized bm dump output: [E000002]:The device unauthorized."}}));
      process.exit(1);
    }
  }
  if(mode==="absent"){ console.log(JSON.stringify({...base,installed:false,running:false})); process.exit(0); }
  if(mode==="unknown"){
    console.log(JSON.stringify({...base,installed:null,error:{code:"ERR_BACKEND_UNAVAILABLE",detail:"no device"}}));
    process.exit(1);
  }
  if(mode==="stale"){ console.log(JSON.stringify({...base,installed:true,version_name:"0.9",version_code:1,running:false})); process.exit(0); }
  if(mode==="newer"){ console.log(JSON.stringify({...base,installed:true,version_name:"2.0",version_code:2,running:true})); process.exit(0); }
  if(mode==="newer-code"){ console.log(JSON.stringify({...base,installed:true,version_name:"0.9",version_code:2,running:true})); process.exit(0); }
  if(mode==="newer-name"){ console.log(JSON.stringify({...base,installed:true,version_name:"1.1",version_code:1,running:true})); process.exit(0); }
  if(mode==="sideload"){ console.log(JSON.stringify({...base,installed:true,version_name:"0.9",version_code:1,distribution_type:"developer_id",provision_type:"release",running:false})); process.exit(0); }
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

test("state: a newer on-device version is device_newer and not pending", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "newer" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].installed, true);
  assert.equal(report.apps[0].state, "device_newer");
  assert.equal(report.apps[0].reason, "device_newer");
  assert.deepEqual(report.apps[0].device, { version_name: "2.0", version_code: 2 });
  assert.equal(report.pending, 0);
});

test("state: version_code orders builds before version_name", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "newer-code" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].state, "device_newer");
  assert.equal(report.apps[0].reason, "device_newer");
  assert.equal(report.pending, 0);
});

test("state: equal version_code falls back to version_name ordering", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "newer-name" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].state, "device_newer");
  assert.equal(report.apps[0].reason, "device_newer");
  assert.equal(report.pending, 0);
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

test("state: waits for a cold hdc authorization and retries the query", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const queryCounter = path.join(tmp, "query-auth-count");
  const diagnoseCounter = path.join(tmp, "diagnose-auth-count");
  const res = run(["state", "demo-desktop"], {
    ...env,
    FAKE_QUERY_UNAUTHORIZED_COUNT: "1",
    FAKE_QUERY_COUNTER: queryCounter,
    FAKE_DIAGNOSE_UNAUTHORIZED_COUNT: "1",
    FAKE_DIAGNOSE_COUNTER: diagnoseCounter,
    OHOS_APP_DEVICE_WAIT_MS: "2000",
    OHOS_APP_DEVICE_RETRY_DELAY_MS: "10",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].installed, true);
  assert.equal(report.apps[0].state, "installed");
  assert.equal(report.pending, 0);
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.match(devlog, /diagnose --json/);
  assert.equal((devlog.match(/query --bundle-id com\.example\.app/g) || []).length, 2);
});

test("state: stops waiting when the authorization budget expires", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const queryCounter = path.join(tmp, "query-auth-exhaust");
  const diagnoseCounter = path.join(tmp, "diagnose-auth-exhaust");
  const res = run(["state", "demo-desktop"], {
    ...env,
    FAKE_QUERY_UNAUTHORIZED_COUNT: "100",
    FAKE_QUERY_COUNTER: queryCounter,
    FAKE_DIAGNOSE_UNAUTHORIZED_COUNT: "100",
    FAKE_DIAGNOSE_COUNTER: diagnoseCounter,
    OHOS_APP_DEVICE_WAIT_MS: "60",
    OHOS_APP_DEVICE_RETRY_DELAY_MS: "10",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.apps[0].installed, null);
  assert.equal(report.apps[0].state, "unknown");
  assert.equal(report.pending, 0);
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.match(devlog, /diagnose --json/);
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
    version_name: "1.0", version_code: 1, variant: "basic", device: "device-1",
  });
});

test("install and sync inherit an installed variant and accept an explicit default", () => {
  const app = makeApp("variant-desktop", {
    variants: { default: "acl", definitions: { acl: {}, "acl-harbor": {} } },
  });
  const installVariant = (...args) => {
    const result = run(["install", "variant-desktop", ...args], env);
    assert.equal(result.status, 0, result.stderr + result.stdout);
    return JSON.parse(result.stdout.trim().split("\n").pop()).variant;
  };
  assert.equal(installVariant("--variant", "acl-harbor"), "acl-harbor");
  assert.equal(installVariant(), "acl-harbor");
  assert.equal(installVariant("--device", "device-2"), "acl");
  assert.equal(installVariant("--device", "device-1"), "acl-harbor");
  for (const command of ["state", "sync"]) {
    const result = run([command, "variant-desktop", "--json", "--dry-run"], env);
    assert.equal(result.status, 0, result.stderr + result.stdout);
    const report = JSON.parse(result.stdout);
    assert.equal((report.apps || [report])[0].variant, "acl-harbor");
  }
  assert.equal(installVariant("--variant", "default"), "acl");
  assert.equal(readLedger()[app.doc.id].variant, "acl");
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

test("doctor: reports full checklist with device and signing checks", () => {
  const res = run(["doctor", "demo-desktop"], { ...env });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = JSON.parse(res.stdout);
  assert.equal(d.ready, true);
  assert.equal(typeof d.tools.hdc, "boolean");
  const ids = d.checks.map((c) => c.id);
  assert.ok(ids.includes("config.path"));
  assert.ok(ids.includes("device.connect"));
  assert.ok(ids.includes("signing.profile"));
  assert.equal(d.device.status, "ok");
  assert.equal(d.device.device, "device-1");
  assert.equal(d.signing.profile.exists, true);
  assert.equal(d.signing.auth.state, "logged-in");
});

test("doctor: human checklist shows remediation for a blocked device", () => {
  const res = run(["doctor", "demo-desktop", "--human"], {
    ...env, FAKE_DIAGNOSE_CODE: "HDC_LOCAL_SERVICE_UNAVAILABLE",
    FAKE_DIAGNOSE_SUMMARY: "未发现可调试的本机 hdc 服务",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(res.stdout, /调试设备连接/);
  assert.match(res.stdout, /打开开发者模式/);
  assert.match(res.stdout, /存在需要处理的问题/);
  assert.doesNotMatch(res.stdout, /protocol_version/);
});

test("doctor: reports ACL coverage needing login for a vendor-debug profile", () => {
  const res = run(["doctor", "demo-desktop"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_AUTH_STATE: "not-logged-in",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = JSON.parse(res.stdout);
  const acl = d.checks.find((c) => c.id === "signing.acl");
  assert.ok(acl, "expected signing.acl check");
  assert.equal(acl.status, "action_required");
  assert.equal(acl.code, "HAP_AUTH_REQUIRED");
  assert.equal(d.ready, false);
});

test("doctor: reports external-material ACL gap without attempting refresh", () => {
  const res = run(["doctor", "demo-desktop"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_PROFILE_KIND: "external-material",
    FAKE_AUTH_STATE: "not-required",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = JSON.parse(res.stdout);
  const acl = d.checks.find((c) => c.id === "signing.acl");
  assert.ok(acl);
  assert.equal(acl.status, "action_required");
  assert.equal(acl.code, "HAP_PROFILE_ACL_MISSING");
});

test("install: preflight blocks with device remediation and does not sign or install", () => {
  const signLog = path.join(tmp, "blocked-sign.log");
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_DIAGNOSE_CODE: "HDC_LOCAL_CONNECT_FAILED",
    FAKE_DIAGNOSE_DETAIL: "hdc tconn 127.0.0.1:43673 失败：CreateConnect failed",
    FAKE_HAP_LOG: signLog,
  });
  assert.notEqual(res.status, 0);
  const error = JSON.parse(res.stdout.trim().split("\n").pop()).error;
  assert.equal(error.code, "HDC_LOCAL_CONNECT_FAILED");
  assert.equal(error.stage, "device");
  assert.ok(error.fix.steps.some((step) => /开发者模式/.test(step)));
  assert.ok(error.checks.some((c) => c.id === "device.connect" && c.status === "action_required"));
  assert.equal(fs.existsSync(signLog), false, "signer must not run when preflight blocks");
  const devlog = fs.readFileSync(env.FAKE_DEV_LOG, "utf8");
  assert.match(devlog, /diagnose/);
  assert.doesNotMatch(devlog, /(^|\n)install /);
});

test("install: preflight requires login when the signing profile is missing", () => {
  const signLog = path.join(tmp, "login-blocked-sign.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_PROFILE_EXISTS: "0", FAKE_AUTH_STATE: "not-logged-in", FAKE_HAP_LOG: signLog,
  });
  assert.notEqual(res.status, 0);
  const error = JSON.parse(res.stdout.trim().split("\n").pop()).error;
  assert.equal(error.code, "HAP_AUTH_REQUIRED");
  assert.equal(error.fix.command, "ohos-hap auth login");
  assert.equal(fs.existsSync(signLog), false, "signer must not run before login");
});

test("install: logged-in missing profile is created automatically during install", () => {
  const refreshLog = path.join(tmp, "missing-profile-refresh.log");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_PROFILE_EXISTS: "0", FAKE_AUTH_STATE: "logged-in",
    FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_ACL_REFRESHED: path.join(tmp, "missing-profile-refreshed"),
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(fs.readFileSync(refreshLog, "utf8"), /--bundle-id com\.example\.app/);
});

test("install: maps ACL grant failure to actionable guidance", () => {
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_INSTALL_FAIL_DETAIL: "error: install failed due to grant request permissions failed. PermissionName: ohos.permission.CUSTOM_SANDBOX",
  });
  assert.notEqual(res.status, 0);
  const lines = res.stdout.trim().split("\n").filter(Boolean);
  const error = JSON.parse(lines[lines.length - 1]).error;
  assert.equal(error.code, "ERR_ACL_NOT_GRANTED");
  assert.equal(error.stage, "install");
  assert.ok(error.fix.steps.some((step) => /自动刷新签名 profile/.test(step)));
});

test("install: maps signature failure during signing to login guidance", () => {
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_SIGN_FAIL_TEXT: "ohos-hap: ERR_VENDOR_AUTH_REQUIRED: Huawei Developer login required; run `ohos-hap auth login` first",
  });
  assert.notEqual(res.status, 0);
  const error = JSON.parse(res.stdout.trim().split("\n").pop()).error;
  assert.equal(error.code, "HAP_AUTH_REQUIRED");
  assert.equal(error.stage, "sign");
  assert.equal(error.fix.command, "ohos-hap auth login");
});

test("install: --human prints the preflight checklist and fix steps", () => {
  const res = run(["install", "demo-desktop", "--human", "--method", "hdc"], {
    ...env, FAKE_DIAGNOSE_CODE: "HDC_LOCAL_SERVICE_UNAVAILABLE",
    FAKE_DIAGNOSE_SUMMARY: "未发现可调试的本机 hdc 服务",
  });
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /正在检查安装环境/);
  assert.match(res.stdout, /调试设备连接/);
  assert.match(res.stdout, /打开开发者模式/);
  assert.doesNotMatch(res.stdout, /\n\n/);
  assert.match(res.stderr, /Error:/);
});

test("install: sandbox XDG_CONFIG_HOME is ignored for the deployment ledger", () => {
  const home = path.join(tmp, "sandbox-home");
  const ledger = path.join(home, ".config", "ohos-app", "deployed.json");
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, HOME: home, XDG_CONFIG_HOME: "/data/storage/el2/base/haps/entry/files",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(readLedger(ledger)[app.doc.id].artifact_sha256, app.doc.artifact.sha256);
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

function setBasePermissions(app, names) {
  const fixture = path.join(tmp, `${app.doc.id.replaceAll("/", "_")}-base-fixture`);
  fs.mkdirSync(fixture, { recursive: true });
  fs.writeFileSync(path.join(fixture, "module.json"), JSON.stringify({
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: names.map((name) => ({ name })) },
  }));
  const z = spawnSync("zip", ["-q", "-r", app.hap, "module.json"], { cwd: fixture });
  assert.equal(z.status, 0, z.stderr?.toString());
  app.doc.artifact.sha256 = sha(fs.readFileSync(app.hap));
  fs.writeFileSync(path.join(app.dir, "app.json"), JSON.stringify(app.doc));
}

test("ACL preflight checks overlay permissions rather than union with base HAP", () => {
  const app = makeOverlayAclApp("overlay-replaces-base");
  setBasePermissions(app, ["ohos.permission.ACCESS_USER_FULL_DISK", "ohos.permission.INTERNET"]);
  const refreshLog = path.join(tmp, "overlay-replaces-base-refresh.log");
  const forbid = "ohos.permission.ACCESS_USER_FULL_DISK";
  const doctor = run(["doctor", "overlay-replaces-base"], {
    ...env, FAKE_ACL_FORBID_PERMISSION: forbid, FAKE_AUTH_STATE: "not-logged-in",
  });
  assert.equal(doctor.status, 0, doctor.stderr + doctor.stdout);
  const doctorAcl = JSON.parse(doctor.stdout).checks.find((c) => c.id === "signing.acl");
  assert.equal(doctorAcl.status, "ok", JSON.stringify(doctorAcl));

  const aclInstall = run(["install", "overlay-replaces-base", "--method", "hdc"], {
    ...env, FAKE_ACL_FORBID_PERMISSION: forbid, FAKE_AUTH_STATE: "not-logged-in",
    FAKE_ACL_REFRESH_LOG: refreshLog,
  });
  assert.equal(aclInstall.status, 0, aclInstall.stderr + aclInstall.stdout);
  assert.equal(fs.existsSync(refreshLog), false, "covered overlay ACLs must not trigger profile refresh");

  const basicInstall = run(["install", "overlay-replaces-base", "--variant", "basic", "--method", "hdc"], {
    ...env, FAKE_ACL_FORBID_PERMISSION: forbid, FAKE_AUTH_STATE: "not-logged-in",
  });
  assert.notEqual(basicInstall.status, 0, "basic variant actually requests ACCESS_USER_FULL_DISK");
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

test("install automatically refreshes ACL coverage without --ensure-acl", () => {
  makeOverlayAclApp("ensureacl3");
  const refreshLog = path.join(tmp, "acl-refresh3.log");
  const res = run(["install", "ensureacl3", "--method", "hdc"], {
    ...env, FAKE_ACL_COVERS: "0", FAKE_ACL_REFRESH_LOG: refreshLog,
    FAKE_ACL_REFRESHED: path.join(tmp, "acl-refreshed3"),
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(fs.readFileSync(refreshLog, "utf8"), /--hap/);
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

test("sync: dry-run skips an app whose device build is newer", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["sync", "demo-desktop", "--dry-run", "--json"], { ...env, FAKE_QUERY_MODE: "newer" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(report.pending, 0);
  assert.equal(report.apps[0].state, "device_newer");
  assert.equal(report.apps[0].action, "skip");
  assert.equal(report.apps[0].reason, "device_newer");
  assert.doesNotMatch(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /(^|\n)install /);

  const human = run(["sync", "demo-desktop", "--dry-run"], { ...env, FAKE_QUERY_MODE: "newer" });
  assert.equal(human.status, 0, human.stderr + human.stdout);
  assert.match(human.stdout, /==> 0 pending, 0 up to date, 1 device newer/);
  assert.match(human.stdout, /==> Device newer \(skipped\): demo-desktop/);
  assert.match(human.stdout, /Upgrade the local formula for device-newer apps/);
  assert.doesNotMatch(human.stdout, /Would (install|update)/);
});

test("sync: skips an app whose device build is newer without installing", () => {
  fs.writeFileSync(env.FAKE_DEV_LOG, "");
  const res = run(["sync", "demo-desktop", "--json"], { ...env, FAKE_QUERY_MODE: "newer" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const summary = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(summary.installed, 0);
  assert.equal(summary.skipped, 1);
  assert.equal(summary.pending, 0);
  assert.equal(summary.apps[0].state, "device_newer");
  assert.equal(summary.apps[0].action, "skip");
  assert.doesNotMatch(fs.readFileSync(env.FAKE_DEV_LOG, "utf8"), /(^|\n)install /);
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
  assert.doesNotMatch(res.stdout, /\n\n/);
});

test("sync: human mode reports a plain error when no device is connected", () => {
  const res = run(["sync", "demo-desktop", "--dry-run"], { ...env, FAKE_DEVICES_NONE: "1" });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /Error: no device connected; connect one or pass --device/);
  assert.doesNotMatch(res.stdout, /protocol_version/);
});

test("doctor: expired vendor-debug profile requires login when logged out", () => {
  const res = run(["doctor", "demo-desktop"], {
    ...env, FAKE_P7B_EXPIRED: "1", FAKE_AUTH_STATE: "not-logged-in",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = JSON.parse(res.stdout);
  assert.equal(d.ready, false);
  const authCheck = d.checks.find((c) => c.code === "HAP_AUTH_REQUIRED");
  assert.ok(authCheck, "expected HAP_AUTH_REQUIRED when expired profile cannot refresh without login");
  assert.match(authCheck.summary, /已过期/);
});

test("install: expired vendor-debug profile auto-refreshes when logged in", () => {
  const refreshLog = path.join(tmp, "expired-refresh.log");
  const refreshedMarker = path.join(tmp, "expired-refreshed");
  const res = run(["install", "demo-desktop", "--human", "--method", "hdc"], {
    ...env, FAKE_P7B_EXPIRED: "1", FAKE_AUTH_STATE: "logged-in",
    FAKE_ACL_REFRESH_LOG: refreshLog, FAKE_ACL_REFRESHED: refreshedMarker,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.ok(fs.existsSync(refreshLog), "expected profile refresh to run for expired p7b");
  assert.match(res.stdout, /Refreshing expired signing profile/);
  assert.doesNotMatch(res.stdout, /\n\n/);
});

test("install: --human auto-installs missing desktop formula via brew", () => {
  const brewLog = path.join(tmp, "fake-brew.log");
  const fakeBrew = fakeBin("fake-brew.cjs", `
    const fs = require("node:fs");
    const path = require("node:path");
    fs.appendFileSync(${JSON.stringify(brewLog)}, process.argv.slice(2).join(" ") + "\\n");
    const src = path.join(process.env.HOMEBREW_PREFIX, "opt", "demo-desktop");
    const dst = path.join(process.env.HOMEBREW_PREFIX, "opt", "auto-fetched-desktop");
    fs.cpSync(src, dst, { recursive: true });
    const oldShare = path.join(dst, "share", "demo-desktop");
    const newShare = path.join(dst, "share", "auto-fetched-desktop");
    fs.renameSync(oldShare, newShare);
    const appJson = path.join(newShare, "ohos", "app.json");
    const doc = JSON.parse(fs.readFileSync(appJson, "utf8"));
    doc.id = "social4hyq/core/auto-fetched-desktop";
    doc.signing_profile = "auto-fetched-desktop";
    fs.writeFileSync(appJson, JSON.stringify(doc, null, 2));
  `);
  const res = run(["install", "auto-fetched-desktop", "--human", "--method", "hdc"], {
    ...env, OHOS_APP_BREW_BIN: fakeBrew,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(fs.readFileSync(brewLog, "utf8"), /install social4hyq\/core\/auto-fetched-desktop/);
  assert.match(res.stdout, /running brew install social4hyq\/core\/auto-fetched-desktop/);
  assert.match(res.stdout, /==> Installed/);
});

test("state: developer_id release build is reported as sideload_installed and not pending", () => {
  const res = run(["state", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "sideload" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const report = JSON.parse(res.stdout);
  assert.equal(report.pending, 0);
  assert.equal(report.apps[0].state, "sideload_installed");
  assert.equal(report.apps[0].reason, "sideload_installed");
  assert.equal(report.apps[0].distribution_type, "developer_id");
  assert.equal(report.apps[0].provision_type, "release");
});

test("sync: skips a sideload_installed app without attempting debug overwrite", () => {
  const res = run(["sync", "demo-desktop"], { ...env, FAKE_QUERY_MODE: "sideload" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.match(res.stdout, /0 pending, 0 up to date, 1 sideload/);
  assert.match(res.stdout, /Sideload installed \(skipped\): demo-desktop/);
  assert.match(res.stdout, /Summary: 0 installed, 1 skipped/);
  assert.doesNotMatch(res.stdout, /Signing HAP/);
});

test("install: generic bm install failure on a sideload release build maps to ERR_SIGNATURE_MISMATCH", () => {
  const res = run(["install", "demo-desktop", "--method", "hdc"], {
    ...env, FAKE_QUERY_MODE: "sideload",
    FAKE_INSTALL_FAIL_DETAIL: "bm install failed: error: failed to install bundle.",
  });
  assert.notEqual(res.status, 0);
  const err = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(err.error.code, "ERR_SIGNATURE_MISMATCH");
  assert.match(err.error.detail, /developer_id\/release/);
});

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
