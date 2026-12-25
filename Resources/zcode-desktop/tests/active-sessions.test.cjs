'use strict';

const assert = require('node:assert/strict');
const net = require('node:net');
const test = require('node:test');

const { countActiveSessionIds, isActiveSession, queryActiveSessionCount } = require('../app/active-sessions.cjs');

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
