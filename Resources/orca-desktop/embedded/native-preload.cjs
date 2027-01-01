'use strict';
// OHOS only allows loading shared objects from the signed libs directory; the
// read-only app resources are mounted noexec, so node-pty and @parcel/watcher
// cannot dlopen their addons in place. The base HAP stages copies as
// libs/<abi>/pty.node and libs/<abi>/watcher.node; the resolver in the server
// bundle still asks for the resource path, so redirect those loads here.
const fs = require('node:fs');
const path = require('node:path');

const libs = process.env.ORCA_BUNDLE_LIB_DIR;
const REDIRECT = new Set(['pty.node', 'watcher.node']);
const original = process.dlopen;

process.dlopen = function dlopen(module, filename, flags) {
  try {
    const name = path.basename(String(filename));
    if (libs && REDIRECT.has(name)) {
      const staged = path.join(libs, name);
      if (fs.existsSync(staged)) filename = staged;
    }
  } catch {}
  return original.call(this, module, filename, flags);
};
