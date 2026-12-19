'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const trayPath = path.join(__dirname, '../../_shared/web-shell/tray.cjs');

function loadTray() {
  const menus = [];
  const exits = [];
  const electron = {
    app: { exit: (code) => exits.push(code) },
    Menu: { buildFromTemplate: (items) => items },
    Tray: class {
      setToolTip() {}
      on() {}
      setContextMenu(menu) { menus.push(menu); }
    },
    nativeImage: { createFromPath: () => ({ isEmpty: () => false }) },
  };
  const mod = { exports: {} };
  new Function('require', 'module', '__dirname', fs.readFileSync(trayPath, 'utf8'))(
    (name) => name === 'electron' ? electron : require(name), mod, path.dirname(trayPath));
  return { tray: mod.exports, menus, exits };
}

function labels(items) { return items.map(({ label, type }) => label || type); }

test('menu is installed once and supports default and OpenCode reconnect labels', () => {
  for (const [restartLabel, expected] of [[undefined, '重新启动后端'], ['重新连接后端', '重新连接后端']]) {
    const { tray, menus, exits } = loadTray();
    const seen = [];
    tray.create({ restartLabel, onRestartBackend: () => seen.push('restart'), onQuitRequest: () => seen.push('quit') });
    assert.deepEqual(menus.map(labels), [['显示窗口', expected, 'separator', '退出应用']]);
    menus[0][1].click();
    menus[0][3].click();
    assert.deepEqual(seen, ['restart', 'quit']);
    assert.deepEqual(exits, []);
    assert.equal(tray.isQuitting(), false);
  }
});

test('the default menu quits even if a cleanup hook fails', (t) => {
  t.mock.method(console, 'error', () => {});
  for (const fails of [false, true]) {
    const { tray, menus, exits } = loadTray();
    let called = false;
    tray.create({ onQuit: () => { called = true; if (fails) throw new Error('boom'); } });
    assert.deepEqual(menus.map(labels), [['显示窗口', 'separator', '退出应用']]);
    menus[0][2].click();
    assert.ok(called);
    assert.deepEqual(exits, [0]);
    assert.equal(tray.isQuitting(), true);
  }
});

test('only the shared tray registers a menu', () => {
  const app = path.join(__dirname, '../app');
  assert.equal(fs.readFileSync(trayPath, 'utf8').match(/\.setContextMenu\(/g).length, 1);
  for (const source of ['main.cjs', 'shell.cjs', '../embedded/main.cjs']) {
    assert.doesNotMatch(fs.readFileSync(path.join(app, source), 'utf8'), /\.setContextMenu\(/);
  }
});
