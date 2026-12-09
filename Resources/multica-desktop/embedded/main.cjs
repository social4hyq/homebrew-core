'use strict';
// Self-contained Multica desktop shell.
//
// Upstream's desktop talks to a host-side Go bridge over authenticated
// loopback HTTP, and that bridge drives the host `multica` CLI. This entry
// removes both host dependencies: the bridge and the CLI ship as signed
// executables under libs/arm64-v8a (staged by Resources/multica-desktop/
// app-package.json), the bridge is started inside the app sandbox, and the
// upstream main bundle is loaded unchanged once the sandbox pairing file
// exists. Upstream reads the pairing file from the read-only app resources,
// so readFileSync is redirected to the sandbox copy just before loading it.
const { spawn } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');
const { app, BrowserWindow, dialog } = require('electron');

// Executables live next to the Electron engine binary (libs/<abi>/).
const libs = path.dirname(process.execPath);
const bridgePath = path.join(libs, 'multica-desktop-bridge.bin');
const cliPath = path.join(libs, 'multica.bin');
const upstreamMain = path.join(__dirname, 'out', 'main', 'index.js');

const home = app.getPath('userData');
const multicaHome = path.join(home, '.multica');
const bridgeConfig = path.join(multicaHome, 'desktop-bridge.json');
const appBridgeConfig = path.join(app.getAppPath(), 'desktop-bridge.json');
const logPath = path.join(home, 'multica-desktop.log');

const sandboxDirs = [
  home,
  multicaHome,
  path.join(home, 'tmp'),
  path.join(home, 'cache'),
  path.join(home, 'cache', 'multica-agent'),
  path.join(home, 'config'),
  path.join(home, 'data'),
  path.join(home, 'state'),
];
for (const dir of sandboxDirs) {
  try { fs.mkdirSync(dir, { recursive: true, mode: 0o700 }); } catch {}
}

// The app sandbox starts with its own PATH and does not see the Homebrew
// prefix the host installed git and the agent CLIs into, so the host bin dir
// is added to the bridge PATH and HOMEBREW_PREFIX points brew-installed
// wrappers at that same prefix. The app's own bridge and CLI are bundled.
// Harmonybrew lives under the user's home today; a future system-wide
// install uses /opt/harmonybrew, so probe both and use whichever one
// actually contains brew.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => fs.existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');

function logLine(line) {
  try {
    fs.appendFileSync(logPath, `[shell] ${new Date().toISOString()} ${line}\n`);
  } catch {}
}

function tail(bytes) {
  try {
    const size = fs.statSync(logPath).size;
    const length = Math.min(size, bytes);
    const buffer = Buffer.alloc(length);
    const fd = fs.openSync(logPath, 'r');
    fs.readSync(fd, buffer, 0, length, size - length);
    fs.closeSync(fd);
    return buffer.toString('utf8');
  } catch {
    return '';
  }
}

let bridge = null;

function stopBridge() {
  if (bridge && !bridge.killed) bridge.kill();
}

const quitWindow = () => BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0];
const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Multica', getWindow: quitWindow,
  showWindow: () => quitWindow()?.show(),
  running: () => Boolean(bridge?.pid && bridge.exitCode === null && bridge.signalCode === null && !bridge.killed),
  quit: () => app.quit(),
});
app.on('multica-shell-quit-request', () => void quit.confirmQuit(() => {
  stopBridge();
  app.exit(0);
}));

function startBridge() {
  const env = {
    ...process.env,
    HOME: home,
    TMPDIR: path.join(home, 'tmp'),
    XDG_CONFIG_HOME: path.join(home, 'config'),
    XDG_DATA_HOME: path.join(home, 'data'),
    XDG_STATE_HOME: path.join(home, 'state'),
    XDG_CACHE_HOME: path.join(home, 'cache'),
    MULTICA_AGENT_TEMP_BASE: path.join(home, 'cache', 'multica-agent'),
    PATH: [libs, hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
    HOMEBREW_PREFIX: hostPrefix,
    SHELL: '/bin/sh',
  };
  logLine(`spawn ${bridgePath} --home ${multicaHome} --cli ${cliPath}`);
  bridge = spawn(bridgePath, ['--home', multicaHome, '--cli', cliPath], {
    env,
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  for (const [name, stream] of [['stdout', bridge.stdout], ['stderr', bridge.stderr]]) {
    if (!stream) continue;
    stream.on('data', (chunk) => {
      try { fs.appendFileSync(logPath, chunk); } catch {}
    });
    stream.on('end', () => logLine(`${name} closed`));
  }
  bridge.on('error', (error) => logLine(`bridge spawn error: ${error.code || error.message}`));
  bridge.on('exit', (code, signal) => {
    logLine(`bridge exited: ${code === null ? signal : code}`);
    bridge = null;
  });
}

// The bridge creates the pairing file before it starts listening; wait until
// it is present and valid so the upstream main reads a usable port/secret on
// its first daemon call.
async function waitForConfig(timeoutMs) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const config = JSON.parse(fs.readFileSync(bridgeConfig, 'utf8'));
      if (Number.isInteger(config.port) && config.port > 0 &&
          typeof config.secret === 'string' && config.secret.length >= 32) {
        return true;
      }
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return false;
}

// Upstream's configureHost reads <appPath>/desktop-bridge.json. The app
// resources are read-only, so serve that one path from the sandbox. The
// upstream bundle resolves fs.readFileSync at call time, which makes this
// redirect effective for its lazy config reads.
function redirectBridgeConfig() {
  const original = fs.readFileSync;
  fs.readFileSync = function readFileSync(file, ...args) {
    if (typeof file === 'string' && path.resolve(file) === appBridgeConfig) {
      return original.call(fs, bridgeConfig, ...args);
    }
    return original.call(fs, file, ...args);
  };
}

const complete = fs.existsSync(bridgePath) && fs.existsSync(cliPath) && fs.existsSync(upstreamMain);

(async () => {
  if (complete) {
    startBridge();
    if (await waitForConfig(15_000)) {
      redirectBridgeConfig();
      logLine('sandbox bridge pairing is ready');
    } else {
      logLine('bridge did not produce a pairing file; continuing without it');
    }
  } else {
    logLine('packaged runtime incomplete: missing bundled bridge, CLI or upstream main');
  }
  // Load the original application either way: its UI reports bridge/daemon
  // failures, which is more useful than a blank window.
  require(upstreamMain);
})().catch((error) => {
  logLine(`startup failed: ${error && error.stack ? error.stack : String(error)}`);
  console.error(`MULTICA_DESKTOP startup failed\n${tail(6000)}`);
  app.exit(1);
});

app.on('will-quit', (event) => {
  if (!event.defaultPrevented && !quit.guard(event)) stopBridge();
});
