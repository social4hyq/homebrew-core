import window from '@ohos.window';
import Want from '@ohos.app.ability.Want';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import { Configuration } from '@ohos.app.ability.Configuration';
import { Permissions } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import fs from '@ohos.file.fs';
import { BusinessError } from '@kit.BasicServicesKit';

import { WebAbility } from 'web_engine';
import { SystemProxy } from './SystemProxy';

const TAG: string = 'T3CodeEntryAbility';
const HOST_HOME: string = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Permissions[] = [FULL_DISK_PERMISSION];

export default class EntryAbility extends WebAbility {
  private readonly systemProxy: SystemProxy = new SystemProxy();
  private contentStarted: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private pendingWindowStage: window.WindowStage | null = null;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;

  private readonly onPermissionGrantedEvent = (): void => {
    this.startContentIfPossible(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      console.info(TAG + ' full-disk permission state changed to granted');
      this.startContentIfPossible(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.startContentIfPossible(true);
    }
  };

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
      return manager.checkAccessTokenSync(tokenId, FULL_DISK_PERMISSION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private hasHostDirectoryAccess(): boolean {
    try {
      return fs.listFileSync(HOST_HOME, { listNum: 1 }).length > 0;
    } catch (error) {
      return false;
    }
  }

  private registerPermissionWatcher(): void {
    if (this.permissionWatcherRegistered) {
      return;
    }
    try {
      abilityAccessCtrl.createAtManager().on(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
      this.permissionWatcherRegistered = true;
    } catch (error) {
      const failure = error as BusinessError;
      console.warn(TAG + ' watch full-disk permission failed: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
    }
  }

  private unregisterPermissionWatcher(): void {
    if (!this.permissionWatcherRegistered) {
      return;
    }
    this.permissionWatcherRegistered = false;
    try {
      abilityAccessCtrl.createAtManager().off(
        'selfPermissionStateChange',
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private unregisterWindowStageWatcher(): void {
    if (!this.windowStageEventWatched || this.pendingWindowStage === null) {
      this.windowStageEventWatched = false;
      return;
    }
    this.windowStageEventWatched = false;
    try {
      this.pendingWindowStage.off('windowStageEvent', this.handlePermissionWindowStageEvent);
    } catch (error) {
      // Ignore cleanup failures.
    }
  }

  private restartForFreshSandbox(): boolean {
    if (this.restartRequested) {
      return true;
    }
    try {
      const restartWant: Want = {
        bundleName: this.context.abilityInfo.bundleName,
        abilityName: this.context.abilityInfo.name,
      };
      this.restartRequested = true;
      this.context.getApplicationContext().restartApp(restartWant);
      return true;
    } catch (error) {
      this.restartRequested = false;
      const failure = error as BusinessError;
      console.warn(TAG + ' restartApp deferred: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
      this.context.eventHub.emit('t3RestartRequired');
      return false;
    }
  }

  private startContentIfPossible(allowRestart: boolean): boolean {
    if (this.contentStarted) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      console.info(TAG + ' full-disk permission granted mid-session but host directory is not yet mounted');
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit('t3RestartRequired');
      }
      return false;
    }
    const stage = this.pendingWindowStage;
    if (stage === null) {
      return false;
    }
    this.contentStarted = true;
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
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
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.systemProxy.refresh(this.context.filesDir);
    this.context.eventHub.on('t3codePermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('t3RestartApp', this.onRestartAppEvent);
    if (!this.grantedAtLaunch) {
      this.registerPermissionWatcher();
    }
    super.onCreate(want, launchParam);
  }

  async onDestroy(): Promise<void> {
    this.systemProxy.cancel();
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('t3codePermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('t3RestartApp', this.onRestartAppEvent);
    await super.onDestroy();
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    this.pendingWindowStage = windowStage;
    if (this.startContentIfPossible(false)) {
      return;
    }
    try {
      windowStage.on('windowStageEvent', this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      console.warn(TAG + ' watch windowStageEvent failed: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
    }
    console.info(TAG + ' waiting for full-disk file access permission');
    windowStage.loadContent('pages/PermissionGuide', (err) => {
      if (err.code) {
        console.error(TAG + ' load permission guide failed: ' + JSON.stringify(err));
      }
    });
  }

  onWindowStageDestroy() {
    this.unregisterWindowStageWatcher();
    if (!this.contentStarted) {
      this.pendingWindowStage = null;
      return;
    }
    this.pendingWindowStage = null;
    this.contentStarted = false;
    super.onWindowStageDestroy();
  }

  onForeground() {
    super.onForeground();
    this.systemProxy.refresh(this.context.filesDir);
    this.startContentIfPossible(true);
  }

  onBackground() {
    super.onBackground();
  }

  protected isAppEntry(): boolean {
    return true;
  }
}
