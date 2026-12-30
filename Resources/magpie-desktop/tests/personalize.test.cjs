'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.MAGPIE_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'MAGPIE_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const personalizer = path.join(prefix, 'opt', 'magpie-desktop', 'share', 'magpie-desktop', 'ohos', 'personalize', 'prepare.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');

function render(variant) {
  const tmp = fs.mkdtempSync(path.join(testRoot, `magpie-personalize-${variant}-`));
  const outputTree = path.join(tmp, 'output');
  const request = {
    protocol_version: 1,
    variant,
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
  const run = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
    encoding: 'utf8',
    env: { ...process.env, HOME: tmp, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
  });
  assert.equal(run.status, 0, run.stderr + run.stdout);
  const config = JSON.parse(fs.readFileSync(
    path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'config.json'), 'utf8',
  ));
  fs.rmSync(tmp, { recursive: true, force: true });
  return config;
}

const basic = render('basic');
assert.equal(basic.backend, false, 'basic must not inject a host backend');
const acl = render('acl');
assert.equal(acl.embedded, true, 'acl must run the bundled magpie.bin');
assert.equal(acl.backend, undefined, 'acl must not inject a host backend path');
