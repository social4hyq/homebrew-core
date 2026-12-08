'use strict';

const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) throw new Error('brewui prepare: missing --request');
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const home = request.host?.home;
if (typeof home !== 'string' || !path.isAbsolute(home)) throw new Error('brewui prepare: invalid host home');

const config = path.join(home, '.config', 'brewui-host');
fs.mkdirSync(config, { recursive: true, mode: 0o700 });
const tokenFile = path.join(config, 'token');
try {
  fs.writeFileSync(tokenFile, `${crypto.randomBytes(32).toString('hex')}\n`, { mode: 0o600, flag: 'wx' });
} catch (error) {
  if (error.code !== 'EEXIST') throw error;
}
let token = fs.readFileSync(tokenFile, 'utf8').trim();
const wait = new Int32Array(new SharedArrayBuffer(4));
for (let attempt = 0; !token && attempt < 5; attempt++) {
  Atomics.wait(wait, 0, 0, 20);
  token = fs.readFileSync(tokenFile, 'utf8').trim();
}
if (!/^[0-9a-f]{64}$/.test(token)) throw new Error('brewui prepare: invalid host token');
const output = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(output, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(output, 'brewui-host-token'), `${token}\n`, { mode: 0o600 });
