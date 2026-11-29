#!/usr/bin/env node
'use strict';

// The sandboxed ChatGPT shell cannot discover the host's HOME, Node or native
// addons. Write stable opt paths and the real host environment into the HAP at
// install time; the static host.json in the bottle only carries vendor config.

const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('codex prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const absolute = (label, value) => {
  if (typeof value !== 'string' || !path.isAbsolute(value)) {
    throw new Error(`codex prepare: ${label} must be an absolute path`);
  }
  return value;
};
const home = absolute('host.home', request.host?.home);
const prefix = absolute('host.prefix', request.host?.prefix);

const config = {
  hostHome: home,
  codexCli: path.join(prefix, 'opt', 'codex', 'bin', 'codex'),
  nodeCli: path.join(prefix, 'opt', 'node', 'bin', 'node'),
  nodePtyDir: path.join(prefix, 'opt', 'codex-desktop', 'libexec', 'node-pty'),
  path: `${prefix}/bin:${prefix}/sbin:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`,
};
for (const [label, file] of [['codexCli', config.codexCli], ['nodeCli', config.nodeCli]]) {
  if (!fs.existsSync(file)) throw new Error(`codex prepare: missing ${label} ${file}`);
}
if (!fs.existsSync(path.join(config.nodePtyDir, 'build', 'Release', 'pty.node'))) {
  throw new Error(`codex prepare: missing node-pty addon ${config.nodePtyDir}`);
}

const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(appDir, 'host-install.json'), `${JSON.stringify(config)}\n`, { mode: 0o600 });
