// Copyright (c) 2024 Huawei Device Co., Ltd. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import window from '@ohos.window';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

import { WebAbility } from 'web_engine';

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

  private startElectronIfAllowed(): void {
    if (this.contentStarted || this.pendingWindowStage === null || !this.hasWeakSandboxAccess()) {
      return;
    }
    this.contentStarted = true;
    super.onWindowStageCreate(this.pendingWindowStage);
  }

  onConfigurationUpdate(config: Configuration) {
    super.onConfigurationUpdate(config);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam) {
    super.onCreate(want, launchParam);
    this.context.eventHub.on('claudePermissionGranted', () => {
      this.startElectronIfAllowed();
    });
  }

  async onDestroy(): Promise<void> {
    await super.onDestroy();
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    this.pendingWindowStage = windowStage;
    if (this.hasWeakSandboxAccess()) {
      this.startElectronIfAllowed();
      return;
    }
    windowStage.loadContent('pages/PermissionGuide', (err) => {
      if (err) {
        const failure = err as BusinessError;
        console.error('Hybrora CC permission guide load failed: ' + JSON.stringify(failure));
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
    this.startElectronIfAllowed();
  }

  onBackground() {
    super.onBackground();
  }

  protected isAppEntry(): boolean {
    return true;
  }
}
