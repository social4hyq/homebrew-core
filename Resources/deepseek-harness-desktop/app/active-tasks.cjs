'use strict';

// Read-only quit inspection over `dsh web`'s HTTP /api and stream mux. Mirrors
// upstream desktopActiveWork: running agents, non-empty inbox queues, running or
// stopping jobs, and active scheduled tasks. Returns false when the server is
// unreachable (nothing to interrupt), a positive count of active tasks, true for
// schedule-only work or an unknown inspection result after the server answered.

const http = require('node:http');

const MAX_JOB_SESSIONS = 32;

function sessionHasActiveWork(item) {
  if (!item || item.running === true) return Boolean(item && item.running === true);
  const inbox = item.projections && item.projections.values && item.projections.values.inbox;
  if (!inbox) return false;
  return (Array.isArray(inbox['next-turn']) && inbox['next-turn'].length > 0) ||
    (Array.isArray(inbox['next-step']) && inbox['next-step'].length > 0);
}

function activeJobCount(jobs) {
  if (!Array.isArray(jobs)) return 0;
  return jobs.filter((job) => job && (job.status === 'running' || job.status === 'stopping')).length;
}

function getCookie(httpImpl, url, timeoutMs) {
  return new Promise((resolve, reject) => {
    const req = httpImpl.get(url, { timeout: timeoutMs, agent: false }, (res) => {
      res.resume();
      const raw = res.headers['set-cookie'] || [];
      const cookies = raw.map((entry) => String(entry).split(';', 1)[0]).filter(Boolean);
      resolve({ statusCode: res.statusCode || 0, cookie: cookies.join('; ') });
    });
    req.on('timeout', () => { req.destroy(); reject(new Error('dsh cookie exchange timed out')); });
    req.on('error', reject);
  });
}

function postRpc(httpImpl, baseUrl, cookie, endpoint, args, timeoutMs, rpcId) {
  const body = JSON.stringify({
    type: 'client-request', rpcId, method: endpoint, payload: { args },
  });
  return new Promise((resolve, reject) => {
    const target = new URL(`/api/${endpoint}`, baseUrl);
    const req = httpImpl.request({
      hostname: target.hostname,
      port: target.port,
      path: target.pathname,
      method: 'POST',
      agent: false,
      headers: {
        'content-type': 'application/json',
        'content-length': Buffer.byteLength(body),
        cookie,
      },
      timeout: timeoutMs,
    }, (res) => {
      let text = '';
      res.setEncoding('utf8');
      res.on('data', (chunk) => { if (text.length < 16 * 1024 * 1024) text += chunk; });
      res.on('end', () => {
        try {
          const envelope = JSON.parse(text);
          if (envelope && envelope.result && envelope.result.ok === true) {
            resolve(envelope.result.value);
          } else {
            reject(new Error(`${endpoint} failed: HTTP ${res.statusCode} ${text.slice(0, 200)}`));
          }
        } catch (error) {
          reject(error);
        }
      });
    });
    req.on('timeout', () => { req.destroy(); reject(new Error(`${endpoint} timed out`)); });
    req.on('error', reject);
    req.end(body);
  });
}

function queryJobsActiveCount(wsUrl, cookie, sessionIds, WebSocketImpl, timeoutMs) {
  return new Promise((resolve, reject) => {
    if (sessionIds.length === 0) {
      resolve(0);
      return;
    }
    let ws;
    try {
      ws = new WebSocketImpl(wsUrl, { headers: { cookie } });
    } catch (error) {
      reject(error);
      return;
    }
    const streams = new Map();
    const rowsByStream = new Map();
    let settled = false;
    const cleanup = () => {
      clearTimeout(timer);
      try { ws.close(); } catch {}
    };
    const finish = (value) => {
      if (settled) return;
      settled = true;
      cleanup();
      resolve(value);
    };
    const fail = (error) => {
      if (settled) return;
      settled = true;
      cleanup();
      reject(error instanceof Error ? error : new Error(String(error)));
    };
    const timer = setTimeout(() => fail(new Error('dsh job/list stream timed out')), timeoutMs);
    if (timer.unref) timer.unref();

    sessionIds.forEach((sessionId, index) => {
      const streamId = `quit-jobs-${index}-${Math.random().toString(36).slice(2, 8)}`;
      streams.set(streamId, sessionId);
    });

    ws.onopen = () => {
      try {
        for (const [streamId, sessionId] of streams) {
          ws.send(JSON.stringify({
            type: 'open',
            streamId,
            endpoint: 'job/list',
            payload: { args: { request: { sessionId } } },
          }));
        }
      } catch (error) {
        fail(error);
      }
    };
    ws.onmessage = (event) => {
      try {
        const frame = JSON.parse(String(event.data));
        if (!frame || !streams.has(frame.streamId) || rowsByStream.has(frame.streamId)) return;
        if (frame.type === 'item' && frame.value && Array.isArray(frame.value.jobs)) {
          rowsByStream.set(frame.streamId, frame.value.jobs);
          if (rowsByStream.size === streams.size) {
            let total = 0;
            for (const jobs of rowsByStream.values()) total += activeJobCount(jobs);
            finish(total);
          }
        } else if (frame.type === 'error') {
          fail(new Error(`job/list stream error: ${JSON.stringify(frame.error)}`));
        }
      } catch (error) {
        fail(error);
      }
    };
    ws.onerror = () => fail(new Error('dsh job mux websocket error'));
    ws.onclose = () => { if (!settled) fail(new Error('dsh job mux closed early')); };
  });
}

async function inspectQuitWork({ serverUrl, timeoutMs = 2500, httpImpl = http, WebSocketImpl = globalThis.WebSocket }) {
  if (!serverUrl || typeof WebSocketImpl !== 'function') return false;
  let parsed;
  try { parsed = new URL(serverUrl); } catch { return false; }
  if (parsed.protocol !== 'http:' || !parsed.searchParams.get('token')) return false;

  const started = Date.now();
  const remaining = () => Math.max(50, timeoutMs - (Date.now() - started));

  let auth;
  try {
    auth = await getCookie(httpImpl, serverUrl, Math.min(1000, remaining()));
  } catch {
    return false;
  }
  if (auth.statusCode < 200 || auth.statusCode >= 400) return false;
  if (!auth.cookie) return true;

  try {
    const base = `${parsed.protocol}//${parsed.host}`;
    const wsUrl = `ws://${parsed.host}/api/remote.mux`;
    let rpcSeq = 0;
    const rpc = (endpoint, args) => postRpc(httpImpl, base, auth.cookie, endpoint, args, remaining(), `quit-${Date.now()}-${++rpcSeq}`);

    const [sessionsValue, scheduleValue] = await Promise.all([
      rpc('session/list', { _request: {} }),
      rpc('schedule/list', { request: { active: true, limit: 1 } }).catch(() => ({ total: 0 })),
    ]);
    const items = sessionsValue && Array.isArray(sessionsValue.items) ? sessionsValue.items : [];
    const loaded = items.filter((item) => item && item.agentAvailable !== false);
    const sessionActive = loaded.filter(sessionHasActiveWork).length;
    const scheduleActive = Number(scheduleValue && scheduleValue.total) > 0;

    const recentIds = loaded
      .slice()
      .sort((a, b) => Number(b.updatedAt || 0) - Number(a.updatedAt || 0))
      .map((item) => item.sessionId)
      .filter(Boolean)
      .slice(0, MAX_JOB_SESSIONS);

    const jobsActive = recentIds.length > 0
      ? await queryJobsActiveCount(wsUrl, auth.cookie, recentIds, WebSocketImpl, remaining())
      : 0;

    const total = sessionActive + jobsActive;
    if (total > 0) return total;
    return scheduleActive || false;
  } catch (error) {
    console.error('DSH_DESKTOP quit inspection failed: ' + String(error));
    return true;
  }
}

module.exports = { activeJobCount, inspectQuitWork, sessionHasActiveWork };
