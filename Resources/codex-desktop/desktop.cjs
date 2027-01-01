const { app, systemPreferences } = require('electron');
const fs = require('node:fs');
const { randomUUID } = require('node:crypto');
const raw = require('original-fs');
const path = require('node:path');
const { setTimeout: delay } = require('node:timers/promises');
const { prepareRendererArchive } = require('./import.cjs');

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}

const entry = '.vite/build/early-bootstrap.js';

function desktopPayload(runtime, pins) {
  const { sha256 } = JSON.parse(raw.readFileSync(path.join(runtime, 'active.json'), 'utf8'));
  const pin = pins.find(item => item.sha256 === sha256);
  if (!pin) throw new Error('当前组件版本不在支持范围内。');
  const directory = path.join(runtime, pin.sha256);
  const archive = path.join(directory, 'app/vendor.asar');
  const metadata = JSON.parse(fs.readFileSync(path.join(archive, 'package.json'), 'utf8'));
  if (metadata.name !== 'openai-codex-electron' || metadata.version !== pin.version || metadata.main !== entry) {
    throw new Error('导入组件的入口不匹配。');
  }
  fs.accessSync(path.join(archive, entry), fs.constants.R_OK);
  return { directory, archive, version: metadata.version };
}

// The ArkTS bridge applies the proxy to WebEngine. The CLI's HTTP client
// needs the same settings in its environment before the app server starts.
async function readSystemProxy(signal) {
  while (!signal.aborted) {
    try {
      const result = await systemPreferences.callArkTSFunction('EtsBridge.ReadCodexSystemProxy', 'string', []);
      if (result?.value) return JSON.parse(result.value);
    } catch {
      // The binding may not be ready at process startup.
    }
    if (!signal.aborted) await delay(100, undefined, { signal });
  }
}

async function systemProxy() {
  const controller = new AbortController();
  let timer;
  const timeout = new Promise(resolve => { timer = setTimeout(resolve, 2000); });
  try {
    return await Promise.race([readSystemProxy(controller.signal), timeout]);
  } finally {
    clearTimeout(timer);
    controller.abort();
  }
}

function proxyEnvironment(explicit, system) {
  const exclusions = ['localhost', '127.0.0.1', '::1'];
  let address = explicit;
  if (!address && system?.host && Number.isInteger(system.port) && system.port > 0 && system.port <= 65535) {
    const systemExclusions = Array.isArray(system.exclusionList)
      ? system.exclusionList.map(host => host.trim()).filter(Boolean) : [];
    if (systemExclusions.length === 1 && systemExclusions[0] === '*') return null;
    exclusions.push(...systemExclusions.filter(host => host !== '*'));
    const host = system.host.includes(':') && !system.host.startsWith('[') ? `[${system.host}]` : system.host;
    const url = URL.parse(`http://${host}:${system.port}`);
    if (!url || url.username || url.password || url.pathname !== '/' || url.search || url.hash) return null;
    if (system.username && system.password) {
      url.username = system.username;
      url.password = system.password;
    }
    address = url.href.slice(0, -1);
  }
  if (!address) return null;
  const bypass = [...new Set(exclusions)].join(',');
  return { HTTP_PROXY: address, HTTPS_PROXY: address, http_proxy: address, https_proxy: address,
    NO_PROXY: bypass, no_proxy: bypass };
}

function launchDesktop({ root, runtime, pins, host, onWindowReady }) {
  const cleanedParentEnv = hostSpawnEnv(process.env, { bundleLibraryDirs: [path.dirname(process.execPath)] });
  for (const key of ['HOME', 'TMPDIR', 'XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME', 'LD_LIBRARY_PATH']) {
    if (cleanedParentEnv[key] === undefined) delete process.env[key];
    else process.env[key] = cleanedParentEnv[key];
  }
  const installed = require('./runtime-paths.cjs')(root);
  const hostEnv = { ...host, ...installed, codex: installed.codexCli || host.codex };
  const { directory, archive, version } = desktopPayload(runtime, pins);
  // The vendor resolves its renderer ASAR next to the main ASAR.
  prepareRendererArchive(directory);
  const state = path.join(root, 'isolated-desktop');
  const home = path.join(state, 'home');
  const codexHome = path.join(state, 'codex');
  const userData = path.join(state, 'electron');
  const temp = path.join(state, 'tmp');
  const shims = path.join(state, 'compat');
  for (const dir of [home, codexHome, userData, temp, shims]) raw.mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (const name of raw.readdirSync(path.join(__dirname, 'compat'))) {
    raw.copyFileSync(path.join(__dirname, 'compat', name), path.join(shims, name));
  }
  const absolute = (label, value) => {
    if (typeof value !== 'string' || !path.isAbsolute(value)) {
      throw new Error(`invalid host config: ${label}`);
    }
    return value;
  };
  const config = {
    home,
    hostHome: absolute('hostHome', hostEnv.hostHome),
    codexHome,
    codexCli: absolute('codexCli', hostEnv.codex),
    nodeCli: absolute('nodeCli', hostEnv.nodeCli),
    nodePtyDir: absolute('nodePtyDir', hostEnv.nodePtyDir),
    path: hostEnv.path,
    quitRun: randomUUID(),
  };
  raw.writeFileSync(path.join(shims, 'chatgpt-host-config.json'), JSON.stringify(config), { mode: 0o600 });
  const proxyFile = path.join(shims, 'system-proxy.json');
  raw.rmSync(proxyFile, { force: true });
  const writeProxy = (proxy) => {
    if (proxy) Object.assign(process.env, proxy, { NODE_USE_ENV_PROXY: '1' });
    const temporary = `${proxyFile}.tmp`;
    raw.writeFileSync(temporary, JSON.stringify(proxy ?? {}), { mode: 0o600 });
    raw.renameSync(temporary, proxyFile);
  };
  if (hostEnv.proxy) {
    writeProxy(proxyEnvironment(hostEnv.proxy));
    app.commandLine.appendSwitch('proxy-server', hostEnv.proxy);
  }
  // The vendor registers Electron schemes synchronously, before app readiness.
  // Its app-server bridge waits for this file before spawning the CLI.
  void systemProxy().then(system => {
    if (!hostEnv.proxy) writeProxy(proxyEnvironment(undefined, system));
  }).catch(() => {});
  Object.assign(process.env, { HOME: home, CODEX_HOME: codexHome, CODEX_CLI_PATH: hostEnv.codex, TMPDIR: temp,
    XDG_CONFIG_HOME: path.join(home, '.config'), XDG_CACHE_HOME: path.join(home, '.cache'),
    XDG_DATA_HOME: path.join(home, '.local/share'), XDG_STATE_HOME: path.join(home, '.local/state') });
  app.setPath('appData', state);
  app.setPath('userData', userData);
  app.setPath('temp', temp);
  if (typeof app.setAsDefaultProtocolClient === 'function') {
    const register = app.setAsDefaultProtocolClient.bind(app);
    app.setAsDefaultProtocolClient = (scheme, ...args) => scheme === 'codex' && register(scheme, ...args);
  }
  Object.defineProperty(process, 'resourcesPath', { value: directory, configurable: true });
  require(path.join(shims, 'owl-compat.cjs'));
  app.setAppPath(archive);
  // Electron initialized the version from the importer before handing off to this archive.
  app.setVersion(version);
  let trayWindow;
  const officialIcon = path.join(directory, 'icon-chatgpt.png');
  app.on('browser-window-created', (_event, window) => {
    const applyOfficialChrome = () => {
      if (window.isDestroyed()) return;
      if (raw.existsSync(officialIcon) && typeof window.setIcon === 'function') {
        try { window.setIcon(officialIcon); } catch {}
      }
      try {
        const cur = window.getTitle();
        if (!cur || cur === 'Hybrora GPT') window.setTitle('ChatGPT');
      } catch {}
    };
    window.once('ready-to-show', applyOfficialChrome);
    window.once('show', () => {
      applyOfficialChrome();
      setTimeout(applyOfficialChrome, 200).unref();
    });
    const contents = window.webContents;
    contents.on('preload-error', (_event, _file, error) => console.error('[codex-import] desktop preload:', error.message));
    window.once('ready-to-show', () => {
      if (!contents.getURL().startsWith('app://')) return;
      if (!trayWindow || trayWindow.isDestroyed()) {
        trayWindow = window;
        // Route tray Quit to vendor's app.quit() so vendor's own quit guard is
        // the only prompt (matching menu Quit on macOS), never a server-alive one.
        require('./window-tray.cjs').attachWindowTray(window, 'Hybrora GPT', () => app.quit());
      }
      onWindowReady();
    });
  });
  console.log(`[codex-import] Starting imported ChatGPT desktop ${app.getVersion()}`);
  require(path.join(archive, entry));
}

module.exports = { launchDesktop, proxyEnvironment };
