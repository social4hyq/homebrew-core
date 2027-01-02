'use strict';

// Reentry and interrupted-switch checks for Herdr's built-in/Harbor modes.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const root = path.join(__dirname, '..');
const ability = fs.readFileSync(path.join(root, 'hap/entry/src/main/ets/entryability/EntryAbility.ets'), 'utf8');
const entry = fs.readFileSync(path.join(root, 'platform-source/src/ohos_entry.rs'), 'utf8');
const prepare = fs.readFileSync(path.join(root, 'personalize/prepare.cjs'), 'utf8');

// The ArkTS implementation writes used-harbor before harbor-core, and writes
// used-harbor before unlinking a stale marker when moving back to standalone.
assert.match(ability, /if \(this\.bakedFile\("harbor-core"\)\)[\s\S]*?writeSandboxFile\(dir, "used-harbor", "1"\)[\s\S]*?writeSandboxFile\(dir, "harbor-core", "1"\)/);
assert.match(ability, /else if \(fs\.accessSync\(harborMarker\)\)[\s\S]*?writeSandboxFile\(dir, "used-harbor", "1"\)[\s\S]*?fs\.unlinkSync\(harborMarker\)/);
assert.match(entry, /let isolated = !harbor::enabled\(\) && std::path::Path::new\(sandbox\)\.join\("used-harbor"\)\.is_file\(\);/);
assert.match(entry, /if isolated \{[\s\S]*?HERDR_APP_HOME[\s\S]*?standalone-after-harbor/);
assert.match(entry, /if !isolated && !harbor::enabled\(\) \{\s*migrate_core_state/);
assert.match(prepare, /if \(request\.variant === 'acl-harbor'\)/);
assert.doesNotMatch(prepare, /HERDR_APP_HARBOR_BRIDGE/);

// Model the exact file operations with injectable failures so every
// interruption point can be replayed on the next launch.
function makeStore(initial = {}, failAt = null) {
  const files = { ...initial };
  let step = 0;
  const guard = (name) => {
    step += 1;
    if (failAt === step) throw new Error(`interrupted at ${name}`);
  };
  return {
    files,
    write(name, value) { guard(`write ${name}`); files[name] = value; },
    unlink(name) { guard(`unlink ${name}`); delete files[name]; },
    has(name) { return Object.hasOwn(files, name); },
  };
}

function launch(store, bakedHarbor) {
  try {
    if (bakedHarbor) {
      store.write('used-harbor', '1');
      store.write('harbor-core', '1');
    } else if (store.has('harbor-core')) {
      store.write('used-harbor', '1');
      store.unlink('harbor-core');
    }
    return 'ok';
  } catch (error) {
    return error.message;
  }
}

function settle(initial, bakedHarbor, crashAt = null) {
  const store = makeStore(initial, crashAt);
  launch(store, bakedHarbor);
  const afterCrash = { ...store.files };
  // Next launch retries the same transition to completion.
  launch(store, bakedHarbor);
  assert.equal(launch(store, bakedHarbor), 'ok', 'reentry must be idempotent');
  return { afterCrash, files: store.files };
}

// Fresh standalone launch, then repeated reentry.
assert.deepEqual(settle({}, false).files, {});
// Harbor variant writes both markers; repeat launch is stable.
assert.deepEqual(settle({}, true).files, { 'used-harbor': '1', 'harbor-core': '1' });
// Migrating Harbor -> standalone removes the marker and isolates the session.
assert.deepEqual(
  settle({ 'used-harbor': '1', 'harbor-core': '1' }, false).files,
  { 'used-harbor': '1' },
);
// Standalone -> Harbor keeps used-harbor; repeated switching stays isolated.
assert.deepEqual(
  settle({ 'used-harbor': '1' }, true).files,
  { 'used-harbor': '1', 'harbor-core': '1' },
);

// Crash at every step of both transitions must converge without leaving both
// markers in an inconsistent state on the next launch.
for (const baked of [true, false]) {
  for (const initial of [
    {},
    { 'used-harbor': '1' },
    { 'harbor-core': '1' },
    { 'used-harbor': '1', 'harbor-core': '1' },
  ]) {
    for (let crashAt = 1; crashAt <= 4; crashAt += 1) {
      const final = settle(initial, baked, crashAt).files;
      if (baked) {
        assert.deepEqual(final, { 'used-harbor': '1', 'harbor-core': '1' });
      } else {
        assert.equal(final['harbor-core'], undefined);
        if (final['used-harbor'] !== undefined) assert.equal(final['used-harbor'], '1');
      }
    }
  }
}

console.log('herdr recovery tests: ok');
