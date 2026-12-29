'use strict';

// Runs the shell's real main.cjs against a stand-in for electron and reports what it did
// as `@@EVENT@@ {json}` lines: pages loaded, scripts run in the page, dialogs shown,
// app.exit. argv[2] is a directory holding a copy of the app files. stdin takes the
// commands "quit" (click the tray's 退出应用), "app-quit" (app.quit() menu Quit), "close" and "end".
const Module = require('node:module');
const path = require('node:path');
const readline = require('node:readline');

const appDir = process.argv[2];
const emit = (event) => process.stdout.write('@@EVENT@@' + JSON.stringify(event) + '\n');
const handlers = {};
const windowHandlers = {};
const ipcHandlers = {};
let menuItems = [];
let lastWindow = null;

class Window {
  constructor(options = {}) {
    lastWindow = this;
    this.maximized = false;
    emit({
      type: 'window',
      title: options.title,
      titleBarStyle: options.titleBarStyle,
      preload: options.webPreferences && options.webPreferences.preload,
    });
    this.webContents = {
      session: {}, on() {}, setWindowOpenHandler() {},
      zoomLevel: 0,
      executeJavaScript: async (code) => { emit({ type: 'js', code }); return true; },
      reload: () => { emit({ type: 'wc-reload' }); },
      sendInputEvent: (input) => { emit({ type: 'wc-input', input }); },
      reloadIgnoringCache: () => { emit({ type: 'wc-reload-ignore' }); },
      toggleDevTools: () => { emit({ type: 'wc-devtools' }); },
      undo() { emit({ type: 'wc-edit', method: 'undo' }); },
      redo() { emit({ type: 'wc-edit', method: 'redo' }); },
      cut() { emit({ type: 'wc-edit', method: 'cut' }); },
      copy() { emit({ type: 'wc-edit', method: 'copy' }); },
      paste() { emit({ type: 'wc-edit', method: 'paste' }); },
      selectAll() { emit({ type: 'wc-edit', method: 'selectAll' }); },
      getZoomLevel() { return this.zoomLevel; },
      setZoomLevel(level) { this.zoomLevel = level; emit({ type: 'wc-zoom', level }); },
    };
  }
  on(event, fn) { windowHandlers[event] = fn; }
  isDestroyed() { return false; }
  isMinimized() { return false; }
  getContentBounds() { return { width: 1280, height: 800 }; }
  isMaximized() { return this.maximized; }
  isFullScreen() { return Boolean(this.fullscreen); }
  setFullScreen(value) { this.fullscreen = Boolean(value); emit({ type: 'win-fullscreen', value: this.fullscreen }); }
  maximize() { this.maximized = true; emit({ type: 'win-maximize' }); }
  unmaximize() { this.maximized = false; emit({ type: 'win-unmaximize' }); }
  minimize() { emit({ type: 'win-minimize' }); }
  restore() {}
  show() {}
  hide() { emit({ type: 'win-hide' }); }
  focus() {}
  loadFile(file, options) { emit({ type: 'waiting', file: path.basename(file), state: options && options.query && options.query.state }); return Promise.resolve(); }
  loadURL(url) { emit({ type: 'load', url }); return Promise.resolve(); }
}
class Tray {
  setToolTip() {} on() {} destroy() {}
  setContextMenu(menu) { emit({ type: 'tray-menu' }); menuItems = menu; }
}
const electron = {
  app: {
    requestSingleInstanceLock: () => true,
    on: (event, handler) => { handlers[event] = handler; },
    whenReady: () => Promise.resolve(),
    getPath: (name) => path.join(process.env.TMPDIR || '/tmp', name === 'temp' ? 'tmp' : 'userData'),
    getLocale: () => 'zh-CN',
    getVersion: () => '1.4.323',
    quit() {},
    exit: (code) => { emit({ type: 'exit', code }); setTimeout(() => process.exit(0), 50); },
  },
  BrowserWindow: Window,
  ipcMain: { handle: (channel, fn) => { ipcHandlers[channel] = fn; } },
  Menu: { setApplicationMenu() {}, buildFromTemplate: (items) => items },
  Tray,
  nativeImage: { createFromPath: () => ({ isEmpty: () => false }) },
  shell: { openExternal: () => Promise.resolve() },
  dialog: {
    showMessageBox: (parent, options) => {
      emit({ type: 'dialog', options });
      if (process.env.DIALOG_HOLD) return new Promise(() => {});
      return Promise.resolve({ response: Number(process.env.DIALOG_RESPONSE || 0) });
    },
  },
};
const load = Module._load;
Module._load = function (request, ...rest) {
  return request === 'electron' ? electron : load.call(this, request, ...rest);
};
if (process.env.FAKE_EXEC_PATH) process.execPath = process.env.FAKE_EXEC_PATH;
require(path.join(appDir, 'main.cjs'));
// A test that ends the harness by signal still stops the runtime the shell started.
process.on('SIGTERM', () => {
  if (handlers['will-quit']) handlers['will-quit']();
  process.exit(0);
});
readline.createInterface({ input: process.stdin }).on('line', (line) => {
  if (line === 'quit') {
    const item = menuItems.find((entry) => entry.label === '退出应用');
    if (item) item.click();
  } else if (line === 'close') {
    windowHandlers.close?.({ defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } });
  } else if (line.startsWith('ipc:') || line.startsWith('ipc-foreign:')) {
    const foreign = line.startsWith('ipc-foreign:');
    const raw = line.slice(line.indexOf(':') + 1);
    let req = raw;
    try { req = JSON.parse(raw); } catch {}
    const tag = req && typeof req === 'object' ? JSON.stringify(req) : String(req);
    const fn = ipcHandlers['orca-shell:window-chrome'];
    Promise.resolve(fn({ sender: foreign ? {} : lastWindow.webContents }, req)).then((result) => {
      emit({ type: 'ipc-result', tag, result });
    });
  } else if (line === 'app-quit') {
    const event = { defaultPrevented: false, preventDefault() { this.defaultPrevented = true; } };
    if (handlers['before-quit']) handlers['before-quit'](event);
    if (!event.defaultPrevented) electron.app.exit(0);
  } else if (line === 'end') {
    if (handlers['will-quit']) handlers['will-quit']();
    process.exit(0);
  }
});
