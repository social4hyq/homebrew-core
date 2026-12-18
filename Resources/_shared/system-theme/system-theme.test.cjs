'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const { installSystemThemeBridge, parseColorMode } = require('./system-theme.cjs');

function createNativeTheme(initial = 'system') {
  let backing = initial;
  const writes = [];
  const nativeTheme = {
    get themeSource() { return backing; },
    set themeSource(value) { backing = value; writes.push(value); },
  };
  return {
    nativeTheme,
    writes,
    get backing() { return backing; },
  };
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

test('parseColorMode maps OHOS ColorMode values', () => {
  assert.equal(parseColorMode({ value: 0 }), 'dark');
  assert.equal(parseColorMode({ value: 1 }), 'light');
  assert.equal(parseColorMode({ value: -1 }), null);
  assert.equal(parseColorMode(null), null);
});

test('follows system changes while the app requests system', async () => {
  const fake = createNativeTheme();
  let mode = 1;
  const dispose = installSystemThemeBridge({
    nativeTheme: fake.nativeTheme,
    querySystemColorMode: async () => ({ value: mode }),
    intervalMs: 5,
    retryMs: 5,
    timeoutMs: 50,
  });
  await delay(20);
  assert.equal(fake.nativeTheme.themeSource, 'system');
  assert.equal(fake.backing, 'light');

  mode = 0;
  await delay(20);
  assert.equal(fake.backing, 'dark');
  assert.equal(fake.nativeTheme.themeSource, 'system');

  mode = 1;
  await delay(20);
  assert.equal(fake.backing, 'light');
  dispose();
});

test('respects explicit app theme requests and resumes system mode', async () => {
  const fake = createNativeTheme();
  let mode = 0;
  const dispose = installSystemThemeBridge({
    nativeTheme: fake.nativeTheme,
    querySystemColorMode: async () => ({ value: mode }),
    intervalMs: 5,
    retryMs: 5,
    timeoutMs: 50,
  });
  await delay(20);
  assert.equal(fake.backing, 'dark');

  fake.nativeTheme.themeSource = 'light';
  assert.equal(fake.nativeTheme.themeSource, 'light');
  assert.equal(fake.backing, 'light');

  mode = 1;
  await delay(20);
  assert.equal(fake.backing, 'light');

  mode = 0;
  await delay(20);
  assert.equal(fake.backing, 'light');
  assert.equal(fake.nativeTheme.themeSource, 'light');

  fake.nativeTheme.themeSource = 'system';
  await delay(5);
  assert.equal(fake.nativeTheme.themeSource, 'system');
  assert.equal(fake.backing, 'dark');

  fake.nativeTheme.themeSource = 'dark';
  mode = 1;
  await delay(20);
  assert.equal(fake.backing, 'dark');
  assert.equal(fake.nativeTheme.themeSource, 'dark');
  dispose();
});

test('handles bridge errors and timeouts without throwing', async () => {
  const fake = createNativeTheme();
  let calls = 0;
  const dispose = installSystemThemeBridge({
    nativeTheme: fake.nativeTheme,
    querySystemColorMode: async () => {
      calls += 1;
      if (calls === 1) throw new Error('bridge not ready');
      if (calls === 2) return new Promise(() => {});
      return { value: 0 };
    },
    intervalMs: 5,
    retryMs: 5,
    timeoutMs: 10,
  });
  await delay(60);
  assert.equal(fake.backing, 'dark');
  assert.ok(calls >= 3);
  dispose();
});
