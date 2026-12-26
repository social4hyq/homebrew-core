'use strict';

const assert = require('node:assert/strict');
const { execFile } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');
const { promisify } = require('node:util');

const runFile = promisify(execFile);

function requireModule() {
  return require(process.env.ANTIGRAVITY_TEST_OAUTH_OPENER || './oauth-opener.cjs');
}
const { createBrowserBridge, writeXdgOpenShim, parseHttpUrl } = requireModule();

test('parseHttpUrl only accepts bounded http(s) URLs', () => {
  assert.equal(parseHttpUrl('https://accounts.google.com/o/oauth2/auth?a=1&b=2'), 'https://accounts.google.com/o/oauth2/auth?a=1&b=2');
  assert.equal(parseHttpUrl('antigravity://oauth'), null);
  assert.equal(parseHttpUrl('file:///etc/passwd'), null);
  assert.equal(parseHttpUrl('not a url'), null);
  assert.equal(parseHttpUrl('x'.repeat(20 * 1024)), null);
});

test('bridge requires token, loopback Host and POST /open', async (t) => {
  const opened = [];
  const bridge = await createBrowserBridge(async (url) => { opened.push(url); });
  t.after(() => bridge.close());
  const body = 'https://accounts.google.com/o/oauth2/auth?x=1';

  const badToken = await fetch(`${bridge.baseUrl}/open`, {
    method: 'POST',
    headers: { Authorization: 'Bearer wrong', 'Content-Type': 'text/plain' },
    body,
  });
  assert.equal(badToken.status, 401);

  const getReq = await fetch(`${bridge.baseUrl}/open`, { method: 'GET' });
  assert.equal(getReq.status, 404);

  const badScheme = await fetch(`${bridge.baseUrl}/open`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${bridge.token}`, 'Content-Type': 'text/plain' },
    body: 'antigravity://callback',
  });
  assert.equal(badScheme.status, 400);
  assert.deepEqual(opened, []);

  const ok = await fetch(`${bridge.baseUrl}/open`, {
    method: 'POST',
    headers: { Authorization: `Bearer ${bridge.token}`, 'Content-Type': 'text/plain' },
    body,
  });
  assert.equal(ok.status, 204);
  assert.deepEqual(opened, [body]);
});

test('xdg-open shim forwards OAuth URLs with special characters through curl', async (t) => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'agy-xdg-open-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const opened = [];
  const bridge = await createBrowserBridge(async (url) => { opened.push(url); });
  t.after(() => bridge.close());
  const curl = fs.existsSync('/usr/bin/curl') ? '/usr/bin/curl' : 'curl';
  const shim = writeXdgOpenShim(fs, path.join(dir, 'bin'), bridge, curl);
  const mode = fs.statSync(shim).mode & 0o777;
  assert.equal(mode, 0o700);

  await assert.rejects(runFile(shim, []));
  await assert.rejects(runFile(shim, ['javascript:alert(1)']));

  const url = 'https://accounts.google.com/o/oauth2/auth?scope=a%2Fb&prompt=consent&state=a%2Bb';
  await runFile(shim, [url]);
  assert.deepEqual(opened, [url]);
});
