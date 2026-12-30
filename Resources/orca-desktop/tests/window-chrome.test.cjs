'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const chrome = require('../app/window-chrome.cjs');

function fakeDoc() {
  const nodes = [];
  const doc = {
    head: {
      appended: [],
      appendChild(node) {
        node.parentNode = this;
        this.appended.push(node);
      },
    },
    documentElement: null,
    createElement(tag) {
      const node = { tag, id: '', textContent: '', parentNode: null };
      nodes.push(node);
      return node;
    },
    getElementById(id) {
      return nodes.find((node) => node.id === id) || null;
    },
  };
  return { doc, nodes };
}

test('base CSS overrides every upstream window-controls inset selector with !important', () => {
  const css = chrome.baseCss();
  for (const selector of [
    ':root',
    '[data-window-controls-inset]',
    '.window-controls-titlebar-spacer',
    '.right-sidebar-header-inset',
    '.right-sidebar-header-side-inset',
  ]) {
    assert.ok(css.includes(selector), `missing selector ${selector}`);
  }
  assert.match(css, /--window-controls-width:\s*calc\(142px \/ var\(--ui-zoom-factor, 1\)\)\s*!important/);
  // Web client TitlebarMainStrip omits its spacer when the right sidebar is closed.
  assert.match(css, /\.titlebar\s*\{\s*padding-right:\s*calc\(142px \/ var\(--ui-zoom-factor, 1\)\)\s*!important/);
  assert.ok(!css.includes('-webkit-app-region: drag'));
});

test('web client URL protocol keeps upstream drag regions without body fallback', () => {
  const css = chrome.chromeCss('http:');
  assert.equal(css, chrome.baseCss());
  assert.ok(!css.includes('-webkit-app-region: drag'));
  assert.match(css, new RegExp('#' + chrome.MENU_BUTTON_ID + '[\\s\\S]*-webkit-app-region: no-drag'));
});

test('local shell status pages get body drag and interactive no-drag rules', () => {
  for (const protocol of ['file:', 'data:']) {
    const css = chrome.chromeCss(protocol);
    assert.ok(css.includes('body { -webkit-app-region: drag; }'));
    assert.ok(css.includes('no-drag'));
  }
});

test('ensureWindowChrome inserts one style node and updates it idempotently', () => {
  const { doc, nodes } = fakeDoc();
  const first = chrome.ensureWindowChrome(doc, 'http:');
  const second = chrome.ensureWindowChrome(doc, 'http:');
  assert.equal(first, second);
  assert.equal(nodes.length, 1);
  assert.equal(doc.head.appended.length, 1);
  assert.equal(first.id, chrome.STYLE_ID);
  assert.equal(first.textContent, chrome.baseCss());

  chrome.ensureWindowChrome(doc, 'file:');
  assert.equal(doc.head.appended.length, 1);
  assert.ok(first.textContent.includes('-webkit-app-region'));
});

test('menuModel mirrors the upstream non-mac File/Edit/View/Window/Help menu tree and labels', () => {
  const en = chrome.menuModel('en-US', {});
  assert.deepEqual(en.map((entry) => entry.id), ['file', 'edit', 'view', 'window', 'help']);
  assert.deepEqual(en.map((entry) => entry.label), ['File', 'Edit', 'View', 'Window', 'Help']);
  const zh = chrome.menuModel('zh-CN', {});
  assert.deepEqual(zh.map((entry) => entry.label), ['文件', '编辑', '查看', '窗口', '帮助']);

  const fileIds = en[0].submenu.filter((e) => e.kind === 'item').map((e) => e.id);
  assert.deepEqual(fileIds, ['settings', 'exit']);
  const editIds = en[1].submenu.filter((e) => e.kind === 'item').map((e) => e.id);
  assert.deepEqual(editIds, ['undo', 'redo', 'cut', 'copy', 'paste', 'select-all']);

  const viewItems = en[2].submenu.filter((e) => e.kind === 'item' || e.kind === 'submenu');
  const viewIds = viewItems.map((e) => e.id);
  assert.deepEqual(viewIds, [
    'reload', 'force-reload', 'toggle-devtools', 'zoom-reset', 'zoom-in', 'zoom-out',
    'worktree-palette', 'toggle-fullscreen', 'appearance',
  ]);
  const appearance = en[2].submenu.find((e) => e.id === 'appearance').submenu;
  assert.deepEqual(appearance.map((e) => e.id), [
    'toggle-left-sidebar', 'toggle-right-sidebar', 'show-status-bar', 'show-tasks',
    'show-automations', 'show-mobile', 'show-titlebar-app-name',
  ]);

  const winIds = en[3].submenu.map((e) => e.id);
  assert.deepEqual(winIds, ['minimize', 'window-zoom']);
  const helpIds = en[4].submenu.filter((e) => e.kind === 'item').map((e) => e.id);
  assert.deepEqual(helpIds, ['report-crash', 'explore-orca', 'getting-started', 'about', 'check-updates']);
  const exitItem = en[0].submenu.find((e) => e.id === 'exit');
  assert.equal(exitItem.shortcut, 'Ctrl+Q');
  assert.deepEqual(exitItem.action, { kind: 'ipc', request: { type: 'window', command: 'quit' } });
});

test('menuModel appearance checkbox states and disabled web-unavailable items follow state', () => {
  const model = chrome.menuModel('zh-CN', {
    appearance: { showTasksButton: false, showAutomationsButton: true, showMobileButton: true, showTitlebarAppName: false, statusBarVisible: true },
  });
  const appearance = model[2].submenu.find((e) => e.id === 'appearance').submenu;
  const byId = Object.fromEntries(appearance.map((e) => [e.id, e]));
  assert.equal(byId['show-tasks'].checked, false);
  assert.equal(byId['show-automations'].checked, true);
  assert.equal(byId['show-mobile'].checked, true);
  assert.equal(byId['show-titlebar-app-name'].checked, false);
  assert.equal(byId['show-status-bar'].enabled, false);
  assert.equal(byId['show-tasks'].enabled, undefined);
  assert.deepEqual(byId['show-mobile'].action.request, { type: 'toggle-setting', key: 'showMobileButton' });

  const help = model[4].submenu;
  const helpById = Object.fromEntries(help.filter((e) => e.kind === 'item').map((e) => [e.id, e]));
  assert.equal(helpById['report-crash'].enabled, false);
  assert.equal(helpById['explore-orca'].enabled, false);
  assert.equal(helpById['check-updates'].enabled, false);
  assert.equal(helpById['getting-started'].label, 'Orca 入门');
  assert.equal(helpById['about'].label, '关于 Orca');

  // Defaults when no appearance state supplied: default-on items checked, mobile unchecked.
  const defaultAppearance = chrome.menuModel('en', {})[2].submenu.find((e) => e.id === 'appearance').submenu;
  const defaults = Object.fromEntries(defaultAppearance.map((e) => [e.id, e]));
  assert.equal(defaults['show-tasks'].checked, true);
  assert.equal(defaults['show-mobile'].checked, false);
});

test('menuCss styles panels, items, shortcuts and separators with no-drag and theme variables', () => {
  const css = chrome.menuCss();
  assert.ok(css.includes(`.${chrome.MENU_PANEL_CLASS}`));
  assert.ok(css.includes('.orca-menu-item'));
  assert.ok(css.includes('.orca-menu-check'));
  assert.ok(css.includes('var(--popover'));
  assert.match(css, /-webkit-app-region: no-drag/);
});

function fakeButton(label, classNames = []) {
  const classes = new Set(classNames);
  return {
    clicked: 0,
    isConnected: true,
    classList: { contains: (name) => classes.has(name) },
    click() { this.clicked += 1; },
    getAttribute(name) { return name === 'aria-label' ? label : null; },
    getClientRects() { return [{ width: 10 }]; },
    getBoundingClientRect() { return { left: 0, top: 0, width: 100, height: 24 }; },
    textContent: '',
  };
}

test('sidebar helpers pick the left titlebar toggle and right sidebar toggle', () => {
  const compact = fakeButton('Back', ['sidebar-toggle', 'sidebar-toggle-compact']);
  const left = fakeButton('切换侧边栏', ['sidebar-toggle']);
  const right = fakeButton('切换右侧边栏', ['sidebar-toggle', 'mr-1']);
  const doc = {
    querySelectorAll: () => [compact, left, right],
  };
  assert.equal(chrome.findLeftSidebarButton(doc), left);
  assert.equal(chrome.findRightSidebarButton(doc), right);
});

test('executeMenuAction dispatches zoom IPC, updates --ui-zoom-factor and clicks local palette button', async () => {
  const calls = [];
  const props = [];
  const ipc = { invoke: (channel, req) => { calls.push([channel, req]); return Promise.resolve({ zoomFactor: 1.2 }); } };
  const doc = {
    querySelectorAll: () => [],
    documentElement: { style: { setProperty: (name, value) => props.push([name, value]) } },
  };
  await chrome.executeMenuAction({ kind: 'ipc', request: { type: 'zoom', direction: 'in' } }, { doc, win: {}, ipc });
  assert.deepEqual(calls, [[chrome.MENU_IPC_CHANNEL, { type: 'zoom', direction: 'in' }]]);
  assert.deepEqual(props, [['--ui-zoom-factor', '1.2']]);

  const search = fakeButton('搜索 bots、工作区和浏览器标签页', ['bg-worktree-sidebar-foreground/5']);
  doc.querySelectorAll = () => [search];
  await chrome.executeMenuAction({ kind: 'local', op: 'palette' }, { doc, win: {}, ipc: null });
  assert.equal(search.clicked, 1);
});

test('clickSettings opens the account rail menu and clicks its Settings menu item', async () => {
  let items = [];
  const item = {
    isConnected: true,
    classList: { contains: () => false },
    clicked: 0,
    click() { this.clicked += 1; },
    getClientRects() { return [{ width: 20 }]; },
    textContent: '设置',
  };
  const trigger = {
    clicked: 0,
    click() {
      this.clicked += 1;
      items = [item];
    },
  };
  const doc = {
    querySelector: (sel) => (sel === 'button[data-app-rail-item="account"]' ? trigger : null),
    querySelectorAll: (sel) => (sel === '[role="menuitem"]' ? items : []),
  };
  await chrome.clickSettings(doc);
  assert.equal(trigger.clicked, 1);
  assert.equal(item.clicked, 1);
});

test('trustedClickNode sends center coordinates over IPC and falls back to click without ipc', async () => {
  const sent = [];
  const ipc = { invoke: (ch, req) => { sent.push([ch, req]); return Promise.resolve({ ok: true }); } };
  const node = { clicked: 0, click() { this.clicked += 1; }, getBoundingClientRect: () => ({ left: 10, top: 20, width: 100, height: 30 }) };
  await chrome.trustedClickNode(node, { ipc });
  assert.deepEqual(sent, [[chrome.MENU_IPC_CHANNEL, { type: 'trusted-click', x: 60, y: 35 }]]);
  assert.equal(node.clicked, 0);
  await chrome.trustedClickNode(node, {});
  assert.equal(node.clicked, 1);
});

test('menuButtonPosition always keeps the 28px menu button left of the toggle with a positive gap', () => {
  for (const rect of [{ left: 42, top: 6, width: 32, height: 24 }, { left: 44, top: 6, width: 32, height: 24 }, { left: 8, top: 6, width: 32, height: 24 }]) {
    const pos = chrome.menuButtonPosition(rect);
    const btnLeft = Number(pos.left.replace('px', ''));
    const btnRight = btnLeft + 28;
    assert.ok(btnRight <= rect.left - 4, `expected gap, got right=${btnRight} toggleLeft=${rect.left}`);
    assert.ok(rect.left - btnRight >= 4, `expected >=4 CSS px gap, got ${rect.left - btnRight}`);
  }
});

test('computeCaptionAvoidance leaves popups outside the top-right caption zone untouched', () => {
  assert.deepEqual(chrome.computeCaptionAvoidance({ left: 8, top: 4, right: 240, bottom: 30 }, 1101, 735), { dx: 0, dy: 0 });
  assert.deepEqual(chrome.computeCaptionAvoidance({ left: 950, top: 44, right: 1092, bottom: 400 }, 1101, 735), { dx: 0, dy: 0 });
});

test('computeCaptionAvoidance pushes a top-right picker clear of native caption buttons', () => {
  const rect = { left: 549, top: 8.9, right: 1092.4, bottom: 432.9 };
  const adj = chrome.computeCaptionAvoidance(rect, 1101, 735);
  assert.equal(adj.dx, 0);
  assert.ok(rect.top + adj.dy >= chrome.CAPTION_CONTROLS_HEIGHT_PX, `clears caption strip: ${adj.dy}`);
  assert.ok(rect.bottom + adj.dy <= 735 - 8, 'keeps popup bottom inside viewport');
});

test('computeCaptionAvoidance shifts tall popups left of the caption zone when below-space is tight', () => {
  const rect = { left: 860, top: 2, right: 1092, bottom: 725 };
  const adj = chrome.computeCaptionAvoidance(rect, 1101, 735);
  assert.equal(adj.dy, 0);
  assert.ok(adj.dx < 0);
  assert.ok(rect.right + adj.dx <= 1101 - chrome.CAPTION_CONTROLS_WIDTH_PX);
  assert.ok(rect.left + adj.dx >= 8);
});

function fakePopperDocAndWin(initialRects) {
  const els = initialRects.map((rect) => {
    const el = {
      writes: 0,
      style: null,
      getBoundingClientRect() {
        const m = /(-?\d+(?:\.\d+)?)px (-?\d+(?:\.\d+)?)px/.exec(el.style.translate || '');
        const dx = m ? Number(m[1]) : 0;
        const dy = m ? Number(m[2]) : 0;
        return {
          left: rect.left + dx, top: rect.top + dy,
          right: rect.right + dx, bottom: rect.bottom + dy,
          width: rect.right - rect.left, height: rect.bottom - rect.top,
        };
      },
    };
    el.style = new Proxy({ translate: '' }, {
      set(target, prop, value) {
        target[prop] = value;
        el.writes += 1;
        return true;
      },
    });
    return el;
  });
  const rafQueue = [];
  const observers = [];
  class FakeMO {
    constructor(cb) { this.cb = cb; this.disconnected = false; observers.push(this); }
    observe() {}
    disconnect() { this.disconnected = true; }
  }
  const body = {};
  const doc = {
    body,
    documentElement: {},
    querySelectorAll: (sel) => (sel === '[data-radix-popper-content-wrapper]' ? els : []),
  };
  const listeners = {};
  const win = {
    innerWidth: 1101,
    innerHeight: 735,
    MutationObserver: FakeMO,
    requestAnimationFrame(cb) { rafQueue.push(cb); return rafQueue.length; },
    getComputedStyle() { return { getPropertyValue: () => '1' }; },
    addEventListener(type, fn) { (listeners[type] = listeners[type] || []).push(fn); },
    removeEventListener(type, fn) { listeners[type] = (listeners[type] || []).filter((f) => f !== fn); },
  };
  const flush = () => { while (rafQueue.length) rafQueue.shift()(); };
  return { doc, win, els, observers, flush };
}

test('installCaptionAvoidance adjusts overlapping popper wrappers and converges without feedback loops', () => {
  const base = { left: 549, top: 8.9, right: 1092.4, bottom: 432.9 };
  const { doc, win, els, observers, flush } = fakePopperDocAndWin([base]);
  const ctrl = chrome.installCaptionAvoidance(doc, win);
  assert.ok(ctrl);
  assert.equal(chrome.installCaptionAvoidance(doc, win), null);
  assert.equal(els[0].writes, 1);
  assert.equal(els[0].style.translate, '0px 39px');

  const moved = els[0].getBoundingClientRect();
  assert.ok(moved.top >= chrome.CAPTION_CONTROLS_HEIGHT_PX);
  assert.ok(Math.abs(moved.left - base.left) < 1e-6);

  observers[0].cb();
  observers[0].cb();
  flush();
  assert.equal(els[0].writes, 1, 'idempotent pass writes style only once');

  base.left = 40; base.right = 400; base.top = 200; base.bottom = 624;
  observers[0].cb();
  flush();
  assert.equal(els[0].style.translate, '');
  assert.equal(els[0].writes, 2);

  ctrl.disconnect();
  assert.equal(observers[0].disconnected, true);
});
