'use strict';

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}

const { app, BrowserWindow, dialog, ipcMain, Menu, shell } = require('electron');
const { spawn } = require('node:child_process');
const { randomBytes } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { createInterface } = require('node:readline');
const { pathToFileURL } = require('node:url');
const { ensureKey, preferredPort, probe, readTarget, register, unregister } = require('./shared-web.cjs');
const { activeSessionCount } = require('./active-sessions.cjs');
const tray = require('./tray.cjs');
const { registerWindowChrome } = require('./window-chrome-main.cjs');

const config = JSON.parse(fs.readFileSync(path.join(__dirname, 'config.json'), 'utf8'));
const binary = path.join(path.dirname(process.execPath), 'magpie.bin');
const embedded = config.embedded || fs.existsSync(binary);
const backendPath = embedded ? binary : config.backend;
const connect = pathToFileURL(path.join(__dirname, 'connect.html')).href;
let win, backend, origin, ownedUrl;
let runId = 0;

function show(mode, message = '') {
  if (!win || win.isDestroyed()) return Promise.resolve();
  const hash = embedded ? new URLSearchParams({ state: mode === 'failed' ? 'spawn-failed' : 'waiting', message }) : mode;
  return win.loadURL(connect + '#' + hash).catch(() => {});
}

function stopBackend() {
  runId++;
  if (!backend) return;
  const child = backend;
  backend = ownedUrl = origin = undefined;
  if (!embedded) unregister(config.host.HOME, child.pid);
  child.kill();
}

function readyLink(line, key) {
  const match = /magpie web on (http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/[^\s]*)\s*$/.exec(
    line.replace(/\x1b\[[0-9;]*m/g, ''),
  );
  if (!match) return;
  try {
    const url = new URL(match[1]);
    if (!url.searchParams.has('k')) url.searchParams.set('k', key);
    if (url.searchParams.get('k') === key) return url;
  } catch {}
}

function environment(key) {
  const env = { ...hostSpawnEnv(process.env, { bundleLibraryDirs: [path.dirname(process.execPath)] }), ...config.host, MAGPIE_WEB_KEY: key, NO_COLOR: '1' };
  if (embedded) {
    const data = app.getPath('userData');
    const dirs = { HOME: 'home', TMPDIR: 'tmp', XDG_CONFIG_HOME: 'config', XDG_DATA_HOME: 'data',
      XDG_STATE_HOME: 'state', XDG_CACHE_HOME: 'cache' };
    for (const [name, dir] of Object.entries(dirs)) {
      env[name] = path.join(data, dir);
      fs.mkdirSync(env[name], { recursive: true });
    }
    env.PATH = '/system/bin:/usr/bin:/bin';
    env.PWD = env.HOME;
    delete env.ELECTRON_RUN_AS_NODE;
  } else {
    env.TMPDIR = app.getPath('temp');
    for (const name of ['XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME']) {
      if (!config.host[name]) delete env[name];
    }
  }
  return env;
}

async function start() {
  const id = ++runId;
  if (!backendPath) return show('manual');
  if (embedded && !fs.existsSync(binary)) return show('failed', '内置 Magpie 二进制缺失：' + binary);
  await show('starting');
  if (id !== runId || win.isDestroyed()) return;
  // A terminal-owned gateway stays alive when the app closes.
  const target = embedded ? undefined : readTarget(config.host.HOME);
  if (target && await probe(target)) {
    if (id !== runId || win.isDestroyed()) return;
    origin = target.url.origin;
    try { await win.loadURL(target.url.href); return; } catch { origin = undefined; }
  }
  if (id === runId && !win.isDestroyed()) startOwn();
}

// Port 0 is the embedded mode and the host fallback: private key and no registration.
function startOwn(port = embedded ? 0 : preferredPort(config.host.HOME)) {
  const id = ++runId;
  let key;
  try { if (port) key = ensureKey(config.host.HOME); } catch { port = 0; }
  key ??= randomBytes(32).toString('hex');
  let env, child;
  try {
    env = environment(key);
    child = backend = spawn(backendPath, ['serve', `--web=127.0.0.1:${port}`], {
      cwd: env.HOME, env, stdio: ['ignore', 'pipe', embedded ? 'pipe' : 'ignore'],
    });
  } catch (error) {
    void show('failed', '无法启动 Magpie：' + String(error));
    return;
  }
  let ready = false;
  let unavailable = false;
  const failed = message => {
    if (id !== runId || unavailable) return;
    unavailable = true;
    clearTimeout(timer);
    origin = ownedUrl = undefined;
    void show('failed', message);
  };
  const timer = setTimeout(() => {
    child.kill();
    failed('Magpie 启动超时（30 秒）');
  }, 30_000);
  child.once('error', error => failed('无法启动 Magpie：' + String(error)));
  child.once('exit', code => {
    clearTimeout(timer);
    if (port) unregister(env.HOME, child.pid);
    if (id !== runId) return;
    backend = undefined;
    if (port && !ready && !unavailable) return startOwn(0);
    failed(`Magpie ${ready ? '后端已退出' : '已退出'}（code ${code}）`);
  });
  for (const stream of [child.stdout, child.stderr].filter(Boolean)) {
    createInterface({ input: stream }).on('line', line => {
      if (ready || unavailable || id !== runId || win.isDestroyed()) return;
      const url = readyLink(line, key);
      if (!url) return;
      ready = true;
      clearTimeout(timer);
      origin = url.origin;
      ownedUrl = url;
      if (port) {
        try { register(env.HOME, Number(url.port), child.pid); } catch { /* Works unregistered. */ }
      }
      void win.loadURL(url.href).catch(error => {
        if (!embedded) child.kill();
        failed('无法打开 Magpie 页面：' + String(error));
      });
    });
  }
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
    dialog, name: 'Magpie', manualCommand: embedded ? undefined : 'magpie-app web',
    getWindow: () => win, showWindow: tray.showWindow,
    running: () => activeSessionCount(ownedUrl, backend?.pid),
    quit: () => { stopBackend(); app.exit(0); },
  });
  app.on('second-instance', tray.showWindow);
  app.whenReady().then(() => {
    Menu.setApplicationMenu(null);
    try {
      tray.create({ tooltip: 'Magpie', iconPath: path.join(__dirname, 'app-icon.png'), onQuitRequest: quit.confirmQuit,
        onRestartBackend: embedded ? () => { stopBackend(); void start(); } : undefined,
        restartLabel: '重启后端' });
    } catch (error) {
      tray.destroy();
      console.error('Magpie tray unavailable:', error.message);
    }
    registerWindowChrome({
      app, BrowserWindow, dialog, ipcMain, Menu,
      appName: 'Magpie',
      getWindow: () => win,
      onQuit: quit.confirmQuit,
    });
    win = new BrowserWindow({
      title: 'Magpie', width: 1100, height: 760,
      titleBarStyle: 'hidden', autoHideMenuBar: true,
      webPreferences: {
        preload: path.join(__dirname, 'window-chrome-preload.cjs'),
        nodeIntegration: false, contextIsolation: true, sandbox: true,
      },
    });
    tray.attach(win, quit.guard);
    const session = win.webContents.session;
    session.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
    session.setPermissionCheckHandler(() => false);
    win.webContents.on('will-navigate', (event, target) => {
      const url = new URL(target);
      if (origin && url.origin === origin) return;
      if (!backendPath && url.origin === 'http://127.0.0.1:3430' &&
          url.pathname === '/' && url.searchParams.has('k')) {
        origin = url.origin;
        return;
      }
      event.preventDefault();
      if (url.protocol === 'https:') void shell.openExternal(url.href).catch(() => {});
    });
    win.webContents.on('will-redirect', (event, target) => {
      if (new URL(target).origin !== origin) event.preventDefault();
    });
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (url.startsWith('https:')) void shell.openExternal(url).catch(() => {});
      return { action: 'deny' };
    });
    void start();
  });
  app.on('window-all-closed', () => app.quit());
  app.on('before-quit', quit.guard);
}
