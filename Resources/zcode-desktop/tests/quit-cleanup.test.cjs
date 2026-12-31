'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const lifecycle = require('../app/lifecycle.cjs');
const { createQuitConfirmation } = require('../../_shared/hap-app/quit-confirmation.cjs');

async function settle(ticks = 15) {
  for (let i = 0; i < ticks; i += 1) await new Promise((resolve) => setImmediate(resolve));
}

function loadMain({ activeSessions, dialogResponse }) {
  const events = [];
  const dialogCalls = [];
  let trayOptions;
  let windowChecks = 0;
  const fakeChild = {
    pid: 4321,
    stdout: { on() {} },
    stderr: { on() {} },
    on() {},
    kill() { events.push('kill'); },
  };
  const fakeWindow = {
    isDestroyed() { return windowChecks++ > 0; },
    isMinimized: () => false,
    loadFile: async () => {},
    loadURL: async () => {},
    on() {},
    show() {},
    focus() {},
    webContents: { on() {}, setWindowOpenHandler() {} },
  };
  const appHandlers = {};
  const app = {
    on(event, fn) { (appHandlers[event] ||= []).push(fn); },
    getPath: () => '/fake/userData',
    whenReady: () => Promise.resolve(),
    exit: (code) => { events.push('exit'); assert.equal(code, 0); },
  };
  const fakeFs = new Proxy(fs, {
    get(target, prop) {
      if (prop === 'existsSync') return (file) => /bun\.bin$|zcode\.mjs$/.test(String(file));
      if (prop === 'readFileSync') return () => '{}';
      if (['mkdirSync', 'openSync', 'writeSync', 'closeSync', 'appendFileSync'].includes(prop)) {
        return () => 3;
      }
      return target[prop];
    },
  });
  const sandbox = {
    require(name) {
      if (name === 'electron') return {
        app,
        BrowserWindow: function BrowserWindow() { return fakeWindow; },
        dialog: {
          showMessageBox: async () => { dialogCalls.push(1); return { response: dialogResponse }; },
        },
        shell: { openExternal: async () => {} },
      };
      if (name === 'node:child_process') return { spawn: () => fakeChild };
      if (name === 'node:fs') return fakeFs;
      if (name === './active-sessions.cjs') return { queryActiveSessionCount: async () => activeSessions };
      if (name === './lifecycle.cjs') return lifecycle;
      if (name === './server-auth.cjs') {
        return { infoHeaders: () => ({}), acceptServerInfo: () => true };
      }
      if (name === './startup.cjs') {
        return {
          sandboxDirs: () => ({ HOME: '/fake/home' }),
          ensureValue: () => 'a'.repeat(64),
          createOriginCollector: (onUrl) => { onUrl('http://127.0.0.1:39413'); return () => {}; },
          TOKEN_PATTERN: /^[a-f0-9]{64}$/,
        };
      }
      if (name === './tray.cjs') {
        return { create: (opts) => { trayOptions = opts; }, attach() {}, showWindow() {} };
      }
      if (name === './quit-confirmation.cjs') return { createQuitConfirmation };
      if (name === './window-chrome-main.cjs') return { registerWindowChrome() {} };
      if (name === 'node:http') {
        return {
          get(opts, cb) {
            const handlers = {};
            const res = { statusCode: 200, setEncoding() {}, on(ev, fn) { handlers[ev] = fn; } };
            queueMicrotask(() => { handlers.data?.('{}'); handlers.end?.(); });
            cb(res);
            return { on() {}, destroy() {} };
          },
        };
      }
      if (name === 'node:crypto' || name === 'node:path') return require(name);
      throw new Error(`unexpected require: ${name}`);
    },
    process: { env: {}, execPath: '/bundle/libs/arm64/electron', argv: ['/bundle/libs/arm64/electron'] },
    __dirname: '/bundle/app',
    console: { log() {}, error() {} },
    setTimeout: (fn) => setTimeout(fn, 0),
    clearTimeout,
    URL,
    Promise,
  };
  const filename = path.join(__dirname, '..', 'app', 'main.cjs');
  const code = fs.readFileSync(filename, 'utf8');
  const module = { exports: {} };
  vm.runInNewContext(`(function(require, module, exports, __dirname) {\n${code}\n})`, sandbox, { filename })(
    sandbox.require, module, module.exports, '/bundle/app',
  );
  return { appHandlers, dialogCalls, events, trayOptions: () => trayOptions };
}

test('tray quit with idle sessions stops the backend and exits without prompting', async () => {
  const state = loadMain({ activeSessions: 0, dialogResponse: 0 });
  await settle();
  assert.equal(typeof state.trayOptions().onQuitRequest, 'function');
  state.trayOptions().onQuitRequest();
  await settle();
  assert.equal(state.dialogCalls.length, 0);
  assert.deepEqual(state.events, ['kill', 'exit']);
});

test('tray quit cancelled by the user leaves the backend running', async () => {
  const state = loadMain({ activeSessions: 2, dialogResponse: 0 });
  await settle();
  state.trayOptions().onQuitRequest();
  await settle();
  assert.equal(state.dialogCalls.length, 1);
  assert.deepEqual(state.events, []);
});

test('tray quit confirmed by the user kills the backend before exiting', async () => {
  const state = loadMain({ activeSessions: 2, dialogResponse: 1 });
  await settle();
  state.trayOptions().onQuitRequest();
  await settle();
  assert.equal(state.dialogCalls.length, 1);
  assert.deepEqual(state.events, ['kill', 'exit']);
});

test('will-quit also stops a surviving backend child', async () => {
  const state = loadMain({ activeSessions: 0, dialogResponse: 0 });
  await settle();
  const handlers = state.appHandlers['will-quit'] || [];
  assert.equal(handlers.length, 1);
  for (const fn of handlers) fn();
  assert.deepEqual(state.events, ['kill']);
});
