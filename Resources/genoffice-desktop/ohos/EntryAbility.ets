import window from '@ohos.window';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

import { WebAbility } from 'web_engine';

const TAG: string = 'GenOfficeEntryAbility';

export default class EntryAbility extends WebAbility {
  private contentStarted: boolean = false;
  private pendingWindowStage: window.WindowStage | null = null;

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

  private startContentIfPossible(): boolean {
    if (this.contentStarted) {
      return true;
    }
    const stage = this.pendingWindowStage;
    if (stage === null || !this.hasWeakSandboxAccess()) {
      return false;
    }
    this.contentStarted = true;
    try {
      console.info(TAG + ' weak sandbox access granted; starting Electron content');
      super.onWindowStageCreate(stage);
    } catch (error) {
      this.contentStarted = false;
      const failure = error as BusinessError;
      console.error(TAG + ' start content failed: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
    }
    return this.contentStarted;
  }

  onConfigurationUpdate(config: Configuration) {
    super.onConfigurationUpdate(config);
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam) {
    this.context.eventHub.on('genofficePermissionGranted', () => {
      this.startContentIfPossible();
    });
    super.onCreate(want, launchParam);
  }

  async onDestroy(): Promise<void> {
    await super.onDestroy();
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    this.pendingWindowStage = windowStage;
    if (this.startContentIfPossible()) {
      return;
    }
    console.info(TAG + ' waiting for full-disk file access permission');
    windowStage.loadContent('pages/PermissionGuide', (err) => {
      if (err.code) {
        console.error(TAG + ' load permission guide failed: ' + JSON.stringify(err));
      }
    });
  }

  onWindowStageDestroy() {
    if (!this.contentStarted) {
      this.pendingWindowStage = null;
      return;
    }
    super.onWindowStageDestroy();
  }

  onForeground() {
    super.onForeground();
    this.startContentIfPossible();
  }

  onBackground() {
    super.onBackground();
  }

  protected isAppEntry(): boolean {
    return true;
  }
}
