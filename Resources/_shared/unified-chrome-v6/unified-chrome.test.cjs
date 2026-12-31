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
  const actions = [];
  app.quit = () => actions.push('app.quit');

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
      redo: () => actions.push(`redo:${id}`),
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
    constructor(items) {
      this.items = items.map((it) => {
        if (it instanceof FakeMenuItem) return it;
        const node = new FakeMenuItem(it);
        return node;
      });
    }
    popup(opts) {
      this.popped = opts;
      FakeMenu.lastPopup = opts;
      setTimeout(() => { if (opts.callback) opts.callback(); }, 0);
    }
    static buildFromTemplate(items) { return new FakeMenu(items); }
  }

  class FakeMenuItem {
    constructor(opts) {
      Object.assign(this, opts);
      if (!this.type) this.type = this.submenu ? 'submenu' : 'normal';
      if (Array.isArray(opts.submenu)) this.submenu = new FakeMenu(opts.submenu);
    }
  }

  class FakeBrowserWindow extends EventEmitter {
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
  const api = module.exports;
  api.install({ appName: 'Demo', barHeight: 32 });

  return { handlers, actions, makeWindow, FakeMenu, electron, app, api };
}

test('captures upstream menu, hides native chrome and serves custom menu tree without native popup', async () => {
  const h = loadHarness();
  const upstreamMenu = h.FakeMenu.buildFromTemplate([
    {
      label: '&File',
      submenu: [
        { type: 'separator' },
        { label: 'Open', accelerator: 'CommandOrControl+O', click: (it, win) => win && win.webContents.undo() },
        { type: 'separator' },
        { label: 'HiddenItem', visible: false },
        {
          label: 'Recent',
          submenu: [
            { label: 'A.txt', type: 'checkbox', checked: true },
            { label: 'B.txt', type: 'checkbox', checked: false },
          ],
        },
      ],
    },
    { label: 'Edit', submenu: [{ label: 'Copy' }] },
  ]);
  h.electron.Menu.setApplicationMenu(upstreamMenu);

  const w = h.makeWindow(1);
  h.app.emit('browser-window-created', {}, w);
  assert.equal(w.visibleButtons, false);
  assert.equal(w.menu, null);

  const sender = { sender: w.webContents };
  const init = await h.handlers.invoke.get('ohos-uc:init')(sender);
  assert.deepEqual(init.items.map((x) => x.label), ['File', 'Edit']);
  assert.equal(init.items[0].hasSub, true);

  const root = await h.handlers.invoke.get('ohos-uc:menu-root')(sender, { index: 0 });
  assert.equal(root.label, 'File');
  assert.equal(root.items.length, 3, 'invisible items and leading separators removed');
  assert.equal(root.items.map((x) => x.type).join(','), 'normal,separator,submenu');
  assert.equal(root.items[0].accelerator, 'Ctrl+O');
  assert.equal(root.items[0].rawIndex, 1, 'rawIndex points back to upstream submenu.items');
  assert.equal(root.items[2].hasSub, true);
  assert.equal(root.items[2].sub.length, 2);
  assert.equal(root.items[2].sub[0].checked, true);

  // Click nested checkbox item via path [topIdx, rawIndexOfRecent, rawIndexOfChild].
  const ok = await h.handlers.invoke.get('ohos-uc:menu-click')(sender, { path: [0, 4, 1] });
  assert.equal(ok, true);
  assert.equal(upstreamMenu.items[0].submenu.items[4].submenu.items[1].checked, true, 'checkbox toggled');
  assert.ok(!upstreamMenu.items[0].submenu.popped, 'no native Menu.popup used');

  // Hidden items cannot be triggered.
  const hiddenOk = await h.handlers.invoke.get('ohos-uc:menu-click')(sender, { path: [0, 3] });
  assert.equal(hiddenOk, false);
});

test('radio groups, role fallbacks and live disabled checks work', async () => {
  const h = loadHarness();
  const m = h.FakeMenu.buildFromTemplate([
    {
      label: 'View',
      submenu: [
        { label: 'Light', type: 'radio', checked: true },
        { label: 'Dark', type: 'radio', checked: false },
        { label: 'Disabled', enabled: false, click: () => { throw new Error('must not run'); } },
        { type: 'separator' },
        { role: 'zoomIn' },
      ],
    },
  ]);
  h.electron.Menu.setApplicationMenu(m);
  const w = h.makeWindow(3);
  const sender = { sender: w.webContents };

  await h.handlers.invoke.get('ohos-uc:menu-click')(sender, { path: [0, 1] });
  assert.equal(m.items[0].submenu.items[0].checked, false);
  assert.equal(m.items[0].submenu.items[1].checked, true);

  assert.equal(await h.handlers.invoke.get('ohos-uc:menu-click')(sender, { path: [0, 2] }), false);
  assert.equal(await h.handlers.invoke.get('ohos-uc:menu-click')(sender, { path: [0, 4] }), true);
});

test('falls back to default localized menu and routes window buttons', async () => {
  const h = loadHarness();
  h.electron.Menu.setApplicationMenu(null);
  const w = h.makeWindow(7);
  h.app.emit('browser-window-created', {}, w);
  const sender = { sender: w.webContents };

  const st = await h.handlers.invoke.get('ohos-uc:init')(sender);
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

test('label and accelerator helpers handle escapes and roles', () => {
  const h = loadHarness();
  assert.equal(h.api.stripMnemonics('&File && &Open'), 'File & Open');
  assert.equal(h.api.formatAccelerator('CommandOrControl+Shift+Z'), 'Ctrl+Shift+Z');
  assert.equal(h.api.formatAccelerator('Cmd+S'), 'Ctrl+S');
  const ser = h.api.serializeMenuItems([{ role: 'undo' }, { label: '&Save & As', type: 'checkbox' }], true, 0);
  assert.equal(ser[0].label, '撤销');
  assert.equal(ser[1].label, 'Save As');
});

test('preload avoids innerHTML and handles about modal IPC', () => {
  const src = fs.readFileSync(path.join(__dirname, 'unified-chrome-preload.cjs'), 'utf8');
  assert.ok(!src.includes('.innerHTML'));
  assert.ok(src.includes("ipcRenderer.on('ohos-uc:about'"));
  assert.ok(!src.includes("ohos-uc:popup"), 'preload no longer invokes native popup menus');
});

class FakeStyle {
  constructor() { this._m = new Map(); }
  setProperty(k, v) { this._m.set(k, String(v)); }
  getPropertyValue(k) { return this._m.has(k) ? this._m.get(k) : ''; }
}

class FakeEl {
  constructor(tag) {
    this.tagName = String(tag || 'div').toUpperCase();
    this.children = [];
    this.parentNode = null;
    this.attributes = {};
    this.dataset = {};
    this.style = new FakeStyle();
    this.listeners = {};
    this.shadowRoot = null;
    this.disabled = false;
    this.classList = { add() {}, remove() {} };
    this._text = '';
    this.id = '';
  }
  get textContent() {
    if (this.children.length === 0) return this._text;
    return this._text + this.children.map((c) => c.textContent).join('');
  }
  set textContent(v) {
    this._text = String(v ?? '');
    for (const c of this.children.slice()) c.parentNode = null;
    this.children = [];
  }
  get firstChild() { return this.children[0] || null; }
  get isConnected() {
    let p = this;
    while (p) {
      if (p._isDoc) return true;
      p = p.parentNode || (p._isShadow ? p._host : null);
    }
    return false;
  }
  setAttribute(k, v) { this.attributes[k] = String(v); }
  getAttribute(k) { return Object.prototype.hasOwnProperty.call(this.attributes, k) ? this.attributes[k] : null; }
  attachShadow() {
    const s = new FakeEl('#shadow-root');
    s._isShadow = true;
    s._host = this;
    s.parentNode = null;
    this.shadowRoot = s;
    return s;
  }
  appendChild(c) {
    if (c.parentNode) c.parentNode.removeChild(c);
    this.children.push(c);
    c.parentNode = this;
    return c;
  }
  removeChild(c) {
    const i = this.children.indexOf(c);
    if (i >= 0) this.children.splice(i, 1);
    c.parentNode = null;
    return c;
  }
  remove() { if (this.parentNode) this.parentNode.removeChild(this); }
  contains(other) {
    let p = other;
    while (p) {
      if (p === this) return true;
      p = p.parentNode || (p._isShadow ? p._host : null);
    }
    return false;
  }
  getElementsByTagName(tag) {
    const out = [];
    const want = String(tag).toUpperCase();
    walkDom(this, (n) => {
      if (n !== this && n.tagName && (want === '*' || n.tagName === want)) out.push(n);
    });
    return out;
  }
  addEventListener(type, fn) { (this.listeners[type] || (this.listeners[type] = [])).push(fn); }
  removeEventListener() {}
  scrollIntoView() {}
  focus() {}
  getBoundingClientRect() {
    const idx = this.attributes['data-uc-menu-title'];
    if (idx !== undefined) {
      const i = Number(idx);
      return { left: 36 + i * 60, right: 36 + (i + 1) * 60, top: 2, bottom: 28, width: 60, height: 26 };
    }
    if (this.attributes['data-uc-menu-panel'] !== undefined) {
      return { left: Number((this.style.getPropertyValue('left') || '0').replace('px', '')) || 0, top: Number((this.style.getPropertyValue('top') || '0').replace('px', '')) || 32, width: 240, height: Math.min(600, 20 + this.children.length * 30) };
    }
    if (this.attributes.role === 'menuitem') return { left: 10, right: 240, top: 36 + this._rowPos * 30, bottom: 64 + this._rowPos * 30, width: 230, height: 28 };
    return { left: 0, right: 1200, top: 0, bottom: 32, width: 1200, height: 32 };
  }
  path() {
    const out = [];
    let p = this;
    while (p) {
      out.push(p);
      if (p._isShadow) { p = p._host; continue; }
      p = p.parentNode || null;
    }
    out.push(this._doc);
    return out;
  }
  fire(type, extra = {}) {
    const ev = {
      type,
      target: this,
      defaultPrevented: false,
      propagationStopped: false,
      preventDefault() { this.defaultPrevented = true; },
      stopPropagation() { this.propagationStopped = true; },
      composedPath: () => this.path(),
      ...extra,
    };
    for (const fn of (this.listeners[type] || []).slice()) fn(ev);
    return ev;
  }
}

function walkDom(node, fn) {
  fn(node);
  for (const c of node.children || []) walkDom(c, fn);
  if (node.shadowRoot) walkDom(node.shadowRoot, fn);
}

async function runPreloadDom() {
  const docListeners = {};
  const winListeners = {};
  const invoked = [];
  const sent = [];
  const menusByRoot = [
    [
      { type: 'normal', label: 'New', enabled: true, checked: false, accelerator: 'Ctrl+N', rawIndex: 0, hasSub: false },
      { type: 'submenu', label: 'Recent', enabled: true, checked: false, rawIndex: 1, hasSub: true, sub: [
        { type: 'normal', label: 'One.txt', enabled: true, rawIndex: 0, hasSub: false },
        { type: 'normal', label: 'Two.txt', enabled: true, rawIndex: 1, hasSub: false },
      ] },
    ],
    [
      { type: 'normal', label: 'Copy', enabled: true, rawIndex: 0, hasSub: false },
      { type: 'normal', label: 'Paste', enabled: true, rawIndex: 2, hasSub: false },
    ],
    [
      { type: 'normal', label: 'Zoom', enabled: true, rawIndex: 0, hasSub: false },
    ],
  ];

  const document = new FakeEl('#document');
  document._isDoc = true;
  document._doc = document;
  document.documentElement = new FakeEl('html');
  document.body = new FakeEl('body');
  document.documentElement.appendChild(document.body);
  document.documentElement._doc = document;
  document.body._doc = document;
  document.appendChild(document.documentElement);
  document.readyState = 'complete';
  document.visibilityState = 'visible';
  document.title = 'TestDoc';
  document.createElement = (tag) => { const e = new FakeEl(tag); e._doc = document; return e; };
  document.createElementNS = (_ns, tag) => { const e = new FakeEl(tag); e._doc = document; return e; };
  document.querySelectorAll = () => [];
  document.elementsFromPoint = () => [];
  document.addEventListener = (type, fn) => { (docListeners[type] || (docListeners[type] = [])).push(fn); };

  const ipcRenderer = {
    invoke: (ch, arg) => {
      invoked.push({ ch, arg });
      if (ch === 'ohos-uc:init') {
        return Promise.resolve({
          maximized: false,
          items: [
            { label: 'File', enabled: true, hasSub: true },
            { label: 'Edit', enabled: true, hasSub: true },
            { label: 'View', enabled: true, hasSub: true },
          ],
          hideSelectors: [], cssRules: [], barHeight: 32, zh: true,
        });
      }
      if (ch === 'ohos-uc:menu-root') return Promise.resolve({ label: 'M', items: menusByRoot[arg.index] || [] });
      return Promise.resolve(true);
    },
    send: (ch, arg) => { sent.push({ ch, arg }); },
    on: () => {},
  };

  const sandbox = {
    require: (name) => name === 'electron' ? { ipcRenderer } : require(name),
    console, Intl, Promise,
    setTimeout, clearTimeout, setInterval: () => 1, clearInterval: () => {},
    document,
    MutationObserver: class { observe() {} disconnect() {} },
    getComputedStyle: (el) => ({ color: 'rgb(30,30,30)', backgroundColor: 'rgba(0,0,0,0)', position: (el && el._pos) || 'static', getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  sandbox.window = sandbox;
  sandbox.top = sandbox;
  sandbox.self = sandbox;
  sandbox.innerWidth = 1200;
  sandbox.innerHeight = 800;
  sandbox.addEventListener = (type, fn) => { (winListeners[type] || (winListeners[type] = [])).push(fn); };
  sandbox.removeEventListener = () => {};

  const src = fs.readFileSync(path.join(__dirname, 'unified-chrome-preload.cjs'), 'utf8');
  vm.runInNewContext(src, sandbox);

  const tick = () => new Promise((r) => setTimeout(r, 15));
  await tick();

  const panels = () => {
    const out = [];
    walkDom(document, (n) => { if (n.getAttribute && n.getAttribute('data-uc-menu-panel') !== null) out.push(n); });
    return out.sort((a, b) => Number(a.getAttribute('data-uc-menu-panel')) - Number(b.getAttribute('data-uc-menu-panel')));
  };
  const titles = () => {
    const out = [];
    walkDom(document, (n) => { if (n.getAttribute && n.getAttribute('data-uc-menu-title') !== null) out.push(n); });
    return out.sort((a, b) => Number(a.getAttribute('data-uc-menu-title')) - Number(b.getAttribute('data-uc-menu-title')));
  };
  const rowsIn = (panel) => {
    const out = [];
    for (const c of panel.children) if (c.getAttribute('role') === 'menuitem') out.push(c);
    return out;
  };

  assert.equal(titles().length, 3, 'menu bar rendered three top-level titles');
  const t = titles();

  // 1. Click first title opens custom dropdown level 0 (no native popup IPC).
  t[0].fire('click');
  await tick();
  assert.equal(panels().length, 1, 'level-0 dropdown opens on click');
  assert.equal(t[0].getAttribute('aria-expanded'), 'true');
  assert.equal(invoked.filter((x) => x.ch === 'ohos-uc:popup').length, 0, 'never uses native popup');

  // 2. Hover a submenu item opens flyout level 1 locally.
  const l0rows = rowsIn(panels()[0]);
  l0rows[1].fire('mouseenter');
  assert.equal(panels().length, 2, 'hovering submenu row opens flyout without IPC');
  assert.equal(rowsIn(panels()[1]).length, 2);

  // 3. While open, hovering sibling top-level title switches menu (RSCode behavior).
  t[1].fire('mouseenter');
  await tick();
  assert.equal(panels().length, 1, 'switched root closes stale submenus');
  assert.equal(t[0].getAttribute('aria-expanded'), 'false');
  assert.equal(t[1].getAttribute('aria-expanded'), 'true');
  assert.equal(rowsIn(panels()[0])[0].textContent.includes('Copy'), true, 'second menu items shown');

  // 4. Clicking a leaf item executes it via main IPC and closes all menus.
  const leafRows = rowsIn(panels()[0]);
  leafRows[1].fire('click');
  await tick();
  assert.equal(panels().length, 0, 'all menus close after item click');
  const clicks = invoked.filter((x) => x.ch === 'ohos-uc:menu-click');
  assert.equal(clicks.length, 1);
  assert.equal(clicks[0].arg.path.join(','), '1,2', 'path uses top index and rawIndex');

  // 5. Clicking same title toggles closed; Escape closes; outside mousedown closes; cross-title click switches cleanly.
  t[0].fire('click');
  await tick();
  assert.equal(panels().length, 1);
  t[0].fire('click');
  await tick();
  assert.equal(panels().length, 0, 'second click on same title closes menu');

  t[2].fire('click');
  await tick();
  assert.equal(panels().length, 1);
  for (const fn of (winListeners.keydown || []).slice()) fn({ key: 'Escape', preventDefault() {}, stopPropagation() {} });
  assert.equal(panels().length, 0, 'Escape closes menus');

  t[0].fire('mousedown');
  t[0].fire('click');
  await tick();
  assert.equal(panels().length, 1);
  // Cross-title mousedown then click: outside closer must ignore title mousedown and switch on click.
  t[1].fire('mousedown', { composedPath: () => t[1].path() });
  for (const fn of (docListeners.mousedown || []).slice()) {
    fn({ composedPath: () => t[1].path() });
  }
  t[1].fire('click');
  await tick();
  assert.equal(panels().length, 1);
  assert.equal(t[1].getAttribute('aria-expanded'), 'true');

  // Outside click closes.
  for (const fn of (docListeners.mousedown || []).slice()) {
    fn({ composedPath: () => [document.body, document.documentElement, document] });
  }
  assert.equal(panels().length, 0, 'outside mousedown dismisses menu');
}

test('preload menu bar implements click-open, hover-switch, flyout and keyboard dismiss', async () => {
  await runPreloadDom();
});


test('preload shrinks overflowing full-height containers so bottom buttons stay in viewport, leaving fixed modals alone', async () => {
  await runPreloadDomWithTallFit();
});

async function runPreloadDomWithTallFit() {
  const docListeners = {};
  const winListeners = {};
  const ipcRenderer = {
    invoke: (ch) => {
      if (ch === 'ohos-uc:init') {
        return Promise.resolve({ maximized: false, items: [{ label: 'File', enabled: true, hasSub: true }], hideSelectors: [], cssRules: [], barHeight: 32, zh: true });
      }
      return Promise.resolve({ items: [] });
    },
    send: () => {}, on: () => {},
  };
  const document = new FakeEl('#document');
  document._isDoc = true; document._doc = document;
  document.documentElement = new FakeEl('html');
  document.body = new FakeEl('body');
  document.documentElement.appendChild(document.body);
  document.documentElement._doc = document; document.body._doc = document;
  document.appendChild(document.documentElement);
  document.readyState = 'complete'; document.visibilityState = 'visible'; document.title = 'Fit';
  document.createElement = (tag) => { const e = new FakeEl(tag); e._doc = document; return e; };
  document.createElementNS = (_ns, tag) => { const e = new FakeEl(tag); e._doc = document; return e; };
  document.querySelectorAll = () => []; document.elementsFromPoint = () => [];
  document.addEventListener = (type, fn) => { (docListeners[type] || (docListeners[type] = [])).push(fn); };

  const sandbox = {
    require: () => ({ ipcRenderer }), console, Intl, Promise,
    setTimeout, clearTimeout, setInterval: () => 99, clearInterval: () => {},
    document, MutationObserver: class { observe() {} disconnect() {} },
    getComputedStyle: (el) => ({ color: 'rgb(30,30,30)', backgroundColor: 'rgba(0,0,0,0)', position: (el && el._pos) || 'static', getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  sandbox.window = sandbox; sandbox.top = sandbox; sandbox.self = sandbox;
  sandbox.innerWidth = 1200; sandbox.innerHeight = 800;
  sandbox.addEventListener = (type, fn) => { (winListeners[type] || (winListeners[type] = [])).push(fn); };
  sandbox.removeEventListener = () => {};

  // Evaluate inline height like browser CSS (supports fixed px and calc(100vh - Npx) responsively).
  const evalHeight = (raw, fallback) => {
    if (!raw) return fallback;
    const m = raw.match(/^calc\(100vh - ([\d.]+)px\)$/);
    if (m) return Math.max(0, sandbox.innerHeight - Number(m[1]));
    const n = parseFloat(raw);
    return Number.isFinite(n) ? n : fallback;
  };

  const tall = new FakeEl('div');
  tall._doc = document;
  tall.style.setProperty('height', '800px');
  tall.getBoundingClientRect = () => {
    const h = evalHeight(tall.style.getPropertyValue('height'), 800);
    return { left: 0, right: 1200, top: 32, bottom: 32 + h, width: 1200, height: h };
  };
  document.body.appendChild(tall);

  const fixedOverlay = new FakeEl('div');
  fixedOverlay._doc = document; fixedOverlay._pos = 'fixed';
  fixedOverlay.style.setProperty('height', '800px');
  fixedOverlay.getBoundingClientRect = () => ({ left: 0, right: 1200, top: 0, bottom: 800, width: 1200, height: 800 });
  document.body.appendChild(fixedOverlay);

  const src = fs.readFileSync(path.join(__dirname, 'unified-chrome-preload.cjs'), 'utf8');
  vm.runInNewContext(src, sandbox);
  await new Promise((r) => setTimeout(r, 25));
  for (const fn of (winListeners.resize || []).slice()) fn({ type: 'resize' });

  assert.match(tall.style.getPropertyValue('height'), /^calc\(100vh - 32px\)$/, 'overflowing container gets responsive calc(100vh - top) height');
  assert.equal(tall.getBoundingClientRect().bottom, 800, 'container bottom fits viewport bottom');
  assert.equal(fixedOverlay.style.getPropertyValue('height'), '800px', 'fixed modal/overlay height untouched');

  const inner = new FakeEl('div');
  inner._doc = document;
  inner.style.setProperty('height', '760px');
  inner.getBoundingClientRect = () => {
    const h = evalHeight(inner.style.getPropertyValue('height'), 760);
    return { left: 0, right: 1200, top: 72, bottom: 72 + h, width: 1200, height: h };
  };
  document.body.appendChild(inner);
  for (const fn of (winListeners.resize || []).slice()) fn({ type: 'resize' });
  assert.equal(inner.getBoundingClientRect().bottom, 800, 'inner full-height child below header also fits viewport bottom');

  // Maximize window: viewport grows 800 -> 1000, fitted containers must grow responsively instead of staying at old px.
  sandbox.innerHeight = 1000;
  for (const fn of (winListeners.resize || []).slice()) fn({ type: 'resize' });
  assert.equal(Math.round(tall.getBoundingClientRect().height), 968, 'maximized window grows fitted root container from 768 to 968');
  assert.equal(tall.getBoundingClientRect().bottom, 1000, 'maximized container bottom stays glued to viewport bottom');
  assert.equal(inner.getBoundingClientRect().bottom, 1000, 'maximized inner container bottom stays glued to viewport bottom');
  assert.equal(fixedOverlay.getBoundingClientRect().height, 800, 'fixed overlay still untouched after maximize');

  // Restore window size 1000 -> 800.
  sandbox.innerHeight = 800;
  for (const fn of (winListeners.resize || []).slice()) fn({ type: 'resize' });
  assert.equal(Math.round(tall.getBoundingClientRect().height), 768, 'restored window shrinks container back to 768');

  // Simulate framework overwriting body height via JS:
  document.body.getBoundingClientRect = () => {
    const h = evalHeight(document.body.style.getPropertyValue('height'), 800);
    return { left: 0, right: 1200, top: 32, bottom: 32 + h, width: 1200, height: h };
  };
  document.body.style.setProperty('height', '800px');
  for (const fn of (winListeners.resize || []).slice()) fn({ type: 'resize' });
  assert.equal(document.body.getBoundingClientRect().bottom, 800, 'body overflowing height refit after JS style overwrite');
  sandbox.innerHeight = 1000;
  assert.equal(document.body.getBoundingClientRect().height, 968, 'fitted body also adapts height on subsequent maximize');
}

test('preload sampleColors resolves oklch background colors via canvas getImageData', async () => {
  const ipcRenderer = {
    invoke: (ch) => {
      if (ch === 'ohos-uc:init') {
        return Promise.resolve({ maximized: false, items: [{ label: 'File', enabled: true, hasSub: true }], hideSelectors: [], cssRules: [], barHeight: 32, zh: true });
      }
      return Promise.resolve({ items: [] });
    },
    send: () => {}, on: () => {},
  };
  const document = new FakeEl('#document');
  document._isDoc = true; document._doc = document;
  document.documentElement = new FakeEl('html');
  document.body = new FakeEl('body');
  document.documentElement.appendChild(document.body);
  document.documentElement._doc = document; document.body._doc = document;
  document.appendChild(document.documentElement);
  document.readyState = 'complete'; document.visibilityState = 'visible'; document.title = 'ThemeTest';
  document.createElement = (tag) => {
    if (tag === 'canvas') {
      let cur = [0, 0, 0, 0];
      return {
        width: 1, height: 1,
        getContext: () => ({
          clearRect: () => {},
          set fillStyle(v) {
            if (v === 'rgba(0, 0, 0, 0)') cur = [0, 0, 0, 0];
            else if (v === 'oklch(0.98 0.01 250)') cur = [250, 252, 255, 255];
          },
          fillRect: () => {},
          getImageData: () => ({ data: cur }),
        }),
      };
    }
    const e = new FakeEl(tag); e._doc = document; return e;
  };
  document.createElementNS = (_ns, tag) => { const e = new FakeEl(tag); e._doc = document; return e; };
  const bgEl = new FakeEl('div'); bgEl._doc = document;
  document.querySelectorAll = () => [];
  document.elementsFromPoint = () => [bgEl];
  document.addEventListener = () => {};

  const sandbox = {
    require: () => ({ ipcRenderer }), console, Intl, Promise,
    setTimeout, clearTimeout, setInterval: () => 99, clearInterval: () => {},
    document, MutationObserver: class { observe() {} disconnect() {} },
    getComputedStyle: (el) => ({ color: 'rgb(30,30,30)', backgroundColor: el === bgEl ? 'oklch(0.98 0.01 250)' : 'rgba(0,0,0,0)', position: 'static', height: el === bgEl ? '40px' : undefined, getPropertyValue: () => '' }),
    matchMedia: () => ({ matches: false, addEventListener() {} }),
  };
  sandbox.window = sandbox; sandbox.top = sandbox; sandbox.self = sandbox;
  sandbox.innerWidth = 1200; sandbox.innerHeight = 800;
  sandbox.addEventListener = () => {};
  sandbox.removeEventListener = () => {};

  const src = fs.readFileSync(path.join(__dirname, 'unified-chrome-preload.cjs'), 'utf8');
  vm.runInNewContext(src, sandbox);
  await new Promise((r) => setTimeout(r, 350));
  let barBg = null;
  walkDom(document, (n) => {
    if (n.shadowRoot) {
      for (const el of n.shadowRoot.children || []) {
        const v = el.style && el.style.getPropertyValue('background');
        if (v && /^rgb\(/.test(v)) barBg = v;
      }
    }
  });
  assert.equal(barBg, 'rgb(250, 252, 255)', 'bar background sampled from oklch element background via canvas');
});
