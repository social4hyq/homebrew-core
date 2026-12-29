'use strict';

// Renderer preload for the frameless shell window. Native window decor is
// hidden while the system caption buttons stay floating over the top-right
// corner; reserve their slot on Orca's header strips and keep local shell
// status pages draggable.
const STYLE_ID = 'orca-ohos-window-chrome';
// The system caption button group occupies about 140 CSS px on OHOS PC.
const CONTROLS_INSET = 'calc(142px / var(--ui-zoom-factor, 1))';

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

if (typeof window !== 'undefined' && typeof document !== 'undefined') {
  const apply = () => ensureWindowChrome(document, window.location ? window.location.protocol : '');
  apply();
  window.addEventListener('DOMContentLoaded', apply);
  window.addEventListener('load', apply);
}

module.exports = { STYLE_ID, CONTROLS_INSET, baseCss, fallbackDragCss, chromeCss, ensureWindowChrome };
