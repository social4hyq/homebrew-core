'use strict';
const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { readFileSync } = require('node:fs');
const { test } = require('node:test');
const { runInNewContext } = require('node:vm');

test('forwards queued deep links after Claude registers its second-instance handler', async () => {
  const app = new EventEmitter();
  app.whenReady = () => Promise.resolve();
  let calls = 0, tick;
  let release;
  const systemPreferences = {
    callArkTSFunction(name, resultType) {
      assert.equal(name, 'EtsBridge.DrainClaudeLaunchUris');
      assert.equal(resultType, 'string[]');
      ++calls;
      return new Promise(resolve => { release = resolve; });
    },
  };
  const mod = { exports: {} };
  runInNewContext(readFileSync(require.resolve('./claude-launch-bridge.cjs'), 'utf8'), {
    module: mod, require: () => ({ app, systemPreferences }), process,
    setInterval(fn) { tick = fn; return { unref() {} }; },
  });
  mod.exports.startClaudeLaunchBridge();
  await Promise.resolve();
  app.on('open-url', () => assert.fail('open-url does not dispatch Linux deep links'));
  await tick();
  assert.equal(calls, 0);

  const received = [];
  app.on('second-instance', (_ev, argv) => {
    assert.equal(argv[0], process.execPath);
    received.push(...argv.slice(1));
  });
  const reading = tick();
  await tick();
  assert.equal(calls, 1);
  const uri = 'claude://login/google-auth?code=synthetic&hop_nonce=synthetic';
  release({ type: 'string[]', value: ['https://ignored.invalid/', uri] });
  await reading;
  assert.deepEqual(received, [uri]);
});
