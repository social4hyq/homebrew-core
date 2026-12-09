'use strict';

const fs = require('node:fs');
const { app, BrowserWindow, dialog } = require('electron');
const path = require('node:path');
const { createBackendController } = require('./backend.cjs');
const { attachWindowTray } = require('./window-tray.cjs');

let backendController;
let mainWindow;
const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'T3 Code', manualCommand: 't3 serve',
  getWindow: () => mainWindow,
  running: () => backendController?.ownsRunningServer(),
  quit: () => app.quit(),
});

function readHostConfig() {
  try {
    return JSON.parse(fs.readFileSync(path.join(__dirname, 'host-config.json'), 'utf8'));
  } catch {
    return null;
  }
}

async function setStatus(window, text, isError = false) {
  if (window.isDestroyed()) return;
  const message = JSON.stringify(text);
  await window.webContents.executeJavaScript(
    `(() => { const node = document.getElementById('message'); if (node) { node.textContent = ${message}; node.dataset.error = '${isError}'; } })()`,
  );
}

app.whenReady().then(() => {
  const window = new BrowserWindow({
    backgroundColor: '#11141b',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: {
      contextIsolation: true,
      sandbox: true,
      nodeIntegration: false,
    },
  });
  mainWindow = window;
  const hostConfig = readHostConfig();
  if (hostConfig) backendController = createBackendController(hostConfig);

  window.setWindowButtonVisibility(true);
  const hasTray = attachWindowTray(window, 'T3 Code', () => void quit.confirmQuit());
  if (!hasTray) window.on('close', quit.guard);
  window.webContents.once('did-finish-load', async () => {
    if (!backendController) return;
    let phase = 'pair-or-start';
    try {
      await setStatus(window, '正在检测本机 T3 服务并准备连接…');
      const result = await backendController.connect();
      if (window.isDestroyed()) return;
      phase = 'open-server-page';
      await window.loadURL(result.pairingUrl);
    } catch (error) {
      const code = typeof error?.code === 'string' && /^[A-Z0-9_]{1,64}$/.test(error.code)
        ? error.code
        : 'UNKNOWN';
      console.error(`T3_CODE_DESKTOP auto-connect failed at ${phase} (${code})`);
      const message = phase === 'pair-or-start'
        ? `自动发现或启动 T3 服务失败（诊断码：${code}）。请检查 t3-code-cli 和弱沙箱 ACL，或手动粘贴 Pairing URL。`
        : `已完成配对，但无法打开 T3 服务页面（诊断码：${code}）。请检查本机回环连接，或手动粘贴 Pairing URL。`;
      if (phase === 'open-server-page') {
        await window.loadFile(path.join(__dirname, 'waiting.html')).catch(() => {});
      }
      await setStatus(window, message, true).catch(() => {});
    }
  });
  window.loadFile(path.join(__dirname, 'waiting.html'));
}).catch((error) => {
  console.error('T3_CODE_DESKTOP startup failed: ' + String(error));
  app.exit(1);
});

app.on('before-quit', (event) => {
  if (event.defaultPrevented || quit.guard(event)) return;
  if (backendController) backendController.stopOwnedServer();
});
app.on('window-all-closed', () => app.quit());
