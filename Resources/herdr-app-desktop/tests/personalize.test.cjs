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
const hookPaths = [
  path.join(home, '.codex', 'herdr-agent-state.sh'),
  path.join(home, '.claude', 'hooks', 'herdr-agent-state.sh'),
  path.join(home, '.kimi-code', 'hooks', 'herdr-agent-state.sh'),
  path.join(home, '.gemini', 'config', 'hooks', 'herdr-agent-state.sh'),
];
for (const hook of hookPaths) {
  fs.mkdirSync(path.dirname(hook), { recursive: true });
  fs.writeFileSync(hook, '#!/bin/sh\n# previous herdr integration\n');
}
const codexConfig = path.join(home, '.codex', 'hooks.json');
const claudeConfig = path.join(home, '.claude', 'settings.json');
fs.writeFileSync(codexConfig, JSON.stringify({
  hooks: {
    SessionStart: [
      { hooks: [{ type: 'command', command: "bash 'hook' session" }] },
      { hooks: [{ type: 'command', command: 'exec python3 /data/herdr-core/report-session.py codex' }] },
    ],
    Stop: [{ hooks: [{ type: 'command', command: 'echo keep' }] }],
  },
}, null, 2));
fs.writeFileSync(claudeConfig, JSON.stringify({
  hooks: {
    SessionStart: [
      { matcher: '^(startup|resume)$', hooks: [{ type: 'command', command: "bash 'hook' session" }] },
      { hooks: [{ type: 'command', command: 'exec python3 /data/herdr-core/report-session.py claude' }] },
    ],
  },
}, null, 2));
const outputTree = path.join(tmp, 'output');
const request = {
  protocol_version: 1,
  variant: 'acl',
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

assert.equal(fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-home'), 'utf8'), `${home}\n`);
assert.equal(fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'harbor-core'), 'utf8'), '1\n');
assert.equal(fs.existsSync(path.join(home, '.zshrc')), false, 'personalization must not modify shell config');

const reporter = path.join(home, '.config', 'herdr-app', 'agent-resume.py');
const supervisor = path.join(home, '.config', 'herdr-app', 'agent-supervisor.py');
assert.ok(fs.existsSync(reporter), 'personalization installs the shared resume reporter');
assert.ok(fs.existsSync(supervisor), 'personalization installs the agent supervisor');
for (const name of ['codex', 'claude', 'kimi', 'agy', 'dsh']) {
  const wrapper = path.join(home, 'usr', 'local', 'bin', name);
  assert.match(fs.readFileSync(wrapper, 'utf8'), /herdr-app-agent-wrapper/);
  assert.match(fs.readFileSync(wrapper, 'utf8'), /agent-supervisor\.py/);
}
for (const hook of hookPaths) {
  assert.match(fs.readFileSync(hook, 'utf8'), /managed by herdr-app resume integration/);
  assert.equal(fs.readFileSync(`${hook}.herdr-tui`, 'utf8'), '#!/bin/sh\n# previous herdr integration\n');
}
assert.match(fs.readFileSync(hookPaths[3], 'utf8'), /printf '\{\}\\n'/);

for (const file of [codexConfig, claudeConfig]) {
  const cleaned = fs.readFileSync(file, 'utf8');
  assert.doesNotMatch(cleaned, /report-session\.py/);
  assert.match(fs.readFileSync(`${file}.herdr-app.bak`, 'utf8'), /report-session\.py/);
}
const cleanedCodex = JSON.parse(fs.readFileSync(codexConfig, 'utf8'));
const cleanedClaude = JSON.parse(fs.readFileSync(claudeConfig, 'utf8'));
assert.equal(cleanedCodex.hooks.SessionStart.length, 1);
assert.equal(cleanedCodex.hooks.Stop.length, 1);
assert.equal(cleanedClaude.hooks.SessionStart.length, 1);
assert.equal(cleanedClaude.hooks.SessionStart[0].matcher, '^(startup|resume)$');

// Re-running personalization keeps the original TUI backup instead of replacing it with our wrapper,
// and never overwrites a command that is not one of our wrappers.
fs.writeFileSync(`${hookPaths[0]}.herdr-tui`, '#!/bin/sh\n# original TUI hook\n');
const foreign = path.join(home, 'usr', 'local', 'bin', 'agy');
fs.writeFileSync(foreign, '#!/bin/sh\n# user command\n', { mode: 0o755 });
fs.writeFileSync(requestPath, JSON.stringify(request), { mode: 0o600 });
const again = spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: home, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
});
assert.equal(again.status, 0, again.stderr + again.stdout);
assert.equal(fs.readFileSync(`${hookPaths[0]}.herdr-tui`, 'utf8'), '#!/bin/sh\n# original TUI hook\n');
assert.equal(fs.readFileSync(foreign, 'utf8'), '#!/bin/sh\n# user command\n');
assert.match(fs.readFileSync(path.join(home, 'usr', 'local', 'bin', 'codex'), 'utf8'), /herdr-app-agent-wrapper/);

fs.rmSync(tmp, { recursive: true, force: true });
