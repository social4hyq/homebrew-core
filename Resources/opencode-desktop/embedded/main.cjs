'use strict';
const electron = require('electron');
const { app, dialog } = electron;
const path = require('node:path');
const tray = require('./tray.cjs');
const { createQuitConfirmation } = require('./quit-confirmation.cjs');
const { createShell, installLifecycle, loadService, probe, activeSessionCount } = require('./shell.cjs');
const { startBackend } = require('./backend.cjs');

// The packaged executable is installed alongside the Electron engine.
const binary = path.join(path.dirname(process.execPath), 'opencode.bin');
let backend;
let service;
let shellWindow;
let trayReady = false;
let closing;

const quit = createQuitConfirmation({
  dialog, name: 'OpenCode',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  running: () => service ? activeSessionCount(service) : null,
  quit: () => { closing ??= Promise.resolve().then(() => backend?.stop()).finally(() => app.exit(0)); },
});
installLifecycle({ app, tray, quit, getWindow: () => shellWindow, isTrayActive: () => trayReady });

app.whenReady().then(async () => {
  shellWindow = createShell({ app, BrowserWindow: electron.BrowserWindow, tray, quit,
    onTrayReady: (ready) => { trayReady = ready; } });

  async function load() {
    backend = startBackend(binary, path.join(app.getPath('userData'), 'embedded-opencode'));
    backend.child.once('exit', () => { service = null; });
    const ready = await backend.ready;
    const [anonymous, authenticated] = await Promise.all([
      probe(ready.origin, null, 5000), probe(ready.origin, ready.authHeader, 5000),
    ]);
    if (anonymous !== 401 || authenticated !== 200) {
      throw new Error(`backend probe: anonymous=${anonymous}, authenticated=${authenticated}`);
    }
    if (shellWindow.isDestroyed()) return;
    shellWindow.webContents.on('will-navigate', (event, url) => {
      if (new URL(url).origin !== ready.origin) event.preventDefault();
    });
    service = ready;
    await loadService(shellWindow, ready);
  }

  try { await load(); }
  catch (error) {
    await backend?.stop();
    service = null;
    const text = String(error.message || error);
    console.error('OPENCODE_DESKTOP_START_FAILED ' + text);
    if (!shellWindow.isDestroyed()) await shellWindow.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(
      `<meta charset="utf-8"><title>OpenCode</title><h2>OpenCode 启动失败</h2><p>${text}</p>`));
  }
}).catch((error) => { console.error('OPENCODE_DESKTOP_FAILED ' + String(error)); app.exit(1); });
