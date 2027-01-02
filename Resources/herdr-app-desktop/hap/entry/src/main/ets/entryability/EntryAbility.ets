import { AbilityConstant, Permissions, Want } from "@kit.AbilityKit";
import { util } from "@kit.ArkTS";
import { fileIo as fs } from "@kit.CoreFileKit";
import { window } from "@kit.ArkUI";
import abilityAccessCtrl from "@ohos.abilityAccessCtrl";
import bundleManager from "@ohos.bundle.bundleManager";
import { BusinessError } from "@kit.BasicServicesKit";
import { LazyPlugin, NativeAbility } from "@ohos-rs/ability";
import { AppControlPlugin } from "@ohos-rs/ability-plugin-app-control";
import { ClipboardPlugin } from "@ohos-rs/ability-plugin-clipboard";
import { FilesPlugin } from "@ohos-rs/ability-plugin-files";
import { MenuPlugin } from "@ohos-rs/ability-plugin-menu";
import { NotificationPlugin } from "@ohos-rs/ability-plugin-notification";
import { PermissionPlugin } from "@ohos-rs/ability-plugin-permission";
import { SystemStatePlugin } from "@ohos-rs/ability-plugin-system-state";
import { UrlPlugin } from "@ohos-rs/ability-plugin-url";
import { WindowPlugin } from "@ohos-rs/ability-plugin-window";
import { AudioPlugin } from "../plugins/AudioPlugin";
import { BadgePlugin } from "../plugins/BadgePlugin";
import * as nativeModule from "libopenharmony_ability.so";

const HOST_HOME = "/storage/Users/currentUser";
const FULL_DISK_PERMISSION: Permissions = "ohos.permission.ACCESS_USER_FULL_DISK";
const WATCHED_PERMISSIONS: Array<Permissions> = [FULL_DISK_PERMISSION];

export default class EntryAbility extends NativeAbility {
  public moduleName: string = "openharmony_ability";
  public defaultPage: boolean = true;
  public bridgePlugins = [
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new FilesPlugin()),
    // The GPUI tab bar hosts the application-menu button on OHOS; hide the
    // 40vp native menu row while keeping the native popup/accelerator bridge.
    new LazyPlugin(() => new MenuPlugin({ showMenuBar: false })),
    new LazyPlugin(() => new NotificationPlugin({ scheme: "gpui-notification" })),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
    new LazyPlugin(() => new AudioPlugin()),
    new LazyPlugin(() => new BadgePlugin()),
  ];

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
      console.info("Herdr full-disk permission state changed to granted");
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
    const bakedHome = this.bakedFile("host-home").trim();
    const home = bakedHome.startsWith("/") ? bakedHome : HOST_HOME;
    try {
      return fs.listFileSync(home, { listNum: 1 }).length > 0;
    } catch (error) {
      return false;
    }
  }

  /**
   * The native entry reads `host-home` from the app's files directory and points
   * HERDR_APP_HOME at `<home>/.config/herdr-app`, so the host folder is the live
   * config for both the app and agents. A HAP without the file keeps the
   * sandbox folder.
   *
   * `herdr-app install` bakes the file into the HAP under `resfile`, which the
   * system unpacks next to the installed module; `Context.resourceDir` is that
   * directory. Entries injected into a built HAP are not served by the resource
   * manager, so the rawfile copy only stays as a fallback for older installers.
   */
  private bakedFile(name: string): string {
    try {
      const text = fs.readTextSync(`${this.context.resourceDir}/resources/app/${name}`);
      if (text) {
        return text;
      }
    } catch (e) {
      // fall through to the rawfile copy
    }
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync(name);
      return util.TextDecoder.create("utf-8").decodeToString(bytes);
    } catch (e) {
      return "";
    }
  }

  private writeSandboxFile(dir: string, name: string, content: string): boolean {
    const target = `${dir}/${name}`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content);
      } finally {
        fs.closeSync(file.fd);
      }
      return true;
    } catch (e) {
      this.removeIfPresent(target);
      return false;
    }
  }

  private publishHostHome(): void {
    const dir = `${this.context.filesDir}/herdr-app`;
    const content = this.bakedFile("host-home");
    if (content && this.writeSandboxFile(dir, "host-home", content)) {
      this.migrateSandboxConfig(dir);
    }
    const harborMarker = `${dir}/harbor-core`;
    if (this.bakedFile("harbor-core")) {
      if (!this.writeSandboxFile(dir, "used-harbor", "1") ||
          !this.writeSandboxFile(dir, "harbor-core", "1")) {
        throw new Error("Unable to persist Herdr's managed mode");
      }
    } else if (fs.accessSync(harborMarker)) {
      // Preserve the transition before letting native code start a standalone core.
      if (!this.writeSandboxFile(dir, "used-harbor", "1")) {
        throw new Error("Unable to isolate standalone Herdr sessions");
      }
      fs.unlinkSync(harborMarker);
    }
  }

  private publishResourceDir(): void {
    const resourceDir = this.context.resourceDir;
    if (!resourceDir) {
      return;
    }
    this.writeSandboxFile(`${this.context.filesDir}/herdr-app`, "resource-dir", resourceDir);
  }

  /**
   * The first start after upgrading from the sandbox-only layout copies the
   * old config to the host folder, so layouts, mods and settings survive. The
   * host's bridge.conf is left alone; the installer owns it.
   */
  private migrateSandboxConfig(dir: string): void {
    let home = this.bakedFile("host-home").trim();
    if (!home.startsWith("/")) {
      return;
    }
    const target = `${home}/.config/herdr-app`;
    try {
      fs.mkdirSync(target, true);
      let initialized = false;
      try {
        initialized = fs.accessSync(`${target}/AGENTS.md`);
      } catch (e) {
        initialized = false;
      }
      if (initialized) {
        return;
      }
      const skip = ["bridge.conf", "harbor-core", "used-harbor", "standalone-after-harbor", "host-home",
        "data", "state", "frame", "telemetry", "window.json", "windows.json", "herdr-app.sock",
        "gpui-kit.d.ts", "herdr.d.ts", "installed.json", "seen.json"];
      for (const name of fs.listFileSync(dir)) {
        if (skip.includes(name)) {
          continue;
        }
        const src = `${dir}/${name}`;
        const dst = `${target}/${name}`;
        if (fs.lstatSync(src).isDirectory()) {
          fs.copyDirSync(src, dst, 1);
        } else {
          fs.copyFileSync(src, dst);
        }
      }
    } catch (e) {
      // The native side falls back to the sandbox when the host folder is not writable.
    }
  }

  /** Deletes `path` when it exists; failures are ignored on purpose. */
  private removeIfPresent(path: string): void {
    try {
      if (fs.accessSync(path)) {
        fs.unlinkSync(path);
      }
    } catch (ignored) {
      // nothing to remove
    }
  }

  private dispatchPendingProviderWant(): void {
    const reqPath = `${this.context.filesDir}/herdr-app/provider/pending-want.json`;
    let attempts = 0;
    const poll = (): void => {
      attempts += 1;
      try {
        if (fs.accessSync(reqPath)) {
          const raw = fs.readTextSync(reqPath);
          this.removeIfPresent(reqPath);
          const req = JSON.parse(raw) as Record<string, string>;
          const want: Want = {
            bundleName: req["harbor_bundle"] || "com.social4hyq.harbor",
            abilityName: "EntryAbility",
            action: req["action"],
            parameters: {
              "provider_id": req["provider_id"] || "",
              "pubkey": req["pubkey"] || "",
              "hide": true,
            },
          };
          this.context.startAbility(want).catch(() => {
            // Harbor not installed or busy; Rust falls back to local core if needed.
          });
          return;
        }
      } catch (ignored) {
        // Not ready yet.
      }
      if (attempts < 50) {
        setTimeout(poll, 200);
      }
    };
    setTimeout(poll, 100);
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
      console.warn(`Herdr watch full-disk permission failed: ${failure.message ? failure.message : JSON.stringify(error)}`);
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
      console.warn(`Herdr restartApp deferred: ${failure.message ? failure.message : JSON.stringify(error)}`);
      this.context.eventHub.emit("herdrRestartRequired");
      return false;
    }
  }

  /**
   * Developer ID sideload installs only get host access after the user enables
   * ACCESS_USER_FULL_DISK in System Settings. Delay native initialization until
   * hasWeakSandboxAccess() is true; otherwise the native entry would read the
   * host home before it is writable and fall back to the sandbox config,
   * skipping the one-time host config migration.
   */
  private ensureNativeCreated(allowRestart: boolean): boolean {
    if (this.nativeCreated) {
      return true;
    }
    if (!this.hasWeakSandboxAccess()) {
      return false;
    }
    if (!this.grantedAtLaunch && !this.hasHostDirectoryAccess()) {
      console.info("Herdr full-disk permission granted mid-session but host directory is not yet mounted");
      if (allowRestart) {
        this.restartForFreshSandbox();
      } else {
        this.context.eventHub.emit("herdrRestartRequired");
      }
      return false;
    }
    const want = this.pendingWant;
    const launchParam = this.pendingLaunchParam;
    if (want === null || launchParam === null) {
      return false;
    }
    this.publishHostHome();
    this.nativeCreated = true;
    this.unregisterPermissionWatcher();
    this.publishResourceDir();
    super.onCreate(want, launchParam);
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
    if (typeof nativeModule.init !== "function") {
      throw new Error("GPUI example native module is unavailable");
    }
    this.pendingWant = want;
    this.pendingLaunchParam = launchParam;
    this.grantedAtLaunch = this.hasWeakSandboxAccess();
    this.dispatchPendingProviderWant();
    this.context.eventHub.on("herdrPermissionGranted", this.onPermissionGrantedEvent);
    this.context.eventHub.on("herdrRestartApp", this.onRestartAppEvent);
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
      windowStage.on("windowStageEvent", this.handlePermissionWindowStageEvent);
      this.windowStageEventWatched = true;
    } catch (error) {
      const failure = error as BusinessError;
      console.warn(`Herdr watch windowStageEvent failed: ${failure.message ? failure.message : JSON.stringify(error)}`);
    }
    console.info("Herdr waiting for full-disk file access permission");
    windowStage.loadContent("pages/Index").catch((error: BusinessError) => {
      console.error(`Herdr load permission guide failed: ${error.message ? error.message : JSON.stringify(error)}`);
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

  override onForeground(): void {
    if (this.nativeCreated) {
      super.onForeground();
    }
    this.activateNative(true);
  }

  override onDestroy(): Promise<void> {
    this.unregisterPermissionWatcher();
    this.unregisterWindowStageWatcher();
    this.context.eventHub.off("herdrPermissionGranted", this.onPermissionGrantedEvent);
    this.context.eventHub.off("herdrRestartApp", this.onRestartAppEvent);
    if (this.nativeCreated) {
      return super.onDestroy();
    }
    return Promise.resolve();
  }
}
