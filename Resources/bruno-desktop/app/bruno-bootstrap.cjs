'use strict';
// Electron-OHOS entry for the Bruno shell. Bruno is local-first and needs no
// account. Two adaptations for the OHOS runtime:
//  1. stub @lydell/node-pty (its native addon cannot be dlopen'd from the
//     HAP's read-only bundle; only the in-app terminal is affected), and
//  2. hand the host PATH/HOME to any child processes Bruno spawns.

const fs = require('node:fs');
const path = require('node:path');
const Module = require('node:module');
const { app } = require('electron');

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}

const vendorDir = path.join(process.resourcesPath, 'vendor');
const vendor = fs.existsSync(vendorDir) ? vendorDir : path.join(process.resourcesPath, 'vendor.asar');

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

function hostConfig() {
  try {
    return JSON.parse(fs.readFileSync(path.join(__dirname, 'host-config.json'), 'utf8'));
  } catch (_) {
    return {};
  }
}
const cleanedHostEnv = hostSpawnEnv(process.env, { bundleLibraryDirs: [path.dirname(process.execPath)] });
for (const key of ['HOME', 'TMPDIR', 'XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME', 'LD_LIBRARY_PATH']) {
  if (cleanedHostEnv[key] === undefined) delete process.env[key];
  else process.env[key] = cleanedHostEnv[key];
}
const config = hostConfig();
if (typeof config.path === 'string' && config.path) process.env.PATH = config.path;
if (typeof config.home === 'string' && config.home) process.env.HOME = config.home;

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

const vendorPackage = require(path.join(vendor, 'package.json'));
if (vendorPackage.version !== require(path.join(__dirname, 'package.json')).version) {
  throw new Error('bruno: vendor version does not match shell version');
}
app.setAppPath(vendor);
require(path.join(vendor, vendorPackage.main || 'src/index.js'));
