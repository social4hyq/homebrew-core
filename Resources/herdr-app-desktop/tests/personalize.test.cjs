'use strict';

const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');

const testRoot = process.env.HERDR_TEST_TMP;
const prefix = process.env.HOMEBREW_PREFIX;
assert.ok(testRoot, 'HERDR_TEST_TMP is required');
assert.ok(prefix, 'HOMEBREW_PREFIX is required');

const tmp = fs.mkdtempSync(path.join(testRoot, 'herdr-personalize-'));
const home = path.join(tmp, 'home');
fs.mkdirSync(home, { recursive: true });
const resources = path.resolve(__dirname, '..');
const legacyMarker = '# managed by herdr-app resume integration';
const sharedHooks = [
  [path.join(home, '.codex', 'herdr-agent-state.sh'), '#!/bin/sh\n# previous codex TUI integration\n'],
  [path.join(home, '.claude', 'hooks', 'herdr-agent-state.sh'), '#!/bin/sh\n# previous claude TUI integration\n'],
  [path.join(home, '.kimi-code', 'hooks', 'herdr-agent-state.sh'), '#!/bin/sh\n# previous kimi TUI integration\n'],
  [path.join(home, '.gemini', 'config', 'hooks', 'herdr-agent-state.sh'), '#!/bin/sh\n# previous agy TUI integration\n'],
];
for (const [hook, original] of sharedHooks) {
  fs.mkdirSync(path.dirname(hook), { recursive: true });
  fs.writeFileSync(hook, `#!/bin/sh\n${legacyMarker}\n`);
  fs.writeFileSync(`${hook}.herdr-tui`, original);
  fs.chmodSync(`${hook}.herdr-tui`, 0o755);
}

const codexConfig = path.join(home, '.codex', 'hooks.json');
const codexToml = path.join(home, '.codex', 'config.toml');
const claudeConfig = path.join(home, '.claude', 'settings.json');
const agyHooks = path.join(home, '.gemini', 'config', 'hooks.json');
const kimiConfig = path.join(home, '.kimi-code', 'config.toml');
const opencodeDir = path.join(home, '.config', 'opencode');
fs.mkdirSync(path.dirname(claudeConfig), { recursive: true });
fs.mkdirSync(path.dirname(agyHooks), { recursive: true });
fs.mkdirSync(opencodeDir, { recursive: true });

fs.writeFileSync(codexConfig, JSON.stringify({
  hooks: {
    SessionStart: [
      { hooks: [{ type: 'command', command: "bash 'tui' session", timeout: 10 }] },
      { hooks: [{ type: 'command', command: 'exec python3 /data/herdr-core/report-session.py codex' }] },
    ],
    Stop: [{ hooks: [{ type: 'command', command: 'echo keep' }] }],
  },
}, null, 2));
fs.writeFileSync(codexToml, [
  'model = "gpt-6.2-sol"',
  '[features]',
  'hooks = false',
  '',
  '[hooks.state]',
  '[hooks.state."keep"]',
  'enabled = true',
  'trusted_hash = "sha256:keep"',
  '',
].join('\n'));
fs.writeFileSync(claudeConfig, JSON.stringify({
  model: 'keep-me',
  hooks: {
    SessionStart: [
      { matcher: '^(startup|resume)$', hooks: [{ type: 'command', command: "bash 'hook' session" }] },
      { hooks: [{ type: 'command', command: 'exec python3 /data/herdr-core/report-session.py claude' }] },
    ],
  },
}, null, 2));
fs.writeFileSync(agyHooks, JSON.stringify({
  herdr: { PreInvocation: [{ command: "bash 'tui' session", timeout: 10, type: 'command' }] },
  'orca-status': { PostInvocation: [{ command: '/bin/true orca', timeout: 10, type: 'command' }] },
}, null, 2));
fs.writeFileSync(kimiConfig, [
  'model = "kimi"',
  '',
  '[[hooks]]',
  'event = "UserPromptSubmit"',
  'command = "echo keep"',
  'timeout = 10',
  '',
  '# >>> herdr kimi integration',
  '[[hooks]]',
  'event = "SessionStart"',
  'command = "bash \'tui\' session"',
  'timeout = 10',
  '# <<< herdr kimi integration',
  '',
].join('\n'));
fs.writeFileSync(path.join(opencodeDir, 'cli.json'), JSON.stringify({
  theme: { mode: 'light' },
  plugins: ['./herdr-opencode'],
}, null, 2));
fs.writeFileSync(path.join(opencodeDir, 'tui.jsonc'), JSON.stringify({
  plugin: ['./herdr-tui-session.js'],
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

const personalizer = process.env.HERDR_PREPARE
  || path.join(prefix, 'opt', 'herdr-app-desktop', 'share', 'herdr-app-desktop', 'ohos', 'personalize', 'prepare.cjs');
const node = path.join(prefix, 'opt', 'node', 'bin', 'node');
const python = fs.existsSync(path.join(prefix, 'bin', 'python3')) ? path.join(prefix, 'bin', 'python3') : 'python3';
const runPrepare = () => spawnSync(node, [personalizer, '--protocol', '1', '--request', requestPath], {
  encoding: 'utf8',
  env: { ...process.env, HOME: home, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
});
const runSupervisorEnsure = () => spawnSync(python, [path.join(home, '.config', 'herdr-app', 'agent-supervisor.py'), '--ensure'], {
  encoding: 'utf8',
  env: { ...process.env, HOME: home, PATH: `${prefix}/bin:${process.env.PATH || ''}` },
});
const codexHash = (command) => {
  const identity = JSON.stringify({
    event_name: 'session_start',
    hooks: [{ async: false, command, timeout: 10, type: 'command' }],
  });
  return `sha256:${crypto.createHash('sha256').update(identity).digest('hex')}`;
};
const findEntry = (entries, script) => entries.find((entry) => JSON.stringify(entry).includes(script));
const entryIndex = (entries, script) => entries.findIndex((entry) => JSON.stringify(entry).includes(script));

let run = runPrepare();
assert.equal(run.status, 0, run.stderr + run.stdout);

assert.equal(fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'host-home'), 'utf8'), `${home}\n`);
assert.equal(fs.readFileSync(path.join(outputTree, 'resources', 'resfile', 'resources', 'app', 'harbor-core'), 'utf8'), '1\n');
assert.equal(fs.existsSync(path.join(home, '.zshrc')), false, 'personalization must not modify shell config');

const reporter = path.join(home, '.config', 'herdr-app', 'agent-resume.py');
const supervisor = path.join(home, '.config', 'herdr-app', 'agent-supervisor.py');
assert.ok(fs.existsSync(reporter), 'personalization installs the shared resume reporter');
assert.ok(fs.existsSync(supervisor), 'personalization installs the agent supervisor');
for (const name of ['codex', 'claude', 'kimi', 'agy', 'dsh', 'opencode']) {
  const wrapper = path.join(home, 'usr', 'local', 'bin', name);
  assert.match(fs.readFileSync(wrapper, 'utf8'), /herdr-app-agent-wrapper/);
  assert.match(fs.readFileSync(wrapper, 'utf8'), /agent-supervisor\.py/);
}

const scriptFor = (agent) => path.join(home, '.config', 'herdr-app', 'agent-hooks', `${agent}.sh`);
const hookCommand = (agent) => `bash '${scriptFor(agent)}' session`;
for (const agent of ['claude', 'codex', 'antigravity', 'kimi']) {
  const script = scriptFor(agent);
  assert.ok(fs.existsSync(script), `independent ${agent} hook script exists`);
  const content = fs.readFileSync(script, 'utf8');
  assert.match(content, /managed by herdr-app \(agent-hooks\)/);
  assert.match(content, /agent-resume\.py/);
  assert.equal(fs.statSync(script).mode & 0o111, 0o111);
}
assert.match(fs.readFileSync(scriptFor('antigravity'), 'utf8'), /printf '\{\}\\n'/);

// The old shared wrappers are restored to the original herdr CLI scripts.
for (const [hook, original] of sharedHooks) {
  assert.equal(fs.readFileSync(hook, 'utf8'), original);
  assert.equal(fs.readFileSync(`${hook}.herdr-tui`, 'utf8'), original);
}

for (const file of [codexConfig, claudeConfig]) {
  const cleaned = fs.readFileSync(file, 'utf8');
  assert.doesNotMatch(cleaned, /report-session\.py/);
  assert.match(fs.readFileSync(`${file}.herdr-app.bak`, 'utf8'), /report-session\.py/);
}
const cleanedCodex = JSON.parse(fs.readFileSync(codexConfig, 'utf8'));
const cleanedClaude = JSON.parse(fs.readFileSync(claudeConfig, 'utf8'));
assert.equal(cleanedClaude.model, 'keep-me');
assert.equal(cleanedClaude.hooks.SessionStart.length, 2);
assert.ok(findEntry(cleanedClaude.hooks.SessionStart, "bash 'hook' session"));
const claudeOurs = findEntry(cleanedClaude.hooks.SessionStart, scriptFor('claude'));
assert.equal(claudeOurs.hooks[0].command, hookCommand('claude'));
assert.equal(claudeOurs.hooks[0].timeout, 10);

assert.equal(cleanedCodex.hooks.SessionStart.length, 2);
assert.ok(findEntry(cleanedCodex.hooks.SessionStart, "bash 'tui' session"));
assert.deepEqual(cleanedCodex.hooks.Stop, [{ hooks: [{ type: 'command', command: 'echo keep' }] }]);
const codexOurs = findEntry(cleanedCodex.hooks.SessionStart, scriptFor('codex'));
assert.equal(codexOurs.hooks[0].command, hookCommand('codex'));
const codexIndex = entryIndex(cleanedCodex.hooks.SessionStart, scriptFor('codex'));
const codexTomlText = fs.readFileSync(codexToml, 'utf8');
assert.match(codexTomlText, /\[features\]\nhooks = true\n/);
assert.match(codexTomlText, /\[hooks\.state\."keep"\]\nenabled = true\ntrusted_hash = "sha256:keep"\n/);
const trustHeader = `[hooks.state.${JSON.stringify(`${codexConfig}:session_start:${codexIndex}:0`)}]`;
assert.ok(codexTomlText.includes(`${trustHeader}\nenabled = true\ntrusted_hash = "${codexHash(hookCommand('codex'))}"\n`), codexTomlText);

const cleanedAgy = JSON.parse(fs.readFileSync(agyHooks, 'utf8'));
assert.ok(cleanedAgy.herdr);
assert.ok(cleanedAgy['orca-status']);
assert.equal(cleanedAgy['herdr-app'].PreInvocation[0].command, hookCommand('antigravity'));
assert.equal(cleanedAgy['herdr-app'].PreInvocation[0].timeout, 10);
assert.equal(cleanedAgy['herdr-app'].PreInvocation[0].type, 'command');

const cleanedKimi = fs.readFileSync(kimiConfig, 'utf8');
assert.match(cleanedKimi, /command = "echo keep"/);
assert.match(cleanedKimi, /# >>> herdr kimi integration/);
assert.match(cleanedKimi, /# >>> herdr-app kimi resume hook >>>/);
assert.ok(cleanedKimi.includes(JSON.stringify(hookCommand('kimi'))));
assert.ok(cleanedKimi.indexOf('herdr-app kimi resume hook >>>') < cleanedKimi.indexOf('# >>> herdr kimi integration'));

const opencodeCli = JSON.parse(fs.readFileSync(path.join(opencodeDir, 'cli.json'), 'utf8'));
assert.ok(opencodeCli.plugins.includes('./herdr-opencode'));
assert.ok(opencodeCli.plugins.includes('./herdr-core-resume'));
const opencodeTui = JSON.parse(fs.readFileSync(path.join(opencodeDir, 'tui.jsonc'), 'utf8'));
assert.ok(opencodeTui.plugin.includes('./herdr-tui-session.js'));
assert.ok(opencodeTui.plugin.includes('./herdr-core-resume.js'));
assert.equal(
  fs.readFileSync(path.join(opencodeDir, 'herdr-core-resume.js'), 'utf8'),
  fs.readFileSync(path.join(resources, 'personalize', 'opencode', 'herdr-core-resume.js'), 'utf8'),
);
assert.match(fs.readFileSync(path.join(opencodeDir, 'herdr-core-resume.js'), 'utf8'), /'--standalone', '--session'/);
assert.equal(
  fs.readFileSync(path.join(opencodeDir, 'herdr-core-resume', 'tui.js'), 'utf8'),
  fs.readFileSync(path.join(resources, 'personalize', 'opencode', 'herdr-core-resume', 'tui.js'), 'utf8'),
);
assert.ok(fs.existsSync(path.join(home, '.config', 'herdr-app', 'opencode', 'herdr-core-resume.js')));

// Re-running personalization is idempotent, keeps the original TUI backup and
// never overwrites a command that is not one of our wrappers.
const tracked = [codexConfig, codexToml, claudeConfig, agyHooks, kimiConfig,
  path.join(opencodeDir, 'cli.json'), path.join(opencodeDir, 'tui.jsonc')];
const firstPass = tracked.map((file) => fs.readFileSync(file, 'utf8'));
const foreign = path.join(home, 'usr', 'local', 'bin', 'agy');
fs.writeFileSync(foreign, '#!/bin/sh\n# user command\n', { mode: 0o755 });
run = runPrepare();
assert.equal(run.status, 0, run.stderr + run.stdout);
assert.deepEqual(tracked.map((file) => fs.readFileSync(file, 'utf8')), firstPass);
assert.equal(fs.readFileSync(foreign, 'utf8'), '#!/bin/sh\n# user command\n');
assert.equal(fs.readFileSync(path.join(home, 'usr', 'local', 'bin', 'claude'), 'utf8').includes('herdr-app-agent-wrapper'), true);

// Simulate a herdr CLI integration install rewriting the shared script and
// losing our private entries/files. The supervisor self-heals on the next
// agent launch, without touching the TUI entries.
fs.writeFileSync(sharedHooks[0][0], '#!/bin/sh\n# rewritten by herdr integration install\n');
const damagedClaude = JSON.parse(fs.readFileSync(claudeConfig, 'utf8'));
damagedClaude.hooks.SessionStart = damagedClaude.hooks.SessionStart.filter((entry) => !JSON.stringify(entry).includes(scriptFor('claude')));
fs.writeFileSync(claudeConfig, `${JSON.stringify(damagedClaude, null, 2)}\n`);
const damagedCodex = JSON.parse(fs.readFileSync(codexConfig, 'utf8'));
damagedCodex.hooks.SessionStart = damagedCodex.hooks.SessionStart.filter((entry) => !JSON.stringify(entry).includes(scriptFor('codex')));
fs.writeFileSync(codexConfig, `${JSON.stringify(damagedCodex, null, 2)}\n`);
const damagedAgy = JSON.parse(fs.readFileSync(agyHooks, 'utf8'));
delete damagedAgy['herdr-app'];
damagedAgy.herdr = { PreInvocation: [{ command: "bash 'new tui' session", timeout: 10, type: 'command' }] };
fs.writeFileSync(agyHooks, `${JSON.stringify(damagedAgy, null, 2)}\n`);
let damagedKimi = fs.readFileSync(kimiConfig, 'utf8');
damagedKimi = damagedKimi.replace(/^# >>> herdr-app kimi resume hook >>>\n[\s\S]*?^# <<< herdr-app kimi resume hook <<<\n?/m, '');
assert.doesNotMatch(damagedKimi, /herdr-app kimi resume hook/);
fs.writeFileSync(kimiConfig, damagedKimi);
fs.rmSync(path.join(opencodeDir, 'herdr-core-resume.js'));
const damagedCli = JSON.parse(fs.readFileSync(path.join(opencodeDir, 'cli.json'), 'utf8'));
damagedCli.plugins = damagedCli.plugins.filter((item) => item !== './herdr-core-resume');
fs.writeFileSync(path.join(opencodeDir, 'cli.json'), `${JSON.stringify(damagedCli, null, 2)}\n`);
const damagedTui = JSON.parse(fs.readFileSync(path.join(opencodeDir, 'tui.jsonc'), 'utf8'));
damagedTui.plugin = damagedTui.plugin.filter((item) => item !== './herdr-core-resume.js');
fs.writeFileSync(path.join(opencodeDir, 'tui.jsonc'), `${JSON.stringify(damagedTui, null, 2)}\n`);

const beforeEnsure = fs.readFileSync(codexToml, 'utf8');
const ensure = runSupervisorEnsure();
assert.equal(ensure.status, 0, ensure.stderr + ensure.stdout);

const healedClaude = JSON.parse(fs.readFileSync(claudeConfig, 'utf8'));
assert.ok(findEntry(healedClaude.hooks.SessionStart, scriptFor('claude')));
assert.equal(healedClaude.hooks.SessionStart.length, 2);
const healedCodex = JSON.parse(fs.readFileSync(codexConfig, 'utf8'));
assert.ok(findEntry(healedCodex.hooks.SessionStart, scriptFor('codex')));
const healedIndex = entryIndex(healedCodex.hooks.SessionStart, scriptFor('codex'));
const healedToml = fs.readFileSync(codexToml, 'utf8');
const healedHeader = `[hooks.state.${JSON.stringify(`${codexConfig}:session_start:${healedIndex}:0`)}]`;
assert.ok(healedToml.includes(`${healedHeader}\nenabled = true\ntrusted_hash = "${codexHash(hookCommand('codex'))}"\n`), healedToml);
assert.match(healedToml, /\[features\]\nhooks = true\n/);
assert.ok(beforeEnsure.includes('[hooks.state."keep"]') && healedToml.includes('[hooks.state."keep"]'));
const healedAgy = JSON.parse(fs.readFileSync(agyHooks, 'utf8'));
assert.equal(healedAgy.herdr.PreInvocation[0].command, "bash 'new tui' session");
assert.ok(healedAgy['orca-status']);
assert.equal(healedAgy['herdr-app'].PreInvocation[0].command, hookCommand('antigravity'));
const healedKimi = fs.readFileSync(kimiConfig, 'utf8');
assert.match(healedKimi, /# >>> herdr kimi integration/);
assert.ok(healedKimi.includes(JSON.stringify(hookCommand('kimi'))));
assert.equal(healedKimi.indexOf('herdr-app kimi resume hook >>>') < healedKimi.indexOf('# >>> herdr kimi integration'), true);
assert.equal(fs.readFileSync(sharedHooks[0][0], 'utf8'), '#!/bin/sh\n# rewritten by herdr integration install\n');
assert.equal(
  fs.readFileSync(path.join(opencodeDir, 'herdr-core-resume.js'), 'utf8'),
  fs.readFileSync(path.join(resources, 'personalize', 'opencode', 'herdr-core-resume.js'), 'utf8'),
);
assert.ok(JSON.parse(fs.readFileSync(path.join(opencodeDir, 'cli.json'), 'utf8')).plugins.includes('./herdr-core-resume'));
assert.ok(JSON.parse(fs.readFileSync(path.join(opencodeDir, 'tui.jsonc'), 'utf8')).plugin.includes('./herdr-core-resume.js'));

const second = runSupervisorEnsure();
assert.equal(second.status, 0, second.stderr + second.stdout);
assert.equal(fs.readFileSync(codexToml, 'utf8'), healedToml);

// `herdr integration install codex` removes and re-appends its own entry, which
// swaps the SessionStart indices of its hook and ours. Already-trusted hashes
// must follow the entries to their new indices.
const healedEntries = JSON.parse(fs.readFileSync(codexConfig, 'utf8')).hooks.SessionStart;
const healedOurEntry = findEntry(healedEntries, scriptFor('codex'));
const healedTuiEntry = findEntry(healedEntries, "bash 'tui' session");
assert.ok(healedOurEntry && healedTuiEntry);
const tuiCommand = "bash 'tui' session";
const tuiHash = codexHash(tuiCommand);
const ourHash = codexHash(hookCommand('codex'));
let shiftedToml = fs.readFileSync(codexToml, 'utf8');
const stateHeader = (index) => `[hooks.state.${JSON.stringify(`${codexConfig}:session_start:${index}:0`)}]`;
if (!shiftedToml.includes(stateHeader(0))) {
  shiftedToml += `\n${stateHeader(0)}\nenabled = true\ntrusted_hash = "${tuiHash}"\n`;
}
fs.writeFileSync(codexToml, shiftedToml);
fs.writeFileSync(codexConfig, `${JSON.stringify({
  hooks: { SessionStart: [healedOurEntry, healedTuiEntry] },
}, null, 2)}\n`);
const shifted = runSupervisorEnsure();
assert.equal(shifted.status, 0, shifted.stderr + shifted.stdout);
const shiftedText = fs.readFileSync(codexToml, 'utf8');
assert.ok(shiftedText.includes(`${stateHeader(0)}\nenabled = true\ntrusted_hash = "${ourHash}"\n`), shiftedText);
assert.ok(shiftedText.includes(`${stateHeader(1)}\nenabled = true\ntrusted_hash = "${tuiHash}"\n`), shiftedText);
const shiftedEntries = JSON.parse(fs.readFileSync(codexConfig, 'utf8')).hooks.SessionStart;
assert.equal(entryIndex(shiftedEntries, scriptFor('codex')), 0);
assert.equal(entryIndex(shiftedEntries, tuiCommand), 1);

fs.rmSync(tmp, { recursive: true, force: true });
