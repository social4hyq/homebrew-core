'use strict';
const http = require('node:http');

function probe(origin, authHeader, timeout, client = http) {
  return new Promise((resolve, reject) => {
    const req = client.get(`${origin}/api/config`, {
      headers: authHeader ? { Authorization: authHeader } : {},
      signal: AbortSignal.timeout(timeout), agent: false,
    }, (res) => { res.resume(); resolve(res.statusCode); });
    req.on('error', reject);
  });
}

function activeSessionCount(service, client = http) {
  const origin = service.origin || `http://${service.hostname}:${service.port}`;
  return new Promise((resolve) => {
    const req = client.get(`${origin}/api/session/active`, {
      headers: { Authorization: service.authHeader }, signal: AbortSignal.timeout(2000), agent: false,
    }, (res) => {
      let body = '';
      res.setEncoding('utf8');
      res.on('error', () => resolve(null));
      res.on('data', (chunk) => { body += chunk; });
      res.on('end', () => {
        try {
          if (res.statusCode !== 200) return resolve(null);
          const { data } = JSON.parse(body);
          if (Array.isArray(data)) return resolve(data.length);
          resolve(data && typeof data === 'object' ? Object.keys(data).length : null);
        } catch { resolve(null); }
      });
    });
    req.on('timeout', () => { req.destroy(); resolve(null); });
    req.on('error', () => resolve(null));
  });
}

function installLifecycle({ app, tray, quit, getWindow, isTrayActive }) {
  app.on('before-quit', (event) => {
    if (isTrayActive() && !tray.isQuitting()) {
      event.preventDefault();
      const win = getWindow();
      if (win && !win.isDestroyed()) win.hide();
      return;
    }
    quit.guard(event);
  });
  app.on('window-all-closed', () => { if (!isTrayActive()) app.quit(); });
}

function createShell({ app, BrowserWindow, tray, quit, useTray = true, reconnect, onWindow, onTrayReady }) {
  let trayReady = false;
  if (useTray && process.env.OPENCODE_DESKTOP_NO_TRAY !== '1') {
    try {
      tray.create({ tooltip: 'OpenCode', restartLabel: '重新连接后端', onRestartBackend: reconnect,
        onQuitRequest: () => void quit.confirmQuit() });
      trayReady = true;
    } catch (error) { console.error('OPENCODE_DESKTOP tray unavailable: ' + String(error)); }
  }
  const win = new BrowserWindow({
    backgroundColor: '#11141b', width: 1280, height: 800, autoHideMenuBar: true,
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false },
  });
  win.webContents.on('render-process-gone', (_event, details) => {
    console.error('OPENCODE_DESKTOP_RENDER_EXIT ' + JSON.stringify(details));
  });
  if (trayReady) tray.attach(win);
  else win.on('close', quit.guard);
  onWindow?.(win);
  onTrayReady?.(trayReady);
  return win;
}

function loadService(win, { origin, authHeader }) {
  // Replace the listener on reconnect, including a password change on the same port.
  win.webContents.session.webRequest.onBeforeSendHeaders({ urls: [origin + '/*'] }, (details, callback) => {
    if (new URL(details.url).origin === origin) details.requestHeaders.Authorization = authHeader;
    callback({ requestHeaders: details.requestHeaders });
  });
  return win.loadURL(origin + '/');
}

module.exports = { createShell, installLifecycle, loadService, probe, activeSessionCount };
