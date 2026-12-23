import { AbilityConstant, Permissions, Want } from "@kit.AbilityKit";
import abilityAccessCtrl from "@ohos.abilityAccessCtrl";
import bundleManager from "@ohos.bundle.bundleManager";
import { BusinessError } from "@kit.BasicServicesKit";
import { hilog } from "@kit.PerformanceAnalysisKit";
import window from "@ohos.window";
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
  private nativeReady: boolean = false;
  private launchNative: boolean = false;
  private mainWindow: window.Window | null = null;
  private pendingNewWants: string[] = [];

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
      return manager.checkAccessTokenSync(tokenId, "ohos.permission.ACCESS_USER_FULL_DISK") ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, "ohos.permission.READ_WRITE_USER_FILE") ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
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

  private activateNativeIfPossible(switchContent: boolean): boolean {
    if (this.launchNative) {
      return true;
    }
    if (!this.nativeReady || !this.hasWeakSandboxAccess()) {
      return false;
    }
    this.launchNative = true;
    try {
      if (typeof nativeModule.startDesktop !== "function") {
        throw new Error("startDesktop is unavailable");
      }
      hilog.info(0x0000, "RscodeEntry", "weak sandbox access granted; starting native workbench");
      nativeModule.startDesktop();
    } catch (error) {
      const failure = error as BusinessError;
      hilog.error(0x0000, "RscodeEntry", "start native workbench failed: %{public}s",
        failure.message ? failure.message : JSON.stringify(error));
    }
    if (this.pendingNewWants.length > 0 && typeof nativeModule.handleNewWant === "function") {
      const pending = this.pendingNewWants.splice(0);
      for (const payload of pending) {
        nativeModule.handleNewWant(payload);
      }
    }
    const mainWindow = this.mainWindow;
    if (switchContent && mainWindow !== null) {
      mainWindow.loadContentByName("NativeAbility").catch((error: BusinessError) => {
        hilog.error(0x0000, "RscodeEntry", "load RSCode content failed: %{public}s", JSON.stringify(error));
      });
    }
    this.scheduleClipboardPermission();
    return true;
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== "function") {
      throw new Error("RSCode native module is unavailable");
    }
    this.context.eventHub.on("rscodePermissionGranted", () => {
      this.activateNativeIfPossible(true);
    });
    // Hand the cold-start Want parameters to the native module before init()
    // starts the workbench, so a launcher can pass command-line arguments.
    if (typeof nativeModule.setLaunchWant === "function") {
      nativeModule.setLaunchWant(JSON.stringify(want.parameters ?? {}));
    }
    super.onCreate(want, launchParam);
  }

  override onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const payload = JSON.stringify(want.parameters ?? {});
    if (this.launchNative && typeof nativeModule.handleNewWant === "function") {
      nativeModule.handleNewWant(payload);
    } else {
      this.pendingNewWants.push(payload);
    }
    super.onNewWant(want, launchParam);
  }

  protected override async loadWindowStageContent(windowStage: window.WindowStage): Promise<void> {
    try {
      this.mainWindow = windowStage.getMainWindowSync();
    } catch (error) {
      const failure = error as BusinessError;
      hilog.warn(0x0000, "RscodeEntry", "resolve main window failed: %{public}s",
        failure.message ? failure.message : JSON.stringify(error));
    }
    this.nativeReady = true;
    if (this.activateNativeIfPossible(false)) {
      await super.loadWindowStageContent(windowStage);
    } else {
      await windowStage.loadContent("pages/Index");
    }
  }

  override onForeground(): void {
    super.onForeground();
    this.activateNativeIfPossible(true);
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
        hilog.warn(0x0000, "RscodeEntry", "READ_PASTEBOARD request returned %{public}d", code);
      }
    } catch (error) {
      hilog.warn(0x0000, "RscodeEntry", "READ_PASTEBOARD request failed: %{public}s", String(error));
    }
  }
}
