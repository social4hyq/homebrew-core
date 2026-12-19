'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const patch = fs.readFileSync(path.join(__dirname, '../../_shared/hap-app/electron-tray-close.patch'), 'utf8');
const handler = patch.match(/^\+.*try \{\n(?:^\+.*\n)+/m)[0].replace(/^\+/gm, '');

function register(xcomponentId, tray) {
  const hidden = [];
  let registered;
  const stubs = {
    windowStage: { on: (event, callback) => { registered = { event, callback }; } },
    ConfigData: { DEFAULT_WINDOW_ID: 'xc_7', WINDOW_PREFIX: 'xc_' },
    Inject: { getOrCreate: (adapter) => adapter },
    StatusBarManagerAdapter: { hasStatusBarIcon: () => tray },
    AppWindowAdapter: { hideWindow: (id) => hidden.push(id) },
    LogUtil: { error: assert.fail }, TAG: 'test',
  };
  const run = new Function(...Object.keys(stubs), handler);
  run.call({ xcomponentId }, ...Object.values(stubs));
  assert.equal(registered.event, 'windowStageClose');
  return { result: registered.callback(), hidden };
}

test('main window stays resident when the status bar icon is available', () => {
  assert.deepEqual(register('xc_7', true), { result: true, hidden: [7] });
});

test('empty IDs, auxiliary windows and a disabled tray preserve native close', () => {
  assert.deepEqual(register('', true), { result: false, hidden: [] });
  assert.deepEqual(register('xc_8', true), { result: false, hidden: [] });
  assert.deepEqual(register('xc_7', false), { result: false, hidden: [] });
});
