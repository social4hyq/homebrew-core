'use strict';

const { spawn } = require('node:child_process');
const fs = require('node:fs');
const { app, BrowserWindow, dialog } = require('electron');
const path = require('node:path');
const { createBackendController } = require('./backend.cjs');
const { attachWindowTray } = require('./window-tray.cjs');

// The CLI tree and native preload distinguish the standalone package from
// the base HAP. A partial standalone payload cannot fall back to the host.
const libs = path.dirname(process.execPath);
const runtimePath = path.join(libs, 'node.bin');
const cliScript = path.join(__dirname, 't3', 'dist', 'bin.mjs');
const preloadPath = path.join(__dirname, 'native-preload.cjs');
const hasCli = fs.existsSync(cliScript);
const hasPreload = fs.existsSync(preloadPath);
const embedded = hasCli || hasPreload;
const configured = hasCli && hasPreload && fs.existsSync(runtimePath);
const waitingPage = path.join(__dirname, 'waiting.html');

function embeddedConfig() {
  const userData = app.getPath('userData');
  const sandbox = {
    home: path.join(userData, 'home'),
    tmp: path.join(userData, 'tmp'),
    config: path.join(userData, 'config'),
    data: path.join(userData, 'data'),
    state: path.join(userData, 'state'),
    cache: path.join(userData, 'cache'),
    t3: path.join(userData, 't3-home'),
  };
  for (const dir of Object.values(sandbox)) {
    try { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); } catch {}
  }

  // The app sandbox starts with its own PATH and does not see the Homebrew
  // prefix the host installed git and other CLIs into, so the host bin dir is
  // added to the runtime PATH and HOMEBREW_PREFIX points brew-installed
  // wrappers at that same prefix. The shim directory only gives the bundled
  // interpreter a bare `node` name for anything that re-spawns it by name.
  // Harmonybrew lives under the user's home today; a future system-wide
  // install uses /opt/harmonybrew, so probe both and use whichever one
  // actually contains brew.
  const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
  const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
    || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
    || hostPrefixes[hostPrefixes.length - 1];
  const hostBin = path.join(hostPrefix, 'bin');
  const shimDir = path.join(userData, 'host-bin');
  try {
    fs.mkdirSync(shimDir, { recursive: true, mode: 0o700 });
    if (!fs.existsSync(path.join(shimDir, 'node'))) fs.symlinkSync(runtimePath, path.join(shimDir, 'node'));
    // Earlier builds linked git here specifically; hostBin covers it now.
    try { fs.unlinkSync(path.join(shimDir, 'git')); } catch {}
  } catch (error) {
    console.error('T3_CODE_DESKTOP host tool shim failed: ' + String(error));
  }

  // ELECTRON_RUN_AS_NODE would leak into the bundled node and change its mode;
  // the backend merges process.env into every child, so drop it at the source.
  delete process.env.ELECTRON_RUN_AS_NODE;

  return {
    cliPath: runtimePath,
    cliArgs: [cliScript],
    home: sandbox.home,
    env: {
      HOME: sandbox.home,
      TMPDIR: sandbox.tmp,
      XDG_CONFIG_HOME: sandbox.config,
      XDG_DATA_HOME: sandbox.data,
      XDG_STATE_HOME: sandbox.state,
      XDG_CACHE_HOME: sandbox.cache,
      T3CODE_HOME: sandbox.t3,
      PATH: [libs, shimDir, hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
      HOMEBREW_PREFIX: hostPrefix,
      LD_LIBRARY_PATH: libs,
      // OHOS rejects anonymous PROT_EXEC mappings without MAP_JIT, which V8
      // does not pass; --jitless keeps it on the interpreter. The preload
      // redirects the node-pty and ffi-rs dlopen calls to the signed copies
      // in libs (app resources are mounted noexec).
      OPENSSL_armcap: '0',
      NODE_OPTIONS: `--jitless --require ${preloadPath}`,
      SHELL: '/bin/sh',
    },
  };
}

function logPath() {
  return path.join(app.getPath('userData'), 't3-desktop.log');
}

function logLine(line) {
  try {
    fs.appendFileSync(logPath(), `[shell] ${new Date().toISOString()} ${line}\n`);
  } catch {}
}

// The backend consumes the child's stdout to detect the Pairing URL; this
// wrapper only mirrors the streams into the log, it never drains them.
function spawnLogged(command, args, options) {
  logLine(`spawn ${command} ${args.join(' ')}`);
  const child = spawn(command, args, options);
  for (const [name, stream] of [['stdout', child.stdout], ['stderr', child.stderr]]) {
    if (!stream) continue;
    stream.on('data', (chunk) => {
      try { fs.appendFileSync(logPath(), chunk); } catch {}
    });
    stream.on('end', () => logLine(`${name} closed`));
  }
  child.on('error', (error) => logLine(`spawn error: ${error.code || error.message}`));
  child.on('close', (code, signal) => logLine(`child exited: ${code === null ? signal : code}`));
  return child;
}

function logTail(maxBytes) {
  try {
    const size = fs.statSync(logPath()).size;
    const fd = fs.openSync(logPath(), 'r');
    const length = Math.min(size, maxBytes);
    const buffer = Buffer.alloc(length);
    fs.readSync(fd, buffer, 0, length, size - length);
    fs.closeSync(fd);
    return buffer.toString('utf8');
  } catch {
    return '';
  }
}

let backendController;
let mainWindow;
const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'T3 Code', manualCommand: embedded ? undefined : 't3 serve',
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

async function setStatus(window, text, isError = false, diagnostics = '') {
  if (window.isDestroyed()) return;
  await window.webContents.executeJavaScript(`(() => {
    const status = document.getElementById('message');
    if (!status) return;
    status.textContent = ${JSON.stringify(text)};
    status.dataset.error = '${isError}';
    const log = document.getElementById('diagnostics');
    log.textContent = ${JSON.stringify(diagnostics)};
    log.hidden = !log.textContent;
  })()`);
}

function showWaiting(window) {
  return window.loadFile(waitingPage, embedded ? { query: { mode: 'embedded' } } : undefined);
}

async function connect(window) {
  let phase = 'pair-or-start';
  try {
    if (embedded) logLine(`connect from ${__dirname}`);
    await setStatus(window, embedded ? '正在启动内置 T3 运行时并准备连接…' : '正在检测本机 T3 服务并准备连接…');
    const result = await backendController.connect();
    if (window.isDestroyed()) return;
    phase = 'open-server-page';
    if (embedded) logLine(`pairing url ready (startedByApp=${result.startedByApp})`);
    await window.loadURL(result.pairingUrl);
  } catch (error) {
    const code = typeof error?.code === 'string' && /^[A-Z0-9_]{1,64}$/.test(error.code)
      ? error.code : 'UNKNOWN';
    console.error(`T3_CODE_DESKTOP auto-connect failed at ${phase} (${code})`);
    if (embedded) logLine(`startup failed at ${phase}: ${code}`);
    const failedToOpen = phase === 'open-server-page';
    let message;
    if (failedToOpen) {
      message = `已完成配对，但无法打开 T3 服务页面（诊断码：${code}）。请检查本机回环连接，或手动粘贴 Pairing URL。`;
      await showWaiting(window).catch(() => {});
    } else {
      message = embedded ? `内置 T3 运行时启动失败（诊断码：${code}）。`
        : `自动发现或启动 T3 服务失败（诊断码：${code}）。请检查 t3-code-cli 和弱沙箱 ACL，或手动粘贴 Pairing URL。`;
    }
    await setStatus(window, message, true, embedded ? logTail(6000) : '').catch(() => {});
  }
}

app.whenReady().then(async () => {
  const window = new BrowserWindow({
    title: 'T3 Code',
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
  // Without desktopBridge branding the web build titles itself with its Beta
  // stage label; keep the native window title fixed to the shell name.
  const keepWindowTitle = (event) => {
    event?.preventDefault();
    if (!window.isDestroyed()) window.setTitle('T3 Code');
  };
  window.on('page-title-updated', keepWindowTitle);
  window.on('show', () => keepWindowTitle());
  const config = embedded ? configured && embeddedConfig() : readHostConfig();
  if (config) backendController = createBackendController(config, embedded ? { spawn: spawnLogged } : undefined);

  window.setWindowButtonVisibility(true);
  const hasTray = attachWindowTray(window, 'T3 Code', () => void quit.confirmQuit());
  if (!hasTray) window.on('close', quit.guard);
  await showWaiting(window);
  if (embedded && !configured) {
    await setStatus(window, '打包内容不完整：缺少内置 node、t3 CLI 或预加载脚本。', true, logTail(6000));
  } else if (backendController) {
    await connect(window);
  }
}).catch((error) => {
  console.error('T3_CODE_DESKTOP startup failed: ' + String(error));
  app.exit(1);
});

app.on('before-quit', (event) => {
  if (event.defaultPrevented || quit.guard(event)) return;
  if (backendController) backendController.stopOwnedServer();
});
app.on('window-all-closed', () => app.quit());
