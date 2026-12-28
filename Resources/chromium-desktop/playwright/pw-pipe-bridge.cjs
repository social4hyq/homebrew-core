'use strict';

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const crypto = require('node:crypto');
const net = require('node:net');
const { execFile } = require('node:child_process');

const BUNDLE_ID = process.env.PW_OHOS_BUNDLE_ID || 'com.social4hyq.chromium';
const MODULE_NAME = 'chromium';
const ABILITY_NAME = 'EntryAbility';
const CDP_PORT = Number(process.env.PW_OHOS_CDP_PORT || 9222);
const CDP_HTTP = `http://127.0.0.1:${CDP_PORT}`;
const HOME_DIR = process.env.HOME || '/storage/Users/currentUser';
const HAP_DL_STAGING_ROOT = process.env.PW_OHOS_HAP_DOWNLOAD_DIR
  || '/data/storage/el2/base/haps/chromium/cache/pw-downloads';
const BRIDGE_TOKEN = `${process.pid}-${crypto.randomBytes(4).toString('hex')}`;
const STAGING_DIR = `${HAP_DL_STAGING_ROOT}/${BRIDGE_TOKEN}`;
const CHUNK_SIZE = 4 * 1024 * 1024;

const LAUNCH_ARGV = process.argv.slice(2);
const IS_HEADLESS = process.env.PW_OHOS_FORCE_HEADLESS === '1' || LAUNCH_ARGV.some((a) => a === '--headless' || a.startsWith('--headless='));
const NO_DEV_MODE = /^(1|true|yes)$/i.test(process.env.PW_OHOS_NO_DEV_MODE || '');
const HL_SLOT_COUNT = Number(process.env.PW_OHOS_HL_SLOT_COUNT || 8);
const HL_SLOT_PORT_BASE = Number(process.env.PW_OHOS_HL_PORT_BASE || 19301);
const HL_PROFILE_ROOT = '/data/storage/el2/base/files/pw-headless';
const CTRL_PORT_MIN = 19230;
const CTRL_PORT_MAX = 19239;
const POOL_DIR = path.join(os.tmpdir(), `pw-ohos-hl-${BUNDLE_ID.replace(/[^a-zA-Z0-9_.-]/g, '_')}`);
const ALLOWED_LAUNCH_ARG_PREFIXES = [
  '--window-size=', '--user-agent=', '--lang=', '--force-color-profile=', '--force-device-scale-factor=',
  '--blink-settings=', '--hide-scrollbars', '--mute-audio', '--autoplay-policy=', '--enable-features=', '--disable-features=',
];

let leasedHeadless = null;
let leaseHeartbeatTimer = null;

function findOhosDevice() {
  if (process.env.PW_OHOS_DEVICE_BIN) return process.env.PW_OHOS_DEVICE_BIN;
  for (const dir of (process.env.PATH || '').split(path.delimiter)) {
    if (!dir) continue;
    const candidate = path.join(dir, 'ohos-device');
    try {
      if (fs.statSync(candidate).isFile()) return candidate;
    } catch {}
  }
  return path.join(HOME_DIR, '.harmonybrew/bin/ohos-device');
}
const OHOS_DEVICE = findOhosDevice();
const LOCK_DIR = path.join(
  os.tmpdir(),
  `pw-ohos-hap-start-${BUNDLE_ID.replace(/[^a-zA-Z0-9_.-]/g, '_')}-${CDP_PORT}.lock`,
);
const LOG_FILE = process.env.PW_OHOS_BRIDGE_LOG
  || path.join(process.env.XDG_CACHE_HOME || path.join(HOME_DIR, '.cache'), 'chromium-desktop', 'bridge.log');

function logError(msg) {
  try {
    fs.mkdirSync(path.dirname(LOG_FILE), { recursive: true });
    fs.appendFileSync(LOG_FILE, `${new Date().toISOString()} [pid ${process.pid}] ${msg}\n`);
  } catch {}
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function fetchVersion() {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), 2500);
  try {
    const res = await fetch(`${CDP_HTTP}/json/version`, { signal: ctrl.signal });
    if (!res.ok) return null;
    const j = await res.json();
    return j && j.webSocketDebuggerUrl ? j.webSocketDebuggerUrl : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

function runDevice(args, timeoutMs = 45000) {
  return new Promise((resolve) => {
    execFile(OHOS_DEVICE, args, {
      timeout: timeoutMs,
      killSignal: 'SIGKILL',
      env: { ...process.env, PATH: `${path.join(HOME_DIR, '.harmonybrew/bin')}:${process.env.PATH || ''}` },
      stdio: ['ignore', 'ignore', 'ignore'],
    }, (err) => resolve(!err));
  });
}

async function waitForCdp(timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const url = await fetchVersion();
    if (url) return url;
    await sleep(500);
  }
  return null;
}

async function acquireLock(timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      fs.mkdirSync(LOCK_DIR);
      return true;
    } catch {
      try {
        const st = fs.statSync(LOCK_DIR);
        if (Date.now() - st.mtimeMs > 90000) fs.rmSync(LOCK_DIR, { recursive: true, force: true });
      } catch {}
      await sleep(300);
    }
  }
  return false;
}

function releaseLock() {
  try { fs.rmSync(LOCK_DIR, { recursive: true, force: true }); } catch {}
}

async function ensureGuiBrowserWs() {
  let url = await fetchVersion();
  if (url) return url;

  if (!NO_DEV_MODE) {
    const locked = await acquireLock(60000);
    try {
      url = await fetchVersion();
      if (url) return url;
      await runDevice(['start', '--bundle-id', BUNDLE_ID, '--module', MODULE_NAME, '--ability', ABILITY_NAME]);
      url = await waitForCdp(30000);
      if (url) return url;
      await runDevice(['stop', '--bundle-id', BUNDLE_ID]);
      await sleep(1500);
      await runDevice(['start', '--bundle-id', BUNDLE_ID, '--module', MODULE_NAME, '--ability', ABILITY_NAME]);
      url = await waitForCdp(45000);
      if (url) return url;
    } finally {
      if (locked) releaseLock();
    }
  }

  logError('GUI CDP 9222 not running; waiting for user to open Chromium from desktop');
  const deadline = Date.now() + Number(process.env.PW_OHOS_WAIT_BROWSER_MS || 120000);
  let lastNote = 0;
  while (Date.now() < deadline) {
    if (Date.now() - lastNote > 15000) {
      lastNote = Date.now();
      try { process.stderr.write(`[chromium-desktop] Please open the Chromium browser from the desktop launcher; waiting for CDP ${CDP_PORT}...\n`); } catch {}
    }
    url = await fetchVersion();
    if (url) return url;
    await sleep(1000);
  }
  throw new Error('Chromium HAP CDP endpoint did not become ready');
}

async function fetchVersionOnPort(port, timeoutMs = 1500) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(`http://127.0.0.1:${port}/json/version`, { signal: ctrl.signal });
    if (!res.ok) return null;
    const j = await res.json();
    return j && j.webSocketDebuggerUrl ? j.webSocketDebuggerUrl : null;
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

async function httpRequest(urlStr, method = 'GET', bodyObj = null, timeoutMs = 10000) {
  const ctrl = new AbortController();
  const timer = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const opts = { method, signal: ctrl.signal, headers: {} };
    if (bodyObj !== null) {
      opts.headers['content-type'] = 'application/json';
      opts.body = JSON.stringify(bodyObj);
    }
    const res = await fetch(urlStr, opts);
    const text = await res.text();
    let json = null;
    try { json = JSON.parse(text); } catch {}
    return { status: res.status, ok: res.ok, json, text };
  } catch {
    return { status: 0, ok: false, json: null, text: '' };
  } finally {
    clearTimeout(timer);
  }
}

async function findControlServer() {
  const probes = [];
  for (let p = CTRL_PORT_MIN; p <= CTRL_PORT_MAX; p++) {
    probes.push(httpRequest(`http://127.0.0.1:${p}/health`, 'GET', null, 1200).then((r) => {
      if (r.ok && r.json && r.json.service === 'chromium-pw-headless-ctrl' && r.json.bundle === BUNDLE_ID) return p;
      return null;
    }));
  }
  const found = await Promise.all(probes);
  const hit = found.find((p) => p !== null);
  return hit ? `http://127.0.0.1:${hit}` : null;
}

async function ensureControlServer() {
  let base = await findControlServer();
  if (base) return base;

  if (!NO_DEV_MODE) {
    await runDevice(['start', '--bundle-id', BUNDLE_ID, '--module', MODULE_NAME, '--ability', ABILITY_NAME], 20000);
    const deadline = Date.now() + 25000;
    while (Date.now() < deadline) {
      base = await findControlServer();
      if (base) return base;
      await sleep(600);
    }
  }

  logError('Headless control server not found; waiting for Chromium GUI app');
  const deadline = Date.now() + Number(process.env.PW_OHOS_WAIT_BROWSER_MS || 120000);
  let lastNote = 0;
  while (Date.now() < deadline) {
    if (Date.now() - lastNote > 15000) {
      lastNote = Date.now();
      try { process.stderr.write(`[chromium-desktop] Please open the Chromium browser from the desktop launcher once to start the Playwright headless service; waiting...\n`); } catch {}
    }
    base = await findControlServer();
    if (base) return base;
    await sleep(1000);
  }
  throw new Error('Chromium headless control service did not become ready (open the Chromium app from the desktop launcher first)');
}

function isPidAlive(pid) {
  if (!pid || !Number.isInteger(pid) || pid <= 0) return false;
  try { process.kill(pid, 0); return true; } catch (e) { return e && e.code === 'EPERM'; }
}

async function acquireDirLock(dir, timeoutMs, staleMs) {
  fs.mkdirSync(path.dirname(dir), { recursive: true });
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      fs.mkdirSync(dir);
      try { fs.writeFileSync(path.join(dir, 'owner'), String(process.pid)); } catch {}
      return true;
    } catch {
      try {
        const st = fs.statSync(dir);
        if (Date.now() - st.mtimeMs > staleMs) fs.rmSync(dir, { recursive: true, force: true });
      } catch {}
      await sleep(200);
    }
  }
  return false;
}

function releaseDirLock(dir) {
  try { fs.rmSync(dir, { recursive: true, force: true }); } catch {}
}

async function verifySlotRenderer(port, timeoutMs = 15000) {
  const wsUrl = await fetchVersionOnPort(port, 2500);
  if (!wsUrl) throw new Error(`slot ${port} CDP not reachable`);
  const ws = new WebSocket(wsUrl);
  let nextId = 1;
  const pending = new Map();
  const cleanup = () => { try { ws.close(); } catch {} };
  const timer = setTimeout(() => {
    for (const p of pending.values()) p.reject(new Error('renderer probe timeout'));
    pending.clear();
    cleanup();
  }, timeoutMs);

  await new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error('slot ws error'));
  });
  ws.onmessage = (ev) => {
    const raw = typeof ev.data === 'string' ? ev.data : Buffer.from(ev.data).toString('utf8');
    let msg;
    try { msg = JSON.parse(raw); } catch { return; }
    if (msg && msg.id && pending.has(msg.id)) {
      const p = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) p.reject(new Error(msg.error.message || 'cdp error'));
      else p.resolve(msg.result);
    }
  };
  const call = (method, params = {}, sessionId) => new Promise((resolve, reject) => {
    const id = nextId++;
    pending.set(id, { resolve, reject });
    ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
  });
  try {
    const { targetId } = await call('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await call('Target.attachToTarget', { targetId, flatten: true });
    const res = await call('Runtime.evaluate', { expression: '1+1', returnByValue: true }, sessionId);
    if (!res || !res.result || res.result.value !== 2) throw new Error('renderer evaluate unexpected result');
    await call('Target.closeTarget', { targetId }).catch(() => {});
    clearTimeout(timer);
    cleanup();
    return true;
  } catch (e) {
    clearTimeout(timer);
    cleanup();
    throw e;
  }
}

async function stopHeadlessSlot(ctrlBase, slot, port) {
  const wsUrl = await fetchVersionOnPort(port, 1000);
  if (wsUrl) {
    try {
      await new Promise((resolve) => {
        const ws = new WebSocket(wsUrl);
        const t = setTimeout(() => { try { ws.close(); } catch {} resolve(); }, 1200);
        ws.onopen = () => { try { ws.send(JSON.stringify({ id: 1, method: 'Browser.close' })); } catch {} };
        ws.onclose = () => { clearTimeout(t); resolve(); };
        ws.onerror = () => { clearTimeout(t); try { ws.close(); } catch {} resolve(); };
      });
    } catch {}
  }
  await httpRequest(`${ctrlBase}/stop`, 'POST', { slot }, 2500);
  const deadline = Date.now() + 6000;
  while (Date.now() < deadline) {
    if (!(await fetchVersionOnPort(port, 600))) return;
    await sleep(250);
  }
}

function readLeaseOwner(leaseDir) {
  try { return JSON.parse(fs.readFileSync(path.join(leaseDir, 'owner.json'), 'utf8')); } catch { return null; }
}

async function closeExtraPagesOnSlot(port) {
  const wsUrl = await fetchVersionOnPort(port, 2000);
  if (!wsUrl) return;
  try {
    const ws = new WebSocket(wsUrl);
    await new Promise((resolve, reject) => { ws.onopen = resolve; ws.onerror = () => reject(new Error('ws err')); });
    let nextId = 1;
    const pending = new Map();
    ws.onmessage = (ev) => {
      const raw = typeof ev.data === 'string' ? ev.data : Buffer.from(ev.data).toString('utf8');
      let msg;
      try { msg = JSON.parse(raw); } catch { return; }
      if (msg && msg.id && pending.has(msg.id)) {
        const p = pending.get(msg.id);
        pending.delete(msg.id);
        msg.error ? p.reject(new Error(msg.error.message)) : p.resolve(msg.result);
      }
    };
    const call = (method, params = {}) => Promise.race([
      new Promise((resolve, reject) => {
        const id = nextId++;
        pending.set(id, { resolve, reject });
        ws.send(JSON.stringify({ id, method, params }));
      }),
      sleep(3000).then(() => { throw new Error('timeout ' + method); }),
    ]);
    const res = await call('Target.getTargets');
    const pages = (res.targetInfos || []).filter((t) => t.type === 'page');
    for (const t of pages.slice(1)) {
      await call('Target.closeTarget', { targetId: t.targetId }).catch(() => {});
    }
    ws.close();
  } catch {}
}

async function ensureSlotBrowserWs() {
  fs.mkdirSync(POOL_DIR, { recursive: true });
  const ctrlBase = await ensureControlServer();
  const health = await httpRequest(`${ctrlBase}/health`, 'GET', null, 3000);
  if (!health.ok || !health.json || health.json.leaseApi !== true) {
    throw new Error('Installed Chromium HAP does not support slot leases; update and reinstall the HAP (ohos-app install chromium-desktop --variant acl --start)');
  }

  let clientUserDataDir = '';
  let winW = 1280, winH = 800;
  for (const a of LAUNCH_ARGV) {
    if (a.startsWith('--user-data-dir=')) clientUserDataDir = a.slice('--user-data-dir='.length);
    const m = a.match(/^--window-size=(\d+),(\d+)$/);
    if (m) { winW = Number(m[1]); winH = Number(m[2]); }
  }
  const isPersistent = LAUNCH_ARGV.includes('about:blank') && !!clientUserDataDir;
  const persistentProfileDir = isPersistent
    ? `${HL_PROFILE_ROOT}/persistent-${crypto.createHash('sha256').update(path.resolve(clientUserDataDir)).digest('hex').slice(0, 24)}`
    : '';
  const extraArgs = LAUNCH_ARGV.filter((a) => ALLOWED_LAUNCH_ARG_PREFIXES.some((p) => a.startsWith(p)));
  const headed = !IS_HEADLESS;

  let lastErr = null;
  for (let attempt = 0; attempt < 4; attempt++) {
    const r = await httpRequest(`${ctrlBase}/lease`, 'POST', {
      profileDir: persistentProfileDir,
      headed,
      persistent: isPersistent,
      width: winW,
      height: winH,
      extraArgs,
      timeoutMs: 120000,
    }, 135000);
    if (!r.ok || !r.json || !r.json.ok) {
      lastErr = new Error(`lease failed: ${(r.json && r.json.error) || r.status || r.text.slice(0, 120)}`);
      await sleep(1500);
      continue;
    }
    const lease = r.json;
    const port = lease.port;
    try {
      if (lease.reusedWarm) await closeExtraPagesOnSlot(port);
      await verifySlotRenderer(port, 15000);
      const wsUrl = await fetchVersionOnPort(port, 2500);
      if (!wsUrl) throw new Error('slot browser WS unavailable after probe');
      leasedHeadless = {
        slot: lease.slot,
        port,
        leaseId: lease.leaseId,
        ctrlBase,
        keepWarm: isPersistent && !headed,
      };
      leaseHeartbeatTimer = setInterval(() => {
        httpRequest(`${ctrlBase}/lease-renew`, 'POST', { slot: lease.slot, leaseId: lease.leaseId }, 5000).catch(() => {});
      }, 30000);
      if (leaseHeartbeatTimer.unref) leaseHeartbeatTimer.unref();
      return wsUrl;
    } catch (e) {
      lastErr = e;
      logError(`leased slot ${lease.slot} failed health probe: ${e.message || e}`);
      await httpRequest(`${ctrlBase}/release`, 'POST', { slot: lease.slot, leaseId: lease.leaseId, keepWarm: false }, 4000);
    }
  }
  throw new Error(`Unable to lease a healthy Chromium slot: ${lastErr ? lastErr.message : 'unknown'}`);
}

async function ensureBrowserWs() {
  if (!IS_HEADLESS && process.env.PW_OHOS_HEADED_SHARED_GUI === '1') return ensureGuiBrowserWs();
  return ensureSlotBrowserWs();
}

function base64ToBuffer(b64) {
  return Buffer.from(b64, 'base64');
}

async function createControlClient(wsUrl) {
  const ws = new WebSocket(wsUrl);
  let nextId = 1;
  const pending = new Map();
  const closed = new Promise((_, reject) => {
    ws.onclose = () => reject(new Error('control websocket closed'));
  });
  closed.catch(() => {});

  const ready = new Promise((resolve, reject) => {
    ws.onopen = resolve;
    ws.onerror = () => reject(new Error('control websocket error'));
  });
  await ready;

  ws.onmessage = (event) => {
    const raw = typeof event.data === 'string' ? event.data : Buffer.from(event.data).toString('utf8');
    let msg;
    try { msg = JSON.parse(raw); } catch { return; }
    if (msg && msg.id && pending.has(msg.id)) {
      const p = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) p.reject(new Error(msg.error.message || JSON.stringify(msg.error)));
      else p.resolve(msg.result);
    }
  };
  ws.onclose = () => {
    for (const p of pending.values()) p.reject(new Error('control websocket closed'));
    pending.clear();
  };

  return {
    ws,
    call(method, params = {}, sessionId, timeoutMs = 30000) {
      return new Promise((resolve, reject) => {
        if (ws.readyState !== WebSocket.OPEN) { reject(new Error('control websocket not open')); return; }
        const id = nextId++;
        const timer = setTimeout(() => {
          if (pending.has(id)) {
            pending.delete(id);
            reject(new Error(`control CDP timeout: ${method}`));
          }
        }, timeoutMs);
        pending.set(id, {
          resolve: (v) => { clearTimeout(timer); resolve(v); },
          reject: (e) => { clearTimeout(timer); reject(e); },
        });
        ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
      });
    },
  };
}

async function main() {
  let pipeRead, pipeWrite;
  try {
    pipeRead = new net.Socket({ fd: 3, readable: true, writable: false });
    pipeWrite = new net.Socket({ fd: 4, readable: false, writable: true });
  } catch (e) {
    logError(`fd 3/4 unavailable: ${e.message}`);
    process.exit(1);
  }

  let wsUrl;
  try {
    wsUrl = await ensureBrowserWs();
  } catch (e) {
    logError(`ensureBrowserWs failed: ${e.stack || e.message}`);
    try { pipeWrite.end(); } catch {}
    process.exit(1);
  }

  const ws = new WebSocket(wsUrl);
  let opened = false;

  let closing = false;
  const ownedContexts = new Set();
  const ownedTargets = new Set();
  const frameToContext = new Map();
  const pendingCreate = new Map();
  const cleanupIds = new Map();
  let cleanupSeq = 0;
  let readBuf = Buffer.alloc(0);

  // Download relay state: Playwright writes downloads to browser-side paths that
  // are not writable/visible across the HAP sandbox mount namespaces. We point
  // Chromium at a HAP-local staging dir, copy bytes over CDP into the client path,
  // and only then release the downloadProgress "completed" event to Playwright.
  const clientDirByContext = new Map();
  let lastClientDir = null;
  const downloads = new Map();
  let ctrlPromise = null;
  let activeCtrl = null;
  let readerPromise = null;
  let transferQueue = Promise.resolve();

  // History/bfcache restores in this HAP reuse the old loaderId and do not emit
  // init/DOMContentLoaded/load lifecycle events again, which leaves Playwright's
  // goBack/goForward waiting for "load". Normal navigations emit "init" right
  // before frameNavigated, so only synthesize lifecycle events when neither a
  // fresh init nor any post-commit lifecycle event for that loader appears.
  const lastInitWallMs = new Map();
  const pendingFrameNavs = new Map();

  function getControl() {
    if (!ctrlPromise) {
      ctrlPromise = createControlClient(wsUrl).then((c) => { activeCtrl = c; return c; }).catch((e) => { ctrlPromise = null; throw e; });
    }
    return ctrlPromise;
  }

  async function getReader() {
    const ctrl = await getControl();
    if (!readerPromise) {
      readerPromise = (async () => {
        let ctx;
        try {
          ctx = await ctrl.call('Target.createBrowserContext', { disposeOnDetach: true });
          ctx = { ...ctx, autoDispose: true };
        } catch {
          ctx = await ctrl.call('Target.createBrowserContext', {});
          ctx = { ...ctx, autoDispose: false };
        }
        const { targetId } = await ctrl.call('Target.createTarget', { url: 'about:blank', browserContextId: ctx.browserContextId });
        const { sessionId } = await ctrl.call('Target.attachToTarget', { targetId, flatten: true });
        const ev = await ctrl.call('Runtime.evaluate', {
          expression: "(() => { const i = document.createElement('input'); i.type = 'file'; document.documentElement.appendChild(i); return i; })()",
          returnByValue: false,
        }, sessionId);
        return { ctrl, browserContextId: ctx.browserContextId, autoDispose: ctx.autoDispose, sessionId, inputObjectId: ev.result.objectId };
      })().catch((e) => { readerPromise = null; throw e; });
    }
    return readerPromise;
  }

  function readBase64Slice(r, start, end) {
    return r.ctrl.call('Runtime.callFunctionOn', {
      objectId: r.inputObjectId,
      functionDeclaration: `function(s, e) {
        const f = this.files && this.files[0];
        return f.slice(s, e).arrayBuffer().then(buf => {
          const u = new Uint8Array(buf);
          let sbin = '';
          const step = 32768;
          for (let i = 0; i < u.length; i += step) sbin += String.fromCharCode.apply(null, u.subarray(i, Math.min(i + step, u.length)));
          return btoa(sbin);
        });
      }`,
      arguments: [{ value: start }, { value: end }],
      awaitPromise: true,
      returnByValue: true,
    }, r.sessionId);
  }

  async function copyDownloadToClient(hapFilePath, clientDir, guid) {
    if (!clientDir) throw new Error(`no client download dir recorded for ${guid}`);
    fs.mkdirSync(clientDir, { recursive: true });
    const tmpPath = path.join(clientDir, `.pw-dl-${guid}.part`);
    const destPath = path.join(clientDir, guid);
    const r = await getReader();
    await r.ctrl.call('DOM.setFileInputFiles', { objectId: r.inputObjectId, files: [hapFilePath] }, r.sessionId);
    const sizeRes = await r.ctrl.call('Runtime.callFunctionOn', {
      objectId: r.inputObjectId,
      functionDeclaration: 'function() { const f = this.files && this.files[0]; return f ? f.size : -1; }',
      returnByValue: true,
    }, r.sessionId);
    const size = sizeRes.result && typeof sizeRes.result.value === 'number' ? sizeRes.result.value : -1;
    if (size < 0) throw new Error(`HAP staging file unreadable: ${hapFilePath}`);

    let fd = null;
    try {
      let written = 0;
      fd = fs.openSync(tmpPath, 'w');
      for (let offset = 0; offset < size; offset += CHUNK_SIZE) {
        const end = Math.min(size, offset + CHUNK_SIZE);
        const res = await readBase64Slice(r, offset, end);
        if (res.exceptionDetails || !res.result || typeof res.result.value !== 'string') {
          throw new Error(`file slice read failed at ${offset}: ${JSON.stringify(res.exceptionDetails || res).slice(0, 200)}`);
        }
        const buf = base64ToBuffer(res.result.value);
        written += fs.writeSync(fd, buf, 0, buf.length);
      }
      if (written !== size) throw new Error(`short download write: expected ${size}, wrote ${written}`);
      fs.closeSync(fd);
      fd = null;
      fs.renameSync(tmpPath, destPath);
    } catch (e) {
      if (fd !== null) { try { fs.closeSync(fd); } catch {} }
      try { fs.rmSync(tmpPath, { force: true }); } catch {}
      throw e;
    }
  }

  function forwardRaw(str) {
    if (!closing) {
      try { pipeWrite.write(Buffer.from(str + '\0', 'utf8')); } catch (e) { logError(`pipeWrite failed: ${e.message}`); }
    }
  }

  function handleCompletedDownload(str, guid, filePath) {
    const rec = downloads.get(guid);
    downloads.delete(guid);
    const clientDir = (rec && rec.clientDir) || lastClientDir;
    const task = transferQueue.then(async () => {
      if (!closing) {
        try {
          await Promise.race([
            copyDownloadToClient(filePath || `${STAGING_DIR}/${guid}`, clientDir, guid),
            sleep(30000).then(() => { throw new Error(`download copy timed out for ${guid}`); }),
          ]);
        } catch (e) {
          logError(`download relay failed for ${guid}: ${e.message}`);
        }
      }
      if (!closing) forwardRaw(str);
    });
    transferQueue = task.catch(() => {});
  }

  function rawSend(obj) {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
  }

  function finishExit(code = 0) {
    if (leaseHeartbeatTimer) { clearInterval(leaseHeartbeatTimer); leaseHeartbeatTimer = null; }
    leasedHeadless = null;
    try { pipeRead.destroy(); } catch {}
    try { ws.close(); } catch {}
    if (activeCtrl) { try { activeCtrl.ws.close(); } catch {} }
    const bail = setTimeout(() => process.kill(process.pid, 'SIGKILL'), 1500);
    try {
      pipeWrite.end(() => {
        clearTimeout(bail);
        process.exit(code);
      });
    } catch {
      clearTimeout(bail);
      process.exit(code);
    }
  }

  async function teardown(cleanTargets) {
    if (closing) return;
    closing = true;
    const hardTimer = setTimeout(() => process.kill(process.pid, 'SIGKILL'), 12000);

    // Flush download transfers already queued before exiting.
    try { await Promise.race([transferQueue, sleep(1500)]); } catch {}

    if (cleanTargets && (!leasedHeadless || leasedHeadless.keepWarm) && ws.readyState === WebSocket.OPEN) {
      const tasks = [];
      for (const browserContextId of ownedContexts) {
        const id = 1000000000 + (++cleanupSeq);
        cleanupIds.set(id, true);
        rawSend({ id, method: 'Target.disposeBrowserContext', params: { browserContextId } });
        tasks.push(new Promise((r) => cleanupIds.set(id, r)));
      }
      for (const targetId of ownedTargets) {
        const id = 1000000000 + (++cleanupSeq);
        cleanupIds.set(id, true);
        rawSend({ id, method: 'Target.closeTarget', params: { targetId } });
        tasks.push(new Promise((r) => cleanupIds.set(id, r)));
      }
      await Promise.race([Promise.all(tasks), sleep(2000)]);
    }

    if (leasedHeadless) {
      const info = leasedHeadless;
      leasedHeadless = null;
      if (leaseHeartbeatTimer) { clearInterval(leaseHeartbeatTimer); leaseHeartbeatTimer = null; }
      try {
        if (!info.keepWarm && ws.readyState === WebSocket.OPEN) {
          rawSend({ id: 1999999001, method: 'Browser.close', params: {} });
          await sleep(600);
        }
      } catch {}
      try { await httpRequest(`${info.ctrlBase}/release`, 'POST', { slot: info.slot, leaseId: info.leaseId, keepWarm: info.keepWarm }, 5000); } catch (e) { logError('release slot failed: ' + (e && e.message)); }
    }

    clearTimeout(hardTimer);
    finishExit(0);
  }

  ws.onopen = () => {
    opened = true;
    pipeRead.on('data', (chunk) => {
      if (closing) return;
      readBuf = readBuf.length ? Buffer.concat([readBuf, chunk]) : chunk;
      let idx;
      while ((idx = readBuf.indexOf(0)) !== -1) {
        const slice = readBuf.subarray(0, idx);
        readBuf = readBuf.subarray(idx + 1);
        if (slice.length === 0) continue;
        let text = slice.toString('utf8');
        let msg = null;
        try { msg = JSON.parse(text); } catch {}
        if (msg && msg.method === 'Browser.close') {
          teardown(true);
          return;
        }
        if (msg && msg.method === 'Target.createBrowserContext') pendingCreate.set(msg.id, 'context');
        else if (msg && msg.method === 'Target.createTarget') pendingCreate.set(msg.id, 'target');
        else if (msg && msg.method === 'Target.disposeBrowserContext' && msg.params?.browserContextId) {
          ownedContexts.delete(msg.params.browserContextId);
        } else if (msg && msg.method === 'Browser.setDownloadBehavior' && msg.params) {
          const behavior = msg.params.behavior;
          if (typeof behavior === 'string' && behavior.startsWith('allow') && typeof msg.params.downloadPath === 'string' && msg.params.downloadPath) {
            const cdir = msg.params.downloadPath;
            lastClientDir = cdir;
            clientDirByContext.set(msg.params.browserContextId || '', cdir);
            msg.params.downloadPath = STAGING_DIR;
            msg.params.behavior = 'allowAndName';
            msg.params.eventsEnabled = true;
            text = JSON.stringify(msg);
          }
        }
        try { ws.send(text); } catch (e) { logError(`ws.send failed: ${e.message}`); teardown(false); return; }
      }
    });
    pipeRead.on('end', () => teardown(true));
    pipeRead.on('close', () => teardown(true));
    pipeRead.on('error', (e) => { logError(`pipeRead error: ${e.message}`); teardown(true); });
    pipeRead.resume();
  };

  ws.onmessage = (event) => {
    let str = event.data;
    if (typeof str !== 'string') str = Buffer.isBuffer(str) ? str.toString('utf8') : String(str);

    let msg = null;
    try { msg = JSON.parse(str); } catch {}
    if (msg) {
      if (Object.prototype.hasOwnProperty.call(msg, 'id') && cleanupIds.has(msg.id)) {
        const r = cleanupIds.get(msg.id);
        cleanupIds.delete(msg.id);
        if (typeof r === 'function') r();
        return;
      }
      if (closing) return;

      if (msg.method === 'Page.lifecycleEvent' && msg.params?.frameId && msg.params?.loaderId) {
        const key = `${msg.sessionId || ''}|${msg.params.frameId}|${msg.params.loaderId}`;
        if (msg.params.name === 'init') lastInitWallMs.set(key, Date.now());
        const pending = pendingFrameNavs.get(key);
        if (pending && ['init', 'commit', 'DOMContentLoaded', 'load'].includes(msg.params.name)) {
          clearTimeout(pending.timer);
          pendingFrameNavs.delete(key);
        }
      }
      if (msg.method === 'Page.frameNavigated' && msg.params?.frame?.id && msg.params.frame?.loaderId) {
        const sid = msg.sessionId;
        const f = msg.params.frame;
        const key = `${sid || ''}|${f.id}|${f.loaderId}`;
        const prev = pendingFrameNavs.get(key);
        if (prev) clearTimeout(prev.timer);
        if (Date.now() - (lastInitWallMs.get(key) || 0) >= 25) {
          const timer = setTimeout(() => {
            pendingFrameNavs.delete(key);
            if (closing) return;
            const sendLifecycle = (name) => {
              pipeWrite.write(Buffer.from(JSON.stringify({
                method: 'Page.lifecycleEvent',
                params: { frameId: f.id, loaderId: f.loaderId, name, timestamp: Date.now() / 1000 },
                ...(sid ? { sessionId: sid } : {}),
              }) + '\0', 'utf8'));
            };
            sendLifecycle('commit');
            sendLifecycle('DOMContentLoaded');
            sendLifecycle('load');
          }, 150);
          pendingFrameNavs.set(key, { timer });
        }
      }

      if (msg.id !== undefined && pendingCreate.has(msg.id)) {
        const kind = pendingCreate.get(msg.id);
        pendingCreate.delete(msg.id);
        if (kind === 'context' && msg.result?.browserContextId) ownedContexts.add(msg.result.browserContextId);
        if (kind === 'target' && msg.result?.targetId) ownedTargets.add(msg.result.targetId);
      }
      if (msg.method === 'Target.targetCreated' && msg.params?.targetInfo) {
        const ti = msg.params.targetInfo;
        if (ti.targetId && ti.browserContextId) frameToContext.set(ti.targetId, ti.browserContextId);
      }
      if (msg.method === 'Target.targetDestroyed' && msg.params?.targetId) {
        ownedTargets.delete(msg.params.targetId);
        frameToContext.delete(msg.params.targetId);
      }
      if (msg.method === 'Browser.downloadWillBegin' && msg.params?.guid) {
        const ctxId = frameToContext.get(msg.params.frameId) || '';
        const clientDir = clientDirByContext.get(ctxId) || clientDirByContext.get('') || lastClientDir;
        downloads.set(msg.params.guid, { clientDir });
      }
      if (msg.method === 'Browser.downloadProgress' && msg.params?.state === 'canceled') {
        downloads.delete(msg.params.guid);
      } else if (msg.method === 'Browser.downloadProgress' && msg.params?.state === 'completed') {
        const fp = msg.params.filePath || '';
        if (downloads.has(msg.params.guid) || fp.startsWith(STAGING_DIR + '/')) {
          handleCompletedDownload(str, msg.params.guid, fp);
          return;
        }
      }
    }

    if (!closing) pipeWrite.write(Buffer.from(str + '\0', 'utf8'));
  };

  ws.onerror = (e) => {
    if (closing) return;
    logError(`ws error: ${e.message || 'unknown'}`);
    if (!opened) { try { pipeWrite.end(); } catch {} process.exit(1); }
  };
  ws.onclose = () => {
    if (!opened) { try { pipeWrite.end(); } catch {} process.exit(1); return; }
    if (!closing) teardown(true);
  };

  process.on('SIGTERM', () => { teardown(true); });
  process.on('SIGINT', () => { teardown(true); });
  process.on('SIGHUP', () => { teardown(true); });
  pipeWrite.on('error', () => { if (!closing) teardown(false); });
  setTimeout(() => {
    if (!closing && !opened) { try { pipeWrite.end(); } catch {} process.exit(1); }
  }, 60000).unref();
}

main().catch((e) => {
  logError(`fatal: ${e.stack || e.message}`);
  leasedHeadless = null;
  process.exit(1);
});
