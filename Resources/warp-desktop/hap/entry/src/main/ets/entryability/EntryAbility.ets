import { KeyboardAvoidMode } from '@kit.ArkUI';
import { AbilityConstant, abilityAccessCtrl, Permissions, Want } from '@kit.AbilityKit';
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

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    const permissions: Array<Permissions> = ['ohos.permission.READ_PASTEBOARD'];
    abilityAccessCtrl.createAtManager()
      .requestPermissionsFromUser(this.context, permissions)
      .then((result) => {
        console.info(`WarpOHOS clipboard permission authResults=${JSON.stringify(result.authResults)}`);
      })
      .catch((error: Error) => {
        console.warn(`WarpOHOS clipboard permission request failed: ${error.message}`);
      });
  }

  public bridgePlugins = [
    new LazyPlugin(() => new MenuPlugin()),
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
  ];
}
