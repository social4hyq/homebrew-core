'use strict';
// Helpers for the self-contained ZCode shell, kept free of Electron so they
// can be unit tested.
//
// The bundled `zcode --web --port 0` prints the address it bound once the
// server is ready:
//
//   ZCode Web is running
//   Local:   http://127.0.0.1:39413/?token=...
//
// The shell reads the origin from that line and loads it with its own token:
// the token is generated in the app sandbox, so it is known before the server
// starts and does not have to be parsed back.

const fs = require('node:fs');
const path = require('node:path');

const ORIGIN_PATTERN = /http:\/\/127\.0\.0\.1:(\d{1,5})\/?\?token=[A-Za-z0-9._~-]{16,256}/;
const ANSI_PATTERN = /\x1b\[[0-9;]*[A-Za-z]/g;
const MAX_PENDING = 8192;
const { TOKEN_PATTERN } = require('./server-auth.cjs');

// Accepts the CLI's output in chunks and reports `http://127.0.0.1:<port>`
// once a complete line carries the address. Only finished lines are matched so
// a URL split across writes cannot be accepted with a truncated port.
function createOriginCollector(onOrigin) {
  let pending = '';
  return (chunk) => {
    pending = (pending + String(chunk)).slice(-MAX_PENDING);
    let index;
    while ((index = pending.indexOf('\n')) !== -1) {
      const line = pending.slice(0, index).replace(ANSI_PATTERN, '');
      pending = pending.slice(index + 1);
      const match = line.match(ORIGIN_PATTERN);
      if (!match) continue;
      const port = Number(match[1]);
      if (port < 1 || port > 65535) continue;
      onOrigin(`http://127.0.0.1:${port}`);
    }
  };
}

// The token and the credential secret are read by the server on start; the
// file has to exist before it launches. A value written by an older launch is
// kept; anything malformed is replaced.
function ensureValue(file, pattern, generate, mode = 0o600) {
  try {
    const value = fs.readFileSync(file, 'utf8').trim();
    if (pattern.test(value)) return value;
  } catch {}
  const value = generate();
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  fs.writeFileSync(file, value, { mode });
  fs.chmodSync(file, mode);
  return value;
}

function sandboxDirs(userData) {
  const dirs = {
    HOME: path.join(userData, 'home'),
    TMPDIR: path.join(userData, 'tmp'),
    XDG_CONFIG_HOME: path.join(userData, 'config'),
    XDG_DATA_HOME: path.join(userData, 'data'),
    XDG_STATE_HOME: path.join(userData, 'state'),
    XDG_CACHE_HOME: path.join(userData, 'cache'),
  };
  for (const dir of Object.values(dirs)) fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  return dirs;
}

module.exports = { createOriginCollector, ensureValue, sandboxDirs, TOKEN_PATTERN };
