'use strict';

// claude.ai offers its official desktop sign-in flow when the login document
// advertises the desktop client platform: the page calls
// Auth.doAuthInBrowser(), the system browser completes Google, and the browser
// returns through the claude:// deep link. The vendor main process already
// handles that callback; OpenHarmony routes claude:// links to this ability.
//
// Two request details select the desktop document. The user agent must carry
// the vendor version (not the Electron version), and the document request must
// advertise `anthropic-client-platform: desktop_app`.
//
//   Claude/18.35363.2 ... Electron/40.0.1 ...
//
// This module owns the request header, and recovers if another listener wins
// the registration race, because Electron keeps only one
// onBeforeSendHeaders listener per session.

let installed = false;
let headerInstalled = false;
let reloadAttempts = 0;

function parseUrl(raw) {
  if (typeof raw !== 'string' || raw.length === 0) return null;
  try {
    return new URL(raw);
  } catch {
    return null;
  }
}

function isLoginDocumentUrl(raw) {
  const url = parseUrl(raw);
  if (url === null || url.protocol !== 'https:' || url.hostname !== 'claude.ai') return false;
  return url.pathname === '/login' || url.pathname === '/login/';
}

// The vendor cancels speculative main-frame requests so a prefetch cannot
// consume a sign-in link. Replicate that behaviour while adding the desktop
// platform header, because only one listener can be installed.
function installLoginDocumentHeader(ses, { replace = false } = {}) {
  if (!ses || (headerInstalled && !replace)) return;
  try {
    ses.webRequest.onBeforeSendHeaders((details, callback) => {
      const headers = { ...(details.requestHeaders || {}) };
      if (details.resourceType === 'mainFrame' &&
          Object.keys(headers).some(name => name.toLowerCase() === 'sec-purpose')) {
        callback({ cancel: true });
        return;
      }
      if (details.resourceType === 'mainFrame' && isLoginDocumentUrl(details.url)) {
        headers['anthropic-client-platform'] = 'desktop_app';
      }
      callback({ requestHeaders: headers });
    }, { urls: ['http://*/*', 'https://*/*'], types: ['mainFrame'] });
    headerInstalled = true;
  } catch {}
}

function mainContents(registry) {
  if (!registry || typeof registry.getAllWebContents !== 'function') return null;
  for (const contents of registry.getAllWebContents()) {
    if (!contents || contents.isDestroyed()) continue;
    const url = contents.getURL();
    if (/^https:\/\/(?:claude\.ai|claude\.com)\//.test(url) &&
        !url.includes('/login/popup-google-auth') &&
        !url.includes('/login/app-google-auth')) {
      return contents;
    }
  }
  return null;
}

function ensureDesktopDocument(contents, ses) {
  if (!contents || contents.isDestroyed() || !isLoginDocumentUrl(contents.getURL())) return;
  contents.executeJavaScript('document.head?.dataset?.ionSigninDocument || ""')
    .then((documentKind) => {
      if (contents.isDestroyed()) return;
      if (documentKind === 'desktop') {
        reloadAttempts = 0;
        return;
      }
      if (reloadAttempts >= 2) return;
      reloadAttempts += 1;
      installLoginDocumentHeader(ses, { replace: true });
      contents.reload();
    })
    .catch(() => {});
}

function installDesktopSignin({ app, session, webContents: registry } = {}) {
  if (installed) return;
  installed = true;

  const electron = require('electron');
  const application = app || electron.app;
  const sessionModule = session || electron.session;
  const contentsModule = registry || electron.webContents;
  const ready = application && typeof application.whenReady === 'function'
    ? application.whenReady()
    : Promise.resolve();

  void ready.then(() => {
    const ses = sessionModule.defaultSession;
    installLoginDocumentHeader(ses);
    // The vendor registers its listener during the same ready tick.
    setTimeout(() => installLoginDocumentHeader(ses, { replace: true }), 1500);

    if (application && typeof application.on === 'function') {
      application.on('web-contents-created', (_event, contents) => {
        contents.on('did-finish-load', () => ensureDesktopDocument(contents, ses));
      });
    }
    const existing = mainContents(contentsModule);
    if (existing !== null) {
      existing.on('did-finish-load', () => ensureDesktopDocument(existing, ses));
      ensureDesktopDocument(existing, ses);
    }
  });
}

function __resetForTests() {
  installed = false;
  headerInstalled = false;
  reloadAttempts = 0;
}

module.exports = {
  installDesktopSignin,
  installLoginDocumentHeader,
  isLoginDocumentUrl,
  mainContents,
  __resetForTests,
};
