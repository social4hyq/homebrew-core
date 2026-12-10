'use strict';

const { app, BrowserWindow, dialog, ipcMain, shell, systemPreferences } = require('electron');

// Apply the OHOS system HTTP proxy to this application via the ArkTS bridge.
// connection.setAppHttpProxy() routes all WebEngine/socket traffic through the
// proxy, which Electron's own proxy APIs do not support on OHOS.
function applySystemProxy() {
  const emit = (line) => { try { console.warn('[system-proxy] ' + line); } catch {} };
  let applied = false;
  const tryApply = (n) => {
    if (applied || n <= 0) return;
    try {
      systemPreferences.callArkTSFunction('EtsBridge.ApplySystemProxy', 'void', []);
      applied = true;
      emit('applied');
    } catch (e) {
      // ArkTS bridge registers after UIAbility ready; Electron main starts earlier.
      setTimeout(() => tryApply(n - 1), 300);
    }
  };
  tryApply(20);
}

const { randomUUID } = require('node:crypto');
const fs = require('original-fs');
const path = require('node:path');
const pin = require('./vendor.json');

// The webapp picks its onboarding/auth flow from the browser UA. Without a
// macOS UA it sees "Linux" and breaks Google OAuth, so spoof a macOS Chrome UA
// (same fix as claude-cowork-linux #58).
if (app && typeof app.userAgentFallback === 'string') {
  const chromium = process.versions.chrome || '130.0.0.0';
  const electron = process.versions.electron || '40.0.0';
  app.userAgentFallback = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ' +
    'AppleWebKit/537.36 (KHTML, like Gecko) Claude/' + (app.getVersion ? app.getVersion() : '1.0.0') +
    ' Chrome/' + chromium + ' Electron/' + electron + ' Safari/537.36';
}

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
      width: 640, height: 420, title: 'Hybrora CC',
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
    let lastProgress = 0;
    function sendProgress(pct, stage) {
      const now = Date.now();
      if (pct !== null && pct < 100 && now - lastProgress < 200) return;
      lastProgress = now;
      if (!window.webContents.isDestroyed()) window.webContents.send('vendor-progress', { pct, stage });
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
    handle('vendor-restart', () => {
      if (importing) return;
      app.relaunch();
      app.exit(0);
    });
    handle('vendor-import', async () => {
      if (importing) return;
      importing = true;
      try {
        const selection = await dialog.showOpenDialog(window, {
          properties: ['openFile'], filters: [{ name: 'Debian 安装包', extensions: ['deb'] }],
        });
        if (selection.canceled) return;
        sendProgress(0, '准备导入');
        const host = require('./claude-host-config.cjs')(app, __dirname);
        fs.mkdirSync(root, { recursive: true, mode: 0o700 });
        const staged = fs.mkdtempSync(path.join(root, '.prepare-'));
        try {
          const output = path.join(staged, 'payload');
          await new Promise((resolve, reject) => {
            const child = require('node:child_process').spawn(
              path.join(host.brewPrefix, 'opt/python@3.15/bin/python3.15'),
              ['-B', path.join(__dirname, 'import-local.py'), selection.filePaths[0], output, path.join(__dirname, 'vendor.json')],
              { env: { ...process.env, PATH: host.path, TMPDIR: staged } },
            );
            let stdout = '';
            child.stdout.on('data', (chunk) => {
              stdout += String(chunk);
              let newline;
              while ((newline = stdout.indexOf('\n')) >= 0) {
                const line = stdout.slice(0, newline);
                stdout = stdout.slice(newline + 1);
                const match = /^PROGRESS (\d+|-) (.*)$/.exec(line.trim());
                if (match) sendProgress(match[1] === '-' ? null : Number(match[1]), match[2]);
              }
            });
            child.stderr.on('data', () => {});
            child.once('error', reject);
            child.once('close', (code) => code === 0 ? resolve() : reject(new Error('导入失败，请确认选择的是官方 Claude Desktop ARM64 安装包。')));
          });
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
          sendProgress(100, '导入完成');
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
app.whenReady().then(() => { applySystemProxy(); require('./claude-launch-bridge.cjs').startClaudeLaunchBridge(); });
