#!/usr/bin/env node
"use strict";
// Contract tests for ohos-hap using a fake signer. No real DevEco CLI, no device.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { spawnSync } = require("node:child_process");

const CLI = path.join(__dirname, "ohos-hap.cjs");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ohos-hap-test-"));
let passed = 0, failed = 0;
function test(name, fn) {
  try { fn(); passed += 1; console.log("PASS", name); }
  catch (e) { failed += 1; console.error("FAIL", name, "-", e.message); }
}
function run(args, env = {}) {
  return spawnSync(process.execPath, [CLI, ...args], {
    encoding: "utf8", env: { ...process.env, ...env },
  });
}
function mkfile(name, content = "x") {
  const p = path.join(tmp, name); fs.writeFileSync(p, content); return p;
}
function writeProfiles(doc) {
  const dir = path.join(tmp, "config/ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  const f = path.join(dir, "profiles.json"); fs.writeFileSync(f, JSON.stringify(doc)); return f;
}
function makeHap() {
  // minimal zip-shaped buffer (PK header) big enough for verifyStructure
  const p = path.join(tmp, "app.hap");
  fs.writeFileSync(p, Buffer.concat([Buffer.from([0x50, 0x4b, 3, 4]), Buffer.alloc(200, 1)]));
  return p;
}
function fakeSigner() {
  // writes a signed HAP to the --outFile argument and echoes a secret-looking token
  const p = path.join(tmp, "fake-signer.sh");
  fs.writeFileSync(p, `#!/bin/sh
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-outFile" ]; then out="$a"; fi
  prev="$a"
done
printf 'PK\\003\\004' > "$out"
head -c 200 /dev/zero >> "$out"
printf 'signer-output secret-should-be-redacted\\n' >&2
exit 0
`);
  fs.chmodSync(p, 0o755);
  return p;
}
function baseRequest(overrides = {}) {
  return {
    protocol_version: 1, input_hap: makeHap(),
    output_path: path.join(tmp, "signed.hap"),
    signing_profile_name: "ext",
    expected: { bundle_id: "com.example.app", version_code: 1 },
    ...overrides,
  };
}

// ---- setup: external profile with env-ref passwords ----
const store = mkfile("store.p12"); const cert = mkfile("cert.cer"); const prof = mkfile("prof.p7b");
writeProfiles({ profiles: { ext: {
  kind: "external-material", keystore_path: store, certificate_path: cert, p7b_path: prof,
  key_alias: "k", sign_alg: "SHA256withECDSA",
  store_password_ref: "env:TEST_STORE_PWD", key_password_ref: "env:TEST_KEY_PWD",
} } });
process.env.XDG_CONFIG_HOME = path.join(tmp, "config");
process.env.TEST_STORE_PWD = "s3cr3t-store";
process.env.TEST_KEY_PWD = "s3cr3t-key";
const signer = fakeSigner();

test("sign: external-material path produces contract result", () => {
  const req = baseRequest();
  const rf = path.join(tmp, "req.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const res = run(["sign", "--request", rf, "--signer", signer]);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.ok, true);
  assert.equal(doc.protocol_version, 1);
  assert.equal(doc.verification.structure_ok, true);
});

test("sign: secrets redacted from signer output", () => {
  const req = baseRequest({ output_path: path.join(tmp, "signed2.hap") });
  const rf = path.join(tmp, "req2.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const res = run(["sign", "--request", rf, "--signer", signer]);
  assert.equal(res.status, 0, res.stderr);
  assert.ok(!res.stdout.includes("s3cr3t-store") && !res.stderr.includes("s3cr3t-store"), "store pwd leaked");
  assert.ok(!res.stdout.includes("s3cr3t-key") && !res.stderr.includes("s3cr3t-key"), "key pwd leaked");
});

test("sign: wrong protocol_version fails closed", () => {
  const req = baseRequest({ protocol_version: 99 });
  const rf = path.join(tmp, "req3.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const res = run(["sign", "--request", rf, "--signer", signer]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_UNSUPPORTED_PROTOCOL/);
});

test("sign: unknown profile fails with ERR_INVALID_REQUEST", () => {
  const req = baseRequest({ signing_profile_name: "missing" });
  const rf = path.join(tmp, "req4.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const res = run(["sign", "--request", rf, "--signer", signer]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_INVALID_REQUEST/);
});

test("sign: no signer configured fails with ERR_BACKEND_UNAVAILABLE", () => {
  const req = baseRequest({ output_path: path.join(tmp, "signed5.hap") });
  const rf = path.join(tmp, "req5.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const env = { ...process.env }; delete env.HAP_SIGN_TOOL;
  const res = run(["sign", "--request", rf], env);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_BACKEND_UNAVAILABLE/);
});

test("sign: legacy SDK signer path is replaced by bundled Java signer", () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "ohos-hap-bundle-"));
  fs.cpSync(__dirname, path.join(root, "ohos-hap"), { recursive: true });
  const bundled = path.join(root, "hap-sign-tool-java");
  fs.copyFileSync(signer, bundled); fs.chmodSync(bundled, 0o755);
  const req = baseRequest({ output_path: path.join(tmp, "signed-bundled.hap") });
  const rf = path.join(tmp, "req-bundled.json"); fs.writeFileSync(rf, JSON.stringify(req));
  const res = spawnSync(process.execPath, [path.join(root, "ohos-hap", "ohos-hap.cjs"), "sign", "--request", rf], {
    encoding: "utf8", env: { ...process.env, HAP_SIGN_TOOL: "/opt/ohos-sdk-toolchains/lib/hap-sign-tool" },
  });
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.ok, true);
  assert.equal(doc.verification.structure_ok, true);
});

test("verify: non-zip file fails", () => {
  const bad = mkfile("bad.hap", "not a zip at all but long enough to be a file for the check");
  const res = run(["verify", "--hap", bad]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_SIGN_VERIFY_FAILED/);
});

test("doctor: reports argv residual risk note", () => {
  const res = run(["doctor"]);
  assert.equal(res.status, 0);
  assert.match(res.stdout, /residual risk/);
});

test("inspect: emits signed-hap source contract", () => {
  // A minimal inline zip containing module.json, so no external zip is needed.
  const b64 = "UEsDBBQAAAAIAFtRe11qvtbIegAAALYAAAALAAAAbW9kdWxlLmpzb26rVsrNTynNSVWyqlYqSi0sTS0uCUgtys0sLs7MzytWsoquVspLzAVKK+Vn5BfrFcDl9Dz9QlyD/FxDlGp1cKpxDg0O8feND3b0c3Hyj8CnMsjV0SU+wDE4xNXJ3zHIRUlHKb0oMa/ENz8FpLq0OLUoHiygVBtbW8sFAFBLAQIeAxQAAAAIAFtRe11qvtbIegAAALYAAAALAAAAAAAAAAEAAAC0gQAAAABtb2R1bGUuanNvblBLBQYAAAAAAQABADkAAACjAAAAAAA=";
  const hap = path.join(tmp, "inspect.hap");
  fs.writeFileSync(hap, Buffer.from(b64, "base64"));
  const res = run(["inspect", "--hap", hap]);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.source, "signed-hap");
  assert.equal(doc.requested_permissions.length, 3);
  const acl = doc.requested_permissions.find((p) => p.name.includes("CUSTOM_SANDBOX"));
  assert.equal(acl.acl, true);
  const paste = doc.requested_permissions.find((p) => p.name.includes("PASTEBOARD"));
  assert.equal(paste.grant_mode, "user_grant");
});

test("profile: add writes external-material profile with secret refs only", () => {
  const cfg = path.join(tmp, "addcfg"); fs.mkdirSync(cfg, { recursive: true });
  const store = mkfile("my.p12"), cert = mkfile("my.cer"), p7b = mkfile("my.p7b");
  const res = run(["profile", "add", "ext2", "--keystore", store, "--cert", cert,
    "--p7b", p7b, "--alias", "key0", "--store-password-ref", "env:STORE_PWD"],
    { XDG_CONFIG_HOME: cfg });
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(fs.readFileSync(path.join(cfg, "ohos-hap/profiles.json"), "utf8"));
  assert.equal(doc.profiles.ext2.kind, "external-material");
  assert.equal(doc.profiles.ext2.store_password_ref, "env:STORE_PWD");
  assert.equal(JSON.stringify(doc).includes("STORE_PWD="), false); // no secret values, only refs
});

test("profile: add rejects inline password (not a ref)", () => {
  const cfg = path.join(tmp, "addcfg2"); fs.mkdirSync(cfg, { recursive: true });
  const store = mkfile("a.p12"), cert = mkfile("a.cer"), p7b = mkfile("a.p7b");
  const res = run(["profile", "add", "bad", "--keystore", store, "--cert", cert,
    "--p7b", p7b, "--alias", "key0", "--store-password-ref", "secret123"],
    { XDG_CONFIG_HOME: cfg });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /env: or file:/);
});

test("profile: add rejects missing material file", () => {
  const cfg = path.join(tmp, "addcfg3"); fs.mkdirSync(cfg, { recursive: true });
  const cert = mkfile("b.cer"), p7b = mkfile("b.p7b");
  const res = run(["profile", "add", "bad2", "--keystore", path.join(tmp, "nope.p12"),
    "--cert", cert, "--p7b", p7b, "--alias", "key0", "--store-password-ref", "env:X"],
    { XDG_CONFIG_HOME: cfg });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /file not found/);
});

test("profile: remove deletes the named profile", () => {
  const cfg = path.join(tmp, "addcfg");
  const res = run(["profile", "remove", "ext2"], { XDG_CONFIG_HOME: cfg });
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(fs.readFileSync(path.join(cfg, "ohos-hap/profiles.json"), "utf8"));
  assert.equal(doc.profiles.ext2, undefined);
});

test("profile: refresh requires explicit parameters", () => {
  const res = run(["profile", "refresh"]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /needs/); // requires explicit name/params, never implicit
});

// Mock vendor CLI: records invocations and reports a configurable auth state.
function mockVendorCli(label, state) {
  const p = path.join(tmp, `mock-cli-${label}.sh`);
  const log = path.join(tmp, `mock-cli-${label}.log`);
  fs.writeFileSync(p, `#!/bin/sh
printf '%s\n' "$*" >> "${log}"
case "$1 $2" in
  "auth status")
    case "${state}" in
      logged-in) echo "Logged in as dev@example.com" ;;
      not-logged-in) echo "Not logged in" ;;
      unavailable) echo "cli error" >&2; exit 7 ;;
    esac ;;
  "auth login") echo "Please open https://developer.huawei.com/login?code=abc to sign in" ;;
  "auth logout") echo "logged out" ;;
esac
exit 0
`);
  fs.chmodSync(p, 0o755);
  return { cli: p, log };
}

test("auth: status reports logged-in via vendor CLI", () => {
  const m = mockVendorCli("in", "logged-in");
  const res = run(["auth", "status"], { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" });
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.subcommand, "status");
  assert.equal(doc.state, "logged-in");
  assert.match(fs.readFileSync(m.log, "utf8"), /auth status/);
});

test("auth: status reports not-logged-in", () => {
  const m = mockVendorCli("out", "not-logged-in");
  const res = run(["auth", "status"], { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" });
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.state, "not-logged-in");
});

test("auth: status fails closed when vendor CLI errors", () => {
  const m = mockVendorCli("err", "unavailable");
  const res = run(["auth", "status"], { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_VENDOR_AUTH_REQUIRED/);
});

test("auth: login delegates to vendor CLI with no browser", () => {
  const m = mockVendorCli("login", "logged-in");
  const res = run(["auth", "login"], { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" });
  assert.equal(res.status, 0, res.stderr);
  assert.match(fs.readFileSync(m.log, "utf8"), /auth login/);
  assert.match(`${res.stdout}${res.stderr}`, /developer\.huawei\.com/); // URL passed through (inherit → stdout)
});

test("auth: logout delegates to vendor CLI", () => {
  const m = mockVendorCli("logout", "logged-in");
  const res = run(["auth", "logout"], { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" });
  assert.equal(res.status, 0, res.stderr);
  assert.match(fs.readFileSync(m.log, "utf8"), /auth logout/);
});

test("auth: fails closed when no vendor CLI is available", () => {
  const res = run(["auth", "status"], {
    OHOS_HAP_VENDOR_CLI: path.join(tmp, "no-such-cli"), OHOS_HAP_AUTH_NO_BROWSER: "1",
  });
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_VENDOR_AUTH_REQUIRED/);
});

test("auth: rejects unsupported subcommand", () => {
  const res = run(["auth", "bogus"]);
  assert.notEqual(res.status, 0);
  assert.match(res.stderr, /ERR_INVALID_REQUEST/);
});

// ---- acl-covers: reads p7b allowed-acls + HAP requestPermissions, judged by
// ---- the SDK's authoritative PermissionDefinitions availableLevel ----
// Minimal STORE-mode zip with a single module.json entry — no external zip
// binary (CI containers are not guaranteed to ship one). Mirrors the inline
// zip used by the inspect test above.
function crc32(buf) {
  let c = ~0;
  for (const b of buf) {
    c ^= b;
    for (let k = 0; k < 8; k += 1) c = (c >>> 1) ^ (0xedb88320 & -(c & 1));
  }
  return (~c) >>> 0;
}
function makeInlineZip(entryName, content) {
  const name = Buffer.from(entryName);
  const data = Buffer.from(content);
  const crc = crc32(data);
  const local = Buffer.alloc(30 + name.length);
  local.writeUInt32LE(0x04034b50, 0);
  local.writeUInt16LE(20, 4); local.writeUInt16LE(0, 6); local.writeUInt16LE(0, 8);
  local.writeUInt32LE(crc, 14); local.writeUInt32LE(data.length, 18); local.writeUInt32LE(data.length, 22);
  local.writeUInt16LE(name.length, 26); local.writeUInt16LE(0, 28);
  name.copy(local, 30);
  const central = Buffer.alloc(46 + name.length);
  central.writeUInt32LE(0x02014b50, 0);
  central.writeUInt16LE(20, 4); central.writeUInt16LE(20, 6);
  central.writeUInt32LE(crc, 16); central.writeUInt32LE(data.length, 20); central.writeUInt32LE(data.length, 24);
  central.writeUInt16LE(name.length, 28); name.copy(central, 46);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(1, 8); eocd.writeUInt16LE(1, 10);
  eocd.writeUInt32LE(central.length, 12); eocd.writeUInt32LE(local.length + data.length, 16);
  return Buffer.concat([local, data, central, eocd]);
}
function makeAclHap(name, perms) {
  const module = {
    app: { bundleName: "com.example.app", versionName: "1.0", versionCode: 1 },
    module: { name: "entry", requestPermissions: perms.map((p) => ({ name: p })) },
  };
  const hap = path.join(tmp, `acl-${name}.hap`);
  fs.writeFileSync(hap, makeInlineZip("module.json", JSON.stringify(module)));
  return hap;
}
function makeAclProfile(name, allowed, bundleId = "com.example.app") {
  const p7b = path.join(tmp, `acl-${name}.p7b`);
  fs.writeFileSync(p7b, JSON.stringify({ "bundle-name": bundleId, acls: { "allowed-acls": allowed } }));
  writeProfiles({ profiles: { [name]: {
    kind: "external-material", keystore_path: store, certificate_path: cert, p7b_path: p7b,
    key_alias: "k", sign_alg: "SHA256withECDSA", bundle_id: "com.example.app",
    store_password_ref: "env:TEST_STORE_PWD", key_password_ref: "env:TEST_KEY_PWD",
  } } });
}
const aclToolchain = path.join(tmp, "acl-toolchain");
const aclDefsDir = path.join(aclToolchain, "sdk/default/openharmony/toolchains/lib");
fs.mkdirSync(aclDefsDir, { recursive: true });
fs.writeFileSync(path.join(aclDefsDir, "PermissionDefinitions.json"), JSON.stringify({
  definePermissions: [
    { name: "ohos.permission.INTERNET", availableLevel: "normal", grantMode: "system_grant" },
    { name: "ohos.permission.GET_NETWORK_INFO", availableLevel: "normal", grantMode: "system_grant" },
    { name: "ohos.permission.CUSTOM_SANDBOX", availableLevel: "system_basic", grantMode: "system_grant" },
    { name: "ohos.permission.READ_WRITE_USER_FILE", availableLevel: "system_basic", grantMode: "system_grant" },
    { name: "ohos.permission.READ_PASTEBOARD", availableLevel: "system_basic", grantMode: "user_grant" },
  ],
}));
const aclEnv = { COMMAND_LINE_TOOL_PATH: aclToolchain };
const NORMAL = "ohos.permission.INTERNET";
const ACL1 = "ohos.permission.CUSTOM_SANDBOX";
const ACL2 = "ohos.permission.READ_WRITE_USER_FILE";

test("profile acl-covers: normal-only HAP covers even with empty allowed-acls", () => {
  makeAclProfile("aclp1", []);
  const hap = makeAclHap("normal", [NORMAL]);
  const res = run(["profile", "acl-covers", "aclp1", "--hap", hap], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, true);
  assert.equal(doc.bundle_matches, true);
  assert.equal(doc.profile_bundle_id, "com.example.app");
  assert.deepEqual(doc.acl_required, []);
  assert.deepEqual(doc.missing_acls, []);
});

test("profile acl-covers: reports missing ACL when p7b does not allow it", () => {
  makeAclProfile("aclp2", []);
  const hap = makeAclHap("acl", [NORMAL, ACL1, ACL2]);
  const res = run(["profile", "acl-covers", "aclp2", "--hap", hap], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, false);
  assert.deepEqual(doc.acl_required, [ACL1, ACL2]);
  assert.deepEqual(doc.missing_acls, [ACL1, ACL2]);
});

test("profile acl-covers: covers true when all required ACLs are allowed", () => {
  makeAclProfile("aclp3", [ACL1, ACL2]);
  const hap = makeAclHap("aclok", [NORMAL, ACL1, ACL2]);
  const res = run(["profile", "acl-covers", "aclp3", "--hap", hap], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, true);
  assert.deepEqual(doc.missing_acls, []);
});

test("profile acl-covers: partial allow lists only the missing ACL", () => {
  makeAclProfile("aclp4", [ACL1]);
  const hap = makeAclHap("partial", [ACL1, ACL2]);
  const res = run(["profile", "acl-covers", "aclp4", "--hap", hap], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, false);
  assert.deepEqual(doc.missing_acls, [ACL2]);
});

test("profile acl-covers: p7b bundle mismatch fails even when ACLs match", () => {
  makeAclProfile("aclwrongbundle", [ACL1, ACL2], "com.example.old");
  const hap = makeAclHap("wrongbundle", [NORMAL, ACL1, ACL2]);
  const res = run(["profile", "acl-covers", "aclwrongbundle", "--hap", hap], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, false);
  assert.equal(doc.bundle_matches, false);
  assert.equal(doc.bundle_id, "com.example.app");
  assert.equal(doc.profile_bundle_id, "com.example.old");
  assert.deepEqual(doc.missing_acls, []);
});

// ---- doctor: profile, auth and sandbox-XDG diagnostics -------------------
function doctorEnv(cfg, extra = {}) {
  return { HOME: path.join(tmp, "doctor-home"), XDG_CONFIG_HOME: cfg, ...extra };
}
test("profile: sandbox XDG_CONFIG_HOME is ignored and falls back to HOME/.config", () => {
  const home = path.join(tmp, "sandbox-home");
  const sandbox = "/data/storage/el2/base/haps/entry/files";
  const res = run(["profile", "add", "sandboxp", "--keystore", store, "--cert", cert,
    "--p7b", prof, "--alias", "k", "--store-password-ref", "env:TEST_STORE_PWD"],
    { HOME: home, XDG_CONFIG_HOME: sandbox });
  assert.equal(res.status, 0, res.stderr);
  const file = path.join(home, ".config", "ohos-hap", "profiles.json");
  assert.equal(fs.existsSync(file), true);
  assert.ok(JSON.parse(fs.readFileSync(file, "utf8")).profiles.sandboxp);
});

test("doctor: external-material profile reports ready and auth not required", () => {
  const cfg = path.join(tmp, "doctor-ext");
  const dir = path.join(cfg, "ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "profiles.json"), JSON.stringify({ profiles: { ext: {
    kind: "external-material", keystore_path: store, certificate_path: cert, p7b_path: prof,
    key_alias: "k", store_password_ref: "env:TEST_STORE_PWD", key_password_ref: "env:TEST_KEY_PWD",
  } } }));
  const res = run(["doctor", "--profile", "ext", "--check-auth"], doctorEnv(cfg));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.exists, true);
  assert.equal(d.profile.kind, "external-material");
  assert.equal(d.profile.ready, true);
  assert.equal(d.auth.state, "not-required");
  assert.equal(d.config_root, cfg);
});

test("doctor: missing profile with not-logged-in account reports HAP_AUTH_REQUIRED", () => {
  const cfg = path.join(tmp, "doctor-missing");
  const m = mockVendorCli("doctor-out", "not-logged-in");
  const res = run(["doctor", "--profile", "missingp", "--check-auth"],
    doctorEnv(cfg, { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" }));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.exists, false);
  assert.equal(d.profile.code, "HAP_PROFILE_MISSING");
  assert.equal(d.auth.state, "not-logged-in");
  assert.equal(d.auth.code, "HAP_AUTH_REQUIRED");
  assert.equal(d.auth.fix.command, "ohos-hap auth login");
});

test("doctor: missing profile with logged-in account reports logged-in", () => {
  const cfg = path.join(tmp, "doctor-login");
  const m = mockVendorCli("doctor-in", "logged-in");
  const res = run(["doctor", "--profile", "missingp", "--check-auth"],
    doctorEnv(cfg, { OHOS_HAP_VENDOR_CLI: m.cli, OHOS_HAP_AUTH_NO_BROWSER: "1" }));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.auth.state, "logged-in");
  assert.equal(d.auth.ok, true);
});

test("doctor: external-material missing file and missing secret are reported", () => {
  const cfg = path.join(tmp, "doctor-bad");
  const dir = path.join(cfg, "ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, "profiles.json"), JSON.stringify({ profiles: { bad: {
    kind: "external-material", keystore_path: path.join(tmp, "gone.p12"),
    certificate_path: cert, p7b_path: prof, key_alias: "k",
    store_password_ref: "env:UNSET_SECRET_FOR_DOCTOR",
  } } }));
  const res = run(["doctor", "--profile", "bad"], doctorEnv(cfg));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.exists, true);
  assert.equal(d.profile.ready, false);
  const codes = d.profile.problems.map((p) => p.code);
  assert.ok(codes.includes("HAP_PROFILE_MATERIAL_MISSING"));
  assert.ok(codes.includes("HAP_PROFILE_SECRET_MISSING"));
  assert.ok(d.profile.problems.some((p) => p.detail.includes("UNSET_SECRET_FOR_DOCTOR")));
});

test("doctor: vendor-debug profile validates generated material and secret files", () => {
  const cfg = path.join(tmp, "doctor-vendor");
  const dir = path.join(cfg, "ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  const buildProfile = path.join(tmp, "doctor-build-profile.json5");
  fs.writeFileSync(buildProfile, "{}");
  const pwdFile = path.join(tmp, "doctor-vendor.pwd"); fs.writeFileSync(pwdFile, "secret\n");
  const m = mockVendorCli("doctor-vendor", "logged-in");
  fs.writeFileSync(path.join(dir, "profiles.json"), JSON.stringify({ profiles: { vd: {
    kind: "vendor-debug", build_profile: buildProfile, vendor_cli: m.cli,
    bundle_id: "com.example.app", store_password_ref: `file:${pwdFile}`,
    key_password_ref: `file:${pwdFile}`,
  } } }));
  const res = run(["doctor", "--profile", "vd", "--check-auth"], doctorEnv(cfg, { OHOS_HAP_VENDOR_CLI: m.cli, DEVECO_CLI_JS: m.cli }));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.kind, "vendor-debug");
  assert.equal(d.profile.ready, true);
  assert.equal(d.auth.state, "logged-in");
});

test("doctor: sandbox XDG_CONFIG_HOME falls back to HOME/.config", () => {
  const home = path.join(tmp, "doctor-sandbox-home");
  const res = run(["doctor"], { HOME: home, XDG_CONFIG_HOME: "/data/storage/el2/base/haps/entry/files" });
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.config_root, path.join(home, ".config"));
  assert.equal(d.profiles_path, path.join(home, ".config", "ohos-hap", "profiles.json"));
});

test("profile acl-covers: --permissions works without a HAP file", () => {
  makeAclProfile("aclperm", [ACL1]);
  const res = run(["profile", "acl-covers", "aclperm", "--permissions", `${NORMAL},${ACL1},${ACL2}`], aclEnv);
  assert.equal(res.status, 0, res.stderr);
  const doc = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(doc.covers, false);
  assert.deepEqual(doc.acl_required, [ACL1, ACL2]);
  assert.deepEqual(doc.missing_acls, [ACL2]);
});

test("doctor: reports p7b_expired and HAP_PROFILE_EXPIRED for expired vendor-debug p7b", () => {
  const cfg = path.join(tmp, "doctor-expired");
  const dir = path.join(cfg, "ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  const p7bFile = path.join(tmp, "expired.p7b");
  const pastTs = Math.floor(Date.now() / 1000) - 3600;
  fs.writeFileSync(p7bFile, JSON.stringify({ "not-after": pastTs }));
  const buildProfile = path.join(tmp, "expired-build-profile.json5");
  fs.writeFileSync(buildProfile, JSON.stringify({
    app: { signingConfigs: [{ name: "default", material: { profile: p7bFile } }] },
  }));
  const pwdFile = path.join(tmp, "expired-vendor.pwd"); fs.writeFileSync(pwdFile, "secret\n");
  const m = mockVendorCli("doctor-expired", "logged-in");
  fs.writeFileSync(path.join(dir, "profiles.json"), JSON.stringify({ profiles: { exp: {
    kind: "vendor-debug", build_profile: buildProfile, vendor_cli: m.cli,
    bundle_id: "com.example.app", store_password_ref: `file:${pwdFile}`,
    key_password_ref: `file:${pwdFile}`,
  } } }));
  const res = run(["doctor", "--profile", "exp", "--check-auth"], doctorEnv(cfg, { OHOS_HAP_VENDOR_CLI: m.cli, DEVECO_CLI_JS: m.cli }));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.ready, false);
  assert.equal(d.profile.code, "HAP_PROFILE_EXPIRED");
  assert.equal(d.profile.p7b_expired, true);
  assert.equal(d.profile.p7b_not_after, pastTs);
  assert.ok(d.profile.p7b_expires_in_days < 0);
});

test("doctor: reports remaining days for valid p7b without flagging expired", () => {
  const cfg = path.join(tmp, "doctor-valid-expiry");
  const dir = path.join(cfg, "ohos-hap"); fs.mkdirSync(dir, { recursive: true });
  const p7bFile = path.join(tmp, "valid-expiry.p7b");
  const futureTs = Math.floor(Date.now() / 1000) + 10 * 86400;
  fs.writeFileSync(p7bFile, JSON.stringify({ "not-after": futureTs }));
  fs.writeFileSync(path.join(dir, "profiles.json"), JSON.stringify({ profiles: { extok: {
    kind: "external-material", keystore_path: store, certificate_path: cert, p7b_path: p7bFile,
    key_alias: "k", store_password_ref: "env:TEST_STORE_PWD", key_password_ref: "env:TEST_KEY_PWD",
  } } }));
  const res = run(["doctor", "--profile", "extok"], doctorEnv(cfg));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.profile.ready, true);
  assert.equal(d.profile.p7b_expired, false);
  assert.equal(d.profile.p7b_not_after, futureTs);
  assert.ok(d.profile.p7b_expires_in_days >= 9 && d.profile.p7b_expires_in_days <= 10);
});

test("profile: import loads external-material from a directory with auto-discovery", () => {
  const bundleDir = path.join(tmp, "corp-bundle");
  fs.mkdirSync(bundleDir, { recursive: true });
  fs.writeFileSync(path.join(bundleDir, "corp.p12"), "p12");
  fs.writeFileSync(path.join(bundleDir, "corp.cer"), "cer");
  fs.writeFileSync(path.join(bundleDir, "corp.p7b"), JSON.stringify({ "bundle-name": "com.corp.demo" }));
  fs.writeFileSync(path.join(bundleDir, "store.pwd"), "secret\n");
  const cfg = path.join(tmp, "import-dir-cfg");
  const res = run(["profile", "import", "corp-demo", "--from", bundleDir, "--alias", "release-key"], doctorEnv(cfg));
  assert.equal(res.status, 0, res.stderr);
  const d = JSON.parse(res.stdout.trim().split("\n").pop());
  assert.equal(d.imported, "corp-demo");
  assert.equal(d.profile.kind, "external-material");
  assert.equal(d.profile.bundle_id, "com.corp.demo");
  assert.equal(d.profile.store_password_ref, `file:${path.join(bundleDir, "store.pwd")}`);
});

test("profile: import loads relative paths from manifest JSON and enforces --force on overwrite", () => {
  const bundleDir = path.join(tmp, "corp-json");
  fs.mkdirSync(bundleDir, { recursive: true });
  fs.writeFileSync(path.join(bundleDir, "a.p12"), "p12");
  fs.writeFileSync(path.join(bundleDir, "a.cer"), "cer");
  fs.writeFileSync(path.join(bundleDir, "a.p7b"), "p7b");
  const manifest = path.join(bundleDir, "profile.json");
  fs.writeFileSync(manifest, JSON.stringify({
    keystore_path: "a.p12", certificate_path: "a.cer", p7b_path: "a.p7b",
    key_alias: "k1", store_password_ref: "env:CORP_PWD", bundle_id: "com.corp.app",
  }));
  const cfg = path.join(tmp, "import-json-cfg");
  const first = run(["profile", "import", "corp-app", "--from", manifest], doctorEnv(cfg));
  assert.equal(first.status, 0, first.stderr);
  const dup = run(["profile", "import", "corp-app", "--from", manifest], doctorEnv(cfg));
  assert.notEqual(dup.status, 0);
  const forced = run(["profile", "import", "corp-app", "--from", manifest, "--force"], doctorEnv(cfg));
  assert.equal(forced.status, 0, forced.stderr);
});

console.log(`\n${passed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
