'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { test } = require('node:test');

const local = path.join(__dirname, 'claude-desktop-signin.cjs');
const signin = require(fs.existsSync(local) ? './claude-desktop-signin.cjs' : '../app/claude-desktop-signin.cjs');

test('recognizes the sign-in document only', () => {
  assert.equal(signin.isLoginDocumentUrl('https://claude.ai/login'), true);
  assert.equal(signin.isLoginDocumentUrl('https://claude.ai/login?from=logout'), true);
  assert.equal(signin.isLoginDocumentUrl('https://claude.ai/login/'), true);
  assert.equal(signin.isLoginDocumentUrl('https://claude.ai/login/popup-google-auth'), false);
  assert.equal(signin.isLoginDocumentUrl('https://claude.ai/new'), false);
  assert.equal(signin.isLoginDocumentUrl('https://claude.com/login'), false);
  assert.equal(signin.isLoginDocumentUrl('not a url'), false);
});

test('marks only the sign-in document with the desktop client platform', () => {
  signin.__resetForTests();
  let listener = null;
  const session = {
    webRequest: {
      onBeforeSendHeaders(registered) {
        listener = registered;
      },
    },
  };
  signin.installLoginDocumentHeader(session);
  assert.equal(typeof listener, 'function');

  let login = null;
  listener(
    { resourceType: 'mainFrame', url: 'https://claude.ai/login?from=logout', requestHeaders: {} },
    result => { login = result; },
  );
  assert.equal(login.requestHeaders['anthropic-client-platform'], 'desktop_app');

  let other = null;
  listener(
    { resourceType: 'mainFrame', url: 'https://claude.ai/new', requestHeaders: {} },
    result => { other = result; },
  );
  assert.deepEqual(other, { requestHeaders: {} });

  let prefetch = null;
  listener(
    { resourceType: 'mainFrame', url: 'https://claude.ai/login', requestHeaders: { 'Sec-Purpose': 'prefetch' } },
    result => { prefetch = result; },
  );
  assert.deepEqual(prefetch, { cancel: true });
});

test('finds the claude.ai contents without selecting an auth popup', () => {
  const contents = [
    { isDestroyed: () => false, getURL: () => 'https://claude.ai/login/popup-google-auth?code=x' },
    { isDestroyed: () => false, getURL: () => 'https://claude.ai/login' },
  ];
  assert.equal(signin.mainContents({ getAllWebContents: () => contents }), contents[1]);
  assert.equal(signin.mainContents({ getAllWebContents: () => [] }), null);
});
