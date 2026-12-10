// Antigravity OHOS shell: spawns the official language server on the HOST and
// loads its loopback UI. The HAP sandbox cannot exec a binary under libs/, so
// the engine is prepared on the host by `antigravity-desktop-import`;
// this shell reads that path from the injected host config.
const { app, BrowserWindow, dialog, session, systemPreferences } = require('electron');
const { spawn } = require('child_process');
const path = require('path');
const crypto = require('crypto');
const fs = require('fs');
const { readSystemProxy, proxyEnvironment } = require('./system-proxy.cjs');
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
  const home = process.env.HOME && !process.env.HOME.startsWith('/data/') ?
    process.env.HOME : app.getPath('home');
  const pin = JSON.parse(fs.readFileSync(path.join(__dirname, 'engine-pin.json'), 'utf8'));
  cfg = {
    home,
    engine: path.join(home, '.local/share/antigravity-desktop', `${pin.sha256}.bin`),
    path: process.env.PATH,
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
console.log('AGY shell: engine=' + engine + ' exists=' + fs.existsSync(engine));

const privateDataBase = app.getPath('userData');
if (typeof privateDataBase !== 'string' || !path.isAbsolute(privateDataBase)) {
  throw new Error('Electron did not provide a private userData path');
}
fs.mkdirSync(privateDataBase, { recursive: true, mode: 0o700 });
app.setPath('appData', privateDataBase);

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
  // The spawned engine must see the host environment, not the HAP sandbox.
  const env = {
    ...process.env,
    HOME: hostHome,
    PATH: cfg.path || process.env.PATH,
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

function openWindow(port) {
  session.defaultSession.setCertificateVerifyProc((request, callback) => {
    let host = '';
    try { host = new URL(request.url).hostname; } catch (_) { /* ignore */ }
    callback(host === '127.0.0.1' || host === 'localhost' ? 0 : -3);
  });
  const win = new BrowserWindow({
    title: 'Hybrora AGY',
    width: 1440,
    height: 900,
    webPreferences: { nodeIntegration: false, contextIsolation: true, webviewTag: true },
  });
  win.on('close', quit.guard);
  win.loadURL(`https://127.0.0.1:${port}/`);
  dlog('loaded window at port ' + port);
  return win;
}

app.whenReady().then(async () => {
  try {
    const port = await startServer();
    window = openWindow(port);
  } catch (error) {
    dlog('startup failed: ' + (error && error.message ? error.message : error));
    if (!hasHostConfig && /language server missing/.test(String(error && error.message))) {
      window = new BrowserWindow({ title: 'Hybrora AGY', width: 720, height: 420,
        webPreferences: { nodeIntegration: false, contextIsolation: true } });
      window.loadFile(path.join(__dirname, 'sideload-waiting.html'));
      return;
    }
    app.exit(2);
  }
});

app.on('before-quit', (event) => {
  if (event.defaultPrevented || quit.guard(event)) return;
  if (server && !server.killed) server.kill();
});
