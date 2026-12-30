'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

function loadHarness(appMenuTemplate) {
  const handlers = { invoke: new Map(), on: new Map() };
  const app = new EventEmitter();
  app.getLocale = () => 'zh-CN';
  app.getName = () => 'Demo';
  app.getVersion = () => '1.0.0';
  app.quit = () => actions.push('app.quit');
  const actions = [];

  const windows = [];
  function makeWindow(id) {
    const w = new EventEmitter();
    const listeners = new Map();
    w.id = id;
    w.destroyed = false;
    w.maximized = false;
    w.visibleButtons = true;
    w.menu = undefined;
    w.webContents = {
      session: { preloads: [], registerPreloadScript: null },
      send: (ch, payload) => { w.lastSent = { ch, payload }; },
      undo: () => actions.push(`undo:${id}`),
      cut: () => actions.push(`cut:${id}`),
      copy: () => actions.push(`copy:${id}`),
      paste: () => actions.push(`paste:${id}`),
      reload: () => actions.push(`reload:${id}`),
      selectAll: () => actions.push(`selectAll:${id}`),
      getZoomLevel: () => 0,
      setZoomLevel: () => {},
      on: (ev, cb) => listeners.set(ev, cb),
      executeJavaScript: () => Promise.resolve(),
    };
    w.isDestroyed = () => w.destroyed;
    w.isMaximized = () => w.maximized;
    w.minimize = () => { actions.push(`minimize:${id}`); w.minimized = true; };
    w.maximize = () => { w.maximized = true; w.emit('maximize'); };
    w.unmaximize = () => { w.maximized = false; w.emit('unmaximize'); };
    w.close = () => { actions.push(`close:${id}`); };
    w.setWindowButtonVisibility = (v) => { w.visibleButtons = v; };
    w.setMenuBarVisibility = (v) => { w.menuBarVisible = v; };
    w.setAutoHideMenuBar = (v) => { w.autoHideMenu = v; };
    w.setMenu = (m) => { w.menu = m; };
    w.setFullScreen = (v) => { w.fullscreen = v; };
    w.isFullScreen = () => !!w.fullscreen;
    w.webContents.getZoomFactor = () => 1.5;
    windows.push(w);
    return w;
  }

  class FakeMenu {
    constructor(items) { this.items = items; this.popped = null; }
    popup(opts) {
      this.popped = opts;
      FakeMenu.lastPopup = opts;
      setTimeout(() => { if (opts.callback) opts.callback(); }, 0);
    }
    static buildFromTemplate(items) {
      return new FakeMenu(items.map((it) => ({
        ...it,
        submenu: Array.isArray(it.submenu) ? new FakeMenu(it.submenu) : it.submenu,
      })));
    }
  }

  class FakeBrowserWindow extends EventEmitter {
    constructor() { super(); }
    static getAllWindows() { return windows; }
    static fromWebContents(wc) { return windows.find((w) => w.webContents === wc) || null; }
    static getFocusedWindow() { return windows[0] || null; }
  }
  FakeBrowserWindow.prototype.setMenu = function (m) { this.nativeMenuCalls = (this.nativeMenuCalls || 0) + 1; this.menu = m; };

  const electron = {
    app, BrowserWindow: FakeBrowserWindow, Menu: FakeMenu, dialog: { showMessageBox: () => Promise.resolve() },
    ipcMain: {
      handle: (ch, cb) => handlers.invoke.set(ch, cb),
      on: (ch, cb) => handlers.on.set(ch, cb),
    },
  };
  const source = fs.readFileSync(path.join(__dirname, 'unified-chrome.cjs'), 'utf8');
  const module = { exports: {} };
  const nativeSetter = (m) => { electron.__nativeMenu = m; };
  FakeMenu.setApplicationMenu = nativeSetter;
  FakeMenu.getApplicationMenu = () => electron.__nativeMenu;

  vm.runInNewContext(source, {
    module,
    __dirname,
    require: (name) => name === 'electron' ? electron : require(name),
    console,
    Intl,
    setTimeout,
  });
  module.exports.install({ appName: 'Demo', barHeight: 32 });

  return { handlers, actions, makeWindow, FakeMenu, electron, app };
}

test('captures upstream menu, hides native chrome and pops submenus natively', async () => {
  const h = loadHarness();
  const upstreamMenu = h.FakeMenu.buildFromTemplate([
    { label: 'File', submenu: [{ label: 'Open' }] },
    { label: 'Edit', submenu: [{ label: 'Copy' }] },
  ]);
  const setAppMenu = h.electron.Menu.setApplicationMenu;
  setAppMenu(upstreamMenu);

  const w = h.makeWindow(1);
  w.webContents.session.registerPreloadScript = null;
  h.app.emit('browser-window-created', {}, w);
  assert.equal(w.visibleButtons, false);
  assert.equal(w.menu, null);

  const sender = { sender: w.webContents };
  const init = await h.handlers.invoke.get('ohos-uc:init')(sender);
  assert.deepEqual(init.items.map((x) => x.label), ['File', 'Edit']);

  const ok = await h.handlers.invoke.get('ohos-uc:popup')(sender, { index: 1, x: 20, y: 32 });
  assert.equal(ok, true);
  assert.ok(upstreamMenu.items[1].submenu.popped, 'Edit submenu popup called');
  assert.equal(upstreamMenu.items[1].submenu.popped.x, 30);
});

test('falls back to default localized menu and routes window buttons', () => {
  const h = loadHarness();
  h.electron.Menu.setApplicationMenu(null);
  const w = h.makeWindow(7);
  h.app.emit('browser-window-created', {}, w);
  const sender = { sender: w.webContents };

  return h.handlers.invoke.get('ohos-uc:init')(sender).then((st) => {
    assert.ok(st.items.length >= 5, 'default menu has app/file/edit/view/window entries');
    h.handlers.on.get('ohos-uc:action')(sender, 'toggle-maximize');
    assert.ok(h.actions.includes('minimize') === false);
    assert.equal(w.maximized, true, 'window maximized');
    h.handlers.on.get('ohos-uc:action')(sender, 'toggle-maximize');
    assert.equal(w.maximized, false, 'window restored');
    h.handlers.on.get('ohos-uc:action')(sender, 'close');
    assert.ok(h.actions.includes('close:7'));
    const appMenu = h.electron.Menu.getApplicationMenu();
    const aboutItem = appMenu.items[0].submenu.items[0];
    aboutItem.click(null, w);
    assert.equal(w.lastSent.ch, 'ohos-uc:about');
    assert.equal(w.lastSent.payload.name, 'Demo');
    assert.equal(w.lastSent.payload.version, '1.0.0');
  });
});

test('preload avoids innerHTML and handles about modal IPC', () => {
  const src = fs.readFileSync(path.join(__dirname, 'unified-chrome-preload.cjs'), 'utf8');
  assert.ok(!src.includes('.innerHTML'));
  assert.ok(src.includes("ipcRenderer.on('ohos-uc:about'"));
});
