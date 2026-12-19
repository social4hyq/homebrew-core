import { AbilityConstant, abilityAccessCtrl, Configuration, ConfigurationConstant, Permissions, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

export default class EntryAbility extends UIAbility {
  private pendingUri: string = '';
  private clipboardPermissionRequested: boolean = false;

  private requestClipboardPermission(): void {
    if (this.clipboardPermissionRequested) {
      return;
    }
    this.clipboardPermissionRequested = true;
    try {
      const manager = abilityAccessCtrl.createAtManager();
      manager.requestPermissionsFromUser(
        this.context,
        ['ohos.permission.READ_PASTEBOARD'] as Permissions[]
      ).catch(() => {});
    } catch (error) {
    }
  }

  private emitUri(uri: string): void {
    if (!uri) {
      return;
    }
    try {
      this.context.eventHub.emit('ghosttyUri', uri);
    } catch (error) {
    }
  }

  private emitColorMode(colorMode: ConfigurationConstant.ColorMode | undefined): void {
    try {
      this.context.eventHub.emit('systemColorMode',
        colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } catch (error) {
    }
  }

  onCreate(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    this.emitColorMode(this.context.config.colorMode);
    this.pendingUri = want.uri ?? '';
  }

  onNewWant(want: Want, _launchParam: AbilityConstant.LaunchParam): void {
    if (want.uri) {
      this.emitUri(want.uri);
    }
  }

  onBackground(): void {
    try {
      this.context.eventHub.emit('appBackground');
    } catch (error) {
    }
  }

  onConfigurationUpdate(newConfig: Configuration): void {
    this.emitColorMode(newConfig.colorMode);
  }

  onDestroy(): void {
    try {
      this.context.eventHub.emit('appDestroy');
    } catch (error) {
    }
  }

  onWindowStageCreate(stage: window.WindowStage): void {
    setTimeout(() => this.requestClipboardPermission(), 500);
    stage.loadContent('pages/Index', (err) => {
      if (!err && this.pendingUri.length > 0) {
        const uri = this.pendingUri;
        this.pendingUri = '';
        setTimeout(() => this.emitUri(uri), 250);
      }
    });
  }
}
