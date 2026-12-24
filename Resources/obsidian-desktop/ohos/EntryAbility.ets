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

const TAG = 'OBSIDIAN-PERM';
const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

interface DocumentsPermissionResult {
  authResults: Array<number>;
}

export default class EntryAbility extends WebAbility {
  private pendingWindowStage: window.WindowStage | null = null;
  private contentStarted: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;

  private readonly onPermissionGrantedEvent = (): void => {
    this.startWebContentIfAllowed(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      hilog.info(0x0000, TAG, 'full-disk permission state changed to granted');
      this.startWebContentIfAllowed(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.startWebContentIfAllowed(true);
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
      hilog.warn(0x0000, TAG, 'watch full-disk permission failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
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
      hilog.warn(0x0000, TAG, 'restartApp deferred: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
      this.context.eventHub.emit('obsidianRestartRequired');
      return false;
    }
  }

  private startWebContentIfAllowed(allowRestart: boolean): boolean {
    if (this.contentStarted) {
      return true;
    }
    if (this.pendingWindowStage === null || !this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      hilog.info(0x0000, TAG, 'full-disk permission granted mid-session but host directory is not yet mounted');
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit('obsidianRestartRequired');
      }
      return false;
    }
    this.contentStarted = true;
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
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
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    super.onCreate(want, launchParam);
    this.context.eventHub.on('obsidianPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('obsidianRestartApp', this.onRestartAppEvent);
    if (!this.grantedAtLaunch) {
      this.registerPermissionWatcher();
    }
  }

  async onDestroy(): Promise<void> {
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('obsidianPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('obsidianRestartApp', this.onRestartAppEvent);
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
      FULL_DISK_PERMISSION) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
      hilog.info(0x0000, TAG, 'content ready: full-disk access already granted');
      return;
    }
    const permissions: Array<Permissions> =
      ['ohos.permission.READ_WRITE_DOCUMENTS_DIRECTORY'];
    hilog.info(0x0000, TAG,
      'content ready: requesting documents permission');
    atManager.requestPermissionsFromUser(this.context, permissions)
      .then((res: DocumentsPermissionResult) => {
        hilog.info(0x0000, TAG,
          'authResults: ' + JSON.stringify(res.authResults));
        if (res.authResults.length > 0 && res.authResults[0] === 0) {
          const prefsOptions: preferences.Options = { name: 'obsidian-shell' };
          const prefs = preferences.getPreferencesSync(this.context, prefsOptions);
          prefs.putSync('documentsPermissionGranted', true);
          prefs.flush();
        }
      })
      .catch((error: BusinessError) => {
        hilog.error(0x0000, TAG,
          'request failed: ' + JSON.stringify(error));
      });
  }

  onWindowStageCreate(windowStage: window.WindowStage) {
    this.pendingWindowStage = windowStage;
    if (this.startWebContentIfAllowed(false)) {
      return;
    }
    try {
      windowStage.on('windowStageEvent', this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'watch windowStageEvent failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
    windowStage.loadContent('pages/PermissionGuide', (err) => {
      if (err.code) {
        hilog.error(0x0000, TAG,
          'load permission guide failed: ' + JSON.stringify(err));
      }
    });
  }

  onWindowStageDestroy() {
    this.unregisterWindowStageWatcher();
    if (this.contentStarted) {
      super.onWindowStageDestroy();
    }
    this.pendingWindowStage = null;
    this.contentStarted = false;
  }

  onForeground() {
    super.onForeground();
    this.startWebContentIfAllowed(true);
  }

  onBackground() {
    super.onBackground();
  }

  protected isAppEntry(): boolean {
    return true;
  }
}
