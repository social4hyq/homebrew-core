'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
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
