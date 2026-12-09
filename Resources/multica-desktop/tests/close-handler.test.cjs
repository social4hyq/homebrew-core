'use strict';

// The formula injects a windowStageClose handler into the shell's WebAbility.
// Its return value matters: true tells the system not to close the window, false
// lets the system close it right after the hide, which destroys the ability's
// session and kills the app. The ArkTS is only compiled in CI, so this test takes
// the injected lines out of the formula and runs them against stubs.
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const formula = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'Formula', 'm', 'multica-desktop.rb'), 'utf8');

function injectedLines() {
  const match = formula.match(/close_handler = \[\n([\s\S]*?)\n\s*\]\.join\("\\n"\)/);
  assert.ok(match, 'close_handler array not found in the formula');
  return match[1].split('\n').map((line) => {
    const quoted = line.match(/^\s*"(.*)",?$/);
    assert.ok(quoted, `unexpected line in close_handler: ${line}`);
    return quoted[1];
  });
}

// Run the injected block with a fake window stage and return what it registered.
function register({ xcomponentId }) {
  const lines = injectedLines().filter((line) => !line.includes('super.onWindowStageCreate'));
  const hidden = [];
  let registered = null;
  const windowStage = { on: (event, callback) => { registered = { event, callback }; } };
  const stubs = {
    CheckEmptyUtils: { isEmpty: (value) => !value },
    ConfigData: { WINDOW_PREFIX: 'xc_' },
    Inject: { getOrCreate: () => ({ hideWindow: (id) => hidden.push(id) }) },
    AppWindowAdapter: {},
    LogUtil: { error: () => {} },
    TAG: 'test',
  };
  const run = new Function('windowStage', ...Object.keys(stubs), lines.join('\n'));
  run.call({ xcomponentId }, windowStage, ...Object.values(stubs));
  return { registered, hidden };
}

test('registers a windowStageClose handler', () => {
  const { registered } = register({ xcomponentId: 'xc_7' });
  assert.equal(registered.event, 'windowStageClose');
  assert.equal(typeof registered.callback, 'function');
});

test('hides the window and returns true so the system does not close it', () => {
  const { registered, hidden } = register({ xcomponentId: 'xc_7' });
  assert.equal(registered.callback(), true);
  assert.deepEqual(hidden, [7]);
});

test('does not hide and lets the close through while the window has no id yet', () => {
  const { registered, hidden } = register({ xcomponentId: '' });
  assert.equal(registered.callback(), false);
  assert.deepEqual(hidden, []);
});

test('the only return false is the guard for a window without an id', () => {
  const body = injectedLines().join('\n');
  assert.equal((body.match(/return false;/g) || []).length, 1);
  assert.ok(body.indexOf('return false;') < body.indexOf('hideWindow('));
  assert.ok(body.lastIndexOf('return true;') > body.indexOf('hideWindow('));
});

test('the tray defers exit and bridge cleanup until confirmation', async () => {
  assert.match(formula, /app\.emit\(\\"multica-shell-quit-request\\"\)/);
  const app = new EventEmitter();
  app.getPath = () => '/app/data';
  app.getAppPath = () => '/app';
  let exitCode;
  app.exit = code => { exitCode = code; };
  const bridge = Object.assign(new EventEmitter(), { pid: 42, exitCode: null, signalCode: null });
  bridge.kill = () => { bridge.killed = true; };
  let response = 0;
  const dialogs = [];
  const electron = {
    app, BrowserWindow: { getFocusedWindow: () => null, getAllWindows: () => [] },
    dialog: { showMessageBox: async options => { dialogs.push(options); return { response }; } },
  };
  const filename = path.join(__dirname, '../embedded/main.cjs');
  vm.runInNewContext(fs.readFileSync(filename, 'utf8'), {
    require(name) {
      if (name === 'electron') return electron;
      if (name === 'node:child_process') return { spawn: () => bridge };
      if (name === 'node:fs') return {
        existsSync: () => true, mkdirSync() {}, appendFileSync() {},
        readFileSync: () => JSON.stringify({ port: 4242, secret: 'a'.repeat(32) }),
      };
      if (name === './quit-confirmation.cjs') return require('../../_shared/hap-app/quit-confirmation.cjs');
      if (name === '/app/out/main/index.js') return {};
      return require(name);
    },
    __dirname: '/app', process: { execPath: '/app/node', env: {} }, console,
  });
  const later = () => new Promise(resolve => setImmediate(resolve));
  assert.equal(app.emit('multica-shell-quit-request'), true);
  await later();
  assert.equal(dialogs[0].title, '退出 Multica');
  assert.equal(bridge.killed, undefined);
  assert.equal(exitCode, undefined);
  response = 1;
  app.emit('multica-shell-quit-request');
  await later();
  assert.equal(bridge.killed, true);
  assert.equal(exitCode, 0);
});
