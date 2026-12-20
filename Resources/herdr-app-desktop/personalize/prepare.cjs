#!/usr/bin/env node
'use strict';

// Inject host-home into the HAP so the app points HERDR_APP_HOME at
// `<home>/.config/herdr-app`.
const fs = require('node:fs');
const path = require('node:path');

const index = process.argv.indexOf('--request');
if (index < 0 || !process.argv[index + 1]) {
  process.stderr.write('herdr prepare: missing --request\n');
  process.exit(1);
}
const request = JSON.parse(fs.readFileSync(process.argv[index + 1], 'utf8'));
const home = request.host?.home;
if (typeof home !== 'string' || !path.isAbsolute(home)) {
  throw new Error('herdr prepare: home must be an absolute path');
}

const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
fs.writeFileSync(path.join(appDir, 'host-home'), `${home}\n`);
if (request.variant !== 'basic') {
  fs.writeFileSync(path.join(appDir, 'harbor-core'), '1\n');
}

// Install the shared OSC 7577 resume reporter and route the existing Herdr
// agent hook scripts through it. The previous TUI integration is kept as a
// sibling and used when its environment is present, so both apps can coexist.
const configDir = path.join(home, '.config', 'herdr-app');
fs.mkdirSync(configDir, { recursive: true, mode: 0o755 });
const reporter = path.join(configDir, 'agent-resume.py');
fs.copyFileSync(path.join(__dirname, 'agent-resume.py'), reporter);
fs.chmodSync(reporter, 0o755);
const supervisor = path.join(configDir, 'agent-supervisor.py');
fs.copyFileSync(path.join(__dirname, 'agent-supervisor.py'), supervisor);
fs.chmodSync(supervisor, 0o755);
const python = path.join(request.host?.prefix || path.join(home, '.harmonybrew'), 'bin', 'python3');
const marker = 'herdr-app-agent-wrapper';
const wrapperDir = path.join(home, 'usr', 'local', 'bin');
fs.mkdirSync(wrapperDir, { recursive: true, mode: 0o755 });
function inspectWrapper(file) {
  let stats;
  try {
    stats = fs.lstatSync(file);
  } catch {
    return { exists: false, ours: false };
  }
  if (!stats.isFile()) return { exists: true, ours: false };
  const fd = fs.openSync(file, 'r');
  try {
    const head = Buffer.alloc(256);
    const read = fs.readSync(fd, head, 0, head.length, 0);
    return { exists: true, ours: head.subarray(0, read).toString('utf8').includes(marker) };
  } finally {
    fs.closeSync(fd);
  }
}
for (const [name, agent] of [['codex', 'codex'], ['claude', 'claude'], ['kimi', 'kimi'], ['agy', 'antigravity'], ['dsh', 'dsh']]) {
  const wrapper = path.join(wrapperDir, name);
  const { exists, ours } = inspectWrapper(wrapper);
  // Leave a user's or upstream's own command alone; it stays first on PATH.
  if (exists && !ours) continue;
  fs.writeFileSync(wrapper, `#!/bin/sh\n# ${marker} ${agent}\nexec "${python}" "${supervisor}" ${agent} "$@"\n`, { mode: 0o755 });
  fs.chmodSync(wrapper, 0o755);
}

// Older personalization attempts added a hook pointing into the HAP's
// read-only herdr-core directory. Agent sandboxes cannot open that path, which
// makes Codex/Claude report a failed SessionStart hook; drop those entries and
// keep a one-time backup beside the config.
function cleanLegacyHookFile(file) {
  if (!fs.existsSync(file)) return;
  let data;
  try {
    data = JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return;
  }
  let changed = false;
  for (const entries of Object.values(data.hooks || {})) {
    if (!Array.isArray(entries)) continue;
    for (let i = entries.length - 1; i >= 0; i--) {
      const entry = entries[i];
      if (!entry || !Array.isArray(entry.hooks)) continue;
      const before = entry.hooks.length;
      entry.hooks = entry.hooks.filter(
        (hook) => !(typeof hook?.command === 'string' && hook.command.includes('report-session.py')),
      );
      if (entry.hooks.length !== before) {
        changed = true;
        if (entry.hooks.length === 0) entries.splice(i, 1);
      }
    }
  }
  if (!changed) return;
  const backup = `${file}.herdr-app.bak`;
  if (!fs.existsSync(backup)) fs.copyFileSync(file, backup);
  fs.writeFileSync(file, `${JSON.stringify(data, null, 2)}\n`);
}
for (const file of [path.join(home, '.codex', 'hooks.json'), path.join(home, '.claude', 'settings.json')]) {
  cleanLegacyHookFile(file);
}

const hookMarker = '# managed by herdr-app resume integration';
const hooks = [
  [path.join(home, '.codex', 'herdr-agent-state.sh'), 'codex'],
  [path.join(home, '.claude', 'hooks', 'herdr-agent-state.sh'), 'claude'],
  [path.join(home, '.kimi-code', 'hooks', 'herdr-agent-state.sh'), 'kimi'],
  [path.join(home, '.gemini', 'config', 'hooks', 'herdr-agent-state.sh'), 'antigravity'],
];
for (const [file, agent] of hooks) {
  if (!fs.existsSync(file)) continue;
  const previous = `${file}.herdr-tui`;
  const text = fs.readFileSync(file, 'utf8');
  if (!text.includes(hookMarker) && !fs.existsSync(previous)) {
    fs.copyFileSync(file, previous);
    fs.chmodSync(previous, 0o755);
  }
  const delegate = `if [ "\${HERDR_ENV:-}" = "1" ] && [ -n "\${HERDR_SOCKET_PATH:-}" ] && [ -f "$0.herdr-tui" ]; then exec /bin/sh "$0.herdr-tui" "$@"; fi`;
  const body = agent === 'antigravity'
    ? `#!/bin/sh\n${hookMarker}\n${delegate}\nif [ "\${1:-session}" = "session" ]; then\n  "${python}" "${reporter}" antigravity || printf '{}\\n'\nelse\n  printf '{}\\n'\nfi\nexit 0\n`
    : `#!/bin/sh\n${hookMarker}\n${delegate}\n[ "\${1:-session}" = "session" ] || exit 0\nexec "${python}" "${reporter}" ${agent}\n`;
  fs.writeFileSync(file, body, { mode: 0o755 });
  fs.chmodSync(file, 0o755);
}
