'use strict';
// Electron-OHOS entry for the Bruno shell. Bruno is local-first and needs no
// account. Two adaptations for the OHOS runtime:
//  1. stub @lydell/node-pty (its native addon cannot be dlopen'd from the
//     HAP's read-only bundle; only the in-app terminal is affected), and
//  2. hand the host PATH/HOME to any child processes Bruno spawns.

const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const Module = require('node:module');
const { app } = require('electron');

// Startup trace: append-only, wall-clock offsets from module load plus CPU
// time, written to the host-visible cache so the packing side can read it.
// Temporary diagnostic instrumentation for the ~9s cold-start investigation.
const tracePath = path.join(os.homedir(), '.cache', 'bruno-desktop', 'startup-trace.txt');
const TRACE_T0 = Date.now();
function trace(mark) {
  try {
    const cpu = process.cpuUsage();
    fs.mkdirSync(path.dirname(tracePath), { recursive: true });
    fs.appendFileSync(tracePath,
      mark + ' wall=' + (Date.now() - TRACE_T0) + 'ms cpu=' +
      ((cpu.user + cpu.system) / 1000).toFixed(0) + 'ms\n');
  } catch (_) {}
}
trace('bootstrap entry');

trace('shell requires done (electron, fs, path, module, os)');
const vendor = path.join(process.resourcesPath, 'vendor.asar');

// node-pty's glibc addon cannot load under the app sandbox. Replace the module
// with a minimal stub so Bruno's main process initialises; terminal features
// degrade gracefully while the API client works fully.
const originalLoad = Module._load;
Module._load = function (request, parent, isMain) {
  if (request === '@lydell/node-pty') {
    const unavailable = () => { throw new Error('bruno: terminal unavailable on OpenHarmony'); };
    return { spawn: unavailable, fork: unavailable, createTerminal: unavailable,
             open: unavailable, Terminal: function () { unavailable(); } };
  }
  return originalLoad.call(this, request, parent, isMain);
};
trace('node-pty stub installed');

function hostConfig() {
  try {
    return JSON.parse(fs.readFileSync(path.join(__dirname, 'host-config.json'), 'utf8'));
  } catch (_) {
    return {};
  }
}
const config = hostConfig();
if (typeof config.path === 'string' && config.path) process.env.PATH = config.path;
if (typeof config.home === 'string' && config.home) process.env.HOME = config.home;
trace('host config applied');

// Bruno (and its bundled libs) branch on `process.platform === 'linux'` for
// frameless windows, in-app caption-button handlers, and Unix behaviour.
// Electron-OHOS reports 'openharmony', which no vendor code recognises: it
// grew a second (native) set of window buttons, ignored clicks on its own, and
// left other platform checks on their fallback branches.
//
// Measured on this target: the vendor has 166 process.platform checks, all
// comparing against darwin/linux/win32 (none against openharmony), and Node's
// built-ins (path/os/fs/child_process) behave identically when platform is
// presented as linux. So present linux once, for the whole Bruno process: it
// covers every one of those checks and survives vendor version bumps, unlike
// patching a single source line.
Object.defineProperty(process, 'platform', { value: 'linux', configurable: true });
trace('platform presented as linux');

trace('about to require vendor main (sync)');
// Node 24 compile cache: vendor main's require is ~3.5s of CPU-bound
// compilation+execution; caching the compilation removes the compile share on
// every subsequent cold start. No-op on runtimes without the API.
try {
  const cacheResult = Module.enableCompileCache(path.join(app.getPath('userData'), 'compile-cache'));
  trace('compile cache: ' + (cacheResult && cacheResult.status));
} catch (error) {
  trace('compile cache unavailable: ' + String((error && error.message) || error));
}
const vendorPackage = require(path.join(vendor, 'package.json'));
if (vendorPackage.version !== require(path.join(__dirname, 'package.json')).version) {
  throw new Error('bruno: vendor version does not match shell version');
}
app.setAppPath(vendor);
trace('about to require vendor main entry');
require(path.join(vendor, vendorPackage.main || 'src/index.js'));
trace('vendor main returned (sync require complete)');

app.whenReady().then(() => trace('app ready'));
app.on('browser-window-created', () => trace('browser window created'));
app.on('web-contents-created', (_event, contents) => {
  contents.on('did-finish-load', () => trace('web-contents did-finish-load url=' + contents.getURL()));
});
