import { AbilityConstant, Configuration, ConfigurationConstant, Permissions, UIAbility, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import fs from '@ohos.file.fs';

const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Permissions[] = [FULL_DISK_PERMISSION];

export default class EntryAbility extends UIAbility {
  private pendingUri: string = '';
  private clipboardPermissionRequested: boolean = false;
  private windowStage: window.WindowStage | null = null;
  private contentLoaded: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;

  private readonly onPermissionGrantedEvent = (): void => {
    this.loadMainContent(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      this.loadMainContent(true);
    }
  };

  private readonly handlePermissionWindowStageEvent = (event: window.WindowStageEventType): void => {
    if (event === window.WindowStageEventType.ACTIVE || event === window.WindowStageEventType.SHOWN) {
      this.loadMainContent(true);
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
      console.warn('Ghostty watch full-disk permission failed: ' +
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
      console.warn('Ghostty restartApp deferred: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
      try {
        this.context.eventHub.emit('ghosttyRestartRequired');
      } catch (emitError) {
      }
      return false;
    }
  }

  private requestClipboardPermission(): void {
    if (this.clipboardPermissionRequested) {
      return;
    }
    this.clipboardPermissionRequested = true;
    try {
      const manager = abilityAccessCtrl.createAtManager();
      manager.requestPermissionsFromUser(
        this.context,
        ['ohos.permission.READ_PASTEBOARD'] as Permissions[]
      ).catch(() => {});
    } catch (error) {
    }
  }

  private emitUri(uri: string): void {
    if (!uri) {
      return;
    }
    try {
      this.context.eventHub.emit('ghosttyUri', uri);
    } catch (error) {
    }
  }

  private emitColorMode(colorMode: ConfigurationConstant.ColorMode | undefined): void {
    try {
      this.context.eventHub.emit('systemColorMode',
        colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (error) {
    }
  }

  private loadMainContent(allowRestart: boolean): boolean {
    if (this.contentLoaded) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        try {
          this.context.eventHub.emit('ghosttyRestartRequired');
        } catch (error) {
        }
      }
      return false;
    }
    const stage = this.windowStage;
    if (stage === null) {
      return false;
    }
    this.contentLoaded = true;
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    stage.loadContent('pages/Index', (err) => {
      if (err) {
        this.contentLoaded = false;
        return;
      }
      setTimeout(() => this.requestClipboardPermission(), 500);
      if (this.pendingUri.length > 0) {
        const uri = this.pendingUri;
        this.pendingUri = '';
        setTimeout(() => this.emitUri(uri), 250);
      }
    });
    return true;
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.emitColorMode(this.context.config.colorMode);
    this.pendingUri = want.uri ?? '';
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on('ghosttyPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('ghosttyRestartApp', this.onRestartAppEvent);
    if (!this.grantedAtLaunch) {
      this.registerPermissionWatcher();
    }
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (want.uri) {
      if (this.contentLoaded) {
        this.emitUri(want.uri);
      } else {
        this.pendingUri = want.uri;
      }
    }
    if (!this.contentLoaded) {
      this.loadMainContent(true);
    }
  }

  onForeground(): void {
    this.loadMainContent(true);
  }

  onBackground(): void {
    try {
      this.context.eventHub.emit('appBackground');
    } catch (error) {
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.emitColorMode(newConfig.colorMode);
  }

  onWindowStageDestroy(): void {
    this.unregisterWindowStageWatcher();
    this.windowStage = null;
  }

  onDestroy(): void {
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off('ghosttyPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('ghosttyRestartApp', this.onRestartAppEvent);
    try {
      this.context.eventHub.emit('appDestroy');
    } catch (error) {
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.windowStage = stage;
    if (this.loadMainContent(false)) {
      return;
    }
    try {
      stage.on('windowStageEvent', this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      console.warn('Ghostty watch windowStageEvent failed: ' +
        (failure.message ? failure.message : JSON.stringify(error)));
    }
    stage.loadContent('pages/PermissionGuide', (err) => {
      if (err) {
        const failure = err as BusinessError;
        console.error('Ghostty permission guide failed: ' + failure.message);
      }
    });
  }
}
