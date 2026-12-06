'use strict';
// OHOS only allows loading shared objects from the signed libs directory; the
// read-only app resources are mounted noexec, so node-pty and ffi-rs cannot
// dlopen their addons in place. The app-package spec stages copies as
// libs/<abi>/pty.node and libs/<abi>/ffi-rs.openharmony-arm64.node; the
// packages still ask for the resource paths, so redirect those loads here.
const fs = require('node:fs');
const path = require('node:path');

const libs = path.dirname(process.execPath);
const REDIRECT = new Set(['pty.node', 'ffi-rs.openharmony-arm64.node']);
const original = process.dlopen;

process.dlopen = function dlopen(module, filename, flags) {
  try {
    const name = path.basename(String(filename));
    if (REDIRECT.has(name)) {
      const staged = path.join(libs, name);
      if (fs.existsSync(staged)) filename = staged;
    }
  } catch {}
  return original.call(this, module, filename, flags);
};
