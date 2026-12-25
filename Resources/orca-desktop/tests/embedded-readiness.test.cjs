'use strict';
const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const net = require('node:net');
const os = require('node:os');
const path = require('node:path');
const ready = require(process.env.ORCA_APP_READY_HELPER || '../app/ready.cjs');

const runtimeId = '6ea5788f-899d-48be-b70d-ee6ea705d2cb';
const origin = 'http://127.0.0.1:42565';
const link = `${origin}/web-index.html#pairing=orca%3A%2F%2Fpair%3Fcode%3Dabc`;

function record(overrides = {}) {
  return JSON.stringify(Object.assign({
    type: 'orca_server_ready',
    runtimeId,
    endpoint: 'ws://127.0.0.1:42565',
    pairing: { available: true, webClientUrl: link },
  }, overrides));
}

test('reports the origin and pairing link once the readiness line arrives', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  collect(`[orcad] starting\n${record()}\n`);
  assert.deepEqual(found, [{ runtimeId, origin, url: link }]);
});

test('waits for a complete line instead of accepting a split record', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  const line = record();
  collect(line.slice(0, 40));
  assert.deepEqual(found, []);
  collect(line.slice(40) + '\n');
  assert.deepEqual(found, [{ runtimeId, origin, url: link }]);
});

test('strips ANSI sequences and accepts CRLF', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  collect(`\x1b[32m${record()}\x1b[0m\r\n`);
  assert.deepEqual(found, [{ runtimeId, origin, url: link }]);
});

test('ignores records for another host, scheme or port', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  collect(`${record({ pairing: { webClientUrl: 'http://0.0.0.0:42565/web-index.html' } })}\n`);
  collect(`${record({ pairing: { webClientUrl: 'https://127.0.0.1:42565/web-index.html' } })}\n`);
  collect(`${record({ pairing: { webClientUrl: 'http://localhost:42565/web-index.html' } })}\n`);
  collect(`${record({ pairing: { webClientUrl: 'http://127.0.0.1:0/web-index.html' } })}\n`);
  collect(`${record({ pairing: { webClientUrl: 'http://127.0.0.1:99999/web-index.html' } })}\n`);
  assert.deepEqual(found, []);
});

test('rejects a record without a runtime id or pairing link', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  collect(`${record({ runtimeId: '' })}\n`);
  collect(`${record({ pairing: {} })}\n`);
  collect(`${record({ pairing: { webClientUrl: 'not a url' } })}\n`);
  collect('orca_server_ready but not json\n');
  assert.deepEqual(found, []);
});

test('bounds unfinished output and recovers on the next line', () => {
  const found = [];
  const collect = ready.createReadyCollector((value) => found.push(value));
  collect('x'.repeat(100000));
  collect(`\n${record()}\n`);
  assert.deepEqual(found, [{ runtimeId, origin, url: link }]);
});

test('sandboxDirs keeps every path under userData and creates it', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'orca-sandbox-'));
  try {
    const dirs = ready.sandboxDirs(path.join(root, 'userData'));
    assert.equal(dirs.HOME, path.join(root, 'userData', 'home'));
    assert.equal(dirs.ORCA_USER_DATA, path.join(root, 'userData', 'orca-data'));
    for (const dir of Object.values(dirs)) {
      assert.ok(fs.statSync(dir).isDirectory());
      // The shared /storage mount used by os.tmpdir() grants the execute bit
      // to group/other even after chmod; only read/write must stay closed.
      assert.equal(fs.statSync(dir).mode & 0o006, 0);
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});

async function withFakeRuntimeSocket(initialWorkspaceDir, run) {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'orca-rt-'));
  const orcaDataDir = path.join(root, 'orca-data');
  fs.mkdirSync(orcaDataDir, { recursive: true });
  const socketPath = path.join(root, 'r.sock');
  const seen = [];
  const updates = [];
  const server = net.createServer((socket) => {
    socket.setEncoding('utf8');
    let buffer = '';
    socket.on('data', (chunk) => {
      buffer += chunk;
      let index;
      while ((index = buffer.indexOf('\n')) !== -1) {
        const line = buffer.slice(0, index);
        buffer = buffer.slice(index + 1);
        const msg = JSON.parse(line);
        seen.push(msg.method);
        let result = {};
        if (msg.method === 'status.get') result = { graphStatus: 'ready' };
        if (msg.method === 'settings.get') result = { settings: { workspaceDir: initialWorkspaceDir } };
        if (msg.method === 'settings.update') { updates.push(msg.params); result = { ok: true }; }
        socket.write(JSON.stringify({ id: msg.id, ok: true, result, _meta: { runtimeId: 'rt-fake' } }) + '\n');
      }
    });
  });
  await new Promise((resolve) => server.listen(socketPath, resolve));
  try {
    fs.writeFileSync(path.join(orcaDataDir, 'orca-runtime.json'), JSON.stringify({
      runtimeId: 'rt-fake', authToken: 'tok-1', transports: [{ kind: 'unix', endpoint: socketPath }],
    }));
    await run({ orcaDataDir, seen, updates });
  } finally {
    server.close();
    await new Promise((resolve) => setTimeout(resolve, 50));
    fs.rmSync(root, { recursive: true, force: true });
  }
}

test('configureHostWorkspaceDir migrates a sandbox default workspaceDir to host home', async () => {
  const sandboxHome = path.join('/sandbox', 'files', 'home');
  await withFakeRuntimeSocket(path.join(sandboxHome, 'orca', 'workspaces'), async ({ orcaDataDir, seen, updates }) => {
    const hostHome = '/storage/Users/currentUser';
    const res = await ready.configureHostWorkspaceDir(orcaDataDir, sandboxHome, hostHome);
    assert.deepEqual(res, { updated: true, workspaceDir: hostHome });
    assert.deepEqual(updates, [{ workspaceDir: hostHome }]);
    assert.ok(seen.indexOf('settings.get') < seen.indexOf('settings.update'));
  });
});

test('configureHostWorkspaceDir keeps a custom workspaceDir untouched', async () => {
  const sandboxHome = path.join('/sandbox', 'files', 'home');
  const custom = '/storage/Users/currentUser/my-repos';
  await withFakeRuntimeSocket(custom, async ({ orcaDataDir, updates }) => {
    const res = await ready.configureHostWorkspaceDir(orcaDataDir, sandboxHome, '/storage/Users/currentUser');
    assert.deepEqual(res, { updated: false, workspaceDir: custom });
    assert.deepEqual(updates, []);
  });
});

test('sandboxDirs keeps an explicit host HOME without creating or chmodding it', () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'orca-sandbox-'));
  try {
    const userData = path.join(root, 'userData');
    const hostHome = path.join(root, 'host-home');
    fs.mkdirSync(hostHome, { recursive: true, mode: 0o755 });
    fs.chmodSync(hostHome, 0o755);
    const dirs = ready.sandboxDirs(userData, hostHome);
    assert.equal(dirs.HOME, hostHome);
    assert.equal(fs.statSync(hostHome).mode & 0o777, 0o755);
    for (const [key, dir] of Object.entries(dirs)) {
      if (key === 'HOME') continue;
      assert.ok(dir.startsWith(userData + path.sep), `${key} stays under userData`);
      assert.ok(fs.statSync(dir).isDirectory());
      assert.equal(fs.statSync(dir).mode & 0o006, 0);
    }
  } finally {
    fs.rmSync(root, { recursive: true, force: true });
  }
});
