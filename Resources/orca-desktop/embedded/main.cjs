'use strict';
// Self-contained Orca desktop shell.
//
// The orcad runtime ships inside this HAP under the app resources
// (resources/resfile/resources/app/orca) and the Harmonybrew node binary under
// libs/arm64-v8a/node.bin; both are staged by the app-package packer
// (Resources/orca-desktop/app-package.json). The runtime starts on a free
// loopback port inside the app sandbox and the window loads the pairing link
// it prints: no host `orca` CLI or install-time personalization is used. The
// runtime PATH starts with libs and a shim for the bundled ripgrep, then the
// host Homebrew bin for git and agent CLIs; everything the runtime needs comes
// from the HAP.
const { app, BrowserWindow, dialog, shell } = require('electron');
const { execFile, spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const attach = require('./attach.cjs');
const ready = require('./ready.cjs');
const tray = require('./tray.cjs');

// Executables are installed under <bundleCodeDir>/libs/<abi>/, next to the
// Electron engine binary, so the engine's own directory is the libs dir.
const libs = path.dirname(process.execPath);
const runtimePath = path.join(libs, 'node.bin');
const cliPath = path.join(__dirname, 'orca', 'orcad-server.js');
const terminalCli = path.join(__dirname, 'orca', 'out', 'cli', 'index.js');
const webRoot = path.join(__dirname, 'orca', 'web');
const preloadPath = path.join(__dirname, 'native-preload.cjs');
// The app sandbox starts with its own PATH and does not see the Homebrew
// prefix the host installed git and other CLIs into, so the host bin dir is
// added to the runtime PATH and HOMEBREW_PREFIX points brew-installed
// wrappers at that same prefix. Harmonybrew lives under the user's home
// today; a future system-wide install uses /opt/harmonybrew, so probe both
// and use whichever one actually contains brew.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');
const userData = app.getPath('userData');
const dirs = ready.sandboxDirs(userData);
const home = dirs.HOME;
const attachStateFile = path.join(userData, 'orca-desktop', 'attach.json');
const configured = fs.existsSync(runtimePath) && fs.existsSync(cliPath)
  && fs.existsSync(path.join(webRoot, 'web-index.html'));

// Orca resolves its search tool as bare `rg` when no packaged resource is
// found. App resources are mounted noexec on OHOS, so ripgrep is staged in
// libs and exposed through a shim directory ahead of the host bin; the host
// bin remains the fallback for installs that predate the bundled copy.
const shimDir = path.join(userData, 'bin');
const rgTarget = path.join(libs, 'rg.bin');
if (fs.existsSync(rgTarget)) {
  const link = path.join(shimDir, 'rg');
  try {
    fs.mkdirSync(shimDir, { recursive: true });
    fs.rmSync(link, { force: true });
    fs.symlinkSync(rgTarget, link);
  } catch (error) {
    console.error('ORCA_DESKTOP cannot link bundled rg: ' + String(error));
    try {
      fs.rmSync(link, { force: true });
      fs.copyFileSync(rgTarget, link);
      fs.chmodSync(link, 0o755);
    } catch (copyError) {
      console.error('ORCA_DESKTOP cannot copy bundled rg: ' + String(copyError));
    }
  }
}

const useTray = process.env.ORCA_DESKTOP_NO_TRAY !== '1';
let trayReady = false;
let shellWindow = null;
let origin = '';
let targetUrl = '';
let runtimeId = '';
let shellLoaded = false;
let serveChild = null;
let serveFailure = '';
let serveDetail = '';
let lastSpawn = 0;
let spawnDelay = 5000;

function serveLogPath() {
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

function childEnv() {
  const env = Object.assign({}, process.env, dirs, {
    PATH: [libs, shimDir, hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
    HOMEBREW_PREFIX: hostPrefix,
    LD_LIBRARY_PATH: libs,
    XDG_RUNTIME_DIR: dirs.TMPDIR,
    // OHOS rejects anonymous PROT_EXEC mappings without MAP_JIT, which the
    // upstream V8 in the Harmonybrew node build does not pass; --jitless keeps
    // V8 on its interpreter. The variable makes the same choice for the
    // runtime's own node subprocesses. The preload redirects the node-pty and
    // @parcel/watcher addon loads to the copies staged in libs.
    OPENSSL_armcap: '0',
    NODE_OPTIONS: `--jitless --require ${preloadPath}`,
  });
  delete env.ELECTRON_RUN_AS_NODE;
  return env;
}

function spawnServer() {
  if (serveChild || !configured) return;
  serveFailure = '';
  serveDetail = '';
  // A new attempt binds a new port; the previous address is no longer valid.
  origin = '';
  targetUrl = '';
  runtimeId = '';
  const env = childEnv();
  let logFd;
  try {
    logFd = fs.openSync(serveLogPath(), 'a');
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${runtimePath} --jitless ${cliPath} ` +
      `HOME=${home} ORCA_USER_DATA=${dirs.ORCA_USER_DATA}\n`);
  } catch (error) {
    console.error('ORCA_DESKTOP cannot open serve log: ' + String(error));
  }
  let child;
  try {
    child = spawn(runtimePath, ['--jitless', cliPath, '--bind', '127.0.0.1', '--web-client-root', webRoot,
      '--port', '0', '--json'], {
      env, cwd: home, stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    serveFailure = 'cannot start the bundled runtime: ' + String(error);
    console.error('ORCA_DESKTOP ' + serveFailure);
    return;
  }
  serveChild = child;
  const collect = ready.createReadyCollector((found) => {
    if (targetUrl) return;
    origin = found.origin;
    targetUrl = found.url;
    runtimeId = found.runtimeId;
    logServeLine(`ready ${origin} runtime=${runtimeId}`);
  });
  // The last lines the runtime wrote are the only clue when it dies before the
  // readiness record; keep a bounded tail for the exit log.
  let stderrTail = '';
  const forward = (stream, tail) => stream.on('data', (chunk) => {
    if (logFd !== undefined) {
      try { fs.writeSync(logFd, chunk); } catch {}
    }
    if (tail) stderrTail = (stderrTail + chunk).slice(-4096);
    collect(chunk);
  });
  forward(child.stdout, false);
  forward(child.stderr, true);
  child.on('error', (error) => {
    serveChild = null;
    serveFailure = 'cannot start the bundled runtime: ' + String(error);
    console.error('ORCA_DESKTOP spawn error: ' + serveFailure);
    logServeLine(serveFailure);
  });
  child.on('exit', (code, signal) => {
    serveChild = null;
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

// Remember the runtime as paired once the web client connects; until then it
// counts as tried, so a spent or stale link is not offered again. The runtime
// is the shell's own (a fresh pairing link on every launch), so only the host
// identity is kept for the next start.
function trackPairing(hostId, sinceIso) {
  const before = attach.readState(attachStateFile);
  attach.writeState(attachStateFile, {
    lastPairedRuntimeId: before.lastPairedRuntimeId,
    lastTriedRuntimeId: runtimeId,
    pairedHostId: before.pairedHostId,
  });
  const logPath = serveLogPath();
  const deadline = Date.now() + 10 * 60 * 1000;
  const timer = setInterval(() => {
    const connectedAt = attach.lastClientConnectedAt(attach.readTail(logPath));
    if (connectedAt && connectedAt > sinceIso) {
      attach.writeState(attachStateFile, {
        lastPairedRuntimeId: null,
        lastTriedRuntimeId: null,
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
  const sinceIso = new Date().toISOString();
  const state = attach.readState(attachStateFile);
  if (attach.needsFreshSavedServer({ url: targetUrl, state })) {
    await clearSavedServer(win);
  }
  try {
    await win.loadURL(targetUrl);
    shellLoaded = true;
    logServeLine(`loaded ${targetUrl.split('#')[0]} runtime=${runtimeId}`);
    trackPairing(attach.hostIdOf(targetUrl), sinceIso);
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
  for (;;) {
    if (win.isDestroyed()) return;
    if (shellLoaded) return;
    if (targetUrl && await loadShell(win)) return;
    // Back off while the runtime keeps dying; reset once it stays up.
    if (!serveChild && Date.now() - lastSpawn > spawnDelay) {
      lastSpawn = Date.now();
      if (serveFailure) spawnDelay = Math.min(spawnDelay * 2, 60000);
      spawnServer();
    }
    const state = serveFailure ? 'spawn-failed' : 'waiting';
    if (state !== shown) {
      shown = state;
      if (state === 'spawn-failed') await showFailure(win);
      else await showWaiting(win, state);
    }
    await new Promise((resolve) => setTimeout(resolve, serveChild ? 250 : 3000));
  }
}

function terminalCount() {
  if (!serveChild || !runtimeId) return null;
  const env = { ...childEnv(), ORCA_USER_DATA_PATH: dirs.ORCA_USER_DATA };
  return new Promise((resolve, reject) => {
    execFile(runtimePath, [terminalCli, 'terminal', 'list', '--json'], { env, cwd: home, timeout: 5000 }, (error, stdout) => {
      if (error) return reject(error);
      try { resolve(JSON.parse(stdout).result.totalCount); } catch (error) { reject(error); }
    });
  });
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Orca', running: terminalCount,
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  quit: () => { stopServer(); app.exit(0); },
});

app.whenReady().then(() => {
  // The status bar item has to exist before the first window: electron-ohos
  // attaches every BrowserWindow UIAbility to it, and hideAbility() only keeps
  // the process alive while the item exists.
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
    }
  }

  shellWindow = new BrowserWindow({
    backgroundColor: '#0f1115',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false },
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
  if (trayReady) tray.attach(shellWindow);
  else shellWindow.on('close', quit.guard);
  drive(shellWindow).catch((error) => console.error('ORCA_DESKTOP drive failed: ' + String(error)));
}).catch((error) => {
  console.error(error);
  app.exit(1);
});

app.on('before-quit', (event) => {
  // A system-level close request (dock "close", session end) reaches Electron
  // as before-quit; veto it and hide to the tray instead of exiting.
  if (trayReady && !tray.isQuitting()) {
    event.preventDefault();
    if (shellWindow && !shellWindow.isDestroyed()) shellWindow.hide();
    return;
  }
  quit.guard(event);
});

app.on('window-all-closed', () => {
  // With a tray the window is only hidden, never closed.
  if (trayReady) return;
  app.quit();
});

app.on('will-quit', stopServer);
