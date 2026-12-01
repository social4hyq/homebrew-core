'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const src = fs.readFileSync(path.join(__dirname, '..', 'app', 'bruno-bootstrap.cjs'), 'utf8');

// Must stub node-pty (native addon cannot load on OHOS) before loading vendor main.
assert.match(src, /Module\._load/, 'must intercept module loading');
assert.match(src, /'@lydell\/node-pty'/, 'must stub node-pty');
assert.match(src, /vendor\.asar/, 'must load vendor asar');
assert.match(src, /app\.setAppPath\(vendor\)/, 'must set the Electron app path');
assert.match(src, /vendorPackage\.main/, 'must load the vendor main entry');
// Bruno and its bundled libs branch on `process.platform === 'linux'` for
// frameless windows, caption-button IPC and general Unix behaviour. OHOS
// reports 'openharmony', which no vendor code understands. Present linux once
// for the whole process: measured that all 166 vendor platform checks compare
// only darwin/linux/win32, and Node built-ins behave identically either way.
assert.match(src, /Object\.defineProperty\(process,\s*'platform',\s*\{\s*value:\s*'linux'/, 'must present linux to Bruno');
assert.doesNotMatch(src, /Module\.prototype\._compile/, 'no fragile per-line patch needed');
assert.doesNotMatch(src, /setWindowButtonVisibility/, 'no button hook needed: frameless window draws no native buttons');
assert.match(src, /process\.env\.PATH\s*=\s*config\.path/, 'must pass host PATH');
assert.match(src, /version.*package\.json.*version/s, 'must pin vendor version');
assert.match(src, /function trace\(mark\)/, 'startup trace instrumentation present');
assert.match(src, /vendor main returned/, 'vendor require duration is measured');
assert.match(src, /enableCompileCache/, 'main-process compile cache enabled before vendor require');
console.log('bruno-bootstrap tests: OK');
