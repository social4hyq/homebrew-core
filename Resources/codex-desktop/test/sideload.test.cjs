'use strict';

const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');

const root = path.join(__dirname, '../../..');
const formula = fs.readFileSync(path.join(root, 'Formula/c/codex-desktop.rb'), 'utf8');
const spec = JSON.parse(fs.readFileSync(path.join(root, 'Resources/codex-desktop/app-package.json'), 'utf8'));
const stage = fs.readFileSync(path.join(root, 'Resources/codex-desktop/stage.py'), 'utf8');
const ability = fs.readFileSync(path.join(root, 'Resources/codex-desktop/ohos/EntryAbility.ets'), 'utf8');
const guide = fs.readFileSync(path.join(root, 'Resources/codex-desktop/ohos/PermissionGuide.ets'), 'utf8');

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
  assert.match(stage, /ohos\.permission\.CUSTOM_SANDBOX/);
  assert.match(stage, /ohos\.permission\.ACCESS_USER_FULL_DISK/);
  assert.match(stage, /"reason": "\$string:reason_full_disk"/);
  assert.match(stage, /reason_full_disk/);
  assert.match(stage, /version_code = .* \+ 3/);
  assert.match(formula, /requested\.reject! \{ \|permission\| permission\["name"\] == "ohos\.permission\.ACCESS_USER_FULL_DISK" \}/);
  assert.match(formula, /ohos\.permission\.READ_WRITE_USER_FILE/);
});

test('stage copies the permission gate and registers its page', () => {
  assert.match(stage, /ohos\/EntryAbility\.ets/);
  assert.match(stage, /ohos\/PermissionGuide\.ets/);
  assert.match(stage, /pages\/PermissionGuide/);
  assert.match(ability, /CUSTOM_SANDBOX/);
  assert.match(ability, /ACCESS_USER_FULL_DISK/);
  assert.match(ability, /READ_WRITE_USER_FILE/);
  assert.match(ability, /codexPermissionGranted/);
  assert.match(ability, /codexRestartApp/);
  assert.match(ability, /codexRestartRequired/);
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
  assert.match(guide, /codexPermissionGranted/);
  assert.match(guide, /codexRestartRequired/);
  assert.match(guide, /codexRestartApp/);
  assert.match(guide, /setInterval/);
  assert.match(guide, /clearInterval/);
});
