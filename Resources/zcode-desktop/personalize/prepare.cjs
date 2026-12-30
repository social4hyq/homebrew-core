#!/usr/bin/env node
'use strict';

// The HAP bundles bun.bin and the zcode tree, so every variant runs the embedded
// server. Keep config.json free of host Homebrew launcher paths and do not write
// host state files for a host launcher.
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('zcode prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true });
fs.writeFileSync(path.join(appDir, 'config.json'), JSON.stringify({ port: 0 }) + '\n');
