'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/t/t3-code-desktop.rb'), 'utf8');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'Resources/t3-code-desktop/app-package.json'), 'utf8'));
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), 'utf8');

const ability = read('Resources/t3-code-desktop/ohos/EntryAbility.ets');
const guide = read('Resources/_shared/electron-ohos-kit/v1/PermissionGuide.ets');

test('sideload package uses the base HAP permission set', () => {
  assert.equal(spec.module_overlay, undefined);
  assert.deepEqual(spec.sideload_permissions.sort(), [
    'ohos.permission.ACCESS_USER_FULL_DISK',
    'ohos.permission.CUSTOM_SANDBOX',
    'ohos.permission.GET_NETWORK_INFO',
    'ohos.permission.INTERNET',
  ]);
});

test('base HAP declares full-disk access and the ACL overlay removes it', () => {
  assert.match(formula, /ohos\.permission\.CUSTOM_SANDBOX/);
  assert.match(formula, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(formula, /"reason": "\$string:reason_full_disk"/);
  assert.match(formula, /"name"  => "reason_full_disk"/);
  assert.match(formula, /acl_permissions\.reject! \{ \|permission\| permission\["name"\] == "ohos\.permission\.ACCESS_USER_FULL_DISK" \}/);
  assert.match(formula, /ohos\.permission\.READ_WRITE_USER_FILE/);
});

test('EntryAbility waits for weak-sandbox access before starting Electron', () => {
  assert.match(ability, /CUSTOM_SANDBOX/);
  assert.match(ability, /ACCESS_USER_FULL_DISK/);
  assert.match(ability, /READ_WRITE_USER_FILE/);
  assert.match(ability, /t3codePermissionGranted/);
  assert.match(ability, /t3RestartRequired/);
  assert.match(ability, /t3RestartApp/);
  assert.match(ability, /selfPermissionStateChange/);
  assert.match(ability, /windowStageEvent/);
  assert.match(ability, /hasHostDirectoryAccess/);
  assert.match(ability, /restartApp/);
  assert.match(ability, /loadContent\('pages\/PermissionGuide'/);
  assert.match(ability, /super\.onWindowStageCreate\(stage\)/);
  assert.match(formula, /pages\.fetch\("src"\) << "pages\/PermissionGuide"/);
});

test('permission guide opens the full-disk setting and notifies the ability', () => {
  assert.match(guide, /openPermissionOnSetting/);
  assert.match(guide, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(guide, /__PERMISSION_GRANTED__/);
  assert.match(formula, /"__PERMISSION_GRANTED__" => "t3codePermissionGranted"/);
  assert.match(guide, /__RESTART_REQUIRED__/);
  assert.match(formula, /"__RESTART_REQUIRED__" => "t3RestartRequired"/);
  assert.match(guide, /__RESTART_APP__/);
  assert.match(formula, /"__RESTART_APP__"\s+=> "t3RestartApp"/);
  assert.match(guide, /setInterval/);
  assert.match(guide, /clearInterval/);
  assert.match(guide, /aboutToDisappear/);
});
