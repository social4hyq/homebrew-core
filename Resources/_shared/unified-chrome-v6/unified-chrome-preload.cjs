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
      let menuLayer = null;
      let titleBtns = [];
      let activeRoot = -1;
      let openLevels = [];
      let openSeq = 0;
      const menuColors = { bg: '#ffffff', fg: '#222222' };
      let started = false;
      let colorTimer = null;
      let hideSweepTimer = null;
      let applyingFit = false;
      let fitObsTimer = null;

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
          if (currentState.items.length === 0) return;
          if (activeRoot >= 0) closeAllMenus();
          else void openRootMenu(0);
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

        menuLayer = document.createElement('div');
        st(menuLayer, {
          'position': 'fixed', 'left': '0px', 'top': '0px', 'width': '0px', 'height': '0px',
          'margin': '0', 'padding': '0', 'border': '0', 'background': 'transparent',
          'z-index': '2147482500', 'overflow': 'visible',
          '-webkit-app-region': 'no-drag',
        });
        shadow.appendChild(menuLayer);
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

      function isInsideScroller(el) {
        let p = el && el.parentElement;
        while (p && p !== document.body && p !== document.documentElement) {
          try {
            const oy = getComputedStyle(p).overflowY;
            if ((oy === 'auto' || oy === 'scroll') && p.scrollHeight > p.clientHeight + 2) return true;
          } catch (_) {}
          p = p.parentElement;
        }
        return false;
      }

      const fitSet = new WeakSet();
      function fitPageHeight() {
        try {
          if (!document.body || !document.documentElement) return;
          const h = currentState.barHeight || 32;
          const vh = window.innerHeight || document.documentElement.clientHeight || 0;
          if (vh < 80) return;
          const maxOver = Math.max(80, h + 32);
          const targets = new Set();
          const all = document.body.getElementsByTagName('*');
          const limit = Math.min(all.length, 3000);
          for (let i = 0; i < limit; i++) {
            const el = all[i];
            if (!el || el === host || (host && host.contains(el))) continue;
            let cs = null;
            try { cs = getComputedStyle(el); } catch (_) { continue; }
            if (!cs || cs.position === 'fixed' || cs.position === 'absolute') continue;
            const r = el.getBoundingClientRect();
            if (fitSet.has(el)) {
              if (r.top >= h - 4 && r.height > 40) targets.add(el);
              continue;
            }
            const over = r.bottom - vh;
            if (over > 2 && over <= maxOver && r.top >= h - 4 && r.height > 60) {
              if (isInsideScroller(el)) continue;
              targets.add(el);
            }
          }
          const br = document.body.getBoundingClientRect();
          if (br.top >= h - 4 && (fitSet.has(document.body) || (br.bottom - vh > 2 && br.bottom - vh <= maxOver))) {
            targets.add(document.body);
          }
          if (targets.size > 0) {
            applyingFit = true;
            for (const el of targets) {
              try {
                const r = el.getBoundingClientRect();
                const topPx = Math.max(0, Math.round(r.top));
                if (r.top < h - 6 || topPx > vh - 60) continue;
                const expr = `calc(100vh - ${topPx}px)`;
                fitSet.add(el);
                st(el, { 'height': expr, 'min-height': expr, 'max-height': expr, 'box-sizing': 'border-box' });
              } catch (_) {}
            }
            setTimeout(() => { applyingFit = false; }, 0);
          }
        } catch (_) {}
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
          fitPageHeight();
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
        titleBtns = [];
        currentState.items.forEach((it, index) => {
          const b = makeButton(null, it.label, (e) => {
            try { if (e && e.stopPropagation) e.stopPropagation(); } catch (_) {}
            if (it.enabled === false) return;
            if (activeRoot === index) closeAllMenus();
            else void openRootMenu(index);
          }, {
            'height': '26px', 'padding': '0 9px', 'border-radius': '5px',
            'font-size': '12px', 'white-space': 'nowrap', 'justify-content': 'flex-start',
          });
          b.textContent = it.label;
          b.disabled = it.enabled === false;
          if (b.disabled) st(b, { 'opacity': '0.45' });
          b.setAttribute('aria-haspopup', 'menu');
          b.setAttribute('aria-expanded', 'false');
          b.setAttribute('data-uc-menu-title', String(index));
          if (index === 0) st(b, { 'font-weight': '600' });
          b.addEventListener('mouseenter', () => {
            if (it.enabled === false) return;
            if (activeRoot !== -1 && activeRoot !== index) {
              void openRootMenu(index);
            } else if (activeRoot === -1) {
              try { b.style.setProperty('background', getHoverBg(), 'important'); } catch (_) {}
            }
          });
          b.addEventListener('mouseleave', () => { syncTitleHighlight(); });
          menuStrip.appendChild(b);
          titleBtns.push(b);
        });
        syncTitleHighlight();
      }

      function syncTitleHighlight() {
        const hover = getHoverBg();
        titleBtns.forEach((b, i) => {
          if (!b || !b.style) return;
          const open = i === activeRoot;
          b.setAttribute('aria-expanded', open ? 'true' : 'false');
          b.style.setProperty('background', open ? hover : 'transparent', 'important');
        });
        if (menuBtn && menuBtn.style) {
          menuBtn.style.setProperty('background', activeRoot >= 0 ? hover : 'transparent', 'important');
        }
      }

      function clearPanels() {
        if (menuLayer) {
          while (menuLayer.firstChild) menuLayer.removeChild(menuLayer.firstChild);
        }
        openLevels = [];
      }

      function closeAllMenus() {
        openSeq++;
        activeRoot = -1;
        clearPanels();
        syncTitleHighlight();
      }

      function closeLevelsFrom(levelIdx) {
        while (openLevels.length > levelIdx) {
          const lv = openLevels.pop();
          if (lv && lv.el && lv.el.parentNode) lv.el.parentNode.removeChild(lv.el);
        }
      }

      function positionPanel(el, desiredLeft, desiredTop, flipBaseLeft) {
        const vw = window.innerWidth || 1024;
        const vh = window.innerHeight || 768;
        let left = desiredLeft;
        st(el, { 'left': `${left}px`, 'top': `${desiredTop}px`, 'visibility': 'hidden' });
        const r = el.getBoundingClientRect();
        const maxLeft = Math.max(4, vw - (r.width || 230) - 6);
        if (left > maxLeft) {
          if (typeof flipBaseLeft === 'number') {
            left = Math.min(maxLeft, Math.max(4, flipBaseLeft - (r.width || 230) + 2));
          } else {
            left = maxLeft;
          }
        }
        if (left > maxLeft) left = maxLeft;
        const maxTop = Math.max(4, vh - (r.height || 200) - 6);
        let top = desiredTop > maxTop ? maxTop : desiredTop;
        if (top < 4) top = 4;
        st(el, {
          'left': `${left}px`, 'top': `${top}px`,
          'max-height': `${Math.max(80, vh - top - 8)}px`,
          'visibility': 'visible',
        });
      }

      function focusablesOf(lv) {
        return lv.rows.filter((r) => r && !r.isSep && r.item.enabled !== false);
      }

      function setFocusRow(lv, focusRow) {
        for (const r of lv.rows) {
          if (r && r.el && !r.isSep) st(r.el, { 'background': r === focusRow ? getHoverBg() : 'transparent' });
        }
      }

      function runLeafClick(path) {
        const p = path.slice();
        closeAllMenus();
        try { ipcRenderer.invoke('ohos-uc:menu-click', { path: p }).catch(() => {}); } catch (_) {}
      }

      function buildLevel(levelIdx, basePath, items, anchorEl, flipLeft) {
        closeLevelsFrom(levelIdx);
        const panel = document.createElement('div');
        panel.setAttribute('role', 'menu');
        panel.setAttribute('data-uc-menu-panel', String(levelIdx));
        st(panel, {
          'position': 'fixed', 'box-sizing': 'border-box',
          'min-width': '216px', 'max-width': '380px', 'padding': '5px',
          'margin': '0', 'border': '0', 'border-radius': '8px',
          'background': menuColors.bg, 'color': menuColors.fg,
          'box-shadow': '0 10px 30px rgba(0,0,0,0.26), 0 0 0 1px rgba(128,128,128,0.2)',
          'font-family': 'system-ui, -apple-system, sans-serif',
          'font-size': '12.5px', 'line-height': '18px', 'font-weight': '400',
          'overflow-x': 'hidden', 'overflow-y': 'auto',
          '-webkit-app-region': 'no-drag', 'cursor': 'default',
          'user-select': 'none', '-webkit-user-select': 'none',
          'z-index': String(2147482500 + levelIdx),
        });
        panel.addEventListener('mousedown', (e) => { e.stopPropagation(); });

        const lv = { el: panel, basePath: basePath.slice(), rows: [] };
        openLevels[levelIdx] = lv;

        (items || []).forEach((it) => {
          if (!it) return;
          if (it.type === 'separator') {
            const sep = document.createElement('div');
            sep.setAttribute('role', 'separator');
            st(sep, {
              'height': '1px', 'margin': '4px 6px', 'padding': '0', 'border': '0',
              'background': 'rgba(128,128,128,0.24)', 'flex-shrink': '0',
            });
            panel.appendChild(sep);
            lv.rows.push({ el: sep, isSep: true, item: it });
            return;
          }
          const row = document.createElement('div');
          row.setAttribute('role', 'menuitem');
          row.setAttribute('data-uc-menu-item', String(it.rawIndex));
          const isSub = it.type === 'submenu' || !!it.hasSub;
          st(row, {
            'display': 'flex', 'align-items': 'center', 'flex-direction': 'row',
            'padding': '5px 9px 5px 7px', 'margin': '1px 0', 'border': '0',
            'border-radius': '5px', 'box-sizing': 'border-box', 'background': 'transparent',
            'color': 'inherit', 'white-space': 'nowrap', 'cursor': 'default',
            'font-size': '12.5px', 'line-height': '18px', 'font-weight': '400',
          });
          if (it.enabled === false) st(row, { 'opacity': '0.42' });
          row.setAttribute('aria-disabled', it.enabled === false ? 'true' : 'false');
          row.setAttribute('aria-haspopup', isSub ? 'menu' : 'false');
          if (it.checked) row.setAttribute('aria-checked', 'true');

          const mark = document.createElement('span');
          st(mark, { 'width': '18px', 'flex-shrink': '0', 'text-align': 'center', 'font-size': '11px', 'color': 'inherit', 'background': 'transparent' });
          mark.textContent = it.checked ? (it.type === 'radio' ? '●' : '✓') : '';
          row.appendChild(mark);

          const lab = document.createElement('span');
          st(lab, { 'flex': '0 1 auto', 'overflow': 'hidden', 'text-overflow': 'ellipsis', 'max-width': '250px', 'color': 'inherit', 'background': 'transparent' });
          lab.textContent = it.label || '';
          row.appendChild(lab);

          if (it.accelerator) {
            const acc = document.createElement('span');
            st(acc, { 'margin-left': '26px', 'opacity': '0.58', 'font-size': '11.5px', 'flex-shrink': '0', 'color': 'inherit', 'background': 'transparent' });
            acc.textContent = it.accelerator;
            row.appendChild(acc);
          }
          if (isSub) {
            const chev = document.createElement('span');
            st(chev, { 'margin-left': '12px', 'opacity': '0.72', 'font-size': '12px', 'flex-shrink': '0', 'color': 'inherit', 'background': 'transparent' });
            chev.textContent = '›';
            row.appendChild(chev);
          }

          const path = lv.basePath.concat([it.rawIndex]);
          const entry = { el: row, item: it, path, isSub };

          row.addEventListener('mouseenter', () => {
            setFocusRow(lv, row);
            closeLevelsFrom(levelIdx + 1);
            if (it.enabled === false) return;
            if (isSub) openSubLevel(levelIdx + 1, entry);
          });
          row.addEventListener('click', (e) => {
            e.preventDefault();
            e.stopPropagation();
            if (it.enabled === false) return;
            if (isSub) {
              closeLevelsFrom(levelIdx + 1);
              openSubLevel(levelIdx + 1, entry);
            } else {
              runLeafClick(path);
            }
          });

          panel.appendChild(row);
          lv.rows.push(entry);
        });

        if (!panel.firstChild) {
          const empty = document.createElement('div');
          st(empty, { 'padding': '8px 10px', 'opacity': '0.5', 'font-size': '12px' });
          empty.textContent = '—';
          panel.appendChild(empty);
        }

        menuLayer.appendChild(panel);
        const r = anchorEl ? anchorEl.getBoundingClientRect() : { left: 4, right: 40, top: 32, bottom: 32 };
        const barBottom = barEl ? barEl.getBoundingClientRect().bottom : 32;
        if (levelIdx === 0) {
          positionPanel(panel, Math.max(4, r.left), barBottom, undefined);
        } else {
          const parentPanel = openLevels[levelIdx - 1] && openLevels[levelIdx - 1].el;
          const pRect = parentPanel ? parentPanel.getBoundingClientRect() : r;
          const desiredLeft = flipLeft ? pRect.left : (r.right - 2);
          positionPanel(panel, desiredLeft, r.top - 6, flipLeft ? r.right : pRect.left);
        }
        return lv;
      }

      function openSubLevel(levelIdx, entry, flipLeft) {
        const sub = (entry.item && entry.item.sub) ? entry.item.sub : [];
        return buildLevel(levelIdx, entry.path, sub, entry.el, !!flipLeft);
      }

      async function openRootMenu(index) {
        const entry = currentState.items[index];
        if (!entry || entry.enabled === false) return;
        const seq = ++openSeq;
        activeRoot = index;
        clearPanels();
        syncTitleHighlight();
        const btn = titleBtns[index] || menuBtn;
        try {
          const res = await ipcRenderer.invoke('ohos-uc:menu-root', { index });
          if (seq !== openSeq || activeRoot !== index) return;
          if (res && res.leaf) {
            closeAllMenus();
            try { await ipcRenderer.invoke('ohos-uc:menu-click', { path: [index] }); } catch (_) {}
            return;
          }
          buildLevel(0, [index], (res && res.items) || [], btn, false);
        } catch (_) {
          if (seq === openSeq) closeAllMenus();
        }
      }

      function moveFocus(delta) {
        if (activeRoot === -1 || openLevels.length === 0) return;
        const lv = openLevels[openLevels.length - 1];
        const list = focusablesOf(lv);
        if (!list.length) return;
        const curEntry = lv.rows.find((r) => r && r.el && lvCurrentHighlighted(lv, r));
        const idx = list.findIndex((r) => r.el === (curEntry && curEntry.el));
        const next = idx < 0 ? (delta > 0 ? 0 : list.length - 1) : (idx + delta + list.length) % list.length;
        setFocusRow(lv, list[next].el);
        try { list[next].el.scrollIntoView({ block: 'nearest' }); } catch (_) {}
      }

      function lvCurrentHighlighted(lv, r) {
        try { return r.el.style.getPropertyValue('background') !== 'transparent'; } catch (_) { return false; }
      }

      function onMenuKeydown(e) {
        if (activeRoot === -1) return;
        const k = e.key;
        if (k === 'Escape') {
          e.preventDefault();
          e.stopPropagation();
          closeAllMenus();
          return;
        }
        if (k === 'ArrowDown' || k === 'ArrowUp') {
          e.preventDefault();
          e.stopPropagation();
          moveFocus(k === 'ArrowDown' ? 1 : -1);
        } else if (k === 'ArrowRight') {
          e.preventDefault();
          e.stopPropagation();
          const lv = openLevels[openLevels.length - 1];
          const list = lv ? focusablesOf(lv) : [];
          const hi = lv && lv.rows.find((r) => r && r.el && lvCurrentHighlighted(lv, r));
          const entry = list.find((r) => r.el === (hi && hi.el));
          if (lv === openLevels[0] || !entry) {
            const n = currentState.items.length;
            if (n > 1) {
              let next = activeRoot;
              for (let step = 1; step <= n; step++) {
                const cand = (activeRoot + step) % n;
                if (currentState.items[cand] && currentState.items[cand].enabled !== false) { next = cand; break; }
              }
              void openRootMenu(next);
            }
          } else if (entry.isSub) {
            const child = openSubLevel(openLevels.length, entry, false);
            const fl = focusablesOf(child);
            if (fl.length) setFocusRow(child, fl[0].el);
          } else {
            const n = currentState.items.length;
            if (n > 1) void openRootMenu((activeRoot + 1) % n);
          }
        } else if (k === 'ArrowLeft') {
          e.preventDefault();
          e.stopPropagation();
          if (openLevels.length > 1) {
            closeLevelsFrom(openLevels.length - 1);
          } else {
            const n = currentState.items.length;
            if (n > 1) void openRootMenu((activeRoot + n - 1) % n);
          }
        } else if (k === 'Enter') {
          const lv = openLevels[openLevels.length - 1];
          if (!lv) return;
          const hi = lv.rows.find((r) => r && r.el && !r.isSep && lvCurrentHighlighted(lv, r));
          if (hi && hi.item.enabled !== false) {
            e.preventDefault();
            e.stopPropagation();
            if (hi.isSub) openSubLevel(openLevels.length, hi, false);
            else runLeafClick(hi.path);
          }
        }
      }

      let colorCtx = null;
      function canvasColor(s) {
        try {
          if (!colorCtx) {
            const c = document.createElement('canvas');
            if (!c || typeof c.getContext !== 'function') return null;
            c.width = 1;
            c.height = 1;
            colorCtx = c.getContext('2d', { willReadFrequently: true });
          }
          if (!colorCtx) return null;
          colorCtx.clearRect(0, 0, 1, 1);
          colorCtx.fillStyle = 'rgba(0, 0, 0, 0)';
          colorCtx.fillStyle = s;
          colorCtx.fillRect(0, 0, 1, 1);
          const d = colorCtx.getImageData(0, 0, 1, 1).data;
          if (!d || d.length < 4) return null;
          return [d[0], d[1], d[2], d[3] / 255];
        } catch (_) { return null; }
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
        return canvasColor(s);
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
          const candidates = [];
          const counts = new Map();
          const width = innerWidth || 1200;
          const points = [0.08, 0.2, 0.4, 0.65, 0.85].map(f => Math.max(12, Math.min(width - 12, Math.floor(width * f))));
          for (const px of points) {
            if (px < 0 || width < 50) continue;
            const stack = document.elementsFromPoint(px, (currentState.barHeight || 32) + 6) || [];
            for (const el of stack) {
              if (!el || el === host || el === document.documentElement || (host && host.contains && host.contains(el))) continue;
              let c = null;
              try { c = parseColor(getComputedStyle(el).backgroundColor); } catch (_) {}
              if (c && c[3] > 0.85) {
                const rgb = [Math.round(c[0]), Math.round(c[1]), Math.round(c[2])];
                const key = rgb.join(',');
                const prev = counts.get(key) || 0;
                counts.set(key, prev + 1);
                candidates.push({ rgb, score: prev + 1 });
                break;
              }
            }
          }
          let bestCount = 0, bestRgb = null;
          for (const cand of candidates) {
            if (cand.score > bestCount) { bestCount = cand.score; bestRgb = cand.rgb; }
          }
          if (bestRgb) bg = bestRgb;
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
          const dark = relLum(bg) < 0.35;
          st(barEl, {
            'background': `rgb(${bg[0]}, ${bg[1]}, ${bg[2]})`,
            'color': `rgb(${fr}, ${fgG}, ${fb})`,
            'box-shadow': `0 1px 0 rgba(${fr}, ${fgG}, ${fb}, 0.14)`,
          });
          barEl.dataset.hoverBg = `rgba(${fr}, ${fgG}, ${fb}, ${dark ? '0.15' : '0.11'})`;
          menuColors.bg = dark
            ? `rgb(${Math.min(255, Math.round(bg[0] * 1.06 + 10))}, ${Math.min(255, Math.round(bg[1] * 1.06 + 10))}, ${Math.min(255, Math.round(bg[2] * 1.06 + 10))})`
            : (relLum(bg) > 0.92 ? `rgb(${bg[0]}, ${bg[1]}, ${bg[2]})` : '#ffffff');
          menuColors.fg = `rgb(${fr}, ${fgG}, ${fb})`;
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
        document.addEventListener('mousedown', (e) => {
          if (activeRoot === -1) return;
          const p = e && typeof e.composedPath === 'function' ? e.composedPath() : [];
          const inMenu = menuLayer && p.includes(menuLayer);
          const onTitle = titleBtns.some((b) => b && p.includes(b)) || (menuBtn && p.includes(menuBtn));
          if (!inMenu && !onTitle) closeAllMenus();
        }, true);
        window.addEventListener('blur', () => { if (activeRoot !== -1) closeAllMenus(); });
        window.addEventListener('resize', () => {
          if (activeRoot !== -1) closeAllMenus();
          ensureMounted();
          scheduleColors();
        });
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
            fitPageHeight();
            scheduleColors();
          } catch (_) {}
        }, 1000);
        try {
          const fitMo = new MutationObserver(() => {
            try {
              if (applyingFit) return;
              if (fitObsTimer) clearTimeout(fitObsTimer);
              fitObsTimer = setTimeout(() => {
                try { if (!applyingFit) fitPageHeight(); } catch (_) {}
              }, 60);
            } catch (_) {}
          });
          if (document.body) fitMo.observe(document.body, { attributes: true, subtree: true, attributeFilter: ['style', 'class'] });
        } catch (_) {}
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
        window.addEventListener('keydown', onMenuKeydown, true);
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
