'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const test = require('node:test');

const script = path.join(__dirname, '..', 'personalize', 'prepare.cjs');

test('injects the host CLI paths into a private app resource without credentials', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 't3-desktop-personalize-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const home = path.join(root, 'home');
  const prefix = path.join(root, 'brew');
  const cliPath = path.join(prefix, 'opt', 't3-code-cli', 'bin', 't3');
  const outputTree = path.join(root, 'output');
  fs.mkdirSync(path.dirname(cliPath), { recursive: true });
  fs.writeFileSync(cliPath, '#!/bin/sh\nexit 0\n', { mode: 0o755 });
  const request = {
    protocol_version: 1,
    variant: 'acl',
    config_root: path.join(root, 'config'),
    output_tree: outputTree,
    host: {
      home,
      prefix,
      path: `${prefix}/bin:/usr/bin:/bin`,
      xdg_config: path.join(home, '.config'),
      xdg_data: path.join(home, '.local', 'share'),
      xdg_state: '',
      t3code_home: path.join(home, 'custom-t3-home'),
    },
  };
  const requestPath = path.join(root, 'request.json');
  fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });

  const run = spawnSync(process.execPath, [script, '--protocol', '1', '--request', requestPath], {
    encoding: 'utf8',
  });

  assert.equal(run.status, 0, `${run.stderr}${run.stdout}`);
  const configPath = path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-config.json');
  const generated = JSON.parse(fs.readFileSync(configPath, 'utf8'));
  assert.equal(generated.home, home);
  assert.equal(generated.cliPath, cliPath);
  assert.equal(generated.env.T3CODE_HOME, request.host.t3code_home);
  assert.equal(generated.env.XDG_CONFIG_HOME, request.host.xdg_config);
  assert.equal(generated.env.PATH, `${prefix}/opt/node/bin:${request.host.path}`);
  assert.doesNotMatch(fs.readFileSync(configPath, 'utf8'), /token|secret/i);
});

test('does not personalize the basic variant with host access paths', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 't3-desktop-personalize-basic-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const outputTree = path.join(root, 'output');
  const requestPath = path.join(root, 'request.json');
  fs.writeFileSync(requestPath, JSON.stringify({
    protocol_version: 1,
    variant: 'basic',
    output_tree: outputTree,
    host: {},
  }));

  const run = spawnSync(process.execPath, [script, '--request', requestPath], { encoding: 'utf8' });

  assert.equal(run.status, 0, `${run.stderr}${run.stdout}`);
  assert.equal(fs.existsSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-config.json')), false);
});

test('fails closed when the installed t3-code-cli path is absent', (t) => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 't3-desktop-personalize-missing-'));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const requestPath = path.join(root, 'request.json');
  fs.writeFileSync(requestPath, JSON.stringify({
    protocol_version: 1,
    variant: 'acl',
    output_tree: path.join(root, 'output'),
    host: { home: path.join(root, 'home'), prefix: path.join(root, 'brew') },
  }));

  const run = spawnSync(process.execPath, [script, '--request', requestPath], { encoding: 'utf8' });

  assert.notEqual(run.status, 0);
  assert.match(run.stderr, /t3-code-cli is missing/);
});
