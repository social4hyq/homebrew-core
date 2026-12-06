'use strict';
// Self-contained ZCode desktop shell.
//
// The zcode CLI tree ships inside this HAP under resources/resfile/resources/
// app/zcode and the bun runtime under libs/arm64-v8a/bun.bin; both are staged
// by the app-package packer (Resources/zcode-desktop/app-package.json). The
// server starts on a free loopback port inside the app sandbox and is loaded
// directly, with no install-time personalization; the host Homebrew bin is on
// the runtime PATH (with HOMEBREW_PREFIX set) so host-installed tools such as
// git resolve as they do on the host.
const { app, BrowserWindow, dialog, shell } = require('electron');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const lifecycle = require('./lifecycle.cjs');
const serverAuth = require('./server-auth.cjs');
const tray = require('./tray.cjs');
const startup = require('./startup.cjs');

// Executables are installed under <bundleCodeDir>/libs/<abi>/, next to the
// Electron engine binary, so the engine's own directory is the libs dir.
const libs = path.dirname(process.execPath);
// The sandbox does not inherit the desktop PATH; add the host Homebrew bin so
// host-installed tools (git for source control) resolve. Harmonybrew lives
// under the user's home today; a future system-wide install uses
// /opt/harmonybrew, so probe both and use whichever one contains brew.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');
const runtimePath = path.join(libs, 'bun.bin');
const cliPath = path.join(__dirname, 'zcode', 'bin', 'zcode.mjs');
const userData = app.getPath('userData');
const dirs = startup.sandboxDirs(userData);
const home = dirs.HOME;
const tokenFile = path.join(home, '.zcode', 'v2', 'desktop-token');
const secretFile = path.join(home, '.zcode', 'v2', 'credential-secret');
// The launcher used to create these before starting the host service; the
// bundled server needs them before it starts, so create them here.
const token = startup.ensureValue(tokenFile, startup.TOKEN_PATTERN,
  () => crypto.randomBytes(32).toString('hex'));
startup.ensureValue(secretFile, /^[0-9a-f]{64}$/,
  () => crypto.randomBytes(32).toString('hex'));
const configured = fs.existsSync(runtimePath) && fs.existsSync(cliPath);

const useTray = process.env.ZCODE_DESKTOP_NO_TRAY !== '1';
let trayReady = false;
let shellWindow = null;
let origin = '';
let shellLoaded = false;
let serveChild = null;
let serveError = '';
let lastAttempt = 0;
let startedService = false;
let confirming = false;

function serveLogPath() {
  return path.join(userData, 'zcode-serve.log');
}
function logServeLine(line) {
  try {
    fs.appendFileSync(serveLogPath(), `[shell] ${new Date().toISOString()} ${line}\n`);
  } catch {}
}

// The bundled server is answering on the origin it printed, with our token.
function serverUp(timeoutMs) {
  return new Promise((resolve) => {
    if (!origin) return resolve(false);
    const req = http.get({
      host: '127.0.0.1', port: Number(new URL(origin).port), path: '/api/server-info',
      headers: serverAuth.infoHeaders(token),
      timeout: timeoutMs, agent: false,
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { if (body.length < 65536) body += chunk; });
      res.on('end', () => resolve(serverAuth.acceptServerInfo(res.statusCode, body)));
      res.on('error', () => resolve(false));
    });
    req.on('timeout', () => { req.destroy(); resolve(false); });
    req.on('error', () => resolve(false));
  });
}

function spawnService() {
  if (serveChild || !configured) return;
  startedService = true;
  serveError = '';
  // A new attempt binds a new port; the previous address is no longer valid.
  origin = '';
  const env = Object.assign({}, process.env, dirs, {
    PATH: `${libs}:${hostBin}:/system/bin:/usr/bin:/bin`,
    HOMEBREW_PREFIX: hostPrefix,
    ZCODE_CREDENTIAL_SECRET_FILE: secretFile,
    ZCODE_SERVER_AUTH_TOKEN: token,
  });
  let logFd;
  try {
    logFd = fs.openSync(serveLogPath(), 'a');
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${runtimePath} ${cliPath} HOME=${home}\n`);
  } catch (error) {
    console.error('ZCODE_DESKTOP cannot open serve log: ' + String(error));
  }
  let child;
  try {
    child = spawn(runtimePath, [cliPath, '--web', '--host', '127.0.0.1',
      '--port', '0', '--workspace', home, '--no-open', '--token', token], {
      env, cwd: home, stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    serveError = 'cannot start the bundled runtime: ' + String(error);
    console.error('ZCODE_DESKTOP ' + serveError);
    return;
  }
  serveChild = child;
  // The CLI prints the bound address once it has a port, but the HTTP listener
  // can still refuse the first connection for a few milliseconds. The window is
  // loaded only after the endpoint answers with our token (loadShell).
  const collect = startup.createOriginCollector((url) => {
    if (origin) return;
    origin = url;
    logServeLine(`listening on ${url}`);
  });
  const forward = (stream) => stream.on('data', (chunk) => {
    if (logFd !== undefined) {
      try { fs.writeSync(logFd, chunk); } catch {}
    }
    collect(chunk);
  });
  forward(child.stdout);
  forward(child.stderr);
  child.on('error', (error) => {
    serveChild = null;
    serveError = 'cannot start the bundled runtime: ' + String(error);
    logServeLine(serveError);
  });
  child.on('exit', (code, signal) => {
    serveChild = null;
    if (logFd !== undefined) {
      try { fs.closeSync(logFd); } catch {}
      logFd = undefined;
    }
    if (code !== 0 || !shellLoaded) {
      serveError = `zcode exited with ${code === null ? signal : code}`;
      logServeLine(serveError);
    }
  });
}

function showWaiting(win, state) {
  return win.loadFile(path.join(__dirname, 'waiting.html'), {
    query: { state, origin, workspace: home },
  });
}

// The address line can be printed just before the listener accepts its first
// connection; probing the endpoint with our token is what proves the workbench
// is reachable. A failed load is retried with the same origin, and a dead
// runtime hands control back so drive() can start a new attempt.
async function loadShell(win) {
  for (;;) {
    if (win.isDestroyed()) return false;
    if (!serveChild && serveError) return false;
    if (await serverUp(1000)) break;
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  try {
    await win.loadURL(origin + '/?token=' + encodeURIComponent(token));
    shellLoaded = true;
    logServeLine(`loaded ${origin}`);
    return true;
  } catch (error) {
    console.error('ZCODE_DESKTOP load failed: ' + String(error));
    await new Promise((resolve) => setTimeout(resolve, 1000));
    return false;
  }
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
    if (origin && await loadShell(win)) return;
    // A finished attempt is retried at most every 10s so a failing runtime
    // cannot spin the CPU.
    if (!serveChild && Date.now() - lastAttempt > 10000) {
      lastAttempt = Date.now();
      spawnService();
    }
    const state = serveError ? 'spawn-failed' : 'waiting';
    if (state !== shown) {
      shown = state;
      await showWaiting(win, state);
    }
    await new Promise((resolve) => setTimeout(resolve, serveChild ? 250 : 3000));
  }
}

// Tray "退出应用". Quitting ends the service this shell started, so ask first.
// A second click while the question is open quits anyway, and anything that
// goes wrong while asking (dialog failure) quits as before.
async function confirmQuit() {
  if (confirming) {
    app.exit(0);
    return;
  }
  confirming = true;
  try {
    if (lifecycle.shouldConfirmQuit({ startedService, serviceUp: await serverUp(2000) })) {
      let proceed = true;
      try {
        tray.showWindow();
        const parent = shellWindow && !shellWindow.isDestroyed() ? shellWindow : undefined;
        const { response } = await dialog.showMessageBox(parent, lifecycle.quitDialog());
        proceed = lifecycle.confirmedQuit(response);
      } catch (error) {
        console.error('ZCODE_DESKTOP quit dialog failed: ' + String(error));
      }
      if (!proceed) return;
    }
    // The shell's ArkTS windowStageClose handler refuses to close the window, so
    // a regular app.quit() would be vetoed; exit the process directly.
    app.exit(0);
  } finally {
    confirming = false;
  }
}

function focusShellWindow() {
  if (trayReady) {
    tray.showWindow();
    return;
  }
  const target = BrowserWindow.getAllWindows()[0];
  if (!target || target.isDestroyed()) return;
  if (target.isMinimized()) target.restore();
  target.show();
  target.focus();
}
app.on('open-url', (event, url) => {
  event.preventDefault();
  if (/^zcode:\/\//i.test(url)) focusShellWindow();
});
for (const arg of process.argv.slice(1)) {
  if (/^zcode:\/\//i.test(arg)) app.whenReady().then(focusShellWindow);
}

app.whenReady().then(() => {
  // The status bar item has to exist before the first window: electron-ohos
  // attaches every BrowserWindow UIAbility to it, and hideAbility() only keeps
  // the process alive while the item exists.
  if (useTray) {
    try {
      tray.create({
        tooltip: 'ZCode',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        onQuitRequest: confirmQuit,
      });
      trayReady = true;
    } catch (error) {
      console.error('ZCODE_DESKTOP tray unavailable: ' + String(error));
    }
  }

  shellWindow = new BrowserWindow({
    backgroundColor: '#11141b',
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
    console.error('ZCODE_DESKTOP_RENDER_EXIT ' + JSON.stringify(details));
  });
  if (trayReady) tray.attach(shellWindow);
  drive(shellWindow).catch((error) => console.error('ZCODE_DESKTOP drive failed: ' + String(error)));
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
  }
});

app.on('window-all-closed', () => {
  // With a tray the window is only hidden, never closed.
  if (trayReady) return;
  app.quit();
});
