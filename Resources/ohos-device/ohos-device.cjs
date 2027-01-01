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
  ohos-device diagnose [--device SEL] [--json]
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
function hdc(args, timeoutMs = 60000) {
  const r = spawnSync(hdcBin(), args, { encoding: "utf8", timeout: timeoutMs });
  return {
    status: r.status,
    stdout: r.stdout || "",
    stderr: r.stderr || "",
    error: r.error ? { code: r.error.code || null, message: r.error.message } : null,
  };
}

function hdcMissing(result) {
  return !!(result && result.error && (result.error.code === "ENOENT" || /not found|no such file/i.test(result.error.message || "")));
}

// The local emulator advertises its hdc listening port through the OHOS system
// property persist.hdc.port. When `hdc list targets` returns no devices, a TCP
// reconnect restores the local target. tconn is idempotent: an already-connected
// target returns "Target is connected, repeat operation". Only local-emulator
// targets (127.0.0.1:<port>) are touched; visible USB devices are unaffected.
function paramBin() { return process.env.OHOS_DEVICE_PARAM || "param"; }
function probeLocalHdcPort() {
  const r = spawnSync(paramBin(), ["get", "persist.hdc.port"], { encoding: "utf8", timeout: 10000 });
  if (r.error) return { port: null, detail: `param unavailable: ${r.error.message}` };
  const out = `${r.stdout || ""}${r.stderr || ""}`.trim();
  if (r.status !== 0) return { port: null, detail: out || `param exited with status ${r.status}` };
  const m = /(?:^|\s)(\d{2,5})\b/.exec(r.stdout || "");
  if (!m) return { port: null, detail: out || "persist.hdc.port is empty" };
  return { port: m[1], detail: null };
}
function localHdcPort() { return probeLocalHdcPort().port; }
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

// ---- diagnose: read-only environment/device connection check -------------
const FIX_DEVICE_SETTINGS = [
  "打开设备 设置 → 关于本机，连续点击版本号开启开发者模式",
  "打开 设置 → 开发者选项，开启 USB 调试 或 无线调试",
  "若为公司/企业设备，请联系 IT 管理员开通 USB 调试权限或加入 MDM 白名单",
  "完成后重新执行当前命令",
];
const FIX_AUTHORIZE = [
  "查看设备屏幕上的“允许调试”弹窗并点击允许（建议勾选始终允许）",
  "若没有弹出授权窗口，请确认已开启开发者选项中的 USB 调试/无线调试，并重新插拔或重连",
  "完成后重新执行当前命令",
];

function parseTargetTokens(stdout) {
  return (stdout || "").split("\n").map((line) => line.trim()).filter((line) => {
    if (!line || /^\[?empty\]?$/i.test(line)) return false;
    return !/^\s*(empty|no devices?)\b/i.test(line);
  }).map((line) => line.split(/\s+/)[0]).filter(Boolean);
}
function isUnauthorizedText(text) {
  return /unauthori[sz]ed|not authori[sz]ed|authorization (failed|denied)|未授权|授权失败|授权.*拒绝/i.test(text || "");
}
function isOfflineOrMissingText(text) {
  return /not found|offline|disconnect|connect failed|no such device|device not exist|设备未连接/i.test(text || "");
}
function diagnoseResult(status, code, summary, detail, extra = {}) {
  const ok = status === "ok";
  const fix = extra.fix || (ok ? { kind: "none", steps: [] } : { kind: "manual", steps: FIX_DEVICE_SETTINGS });
  return {
    protocol_version: 1,
    command: "diagnose",
    status,
    ok,
    code: code || null,
    summary,
    detail: detail || null,
    targets: extra.targets || [],
    target_kind: extra.target_kind || null,
    device: extra.device || null,
    local_port: extra.local_port || null,
    reconnected: extra.reconnected === true,
    retryable: extra.retryable !== undefined ? extra.retryable : true,
    fix,
  };
}
function diagnoseDevice(o) {
  // 1. hdc executable / version probe
  const ver = hdc(["-v"], 8000);
  if (hdcMissing(ver)) {
    return diagnoseResult("failed", "HDC_NOT_FOUND", "找不到 hdc 可执行文件",
      ver.error ? ver.error.message : "spawn hdc failed", {
        retryable: true,
        fix: {
          kind: "manual",
          steps: [
            "确认已安装 ohos-sdk-toolchains，并且 Harmonybrew 的 bin 目录在 PATH 中",
            "也可以设置环境变量 HDC=/path/to/hdc 后重试",
            "完成后重新执行 ohos-app install <应用>",
          ],
        },
      });
  }
  let list = hdc(["list", "targets"], 25000);
  if (hdcMissing(list)) {
    return diagnoseResult("failed", "HDC_NOT_FOUND", "找不到 hdc 可执行文件",
      list.error ? list.error.message : "spawn hdc failed", { retryable: true });
  }
  if (list.error && list.error.code === "ETIMEDOUT") {
    return diagnoseResult("failed", "HDC_TIMEOUT", "hdc list targets 执行超时",
      list.error.message, {
        retryable: true,
        fix: { kind: "manual", steps: ["检查 hdc 服务是否卡死，重启 hdc 服务或重新打开调试开关后重试"] },
      });
  }
  let targets = parseTargetTokens(list.stdout);
  let localPort = null;
  let reconnected = false;

  // 2. no visible target: try the local HarmonyOS hdc loopback port once
  if (targets.length === 0) {
    const local = probeLocalHdcPort();
    localPort = local.port;
    if (!local.port) {
      return diagnoseResult("action_required", "HDC_LOCAL_SERVICE_UNAVAILABLE",
        "未发现可调试的本机 hdc 服务",
        `hdc list targets 为空；${local.detail || "persist.hdc.port unavailable"}`, {
          targets: [], local_port: null,
          fix: {
            kind: "manual",
            steps: [
              "可能是未开启开发者模式、USB 调试或无线调试，或本机 hdc 调试服务未启动",
              ...FIX_DEVICE_SETTINGS,
              "若为远程无线调试，请在设备上查看无线调试端口后执行：hdc tconn <设备IP>:<端口>",
            ],
          },
        });
    }
    const target = `127.0.0.1:${localPort}`;
    const conn = hdc(["tconn", target], 15000);
    const text = `${conn.stdout || ""}${conn.stderr || ""}${conn.error ? ` ${conn.error.message}` : ""}`.trim();
    if (isUnauthorizedText(text)) {
      return diagnoseResult("action_required", "DEVICE_UNAUTHORIZED", "设备等待调试授权",
        `hdc tconn ${target}：${text || "(无输出)"}`, {
          targets: [], local_port: localPort,
          fix: { kind: "manual", steps: FIX_AUTHORIZE },
        });
    }
    if (conn.error && conn.error.code === "ETIMEDOUT") {
      return diagnoseResult("action_required", "HDC_LOCAL_CONNECT_TIMEOUT", "连接本机 hdc 调试端口超时",
        `hdc tconn ${target} 超时`, {
          targets: [], local_port: localPort,
          fix: {
            kind: "manual",
            steps: [
              `已读取本机调试端口 ${localPort}，但连接超时`,
              "请检查开发者选项中的 USB 调试/无线调试是否开启，或重启设备后重试",
              ...FIX_DEVICE_SETTINGS.slice(2),
            ],
          },
        });
    }
    if (conn.status !== 0 || conn.error) {
      return diagnoseResult("action_required", "HDC_LOCAL_CONNECT_FAILED", "无法连接本机 hdc 调试端口",
        `hdc tconn ${target} 失败：${text || `status=${conn.status}`}`, {
          targets: [], local_port: localPort,
          fix: {
            kind: "manual",
            steps: [
              `已读取本机调试端口 ${localPort}，但连接失败`,
              "常见原因：开发者模式/USB 调试/无线调试未开启、调试服务未启动，或企业设备未开通调试权限",
              ...FIX_DEVICE_SETTINGS,
              "若仍失败，可重启设备或重新打开调试开关后再试",
            ],
          },
        });
    }
    reconnected = true;
    list = hdc(["list", "targets"], 20000);
    targets = parseTargetTokens(list.stdout);
    if (targets.length === 0) {
      return diagnoseResult("action_required", "HDC_LOCAL_CONNECT_FAILED", "本机调试端口连接后仍未发现设备",
        `hdc tconn ${target} 返回成功，但 hdc list targets 仍为空`, {
          targets: [], local_port: localPort, reconnected,
        });
    }
  }

  // 3. select target
  if (o.device && !targets.includes(o.device)) {
    return diagnoseResult("action_required", "DEVICE_NOT_FOUND", "未找到指定的调试设备",
      `指定的设备 ${o.device} 不在 hdc list targets 结果中`, {
        targets, local_port: localPort, reconnected,
        fix: {
          kind: "command",
          command: `ohos-app install <应用> --device ${targets[0] || "<目标设备>"}`,
          steps: [`当前可用设备：${targets.join(", ")}`, "请从可用设备中选择一个并加上 --device 参数后重试"],
        },
      });
  }
  if (!o.device && targets.length > 1) {
    const localTarget = targets.find((t) => /^127\.0\.0\.1:|^localhost:/i.test(t));
    const steps = [`当前可用设备：${targets.join(", ")}`, "请在命令中加上 --device <设备> 明确选择目标后重试"];
    if (localTarget) steps.push(`如果是安装到本机，请使用 --device ${localTarget}`);
    return diagnoseResult("action_required", "DEVICE_AMBIGUOUS", "检测到多个调试设备",
      `hdc list targets 返回了 ${targets.length} 个设备`, {
        targets, local_port: localPort, reconnected,
        fix: { kind: "command", command: `ohos-app install <应用> --device ${localTarget || targets[0]}`, steps },
      });
  }
  const selected = o.device || targets[0];
  const rawLine = (list.stdout || "").split("\n").map((l) => l.trim()).find((l) => l.split(/\s+/)[0] === selected) || selected;
  if (isUnauthorizedText(rawLine)) {
    return diagnoseResult("action_required", "DEVICE_UNAUTHORIZED", "设备等待调试授权",
      rawLine, { targets, device: selected, local_port: localPort, reconnected, fix: { kind: "manual", steps: FIX_AUTHORIZE } });
  }
  if (isOfflineOrMissingText(rawLine)) {
    return diagnoseResult("action_required", "DEVICE_OFFLINE", "设备离线或连接异常",
      rawLine, { targets, device: selected, local_port: localPort, reconnected });
  }

  // 4. read-only shell probe distinguishes authorized/ready from pending auth
  const probe = hdc(["-t", selected, "shell", "echo", "ohos-device-probe"], 15000);
  const probeText = `${probe.stdout || ""}${probe.stderr || ""}${probe.error ? ` ${probe.error.message}` : ""}`.trim();
  if (isUnauthorizedText(probeText)) {
    return diagnoseResult("action_required", "DEVICE_UNAUTHORIZED", "设备等待调试授权",
      probeText, { targets, device: selected, local_port: localPort, reconnected, fix: { kind: "manual", steps: FIX_AUTHORIZE } });
  }
  if (probe.error && probe.error.code === "ETIMEDOUT") {
    return diagnoseResult("action_required", "DEVICE_AUTHORIZATION_PENDING", "设备尚未响应调试授权",
      `探测设备 ${selected} 超时，可能仍在等待设备端授权弹窗`, {
        targets, device: selected, local_port: localPort, reconnected,
        fix: { kind: "manual", steps: FIX_AUTHORIZE },
      });
  }
  if (probe.status !== 0 || !/ohos-device-probe/.test(probe.stdout || "")) {
    return diagnoseResult("action_required", "DEVICE_SHELL_FAILED", "无法在设备上执行调试命令",
      `hdc -t ${selected} shell echo 失败：${probeText || `status=${probe.status}`}`, {
        targets, device: selected, local_port: localPort, reconnected,
        fix: {
          kind: "manual",
          steps: [
            isOfflineOrMissingText(probeText)
              ? "设备已断开或不在线，请重新连接设备并确认调试开关已开启"
              : "请确认设备端已允许调试，并检查 hdc 连接是否稳定",
            ...FIX_AUTHORIZE.slice(1),
          ],
        },
      });
  }
  return diagnoseResult("ok", null, "设备连接正常", null, {
    targets,
    device: selected,
    target_kind: /^127\.0\.0\.1:|^localhost:/i.test(selected) ? "local" : "remote",
    local_port: localPort,
    reconnected,
  });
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
      installed, version_name: null, version_code: null,
      distribution_type: null, provision_type: null, running: null, ...extra });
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
  const appInfo = doc.applicationInfo || {};
  const distributionType = typeof appInfo.appDistributionType === "string"
    ? appInfo.appDistributionType
    : (typeof doc.appDistributionType === "string" ? doc.appDistributionType : null);
  const provisionType = typeof appInfo.appProvisionType === "string"
    ? appInfo.appProvisionType
    : (typeof doc.appProvisionType === "string" ? doc.appProvisionType : null);
  report(true, {
    version_name: typeof doc.versionName === "string" ? doc.versionName : null,
    version_code: Number.isInteger(doc.versionCode) ? doc.versionCode : null,
    distribution_type: distributionType,
    provision_type: provisionType,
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
    case "diagnose": { const report = diagnoseDevice(o); emit(report); if (!report.ok) process.exit(1); return; }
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
