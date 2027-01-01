// The sideloaded shell imports its Antigravity runtime into private userData.
// Personalized HAP deployments can supply a host engine through their config.
const { app, BrowserWindow, dialog, ipcMain, Menu, session, shell, systemPreferences } = require('electron');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});
const childProcess = require('child_process');
const { spawn } = childProcess;
const path = require('path');
const crypto = require('crypto');
const fs = require('fs');

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}
let rawFs = fs;
try { rawFs = require('original-fs'); } catch (_) { /* vm test fallback */ }
const { readSystemProxy, proxyEnvironment, resolveProxyEnvironmentSync } = require('./system-proxy.cjs');
const { createBrowserBridge, writeXdgOpenShim } = require('./oauth-opener.cjs');
if (typeof app.setAsDefaultProtocolClient === 'function') {
  const register = app.setAsDefaultProtocolClient.bind(app);
  app.setAsDefaultProtocolClient = (scheme, ...args) => scheme === 'antigravity' && register(scheme, ...args);
}

const PORT_RE = /listening on \w+ port at (\d+) for HTTP(S)?\b/i;
const VERSION = '2.34.0';

// The engine serves its UI over a self-signed loopback certificate. Electron
// 40 on OHOS does not honour setCertificateVerifyProc for the main session, so
// allow invalid certs for this shell (it only ever loads 127.0.0.1).
app.commandLine.appendSwitch('ignore-certificate-errors');
const CONFIG = path.join(__dirname, 'antigravity-host-config.json');
let hasHostConfig = true;
const privateDataBase = app.getPath('userData');
if (typeof privateDataBase !== 'string' || !path.isAbsolute(privateDataBase)) {
  throw new Error('Electron did not provide a private userData path');
}

let server = null;
let window;
const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Hybrora AGY', getWindow: () => window,
  running: () => Boolean(server?.pid && server.exitCode === null && server.signalCode === null && !server.killed),
  quit: () => app.quit(),
});

console.log('AGY shell: bootstrap entered');
let cfg;
try {
  cfg = JSON.parse(fs.readFileSync(CONFIG, 'utf8'));
} catch (error) {
  if (error.code !== 'ENOENT') throw error;
  hasHostConfig = false;
  const home = privateDataBase;
  const pin = JSON.parse(fs.readFileSync(path.join(__dirname, 'engine-pin.json'), 'utf8'));
  const fallbackPath = [
    path.join('/storage/Users/currentUser', '.harmonybrew', 'bin'),
    process.env.PATH,
  ].filter(Boolean).join(path.delimiter);
  cfg = {
    home,
    engine: path.join(home, '.local/share/antigravity-desktop', `${pin.sha256}.bin`),
    path: fallbackPath,
  };
}
const absolute = (name, value) => {
  if (typeof value !== 'string' || !path.isAbsolute(value)) {
    throw new Error(`invalid host config: ${name}`);
  }
  return value;
};
const hostHome = absolute('home', cfg.home);
const engine = absolute('engine', cfg.engine);
const runtimeDir = path.join(path.dirname(engine), 'glibc');
const bundleLibraryDirs = typeof process.execPath === 'string' && process.execPath ? [path.dirname(process.execPath)] : [];
const cleanHostEnv = hostSpawnEnv(process.env, { bundleLibraryDirs });
const engineLibraryPath = () => [runtimeDir, cleanHostEnv.LD_LIBRARY_PATH].filter(Boolean).join(':');
const compatPreload = path.join(path.dirname(engine), 'libagy_compat.so');
const preloadEnv = () => {
  if (!fs.existsSync(compatPreload)) return {};
  return { LD_PRELOAD: process.env.LD_PRELOAD ? `${compatPreload}:${process.env.LD_PRELOAD}` : compatPreload };
};
const asarPath = engine.replace(/\.bin$/, '.asar');
const officialIcon = engine.replace(/\.bin$/, '.icon.png');
console.log('AGY shell: engine=' + engine + ' exists=' + fs.existsSync(engine) + ' asar=' + rawFs.existsSync(asarPath));

fs.mkdirSync(privateDataBase, { recursive: true, mode: 0o700 });
app.setPath('appData', privateDataBase);
// Older shells could leave their marker behind after a successful launch.
const pending = path.join(privateDataBase, 'desktop-start-pending-hub');

function dlog(line) { console.log('AGY shell: ' + line); }

async function startServer() {
  if (!fs.existsSync(engine)) {
    return Promise.reject(new Error('language server missing: ' + engine));
  }
  const proxy = cfg.proxy ? proxyEnvironment(cfg.proxy) :
    proxyEnvironment(await readSystemProxy(systemPreferences));
  const csrf = crypto.randomBytes(32).toString('hex');
  // The UI reads its CSRF token from a  cookie that the official
  // Electron main process sets before loading the loopback page. Without it
  // main.js throws "Missing LS CSRF token cookie" and renders a blank page.
  session.defaultSession.cookies.set(
    { url: 'https://127.0.0.1', name: 'csrfToken', value: csrf, path: '/' },
  ).catch((error) => dlog('cookie set failed: ' + error));
  // The language server requires a path RELATIVE to its HOME (hostHome); an
  // absolute path makes it abort with "must not be absolute".
  const dir = '.local/share/antigravity-desktop/profile';
  const args = [
    '--standalone',
    '--override_ide_name', 'antigravity',
    '--subclient_type', 'hub',
    '--override_ide_version', VERSION,
    '--override_user_agent_name', 'antigravity',
    '--https_server_port', '0',
    '--csrf_token', csrf,
    '--app_data_dir', dir,
    '--api_server_url', 'https://generativelanguage.googleapis.com',
    '--cloud_code_endpoint', 'https://daily-cloudcode-pa.googleapis.com',
    '--enable_sidecars',
  ];
  // Use the same home and runtime paths as the selected engine.
  const env = {
    ...cleanHostEnv,
    HOME: hostHome,
    PATH: cfg.path || process.env.PATH,
    LD_LIBRARY_PATH: engineLibraryPath(),
    ...preloadEnv(),
    ...proxy,
    ANTIGRAVITY_SERVER_CSRF_TOKEN: csrf,
    AGY_REQUIRE_AUTHENTICATED_UI_BOOTSTRAP: '1',
  };
  dlog(`spawning host engine (HTTP proxy: ${proxy.HTTP_PROXY ? 'configured' : 'not configured'})`);
  server = spawn(engine, args, { stdio: ['pipe', 'pipe', 'pipe'], env });
  dlog('spawned pid=' + server.pid);
  server.stdout.on('data', (chunk) => dlog('ls-out: ' + String(chunk).trim().slice(0, 300)));
  server.on('error', (error) => dlog('spawn error: ' + error.message));
  server.on('exit', (code) => dlog('ls exit: ' + code));

  return new Promise((resolve, reject) => {
    let buffer = '';
    let settled = false;
    const finish = (fn, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      fn(value);
    };
    const timer = setTimeout(() => finish(reject, new Error('language server start timeout')), 120000);
    server.stderr.on('data', (chunk) => {
      const text = String(chunk);
      dlog('ls-err: ' + text.trim().slice(0, 300));
      buffer += text;
      const match = buffer.match(PORT_RE);
      if (match) finish(resolve, Number(match[1]));
      if (buffer.length > 1 << 20) buffer = buffer.slice(-(1 << 16));
    });
  });
}

function hideWindowMenu(win) {
  try { if (Menu && typeof Menu.setApplicationMenu === 'function') Menu.setApplicationMenu(null); } catch (_) { /* ignore */ }
  try { if (typeof win.setMenuBarVisibility === 'function') win.setMenuBarVisibility(false); } catch (_) { /* ignore */ }
  try { if (typeof win.removeMenu === 'function') win.removeMenu(); } catch (_) { /* ignore */ }
}

function findHostNode() {
  const dirs = String(cfg.path || process.env.PATH || '').split(path.delimiter);
  for (const dir of dirs) {
    if (!dir) continue;
    const candidate = path.join(dir, 'node');
    try {
      if (!path.isAbsolute(candidate) || !rawFs.existsSync(candidate)) continue;
      rawFs.accessSync(candidate, 1 /* X_OK */);
      return candidate;
    } catch (_) { /* ignore */ }
  }
  return '';
}

function launchHostedAsar() {
  if (rawFs.existsSync(pending)) {
    dlog('desktop-start-pending exists; opening retry/importer window');
    return false;
  }
  rawFs.writeFileSync(pending, '', { mode: 0o600 });

  let cachedProxy = cfg.proxy ? proxyEnvironment(cfg.proxy) : resolveProxyEnvironmentSync({ env: process.env });
  if (cachedProxy.HTTPS_PROXY) {
    try { Object.assign(process.env, cachedProxy); } catch (_) {}
    dlog('initial proxy for host: ' + cachedProxy.HTTPS_PROXY);
  }
  if (!cfg.proxy) {
    readSystemProxy(systemPreferences)
      .then((p) => proxyEnvironment(p))
      .then((env) => {
        if (Object.keys(env).length) {
          cachedProxy = env;
          try { Object.assign(process.env, env); } catch (_) {}
        }
      })
      .catch(() => {});
  }

  // Official app.asar spawns the engine from its own module; publish the
  // runtime environment in the Electron process as well so the child always
  // sees the patched glibc and compatibility preload.
  const inheritedLibraryPath = engineLibraryPath();
  const inheritedPreload = preloadEnv();
  process.env.HOME = hostHome;
  if (cfg.path) process.env.PATH = cfg.path;
  process.env.LD_LIBRARY_PATH = inheritedLibraryPath;
  if (inheritedPreload.LD_PRELOAD) process.env.LD_PRELOAD = inheritedPreload.LD_PRELOAD;
  process.env.GOOGLE_DISABLE_SECCOMP_POLICY = '1';

  process.env.CODEIUM_LANGUAGE_SERVER_BIN = engine;
  const binDir = path.join(path.dirname(asarPath), 'bin');
  const hostNode = findHostNode();
  const nodeWrapper = path.join(binDir, 'agy-node');
  try {
    rawFs.mkdirSync(binDir, { recursive: true, mode: 0o700 });
    const lsLink = path.join(binDir, 'language_server');
    rawFs.rmSync(lsLink, { force: true });
    rawFs.symlinkSync(engine, lsLink);
    if (hostNode) {
      const quote = (word) => `'${String(word).replace(/'/g, "'\\''")}'`;
      rawFs.writeFileSync(nodeWrapper,
        `#!/bin/sh\nELECTRON_RUN_AS_NODE=1 exec ${quote(hostNode)} "$@"\n`, { mode: 0o700 });
      rawFs.chmodSync(nodeWrapper, 0o700);
    }
  } catch (err) {
    dlog('host bin setup failed: ' + (err && err.message ? err.message : err));
  }
  createBrowserBridge((url) => shell.openExternal(url), dlog)
    .then((bridge) => {
      writeXdgOpenShim(rawFs, binDir, bridge);
      dlog('xdg-open browser bridge ready');
    })
    .catch((err) => {
      dlog('browser bridge setup failed: ' + (err && err.message ? err.message : err));
    });
  const pin = JSON.parse(fs.readFileSync(path.join(__dirname, 'engine-pin.json'), 'utf8'));
  if (typeof app.setName === 'function') app.setName('Antigravity');
  if (typeof app.setVersion === 'function' && pin.version) app.setVersion(pin.version);
  if (typeof app.setAppPath === 'function') app.setAppPath(asarPath);
  try {
    Object.defineProperty(process, 'resourcesPath', { value: path.dirname(asarPath), configurable: true });
  } catch (_) {}

  const patchSpawnEnv = (opts) => {
    const base = opts && typeof opts === 'object' ? opts : {};
    return {
      ...base,
      env: {
        ...(base.env || process.env),
        HOME: hostHome,
        PATH: `${binDir}:${cfg.path || process.env.PATH}`,
        LD_LIBRARY_PATH: engineLibraryPath(),
        ...preloadEnv(),
        ...cachedProxy,
      },
    };
  };
  const origSpawn = childProcess.spawn;
  childProcess.spawn = function patchedSpawn(cmd, args, opts) {
    if (typeof cmd === 'string' && (cmd === engine || path.basename(cmd) === 'language_server')) {
      return origSpawn.call(this, engine, args, patchSpawnEnv(opts));
    }
    return origSpawn.call(this, cmd, args, opts);
  };
  if (typeof childProcess.execFile === 'function') {
    const origExecFile = childProcess.execFile;
    childProcess.execFile = function patchedExecFile(file, args, opts, cb) {
      if (typeof file === 'string' && (file === engine || path.basename(file) === 'language_server')) {
        if (typeof opts === 'function') return origExecFile.call(this, engine, args, patchSpawnEnv({}), opts);
        return origExecFile.call(this, engine, args, patchSpawnEnv(opts), cb);
      }
      return origExecFile.call(this, file, args, opts, cb);
    };
  }

  const watchedContents = new WeakSet();
  const markHubLoaded = (contents) => {
    if (!contents || (typeof contents.isDestroyed === 'function' && contents.isDestroyed())) return false;
    let url = '';
    try { url = contents.getURL(); } catch (_) { return false; }
    if (!/^https?:\/\/127\.0\.0\.1:\d+\//.test(url)) return false;
    try { rawFs.rmSync(pending, { force: true }); } catch (_) {}
    return true;
  };
  const watchHubContents = (contents) => {
    if (!contents || (typeof contents.isDestroyed === 'function' && contents.isDestroyed()) ||
        contents.getType() !== 'window') return;
    if (watchedContents.has(contents)) return;
    watchedContents.add(contents);
    const check = () => markHubLoaded(contents);
    for (const eventName of ['did-finish-load', 'dom-ready', 'did-navigate']) {
      contents.on(eventName, check);
    }
    check();
  };
  // OHOS emits web-contents-created for hosted windows even when it skips browser-window-created.
  app.on('web-contents-created', (_event, contents) => watchHubContents(contents));

  app.on('browser-window-created', (_event, win) => {
    hideWindowMenu(win);
    watchHubContents(win.webContents);
    const applyOfficialChrome = () => {
      if (win.isDestroyed()) return;
      if (rawFs.existsSync(officialIcon) && typeof win.setIcon === 'function') {
        try { win.setIcon(officialIcon); } catch (_) {}
      }
      try {
        const cur = typeof win.getTitle === 'function' ? win.getTitle() : '';
        if (!cur || cur === 'Hybrora AGY') win.setTitle('Antigravity');
      } catch (_) {}
    };
    win.once('ready-to-show', applyOfficialChrome);
    win.once('show', () => {
      applyOfficialChrome();
      setTimeout(applyOfficialChrome, 200).unref();
    });
  });

  dlog('hosting official app.asar: ' + asarPath);
  require(path.join(asarPath, 'dist', 'main.js'));
  return true;
}

function openWindow(port) {
  session.defaultSession.setCertificateVerifyProc((request, callback) => {
    let host = '';
    try { host = new URL(request.url).hostname; } catch (_) { /* ignore */ }
    callback(host === '127.0.0.1' || host === 'localhost' ? 0 : -3);
  });
  const officialIcon = engine.replace(/\.bin$/, '.icon.png');
  const win = new BrowserWindow({
    title: 'Antigravity',
    width: 1440,
    height: 900,
    autoHideMenuBar: true,
    ...(fs.existsSync(officialIcon) ? { icon: officialIcon } : {}),
    webPreferences: { nodeIntegration: false, contextIsolation: true, webviewTag: true },
  });
  hideWindowMenu(win);
  if (fs.existsSync(officialIcon) && typeof win.setIcon === 'function') {
    const applyIcon = () => {
      if (!win.isDestroyed()) {
        try { win.setIcon(officialIcon); } catch (_) { /* ignore */ }
      }
    };
    win.once('ready-to-show', applyIcon);
    win.once('show', () => {
      applyIcon();
      setTimeout(applyIcon, 200).unref();
    });
  }
  win.on('page-title-updated', (event, nextTitle) => {
    if (!nextTitle || nextTitle.includes('.local/share') || nextTitle.includes('antigravity-desktop/profile') || nextTitle === '127.0.0.1') {
      event.preventDefault();
      win.setTitle('Antigravity');
    }
  });
  win.on('close', quit.guard);
  win.loadURL(`https://127.0.0.1:${port}/`);
  dlog('loaded window at port ' + port);
  return win;
}

function openImporterWindow() {
  const pin = JSON.parse(fs.readFileSync(path.join(__dirname, 'engine-pin.json'), 'utf8'));
  const win = new BrowserWindow({
    title: 'Hybrora AGY',
    width: 660,
    height: 460,
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'import-preload.cjs'),
      nodeIntegration: false,
      sandbox: true,
      contextIsolation: true,
    },
  });
  hideWindowMenu(win);
  let importing = false;
  function handle(channel, action) {
    ipcMain.handle(channel, async (event) => {
      if (event.sender !== win.webContents || event.senderFrame !== win.webContents.mainFrame) return {};
      try { return { result: await action() }; }
      catch (error) { return { error: error.message }; }
    });
  }
  let lastProgress = 0;
  function sendProgress(pct, stage) {
    const now = Date.now();
    if (pct !== null && pct < 100 && now - lastProgress < 200) return;
    lastProgress = now;
    if (!win.webContents.isDestroyed()) win.webContents.send('vendor-progress', { pct, stage });
  }
  handle('vendor-status', () => {
    const imported = rawFs.existsSync(engine) && rawFs.existsSync(asarPath);
    return { version: pin.version, desktopImported: imported, retry: imported && rawFs.existsSync(pending) };
  });
  handle('vendor-download', async () => {
    try {
      await shell.openExternal(pin.url);
      return { opened: true };
    } catch (error) {
      throw new Error(`无法打开浏览器下载：${error.message}`);
    }
  });
  handle('vendor-restart', () => {
    if (importing) return;
    try { rawFs.rmSync(pending, { force: true }); } catch (_) {}
    app.relaunch();
    app.exit(0);
  });
  handle('vendor-import', async () => {
    if (importing) return;
    importing = true;
    try {
      const selection = await dialog.showOpenDialog(win, {
        properties: ['openFile'],
        filters: [{ name: 'Antigravity 安装包', extensions: ['gz', 'tgz'] }],
      });
      if (selection.canceled) return;
      sendProgress(0, '准备导入');
      await require('./import-local.cjs').importLocal({
        archive: selection.filePaths[0],
        home: hostHome,
        pinPath: path.join(__dirname, 'engine-pin.json'),
        toolsDir: path.dirname(process.execPath),
        onProgress: (pct, stage) => sendProgress(pct, stage),
      });
      sendProgress(100, '导入完成');
      return true;
    } finally {
      importing = false;
    }
  });
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.on('will-navigate', (event) => event.preventDefault());
  win.loadFile(path.join(__dirname, 'sideload-waiting.html'));
  return win;
}

function prepareEngineRuntime() {
  if (typeof process.execPath !== 'string' || !path.isAbsolute(process.execPath)) return;
  if (typeof childProcess.spawnSync !== 'function') return;
  if (!rawFs.existsSync(engine)) return;
  try {
    require('./import-local.cjs').ensureEngineRuntimeSync({
      engine,
      root: path.dirname(engine),
      toolsDir: path.dirname(process.execPath),
      log: dlog,
    });
  } catch (error) {
    dlog('engine runtime migration failed: ' + (error && error.message ? error.message : error));
  }
}

prepareEngineRuntime();
const canHostAsar = typeof app.setAppPath === 'function' &&
  rawFs.existsSync(engine) &&
  rawFs.existsSync(asarPath) &&
  fs.existsSync(path.join(asarPath, 'dist', 'main.js'));

let hostedStarted = false;
if (canHostAsar) {
  try {
    hostedStarted = launchHostedAsar();
  } catch (error) {
    dlog('hosted app.asar failed: ' + (error && error.stack ? error.stack : error));
    try { rawFs.rmSync(pending, { force: true }); } catch (_) {}
  }
}

if (!hostedStarted) {
  app.whenReady().then(async () => {
    const hasPending = canHostAsar && rawFs.existsSync(pending);
    if (!fs.existsSync(engine) || (typeof app.setAppPath === 'function' && !rawFs.existsSync(asarPath)) || hasPending) {
      window = openImporterWindow();
      return;
    }
    try {
      const port = await startServer();
      window = openWindow(port);
    } catch (error) {
      dlog('startup failed: ' + (error && error.message ? error.message : error));
      if (!hasHostConfig && /language server missing/.test(String(error && error.message))) {
        window = openImporterWindow();
        return;
      }
      app.exit(2);
    }
  });
}

app.on('before-quit', (event) => {
  if (event.defaultPrevented || quit.guard(event)) return;
  if (server && !server.killed) server.kill();
});
