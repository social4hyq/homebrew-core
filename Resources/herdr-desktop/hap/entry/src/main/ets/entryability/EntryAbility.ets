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
import * as nativeModule from "libopenharmony_ability.so";

export default class EntryAbility extends NativeAbility {
  public moduleName: string = "openharmony_ability";
  public defaultPage: boolean = true;
  public bridgePlugins = [
    new LazyPlugin(() => new AppControlPlugin()),
    new LazyPlugin(() => new ClipboardPlugin()),
    new LazyPlugin(() => new PermissionPlugin()),
    new LazyPlugin(() => new FilesPlugin()),
    new LazyPlugin(() => new MenuPlugin()),
    new LazyPlugin(() => new NotificationPlugin({ scheme: "gpui-notification" })),
    new LazyPlugin(() => new SystemStatePlugin()),
    new LazyPlugin(() => new UrlPlugin()),
    new LazyPlugin(() => new WindowPlugin()),
  ];

  /**
   * Point the app's config folder at the host's ~/.config/herdr-app when the
   * installer baked a host home into rawfile/host-home. The host folder is what
   * agents read and edit; the sandbox copy is migrated once and then linked.
   */
  private useHostConfig(): void {
    let home = "";
    try {
      const bytes = this.context.resourceManager.getRawFileContentSync("host-home");
      home = util.TextDecoder.create("utf-8").decodeToString(bytes).trim();
    } catch (e) {
      return;
    }
    if (!home.startsWith("/")) {
      return;
    }
    const dir = `${this.context.filesDir}/herdr-app`;
    const target = `${home}/.config/herdr-app`;
    try {
      fs.mkdirSync(target, true);
      let stat: fs.Stat | undefined;
      try {
        stat = fs.lstatSync(dir);
      } catch (e) {
        stat = undefined;
      }
      if (stat !== undefined && !stat.isSymbolicLink()) {
        let initialized = false;
        try {
          initialized = fs.accessSync(`${target}/AGENTS.md`);
        } catch (e) {
          initialized = false;
        }
        if (!initialized) {
          const skip = ["data", "frame", "telemetry", "window.json", "windows.json",
            "herdr-app.sock", "gpui-kit.d.ts", "herdr.d.ts", "installed.json", "seen.json"];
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
        }
        fs.renameSync(dir, `${dir}.sandbox-${Date.now()}`);
        stat = undefined;
      }
      if (stat === undefined) {
        fs.symlinkSync(target, dir);
      }
    } catch (e) {
      // The sandbox folder remains usable if the host link cannot be made.
    }
  }

  /**
   * `herdr-app install` bakes the core bridge's address and token into the HAP as rawfile/bridge.conf.
   * The native side reads it from the app's files directory, so copy it there before anything starts.
   * A HAP without the file removes an older copy: the app follows the HAP it was installed from.
   */
  private publishBridgeConfig(): void {
    const dir = `${this.context.filesDir}/herdr-app`;
    const target = `${dir}/bridge.conf`;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const content = this.context.resourceManager.getRawFileContentSync("bridge.conf");
      const file = fs.openSync(target, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(file.fd, content.buffer.slice(content.byteOffset, content.byteOffset + content.byteLength));
      } finally {
        fs.closeSync(file);
      }
    } catch (e) {
      try {
        if (fs.accessSync(target)) {
          fs.unlinkSync(target);
        }
      } catch (ignored) {
        // nothing to remove
      }
    }
  }

  override onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    if (typeof nativeModule.init !== "function") {
      throw new Error("GPUI example native module is unavailable");
    }
    this.useHostConfig();
    this.publishBridgeConfig();
    super.onCreate(want, launchParam);
  }
}
