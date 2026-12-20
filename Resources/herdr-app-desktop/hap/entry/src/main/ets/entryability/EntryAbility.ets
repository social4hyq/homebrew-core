import { AbilityConstant, Want } from "@kit.AbilityKit";
import { util } from "@kit.ArkTS";
import { fileIo as fs } from "@kit.CoreFileKit";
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
    if (content && this.bakedFile("harbor-core")) {
      this.writeSandboxFile(dir, "harbor-core", "1");
    } else {
      this.removeIfPresent(`${dir}/harbor-core`);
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
      const skip = ["bridge.conf", "harbor-core", "host-home", "data", "frame", "telemetry", "window.json",
        "windows.json", "herdr-app.sock", "gpui-kit.d.ts", "herdr.d.ts", "installed.json", "seen.json"];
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

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== "function") {
      throw new Error("GPUI example native module is unavailable");
    }
    this.publishHostHome();
    this.publishResourceDir();
    this.dispatchPendingProviderWant();
    super.onCreate(want, launchParam);
  }
}
