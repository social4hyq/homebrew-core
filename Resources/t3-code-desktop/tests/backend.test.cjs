'use strict';

const assert = require('node:assert/strict');
const { EventEmitter } = require('node:events');
const { PassThrough } = require('node:stream');
const path = require('node:path');
const test = require('node:test');
const {
  pairingUrlFromOutput,
  readServerState,
  probeServer,
  createBackendController,
} = require('../app/backend.cjs');

const pairedUrl = 'http://127.0.0.1:3773/pair#token=short-lived-token';
const serverOrigin = 'http://127.0.0.1:3773';

function childProcess() {
  const child = new EventEmitter();
  child.stdout = new PassThrough();
  child.stderr = new PassThrough();
  child.pid = 4242;
  child.exitCode = null;
  child.signalCode = null;
  child.killed = false;
  child.kill = () => {
    child.killed = true;
    child.exitCode = 0;
    child.emit('close', 0, 'SIGTERM');
  };
  return child;
}

function config() {
  return {
    cliPath: '/opt/homebrew/opt/t3-code-cli/bin/t3',
    home: '/home/tester',
    env: {
      PATH: '/opt/homebrew/opt/node/bin:/opt/homebrew/bin',
      T3CODE_HOME: '/home/tester/.t3',
      XDG_CONFIG_HOME: '/home/tester/.config',
    },
  };
}

function runtimeState() {
  return JSON.stringify({
    version: 1,
    pid: 4242,
    port: 3773,
    origin: serverOrigin,
    startedAt: '2026-12-02T09:56:59.351Z',
    serverVersion: '0.1.13',
  });
}

function noState() {
  return (_path, _encoding) => { throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' }); };
}

function t3Response(statusCode = 200) {
  return {
    statusCode,
    setEncoding() {},
    on(event, handler) {
      if (event === 'data') queueMicrotask(() => handler('{"serverVersion":"0.1.13","orchestrationProtocolVersion":2}'));
      if (event === 'end') queueMicrotask(() => handler());
      return this;
    },
    resume() {},
  };
}

function liveDeps(overrides = {}) {
  return {
    readFile: (_path, _encoding) => runtimeState(),
    httpGet: (_url, _options, callback) => {
      const req = new EventEmitter();
      req.destroy = () => {};
      queueMicrotask(() => callback(t3Response()));
      return req;
    },
    spawn: () => {
      const child = childProcess();
      queueMicrotask(() => {
        child.stdout.end(JSON.stringify({ pairUrl: pairedUrl, credential: 'hidden' }));
        child.exitCode = 0;
        child.emit('close', 0, null);
      });
      return child;
    },
    ...overrides,
  };
}

test('extracts only the loopback Pairing URL from t3 output', () => {
  assert.equal(pairingUrlFromOutput(`QR output\nPairing URL: ${pairedUrl}\nToken: hidden`), pairedUrl);
  assert.equal(pairingUrlFromOutput('Pairing URL: https://example.com/pair#token=nope'), null);
  assert.equal(pairingUrlFromOutput('no pairing URL present'), null);
});

test('reads only a loopback server origin from runtime state', () => {
  assert.equal(readServerState('/home/tester/.t3', () => runtimeState()).origin, serverOrigin);
  assert.equal(readServerState('/home/tester/.t3', noState()), null);
  assert.equal(readServerState('/home/tester/.t3', () => '{not json'), null);
  assert.equal(readServerState('/home/tester/.t3', () => JSON.stringify({
    origin: 'https://example.com',
  })), null);
});

test('probes the well-known environment endpoint', async () => {
  let probedUrl;
  const ok = await probeServer(serverOrigin, 100, (url, _options, callback) => {
    probedUrl = url;
    const req = new EventEmitter();
    req.destroy = () => {};
    queueMicrotask(() => callback(t3Response()));
    return req;
  });
  assert.equal(ok, true);
  assert.equal(probedUrl.pathname, '/.well-known/t3/environment');

  const unrelated = await probeServer(serverOrigin, 100, (_url, _options, callback) => {
    const req = new EventEmitter();
    req.destroy = () => {};
    queueMicrotask(() => callback({
      statusCode: 200,
      setEncoding() {},
      on(event, handler) {
        if (event === 'data') queueMicrotask(() => handler('unrelated local service'));
        if (event === 'end') queueMicrotask(() => handler());
        return this;
      },
      resume() {},
    }));
    return req;
  });
  assert.equal(unrelated, false);
});

test('reuses a live server through its persisted origin and direct pairing command', async () => {
  const calls = [];
  const deps = liveDeps({
    spawn: (_path, args, options) => {
      calls.push({ args, options });
      const child = childProcess();
      queueMicrotask(() => {
        child.stderr.end('[deprecation] harmless CLI warning');
        child.stdout.end(JSON.stringify({ pairUrl: pairedUrl }));
        child.exitCode = 0;
        child.emit('close', 0, null);
      });
      return child;
    },
  });
  const controller = createBackendController(config(), deps);

  const result = await controller.connect();

  assert.equal(result.startedByApp, false);
  assert.equal(controller.ownsRunningServer(), false);
  assert.equal(result.pairingUrl, pairedUrl);
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].args.slice(0, 4), ['auth', 'pairing', 'create', '--base-dir']);
  assert.equal(calls[0].args[4], '/home/tester/.t3');
  assert.ok(calls[0].args.includes('--base-url'));
  assert.ok(calls[0].args.includes(serverOrigin));
  assert.equal(calls[0].options.env.T3CODE_HOME, '/home/tester/.t3');
  assert.equal(calls[0].options.env.XDG_CONFIG_HOME, '/home/tester/.config');
  assert.equal(Object.hasOwn(calls[0].options.env, 'XDG_DATA_HOME'), false);
  controller.stopOwnedServer();
});

test('prepends the packaged CLI script to the pairing command', async () => {
  const calls = [];
  const deps = liveDeps({
    spawn: (_path, args, options) => {
      calls.push({ args, options });
      const child = childProcess();
      queueMicrotask(() => {
        child.stdout.end(JSON.stringify({ pairUrl: pairedUrl }));
        child.exitCode = 0;
        child.emit('close', 0, null);
      });
      return child;
    },
  });
  const packaged = config();
  packaged.cliPath = '/data/app/libs/arm64-v8a/node.bin';
  packaged.cliArgs = ['/data/app/resources/app/t3/dist/bin.mjs'];
  const controller = createBackendController(packaged, deps);

  const result = await controller.connect();

  assert.equal(result.pairingUrl, pairedUrl);
  assert.deepEqual(calls[0].args.slice(0, 3),
                   ['/data/app/resources/app/t3/dist/bin.mjs', 'auth', 'pairing']);
  controller.stopOwnedServer();
});

test('prepends the packaged CLI script when starting the server', async () => {
  const calls = [];
  const deps = liveDeps({
    readFile: noState(),
    spawn: (_path, args) => {
      calls.push(args);
      const child = childProcess();
      if (args[1] === 'serve') {
        queueMicrotask(() => child.stdout.write(`Pairing URL: ${pairedUrl}\n`));
      }
      return child;
    },
  });
  const packaged = config();
  packaged.cliPath = '/data/app/libs/arm64-v8a/node.bin';
  packaged.cliArgs = ['/data/app/resources/app/t3/dist/bin.mjs'];
  const controller = createBackendController(packaged, deps);

  const result = await controller.connect();

  assert.equal(result.startedByApp, true);
  assert.equal(calls[0][0], '/data/app/resources/app/t3/dist/bin.mjs');
  assert.equal(calls[0][1], 'serve');
  controller.stopOwnedServer();
});

test('rejects a malformed packaged CLI script prefix', async () => {
  const controller = createBackendController({ ...config(), cliArgs: [42] }, liveDeps());
  await assert.rejects(controller.connect(), (error) => error.code === 'CLI_ARGS_NOT_CONFIGURED');
});

test('fails closed when the live server cannot mint a pairing URL', async () => {
  const deps = liveDeps({
    spawn: () => {
      const child = childProcess();
      queueMicrotask(() => {
        child.stdout.end('{"pairUrl":"https://example.com/pair#token=nope"}');
        child.exitCode = 0;
        child.emit('close', 0, null);
      });
      return child;
    },
  });
  const controller = createBackendController(config(), deps);
  await assert.rejects(controller.connect(), (error) => {
    assert.equal(error.code, 'PAIR_URL_INVALID');
    assert.doesNotMatch(error.message, /example\.com|nope/);
    return true;
  });
});

test('starts and owns a server only when no live server is reachable', async () => {
  const calls = [];
  let server;
  const deps = liveDeps({
    readFile: noState(),
    spawn: (_path, args) => {
      calls.push(args);
      const child = childProcess();
      if (args[0] === 'serve') {
        server = child;
        queueMicrotask(() => child.stdout.write(`Server ready\nPairing URL: ${pairedUrl}\n`));
      }
      return child;
    },
  });
  const controller = createBackendController(config(), deps);

  const result = await controller.connect();

  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0], [
    'serve', '--mode', 'desktop', '--base-dir', '/home/tester/.t3',
    '--host', '127.0.0.1', '--no-browser',
  ]);
  assert.equal(result.startedByApp, true);
  assert.equal(controller.ownsRunningServer(), true);
  controller.stopOwnedServer();
  assert.equal(controller.ownsRunningServer(), false);
  assert.equal(server.killed, true);
});

test('starts a server when the persisted origin is not a live T3 server', async () => {
  let calls = 0;
  let started = false;
  const deps = liveDeps({
    httpGet: (_url, _options, callback) => {
      const req = new EventEmitter();
      req.destroy = () => {};
      queueMicrotask(() => callback({
        statusCode: 200,
        setEncoding() {},
        on(event, handler) {
          if (event === 'data') queueMicrotask(() => handler('unrelated local service'));
          if (event === 'end') queueMicrotask(() => handler());
          return this;
        },
        resume() {},
      }));
      return req;
    },
    spawn: (_path, args) => {
      calls += 1;
      const child = childProcess();
      if (args[0] === 'serve') {
        started = true;
        queueMicrotask(() => child.stdout.write(`Pairing URL: ${pairedUrl}\n`));
      }
      return child;
    },
  });
  const controller = createBackendController(config(), deps);

  const result = await controller.connect();

  assert.equal(started, true);
  assert.equal(result.startedByApp, true);
  assert.equal(calls, 1);
});

test('treats a malformed persisted port as no live server and reports a coded error', async () => {
  const deps = liveDeps({
    readFile: () => JSON.stringify({ origin: 'http://127.0.0.1:99999' }),
    spawn: (_path, args) => {
      const child = childProcess();
      queueMicrotask(() => {
        child.exitCode = 17;
        child.emit('close', 17, null);
      });
      return child;
    },
  });
  const controller = createBackendController(config(), deps);
  await assert.rejects(controller.connect(), (error) => error.code === 'SERVE_EXIT_17');
});

test('classifies serve spawn and early-exit failures', async (t) => {
  await t.test('spawn denied', async () => {
    const deps = liveDeps({
      readFile: noState(),
      spawn: (_path, args) => {
        const child = childProcess();
        if (args[0] === 'serve') {
          queueMicrotask(() => {
            const error = new Error('do not expose');
            error.code = 'EACCES';
            child.emit('error', error);
          });
        }
        return child;
      },
    });
    const controller = createBackendController(config(), deps);
    await assert.rejects(controller.connect(), (error) => error.code === 'SERVE_SPAWN_EACCES');
  });

  await t.test('exits before ready', async () => {
    const deps = liveDeps({
      readFile: noState(),
      spawn: (_path, args) => {
        const child = childProcess();
        if (args[0] === 'serve') {
          queueMicrotask(() => {
            child.exitCode = 17;
            child.emit('close', 17, null);
          });
        }
        return child;
      },
    });
    const controller = createBackendController(config(), deps);
    await assert.rejects(controller.connect(), (error) => error.code === 'SERVE_EXIT_17');
  });
});

test('kills only the newly started child if it never emits a pairing URL', async () => {
  let server;
  const deps = liveDeps({
    readFile: noState(),
    timeoutMs: 5,
    spawn: (_path, args) => {
      const child = childProcess();
      if (args[0] === 'serve') server = child;
      return child;
    },
  });
  const controller = createBackendController(config(), deps);
  await assert.rejects(controller.connect(), /startup timed out/);
  assert.equal(server.killed, true);
});
