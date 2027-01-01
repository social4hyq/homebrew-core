'use strict';

let hostSpawnEnv = (env) => env;
try { ({ hostSpawnEnv } = require('./spawn-env.cjs')); } catch {}
const fs = require('node:fs');
const path = require('node:path');
const electron = require('electron');
const { app, BrowserWindow, dialog, ipcMain, Menu } = electron;
const { registerWindowChrome } = require('./window-chrome-main.cjs');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});

registerWindowChrome({ app, BrowserWindow, dialog, ipcMain, Menu, appName: 'Multica', mode: 'overlay' });
const wcPreloadPath = typeof __dirname === 'string' ? path.join(__dirname, 'window-chrome-preload.cjs') : '';
const INLINE_CHROME_CSS =
  'html body #ohos-wc-bar { height: 40px !important; padding: 0 8px 0 10px !important; }\n' +
  'header[data-slot="main-top-bar"] { padding-right: 120px !important; }\n';
const attachedChromeSessions = new WeakSet();
const OrigBrowserWindow = BrowserWindow;
if (typeof OrigBrowserWindow === 'function') {
  const PatchedBrowserWindow = new Proxy(OrigBrowserWindow, {
    construct(target, args, newTarget) {
      const opts = args[0] && typeof args[0] === 'object' ? { ...args[0] } : {};
      if (opts.frame !== false && !opts.titleBarStyle) opts.titleBarStyle = 'hidden';
      if (opts.autoHideMenuBar === undefined) opts.autoHideMenuBar = true;
      const win = Reflect.construct(target, [opts, ...args.slice(1)], newTarget);
      try {
        if (typeof win.setMenuBarVisibility === 'function') win.setMenuBarVisibility(false);
        const ses = win.webContents && win.webContents.session;
        if (ses && !attachedChromeSessions.has(ses) && typeof ses.setPreloads === 'function') {
          attachedChromeSessions.add(ses);
          const prev = typeof ses.getPreloads === 'function' ? ses.getPreloads() : [];
          if (!prev.includes(wcPreloadPath)) ses.setPreloads([...prev, wcPreloadPath]);
        }
        if (win.webContents && typeof win.webContents.on === 'function' && typeof win.webContents.insertCSS === 'function') {
          win.webContents.on('dom-ready', () => {
            try { win.webContents.insertCSS(INLINE_CHROME_CSS).catch(() => {}); } catch {}
          });
        }
      } catch {}
      return win;
    },
  });
  try {
    const Module = require('node:module');
    const origLoad = Module._load;
    const wrappedElectron = new Proxy(electron, {
      get(target, prop, receiver) {
        if (prop === 'BrowserWindow') return PatchedBrowserWindow;
        return Reflect.get(target, prop, receiver);
      },
    });
    Module._load = function (request, parent, isMain) {
      if (request === 'electron') return wrappedElectron;
      return origLoad.call(this, request, parent, isMain);
    };
  } catch {}
}

// Use the same sandbox profile directory as previous embedded releases.
const home = app.getPath('userData');
const libs = path.dirname(process.execPath);
const prefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const prefix = prefixes.find(p => fs.existsSync(path.join(p, 'bin', 'brew')))
  || prefixes.find(p => fs.existsSync(path.join(p, 'bin'))) || prefixes[1];
const cleanedParentEnv = hostSpawnEnv(process.env, { bundleLibraryDirs: [libs] });
for (const key of ['HOME', 'TMPDIR', 'XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME', 'LD_LIBRARY_PATH']) {
  if (cleanedParentEnv[key] === undefined) delete process.env[key];
  else process.env[key] = cleanedParentEnv[key];
}
Object.assign(process.env, {
  HOME: home,
  TMPDIR: path.join(home, 'tmp'),
  XDG_CONFIG_HOME: path.join(home, 'config'),
  XDG_DATA_HOME: path.join(home, 'data'),
  XDG_STATE_HOME: path.join(home, 'state'),
  XDG_CACHE_HOME: path.join(home, 'cache'),
  MULTICA_AGENT_TEMP_BASE: path.join(home, 'cache', 'multica-agent'),
  PATH: [libs, path.join(prefix, 'bin'), '/system/bin', '/usr/bin', '/bin'].join(':'),
  HOMEBREW_PREFIX: prefix,
  SHELL: '/bin/sh',
});
for (const directory of [home, process.env.TMPDIR, process.env.XDG_CONFIG_HOME,
  process.env.XDG_DATA_HOME, process.env.XDG_STATE_HOME, process.env.MULTICA_AGENT_TEMP_BASE]) {
  fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
}
require('./out/main/index.js');
