import { AbilityConstant, Configuration, Permissions, Want } from "@kit.AbilityKit";
import abilityAccessCtrl from "@ohos.abilityAccessCtrl";
import bundleManager from "@ohos.bundle.bundleManager";
import { BusinessError } from "@kit.BasicServicesKit";
import { window } from "@kit.ArkUI";
import fs from "@ohos.file.fs";
import { hilog } from "@kit.PerformanceAnalysisKit";
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";
import { AudioPlugin } from "@ohos-rs/ability-plugin-audio";
import { ClipboardPlugin } from "@ohos-rs/ability-plugin-clipboard";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { GlobalShortcutPlugin } from "@ohos-rs/ability-plugin-global-shortcut";
import { MenuPlugin } from "@ohos-rs/ability-plugin-menu";
import { NotificationPlugin } from "@ohos-rs/ability-plugin-notification";
import { PermissionPlugin } from "@ohos-rs/ability-plugin-permission";
import { SystemStatePlugin } from "@ohos-rs/ability-plugin-system-state";
import { UrlPlugin } from "@ohos-rs/ability-plugin-url";
import { WebviewPlugin } from "@ohos-rs/ability-plugin-webview";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";
import { PlatformStatePlugin } from "../plugins/PlatformStatePlugin";
import { WebviewLayoutPlugin } from "../plugins/WebviewLayoutPlugin";
import * as nativeModule from "librscode_app.so";

const TAG = "RscodeEntry";
const HOST_HOME = "/storage/Users/currentUser";
const FULL_DISK_PERMISSION: Permissions = "ohos.permission.ACCESS_USER_FULL_DISK";
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

export default class EntryAbility extends NativeAbility {
  public moduleName: string = "rscode_app";
  public defaultPage: boolean = true;
  public bridgePlugins = [
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new AudioPlugin()),
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new FilesPlugin()),
    new LazyPlugin(() => new GlobalShortcutPlugin()),
    new LazyPlugin(() => new MenuPlugin({ handleKeyboardShortcuts: false, showMenuBar: false })),
    new LazyPlugin(() => new NotificationPlugin({ scheme: "gpui-notification" })),
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new WebviewPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
    new LazyPlugin(() => new PlatformStatePlugin()),
    new LazyPlugin(() => new WebviewLayoutPlugin()),
  ];

  private clipboardPermissionRequested: boolean = false;
  private nativeCreated: boolean = false;
  private nativeStarted: boolean = false;
  private windowStageStarted: boolean = false;
  private grantedAtLaunch: boolean = false;
  private restartRequested: boolean = false;
  private pendingWant: Want | null = null;
  private pendingLaunchParam: AbilityConstant.LaunchParam | null = null;
  private windowStage: window.WindowStage | null = null;
  private permissionWatcherRegistered: boolean = false;
  private windowStageEventWatched: boolean = false;
  private pendingNewWants: string[] = [];

  private readonly onPermissionGrantedEvent = (): void => {
    this.activateNative(true);
  };

  private readonly onRestartAppEvent = (): void => {
    this.restartForFreshSandbox();
  };

  private readonly onPermissionStateChange = (info: abilityAccessCtrl.PermissionStateChangeInfo): void => {
    if (info.change === abilityAccessCtrl.PermissionStateChangeType.PERMISSION_GRANTED_OPER) {
      hilog.info(0x0000, TAG, "full-disk permission state changed to granted");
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
      if (manager.checkAccessTokenSync(tokenId, "ohos.permission.CUSTOM_SANDBOX") !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, FULL_DISK_PERMISSION) ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, "ohos.permission.READ_WRITE_USER_FILE") ===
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

  private hasDeclaredPermission(permission: string): boolean {
    try {
      const bundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_REQUESTED_PERMISSION,
      );
      const declared = bundleInfo.reqPermissionDetails ?? [];
      return declared.length === 0 || declared.some((item) => item.name === permission);
    } catch (error) {
      return true;
    }
  }

  private scheduleClipboardPermission(): void {
    if (this.clipboardPermissionRequested) {
      return;
    }
    this.clipboardPermissionRequested = true;
    // A Developer ID sideload .app filters out the ACL-only READ_PASTEBOARD
    // permission, so only request it when the installed HAP declares it.
    if (!this.hasDeclaredPermission("ohos.permission.READ_PASTEBOARD")) {
      return;
    }
    // Present the runtime grant after the window exists so cross-application
    // clipboard reads succeed once the user allows it.
    setTimeout(() => {
      void this.requestClipboardPermission();
    }, 500);
  }

  private registerPermissionWatcher(): void {
    if (this.permissionWatcherRegistered) {
      return;
    }
    try {
      abilityAccessCtrl.createAtManager().on(
        "selfPermissionStateChange",
        WATCHED_PERMISSIONS,
        this.onPermissionStateChange,
      );
      this.permissionWatcherRegistered = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, "watch full-disk permission failed: %{public}s",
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
        "selfPermissionStateChange",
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
      this.windowStage.off("windowStageEvent", this.handlePermissionWindowStageEvent);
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
      hilog.warn(0x0000, TAG, "restartApp deferred: %{public}s",
        failure.message ? failure.message : JSON.stringify(error));
      this.context.eventHub.emit("rscodeRestartRequired");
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
      hilog.info(0x0000, TAG, "full-disk permission granted mid-session but host directory is not yet mounted");
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit("rscodeRestartRequired");
      }
      return false;
    }
    const want = this.pendingWant;
    const launchParam = this.pendingLaunchParam;
    if (want === null || launchParam === null) {
      return false;
    }
    if (typeof nativeModule.init !== "function") {
      throw new Error("RSCode native module is unavailable");
    }
    this.nativeCreated = true;
    this.unregisterPermissionWatcher();
    // Hand the cold-start Want parameters to the native module before init()
    // starts the workbench, so a launcher can pass command-line arguments.
    if (typeof nativeModule.setLaunchWant === "function") {
      nativeModule.setLaunchWant(JSON.stringify(want.parameters ?? {}));
    }
    super.onCreate(want, launchParam);
    return true;
  }

  private startNativeWorkbench(): void {
    if (this.nativeStarted) {
      return;
    }
    this.nativeStarted = true;
    try {
      if (typeof nativeModule.startDesktop !== "function") {
        throw new Error("startDesktop is unavailable");
      }
      hilog.info(0x0000, TAG, "weak sandbox access granted; starting native workbench");
      nativeModule.startDesktop();
    } catch (error) {
      const failure = error as BusinessError;
      hilog.error(0x0000, TAG, "start native workbench failed: %{public}s",
        failure.message ? failure.message : JSON.stringify(error));
    }
    if (this.pendingNewWants.length > 0 && typeof nativeModule.handleNewWant === "function") {
      const pending = this.pendingNewWants.splice(0);
      for (const payload of pending) {
        nativeModule.handleNewWant(payload);
      }
    }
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
      this.scheduleClipboardPermission();
    }
    return true;
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.pendingWant = want;
    this.pendingLaunchParam = launchParam;
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.context.eventHub.on("rscodePermissionGranted", this.onPermissionGrantedEvent);
    this.context.eventHub.on("rscodeRestartApp", this.onRestartAppEvent);
    if (!this.ensureNativeCreated(false)) {
      this.registerPermissionWatcher();
    }
  }

  override onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const payload = JSON.stringify(want.parameters ?? {});
    if (!this.nativeCreated) {
      this.pendingNewWants.push(payload);
      if (this.pendingWant === null) {
        this.pendingWant = want;
        this.pendingLaunchParam = launchParam;
      }
      this.activateNative(true);
      return;
    }
    if (typeof nativeModule.handleNewWant === "function") {
      nativeModule.handleNewWant(payload);
    }
    super.onNewWant(want, launchParam);
  }

  override onWindowStageCreate(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
    if (this.activateNative(false)) {
      return;
    }
    try {
      windowStage.on("windowStageEvent", this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, TAG, "watch windowStageEvent failed: %{public}s",
        failure.message ? failure.message : JSON.stringify(error));
    }
    windowStage.loadContent("pages/Index").catch((error: BusinessError) => {
      hilog.error(0x0000, TAG, "load permission guide failed: %{public}s", JSON.stringify(error));
    });
  }

  protected override async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    if (!this.nativeCreated) {
      await windowStage.loadContent("pages/Index");
      return;
    }
    // NativeAbility.onWindowStageCreate runs after the asynchronous NAPI init
    // transaction, so startDesktop() must wait until this lifecycle stage.
    this.startNativeWorkbench();
    await super.loadWindowStageContent(windowStage);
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
    this.context.eventHub.off("rscodePermissionGranted", this.onPermissionGrantedEvent);
    this.context.eventHub.off("rscodeRestartApp", this.onRestartAppEvent);
    if (this.nativeCreated) {
      return super.onDestroy();
    }
    return Promise.resolve();
  }

  private async requestClipboardPermission(): Promise<void> {
    try {
      const manager = abilityAccessCtrl.createAtManager();
      const result = await manager.requestPermissionsFromUser(
        this.context,
        ["ohos.permission.READ_PASTEBOARD"] as Permissions[],
      );
      const code = result.authResults?.[0] ?? -1;
      if (code !== 0) {
        hilog.warn(0x0000, TAG, "READ_PASTEBOARD request returned %{public}d", code);
      }
    } catch (error) {
      hilog.warn(0x0000, TAG, "READ_PASTEBOARD request failed: %{public}s", String(error));
    }
  }
}
