'use strict';

const { app, BrowserWindow, dialog, ipcMain, Menu, session } = require('electron');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const { inspectQuitWork } = require('./active-tasks.cjs');
const { isServerUrl, createUrlCollector } = require('./startup.cjs');
const { normalizeProxySettings, toElectronProxyConfig } = require('./proxy.cjs');
const tray = require('./tray.cjs');
const { registerWindowChrome } = require('./window-chrome-main.cjs');

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}

const userData = () => app.getPath('userData');

function embeddedRuntime() {
  const libs = path.dirname(process.execPath);
  const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
  const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
    || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
    || hostPrefixes[hostPrefixes.length - 1];
  const hostBin = path.join(hostPrefix, 'bin');
  const runtimePath = path.join(libs, 'node.bin');
  const cliPath = path.join(__dirname, 'dsh', 'node_modules', '@deepseek-ai', 'dsh', 'lib', 'bin.js');
  const dirs = {
    HOME: path.join(userData(), 'home'),
    TMPDIR: path.join(userData(), 'tmp'),
    XDG_CONFIG_HOME: path.join(userData(), 'config'),
    XDG_DATA_HOME: path.join(userData(), 'data'),
    XDG_STATE_HOME: path.join(userData(), 'state'),
    XDG_CACHE_HOME: path.join(userData(), 'cache'),
  };
  for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });

  // Expose the signed bash.bin and rg.bin executables under their CLI names.
  const binDir = path.join(userData(), 'bin');
  fs.mkdirSync(binDir, { recursive: true });
  for (const name of ['bash', 'rg']) {
    const link = path.join(binDir, name);
    const target = path.join(libs, name + '.bin');
    try {
      fs.rmSync(link, { force: true });
      fs.symlinkSync(target, link);
    } catch (error) {
      console.error(`DSH_DESKTOP cannot link bundled ${name}: ` + String(error));
      try {
        fs.rmSync(link, { force: true });
        fs.copyFileSync(target, link);
        fs.chmodSync(link, 0o755);
      } catch (copyError) {
        console.error(`DSH_DESKTOP cannot copy bundled ${name}: ` + String(copyError));
      }
    }
  }

  // The terminal plugin's built-in bash path belongs to the build host.
  const dshHome = path.join(dirs.HOME, '.dsh');
  const dshPatchFile = path.join(dshHome, 'cordis.patch.yml');
  const dshPatch = [
    '# Managed by the DeepSeek Harness app: use the bundled bash, not Homebrew.',
    '- id: terminal-bash',
    '  config:',
    '    timeoutMs: 300000',
    `    shellPath: ${JSON.stringify(path.join(libs, 'bash.bin'))}`,
    '',
  ].join('\n');
  try {
    fs.mkdirSync(dshHome, { recursive: true });
    let existing = '';
    try { existing = fs.readFileSync(dshPatchFile, 'utf8'); } catch {}
    if (existing !== dshPatch) fs.writeFileSync(dshPatchFile, dshPatch, { mode: 0o600 });
  } catch (error) {
    console.error('DSH_DESKTOP cannot write dsh patch: ' + String(error));
  }

  const env = {
    ...hostSpawnEnv(process.env, { bundleLibraryDirs: [libs] }), ...dirs,
    PATH: [binDir, libs, hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
    HOMEBREW_PREFIX: hostPrefix,
    LD_LIBRARY_PATH: libs,
    PWD: dirs.HOME,
    NODE_COMPILE_CACHE: path.join(userData(), 'node-compile-cache'),
    OPENSSL_armcap: '0',
    NODE_OPTIONS: '--jitless',
  };
  return { binary: runtimePath, cliPath, home: dirs.HOME, env };
}

let config = { port: 0 };
try {
  Object.assign(config, JSON.parse(fs.readFileSync(path.join(__dirname, 'config.json'), 'utf8')));
} catch (error) {
  console.error('DSH_DESKTOP config unreadable: ' + String(error));
}

const embedded = config.embedded === true;
const runtime = embedded ? embeddedRuntime() : null;
const port = embedded ? 0 : config.port;
const configured = embedded ? fs.existsSync(runtime.binary) && fs.existsSync(runtime.cliPath)
  : Number.isInteger(port) && port > 0;
const canAutoStart = configured && (embedded || (typeof config.dsh === 'string' && config.dsh.length > 0));
const host = config.host && typeof config.host === 'object' ? config.host : {};
const hostHome = typeof host.home === 'string' && host.home ? host.home : undefined;
const urlFile = embedded ? path.join(userData(), 'web.url') : hostHome
  ? path.join(hostHome, '.config', 'deepseek-harness-desktop', 'web.url') : null;

let serveChild = null;
let serveSpawnError = '';
let serverUrl = '';
let ignoreSavedUrl = false;
// DSH_DESKTOP_NO_TRAY=1 (or "tray": false in config.json) restores the old
// behaviour: closing the window quits the shell.
const useTray = process.env.DSH_DESKTOP_NO_TRAY !== '1' && config.tray !== false;
let trayReady = false;
let shellWindow = null;
let driving = false;
let settingsWindow = null;

function validServerUrl(value) {
  return isServerUrl(value, port);
}

function readServerUrl() {
  if (validServerUrl(serverUrl)) return serverUrl;
  if (!urlFile || ignoreSavedUrl) return '';
  try {
    const value = fs.readFileSync(urlFile, 'utf8').trim();
    if (validServerUrl(value)) return value;
  } catch {}
  return '';
}

function serverUp(url, timeoutMs) {
  return new Promise((resolve) => {
    if (!validServerUrl(url)) return resolve(false);
    const req = http.get(url, { timeout: timeoutMs, agent: false }, (res) => {
      res.resume();
      resolve(res.statusCode === 200 || res.statusCode === 303);
    });
    req.on('timeout', () => { req.destroy(); resolve(false); });
    req.on('error', () => resolve(false));
  });
}

function serveLogPath() {
  if (hostHome) {
    try {
      const dir = path.join(hostHome, '.cache', 'deepseek-harness-desktop');
      fs.mkdirSync(dir, { recursive: true });
      return path.join(dir, 'serve.log');
    } catch (error) {
      console.error('DSH_DESKTOP host log dir unavailable: ' + String(error));
    }
  }
  return path.join(userData(), 'dsh-web.log');
}

function rememberServerUrl(value) {
  serverUrl = value;
  if (!urlFile) return;
  try {
    fs.mkdirSync(path.dirname(urlFile), { recursive: true, mode: 0o700 });
    fs.writeFileSync(urlFile, value + '\n', { mode: 0o600 });
  } catch (error) {
    console.error('DSH_DESKTOP cannot save web URL: ' + String(error));
  }
}

function hostEnv() {
  const env = hostSpawnEnv(Object.assign({}, process.env), { bundleLibraryDirs: [path.dirname(process.execPath)] });
  if (typeof host.home === 'string') env.HOME = host.home;
  if (typeof host.path === 'string') env.PATH = host.path;
  for (const [key, envKey] of [['xdgConfig', 'XDG_CONFIG_HOME'], ['xdgData', 'XDG_DATA_HOME'], ['xdgState', 'XDG_STATE_HOME']]) {
    if (typeof host[key] !== 'string') continue;
    if (host[key]) env[envKey] = host[key];
    else delete env[envKey];
  }
  env.TMPDIR = app.getPath('temp');
  if (!env.NODE_COMPILE_CACHE && !env.NODE_DISABLE_COMPILE_CACHE) {
    env.NODE_COMPILE_CACHE = path.join(userData(), 'node-compile-cache');
  }
  return env;
}

function spawnServer() {
  if (!canAutoStart || serveChild) return;
  serveSpawnError = '';
  const env = embedded ? { ...runtime.env } : hostEnv();
  if (embedded) delete env.ELECTRON_RUN_AS_NODE;
  const binary = embedded ? runtime.binary : config.dsh;
  const args = ['web', '--host', '127.0.0.1', '--no-open', '--port', String(port)];
  if (embedded) args.unshift('--jitless', '--expose-internals', runtime.cliPath);
  let logFd;
  const logPath = serveLogPath();
  try {
    logFd = fs.openSync(logPath, 'a', 0o600);
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${binary} web ` +
      `HOME=${env.HOME} TMPDIR=${env.TMPDIR}\n`);
  } catch (error) {
    console.error('DSH_DESKTOP cannot open serve log: ' + String(error));
  }

  let child;
  try {
    child = spawn(binary, args, {
      env,
      cwd: embedded ? runtime.home : hostHome,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    if (logFd !== undefined) { fs.closeSync(logFd); logFd = undefined; }
    serveSpawnError = String(error);
    console.error('DSH_DESKTOP spawn failed: ' + serveSpawnError);
    return;
  }

  serveChild = child;
  for (const stream of [child.stdout, child.stderr]) {
    const collect = createUrlCollector(port, rememberServerUrl);
    stream.on('data', (chunk) => {
      if (logFd !== undefined) fs.writeSync(logFd, chunk);
      if (serveChild === child) collect(chunk);
    });
  }
  child.on('error', (error) => {
    if (serveChild !== child) return;
    serveSpawnError = String(error);
    console.error('DSH_DESKTOP spawn error: ' + serveSpawnError);
  });
  child.once('close', () => {
    if (logFd !== undefined) fs.closeSync(logFd);
    if (serveChild !== child) return;
    serveChild = null;
    serverUrl = '';
  });
}

function stopServer() {
  if (!serveChild) return;
  try { serveChild.kill(); } catch (error) { console.error('DSH_DESKTOP kill failed: ' + String(error)); }
  serveChild = null;
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'DeepSeek Harness', manualCommand: embedded ? undefined : 'dsh web',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  running: () => inspectQuitWork({ serverUrl: readServerUrl(), timeoutMs: 2500 }),
  quit: () => { stopServer(); app.exit(0); },
});

async function drive(win) {
  if (!configured) {
    await win.loadFile(path.join(__dirname, 'waiting.html'), { hash: 'not-configured' });
    return;
  }

  let shown;
  let lastSpawnAttempt = 0;
  for (;;) {
    if (win.isDestroyed()) return;
    const url = readServerUrl();
    if (await serverUp(url, 500) && url === readServerUrl()) {
      await win.loadURL(url);
      return;
    }
    if (canAutoStart && !serveChild && Date.now() - lastSpawnAttempt > 10000) {
      lastSpawnAttempt = Date.now();
      spawnServer();
    }
    const state = serveSpawnError ? 'spawn-failed' : 'waiting';
    if (shown !== state) {
      shown = state;
      await win.loadFile(path.join(__dirname, 'waiting.html'), { hash: state });
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

// Only one drive loop at a time: the tray's restart action re-enters it.
function startDrive() {
  if (driving || !shellWindow || shellWindow.isDestroyed()) return;
  driving = true;
  drive(shellWindow)
    .catch((error) => console.error('DSH_DESKTOP drive failed: ' + String(error)))
    .finally(() => { driving = false; });
}

function readProxySettings() {
  try { return normalizeProxySettings(JSON.parse(fs.readFileSync(path.join(userData(), 'network.json'), 'utf8'))); }
  catch { return { mode: 'system', url: '' }; }
}

function applyProxySettings(settings = readProxySettings()) {
  return session.defaultSession.setProxy(toElectronProxyConfig(settings));
}

function openNetworkSettings() {
  if (settingsWindow && !settingsWindow.isDestroyed()) { settingsWindow.focus(); return; }
  const html = `<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"><title>网络代理</title><style>body{font:15px sans-serif;padding:24px;background:#11141b;color:#eee}label{display:block;margin:12px 0}input{width:100%;padding:9px;box-sizing:border-box}button{padding:9px 20px}</style><h2>网络代理</h2><label><input type="radio" name="mode" value="direct"> 直接连接</label><label><input type="radio" name="mode" value="system"> 跟随系统</label><label><input type="radio" name="mode" value="manual"> 手动配置</label><input id="url" placeholder="http://127.0.0.1:7890"><p><button id="save">保存并应用</button></p><script>window.proxySettings.read().then(v=>{document.querySelector('[value="'+v.mode+'"]').checked=true;document.querySelector('#url').value=v.url||''});document.querySelector('#save').onclick=()=>window.proxySettings.save({mode:document.querySelector('[name=mode]:checked').value,url:document.querySelector('#url').value}).then(()=>window.close()).catch(e=>alert(e.message))</script>`;
  settingsWindow = new BrowserWindow({ width: 420, height: 390, autoHideMenuBar: true, webPreferences: { preload: path.join(__dirname, 'proxy-preload.cjs'), contextIsolation: true, sandbox: true, nodeIntegration: false } });
  settingsWindow.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  settingsWindow.webContents.on('will-navigate', (event) => event.preventDefault());
  settingsWindow.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
  settingsWindow.on('closed', () => { settingsWindow = null; });
}

function requireSettingsSender(event) {
  if (!settingsWindow || event.sender !== settingsWindow.webContents ||
      event.senderFrame !== settingsWindow.webContents.mainFrame) throw new Error('Invalid settings sender');
}

ipcMain.handle('proxy:read', (event) => {
  requireSettingsSender(event);
  return readProxySettings();
});
ipcMain.handle('proxy:save', async (event, value) => {
  requireSettingsSender(event);
  const settings = normalizeProxySettings(value);
  const file = path.join(userData(), 'network.json');
  fs.writeFileSync(file, JSON.stringify(settings), { mode: 0o600 });
  await applyProxySettings(settings);
});

app.whenReady().then(async () => {
  await applyProxySettings();
  // electron-ohos requires the status bar item before the first BrowserWindow.
  if (useTray) {
    try {
      tray.create({
        tooltip: 'DeepSeek Harness',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        onRestartBackend: () => {
          stopServer();
          serverUrl = '';
          ignoreSavedUrl = true;
          startDrive();
        },
        onNetworkSettings: () => openNetworkSettings(),
        onQuitRequest: () => void quit.confirmQuit(),
      });
      trayReady = true;
    } catch (error) {
      console.error('DSH_DESKTOP tray unavailable: ' + String(error));
      tray.destroy();
    }
  }

  registerWindowChrome({
    app, BrowserWindow, dialog, ipcMain, Menu,
    appName: 'DeepSeek Harness',
    getWindow: () => shellWindow,
    onQuit: () => void quit.confirmQuit(),
  });
  shellWindow = new BrowserWindow({
    backgroundColor: "#11141b",
    width: 1280,
    height: 800,
    titleBarStyle: 'hidden',
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'window-chrome-preload.cjs'),
      contextIsolation: true, sandbox: true, nodeIntegration: false,
    },
  });
  shellWindow.webContents.on('render-process-gone', (_event, details) => {
    console.error('DSH_DESKTOP_RENDER_EXIT ' + JSON.stringify(details));
  });
  if (trayReady) tray.attach(shellWindow);
  else shellWindow.on('close', (event) => { if (!settingsWindow) quit.guard(event); });
  startDrive();
}).catch((error) => {
  console.error(error);
  app.exit(1);
});

app.on('before-quit', (event) => {
  // Window close already hides to the tray via tray.attach; before-quit comes
  // from explicit quit requests (menu Quit, Cmd+Q, dock Quit) and must run the
  // same confirmation instead of vetoing app.quit() forever.
  quit.guard(event);
});

app.on('window-all-closed', () => {
  // With a tray the window is only hidden, never closed; keep the process (and
  // the backend it started) alive. Without a tray, keep the old behaviour.
  if (trayReady) return;
  app.quit();
});
