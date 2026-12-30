#!/usr/bin/env node
'use strict';

// Inject host-home into the HAP so the app points HERDR_APP_HOME at
// `<home>/.config/herdr-app`. By default the HAP runs its bundled herdr-core;
// only write the harbor-core marker when HERDR_APP_HARBOR_BRIDGE=1 explicitly
// opts into a host Harbor-supervised core.
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('herdr prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const home = request.host?.home;
if (typeof home !== 'string' || !path.isAbsolute(home)) {
  throw new Error('herdr prepare: home must be an absolute path');
}

const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(appDir, 'host-home'), `${home}\n`);
if (process.env.HERDR_APP_HARBOR_BRIDGE === '1') {
  fs.writeFileSync(path.join(appDir, 'harbor-core'), '1\n');
}
