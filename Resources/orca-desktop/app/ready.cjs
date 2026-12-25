'use strict';
// Helpers for the self-contained Orca shell, kept free of Electron so they can
// be unit tested.
//
// `orcad-server.js --port 0 --json` prints one readiness record once it is
// listening:
//
//   {"type":"orca_server_ready","runtimeId":"...","endpoint":"ws://127.0.0.1:42565",
//    "pairing":{"available":true,"webClientUrl":"http://127.0.0.1:42565/web-index.html#pairing=..."}}
//
// The web client needs the pairing link on every launch: a runtime started with
// `--port 0` is new each time, and the link is single use. The collector hands
// back the runtime id and the http origin the window can load.

const fs = require('node:fs');
const path = require('node:path');

const READY_MARK = 'orca_server_ready';
const ANSI_PATTERN = /\x1b\[[0-9;]*[A-Za-z]/g;
const MAX_PENDING = 32768;

function parseReadyLine(line) {
  if (!line.includes(READY_MARK)) return null;
  let record;
  try {
    record = JSON.parse(line);
  } catch {
    return null;
  }
  if (!record || record.type !== READY_MARK) return null;
  if (typeof record.runtimeId !== 'string' || !record.runtimeId) return null;
  const pairing = record.pairing && typeof record.pairing === 'object' ? record.pairing : {};
  if (typeof pairing.webClientUrl !== 'string' || !pairing.webClientUrl) return null;
  let url;
  try {
    url = new URL(pairing.webClientUrl);
  } catch {
    return null;
  }
  // The runtime is bound to loopback inside the app sandbox; a link for any
  // other host is not ours to open.
  if (url.protocol !== 'http:' || url.hostname !== '127.0.0.1') return null;
  const port = Number(url.port);
  if (!Number.isInteger(port) || port < 1 || port > 65535) return null;
  return { runtimeId: record.runtimeId, origin: url.origin, url: pairing.webClientUrl };
}

// Accepts the runtime's output in chunks and reports the first complete
// readiness line. Only finished lines are parsed so a record split across
// writes cannot be accepted truncated.
function createReadyCollector(onReady) {
  let pending = '';
  return (chunk) => {
    pending = (pending + String(chunk)).slice(-MAX_PENDING);
    let index;
    while ((index = pending.indexOf('\n')) !== -1) {
      const line = pending.slice(0, index).replace(ANSI_PATTERN, '');
      pending = pending.slice(index + 1);
      const found = parseReadyLine(line);
      if (found) onReady(found);
    }
  };
}

// The runtime's profile, state and sockets all live in the app sandbox; the
// private-directory check wants 0700 directories owned by the app's uid. An
// explicit homeDir (the shared host home) is never created or chmodded here.
function sandboxDirs(userData, homeDir) {
  const dirs = {
    HOME: homeDir || path.join(userData, 'home'),
    TMPDIR: path.join(userData, 'tmp'),
    XDG_CONFIG_HOME: path.join(userData, 'config'),
    XDG_DATA_HOME: path.join(userData, 'data'),
    XDG_STATE_HOME: path.join(userData, 'state'),
    XDG_CACHE_HOME: path.join(userData, 'cache'),
    ORCA_USER_DATA: path.join(userData, 'orca-data'),
  };
  for (const dir of Object.values(dirs)) {
    if (homeDir && dir === dirs.HOME) continue;
    fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
    fs.chmodSync(dir, 0o700);
  }
  return dirs;
}

module.exports = { createReadyCollector, parseReadyLine, sandboxDirs, READY_MARK };
