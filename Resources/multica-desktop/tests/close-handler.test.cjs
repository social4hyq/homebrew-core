'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');
const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/m/multica-desktop.rb'), 'utf8');
const closePatch = fs.readFileSync(path.join(root, 'Resources/_shared/hap-app/electron-tray-close.patch'), 'utf8');
const managerPatch = fs.readFileSync(path.join(root, 'Patches/multica-desktop/ohos/apps_desktop_src_main_daemon-manager.ts.patch'), 'utf8');

// Exercise the actual shared ArkTS handler against a fake window stage.
function injectedLines() {
  const match = closePatch.match(/\+    try \{\n([\s\S]*?)\+    \}\n/);
  assert.ok(match, 'windowStageClose handler missing');
  return match[0].split('\n').filter(line => line.startsWith('+')).map(line => line.slice(1));
}
function register(xcomponentId, hasStatusBarIcon = true) {
  const hidden = [];
  let registered;
  const windowStage = { on: (event, callback) => { registered = { event, callback }; } };
  const stubs = {
    ConfigData: { WINDOW_PREFIX: 'xc_', DEFAULT_WINDOW_ID: 'xc_0' },
    Inject: { getOrCreate: () => ({ hideWindow: id => hidden.push(id), hasStatusBarIcon: () => hasStatusBarIcon }) },
    AppWindowAdapter: {}, StatusBarManagerAdapter: {}, LogUtil: { error: () => {} }, TAG: 'test',
  };
  new Function('windowStage', ...Object.keys(stubs), injectedLines().join('\n'))
    .call({ xcomponentId }, windowStage, ...Object.values(stubs));
  return { registered, hidden };
}

test('formula uses the shared windowStageClose handler', () => {
  assert.match(formula, /system "patch", "--fuzz=0"[\s\S]*?electron-tray-close\.patch/);
  assert.equal(register('xc_0').registered.event, 'windowStageClose');
});

test('hides the main window and returns true while the tray exists', () => {
  const { registered, hidden } = register('xc_0');
  assert.equal(registered.callback(), true);
  assert.deepEqual(hidden, [0]);
});

test('lets the close through for an uninitialized or secondary window', () => {
  for (const id of ['', 'xc_7']) {
    const { registered, hidden } = register(id);
    assert.equal(registered.callback(), false);
    assert.deepEqual(hidden, []);
  }
});

test('lets the main window close when the tray is unavailable', () => {
  const { registered, hidden } = register('xc_0', false);
  assert.equal(registered.callback(), false);
  assert.deepEqual(hidden, []);
});

test('tray exit invokes the upstream daemon quit gate before app.exit', () => {
  const tray = fs.readFileSync(path.join(__dirname, '../platform-source/apps/desktop/src/main/ohos-tray.ts'), 'utf8');
  assert.match(tray, /label: "退出应用", click: \(\) => app.quit\(\)/);
  assert.match(managerPatch, /loadPrefs: async \(\) => \{[\s\S]*?const prefs = await loadPrefs\(\);[\s\S]*?return process\.platform === "openharmony" \? \{ \.\.\.prefs, autoStop: true \} : prefs;/);
  assert.doesNotMatch(managerPatch, /process\.platform === "openharmony" \|\| activeRuns/, "healthy daemon with zero active runs must not force busy");
  assert.match(managerPatch, /quit: \(install\) => \{[\s\S]*?stopLogTail\(\);[\s\S]*?\+\s+if \(process\.platform === "openharmony"\) app\.exit\(0\)/);
});

test('sandbox entry configures the CLI environment before loading upstream main', () => {
  const env = {};
  const directories = [];
  let loaded = false;
  let themeBridgeInstalled = false;
  vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../embedded/main.cjs'), 'utf8'), {
    require(name) {
      if (name === 'electron') return { app: { getPath: () => '/app/data' } };
      if (name === 'node:fs') return { existsSync: () => true, mkdirSync: dir => directories.push(dir) };
      if (name === './system-theme.cjs') {
        return { installSystemThemeBridge: () => { themeBridgeInstalled = true; return () => {}; } };
      }
      if (name === './window-chrome-main.cjs') {
        return { registerWindowChrome() {} };
      }
      if (name === './out/main/index.js') {
        assert.equal(env.HOME, '/app/data');
        assert.equal(env.MULTICA_AGENT_TEMP_BASE, '/app/data/cache/multica-agent');
        assert.equal(env.PATH, '/app/libs:/opt/harmonybrew/bin:/system/bin:/usr/bin:/bin');
        assert.ok(directories.includes(env.MULTICA_AGENT_TEMP_BASE));
        loaded = true;
        return {};
      }
      return require(name);
    },
    process: { execPath: '/app/libs/electron', env },
  });
  assert.equal(themeBridgeInstalled, true);
  assert.ok(loaded);
});
