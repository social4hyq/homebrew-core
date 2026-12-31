'use strict';

const electron = require('electron');
const { app, BrowserWindow, dialog, ipcMain, Menu, shell, systemPreferences } = electron;
const { registerWindowChrome } = require('./window-chrome-main.cjs');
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

const host = require('./claude-host-config.cjs')(app, __dirname);
const cliDir = host.cliDir || path.dirname(host.claude);
require('./claude-import.cjs').ensureCompatShim(cliDir, path.dirname(process.execPath)).catch(error => {
  console.warn('[claude-import] compat shim migration:', error.message);
});
let cliImported = fs.existsSync(host.claude);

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
    registerWindowChrome({ app, BrowserWindow, dialog, ipcMain, Menu, appName: 'Claude', mode: 'overlay' });
    const wcPreloadPath = path.join(__dirname, 'window-chrome-preload.cjs');
    const INLINE_CHROME_CSS =
      'html body #ohos-wc-bar { height: 40px !important; padding: 0 8px 0 10px !important; }\n';
    const attachedChromeSessions = new WeakSet();
    const OrigBrowserWindow = BrowserWindow;
    if (typeof OrigBrowserWindow === 'function') {
      const PatchedBrowserWindow = new Proxy(OrigBrowserWindow, {
        construct(target, args, newTarget) {
          const opts = args[0] && typeof args[0] === 'object' ? { ...args[0] } : {};
          opts.titleBarStyle = 'hidden';
          delete opts.frame;
          if (opts.autoHideMenuBar === undefined) opts.autoHideMenuBar = true;
          const win = Reflect.construct(target, [opts, ...args.slice(1)], newTarget);
          try {
            if (typeof win.setMenuBarVisibility === 'function') win.setMenuBarVisibility(false);
            const ses = win.webContents && win.webContents.session;
            if (ses && !attachedChromeSessions.has(ses) && typeof ses.setPreloads === 'function') {
              attachedChromeSessions.add(ses);
              const prev = typeof ses.getPreloads === 'function' ? ses.getPreloads() : [];
              if (!prev.includes(wcPreloadPath)) ses.setPreloads([...prev, wcPreloadPath]);
            }
            if (win.webContents && typeof win.webContents.on === 'function' && typeof win.webContents.insertCSS === 'function') {
              win.webContents.on('dom-ready', () => {
                try { win.webContents.insertCSS(INLINE_CHROME_CSS).catch(() => {}); } catch {}
              });
            }
          } catch {}
          return win;
        },
      });
      const Module = require('node:module');
      const origLoad = Module._load;
      const wrappedElectron = new Proxy(electron, {
        get(target, prop, receiver) {
          if (prop === 'BrowserWindow') return PatchedBrowserWindow;
          return Reflect.get(target, prop, receiver);
        },
      });
      Module._load = function (request, parent, isMain) {
        if (request === 'electron') return wrappedElectron;
        return origLoad.call(this, request, parent, isMain);
      };
    }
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
    registerWindowChrome({
      app, BrowserWindow, dialog, ipcMain, Menu,
      appName: 'Hybrora CC',
      getWindow: () => window,
    });
    const window = new BrowserWindow({
      width: 680, height: 560, title: 'Hybrora CC', titleBarStyle: 'hidden', autoHideMenuBar: true,
      webPreferences: { preload: path.join(__dirname, 'import-preload.cjs'), sandbox: true, contextIsolation: true },
    });
    window.setMenuBarVisibility(false);
    const ses = window.webContents && window.webContents.session;
    const wcPreloadPath = path.join(__dirname, 'window-chrome-preload.cjs');
    if (ses && typeof ses.setPreloads === 'function') {
      const prev = typeof ses.getPreloads === 'function' ? ses.getPreloads() : [];
      if (!prev.includes(wcPreloadPath)) ses.setPreloads([...prev, wcPreloadPath]);
    }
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
        fs.mkdirSync(root, { recursive: true, mode: 0o700 });
        const staged = fs.mkdtempSync(path.join(root, '.prepare-'));
        try {
          const output = path.join(staged, 'payload');
          await require('./claude-import.cjs').importDesktop(
            selection.filePaths[0], output, pin,
            { onProgress: (pct, stage) => sendProgress('vendor-progress', pct, stage) },
          );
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
        await require('./claude-import.cjs').importCli(
          selection.filePaths[0], cliDir,
          {
            toolsDir: path.dirname(process.execPath),
            onProgress: (pct, stage) => sendProgress('cli-progress', pct, stage),
          },
        );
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
