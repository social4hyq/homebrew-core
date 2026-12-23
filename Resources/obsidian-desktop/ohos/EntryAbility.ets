// Copyright (c) 2024 Huawei Device Co., Ltd. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import window from '@ohos.window';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import abilityAccessCtrl, { Permissions } from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import hilog from '@ohos.hilog';
import preferences from '@ohos.data.preferences';
import { BusinessError } from '@ohos.base';
import fs from '@ohos.file.fs';

import { WebAbility } from 'web_engine';

interface DocumentsPermissionResult {
  authResults: Array<number>;
}

export default class EntryAbility extends WebAbility {
  private pendingWindowStage: window.WindowStage | null = null;
  private contentStarted: boolean = false;

  private hasWeakSandboxAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      // Developer ID release profiles have an empty allowed-acls list, so
      // READ_WRITE_USER_FILE is unavailable there. ACCESS_USER_FULL_DISK is a
      // manual_settings permission that local-install apps may declare and the
      // user enables once in Settings; debug ACL HAPs keep READ_WRITE_USER_FILE.
      const tokenId = bundle.appInfo.accessTokenId;
      const manager = abilityAccessCtrl.createAtManager();
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private startWebContentIfAllowed(): boolean {
    if (this.contentStarted || this.pendingWindowStage === null || !this.hasWeakSandboxAccess()) {
      return false;
    }
    this.contentStarted = true;
    super.onWindowStageCreate(this.pendingWindowStage);
    return true;
  }

  onConfigurationUpdate(config: Configuration) {
    super.onConfigurationUpdate(config);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam) {
    // Cold-start deep link: the runtime does not expose want.uri to Electron
    // on the first launch, so persist it for the HAP host to replay.
    const launchUri = want ? (want['uri'] as string) : undefined;
    if (typeof launchUri === 'string' && launchUri.includes('://') &&
      !launchUri.startsWith('file://')) {
      try {
        const appFilesDir = this.context.getApplicationContext().filesDir;
        const file = fs.openSync(appFilesDir + '/incoming-uris.txt',
          fs.OpenMode.CREATE | fs.OpenMode.APPEND | fs.OpenMode.WRITE_ONLY);
        fs.writeSync(file.fd, launchUri + '\n');
        fs.closeSync(file);
      } catch (error) {
        console.error('failed to record launch uri: ' + JSON.stringify(error));
      }
    }
    super.onCreate(want, launchParam);
    this.context.eventHub.on('obsidianPermissionGranted', () => {
      this.startWebContentIfAllowed();
    });
  }

  async onDestroy(): Promise<void> {
    await super.onDestroy();
  }

  // Request the Documents permission from the Content-ready callback: both
  // dialog APIs fail while the page is still loading, and
  // WebAbility.onWindowStageCreate early-returns on repeat launches, so no
  // code after super.onWindowStageCreate is a reliable place. The callback
  // (wired into WebAbility below) runs after loadContent succeeded. hilog is
  // used for tracing because release builds strip console.*.
  onContentReady(): void {
    const bundle = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
    );
    const atManager = abilityAccessCtrl.createAtManager();
    // Sideload .app builds have full-disk access instead of the ACL-gated
    // Documents permission; do not request an undeclared permission there.
    if (atManager.checkAccessTokenSync(bundle.appInfo.accessTokenId,
      'ohos.permission.ACCESS_USER_FULL_DISK') === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      hilog.info(0x0000, 'OBSIDIAN-PERM', 'content ready: full-disk access already granted');
      return;
    }
    const permissions: Array<Permissions> =
      ['ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY'];
    hilog.info(0x0000, 'OBSIDIAN-PERM',
      'content ready: requesting documents permission');
    atManager.requestPermissionsFromUser(this.context, permissions)
      .then((res: DocumentsPermissionResult) => {
        hilog.info(0x0000, 'OBSIDIAN-PERM',
          'authResults: ' + JSON.stringify(res.authResults));
        if (res.authResults.length > 0 && res.authResults[0] === 0) {
          const prefsOptions: preferences.Options = { name: 'obsidian-shell' };
          const prefs = preferences.getPreferencesSync(this.context, prefsOptions);
          prefs.putSync('documentsPermissionGranted', true);
          prefs.flush();
        }
      })
      .catch((error: BusinessError) => {
        hilog.error(0x0000, 'OBSIDIAN-PERM',
          'request failed: ' + JSON.stringify(error));
      });
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    this.pendingWindowStage = windowStage;
    if (this.startWebContentIfAllowed()) {
      return;
    }
    windowStage.loadContent('pages/PermissionGuide', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'OBSIDIAN-PERM',
          'load permission guide failed: ' + JSON.stringify(err));
      }
    });
  }

  onWindowStageDestroy() {
    if (this.contentStarted) {
      super.onWindowStageDestroy();
    }
    this.pendingWindowStage = null;
    this.contentStarted = false;
  }

  onForeground() {
    super.onForeground();
    this.startWebContentIfAllowed();
  }

  onBackground() {
    super.onBackground();
  }

  protected isAppEntry(): boolean {
    return true;
  }
}
