'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const src = fs.readFileSync(path.join(__dirname, '..', 'app', 'bruno-bootstrap.cjs'), 'utf8');
const formula = fs.readFileSync(path.join(__dirname, '..', '..', '..', 'Formula', 'b', 'bruno-desktop.rb'), 'utf8');

// Must stub node-pty (native addon cannot load on OHOS) before loading vendor main.
assert.match(src, /Module\._load/, 'must intercept module loading');
assert.match(src, /'@lydell\/node-pty'/, 'must stub node-pty');
assert.match(src, /'vendor'/, 'must load source-built vendor directory');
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
// No tray on OHOS (matching macOS): closing the window must reach vendor's
// BrowserWindow 'close' handler so unsaved drafts open SaveRequestsModal and a
// clean close runs full cleanup instead of hiding to an unreachable background.
assert.doesNotMatch(formula, /WebAbility\.ets/, 'no WebAbility.ets close override for a tray-less app');
console.log('bruno-bootstrap tests: OK');
