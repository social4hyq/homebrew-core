'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/m/multica-desktop.rb'), 'utf8');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'Resources/multica-desktop/app-package.json'), 'utf8'));
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), 'utf8');

const abilityPatch = read('Patches/multica-desktop/ohos',
  'libelectron_ohos_hap_electron_src_main_ets_entryability_EntryAbility.ets.patch');
const modulePatch = read('Patches/multica-desktop/ohos',
  'libelectron_ohos_hap_electron_src_main_module.json5.patch');
const pagesPatch = read('Patches/multica-desktop/ohos',
  'libelectron_ohos_hap_electron_src_main_resources_base_profile_main_pages.json.patch');
const stringPatch = read('Patches/multica-desktop/ohos',
  'libelectron_ohos_hap_electron_src_main_resources_base_element_string.json.patch');
const guide = read('Resources/multica-desktop/platform-source/libelectron/ohos_hap',
  'electron/src/main/ets/pages/PermissionGuide.ets');

test('sideload package uses the base HAP permission set', () => {
  assert.equal(spec.module_overlay, undefined);
  assert.deepEqual(spec.sideload_permissions.sort(), [
    'ohos.permission.ACCESS_USER_FULL_DISK',
    'ohos.permission.CUSTOM_SANDBOX',
    'ohos.permission.GET_NETWORK_INFO',
    'ohos.permission.INTERNET',
    'ohos.permission.MICROPHONE',
  ]);
});

test('base HAP declares full-disk access and the ACL overlay removes it', () => {
  assert.match(modulePatch, /\+    "requestPermissions": \[/);
  assert.match(modulePatch, /\+        "name": "ohos\.permission\.CUSTOM_SANDBOX"/);
  assert.match(modulePatch, /\+        "name": "ohos\.permission\.ACCESS_USER_FULL_DISK"/);
  assert.match(modulePatch, /"reason": "\$string:reason_full_disk"/);
  assert.match(stringPatch, /"name": "reason_full_disk"/);
  assert.match(formula, /requested\.reject! \{ \|permission\| permission\["name"\] == "ohos\.permission\.ACCESS_USER_FULL_DISK" \}/);
  assert.match(formula, /ohos\.permission\.READ_WRITE_USER_FILE/);
});

test('EntryAbility waits for weak-sandbox access before starting Electron', () => {
  assert.match(abilityPatch, /CUSTOM_SANDBOX/);
  assert.match(abilityPatch, /ACCESS_USER_FULL_DISK/);
  assert.match(abilityPatch, /READ_WRITE_USER_FILE/);
  assert.match(abilityPatch, /multicaPermissionGranted/);
  assert.match(abilityPatch, /multicaRestartRequired/);
  assert.match(abilityPatch, /multicaRestartApp/);
  assert.match(abilityPatch, /selfPermissionStateChange/);
  assert.match(abilityPatch, /windowStageEvent/);
  assert.match(abilityPatch, /restartApp/);
  assert.match(abilityPatch, /loadContent\('pages\/PermissionGuide'/);
  assert.match(abilityPatch, /super\.onWindowStageCreate\(this\.entryWindowStage\)/);
  assert.match(pagesPatch, /"pages\/PermissionGuide"/);
});

test('permission guide opens the full-disk setting and notifies the ability', () => {
  assert.match(guide, /openPermissionOnSetting/);
  assert.match(guide, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(guide, /multicaPermissionGranted/);
  assert.match(guide, /multicaRestartRequired/);
  assert.match(guide, /multicaRestartApp/);
  assert.match(guide, /setInterval/);
  assert.match(guide, /clearInterval/);
});
