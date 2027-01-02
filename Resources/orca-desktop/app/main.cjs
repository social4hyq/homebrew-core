'use strict';
// Host and embedded Orca shells share readiness, pairing and window lifecycle.
const { app, BrowserWindow, dialog, ipcMain, session, shell } = require('electron');
const { execFile, spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const { createHash, randomUUID } = require('node:crypto');
const path = require('node:path');
const { applySystemProxy } = require('./system-proxy.cjs');
const { hostSpawnEnv } = require('./spawn-env.cjs');
const attach = require('./attach.cjs');
const ready = require('./ready.cjs');
const tray = require('./tray.cjs');
const cloudAuth = require('./cloud-auth.cjs');
const cloudClient = require('./cloud-auth-client.cjs');

const embedded = fs.existsSync(path.join(__dirname, 'native-preload.cjs'));
const userData = app.getPath('userData');
let config = {};
if (!embedded) {
  try { config = JSON.parse(fs.readFileSync(path.join(__dirname, 'config.json'), 'utf8')); }
  catch (error) { console.error('ORCA_DESKTOP config unreadable: ' + String(error)); }
}
const host = config.host || {};
const fixedOrigin = Number.isInteger(config.port) && config.port > 0 ? `http://127.0.0.1:${config.port}` : '';
const hostHome = typeof host.home === 'string' && host.home ? host.home : undefined;
// Executables are installed under <bundleCodeDir>/libs/<abi>/, next to the
// Electron engine binary, so the engine's own directory is the libs dir.
const libs = path.dirname(process.execPath);
const runtimePath = path.join(libs, 'node.bin');
const cliPath = path.join(__dirname, 'orca', 'orcad-server.js');
const terminalCli = path.join(__dirname, 'orca', 'out', 'cli', 'index.js');
const webRoot = path.join(__dirname, 'orca', 'web');
const preloadPath = path.join(__dirname, 'native-preload.cjs');
// Expose host Homebrew tools to the embedded runtime, probing both prefixes.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');
// Terminals inherit HOME for ~, dotfiles and default cwd. Use the host user
// home when its mount is visible (sideloaded apps with full-disk access) so
// new terminals open in /storage/Users/currentUser instead of the app sandbox;
// sandboxDirs keeps state, XDG config and sockets in the app sandbox.
const hostUserHome = '/storage/Users/currentUser';
const dirs = embedded ? ready.sandboxDirs(userData, fs.existsSync(hostUserHome) ? hostUserHome : undefined) : {};
const home = embedded ? dirs.HOME : hostHome;
const cacheDir = !embedded && hostHome ? path.join(hostHome, '.cache', 'orca-desktop') : path.join(userData, 'orca-desktop');
const attachStateFile = path.join(cacheDir, 'attach.json');
const configured = embedded ? fs.existsSync(runtimePath) && fs.existsSync(cliPath)
  && fs.existsSync(path.join(webRoot, 'web-index.html')) : Boolean(fixedOrigin);
const canAutoStart = configured && (embedded || (typeof config.orca === 'string' && config.orca.length > 0));

// Orca resolves its search tool as bare `rg` when no packaged resource is
// found. Bundle executables cannot be launched under the Developer ID profile,
// so the staged runtime copy in app data is exposed through a shim directory
// ahead of the host bin; the host bin remains the fallback for installs that
// predate the bundled copy.
const shimDir = path.join(userData, 'bin');
// childEnv points LD_LIBRARY_PATH at the bundle's libs for rg.bin and the
// native addons; that directory's libpcre2-8.so.0 cannot satisfy the Homebrew
// git binary and makes every git spawn fail to load. Wrap only git in shimDir
// (ahead of hostBin on PATH, where preflight's first candidate finds it) to
// clear LD_LIBRARY_PATH for git and its children; the runtime keeps libs.
const hostGit = path.join(hostBin, 'git');
if (embedded && fs.existsSync(hostGit)) {
  const gitShim = path.join(shimDir, 'git');
  try {
    fs.mkdirSync(shimDir, { recursive: true });
    fs.rmSync(gitShim, { force: true });
    fs.writeFileSync(gitShim, `#!/bin/sh\nunset LD_LIBRARY_PATH\nexec "${hostGit}" "$@"\n`, { mode: 0o755 });
    fs.chmodSync(gitShim, 0o755);
  } catch (error) {
    console.error('ORCA_DESKTOP cannot write git shim: ' + String(error));
  }
}

const useTray = process.env.ORCA_DESKTOP_NO_TRAY !== '1' && config.tray !== false;
let trayReady = false;
let shellWindow = null;
let origin = fixedOrigin;
let targetUrl = '';
let runtimeId = '';
let shellLoaded = false;
let serveChild = null;
let systemProxyUrl = '';
let serveFailure = '';
let serveDetail = '';
let lastSpawn = 0;
let spawnDelay = 5000;

function serveLogPath() {
  if (!embedded && hostHome) {
    try { fs.mkdirSync(cacheDir, { recursive: true }); return path.join(cacheDir, 'serve.log'); }
    catch (error) { console.error('ORCA_DESKTOP host log dir unavailable: ' + String(error)); }
  }
  return path.join(userData, 'orca-serve.log');
}

function logServeLine(line) {
  try {
    fs.appendFileSync(serveLogPath(), `[shell] ${new Date().toISOString()} ${line}\n`);
  } catch {}
}

// The runtime answers the web client on the http origin of its pairing link.
function serverUp(timeoutMs) {
  return new Promise((resolve) => {
    if (!origin) return resolve(false);
    const req = http.get({
      host: '127.0.0.1', port: Number(new URL(origin).port), path: '/web-index.html',
      timeout: timeoutMs, agent: false,
    }, (res) => {
      res.resume();
      resolve(res.statusCode === 200);
    });
    req.on('timeout', () => { req.destroy(); resolve(false); });
    req.on('error', () => resolve(false));
  });
}

function hostEnv() {
  const env = Object.assign({}, process.env);
  if (typeof host.home === 'string' && host.home.length > 0) env.HOME = host.home;
  if (typeof host.path === 'string' && host.path.length > 0) env.PATH = host.path;
  // An empty value means "the host did not define it"; drop the sandbox's
  // inherited value instead of pointing the runtime at a sandbox path.
  for (const [key, envKey] of [['xdgConfig', 'XDG_CONFIG_HOME'], ['xdgData', 'XDG_DATA_HOME'],
    ['xdgState', 'XDG_STATE_HOME']]) {
    if (typeof host[key] !== 'string') continue;
    if (host[key]) env[envKey] = host[key];
    else delete env[envKey];
  }
  // The runtime's data root holds its SQLite state, instance lock and private
  // files; keep it in this app's sandbox so a force-stop cannot leave a lock
  // that the shared home mount makes impossible to check (HMDFS reports a
  // distributed filesystem, so a dead holder is "unverifiable" there).
  env.ORCA_USER_DATA = typeof host.dataRoot === 'string' && host.dataRoot.length > 0
    ? host.dataRoot
    : path.join(app.getPath('userData'), 'orca-data');
  // The runtime's Unix sockets and terminal ledger live under TMPDIR on
  // HarmonyOS (the home mount rejects sockets); the host TMPDIR belongs to
  // another app's sandbox, so keep them in this shell's own temp directory.
  env.TMPDIR = app.getPath('temp');
  env.XDG_RUNTIME_DIR = app.getPath('temp');
  const ordinaryEnv = hostSpawnEnv(env, { bundleLibraryDirs: [libs] });
  ordinaryEnv.TMPDIR = env.TMPDIR;
  ordinaryEnv.XDG_RUNTIME_DIR = env.XDG_RUNTIME_DIR;
  return ordinaryEnv;
}

function childEnv() {
  if (!embedded) return hostEnv();
  const env = Object.assign({}, process.env, dirs, {
    PATH: [libs, shimDir, hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
    HOMEBREW_PREFIX: hostPrefix,
    LD_LIBRARY_PATH: libs,
    ORCA_BUNDLE_LIB_DIR: path.join(dirs.ORCA_USER_DATA, 'runtime'),
    XDG_RUNTIME_DIR: dirs.TMPDIR,
    // Keep V8 JIT and WebAssembly enabled for the runtime and its child Node
    // processes; only the native-addon preload is inherited. XPM blocks JIT
    // only for binaries run from the HAP bundle libs dir, so node.bin is
    // staged outside it (see stagedRuntimePath). The preload redirects the
    // node-pty and @parcel/watcher addon loads to the copies staged in libs.
    OPENSSL_armcap: '0',
    NODE_OPTIONS: `--require ${preloadPath}`,
  });
  delete env.ELECTRON_RUN_AS_NODE;
  return applySystemProxy(env, systemProxyUrl);
}

// XPM refuses executable JIT pages for binaries launched from the HAP bundle
// libs directory under this profile, but allows the same binary (with its
// self-signature) from the app data directory. Stage node.bin there and run it
// from there so orcad and agent CLIs keep full JIT support.
function runtimeDigest(file) {
  const hash = createHash('sha256');
  const fd = fs.openSync(file, 'r');
  try {
    const bytes = Buffer.allocUnsafe(256 * 1024);
    let count;
    while ((count = fs.readSync(fd, bytes)) !== 0) hash.update(bytes.subarray(0, count));
    return hash.digest('hex');
  } finally {
    fs.closeSync(fd);
  }
}

const packagedDigests = new Map();
function cachedRuntimeDigest(file) {
  let digest = packagedDigests.get(file);
  if (!digest) {
    digest = runtimeDigest(file);
    packagedDigests.set(file, digest);
  }
  return digest;
}

function stageVerifiedFile(source, dir, name, mode) {
  const dst = path.join(dir, name);
  const expected = cachedRuntimeDigest(source);
  try {
    if (fs.lstatSync(dst).isFile() && runtimeDigest(dst) === expected) return dst;
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }
  const tmp = path.join(dir, `${name}-${randomUUID()}.tmp`);
  try {
    fs.copyFileSync(source, tmp, fs.constants.COPYFILE_EXCL);
    if (runtimeDigest(tmp) !== expected) throw new Error(`Orca ${name} copy failed verification`);
    fs.chmodSync(tmp, mode);
    fs.renameSync(tmp, dst);
  } finally {
    fs.rmSync(tmp, { force: true });
  }
  return dst;
}

function stagedRuntimePath(dataRoot) {
  const dir = path.join(dataRoot, 'runtime');
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const node = stageVerifiedFile(runtimePath, dir, 'node.bin', 0o700);
  // The runtime executes from app data to keep JIT/WASM; its native addons
  // must also come from the app data copy because the bundle mount rejects
  // dlopen from a child process launched there with EACCES.
  for (const name of ['pty.node', 'watcher.node']) {
    const source = path.join(libs, name);
    if (fs.existsSync(source)) stageVerifiedFile(source, dir, name, 0o755);
  }
  // Child processes cannot read shared libraries from the bundle libs
  // directory either; stage ripgrep's PCRE2 dependency beside it.
  const pcre2Source = path.join(libs, 'libpcre2-8.so.0');
  if (fs.existsSync(pcre2Source)) stageVerifiedFile(pcre2Source, dir, 'libpcre2-8.so.0', 0o755);
  const rgSource = path.join(libs, 'rg.bin');
  if (fs.existsSync(rgSource)) {
    const rg = stageVerifiedFile(rgSource, dir, 'rg.bin', 0o755);
    const link = path.join(shimDir, 'rg');
    try {
      fs.mkdirSync(shimDir, { recursive: true });
      fs.rmSync(link, { force: true });
      fs.symlinkSync(rg, link);
    } catch (error) {
      console.error('ORCA_DESKTOP cannot link bundled rg: ' + String(error));
      try {
        fs.rmSync(link, { force: true });
        fs.copyFileSync(rg, link);
        fs.chmodSync(link, 0o755);
      } catch (copyError) {
        console.error('ORCA_DESKTOP cannot copy bundled rg: ' + String(copyError));
      }
    }
  }
  return node;
}

// Desktop launchers do not inherit shell proxy variables; pass Chromium's resolved
// system HTTP proxy to orcad and its agent CLIs (such as agy) when env has none.
async function resolveSystemProxyUrl() {
  try {
    if (!session || !session.defaultSession || typeof session.defaultSession.resolveProxy !== 'function') return;
    const rule = await session.defaultSession.resolveProxy('https://www.google.com/');
    const first = String(rule || '').split(';').map((part) => part.trim()).find((part) => part.startsWith('PROXY '));
    if (first) systemProxyUrl = `http://${first.slice(6).trim()}`;
  } catch (error) {
    console.error('ORCA_DESKTOP system proxy resolve failed: ' + String(error));
  }
}

function spawnServer() {
  if (serveChild || !canAutoStart) return;
  serveFailure = '';
  serveDetail = '';
  // A new attempt binds a new port; the previous address is no longer valid.
  origin = fixedOrigin;
  targetUrl = '';
  runtimeId = '';
  const env = childEnv();
  let logFd;
  try {
    logFd = fs.openSync(serveLogPath(), 'a');
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${embedded ? cliPath : config.orca} ` +
      `HOME=${home} ORCA_USER_DATA=${env.ORCA_USER_DATA}\n`);
  } catch (error) {
    console.error('ORCA_DESKTOP cannot open serve log: ' + String(error));
  }
  let child;
  try {
    // Pinning --bind to loopback opts orcad out of LAN phone pairing (no_route);
    // bind all interfaces so phones can reach it, while webClientUrl and the
    // shell window stay on 127.0.0.1. Extra flags land after orca.sh's own
    // default --bind, and orcad's public-source guard still applies.
    const serverBin = embedded ? stagedRuntimePath(env.ORCA_USER_DATA) : config.orca;
    if (embedded) {
      const runtimeDir = path.join(env.ORCA_USER_DATA, 'runtime');
      env.LD_LIBRARY_PATH = [runtimeDir, env.LD_LIBRARY_PATH].filter(Boolean).join(':');
    }
    const args = embedded ? [cliPath, '--bind', '0.0.0.0', '--web-client-root', webRoot,
      '--port', '0', '--json'] : ['serve', '--port', String(config.port), '--json', '--bind', '0.0.0.0'];
    child = spawn(serverBin, args, {
      env, cwd: home, stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    if (logFd !== undefined) fs.closeSync(logFd);
    serveFailure = 'cannot start Orca runtime: ' + String(error);
    console.error('ORCA_DESKTOP ' + serveFailure);
    return;
  }
  serveChild = child;
  let workspaceSyncAttempts = 0;
  const onReady = (found) => {
    if (targetUrl || (fixedOrigin && found.origin !== fixedOrigin)) return;
    origin = found.origin;
    targetUrl = found.url;
    runtimeId = found.runtimeId;
    logServeLine(`ready ${origin} runtime=${runtimeId}`);
    // A profile created with the sandbox HOME still persists the old sandbox
    // workspaceDir; move that default under the host home once runtime is up.
    if (embedded && home === hostUserHome) {
      const orcaData = env.ORCA_USER_DATA;
      const syncWorkspace = () => {
        ready.configureHostWorkspaceDir(orcaData, path.join(userData, 'home'), home)
          .then((res) => logServeLine(`workspace default ${res.updated ? 'updated' : 'kept'}: ${res.workspaceDir}`))
          .catch((error) => {
            workspaceSyncAttempts += 1;
            if (workspaceSyncAttempts < 6) setTimeout(syncWorkspace, 1500).unref();
            else logServeLine('workspace default sync failed: ' + String(error));
          });
      };
      syncWorkspace();
    }
  };
  // The last lines the runtime wrote are the only clue when it dies before the
  // readiness record; keep a bounded tail for the exit log.
  let stderrTail = '';
  const collectRelayStatus = cloudAuth.createRelayStatusLineCollector((status) => {
    cloudAuthService.setRelayStatus(status);
  });
  const forward = (stream, tail) => {
    const collect = ready.createReadyCollector(onReady);
    stream.on('data', (chunk) => {
      if (logFd !== undefined) {
        try { fs.writeSync(logFd, chunk); } catch {}
      }
      if (tail) {
        stderrTail = (stderrTail + chunk).slice(-4096);
        collectRelayStatus(chunk);
      }
      collect(chunk);
    });
  };
  forward(child.stdout, false);
  forward(child.stderr, true);
  child.on('error', (error) => {
    serveFailure = 'cannot start Orca runtime: ' + String(error);
    console.error('ORCA_DESKTOP spawn error: ' + serveFailure);
    logServeLine(serveFailure);
  });
  child.on('close', (code, signal) => {
    serveChild = null;
    if (!shellLoaded) targetUrl = '';
    if (logFd !== undefined) {
      try { fs.closeSync(logFd); } catch {}
      logFd = undefined;
    }
    if (code !== 0 || !shellLoaded) {
      serveFailure = `orcad exited with ${code === null ? signal : code}`;
      serveDetail = stderrTail.slice(-4000);
      console.error('ORCA_DESKTOP_ORCAD_EXIT ' + serveFailure + ' stderr: ' + serveDetail.slice(-2000));
      logServeLine(serveFailure);
    }
  });
}

function stopServer() {
  if (!serveChild) return;
  try { serveChild.kill(); } catch (error) { console.error('ORCA_DESKTOP kill failed: ' + String(error)); }
  serveChild = null;
}

// A link for another host would make the web client ask to replace its saved
// server. Load a page of the same origin that is not the client (the runtime
// answers 404 there) and drop the saved server, so the link connects directly.
async function clearSavedServer(win) {
  try {
    await win.loadURL(origin + '/__orca-shell__').catch(() => {});
    await win.webContents.executeJavaScript(
      `window.localStorage.removeItem(${JSON.stringify(attach.SAVED_SERVER_KEY)}); true`,
    );
  } catch (error) {
    console.error('ORCA_DESKTOP could not clear the saved server: ' + String(error));
  }
}

// Record the host identity once the client has actually connected.
function trackPairing(hostId, sinceIso) {
  const logPath = serveLogPath();
  const deadline = Date.now() + 10 * 60 * 1000;
  const timer = setInterval(() => {
    const connectedAt = attach.lastClientConnectedAt(attach.readTail(logPath));
    if (connectedAt && connectedAt > sinceIso) {
      attach.writeState(attachStateFile, {
        pairedHostId: hostId || null,
      });
      clearInterval(timer);
      return;
    }
    if (Date.now() > deadline) clearInterval(timer);
  }, 1000);
  timer.unref();
}

// Loads the workbench once the runtime answers on the origin it printed. The
// pairing link is single use, so the window is opened only after the HTTP
// endpoint is up; a failed runtime hands control back to drive().
async function loadShell(win) {
  for (;;) {
    if (win.isDestroyed()) return false;
    if (!serveChild && serveFailure) return false;
    if (await serverUp(1000)) break;
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  if (!targetUrl || !serveChild) return false;
  const url = targetUrl;
  const sinceIso = new Date().toISOString();
  const state = attach.readState(attachStateFile);
  if (attach.needsFreshSavedServer({ url, state })) {
    await clearSavedServer(win);
  }
  try {
    if (!serveChild) return false;
    await win.loadURL(url);
    shellLoaded = true;
    logServeLine(`loaded ${targetUrl.split('#')[0]} runtime=${runtimeId}`);
    trackPairing(attach.hostIdOf(url), sinceIso);
    return true;
  } catch (error) {
    console.error('ORCA_DESKTOP load failed: ' + String(error));
    await new Promise((resolve) => setTimeout(resolve, 1000));
    return false;
  }
}

function showWaiting(win, state) {
  return win.loadFile(path.join(__dirname, 'waiting.html'), {
    query: { state, origin },
  });
}

function escapeHtml(text) {
  return String(text).replace(/[&<>"]/g, (character) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[character]
  ));
}

// The runtime's last words are more useful than a static "failed" splash: keep
// the reason visible in the window when it dies before the readiness record.
function showFailure(win) {
  const detail = `${serveFailure}\n\n${serveDetail}`.trim().slice(0, 8000);
  const html = `<!doctype html><meta charset="utf-8"><title>Orca</title>
<body style="margin:0;background:#0f1115;color:#e5e7eb;font:14px/1.5 monospace">
<div style="padding:24px">
<h2 style="font:600 18px sans-serif;margin:0 0 12px">Orca 运行时启动失败</h2>
<p style="font-family:sans-serif;color:#9ca3af;margin:0 0 16px">应用内置的本地运行时没有启动。诊断信息如下：</p>
<pre style="white-space:pre-wrap;word-break:break-all;background:#161a22;padding:16px;border-radius:8px">${escapeHtml(detail)}</pre>
</div></body>`;
  return win.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
}

async function drive(win) {
  if (!configured) {
    await showWaiting(win, 'not-configured');
    return;
  }
  let shown = '';
  let firstHttp = 0;
  for (;;) {
    if (win.isDestroyed()) return;
    if (shellLoaded) return;
    if (targetUrl && await loadShell(win)) return;
    // An explicitly started host runtime can still be opened with its saved pairing.
    if (!embedded && await serverUp(1000)) {
      firstHttp ||= Date.now();
      if (!targetUrl && (!serveChild || Date.now() - firstHttp >= 6000)) {
        await win.loadURL(origin + '/web-index.html');
        return;
      }
    } else firstHttp = 0;
    // Back off while the runtime keeps dying; reset once it stays up.
    if (canAutoStart && !serveChild && Date.now() - lastSpawn > spawnDelay) {
      lastSpawn = Date.now();
      if (serveFailure) spawnDelay = Math.min(spawnDelay * 2, 60000);
      spawnServer();
    }
    const state = serveFailure ? 'spawn-failed' : 'waiting';
    if (state !== shown) {
      shown = state;
      if (embedded && state === 'spawn-failed') await showFailure(win);
      else await showWaiting(win, state);
    }
    await new Promise((resolve) => setTimeout(resolve, serveChild ? 250 : 3000));
  }
}

// Plain Quit on macOS leaves sessions running; on OpenHarmony quitting ends the
// shell's own runtime, so ask only when open agent turns would be interrupted
// (state != 'done'), never merely because idle terminals exist. A runtime
// started from a terminal is not touched by quitting and never prompts.
function activeAgentCount() {
  if (!serveChild) return null;
  const env = childEnv();
  env.ORCA_USER_DATA_PATH = env.ORCA_USER_DATA;
  return new Promise((resolve, reject) => {
    const args = ['agent', 'list', '--json'];
    if (embedded) args.unshift(terminalCli);
    const runtimeBin = embedded ? stagedRuntimePath(env.ORCA_USER_DATA) : config.orca;
    execFile(runtimeBin, args, { env, cwd: home, timeout: 5000 }, (error, stdout) => {
      if (error) return reject(error);
      try {
        const agents = JSON.parse(stdout).result.agents;
        if (!Array.isArray(agents)) throw new Error('missing agents array');
        resolve(agents.filter((agent) => agent && agent.state !== 'done').length);
      } catch (parseError) { reject(parseError); }
    });
  });
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Orca', running: activeAgentCount,
  manualCommand: embedded ? undefined : 'orca serve --port 6768 --json',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  quit: () => { stopServer(); app.exit(0); },
});

const ORCA_RELEASE_VERSION = '';
const CHROME_IPC = 'orca-shell:window-chrome';
const signInOrigin = (() => {
  for (const value of [process.env.ORCA_CLOUD_AUTH_URL, process.env.ORCA_CLOUD_API_URL]) {
    if (!value) continue;
    try { return new URL(value).origin; } catch {}
  }
  return cloudAuth.DEFAULT_SIGN_IN_ORIGIN;
})();
const cloudAuthService = cloudAuth.createCloudAuthService({
  callRpc: (method, params, timeoutMs) => ready.callLocalRuntime(
    childEnv().ORCA_USER_DATA, method, params, timeoutMs,
  ).then((message) => message && message.result),
  openExternal: (url) => {
    try {
      const parsed = new URL(url);
      if (parsed.protocol === 'https:' && (parsed.origin === signInOrigin || parsed.origin === cloudAuth.DEFAULT_SIGN_IN_ORIGIN)) {
        return shell.openExternal(url);
      }
    } catch {}
    return Promise.resolve();
  },
  signInOrigin,
  emit: (msg) => {
    if (shellWindow && !shellWindow.isDestroyed() && shellWindow.webContents
        && typeof shellWindow.webContents.send === 'function') {
      shellWindow.webContents.send(cloudAuth.CLOUD_EVENT_CHANNEL, msg);
    }
  },
});
const ZOOM_BASE = 1.2;
const ZOOM_STEP = 0.5;

function clampZoomLevel(level) {
  return Math.min(5, Math.max(-3, level));
}

function syncRendererZoomLevel(webContents, level) {
  const factor = Math.pow(ZOOM_BASE, level);
  const script = [
    `window.api && window.api.ui && window.api.ui.setZoomLevel && window.api.ui.setZoomLevel(${level});`,
    `document.documentElement.style.setProperty('--ui-zoom-factor', ${JSON.stringify(String(factor))});`,
    'true',
  ].join(' ');
  return webContents.executeJavaScript(script).catch(() => {});
}

const EDIT_METHODS = {
  undo: 'undo', redo: 'redo', cut: 'cut', copy: 'copy', paste: 'paste', 'select-all': 'selectAll',
};
// Default-on flags follow upstream getAppearanceState; mobile defaults off.
const TOGGLEABLE_SETTINGS = {
  showTasksButton: true,
  showAutomationsButton: true,
  showMobileButton: false,
  showTitlebarAppName: true,
};

const APPEARANCE_STATE_SCRIPT = [
  '(() => {',
  'const api = window.api && window.api.settings;',
  'const s = api && api.getSync ? api.getSync() : {};',
  'let st = {}; try { st = JSON.parse(localStorage.getItem("orca.web.ui.v1") || "{}"); } catch (e) {}',
  'return {',
  'showTasksButton: s.showTasksButton !== false,',
  'showAutomationsButton: s.showAutomationsButton !== false,',
  'showMobileButton: s.showMobileButton === true,',
  'showTitlebarAppName: s.showTitlebarAppName !== false,',
  'statusBarVisible: st.statusBarVisible !== false,',
  '};',
  '})()',
].join(' ');

async function handleWindowChromeIpc(event, req) {
  if (!shellWindow || event.sender !== shellWindow.webContents) return null;
  if (!req || typeof req !== 'object' || typeof req.type !== 'string') return null;
  const wc = shellWindow.webContents;
  switch (req.type) {
    case 'state': {
      let appearance;
      try {
        const res = await wc.executeJavaScript(APPEARANCE_STATE_SCRIPT);
        if (res && typeof res === 'object') appearance = res;
      } catch {}
      return {
        maximized: typeof shellWindow.isMaximized === 'function' && shellWindow.isMaximized(),
        zoomLevel: typeof wc.getZoomLevel === 'function' ? wc.getZoomLevel() : 0,
        appearance,
      };
    }
    case 'trusted-click': {
      const x = Math.round(Number(req.x));
      const y = Math.round(Number(req.y));
      if (!Number.isFinite(x) || !Number.isFinite(y)) return null;
      const bounds = typeof shellWindow.getContentBounds === 'function' ? shellWindow.getContentBounds() : { width: 1280, height: 800 };
      if (x < 0 || y < 0 || x > bounds.width || y > bounds.height) return null;
      wc.sendInputEvent({ type: 'mouseMove', x, y });
      wc.sendInputEvent({ type: 'mouseDown', x, y, button: 'left', clickCount: 1 });
      wc.sendInputEvent({ type: 'mouseUp', x, y, button: 'left', clickCount: 1 });
      return { ok: true };
    }
    case 'key-press': {
      const key = typeof req.key === 'string' ? req.key : '';
      if (!/^[A-Za-z0-9=+-.,`\[\]]{1}$/.test(key) && !/^F([1-9]|1[0-2])$/.test(key)) return null;
      const mods = Array.isArray(req.modifiers)
        ? req.modifiers.filter((m) => ['control', 'shift', 'alt'].includes(m)) : [];
      wc.sendInputEvent({ type: 'keyDown', keyCode: key, modifiers: mods });
      wc.sendInputEvent({ type: 'keyUp', keyCode: key, modifiers: mods });
      return { ok: true };
    }
    case 'edit': {
      const method = EDIT_METHODS[req.command];
      if (!method) return null;
      if (typeof wc[method] === 'function') {
        wc[method]();
      } else if (typeof wc.executeJavaScript === 'function') {
        const execCmd = req.command === 'select-all' ? 'selectAll' : req.command;
        await wc.executeJavaScript(`document.execCommand(${JSON.stringify(execCmd)}); true`).catch(() => {});
      }
      return { ok: true };
    }
    case 'window': {
      switch (req.command) {
        case 'reload':
          wc.reload();
          return { ok: true };
        case 'force-reload':
          if (typeof wc.reloadIgnoringCache === 'function') wc.reloadIgnoringCache();
          else wc.reload();
          return { ok: true };
        case 'toggle-devtools':
          wc.toggleDevTools();
          return { ok: true };
        case 'minimize':
          shellWindow.minimize();
          return { ok: true };
        case 'toggle-maximize':
          if (shellWindow.isMaximized()) shellWindow.unmaximize();
          else shellWindow.maximize();
          return { ok: true };
        case 'close':
          shellWindow.close();
          return { ok: true };
        case 'toggle-fullscreen':
          if (typeof shellWindow.setFullScreen === 'function') {
            shellWindow.setFullScreen(typeof shellWindow.isFullScreen !== 'function' || !shellWindow.isFullScreen());
          }
          return { ok: true };
        case 'quit':
          await quit.confirmQuit();
          return { ok: true };
        case 'about': {
          const zh = typeof app.getLocale === 'function' && app.getLocale().startsWith('zh');
          const version = ORCA_RELEASE_VERSION || (typeof app.getVersion === 'function' ? app.getVersion() : '');
          await dialog.showMessageBox(shellWindow, {
            type: 'info',
            title: zh ? '关于 Orca' : 'About Orca',
            message: version ? `Orca ${version}` : 'Orca',
            detail: `Electron ${String(process.versions.electron).replace(/-release$/, '')} · Chromium ${process.versions.chrome}`,
            buttons: ['OK'],
          });
          return { ok: true };
        }
        default:
          return null;
      }
    }
    case 'zoom': {
      const direction = req.direction;
      if (!['in', 'out', 'reset'].includes(direction)) return null;
      const current = typeof wc.getZoomLevel === 'function' ? wc.getZoomLevel() : 0;
      const level = direction === 'reset' ? 0
        : clampZoomLevel(current + (direction === 'in' ? ZOOM_STEP : -ZOOM_STEP));
      wc.setZoomLevel(level);
      await syncRendererZoomLevel(wc, level);
      return { ok: true, level, zoomFactor: Math.pow(ZOOM_BASE, level) };
    }
    case 'toggle-setting': {
      const key = req.key;
      if (typeof key !== 'string' || !Object.prototype.hasOwnProperty.call(TOGGLEABLE_SETTINGS, key)) return null;
      const defaultOn = TOGGLEABLE_SETTINGS[key];
      const keyJson = JSON.stringify(key);
      const script = `(() => { const api = window.api && window.api.settings; if (!api || !api.set) return null; const cur = api.getSync()[${keyJson}]; const next = ${defaultOn} ? cur === false : cur !== true; return api.set({ [${keyJson}]: next }).then(() => next); })()`;
      const value = await wc.executeJavaScript(script).catch(() => null);
      return { ok: true, value };
    }
    default:
      return null;
  }
}

app.whenReady().then(async () => {
  await resolveSystemProxyUrl();
  // electron-ohos requires the status bar item before the first BrowserWindow.
  if (useTray) {
    try {
      tray.create({
        tooltip: 'Orca',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        onQuitRequest: () => void quit.confirmQuit(),
      });
      trayReady = true;
    } catch (error) {
      console.error('ORCA_DESKTOP tray unavailable: ' + String(error));
      tray.destroy();
    }
  }

  shellWindow = new BrowserWindow({
    title: 'Orca',
    titleBarStyle: 'hidden',
    backgroundColor: '#0f1115',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'window-chrome.cjs'),
      contextIsolation: true, sandbox: true, nodeIntegration: false,
    },
  });
  // Links the workbench opens in a new window: loopback stays in the shell,
  // external URLs go to the system browser (the shell has no second window).
  shellWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (origin && url.startsWith(origin + '/')) {
      shellWindow.loadURL(url).catch(() => {});
    } else if (/^https?:/i.test(url)) {
      shell.openExternal(url).catch(() => {});
    }
    return { action: 'deny' };
  });
  shellWindow.webContents.on('render-process-gone', (_event, details) => {
    console.error('ORCA_DESKTOP_RENDER_EXIT ' + JSON.stringify(details));
  });
  ipcMain.handle(CHROME_IPC, handleWindowChromeIpc);
  ipcMain.handle(cloudAuth.CLOUD_IPC_CHANNEL, async (event, method, args) => {
    if (!shellWindow || event.sender !== shellWindow.webContents) return null;
    return cloudAuthService.handle(method, args);
  });
  const injectCloudAuth = () => {
    if (!shellWindow || shellWindow.isDestroyed()) return;
    shellWindow.webContents.executeJavaScript(cloudClient.cloudAuthClientSource()).catch(() => {});
  };
  shellWindow.webContents.on('did-finish-load', () => {
    injectCloudAuth();
    const timer = setTimeout(injectCloudAuth, 500);
    if (timer && typeof timer.unref === 'function') timer.unref();
  });
  if (trayReady) tray.attach(shellWindow);
  else shellWindow.on('close', quit.guard);
  drive(shellWindow).catch((error) => console.error('ORCA_DESKTOP drive failed: ' + String(error)));
}).catch((error) => {
  console.error(error);
  app.exit(1);
});

app.on('before-quit', (event) => {
  // Window close already hides to the tray via tray.attach; before-quit comes
  // from explicit quit requests (menu Quit, Cmd+Q, dock Quit) and must run the
  // same confirmation instead of vetoing app.quit() forever.
  quit.guard(event);
});

app.on('window-all-closed', () => {
  // With a tray the window is only hidden, never closed.
  if (trayReady) return;
  app.quit();
});

app.on('will-quit', stopServer);
