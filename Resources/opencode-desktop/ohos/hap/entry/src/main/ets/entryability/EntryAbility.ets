import { AbilityConstant, Configuration, ConfigurationConstant, Permissions, Want } from '@kit.AbilityKit';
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
const MICROPHONE_PERMISSION: Permissions = 'ohos.permission.MICROPHONE';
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
  private micPermissionRequested: boolean = false;
  private micPermissionTimer: number = -1;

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

  private bundledBinaryPath(name: string): string {
    // OHOS installs the HAP's libs/<abi> entries under the normalized
    // <bundleCodeDir>/libs/arm64 directory on this device.
    const nativeLibraryPath = this.context.applicationInfo?.nativeLibraryPath ?? '';
    const nativeDir = nativeLibraryPath.startsWith('/')
      ? nativeLibraryPath
      : `${this.context.bundleCodeDir}/${nativeLibraryPath}`;
    const candidates = [
      nativeLibraryPath.length > 0 ? `${nativeDir}/${name}` : '',
      `${this.context.bundleCodeDir}/libs/arm64/${name}`,
      `${this.context.bundleCodeDir}/libs/arm64-v8a/${name}`,
      `${this.context.filesDir}/../libs/arm64/${name}`,
      `${this.context.filesDir}/../libs/arm64-v8a/${name}`,
    ];
    for (const path of candidates) {
      if (path.length === 0) {
        continue;
      }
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

  private bundledCliPath(): string {
    return this.bundledBinaryPath('opencode.bin');
  }

  private bundledHexPath(): string {
    return this.bundledBinaryPath('libopencode_hex.so');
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
      const hex = this.bundledHexPath();
      hilog.info(0x0000, TAG, 'start native desktop, bundled CLI=%{public}s', cli);
      hilog.info(0x0000, TAG, 'start native desktop, bundled Hex=%{public}s', hex);
      nativeModule.startDesktop(cli, hex);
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

  private stopHexPermissionWatch(): void {
    if (this.micPermissionTimer !== -1) {
      clearInterval(this.micPermissionTimer);
      this.micPermissionTimer = -1;
    }
  }

  private requestMicrophoneWhenHexEnabled(): void {
    if (this.micPermissionRequested || this.micPermissionTimer !== -1) {
      return;
    }
    const check = (): void => {
      if (this.micPermissionRequested) {
        return;
      }
      if (!nativeModule.hexEnabled()) {
        return;
      }
      this.micPermissionRequested = true;
      this.stopHexPermissionWatch();
      try {
        const manager = abilityAccessCtrl.createAtManager();
        const bundle = bundleManager.getBundleInfoForSelfSync(
          bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
        if (manager.checkAccessTokenSync(bundle.appInfo.accessTokenId, MICROPHONE_PERMISSION) ===
          abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
          hilog.info(0x0000, TAG, 'microphone permission already granted');
          return;
        }
        manager.requestPermissionsFromUser(this.context, [MICROPHONE_PERMISSION])
          .then((result) => {
            const granted = result.authResults.length > 0 && result.authResults[0] === 0;
            hilog.info(0x0000, TAG, 'microphone permission granted=%{public}s',
              granted ? 'true' : 'false');
          })
          .catch((error: BusinessError) => {
            hilog.warn(0x0000, TAG, 'microphone permission request failed: %{public}s',
              error.message ? error.message : JSON.stringify(error));
          });
      } catch (error) {
        const failure = error as BusinessError;
        hilog.warn(0x0000, TAG, 'microphone permission check failed: %{public}s',
          failure.message ? failure.message : JSON.stringify(error));
      }
    };
    this.micPermissionTimer = setInterval(check, 250);
    check();
  }

  private hideWindowDecor(stage: window.WindowStage): void {
    try {
      const w = stage.getMainWindowSync();
      w.setWindowDecorVisible(false);
      w.setWindowTitleButtonVisible(false, false, false);
      w.setWindowTitleMoveEnabled(false);
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'hideWindowDecor failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
  }

  override async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    this.hideWindowDecor(windowStage);
    try {
      await windowStage.loadContent('pages/RuneMain', LocalStorage.getShared());
    } catch (error) {
      const failure = error as BusinessError;
      throw new Error('Unable to load RuneMain content: ' + (failure.message ? failure.message : String(error)));
    }
    this.hideWindowDecor(windowStage);
    setTimeout(() => this.hideWindowDecor(windowStage), 800);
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
      this.requestMicrophoneWhenHexEnabled();
    }
    return true;
  }

  private syncSystemColorMode(colorMode?: ConfigurationConstant.ColorMode): void {
    const mode = colorMode !== undefined ? colorMode : this.context.config?.colorMode;
    if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      try { nativeModule.setSystemDark(false); } catch (_) {}
    } else if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
      try { nativeModule.setSystemDark(true); } catch (_) {}
    }
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.syncSystemColorMode();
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
    this.hideWindowDecor(windowStage);
    if (this.activateNative(false)) {
      this.hideWindowDecor(windowStage);
      setTimeout(() => {
        if (this.windowStage !== null) {
          this.hideWindowDecor(this.windowStage);
        }
      }, 800);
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
    this.syncSystemColorMode(newConfig.colorMode);
    if (this.nativeCreated) {
      super.onConfigurationUpdate(newConfig);
    }
  }

  override onForeground(): void {
    this.syncSystemColorMode();
    if (this.nativeCreated) {
      super.onForeground();
    }
    this.activateNative(true);
  }

  override onDestroy(): Promise<void> {
    this.stopHexPermissionWatch();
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
