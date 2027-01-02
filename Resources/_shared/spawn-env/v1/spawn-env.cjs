'use strict';

const path = require('node:path').posix;

const sandboxAlias = /^\/data\/storage\/el[0-9]+\/(?:base|bundle)(?:\/(?:haps|files|bundle)(?:\/|$)|\/?$)/;
const sandboxPhysical = /^\/data\/app\/el[0-9]+\/[0-9]+\/(?:base|bundle)\/[^/]+(?:\/|$)/;

function inside(value, root) {
  return value === root || value.startsWith(root === '/' ? '/' : `${root}/`);
}

function hostPath(env, name) {
  const value = env[name];
  if (typeof value !== 'string' || !path.isAbsolute(value)) return '';
  const normalized = path.normalize(value).replace(/\/$/, '') || '/';
  if (inside(normalized, '/data/storage/el2/base') || inside(normalized, '/data/storage/el1/bundle')
      || sandboxAlias.test(normalized) || sandboxPhysical.test(normalized)) return '';
  if (name === 'TMPDIR' || name === 'XDG_RUNTIME_DIR') {
    const home = typeof env.HOME === 'string' && path.isAbsolute(env.HOME) ? path.normalize(env.HOME) : '';
    if (home && home !== '/' && inside(normalized, home.replace(/\/$/, ''))) return '';
  }
  return normalized;
}

function hostSpawnEnv(parent, { bundleLibraryDirs = [], defaults = {} } = {}) {
  const home = hostPath(parent, 'HOME') || defaults.HOME;
  const env = { ...parent };
  for (const name of ['HOME', 'TMPDIR', 'XDG_RUNTIME_DIR', 'XDG_CONFIG_HOME']) {
    const value = hostPath({ ...parent, HOME: home }, name) || defaults[name];
    if (value) env[name] = value;
    else delete env[name];
  }
  const bundleDirs = bundleLibraryDirs.map((value) => path.normalize(value).replace(/\/$/, ''));
  const libraryDirs = (parent.LD_LIBRARY_PATH || '').split(':').filter((value) => {
    if (!path.isAbsolute(value)) return false;
    const normalized = path.normalize(value).replace(/\/$/, '') || '/';
    return !inside(normalized, "/data/storage/el1/bundle")
      && !inside(normalized, "/data/storage/el2/base")
      && !sandboxAlias.test(normalized) && !sandboxPhysical.test(normalized)
      && !bundleDirs.some((dir) => inside(normalized, dir));
  });
  if (libraryDirs.length) env.LD_LIBRARY_PATH = libraryDirs.join(':');
  else delete env.LD_LIBRARY_PATH;
  return env;
}

module.exports = { hostPath, hostSpawnEnv };
