#!/usr/bin/env node
'use strict';

// Generate/reuse the host bridge pairing config and inject it into the HAP.
// Starting the bridge or changing shell configuration is NOT an installer
// responsibility: start the bridge explicitly (`herdr-bridge start`).
//
// The files land in `resources/resfile/`, which the system unpacks next to the
// installed module: the app reads them back by path (`Context.resourceDir`).
// rawfile cannot be used here — entries added to a built HAP after the fact are
// not served by the resource manager, so `getRawFileContentSync` fails at
// startup and the app would run without its bridge token.

const crypto = require('node:crypto');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('herdr prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const absolute = (label, value) => {
  if (typeof value !== 'string' || !path.isAbsolute(value)) {
    throw new Error(`herdr prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute('home', request.host?.home);
const configDir = path.join(home, '.config', 'herdr-app');
const configPath = path.join(configDir, 'bridge.conf');

function readConfig() {
  try {
    const values = {};
    for (const line of fs.readFileSync(configPath, 'utf8').split('\n')) {
      const text = line.trim();
      if (!text || text.startsWith('#') || !text.includes('=')) continue;
      const [key, ...rest] = text.split('=');
      values[key.trim()] = rest.join('=').trim();
    }
    const match = /^127\.0\.0\.1:(\d+)$/.exec(values.addr || '');
    const port = match ? Number(match[1]) : 0;
    const token = values.token || '';
    if (!port || port > 65535 || !/^[0-9a-f]{32,}$/i.test(token)) return null;
    return { port, token };
  } catch {
    return null;
  }
}

function writeConfig(config) {
  fs.mkdirSync(configDir, { recursive: true });
  try { fs.chmodSync(configDir, 0o700); } catch {}
  fs.writeFileSync(configPath, `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`, { mode: 0o600 });
  try { fs.chmodSync(configPath, 0o600); } catch {}
}

function bindablePort(port) {
  return new Promise((resolve) => {
    const server = net.createServer();
    server.once('error', () => resolve(false));
    server.listen(port, '127.0.0.1', () => server.close(() => resolve(true)));
  });
}

async function freePort(start) {
  for (let port = start; port <= Math.min(start + 49, 65535); port += 1) {
    if (await bindablePort(port)) return port;
  }
  throw new Error('herdr prepare: no free loopback port near ' + start);
}

(async () => {
  const config = readConfig() || { port: await freePort(8765), token: crypto.randomBytes(32).toString('hex') };
  writeConfig(config);

  const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
  fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(appDir, 'bridge.conf'),
    `addr=127.0.0.1:${config.port}\ntoken=${config.token}\n`, { mode: 0o600 });
  fs.writeFileSync(path.join(appDir, 'host-home'), `${home}\n`);
})().catch((error) => {
  process.stderr.write(`herdr prepare: ${error.message}\n`);
  process.exit(1);
});
