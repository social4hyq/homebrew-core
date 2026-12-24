'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/b/bruno-desktop.rb'), 'utf8');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'Resources/bruno-desktop/app-package.json'), 'utf8'));
const read = (...parts) => fs.readFileSync(path.join(root, ...parts), 'utf8');

const ability = read('Resources/bruno-desktop/ohos/EntryAbility.ets');
const guide = read('Resources/bruno-desktop/ohos/PermissionGuide.ets');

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
  assert.match(formula, /"name": "ohos\.permission\.CUSTOM_SANDBOX"/);
  assert.match(formula, /"name": "ohos\.permission\.ACCESS_USER_FULL_DISK"/);
  assert.match(formula, /"reason": "\$string:reason_full_disk"/);
  assert.match(formula, /"name"\s+=> "reason_full_disk"/);
  assert.match(formula, /requested\.reject! \{ \|permission\| permission\["name"\] == "ohos\.permission\.ACCESS_USER_FULL_DISK" \}/);
  assert.match(formula, /ohos\.permission\.READ_WRITE_USER_FILE/);
  assert.match(formula, /pages\.fetch\("src"\) << "pages\/PermissionGuide"/);
});

test('EntryAbility waits for weak-sandbox access before starting Electron', () => {
  assert.match(ability, /CUSTOM_SANDBOX/);
  assert.match(ability, /ACCESS_USER_FULL_DISK/);
  assert.match(ability, /READ_WRITE_USER_FILE/);
  assert.match(ability, /brunoPermissionGranted/);
  assert.match(ability, /brunoRestartRequired/);
  assert.match(ability, /brunoRestartApp/);
  assert.match(ability, /selfPermissionStateChange/);
  assert.match(ability, /windowStageEvent/);
  assert.match(ability, /restartApp/);
  assert.match(ability, /listFileSync/);
  assert.match(ability, /loadContent\('pages\/PermissionGuide'/);
  assert.match(ability, /super\.onWindowStageCreate\(stage\)/);
});

test('permission guide opens the full-disk setting and notifies the ability', () => {
  assert.match(guide, /openPermissionOnSetting/);
  assert.match(guide, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(guide, /brunoPermissionGranted/);
  assert.match(guide, /brunoRestartRequired/);
  assert.match(guide, /brunoRestartApp/);
  assert.match(guide, /setInterval/);
  assert.match(guide, /clearInterval/);
});
