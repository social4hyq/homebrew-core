#!/usr/bin/env node
"use strict";
// Dual-backend contract tests with fake hdc. No real device, no sideload API.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const crypto = require("node:crypto");
const { spawnSync } = require("node:child_process");

const CLI = path.join(__dirname, "ohos-device.cjs");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ohos-device-test-"));
let passed = 0, failed = 0;
function test(name, fn) {
  try { fn(); passed += 1; console.log("PASS", name); }
  catch (e) { failed += 1; console.error("FAIL", name, "-", e.message); }
}
function fakeHdc(scenario) {
  const p = path.join(tmp, `fake-hdc-${scenario}.sh`);
  fs.writeFileSync(p, `#!/usr/bin/env bash
logf="\${FAKE_HDC_LOG:-/dev/null}"
printf '%s\\n' "$*" >> "$logf"
# strip leading "-t <device>" so case matching works regardless of target
args=("$@")
if [ "\${args[0]}" = "-t" ]; then args=("\${args[@]:2}"); fi
set -- "\${args[@]}"
case "$1 $2" in
  "list targets")
    if [ "\${FAKE_HDC_EMPTY:-0}" = "1" ]; then
      if [ -n "\${FAKE_HDC_RECONNECTED_FILE:-}" ] && [ -f "$FAKE_HDC_RECONNECTED_FILE" ]; then echo "tablet-1"; else echo "[Empty]"; fi
    elif [ -n "\${FAKE_HDC_MULTI:-}" ]; then printf 'tablet-1\ntablet-2\n'
    elif [ -n "\${FAKE_HDC_UNAUTHORIZED_LINE:-}" ]; then echo "tablet-1 unauthorized"
    elif [ -n "\${FAKE_HDC_RECONNECT+x}" ]; then echo "127.0.0.1:\${FAKE_HDC_PORT:-43673}"
    else echo "tablet-1"; fi ;;
  "tconn 127.0.0.1:"*)
    if [ "\${FAKE_TCONN_UNAUTHORIZED:-0}" = "1" ]; then echo "error: device unauthorized" >&2; exit 1; fi
    if [ "\${FAKE_TCONN_FAIL:-0}" = "1" ]; then echo "CreateConnect failed" >&2; exit 1; fi
    if [ -n "\${FAKE_HDC_RECONNECTED_FILE:-}" ]; then touch "$FAKE_HDC_RECONNECTED_FILE"; fi
    echo "Target is connected, repeat operation" ;;
  "shell echo")
    if [ "\${FAKE_SHELL_UNAUTHORIZED:-0}" = "1" ]; then echo "error: device unauthorized"; exit 1; fi
    echo "$3"; exit 0 ;;
  "file send") exit 0 ;;
  "shell bm")
    case "$3" in
      install)
        if [ -n "\${FAKE_BM_INSTALL+x}" ]; then printf '%s' "\$FAKE_BM_INSTALL";
        else echo "install bundle successfully."; fi ;;
      dump)
        if [ -n "\${FAKE_BM_DUMP+x}" ]; then printf '%s' "\$FAKE_BM_DUMP";
        else echo '{"app":{"bundleName":"com.example.app","versionCode":42,"versionName":"1.0"},"reqPermissionStates":[]}'; fi ;;
      uninstall) echo "uninstall bundle successfully" ;;
    esac
    exit 0 ;;
  "shell aa") echo "aa ok"; exit 0 ;;
  "shell ps") printf '%s\n' "\${FAKE_PS:-u 1 1 com.example.app}"; exit 0 ;;
  "shell hilog") echo "log line"; exit 0 ;;
esac
exit 0
`);
  fs.chmodSync(p, 0o755);
  return p;
}
function makeSignedHap() {
  const p = path.join(tmp, "signed.hap");
  fs.writeFileSync(p, Buffer.concat([Buffer.from([0x50, 0x4b, 3, 4]), Buffer.alloc(200, 7)]));
  return p;
}
function run(args, hdc, extraEnv = {}) {
  return spawnSync(process.execPath, [CLI, ...args], {
    encoding: "utf8", env: { ...process.env, HDC: hdc, FAKE_HDC_LOG: path.join(tmp, "hdc.log"), ...extraEnv },
  });
}
function events(res) {
  return (res.stdout || "").trim().split("\n").filter(Boolean).map((l) => JSON.parse(l));
}
function req(over = {}) {
  const hap = makeSignedHap();
  return { protocol_version: 1, method: "hdc", device: "tablet-1", hap_path: hap,
    hap_sha256: crypto.createHash("sha256").update(fs.readFileSync(hap)).digest("hex"),
    expected: { bundle_id: "com.example.app", version_code: 42 }, wait: true, ...over };
}
function writeReq(r, name) {
  const p = path.join(tmp, name || "req.json"); fs.writeFileSync(p, JSON.stringify(r)); return p;
}

const hdc = fakeHdc("ok");

// fake param: reports the local-emulator hdc port; can be made to fail.
function fakeParam(port) {
  const p = path.join(tmp, "fake-param.sh");
  fs.writeFileSync(p, `#!/usr/bin/env bash
if [ "\${FAKE_PARAM_FAIL:-0}" = "1" ]; then echo 'Get parameter fail' >&2; exit 1; fi
echo "persist.hdc.port: \${FAKE_PARAM_PORT:-${port}}"
`);
  fs.chmodSync(p, 0o755);
  return p;
}
const param = fakeParam("43673");

test("backends list: hdc available, sideload unavailable (fail-closed)", () => {
  const res = run(["backends", "list"], hdc);
  assert.equal(res.status, 0, res.stderr);
  const bs = events(res)[0].backends;
  const hdcB = bs.find((b) => b.backend === "hdc");
  const slB = bs.find((b) => b.backend === "sideload");
  assert.equal(hdcB.available, true);
  assert.equal(slB.available, false);
  assert.match(slB.unavailable_reason, /not published/);
});

test("hdc backend: install emits installing->installed with post verification", () => {
  const rf = writeReq(req());
  const res = run(["install", "--request", rf], hdc);
  assert.equal(res.status, 0, res.stderr);
  const ev = events(res);
  assert.equal(ev[0].type, "install_state");
  assert.equal(ev[0].state, "installing");
  const last = ev[ev.length - 1];
  assert.equal(last.type, "install_result");
  assert.equal(last.state, "installed");
  assert.equal(last.verification.bundle_matched, true);
  assert.equal(last.verification.version_matched, true);
  assert.ok(last.verification.unsupported.includes("certificate_verify"));
});

test("hdc backend: bm install rejection with exit 0 fails the install", () => {
  // hdc reports 0 even when the installer refuses the bundle (acl grant
  // failures print the error and exit 0 through hdc shell).
  const rf = writeReq(req(), "req-reject.json");
  const res = run(["install", "--request", rf], hdc, {
    FAKE_BM_INSTALL: "error: install failed due to grant request permissions failed.\nPermissionName: ohos.permission.CUSTOM_SANDBOX",
  });
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_INSTALL_FAILED/);
  assert.match(res.stdout, /grant request permissions/);
});

test("hdc backend: bm install without the success line fails", () => {
  const rf = writeReq(req(), "req-nosuccess.json");
  const res = run(["install", "--request", rf], hdc, { FAKE_BM_INSTALL: "some unrelated text" });
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_INSTALL_FAILED/);
});

test("explicit sideload: fail closed BEFORE any hdc call", () => {
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  const rf = writeReq(req({ method: "sideload" }), "req-sl.json");
  const res = run(["install", "--request", rf], hdc);
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_BACKEND_UNAVAILABLE/);
  assert.equal(fs.readFileSync(path.join(tmp, "hdc.log"), "utf8").trim(), "", "no hdc call allowed");
});

test("no pending file created on failure", () => {
  const rf = writeReq(req({ method: "sideload" }), "req-failcase.json"); // Do not include "pending" in the filename.
  const before = fs.readdirSync(tmp).filter((f) => f.startsWith("pending")).length;
  run(["install", "--request", rf], hdc);
  const after = fs.readdirSync(tmp).filter((f) => f.startsWith("pending")).length;
  assert.equal(after, before);
});

test("install-status: unsupported, no fabricated ID", () => {
  const res = run(["install-status", "--operation-id", "fake-op"], hdc);
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_STATUS_QUERY_UNSUPPORTED/);
});

test("uninstall: default keeps data (-k), --purge omits it", () => {
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  let res = run(["uninstall", "--bundle-id", "com.example.app"], hdc);
  assert.equal(res.status, 0, res.stderr);
  let log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /bm uninstall -n com\.example\.app -k/);
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  res = run(["uninstall", "--bundle-id", "com.example.app", "--purge"], hdc);
  assert.equal(res.status, 0, res.stderr);
  log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /bm uninstall -n com\.example\.app$/m);
});

test("start/stop/status: only device lifecycle, no sign or download", () => {
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  let res = run(["start", "--bundle-id", "com.example.app", "--module", "entry", "--ability", "EntryAbility"], hdc);
  assert.equal(res.status, 0, res.stderr);
  res = run(["status", "--bundle-id", "com.example.app"], hdc);
  assert.equal(res.status, 0, res.stderr);
  assert.equal(events(res)[0].running, true);
  const log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /aa start/);
  assert.doesNotMatch(log, /sign|download|keystore/i);
});

test("status: only an exact process-name field counts as running", () => {
  const decoy = "u 1 1 vim /data/app/el2/100/base/com.example.app/files/edit.log";
  let res = run(["status", "--bundle-id", "com.example.app"], hdc, { FAKE_PS: decoy });
  assert.equal(res.status, 0, res.stderr);
  assert.equal(events(res)[0].running, false);

  res = run(["status", "--bundle-id", "com.example.app"], hdc, { FAKE_PS: "u 1 1 com.example.app:NetworkService" });
  assert.equal(res.status, 0, res.stderr);
  assert.equal(events(res)[0].running, false);

  res = run(["status", "--bundle-id", "com.example.app"], hdc, { FAKE_PS: "u 1 1 com.example.app" });
  assert.equal(events(res)[0].running, true);

  // The status call itself contains the bundle id as an argument; its process
  // name is `node`, so it must not be mistaken for the app.
  const self = "u 1 1 0 00:00:00 ? 00:00:00 node ohos-device.cjs status --bundle-id com.example.app";
  res = run(["status", "--bundle-id", "com.example.app"], hdc, { FAKE_PS: self });
  assert.equal(events(res)[0].running, false);
});

test("wrong protocol_version fails closed", () => {
  const rf = writeReq(req({ protocol_version: 9 }), "req-badver.json");
  const res = run(["install", "--request", rf], hdc);
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_UNSUPPORTED_PROTOCOL/);
});

// Real `bm dump -n` shape: a "<bundleName>:" line, then a pretty-printed JSON
// document with top-level versionName/versionCode and applicationInfo.bundleName.
const REAL_DUMP = "com.example.app:\n" + JSON.stringify({
  appId: "com.example.app_deadbeef",
  applicationInfo: { bundleName: "com.example.app" },
  versionName: "1.0",
  versionCode: 42,
}, null, 4);

test("query: reports an installed bundle with manifest versions and running state", () => {
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, {
    FAKE_BM_DUMP: REAL_DUMP, FAKE_PS: "u 1 1 com.example.app",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const q = events(res)[0];
  assert.equal(q.command, "query");
  assert.equal(q.installed, true);
  assert.equal(q.version_name, "1.0");
  assert.equal(q.version_code, 42);
  assert.equal(q.running, true);
});

test("query: a bundle name prefix and pretty printing do not break parsing", () => {
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, {
    FAKE_BM_DUMP: REAL_DUMP, FAKE_PS: "u 1 1 other.process",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  assert.equal(events(res)[0].running, false);
});

test("query: an unknown bundle is absent even though bm exits 0", () => {
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, {
    FAKE_BM_DUMP: "error: failed to get information and the parameters may be wrong.\n",
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const q = events(res)[0];
  assert.equal(q.installed, false);
  assert.equal(q.running, false);
  assert.equal(q.version_name, null);
  assert.equal(q.version_code, null);
});

test("query: unparseable output fails closed as unknown, never absent", () => {
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, { FAKE_BM_DUMP: "garbage" });
  assert.notEqual(res.status, 0);
  const q = events(res)[0];
  assert.equal(q.installed, null);
  assert.equal(q.error.code, "ERR_BACKEND_UNAVAILABLE");
});

test("query: a mismatched bundle identity is unknown, not absent", () => {
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, {
    FAKE_BM_DUMP: JSON.stringify({ applicationInfo: { bundleName: "com.other.app" }, versionName: "1.0", versionCode: 1 }),
  });
  assert.notEqual(res.status, 0);
  const q = events(res)[0];
  assert.equal(q.installed, null);
  assert.equal(q.error.code, "ERR_BUNDLE_MISMATCH");
});

test("query: never installs, signs or starts anything", () => {
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, { FAKE_BM_DUMP: REAL_DUMP });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /bm dump -n com\.example\.app/);
  assert.doesNotMatch(log, /bm install|bm uninstall|aa start|sign/i);
});

test("query: --bundle-id is required", () => {
  const res = run(["query"], hdc);
  assert.notEqual(res.status, 0);
  assert.match(res.stdout, /ERR_INVALID_REQUEST/);
});

// ---- reconnect: local-emulator hdc target recovery via persist.hdc.port ----
test("reconnect: reads persist.hdc.port and reconnects the local target", () => {
  const res = run(["reconnect", "--json"], hdc, { OHOS_DEVICE_PARAM: param, FAKE_HDC_RECONNECT: "1" });
  assert.equal(res.status, 0, res.stderr);
  const ev = events(res)[0];
  assert.equal(ev.command, "reconnect");
  assert.equal(ev.target, "127.0.0.1:43673");
  assert.equal(ev.connected, true);
  const log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /tconn 127\.0\.0\.1:43673/);
});

test("reconnect: reports already_connected when target was present", () => {
  // fake hdc already returns the target before tconn in this scenario
  const res = run(["reconnect", "--json"], hdc, { OHOS_DEVICE_PARAM: param, FAKE_HDC_RECONNECT: "1" });
  assert.equal(res.status, 0, res.stderr);
  const ev = events(res)[0];
  assert.equal(ev.already_connected, true);
});

test("reconnect: fails closed when persist.hdc.port is unavailable", () => {
  const res = run(["reconnect", "--json"], hdc, { OHOS_DEVICE_PARAM: param, FAKE_PARAM_FAIL: "1" });
  assert.notEqual(res.status, 0);
  const ev = events(res).pop();
  assert.equal(ev.error.code, "ERR_BACKEND_UNAVAILABLE");
});

test("reconnect: fails closed when hdc tconn fails", () => {
  const res = run(["reconnect", "--json"], hdc, {
    OHOS_DEVICE_PARAM: param, FAKE_HDC_RECONNECT: "1", FAKE_TCONN_FAIL: "1",
  });
  assert.notEqual(res.status, 0);
  const ev = events(res).pop();
  assert.equal(ev.error.code, "ERR_BACKEND_UNAVAILABLE");
});

// ---- diagnose: actionable hdc/device connection checks ----------------
test("diagnose: reports a connected target with a read-only shell probe", () => {
  fs.writeFileSync(path.join(tmp, "hdc.log"), "");
  const res = run(["diagnose", "--json"], hdc);
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = events(res)[0];
  assert.equal(d.command, "diagnose");
  assert.equal(d.ok, true);
  assert.equal(d.device, "tablet-1");
  assert.equal(d.target_kind, "remote");
  const log = fs.readFileSync(path.join(tmp, "hdc.log"), "utf8");
  assert.match(log, /shell echo ohos-device-probe/);
  assert.doesNotMatch(log, /bm install|bm uninstall|file send/);
});

test("diagnose: local loopback target is classified as local", () => {
  const res = run(["diagnose", "--json"], hdc, { OHOS_DEVICE_PARAM: param, FAKE_HDC_RECONNECT: "1" });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = events(res)[0];
  assert.equal(d.ok, true);
  assert.equal(d.target_kind, "local");
  assert.equal(d.device, "127.0.0.1:43673");
});

test("diagnose: missing hdc reports HDC_NOT_FOUND with a fix", () => {
  const res = run(["diagnose", "--json"], path.join(tmp, "no-such-hdc"));
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.status, "failed");
  assert.equal(d.code, "HDC_NOT_FOUND");
  assert.ok(d.fix.steps.length > 0);
});

test("diagnose: empty targets + unavailable local port guides developer mode", () => {
  const res = run(["diagnose", "--json"], hdc, {
    OHOS_DEVICE_PARAM: param, FAKE_HDC_EMPTY: "1", FAKE_PARAM_FAIL: "1",
  });
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.code, "HDC_LOCAL_SERVICE_UNAVAILABLE");
  assert.ok(d.fix.steps.some((step) => /开发者模式/.test(step)));
  assert.ok(d.fix.steps.some((step) => /USB 调试|无线调试/.test(step)));
});

test("diagnose: tconn failure reports local connect failure with raw detail", () => {
  const res = run(["diagnose", "--json"], hdc, {
    OHOS_DEVICE_PARAM: param, FAKE_HDC_EMPTY: "1", FAKE_TCONN_FAIL: "1",
  });
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.code, "HDC_LOCAL_CONNECT_FAILED");
  assert.match(d.detail, /CreateConnect failed/);
  assert.ok(d.fix.steps.some((step) => /开发者模式/.test(step)));
});

test("diagnose: tconn unauthorized reports authorization steps", () => {
  const res = run(["diagnose", "--json"], hdc, {
    OHOS_DEVICE_PARAM: param, FAKE_HDC_EMPTY: "1", FAKE_TCONN_UNAUTHORIZED: "1",
  });
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.code, "DEVICE_UNAUTHORIZED");
  assert.ok(d.fix.steps.some((step) => /允许调试/.test(step)));
});

test("diagnose: successful tconn recovers an empty target list", () => {
  const marker = path.join(tmp, "diagnose-reconnected");
  const res = run(["diagnose", "--json"], hdc, {
    OHOS_DEVICE_PARAM: param, FAKE_HDC_EMPTY: "1", FAKE_HDC_RECONNECTED_FILE: marker,
  });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const d = events(res)[0];
  assert.equal(d.ok, true);
  assert.equal(d.device, "tablet-1");
  assert.equal(d.reconnected, true);
});

test("diagnose: multiple targets require --device and pass with a specific target", () => {
  const ambiguous = run(["diagnose", "--json"], hdc, { FAKE_HDC_MULTI: "1" });
  assert.notEqual(ambiguous.status, 0);
  const a = events(ambiguous)[0];
  assert.equal(a.code, "DEVICE_AMBIGUOUS");
  assert.match(a.fix.command, /--device/);

  const chosen = run(["diagnose", "--json", "--device", "tablet-1"], hdc, { FAKE_HDC_MULTI: "1" });
  assert.equal(chosen.status, 0, chosen.stderr + chosen.stdout);
  assert.equal(events(chosen)[0].device, "tablet-1");
});

test("diagnose: unauthorized shell probe reports device authorization", () => {
  const res = run(["diagnose", "--json"], hdc, { FAKE_SHELL_UNAUTHORIZED: "1" });
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.code, "DEVICE_UNAUTHORIZED");
  assert.ok(d.fix.steps.some((step) => /允许调试/.test(step)));
});

test("diagnose: missing selected device reports DEVICE_NOT_FOUND", () => {
  const res = run(["diagnose", "--json", "--device", "tablet-9"], hdc);
  assert.notEqual(res.status, 0);
  const d = events(res)[0];
  assert.equal(d.code, "DEVICE_NOT_FOUND");
  assert.ok(d.targets.includes("tablet-1"));
  assert.equal(d.fix.kind, "command");
});

test("query: reports distribution_type and provision_type from bm dump", () => {
  const dump = "com.example.app:\n" + JSON.stringify({
    applicationInfo: {
      bundleName: "com.example.app",
      appDistributionType: "developer_id",
      appProvisionType: "release",
    },
    versionName: "1.1.3",
    versionCode: 10001004,
  }, null, 2);
  const res = run(["query", "--bundle-id", "com.example.app"], hdc, { FAKE_BM_DUMP: dump });
  assert.equal(res.status, 0, res.stderr + res.stdout);
  const q = events(res)[0];
  assert.equal(q.installed, true);
  assert.equal(q.distribution_type, "developer_id");
  assert.equal(q.provision_type, "release");
});

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
