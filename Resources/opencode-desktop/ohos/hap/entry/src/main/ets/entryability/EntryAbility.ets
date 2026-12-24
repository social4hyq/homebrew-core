import { AbilityConstant, Configuration, Permissions, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import fs from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import { NativeAbility } from '@ohos-rs/ability';
import * as nativeModule from 'libopencode_desktop_ohos.so';

const TAG = 'OpenCode';

const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

export default class EntryAbility extends NativeAbility {
  public moduleName: string = 'opencode_desktop_ohos';
  public defaultPage: boolean = true;
  public bridgePlugins = [];

  private nativeCreated: boolean = false;
  private windowStageStarted: boolean = false;
  private launchNative: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private pendingWant: Want | null = null;
  private pendingLaunchParam: AbilityConstant.LaunchParam | null = null;
  private windowStage: window.WindowStage | null = null;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;

  private readonly onPermissionGrantedEvent = (): void => {
    this.activateNative(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      hilog.info(0x0000, TAG, 'full-disk permission state changed to granted');
      this.activateNative(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.activateNative(true);
    }
  };

  private hasWeakSandboxAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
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
      if (fs.accessSync(`${HOST_HOME}/Documents`)) {
        return true;
      }
    } catch (error) {
      // Fall through to check home directory visibility.
    }
    try {
      return fs.listFileSync(HOST_HOME, { listNum: 1 }).length > 0;
    } catch (error) {
      return false;
    }
  }

  private bundledCliPath(): string {
    // OHOS installs the HAP's libs/<abi> entries under the normalized
    // <bundleCodeDir>/libs/arm64 directory on this device.
    const candidates = [
      `${this.context.bundleCodeDir}/libs/arm64/opencode.bin`,
      `${this.context.bundleCodeDir}/libs/arm64-v8a/opencode.bin`,
      `${this.context.filesDir}/../libs/arm64/opencode.bin`,
      `${this.context.filesDir}/../libs/arm64-v8a/opencode.bin`,
    ];
    for (const path of candidates) {
      try {
        if (fs.accessSync(path)) {
          return path;
        }
      } catch (error) {
        // Try the next candidate.
      }
    }
    return '';
  }

  private startNative(): void {
    if (this.launchNative) {
      return;
    }
    this.launchNative = true;
    try {
      if (typeof nativeModule.startDesktop !== 'function') {
        throw new Error('startDesktop is unavailable');
      }
      const cli = this.bundledCliPath();
      hilog.info(0x0000, TAG, 'start native desktop, bundled CLI=%{public}s', cli);
      nativeModule.startDesktop(cli);
    } catch (error) {
      const failure = error as BusinessError;
      hilog.error(0x0000, TAG, 'start native desktop failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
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
    if (!this.windowStageEventWatched || this.windowStage === null) {
      this.windowStageEventWatched = false;
      return;
    }
    this.windowStageEventWatched = false;
    try {
      this.windowStage.off('windowStageEvent', this.handlePermissionWindowStageEvent);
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
      this.context.eventHub.emit('opencodeRestartRequired');
      return false;
    }
  }

  private ensureNativeCreated(allowRestart: boolean): boolean {
    if (this.nativeCreated) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      hilog.info(0x0000, TAG, 'full-disk permission granted mid-session but host directory is not yet mounted');
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit('opencodeRestartRequired');
      }
      return false;
    }
    const want = this.pendingWant;
    const launchParam = this.pendingLaunchParam;
    if (want === null || launchParam === null) {
      return false;
    }
    if (typeof nativeModule.init !== 'function') {
      throw new Error('OpenCode native module is unavailable');
    }
    this.nativeCreated = true;
    this.unregisterPermissionWatcher();
    hilog.info(0x0000, TAG, 'EntryAbility native start');
    super.onCreate(want, launchParam);
    this.startNative();
    return true;
  }

  private activateNative(allowRestart: boolean): boolean {
    if (!this.ensureNativeCreated(allowRestart)) {
      return false;
    }
    const windowStage = this.windowStage;
    if (windowStage !== null && !this.windowStageStarted) {
      this.windowStageStarted = true;
      this.unregisterWindowStageWatcher();
      super.onWindowStageCreate(windowStage);
    }
    return true;
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.pendingWant = want;
    this.pendingLaunchParam = launchParam;
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on('opencodePermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('opencodeRestartApp', this.onRestartAppEvent);
    if (!this.ensureNativeCreated(false)) {
      this.registerPermissionWatcher();
    }
  }

  override onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (!this.nativeCreated) {
      this.pendingWant = want;
      this.pendingLaunchParam = launchParam;
      this.activateNative(true);
      return;
    }
    super.onNewWant(want, launchParam);
  }

  override onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    if (this.activateNative(false)) {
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
    windowStage.loadContent('pages/Index').catch((error: BusinessError) => {
      hilog.error(0x0000, TAG, 'load permission guide failed: %{public}s', JSON.stringify(error));
    });
  }

  override onWindowStageDestroy(): void {
    this.unregisterWindowStageWatcher();
    if (this.windowStageStarted) {
      super.onWindowStageDestroy();
    }
    this.windowStage = null;
    this.windowStageStarted = false;
  }

  override onConfigurationUpdate(newConfig: Configuration): void {
    if (this.nativeCreated) {
      super.onConfigurationUpdate(newConfig);
    }
  }

  override onForeground(): void {
    if (this.nativeCreated) {
      super.onForeground();
    }
    this.activateNative(true);
  }

  override onDestroy(): Promise<void> {
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('opencodePermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('opencodeRestartApp', this.onRestartAppEvent);
    if (this.nativeCreated) {
      return super.onDestroy();
    }
    return Promise.resolve();
  }
}
