'use strict';

// Embedded shell: starts the Magpie binary staged in the HAP's libs directory
// and keeps all of its state in the app sandbox, so the app does not need a
// Homebrew installation (or any host service) at runtime.
const { app, BrowserWindow, dialog, Menu, Tray, nativeImage, shell } = require('electron');
const { spawn } = require('node:child_process');
const { randomBytes } = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const { createInterface } = require('node:readline');
const { pathToFileURL } = require('node:url');
const { activeSessionCount } = require('./active-sessions.cjs');

const libs = path.dirname(process.execPath);
const backendPath = path.join(libs, 'magpie.bin');
const statusPage = pathToFileURL(path.join(__dirname, 'status.html')).href;
const userData = app.getPath('userData');
const home = path.join(userData, 'home');
const dirs = {
  HOME: home,
  TMPDIR: path.join(userData, 'tmp'),
  XDG_CONFIG_HOME: path.join(userData, 'config'),
  XDG_DATA_HOME: path.join(userData, 'data'),
  XDG_STATE_HOME: path.join(userData, 'state'),
  XDG_CACHE_HOME: path.join(userData, 'cache'),
};
for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });

let backend;
let origin;
let ownedUrl;
let tray;
let win;
let runId = 0;

function showWindow() {
  if (!win || win.isDestroyed()) return;
  if (win.isMinimized()) win.restore();
  win.show();
  win.focus();
}

async function showStatus(mode, message) {
  if (!win || win.isDestroyed()) return;
  const url = new URL(statusPage);
  url.hash = new URLSearchParams({ mode, message: message || '' }).toString();
  await win.loadURL(url.href).catch(() => {});
}

function stopBackend() {
  runId += 1;
  if (!backend) return;
  const child = backend;
  backend = undefined;
  ownedUrl = undefined;
  try { child.kill(); } catch {}
}

function readyLink(line, key) {
  const match = /magpie web on (http:\/\/127\.0\.0\.1:[1-9]\d{0,4}\/\?k=[A-Za-z0-9._~-]{16,128})\s*$/.exec(
    line.replace(/\x1b\[[0-9;]*m/g, ''),
  );
  if (!match) return;
  try {
    const url = new URL(match[1]);
    if (url.searchParams.get('k') === key) return url;
  } catch {}
}

async function start() {
  const id = ++runId;
  if (!fs.existsSync(backendPath)) {
    void showStatus('failed', '内置 Magpie 二进制缺失：' + backendPath);
    return;
  }
  await showStatus('starting');
  if (id !== runId) return;
  const key = randomBytes(32).toString('hex');
  const env = {
    ...process.env,
    ...dirs,
    PATH: '/system/bin:/usr/bin:/bin',
    PWD: dirs.HOME,
    MAGPIE_WEB_KEY: key,
    NO_COLOR: '1',
  };
  delete env.ELECTRON_RUN_AS_NODE;
  backend = spawn(backendPath, ['serve', '--web=127.0.0.1:0'], {
    cwd: dirs.HOME,
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  const child = backend;
  let ready = false;
  let failedShown = false;
  const failed = (message) => {
    if (id !== runId || failedShown) return;
    failedShown = true;
    clearTimeout(timer);
    origin = undefined;
    ownedUrl = undefined;
    void showStatus('failed', message);
  };
  const timer = setTimeout(() => {
    child.kill();
    failed('Magpie 启动超时（30 秒）');
  }, 30_000);
  child.once('error', error => failed('无法启动 Magpie：' + String(error)));
  child.once('exit', code => {
    if (id !== runId) return;
    ownedUrl = undefined;
    if (!ready) failed('Magpie 已退出（code ' + code + '）');
    else void showStatus('failed', 'Magpie 后端已退出（code ' + code + '）');
  });
  for (const stream of [child.stdout, child.stderr]) {
    const lines = createInterface({ input: stream });
    lines.on('line', line => {
      if (ready || failedShown || id !== runId || !win || win.isDestroyed()) return;
      const url = readyLink(line, key);
      if (!url) return;
      ready = true;
      clearTimeout(timer);
      origin = url.origin;
      ownedUrl = url;
      void win.loadURL(url.href).catch(error => {
        failed('无法打开 Magpie 页面：' + String(error));
      });
    });
  }
}

function restartBackend() {
  stopBackend();
  origin = undefined;
  void start();
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Magpie', getWindow: () => win, showWindow,
  running: () => activeSessionCount(ownedUrl, backend?.pid),
  quit: () => { stopBackend(); app.exit(0); },
});

function createTray() {
  try {
    tray = new Tray(nativeImage.createFromPath(path.join(__dirname, 'tray-icon.png')));
    tray.setToolTip('Magpie');
    tray.on('click', showWindow);
    tray.setContextMenu(Menu.buildFromTemplate([
      { label: '显示窗口', click: showWindow },
      { label: '重启后端', click: restartBackend },
      { label: '退出应用', click: () => void quit.confirmQuit() },
    ]));
  } catch (error) {
    tray?.destroy();
    tray = undefined;
    console.error('Magpie tray unavailable:', error.message);
  }
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', showWindow);
  app.whenReady().then(() => {
    Menu.setApplicationMenu(null);
    createTray();
    win = new BrowserWindow({
      title: 'Magpie',
      width: 1100,
      height: 760,
      webPreferences: { nodeIntegration: false, contextIsolation: true, sandbox: true },
    });
    win.on('close', event => {
      if (!tray) return quit.guard(event);
      event.preventDefault();
      win.hide();
    });
    const session = win.webContents.session;
    session.setPermissionRequestHandler((_contents, _permission, callback) => callback(false));
    session.setPermissionCheckHandler(() => false);
    win.webContents.on('will-navigate', (event, target) => {
      let url;
      try { url = new URL(target); } catch { return; }
      if (origin && url.origin === origin) return;
      event.preventDefault();
      if (url.protocol === 'https:') void shell.openExternal(url.href).catch(() => {});
    });
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (url.startsWith('https://')) void shell.openExternal(url).catch(() => {});
      return { action: 'deny' };
    });
    void start();
  });
  app.on('window-all-closed', () => app.quit());
  app.on('before-quit', quit.guard);
}
