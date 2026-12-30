'use strict';

// Unified OpenHarmony desktop chrome shared by all Electron HAP shells.
// - Suppresses Electron's native menu bar and window title buttons while keeping
//   the upstream application menu model for our in-window global menu bar.
// - Registers one session preload that draws the top-left menu bar and compact
//   top-right window controls in every top-level window (including child windows).

const path = require('node:path');

const PRELOAD_FILE = path.join(__dirname, 'unified-chrome-preload.cjs');
const SESSIONS = new WeakSet();

let installed = false;
let capturedMenu = null;
let defaultMenuCache = null;
let appState = null;
let electronRef = null;

function isZhLocale(app) {
  let loc = '';
  try {
    if (typeof app.getPreferredSystemLanguages === 'function') {
      const langs = app.getPreferredSystemLanguages();
      if (Array.isArray(langs) && langs.length > 0) loc = langs[0] || '';
    }
  } catch (_) {}
  try {
    if (!loc) loc = (app.getLocale && app.getLocale()) || '';
  } catch (_) {}
  if (!loc) {
    try { loc = Intl.DateTimeFormat().resolvedOptions().locale || ''; } catch (_) {}
  }
  return String(loc).toLowerCase().startsWith('zh');
}

function focusedOrSenderWin(BrowserWindow, event) {
  let w = null;
  try { w = BrowserWindow.fromWebContents(event.sender); } catch (_) {}
  if (w && !w.isDestroyed()) return w;
  const focused = BrowserWindow.getFocusedWindow();
  return focused && !focused.isDestroyed() ? focused : null;
}

function getMenuModel(app) {
  if (capturedMenu && Array.isArray(capturedMenu.items)) {
    const visible = capturedMenu.items.filter((it) => it && it.type !== 'separator' && it.visible !== false);
    const labels = visible.map((it) => String(it.label || ''));
    const stock = JSON.stringify(labels) === JSON.stringify(['Menu', 'File', 'Edit', 'View', 'Window', 'Help']) ||
      JSON.stringify(labels) === JSON.stringify(['File', 'Edit', 'View', 'Window', 'Help']);
    if (visible.length > 0 && !stock) return capturedMenu;
  }
  if (defaultMenuCache) return defaultMenuCache;
  const { Menu, dialog, BrowserWindow: BW } = electronRef;
  const zh = isZhLocale(app);
  const L = zh ? {
    about: '关于', quit: '退出', file: '文件', closeWindow: '关闭窗口',
    edit: '编辑', undo: '撤销', redo: '重做', cut: '剪切', copy: '复制', paste: '粘贴', selectAll: '全选',
    view: '视图', reload: '重新加载', zoomIn: '放大', zoomOut: '缩小', actualSize: '实际大小', fullscreen: '切换全屏',
    window: '窗口', minimize: '最小化', zoom: '最大化或还原',
  } : {
    about: 'About', quit: 'Quit', file: 'File', closeWindow: 'Close Window',
    edit: 'Edit', undo: 'Undo', redo: 'Redo', cut: 'Cut', copy: 'Copy', paste: 'Paste', selectAll: 'Select All',
    view: 'View', reload: 'Reload', zoomIn: 'Zoom In', zoomOut: 'Zoom Out', actualSize: 'Actual Size', fullscreen: 'Toggle Full Screen',
    window: 'Window', minimize: 'Minimize', zoom: 'Zoom',
  };
  const onWin = (fn) => (mi, win) => {
    const target = (win && !win.isDestroyed()) ? win : (BW.getFocusedWindow() || (appState && appState.mainWindow));
    if (target && !target.isDestroyed()) fn(target);
  };
  const wcCall = (method) => onWin((w) => { try { w.webContents[method](); } catch (_) {} });
  const template = [
    {
      label: configAppName(app, zh),
      submenu: [
        { label: `${L.about} ${configAppName(app, zh)}`, click: onWin((w) => {
          try { w.webContents.send('ohos-uc:about', { name: configAppName(app, zh), version: app.getVersion ? String(app.getVersion()) : '' }); } catch (_) {}
        }) },
        { type: 'separator' },
        { label: L.quit, accelerator: 'Ctrl+Q', click: () => app.quit() },
      ],
    },
    { label: L.file, submenu: [{ label: L.closeWindow, accelerator: 'Ctrl+W', click: onWin((w) => w.close()) }] },
    {
      label: L.edit,
      submenu: [
        { label: L.undo, accelerator: 'Ctrl+Z', click: wcCall('undo') },
        { label: L.redo, accelerator: 'Ctrl+Shift+Z', click: wcCall('redo') },
        { type: 'separator' },
        { label: L.cut, accelerator: 'Ctrl+X', click: wcCall('cut') },
        { label: L.copy, accelerator: 'Ctrl+C', click: wcCall('copy') },
        { label: L.paste, accelerator: 'Ctrl+V', click: wcCall('paste') },
        { type: 'separator' },
        { label: L.selectAll, accelerator: 'Ctrl+A', click: wcCall('selectAll') },
      ],
    },
    {
      label: L.view,
      submenu: [
        { label: L.reload, accelerator: 'Ctrl+R', click: wcCall('reload') },
        { type: 'separator' },
        { label: L.zoomIn, accelerator: 'Ctrl+=', click: onWin((w) => w.webContents.setZoomLevel(w.webContents.getZoomLevel() + 0.5)) },
        { label: L.zoomOut, accelerator: 'Ctrl+-', click: onWin((w) => w.webContents.setZoomLevel(w.webContents.getZoomLevel() - 0.5)) },
        { label: L.actualSize, accelerator: 'Ctrl+0', click: onWin((w) => w.webContents.setZoomLevel(0)) },
        { type: 'separator' },
        { label: L.fullscreen, accelerator: 'F11', click: onWin((w) => w.setFullScreen(!w.isFullScreen())) },
      ],
    },
    {
      label: L.window,
      submenu: [
        { label: L.minimize, accelerator: 'Ctrl+M', click: onWin((w) => w.minimize()) },
        { label: L.zoom, click: onWin((w) => appState.toggleMaximize(w)) },
        { type: 'separator' },
        { label: L.closeWindow, click: onWin((w) => w.close()) },
      ],
    },
    {
      label: zh ? '帮助' : 'Help',
      submenu: [
        { label: `${L.about} ${configAppName(app, zh)}`, click: onWin((w) => {
          try { w.webContents.send('ohos-uc:about', { name: configAppName(app, zh), version: app.getVersion ? String(app.getVersion()) : '' }); } catch (_) {}
        }) },
      ],
    },
  ];
  defaultMenuCache = Menu.buildFromTemplate(template);
  return defaultMenuCache;
}

function configAppName(app, zh) {
  if (appState && appState.config.appName) return appState.config.appName;
  try { return app.getName(); } catch (_) { return zh ? '应用' : 'App'; }
}

function menuEntries(app) {
  const menu = getMenuModel(app);
  return menu.items
    .filter((it) => it && it.type !== 'separator' && it.visible !== false)
    .map((item) => ({
      item,
      label: String(item.label || item.role || '').replace(/&/g, '').trim() || 'Menu',
      enabled: item.enabled !== false,
    }));
}

function serializePayload(w) {
  const app = appState.app;
  const entries = menuEntries(app);
  const maximized = w ? appState.isMaximized(w) : false;
  return {
    maximized,
    items: entries.map((e) => ({ label: e.label, enabled: e.enabled })),
    hideSelectors: appState.config.hideSelectors || [],
    cssRules: appState.config.cssRules || [],
    barHeight: appState.config.barHeight || 32,
    zh: isZhLocale(app),
  };
}

function pushUpdate(w) {
  if (!w || w.isDestroyed()) return;
  try { w.webContents.send('ohos-uc:update', serializePayload(w)); } catch (_) {}
}

function broadcastMenu() {
  if (!electronRef || !electronRef.BrowserWindow) return;
  for (const w of electronRef.BrowserWindow.getAllWindows()) pushUpdate(w);
}

function hideNativeChrome(w) {
  if (!w || w.isDestroyed()) return;
  try { if (typeof w.setWindowButtonVisibility === 'function') w.setWindowButtonVisibility(false); } catch (_) {}
  try { if (typeof w.setMenuBarVisibility === 'function') w.setMenuBarVisibility(false); } catch (_) {}
  try { if (typeof w.setAutoHideMenuBar === 'function') w.setAutoHideMenuBar(true); } catch (_) {}
  try { if (typeof w.setMenu === 'function') w.setMenu(null); } catch (_) {}
}

function registerSessionPreload(ses) {
  if (!ses || SESSIONS.has(ses)) return;
  SESSIONS.add(ses);
  try {
    if (typeof ses.registerPreloadScript === 'function') {
      ses.registerPreloadScript({ type: 'frame', filePath: PRELOAD_FILE });
    } else if (typeof ses.setPreloads === 'function') {
      ses.setPreloads([...(ses.getPreloads ? ses.getPreloads() : []), PRELOAD_FILE]);
    }
  } catch (err) {
    console.error('[unified-chrome] failed to register session preload: ' + String(err));
  }
}

function install(config = {}) {
  if (installed) return;
  installed = true;
  const electron = require('electron');
  electronRef = electron;
  const { app, BrowserWindow, Menu, ipcMain } = electron;

  const maxKnown = new WeakMap();
  const state = {
    config,
    app,
    maxKnown,
    isMaximized(w) {
      const known = maxKnown.get(w);
      if (known !== undefined) return known;
      let cur = false;
      try { cur = !!w.isMaximized(); } catch (_) {}
      maxKnown.set(w, cur);
      return cur;
    },
    toggleMaximize(w) {
      if (!w || w.isDestroyed()) return;
      const next = !state.isMaximized(w);
      maxKnown.set(w, next);
      try { if (next) w.maximize(); else w.unmaximize(); } catch (_) {}
      pushUpdate(w);
    },
  };
  appState = state;

  // Capture the upstream application menu object and keep native menu chrome off.
  try {
    Menu.setApplicationMenu = function (m) {
      if (m && Array.isArray(m.items) && m.items.length > 0) {
        capturedMenu = m;
        defaultMenuCache = null;
      } else if (m === null || m === undefined) {
        capturedMenu = null;
        defaultMenuCache = null;
      }
      broadcastMenu();
    };
    Menu.getApplicationMenu = function () {
      return capturedMenu || getMenuModel(app);
    };
  } catch (_) {}

  try {
    const proto = BrowserWindow.prototype;
    if (proto && typeof proto.setMenu === 'function') {
      const origSetMenu = proto.setMenu;
      proto.setMenu = function (m) {
        if (m && Array.isArray(m.items) && m.items.length > 0) capturedMenu = m;
        try { return origSetMenu.call(this, null); } catch (_) {}
      };
    }
    if (proto && typeof proto.removeMenu === 'function') {
      proto.removeMenu = function () {
        try { return this.setMenu(null); } catch (_) {}
      };
    }
  } catch (_) {}

  function attachWindow(w) {
    if (!w || w.isDestroyed()) return;
    maxKnown.set(w, false);
    hideNativeChrome(w);
    try { registerSessionPreload(w.webContents.session); } catch (_) {}
    const sync = () => { hideNativeChrome(w); pushUpdate(w); };
    w.on('maximize', sync);
    w.on('unmaximize', sync);
    w.on('show', sync);
    w.on('ready-to-show', sync);
    w.on('focus', hideNativeChrome.bind(null, w));
    w.webContents.on('did-finish-load', sync);
    w.webContents.on('dom-ready', () => hideNativeChrome(w));
  }

  app.on('browser-window-created', (_e, w) => attachWindow(w));
  app.on('web-contents-created', (_e, contents) => {
    try {
      if (typeof contents.getType === 'function' && contents.getType() !== 'window') return;
      registerSessionPreload(contents.session);
    } catch (_) {}
  });

  ipcMain.handle('ohos-uc:init', async (event) => {
    const w = focusedOrSenderWin(BrowserWindow, event);
    return serializePayload(w);
  });
  ipcMain.on('ohos-uc:action', (event, action) => {
    const w = focusedOrSenderWin(BrowserWindow, event);
    if (!w) return;
    try {
      if (action === 'minimize') w.minimize();
      else if (action === 'toggle-maximize') state.toggleMaximize(w);
      else if (action === 'close') w.close();
    } catch (err) {
      console.error('[unified-chrome] action failed: ' + String(err));
    }
    setTimeout(() => pushUpdate(w), 150);
  });
  ipcMain.handle('ohos-uc:popup', async (event, req) => {
    const w = focusedOrSenderWin(BrowserWindow, event);
    if (!w || !req || typeof req.index !== 'number') return false;
    const entries = menuEntries(app);
    const entry = entries[req.index];
    if (!entry) return false;
    try {
      if (entry.item.submenu) {
        const zoom = (w.webContents.getZoomFactor && w.webContents.getZoomFactor()) || 1;
        const x = Math.round((Number(req.x) || 0) * zoom);
        const y = Math.round((Number(req.y) || 0) * zoom);
        await new Promise((resolve) => {
          entry.item.submenu.popup({ window: w, x, y, callback: () => resolve(true) });
        });
        pushUpdate(w);
        return true;
      }
      if (typeof entry.item.click === 'function') {
        entry.item.click(entry.item, w, {});
      }
      return true;
    } catch (err) {
      console.error('[unified-chrome] popup menu failed: ' + String(err));
      return false;
    }
  });

  try {
    for (const w of BrowserWindow.getAllWindows()) attachWindow(w);
  } catch (_) {}
}

module.exports = { install };
