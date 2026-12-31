'use strict';

// Renderer preload for the frameless shell window. Native window decor is
// hidden while the system caption buttons stay floating over the top-right
// corner; reserve their slot on Orca's header strips and keep local shell
// status pages draggable. Adds the Windows-style "..." application menu at
// the top-left of the titlebar: upstream's File/Edit/View/Window/Help tree,
// because the web client does not render upstream's desktop menu button.
const STYLE_ID = 'orca-ohos-window-chrome';
const MENU_BUTTON_ID = 'orca-ohos-app-menu-button';
const WINDOW_CONTROLS_ID = 'orca-ohos-window-controls';
const MENU_LAYER_ID = 'orca-ohos-app-menu-layer';
const MENU_POPUP_ID = 'orca-ohos-app-menu';
const MENU_PANEL_CLASS = 'orca-ohos-menu-panel';
const MENU_IPC_CHANNEL = 'orca-shell:window-chrome';
const CLOUD_IPC_CHANNEL = 'orca-shell:cloud-auth';
const CLOUD_EVENT_CHANNEL = 'orca-shell:cloud-auth-event';
// The system caption button group occupies about 140 CSS px on OHOS PC.
const CAPTION_CONTROLS_WIDTH_PX = 142;
const CAPTION_CONTROLS_HEIGHT_PX = 40;
const CAPTION_AVOID_MARGIN_PX = 8;
const CONTROLS_INSET = 'calc(142px / var(--ui-zoom-factor, 1))';
const MENU_TOGGLE_MARGIN = 36;
const MENU_BUTTON_LEFT_OFFSET = 34;

// Exact upstream menu.* strings from stablyai/orca locales en.json / zh.json.
const MENU_LABELS = {
  file: ['File', '文件'],
  edit: ['Edit', '编辑'],
  view: ['View', '查看'],
  window: ['Window', '窗口'],
  help: ['Help', '帮助'],
  settings: ['Settings', '设置'],
  exit: ['Exit', '退出'],
  undo: ['Undo', '撤销'],
  redo: ['Redo', '重做'],
  cut: ['Cut', '剪切'],
  copy: ['Copy', '复制'],
  paste: ['Paste', '粘贴'],
  selectAll: ['Select All', '全选'],
  reload: ['Reload', '重新加载'],
  forceReload: ['Force Reload', '强制重新加载'],
  toggleDevTools: ['Toggle Developer Tools', '切换开发者工具'],
  resetSize: ['Reset Size', '重置尺寸'],
  zoomIn: ['Zoom In', '放大'],
  zoomOut: ['Zoom Out', '缩小'],
  openWorktreePalette: ['Open Worktree Palette', '打开工作树面板'],
  toggleFullScreen: ['Toggle Full Screen', '切换全屏'],
  appearance: ['Appearance', '外观'],
  toggleLeftSidebar: ['Toggle Left Sidebar', '显示/隐藏左侧边栏'],
  toggleRightSidebar: ['Toggle Right Sidebar', '显示/隐藏右侧边栏'],
  showStatusBar: ['Show Status Bar', '显示状态栏'],
  showTasksButton: ['Show Tasks Button', '显示任务按钮'],
  showAutomationsButton: ['Show Automations Button', '显示自动化按钮'],
  showMobileButton: ['Show Orca Mobile Button', '显示 Orca Mobile 按钮'],
  showTitlebarAppName: ['Show Titlebar App Name', '显示标题栏应用名称'],
  minimize: ['Minimize', '最小化'],
  zoom: ['Zoom', '缩放'],
  reportCrash: ['Report Crash...', '报告崩溃...'],
  exploreOrca: ['Explore Orca', '探索 Orca'],
  gettingStarted: ['Getting Started with Orca', 'Orca 入门'],
  about: ['About Orca', '关于 Orca'],
  checkForUpdates: ['Check for Updates...', '检查更新...'],
};

function menuLabels(lang) {
  const zh = String(lang || '').toLowerCase().startsWith('zh');
  return Object.fromEntries(Object.entries(MENU_LABELS).map(([k, [en, z]]) => [k, zh ? z : en]));
}

function menuModel(lang, state = {}) {
  const L = menuLabels(lang);
  const appearance = state.appearance || {};
  const sep = (id) => ({ kind: 'separator', id });
  const ipcItem = (id, labelKey, shortcut, request, extra = {}) => ({
    kind: 'item', id, label: L[labelKey], ...(shortcut ? { shortcut } : {}), action: { kind: 'ipc', request }, ...extra,
  });
  const localItem = (id, labelKey, shortcut, op) => ({
    kind: 'item', id, label: L[labelKey], ...(shortcut ? { shortcut } : {}), action: { kind: 'local', op },
  });

  return [
    {
      kind: 'submenu', id: 'file', label: L.file,
      submenu: [
        localItem('settings', 'settings', null, 'settings'),
        sep('file-sep'),
        ipcItem('exit', 'exit', 'Ctrl+Q', { type: 'window', command: 'quit' }),
      ],
    },
    {
      kind: 'submenu', id: 'edit', label: L.edit,
      submenu: [
        ipcItem('undo', 'undo', 'Ctrl+Z', { type: 'edit', command: 'undo' }),
        ipcItem('redo', 'redo', 'Ctrl+Shift+Z', { type: 'edit', command: 'redo' }),
        sep('edit-sep'),
        ipcItem('cut', 'cut', 'Ctrl+X', { type: 'edit', command: 'cut' }),
        ipcItem('copy', 'copy', 'Ctrl+C', { type: 'edit', command: 'copy' }),
        ipcItem('paste', 'paste', 'Ctrl+V', { type: 'edit', command: 'paste' }),
        ipcItem('select-all', 'selectAll', 'Ctrl+A', { type: 'edit', command: 'select-all' }),
      ],
    },
    {
      kind: 'submenu', id: 'view', label: L.view,
      submenu: [
        ipcItem('reload', 'reload', null, { type: 'window', command: 'reload' }),
        ipcItem('force-reload', 'forceReload', 'Ctrl+Shift+R', { type: 'window', command: 'force-reload' }),
        ipcItem('toggle-devtools', 'toggleDevTools', 'Ctrl+Shift+I', { type: 'window', command: 'toggle-devtools' }),
        sep('view-sep1'),
        ipcItem('zoom-reset', 'resetSize', 'Ctrl+0', { type: 'zoom', direction: 'reset' }),
        ipcItem('zoom-in', 'zoomIn', 'Ctrl+=', { type: 'zoom', direction: 'in' }),
        ipcItem('zoom-out', 'zoomOut', 'Ctrl+-', { type: 'zoom', direction: 'out' }),
        sep('view-sep2'),
        localItem('worktree-palette', 'openWorktreePalette', 'Ctrl+K', 'palette'),
        sep('view-sep3'),
        ipcItem('toggle-fullscreen', 'toggleFullScreen', 'F11', { type: 'window', command: 'toggle-fullscreen' }),
        sep('view-sep4'),
        {
          kind: 'submenu', id: 'appearance', label: L.appearance,
          submenu: [
            ipcItem('toggle-left-sidebar', 'toggleLeftSidebar', 'Ctrl+B', { type: 'key-press', key: 'b', modifiers: ['control'] }),
            ipcItem('toggle-right-sidebar', 'toggleRightSidebar', 'Ctrl+L', { type: 'key-press', key: 'l', modifiers: ['control'] }),
            {
              ...ipcItem('show-status-bar', 'showStatusBar', null, null),
              checkbox: true, checked: appearance.statusBarVisible !== false, enabled: false,
            },
            {
              ...ipcItem('show-tasks', 'showTasksButton', null, { type: 'toggle-setting', key: 'showTasksButton' }),
              checkbox: true, checked: appearance.showTasksButton !== false,
            },
            {
              ...ipcItem('show-automations', 'showAutomationsButton', null, { type: 'toggle-setting', key: 'showAutomationsButton' }),
              checkbox: true, checked: appearance.showAutomationsButton !== false,
            },
            {
              ...ipcItem('show-mobile', 'showMobileButton', null, { type: 'toggle-setting', key: 'showMobileButton' }),
              checkbox: true, checked: appearance.showMobileButton === true,
            },
            {
              ...ipcItem('show-titlebar-app-name', 'showTitlebarAppName', null, { type: 'toggle-setting', key: 'showTitlebarAppName' }),
              checkbox: true, checked: appearance.showTitlebarAppName !== false,
            },
          ],
        },
      ],
    },
    {
      kind: 'submenu', id: 'window', label: L.window,
      submenu: [
        ipcItem('minimize', 'minimize', null, { type: 'window', command: 'minimize' }),
        ipcItem('window-zoom', 'zoom', null, { type: 'window', command: 'toggle-maximize' }),
      ],
    },
    {
      kind: 'submenu', id: 'help', label: L.help,
      submenu: [
        { ...ipcItem('report-crash', 'reportCrash', null, null), enabled: false },
        sep('help-sep1'),
        { ...ipcItem('explore-orca', 'exploreOrca', null, null), enabled: false },
        localItem('getting-started', 'gettingStarted', null, 'setup-guide'),
        sep('help-sep2'),
        ipcItem('about', 'about', null, { type: 'window', command: 'about' }),
        { ...ipcItem('check-updates', 'checkForUpdates', null, null), enabled: false },
      ],
    },
  ];
}

function baseCss() {
  return `:root,
[data-window-controls-inset],
.window-controls-titlebar-spacer,
.right-sidebar-header-inset,
.right-sidebar-header-side-inset {
  --window-controls-width: ${CONTROLS_INSET} !important;
}
.titlebar {
  padding-right: ${CONTROLS_INSET} !important;
}
${menuCss()}`;
}

function menuCss() {
  return `#${MENU_BUTTON_ID} {
  position: fixed !important;
  width: 28px !important;
  height: 28px !important;
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  border-radius: 6px !important;
  background: transparent !important;
  color: var(--foreground, #d8dae0) !important;
  display: flex !important;
  align-items: center !important;
  justify-content: center !important;
  cursor: default !important;
  z-index: 2147482000 !important;
  -webkit-app-region: no-drag !important;
  opacity: 0.9 !important;
}
#${MENU_BUTTON_ID}:hover,
#${MENU_BUTTON_ID}[aria-expanded="true"] {
  background: var(--accent, rgba(128, 128, 128, 0.18)) !important;
  opacity: 1 !important;
}
#${WINDOW_CONTROLS_ID} {
  position: fixed !important;
  top: 0 !important;
  right: 0 !important;
  height: 36px !important;
  padding: 0 6px 0 0 !important;
  display: flex !important;
  align-items: center !important;
  gap: 2px !important;
  z-index: 2147482000 !important;
  -webkit-app-region: no-drag !important;
}
#${WINDOW_CONTROLS_ID} .orca-ohos-wc-btn {
  width: 34px !important;
  height: 28px !important;
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  border-radius: 6px !important;
  background: transparent !important;
  color: var(--foreground, inherit) !important;
  display: flex !important;
  align-items: center !important;
  justify-content: center !important;
  cursor: default !important;
  opacity: 0.85 !important;
  transition: background-color 120ms ease, color 120ms ease, opacity 120ms ease !important;
}
#${WINDOW_CONTROLS_ID} .orca-ohos-wc-btn:hover {
  background: var(--accent, rgba(128, 128, 128, 0.18)) !important;
  opacity: 1 !important;
}
#${WINDOW_CONTROLS_ID} .orca-ohos-wc-btn.orca-ohos-wc-close:hover {
  background: #e81123 !important;
  color: #ffffff !important;
  opacity: 1 !important;
}
#${MENU_LAYER_ID}[hidden] { display: none !important; }
.${MENU_PANEL_CLASS} {
  position: fixed !important;
  min-width: 228px !important;
  max-height: calc(100vh - 16px) !important;
  overflow: visible !important;
  padding: 5px !important;
  margin: 0 !important;
  border-radius: 8px !important;
  border: 1px solid var(--border, rgba(128, 128, 128, 0.28)) !important;
  background: var(--popover, #1f2026) !important;
  color: var(--popover-foreground, #eceef2) !important;
  box-shadow: 0 8px 28px rgba(0, 0, 0, 0.28) !important;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif !important;
  font-size: 13px !important;
  line-height: 1.4 !important;
  z-index: 2147483000 !important;
  -webkit-app-region: no-drag !important;
  user-select: none !important;
}
.${MENU_PANEL_CLASS} .orca-menu-item {
  display: flex !important;
  width: 100% !important;
  align-items: center !important;
  justify-content: flex-start !important;
  gap: 8px !important;
  padding: 6px 10px !important;
  margin: 0 !important;
  border: 0 !important;
  border-radius: 5px !important;
  background: transparent !important;
  color: inherit !important;
  font: inherit !important;
  text-align: left !important;
  cursor: default !important;
  box-sizing: border-box !important;
  -webkit-app-region: no-drag !important;
}
.${MENU_PANEL_CLASS} .orca-menu-item:hover,
.${MENU_PANEL_CLASS} .orca-menu-item:focus-visible,
.${MENU_PANEL_CLASS} .orca-menu-item.orca-submenu-open {
  background: var(--accent, rgba(128, 128, 128, 0.22)) !important;
  color: var(--accent-foreground, inherit) !important;
  outline: none !important;
}
.${MENU_PANEL_CLASS} .orca-menu-item:disabled,
.${MENU_PANEL_CLASS} .orca-menu-item:disabled:hover {
  background: transparent !important;
  opacity: 0.45 !important;
  cursor: default !important;
}
.${MENU_PANEL_CLASS} .orca-menu-check {
  display: inline-block !important;
  width: 14px !important;
  flex-shrink: 0 !important;
  font-size: 11px !important;
}
.${MENU_PANEL_CLASS} .orca-menu-label {
  flex: 1 1 auto !important;
  white-space: nowrap !important;
  overflow: hidden !important;
  text-overflow: ellipsis !important;
}
.${MENU_PANEL_CLASS} .orca-menu-shortcut {
  opacity: 0.55 !important;
  font-size: 11.5px !important;
  font-variant-numeric: tabular-nums !important;
  white-space: nowrap !important;
  margin-left: auto !important;
}
.${MENU_PANEL_CLASS} .orca-menu-arrow {
  opacity: 0.65 !important;
  font-size: 15px !important;
  line-height: 1 !important;
  width: 10px !important;
  text-align: right !important;
  margin-left: 4px !important;
}
.${MENU_PANEL_CLASS} .orca-menu-separator {
  height: 1px !important;
  margin: 4px 6px !important;
  background: var(--border, rgba(128, 128, 128, 0.25)) !important;
}
`;
}

function fallbackDragCss() {
  return `body { -webkit-app-region: drag; }
button, a, input, select, textarea, [role='button'] { -webkit-app-region: no-drag; }
`;
}

function chromeCss(protocol) {
  const local = protocol === 'file:' || protocol === 'data:';
  return baseCss() + (local ? fallbackDragCss() : '');
}

function ensureWindowChrome(doc, protocol) {
  const parent = doc.head || doc.documentElement;
  if (!parent) return null;
  let style = doc.getElementById(STYLE_ID);
  if (!style) {
    style = doc.createElement('style');
    style.id = STYLE_ID;
  }
  const text = chromeCss(protocol);
  if (style.textContent !== text) style.textContent = text;
  if (!style.parentNode) parent.appendChild(style);
  return style;
}

function uiLanguage(doc, win) {
  const lang = (doc.documentElement && doc.documentElement.lang) || (win.navigator && win.navigator.language) || '';
  return String(lang);
}

function isVisible(node) {
  if (!node || !node.isConnected) return false;
  if (node.getClientRects && node.getClientRects().length > 0) return true;
  return Boolean(node.getBoundingClientRect && node.getBoundingClientRect().width);
}

function isNotCompact(node) {
  return !(node.classList && node.classList.contains('sidebar-toggle-compact'));
}

function findMenuItemByLabel(doc, pattern) {
  for (const node of doc.querySelectorAll('[role="menuitem"]')) {
    if (node.classList && node.classList.contains('orca-menu-item')) continue;
    const text = (node.textContent || '').trim();
    if (pattern.test(text) && isVisible(node)) return node;
  }
  return null;
}

function findRightSidebarButton(doc) {
  for (const node of doc.querySelectorAll('button[aria-label]')) {
    if (!isNotCompact(node)) continue;
    if (/right sidebar|右侧边栏/i.test(node.getAttribute('aria-label') || '')) return node;
  }
  return null;
}

function findLeftSidebarButton(doc) {
  for (const node of doc.querySelectorAll('.titlebar-left button.sidebar-toggle')) {
    if (isNotCompact(node) && isVisible(node)) return node;
  }
  for (const node of doc.querySelectorAll('button[aria-label]')) {
    if (isNotCompact(node) && /^(toggle sidebar|切换侧边栏)$/i.test(node.getAttribute('aria-label') || '')) return node;
  }
  return null;
}

function findSearchButton(doc) {
  const labelled = [];
  for (const node of doc.querySelectorAll('button')) {
    if (node.classList && node.classList.contains('bg-worktree-sidebar-foreground/5') && isVisible(node)) return node;
    if (/搜索 bots|search bots/i.test(node.getAttribute('aria-label') || '')) labelled.push(node);
  }
  return labelled.find(isVisible) || labelled[0] || null;
}

function findSetupGuideButton(doc) {
  for (const node of doc.querySelectorAll('button')) {
    if (/^(入门清单|onboarding checklist)/i.test((node.textContent || '').trim()) && isVisible(node)) return node;
  }
  return null;
}

function findSettingsTrigger(doc) {
  if (typeof doc.querySelector === 'function') {
    const byRail = doc.querySelector('button[data-app-rail-item="account"]');
    if (byRail) return byRail;
  }
  for (const node of doc.querySelectorAll('button[aria-label]')) {
    if (/^(account|settings|账户|账号|设置)$/i.test(node.getAttribute('aria-label') || '')) return node;
  }
  return null;
}

function onSettingsPage(doc) {
  for (const node of doc.querySelectorAll('button')) {
    if (/^(返回应用|back to app)/i.test((node.textContent || '').trim()) && isVisible(node)) return true;
  }
  return false;
}

function trustedClickNode(node, ctx = {}) {
  const { ipc } = ctx;
  if (!node) return Promise.resolve(false);
  if (!ipc || typeof ipc.invoke !== 'function') { node.click(); return Promise.resolve(true); }
  const rect = node.getBoundingClientRect();
  const x = Math.round(rect.left + rect.width / 2);
  const y = Math.round(rect.top + rect.height / 2);
  return Promise.resolve(ipc.invoke(MENU_IPC_CHANNEL, { type: 'trusted-click', x, y })).then(() => true).catch(() => false);
}

async function clickSettings(doc, ctx = {}) {
  const openItem = findMenuItemByLabel(doc, /^(settings|设置)$/i);
  if (openItem) { await trustedClickNode(openItem, ctx); return; }
  if (onSettingsPage(doc)) return;
  const trigger = findSettingsTrigger(doc);
  if (!trigger) return;
  await trustedClickNode(trigger, ctx);
  for (let attempt = 0; attempt < 10; attempt += 1) {
    await new Promise((resolve) => setTimeout(resolve, 80));
    const item = findMenuItemByLabel(doc, /^(settings|设置)$/i);
    if (item) { await trustedClickNode(item, ctx); return; }
  }
}

function menuButtonPosition(toggleRect) {
  return {
    left: `${Math.round(toggleRect.left - MENU_BUTTON_LEFT_OFFSET)}px`,
    top: `${Math.round(toggleRect.top + Math.max(0, Math.round((toggleRect.height - 28) / 2)))}px`,
  };
}

function executeLocalAction(op, ctx) {
  const { doc } = ctx;
  switch (op) {
    case 'settings':
      return clickSettings(doc, ctx);
    case 'palette': {
      const btn = findSearchButton(doc);
      if (btn) return trustedClickNode(btn, ctx);
      if (!ctx.ipc) return Promise.resolve();
      return Promise.resolve(ctx.ipc.invoke(MENU_IPC_CHANNEL, { type: 'key-press', key: 'b', modifiers: ['control'] }))
        .then(() => new Promise((resolve) => setTimeout(resolve, 600)))
        .then(() => trustedClickNode(findSearchButton(doc), ctx));
    }
    case 'sidebar-left':
      return trustedClickNode(findLeftSidebarButton(doc), ctx);
    case 'sidebar-right':
      return trustedClickNode(findRightSidebarButton(doc), ctx);
    case 'setup-guide': {
      const btn = findSetupGuideButton(doc);
      if (btn) return trustedClickNode(btn, ctx);
      if (!ctx.ipc) return Promise.resolve();
      return Promise.resolve(ctx.ipc.invoke(MENU_IPC_CHANNEL, { type: 'key-press', key: 'b', modifiers: ['control'] })).then(() =>
        new Promise((resolve) => setTimeout(resolve, 600))).then(() => trustedClickNode(findSetupGuideButton(doc), ctx));
    }
    default:
      return Promise.resolve();
  }
}

function executeMenuAction(action, ctx) {
  const { doc, ipc } = ctx;
  if (!action) return Promise.resolve();
  if (action.kind === 'local') return executeLocalAction(action.op, ctx);
  if (action.kind !== 'ipc' || !ipc) return Promise.resolve();
  return Promise.resolve(ipc.invoke(MENU_IPC_CHANNEL, action.request)).then((res) => {
    if (res && typeof res.zoomFactor === 'number' && doc.documentElement && doc.documentElement.style) {
      doc.documentElement.style.setProperty('--ui-zoom-factor', String(res.zoomFactor));
    }
  }).catch(() => {});
}

const MORE_HORIZONTAL_SVG = '<svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M3.5 5.5h13M3.5 10h13M3.5 14.5h13"></path></svg>';
const WC_MIN_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linecap="round"><path d="M1.5 5h7"></path></svg>';
const WC_MAX_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linejoin="round"><rect x="1.75" y="1.75" width="6.5" height="6.5" rx="1"></rect></svg>';
const WC_RESTORE_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linejoin="round"><path d="M3.25 3.25v-1.5h5v5h-1.5"></path><rect x="1.75" y="3.25" width="5" height="5" rx="0.8"></rect></svg>';
const WC_CLOSE_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linecap="round"><path d="M2 2l6 6M8 2L2 8"></path></svg>';

function mountWindowControls(doc, win, ipc) {
  if (doc.getElementById(WINDOW_CONTROLS_ID)) return null;
  const body = doc.body;
  if (!body) return null;

  const zh = uiLanguage(doc, win).toLowerCase().startsWith('zh');
  const box = doc.createElement('div');
  box.id = WINDOW_CONTROLS_ID;

  let maximized = false;
  const makeBtn = (cmd, label, svg, extraClass = '') => {
    const b = doc.createElement('button');
    b.type = 'button';
    b.className = extraClass ? `orca-ohos-wc-btn ${extraClass}` : 'orca-ohos-wc-btn';
    b.setAttribute('aria-label', label);
    b.setAttribute('title', label);
    b.innerHTML = svg;
    b.addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      if (!ipc || typeof ipc.invoke !== 'function') return;
      ipc.invoke(MENU_IPC_CHANNEL, { type: 'window', command: cmd }).then(() => {
        if (cmd === 'toggle-maximize') syncMaxState();
      }).catch(() => {});
    });
    return b;
  };

  const minBtn = makeBtn('minimize', zh ? '最小化' : 'Minimize', WC_MIN_SVG);
  const maxBtn = makeBtn('toggle-maximize', zh ? '最大化' : 'Maximize', WC_MAX_SVG);
  const closeBtn = makeBtn('close', zh ? '关闭' : 'Close', WC_CLOSE_SVG, 'orca-ohos-wc-close');

  const syncMaxState = () => {
    if (!ipc || typeof ipc.invoke !== 'function') return;
    ipc.invoke(MENU_IPC_CHANNEL, { type: 'state' }).then((st) => {
      if (!st || typeof st.maximized !== 'boolean') return;
      maximized = st.maximized;
      maxBtn.innerHTML = maximized ? WC_RESTORE_SVG : WC_MAX_SVG;
      const lbl = maximized ? (zh ? '还原' : 'Restore') : (zh ? '最大化' : 'Maximize');
      maxBtn.setAttribute('aria-label', lbl);
      maxBtn.setAttribute('title', lbl);
    }).catch(() => {});
  };

  box.appendChild(minBtn);
  box.appendChild(maxBtn);
  box.appendChild(closeBtn);
  body.appendChild(box);
  syncMaxState();
  if (win && typeof win.addEventListener === 'function') {
    win.addEventListener('resize', syncMaxState);
  }
  return box;
}

function mountAppMenu(doc, win, ipc) {
  if (doc.getElementById(MENU_BUTTON_ID)) return null;
  const body = doc.body;
  if (!body) return null;

  const btn = doc.createElement('button');
  btn.id = MENU_BUTTON_ID;
  btn.type = 'button';
  btn.setAttribute('aria-label', uiLanguage(doc, win).toLowerCase().startsWith('zh') ? '应用菜单' : 'Application menu');
  btn.setAttribute('aria-haspopup', 'menu');
  btn.setAttribute('aria-expanded', 'false');
  btn.innerHTML = MORE_HORIZONTAL_SVG;

  const layer = doc.createElement('div');
  layer.id = MENU_LAYER_ID;
  layer.hidden = true;

  body.appendChild(btn);
  body.appendChild(layer);

  let open = false;
  let panels = [];
  let state = {};

  const setBox = (node, left, top) => {
    if (node.style.left !== left) node.style.left = left;
    if (node.style.top !== top) node.style.top = top;
    if (node.style.visibility !== 'visible') node.style.visibility = 'visible';
  };

  const positionButton = () => {
    const toggle = findLeftSidebarButton(doc);
    if (toggle && isVisible(toggle)) {
      // Anchoring to the toggle's own margin keeps the gap constant in both
      // expanded (.titlebar-left) and rail-collapsed (.titlebar) layouts.
      const margin = `${MENU_TOGGLE_MARGIN}px`;
      if (toggle.style.marginLeft !== margin) toggle.style.marginLeft = margin;
      const rect = toggle.getBoundingClientRect();
      const pos = menuButtonPosition(rect);
      setBox(btn, pos.left, pos.top);
      return;
    }
    const host = doc.querySelector('.titlebar-left') || doc.querySelector('.titlebar');
    if (host && isVisible(host)) {
      const rect = host.getBoundingClientRect();
      setBox(btn, `${Math.round(rect.left + 4)}px`, `${Math.round(rect.top + 4)}px`);
    } else {
      setBox(btn, '8px', '6px');
    }
  };

  function closeSubmenusFrom(depth) {
    while (panels.length > depth + 1) {
      const panel = panels.pop();
      if (panel.parentNode) panel.parentNode.removeChild(panel);
    }
    const parent = panels[depth];
    if (parent) {
      for (const item of parent.querySelectorAll('.orca-menu-item')) {
        item.classList.remove('orca-submenu-open');
        if (item.getAttribute('aria-haspopup') === 'menu') item.setAttribute('aria-expanded', 'false');
      }
    }
  }

  function buildPanel(entries, depth, rootId) {
    const panel = doc.createElement('div');
    panel.className = MENU_PANEL_CLASS;
    panel.setAttribute('role', 'menu');
    if (rootId) panel.id = rootId;
    panel.dataset.depth = String(depth);
    const hasChecks = entries.some((entry) => entry.checkbox);

    for (const entry of entries) {
      if (entry.kind === 'separator') {
        const sepNode = doc.createElement('div');
        sepNode.className = 'orca-menu-separator';
        sepNode.setAttribute('role', 'separator');
        panel.appendChild(sepNode);
        continue;
      }
      const item = doc.createElement('button');
      item.type = 'button';
      item.className = 'orca-menu-item';
      item.setAttribute('role', entry.checkbox ? 'menuitemcheckbox' : 'menuitem');
      item.dataset.menuId = entry.id;
      if (entry.checkbox) item.setAttribute('aria-checked', entry.checked ? 'true' : 'false');
      if (entry.enabled === false) item.disabled = true;
      if (entry.submenu) {
        item.setAttribute('aria-haspopup', 'menu');
        item.setAttribute('aria-expanded', 'false');
      }

      if (hasChecks) {
        const check = doc.createElement('span');
        check.className = 'orca-menu-check';
        check.textContent = entry.checkbox && entry.checked ? '✓' : '';
        item.appendChild(check);
      }
      const labelSpan = doc.createElement('span');
      labelSpan.className = 'orca-menu-label';
      labelSpan.textContent = entry.label;
      item.appendChild(labelSpan);

      if (entry.shortcut) {
        const shortcut = doc.createElement('span');
        shortcut.className = 'orca-menu-shortcut';
        shortcut.textContent = entry.shortcut;
        item.appendChild(shortcut);
      }
      if (entry.submenu) {
        const arrow = doc.createElement('span');
        arrow.className = 'orca-menu-arrow';
        arrow.textContent = '›';
        item.appendChild(arrow);
      }

      if (entry.submenu) {
        const openSub = () => {
          if (entry.enabled === false) return;
          const existing = panels[depth + 1];
          if (existing && existing.dataset.forId === entry.id) return;
          openSubmenu(item, entry, depth);
        };
        item.addEventListener('mouseenter', openSub);
        item.addEventListener('click', (ev) => {
          ev.preventDefault();
          ev.stopPropagation();
          openSub();
        });
      } else {
        item.addEventListener('mouseenter', () => {
          closeSubmenusFrom(depth);
          item.classList.add('orca-submenu-open');
        });
        item.addEventListener('mouseleave', () => item.classList.remove('orca-submenu-open'));
        item.addEventListener('click', (ev) => {
          ev.preventDefault();
          ev.stopPropagation();
          if (entry.enabled === false) return;
          closeMenu();
          executeMenuAction(entry.action, { doc, win, ipc });
        });
      }
      panel.appendChild(item);
    }
    return panel;
  }

  function openSubmenu(itemNode, entry, depth) {
    closeSubmenusFrom(depth);
    const panel = buildPanel(entry.submenu, depth + 1, null);
    panel.dataset.forId = entry.id;
    layer.appendChild(panel);
    panels.push(panel);
    itemNode.setAttribute('aria-expanded', 'true');
    itemNode.classList.add('orca-submenu-open');

    const itemRect = itemNode.getBoundingClientRect();
    const parentRect = panels[depth].getBoundingClientRect();
    const width = panel.offsetWidth || 228;
    const height = panel.offsetHeight || 200;
    let left = itemRect.right - 2;
    if (left + width > (win.innerWidth || 1280) - 6) {
      left = parentRect.left - width + 2;
    }
    left = Math.max(4, left);
    const top = Math.max(4, Math.min(itemRect.top - 5, (win.innerHeight || 800) - height - 8));
    setBox(panel, `${Math.round(left)}px`, `${Math.round(top)}px`);
  }

  function positionRoot() {
    const r = btn.getBoundingClientRect();
    const panel = panels[0];
    if (!panel) return;
    const menuWidth = panel.offsetWidth || 228;
    const left = Math.max(4, Math.min(r.left, (win.innerWidth || 1280) - menuWidth - 6));
    setBox(panel, `${Math.round(left)}px`, `${Math.round(r.bottom + 4)}px`);
  }

  function closeMenu() {
    if (!open) return;
    open = false;
    panels = [];
    layer.textContent = '';
    layer.hidden = true;
    btn.setAttribute('aria-expanded', 'false');
  }

  const openMenu = async () => {
    if (open) { closeMenu(); return; }
    open = true;
    if (ipc) {
      try {
        const info = await ipc.invoke(MENU_IPC_CHANNEL, { type: 'state' });
        if (info && typeof info === 'object') state = info;
      } catch {}
    }
    if (!open) return;
    layer.textContent = '';
    panels = [];
    const entries = menuModel(uiLanguage(doc, win), state);
    const root = buildPanel(entries, 0, MENU_POPUP_ID);
    layer.appendChild(root);
    panels.push(root);
    layer.hidden = false;
    btn.setAttribute('aria-expanded', 'true');
    positionButton();
    positionRoot();
  };

  btn.addEventListener('click', (ev) => {
    ev.preventDefault();
    ev.stopPropagation();
    openMenu();
  });

  doc.addEventListener('pointerdown', (ev) => {
    if (!open) return;
    const target = ev.target;
    if (target === btn || (target && btn.contains && btn.contains(target))) return;
    if (target === layer || (target && layer.contains && layer.contains(target))) return;
    closeMenu();
  }, true);

  doc.addEventListener('keydown', (ev) => {
    if (!open) return;
    if (ev.key === 'Escape') {
      ev.preventDefault();
      ev.stopPropagation();
      closeMenu();
      if (btn.focus) btn.focus();
      return;
    }
    if (!['ArrowDown', 'ArrowUp', 'ArrowRight', 'ArrowLeft'].includes(ev.key)) return;
    ev.preventDefault();
    let depth = panels.length - 1;
    const active = doc.activeElement;
    if (active) {
      const owning = panels.findIndex((p) => p.contains && p.contains(active));
      if (owning >= 0) depth = owning;
    }
    if (ev.key === 'ArrowLeft') {
      if (depth > 0) {
        closeSubmenusFrom(depth - 1);
        const parentItems = Array.from(panels[depth - 1].querySelectorAll('.orca-menu-item'));
        const focusTarget = parentItems.find((it) => it.getAttribute('aria-expanded') === 'true') || parentItems[0];
        if (focusTarget && focusTarget.focus) focusTarget.focus();
      }
      return;
    }
    if (ev.key === 'ArrowRight') {
      const expandedItem = active && active.getAttribute && active.getAttribute('aria-haspopup') === 'menu'
        ? active : Array.from(panels[depth].querySelectorAll('.orca-menu-item')).find((it) => it.getAttribute('aria-expanded') === 'true');
      if (expandedItem && panels[depth + 1]) {
        const next = panels[depth + 1].querySelector('.orca-menu-item:not(:disabled)');
        if (next && next.focus) next.focus();
      }
      return;
    }
    const items = Array.from(panels[depth].querySelectorAll('.orca-menu-item:not(:disabled)'));
    if (!items.length) return;
    const index = items.indexOf(active);
    const next = index < 0 ? 0 : (index + (ev.key === 'ArrowDown' ? 1 : -1) + items.length) % items.length;
    if (items[next].focus) items[next].focus();
  }, true);

  win.addEventListener('resize', () => {
    positionButton();
    if (open) closeMenu();
  });
  win.addEventListener('blur', closeMenu);

  if (typeof MutationObserver !== 'undefined' || (win && win.MutationObserver)) {
    const MO = (win && win.MutationObserver) || MutationObserver;
    const observer = new MO(() => positionButton());
    observer.observe(body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style'] });
  }
  positionButton();
  return { btn, layer, closeMenu, positionButton };
}

const captionAvoidanceInstalled = new WeakSet();

function computeCaptionAvoidance(rect, viewportWidth, viewportHeight, controlsWidth = CAPTION_CONTROLS_WIDTH_PX, controlsHeight = CAPTION_CONTROLS_HEIGHT_PX) {
  const vw = Math.max(0, Number(viewportWidth) || 0);
  const vh = Math.max(0, Number(viewportHeight) || 0);
  const zoneLeft = Math.max(0, vw - Math.max(0, controlsWidth));
  const zoneBottom = Math.max(0, controlsHeight);
  const overlaps = rect.right > zoneLeft && rect.left < vw && rect.top < zoneBottom && rect.bottom > 0;
  if (!overlaps || !(rect.right > rect.left)) return { dx: 0, dy: 0 };

  const downDelta = zoneBottom + CAPTION_AVOID_MARGIN_PX - rect.top;
  if (rect.bottom + downDelta <= vh - CAPTION_AVOID_MARGIN_PX) {
    return { dx: 0, dy: Math.round(downDelta) };
  }

  const leftDelta = zoneLeft - CAPTION_AVOID_MARGIN_PX - rect.right;
  if (rect.left + leftDelta >= CAPTION_AVOID_MARGIN_PX) {
    return { dx: Math.round(leftDelta), dy: 0 };
  }

  return { dx: 0, dy: Math.max(0, Math.round(downDelta)) };
}

function installCaptionAvoidance(doc, win) {
  if (!doc || !win || captionAvoidanceInstalled.has(doc)) return null;
  const root = doc.body || doc.documentElement;
  if (!root) return null;
  captionAvoidanceInstalled.add(doc);

  const applied = new WeakMap();
  let scheduled = false;
  const raf = typeof win.requestAnimationFrame === 'function'
    ? (cb) => win.requestAnimationFrame(cb)
    : (cb) => setTimeout(cb, 16);

  const update = () => {
    scheduled = false;
    let zoom = 1;
    try {
      const raw = win.getComputedStyle(doc.documentElement).getPropertyValue('--ui-zoom-factor');
      const parsed = parseFloat(raw);
      if (parsed > 0) zoom = parsed;
    } catch {}
    const cw = CAPTION_CONTROLS_WIDTH_PX / zoom;
    const ch = CAPTION_CONTROLS_HEIGHT_PX / zoom;
    const nodes = doc.querySelectorAll('[data-radix-popper-content-wrapper]');
    for (const el of nodes) {
      if (!el.style || typeof el.getBoundingClientRect !== 'function') continue;
      const r = el.getBoundingClientRect();
      if (!r.width && !r.height) continue;
      const prev = applied.get(el) || { dx: 0, dy: 0 };
      const unadjusted = {
        left: r.left - prev.dx,
        top: r.top - prev.dy,
        right: r.right - prev.dx,
        bottom: r.bottom - prev.dy,
      };
      const next = computeCaptionAvoidance(unadjusted, win.innerWidth, win.innerHeight, cw, ch);
      if (next.dx === prev.dx && next.dy === prev.dy) continue;
      el.style.translate = next.dx || next.dy ? `${next.dx}px ${next.dy}px` : '';
      applied.set(el, next);
    }
  };

  const schedule = () => {
    if (scheduled) return;
    scheduled = true;
    raf(update);
  };

  const MO = (win && win.MutationObserver) || (typeof MutationObserver !== 'undefined' ? MutationObserver : null);
  const observer = MO ? new MO(schedule) : null;
  if (observer) {
    observer.observe(root, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ['style', 'data-side', 'data-state'],
    });
  }
  if (typeof win.addEventListener === 'function') win.addEventListener('resize', schedule);
  update();
  return {
    update,
    disconnect() {
      if (observer) observer.disconnect();
      if (typeof win.removeEventListener === 'function') win.removeEventListener('resize', schedule);
    },
  };
}

if (typeof window !== 'undefined' && typeof document !== 'undefined') {
  try {
    const electron = require('electron');
    const contextBridge = electron.contextBridge;
    const ipcRenderer = electron.ipcRenderer;
    if (contextBridge && typeof contextBridge.exposeInMainWorld === 'function') {
      const allowedCloudMethods = new Set([
        'authStatus', 'connectCurrent', 'cancelSignIn', 'signInProgress',
        'refreshAuth', 'signOutCurrent', 'selectOrg', 'getRelayStatus',
      ]);
      contextBridge.exposeInMainWorld('__orcaCloudAuth', {
        call: (method, args) => allowedCloudMethods.has(method)
          ? ipcRenderer.invoke(CLOUD_IPC_CHANNEL, method, args)
          : Promise.reject(new Error('unsupported cloud-auth method')),
        onEvent: (cb) => {
          const listener = (_event, msg) => cb(msg);
          ipcRenderer.on(CLOUD_EVENT_CHANNEL, listener);
          return () => {
            if (typeof ipcRenderer.removeListener === 'function') {
              ipcRenderer.removeListener(CLOUD_EVENT_CHANNEL, listener);
            }
          };
        },
      });
    }
  } catch (error) {
    console.error('ORCA_CLOUD_BRIDGE preload error: ' + String(error));
  }
  const apply = () => ensureWindowChrome(document, window.location ? window.location.protocol : '');
  apply();
  window.addEventListener('DOMContentLoaded', apply);
  window.addEventListener('load', apply);
  const startMenu = () => {
    if (!document.body) return;
    let ipc = null;
    try { ipc = require('electron').ipcRenderer; } catch {}
    mountAppMenu(document, window, ipc);
    mountWindowControls(document, window, ipc);
  };
  if (document.body) {
    startMenu();
    installCaptionAvoidance(document, window);
  } else {
    window.addEventListener('DOMContentLoaded', () => {
      startMenu();
      installCaptionAvoidance(document, window);
    });
  }
}

module.exports = {
  STYLE_ID,
  MENU_BUTTON_ID,
  WINDOW_CONTROLS_ID,
  MENU_LAYER_ID,
  MENU_POPUP_ID,
  MENU_PANEL_CLASS,
  MENU_IPC_CHANNEL,
  CLOUD_IPC_CHANNEL,
  CLOUD_EVENT_CHANNEL,
  CONTROLS_INSET,
  CAPTION_CONTROLS_WIDTH_PX,
  CAPTION_CONTROLS_HEIGHT_PX,
  computeCaptionAvoidance,
  installCaptionAvoidance,
  MENU_LABELS,
  baseCss,
  menuCss,
  fallbackDragCss,
  chromeCss,
  ensureWindowChrome,
  menuModel,
  findRightSidebarButton,
  findLeftSidebarButton,
  menuButtonPosition,
  findSearchButton,
  findSetupGuideButton,
  trustedClickNode,
  clickSettings,
  executeMenuAction,
  mountAppMenu,
  mountWindowControls,
};
