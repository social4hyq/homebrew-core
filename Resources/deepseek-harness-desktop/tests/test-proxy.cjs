'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { normalizeProxySettings, toElectronProxyConfig } = require(process.env.DSH_APP_PROXY_HELPER || '../app/proxy.cjs');

test('supports direct and system proxy modes', () => {
  assert.deepEqual(toElectronProxyConfig({ mode: 'direct' }), { mode: 'direct' });
  assert.deepEqual(toElectronProxyConfig({ mode: 'system' }), { mode: 'system' });
});

test('normalizes manual HTTP and SOCKS proxy endpoints', () => {
  assert.deepEqual(normalizeProxySettings({ mode: 'manual', url: 'http://localhost:8080' }),
    { mode: 'manual', url: 'http://localhost:8080' });
  assert.deepEqual(toElectronProxyConfig({ mode: 'manual', url: 'socks5://127.0.0.1:1080' }),
    { proxyRules: 'socks5://127.0.0.1:1080' });
});

test('rejects malformed, unsupported, or portless manual proxy values', () => {
  for (const value of [
    { mode: 'other' },
    { mode: 'manual', url: 'not a URL' },
    { mode: 'manual', url: 'ftp://proxy.example:21' },
    { mode: 'manual', url: 'http://proxy.example' },
  ]) assert.throws(() => normalizeProxySettings(value));
});

test('only the local settings main frame can read or apply a proxy', async () => {
  const fs = require('node:fs');
  const vm = require('node:vm');
  const filename = require.resolve('../app/main.cjs');
  const localRequire = require('node:module').createRequire(filename);
  const handlers = new Map();
  const applied = [];
  const saved = new Map();
  const electron = {
    app: { getPath: () => '/data', whenReady: () => new Promise(() => {}), on() {} },
    ipcMain: { handle: (name, handler) => handlers.set(name, handler) },
    session: { defaultSession: { setProxy: value => applied.push(value) } },
  };
  const contents = { mainFrame: {} };
  const context = vm.createContext({
    __dirname: require('node:path').dirname(filename), process, contents,
    require(name) {
      if (name === 'electron') return electron;
      if (name === 'node:fs') return {
        readFileSync: file => saved.get(file) || '{}',
        writeFileSync: (file, value, options) => { assert.equal(options.mode, 0o600); saved.set(file, value); },
      };
      if (name === './tray.cjs') return {};
      if (name === './quit-confirmation.cjs') return { createQuitConfirmation: () => ({}) };
      if (name === './window-chrome-main.cjs') return { registerWindowChrome() {} };
      return localRequire(name);
    },
  });
  vm.runInContext(fs.readFileSync(filename, 'utf8'), context);
  vm.runInContext('settingsWindow = { webContents: contents }', context);
  const read = handlers.get('proxy:read');
  const save = handlers.get('proxy:save');
  assert.throws(() => read({ sender: {} }), /Invalid settings sender/);
  await assert.rejects(save({ sender: contents, senderFrame: {} }, { mode: 'direct' }), /Invalid settings sender/);
  const caller = { sender: contents, senderFrame: contents.mainFrame };
  await save(caller, { mode: 'direct' });
  assert.deepEqual(applied, [{ mode: 'direct' }]);
  assert.equal(read(caller).mode, 'direct');
});
