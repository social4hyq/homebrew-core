import { AbilityConstant, Configuration, ConfigurationConstant, Permissions, UIAbility, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  private pendingUri: string = '';
  private clipboardPermissionRequested: boolean = false;
  private windowStage: window.WindowStage | null = null;
  private contentLoaded: boolean = false;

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
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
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

  private loadMainContent(): void {
    if (this.contentLoaded || !this.hasWeakSandboxAccess()) {
      return;
    }
    const stage = this.windowStage;
    if (stage === null) {
      return;
    }
    this.contentLoaded = true;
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
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.emitColorMode(this.context.config.colorMode);
    this.pendingUri = want.uri ?? '';
    this.context.eventHub.on('ghosttyPermissionGranted', () => {
      this.loadMainContent();
    });
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (want.uri) {
      if (this.contentLoaded) {
        this.emitUri(want.uri);
      } else {
        this.pendingUri = want.uri;
      }
    }
  }

  onForeground(): void {
    this.loadMainContent();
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

  onDestroy(): void {
    try {
      this.context.eventHub.emit('appDestroy');
    } catch (error) {
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    this.windowStage = stage;
    if (this.hasWeakSandboxAccess()) {
      this.loadMainContent();
    } else {
      stage.loadContent('pages/PermissionGuide', (err) => {
        if (err) {
          const failure = err as BusinessError;
          console.error('Ghostty permission guide failed: ' + failure.message);
        }
      });
    }
  }
}
