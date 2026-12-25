'use strict';

// Read-only ZCode /ws channel client used to count active agent sessions before
// quitting. It speaks the subset of ZCode's RPC framing needed for one
// sessions-index snapshot per workspace and closes the socket immediately after.

const MAX_WORKSPACES = 16;

function writeVql(out, value) {
  let v = value >>> 0;
  for (;;) {
    let b = v & 0x7f;
    v >>>= 7;
    if (v > 0) b |= 0x80;
    out.push(b);
    if (v === 0) return;
  }
}

function serialize(value) {
  const parts = [];
  const push = (chunk) => parts.push(Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk));
  if (value === undefined) {
    push(Buffer.from([0]));
  } else if (typeof value === 'string') {
    const bytes = Buffer.from(value, 'utf8');
    const len = [];
    writeVql(len, bytes.length);
    push(Buffer.from([1]));
    push(Buffer.from(len));
    push(bytes);
  } else if (Array.isArray(value)) {
    const len = [];
    writeVql(len, value.length);
    push(Buffer.from([4]));
    push(Buffer.from(len));
    for (const item of value) push(serialize(item));
  } else if (typeof value === 'number' && (value | 0) === value) {
    const encoded = [];
    writeVql(encoded, value);
    push(Buffer.from([6]));
    push(Buffer.from(encoded));
  } else {
    const bytes = Buffer.from(JSON.stringify(value), 'utf8');
    const len = [];
    writeVql(len, bytes.length);
    push(Buffer.from([5]));
    push(Buffer.from(len));
    push(bytes);
  }
  return Buffer.concat(parts);
}

function createReader(buffer) {
  let offset = 0;
  const read = (count) => {
    if (offset + count > buffer.length) throw new Error('zcode rpc: truncated frame');
    const slice = buffer.subarray(offset, offset + count);
    offset += count;
    return slice;
  };
  const readVql = () => {
    let value = 0;
    for (let shift = 0; ; shift += 7) {
      if (shift > 28) throw new Error('zcode rpc: invalid varint');
      const byte = read(1)[0];
      value |= (byte & 0x7f) << shift;
      if (!(byte & 0x80)) return value;
    }
  };
  const deserialize = () => {
    const tag = read(1)[0];
    if (tag === 0) return undefined;
    if (tag === 1) return read(readVql()).toString('utf8');
    if (tag === 2 || tag === 3) return read(readVql());
    if (tag === 4) {
      const count = readVql();
      const result = [];
      for (let i = 0; i < count; i += 1) result.push(deserialize());
      return result;
    }
    if (tag === 5) return JSON.parse(read(readVql()).toString('utf8'));
    if (tag === 6) return readVql();
    throw new Error(`zcode rpc: unknown tag ${tag}`);
  };
  return deserialize;
}

function encodeFrame(header, data) {
  const body = Buffer.concat([serialize(header), serialize(data)]);
  const frameHeader = Buffer.alloc(13);
  frameHeader.writeUInt8(1, 0);
  frameHeader.writeUInt32BE(0, 1);
  frameHeader.writeUInt32BE(0, 5);
  frameHeader.writeUInt32BE(body.length, 9);
  return Buffer.concat([frameHeader, body]);
}

function isActiveSession(summary) {
  return Boolean(summary) && (
    summary.phase === 'prewarming' ||
    summary.phase === 'running' ||
    summary.hasBackgroundWork === true ||
    summary.hasCompactWork === true
  );
}

function countActiveSessionIds(lists) {
  const active = new Set();
  for (const sessions of lists) {
    if (!Array.isArray(sessions)) continue;
    for (const summary of sessions) {
      if (isActiveSession(summary)) active.add(summary.sessionId || summary);
    }
  }
  return active.size;
}

function queryActiveSessionCount({ origin, token, workspaces = [], timeoutMs = 2000, WebSocketImpl = globalThis.WebSocket }) {
  return new Promise((resolve, reject) => {
    if (!origin || !token || typeof WebSocketImpl !== 'function') {
      reject(new Error('zcode active sessions: missing origin, token or WebSocket'));
      return;
    }
    const url = new URL('/ws', origin);
    url.protocol = url.protocol === 'https:' ? 'wss:' : 'ws:';
    url.searchParams.set('token', token);

    let ws;
    try {
      ws = new WebSocketImpl(url.toString());
    } catch (error) {
      reject(error);
      return;
    }
    if ('binaryType' in ws) ws.binaryType = 'arraybuffer';

    let incoming = Buffer.alloc(0);
    let nextId = 1;
    let initialized = false;
    let settled = false;
    const pending = new Map();
    const listeners = new Map();
    const snapshots = new Map();
    const listenIds = [];

    const cleanup = () => {
      clearTimeout(timer);
      for (const id of listenIds) {
        try { ws.send(encodeFrame([103, id], undefined)); } catch {}
      }
      try { ws.close(); } catch {}
    };
    const fail = (error) => {
      if (settled) return;
      settled = true;
      cleanup();
      reject(error instanceof Error ? error : new Error(String(error)));
    };
    const finish = () => {
      if (settled) return;
      settled = true;
      const result = countActiveSessionIds([...snapshots.values()]);
      cleanup();
      resolve(result);
    };
    const timer = setTimeout(() => fail(new Error('zcode active sessions: query timed out')), timeoutMs);
    if (timer.unref) timer.unref();

    const call = (channel, method, args, timeout) => new Promise((resolveCall, rejectCall) => {
      const id = nextId++;
      const timerCall = setTimeout(() => {
        pending.delete(id);
        rejectCall(new Error(`zcode rpc timeout: ${channel}.${method}`));
      }, timeout || timeoutMs);
      if (timerCall.unref) timerCall.unref();
      pending.set(id, {
        resolve: (value) => { clearTimeout(timerCall); resolveCall(value); },
        reject: (error) => { clearTimeout(timerCall); rejectCall(error); },
      });
      try {
        ws.send(encodeFrame([100, id, channel, method], args));
      } catch (error) {
        clearTimeout(timerCall);
        pending.delete(id);
        rejectCall(error);
      }
    });

    const start = async () => {
      try {
        const hello = await call('zcode-agent', 'helloConversationV4', []);
        const protocolVersion = Number(hello && hello.protocolVersion) || 4;
        try {
          await call('zcode-agent', 'initializeConversationV4', [{
            kind: 'clientHello',
            protocolVersion,
            clientId: `quit-check-${Date.now().toString(36)}`,
            clientKind: 'web',
            appVersion: '4.2.0',
            capabilities: {},
          }], 1500);
        } catch (error) {
          if (protocolVersion === 4) throw error;
          await call('zcode-agent', 'initializeConversationV4', [{
            kind: 'clientHello',
            protocolVersion: 4,
            clientId: `quit-check-${Date.now().toString(36)}`,
            clientKind: 'web',
            appVersion: '4.2.0',
            capabilities: {},
          }], 1500);
        }

        const unique = [...new Set(workspaces.filter((item) => typeof item === 'string' && item.length > 0))];
        try {
          const tasks = await call('zcode-task', 'listTasks', [{}], 1200);
          if (Array.isArray(tasks)) {
            for (const task of tasks) {
              if (task && typeof task.workspacePath === 'string') unique.push(task.workspacePath);
            }
          }
        } catch {}
        const targets = [...new Set(unique)].slice(0, MAX_WORKSPACES);
        if (targets.length === 0) {
          finish();
          return;
        }

        const expected = new Set();
        for (const workspacePath of targets) {
          const params = { workspacePath };
          const listenId = nextId++;
          listenIds.push(listenId);
          expected.add(workspacePath);
          listeners.set(listenId, (frame) => {
            const payload = frame && frame.frame && frame.frame.payload;
            if (!payload || payload.kind !== 'snapshot' || !payload.snapshot) return;
            if (!snapshots.has(workspacePath)) {
              snapshots.set(workspacePath, payload.snapshot.sessions);
              if (snapshots.size === expected.size) finish();
            }
          });
          try {
            ws.send(encodeFrame([102, listenId, 'zcode-agent', 'onDynamicSessionsIndexFrame'], params));
          } catch (error) {
            fail(error);
            return;
          }
        }
        for (const workspacePath of targets) {
          await call('zcode-agent', 'subscribeSessionsIndexV4', [{
            workspacePath, subscriberScope: 'task-index',
          }], timeoutMs);
          if (settled) return;
        }
      } catch (error) {
        fail(error);
      }
    };

    ws.onmessage = (event) => {
      try {
        incoming = Buffer.concat([incoming, Buffer.from(event.data)]);
        while (incoming.length >= 13) {
          const frameType = incoming.readUInt8(0);
          const length = incoming.readUInt32BE(9);
          if (incoming.length < 13 + length) break;
          const body = incoming.subarray(13, 13 + length);
          incoming = incoming.subarray(13 + length);
          if (frameType !== 1 || length === 0) continue;
          const deserialize = createReader(body);
          const header = deserialize();
          if (!Array.isArray(header)) continue;
          if (header[0] === 200) {
            if (!initialized) {
              initialized = true;
              void start();
            }
            continue;
          }
          if (header[0] === 204) {
            const data = deserialize();
            const listener = listeners.get(header[1]);
            if (listener) listener(data);
          } else if (header[0] === 201 || header[0] === 202 || header[0] === 203) {
            const data = deserialize();
            const entry = pending.get(header[1]);
            if (!entry) continue;
            pending.delete(header[1]);
            if (header[0] === 201) entry.resolve(data);
            else entry.reject(new Error(data && data.message || 'zcode rpc error'));
          }
        }
      } catch (error) {
        fail(error);
      }
    };
    ws.onerror = () => fail(new Error('zcode active sessions: websocket error'));
    ws.onclose = () => fail(new Error('zcode active sessions: websocket closed early'));
  });
}

module.exports = { countActiveSessionIds, isActiveSession, queryActiveSessionCount };
