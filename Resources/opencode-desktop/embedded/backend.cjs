'use strict';
const { spawn } = require('node:child_process');
const { randomBytes } = require('node:crypto');
const { mkdirSync } = require('node:fs');
const path = require('node:path');

// For the pilot only: launch the packaged CLI, never look on the host PATH.
function startBackend(binary, root, { timeout = 15000 } = {}) {
  const dirs = Object.fromEntries(Object.entries({ HOME: 'home', TMPDIR: 'tmp',
    XDG_CONFIG_HOME: 'config', XDG_CACHE_HOME: 'cache', XDG_DATA_HOME: 'data',
    XDG_STATE_HOME: 'state' }).map(([key, value]) => [key, path.join(root, value)]));
  for (const dir of Object.values(dirs)) mkdirSync(dir, { recursive: true, mode: 0o700 });
  const password = randomBytes(32).toString('hex');
  const child = spawn(binary, ['serve', '--hostname', '127.0.0.1', '--port', '0'], {
    cwd: dirs.HOME, stdio: ['ignore', 'pipe', 'pipe'],
    env: { ...dirs, PATH: '/system/bin:/usr/bin:/bin', OPENCODE_DISABLE_AUTOUPDATE: '1',
      OPENCODE_DISABLE_MODELS_FETCH: '1', OPENCODE_SERVER_PASSWORD: password },
  });
  let closed = false;
  let stopping = false;
  const stop = () => {
    if (closed || stopping) return;
    stopping = true;
    child.kill('SIGTERM');
    const fallback = setTimeout(() => { if (!closed) child.kill('SIGKILL'); }, 2000);
    fallback.unref();
  };
  child.once('close', () => { closed = true; });
  const ready = new Promise((resolve, reject) => {
    let pending = '';
    const timer = setTimeout(() => { stop(); reject(new Error('OpenCode readiness timed out')); }, timeout);
    const finish = (error, port) => {
      clearTimeout(timer);
      child.stdout.off('data', onLine);
      if (error) reject(error);
      else resolve({ origin: `http://127.0.0.1:${port}`, authorization: 'Basic ' + Buffer.from(`opencode:${password}`).toString('base64') });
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
