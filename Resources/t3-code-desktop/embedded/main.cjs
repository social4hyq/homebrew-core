'use strict';
// Self-contained T3 Code desktop shell.
//
// The t3 CLI tree ships inside this HAP under the app resources
// (resources/resfile/resources/app/t3) and the Harmonybrew node binary under
// libs/arm64-v8a/node.bin; both are staged by the app-package packer
// (Resources/t3-code-desktop/app-package.json). The backend speaks the same
// controller as the host-personalized shell, but points it at the bundled
// runtime and keeps every writable path inside the app sandbox: no host `t3`
// CLI or install-time host-config.json is used. The host Homebrew bin is on
// the runtime PATH for git (the source-control features call it).
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const { app, BrowserWindow, dialog } = require('electron');
const { createBackendController } = require('./backend.cjs');
const { attachWindowTray } = require('./window-tray.cjs');

// Executables are installed under <bundleCodeDir>/libs/<abi>/, next to the
// Electron engine binary, so the engine's own directory is the libs dir.
const libs = path.dirname(process.execPath);
const runtimePath = path.join(libs, 'node.bin');
const cliRoot = path.join(__dirname, 't3');
const cliScript = path.join(cliRoot, 'dist', 'bin.mjs');
const preloadPath = path.join(__dirname, 'native-preload.cjs');
const configured = fs.existsSync(runtimePath) && fs.existsSync(cliScript)
  && fs.existsSync(preloadPath);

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

function logPath() {
  return path.join(userData, 't3-desktop.log');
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

function escapeHtml(text) {
  return String(text).replace(/[&<>"]/g, (character) => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[character]
  ));
}

async function setStatus(window, text, isError = false) {
  if (window.isDestroyed()) return;
  const message = JSON.stringify(text);
  await window.webContents.executeJavaScript(
    `(() => { const node = document.getElementById('message'); if (node) { node.textContent = ${message}; node.dataset.error = '${isError}'; } })()`,
  );
}

// A blank or silently-failed window tells the user nothing; show the reason
// and the tail of the runtime log instead.
async function showFailure(window, message) {
  const detail = `${message}\n\n${logTail(6000)}`.trim().slice(0, 8000);
  const html = `<!doctype html><meta charset="utf-8"><title>T3 Code</title>
<body style="margin:0;background:#11141b;color:#e5e7eb;font:14px/1.5 monospace">
<div style="padding:24px">
<h2 style="font:600 18px sans-serif;margin:0 0 12px">T3 Code 运行时启动失败</h2>
<p style="font-family:sans-serif;color:#9ca3af;margin:0 0 16px">应用内置的本地运行时没有启动。诊断信息如下：</p>
<pre style="white-space:pre-wrap;word-break:break-all;background:#161a22;padding:16px;border-radius:8px">${escapeHtml(detail)}</pre>
</div></body>`;
  await window.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(html));
}

// ELECTRON_RUN_AS_NODE would leak into the bundled node and change its mode;
// the backend merges process.env into every child, so drop it at the source.
delete process.env.ELECTRON_RUN_AS_NODE;

const backendConfig = configured ? {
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
} : null;

app.whenReady().then(() => {
  const window = new BrowserWindow({
    backgroundColor: '#11141b',
    width: 1280,
    height: 800,
    autoHideMenuBar: true,
    webPreferences: { contextIsolation: true, sandbox: true, nodeIntegration: false },
  });
  window.setWindowButtonVisibility(true);
  const backendController = backendConfig && createBackendController(backendConfig, { spawn: spawnLogged });
  const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
    dialog, name: 'T3 Code', getWindow: () => window,
    running: () => backendController?.ownsRunningServer(),
    quit: () => app.quit(),
  });
  const hasTray = attachWindowTray(window, 'T3 Code', () => void quit.confirmQuit());
  if (!hasTray) window.on('close', quit.guard);

  if (!backendConfig) {
    showFailure(window, '打包内容不完整：缺少内置 node、t3 CLI 或预加载脚本。').catch(() => {});
    return;
  }
  app.on('before-quit', (event) => {
    if (!event.defaultPrevented && !quit.guard(event)) backendController.stopOwnedServer();
  });

  window.webContents.once('did-finish-load', async () => {
    let phase = 'pair-or-start';
    try {
      logLine(`connect from ${__dirname}`);
      await setStatus(window, '正在启动内置 T3 运行时并准备连接…');
      const result = await backendController.connect();
      if (window.isDestroyed()) return;
      phase = 'open-server-page';
      logLine(`pairing url ready (startedByApp=${result.startedByApp})`);
      await window.loadURL(result.pairingUrl);
    } catch (error) {
      const code = typeof error?.code === 'string' && /^[A-Z0-9_]{1,64}$/.test(error.code)
        ? error.code
        : 'UNKNOWN';
      const message = `内置 T3 运行时启动失败（诊断码：${code}）。`;
      console.error(`T3_CODE_DESKTOP embedded startup failed at ${phase} (${code})`);
      logLine(`startup failed at ${phase}: ${code}`);
      if (phase === 'open-server-page') {
        await showFailure(window, `已完成配对，但无法打开 T3 服务页面（诊断码：${code}）。`).catch(() => {});
      } else {
        await showFailure(window, message).catch(() => {});
      }
    }
  });
  window.loadFile(path.join(__dirname, 'waiting.html'));
}).catch((error) => {
  console.error('T3_CODE_DESKTOP startup failed: ' + String(error));
  app.exit(1);
});

app.on('window-all-closed', () => app.quit());
