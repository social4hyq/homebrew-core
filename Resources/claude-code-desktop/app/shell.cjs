'use strict';

const { app, BrowserWindow, dialog, ipcMain, shell, systemPreferences } = require('electron');
const { execFile } = require('node:child_process');

// Probe: read the OS HTTP proxy via the ArkTS bridge and persist the raw result
// where a host shell can read it. Diagnostic only — no behaviour change.
function probeSystemProxy() {
  let hostHome = '';
  try { hostHome = JSON.parse(fs.readFileSync(path.join(__dirname, 'claude-host-config.json'), 'utf8')).home || ''; } catch {}
  const out = path.join(app.getPath('userData'), 'system-proxy-probe.txt');
  const write = (line) => {
    try { fs.appendFileSync(out, line + '\n', { mode: 0o600 }); } catch {}
    if (hostHome) {
      try { fs.appendFileSync(path.join(hostHome, '.harmonybrew', 'system-proxy-probe.txt'), line + '\n', { mode: 0o644 }); } catch {}
    }
  };
  write('probe:started');
  try {
    systemPreferences.callArkTSFunction('EtsBridge.ProbeSystemProxy', 'void', []);
    const poll = (n) => {
      try {
        const r = systemPreferences.callArkTSFunction('EtsBridge.GetSystemProxyProbeResult', 'string', []);
        const value = r && r.value;
        if (value === 'pending' && n > 0) { setTimeout(() => poll(n - 1), 200); return; }
        write('probe:result=' + String(value));
      } catch (e) {
        write('probe:error=' + (e && e.message ? e.message : String(e)));
      }
    };
    setTimeout(() => poll(25), 300);
  } catch (e) {
    write('probe:throw=' + (e && e.message ? e.message : String(e)));
  }
}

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
    require('./claude-bootstrap.cjs');
  } catch (error) {
    app.whenReady().then(() => {
      dialog.showErrorBox('Claude Desktop 启动失败', `${error.message}\n重新打开应用可重试。`);
      app.exit(1);
    });
  }
} else {
  app.whenReady().then(() => {
    const window = new BrowserWindow({
      width: 640, height: 360, title: 'Claude Code',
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
        const host = require('./claude-host-config.json');
        fs.mkdirSync(root, { recursive: true, mode: 0o700 });
        const staged = fs.mkdtempSync(path.join(root, '.prepare-'));
        try {
          const output = path.join(staged, 'payload');
          await promisify(execFile)(path.join(host.brewPrefix, 'opt/python@3.15/bin/python3.15'), [
            '-B', path.join(__dirname, 'import-local.py'), selection.filePaths[0], output, path.join(__dirname, 'vendor.json'),
          ], { env: { ...process.env, PATH: host.path, TMPDIR: staged } });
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
          setTimeout(() => app.exit(0), 600);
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

// Run the proxy probe in both import and vendor modes, independent of branching.
app.whenReady().then(() => probeSystemProxy());
