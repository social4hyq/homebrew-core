'use strict';

const fs = require('node:fs');
const path = require('node:path');

const requestIndex = process.argv.indexOf('--request');
if (requestIndex < 0 || !process.argv[requestIndex + 1]) {
  process.stderr.write('t3-code-desktop prepare: missing --request\n');
  process.exit(1);
}

function absolute(name, value) {
  if (typeof value !== 'string' || !path.isAbsolute(value) || /[\r\n\0]/.test(value)) {
    throw new Error(`t3-code-desktop prepare: ${name} must be an absolute path`);
  }
  return value;
}

try {
  const request = JSON.parse(fs.readFileSync(process.argv[requestIndex + 1], 'utf8'));
  if (request.variant !== 'acl') process.exit(0);
  const home = absolute('host.home', request.host && request.host.home);
  const prefix = absolute('host.prefix', request.host && request.host.prefix);
  const cliPath = path.join(prefix, 'opt', 't3-code-cli', 'bin', 't3');
  if (!fs.existsSync(cliPath)) {
    throw new Error('t3-code-cli is missing; install t3-code-cli before personalizing the HAP');
  }

  const hostPath = typeof request.host.path === 'string' ? request.host.path : '';
  const xdg = request.host;
  const inheritedT3Home = typeof process.env.T3CODE_HOME === 'string' ? process.env.T3CODE_HOME : '';
  const t3codeHome = xdg.t3code_home || inheritedT3Home || path.join(home, '.t3');
  const config = {
    home,
    cliPath,
    env: {
      PATH: [path.join(prefix, 'opt', 'node', 'bin'), hostPath].filter(Boolean).join(':'),
      XDG_CONFIG_HOME: xdg.xdg_config || path.join(home, '.config'),
      XDG_DATA_HOME: xdg.xdg_data || path.join(home, '.local', 'share'),
      XDG_STATE_HOME: xdg.xdg_state || path.join(home, '.local', 'state'),
      T3CODE_HOME: absolute('T3CODE_HOME', t3codeHome),
    },
  };

  const appDir = path.join(request.output_tree, 'resources', 'resfile', 'resources', 'app');
  fs.mkdirSync(appDir, { recursive: true, mode: 0o700 });
  const configPath = path.join(appDir, 'host-config.json');
  fs.writeFileSync(configPath, `${JSON.stringify(config)}\n`, { mode: 0o600 });
  try { fs.chmodSync(configPath, 0o600); } catch {}
} catch (error) {
  process.stderr.write(`t3-code-desktop prepare: ${error.message}\n`);
  process.exit(1);
}
