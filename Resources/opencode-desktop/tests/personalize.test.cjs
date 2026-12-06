'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.OPENCODE_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'OPENCODE_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const tmp = fs.mkdtempSync(path.join(testRoot, 'opencode-personalize-'));
const bin = path.join(tmp, 'bin');
fs.mkdirSync(bin, { recursive: true });
const cli = path.join(bin, 'opencode');
fs.writeFileSync(cli, '#!/bin/sh\nexit 0\n');
fs.chmodSync(cli, 0o755);

const outputTree = path.join(tmp, 'output');
const request = {
  protocol_version: 1,
  variant: 'acl',
  config_root: path.join(tmp, 'config'),
  output_tree: outputTree,
  host: {
    home: tmp,
    prefix,
    path: `${bin}:${prefix}/bin:/usr/bin:/bin`,
    xdg_config: '/test/config',
    xdg_data: '/test/data',
    xdg_state: '/test/state',
    tmpdir: '/test/tmp',
  },
};
const requestPath = path.join(tmp, 'request.json');
fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });

const personalizer = path.join(prefix, 'opt', 'opencode-desktop', 'share', 'opencode-desktop', 'ohos', 'personalize.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');
const run = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: tmp, PATH: `${bin}:${process.env.PATH || ''}` },
});
assert.equal(run.status, 0, run.stderr + run.stdout);

const configPath = path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'config.json');
const config = JSON.parse(fs.readFileSync(configPath, 'utf8'));
assert.equal(config.opencode, cli);
assert.equal(config.host.home, tmp);
assert.equal(config.host.xdgConfig, '/test/config');
assert.equal(config.host.tmpdir, '/test/tmp');

fs.rmSync(tmp, { recursive: true, force: true });
