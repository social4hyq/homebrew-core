'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const chromeMain = require('./window-chrome-main.cjs');
const chromePreload = require('./window-chrome-preload.cjs');

test('defaultMenuTree builds standard Windows/Linux 5-section menu in zh and en', () => {
  const zh = chromeMain.defaultMenuTree('Magpie', true);
  assert.deepEqual(zh.map((m) => m.label), ['文件', '编辑', '视图', '窗口', '帮助']);
  assert.equal(zh[4].submenu[0].label, '关于 Magpie');

  const en = chromeMain.defaultMenuTree('Magpie', false);
  assert.deepEqual(en.map((m) => m.label), ['File', 'Edit', 'View', 'Window', 'Help']);
  assert.equal(en[4].submenu[0].label, 'About Magpie');
});

test('registerWindowChrome handles state, window controls, edit, zoom, and custom menu clicks', async () => {
  const calls = [];
  let maximized = false;
  let zoom = 0;
  let customClicked = false;

  const win = {
    isDestroyed: () => false,
    isMaximized: () => maximized,
    minimize: () => calls.push('minimize'),
    maximize: () => { maximized = true; calls.push('maximize'); },
    unmaximize: () => { maximized = false; calls.push('unmaximize'); },
    close: () => calls.push('close'),
    webContents: {
      getZoomLevel: () => zoom,
      setZoomLevel: (v) => { zoom = v; },
      copy: () => calls.push('copy'),
      reload: () => calls.push('reload'),
    },
  };

  let registeredHandler = null;
  const ipcMain = {
    handle: (ch, fn) => {
      assert.equal(ch, chromeMain.CHROME_IPC_CHANNEL);
      registeredHandler = fn;
    },
  };

  const Menu = {
    getApplicationMenu: () => ({
      items: [
        {
          label: '&File',
          submenu: {
            items: [
              { label: 'Custom Action', accelerator: 'CommandOrControl+K', click: () => { customClicked = true; } },
            ],
          },
        },
      ],
    }),
  };

  chromeMain.registerWindowChrome({
    app: { getLocale: () => 'zh-CN', getVersion: () => '1.0.0' },
    BrowserWindow: { fromWebContents: () => win },
    dialog: { showMessageBox: async () => calls.push('about') },
    ipcMain,
    Menu,
    appName: 'Magpie',
    getWindow: () => win,
    onQuit: () => calls.push('quit'),
  });

  const ev = { sender: win.webContents };
  const st = await registeredHandler(ev, { type: 'state' });
  assert.equal(st.appName, 'Magpie');
  assert.equal(st.zh, true);
  assert.equal(st.menu[0].label, 'File');
  assert.equal(st.menu[0].submenu[0].shortcut, 'Ctrl+K');

  await registeredHandler(ev, { type: 'menu-click', path: [0, 0] });
  assert.equal(customClicked, true);

  await registeredHandler(ev, { type: 'window', command: 'minimize' });
  await registeredHandler(ev, { type: 'window', command: 'toggle-maximize' });
  await registeredHandler(ev, { type: 'window', command: 'toggle-maximize' });
  await registeredHandler(ev, { type: 'window', command: 'close' });
  await registeredHandler(ev, { type: 'window', command: 'quit' });
  await registeredHandler(ev, { type: 'window', command: 'about' });
  await registeredHandler(ev, { type: 'edit', command: 'copy' });
  const zIn = await registeredHandler(ev, { type: 'zoom', direction: 'in' });
  assert.equal(zIn.level, 0.5);
  const zReset = await registeredHandler(ev, { type: 'zoom', direction: 'reset' });
  assert.equal(zReset.level, 0);

  assert.deepEqual(calls, ['minimize', 'maximize', 'unmaximize', 'close', 'quit', 'about', 'copy']);
});

test('buildCss generates integrated and overlay modes cleanly', () => {
  const integrated = chromePreload.buildCss('integrated');
  assert.match(integrated, /ohos-wc-integrated/);
  assert.match(integrated, /-webkit-app-region: drag/);
  assert.match(integrated, /#e81123/);

  const overlay = chromePreload.buildCss('overlay');
  assert.doesNotMatch(overlay, /padding-top:\s*36px/);
});
