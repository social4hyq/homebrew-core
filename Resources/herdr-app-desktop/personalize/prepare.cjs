#!/usr/bin/env node
'use strict';

// Inject host-home into the HAP so the app points HERDR_APP_HOME at
// `<home>/.config/herdr-app`.
const crypto = require('node:crypto');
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

// Install the shared OSC 7577 resume reporter, the agent supervisor, and
// herdr-app-only agent hooks. The hooks use private script paths and their own
// agent config entries, so `herdr integration install` can rewrite the herdr
// CLI's shared `herdr-agent-state.sh` without disabling herdr-app resume.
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

function readText(file) {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch {
    return null;
  }
}

function writeText(file, text, mode) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o755 });
  if (readText(file) !== text) fs.writeFileSync(file, text);
  if (mode !== undefined) fs.chmodSync(file, mode);
}

function loadJson(file) {
  const text = readText(file);
  if (text === null || !text.trim()) return {};
  let value;
  try {
    value = JSON.parse(text);
  } catch {
    return null;
  }
  return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
}

function writeJsonIfChanged(file, value) {
  writeText(file, `${JSON.stringify(value, null, 2)}\n`);
}

function shDoubleQuote(value) {
  return `"${value.replace(/\\/g, '\\\\').replace(/"/g, '\\"').replace(/\$/g, '\\$').replace(/`/g, '\\`')}"`;
}

function shellSingleQuote(value) {
  return `'${value.replace(/'/g, "'\\''")}'`;
}

const hookMarker = '# managed by herdr-app (agent-hooks)';
const oldHookMarker = '# managed by herdr-app resume integration';
const hookAgents = ['claude', 'codex', 'antigravity', 'kimi'];
const hooksDir = path.join(configDir, 'agent-hooks');

function hookScript(agent) {
  const header = `#!/bin/sh\n${hookMarker}\n`;
  if (agent === 'antigravity') {
    return `${header}if [ "\${1:-session}" = "session" ]; then\n  ${shDoubleQuote(python)} ${shDoubleQuote(reporter)} antigravity || printf '{}\\n'\nelse\n  printf '{}\\n'\nfi\nexit 0\n`;
  }
  return `${header}[ "\${1:-session}" = "session" ] || exit 0\nexec ${shDoubleQuote(python)} ${shDoubleQuote(reporter)} ${agent}\n`;
}

function hookPath(agent) {
  return path.join(hooksDir, `${agent}.sh`);
}

function hookCommand(agent) {
  return `bash ${shellSingleQuote(hookPath(agent))} session`;
}

for (const agent of hookAgents) {
  writeText(hookPath(agent), hookScript(agent), 0o755);
}

for (const [name, agent] of [['codex', 'codex'], ['claude', 'claude'], ['kimi', 'kimi'], ['agy', 'antigravity'], ['dsh', 'dsh'], ['opencode', 'opencode']]) {
  const wrapper = path.join(wrapperDir, name);
  let exists = false;
  let ours = false;
  try {
    const stats = fs.lstatSync(wrapper);
    exists = true;
    if (stats.isFile()) {
      const fd = fs.openSync(wrapper, 'r');
      try {
        const head = Buffer.alloc(256);
        const read = fs.readSync(fd, head, 0, head.length, 0);
        ours = head.subarray(0, read).toString('utf8').includes(marker);
      } finally {
        fs.closeSync(fd);
      }
    }
  } catch {
    // missing wrapper
  }
  // Leave a user's or upstream's own command alone; it stays first on PATH.
  if (exists && !ours) continue;
  writeText(wrapper, `#!/bin/sh\n# ${marker} ${agent}\nexec "${python}" "${supervisor}" ${agent} "$@"\n`, 0o755);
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

// Restore the herdr CLI's shared hook scripts if an older herdr-app release
// replaced them with its delegating wrapper.
for (const file of [
  path.join(home, '.codex', 'herdr-agent-state.sh'),
  path.join(home, '.claude', 'hooks', 'herdr-agent-state.sh'),
  path.join(home, '.kimi-code', 'hooks', 'herdr-agent-state.sh'),
  path.join(home, '.gemini', 'config', 'hooks', 'herdr-agent-state.sh'),
]) {
  const previous = `${file}.herdr-tui`;
  const text = readText(file);
  if (text !== null && text.includes(oldHookMarker) && fs.existsSync(previous)) {
    writeText(file, fs.readFileSync(previous, 'utf8'), 0o755);
  }
}

function desiredSessionEntry(command) {
  return { hooks: [{ type: 'command', command, timeout: 10 }] };
}

function entryHasScript(entry, scriptPath) {
  if (!entry || typeof entry !== 'object' || !Array.isArray(entry.hooks)) return false;
  return entry.hooks.some(
    (handler) => handler && typeof handler === 'object'
      && typeof handler.command === 'string' && handler.command.includes(scriptPath),
  );
}

function ensureSessionHookJson(file, scriptPath, command) {
  const data = loadJson(file);
  if (data === null) return null;
  if (data.hooks === undefined) data.hooks = {};
  if (!data.hooks || typeof data.hooks !== 'object' || Array.isArray(data.hooks)) return null;
  if (data.hooks.SessionStart === undefined) data.hooks.SessionStart = [];
  if (!Array.isArray(data.hooks.SessionStart)) return null;
  const desired = desiredSessionEntry(command);
  const cleaned = [];
  let ourIndex = null;
  let inserted = false;
  for (const entry of data.hooks.SessionStart) {
    if (!entry || typeof entry !== 'object' || !Array.isArray(entry.hooks)) {
      cleaned.push(entry);
      continue;
    }
    const matches = [];
    entry.hooks.forEach((handler, i) => {
      if (handler && typeof handler === 'object'
        && typeof handler.command === 'string' && handler.command.includes(scriptPath)) matches.push(i);
    });
    if (matches.length === 0) {
      cleaned.push(entry);
      continue;
    }
    if (matches.length === entry.hooks.length) {
      if (!inserted) {
        cleaned.push(desired);
        ourIndex = cleaned.length - 1;
        inserted = true;
      }
      continue;
    }
    const kept = { ...entry, hooks: entry.hooks.filter((_, i) => !matches.includes(i)) };
    cleaned.push(kept);
  }
  if (!inserted) {
    cleaned.push(desired);
    ourIndex = cleaned.length - 1;
  }
  data.hooks.SessionStart = cleaned;
  writeJsonIfChanged(file, data);
  return { index: ourIndex, entries: cleaned };
}

function sortJsonValue(value) {
  if (Array.isArray(value)) return value.map(sortJsonValue);
  if (value && typeof value === 'object') {
    const sorted = {};
    for (const key of Object.keys(value).sort()) sorted[key] = sortJsonValue(value[key]);
    return sorted;
  }
  return value;
}

function codexTrustHash(group) {
  if (!group || typeof group !== 'object') return null;
  const handlers = group.hooks;
  if (!Array.isArray(handlers) || handlers.length !== 1) return null;
  const handler = handlers[0];
  if (!handler || handler.type !== 'command' || typeof handler.command !== 'string') return null;
  const normalized = { async: Boolean(handler.async), command: handler.command, type: 'command' };
  if (typeof handler.timeout === 'number') normalized.timeout = handler.timeout;
  for (const key of ['statusMessage', 'commandWindows', 'onFailure', 'additionalContextLimit']) {
    if (handler[key] !== undefined && handler[key] !== null) normalized[key] = handler[key];
  }
  if (handler.includeWorkspaceRoots === true) normalized.includeWorkspaceRoots = true;
  const identity = { event_name: 'session_start' };
  if (typeof group.matcher === 'string') identity.matcher = group.matcher;
  identity.hooks = [normalized];
  const serialized = JSON.stringify(sortJsonValue(identity));
  return `sha256:${crypto.createHash('sha256').update(serialized).digest('hex')}`;
}

function tomlHeaderKey(line) {
  const text = line.trim();
  if (!text.startsWith('[')) return null;
  const array = text.startsWith('[[');
  const start = array ? 2 : 1;
  let quote = null;
  let escaped = false;
  for (let i = start; i < text.length; i++) {
    const char = text[i];
    if (quote) {
      if (quote === '"' && escaped) escaped = false;
      else if (quote === '"' && char === '\\') escaped = true;
      else if (char === quote) quote = null;
      continue;
    }
    if (char === '"' || char === "'") {
      quote = char;
      continue;
    }
    if (array) {
      if (char === ']' && text[i + 1] === ']') return { array, key: text.slice(start, i).trim() };
    } else if (char === ']') {
      return { array, key: text.slice(start, i).trim() };
    }
  }
  return null;
}

function ensureTomlFeatures(lines) {
  let headerIndex = -1;
  for (let i = 0; i < lines.length; i++) {
    const parsed = tomlHeaderKey(lines[i]);
    if (parsed && !parsed.array && parsed.key === 'features') {
      headerIndex = i;
      break;
    }
  }
  if (headerIndex < 0) {
    if (lines.length && lines[lines.length - 1].trim() !== '') lines.push('');
    lines.push('[features]', 'hooks = true');
    return;
  }
  let end = lines.length;
  for (let i = headerIndex + 1; i < lines.length; i++) {
    if (tomlHeaderKey(lines[i])) {
      end = i;
      break;
    }
  }
  for (let i = headerIndex + 1; i < end; i++) {
    if (/^\s*hooks\s*=/.test(lines[i])) {
      const indent = lines[i].match(/^(\s*)/)[1];
      lines[i] = `${indent}hooks = true`;
      return;
    }
  }
  lines.splice(headerIndex + 1, 0, 'hooks = true');
}

function sectionStateKey(headerKey) {
  const prefix = 'hooks.state.';
  if (typeof headerKey !== 'string' || !headerKey.startsWith(prefix)) return null;
  try {
    const value = JSON.parse(headerKey.slice(prefix.length));
    return typeof value === 'string' ? value : null;
  } catch {
    return null;
  }
}

function existingTrustHashes(lines, hooksPathValue) {
  const prefix = `${hooksPathValue}:session_start:`;
  const result = {};
  let activeIndex = null;
  for (const line of lines) {
    const parsed = tomlHeaderKey(line);
    if (parsed) {
      activeIndex = null;
      if (!parsed.array) {
        const stateKey = sectionStateKey(parsed.key);
        if (stateKey && stateKey.startsWith(prefix)) {
          const rest = stateKey.slice(prefix.length);
          if (rest.endsWith(':0') && /^\d+$/.test(rest.slice(0, -2))) activeIndex = Number(rest.slice(0, -2));
        }
      }
      continue;
    }
    if (activeIndex !== null) {
      const match = line.match(/^\s*trusted_hash\s*=\s*"([^"]+)"/);
      if (match) result[activeIndex] = match[1];
    }
  }
  return result;
}

function ensureTomlTrust(lines, hooksPathValue, groupIndex, trustedHash) {
  const stateKey = `${hooksPathValue}:session_start:${groupIndex}:0`;
  const target = `hooks.state.${JSON.stringify(stateKey)}`;
  let headerIndex = -1;
  for (let i = 0; i < lines.length; i++) {
    const parsed = tomlHeaderKey(lines[i]);
    if (parsed && !parsed.array && parsed.key === target) {
      headerIndex = i;
      break;
    }
  }
  if (headerIndex < 0) {
    if (lines.length && lines[lines.length - 1].trim() !== '') lines.push('');
    lines.push(`[${target}]`, 'enabled = true', `trusted_hash = ${JSON.stringify(trustedHash)}`);
    return;
  }
  let end = lines.length;
  for (let i = headerIndex + 1; i < lines.length; i++) {
    if (tomlHeaderKey(lines[i])) {
      end = i;
      break;
    }
  }
  let enabledIndex = -1;
  let trustedIndex = -1;
  for (let i = headerIndex + 1; i < end; i++) {
    if (/^\s*enabled\s*=/.test(lines[i])) enabledIndex = i;
    else if (/^\s*trusted_hash\s*=/.test(lines[i])) trustedIndex = i;
  }
  if (enabledIndex >= 0) {
    lines[enabledIndex] = 'enabled = true';
  } else {
    lines.splice(headerIndex + 1, 0, 'enabled = true');
    if (trustedIndex >= headerIndex + 1) trustedIndex += 1;
  }
  if (trustedIndex >= 0) {
    lines[trustedIndex] = `trusted_hash = ${JSON.stringify(trustedHash)}`;
  } else {
    const insertAt = headerIndex + 1 < lines.length && /^\s*enabled\s*=/.test(lines[headerIndex + 1])
      ? headerIndex + 2 : headerIndex + 1;
    lines.splice(insertAt, 0, `trusted_hash = ${JSON.stringify(trustedHash)}`);
  }
}

function ensureCodexToml(file, hooksPathValue, entries, groupIndex, trustedHash) {
  const text = readText(file) ?? '';
  let lines;
  if (text === '') lines = [];
  else {
    lines = text.split('\n');
    if (text.endsWith('\n')) lines.pop();
  }
  const alreadyTrusted = new Set(Object.values(existingTrustHashes(lines, hooksPathValue)));
  ensureTomlFeatures(lines);
  // `herdr integration install codex` removes and appends its own entry, which
  // shifts our entry and its persisted trust row. Move already-trusted hashes
  // to the new indices; never trust a hook hash that was not trusted before.
  entries.forEach((entry, index) => {
    const expected = codexTrustHash(entry);
    if (expected && alreadyTrusted.has(expected)) ensureTomlTrust(lines, hooksPathValue, index, expected);
  });
  ensureTomlTrust(lines, hooksPathValue, groupIndex, trustedHash);
  writeText(file, lines.length ? `${lines.join('\n')}\n` : '');
}

function ensureAntigravityHooks() {
  const file = path.join(home, '.gemini', 'config', 'hooks.json');
  const data = loadJson(file);
  if (data === null) return;
  data['herdr-app'] = {
    PreInvocation: [{ command: hookCommand('antigravity'), timeout: 10, type: 'command' }],
  };
  writeJsonIfChanged(file, data);
}

function ensureKimiHooks() {
  const file = path.join(home, '.kimi-code', 'config.toml');
  let text = readText(file) ?? '';
  const block = [
    '# >>> herdr-app kimi resume hook >>>',
    '[[hooks]]',
    'event = "SessionStart"',
    `command = ${JSON.stringify(hookCommand('kimi'))}`,
    'timeout = 10',
    '# <<< herdr-app kimi resume hook <<<',
  ].join('\n');
  const pattern = /^# >>> herdr-app kimi resume hook >>>\n[\s\S]*?^# <<< herdr-app kimi resume hook <<</m;
  if (pattern.test(text)) {
    text = text.replace(pattern, () => block);
  } else {
    const markerIndex = text.search(/^# >>> herdr kimi integration/m);
    if (markerIndex >= 0) {
      text = `${text.slice(0, markerIndex)}${block}\n${text.slice(markerIndex)}`;
    } else {
      if (text && !text.endsWith('\n')) text += '\n';
      if (text && !text.endsWith('\n\n')) text += '\n';
      text += `${block}\n`;
    }
  }
  writeText(file, text);
}

function ensureOpencode() {
  const templates = path.join(__dirname, 'opencode');
  const cached = path.join(configDir, 'opencode');
  const target = path.join(home, '.config', 'opencode');
  const files = ['herdr-core-resume.js', path.join('herdr-core-resume', 'tui.js')];
  for (const relative of files) {
    const content = readText(path.join(templates, relative));
    if (content === null) continue;
    writeText(path.join(cached, relative), content, 0o644);
    writeText(path.join(target, relative), content, 0o644);
  }
  const cliFile = path.join(target, 'cli.json');
  const cli = loadJson(cliFile);
  if (cli !== null) {
    if (cli.plugins === undefined) cli.plugins = [];
    if (Array.isArray(cli.plugins) && !cli.plugins.includes('./herdr-core-resume')) {
      cli.plugins.push('./herdr-core-resume');
    }
    if (Array.isArray(cli.plugins)) writeJsonIfChanged(cliFile, cli);
  }
  const tuiFile = path.join(target, 'tui.jsonc');
  const tui = loadJson(tuiFile);
  if (tui !== null) {
    if (tui.plugin === undefined) tui.plugin = [];
    if (Array.isArray(tui.plugin) && !tui.plugin.includes('./herdr-core-resume.js')) {
      tui.plugin.push('./herdr-core-resume.js');
    }
    if (Array.isArray(tui.plugin)) writeJsonIfChanged(tuiFile, tui);
  }
}

ensureSessionHookJson(path.join(home, '.claude', 'settings.json'), hookPath('claude'), hookCommand('claude'));
const codexHooks = path.join(home, '.codex', 'hooks.json');
const codexCommand = hookCommand('codex');
const codexResult = ensureSessionHookJson(codexHooks, hookPath('codex'), codexCommand);
if (codexResult !== null) {
  ensureCodexToml(
    path.join(home, '.codex', 'config.toml'),
    codexHooks,
    codexResult.entries,
    codexResult.index,
    codexTrustHash(desiredSessionEntry(codexCommand)),
  );
}
ensureAntigravityHooks();
ensureKimiHooks();
ensureOpencode();
