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

function stripMnemonics(label) {
  return String(label || '')
    .replace(/&&/g, '\u0000')
    .replace(/&/g, '')
    .replace(/\u0000/g, '&')
    .replace(/\s{2,}/g, ' ')
    .trim();
}

function formatAccelerator(acc) {
  if (!acc) return '';
  return String(acc)
    .replace(/CommandOrControl|CmdOrCtrl/gi, 'Ctrl')
    .replace(/\b(Command|Cmd)\b/gi, 'Ctrl');
}

const ROLE_LABELS = {
  about: ['About', '关于'],
  help: ['Help', '帮助'],
  file: ['File', '文件'],
  edit: ['Edit', '编辑'],
  view: ['View', '视图'],
  window: ['Window', '窗口'],
  undo: ['Undo', '撤销'],
  redo: ['Redo', '重做'],
  cut: ['Cut', '剪切'],
  copy: ['Copy', '复制'],
  paste: ['Paste', '粘贴'],
  pasteandmatchstyle: ['Paste and Match Style', '粘贴并匹配样式'],
  delete: ['Delete', '删除'],
  selectall: ['Select All', '全选'],
  quit: ['Quit', '退出'],
  close: ['Close Window', '关闭窗口'],
  minimize: ['Minimize', '最小化'],
  maximize: ['Maximize', '最大化'],
  unmaximize: ['Restore', '还原'],
  zoom: ['Zoom', '缩放'],
  reload: ['Reload', '重新加载'],
  forcereload: ['Force Reload', '强制重新加载'],
  toggledevtools: ['Toggle Developer Tools', '切换开发者工具'],
  togglefullscreen: ['Toggle Full Screen', '切换全屏'],
  resetzoom: ['Actual Size', '实际大小'],
  zoomin: ['Zoom In', '放大'],
  zoomout: ['Zoom Out', '缩小'],
  hide: ['Hide', '隐藏'],
  hideothers: ['Hide Others', '隐藏其他'],
  unhide: ['Show All', '全部显示'],
};

function roleLabel(role, zh) {
  const key = String(role || '').toLowerCase();
  if (ROLE_LABELS[key]) return ROLE_LABELS[key][zh ? 1 : 0];
  if (!key) return '';
  return key.charAt(0).toUpperCase() + key.slice(1);
}

function itemLabel(item, zh) {
  return stripMnemonics(item && item.label) || roleLabel(item && item.role, zh);
}

function cleanSeparators(list) {
  const out = [];
  for (const node of list) {
    if (node.type === 'separator') {
      if (out.length === 0 || out[out.length - 1].type === 'separator') continue;
    }
    out.push(node);
  }
  while (out.length && out[out.length - 1].type === 'separator') out.pop();
  return out;
}

function serializeMenuItems(items, zh, depth = 0) {
  if (!Array.isArray(items)) return [];
  const out = [];
  const max = Math.min(items.length, 400);
  for (let i = 0; i < max; i++) {
    const it = items[i];
    if (!it || it.visible === false) continue;
    const t = it.type === 'separator' ? 'separator' : (it.submenu ? 'submenu' : (it.type || 'normal'));
    if (t === 'separator') {
      out.push({ type: 'separator', rawIndex: i });
      continue;
    }
    const node = {
      type: t,
      label: itemLabel(it, zh) || 'Item',
      enabled: it.enabled !== false,
      checked: !!it.checked,
      accelerator: formatAccelerator(it.accelerator),
      rawIndex: i,
      hasSub: false,
    };
    if (t === 'submenu' || (it.submenu && Array.isArray(it.submenu.items))) {
      node.type = 'submenu';
      node.hasSub = true;
      node.sub = depth < 10 ? serializeMenuItems(it.submenu && it.submenu.items, zh, depth + 1) : [];
    }
    out.push(node);
  }
  return cleanSeparators(out);
}

function menuEntries(app) {
  const zh = isZhLocale(app);
  const menu = getMenuModel(app);
  return menu.items
    .filter((it) => it && it.type !== 'separator' && it.visible !== false)
    .map((item) => ({
      item,
      label: itemLabel(item, zh) || 'Menu',
      enabled: item.enabled !== false,
      hasSub: !!(item.submenu && Array.isArray(item.submenu.items)),
    }));
}

function resolveMenuPath(app, pathArr) {
  if (!Array.isArray(pathArr) || pathArr.length === 0 || pathArr.length > 24) return null;
  for (const n of pathArr) {
    if (typeof n !== 'number' || !Number.isInteger(n) || n < 0) return null;
  }
  const entries = menuEntries(app);
  const root = entries[pathArr[0]];
  if (!root) return null;
  let item = root.item;
  let parent = null;
  for (let k = 1; k < pathArr.length; k++) {
    if (!item || !item.submenu || !Array.isArray(item.submenu.items)) return null;
    parent = item;
    const siblings = item.submenu.items;
    if (pathArr[k] >= siblings.length) return null;
    item = siblings[pathArr[k]];
  }
  if (!item || item.visible === false || item.enabled === false) return null;
  return { item, parent, siblings: parent && parent.submenu ? parent.submenu.items : null };
}

function runRoleFallback(role, app, w) {
  const r = String(role || '').toLowerCase();
  const wc = w && !w.isDestroyed() && w.webContents;
  try {
    if (r === 'undo' && wc) wc.undo();
    else if (r === 'redo' && wc) wc.redo();
    else if (r === 'cut' && wc) wc.cut();
    else if (r === 'copy' && wc) wc.copy();
    else if (r === 'paste' && wc) wc.paste();
    else if (r === 'selectall' && wc) wc.selectAll();
    else if (r === 'reload' && wc) wc.reload();
    else if (r === 'toggledevtools' && wc && wc.toggleDevTools) wc.toggleDevTools();
    else if (r === 'resetzoom' && wc) wc.setZoomLevel(0);
    else if (r === 'zoomin' && wc) wc.setZoomLevel(wc.getZoomLevel() + 0.5);
    else if (r === 'zoomout' && wc) wc.setZoomLevel(wc.getZoomLevel() - 0.5);
    else if (r === 'minimize' && w) w.minimize();
    else if (r === 'close' && w) w.close();
    else if (r === 'quit') app.quit();
  } catch (_) {}
}

function executeMenuItem(resolved, app, w) {
  const { item, siblings } = resolved;
  if (item.type === 'checkbox' && typeof item.checked === 'boolean') {
    item.checked = !item.checked;
  } else if (item.type === 'radio' && typeof item.checked === 'boolean') {
    if (Array.isArray(siblings)) {
      for (const s of siblings) {
        if (s && s !== item && s.type === 'radio' && typeof s.checked === 'boolean') s.checked = false;
      }
    }
    item.checked = true;
  }
  if (typeof item.click === 'function') {
    item.click(item, w, {});
  } else {
    runRoleFallback(item.role, app, w);
  }
}

function serializePayload(w) {
  const app = appState.app;
  const entries = menuEntries(app);
  const maximized = w ? appState.isMaximized(w) : false;
  return {
    maximized,
    items: entries.map((e) => ({ label: e.label, enabled: e.enabled, hasSub: e.hasSub })),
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
  ipcMain.handle('ohos-uc:menu-root', async (event, req) => {
    const zh = isZhLocale(app);
    if (!req || typeof req.index !== 'number' || !Number.isInteger(req.index)) return { items: [] };
    const entries = menuEntries(app);
    const entry = entries[req.index];
    if (!entry || entry.item.enabled === false) return { items: [] };
    if (!entry.item.submenu || !Array.isArray(entry.item.submenu.items)) return { leaf: true, items: [] };
    try {
      return { label: entry.label, items: serializeMenuItems(entry.item.submenu.items, zh, 0) };
    } catch (err) {
      console.error('[unified-chrome] serialize menu failed: ' + String(err));
      return { items: [] };
    }
  });

  ipcMain.handle('ohos-uc:menu-click', async (event, req) => {
    const w = focusedOrSenderWin(BrowserWindow, event);
    if (!w || !req || !Array.isArray(req.path)) return false;
    try {
      const resolved = resolveMenuPath(app, req.path);
      if (!resolved) return false;
      executeMenuItem(resolved, app, w);
      setTimeout(() => broadcastMenu(), 120);
      return true;
    } catch (err) {
      console.error('[unified-chrome] menu click failed: ' + String(err));
      return false;
    }
  });

  try {
    for (const w of BrowserWindow.getAllWindows()) attachWindow(w);
  } catch (_) {}
}

module.exports = {
  install,
  stripMnemonics,
  formatAccelerator,
  serializeMenuItems,
  resolveMenuPath,
  executeMenuItem,
};
