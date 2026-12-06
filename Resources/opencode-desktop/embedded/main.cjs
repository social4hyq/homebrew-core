'use strict';
// Self-contained OpenCode desktop shell.
//
// The opencode CLI ships inside this HAP under libs/arm64-v8a/opencode.bin
// (declared in module.executableBinaryPaths) and is started on first launch;
// the CLI itself is never looked up on the host PATH or from a separately
// installed service. The runtime PATH includes the host Homebrew bin (with
// HOMEBREW_PREFIX set) for the agent's own tool calls.
// Executables are installed under <bundleCodeDir>/libs/<abi>/, next to the
// Electron engine binary, so the engine's own directory is the libs dir.
const { app, BrowserWindow, dialog } = require('electron');
const http = require('node:http');
const path = require('node:path');
const tray = require('./tray.cjs');
const { startBackend } = require('./backend.cjs');

const binary = path.join(path.dirname(process.execPath), 'opencode.bin');
const useTray = process.env.OPENCODE_DESKTOP_NO_TRAY !== '1';

let backend = null;
let backendOrigin = null;
let backendAuthorization = null;
let win = null;
let trayReady = false;
let confirming = false;

function probe(origin, authorization) {
  return new Promise((resolve, reject) => {
    const req = http.get(`${origin}/api/config`, {
      headers: authorization ? { Authorization: authorization } : {},
      timeout: 5000, agent: false,
    }, (res) => { res.resume(); resolve(res.statusCode); });
    req.on('timeout', () => req.destroy(new Error('backend probe timed out')));
    req.on('error', reject);
  });
}

function activeSessionCount() {
  return new Promise((resolve) => {
    if (!backendOrigin || !backendAuthorization) return resolve(null);
    const req = http.get({
      host: '127.0.0.1', port: Number(new URL(backendOrigin).port),
      path: '/api/session/active', headers: { Authorization: backendAuthorization },
      timeout: 2000, agent: false,
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { body += chunk; });
      res.on('end', () => {
        try {
          if (res.statusCode !== 200) return resolve(null);
          const data = JSON.parse(body).data;
          if (Array.isArray(data)) return resolve(data.length);
          if (data && typeof data === 'object') return resolve(Object.keys(data).length);
          resolve(null);
        } catch (error) {
          resolve(null);
        }
      });
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
  });
}

async function showError(error) {
  const text = String((error && error.message) || error);
  console.error('OPENCODE_DESKTOP_START_FAILED ' + text);
  if (!win || win.isDestroyed()) return;
  await win.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(
    `<meta charset="utf-8"><title>OpenCode</title><h2>OpenCode 启动失败</h2><p>${text}</p>`));
}

// Starts the bundled CLI once and loads its web UI. `origin` changes on every
// launch (the server picks a free loopback port), so auth is installed per
// window load rather than once for a fixed address.
async function load() {
  if (!backend) {
    backend = startBackend(binary, path.join(app.getPath('userData'), 'embedded-opencode'));
    backend.child.once('exit', () => { backend = null; backendOrigin = null; backendAuthorization = null; });
  }
  const ready = await backend.ready;
  backendOrigin = ready.origin;
  backendAuthorization = ready.authorization;
  const [anonymous, authenticated] = await Promise.all([
    probe(ready.origin), probe(ready.origin, ready.authorization),
  ]);
  if (anonymous !== 401 || authenticated !== 200) {
    throw new Error(`backend probe: anonymous=${anonymous}, authenticated=${authenticated}`);
  }
  win.webContents.on('will-navigate', (event, url) => {
    if (new URL(url).origin !== ready.origin) event.preventDefault();
  });
  win.webContents.session.webRequest.onBeforeSendHeaders({ urls: [ready.origin + '/*'] }, (details, callback) => {
    details.requestHeaders.Authorization = backendAuthorization;
    callback({ requestHeaders: details.requestHeaders });
  });
  await win.loadURL(ready.origin + '/');
}

function stopBackend() {
  if (backend) backend.stop();
  backend = null;
  backendOrigin = null;
  backendAuthorization = null;
}

async function confirmQuit() {
  // A second click while the question is open means "quit anyway"; it also
  // keeps the menu from getting stuck if the dialog never shows.
  if (confirming) {
    app.exit(0);
    return;
  }
  confirming = true;
  try {
    const active = await activeSessionCount();
    if (active && active > 0) {
      let proceed = true;
      try {
        tray.showWindow();
        const parent = win && !win.isDestroyed() ? win : undefined;
        const { response } = await dialog.showMessageBox(parent, {
          type: 'warning',
          title: '退出 OpenCode',
          message: `有 ${active} 个任务正在运行`,
          detail: '退出应用会同时结束内置的 OpenCode 服务，运行中的任务会被中断。',
          buttons: ['取消', '仍然退出'], defaultId: 0, cancelId: 0,
        });
        proceed = response === 1;
      } catch (error) {
        console.error('OPENCODE_DESKTOP quit dialog failed: ' + String(error));
      }
      if (!proceed) return;
    }
    app.exit(0);
  } finally {
    confirming = false;
  }
}

app.whenReady().then(async () => {
  // The status bar item has to exist before the first window: electron-ohos
  // attaches every BrowserWindow UIAbility to it, and hideAbility() only keeps
  // the process alive while the item exists.
  if (useTray) {
    try {
      tray.create({
        tooltip: 'OpenCode',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        quitLabel: '退出应用',
        onQuitRequest: confirmQuit,
      });
      trayReady = true;
    } catch (error) {
      console.error('OPENCODE_DESKTOP tray unavailable: ' + String(error));
    }
  }

  win = new BrowserWindow({
    backgroundColor: '#11141b',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false },
  });
  win.webContents.on('render-process-gone', (_event, details) => {
    console.error('OPENCODE_DESKTOP_RENDER_EXIT ' + JSON.stringify(details));
  });
  if (trayReady) tray.attach(win);
  try {
    await load();
  } catch (error) {
    stopBackend();
    await showError(error);
  }
}).catch((error) => {
  console.error('OPENCODE_DESKTOP_FAILED ' + String((error && error.message) || error));
  app.exit(1);
});

app.on('before-quit', (event) => {
  // A system-level close request reaches Electron as before-quit; with a tray
  // item, hide instead of exiting (the tray quit calls app.exit directly).
  if (trayReady && !tray.isQuitting()) {
    event.preventDefault();
    if (win && !win.isDestroyed()) win.hide();
    return;
  }
  stopBackend();
});

app.on('window-all-closed', () => {
  if (trayReady) return;
  app.quit();
});
