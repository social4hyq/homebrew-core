'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { app } = require('electron');
require('./system-theme.cjs').installSystemThemeBridge({
  log: (line) => { try { console.warn('[system-theme] ' + line); } catch {} },
});

// Use the same sandbox profile directory as previous embedded releases.
const home = app.getPath('userData');
const libs = path.dirname(process.execPath);
const prefixes = ['/opt/harmonybrew', '/storage/Users/currentUser/.harmonybrew'];
const prefix = prefixes.find(p => fs.existsSync(path.join(p, 'bin', 'brew')))
  || prefixes.find(p => fs.existsSync(path.join(p, 'bin'))) || prefixes[1];
Object.assign(process.env, {
  HOME: home,
  TMPDIR: path.join(home, 'tmp'),
  XDG_CONFIG_HOME: path.join(home, 'config'),
  XDG_DATA_HOME: path.join(home, 'data'),
  XDG_STATE_HOME: path.join(home, 'state'),
  XDG_CACHE_HOME: path.join(home, 'cache'),
  MULTICA_AGENT_TEMP_BASE: path.join(home, 'cache', 'multica-agent'),
  PATH: [libs, path.join(prefix, 'bin'), '/system/bin', '/usr/bin', '/bin'].join(':'),
  HOMEBREW_PREFIX: prefix,
  SHELL: '/bin/sh',
});
for (const directory of [home, process.env.TMPDIR, process.env.XDG_CONFIG_HOME,
  process.env.XDG_DATA_HOME, process.env.XDG_STATE_HOME, process.env.MULTICA_AGENT_TEMP_BASE]) {
  fs.mkdirSync(directory, { recursive: true, mode: 0o700 });
}
require('./out/main/index.js');
