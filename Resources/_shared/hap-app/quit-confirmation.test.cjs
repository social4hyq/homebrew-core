'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const confirmation = require('./quit-confirmation.cjs');

const later = () => new Promise(resolve => setImmediate(resolve));
const event = () => ({ defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } });

test('a second quit bypasses a pending check without opening a late dialog', async () => {
  let report;
  let exits = 0;
  const quit = confirmation.createQuitConfirmation({
    dialog: { showMessageBox: () => assert.fail('late dialog') },
    running: () => new Promise(resolve => { report = resolve; }),
    quit: () => { exits += 1; },
  });
  const pending = quit.confirmQuit();
  await quit.confirmQuit();
  report(1);
  await pending;
  assert.equal(exits, 1);
});

test('a failed query or dialog releases the intercepted quit', async (t) => {
  t.mock.method(console, 'error', () => {});
  const failure = async () => { throw new Error('unavailable'); };
  for (const running of [failure, () => true]) {
    let exits = 0;
    const quit = confirmation.createQuitConfirmation({
      dialog: { showMessageBox: failure }, running,
      quit: () => { assert.equal(quit.guard(event()), false); exits += 1; },
    });
    const request = event();
    assert.equal(quit.guard(request), true);
    assert.equal(request.defaultPrevented, true);
    await later();
    assert.equal(exits, 1);
  }
});

for (const [appName, state, message] of [
  ['opencode', 'startedService = true', '有 2 个任务正在运行'],
  ['zcode', 'startedService = true', '由本应用启动的后台服务正在运行'],
  ['deepseek-harness', 'serveChild = child', '由本应用启动的后台服务正在运行'],
]) {
  test(`${appName} hides to the tray and confirms a real quit`, async () => {
    const app = new EventEmitter();
    const dialogs = [];
    let exits = 0;
    let hides = 0;
    let stops = 0;
    app.whenReady = () => new Promise(() => {});
    app.exit = () => { exits += 1; };
    const tray = { isQuitting: () => false, showWindow() {} };
    const dialog = { showMessageBox: async (_parent, options) => { dialogs.push(options); return { response: 0 }; } };
    const filename = path.resolve(__dirname, '../../', `${appName}-desktop/app/main.cjs`);
    const localRequire = require('node:module').createRequire(filename);
    const context = vm.createContext({
      __dirname: path.dirname(filename), console, Buffer, URL, AbortSignal, process: { env: {}, argv: [] },
      window: { isDestroyed: () => false, hide: () => { hides += 1; } },
      child: { pid: 42, exitCode: null, kill: () => { stops += 1; } },
      require(name) {
        if (name === 'electron') return { app, dialog, ipcMain: { handle() {} } };
        if (name === './tray.cjs') return tray;
        if (name === './quit-confirmation.cjs') return confirmation;
        if (name === 'node:fs') return { readFileSync(file) {
          if (file.endsWith('config.json')) return '{"port":4242,"host":{"home":"/test"}}';
          if (file.endsWith('service.json')) return '{"url":"http://127.0.0.1:4242","password":"test"}';
          return 'a'.repeat(64);
        } };
        if (name === 'node:http') return { get(_address, options, callback = options) {
          const response = Object.assign(new EventEmitter(), {
            statusCode: 200, resume() {}, setEncoding() {},
          });
          queueMicrotask(() => {
            callback(response);
            response.emit('data', '{"data":["one","two"],"authRequired":true}');
            response.emit('end');
          });
          return new EventEmitter();
        } };
        return localRequire(name);
      },
    });
    vm.runInContext(fs.readFileSync(filename, 'utf8'), context, { filename });
    vm.runInContext(`${state}; shellWindow = window; trayReady = true;`, context);
    app.emit('before-quit', event());
    await later();
    assert.equal(hides, 1);
    assert.deepEqual(dialogs, []);
    vm.runInContext('trayReady = false;', context);
    app.emit('before-quit', event());
    await later();
    assert.equal(dialogs[0]?.message, message);
    assert.deepEqual(dialogs[0].buttons, ['取消', '仍然退出']);
    assert.equal(dialogs[0].defaultId, 0);
    assert.equal(dialogs[0].cancelId, 0);
    assert.equal(exits, 0);
    assert.equal(stops, 0);
  });
}
