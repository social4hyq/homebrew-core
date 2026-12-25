'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function loadDesktop() {
  const appHandlers = {};
  let quitCalls = 0;
  let dialogCalls = 0;
  let trayArgs = null;
  const windowEvents = [];
  const fakeWindow = new EventEmitter();
  fakeWindow.isDestroyed = () => false;
  fakeWindow.webContents = { on() {}, getURL: () => 'app://index.html' };
  const origOn = fakeWindow.on.bind(fakeWindow);
  fakeWindow.on = (ev, fn) => { windowEvents.push(ev); return origOn(ev, fn); };
  const app = {
    on: (event, fn) => { appHandlers[event] = fn; },
    setPath() {}, setAsDefaultProtocolClient() {}, setAppPath() {}, setVersion() {},
    getVersion: () => '1.2.3', getName: () => 'ChatGPT',
    commandLine: { appendSwitch() {} },
    quit: () => { quitCalls += 1; },
  };
  const fakeFs = new Proxy(fs, {
    get(target, prop) {
      if (prop === 'readFileSync') {
        return (file) => String(file).endsWith('active.json')
          ? JSON.stringify({ sha256: 'abc' })
          : JSON.stringify({ name: 'openai-codex-electron', version: '1.2.3', main: '.vite/build/early-bootstrap.js' });
      }
      if (prop === 'readdirSync') return () => [];
      if (['mkdirSync', 'copyFileSync', 'writeFileSync', 'renameSync', 'rmSync', 'accessSync'].includes(prop)) return () => {};
      return target[prop];
    },
  });
  const sandbox = {
    require(name) {
      if (name === 'electron') return {
        app,
        systemPreferences: { callArkTSFunction: async () => ({ value: '{}' }) },
        dialog: { showMessageBox: async () => { dialogCalls += 1; return { response: 1 }; } },
      };
      if (name === 'node:fs' || name === 'original-fs') return fakeFs;
      if (name === 'node:path') return path;
      if (name === 'node:crypto') return { randomUUID: () => '00000000-0000-0000-0000-000000000000' };
      if (name === 'node:timers/promises') return { setTimeout: async () => {} };
      if (name === './import.cjs') return { prepareRendererArchive() {} };
      if (name === './runtime-paths.cjs') {
        return () => ({ codexCli: '/host/bin/codex', nodeCli: '/host/bin/node', nodePtyDir: '/host/lib/node-pty' });
      }
      if (name === './window-tray.cjs') {
        return {
          attachWindowTray(window, label, onQuitRequest) {
            trayArgs = { window, label, onQuitRequest };
            return true;
          },
        };
      }
      if (String(name).endsWith('early-bootstrap.js') || String(name).endsWith('owl-compat.cjs')) return {};
      throw new Error(`unexpected require: ${name}`);
    },
    process: { env: {}, resourcesPath: '' },
    __dirname: '/fake/app',
    console: { log() {}, error() {} },
    setTimeout,
    clearTimeout,
    AbortController,
    Promise,
    URL,
    JSON,
    Math,
  };
  const filename = path.join(__dirname, '..', 'desktop.cjs');
  const code = fs.readFileSync(filename, 'utf8');
  const module = { exports: {} };
  const wrapper = `(function(require, module, exports, __dirname) {\n${code}\n})`;
  vm.runInNewContext(wrapper, sandbox, { filename })(sandbox.require, module, module.exports, '/fake/app');
  module.exports.launchDesktop({
    root: '/tmp/codex-root',
    runtime: '/tmp/runtime',
    pins: [{ sha256: 'abc', version: '1.2.3' }],
    host: { hostHome: '/host', path: '/host/bin' },
    onWindowReady: () => {},
  });
  return {
    appHandlers, fakeWindow, trayArgs: () => trayArgs,
    quitCalls: () => quitCalls,
    dialogCalls: () => dialogCalls,
    windowEvents,
  };
}

test('tray Quit delegates to app.quit once and never opens a wrapper dialog', () => {
  const state = loadDesktop();
  assert.equal(typeof state.appHandlers['browser-window-created'], 'function');
  state.appHandlers['browser-window-created']({}, state.fakeWindow);
  state.fakeWindow.emit('ready-to-show');
  assert.ok(state.trayArgs(), 'tray attached');
  state.trayArgs().onQuitRequest();
  assert.equal(state.quitCalls(), 1, 'tray Quit calls app.quit() exactly once');
  assert.equal(state.dialogCalls(), 0, 'no wrapper confirmation dialog is shown');
  assert.ok(!state.windowEvents.includes('close'), 'no wrapper close guard attached to window');
});
