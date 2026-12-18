'use strict';

const { app, BrowserWindow, dialog, ipcMain, shell } = require('electron');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});
const raw = require('original-fs');
const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const { pipeline } = require('node:stream/promises');
const { Transform } = require('node:stream');
const { createGunzip } = require('node:zlib');
const pin = require('./vendor.json');

const root = path.join(app.getPath('userData'), 'desktop-components');
const archive = path.join(root, `${pin.sha256}.asar`);
const pending = path.join(root, 'desktop-start-pending');

if (raw.existsSync(archive) && !raw.existsSync(pending)) {
  raw.writeFileSync(pending, '', { mode: 0o600 });
  app.on('browser-window-created', (_event, window) => {
    window.once('ready-to-show', () => raw.rmSync(pending, { force: true }));
  });
  if (typeof app.setAsDefaultProtocolClient === 'function') {
    const register = app.setAsDefaultProtocolClient.bind(app);
    app.setAsDefaultProtocolClient = (scheme, ...args) => scheme === 'obsidian' && register(scheme, ...args);
  }
  require('./bootstrap.cjs');
} else {
  app.whenReady().then(() => {
    const window = new BrowserWindow({ width: 640, height: 420, title: 'Hybrora OBN', webPreferences: {
      preload: path.join(__dirname, 'import-preload.cjs'), sandbox: true, contextIsolation: true,
    } });
    let importing = false;
    function handle(channel, action) {
      ipcMain.handle(channel, async (event) => {
        if (event.sender !== window.webContents || event.senderFrame !== window.webContents.mainFrame) return {};
        try { return { result: await action() }; }
        catch (error) { return { error: error.message }; }
      });
    }
    let lastProgress = 0;
    function sendProgress(pct, stage) {
      const now = Date.now();
      if (pct !== null && pct < 100 && now - lastProgress < 200) return;
      lastProgress = now;
      if (!window.webContents.isDestroyed()) window.webContents.send('vendor-progress', { pct, stage });
    }
    handle('vendor-status', () => ({ version: pin.version, retry: raw.existsSync(archive) && raw.existsSync(pending) }));
    handle('vendor-download', () => shell.openExternal(pin.url));
    handle('vendor-retry', () => {
      if (importing) return;
      raw.rmSync(pending, { force: true });
      app.exit(0);
    });
    handle('vendor-restart', () => {
      if (importing) return;
      raw.rmSync(pending, { force: true });
      app.relaunch();
      app.exit(0);
    });
    handle('vendor-import', async () => {
      if (importing) return;
      importing = true;
      let staged;
      try {
        const choice = await dialog.showOpenDialog(window, {
          properties: ['openFile'], filters: [{ name: 'Obsidian 安装包', extensions: ['gz'] }],
        });
        if (choice.canceled) return;
        sendProgress(0, '准备导入');
        const selected = choice.filePaths[0];
        const { size } = raw.statSync(selected);
        raw.mkdirSync(root, { recursive: true, mode: 0o700 });
        staged = raw.mkdtempSync(path.join(root, '.import-'));
        const snapshot = path.join(staged, 'vendor.asar.gz');
        const candidate = path.join(staged, 'vendor.asar');
        const hash = createHash('sha256');
        let copied = 0;
        const input = raw.createReadStream(selected);
        const digest = new Transform({ transform(chunk, _encoding, done) {
          hash.update(chunk);
          copied += chunk.length;
          sendProgress(Math.min(49, Math.floor(copied / size * 49)), '复制安装包');
          done(null, chunk);
        } });
        await pipeline(input, digest, raw.createWriteStream(snapshot, { mode: 0o600 }));
        sendProgress(50, '校验安装包');
        if (hash.digest('hex') !== pin.sha256) throw new Error('安装包 SHA-256 校验失败。');
        let expanded = 0;
        const inflate = new Transform({ transform(chunk, _encoding, done) {
          expanded += chunk.length;
          sendProgress(50 + Math.min(49, Math.floor(expanded / size * 49)), '解压并适配');
          done(null, chunk);
        } });
        await pipeline(raw.createReadStream(snapshot), createGunzip(), inflate, raw.createWriteStream(candidate, { mode: 0o600 }));
        sendProgress(99, '完成适配');
        fs.accessSync(path.join(candidate, 'main.js'), fs.constants.R_OK);
        raw.renameSync(candidate, archive);
        raw.rmSync(pending, { force: true });
        sendProgress(100, '导入完成');
        return true;
      } finally {
        if (staged) raw.rmSync(staged, { recursive: true, force: true });
        importing = false;
      }
    });
    window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
    window.webContents.on('will-navigate', event => event.preventDefault());
    window.loadFile(path.join(__dirname, 'import.html'));
  });
  app.on('window-all-closed', () => app.exit(0));
}
