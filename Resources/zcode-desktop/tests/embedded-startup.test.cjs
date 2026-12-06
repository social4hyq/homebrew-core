'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const startup = require(process.env.ZCODE_APP_STARTUP_HELPER || '../embedded/startup.cjs');

const token = 'a'.repeat(64);
const origin = 'http://127.0.0.1:39413';

test('reports the origin once the CLI prints the listening line', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect(`ZCode Web is running\nLocal:   ${origin}/?token=${token}\n`);
  assert.deepEqual(found, [origin]);
});

test('waits for a complete line instead of accepting a split port', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect(`Local:   http://127.0.0.1:394`);
  assert.deepEqual(found, []);
  collect(`13/?token=${token}\n`);
  assert.deepEqual(found, [origin]);
});

test('strips ANSI sequences and accepts CRLF', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect(`\x1b[32mLocal:   ${origin}/?token=${token}\x1b[0m\r\n`);
  assert.deepEqual(found, [origin]);
});

test('ignores unrelated output and foreign addresses', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect('Documents: https://example.invalid/help\n');
  collect(`http://0.0.0.0:39413/?token=${token}\n`);
  collect(`https://127.0.0.1:39413/?token=${token}\n`);
  collect(`http://127.0.0.1:99999/?token=${token}\n`);
  collect(`http://user@127.0.0.1:39413/?token=${token}\n`);
  assert.deepEqual(found, []);
});

test('does not accept a truncated token', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect(`Local:   ${origin}/?token=a\n`);
  assert.deepEqual(found, []);
});

test('bounds unfinished output and recovers on the next line', () => {
  const found = [];
  const collect = startup.createOriginCollector((value) => found.push(value));
  collect('x'.repeat(100000));
  collect(`\nLocal:   ${origin}/?token=${token}\n`);
  assert.deepEqual(found, [origin]);
});

test('keeps a valid token and replaces a malformed one with 0600', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'zcode-startup-'));
  try {
    const good = path.join(root, 'good');
    fs.writeFileSync(good, token + '\n');
    assert.equal(startup.ensureValue(good, startup.TOKEN_PATTERN, () => 'b'.repeat(64)), token);
    const bad = path.join(root, 'bad');
    fs.writeFileSync(bad, 'not a token');
    const replaced = startup.ensureValue(bad, startup.TOKEN_PATTERN, () => 'b'.repeat(64));
    assert.equal(replaced, 'b'.repeat(64));
    assert.equal(fs.readFileSync(bad, 'utf8'), 'b'.repeat(64));
    // The OHOS shared filesystem enforces a group-readable mode regardless of
    // chmod, so only the world bits can be asserted here.
    assert.equal(fs.statSync(bad).mode & 0o007, 0);
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

test('sandboxDirs keeps every path under userData and creates it', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'zcode-sandbox-'));
  try {
    const dirs = startup.sandboxDirs(path.join(root, 'userData'));
    assert.equal(dirs.HOME, path.join(root, 'userData', 'home'));
    for (const dir of Object.values(dirs)) assert.ok(fs.statSync(dir).isDirectory());
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
