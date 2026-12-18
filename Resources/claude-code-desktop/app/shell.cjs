'use strict';

const { app, BrowserWindow, dialog, ipcMain, shell, systemPreferences } = require('electron');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});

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
let desktopImported = Boolean(payload && fs.existsSync(path.join(payload, 'vendor.asar')));

function resolveHostConfig() {
  try {
    return require('./claude-host-config.cjs')(app, __dirname);
  } catch {
    return {
      home: app.getPath('userData'),
      brewPrefix: '/storage/Users/currentUser/.harmonybrew',
      claude: '',
      path: '/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin',
    };
  }
}

const initialHost = resolveHostConfig();
let cliImported = Boolean(
  typeof initialHost?.claude === 'string' &&
  initialHost.claude.length > 0 &&
  fs.existsSync(initialHost.claude)
);

const CLI_TARBALL_FALLBACK_URL =
  'https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64-musl/-/claude-code-linux-arm64-musl-2.1.341.tgz';
const CLI_NPM_LATEST_URL =
  'https://registry.npmjs.org/@anthropic-ai/claude-code-linux-arm64-musl/latest';

async function resolveCliDownloadUrl() {
  try {
    const response = await fetch(CLI_NPM_LATEST_URL, { signal: AbortSignal.timeout(4000) });
    if (response.ok) {
      const metadata = await response.json();
      if (typeof metadata?.dist?.tarball === 'string' && metadata.dist.tarball.startsWith('https://')) {
        return metadata.dist.tarball;
      }
    }
  } catch {}
  return CLI_TARBALL_FALLBACK_URL;
}

if (desktopImported && cliImported && !fs.existsSync(pending)) {
  try {
    fs.writeFileSync(pending, '', { mode: 0o600 });
    const officialIcon = path.join(payload, 'icon.png');
    app.on('browser-window-created', (_event, window) => {
      const applyOfficialChrome = () => {
        if (window.isDestroyed()) return;
        if (fs.existsSync(officialIcon) && typeof window.setIcon === 'function') {
          try { window.setIcon(officialIcon); } catch {}
        }
        try {
          const cur = window.getTitle();
          if (!cur || cur === 'Hybrora CC') window.setTitle('Claude');
        } catch {}
      };
      window.once('ready-to-show', () => {
        fs.rmSync(pending, { force: true });
        applyOfficialChrome();
      });
      window.once('show', () => {
        applyOfficialChrome();
        setTimeout(applyOfficialChrome, 200).unref();
      });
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
      width: 680, height: 560, title: 'Hybrora CC',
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
    function sendProgress(channel, pct, stage) {
      const now = Date.now();
      if (pct !== null && pct < 100 && now - lastProgress < 200) return;
      lastProgress = now;
      if (!window.webContents.isDestroyed()) window.webContents.send(channel, { pct, stage });
    }
    handle('vendor-status', () => ({
      version: pin.version,
      desktopImported,
      cliImported,
      retry: desktopImported && cliImported && fs.existsSync(pending),
    }));
    handle('vendor-download', () => shell.openExternal(pin.url));
    handle('cli-download', async () => shell.openExternal(await resolveCliDownloadUrl()));
    handle('vendor-retry', () => {
      if (importing) return;
      fs.rmSync(pending, { force: true });
      setTimeout(() => app.exit(0), 300);
    });
    handle('vendor-restart', () => {
      if (importing) return;
      fs.rmSync(pending, { force: true });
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
        sendProgress('vendor-progress', 0, '准备导入');
        const host = resolveHostConfig();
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
                if (match) sendProgress('vendor-progress', match[1] === '-' ? null : Number(match[1]), match[2]);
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
          desktopImported = true;
          sendProgress('vendor-progress', 100, '导入完成');
          return { desktopImported, cliImported };
        } finally {
          fs.rmSync(staged, { recursive: true, force: true });
        }
      } finally {
        importing = false;
      }
    });
    handle('cli-import', async () => {
      if (importing) return;
      importing = true;
      try {
        const selection = await dialog.showOpenDialog(window, {
          properties: ['openFile'],
        });
        if (selection.canceled) return;
        sendProgress('cli-progress', 0, '准备导入 CLI');
        const host = resolveHostConfig();
        const cliDir = path.join(host.home, '.local', 'share', 'claude-code-desktop', 'bin');
        await new Promise((resolve, reject) => {
          const child = require('node:child_process').spawn(
            path.join(host.brewPrefix, 'opt/python@3.15/bin/python3.15'),
            ['-B', path.join(__dirname, 'import-cli.py'), selection.filePaths[0], cliDir, host.brewPrefix],
            { env: { ...process.env, PATH: host.path } },
          );
          let stdout = '';
          let stderr = '';
          child.stdout.on('data', (chunk) => {
            stdout += String(chunk);
            let newline;
            while ((newline = stdout.indexOf('\n')) >= 0) {
              const line = stdout.slice(0, newline);
              stdout = stdout.slice(newline + 1);
              const match = /^PROGRESS (\d+|-) (.*)$/.exec(line.trim());
              if (match) sendProgress('cli-progress', match[1] === '-' ? null : Number(match[1]), match[2]);
            }
          });
          child.stderr.on('data', (chunk) => { stderr += String(chunk); });
          child.once('error', reject);
          child.once('close', (code) => {
            if (code === 0) return resolve();
            const msg = stderr.trim().split('\n').pop() || 'CLI 导入失败，请确认选择的是官方 Linux ARM64 Claude Code CLI。';
            reject(new Error(msg));
          });
        });
        cliImported = true;
        sendProgress('cli-progress', 100, 'CLI 导入完成');
        return { desktopImported, cliImported };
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
