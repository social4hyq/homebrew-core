// Loopback bridge that lets the language server's xdg-open call Electron's
// shell.openExternal in the app process, avoiding any external shell/browser dependency.
const http = require('node:http');
const crypto = require('node:crypto');
const path = require('node:path');

const MAX_URL_BYTES = 16 * 1024;

function parseHttpUrl(raw) {
  if (typeof raw !== 'string') return null;
  const value = raw.trim();
  if (Buffer.byteLength(value, 'utf8') > MAX_URL_BYTES) return null;
  try {
    const parsed = new URL(value);
    return parsed.protocol === 'http:' || parsed.protocol === 'https:' ? value : null;
  } catch (_) {
    return null;
  }
}

function createBrowserBridge(openExternal, log = () => {}) {
  return new Promise((resolve, reject) => {
    const token = crypto.randomBytes(24).toString('hex');
    let port = 0;
    const server = http.createServer((req, res) => {
      const reply = (code) => {
        if (res.destroyed) return;
        res.writeHead(code, { 'Content-Type': 'application/json' });
        res.end(code === 204 ? undefined : JSON.stringify({ ok: code === 204 }));
      };
      if (req.method !== 'POST' || req.url !== '/open') {
        reply(404);
        return;
      }
      if (req.headers.host !== `127.0.0.1:${port}` || req.headers.authorization !== `Bearer ${token}`) {
        reply(401);
        return;
      }
      const chunks = [];
      let total = 0;
      req.on('data', (chunk) => {
        total += chunk.length;
        if (total > MAX_URL_BYTES) {
          req.destroy();
          return;
        }
        chunks.push(chunk);
      });
      req.on('end', async () => {
        const url = parseHttpUrl(Buffer.concat(chunks).toString('utf8'));
        if (!url) {
          reply(400);
          return;
        }
        try {
          await openExternal(url);
          reply(204);
        } catch (error) {
          try { log(`openExternal failed: ${error && error.message ? error.message : error}`); } catch (_) {}
          reply(502);
        }
      });
      req.on('error', () => {});
    });
    server.on('error', (error) => {
      try { log(`browser bridge error: ${error.message}`); } catch (_) {}
    });
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      port = server.address().port;
      server.unref();
      resolve({
        port,
        token,
        baseUrl: `http://127.0.0.1:${port}`,
        close: () => new Promise((done) => server.close(() => done())),
      });
    });
  });
}

function writeXdgOpenShim(fsModule, binDir, bridge, curlPath = '/usr/bin/curl') {
  fsModule.mkdirSync(binDir, { recursive: true, mode: 0o700 });
  const file = path.join(binDir, 'xdg-open');
  const lines = [
    '#!/bin/sh',
    '# Forward OAuth browser URLs to Hybrora AGY\'s Electron shell.openExternal bridge.',
    '[ $# -ge 1 ] || exit 2',
    'url=$1',
    'case "$url" in',
    '  http://*|https://*) ;;',
    '  *) exit 2 ;;',
    'esac',
    `exec ${curlPath} -fsS --max-time 20 -X POST -H 'Authorization: Bearer ${bridge.token}' -H 'Content-Type: text/plain' --data-binary "$url" '${bridge.baseUrl}/open' >/dev/null 2>&1`,
    '',
  ];
  fsModule.writeFileSync(file, lines.join('\n'), { mode: 0o700 });
  fsModule.chmodSync(file, 0o700);
  return file;
}

module.exports = { createBrowserBridge, writeXdgOpenShim, parseHttpUrl };
