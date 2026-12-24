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
  const privateData = app.getPath('userData');
  if (typeof privateData !== 'string' || !path.isAbsolute(privateData)) {
    throw new Error('Electron did not provide a private userData path');
  }
  const cliDir = path.join(privateData, 'cli', 'bin');
  const imported = path.join(cliDir, 'claude');
  const bundled = path.join(libraries, 'claude.bin');
  let claude = imported;
  // A standalone build can ship its own executable in the application package.
  if (!fs.existsSync(imported) && fs.existsSync(bundled)) {
    fs.accessSync(bundled, fs.constants.X_OK);
    claude = bundled;
    process.env.LD_LIBRARY_PATH = [libraries, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':');
  }
  process.env.RAYON_NUM_THREADS ||= '2';
  process.env.TOKIO_WORKER_THREADS ||= '2';
  process.env.DENO_JOBS ||= '2';
  return {
    home,
    claude,
    cliDir,
    claudeConfigDir: path.join(home, '.claude'),
    path: `${cliDir}:/system/bin:/system/xbin:/usr/bin:/bin:/vendor/bin`,
    xdg: {},
    preflightCli: true,
  };
};
