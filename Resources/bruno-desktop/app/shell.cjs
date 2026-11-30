'use strict';

const { app, BrowserWindow, dialog, ipcMain, shell } = require('electron');
const { execFile } = require('node:child_process');
const { randomUUID } = require('node:crypto');
const fs = require('original-fs');
const path = require('node:path');
const { promisify } = require('node:util');
const pin = require('./vendor.json');

const root = path.join(app.getPath('userData'), 'desktop-components');
const active = path.join(root, `${pin.sha256}.active`);
const pending = path.join(root, 'desktop-start-pending');
const selected = fs.existsSync(active) ? fs.readFileSync(active, 'utf8') : '';
const payload = /^[\da-f-]{36}$/.test(selected) ? path.join(root, selected) : null;
const imported = payload && fs.existsSync(path.join(payload, 'vendor.asar'));

if (imported && !fs.existsSync(pending)) {
  try {
    fs.writeFileSync(pending, '', { mode: 0o600 });
    app.on('browser-window-created', (_event, window) => {
      window.once('ready-to-show', () => fs.rmSync(pending, { force: true }));
    });
    Object.defineProperty(process, 'resourcesPath', { value: payload, configurable: true });
    require('./bruno-bootstrap.cjs');
  } catch (error) {
    app.whenReady().then(() => {
      dialog.showErrorBox('Bruno 启动失败', `${error.message}\n重新打开应用可重试。`);
      app.exit(1);
    });
  }
} else {
  app.whenReady().then(() => {
    const window = new BrowserWindow({
      width: 640, height: 360, title: 'Bruno',
      webPreferences: { preload: path.join(__dirname, 'import-preload.cjs'), sandbox: true, contextIsolation: true },
    });
    let importing = false;
    function handle(channel, action) {
      ipcMain.handle(channel, async (event) => {
        if (event.sender !== window.webContents || event.senderFrame !== window.webContents.mainFrame) return {};
        try { return { result: await action() }; }
        catch (error) { return { error: error.message }; }
      });
    }
    handle('vendor-status', () => ({
      version: pin.version, retry: imported && fs.existsSync(pending),
    }));
    handle('vendor-download', () => shell.openExternal(pin.url));
    handle('vendor-retry', () => {
      if (importing) return;
      fs.rmSync(pending, { force: true });
      setTimeout(() => app.exit(0), 300);
    });
    handle('vendor-import', async () => {
      if (importing) return;
      importing = true;
      try {
        const selection = await dialog.showOpenDialog(window, {
          properties: ['openFile'], filters: [{ name: 'Debian 安装包', extensions: ['deb'] }],
        });
        if (selection.canceled) return;
        const host = require('./host-config.json');
        fs.mkdirSync(root, { recursive: true, mode: 0o700 });
        const staged = fs.mkdtempSync(path.join(root, '.prepare-'));
        try {
          const output = path.join(staged, 'payload');
          await promisify(execFile)(host.pythonCli, [
            '-B', path.join(__dirname, 'import-local.py'), selection.filePaths[0], output, path.join(__dirname, 'vendor.json'),
          ], { env: { ...process.env, TMPDIR: staged } });
          const generation = randomUUID();
          const installed = path.join(root, generation);
          const pointer = path.join(staged, 'active');
          fs.writeFileSync(pointer, generation, { mode: 0o600 });
          fs.renameSync(output, installed);
          try { fs.renameSync(pointer, active); }
          catch (error) {
            fs.rmSync(installed, { recursive: true, force: true });
            throw error;
          }
          fs.rmSync(pending, { force: true });
          if (payload) fs.rmSync(payload, { recursive: true, force: true });
          // Switch to Bruno in place: the bootstrap reads vendor.asar from
          // resourcesPath when loaded, so point it at the imported generation
          // and load it now instead of making the user reopen the app. The
          // active pointer above is already swapped, so even if this fails the
          // next open boots straight into Bruno.
          app.removeAllListeners('window-all-closed');
          window.destroy();
          Object.defineProperty(process, 'resourcesPath', { value: installed, configurable: true });
          try {
            require('./bruno-bootstrap.cjs');
          } catch (error) {
            dialog.showErrorBox('Bruno 导入完成', `重启加载失败：${error.message}\n请重新打开 Bruno。`);
            app.exit(0);
          }
          return true;
        } finally {
          fs.rmSync(staged, { recursive: true, force: true });
        }
      } finally {
        importing = false;
      }
    });
    window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    window.webContents.on('will-navigate', event => event.preventDefault());
    window.loadFile(path.join(__dirname, 'import.html'));
  });
  app.on('window-all-closed', () => app.exit(0));
}
