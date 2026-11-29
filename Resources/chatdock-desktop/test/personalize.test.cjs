'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.CHATDOCK_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'CHATDOCK_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const tmp = fs.mkdtempSync(path.join(testRoot, 'chatdock-personalize-'));
const outputTree = path.join(tmp, 'output');
const request = {
  protocol_version: 1,
  config_root: path.join(tmp, 'config'),
  output_tree: outputTree,
  host: {
    home: tmp,
    prefix,
    path: `${prefix}/bin:/usr/bin:/bin`,
    xdg_config: '',
    xdg_data: '',
    xdg_state: '',
  },
};
const requestPath = path.join(tmp, 'request.json');
fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });

const personalizer = path.join(prefix, 'opt', 'chatdock-desktop', 'share', 'chatdock-desktop', 'ohos', 'personalize', 'prepare.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');
const run = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: tmp, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
});
assert.equal(run.status, 0, run.stderr + run.stdout);

const config = JSON.parse(fs.readFileSync(
  path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-install.json'), 'utf8',
));
assert.equal(config.hostHome, tmp);
assert.equal(config.nodeCli, path.join(prefix, 'opt', 'node', 'bin', 'node'));
assert.equal(config.nodePtyDir, path.join(prefix, 'opt', 'chatdock-desktop', 'libexec', 'node-pty'));
assert.ok(fs.existsSync(path.join(config.nodePtyDir, 'build', 'Release', 'pty.node')));

fs.rmSync(tmp, { recursive: true, force: true });
