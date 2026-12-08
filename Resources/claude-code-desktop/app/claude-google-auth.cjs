'use strict';

// The claude.ai sign-in page opens Google Identity Services in a popup with
// `window.opener`. The official desktop shell routes that popup to the system
// browser, where it cannot post its result back; this bridge keeps the popup
// in the app and lets the default-session safety gate admit its Google
// navigation. Only a popup opened by a claude.ai page for accounts.google.com
// is affected.

const GOOGLE_AUTH_HOSTS = new Set(['accounts.google.com', 'accounts.youtube.com']);
const CLAUDE_HOSTS = new Set(['claude.ai', 'claude.com']);
const GOOGLE_AUTH_PATHS = ['/o/oauth2/v2/auth', '/gsi/'];

let pendingPopups = 0;
let pendingAuthUrls = new Set();
let pendingOpenerIds = [];
let popupIds = new Set();
let sessionPatched = false;
let electronWebContents = null;
let cleanupDelayMs = 4000;

// Google's GIS transform page posts its auth result to window.opener. In an
// Electron popup that reference can be torn down by COOP before the transform
// page runs, so the result is silently lost. Touching the opener from a probe
// installed at document start keeps the relationship alive.
const OPENER_PROBE = `(() => {
  try {
    if (window.opener) window.opener.postMessage('__hybrora_gis_opener_probe__', '*');
  } catch {}
  try {
    window.addEventListener('DOMContentLoaded', () => {
      try {
        if (window.opener) window.opener.postMessage('__hybrora_gis_opener_probe__', '*');
      } catch {}
    }, { once: true });
  } catch {}
})();`;

function installOpenerProbe(webContents) {
  try {
    const debugger_ = webContents.debugger;
    if (!debugger_ || debugger_.isAttached()) return;
    debugger_.attach('1.3');
    debugger_.sendCommand('Page.enable')
      .then(() => debugger_.sendCommand('Page.addScriptToEvaluateOnNewDocument', { source: OPENER_PROBE }))
      .catch(() => {});
  } catch {}
}

function removeOpenerProbe(webContents) {
  try {
    const debugger_ = webContents.debugger;
    if (debugger_ && debugger_.isAttached()) debugger_.detach();
  } catch {}
}

function parseUrl(raw) {
  try {
    return new URL(raw);
  } catch {
    return null;
  }
}

function isGoogleAuthUrl(raw) {
  const url = parseUrl(raw);
  return url !== null &&
    url.protocol === 'https:' &&
    GOOGLE_AUTH_HOSTS.has(url.hostname) &&
    GOOGLE_AUTH_PATHS.some(prefix => url.pathname.startsWith(prefix));
}

function isAllowedPopupUrl(raw) {
  const url = parseUrl(raw);
  if (url === null || url.protocol !== 'https:') return false;
  if (GOOGLE_AUTH_HOSTS.has(url.hostname)) return true;
  if (CLAUDE_HOSTS.has(url.hostname)) return true;
  return url.hostname.endsWith('.claude.ai') || url.hostname.endsWith('.claude.com');
}

function allowedPopupRequest(details) {
  if (details.resourceType !== 'mainFrame') return false;
  if (popupIds.has(details.webContentsId) && isAllowedPopupUrl(details.url)) return true;
  // BrowserWindow creation and the popup's first request can race: the request
  // may be gated before browser-window-created marks the new webContents. Adopt
  // the request by the exact URL the claude.ai window.open asked for.
  if (pendingAuthUrls.has(details.url) && isGoogleAuthUrl(details.url)) {
    pendingAuthUrls.delete(details.url);
    if (details.webContentsId !== undefined) popupIds.add(details.webContentsId);
    return true;
  }
  return false;
}

function wrapOpenHandler(contents, handler) {
  if (typeof handler !== 'function' || handler.__hybroraGoogleAuthWrapped) return handler;
  const wrapped = (details) => {
    if (!isGoogleAuthUrl(details.url)) return handler(details);
    const opener = typeof contents.getURL === 'function' ? contents.getURL() : '';
    if (!/^https:\/\/(?:claude\.ai|claude\.com)(?:\/|$)/.test(opener)) return handler(details);
    pendingPopups += 1;
    pendingAuthUrls.add(details.url);
    if (typeof contents.id === 'number') pendingOpenerIds.push(contents.id);
    return {
      action: 'allow',
      overrideBrowserWindowOptions: {
        width: 590,
        height: 830,
        show: true,
        autoHideMenuBar: true,
        backgroundColor: '#ffffff',
        webPreferences: {
          sandbox: true,
          contextIsolation: true,
          nodeIntegration: false,
        },
      },
    };
  };
  wrapped.__hybroraGoogleAuthWrapped = true;
  return wrapped;
}

function patchWindowOpenPrototype(proto) {
  if (!proto || typeof proto.setWindowOpenHandler !== 'function' || proto.__hybroraGoogleAuthPatched) return;
  const original = proto.setWindowOpenHandler;
  proto.setWindowOpenHandler = function setWindowOpenHandler(handler) {
    return original.call(this, wrapOpenHandler(this, handler));
  };
  Object.defineProperty(proto, '__hybroraGoogleAuthPatched', { value: true });
}

function wrapExistingWindowOpenHandlers(webContents) {
  if (!webContents || typeof webContents.getAllWebContents !== 'function') return;
  for (const contents of webContents.getAllWebContents()) {
    if (contents.isDestroyed?.()) continue;
    const handler = contents._windowOpenHandler;
    if (typeof handler === 'function') {
      contents._windowOpenHandler = wrapOpenHandler(contents, handler);
    }
  }
}

function patchSessionRequests(session) {
  if (sessionPatched) return;
  let proto;
  try {
    proto = Object.getPrototypeOf(session.defaultSession);
  } catch {
    return;
  }
  const descriptor = Object.getOwnPropertyDescriptor(proto, 'webRequest');
  if (!descriptor || typeof descriptor.get !== 'function') return;
  Object.defineProperty(proto, 'webRequest', {
    configurable: true,
    enumerable: descriptor.enumerable,
    get() {
      const request = descriptor.get.call(this);
      if (!request.__hybroraGoogleAuthPatched) {
        const register = request.onBeforeRequest;
        request.onBeforeRequest = function onBeforeRequest(listener, filter) {
          const wrapped = (details, callback) => {
            if (allowedPopupRequest(details)) return callback({});
            return listener(details, callback);
          };
          return register.call(request, wrapped, filter);
        };
        Object.defineProperty(request, '__hybroraGoogleAuthPatched', { value: true });
      }
      return request;
    },
  });
  sessionPatched = true;
}

function markPopup(win) {
  if (!win || !win.webContents || win.__hybroraGooglePopup) return;
  const openerId = pendingOpenerIds.shift();
  win.__hybroraGooglePopup = true;
  const id = win.webContents.id;
  popupIds.add(id);
  win.webContents.setUserAgent(
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) ' +
    'AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36',
  );
  installOpenerProbe(win.webContents);
  // The vendor's global browser-window-created handler opens unknown windows in
  // the system browser and closes them on navigation. Remove those listeners
  // for this popup, then install a narrow navigation allowlist.
  win.webContents.removeAllListeners('will-navigate');
  win.webContents.removeAllListeners('will-redirect');
  const guard = (event, url) => {
    if (!isAllowedPopupUrl(url)) event.preventDefault();
  };
  win.webContents.on('will-navigate', guard);
  win.webContents.on('will-redirect', guard);
  win.webContents.on('will-attach-webview', (event) => event.preventDefault());
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  win.webContents.setZoomFactor?.(1);

  // The vendor's did-create-window handler closes popups on their first
  // did-navigate. It runs after browser-window-created, so remove that listener
  // on the next tick, before the popup's first navigation commits.
  setImmediate(() => {
    for (const listener of win.webContents.listeners('did-navigate')) {
      const source = listener.toString();
      if (source.includes('about:blank') && source.includes('destroy')) {
        win.webContents.removeListener('did-navigate', listener);
      }
    }
  });

  win.once('closed', () => {
    popupIds.delete(id);
    removeOpenerProbe(win.webContents);
    void cleanupStaleLogin(openerId);
  });
}

async function cleanupStaleLogin(openerId) {
  if (openerId === undefined) return;
  await new Promise(resolve => setTimeout(resolve, cleanupDelayMs));
  const opener = electronWebContents && typeof electronWebContents.fromId === 'function'
    ? electronWebContents.fromId(openerId)
    : null;
  if (!opener || opener.isDestroyed()) return;
  if (!/^https:\/\/claude\.ai\/login(?:\?|$)/.test(opener.getURL())) return;
  try {
    const cookies = await opener.session.cookies.get({ url: 'https://claude.ai', name: 'sessionKeyLC' });
    if (Array.isArray(cookies) && cookies.length > 0) return;
    await opener.executeJavaScript('(() => { try { sessionStorage.clear(); } catch {} })()');
  } catch {}
}

function installBeforeVendorLoad({ app, session, webContents }) {
  electronWebContents = webContents || null;
  if (app && typeof app.on === 'function') {
    app.on('web-contents-created', (_event, contents) => {
      patchWindowOpenPrototype(Object.getPrototypeOf(contents));
      const handler = contents._windowOpenHandler;
      if (typeof handler === 'function') {
        contents._windowOpenHandler = wrapOpenHandler(contents, handler);
      }
    });
  }
  if (webContents && typeof webContents.getAllWebContents === 'function') {
    for (const contents of webContents.getAllWebContents()) {
      patchWindowOpenPrototype(Object.getPrototypeOf(contents));
    }
  }
  // Register before the vendor's own app-ready callback so the session gate is
  // wrapped before the vendor installs it.
  void app.whenReady().then(() => patchSessionRequests(session));
}

function installAfterVendorLoad({ app, webContents }) {
  // Register after the vendor has registered its browser-window-created
  // listener. The handler runs after the vendor's, so it can remove the
  // vendor's will-navigate/will-redirect hooks from an allowed popup.
  void app.whenReady().then(() => {
    if (webContents && typeof webContents.getAllWebContents === 'function') {
      for (const contents of webContents.getAllWebContents()) {
        patchWindowOpenPrototype(Object.getPrototypeOf(contents));
      }
    }
    wrapExistingWindowOpenHandlers(webContents);
    app.on('browser-window-created', (_event, win) => {
      if (pendingPopups <= 0) return;
      pendingPopups -= 1;
      markPopup(win);
    });
  });
}

function __resetForTests() {
  pendingPopups = 0;
  pendingAuthUrls = new Set();
  pendingOpenerIds = [];
  popupIds = new Set();
  sessionPatched = false;
  cleanupDelayMs = 4000;
}

module.exports = {
  installBeforeVendorLoad,
  installAfterVendorLoad,
  wrapOpenHandler,
  patchWindowOpenPrototype,
  markPopup,
  allowedPopupRequest,
  isGoogleAuthUrl,
  isAllowedPopupUrl,
  cleanupStaleLogin,
  installOpenerProbe,
  removeOpenerProbe,
  __resetForTests,
  __setCleanupDelayForTests: ms => { cleanupDelayMs = ms; },
};
