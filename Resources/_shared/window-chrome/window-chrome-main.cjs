'use strict';

// Shared main-process window chrome helper for frameless Electron OHOS shells.
// Provides Windows/Linux-style application menu data + IPC handlers for custom
// in-window hamburger menu and compact minimize/maximize/close controls.

const CHROME_IPC_CHANNEL = 'ohos-window-chrome';
const ZOOM_STEP = 0.5;
const ZOOM_MIN = -3;
const ZOOM_MAX = 3;

const EDIT_METHODS = {
  undo: 'undo',
  redo: 'redo',
  cut: 'cut',
  copy: 'copy',
  paste: 'paste',
  'select-all': 'selectAll',
};

function isZhLocale(app) {
  let loc = '';
  try {
    if (app && typeof app.getPreferredSystemLanguages === 'function') {
      const langs = app.getPreferredSystemLanguages();
      if (Array.isArray(langs) && langs.length > 0) loc = langs[0] || '';
    }
  } catch {}
  try {
    if (!loc && app && typeof app.getLocale === 'function') loc = app.getLocale() || '';
  } catch {}
  if (!loc) {
    try { loc = Intl.DateTimeFormat().resolvedOptions().locale || ''; } catch {}
  }
  return String(loc).toLowerCase().startsWith('zh');
}

function defaultMenuTree(appName, zh) {
  const L = zh ? {
    file: '文件', closeWindow: '关闭窗口', quit: '退出',
    edit: '编辑', undo: '撤销', redo: '重做', cut: '剪切', copy: '复制', paste: '粘贴', selectAll: '全选',
    view: '视图', reload: '重新加载', forceReload: '强制重新加载', devtools: '开发者工具',
    actualSize: '实际大小', zoomIn: '放大', zoomOut: '缩小', fullscreen: '切换全屏',
    window: '窗口', minimize: '最小化', maximize: '最大化 / 还原',
    help: '帮助', about: `关于 ${appName}`,
  } : {
    file: 'File', closeWindow: 'Close Window', quit: 'Exit',
    edit: 'Edit', undo: 'Undo', redo: 'Redo', cut: 'Cut', copy: 'Copy', paste: 'Paste', selectAll: 'Select All',
    view: 'View', reload: 'Reload', forceReload: 'Force Reload', devtools: 'Toggle Developer Tools',
    actualSize: 'Actual Size', zoomIn: 'Zoom In', zoomOut: 'Zoom Out', fullscreen: 'Toggle Full Screen',
    window: 'Window', minimize: 'Minimize', maximize: 'Maximize / Restore',
    help: 'Help', about: `About ${appName}`,
  };

  const sep = (id) => ({ kind: 'separator', id });
  const item = (id, label, shortcut, request) => ({
    kind: 'item', id, label, ...(shortcut ? { shortcut } : {}), request,
  });

  return [
    {
      kind: 'submenu', id: 'file', label: L.file,
      submenu: [
        item('close-window', L.closeWindow, 'Ctrl+W', { type: 'window', command: 'close' }),
        sep('file-sep'),
        item('quit', L.quit, 'Ctrl+Q', { type: 'window', command: 'quit' }),
      ],
    },
    {
      kind: 'submenu', id: 'edit', label: L.edit,
      submenu: [
        item('undo', L.undo, 'Ctrl+Z', { type: 'edit', command: 'undo' }),
        item('redo', L.redo, 'Ctrl+Shift+Z', { type: 'edit', command: 'redo' }),
        sep('edit-sep1'),
        item('cut', L.cut, 'Ctrl+X', { type: 'edit', command: 'cut' }),
        item('copy', L.copy, 'Ctrl+C', { type: 'edit', command: 'copy' }),
        item('paste', L.paste, 'Ctrl+V', { type: 'edit', command: 'paste' }),
        sep('edit-sep2'),
        item('select-all', L.selectAll, 'Ctrl+A', { type: 'edit', command: 'select-all' }),
      ],
    },
    {
      kind: 'submenu', id: 'view', label: L.view,
      submenu: [
        item('reload', L.reload, 'Ctrl+R', { type: 'window', command: 'reload' }),
        item('force-reload', L.forceReload, 'Ctrl+Shift+R', { type: 'window', command: 'force-reload' }),
        item('devtools', L.devtools, 'Ctrl+Shift+I', { type: 'window', command: 'toggle-devtools' }),
        sep('view-sep1'),
        item('zoom-reset', L.actualSize, 'Ctrl+0', { type: 'zoom', direction: 'reset' }),
        item('zoom-in', L.zoomIn, 'Ctrl+=', { type: 'zoom', direction: 'in' }),
        item('zoom-out', L.zoomOut, 'Ctrl+-', { type: 'zoom', direction: 'out' }),
        sep('view-sep2'),
        item('fullscreen', L.fullscreen, 'F11', { type: 'window', command: 'toggle-fullscreen' }),
      ],
    },
    {
      kind: 'submenu', id: 'window', label: L.window,
      submenu: [
        item('minimize', L.minimize, null, { type: 'window', command: 'minimize' }),
        item('maximize', L.maximize, null, { type: 'window', command: 'toggle-maximize' }),
      ],
    },
    {
      kind: 'submenu', id: 'help', label: L.help,
      submenu: [
        item('about', L.about, null, { type: 'window', command: 'about' }),
      ],
    },
  ];
}

function clampZoom(level) {
  return Math.max(ZOOM_MIN, Math.min(ZOOM_MAX, Math.round(level * 2) / 2));
}

function serializeMenuItems(items, prefix = []) {
  const out = [];
  if (!Array.isArray(items)) return out;
  items.forEach((mi, idx) => {
    if (!mi || mi.visible === false) return;
    const path = [...prefix, idx];
    const id = `m-${path.join('-')}`;
    if (mi.type === 'separator') {
      out.push({ kind: 'separator', id });
      return;
    }
    const label = String(mi.label || '').replace(/&([^&])/g, '$1');
    if (mi.submenu && Array.isArray(mi.submenu.items)) {
      out.push({
        kind: 'submenu',
        id,
        label,
        enabled: mi.enabled !== false,
        submenu: serializeMenuItems(mi.submenu.items, path),
      });
      return;
    }
    out.push({
      kind: 'item',
      id,
      label,
      enabled: mi.enabled !== false,
      checkbox: mi.type === 'checkbox' || mi.type === 'radio',
      checked: Boolean(mi.checked),
      shortcut: mi.accelerator ? String(mi.accelerator).replace(/CommandOrControl|CmdOrCtrl/g, 'Ctrl') : undefined,
      request: { type: 'menu-click', path },
    });
  });
  return out;
}

function lookupMenuItem(menu, path) {
  if (!menu || !Array.isArray(path) || path.length === 0) return null;
  let items = menu.items;
  let current = null;
  for (const idx of path) {
    if (!Array.isArray(items) || !Number.isInteger(idx) || idx < 0 || idx >= items.length) return null;
    current = items[idx];
    items = current && current.submenu ? current.submenu.items : null;
  }
  return current;
}

function registerWindowChrome({
  app,
  BrowserWindow,
  dialog,
  ipcMain,
  Menu,
  appName = 'App',
  version = '',
  mode = 'integrated',
  getWindow,
  onQuit,
} = {}) {
  if (!ipcMain || typeof ipcMain.handle !== 'function') return null;

  const resolveWin = (event) => {
    if (BrowserWindow && typeof BrowserWindow.fromWebContents === 'function' && event && event.sender) {
      const fromSender = BrowserWindow.fromWebContents(event.sender);
      if (fromSender && !fromSender.isDestroyed()) return fromSender;
    }
    const w = typeof getWindow === 'function' ? getWindow() : null;
    if (w && !w.isDestroyed()) return w;
    if (BrowserWindow && typeof BrowserWindow.getFocusedWindow === 'function') {
      const f = BrowserWindow.getFocusedWindow();
      if (f && !f.isDestroyed()) return f;
    }
    return null;
  };

  const handler = async (event, req) => {
    const win = resolveWin(event);
    if (!win || !req || typeof req !== 'object' || typeof req.type !== 'string') return null;
    const wc = win.webContents;
    const zh = isZhLocale(app);

    switch (req.type) {
      case 'state': {
        let menu = null;
        try {
          const appMenu = Menu && typeof Menu.getApplicationMenu === 'function' ? Menu.getApplicationMenu() : null;
          if (appMenu && Array.isArray(appMenu.items) && appMenu.items.length > 0) {
            const serialized = serializeMenuItems(appMenu.items);
            if (serialized.length > 0) menu = serialized;
          }
        } catch {}
        return {
          appName,
          zh,
          mode,
          maximized: typeof win.isMaximized === 'function' && win.isMaximized(),
          zoomLevel: wc && typeof wc.getZoomLevel === 'function' ? wc.getZoomLevel() : 0,
          menu: menu || defaultMenuTree(appName, zh),
        };
      }
      case 'menu-click': {
        const appMenu = Menu && typeof Menu.getApplicationMenu === 'function' ? Menu.getApplicationMenu() : null;
        const mi = lookupMenuItem(appMenu, req.path);
        if (!mi || mi.enabled === false) return null;
        if (typeof mi.click === 'function') mi.click(mi, win, {});
        return { ok: true };
      }
      case 'edit': {
        const method = EDIT_METHODS[req.command];
        if (!method || !wc) return null;
        if (typeof wc[method] === 'function') wc[method]();
        return { ok: true };
      }
      case 'zoom': {
        if (!wc || !['in', 'out', 'reset'].includes(req.direction)) return null;
        const cur = typeof wc.getZoomLevel === 'function' ? wc.getZoomLevel() : 0;
        const next = req.direction === 'reset' ? 0 : clampZoom(cur + (req.direction === 'in' ? ZOOM_STEP : -ZOOM_STEP));
        if (typeof wc.setZoomLevel === 'function') wc.setZoomLevel(next);
        return { ok: true, level: next };
      }
      case 'window': {
        switch (req.command) {
          case 'minimize':
            if (typeof win.minimize === 'function') win.minimize();
            return { ok: true };
          case 'toggle-maximize':
            if (typeof win.isMaximized === 'function' && win.isMaximized()) {
              if (typeof win.unmaximize === 'function') win.unmaximize();
            } else if (typeof win.maximize === 'function') {
              win.maximize();
            }
            return { ok: true };
          case 'close':
            if (typeof win.close === 'function') win.close();
            return { ok: true };
          case 'reload':
            if (wc && typeof wc.reload === 'function') wc.reload();
            return { ok: true };
          case 'force-reload':
            if (wc && typeof wc.reloadIgnoringCache === 'function') wc.reloadIgnoringCache();
            else if (wc && typeof wc.reload === 'function') wc.reload();
            return { ok: true };
          case 'toggle-devtools':
            if (wc && typeof wc.toggleDevTools === 'function') wc.toggleDevTools();
            return { ok: true };
          case 'toggle-fullscreen':
            if (typeof win.setFullScreen === 'function') {
              win.setFullScreen(typeof win.isFullScreen !== 'function' || !win.isFullScreen());
            }
            return { ok: true };
          case 'quit':
            if (typeof onQuit === 'function') await onQuit();
            else if (app && typeof app.quit === 'function') app.quit();
            return { ok: true };
          case 'about': {
            const ver = version || (app && typeof app.getVersion === 'function' ? String(app.getVersion()) : '');
            if (dialog && typeof dialog.showMessageBox === 'function') {
              await dialog.showMessageBox(win, {
                type: 'info',
                title: zh ? `关于 ${appName}` : `About ${appName}`,
                message: ver ? `${appName} ${ver}` : appName,
                detail: `Electron ${String(process.versions.electron || '').replace(/-release$/, '')} · Chromium ${process.versions.chrome || ''}`,
                buttons: ['OK'],
              });
            }
            return { ok: true };
          }
          default:
            return null;
        }
      }
      default:
        return null;
    }
  };

  if (typeof ipcMain.removeHandler === 'function') {
    try { ipcMain.removeHandler(CHROME_IPC_CHANNEL); } catch {}
  }
  ipcMain.handle(CHROME_IPC_CHANNEL, handler);
  return handler;
}

module.exports = {
  CHROME_IPC_CHANNEL,
  defaultMenuTree,
  serializeMenuItems,
  lookupMenuItem,
  registerWindowChrome,
};
