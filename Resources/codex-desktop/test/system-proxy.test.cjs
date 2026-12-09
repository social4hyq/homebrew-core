'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { EventEmitter } = require('node:events');
const { test } = require('node:test');
const { runInNewContext } = require('node:vm');

const moduleUnderTest = { exports: {} };
runInNewContext(fs.readFileSync(require.resolve('../desktop.cjs'), 'utf8'), {
  module: moduleUnderTest, URL,
  require: name => ['electron', 'original-fs', './import.cjs'].includes(name) ? {} : require(name),
});
const { proxyEnvironment } = moduleUnderTest.exports;

test('propagates the system proxy and keeps the OAuth loopback direct', () => {
  const env = proxyEnvironment(undefined, {
    host: '::1', port: 7890, exclusionList: ['example.test', 'localhost'],
  });
  assert.equal(env.HTTPS_PROXY, 'http://[::1]:7890');
  assert.equal(env.http_proxy, env.HTTPS_PROXY);
  assert.equal(env.NO_PROXY, 'localhost,127.0.0.1,::1,example.test');
  assert.equal(env.no_proxy, env.NO_PROXY);
});

test('retains the explicit proxy and handles a disabled system proxy', () => {
  const disabled = { host: 'proxy.example', port: 8080, exclusionList: ['*'] };
  assert.equal(proxyEnvironment(undefined, disabled), null);
  assert.equal(proxyEnvironment(undefined, null), null);
  assert.equal(proxyEnvironment('http://localhost:3128', disabled).HTTP_PROXY, 'http://localhost:3128');
});

test('tracks a live app-owned server from another process and ignores old runs', (t) => {
  const worktreeShare = path.join(__dirname, '../app/owl-share.cjs');
  const { hasOwnedAppServer, markOwnedAppServer } = require(fs.existsSync(worktreeShare)
    ? worktreeShare : '../compat/owl-share.cjs');
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'codex-ownership-'));
  t.after(() => fs.rmSync(directory, { recursive: true, force: true }));
  const child = Object.assign(new EventEmitter(), { pid: 42 });
  markOwnedAppServer(directory, 'current', child, fs);
  assert.equal(hasOwnedAppServer(directory, 'current', fs, pid => pid === 42), true);
  assert.equal(hasOwnedAppServer(directory, 'old', fs, () => true), false);
  assert.equal(hasOwnedAppServer(directory, 'current', fs, () => false), false);
  child.emit('exit');
  assert.equal(hasOwnedAppServer(directory, 'current', fs, () => true), false);
});
