'use strict';

// Execute the shared ArkTS close handler against window and status bar stubs.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const patch = fs.readFileSync(path.join(__dirname, 'hap-app', 'electron-tray-close.patch'), 'utf8');
const lines = patch.split('\n').filter(line => line.startsWith('+') && !line.startsWith('+++')).map(line => line.slice(1));
const start = lines.indexOf('    try {');
assert.ok(start >= 0);
const handler = lines.slice(start).join('\n');

// Run the injected block with a fake window stage and return what it registered.
function register({ xcomponentId, hasTray = true }) {
  const hidden = [];
  let registered = null;
  const windowStage = { on: (event, callback) => { registered = { event, callback }; } };
  const stubs = {
    ConfigData: { WINDOW_PREFIX: 'xc_', DEFAULT_WINDOW_ID: 'xc_7' },
    Inject: { getOrCreate: () => ({ hideWindow: (id) => hidden.push(id), hasStatusBarIcon: () => hasTray }) },
    AppWindowAdapter: {}, StatusBarManagerAdapter: {},
    LogUtil: { error: () => {} },
    TAG: 'test',
  };
  const run = new Function('windowStage', ...Object.keys(stubs), handler);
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

test('auxiliary windows and windows without a tray close normally', () => {
  for (const options of [{ xcomponentId: 'xc_8' }, { xcomponentId: 'xc_7', hasTray: false }]) {
    const { registered, hidden } = register(options);
    assert.equal(registered.callback(), false);
    assert.deepEqual(hidden, []);
  }
});
