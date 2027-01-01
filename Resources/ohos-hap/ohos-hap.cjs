#!/usr/bin/env node
"use strict";

// ohos-hap: sign / verify / inspect HAP packages. Consumes the L0 SigningRequest
// contract (requests/sign/request.schema.json). It NEVER touches devices, app
// descriptors, host configs, or vendor login automatically.
//
// Password policy (see docs/signing-argv-protection-findings.md):
//  - external-material path: keystore/cert/profile are user-supplied; passwords
//    come from env vars named by secret_ref. The current hap-sign-tool still
//    receives them in argv (TTY-only -pwdInputMode 1 cannot be fed by pipe);
//    this residual risk is recorded, not hidden, and never triggers a login.
//  - vendor-debug path: ONLY via explicit `profile refresh`; decoder layout is
//    fail-closed. No implicit login/refresh from sign.

const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");
const { createRequire } = require("node:module");
const devecoDecoder = require(path.join(__dirname, "lib", "deveco-decoder.cjs"));

function fail(code, message) {
  process.stderr.write(`ohos-hap: ${code}: ${message}\n`);
  process.exit(1);
}
function out(obj) { process.stdout.write(JSON.stringify(obj) + "\n"); }
function usage() {
  process.stdout.write(`Usage:
  ohos-hap sign --request FILE [--result FILE] [--signer PATH]
  ohos-hap inspect --hap FILE [--json]
  ohos-hap verify --hap FILE
  ohos-hap doctor [--profile NAME] [--check-auth]
  ohos-hap profile list|show|add|import|remove|refresh
  ohos-hap profile import <name> --from <dir-or-json> [--alias ALIAS] [--store-password-ref REF] [--force]
  ohos-hap profile acl-covers <name> (--hap FILE | --permissions LIST)
  ohos-hap auth login|logout|status
\n`);
}

function parseArgs(args) {
  const o = { _: [] };
  for (let i = 0; i < args.length; i += 1) {
    const k = args[i];
    if (k === "--help" || k === "-h") { o.help = true; continue; }
    if (k === "--check-auth") { o.check_auth = true; continue; }
    if (k === "--force") { o.force = true; continue; }
    if (k.startsWith("--")) {
      const v = args[++i];
      if (!v) fail("ERR_INVALID_REQUEST", `missing value for ${k}`);
      o[k.slice(2).replace(/-/g, "_")] = v;
    } else o._.push(k);
  }
  return o;
}

// HiShell exports XDG_CONFIG_HOME as its own app sandbox
// (/data/storage/el2/base/haps/entry/files). Signing profiles are host state,
// not per-shell sandbox state, so ignore sandbox/relative XDG values just like
// ohos-app's host context does.
const SANDBOX_REAL = /^\/data\/app\/el[0-9]+\/[0-9]+\/(?:base|bundle)\/[^/]+(?:\/|$)/;
const SANDBOX_STORAGE = /^\/data\/storage\/el[0-9]+\/(?:base|bundle)\/(?:haps(?:\/|$)|files(?:\/|$)|bundle(?:\/|$))/;
function cleanXdg(name) {
  const value = process.env[name] || "";
  if (!path.posix.isAbsolute(value)) return "";
  const normalized = path.posix.normalize(value);
  if (SANDBOX_REAL.test(normalized) || SANDBOX_STORAGE.test(normalized)) return "";
  return value;
}
function xdgConfigHome() {
  return cleanXdg("XDG_CONFIG_HOME") || path.join(process.env.HOME || "", ".config");
}

// Resolve a SigningProfile by logical name from XDG_CONFIG_HOME/ohos-hap/profiles.json.
// Non-secret config only; secrets are referenced by env/keychain ref, never inlined.
function loadProfile(name) {
  const root = xdgConfigHome();
  const file = path.join(root, "ohos-hap", "profiles.json");
  if (!fs.existsSync(file)) fail("ERR_INVALID_REQUEST", `no signing profiles at ${file}`);
  let doc;
  try { doc = JSON.parse(fs.readFileSync(file, "utf8")); }
  catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse profiles.json: ${e.message}`); }
  const profile = doc.profiles?.[name];
  if (!profile) fail("ERR_INVALID_REQUEST", `unknown signing profile: ${name}`);
  return profile;
}

function resolveEnvRef(ref) {
  if (!ref || typeof ref !== "string") fail("ERR_INVALID_REQUEST", "profile has no password ref");
  if (ref.startsWith("env:")) {
    const val = process.env[ref.slice(4)];
    if (!val) fail("ERR_INVALID_REQUEST", `password env var not set: ${ref.slice(4)}`);
    return val;
  }
  if (ref.startsWith("file:")) {
    const f = ref.slice(5);
    if (!fs.existsSync(f)) fail("ERR_INVALID_REQUEST", `secret file not found: ${f}`);
    return fs.readFileSync(f, "utf8").replace(/[\r\n]+$/, "");
  }
  fail("ERR_INVALID_REQUEST", `unsupported secret ref scheme: ${ref.split(":")[0]}`);
}

function checkFiles(obj, keys) {
  for (const k of keys) {
    const p = obj[k];
    if (!p || !fs.existsSync(p) || !fs.statSync(p).isFile()) fail("ERR_INVALID_REQUEST", `file not found: ${p}`);
  }
}

function cmdSign(o) {
  if (!o.request) fail("ERR_INVALID_REQUEST", "--request is required");
  let req;
  try { req = JSON.parse(fs.readFileSync(o.request, "utf8")); }
  catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse request: ${e.message}`); }
  if (req.protocol_version !== 1) fail("ERR_UNSUPPORTED_PROTOCOL", `protocol_version ${req.protocol_version}`);
  checkFiles(req, ["input_hap"]);

  const profile = loadProfile(req.signing_profile_name);
  const expected = req.expected || {};
  if (expected.bundle_id && profile.bundle_id && expected.bundle_id !== profile.bundle_id) {
    fail("ERR_INVALID_REQUEST", "request bundle_id does not match signing profile");
  }

  let material;
  if (profile.kind === "external-material") {
    material = {
      storeFile: path.resolve(profile.keystore_path),
      certpath: path.resolve(profile.certificate_path),
      profile: path.resolve(profile.p7b_path),
      keyAlias: profile.key_alias,
      signAlg: profile.sign_alg || "SHA256withECDSA",
    };
    checkFiles(material, ["storeFile", "certpath", "profile"]);
  } else if (profile.kind === "vendor-debug") {
    // Explicit-only: sign never logs in or refreshes. Material must already exist.
    material = resolveVendorMaterial(profile);
  } else {
    fail("ERR_INVALID_REQUEST", `unsupported SigningProfile.kind: ${profile.kind}`);
  }

  const storePassword = resolveEnvRef(profile.store_password_ref);
  const keyPassword = profile.key_password_ref ? resolveEnvRef(profile.key_password_ref) : storePassword;

  let signer = o.signer || process.env.HAP_SIGN_TOOL || profile.signer_path;
  // The C++ hap-sign-tool in ohos-sdk-toolchains cannot sign ELF entries
  // nested in HNP packages; replace ohos-app's auto-discovered SDK signer
  // with the bundled Java signer, preserving explicit and profile overrides.
  const legacySdkSigner = "/ohos-sdk-toolchains/lib/hap-sign-tool";
  if (!o.signer && !profile.signer_path && process.env.HAP_SIGN_TOOL &&
      process.env.HAP_SIGN_TOOL.endsWith(legacySdkSigner)) {
    const bundled = path.join(__dirname, "..", "hap-sign-tool-java");
    if (fs.existsSync(bundled)) signer = bundled;
  }
  if (!signer) fail("ERR_BACKEND_UNAVAILABLE", "no hap-sign-tool configured (--signer / HAP_SIGN_TOOL / profile.signer_path)");
  const argv = [signer, "sign-app", "-mode", "localSign", "-compatibleVersion", "26", "-signCode", "1",
    "-keyAlias", material.keyAlias, "-keyPwd", keyPassword, "-keystorePwd", storePassword,
    "-appCertFile", material.certpath, "-profileFile", material.profile,
    "-keystoreFile", material.storeFile, "-signAlg", material.signAlg,
    "-inFile", path.resolve(req.input_hap), "-outFile", path.resolve(req.output_path)];
  // RESIDUAL RISK (documented): passwords are in argv because the current SDK's
  // -pwdInputMode 1 is TTY-only. We redact them from captured output and never
  // echo argv; we do NOT claim the risk is eliminated.
  const result = spawnSync(argv[0], argv.slice(1), { encoding: "utf8", timeout: 120000, input: "" });
  let log = `${result.stdout || ""}${result.stderr || ""}`;
  for (const s of [storePassword, keyPassword]) if (s) log = log.split(s).join("[redacted]");
  process.stderr.write(log);
  if (result.error || result.status !== 0) fail("ERR_SIGN_FAILED", `hap-sign-tool status=${result.status}`);
  const outPath = path.resolve(req.output_path);
  if (!fs.existsSync(outPath) || fs.statSync(outPath).size === 0) fail("ERR_SIGN_FAILED", "no signed HAP produced");

  const verify = verifyStructure(outPath);
  if (!verify.ok) fail("ERR_SIGN_VERIFY_FAILED", verify.reason);
  const resultDoc = {
    protocol_version: 1, ok: true, output_hap: outPath,
    output_sha256: require("node:crypto").createHash("sha256").update(fs.readFileSync(outPath)).digest("hex"),
    certificate_fingerprint: profile.certificate_fingerprint || null,
    verification: verify, error: null,
  };
  if (o.result) fs.writeFileSync(o.result, JSON.stringify(resultDoc));
  out(resultDoc);
}

function resolveVendorMaterial(profile) {
  // Vendor debug material generated by DevEco CLI; decoder is fail-closed.
  const cfgDir = profile.vendor_state_root || path.join(process.env.HOME || "", ".ohos/config");
  const cli = process.env.DEVECO_CLI_JS || profile.vendor_cli;
  if (!cli) fail("ERR_VENDOR_AUTH_REQUIRED", "vendor-debug profile needs explicit auth first");
  const profileJson5 = profile.build_profile;
  if (!profileJson5 || !fs.existsSync(profileJson5)) fail("ERR_VENDOR_AUTH_REQUIRED", "no generated build-profile; run `ohos-hap profile refresh`");
  const profileDoc = JSON.parse(fs.readFileSync(profileJson5, "utf8"));
  const m = profileDoc.app?.signingConfigs?.[0]?.material;
  if (!m) fail("ERR_VENDOR_AUTH_REQUIRED", "build-profile has no signing material");
  const decoded = devecoDecoder.decodePasswords(cli, cfgDir, m.storePassword, m.keyPassword);
  return {
    storeFile: path.resolve(path.dirname(profileJson5), m.storeFile),
    certpath: path.resolve(path.dirname(profileJson5), m.certpath),
    profile: path.resolve(path.dirname(profileJson5), m.profile),
    keyAlias: m.keyAlias, signAlg: m.signAlg || "SHA256withECDSA",
    _passwords: decoded,
  };
}

function verifyStructure(hapPath) {
  // Structural check only: HAP is a zip with module.json + signature block.
  // Cryptographic verification is delegated to the system on install;
  // here we only assert the file is a non-trivial zip we can parse.
  try {
    const buf = fs.readFileSync(hapPath);
    if (buf.length < 100) return { ok: false, reason: "signed HAP too small" };
    if (buf[0] !== 0x50 || buf[1] !== 0x4b) return { ok: false, reason: "signed HAP is not a zip" };
    return { ok: true, structure_ok: true, signature_ok: null };
  } catch (e) { return { ok: false, reason: e.message }; }
}

function cmdInspect(o) {
  if (!o.hap) fail("ERR_INVALID_REQUEST", "--hap is required");
  if (!fs.existsSync(o.hap)) fail("ERR_INVALID_REQUEST", `file not found: ${o.hap}`);
  // Permissions are derived from the final signed HAP, not from app.json/overlay.
  // Delegated to prepare-profile's manifest reader; here we emit the contract shape.
  const { execFileSync } = require("node:child_process");
  let moduleJson;
  try {
    moduleJson = JSON.parse(execFileSync("unzip", ["-p", o.hap, "module.json"], { encoding: "utf8" }));
  } catch (e) { fail("ERR_INVALID_REQUEST", `cannot read module.json from HAP: ${e.message}`); }
  const perms = moduleJson.module?.requestPermissions || [];
  const doc = {
    source: "signed-hap",
    variant: o.variant || null,
    requested_permissions: perms.map((p) => ({
      name: p.name,
      grant_mode: /user_grant/i.test(p.grantMode || "") ? "user_grant" : "system_grant",
      acl: /CUSTOM_SANDBOX|READ_WRITE_USER_FILE|kernel\./.test(p.name),
      reason: p.reason || null, used_scene: p.usedScene || null,
    })),
  };
  out(doc);
}

function cmdVerify(o) {
  if (!o.hap) fail("ERR_INVALID_REQUEST", "--hap is required");
  const v = verifyStructure(o.hap);
  out({ protocol_version: 1, ok: v.ok, verification: v });
  if (!v.ok) { process.stderr.write(`ERR_SIGN_VERIFY_FAILED: ${v.reason}\n`); process.exit(1); }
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
    catch { /* keep looking */ }
  }
  return false;
}

function fileExists(file) {
  try { return !!file && fs.statSync(file).isFile(); }
  catch { return false; }
}

function secretRefProblem(ref) {
  if (!ref || typeof ref !== "string") return "未配置密码引用";
  if (ref.startsWith("env:")) {
    const name = ref.slice(4);
    if (!process.env[name]) return `环境变量 ${name} 未设置`;
    return null;
  }
  if (ref.startsWith("file:")) {
    const file = ref.slice(5);
    if (!fileExists(file)) return `密码文件不存在：${file}`;
    return null;
  }
  return `不支持的密码引用：${ref}`;
}

function doctorProfile(name) {
  const f = profilesFile();
  let doc = { profiles: {} };
  let parseError = null;
  if (fs.existsSync(f)) {
    try { doc = JSON.parse(fs.readFileSync(f, "utf8")); }
    catch (e) { parseError = e.message; }
  }
  if (parseError) {
    return { name, exists: false, ready: false, code: "HAP_PROFILE_INVALID", kind: null, signer_path: null,
      problems: [{ code: "HAP_PROFILE_INVALID", detail: `无法解析 ${f}：${parseError}`,
        fix: { kind: "manual", steps: [`检查并修复 ${f} 的 JSON 格式后重试`] } }] };
  }
  const profile = doc.profiles?.[name];
  if (!profile) {
    return { name, exists: false, ready: false, code: "HAP_PROFILE_MISSING", kind: null, signer_path: null,
      problems: [{
        code: "HAP_PROFILE_MISSING",
        detail: `尚未配置签名 profile「${name}」（${f}）`,
        fix: {
          kind: "command", command: "ohos-hap auth login",
          steps: [
            "首次安装需要登录华为开发者账号并生成调试签名 profile",
            "在终端运行 ohos-hap auth login，按提示在浏览器完成登录",
            "登录后重新执行 ohos-app install <应用>，会自动刷新并生成签名 profile",
          ],
        },
      }] };
  }
  const problems = [];
  const problem = (code, detail, fix) => problems.push({ code, detail, fix });
  if (profile.kind === "external-material") {
    for (const [key, label] of [["keystore_path", "keystore"], ["certificate_path", "证书"], ["p7b_path", "Provisioning Profile (p7b)"]]) {
      const value = profile[key];
      if (!value || !fileExists(path.resolve(value))) {
        problem("HAP_PROFILE_MATERIAL_MISSING", `external-material 签名材料缺少${label}：${value || "(未配置)"}`, {
          kind: "manual",
          steps: [
            "确认密钥库、证书和 p7b 文件均存在于本机",
            "如果已移动文件或更换电脑，重新执行 ohos-hap profile add <名称> --keystore <p12> --cert <cer> --p7b <p7b> --alias <alias> --store-password-ref env:<变量名>",
            "完成后再重新运行 ohos-app install <应用>",
          ],
        });
      }
    }
    for (const key of ["store_password_ref", "key_password_ref"]) {
      if (!profile[key]) {
        if (key === "store_password_ref") {
          problem("HAP_PROFILE_SECRET_MISSING", "profile 缺少 store_password_ref", {
            kind: "manual", steps: ["重新执行 ohos-hap profile add ... 补齐密码引用（只保存 env: 或 file: 引用，不要写入明文密码）"],
          });
        }
        continue;
      }
      const reason = secretRefProblem(profile[key]);
      if (reason) {
        const envName = typeof profile[key] === "string" && profile[key].startsWith("env:") ? profile[key].slice(4) : null;
        problem("HAP_PROFILE_SECRET_MISSING", `${key} 不可用：${reason}`, {
          kind: "manual",
          steps: [envName ? `导出密码环境变量：export ${envName}='<密码>'` : "恢复 profile 引用的密码文件后重试",
            "完成后再重新运行 ohos-app install <应用>"],
        });
      }
    }
  } else if (profile.kind === "vendor-debug") {
    const cli = process.env.DEVECO_CLI_JS || process.env.OHOS_HAP_VENDOR_CLI || profile.vendor_cli;
    if (!cli || !executableOnPath(cli)) {
      problem("HAP_VENDOR_CLI_MISSING", "vendor-debug profile 需要 DevEco CLI 运行时", {
        kind: "command", command: "brew reinstall social4hyq/core/ohos-hap",
        steps: ["重新安装 ohos-hap 以恢复内置的 DevEco CLI 运行时"],
      });
    }
    if (!profile.build_profile || !fileExists(profile.build_profile)) {
      problem("HAP_PROFILE_NOT_GENERATED", "vendor-debug 签名材料尚未生成", {
        kind: "command", command: "ohos-hap auth login",
        steps: [
          "运行 ohos-hap auth login 登录华为开发者账号",
          "登录后重新执行 ohos-app install <应用>，会自动刷新签名 profile",
        ],
      });
    }
    for (const key of ["store_password_ref", "key_password_ref"]) {
      if (!profile[key]) continue;
      const reason = secretRefProblem(profile[key]);
      if (reason) {
        problem("HAP_PROFILE_SECRET_MISSING", `${key} 不可用：${reason}`, {
          kind: "command", command: "ohos-hap profile refresh " + name + " --hap <unsigned.hap> --bundle-id <bundle> --project <dir>",
          steps: ["重新生成该 vendor-debug profile 的签名材料与密码文件"],
        });
      }
    }
  } else {
    problem("HAP_PROFILE_KIND_UNSUPPORTED", `不支持的签名 profile 类型：${profile.kind}`, {
      kind: "manual", steps: ["重新创建 external-material 或 vendor-debug 类型的 profile"],
    });
  }
  const expiry = readP7bExpiry(profile);
  if (expiry.p7b_expired) {
    if (profile.kind === "vendor-debug") {
      problem("HAP_PROFILE_EXPIRED", `签名 profile「${name}」的调试证书（p7b）已过期`, {
        kind: "command", command: "ohos-app install <应用>",
        steps: [
          "如果华为开发者账号登录态已过期，先运行 ohos-hap auth login 登录",
          "重新运行 ohos-app install <应用> 或 ohos-app sync，会自动刷新调试签名 profile",
        ],
      });
    } else {
      problem("HAP_PROFILE_EXPIRED", `external-material 签名 profile「${name}」的 p7b 已过期`, {
        kind: "manual",
        steps: [
          "重新申请或更新未过期的 p7b Provisioning Profile 文件",
          "完成后重新运行 ohos-app install <应用>",
        ],
      });
    }
  }
  return {
    name, exists: true, ready: problems.length === 0, kind: profile.kind || null,
    bundle_id: profile.bundle_id || null, signer_path: profile.signer_path || null, code: problems[0]?.code || null,
    p7b_not_after: expiry.p7b_not_after, p7b_expires_in_days: expiry.p7b_expires_in_days, p7b_expired: expiry.p7b_expired,
    problems,
  };
}

function readP7bExpiry(profile) {
  const unknown = { p7b_not_after: null, p7b_expires_in_days: null, p7b_expired: false };
  try {
    let p7bPath = null;
    if (profile.kind === "external-material") {
      if (profile.p7b_path) p7bPath = path.resolve(profile.p7b_path);
    } else if (profile.kind === "vendor-debug" && profile.build_profile && fileExists(profile.build_profile)) {
      const rawProfile = fs.readFileSync(profile.build_profile, "utf8");
      let file = null;
      try {
        const doc = JSON.parse(rawProfile);
        const signing = doc.app?.signingConfigs?.find((item) => item.name === "default") || doc.app?.signingConfigs?.[0];
        file = signing?.material?.profile || null;
      } catch {
        const cli = process.env.DEVECO_CLI_JS || process.env.OHOS_HAP_VENDOR_CLI || profile.vendor_cli;
        if (cli && executableOnPath(cli)) {
          try {
            const json5 = createRequire(cli)("json5");
            const doc = json5.parse(rawProfile);
            const signing = doc.app?.signingConfigs?.find((item) => item.name === "default") || doc.app?.signingConfigs?.[0];
            file = signing?.material?.profile || null;
          } catch {}
        }
        if (!file) file = /"profile"\s*:\s*"([^"]+)"/.exec(rawProfile)?.[1] || null;
      }
      if (file) p7bPath = path.resolve(path.dirname(profile.build_profile), file);
    }
    if (!p7bPath || !fileExists(p7bPath)) return unknown;
    const raw = fs.readFileSync(p7bPath, "latin1");
    const match = /"not-after"\s*:\s*(\d+)/.exec(raw);
    if (!match) return unknown;
    const notAfter = Number(match[1]);
    if (!Number.isFinite(notAfter)) return unknown;
    const msLeft = notAfter * 1000 - Date.now();
    return {
      p7b_not_after: notAfter,
      p7b_expires_in_days: Math.floor(msLeft / 86400000),
      p7b_expired: msLeft <= 0,
    };
  } catch {
    return unknown;
  }
}

function doctorAuthStatus() {
  const script = path.join(__dirname, "lib", "vendor-auth.sh");
  const res = spawnSync("bash", [script, "status"], { encoding: "utf8", timeout: 20000, env: process.env });
  const text = `${res.stdout || ""}${res.stderr || ""}`;
  const line = (res.stdout || "").trim().split("\n").filter(Boolean).pop() || "";
  if (res.status === 0 && line === "logged-in") return { state: "logged-in", ok: true };
  if (res.status === 0 && line === "not-logged-in") {
    return {
      state: "not-logged-in", ok: false, code: "HAP_AUTH_REQUIRED",
      detail: "尚未登录华为开发者账号",
      fix: {
        kind: "command", command: "ohos-hap auth login",
        steps: [
          "在终端运行 ohos-hap auth login",
          "按终端提示在浏览器中完成华为开发者账号登录",
          "登录完成后重新执行 ohos-app install <应用>",
        ],
      },
    };
  }
  return {
    state: "unavailable", ok: false, code: "HAP_AUTH_UNAVAILABLE",
    detail: text.trim().split("\n").slice(-3).join(" | ") || "无法读取华为开发者账号登录状态",
    fix: {
      kind: "manual",
      steps: [
        "检查网络连接以及代理设置",
        "重新执行 ohos-hap auth status 查看登录状态；必要时执行 ohos-hap auth login",
      ],
    },
  };
}

function cmdDoctor(o) {
  const needs = { node: true, unzip: true, bash: true };
  for (const tool of Object.keys(needs)) needs[tool] = executableOnPath(tool);
  const profileName = o.profile || null;
  const profile = profileName ? doctorProfile(profileName) : null;
  const bundledSigner = path.join(__dirname, "..", "hap-sign-tool-java");
  const signer = process.env.HAP_SIGN_TOOL || profile?.signer_path ||
    (fileExists(bundledSigner) ? bundledSigner : null);
  let auth = { state: "not-checked", ok: null };
  if (o.check_auth) {
    if (profileName && profile && profile.exists && profile.kind !== "vendor-debug") {
      auth = { state: "not-required", ok: true };
    } else {
      auth = doctorAuthStatus();
    }
  }
  const f = profilesFile();
  let profileNames = [];
  let profilesError = null;
  try {
    if (fs.existsSync(f)) {
      const doc = JSON.parse(fs.readFileSync(f, "utf8"));
      profileNames = Object.keys(doc.profiles || {});
    }
  } catch (e) { profilesError = e.message; }
  out({
    protocol_version: 1,
    tools: needs,
    signer: signer || null,
    signer_ready: !!(signer && executableOnPath(signer)),
    config_root: xdgConfigHome(),
    profiles_path: f,
    profiles_exists: fs.existsSync(f),
    profile_names: profileNames,
    profiles_error: profilesError,
    profile,
    auth,
    note: "argv password residual risk on current SDK; see docs/signing-argv-protection-findings.md",
  });
}

function profilesFile() {
  return path.join(xdgConfigHome(), "ohos-hap", "profiles.json");
}

function readProfiles() {
  const f = profilesFile();
  if (!fs.existsSync(f)) return { profiles: {} };
  try { return JSON.parse(fs.readFileSync(f, "utf8")); }
  catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse profiles.json: ${e.message}`); }
}

function writeProfiles(doc) {
  const f = profilesFile();
  fs.mkdirSync(path.dirname(f), { recursive: true });
  fs.writeFileSync(f, JSON.stringify(doc, null, 2) + "\n", { mode: 0o600 });
}

// Resolve the provisioning profile (p7b) path for a logical profile. Shared by
// sign and acl-covers so both read the same material the signer will actually use.
function profileMaterialPath(profile) {
  if (profile.kind === "external-material") {
    const p = path.resolve(profile.p7b_path);
    checkFiles(profile, ["p7b_path"]);
    return p;
  }
  if (profile.kind === "vendor-debug") return resolveVendorMaterial(profile).profile;
  fail("ERR_INVALID_REQUEST", `unsupported SigningProfile.kind: ${profile.kind}`);
}

// ACL-level permissions are those whose availableLevel is system_basic or
// system_core in the SDK's authoritative PermissionDefinitions.json. The
// installer only grants these when the signing profile's p7b lists them in
// acls.allowed-acls, so a profile generated against a base HAP cannot install
// an ACL variant (the device rejects with grant request permissions failed).
function aclPermissionLevels() {
  const toolchain = process.env.COMMAND_LINE_TOOL_PATH;
  if (!toolchain) fail("ERR_BACKEND_UNAVAILABLE", "COMMAND_LINE_TOOL_PATH is not set");
  const candidates = [
    path.join(toolchain, "sdk/default/openharmony/toolchains/lib/PermissionDefinitions.json"),
    path.join(toolchain, "sdk/default/openharmony/toolchains/lib/permissionDefinitions.json"),
  ];
  const file = candidates.find((f) => fs.existsSync(f));
  if (!file) fail("ERR_BACKEND_UNAVAILABLE", "PermissionDefinitions.json not found in staged SDK");
  let doc;
  try { doc = JSON.parse(fs.readFileSync(file, "utf8")); }
  catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse PermissionDefinitions.json: ${e.message}`); }
  const levels = {};
  for (const p of doc.definePermissions || []) {
    if (p && typeof p.name === "string") levels[p.name] = p.availableLevel || "normal";
  }
  return levels;
}

function cmdProfileAclCovers(o) {
  const name = o._[2];
  if (!name) fail("ERR_INVALID_REQUEST", "profile acl-covers needs <name>");
  if (!o.hap && !o.permissions) fail("ERR_INVALID_REQUEST", "profile acl-covers needs --hap FILE or --permissions LIST");
  if (o.hap && !fs.existsSync(o.hap)) fail("ERR_INVALID_REQUEST", `file not found: ${o.hap}`);

  const profile = loadProfile(name);
  const p7bPath = profileMaterialPath(profile);
  let allowed = [];
  let profileBundleId = null;
  try {
    const raw = fs.readFileSync(p7bPath, "utf8");
    const m = /"allowed-acls"\s*:\s*\[([^\]]*)\]/.exec(raw);
    if (m) allowed = [...m[1].matchAll(/"([^"]+)"/g)].map((x) => x[1]);
    profileBundleId = /"bundle-name"\s*:\s*"([^"]+)"/.exec(raw)?.[1] || null;
  } catch (e) { fail("ERR_INVALID_REQUEST", `cannot read profile p7b: ${e.message}`); }

  let requested;
  if (o.permissions !== undefined) {
    requested = String(o.permissions).split(",").map((p) => p.trim()).filter(Boolean);
  } else {
    let moduleJson;
    try {
      const { execFileSync } = require("node:child_process");
      moduleJson = JSON.parse(execFileSync("unzip", ["-p", o.hap, "module.json"], { encoding: "utf8" }));
    } catch (e) { fail("ERR_INVALID_REQUEST", `cannot read module.json from HAP: ${e.message}`); }
    requested = (moduleJson.module?.requestPermissions || []).map((p) => p.name).filter(Boolean);
  }

  const levels = aclPermissionLevels();
  const requestedNames = requested;
  const aclRequired = requestedNames.filter((n) => (levels[n] || "normal") !== "normal");
  const allowedSet = new Set(allowed);
  const missing = aclRequired.filter((n) => !allowedSet.has(n));
  const expectedBundleId = o.permissions !== undefined ? null : (profile.bundle_id || null);
  const bundleMatches = !expectedBundleId || profileBundleId === expectedBundleId;
  out({ protocol_version: 1, profile: name, requested_permissions: requestedNames,
    bundle_id: expectedBundleId, profile_bundle_id: profileBundleId,
    bundle_matches: bundleMatches, acl_required: aclRequired,
    allowed_acls: allowed, missing_acls: missing,
    covers: missing.length === 0 && bundleMatches });
}

function cmdProfile(o) {
  const sub = o._[1];
  if (!sub) fail("ERR_INVALID_REQUEST", "profile needs a subcommand");
  if (sub === "list" || sub === "show") {
    const doc = readProfiles();
    if (sub === "show" && o._[2]) out(doc.profiles?.[o._[2]] || null);
    else out(doc.profiles || {});
    return;
  }
  if (sub === "acl-covers") return cmdProfileAclCovers(o);
  if (sub === "add") {
    const name = o._[2];
    if (!name) fail("ERR_INVALID_REQUEST", "profile add needs <name>");
    const doc = readProfiles();
    if (doc.profiles?.[name]) fail("ERR_INVALID_REQUEST", `profile already exists: ${name}`);
    const kind = o.kind || "external-material";
    if (kind !== "external-material") {
      fail("ERR_UNSUPPORTED_PROTOCOL", `profile add supports only external-material (got ${kind})`);
    }
    const fields = [
      ["keystore_path", o.keystore, "keystore"],
      ["certificate_path", o.cert, "cert"],
      ["p7b_path", o.p7b, "p7b"],
      ["key_alias", o.alias, "alias"],
      ["store_password_ref", o.store_password_ref, "store-password-ref"],
    ];
    const required = {};
    for (const [key, value, flag] of fields) {
      if (!value) fail("ERR_INVALID_REQUEST", `profile add needs --${flag}`);
      required[key] = value;
    }
    if (!/^(env:|file:)/.test(required.store_password_ref)) {
      fail("ERR_INVALID_REQUEST", "store_password_ref must be an env: or file: reference");
    }
    checkFiles(required, ["keystore_path", "certificate_path", "p7b_path"]);
    const profile = {
      kind, keystore_path: required.keystore_path, certificate_path: required.certificate_path,
      p7b_path: required.p7b_path, key_alias: required.key_alias,
      store_password_ref: required.store_password_ref,
    };
    if (o.key_password_ref) {
      if (!/^(env:|file:)/.test(o.key_password_ref)) fail("ERR_INVALID_REQUEST", "key_password_ref must be an env: or file: reference");
      profile.key_password_ref = o.key_password_ref;
    }
    if (o.signer) profile.signer_path = o.signer;
    if (o.sign_alg) profile.sign_alg = o.sign_alg;
    if (o.bundle_id) profile.bundle_id = o.bundle_id;
    doc.profiles = doc.profiles || {};
    doc.profiles[name] = profile;
    writeProfiles(doc);
    out({ protocol_version: 1, added: name, profile });
    return;
  }
  if (sub === "import") {
    const name = o._[2];
    if (!name) fail("ERR_INVALID_REQUEST", "profile import needs <name>");
    if (!o.from) fail("ERR_INVALID_REQUEST", "profile import needs --from <dir-or-json>");
    const doc = readProfiles();
    if (doc.profiles?.[name] && !o.force) {
      fail("ERR_INVALID_REQUEST", `profile already exists: ${name} (pass --force to overwrite)`);
    }
    const sourcePath = path.resolve(o.from);
    if (!fs.existsSync(sourcePath)) fail("ERR_INVALID_REQUEST", `import source not found: ${sourcePath}`);
    const stat = fs.statSync(sourcePath);
    let baseDir = stat.isDirectory() ? sourcePath : path.dirname(sourcePath);
    let manifest = null;
    if (stat.isFile()) {
      try { manifest = JSON.parse(fs.readFileSync(sourcePath, "utf8")); }
      catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse profile manifest: ${e.message}`); }
    } else if (fs.existsSync(path.join(sourcePath, "profile.json"))) {
      try { manifest = JSON.parse(fs.readFileSync(path.join(sourcePath, "profile.json"), "utf8")); }
      catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse profile.json: ${e.message}`); }
    }
    const resolveRel = (val) => (val ? path.resolve(baseDir, val) : null);
    const resolveSecretRef = (ref) => {
      if (!ref || typeof ref !== "string") return null;
      if (!/^(env:|file:)/.test(ref)) {
        fail("ERR_INVALID_REQUEST", "password ref must be an env: or file: reference");
      }
      if (ref.startsWith("file:")) {
        return `file:${path.resolve(baseDir, ref.slice(5))}`;
      }
      return ref;
    };
    const pickUnique = (ext) => {
      if (!stat.isDirectory()) return null;
      const hits = fs.readdirSync(sourcePath).filter((f) => f.toLowerCase().endsWith(ext));
      if (hits.length === 1) return path.join(sourcePath, hits[0]);
      if (hits.length > 1) fail("ERR_INVALID_REQUEST", `multiple *${ext} files found in ${sourcePath}; specify a profile.json`);
      return null;
    };
    const keystorePath = resolveRel(o.keystore || manifest?.keystore_path) || pickUnique(".p12");
    const certPath = resolveRel(o.cert || manifest?.certificate_path) || pickUnique(".cer");
    const p7bPath = resolveRel(o.p7b || manifest?.p7b_path) || pickUnique(".p7b");
    const keyAlias = o.alias || manifest?.key_alias || null;
    let storePasswordRef = resolveSecretRef(o.store_password_ref || manifest?.store_password_ref);
    if (!storePasswordRef && stat.isDirectory() && fs.existsSync(path.join(sourcePath, "store.pwd"))) {
      storePasswordRef = `file:${path.join(sourcePath, "store.pwd")}`;
    }
    let keyPasswordRef = resolveSecretRef(o.key_password_ref || manifest?.key_password_ref);
    if (!keyPasswordRef && stat.isDirectory() && fs.existsSync(path.join(sourcePath, "key.pwd"))) {
      keyPasswordRef = `file:${path.join(sourcePath, "key.pwd")}`;
    }
    if (!keystorePath) fail("ERR_INVALID_REQUEST", "profile import could not locate keystore (.p12)");
    if (!certPath) fail("ERR_INVALID_REQUEST", "profile import could not locate certificate (.cer)");
    if (!p7bPath) fail("ERR_INVALID_REQUEST", "profile import could not locate provisioning profile (.p7b)");
    if (!keyAlias) fail("ERR_INVALID_REQUEST", "profile import needs key_alias (in manifest or --alias)");
    if (!storePasswordRef) fail("ERR_INVALID_REQUEST", "profile import needs store_password_ref (in manifest, store.pwd, or --store-password-ref)");
    const required = { keystore_path: keystorePath, certificate_path: certPath, p7b_path: p7bPath };
    checkFiles(required, ["keystore_path", "certificate_path", "p7b_path"]);
    let bundleId = o.bundle_id || manifest?.bundle_id || null;
    if (!bundleId) {
      try {
        const rawP7b = fs.readFileSync(p7bPath, "utf8");
        bundleId = /"bundle-name"\s*:\s*"([^"]+)"/.exec(rawP7b)?.[1] || null;
      } catch {}
    }
    const profile = {
      kind: "external-material",
      keystore_path: keystorePath,
      certificate_path: certPath,
      p7b_path: p7bPath,
      key_alias: keyAlias,
      store_password_ref: storePasswordRef,
    };
    if (keyPasswordRef) profile.key_password_ref = keyPasswordRef;
    if (o.signer || manifest?.signer_path) profile.signer_path = resolveRel(o.signer || manifest?.signer_path);
    if (o.sign_alg || manifest?.sign_alg) profile.sign_alg = o.sign_alg || manifest?.sign_alg;
    if (bundleId) profile.bundle_id = bundleId;
    doc.profiles = doc.profiles || {};
    doc.profiles[name] = profile;
    writeProfiles(doc);
    out({ protocol_version: 1, imported: name, profile });
    return;
  }
  if (sub === "remove") {
    const name = o._[2];
    if (!name) fail("ERR_INVALID_REQUEST", "profile remove needs <name>");
    const doc = readProfiles();
    if (!doc.profiles?.[name]) fail("ERR_INVALID_REQUEST", `unknown signing profile: ${name}`);
    delete doc.profiles[name];
    writeProfiles(doc);
    out({ protocol_version: 1, removed: name });
    return;
  }
  if (sub === "refresh") {
    // Generate/refresh vendor-debug signing material via an explicit vendor
    // CLI flow. Never called from sign/install. Passwords are decoded and
    // written to a 0600 secret file; profiles.json stores only a file: ref.
    const name = o._[2];
    if (!name) fail("ERR_INVALID_REQUEST", "profile refresh needs <name>");
    if (!o.hap) fail("ERR_INVALID_REQUEST", "profile refresh needs --hap <unsigned.hap>");
    if (!o.bundle_id) fail("ERR_INVALID_REQUEST", "profile refresh needs --bundle-id <id>");
    if (!o.project) fail("ERR_INVALID_REQUEST", "profile refresh needs --project <dir>");
    const cli = process.env.DEVECO_CLI_JS || process.env.OHOS_HAP_VENDOR_CLI || null;
    if (!cli) fail("ERR_VENDOR_AUTH_REQUIRED", "profile refresh needs the vendor CLI (DEVECO_CLI_JS or OHOS_HAP_VENDOR_CLI)");

    const script = path.join(__dirname, "lib", "profile-refresh.sh");
    const env = { ...process.env };
    if (!env.OHOS_HAP_VENDOR_CLI) env.OHOS_HAP_VENDOR_CLI = cli;
    const prep = spawnSync("bash", [script, "--hap", path.resolve(o.hap),
      "--bundle-id", o.bundle_id, "--project", path.resolve(o.project)],
      { encoding: "utf8", env });
    if (prep.error || prep.status !== 0) {
      const detail = `${prep.stderr || ""}${prep.stdout || ""}`.trim().split("\n").slice(-3).join(" | ");
      fail("ERR_VENDOR_AUTH_REQUIRED", `vendor material generation failed (status=${prep.status}): ${detail}`);
    }
    const buildProfile = (prep.stdout || "").trim().split("\n").pop();
    if (!buildProfile || !fs.existsSync(buildProfile)) fail("ERR_VENDOR_AUTH_REQUIRED", "no build-profile produced");

    // Parse build-profile.json5 (may contain comments/trailing commas) via the
    // vendor CLI's json5, then extract the signing material.
    let json5;
    try { json5 = createRequire(cli)("json5"); }
    catch (e) { fail("ERR_VENDOR_AUTH_REQUIRED", `cannot load json5 from vendor CLI: ${e.message}`); }
    let doc;
    try { doc = json5.parse(fs.readFileSync(buildProfile, "utf8")); }
    catch (e) { fail("ERR_INVALID_REQUEST", `cannot parse build-profile: ${e.message}`); }
    const material = doc.app?.signingConfigs?.[0]?.material;
    if (!material) fail("ERR_VENDOR_AUTH_REQUIRED", "build-profile has no signing material");

    const cfgDir = xdgConfigHome();
    const vendorStateRoot = path.join(process.env.HOME || "", ".ohos/config");
    const decoded = devecoDecoder.decodePasswords(cli, vendorStateRoot, material.storePassword, material.keyPassword);

    // Persist decoded passwords in separate 0600 secret files — resolveEnvRef
    // reads the whole file as one value, so store and key must not share a file.
    const secretDir = path.join(cfgDir, "ohos-hap", "secrets");
    fs.mkdirSync(secretDir, { recursive: true, mode: 0o700 });
    const storeFile = path.join(secretDir, `${name}.store.pwd`);
    const keyFile = path.join(secretDir, `${name}.key.pwd`);
    for (const [file, value] of [[storeFile, decoded.storePassword], [keyFile, decoded.keyPassword || decoded.storePassword]]) {
      fs.writeFileSync(file, `${value}\n`, { mode: 0o600 });
      fs.chmodSync(file, 0o600); // writeFileSync mode applies only on create; re-apply on refresh
    }

    const profile = {
      kind: "vendor-debug", build_profile: buildProfile,
      vendor_cli: cli, vendor_state_root: vendorStateRoot,
      bundle_id: o.bundle_id,
      store_password_ref: `file:${storeFile}`,
      key_password_ref: `file:${keyFile}`,
    };
    const profiles = readProfiles();
    profiles.profiles = profiles.profiles || {};
    profiles.profiles[name] = profile;
    writeProfiles(profiles);
    out({ protocol_version: 1, refreshed: name, profile,
      note: "password written to a 0600 file; profiles.json holds only a file: reference" });
    return;
  }
  fail("ERR_INVALID_REQUEST", `unsupported profile subcommand: ${sub}`);
}

function cmdAuth(o) {
  const sub = o._[1] || "status";
  if (!["login", "logout", "status"].includes(sub)) {
    fail("ERR_INVALID_REQUEST", `unsupported auth subcommand: ${sub}`);
  }
  // Vendor auth is explicit and delegated to the vendor CLI. This layer holds
  // no tokens and starts no interactive flow from sign/install.
  const script = path.join(__dirname, "lib", "vendor-auth.sh");
  // login/logout are interactive: the vendor CLI prompts ("Press Enter...",
  // the login URL) and waits for the browser callback. Stream output straight
  // to the terminal so the user sees the prompt in real time; buffering it
  // (pipe) makes an interactive `auth login` look like it hangs with no output.
  // status is non-interactive and quick, so capture it to parse the state.
  const interactive = sub === "login" || sub === "logout";
  const result = spawnSync("bash", [script, sub], {
    encoding: "utf8", stdio: interactive ? "inherit" : ["inherit", "pipe", "pipe"],
  });
  let state = null;
  if (!interactive) {
    const stream = `${result.stdout || ""}${result.stderr || ""}`;
    process.stderr.write(stream);
    state = stream.trim().split("\n").pop() || "";
  }
  if (result.error || result.status !== 0) {
    fail("ERR_VENDOR_AUTH_REQUIRED", `${sub} failed (status=${result.status}); see output above`);
  }
  out({ protocol_version: 1, subcommand: sub, ok: true,
    state: sub === "status" ? state : null,
    note: "credentials stay in the vendor CLI; ohos-hap holds no token" });
}

function main() {
  const argv = process.argv.slice(2);
  const cmd = argv[0] || "help";
  if (cmd === "help" || cmd === "--help" || cmd === "-h") { usage(); return; }
  const o = parseArgs(argv.slice(1));
  o._ = [cmd, ...o._];
  switch (cmd) {
    case "sign": return cmdSign(o);
    case "inspect": return cmdInspect(o);
    case "verify": return cmdVerify(o);
    case "doctor": return cmdDoctor(o);
    case "profile": return cmdProfile(o);
    case "auth": return cmdAuth(o);
    default: fail("ERR_INVALID_REQUEST", `unknown command: ${cmd}`);
  }
}

if (require.main === module) main();
module.exports = { verifyStructure, loadProfile, resolveEnvRef };
