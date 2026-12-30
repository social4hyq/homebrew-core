#!/usr/bin/env node
'use strict';

// The HAP bundles native-preload.cjs, node.bin and the Orca runtime tree; the
// shell always runs embedded. Do not require or point at a host brew `orca`.
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('orca prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true });
fs.writeFileSync(path.join(appDir, 'config.json'), JSON.stringify({ embedded: true }) + '\n');
