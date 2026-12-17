import { AbilityConstant, abilityAccessCtrl, Permissions, Want } from "@kit.AbilityKit";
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

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== "function") {
      throw new Error("RSCode native module is unavailable");
    }
    // Hand the cold-start Want parameters to the native module before init()
    // starts the workbench, so a launcher can pass command-line arguments.
    if (typeof nativeModule.setLaunchWant === "function") {
      nativeModule.setLaunchWant(JSON.stringify(want.parameters ?? {}));
    }
    super.onCreate(want, launchParam);
  }

  override onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.handleNewWant === "function") {
      nativeModule.handleNewWant(JSON.stringify(want.parameters ?? {}));
    }
    super.onNewWant(want, launchParam);
  }

  override onWindowStageCreate(windowStage: window.WindowStage): void {
    super.onWindowStageCreate(windowStage);
    if (this.clipboardPermissionRequested) {
      return;
    }
    this.clipboardPermissionRequested = true;
    // Present the runtime grant after the window exists so cross-application
    // clipboard reads succeed once the user allows it.
    setTimeout(() => {
      void this.requestClipboardPermission();
    }, 500);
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
