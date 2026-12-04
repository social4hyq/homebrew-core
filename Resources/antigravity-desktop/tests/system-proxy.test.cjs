'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const { readSystemProxy, proxyEnvironment } = require(process.env.ANTIGRAVITY_TEST_PROXY || './system-proxy.cjs');

test('waits for ArkTS and supplies the system proxy to the language server', async () => {
  let calls = 0;
  const settings = { host: '::1', port: 7890, exclusionList: ['example.test'] };
  const proxy = await readSystemProxy({
    async callArkTSFunction(name) {
      assert.equal(name, 'EtsBridge.ReadAntigravityProxy');
      return { value: ++calls === 1 ? '' : JSON.stringify(settings) };
    },
  });
  const env = proxyEnvironment(proxy);
  assert.equal(env.HTTPS_PROXY, 'http://[::1]:7890');
  assert.equal(env.https_proxy, env.HTTPS_PROXY);
  assert.equal(env.NO_PROXY, 'localhost,127.0.0.1,::1,example.test');
});

test('preserves a disabled proxy and rejects an invalid address', () => {
  assert.deepEqual(proxyEnvironment({ host: 'proxy.test', port: 7890, exclusionList: ['*'] }), {});
  assert.deepEqual(proxyEnvironment('file:///proxy'), {});
  assert.equal(proxyEnvironment('http://proxy.test:7890').HTTPS_PROXY, 'http://proxy.test:7890');
});
