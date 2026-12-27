'use strict';

const fs = require('node:fs');
const path = require('node:path');
const net = require('node:net');
const { execFile } = require('node:child_process');

const BUNDLE_ID = process.env.PW_OHOS_BUNDLE_ID || 'com.social4hyq.chromium';
const MODULE_NAME = 'chromium';
const ABILITY_NAME = 'EntryAbility';
const CDP_PORT = Number(process.env.PW_OHOS_CDP_PORT || 9222);
const CDP_HTTP = `http://127.0.0.1:${CDP_PORT}`;
const HOME_DIR = process.env.HOME || '/storage/Users/currentUser';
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
const LOCK_DIR = '/tmp/pw-ohos-hap-start.lock';
const LOG_FILE = path.join(__dirname, 'bridge-error.log');

function logError(msg) {
  try {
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

async function ensureBrowserWs() {
  let url = await fetchVersion();
  if (url) return url;

  await acquireLock(60000);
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
    releaseLock();
  }
  throw new Error('Chromium HAP CDP endpoint did not become ready');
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

  const wsUrl = await ensureBrowserWs();
  const ws = new WebSocket(wsUrl);

  let closing = false;
  const ownedContexts = new Set();
  const ownedTargets = new Set();
  const pendingCreate = new Map();
  const cleanupIds = new Map();
  let cleanupSeq = 0;
  let readBuf = Buffer.alloc(0);

  function rawSend(obj) {
    if (ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(obj));
  }

  function finishExit(code = 0) {
    try { pipeRead.destroy(); } catch {}
    try { ws.close(); } catch {}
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
    const hardTimer = setTimeout(() => process.kill(process.pid, 'SIGKILL'), 3000);

    if (cleanTargets && ws.readyState === WebSocket.OPEN) {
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
      await Promise.race([Promise.all(tasks), sleep(1500)]);
    }

    clearTimeout(hardTimer);
    finishExit(0);
  }

  ws.onopen = () => {
    pipeRead.on('data', (chunk) => {
      if (closing) return;
      readBuf = readBuf.length ? Buffer.concat([readBuf, chunk]) : chunk;
      let idx;
      while ((idx = readBuf.indexOf(0)) !== -1) {
        const slice = readBuf.subarray(0, idx);
        readBuf = readBuf.subarray(idx + 1);
        if (slice.length === 0) continue;
        const text = slice.toString('utf8');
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
        }
        try { ws.send(text); } catch (e) { logError(`ws.send failed: ${e.message}`); teardown(false); return; }
      }
    });
    pipeRead.on('end', () => teardown(false));
    pipeRead.on('close', () => teardown(false));
    pipeRead.on('error', (e) => { logError(`pipeRead error: ${e.message}`); teardown(false); });
    pipeRead.resume();
  };

  ws.onmessage = (event) => {
    let str = event.data;
    if (typeof str !== 'string') str = Buffer.isBuffer(str) ? str.toString('utf8') : String(str);
    if (closing) return;

    let msg = null;
    try { msg = JSON.parse(str); } catch {}
    if (msg) {
      if (Object.prototype.hasOwnProperty.call(msg, 'id') && cleanupIds.has(msg.id)) {
        const r = cleanupIds.get(msg.id);
        cleanupIds.delete(msg.id);
        if (typeof r === 'function') r();
        return;
      }
      if (msg.id !== undefined && pendingCreate.has(msg.id)) {
        const kind = pendingCreate.get(msg.id);
        pendingCreate.delete(msg.id);
        if (kind === 'context' && msg.result?.browserContextId) ownedContexts.add(msg.result.browserContextId);
        if (kind === 'target' && msg.result?.targetId) ownedTargets.add(msg.result.targetId);
      }
      if (msg.method === 'Target.targetDestroyed' && msg.params?.targetId) {
        ownedTargets.delete(msg.params.targetId);
      }
    }

    pipeWrite.write(Buffer.from(str + '\0', 'utf8'));
  };

  ws.onerror = (e) => {
    logError(`ws error: ${e.message || 'unknown'}`);
  };
  ws.onclose = () => {
    if (!closing) teardown(false);
  };

  process.on('SIGTERM', () => { teardown(false); });
  process.on('SIGINT', () => { teardown(false); });
  process.on('SIGHUP', () => { teardown(false); });
  pipeWrite.on('error', () => { if (!closing) teardown(false); });
  setTimeout(() => {
    if (!closing && ws.readyState !== WebSocket.OPEN) process.exit(1);
  }, 60000);
}

main().catch((e) => {
  logError(`fatal: ${e.stack || e.message}`);
  process.exit(1);
});
