'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.HERDR_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'HERDR_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const tmp = fs.mkdtempSync(path.join(testRoot, 'herdr-personalize-'));
const home = path.join(tmp, 'home');
fs.mkdirSync(home, { recursive: true });
const outputTree = path.join(tmp, 'output');
const request = {
  protocol_version: 1,
  config_root: path.join(tmp, 'config'),
  output_tree: outputTree,
  host: {
    home,
    prefix,
    path: `${prefix}/bin:/usr/bin:/bin`,
    xdg_config: '',
    xdg_data: '',
    xdg_state: '',
  },
};
const requestPath = path.join(tmp, 'request.json');
fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });

const personalizer = path.join(prefix, 'opt', 'herdr-app-desktop', 'share', 'herdr-app-desktop', 'ohos', 'personalize', 'prepare.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');
const run = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: home, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
});
assert.equal(run.status, 0, run.stderr + run.stdout);

const hostConfig = fs.readFileSync(path.join(home, '.config', 'herdr-app', 'bridge.conf'), 'utf8');
const injected = fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'bridge.conf'), 'utf8');
assert.equal(injected, hostConfig);
assert.match(hostConfig, /^addr=127\.0\.0\.1:\d+$/m);
assert.match(hostConfig, /^token=[0-9a-f]{64}$/m);
assert.equal(fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-home'), 'utf8'), `${home}\n`);
assert.equal(fs.existsSync(path.join(home, '.zshrc')), false, 'personalization must not modify shell config');

fs.rmSync(tmp, { recursive: true, force: true });
