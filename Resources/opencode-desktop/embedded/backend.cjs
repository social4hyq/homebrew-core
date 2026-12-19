'use strict';
const { spawn } = require('node:child_process');
const { randomBytes } = require('node:crypto');
const { existsSync, mkdirSync } = require('node:fs');
const path = require('node:path');

// Launch the packaged CLI itself (never looked up on the host PATH). The host
// Homebrew bin is only on the runtime PATH so the agent's own tool calls (git)
// resolve as they do on the host. Harmonybrew lives under the user's home
// today; a future system-wide install uses /opt/harmonybrew, so probe both
// and use whichever one actually contains brew.
const hostPrefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const hostPrefix = hostPrefixes.find((prefix) => existsSync(path.join(prefix, 'bin', 'brew')))
  || hostPrefixes.find((prefix) => existsSync(path.join(prefix, 'bin')))
  || hostPrefixes[hostPrefixes.length - 1];
const hostBin = path.join(hostPrefix, 'bin');

function startBackend(binary, root, { timeout = 15000 } = {}) {
  const dirs = Object.fromEntries(Object.entries({ HOME: 'home', TMPDIR: 'tmp',
    XDG_CONFIG_HOME: 'config', XDG_CACHE_HOME: 'cache', XDG_DATA_HOME: 'data',
    XDG_STATE_HOME: 'state' }).map(([key, value]) => [key, path.join(root, value)]));
  for (const dir of Object.values(dirs)) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const password = randomBytes(32).toString('hex');
  const child = spawn(binary, ['serve', '--hostname', '127.0.0.1', '--port', '0'], {
    cwd: dirs.HOME, stdio: ['ignore', 'pipe', 'pipe'],
    env: { ...dirs, PATH: [hostBin, '/system/bin', '/usr/bin', '/bin'].join(':'),
      HOMEBREW_PREFIX: hostPrefix, OPENCODE_DISABLE_AUTOUPDATE: '1',
      OPENCODE_DISABLE_MODELS_FETCH: '1', OPENCODE_SERVER_PASSWORD: password },
  });
  let closed = false;
  let stopping = false;
  const finished = new Promise((resolve) => {
    const finish = () => { closed = true; resolve(); };
    child.once('exit', finish);
    child.once('error', finish);
  });
  const stop = () => {
    if (closed || stopping) return finished;
    stopping = true;
    child.kill('SIGTERM');
    const fallback = setTimeout(() => { if (!closed) child.kill('SIGKILL'); }, 2000);
    fallback.unref();
    return finished;
  };
  const ready = new Promise((resolve, reject) => {
    let pending = '';
    const timer = setTimeout(() => { stop(); reject(new Error('OpenCode readiness timed out')); }, timeout);
    const finish = (error, port) => {
      clearTimeout(timer);
      child.stdout.off('data', onLine);
      if (error) reject(error);
      else resolve({ origin: `http://127.0.0.1:${port}`, authHeader: 'Basic ' + Buffer.from(`opencode:${password}`).toString('base64') });
    };
    function onLine(data) {
      pending = (pending + data).slice(-8192);
      const match = pending.match(/^server listening on http:\/\/127\.0\.0\.1:(\d{1,5})\r?\n/m);
      if (match && Number(match[1]) > 0 && Number(match[1]) <= 65535) finish(null, Number(match[1]));
    }
    child.stdout.on('data', onLine);
    child.stdout.resume();
    child.stderr.resume();
    child.once('error', err => finish(new Error(`Packaged OpenCode could not start: ${err.code || 'unknown'}`)));
    child.once('exit', (code, signal) => finish(new Error(`Packaged OpenCode exited (${code ?? signal})`)));
  });
  return { child, ready, stop };
}
module.exports = { startBackend };
