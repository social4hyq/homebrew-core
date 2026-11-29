'use strict';

// The formula injects a windowStageClose handler into the shell's
// WebAbility.ets. Its return value matters: true tells the system not to close the
// window (it was hidden, the app stays behind the official app's tray), false lets the
// system close it right after the hide, which destroys the ability's session and ends
// the process. The ArkTS is only compiled in CI, so the formula's test block hands
// over the injected block and this test runs those lines against stubs.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const test = require('node:test');

// `brew test` writes the formula's injected block to a file and names it here.
const handler = process.env.CLAUDE_CLOSE_HANDLER;
const ORIGINAL = [
  'export default class WebAbility extends UIAbility {',
  '  onWindowStageCreate(windowStage: window.WindowStage): void {',
  '    super.onWindowStageCreate(windowStage);',
  '    this.afterCreate();',
  '  }',
  '}',
  '',
].join('\n');

// The injection the formula does with inreplace: the handler replaces the
// super.onWindowStageCreate line and keeps the rest of the method.
function staged() {
  assert.ok(handler, 'the formula test block must pass CLAUDE_CLOSE_HANDLER');
  return ORIGINAL.replace('    super.onWindowStageCreate(windowStage);\n', fs.readFileSync(handler, 'utf8'));
}

test('the formula injects the handler right after super.onWindowStageCreate', (t) => {
  const text = staged(t);
  assert.match(text, /super\.onWindowStageCreate\(windowStage\);\n    try \{\n      windowStage\.on\('windowStageClose'/);
  assert.equal((text.match(/super\.onWindowStageCreate\(windowStage\);/g) || []).length, 1, 'the original line is replaced, not duplicated');
  assert.match(text, /this\.afterCreate\(\);/, 'the rest of the method is kept');
});

function injectedLines(text) {
  const start = text.indexOf('    try {\n      windowStage.on(');
  const end = text.indexOf('    this.afterCreate();');
  return text.slice(start, end).split('\n');
}

// Run the injected block with a fake window stage and return what it registered.
function register(text, { xcomponentId }) {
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
  const runBlock = new Function('windowStage', ...Object.keys(stubs), injectedLines(text).join('\n'));
  runBlock.call({ xcomponentId }, windowStage, ...Object.values(stubs));
  return { registered, hidden };
}

test('registers a windowStageClose handler', (t) => {
  const { registered } = register(staged(t), { xcomponentId: 'xc_7' });
  assert.equal(registered.event, 'windowStageClose');
  assert.equal(typeof registered.callback, 'function');
});

test('hides the window and returns true so the system does not close it', (t) => {
  const { registered, hidden } = register(staged(t), { xcomponentId: 'xc_7' });
  assert.equal(registered.callback(), true);
  assert.deepEqual(hidden, [7]);
});

test('does not hide and lets the close through while the window has no id yet', (t) => {
  const { registered, hidden } = register(staged(t), { xcomponentId: '' });
  assert.equal(registered.callback(), false);
  assert.deepEqual(hidden, []);
});

test('the only return false is the guard for a window without an id', (t) => {
  const body = injectedLines(staged(t)).join('\n');
  assert.equal((body.match(/return false;/g) || []).length, 1);
  assert.ok(body.indexOf('return false;') < body.indexOf('hideWindow('));
  assert.ok(body.lastIndexOf('return true;') > body.indexOf('hideWindow('));
});