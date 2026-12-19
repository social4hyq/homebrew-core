'use strict';

const fs = require('node:fs');
const path = require('node:path');

function hostHome(app) {
  const envHome = process.env.HOME;
  if (typeof envHome === 'string' && path.isAbsolute(envHome) && !envHome.startsWith('/data/')) return envHome;
  return app.getPath('home');
}

module.exports = function loadClaudeHostConfig(app, directory) {
  try {
    return JSON.parse(fs.readFileSync(path.join(directory, 'claude-host-config.json'), 'utf8'));
  } catch (error) {
    if (error.code !== 'ENOENT') throw error;
  }

  const home = hostHome(app);
  const libraries = path.dirname(process.execPath);
  const imported = path.join(home, '.local', 'share', 'claude-code-desktop', 'bin', 'claude');
  let claude = imported;
  if (!fs.existsSync(claude)) {
    // The standalone .app build may carry its own CLI under libs/; otherwise
    // let the shell prompt for the local import.
    claude = path.join(libraries, 'claude.bin');
    fs.accessSync(claude, fs.constants.X_OK);
    process.env.LD_LIBRARY_PATH = [libraries, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':');
  }
  process.env.RAYON_NUM_THREADS ||= '2';
  process.env.TOKIO_WORKER_THREADS ||= '2';
  process.env.DENO_JOBS ||= '2';
  return {
    home,
    claude,
    claudeConfigDir: path.join(home, '.claude'),
    path: `${path.dirname(imported)}:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`,
    xdg: {},
    preflightCli: true,
  };
};
