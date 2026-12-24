'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/z/zcode-desktop.rb'), 'utf8');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'Resources/zcode-desktop/app-package.json'), 'utf8'));
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), 'utf8');

const ability = read('Resources/zcode-desktop/ohos/EntryAbility.ets');
const guide = read('Resources/zcode-desktop/ohos/PermissionGuide.ets');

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
  assert.match(formula, /ohos\.permission\.CUSTOM_SANDBOX/);
  assert.match(formula, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(formula, /"reason": "\$string:reason_full_disk"/);
  assert.match(formula, /"name"  => "reason_full_disk"/);
  assert.match(formula, /requested\.reject! \{ \|permission\| permission\["name"\] == "ohos\.permission\.ACCESS_USER_FULL_DISK" \}/);
  assert.match(formula, /ohos\.permission\.READ_WRITE_USER_FILE/);
});

test('EntryAbility waits for weak-sandbox access before starting Electron', () => {
  assert.match(ability, /CUSTOM_SANDBOX/);
  assert.match(ability, /ACCESS_USER_FULL_DISK/);
  assert.match(ability, /READ_WRITE_USER_FILE/);
  assert.match(ability, /zcodePermissionGranted/);
  assert.match(ability, /zcodeRestartRequired/);
  assert.match(ability, /zcodeRestartApp/);
  assert.match(ability, /selfPermissionStateChange/);
  assert.match(ability, /windowStageEvent/);
  assert.match(ability, /hasHostDirectoryAccess/);
  assert.match(ability, /restartApp/);
  assert.match(ability, /loadContent\('pages\/PermissionGuide'/);
  assert.match(ability, /super\.onWindowStageCreate\(stage\)/);
  assert.match(formula, /"pages\/PermissionGuide"/);
});

test('permission guide opens the full-disk setting and notifies the ability', () => {
  assert.match(guide, /openPermissionOnSetting/);
  assert.match(guide, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(guide, /zcodePermissionGranted/);
  assert.match(guide, /zcodeRestartRequired/);
  assert.match(guide, /zcodeRestartApp/);
  assert.match(guide, /setInterval/);
  assert.match(guide, /clearInterval/);
});
