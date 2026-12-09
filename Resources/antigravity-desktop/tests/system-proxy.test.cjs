'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const { readSystemProxy, proxyEnvironment } = require(process.env.ANTIGRAVITY_TEST_PROXY || './system-proxy.cjs');

test('waits for ArkTS and supplies the system proxy to the language server', async () => {
  let calls = 0;
  const settings = { host: '::1', port: 7890, exclusionList: ['example.test'] };
  const proxy = await readSystemProxy({
    async callArkTSFunction(name) {
      assert.equal(name, 'EtsBridge.ReadAntigravityProxy');
      return { value: ++calls === 1 ? '' : JSON.stringify(settings) };
    },
  });
  const env = proxyEnvironment(proxy);
  assert.equal(env.HTTPS_PROXY, 'http://[::1]:7890');
  assert.equal(env.https_proxy, env.HTTPS_PROXY);
  assert.equal(env.NO_PROXY, 'localhost,127.0.0.1,::1,example.test');
});

test('preserves a disabled proxy and rejects an invalid address', () => {
  assert.deepEqual(proxyEnvironment({ host: 'proxy.test', port: 7890, exclusionList: ['*'] }), {});
  assert.deepEqual(proxyEnvironment('file:///proxy'), {});
  assert.equal(proxyEnvironment('http://proxy.test:7890').HTTPS_PROXY, 'http://proxy.test:7890');
});

test('closing the Antigravity window asks before terminating its engine', async () => {
  const file = process.env.ANTIGRAVITY_TEST_PROXY
    ? path.join(path.dirname(process.env.ANTIGRAVITY_TEST_PROXY), 'antigravity-bootstrap.cjs')
    : path.join(__dirname, 'antigravity-bootstrap.cjs');
  const adjacentHelper = path.join(path.dirname(file), 'quit-confirmation.cjs');
  const helper = require(fs.existsSync(adjacentHelper) ? adjacentHelper : '../../_shared/hap-app/quit-confirmation.cjs');
  const app = new EventEmitter();
  const window = new EventEmitter();
  Object.assign(window, { loadURL() {}, isDestroyed: () => false });
  const makeEvent = () => ({ defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } });
  app.commandLine = { appendSwitch() {} };
  app.getPath = () => '/app/data';
  app.setPath = () => {};
  app.whenReady = () => Promise.resolve();
  app.quit = () => app.emit('before-quit', makeEvent());
  const server = new EventEmitter();
  Object.assign(server, { pid: 42, exitCode: null, signalCode: null, stdout: new EventEmitter(), stderr: new EventEmitter() });
  server.kill = () => { server.killed = true; };
  const dialogs = [];
  let response = 0;
  const electron = {
    app, BrowserWindow: function () { return window; },
    dialog: { showMessageBox: async (_parent, options) => { dialogs.push(options); return { response }; } },
    session: { defaultSession: { cookies: { set: async () => {} }, setCertificateVerifyProc() {} } },
    systemPreferences: { callArkTSFunction: async () => ({ value: '{}' }) },
  };
  vm.runInNewContext(fs.readFileSync(file, 'utf8'), {
    __dirname: path.dirname(file), console: { log() {} }, process: { env: {} },
    URL, setTimeout, clearTimeout,
    require(name) {
      if (name === 'electron') return electron;
      if (name === 'child_process') return { spawn: () => server };
      if (name === 'fs') return { readFileSync: () => '{"home":"/host","engine":"/host/agy"}', existsSync: () => true, mkdirSync() {} };
      if (name === './system-proxy.cjs') return { readSystemProxy, proxyEnvironment };
      if (name === './quit-confirmation.cjs') return helper;
      return require(name);
    },
  });
  const later = () => new Promise(resolve => setImmediate(resolve));
  await later();
  server.stderr.emit('data', 'listening on random port at 4242 for HTTPS');
  await later();
  const close = makeEvent();
  window.emit('close', close);
  await later();
  assert.equal(close.defaultPrevented, true);
  assert.equal(server.killed, undefined);
  assert.equal(dialogs[0].title, '退出 Hybrora for AGY');
  response = 1;
  window.emit('close', makeEvent());
  await later();
  assert.equal(server.killed, true);
});
