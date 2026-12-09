'use strict';

// Embedded DeepSeek Harness shell: runs the Node CLI staged in the HAP's libs
// directory and keeps HOME/XDG/TMPDIR inside the app sandbox. No host node or
// dsh binary is used at runtime; the host Homebrew bin is on the runtime PATH
// (with HOMEBREW_PREFIX set) so host-installed tools such as git resolve as
// they do on the host.
const { app, BrowserWindow, dialog, session } = require('electron');
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const http = require('node:http');
const path = require('node:path');
const tray = require('./tray.cjs');
const { normalizeProxySettings, toElectronProxyConfig } = require('./proxy.cjs');

const libs = path.dirname(process.execPath);
// The sandbox does not inherit the desktop PATH; add the host Homebrew bin so
// host-installed tools (git for the plugin manager) resolve. Harmonybrew
// lives under the user's home today; a future system-wide install uses
// /opt/harmonybrew, so probe both and use whichever one contains brew.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');
const runtimePath = path.join(libs, 'node.bin');
const cliPath = path.join(__dirname, 'dsh', 'node_modules', '@deepseek-ai', 'dsh', 'lib', 'bin.js');
const userData = app.getPath('userData');
const dirs = {
  HOME: path.join(userData, 'home'),
  TMPDIR: path.join(userData, 'tmp'),
  XDG_CONFIG_HOME: path.join(userData, 'config'),
  XDG_DATA_HOME: path.join(userData, 'data'),
  XDG_STATE_HOME: path.join(userData, 'state'),
  XDG_CACHE_HOME: path.join(userData, 'cache'),
};
for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true });

// hap-sign-tool skips libs entries whose file name has no dot when it writes
// native-lib code signatures, while the installer requires one for every libs
// entry; the CLIs are therefore staged as bash.bin/rg.bin. dsh invokes them by
// bare name, so expose them through a PATH directory of symlinks (falling back
// to copies if the app data filesystem rejects symlinks).
const binDir = path.join(userData, 'bin');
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
      fs.copyFileSync(target, link);
      fs.chmodSync(link, 0o755);
    } catch (copyError) {
      console.error(`DSH_DESKTOP cannot copy bundled ${name}: ` + String(copyError));
    }
  }
}

// The CLI's terminal plugin bakes in the Homebrew build host's bash path.
// Override it for any profile that loads terminal-bash; the Loader ignores a
// patch whose target row is absent, so the file is safe for every profile.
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

const configured = fs.existsSync(runtimePath) && fs.existsSync(cliPath);
const urlFile = path.join(userData, 'web.url');

let serveChild = null;
let serveSpawnError = '';
let serverUrl = '';
const useTray = process.env.DSH_DESKTOP_NO_TRAY !== '1';
let trayReady = false;
let shellWindow = null;
let driving = false;
let settingsWindow = null;

function validServerUrl(value) {
  if (typeof value !== 'string') return false;
  try {
    const url = new URL(value);
    return url.protocol === 'http:' && url.hostname === '127.0.0.1' &&
      !url.username && !url.password && Boolean(url.searchParams.get('token'));
  } catch {
    return false;
  }
}

function readServerUrl() {
  if (validServerUrl(serverUrl)) return serverUrl;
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
  return path.join(userData, 'dsh-web.log');
}

function rememberServerUrl(value) {
  serverUrl = value;
  try {
    fs.writeFileSync(urlFile, value + '\n', { mode: 0o600 });
  } catch (error) {
    console.error('DSH_DESKTOP cannot save web URL: ' + String(error));
  }
}

function createUrlCollector(onUrl) {
  let pending = '';
  return chunk => {
    pending += chunk.toString('utf8');
    const lines = pending.split('\n');
    pending = lines.pop().slice(-16384);
    for (const line of lines) {
      const clean = line.replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, '');
      const urls = clean.match(/https?:\/\/\S+/g) || [];
      const found = urls.filter(validServerUrl);
      if (found.length) onUrl(found[found.length - 1]);
    }
  };
}

function spawnServer() {
  if (!configured || serveChild) return;
  const env = Object.assign({}, process.env, dirs, {
    // The bundled bash and ripgrep (and their shared libraries) live next to
    // node.bin in the HAP libs directory, which is the only executable
    // location. binDir holds bare-name symlinks to the dotted CLI names.
    PATH: binDir + ':' + libs + ':' + hostBin + ':/system/bin:/usr/bin:/bin',
    HOMEBREW_PREFIX: hostPrefix,
    LD_LIBRARY_PATH: libs,
    PWD: dirs.HOME,
    NODE_COMPILE_CACHE: path.join(userData, 'node-compile-cache'),
    // Match the dsh launcher and avoid ARM capability probing that the OHOS
    // OpenSSL build cannot satisfy.
    OPENSSL_armcap: '0',
    // dsh re-executes process.execPath for its subprocess runners; without this
    // those children would start V8's JIT again and die in the OHOS sandbox.
    NODE_OPTIONS: '--jitless',
  });
  delete env.ELECTRON_RUN_AS_NODE;

  let logFd;
  const logPath = serveLogPath();
  try {
    logFd = fs.openSync(logPath, 'a', 0o600);
    fs.writeSync(logFd, `\n[shell] ${new Date().toISOString()} spawn ${runtimePath} --jitless --expose-internals ${cliPath} web\n`);
  } catch (error) {
    console.error('DSH_DESKTOP cannot open serve log: ' + String(error));
    logFd = undefined;
  }

  try {
    // OHOS rejects anonymous PROT_EXEC mappings without MAP_JIT, which the
    // upstream V8 in the Harmonybrew node build does not pass; --jitless keeps
    // V8 on its interpreter. --expose-internals mirrors the dsh launcher, which
    // needs internal modules during boot.
    serveChild = spawn(runtimePath, ['--jitless', '--expose-internals', cliPath, 'web', '--host', '127.0.0.1', '--no-open', '--port', '0'], {
      env,
      cwd: dirs.HOME,
      stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    if (logFd !== undefined) { fs.closeSync(logFd); logFd = undefined; }
    serveSpawnError = String(error);
    console.error('DSH_DESKTOP spawn failed: ' + serveSpawnError);
    return;
  }

  const collect = createUrlCollector(rememberServerUrl);
  for (const stream of [serveChild.stdout, serveChild.stderr]) {
    stream.on('data', (chunk) => {
      if (logFd !== undefined) fs.writeSync(logFd, chunk);
      collect(chunk);
    });
  }
  serveChild.once('close', () => {
    if (logFd !== undefined) { fs.closeSync(logFd); logFd = undefined; }
  });
  serveChild.on('error', (error) => {
    serveSpawnError = String(error);
    console.error('DSH_DESKTOP spawn error: ' + serveSpawnError);
  });
  serveChild.on('exit', () => {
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
  dialog, name: 'DeepSeek Harness',
  getWindow: () => shellWindow, showWindow: tray.showWindow,
  running: () => Boolean(serveChild?.pid && serveChild.exitCode === null && !serveChild.killed),
  quit: () => { stopServer(); app.exit(0); },
});

async function drive(win) {
  if (!configured) {
    await win.loadFile(path.join(__dirname, 'waiting.html'), { hash: 'not-configured' });
    return;
  }

  let waiting = false;
  let lastSpawnAttempt = 0;
  for (;;) {
    if (win.isDestroyed()) return;
    const url = readServerUrl();
    if (await serverUp(url, 500)) {
      await win.loadURL(url);
      return;
    }
    if (!serveChild && Date.now() - lastSpawnAttempt > 10000) {
      lastSpawnAttempt = Date.now();
      spawnServer();
    }
    if (!waiting) {
      waiting = true;
      await win.loadFile(path.join(__dirname, 'waiting.html'), { hash: serveSpawnError ? 'spawn-failed' : 'waiting' });
    }
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

function startDrive() {
  if (driving || !shellWindow || shellWindow.isDestroyed()) return;
  driving = true;
  drive(shellWindow)
    .catch((error) => console.error('DSH_DESKTOP drive failed: ' + String(error)))
    .finally(() => { driving = false; });
}

async function applyProxySettings() {
  let prefs = { mode: 'system', url: '' };
  try { prefs = Object.assign(prefs, JSON.parse(fs.readFileSync(path.join(userData, 'network.json'), 'utf8'))); } catch {}
  let settings;
  try { settings = normalizeProxySettings(prefs); } catch { settings = { mode: 'system', url: '' }; }
  await session.defaultSession.setProxy(toElectronProxyConfig(settings));
}

function openNetworkSettings() {
  if (settingsWindow && !settingsWindow.isDestroyed()) { settingsWindow.focus(); return; }
  const html = `<!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'"><title>网络代理</title><style>body{font:15px sans-serif;padding:24px;background:#11141b;color:#eee}label{display:block;margin:12px 0}input{width:100%;padding:9px;box-sizing:border-box}button{padding:9px 20px}</style><h2>网络代理</h2><label><input type="radio" name="mode" value="direct"> 直接连接</label><label><input type="radio" name="mode" value="system"> 跟随系统</label><label><input type="radio" name="mode" value="manual"> 手动配置</label><input id="url" placeholder="http://127.0.0.1:7890"><p><button id="save">保存并应用</button></p><script>window.proxySettings.read().then(v=>{document.querySelector('[value="'+v.mode+'"]').checked=true;document.querySelector('#url').value=v.url||''});document.querySelector('#save').onclick=()=>window.proxySettings.save({mode:document.querySelector('[name=mode]:checked').value,url:document.querySelector('#url').value}).then(()=>window.close()).catch(e=>alert(e.message))</script>`;
  settingsWindow = new BrowserWindow({ width: 420, height: 390, autoHideMenuBar: true, webPreferences: { preload: path.join(__dirname, 'proxy-preload.cjs'), contextIsolation: true, sandbox: true, nodeIntegration: false } });
  settingsWindow.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
  settingsWindow.on('closed', () => { settingsWindow = null; });
}

const { ipcMain } = require('electron');
ipcMain.handle('proxy:read', () => {
  try { return JSON.parse(fs.readFileSync(path.join(userData, 'network.json'), 'utf8')); }
  catch { return { mode: 'system', url: '' }; }
});
ipcMain.handle('proxy:save', async (_event, value) => {
  const settings = normalizeProxySettings(value);
  fs.writeFileSync(path.join(userData, 'network.json'), JSON.stringify(settings), { mode: 0o600 });
  await applyProxySettings();
});

app.whenReady().then(async () => {
  await applyProxySettings();
  if (useTray) {
    try {
      tray.create({
        tooltip: 'DeepSeek Harness',
        iconPath: path.join(__dirname, 'tray-icon.png'),
        onRestartBackend: () => {
          stopServer();
          serverUrl = '';
          startDrive();
        },
        onNetworkSettings: () => openNetworkSettings(),
        onQuitRequest: () => void quit.confirmQuit(),
      });
      trayReady = true;
    } catch (error) {
      console.error('DSH_DESKTOP tray unavailable: ' + String(error));
    }
  }

  shellWindow = new BrowserWindow({
    backgroundColor: '#11141b',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false },
  });
  shellWindow.setWindowButtonVisibility(true);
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
  if (trayReady && !tray.isQuitting()) {
    event.preventDefault();
    if (shellWindow && !shellWindow.isDestroyed()) shellWindow.hide();
    return;
  }
  quit.guard(event);
});

app.on('window-all-closed', () => {
  if (trayReady) return;
  app.quit();
});
