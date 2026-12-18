import { KeyboardAvoidMode } from '@kit.ArkUI';
import { fileIo } from '@kit.CoreFileKit';
import emitter from '@ohos.events.emitter';
import { AbilityConstant, abilityAccessCtrl, bundleManager, Permissions, Want } from '@kit.AbilityKit';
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
import { MenuPlugin } from '@ohos-rs/ability-plugin-menu';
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
    super.onCreate(want, launchParam);
    console.info(`WarpOHOS EntryAbility.onCreate completed in ${Date.now() - onCreateStart}ms`);
    const permissions: Array<Permissions> = [
      'ohos.permission.READ_PASTEBOARD',
      'ohos.permission.MICROPHONE',
    ];
    abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(this.context, permissions)
      .then((result) => {
        const authResults: number[] = result.authResults ?? [];
        const microphoneGranted: boolean = authResults.length > 1 && authResults[1] === 0;
        console.info(
          `WarpOHOS permissions authResults=${JSON.stringify(authResults)} microphone=${microphoneGranted}`,
        );
        AppStorage.setOrCreate('warpMicrophoneGranted', microphoneGranted);
        emitter.emit(
          { eventId: 9001, priority: emitter.EventPriority.HIGH },
          { data: { granted: microphoneGranted ? 1 : 0 } },
        );
      })
      .catch((error: Error) => {
        console.warn(`WarpOHOS permission request failed: ${error.message}`);
        AppStorage.setOrCreate('warpMicrophoneGranted', false);
        emitter.emit(
          { eventId: 9001, priority: emitter.EventPriority.HIGH },
          { data: { granted: 0 } },
        );
      });
  }

  public bridgePlugins = [
    new LazyPlugin(() => new MenuPlugin({ showMenuBar: false })),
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
