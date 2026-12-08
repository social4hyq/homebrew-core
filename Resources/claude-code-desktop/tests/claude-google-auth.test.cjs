'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');

const fs = require('node:fs');
const path = require('node:path');
const local = path.join(__dirname, 'claude-google-auth.cjs');
const google = require(fs.existsSync(local) ? './claude-google-auth.cjs' : '../app/claude-google-auth.cjs');

const AUTH_URL =
  'https://accounts.google.com/o/oauth2/v2/auth?gsiwebsdk=gis_attributes&' +
  'redirect_uri=gis_transform&origin=https%3A%2F%2Fclaude.ai';

function fakeWebContents(id = 1) {
  const listeners = new Map();
  return {
    id,
    userAgent: null,
    openHandler: null,
    removed: [],
    on(event, listener) {
      (listeners.get(event) ?? listeners.set(event, []).get(event)).push(listener);
    },
    removeAllListeners(event) {
      this.removed.push(event);
      listeners.delete(event);
    },
    removeListener(event, listener) {
      const current = listeners.get(event) ?? [];
      const index = current.indexOf(listener);
      if (index !== -1) current.splice(index, 1);
    },
    listeners(event) {
      return [...(listeners.get(event) ?? [])];
    },
    setUserAgent(value) {
      this.userAgent = value;
    },
    setWindowOpenHandler(handler) {
      this.openHandler = handler;
    },
    setZoomFactor() {},
    emit(event, ...args) {
      for (const listener of listeners.get(event) ?? []) listener(...args);
    },
  };
}

function fakeWindow(id = 1) {
  const webContents = fakeWebContents(id);
  let closed = null;
  return {
    webContents,
    once(event, listener) {
      if (event === 'closed') closed = listener;
    },
    close() {
      closed?.();
    },
  };
}

function fakeWebContentsClass() {
  function WebContents() {}
  WebContents.prototype.setWindowOpenHandler = function setWindowOpenHandler(handler) {
    this.handler = handler;
  };
  return WebContents;
}

test('recognizes only Google sign-in popups and Claude continuation pages', () => {
  assert.equal(google.isGoogleAuthUrl(AUTH_URL), true);
  assert.equal(google.isGoogleAuthUrl('https://example.com/'), false);
  assert.equal(google.isGoogleAuthUrl('http://accounts.google.com/'), false);
  assert.equal(google.isAllowedPopupUrl(AUTH_URL), true);
  assert.equal(google.isAllowedPopupUrl('https://claude.ai/login/popup-google-auth'), true);
  assert.equal(google.isAllowedPopupUrl('file:///etc/passwd'), false);
  assert.equal(google.isAllowedPopupUrl('https://evil.example/'), false);
});

test('keeps a Google popup from a Claude page in the app', async () => {
  google.__resetForTests();
  const WebContents = fakeWebContentsClass();
  google.patchWindowOpenPrototype(WebContents.prototype);
  const wc = new WebContents();
  wc.getURL = () => 'https://claude.ai/login';
  let denied = 0;
  wc.setWindowOpenHandler(() => {
    denied += 1;
    return { action: 'deny' };
  });
  const allowed = wc.handler({ url: AUTH_URL });
  assert.equal(allowed.action, 'allow');
  assert.equal(allowed.overrideBrowserWindowOptions.webPreferences.sandbox, true);
  assert.equal(denied, 0);
  assert.deepEqual(wc.handler({ url: 'https://accounts.google.com/' }), { action: 'deny' });
  assert.equal(denied, 1);
  // A non-Claude opener must continue to use the vendor's decision.
  const other = new WebContents();
  other.getURL = () => 'https://example.com/';
  other.setWindowOpenHandler(() => ({ action: 'deny' }));
  assert.deepEqual(other.handler({ url: AUTH_URL }), { action: 'deny' });
});

test('marks the popup, narrows navigation, and removes the vendor close hook', async () => {
  google.__resetForTests();
  const win = fakeWindow(7);
  const vendorDestroy = (window, url) => {
    if (url !== 'about:blank') window.destroy();
  };
  const harmless = () => {};
  win.webContents.on('did-navigate', vendorDestroy);
  win.webContents.on('did-navigate', harmless);

  google.markPopup(win);
  assert.match(win.webContents.userAgent, /Chrome\/144\.0\.0\.0 Safari\/537\.36$/);
  assert.deepEqual(win.webContents.removed, ['will-navigate', 'will-redirect']);
  assert.equal(win.webContents.listeners('will-navigate').length, 1);
  assert.equal(win.webContents.listeners('will-redirect').length, 1);
  assert.equal(win.webContents.openHandler({ url: 'https://example.com/' }).action, 'deny');

  assert.equal(
    google.allowedPopupRequest({ resourceType: 'mainFrame', webContentsId: 7, url: AUTH_URL }),
    true,
  );
  assert.equal(
    google.allowedPopupRequest({ resourceType: 'subFrame', webContentsId: 7, url: AUTH_URL }),
    false,
  );
  assert.equal(
    google.allowedPopupRequest({ resourceType: 'mainFrame', webContentsId: 8, url: AUTH_URL }),
    false,
  );
  assert.equal(
    google.allowedPopupRequest({ resourceType: 'mainFrame', webContentsId: 7, url: 'https://evil.example/' }),
    false,
  );

  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(win.webContents.listeners('did-navigate'), [harmless]);

  win.close();
  assert.equal(
    google.allowedPopupRequest({ resourceType: 'mainFrame', webContentsId: 7, url: AUTH_URL }),
    false,
  );
});

test('wraps the default-session request gate only for the marked popup', async () => {
  google.__resetForTests();
  let installed = null;
  const request = {
    onBeforeRequest(listener) {
      installed = listener;
    },
  };
  const sessionPrototype = {};
  Object.defineProperty(sessionPrototype, 'webRequest', {
    configurable: true,
    get: () => request,
  });
  const defaultSession = Object.create(sessionPrototype);
  google.installBeforeVendorLoad({
    app: { whenReady: () => Promise.resolve() },
    session: { defaultSession },
    webContents: { getAllWebContents: () => [] },
  });
  await Promise.resolve();

  const vendorCalls = [];
  defaultSession.webRequest.onBeforeRequest((details, callback) => {
    vendorCalls.push(details.url);
    callback({ cancel: true });
  });

  const win = fakeWindow(11);
  google.markPopup(win);

  let popupResult = null;
  installed(
    { resourceType: 'mainFrame', webContentsId: 11, url: AUTH_URL },
    result => { popupResult = result; },
  );
  assert.deepEqual(popupResult, {});
  assert.deepEqual(vendorCalls, []);

  let otherResult = null;
  installed(
    { resourceType: 'mainFrame', webContentsId: 12, url: AUTH_URL },
    result => { otherResult = result; },
  );
  assert.deepEqual(otherResult, { cancel: true });
  assert.deepEqual(vendorCalls, [AUTH_URL]);

  let subframeResult = null;
  installed(
    { resourceType: 'subFrame', webContentsId: 11, url: AUTH_URL },
    result => { subframeResult = result; },
  );
  assert.deepEqual(subframeResult, { cancel: true });
  assert.equal(vendorCalls.length, 2);
});

test('admits the popup first request even before browser-window-created marks it', async () => {
  google.__resetForTests();
  const WebContents = fakeWebContentsClass();
  google.patchWindowOpenPrototype(WebContents.prototype);
  const opener = new WebContents();
  opener.getURL = () => 'https://claude.ai/login';
  opener.setWindowOpenHandler(() => ({ action: 'deny' }));
  assert.equal(opener.handler({ url: AUTH_URL }).action, 'allow');

  let installed = null;
  const request = {
    onBeforeRequest(listener) {
      installed = listener;
    },
  };
  const sessionPrototype = {};
  Object.defineProperty(sessionPrototype, 'webRequest', { configurable: true, get: () => request });
  const defaultSession = Object.create(sessionPrototype);
  google.installBeforeVendorLoad({
    app: { whenReady: () => Promise.resolve() },
    session: { defaultSession },
    webContents: { getAllWebContents: () => [] },
  });
  await Promise.resolve();
  defaultSession.webRequest.onBeforeRequest((_details, callback) => callback({ cancel: true }));

  let first = null;
  installed({ resourceType: 'mainFrame', webContentsId: 44, url: AUTH_URL }, result => { first = result; });
  assert.deepEqual(first, {});
  let later = null;
  installed(
    { resourceType: 'mainFrame', webContentsId: 44, url: 'https://accounts.google.com/v3/signin/identifier' },
    result => { later = result; },
  );
  assert.deepEqual(later, {});
});

test('patches the window-open handler when the main webContents is created later', async () => {
  google.__resetForTests();
  const { EventEmitter } = require('node:events');
  const app = new EventEmitter();
  app.whenReady = () => Promise.resolve();
  const WebContents = fakeWebContentsClass();
  google.installBeforeVendorLoad({
    app,
    session: { defaultSession: {} },
    webContents: { getAllWebContents: () => [] },
  });
  const wc = new WebContents();
  wc.getURL = () => 'https://claude.ai/login';
  app.emit('web-contents-created', {}, wc);
  wc.setWindowOpenHandler(() => ({ action: 'deny' }));
  assert.equal(wc.handler({ url: AUTH_URL }).action, 'allow');
});

test('clears stale login state after the popup closes without a session', async () => {
  google.__resetForTests();
  google.__setCleanupDelayForTests(0);
  const cleared = [];
  const opener = {
    isDestroyed: () => false,
    getURL: () => 'https://claude.ai/login?from=logout',
    session: { cookies: { get: async () => [] } },
    executeJavaScript: async code => { cleared.push(code); },
  };
  const webContents = {
    getAllWebContents: () => [],
    fromId: id => (id === 7 ? opener : null),
  };
  google.installBeforeVendorLoad({
    app: { on() {}, whenReady: () => Promise.resolve() },
    session: { defaultSession: {} },
    webContents,
  });
  await google.cleanupStaleLogin(7);
  assert.equal(cleared.length, 1);
  assert.match(cleared[0], /sessionStorage\.clear/);

  cleared.length = 0;
  opener.session.cookies.get = async () => [{ name: 'sessionKeyLC' }];
  await google.cleanupStaleLogin(7);
  assert.equal(cleared.length, 0);

  cleared.length = 0;
  opener.session.cookies.get = async () => [];
  opener.getURL = () => 'https://claude.ai/new';
  await google.cleanupStaleLogin(7);
  assert.equal(cleared.length, 0);
});

test('installs and removes the GIS opener probe on the popup', async () => {
  google.__resetForTests();
  const calls = [];
  const wc = fakeWebContents(21);
  let attached = false;
  wc.debugger = {
    isAttached: () => attached,
    attach: version => { attached = true; calls.push(['attach', version]); },
    sendCommand: (command, params) => {
      calls.push([command, params]);
      return Promise.resolve();
    },
    detach: () => { attached = false; calls.push(['detach']); },
  };
  google.installOpenerProbe(wc);
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(calls[0], ['attach', '1.3']);
  assert.equal(calls[1][0], 'Page.enable');
  assert.equal(calls[2][0], 'Page.addScriptToEvaluateOnNewDocument');
  assert.match(calls[2][1].source, /__hybrora_gis_opener_probe__/);
  google.removeOpenerProbe(wc);
  assert.deepEqual(calls.at(-1), ['detach']);
});
