'use strict';

// Runs in sandboxed renderer preloads: only 'electron' ipcRenderer is used.
// All styling is applied via individual style.setProperty CSSOM calls and SVG
// presentation attributes so strict page CSP never blocks any bar styles.
const { ipcRenderer } = require('electron');

if (window.top === window.self && !window.__ohosUcPreloadDone) {
  window.__ohosUcPreloadDone = true;
  try {
    (() => {
      const SVG_NS = 'http://www.w3.org/2000/svg';
      function svgIcon(kind) {
        const s = document.createElementNS(SVG_NS, 'svg');
        s.setAttribute('width', '14');
        s.setAttribute('height', '14');
        s.setAttribute('viewBox', '0 0 16 16');
        s.setAttribute('fill', 'none');
        s.setAttribute('stroke', 'currentColor');
        s.setAttribute('stroke-width', '1.5');
        s.setAttribute('stroke-linecap', 'round');
        s.setAttribute('stroke-linejoin', 'round');
        const add = (tag, attrs) => {
          const e = document.createElementNS(SVG_NS, tag);
          for (const k in attrs) e.setAttribute(k, attrs[k]);
          s.appendChild(e);
        };
        if (kind === 'menu') add('path', { d: 'M2.5 4h11M2.5 8h11M2.5 12h11' });
        else if (kind === 'min') add('path', { d: 'M3 8h10' });
        else if (kind === 'max') add('rect', { x: '3.5', y: '3.5', width: '9', height: '9', rx: '1.2' });
        else if (kind === 'restore') {
          add('rect', { x: '5.5', y: '2.5', width: '8', height: '8', rx: '1' });
          add('path', { d: 'M10.5 13.5h-6a1 1 0 0 1-1-1v-6' });
        } else add('path', { d: 'M4 4l8 8M12 4l-8 8' });
        return s;
      }

      let host = null;
      let shadow = null;
      let barEl = null;
      let menuStrip = null;
      let minBtn = null;
      let maxBtn = null;
      let closeBtn = null;
      let menuBtn = null;
      let aboutOverlay = null;
      let aboutCard = null;
      let aboutTitleEl = null;
      let aboutVersionEl = null;
      let aboutOkBtn = null;
      let currentState = {
        maximized: false, items: [], hideSelectors: [], cssRules: [],
        barHeight: 32, zh: true,
      };
      let openIndex = -1;
      let started = false;
      let colorTimer = null;
      let hideSweepTimer = null;

      function st(el, props) {
        if (!el || !el.style) return;
        for (const k in props) {
          try { el.style.setProperty(k, String(props[k]), 'important'); } catch (_) {}
        }
      }

      function labels() {
        const zh = currentState.zh !== undefined ? currentState.zh : true;
        return zh
          ? { menu: '菜单', min: '最小化', max: '最大化', restore: '还原', close: '关闭', ok: '确定' }
          : { menu: 'Menu', min: 'Minimize', max: 'Maximize', restore: 'Restore', close: 'Close', ok: 'OK' };
      }

      function makeButton(svg, title, onClick, extraProps) {
        const b = document.createElement('button');
        b.type = 'button';
        if (svg) b.appendChild(svgIcon(svg));
        b.title = title;
        b.setAttribute('aria-label', title);
        st(b, Object.assign({
          'border': '0', 'margin': '0', 'outline': 'none', 'font': 'inherit',
          'cursor': 'default', 'background': 'transparent', 'color': 'inherit',
          'display': 'flex', 'align-items': 'center', 'justify-content': 'center',
          '-webkit-app-region': 'no-drag', 'flex-shrink': '0',
        }, extraProps || {}));
        b.addEventListener('mousedown', (e) => e.preventDefault());
        b.addEventListener('click', onClick);
        b.addEventListener('mouseenter', () => {
          try { b.style.setProperty('background', getHoverBg(), 'important'); } catch (_) {}
        });
        b.addEventListener('mouseleave', () => {
          try { b.style.setProperty('background', 'transparent', 'important'); } catch (_) {}
        });
        return b;
      }

      function getHoverBg() {
        return barEl && barEl.dataset.hoverBg ? barEl.dataset.hoverBg : 'rgba(128,128,128,0.16)';
      }

      function buildBar() {
        if (!document.documentElement) return;
        if (host && host.isConnected && barEl) return;
        host = document.createElement('div');
        host.id = '__ohos_unified_chrome_host';
        st(host, { 'display': 'block', 'width': '0px', 'height': '0px', 'margin': '0', 'padding': '0', 'border': '0' });
        shadow = host.attachShadow({ mode: 'open' });

        barEl = document.createElement('div');
        st(barEl, {
          'position': 'fixed', 'top': '0px', 'left': '0px', 'right': '0px',
          'height': `${currentState.barHeight || 32}px`,
          'display': 'flex', 'align-items': 'center', 'flex-direction': 'row',
          'box-sizing': 'border-box',
          'background': '#f5f5f5', 'color': '#222222',
          'font-family': 'system-ui, -apple-system, sans-serif',
          'font-size': '12px', 'line-height': '1', 'font-weight': '400',
          'z-index': '200', '-webkit-app-region': 'drag',
          'user-select': 'none', '-webkit-user-select': 'none',
          'box-shadow': '0 1px 0 rgba(128,128,128,0.18)',
          'margin': '0', 'padding': '0', 'border': '0',
        });

        const left = document.createElement('div');
        st(left, {
          'display': 'flex', 'align-items': 'center', 'flex': '1 1 auto', 'min-width': '0px',
          'height': '100%', 'overflow': 'hidden', 'padding-left': '4px', 'box-sizing': 'border-box',
          'background': 'transparent',
        });

        const L = labels();
        menuBtn = makeButton('menu', L.menu, () => {
          if (currentState.items.length > 0) void openMenu(0, menuBtn);
        }, { 'width': '28px', 'height': '26px' });
        menuBtn.setAttribute('aria-haspopup', 'menu');
        menuBtn.setAttribute('aria-expanded', 'false');
        left.appendChild(menuBtn);

        menuStrip = document.createElement('div');
        st(menuStrip, {
          'display': 'flex', 'align-items': 'center', 'gap': '1px', 'min-width': '0px',
          'overflow': 'hidden', 'white-space': 'nowrap', 'background': 'transparent',
          'flex-direction': 'row',
        });
        left.appendChild(menuStrip);

        const wins = document.createElement('div');
        st(wins, {
          'display': 'flex', 'align-items': 'center', 'flex': '0 0 auto',
          'margin-left': 'auto', 'margin-right': '6px', 'height': '100%', '-webkit-app-region': 'no-drag',
          'background': 'transparent', 'flex-direction': 'row',
        });
        const wb = { 'width': '30px', 'height': `${currentState.barHeight || 32}px` };
        minBtn = makeButton('min', L.min, () => ipcRenderer.send('ohos-uc:action', 'minimize'), wb);
        maxBtn = makeButton('max', L.max, () => ipcRenderer.send('ohos-uc:action', 'toggle-maximize'), wb);
        closeBtn = makeButton('close', L.close, () => ipcRenderer.send('ohos-uc:action', 'close'), wb);
        closeBtn.classList.add('uc-close');
        closeBtn.addEventListener('mouseenter', () => {
          try { closeBtn.style.setProperty('background', '#e81123', 'important'); closeBtn.style.setProperty('color', '#ffffff', 'important'); } catch (_) {}
        });
        closeBtn.addEventListener('mouseleave', () => {
          try {
            closeBtn.style.setProperty('background', 'transparent', 'important');
            closeBtn.style.setProperty('color', getBarFg() || 'inherit', 'important');
          } catch (_) {}
        });
        wins.appendChild(minBtn);
        wins.appendChild(maxBtn);
        wins.appendChild(closeBtn);

        barEl.appendChild(left);
        barEl.appendChild(wins);
        shadow.appendChild(barEl);
        buildAboutOverlay();
        (document.body || document.documentElement).appendChild(host);
        updateLabelsAndIcons();
        scheduleColors();
      }

      function hideAbout() {
        if (aboutOverlay) st(aboutOverlay, { 'display': 'none' });
      }

      function buildAboutOverlay() {
        if (aboutOverlay) return;
        aboutOverlay = document.createElement('div');
        st(aboutOverlay, {
          'position': 'fixed', 'top': '0px', 'left': '0px', 'right': '0px', 'bottom': '0px',
          'display': 'none', 'align-items': 'center', 'justify-content': 'center',
          'background': 'rgba(0,0,0,0.32)', 'z-index': '2147483000', 'box-sizing': 'border-box',
          '-webkit-app-region': 'no-drag', 'font-family': 'system-ui, -apple-system, sans-serif',
        });
        aboutOverlay.addEventListener('mousedown', (e) => {
          if (e.target === aboutOverlay) { e.preventDefault(); hideAbout(); }
        });
        aboutCard = document.createElement('div');
        st(aboutCard, {
          'display': 'flex', 'flex-direction': 'column', 'align-items': 'center',
          'min-width': '260px', 'max-width': '420px', 'padding': '24px 28px 20px',
          'border-radius': '12px', 'background': '#ffffff', 'color': '#1a1a1a',
          'box-shadow': '0 12px 40px rgba(0,0,0,0.25)', 'box-sizing': 'border-box',
        });
        aboutTitleEl = document.createElement('div');
        st(aboutTitleEl, { 'font-size': '16px', 'font-weight': '600', 'margin-bottom': '8px', 'color': 'inherit' });
        aboutVersionEl = document.createElement('div');
        st(aboutVersionEl, { 'font-size': '12px', 'opacity': '0.75', 'margin-bottom': '18px', 'color': 'inherit' });
        aboutOkBtn = document.createElement('button');
        aboutOkBtn.type = 'button';
        st(aboutOkBtn, {
          'border': '0', 'outline': 'none', 'cursor': 'default', 'padding': '6px 22px',
          'border-radius': '6px', 'font-size': '13px', 'font-family': 'inherit',
          'background': 'rgba(128,128,128,0.2)', 'color': 'inherit', 'min-width': '72px',
          '-webkit-app-region': 'no-drag',
        });
        aboutOkBtn.addEventListener('click', (e) => { e.preventDefault(); hideAbout(); });
        aboutCard.appendChild(aboutTitleEl);
        aboutCard.appendChild(aboutVersionEl);
        aboutCard.appendChild(aboutOkBtn);
        aboutOverlay.appendChild(aboutCard);
        shadow.appendChild(aboutOverlay);
      }

      function showAbout(info) {
        buildAboutOverlay();
        const bgRaw = barEl ? barEl.style.getPropertyValue('background') : '';
        const bgRgb = parseColor(bgRaw);
        const dark = bgRgb ? relLum(bgRgb.slice(0, 3)) < 0.35 : false;
        st(aboutCard, { 'background': dark ? '#262629' : '#ffffff', 'color': dark ? '#f0f0f2' : '#1a1a1a' });
        aboutTitleEl.textContent = String(info.name || document.title || 'App');
        aboutVersionEl.textContent = info.version ? String(info.version) : '';
        st(aboutVersionEl, { 'display': info.version ? 'block' : 'none' });
        aboutOkBtn.textContent = labels().ok;
        aboutOkBtn.setAttribute('aria-label', labels().ok);
        st(aboutOverlay, { 'display': 'flex' });
      }

      function getBarFg() {
        return barEl ? barEl.style.getPropertyValue('color') : null;
      }

      function ensureMounted() {
        try {
          const docEl = document.documentElement;
          if (!docEl) return false;
          if (document.visibilityState === 'hidden') return false;
          if (window.innerWidth < 180 || window.innerHeight < 100) return false;
          buildBar();
          if (host && !host.isConnected) (document.body || docEl).appendChild(host);
          const h = currentState.barHeight || 32;
          st(docEl, { 'box-sizing': 'border-box', 'padding-top': `${h}px` });
          applyHideSelectors();
          return true;
        } catch (_) { return false; }
      }

      function applyHideSelectors() {
        try {
          for (const sel of currentState.hideSelectors || []) {
            const nodes = document.querySelectorAll(sel);
            for (const el of nodes) st(el, { 'display': 'none' });
          }
          for (const rule of currentState.cssRules || []) {
            if (!Array.isArray(rule) || rule.length < 3) continue;
            const nodes = document.querySelectorAll(String(rule[0]));
            for (const el of nodes) st(el, { [String(rule[1])]: String(rule[2]) });
          }
        } catch (_) {}
      }

      function updateLabelsAndIcons() {
        if (!menuBtn || !maxBtn || !barEl || !closeBtn || !minBtn) return;
        const L = labels();
        barEl.style.setProperty('height', `${currentState.barHeight || 32}px`);
        menuBtn.title = L.menu;
        menuBtn.setAttribute('aria-label', L.menu);
        minBtn.title = L.min;
        minBtn.setAttribute('aria-label', L.min);
        closeBtn.title = L.close;
        closeBtn.setAttribute('aria-label', L.close);
        while (maxBtn.firstChild) maxBtn.removeChild(maxBtn.firstChild);
        maxBtn.appendChild(svgIcon(currentState.maximized ? 'restore' : 'max'));
        maxBtn.title = currentState.maximized ? L.restore : L.max;
        maxBtn.setAttribute('aria-label', currentState.maximized ? L.restore : L.max);
        renderMenus();
      }

      function renderMenus() {
        if (!menuStrip) return;
        menuStrip.textContent = '';
        currentState.items.forEach((it, index) => {
          const b = makeButton(null, it.label, () => { void openMenu(index, b); }, {
            'height': '26px', 'padding': '0 9px', 'border-radius': '5px',
            'font-size': '12px', 'white-space': 'nowrap', 'justify-content': 'flex-start',
          });
          b.textContent = it.label;
          b.disabled = it.enabled === false;
          if (b.disabled) st(b, { 'opacity': '0.45' });
          b.setAttribute('aria-haspopup', 'menu');
          b.setAttribute('aria-expanded', 'false');
          if (index === 0) st(b, { 'font-weight': '600' });
          menuStrip.appendChild(b);
        });
      }

      async function openMenu(index, btn) {
        if (!btn || openIndex >= 0) return;
        openIndex = index;
        try {
          btn.setAttribute('aria-expanded', 'true');
          btn.style.setProperty('background', getHoverBg(), 'important');
          const rect = btn.getBoundingClientRect();
          await ipcRenderer.invoke('ohos-uc:popup', { index, x: rect.left, y: rect.bottom + 2 });
        } catch (_) {
        } finally {
          openIndex = -1;
          if (btn) {
            btn.setAttribute('aria-expanded', 'false');
            btn.style.setProperty('background', 'transparent', 'important');
          }
        }
      }

      function parseColor(str) {
        if (typeof str !== 'string') return null;
        const s = str.trim();
        if (!s || s === 'transparent') return null;
        let m = s.match(/^#([0-9a-f]{6})$/i);
        if (m) {
          const n = parseInt(m[1], 16);
          return [(n >> 16) & 255, (n >> 8) & 255, n & 255, 1];
        }
        m = s.match(/^#([0-9a-f]{3})$/i);
        if (m) {
          return [parseInt(m[1][0] + m[1][0], 16), parseInt(m[1][1] + m[1][1], 16), parseInt(m[1][2] + m[1][2], 16), 1];
        }
        m = s.match(/rgba?\(\s*([\d.]+)\s*[, ]\s*([\d.]+)\s*[, ]\s*([\d.]+)(?:\s*[,/]\s*([\d.]+))?\s*\)/i);
        if (m) return [Number(m[1]), Number(m[2]), Number(m[3]), m[4] === undefined ? 1 : Number(m[4])];
        return null;
      }

      function probeColorToRgb(val) {
        if (typeof val !== 'string' || !val.trim()) return null;
        try {
          const probe = document.createElement('div');
          probe.style.display = 'none';
          probe.style.color = val;
          (document.body || document.documentElement).appendChild(probe);
          const c = getComputedStyle(probe).color;
          probe.remove();
          return parseColor(c);
        } catch (_) { return null; }
      }

      function relLum(rgb) {
        const f = (v) => { const c = v / 255; return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4); };
        return 0.2126 * f(rgb[0]) + 0.7152 * f(rgb[1]) + 0.0722 * f(rgb[2]);
      }

      function contrast(a, b) {
        const la = relLum(a), lb = relLum(b);
        return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
      }

      function sampleColors() {
        if (!barEl || !document.body || !document.documentElement) return;
        try {
          const htmlCs = getComputedStyle(document.documentElement);
          const bodyCs = getComputedStyle(document.body);
          let bg = null;
          const points = [Math.min(innerWidth - 20, 240), Math.max(40, Math.floor(innerWidth / 2))];
          for (const px of points) {
            if (px < 0 || innerWidth < 50) continue;
            const stack = document.elementsFromPoint(px, (currentState.barHeight || 32) + 6) || [];
            for (const el of stack) {
              if (el === host || el === document.documentElement || (el.shadowRoot && el.shadowRoot === shadow)) continue;
              const c = parseColor(getComputedStyle(el).backgroundColor);
              if (c && c[3] > 0.85) { bg = [c[0], c[1], c[2]]; break; }
            }
            if (bg) break;
          }
          if (!bg) {
            for (const v of ['--tabstrip-bg', '--sidebar-bg', '--titlebar-bg', '--background', '--bg-color', '--color-bg']) {
              const val = htmlCs.getPropertyValue(v) || bodyCs.getPropertyValue(v);
              const c = parseColor(val) || probeColorToRgb(val);
              if (c && c[3] > 0.5) { bg = [c[0], c[1], c[2]]; break; }
            }
          }
          if (!bg) {
            const c = parseColor(bodyCs.backgroundColor) || parseColor(htmlCs.backgroundColor);
            if (c && c[3] > 0.5) bg = [c[0], c[1], c[2]];
          }
          const darkPref = window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches;
          if (!bg) bg = darkPref ? [32, 32, 34] : [245, 245, 245];
          let fg = parseColor(bodyCs.color);
          fg = fg ? [fg[0], fg[1], fg[2]] : (relLum(bg) < 0.35 ? [235, 235, 235] : [32, 32, 32]);
          if (contrast(fg, bg) < 3.8) fg = relLum(bg) < 0.35 ? [240, 240, 240] : [24, 24, 24];
          const fr = Math.round(fg[0]), fgG = Math.round(fg[1]), fb = Math.round(fg[2]);
          st(barEl, {
            'background': `rgb(${bg[0]}, ${bg[1]}, ${bg[2]})`,
            'color': `rgb(${fr}, ${fgG}, ${fb})`,
            'box-shadow': `0 1px 0 rgba(${fr}, ${fgG}, ${fb}, 0.14)`,
          });
          barEl.dataset.hoverBg = `rgba(${fr}, ${fgG}, ${fb}, 0.11)`;
        } catch (_) {}
      }

      function scheduleColors() {
        if (colorTimer) return;
        colorTimer = setTimeout(() => { colorTimer = null; sampleColors(); }, 150);
      }

      function startInner() {
        ensureMounted();
        window.addEventListener('DOMContentLoaded', () => { ensureMounted(); scheduleColors(); }, { once: true });
        document.addEventListener('visibilitychange', () => { ensureMounted(); });
        window.addEventListener('resize', () => { ensureMounted(); scheduleColors(); });
        window.addEventListener('load', () => { ensureMounted(); scheduleColors(); });
        try {
          const mo = new MutationObserver(() => { scheduleColors(); });
          if (document.documentElement) {
            mo.observe(document.documentElement, { attributes: true, attributeFilter: ['class', 'style', 'data-theme', 'data-color-mode'] });
          }
          setTimeout(() => {
            try { if (document.body) mo.observe(document.body, { attributes: true, attributeFilter: ['class', 'style'] }); } catch (_) {}
          }, 600);
        } catch (_) {}
        if (hideSweepTimer) clearInterval(hideSweepTimer);
        hideSweepTimer = setInterval(() => {
          try {
            if (!host || !host.isConnected) ensureMounted();
            applyHideSelectors();
          } catch (_) {}
        }, 1000);
        if (window.matchMedia) {
          try { window.matchMedia('(prefers-color-scheme: dark)').addEventListener('change', scheduleColors); } catch (_) {}
        }
        ipcRenderer.invoke('ohos-uc:init').then((stData) => {
          if (!stData) return;
          currentState = stData;
          ensureMounted();
          updateLabelsAndIcons();
          applyHideSelectors();
          scheduleColors();
        }).catch(() => {});
        ipcRenderer.on('ohos-uc:about', (_e, info) => {
          try { showAbout(info || {}); } catch (_) {}
        });
        window.addEventListener('keydown', (e) => {
          if (e.key === 'Escape' && aboutOverlay && aboutOverlay.style.getPropertyValue('display') !== 'none') {
            hideAbout();
          }
        });
        ipcRenderer.on('ohos-uc:update', (_e, stData) => {
          if (!stData) return;
          currentState = stData;
          ensureMounted();
          updateLabelsAndIcons();
          applyHideSelectors();
        });
      }

      function start() {
        if (started) return;
        started = true;
        try { startInner(); } catch (_) {}
      }

      if (document.readyState === 'loading') {
        window.addEventListener('DOMContentLoaded', start, { once: true });
        setTimeout(start, 0);
      } else {
        start();
      }
    })();
  } catch (_) {}
}
