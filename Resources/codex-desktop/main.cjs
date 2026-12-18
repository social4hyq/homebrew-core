const { app, BrowserWindow, dialog, ipcMain, shell } = require('electron');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});
const fs = require('node:fs');
const path = require('node:path');
const { importPackage, installedPayload } = require('./import.cjs');
const { probeCodex } = require('./probe.cjs');
const pins = require('./vendor.json');
const host = require('./host.json');

const root = app.getPath('userData');
const runtime = path.join(root, 'desktop-components');
const desktopPending = path.join(root, 'desktop-start-pending');
const recovering = fs.existsSync(desktopPending);
if (!recovering && fs.existsSync(path.join(runtime, 'active.json'))) {
  try {
    fs.writeFileSync(desktopPending, '', { mode: 0o600 });
    require('./desktop.cjs').launchDesktop({ root, runtime, pins, host, onWindowReady() {
      try { fs.rmSync(desktopPending, { force: true }); }
      catch (error) { console.error('[codex-import] desktop startup marker:', error.message); }
    } });
  } catch (error) {
    console.error('[codex-import] desktop startup:', error.stack);
    app.whenReady().then(() => {
      dialog.showErrorBox('Hybrora GPT 桌面组件启动失败', `${error.message}\n重新打开 Hybrora GPT 可查看或重新导入组件。`);
      app.exit(1);
    });
  }
} else {
  startImporter();
}

function startImporter() {
let window;
let importing = false;

async function checkImported() {
  const payload = await installedPayload(runtime, pins);
  if (!payload) return null;
  const asar = path.join(payload.directory, 'app/vendor.asar');
  const metadata = JSON.parse(fs.readFileSync(path.join(asar, 'package.json'), 'utf8'));
  fs.accessSync(path.join(asar, metadata.main), fs.constants.R_OK);
  return { version: payload.version, recovering: fs.existsSync(desktopPending) };
}

function handle(channel, action) {
  ipcMain.handle(channel, async (event) => {
    if (event.sender !== window?.webContents || event.senderFrame !== window.webContents.mainFrame) {
      return { error: '请求来自未知窗口。' };
    }
    try { return { result: await action() }; }
    catch (error) {
      console.error(`[codex-import] ${channel}: ${error.message}`);
      return { error: error.message };
    }
  });
}

handle('status', checkImported);
handle('download', () => shell.openExternal(pins[0].url));
let lastProgress = 0;
function sendProgress(pct, stage) {
  const now = Date.now();
  if (pct !== null && pct < 100 && now - lastProgress < 200) return;
  lastProgress = now;
  if (window && !window.webContents.isDestroyed()) window.webContents.send('progress', { pct, stage });
}
handle('import', async () => {
  if (importing) return null;
  importing = true;
  try {
    const result = await dialog.showOpenDialog(window, {
      title: '选择 Codex 官方桌面安装包', properties: ['openFile'],
      filters: [{ name: 'Debian 安装包', extensions: ['deb'] }],
    });
    if (result.canceled) return null;
    sendProgress(0, '准备导入');
    await importPackage(result.filePaths[0], runtime, pins, sendProgress);
    fs.rmSync(desktopPending, { force: true });
    return checkImported();
  } finally {
    importing = false;
  }
});
handle('restart', () => {
  if (importing) return false;
  fs.rmSync(desktopPending, { force: true });
  app.relaunch();
  app.exit(0);
  return true;
});
handle('probe', () => {
  const config = require('./runtime-paths.cjs')(root);
  return probeCodex(config.codexCli || host.codex, path.join(root, 'isolated-cli-probe'), config.path || host.path);
});
handle('launch', async () => {
  if (importing || !await checkImported()) throw new Error('请先完成桌面组件导入。');
  fs.rmSync(desktopPending, { force: true });
  setTimeout(() => app.exit(0), 300);
  return true;
});

app.whenReady().then(() => {
  window = new BrowserWindow({
    title: 'Hybrora GPT', width: 730, height: 620, minWidth: 580, minHeight: 470,
    backgroundColor: '#eef2ef', autoHideMenuBar: true,
    webPreferences: { preload: path.join(__dirname, 'preload.cjs'), sandbox: true, contextIsolation: true },
  });
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  window.webContents.on('will-navigate', event => event.preventDefault());
  window.loadFile(path.join(__dirname, 'index.html'));
});
app.on('window-all-closed', () => app.exit(0));
}
