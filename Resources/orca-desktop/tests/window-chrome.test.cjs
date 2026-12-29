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
  assert.ok(!css.includes('-webkit-app-region'));
});

test('web client URL protocol keeps upstream drag regions without body fallback', () => {
  const css = chrome.chromeCss('http:');
  assert.equal(css, chrome.baseCss());
  assert.ok(!css.includes('-webkit-app-region'));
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
