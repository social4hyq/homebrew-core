'use strict';

// Shared renderer preload for frameless Electron OHOS shells.
// Renders a clean Windows/Linux-style hamburger menu button (top-left) and
// compact minimize/maximize/close SVG controls (top-right) with zero ArkTS
// blank toolbar and zero oversized OHOS floating buttons.

const CHROME_IPC_CHANNEL = 'ohos-window-chrome';
const STYLE_ID = 'ohos-wc-style';
const BAR_ID = 'ohos-wc-bar';
const MENU_BTN_ID = 'ohos-wc-menu-btn';
const MENU_LAYER_ID = 'ohos-wc-menu-layer';
const CONTROLS_ID = 'ohos-wc-controls';
const BAR_HEIGHT = 36;

const HAMBURGER_SVG = '<svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"><path d="M3.5 5.5h13M3.5 10h13M3.5 14.5h13"></path></svg>';
const CHEVRON_SVG = '<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"><path d="M6 3.5L10.5 8 6 12.5"></path></svg>';
const CHECK_SVG = '<svg width="12" height="12" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 8.5L6.5 11.5L12.5 4.5"></path></svg>';
const WC_MIN_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linecap="round"><path d="M1.5 5h7"></path></svg>';
const WC_MAX_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linejoin="round"><rect x="1.75" y="1.75" width="6.5" height="6.5" rx="1"></rect></svg>';
const WC_RESTORE_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.15" stroke-linejoin="round"><path d="M3.25 3.25v-1.5h5v5h-1.5"></path><rect x="1.75" y="3.25" width="5" height="5" rx="0.8"></rect></svg>';
const WC_CLOSE_SVG = '<svg width="11" height="11" viewBox="0 0 10 10" fill="none" stroke="currentColor" stroke-width="1.2" stroke-linecap="round"><path d="M2 2l6 6M8 2L2 8"></path></svg>';

function buildCss(mode) {
  const integrated = mode !== 'overlay';
  return `${integrated ? `html.ohos-wc-integrated {
  --ohos-wc-bar-height: ${BAR_HEIGHT}px;
}
html.ohos-wc-integrated body {
  padding-top: ${BAR_HEIGHT}px !important;
  box-sizing: border-box !important;
}` : ''}
#${BAR_ID} {
  position: fixed !important;
  top: 0 !important;
  left: 0 !important;
  right: 0 !important;
  height: ${BAR_HEIGHT}px !important;
  display: flex !important;
  align-items: center !important;
  justify-content: space-between !important;
  padding: 0 6px !important;
  box-sizing: border-box !important;
  z-index: 2147482000 !important;
  user-select: none !important;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "HarmonyOS Sans SC", sans-serif !important;
  ${integrated ? '-webkit-app-region: drag !important;' : 'pointer-events: none !important; background: transparent !important; border-bottom: 0 !important;'}
}
#${BAR_ID}.ohos-wc-light {
  color: #1f2328 !important;
  ${integrated ? 'background: var(--ohos-wc-bg, #ffffff) !important; border-bottom: 1px solid rgba(0, 0, 0, 0.06) !important;' : ''}
}
#${BAR_ID}.ohos-wc-dark {
  color: #e6edf3 !important;
  ${integrated ? 'background: var(--ohos-wc-bg, #16181d) !important; border-bottom: 1px solid rgba(255, 255, 255, 0.08) !important;' : ''}
}
#${BAR_ID} .ohos-wc-left {
  display: flex !important;
  align-items: center !important;
  gap: 8px !important;
  min-width: 0 !important;
  ${integrated ? '' : 'pointer-events: auto !important;'}
}
#${BAR_ID} .ohos-wc-title {
  font-size: 12.5px !important;
  font-weight: 500 !important;
  opacity: 0.78 !important;
  white-space: nowrap !important;
  overflow: hidden !important;
  text-overflow: ellipsis !important;
}
#${MENU_BTN_ID},
#${CONTROLS_ID} .ohos-wc-btn {
  margin: 0 !important;
  padding: 0 !important;
  border: 0 !important;
  border-radius: 6px !important;
  background: transparent !important;
  color: inherit !important;
  display: flex !important;
  align-items: center !important;
  justify-content: center !important;
  cursor: default !important;
  -webkit-app-region: no-drag !important;
  opacity: 0.86 !important;
  transition: background-color 120ms ease, color 120ms ease, opacity 120ms ease !important;
}
#${MENU_BTN_ID} {
  width: 28px !important;
  height: 28px !important;
}
#${CONTROLS_ID} {
  display: flex !important;
  align-items: center !important;
  gap: 2px !important;
  -webkit-app-region: no-drag !important;
  ${integrated ? '' : 'pointer-events: auto !important;'}
}
#${CONTROLS_ID} .ohos-wc-btn {
  width: 34px !important;
  height: 28px !important;
}
#${BAR_ID}.ohos-wc-light #${MENU_BTN_ID}:hover,
#${BAR_ID}.ohos-wc-light #${MENU_BTN_ID}[aria-expanded="true"],
#${BAR_ID}.ohos-wc-light #${CONTROLS_ID} .ohos-wc-btn:hover {
  background: rgba(0, 0, 0, 0.07) !important;
  opacity: 1 !important;
}
#${BAR_ID}.ohos-wc-dark #${MENU_BTN_ID}:hover,
#${BAR_ID}.ohos-wc-dark #${MENU_BTN_ID}[aria-expanded="true"],
#${BAR_ID}.ohos-wc-dark #${CONTROLS_ID} .ohos-wc-btn:hover {
  background: rgba(255, 255, 255, 0.11) !important;
  opacity: 1 !important;
}
#${CONTROLS_ID} .ohos-wc-btn.ohos-wc-close:hover {
  background: #e81123 !important;
  color: #ffffff !important;
  opacity: 1 !important;
}
#${MENU_LAYER_ID}[hidden] { display: none !important; }
#${MENU_LAYER_ID} {
  position: fixed !important;
  inset: 0 !important;
  z-index: 2147482100 !important;
  pointer-events: none !important;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", "HarmonyOS Sans SC", sans-serif !important;
}
#${MENU_LAYER_ID} .ohos-wc-panel {
  position: fixed !important;
  min-width: 210px !important;
  max-width: 300px !important;
  padding: 5px !important;
  border-radius: 9px !important;
  box-shadow: 0 10px 30px rgba(0, 0, 0, 0.18), 0 1px 3px rgba(0, 0, 0, 0.08) !important;
  pointer-events: auto !important;
  user-select: none !important;
  font-size: 13px !important;
  line-height: 1.35 !important;
}
#${MENU_LAYER_ID}.ohos-wc-light .ohos-wc-panel {
  background: #ffffff !important;
  color: #1f2328 !important;
  border: 1px solid rgba(0, 0, 0, 0.1) !important;
}
#${MENU_LAYER_ID}.ohos-wc-dark .ohos-wc-panel {
  background: #23262d !important;
  color: #e6edf3 !important;
  border: 1px solid rgba(255, 255, 255, 0.12) !important;
}
#${MENU_LAYER_ID} .ohos-wc-item {
  width: 100% !important;
  display: flex !important;
  align-items: center !important;
  justify-content: space-between !important;
  gap: 14px !important;
  padding: 6px 10px !important;
  border: 0 !important;
  border-radius: 6px !important;
  background: transparent !important;
  color: inherit !important;
  font: inherit !important;
  text-align: left !important;
  cursor: default !important;
  box-sizing: border-box !important;
}
#${MENU_LAYER_ID} .ohos-wc-item[disabled] {
  opacity: 0.4 !important;
}
#${MENU_LAYER_ID}.ohos-wc-light .ohos-wc-item:not([disabled]):hover,
#${MENU_LAYER_ID}.ohos-wc-light .ohos-wc-item.ohos-wc-active {
  background: rgba(0, 0, 0, 0.06) !important;
}
#${MENU_LAYER_ID}.ohos-wc-dark .ohos-wc-item:not([disabled]):hover,
#${MENU_LAYER_ID}.ohos-wc-dark .ohos-wc-item.ohos-wc-active {
  background: rgba(255, 255, 255, 0.1) !important;
}
#${MENU_LAYER_ID} .ohos-wc-item-label {
  display: flex !important;
  align-items: center !important;
  gap: 7px !important;
  overflow: hidden !important;
  text-overflow: ellipsis !important;
  white-space: nowrap !important;
}
#${MENU_LAYER_ID} .ohos-wc-shortcut {
  font-size: 11.5px !important;
  opacity: 0.56 !important;
  flex-shrink: 0 !important;
}
#${MENU_LAYER_ID} .ohos-wc-sep {
  height: 1px !important;
  margin: 4px 6px !important;
  background: rgba(128, 128, 128, 0.22) !important;
}`;
}

function parseRgb(color) {
  const m = String(color || '').match(/rgba?\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)(?:\s*,\s*([\d.]+))?\s*\)/);
  if (!m) return null;
  const a = m[4] === undefined ? 1 : Number(m[4]);
  if (a < 0.1) return null;
  return { r: Number(m[1]), g: Number(m[2]), b: Number(m[3]) };
}

function detectTheme(doc, win) {
  let bg = null;
  try {
    if (win && typeof win.getComputedStyle === 'function') {
      const bodyBg = doc.body ? win.getComputedStyle(doc.body).backgroundColor : '';
      const htmlBg = doc.documentElement ? win.getComputedStyle(doc.documentElement).backgroundColor : '';
      const rgb = parseRgb(bodyBg) || parseRgb(htmlBg);
      if (rgb) {
        const lum = (0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b) / 255;
        return { dark: lum < 0.5, bg: `rgb(${rgb.r}, ${rgb.g}, ${rgb.b})` };
      }
    }
  } catch {}
  let dark = false;
  try {
    dark = Boolean(win && win.matchMedia && win.matchMedia('(prefers-color-scheme: dark)').matches);
  } catch {}
  return { dark, bg };
}

function mountWindowChrome(doc, win, ipc) {
  if (!doc || !doc.body || doc.getElementById(BAR_ID)) return null;

  let state = { appName: '', zh: false, mode: 'integrated', maximized: false, menu: [] };

  const style = doc.getElementById(STYLE_ID) || doc.createElement('style');
  style.id = STYLE_ID;
  style.textContent = buildCss(state.mode);
  (doc.head || doc.documentElement).appendChild(style);

  const bar = doc.createElement('div');
  bar.id = BAR_ID;

  const left = doc.createElement('div');
  left.className = 'ohos-wc-left';

  const menuBtn = doc.createElement('button');
  menuBtn.id = MENU_BTN_ID;
  menuBtn.type = 'button';
  menuBtn.setAttribute('aria-haspopup', 'menu');
  menuBtn.setAttribute('aria-expanded', 'false');
  menuBtn.innerHTML = HAMBURGER_SVG;

  const titleEl = doc.createElement('span');
  titleEl.className = 'ohos-wc-title';

  left.appendChild(menuBtn);
  left.appendChild(titleEl);

  const controls = doc.createElement('div');
  controls.id = CONTROLS_ID;

  const invoke = (req) => (ipc && typeof ipc.invoke === 'function')
    ? ipc.invoke(CHROME_IPC_CHANNEL, req).catch(() => null)
    : Promise.resolve(null);

  const makeCtrl = (cmd, svg, extraClass = '') => {
    const b = doc.createElement('button');
    b.type = 'button';
    b.className = extraClass ? `ohos-wc-btn ${extraClass}` : 'ohos-wc-btn';
    b.innerHTML = svg;
    b.addEventListener('click', (e) => {
      e.preventDefault();
      e.stopPropagation();
      invoke({ type: 'window', command: cmd }).then(() => {
        if (cmd === 'toggle-maximize') refreshState();
      });
    });
    return b;
  };

  const minBtn = makeCtrl('minimize', WC_MIN_SVG);
  const maxBtn = makeCtrl('toggle-maximize', WC_MAX_SVG);
  const closeBtn = makeCtrl('close', WC_CLOSE_SVG, 'ohos-wc-close');
  controls.appendChild(minBtn);
  controls.appendChild(maxBtn);
  controls.appendChild(closeBtn);

  bar.appendChild(left);
  bar.appendChild(controls);

  const layer = doc.createElement('div');
  layer.id = MENU_LAYER_ID;
  layer.hidden = true;

  doc.body.appendChild(bar);
  doc.body.appendChild(layer);

  let open = false;
  let panels = [];

  const applyTheme = () => {
    const { dark, bg } = detectTheme(doc, win);
    const cls = dark ? 'ohos-wc-dark' : 'ohos-wc-light';
    bar.className = cls;
    layer.className = cls;
    if (bg && state.mode !== 'overlay') bar.style.setProperty('--ohos-wc-bg', bg);
  };

  const closeMenu = () => {
    if (!open) return;
    open = false;
    layer.hidden = true;
    layer.innerHTML = '';
    panels = [];
    menuBtn.setAttribute('aria-expanded', 'false');
  };

  const renderPanel = (items, leftPx, topPx, depth) => {
    while (panels.length > depth) {
      const old = panels.pop();
      if (old && old.parentNode) old.parentNode.removeChild(old);
    }
    const panel = doc.createElement('div');
    panel.className = 'ohos-wc-panel';
    panel.setAttribute('role', 'menu');
    panel.style.left = `${Math.max(6, leftPx)}px`;
    panel.style.top = `${Math.max(6, topPx)}px`;

    for (const entry of items) {
      if (entry.kind === 'separator') {
        const sep = doc.createElement('div');
        sep.className = 'ohos-wc-sep';
        panel.appendChild(sep);
        continue;
      }
      const btn = doc.createElement('button');
      btn.type = 'button';
      btn.className = 'ohos-wc-item';
      btn.setAttribute('role', 'menuitem');
      if (entry.enabled === false) btn.disabled = true;

      const lbl = doc.createElement('span');
      lbl.className = 'ohos-wc-item-label';
      if (entry.checkbox) {
        const mark = doc.createElement('span');
        mark.style.width = '12px';
        mark.style.display = 'inline-flex';
        mark.innerHTML = entry.checked ? CHECK_SVG : '';
        lbl.appendChild(mark);
      }
      const txt = doc.createElement('span');
      txt.textContent = entry.label || '';
      lbl.appendChild(txt);
      btn.appendChild(lbl);

      if (entry.kind === 'submenu') {
        const arrow = doc.createElement('span');
        arrow.className = 'ohos-wc-shortcut';
        arrow.innerHTML = CHEVRON_SVG;
        btn.appendChild(arrow);
        const openSub = () => {
          panel.querySelectorAll('.ohos-wc-active').forEach((n) => n.classList.remove('ohos-wc-active'));
          btn.classList.add('ohos-wc-active');
          const r = btn.getBoundingClientRect();
          renderPanel(entry.submenu || [], r.right + 4, r.top - 5, depth + 1);
        };
        btn.addEventListener('mouseenter', openSub);
        btn.addEventListener('click', (e) => {
          e.preventDefault();
          e.stopPropagation();
          openSub();
        });
      } else {
        if (entry.shortcut) {
          const sc = doc.createElement('span');
          sc.className = 'ohos-wc-shortcut';
          sc.textContent = entry.shortcut;
          btn.appendChild(sc);
        }
        btn.addEventListener('mouseenter', () => {
          panel.querySelectorAll('.ohos-wc-active').forEach((n) => n.classList.remove('ohos-wc-active'));
          while (panels.length > depth + 1) {
            const old = panels.pop();
            if (old && old.parentNode) old.parentNode.removeChild(old);
          }
        });
        btn.addEventListener('click', (e) => {
          e.preventDefault();
          e.stopPropagation();
          closeMenu();
          if (entry.request) invoke(entry.request);
        });
      }
      panel.appendChild(btn);
    }

    layer.appendChild(panel);
    panels.push(panel);
    const rect = panel.getBoundingClientRect();
    const vw = win.innerWidth || 1280;
    const vh = win.innerHeight || 800;
    if (rect.right > vw - 6) panel.style.left = `${Math.max(6, vw - rect.width - 6)}px`;
    if (rect.bottom > vh - 6) panel.style.top = `${Math.max(6, vh - rect.height - 6)}px`;
  };

  const refreshState = () => invoke({ type: 'state' }).then((st) => {
    if (!st || typeof st !== 'object') return;
    state = { ...state, ...st };
    style.textContent = buildCss(state.mode);
    if (state.mode !== 'overlay') doc.documentElement.classList.add('ohos-wc-integrated');
    else doc.documentElement.classList.remove('ohos-wc-integrated');
    titleEl.textContent = state.mode === 'overlay' ? '' : (state.appName || doc.title || '');
    const zh = Boolean(state.zh);
    menuBtn.setAttribute('aria-label', zh ? '应用菜单' : 'Application menu');
    minBtn.setAttribute('aria-label', zh ? '最小化' : 'Minimize');
    const maxLbl = state.maximized ? (zh ? '还原' : 'Restore') : (zh ? '最大化' : 'Maximize');
    maxBtn.setAttribute('aria-label', maxLbl);
    maxBtn.setAttribute('title', maxLbl);
    maxBtn.innerHTML = state.maximized ? WC_RESTORE_SVG : WC_MAX_SVG;
    closeBtn.setAttribute('aria-label', zh ? '关闭' : 'Close');
    applyTheme();
  });

  menuBtn.addEventListener('click', (e) => {
    e.preventDefault();
    e.stopPropagation();
    if (open) {
      closeMenu();
      return;
    }
    refreshState().then(() => {
      open = true;
      layer.hidden = false;
      menuBtn.setAttribute('aria-expanded', 'true');
      const r = menuBtn.getBoundingClientRect();
      renderPanel(state.menu || [], r.left, r.bottom + 4, 0);
    });
  });

  doc.addEventListener('mousedown', (e) => {
    if (!open) return;
    if (menuBtn.contains(e.target) || layer.contains(e.target)) return;
    closeMenu();
  }, true);

  doc.addEventListener('keydown', (e) => {
    if (open && e.key === 'Escape') {
      e.preventDefault();
      closeMenu();
    }
  }, true);

  win.addEventListener('blur', closeMenu);
  win.addEventListener('resize', () => {
    closeMenu();
    refreshState();
  });

  applyTheme();
  refreshState();
  setTimeout(applyTheme, 400);
  return { bar, menuBtn, controls, layer, closeMenu, refreshState };
}

if (typeof window !== 'undefined' && typeof document !== 'undefined') {
  const boot = () => {
    let ipc = null;
    try { ipc = require('electron').ipcRenderer; } catch {}
    mountWindowChrome(document, window, ipc);
  };
  if (document.body) boot();
  else window.addEventListener('DOMContentLoaded', boot);
}

module.exports = {
  CHROME_IPC_CHANNEL,
  STYLE_ID,
  BAR_ID,
  MENU_BTN_ID,
  MENU_LAYER_ID,
  CONTROLS_ID,
  BAR_HEIGHT,
  buildCss,
  parseRgb,
  mountWindowChrome,
};
