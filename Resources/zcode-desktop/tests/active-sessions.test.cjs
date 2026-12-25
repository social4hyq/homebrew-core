'use strict';

const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const net = require('node:net');
const test = require('node:test');

const { countActiveSessionIds, createReader, isActiveSession, queryActiveSessionCount, serialize } = require('../app/active-sessions.cjs');

test('counts only sessions with foreground or background work', () => {
  assert.equal(isActiveSession({ phase: 'draft' }), false);
  assert.equal(isActiveSession({ phase: 'completedSuccess' }), false);
  assert.equal(isActiveSession({ phase: 'error' }), false);
  assert.equal(isActiveSession({ phase: 'prewarming' }), true);
  assert.equal(isActiveSession({ phase: 'running' }), true);
  assert.equal(isActiveSession({ phase: 'completedSuccess', hasBackgroundWork: true }), true);
  assert.equal(isActiveSession({ phase: 'completedSuccess', hasCompactWork: true }), true);
});

test('deduplicates active session ids across workspaces', () => {
  const count = countActiveSessionIds([
    [{ sessionId: 'a', phase: 'running' }, { sessionId: 'b', phase: 'completedSuccess' }],
    [{ sessionId: 'a', phase: 'running' }, { sessionId: 'c', phase: 'completedSuccess', hasCompactWork: true }],
  ]);
  assert.equal(count, 2);
});

test('rejects promptly when nothing listens on the port', async (t) => {
  const port = await new Promise((resolve) => {
    const server = net.createServer();
    server.listen(0, '127.0.0.1', () => {
      const { port: assigned } = server.address();
      server.close(() => resolve(assigned));
    });
  });
  await assert.rejects(queryActiveSessionCount({
    origin: `http://127.0.0.1:${port}`,
    token: 'test-token',
    workspaces: ['/tmp/ws'],
    timeoutMs: 2000,
  }));
});

test('rejects on timeout when a socket never completes the handshake', async (t) => {
  const server = net.createServer(() => {});
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  await assert.rejects(queryActiveSessionCount({
    origin: `http://127.0.0.1:${server.address().port}`,
    token: 'test-token',
    workspaces: ['/tmp/ws'],
    timeoutMs: 300,
  }), /timed out/);
});

function wsServerFrame(data) {
  const payload = Buffer.from(data);
  let header;
  if (payload.length < 126) {
    header = Buffer.from([0x82, payload.length]);
  } else if (payload.length < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x82;
    header[1] = 126;
    header.writeUInt16BE(payload.length, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x82;
    header[1] = 127;
    header.writeBigUInt64BE(BigInt(payload.length), 2);
  }
  return Buffer.concat([header, payload]);
}

function rpcResponse(id, data) {
  const body = Buffer.concat([serialize([201, id]), serialize(data)]);
  const head = Buffer.alloc(13);
  head[0] = 1;
  head.writeUInt32BE(body.length, 9);
  return wsServerFrame(Buffer.concat([head, body]));
}

function snapshotFrame(listenId, sessions) {
  const body = Buffer.concat([
    serialize([204, listenId]),
    serialize({ frame: { payload: { kind: 'snapshot', snapshot: { sessions } } } }),
  ]);
  const head = Buffer.alloc(13);
  head[0] = 1;
  head.writeUInt32BE(body.length, 9);
  return wsServerFrame(Buffer.concat([head, body]));
}

function startFakeZCodeServer(t, sessionsByWorkspace) {
  const listenByWs = new Map();
  const receivedMethods = [];
  const server = net.createServer((sock) => {
    let raw = Buffer.alloc(0);
    let upgraded = false;
    sock.on('data', (chunk) => {
      raw = Buffer.concat([raw, chunk]);
      if (!upgraded) {
        const end = raw.indexOf('\r\n\r\n');
        if (end < 0) return;
        const headerText = raw.subarray(0, end).toString('utf8');
        const key = (headerText.match(/Sec-WebSocket-Key:\s*(\S+)/i) || [])[1];
        assert.ok(key, 'client sends Sec-WebSocket-Key');
        const accept = crypto.createHash('sha1')
          .update(key + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11').digest('base64');
        sock.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
        const initBody = Buffer.concat([serialize([200]), serialize(undefined)]);
        const initHead = Buffer.alloc(13);
        initHead[0] = 1;
        initHead.writeUInt32BE(initBody.length, 9);
        sock.write(wsServerFrame(Buffer.concat([initHead, initBody])));
        upgraded = true;
        raw = raw.subarray(end + 4);
      }
      while (raw.length >= 2) {
        const masked = (raw[1] & 0x80) !== 0;
        assert.ok(masked, 'client frames must be masked per RFC 6455');
        let len = raw[1] & 0x7f;
        let off = 2;
        if (len === 126) { if (raw.length < 4) return; len = raw.readUInt16BE(2); off = 4; }
        if (raw.length < off + 4 + len) return;
        const mask = raw.subarray(off, off + 4);
        const payload = raw.subarray(off + 4, off + 4 + len);
        const plain = Buffer.allocUnsafe(payload.length);
        for (let i = 0; i < payload.length; i += 1) plain[i] = payload[i] ^ mask[i & 3];
        raw = raw.subarray(off + 4 + len);
        if (plain.length < 13) continue;
        const frameType = plain.readUInt8(0);
        if (frameType !== 1) continue;
        const body = plain.subarray(13);
        const de = createReader(body);
        const header = de();
        const arg = de();
        const id = header[1];
        const channel = header[2];
        const method = header[3];
        receivedMethods.push(`${channel}.${method}`);
        if (header[0] === 102) {
          listenByWs.set(arg.workspacePath, id);
        } else if (method === 'helloConversationV4') {
          sock.write(rpcResponse(id, { kind: 'hello', protocolVersion: 3 }));
        } else if (method === 'initializeConversationV4') {
          sock.write(rpcResponse(id, undefined));
        } else if (method === 'listTasks') {
          sock.write(rpcResponse(id, [{ workspacePath: '/ws/one' }, { workspacePath: '/ws/two' }]));
        } else if (method === 'subscribeSessionsIndexV4') {
          const wsPath = arg[0].workspacePath;
          const subId = id;
          // Split one response across two TCP writes to test stream reassembly.
          const frame = rpcResponse(subId, { ack: { subscriptionId: 'sub', mode: 'snapshot', logEpoch: 'e1' } });
          sock.write(frame.subarray(0, 5));
          setTimeout(() => {
            sock.write(frame.subarray(5));
            const lid = listenByWs.get(wsPath);
            if (lid !== undefined) sock.write(snapshotFrame(lid, sessionsByWorkspace[wsPath] || []));
          }, 15);
        }
      }
    });
  });
  return new Promise((resolve) => {
    server.listen(0, '127.0.0.1', () => {
      t.after(() => server.close());
      resolve(`http://127.0.0.1:${server.address().port}`);
    });
  });
}

test('built-in TCP websocket transport counts active sessions across workspaces without global WebSocket', async (t) => {
  const origin = await startFakeZCodeServer(t, {
    '/ws/one': [
      { sessionId: 's1', phase: 'running' },
      { sessionId: 's2', phase: 'draft' },
      { sessionId: 's3', phase: 'completedSuccess', hasCompactWork: true },
    ],
    '/ws/two': [
      { sessionId: 's1', phase: 'running' },
      { sessionId: 's4', phase: 'completedSuccess', hasBackgroundWork: true },
    ],
  });
  const saved = globalThis.WebSocket;
  delete globalThis.WebSocket;
  try {
    const count = await queryActiveSessionCount({
      origin, token: 'tok', workspaces: ['/ws/one'], timeoutMs: 3000,
    });
    assert.equal(count, 3);
  } finally {
    globalThis.WebSocket = saved;
  }
});
