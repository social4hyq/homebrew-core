'use strict';

const assert = require('node:assert/strict');
const http = require('node:http');
const test = require('node:test');

const { inspectQuitWork } = require('../app/active-tasks.cjs');

function fakeWebSocketFactory(jobsBySession) {
  return class FakeWebSocket {
    constructor(url, options) {
      this.url = url;
      this.options = options;
      FakeWebSocket.lastOptions = options;
      setImmediate(() => { if (this.onopen) this.onopen(); });
    }
    send(raw) {
      const frame = JSON.parse(raw);
      const sessionId = frame.payload.args.request.sessionId;
      const jobs = jobsBySession[sessionId] || [];
      setImmediate(() => {
        if (this.onmessage) {
          this.onmessage({
            data: JSON.stringify({
              type: 'item',
              streamId: frame.streamId,
              value: { type: 'rows', jobs },
            }),
          });
        }
      });
    }
    close() {}
  };
}

async function startServer(t, scenario) {
  const state = { cookieSeen: null };
  const server = http.createServer((req, res) => {
    if (req.method === 'GET' && req.url.startsWith('/')) {
      res.writeHead(303, { location: './', 'set-cookie': 'dsh-test-cookie=ok; Path=/; HttpOnly' });
      res.end();
      return;
    }
    let body = '';
    req.on('data', (chunk) => { body += chunk; });
    req.on('end', () => {
      state.cookieSeen = req.headers.cookie;
      const envelope = JSON.parse(body);
      let value;
      if (envelope.method === 'session/list') {
        value = scenario.sessionValue;
      } else if (envelope.method === 'schedule/list') {
        value = { items: [], shown: 0, total: scenario.scheduleTotal || 0, limit: 1, offset: 0 };
      }
      if (scenario.failSessionRpc && envelope.method === 'session/list') {
        res.writeHead(200, { 'content-type': 'application/json' });
        res.end(JSON.stringify({
          type: 'server-response', rpcId: envelope.rpcId,
          result: { ok: false, error: { code: 'gateway/internal', message: 'boom' } },
        }));
        return;
      }
      res.writeHead(200, { 'content-type': 'application/json' });
      res.end(JSON.stringify({ type: 'server-response', rpcId: envelope.rpcId, result: { ok: true, value } }));
    });
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  return {
    url: `http://127.0.0.1:${server.address().port}/?token=test-token`,
    state,
    WebSocketImpl: fakeWebSocketFactory(scenario.jobsBySession || {}),
  };
}

const session = (overrides = {}) => ({
  sessionId: 's1', agentAvailable: true, running: false, updatedAt: 10,
  projections: { values: { inbox: { 'next-turn': [], 'next-step': [] } } },
  ...overrides,
});

test('server unreachable quits without prompting', async (t) => {
  const server = http.createServer();
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = server.address().port;
  await new Promise((resolve) => server.close(resolve));
  assert.equal(await inspectQuitWork({ serverUrl: `http://127.0.0.1:${port}/?token=x` }), false);
});

test('idle sessions with no jobs or schedules do not prompt', async (t) => {
  const ctx = await startServer(t, { sessionValue: { items: [session()] } });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), false);
  assert.equal(ctx.state.cookieSeen, 'dsh-test-cookie=ok');
});

test('running session counts as active work', async (t) => {
  const ctx = await startServer(t, { sessionValue: { items: [session({ running: true })] } });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), 1);
});

test('queued inbox messages count even when the turn is idle', async (t) => {
  const item = session();
  item.projections.values.inbox['next-turn'] = ['queued prompt'];
  const ctx = await startServer(t, { sessionValue: { items: [item] } });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), 1);
});

test('unloaded historical sessions are not treated as live agents', async (t) => {
  const ctx = await startServer(t, {
    sessionValue: { items: [session({ agentAvailable: false, running: false })] },
  });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), false);
});

test('running background job on an idle session prompts', async (t) => {
  const ctx = await startServer(t, {
    sessionValue: { items: [session()] },
    jobsBySession: { s1: [{ id: 'job-1', status: 'running' }, { id: 'job-2', status: 'completed' }] },
  });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), 1);
});

test('active schedule alone still prompts with a boolean warning', async (t) => {
  const ctx = await startServer(t, { sessionValue: { items: [session()] }, scheduleTotal: 2 });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), true);
});

test('unknown inspection after the server answered fails safe', async (t) => {
  const ctx = await startServer(t, { sessionValue: { items: [] }, failSessionRpc: true });
  assert.equal(await inspectQuitWork({ serverUrl: ctx.url, WebSocketImpl: ctx.WebSocketImpl }), true);
});
