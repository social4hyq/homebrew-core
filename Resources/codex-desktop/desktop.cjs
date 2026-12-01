const { app, systemPreferences } = require('electron');
const fs = require('node:fs');
const raw = require('original-fs');
const path = require('node:path');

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

// Apply the OHOS system HTTP proxy via the ArkTS bridge (setAppHttpProxy).
// Electron's own proxy APIs are not wired up in Electron-OHOS.
function applySystemProxy() {
  let applied = false;
  const tryApply = (n) => {
    if (applied || n <= 0) return;
    try {
      systemPreferences.callArkTSFunction('EtsBridge.ApplySystemProxy', 'void', []);
      applied = true;
      console.log('[system-proxy] applied');
    } catch (e) {
      setTimeout(() => tryApply(n - 1), 300);
    }
  };
  tryApply(20);
}

function launchDesktop({ root, runtime, pins, host, onWindowReady }) {
  const installed = JSON.parse(fs.readFileSync(path.join(__dirname, 'host-install.json'), 'utf8'));
  const hostEnv = { ...host, ...installed };
  const { directory, archive, version } = desktopPayload(runtime, pins);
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
  };
  raw.writeFileSync(path.join(shims, 'chatgpt-host-config.json'), JSON.stringify(config), { mode: 0o600 });
  if (hostEnv.proxy) {
    const proxy = { HTTP_PROXY: hostEnv.proxy, HTTPS_PROXY: hostEnv.proxy, http_proxy: hostEnv.proxy,
      https_proxy: hostEnv.proxy, NO_PROXY: 'localhost,127.0.0.1,::1', no_proxy: 'localhost,127.0.0.1,::1' };
    Object.assign(process.env, proxy, { NODE_USE_ENV_PROXY: '1' });
    const directory = path.join(home, '.config/codex-app');
    raw.mkdirSync(directory, { recursive: true, mode: 0o700 });
    raw.writeFileSync(path.join(directory, 'env.json'), JSON.stringify(proxy), { mode: 0o600 });
    app.commandLine.appendSwitch('proxy-server', hostEnv.proxy);
  }
  Object.assign(process.env, { HOME: home, CODEX_HOME: codexHome, CODEX_CLI_PATH: hostEnv.codex, TMPDIR: temp,
    XDG_CONFIG_HOME: path.join(home, '.config'), XDG_CACHE_HOME: path.join(home, '.cache'),
    XDG_DATA_HOME: path.join(home, '.local/share'), XDG_STATE_HOME: path.join(home, '.local/state') });
  applySystemProxy();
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
  app.on('browser-window-created', (_event, window) => {
    const contents = window.webContents;
    contents.on('preload-error', (_event, _file, error) => console.error('[codex-import] desktop preload:', error.message));
    window.once('ready-to-show', () => {
      if (contents.getURL().startsWith('app://')) onWindowReady();
    });
  });
  console.log(`[codex-import] Starting imported ChatGPT desktop ${app.getVersion()}`);
  require(path.join(archive, entry));
}

module.exports = { launchDesktop };
