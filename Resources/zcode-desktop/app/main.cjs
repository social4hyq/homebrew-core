'use strict';

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}
// ZCode desktop shell. The embedded package stages Bun and the CLI alongside
// the same app files; the base HAP uses install-time host connection settings.
const { app, BrowserWindow, dialog, ipcMain, Menu, shell } = require('electron');
const { spawn } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { queryActiveSessionCount } = require('./active-sessions.cjs');
const lifecycle = require('./lifecycle.cjs');
const serverAuth = require('./server-auth.cjs');
const startup = require('./startup.cjs');
const tray = require('./tray.cjs');
const { registerWindowChrome } = require('./window-chrome-main.cjs');

const libs = path.dirname(process.execPath || '');
const runtimePath = path.join(libs, 'bun.bin');
const cliPath = path.join(__dirname, 'zcode', 'bin', 'zcode.mjs');
const embedded = typeof fs.existsSync === 'function' && fs.existsSync(runtimePath) && fs.existsSync(cliPath);
const userData = typeof app.getPath === 'function' ? app.getPath('userData') : '';
let config = { port: 0, workspace: '' };
try {
  Object.assign(config, JSON.parse(fs.readFileSync(path.join(__dirname, 'config.json'), 'utf8')));
} catch (error) {
  console.error('ZCODE_DESKTOP config unreadable: ' + String(error));
}
const configured = embedded || (Number.isInteger(config.port) && config.port > 0);
let origin = configured && !embedded ? `http://127.0.0.1:${config.port}` : '';
const canAutoStart = embedded || (configured && typeof config.launcher === 'string' && config.launcher.length > 0);
const dirs = embedded ? startup.sandboxDirs(userData) : null;
const home = dirs?.HOME;
const tokenPath = embedded ? path.join(home, '.zcode', 'v2', 'desktop-token') : serverAuth.tokenFile(config.host, process.env);
const secretFile = embedded ? path.join(home, '.zcode', 'v2', 'credential-secret') : null;
const generateSecret = () => crypto.randomBytes(32).toString('hex');
const token = embedded ? startup.ensureValue(tokenPath, startup.TOKEN_PATTERN, generateSecret) : '';
if (embedded) startup.ensureValue(secretFile, /^[0-9a-f]{64}$/, generateSecret);
function currentToken() {
  return embedded ? token : serverAuth.readToken(fs, tokenPath);
}
let serveChild = null;
let serveError = '';
let startedService = false;
let shellLoaded = false;
const useTray = process.env.ZCODE_DESKTOP_NO_TRAY !== '1' && (embedded || config.tray !== false);
let trayReady = false;
let shellWindow = null;

// zcode://oauth/callback comes back from the browser after a successful login.
// The web client finishes the login through the server poll; the handoff only
// has to reach the app, so bring the shell forward when it is delivered.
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

function serverUp(timeoutMs) {
  return new Promise((resolve) => {
    if (!origin) return resolve(false);
    // Without a token there is nothing to authenticate with yet: the service is
    // not usable until the wrapper has created it and started a protected one.
    const token = currentToken();
    if (!token) return resolve(false);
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

function serveLogPath() {
  return path.join(userData, 'zcode-serve.log');
}

function logServeLine(line) {
  try {
    fs.appendFileSync(serveLogPath(), `[shell] ${new Date().toISOString()} ${line}\n`);
  } catch {}
}

// Host mode invokes the install-time launcher, detached but still in the app's
// cgroup. It needs the host HOME/PATH/XDG values and the sandbox's temp path.
function hostLaunch() {
  const host = config.host && typeof config.host === 'object' ? config.host : {};
  const env = { ...hostSpawnEnv(process.env, { bundleLibraryDirs: [path.dirname(process.execPath)] }) };
  if (typeof host.home === 'string' && host.home) env.HOME = host.home;
  if (typeof host.path === 'string' && host.path) env.PATH = host.path;
  for (const [key, envKey] of [['xdgConfig', 'XDG_CONFIG_HOME'], ['xdgData', 'XDG_DATA_HOME'], ['xdgState', 'XDG_STATE_HOME']]) {
    if (typeof host[key] !== 'string') continue;
    if (host[key]) env[envKey] = host[key];
    else delete env[envKey];
  }
  env.TMPDIR = app.getPath('temp');
  return { command: config.launcher, args: ['serve'], env, cwd: typeof host.home === 'string' && host.home || undefined };
}

function embeddedLaunch() {
  // A new attempt binds a new port; the previous address is no longer valid.
  origin = '';
  const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
  const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
    || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
    || hostPrefixes[hostPrefixes.length - 1];
  const hostBin = path.join(hostPrefix, 'bin');
  const env = { ...hostSpawnEnv(process.env, { bundleLibraryDirs: [libs] }), ...dirs,
    PATH: `${libs}:${hostBin}:/system/bin:/usr/bin:/bin`,
    HOMEBREW_PREFIX: hostPrefix,
    ZCODE_CREDENTIAL_SECRET_FILE: secretFile,
    ZCODE_SERVER_AUTH_TOKEN: token,
  };
  return {
    command: runtimePath,
    args: [cliPath, '--web', '--host', '127.0.0.1', '--port', '0', '--workspace', home, '--no-open', '--token', token],
    env, cwd: home,
  };
}

function spawnService() {
  const { command, args, env, cwd } = embedded ? embeddedLaunch() : hostLaunch();
  serveError = '';
  let logFd;
  function closeLog() {
    if (logFd === undefined) return;
    try { fs.closeSync(logFd); } catch {}
    logFd = undefined;
  }
  try {
    logFd = fs.openSync(serveLogPath(), 'a');
    // Do not include the bundled server's --token argument in the launch log.
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${command} ${args[0]} HOME=${env.HOME}\n`);
  } catch (error) {
    console.error('ZCODE_DESKTOP cannot open serve log: ' + String(error));
    closeLog();
  }
  const output = logFd ?? 'ignore';
  let child;
  try {
    child = spawn(command, args, {
      env, cwd, detached: !embedded,
      stdio: embedded ? ['ignore', 'pipe', 'pipe'] : ['ignore', output, output],
    });
  } catch (error) {
    closeLog();
    serveError = String(error);
    console.error('ZCODE_DESKTOP spawn failed: ' + serveError);
    return;
  }
  serveChild = child;
  if (embedded) {
    // The printed address is only a candidate; load after an authenticated HTTP probe.
    const collect = startup.createOriginCollector((url) => {
      if (origin) return;
      origin = url;
      logServeLine(`listening on ${url}`);
    });
    for (const stream of [child.stdout, child.stderr]) {
      stream.on('data', (chunk) => {
        if (logFd !== undefined) {
          try { fs.writeSync(logFd, chunk); } catch {}
        }
        collect(chunk);
      });
    }
  } else {
    closeLog();
    child.unref();
  }
  child.on('error', (error) => {
    closeLog();
    serveChild = null;
    serveError = String(error);
    logServeLine(serveError);
    if (!embedded) console.error('ZCODE_DESKTOP spawn error: ' + serveError);
  });
  child.on('exit', (code, signal) => {
    closeLog();
    serveChild = null;
    if (code !== 0 || (embedded && !shellLoaded)) {
      serveError = `${embedded ? 'zcode' : 'zcode-app serve'} exited with ${code === null ? signal : code}`;
      logServeLine(serveError);
      if (!embedded) console.error('ZCODE_DESKTOP ' + serveError);
    } else serveError = '';
  });
}

function stopServer() {
  if (!serveChild) return;
  try { serveChild.kill(); } catch (error) { console.error('ZCODE_DESKTOP kill failed: ' + String(error)); }
  serveChild = null;
}

function showWaiting(win, state) {
  return win.loadFile(path.join(__dirname, 'waiting.html'), {
    query: { state, origin, workspace: embedded ? home : String(config.workspace || '') },
  });
}

async function drive(win) {
  if (!configured) return showWaiting(win, 'not-configured');
  let shown = '';
  let lastAttempt = 0;
  const fastPollUntil = Date.now() + 30000;
  while (!win.isDestroyed()) {
    if ((!embedded || serveChild) && await serverUp(embedded ? 1000 : 2000)) {
      if (!embedded) {
        try {
          fs.appendFileSync(serveLogPath(), `[attach] ${new Date().toISOString()} ${lifecycle.attachLine({ startedService })}\n`);
        } catch {}
      }
      try {
        await win.loadURL(serverAuth.authedUrl(origin, currentToken()));
        shellLoaded = true;
        if (embedded) logServeLine(`loaded ${origin}`);
        return;
      } catch (error) {
        if (!embedded) throw error;
        console.error('ZCODE_DESKTOP load failed: ' + String(error));
        await new Promise((resolve) => setTimeout(resolve, 1000));
        continue;
      }
    }
    if (canAutoStart && !serveChild && Date.now() - lastAttempt > 10000) {
      lastAttempt = Date.now();
      startedService = true;
      spawnService();
    }
    const state = serveError ? 'spawn-failed' : 'waiting';
    if (state !== shown) {
      shown = state;
      await showWaiting(win, state);
    }
    const fast = serveChild || (!embedded && Date.now() < fastPollUntil);
    await new Promise((resolve) => setTimeout(resolve, fast ? 250 : 3000));
  }
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'ZCode', manualCommand: embedded ? undefined : 'zcode --web',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  running: async () => {
    const serviceUp = await serverUp(1500);
    if (!lifecycle.shouldConfirmQuit({ startedService: embedded || startedService, serviceUp })) return false;
    try {
      return await queryActiveSessionCount({
        origin,
        token: currentToken(),
        workspaces: embedded ? [home] : (config.workspace ? [String(config.workspace)] : []),
        timeoutMs: 2000,
      });
    } catch (error) {
      console.error('ZCODE_DESKTOP active session query failed: ' + String(error));
      return true;
    }
  },
  quit: () => { stopServer(); app.exit(0); },
});

app.whenReady().then(() => {
  // The status bar item has to exist before the first window: electron-ohos
  // attaches every BrowserWindow UIAbility to it, and hideAbility() only keeps
  // the process alive while the item exists.
  if (useTray) {
    try {
      // The menu is set once, inside create(), with a quit that can ask first:
      // a second setContextMenu() right after create() was sometimes refused.
      tray.create({
        tooltip: 'ZCode',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        onQuitRequest: () => void quit.confirmQuit(),
      });
      trayReady = true;
    } catch (error) {
      console.error('ZCODE_DESKTOP tray unavailable: ' + String(error));
    }
  }

  registerWindowChrome({
    app, BrowserWindow, dialog, ipcMain, Menu,
    appName: 'ZCode',
    mode: 'overlay',
    getWindow: () => shellWindow,
    onQuit: () => void quit.confirmQuit(),
  });
  shellWindow = new BrowserWindow({
    backgroundColor: "#11141b",
    width: 1280,
    height: 800,
    titleBarStyle: 'hidden',
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'window-chrome-preload.cjs'),
      contextIsolation: true, sandbox: true, nodeIntegration: false,
    },
  });
  if (shellWindow.webContents && typeof shellWindow.webContents.on === 'function' && typeof shellWindow.webContents.insertCSS === 'function') {
    const inlineChromeCss =
      'html body #ohos-wc-bar { height: 48px !important; padding: 0 10px !important; }\n' +
      'div[class*="topoverlayer"] { left: 40px !important; }\n';
    shellWindow.webContents.on('dom-ready', () => {
      try { shellWindow.webContents.insertCSS(inlineChromeCss).catch(() => {}); } catch {}
    });
  }
  // The OHOS shell provides the system window buttons itself.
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
  else shellWindow.on('close', quit.guard);
  drive(shellWindow).catch((error) => console.error('ZCODE_DESKTOP drive failed: ' + String(error)));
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

app.on('will-quit', stopServer);

app.on('window-all-closed', () => {
  // With a tray the window is only hidden, never closed.
  if (trayReady) return;
  app.quit();
});
