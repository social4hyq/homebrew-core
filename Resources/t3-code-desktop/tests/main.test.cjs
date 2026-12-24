'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

test('main window keeps a fixed T3 Code title after loading the web client', async () => {
  let window;
  const loads = [];
  class FakeBrowserWindow extends EventEmitter {
    constructor(options) {
      super();
      this.options = options;
      this.titles = [options.title];
      this.webContents = { executeJavaScript: async () => {} };
      window = this;
    }
    setWindowButtonVisibility() {}
    isDestroyed() { return false; }
    setTitle(title) { this.titles.push(title); }
    async loadFile(file) { loads.push(file); }
    async loadURL(url) {
      loads.push(url);
      const event = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } };
      this.emit('page-title-updated', event, 'T3 Code (Beta)');
      assert.equal(event.defaultPrevented, true);
    }
  }

  const electron = {
    app: {
      whenReady: () => Promise.resolve(),
      getPath: () => '/fake/user-data',
      on() {},
      quit() {},
      exit(code) { throw new Error(`unexpected app.exit(${code})`); },
    },
    BrowserWindow: FakeBrowserWindow,
    dialog: {},
  };

  const fakeFs = {
    existsSync: (target) => String(target).endsWith('t3/dist/bin.mjs')
      || String(target).endsWith('native-preload.cjs')
      || String(target).endsWith('node.bin'),
    mkdirSync() {},
    symlinkSync() {},
    unlinkSync() {},
    readFileSync() { throw new Error('ENOENT'); },
    appendFileSync() {},
    statSync() { return { size: 0 }; },
    openSync() { return 0; },
    readSync() { return 0; },
    closeSync() {},
  };

  const source = fs.readFileSync(path.join(__dirname, '../app/main.cjs'), 'utf8');
  vm.runInNewContext(source, {
    __dirname: '/fake/app',
    console: { error() {} },
    process: { execPath: '/fake/libs/node.bin', env: {} },
    require(name) {
      if (name === 'electron') return electron;
      if (name === 'node:fs') return fakeFs;
      if (name === 'node:child_process') return { spawn() { throw new Error('unexpected spawn'); } };
      if (name === './window-tray.cjs') return { attachWindowTray: () => true };
      if (name === './quit-confirmation.cjs') {
        return { createQuitConfirmation: () => ({ confirmQuit() {}, guard: () => false }) };
      }
      if (name === './backend.cjs') {
        return {
          createBackendController: () => ({
            connect: async () => ({ pairingUrl: 'http://127.0.0.1:3773/pair', startedByApp: true }),
            ownsRunningServer: () => false,
            stopOwnedServer() {},
          }),
        };
      }
      return require(name);
    },
  });

  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => setImmediate(resolve));

  assert.equal(window.options.title, 'T3 Code');
  window.emit('show');
  assert.ok(window.titles.length >= 2);
  assert.ok(window.titles.every((title) => title === 'T3 Code'));
  assert.ok(loads.some((entry) => entry.endsWith('waiting.html')));
  assert.equal(loads.at(-1), 'http://127.0.0.1:3773/pair');
});
