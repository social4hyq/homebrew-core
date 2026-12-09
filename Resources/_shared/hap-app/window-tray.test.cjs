'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

test('tray reopens its own window and quits through Electron lifecycle hooks', () => {
  let tray;
  const actions = [];
  const window = new EventEmitter();
  Object.assign(window, {
    isDestroyed: () => false,
    isMinimized: () => true,
    restore: () => actions.push('restore'),
    show: () => actions.push('show'),
    focus: () => actions.push('focus'),
  });
  class FakeTray extends EventEmitter {
    constructor() { super(); tray = this; }
    setToolTip(text) { this.tooltip = text; }
    setContextMenu(menu) { this.menu = menu; }
    destroy() { actions.push('destroy'); }
  }
  const electron = {
    app: { quit: () => actions.push('quit') },
    Tray: FakeTray,
    Menu: { buildFromTemplate: (items) => items },
    nativeImage: { createFromPath: () => ({ isEmpty: () => false, resize: () => ({}) }) },
  };
  const source = process.argv[2] || path.join(__dirname, 'window-tray.cjs');
  const module = { exports: {} };
  vm.runInNewContext(fs.readFileSync(source, 'utf8'), {
    module, __dirname, require: (name) => name === 'electron' ? electron : require(name),
  });
  assert.equal(module.exports.attachWindowTray(window, 'T3 Code'), true);
  assert.equal(tray.tooltip, 'T3 Code');
  tray.emit('click');
  tray.menu[0].click();
  tray.menu[2].click();
  window.emit('closed');
  assert.deepEqual(actions, ['restore', 'show', 'focus', 'restore', 'show', 'focus', 'quit', 'destroy']);

  assert.equal(module.exports.attachWindowTray(window, 'Hybrora for GPT', () => actions.push('confirm')), true);
  tray.menu[2].click();
  assert.equal(actions.at(-1), 'confirm');
});
