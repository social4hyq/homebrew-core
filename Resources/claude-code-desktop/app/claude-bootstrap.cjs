'use strict';

// OpenHarmony Claude Desktop shell. The installer injects a per-host config
// into the signed HAP (see claude-host-config.json). With the local ACL profile
// the Electron process can spawn the imported Claude Code CLI launcher
// directly; there is no separately started daemon and no manually exchanged
// token.
const { app, BrowserWindow, dialog, session, Tray, webContents } = require('electron');
const path = require('node:path');
const fs = require('node:fs');
const pin = require('./vendor.json');
const claudeConfig = require('./claude-ohos-config.cjs');
let hostConfig;
try {
  hostConfig = require('./claude-host-config.json');
} catch (error) {
  if (error.code !== 'MODULE_NOT_FOUND') throw error;
  hostConfig = require('./claude-host-config.cjs')(app, __dirname);
}

// The OHOS Electron shell exposes appData as an unsupported path. The official
// main process reads it during startup, so map it to the app's private userData
// directory before loading the vendor entry point.
const privateDataBase = app.getPath('userData');
if (typeof privateDataBase !== 'string' || !path.isAbsolute(privateDataBase)) {
  throw new Error('Electron did not provide a private userData path');
}
fs.mkdirSync(privateDataBase, { recursive: true, mode: 0o700 });
app.setPath('appData', privateDataBase);
const vendor = path.join(process.resourcesPath, 'vendor.asar');
app.setVersion(pin.version);
// shell.cjs builds the fallback before the vendor version is known, so the UA
// carried the Electron version (40.1.0). claude.ai selects the desktop sign-in
// document from the Claude version, not the Electron version.
if (typeof app.userAgentFallback === 'string') {
  const chromium = process.versions.chrome || '130.0.0.0';
  const electron = String(process.versions.electron || '40.0.0')
    .replace(/^v/, '')
    .replace(/-.*$/, '');
  app.userAgentFallback = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ' +
    `AppleWebKit/537.36 (KHTML, like Gecko) Claude/${pin.version} ` +
    `Chrome/${chromium} Electron/${electron} Safari/537.36`;
}

function requireAbsolute(value, label) {
  if (typeof value !== 'string' || !path.isAbsolute(value)) {
    throw new Error(`invalid host config: ${label} must be an absolute path`);
  }
  return value;
}

const hostHome = requireAbsolute(hostConfig.home, 'home');
const launcher = requireAbsolute(hostConfig.claude, 'claude');
const libraries = typeof process.execPath === 'string' && path.isAbsolute(process.execPath)
  ? path.dirname(process.execPath)
  : '/system/bin';
const hostPath = typeof hostConfig.path === 'string' && hostConfig.path.length
  ? hostConfig.path
  : `${libraries}:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`;
const hostXdg = hostConfig.xdg && typeof hostConfig.xdg === 'object' ? hostConfig.xdg : {};
const hostConfigDir = typeof hostConfig.claudeConfigDir === 'string' && path.isAbsolute(hostConfig.claudeConfigDir)
  ? hostConfig.claudeConfigDir
  : path.join(hostHome, '.claude');
if (typeof app.setAsDefaultProtocolClient === 'function') {
  const register = app.setAsDefaultProtocolClient.bind(app);
  app.setAsDefaultProtocolClient = (scheme, ...args) => scheme === 'claude' && register(scheme, ...args);
}
// The default folder is the one a terminal's `claude` uses without any variable, and
// then its global state (user-scope MCP servers, workspace trust) is ~/.claude.json,
// not ~/.claude/.claude.json, which the CLI uses once CLAUDE_CONFIG_DIR is set.
// So the child gets the variable only for a folder that is not the default.
const hostDefaultConfigDir = path.join(hostHome, '.claude');
// The main process uses the same folder when the app may (see claude-ohos-config.cjs).
const appPaths = claudeConfig.configureClaudeConfigDir(app, process.env, { hostConfigDir, defaultConfigDir: hostDefaultConfigDir });

// Code Desktop's manager consumes this override when resolving its local CLI.
// Only the spawned CLI receives host HOME/PATH/config: Electron itself keeps
// all cookies and app state inside its private userData directory.
process.env.CLAUDE_CODE_LOCAL_BINARY = launcher;

const childProcess = require('node:child_process');
const originalSpawn = childProcess.spawn;
const originalExecFile = childProcess.execFile;
const originalFork = childProcess.fork;
const diagnosticFile = path.join(app.getPath('userData'), 'claude-code-launch-diagnostics.txt');
const activeChildren = new Set();
let failureDialogShown = false;

function writeDiagnostic(line) {
  try { fs.appendFileSync(diagnosticFile, `${new Date().toISOString()} ${line}\n`, { encoding: 'utf8', mode: 0o600 }); } catch {}
  // Diagnostics intentionally contain only fixed labels, status codes, and
  // access categories. Never log argv, prompt text, environment, or stderr.
  try { console.warn(`[claude-code-diagnostic] ${line}`); } catch {}
}

function stderrClass(text) {
  if (/permission denied|eacces/i.test(text)) return 'permission-denied';
  if (/no such file|enoent/i.test(text)) return 'file-not-found';
  if (/shared object|cannot load|loader/i.test(text)) return 'runtime-loader';
  if (/unsupported platform/i.test(text)) return 'unsupported-platform';
  return 'other-stderr';
}

function isClaudeCommand(command) {
  if (typeof command !== 'string') return false;
  const base = path.basename(command);
  return command === launcher || /^claude(?:$|[-.])/i.test(base);
}

function optionIndex(args) {
  return args.findIndex(value => value && typeof value === 'object' && !Array.isArray(value));
}

function hostEnvironment(inherited = process.env) {
  const env = { ...inherited };
  env.HOME = hostHome;
  delete env.HOMEBREW_PREFIX;
  env.PATH = hostPath;
  if (hostConfigDir === hostDefaultConfigDir) delete env.CLAUDE_CONFIG_DIR;
  else env.CLAUDE_CONFIG_DIR = hostConfigDir;
  // Keep temporary state on the app's local filesystem; do not inherit the
  // host terminal's sandbox-local XDG/TMPDIR values.
  env.TMPDIR = appPaths.tempDir;
  env.CLAUDE_CODE_TMPDIR = appPaths.tempDir;
  for (const [configKey, envKey] of [['config', 'XDG_CONFIG_HOME'], ['data', 'XDG_DATA_HOME'], ['state', 'XDG_STATE_HOME']]) {
    const value = hostXdg[configKey];
    if (typeof value === 'string' && value.length) env[envKey] = value;
    else delete env[envKey];
  }
  return env;
}

function hostLaunchArgs(args) {
  const cloned = args.slice();
  let index = optionIndex(cloned);
  if (index < 0) {
    // Node child_process signatures accept either args+options or options
    // alone. Preserve an existing positional args array when adding options.
    if (cloned.length && Array.isArray(cloned[0])) cloned.push({});
    else { cloned.unshift([]); cloned.push({}); }
    index = cloned.length - 1;
  }
  const original = cloned[index];
  const env = hostEnvironment(original.env || process.env);
  cloned[index] = { ...original, env };
  return cloned;
}

function spawnCwd(args) {
  const index = optionIndex(args);
  return index < 0 ? undefined : args[index]?.cwd;
}

function checkSpawnCwd(options) {
  const cwd = options?.cwd;
  if (typeof cwd !== 'string' || cwd === '') return 'cwd=default';
  try {
    const info = fs.statSync(cwd);
    if (!info.isDirectory()) return 'cwd=not-directory';
    const access = {};
    for (const [label, mode] of [['read', fs.constants.R_OK], ['write', fs.constants.W_OK], ['execute', fs.constants.X_OK]]) {
      try { fs.accessSync(cwd, mode); access[label] = 'true'; }
      catch (error) { access[label] = typeof error?.code === 'string' ? error.code : 'denied'; }
    }
    return `cwd=directory,read=${access.read},write=${access.write},execute=${access.execute}`;
  } catch (error) {
    const code = typeof error?.code === 'string' ? error.code : 'unknown';
    return `cwd-check=${code}`;
  }
}

function showFailure(detail) {
  if (failureDialogShown) return;
  failureDialogShown = true;
  app.whenReady().then(() => dialog.showMessageBox({
    type: 'warning',
    title: 'Hybrora CC 无法启动',
    message: 'Hybrora CC 无法启动 Claude Code 子进程。',
    detail: `${detail}\n请确认已通过 Hybrora CC 导入器完成 Claude Code CLI 导入，并在安装时授予的 ACL 权限仍有效。脱敏诊断保存在应用私有数据目录。`,
    buttons: ['关闭'], defaultId: 0, cancelId: 0,
  })).catch(() => {});
}

function monitorChild(child, command, args) {
  if (!child || typeof child.once !== 'function') return child;
  const label = command === launcher ? 'imported-claude' : path.basename(command).slice(0, 80);
  const cwdState = checkSpawnCwd({ cwd: spawnCwd(args) });
  writeDiagnostic(`launch-attempt command=${label} ${cwdState}`);
  activeChildren.add(child);
  child.once('error', error => {
    activeChildren.delete(child);
    const code = typeof error?.code === 'string' ? error.code : 'unknown';
    writeDiagnostic(`spawn-error code=${code}`);
    showFailure(`command=${label}, spawn error: ${code}, ${cwdState}`);
  });
  let stderrKind = 'no-stderr';
  if (child.stderr) child.stderr.on('data', chunk => { stderrKind = stderrClass(chunk.toString('utf8')); });
  child.once('close', (code, signal) => {
    activeChildren.delete(child);
    writeDiagnostic(`process-close code=${code === null ? 'null' : code} signal=${signal || 'none'} stderr=${stderrKind}`);
    // The OHOS compatibility shim can translate a terminated child into exit
    // code 143 instead of exposing SIGTERM. Claude Desktop starts replacement
    // CLI children during session initialization; don't show a fatal startup
    // dialog when another host CLI child is still running successfully.
    const replacedByActiveChild = code === 143 && !signal && activeChildren.size > 0;
    if (code !== 0 && !replacedByActiveChild) {
      showFailure(`command=${label}, exit=${code === null ? 'unknown' : code}, signal=${signal || 'none'}, stderr=${stderrKind}, ${cwdState}`);
    }
  });
  return child;
}

for (const [name, original] of [['spawn', originalSpawn], ['execFile', originalExecFile], ['fork', originalFork]]) {
  childProcess[name] = function(command, ...args) {
    const forwarded = isClaudeCommand(command) ? hostLaunchArgs(args) : args;
    const child = original.call(this, command, ...forwarded);
    return isClaudeCommand(command) ? monitorChild(child, command, forwarded) : child;
  };
}

function quitWindow() {
  return BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0];
}

const quit = require('./quit-confirmation.cjs').createQuitConfirmation({
  dialog, name: 'Hybrora CC',
  // The vendor keeps CLI children alive across turns. Their presence indicates
  // ownership, but does not tell us how many tasks are currently running.
  running: () => [...activeChildren].some(child => child.pid && child.exitCode === null && child.signalCode === null),
  getWindow: quitWindow,
  showWindow: () => quitWindow()?.show(),
});
app.on('will-quit', () => {
  for (const child of activeChildren) {
    if (child.exitCode === null && child.signalCode === null) {
      try { child.kill('SIGTERM'); } catch {}
    }
  }
});

// Read-only launcher probe: no auth, workspace, or user content is accessed.
try {
  fs.accessSync(launcher, fs.constants.X_OK);
  writeDiagnostic('startup-launcher-check imported-claude-launcher=executable');
} catch (error) {
  writeDiagnostic(`startup-launcher-check imported-claude-launcher=${typeof error?.code === 'string' ? error.code : 'denied'}`);
}

function verifyHostClaudeCLI() {
  if (hostConfig.preflightCli !== true) return;
  let child;
  let stdout = '';
  let stderrKind = 'no-stderr';
  try {
    child = originalSpawn.call(childProcess, launcher, ['--version'], {
      cwd: hostHome,
      env: hostEnvironment(process.env),
      stdio: ['ignore', 'pipe', 'pipe'],
    });
  } catch (error) {
    writeDiagnostic(`startup-cli-probe spawn-error=${typeof error?.code === 'string' ? error.code : 'unknown'}`);
    return;
  }
  const timer = setTimeout(() => {
    try { child.kill('SIGKILL'); } catch {}
    writeDiagnostic('startup-cli-probe timeout');
  }, 15000);
  timer.unref?.();
  child.stdout?.on('data', chunk => { stdout = (stdout + chunk.toString('utf8')).slice(-256); });
  child.stderr?.on('data', chunk => { stderrKind = stderrClass(chunk.toString('utf8')); });
  child.once('error', error => {
    clearTimeout(timer);
    writeDiagnostic(`startup-cli-probe spawn-error=${typeof error?.code === 'string' ? error.code : 'unknown'}`);
  });
  child.once('close', (code, signal) => {
    clearTimeout(timer);
    const version = /\b\d+\.\d+\.\d+\b/.exec(stdout)?.[0] || 'unknown';
    writeDiagnostic(`startup-cli-probe version=${version} exit=${Number.isInteger(code) ? code : 'unknown'} signal=${signal || 'none'} stderr=${stderrKind}`);
  });
}
verifyHostClaudeCLI();

app.setAppPath(vendor);
// The vendor's main tray uses the application name as its tooltip. Other
// trays belong to artifacts and have their own labels and click handlers.
const mainTrays = new WeakSet();
const setTrayToolTip = Tray.prototype.setToolTip;
Tray.prototype.setToolTip = function (text) {
  if (text !== app.getName()) return setTrayToolTip.call(this, text);
  if (!mainTrays.has(this)) {
    mainTrays.add(this);
    this.on('click', () => app.emit('activate', {}, false));
  }
  return setTrayToolTip.call(this, 'Hybrora CC');
};
const setTrayMenu = Tray.prototype.setContextMenu;
const guardedQuitItems = new WeakSet();
Tray.prototype.setContextMenu = function (menu) {
  // The pinned vendor builds its localized Quit command as the last item in
  // the main tray menu. Ask before calling it so its own shutdown handlers
  // do not start closing sessions or hiding windows while our dialog is open.
  const item = mainTrays.has(this) && menu?.items?.at(-1);
  if (item && typeof item.click === 'function' && !guardedQuitItems.has(item)) {
    const click = item.click;
    guardedQuitItems.add(item);
    item.click = function (...args) { void quit.confirmQuit(() => click.apply(this, args)); };
  }
  return setTrayMenu.call(this, menu);
};
require('./claude-launch-bridge.cjs').startClaudeLaunchBridge();
const googleAuth = require('./claude-google-auth.cjs');
googleAuth.installBeforeVendorLoad({ app, session, webContents });
const desktopSignin = require('./claude-desktop-signin.cjs');
desktopSignin.installDesktopSignin({ app, session, webContents });
if (typeof app.on === 'function') {
  app.on('ready', () => writeDiagnostic('lifecycle app-ready'));
  app.on('browser-window-created', () => writeDiagnostic('lifecycle browser-window-created'));
  app.on('web-contents-created', () => writeDiagnostic('lifecycle web-contents-created'));
}
if (typeof app.whenReady === 'function') {
  void app.whenReady().then(() => writeDiagnostic('lifecycle app-when-ready'));
}
if (typeof app.setPath === 'function') {
  // On HarmonyOS Electron, overriding 'exe' breaks Chromium's DIR_EXE/FILE_EXE
  // lookup (e.g. ResourceBundle pak resolution) and triggers SIGTRAP before ready.
  const originalSetPath = app.setPath.bind(app);
  app.setPath = (name, value) => {
    if (name === 'exe') {
      writeDiagnostic('ignored-set-path-exe');
      return;
    }
    return originalSetPath(name, value);
  };
}
writeDiagnostic('lifecycle loading-vendor');
require(path.join(vendor, require(path.join(vendor, 'package.json')).main));
writeDiagnostic('lifecycle loaded-vendor');
googleAuth.installAfterVendorLoad({ app, webContents });
