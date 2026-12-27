'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const { readSystemProxy, proxyEnvironment, resolveProxyEnvironment, resolveProxyEnvironmentSync } = require(process.env.ANTIGRAVITY_TEST_PROXY || './system-proxy.cjs');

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

test('resolveProxyEnvironment falls back from system to env to local proxy and preserves no_proxy', async () => {
  const system = await resolveProxyEnvironment({
    systemProxy: { host: '127.0.0.1', port: 8888 },
    env: { HTTPS_PROXY: 'http://127.0.0.1:7899' },
    probeLocal: async () => true,
  });
  assert.equal(system.HTTPS_PROXY, 'http://127.0.0.1:8888');
  assert.match(system.NO_PROXY, /localhost/);

  const fromEnv = await resolveProxyEnvironment({
    systemProxy: null,
    env: { https_proxy: 'http://127.0.0.1:7897' },
    probeLocal: async () => true,
  });
  assert.equal(fromEnv.HTTPS_PROXY, 'http://127.0.0.1:7897');

  let probed = false;
  const fromLocal = await resolveProxyEnvironment({
    systemProxy: null,
    env: {},
    probeLocal: async (port) => { probed = port === 7890; return true; },
  });
  assert.equal(probed, true);
  assert.equal(fromLocal.HTTPS_PROXY, 'http://127.0.0.1:7890');
  assert.equal(fromLocal.NO_PROXY, 'localhost,127.0.0.1,::1');

  const none = await resolveProxyEnvironment({
    systemProxy: null,
    env: {},
    probeLocal: async () => false,
  });
  assert.deepEqual(none, {});
});

test('resolveProxyEnvironmentSync resolves proxy before child spawn without waiting on system bridge', () => {
  const fromEnv = resolveProxyEnvironmentSync({ env: { HTTPS_PROXY: 'http://127.0.0.1:7891' }, probeLocalSync: () => false });
  assert.equal(fromEnv.HTTPS_PROXY, 'http://127.0.0.1:7891');
  const fromLocal = resolveProxyEnvironmentSync({ env: {}, probeLocalSync: (p) => p === 7890 });
  assert.equal(fromLocal.HTTPS_PROXY, 'http://127.0.0.1:7890');
  assert.equal(fromLocal.NO_PROXY, 'localhost,127.0.0.1,::1');
  assert.deepEqual(resolveProxyEnvironmentSync({ env: {}, probeLocalSync: () => false }), {});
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
      if (name === './system-proxy.cjs') return { readSystemProxy, proxyEnvironment, resolveProxyEnvironmentSync: () => ({}) };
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
  assert.equal(dialogs[0].title, '退出 Hybrora AGY');
  response = 1;
  window.emit('close', makeEvent());
  await later();
  assert.equal(server.killed, true);
});

test('the sideloaded Hub loads from userData and clears the startup marker without browser-window-created', (t) => {
  const file = path.join(path.dirname(process.env.ANTIGRAVITY_TEST_PROXY || __filename), 'antigravity-bootstrap.cjs');
  const dir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'agy-startup-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const data = path.join(dir, 'data');
  const host = path.join(dir, 'host');
  const root = path.join(data, '.local/share/antigravity-desktop');
  const engine = path.join(root, 'test.bin');
  const main = path.join(root, 'test.asar/dist/main.js');
  const pending = path.join(data, 'desktop-start-pending-hub');
  fs.mkdirSync(data);
  fs.writeFileSync(path.join(data, 'desktop-start-pending'), '');
  fs.mkdirSync(path.dirname(main), { recursive: true });
  fs.writeFileSync(main, '');
  fs.writeFileSync(engine, '');

  function launch() {
    const app = Object.assign(new EventEmitter(), {
      commandLine: { appendSwitch() {} },
      getPath: () => data,
      setPath() {},
      setAppPath() {},
      whenReady() { throw new Error('opened the importer instead of hosting Antigravity'); },
    });
    const contents = new EventEmitter();
    let url = 'about:blank';
    contents.getType = () => 'window';
    contents.getURL = () => url;
    vm.runInNewContext(fs.readFileSync(file, 'utf8'), {
      __dirname: path.dirname(file), console: { log() {} }, process: { env: { HOME: host } },
      require(name) {
        if (name === 'electron') return { app };
        if (name === 'child_process') return {};
        if (name === 'fs') {
          return { ...fs, readFileSync(filename) {
            if (path.basename(filename) === 'engine-pin.json') {
              return JSON.stringify({ sha256: 'test' });
            }
            throw Object.assign(new Error('No personalized host config'), { code: 'ENOENT' });
          } };
        }
        if (name === 'original-fs') return fs;
        if (name === './system-proxy.cjs') return { readSystemProxy: async () => null, proxyEnvironment, resolveProxyEnvironmentSync: () => ({}) };
        if (name === './quit-confirmation.cjs') return { createQuitConfirmation: () => ({}) };
        if (name === main) return app.emit('web-contents-created', {}, contents);
        return require(name);
      },
    });
    return (loadedUrl) => {
      url = loadedUrl;
      contents.emit('did-finish-load');
    };
  }

  const finishLoad = launch();
  assert.equal(fs.existsSync(pending), true);
  assert.throws(launch, /opened the importer/);
  finishLoad('about:blank');
  assert.equal(fs.existsSync(pending), true);
  finishLoad('https://127.0.0.1:4242/');
  assert.equal(fs.existsSync(pending), false);
  launch();
});

test('unpacks files beneath tar directory entries without a trailing slash', async (t) => {
  const { extractTarGz } = require('./import-local.cjs');
  const { gzipSync } = require('node:zlib');
  const dir = fs.mkdtempSync(path.join(require('node:os').tmpdir(), 'agy-extract-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const archive = path.join(dir, 'vendor.tar.gz');
  const unpacked = path.join(dir, 'app.asar.unpacked');
  const file = Buffer.from('skill content');
  const header = (name, type, size) => {
    const block = Buffer.alloc(512);
    block.write(name);
    block.write(size.toString(8).padStart(11, '0'), 124);
    block.write(type, 156);
    return block;
  };
  const prefix = 'app.asar.unpacked/';
  fs.writeFileSync(archive, gzipSync(Buffer.concat([
    header(prefix + 'a11y-debugging', '5', 0),
    header(prefix + 'a11y-debugging/SKILL.md', '0', file.length),
    file,
    Buffer.alloc(512 - file.length),
  ])));

  await extractTarGz(archive, {}, undefined, { tarPrefix: prefix, outDir: unpacked });
  assert.deepEqual(fs.readFileSync(path.join(unpacked, 'a11y-debugging', 'SKILL.md')), file);
});
