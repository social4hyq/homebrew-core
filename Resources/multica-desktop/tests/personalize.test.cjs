'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.MULTICA_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'MULTICA_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const tmp = fs.mkdtempSync(path.join(testRoot, 'multica-personalize-'));
const configRoot = path.join(tmp, 'config');
const outputTree = path.join(tmp, 'output');
fs.mkdirSync(configRoot, { recursive: true });

const request = {
  protocol_version: 1,
  config_root: configRoot,
  output_tree: outputTree,
  host: {
    home: tmp,
    prefix,
    path: process.env.PATH || '',
    xdg_config: '',
    xdg_data: '',
    xdg_state: '',
  },
};
const requestPath = path.join(tmp, 'request.json');
fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });

const personalizer = path.join(prefix, 'opt', 'multica-desktop', 'share', 'multica-desktop', 'ohos', 'personalize', 'prepare.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');
const run = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: tmp, PATH: prefix + '/bin:' + (process.env.PATH || '') },
});
assert.equal(run.status, 0, run.stderr + run.stdout);

const hostConfig = JSON.parse(fs.readFileSync(path.join(configRoot, 'desktop-bridge.json'), 'utf8'));
assert.ok(Number.isInteger(hostConfig.port) && hostConfig.port > 0 && hostConfig.port < 65536);
assert.ok(typeof hostConfig.secret === 'string' && hostConfig.secret.length >= 32);

const injected = JSON.parse(fs.readFileSync(
  path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'desktop-bridge.json'), 'utf8',
));
assert.deepEqual(injected, hostConfig);

// The personalizer must not leave a listener behind.
const bridge = path.join(prefix, 'opt', 'multica-desktop', 'libexec', 'multica-desktop-bridge');
const check = spawnSync(bridge, ['--home', configRoot, '--check'], { encoding: 'utf8', timeout: 5000 });
assert.notEqual(check.status, 0, 'personalization must not start the bridge');

fs.rmSync(tmp, { recursive: true, force: true });
