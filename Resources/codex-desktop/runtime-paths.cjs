const fs = require('node:fs');
const path = require('node:path');

module.exports = function runtimePaths(root) {
  const installed = path.join(__dirname, 'host-install.json');
  if (fs.existsSync(installed)) return require(installed);

  const libs = path.dirname(process.execPath);
  const codexCli = path.join(libs, 'codex.bin');
  const nodeCli = path.join(libs, 'node.bin');
  fs.accessSync(codexCli, fs.constants.X_OK);
  fs.accessSync(nodeCli, fs.constants.X_OK);
  process.env.LD_LIBRARY_PATH = [libs, process.env.LD_LIBRARY_PATH].filter(Boolean).join(':');
  // The bundled CLI sizes native worker pools from host CPU count, which can
  // exceed the thread quota of a desktop HAP process on OpenHarmony.
  for (const name of ['RAYON_NUM_THREADS', 'RAYON_RS_NUM_CPUS', 'TOKIO_WORKER_THREADS',
    'DENO_JOBS', 'BLOCKING_MAX_THREADS']) {
    if (!process.env[name]) process.env[name] = '2';
  }
  return {
    hostHome: root,
    codexCli,
    nodeCli,
    nodePtyDir: path.join(__dirname, 'embedded-node-pty'),
    path: [libs, process.env.PATH].filter(Boolean).join(':'),
  };
};
