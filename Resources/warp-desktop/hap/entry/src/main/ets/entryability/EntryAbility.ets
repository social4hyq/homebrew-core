import { KeyboardAvoidMode, window } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import emitter from '@ohos.events.emitter';
import { AbilityConstant, Configuration, Permissions, Want } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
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

const HOST_HOME = '/storage/Users/currentUser';
const FULL_DISK_PERMISSION: Permissions = 'ohos.permission.ACCESS_USER_FULL_DISK';
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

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
  private nativeCreated: boolean = false;
  private windowStageStarted: boolean = false;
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
      console.info('WarpOHOS full-disk permission state changed to granted');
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
      if (fileIo.accessSync(`${HOST_HOME}/.harmonybrew/bin/brew`) || fileIo.accessSync('/opt/harmonybrew/bin/brew')) {
        return true;
      }
    } catch (error) {
      // Fall through to check home directory visibility.
    }
    try {
      return fileIo.listFileSync(HOST_HOME, { listNum: 1 }).length > 0;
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
      console.warn(
        `WarpOHOS watch full-disk permission failed: ${failure.message ? failure.message : JSON.stringify(error)}`,
      );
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
      console.warn(
        `WarpOHOS restartApp deferred: ${failure.message ? failure.message : JSON.stringify(error)}`,
      );
      this.context.eventHub.emit('warpRestartRequired');
      return false;
    }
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

  private requestRuntimePermissions(): void {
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

  private ensureNativeCreated(allowRestart: boolean): boolean {
    if (this.nativeCreated) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      console.info('WarpOHOS full-disk permission granted mid-session but host directory is not yet mounted');
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit('warpRestartRequired');
      }
      return false;
    }
    const want = this.pendingWant;
    const launchParam = this.pendingLaunchParam;
    if (want === null || launchParam === null) {
      return false;
    }
    this.nativeCreated = true;
    this.unregisterPermissionWatcher();
    const startMs = Date.now();
    this.copyBundledResources();
    console.info('WarpOHOS weak sandbox access granted; starting native UI');
    super.onCreate(want, launchParam);
    console.info(`WarpOHOS native onCreate completed in ${Date.now() - startMs}ms`);
    this.requestRuntimePermissions();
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
    const parameters = want.parameters;
    const hideRequested = parameters !== undefined && parameters['hide'] === true;
    const bootLaunch = launchParam !== undefined &&
      launchParam.launchReason === AbilityConstant.LaunchReason.AUTO_STARTUP;
    this.startHidden = bootLaunch || hideRequested;
    this.pendingWant = want;
    this.pendingLaunchParam = launchParam;
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on('warpPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.on('warpRestartApp', this.onRestartAppEvent);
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
      console.warn(
        `WarpOHOS watch windowStageEvent failed: ${failure.message ? failure.message : JSON.stringify(error)}`,
      );
    }
    console.info('WarpOHOS waiting for full-disk file access permission');
    windowStage.loadContent('pages/Index').catch((error: BusinessError) => {
      console.error(
        `WarpOHOS load permission guide failed: ${error.message ? error.message : JSON.stringify(error)}`,
      );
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
    this.context.eventHub.off('warpPermissionGranted', this.onPermissionGrantedEvent);
    this.context.eventHub.off('warpRestartApp', this.onRestartAppEvent);
    if (this.nativeCreated) {
      return super.onDestroy();
    }
    return Promise.resolve();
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
