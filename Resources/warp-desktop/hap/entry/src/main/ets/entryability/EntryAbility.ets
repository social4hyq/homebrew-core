import { KeyboardAvoidMode, window } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import emitter from '@ohos.events.emitter';
import { AbilityConstant, abilityAccessCtrl, bundleManager, Permissions, Want } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import {
  BridgeLifecycleEvent,
  BridgePluginHookContext,
  LazyPlugin,
  NativeAbility,
} from '@ohos-rs/ability';
import { AccessibilityPlugin } from '@ohos-rs/ability-plugin-accessibility';
import { AppControlPlugin } from '@ohos-rs/ability-plugin-app-control';
import { ClipboardPlugin } from '@ohos-rs/ability-plugin-clipboard';
import { FilesPlugin } from '@ohos-rs/ability-plugin-files';
import { NotificationPlugin } from '@ohos-rs/ability-plugin-notification';
import { PermissionPlugin } from '@ohos-rs/ability-plugin-permission';
import { ProcessPlugin } from '@ohos-rs/ability-plugin-process';
import { SystemStatePlugin } from '@ohos-rs/ability-plugin-system-state';
import { UrlPlugin } from '@ohos-rs/ability-plugin-url';
import { WindowPlugin } from '@ohos-rs/ability-plugin-window';
import { WarpSystemPlugin } from '../plugin/WarpSystemPlugin';

class WarpWindowPlugin extends WindowPlugin {
  override async onLifecycle(
    event: BridgeLifecycleEvent,
    context: BridgePluginHookContext,
  ): Promise<void> {
    await super.onLifecycle(event, context);
    if (event.kind === 'ui-context-ready') {
      context.getUIContext().setKeyboardAvoidMode(KeyboardAvoidMode.RESIZE);
    }
  }
}

export default class EntryAbility extends NativeAbility {
  public moduleName: string = 'warp_ohos';
  public defaultPage: boolean = true;
  private startHidden: boolean = false;
  private launchNative: boolean = false;
  private mainWindow: window.Window | null = null;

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

  private activateNativeIfPossible(switchContent: boolean): boolean {
    if (this.launchNative) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    this.launchNative = true;
    console.info('WarpOHOS weak sandbox access granted; starting native UI');
    const mainWindow = this.mainWindow;
    if (switchContent && mainWindow !== null) {
      mainWindow.loadContentByName('NativeAbility').catch((error: BusinessError) => {
        console.error(`WarpOHOS load native content failed: ${JSON.stringify(error)}`);
      });
    }
    return true;
  }

  private copyBundledResources(): void {
    const copyStart = Date.now();
    const bundleInfo = bundleManager.getBundleInfoForSelfSync(
      bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT,
    );
    const version: string = bundleInfo.versionName;
    const destination = `${this.context.filesDir}/warp-resources`;
    const marker = `${destination}/.bundled-version`;
    try {
      if (fileIo.readTextSync(marker) === version) {
        console.info(`WarpOHOS bundled resources already current (${Date.now() - copyStart}ms)`);
        return;
      }
    } catch (_) {
      // Marker is absent on first launch or after an upgrade.
    }

    const resourceManager = this.context.resourceManager;
    const writeFile = (path: string, content: Uint8Array): void => {
      const file = fileIo.openSync(
        path,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE,
      );
      try {
        fileIo.writeSync(file.fd, content.buffer as ArrayBuffer);
      } finally {
        fileIo.closeSync(file);
      }
    };
    const copyDirectory = (rawPath: string, destinationPath: string): void => {
      try {
        fileIo.mkdirSync(destinationPath, true);
      } catch (_) {
        // Directory already exists.
      }
      const entries = resourceManager.getRawFileListSync(rawPath);
      for (const entry of entries) {
        const rawChild = `${rawPath}/${entry}`;
        const destinationChild = `${destinationPath}/${entry}`;
        let isDirectory = false;
        try {
          resourceManager.getRawFileListSync(rawChild);
          isDirectory = true;
        } catch (_) {
          isDirectory = false;
        }
        if (isDirectory) {
          copyDirectory(rawChild, destinationChild);
        } else {
          writeFile(destinationChild, resourceManager.getRawFileContentSync(rawChild));
        }
      }
    };

    try {
      copyDirectory('warp-resources', destination);
      const markerFile = fileIo.openSync(
        marker,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC | fileIo.OpenMode.READ_WRITE,
      );
      try {
        fileIo.writeSync(markerFile.fd, version);
      } finally {
        fileIo.closeSync(markerFile);
      }
      console.info(`WarpOHOS bundled resources copied in ${Date.now() - copyStart}ms`);
    } catch (error) {
      console.warn(
        `WarpOHOS bundled resources copy failed after ${Date.now() - copyStart}ms: ${String(error)}`,
      );
    }
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const parameters = want.parameters;
    const hideRequested = parameters !== undefined && parameters['hide'] === true;
    const bootLaunch = launchParam !== undefined &&
      launchParam.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    this.startHidden = bootLaunch || hideRequested;
    const onCreateStart = Date.now();
    this.copyBundledResources();
    this.context.eventHub.on('warpPermissionGranted', () => {
      this.activateNativeIfPossible(true);
    });
    super.onCreate(want, launchParam);
    console.info(`WarpOHOS EntryAbility.onCreate completed in ${Date.now() - onCreateStart}ms`);
    let declaredPermissions: Array<string> = [];
    try {
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_REQUESTED_PERMISSION,
      );
      declaredPermissions = (bundleInfo.reqPermissionDetails ?? []).map((item) => item.name);
    } catch (_) {
      // Fall back to requesting the base permissions.
    }
    const permissions: Array<Permissions> = [];
    for (const permission of ['ohos.permission.READ_PASTEBOARD', 'ohos.permission.MICROPHONE']) {
      if (declaredPermissions.length === 0 || declaredPermissions.includes(permission)) {
        permissions.push(permission as Permissions);
      }
    }
    const microphoneIndex = permissions.indexOf('ohos.permission.MICROPHONE');
    const reportMicrophone = (granted: boolean): void => {
      AppStorage.setOrCreate('warpMicrophoneGranted', granted);
      emitter.emit(
        { eventId: 9001, priority: emitter.EventPriority.HIGH },
        { data: { granted: granted ? 1 : 0 } },
      );
    };
    if (permissions.length === 0) {
      reportMicrophone(false);
      return;
    }
    abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(this.context, permissions)
      .then((result) => {
        const authResults: number[] = result.authResults ?? [];
        const microphoneGranted: boolean = microphoneIndex >= 0 &&
          microphoneIndex < authResults.length && authResults[microphoneIndex] === 0;
        console.info(
          `WarpOHOS permissions authResults=${JSON.stringify(authResults)} microphone=${microphoneGranted}`,
        );
        reportMicrophone(microphoneGranted);
      })
      .catch((error: Error) => {
        console.warn(`WarpOHOS permission request failed: ${error.message}`);
        reportMicrophone(false);
      });
  }

  protected override async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    try {
      this.mainWindow = windowStage.getMainWindowSync();
    } catch (error) {
      const failure = error as BusinessError;
      console.warn(`WarpOHOS resolve main window failed: ${failure.message ?? JSON.stringify(error)}`);
    }
    if (this.activateNativeIfPossible(false)) {
      await super.loadWindowStageContent(windowStage);
    } else {
      console.info('WarpOHOS waiting for full-disk file access permission');
      try {
        await windowStage.loadContent('pages/Index');
      } catch (error) {
        const failure = error as BusinessError;
        console.error(`WarpOHOS load permission guide failed: ${failure.message ?? JSON.stringify(error)}`);
      }
    }
  }

  override onForeground(): void {
    super.onForeground();
    this.activateNativeIfPossible(true);
  }

  public bridgePlugins = [
    new LazyPlugin(() => new NotificationPlugin({ scheme: 'warp-ohos' })),
    new LazyPlugin(() => new ProcessPlugin()),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new AccessibilityPlugin()),
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new WarpWindowPlugin()),
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new FilesPlugin()),
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new WarpSystemPlugin({ startHidden: this.startHidden })),
  ];
}
