'use strict';
const electron = require('electron');
const { app, dialog } = electron;
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');
const tray = require('./tray.cjs');
const { createQuitConfirmation } = require('./quit-confirmation.cjs');
const { createShell, installLifecycle, loadService, probe, activeSessionCount } = require('./shell.cjs');

let config = {};
try { config = JSON.parse(fs.readFileSync(path.join(__dirname, 'config.json'), 'utf8')) ?? {}; }
catch (error) { console.error('OPENCODE_DESKTOP config unreadable: ' + String(error)); }
const host = config.host ?? {};
const configured = typeof host.home === 'string' && host.home.length > 0;
const canAutoStart = configured && typeof config.opencode === 'string' && config.opencode.length > 0;
let startError;
let startedService = false;
let shellWindow;
let trayReady = false;

function readService() {
  const stateDir = typeof host.xdgState === 'string' && host.xdgState || path.join(host.home, '.local', 'state');
  try {
    const state = JSON.parse(fs.readFileSync(path.join(stateDir, 'opencode', 'service.json'), 'utf8'));
    const url = new URL(state.url);
    if (url.protocol !== 'http:' || !['127.0.0.1', 'localhost'].includes(url.hostname)) return null;
    if (typeof state.password !== 'string' || !state.password) return null;
    return { origin: url.origin, authHeader: 'Basic ' + Buffer.from(`opencode:${state.password}`).toString('base64') };
  } catch { return null; }
}

function openLog(env) {
  const dir = path.join(host.home, '.cache', 'opencode-desktop');
  let logPath = path.join(dir, 'serve.log');
  try { fs.mkdirSync(dir, { recursive: true }); }
  catch (error) {
    console.error('OPENCODE_DESKTOP host log dir unavailable: ' + String(error));
    logPath = path.join(app.getPath('userData'), 'opencode-serve.log');
  }
  const fd = fs.openSync(logPath, 'a');
  try {
    fs.writeSync(fd, `\n[shell] ${new Date().toISOString()} ${config.opencode} service start ` +
      `HOME=${env.HOME} TMPDIR=${env.TMPDIR} XDG_CONFIG_HOME=${env.XDG_CONFIG_HOME ?? '<unset>'}\n`);
    return fd;
  } catch (error) { fs.closeSync(fd); throw error; }
}

function startService() {
  const tmpdir = typeof host.tmpdir === 'string' && host.tmpdir || process.env.TMPDIR || app.getPath('temp');
  const env = { ...process.env, HOME: host.home, TMPDIR: tmpdir };
  if (typeof host.path === 'string') env.PATH = host.path;
  // Empty values mean the host did not define them, so drop sandbox defaults.
  for (const [key, envKey] of [['xdgConfig', 'XDG_CONFIG_HOME'], ['xdgData', 'XDG_DATA_HOME'], ['xdgState', 'XDG_STATE_HOME']]) {
    if (typeof host[key] !== 'string') continue;
    if (host[key]) env[envKey] = host[key];
    else delete env[envKey];
  }
  let log = 'ignore';
  try { log = openLog(env); }
  catch (error) { console.error('OPENCODE_DESKTOP cannot open serve log: ' + String(error)); }
  const reportError = (error) => {
    startError = error;
    console.error('OPENCODE_DESKTOP spawn error: ' + String(error));
  };
  try {
    const child = spawn(config.opencode, ['service', 'start'], { env, cwd: host.home,
      stdio: ['ignore', log, log], detached: true });
    child.on('error', reportError);
    child.unref();
    startError = null;
  } catch (error) { reportError(error); }
  finally { if (log !== 'ignore') fs.closeSync(log); }
}

async function connect(win) {
  const waiting = (hash) => win.loadFile(path.join(__dirname, 'waiting.html'), { hash });
  if (!configured) return waiting('not-configured');
  let showingWaiting = false;
  let lastStart = 0;
  while (!win.isDestroyed()) {
    const service = readService();
    if (service && await probe(service.origin, service.authHeader, 2000, http).catch(() => null) === 200) {
      if (!win.isDestroyed()) await loadService(win, service);
      return;
    }
    if (canAutoStart && Date.now() - lastStart > 10000) {
      lastStart = Date.now();
      startedService = true;
      startService();
    }
    if (!showingWaiting) {
      showingWaiting = true;
      await waiting(startError ? 'spawn-failed' : 'waiting');
    }
    await delay(canAutoStart && !startError ? 500 : 3000);
  }
}

const quit = createQuitConfirmation({
  dialog, name: 'OpenCode', manualCommand: 'opencode-app serve',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  running: () => {
    const service = startedService ? readService() : null;
    return service ? activeSessionCount(service, http) : null;
  },
  // Bypass the ArkTS close-to-tray handler after explicit approval.
  quit: () => app.exit(0),
});
installLifecycle({ app, tray, quit, getWindow: () => shellWindow, isTrayActive: () => trayReady });

app.whenReady().then(() => {
  let connecting;
  const reconnect = () => {
    if (connecting || !shellWindow || shellWindow.isDestroyed()) return;
    connecting = connect(shellWindow)
      .catch((error) => console.error('OPENCODE_DESKTOP drive failed: ' + String(error)))
      .finally(() => { connecting = null; });
  };
  // Only warn about work on a service this shell started, since it ends with the shell.
  shellWindow = createShell({ app, BrowserWindow: electron.BrowserWindow, tray, quit,
    useTray: config.tray !== false, reconnect,
    onTrayReady: (ready) => { trayReady = ready; } });
  shellWindow.setWindowButtonVisibility(true);
  reconnect();
}).catch((error) => { console.error(error); app.exit(1); });
