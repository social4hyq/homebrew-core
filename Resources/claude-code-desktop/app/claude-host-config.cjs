'use strict';

const fs = require('node:fs');
const path = require('node:path');

module.exports = function loadClaudeHostConfig(app, directory) {
  try {
    return JSON.parse(fs.readFileSync(path.join(directory, 'claude-host-config.json'), 'utf8'));
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }

  const home = app.getPath('userData');
  const libraries = path.dirname(process.execPath);
  const claude = path.join(libraries, 'claude.bin');
  fs.accessSync(claude, fs.constants.X_OK);
  process.env.LD_LIBRARY_PATH = [libraries, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':');
  process.env.RAYON_NUM_THREADS ||= '2';
  process.env.TOKIO_WORKER_THREADS ||= '2';
  process.env.DENO_JOBS ||= '2';
  return {
    home,
    brewPrefix: libraries,
    claude,
    claudeConfigDir: path.join(home, '.claude'),
    path: `${libraries}:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`,
    xdg: {},
    preflightCli: true,
  };
};
