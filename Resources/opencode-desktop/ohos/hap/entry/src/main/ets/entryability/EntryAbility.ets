import { AbilityConstant, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import fs from '@ohos.file.fs';
import hilog from '@ohos.hilog';
import { NativeAbility } from '@ohos-rs/ability';
import * as nativeModule from 'libopencode_desktop_ohos.so';

const TAG = 'OpenCode';

export default class EntryAbility extends NativeAbility {
  public moduleName: string = 'opencode_desktop_ohos';
  public defaultPage: boolean = true;
  public bridgePlugins = [];

  private nativeReady: boolean = false;
  private launchNative: boolean = false;
  private mainWindow: window.Window | null = null;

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

  private activateNativeIfPossible(switchContent: boolean): boolean {
    if (this.launchNative) {
      return true;
    }
    if (!this.nativeReady || !this.hasWeakSandboxAccess()) {
      return false;
    }
    this.startNative();
    const mainWindow = this.mainWindow;
    if (switchContent && mainWindow !== null) {
      mainWindow.loadContentByName('NativeAbility').catch((error: BusinessError) => {
        hilog.error(0x0000, TAG, 'load OpenCode content failed: %{public}s', JSON.stringify(error));
      });
    }
    return true;
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== 'function') {
      throw new Error('OpenCode native module is unavailable');
    }
    this.context.eventHub.on('opencodePermissionGranted', () => {
      this.activateNativeIfPossible(true);
    });
    hilog.info(0x0000, TAG, 'EntryAbility onCreate');
    super.onCreate(want, launchParam);
  }

  protected override async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    try {
      this.mainWindow = windowStage.getMainWindowSync();
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, 'resolve main window failed: %{public}s',
        failure.message ? failure.message : JSON.stringify(error));
    }
    this.nativeReady = true;
    if (this.activateNativeIfPossible(false)) {
      await super.loadWindowStageContent(windowStage);
    } else {
      await windowStage.loadContent('pages/Index');
    }
  }

  override onForeground(): void {
    super.onForeground();
    this.activateNativeIfPossible(true);
  }
}
