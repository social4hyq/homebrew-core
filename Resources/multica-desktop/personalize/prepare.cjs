#!/usr/bin/env node
'use strict';

// The sandboxed desktop cannot reach ~/.multica or execute the multica CLI.
// The host bridge owns the pairing file; personalization only copies the
// existing pairing into the HAP. It must not start the bridge: that is an
// explicit lifecycle owned by `brew services start multica-desktop`.

const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('multica prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const absolute = (label, value) => {
  if (typeof value !== 'string' || !path.isAbsolute(value)) {
    throw new Error(`multica prepare: ${label} must be an absolute path`);
  }
  return value;
};
const configRoot = absolute('config_root', request.config_root);
const prefix = absolute('host.prefix', request.host?.prefix);
const bridge = path.join(prefix, 'opt', 'multica-desktop', 'libexec', 'multica-desktop-bridge');
if (!fs.existsSync(bridge)) {
  throw new Error(`multica prepare: missing host bridge ${bridge}`);
}

// --init-only creates/reuses desktop-bridge.json (0600) and never binds a port
// or starts a process. Keep the same config root as the service wrapper.
const init = spawnSync(bridge, ['--home', configRoot, '--init-only'], {
  encoding: 'utf8',
  timeout: 30_000,
  env: {
    ...process.env,
    HOME: request.host?.home || process.env.HOME || '',
    PATH: request.host?.path || process.env.PATH || '',
  },
});
if (init.error || init.status !== 0) {
  throw new Error(`multica prepare: cannot initialize bridge config: ${init.stderr || init.stdout || init.error?.message || init.status}`);
}

const configPath = path.join(configRoot, 'desktop-bridge.json');
const config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
if (!Number.isInteger(config.port) || config.port <= 0 || config.port > 65535 ||
    typeof config.secret !== 'string' || config.secret.length < 32) {
  throw new Error('multica prepare: invalid bridge pairing config');
}

// app.getAppPath() resolves to resources/resfile/resources/app in the HAP.
const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(appDir, 'desktop-bridge.json'), `${JSON.stringify(config)}\n`, { mode: 0o600 });
