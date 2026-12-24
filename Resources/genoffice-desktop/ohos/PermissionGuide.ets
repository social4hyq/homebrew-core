import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

@Entry
@Component
struct PermissionGuide {
  @State private busy: boolean = false;
  @State private waitingForGrant: boolean = false;
  @State private needsRestart: boolean = false;
  @State private error: string = '';

  private pollTimer: number = -1;

  private readonly onRestartRequired = (): void => {
    this.stopPolling();
    this.needsRestart = true;
    this.waitingForGrant = false;
    this.error = '';
  };

  aboutToAppear(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.on('genofficeRestartRequired', this.onRestartRequired);
  }

  aboutToDisappear(): void {
    this.stopPolling();
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.off('genofficeRestartRequired', this.onRestartRequired);
  }

  onPageShow(): void {
    this.checkAndNotify(false);
  }

  private hasRequiredAccess(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      const manager = abilityAccessCtrl.createAtManager();
      const tokenId = bundle.appInfo.accessTokenId;
      if (manager.checkAccessTokenSync(tokenId, 'ohos.permission.CUSTOM_SANDBOX') !==
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED) {
        return false;
      }
      return manager.checkAccessTokenSync(tokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED ||
        manager.checkAccessTokenSync(tokenId, 'ohos.permission.READ_WRITE_USER_FILE') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private startPolling(): void {
    if (this.pollTimer >= 0) {
      return;
    }
    this.pollTimer = setInterval(() => {
      if (this.hasRequiredAccess()) {
        this.stopPolling();
        this.notifyPermissionGranted();
      }
    }, 1000);
  }

  private stopPolling(): void {
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  private notifyPermissionGranted(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.emit('genofficePermissionGranted');
  }

  private checkAndNotify(showHintWhenDenied: boolean): void {
    if (this.hasRequiredAccess()) {
      this.stopPolling();
      this.error = '';
      this.notifyPermissionGranted();
      return;
    }
    if (showHintWhenDenied) {
      this.error = '尚未检测到已开启“允许访问全盘文件”，请确认系统设置中的开关已打开。';
    }
  }

  private requestRestart(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.emit('genofficeRestartApp');
  }

  private async requestFullDiskPermission(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const result = await abilityAccessCtrl.createAtManager()
        .openPermissionOnSetting(context, 'ohos.permission.ACCESS_USER_FULL_DISK');
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasRequiredAccess()) {
        this.stopPolling();
        this.notifyPermissionGranted();
      } else if (result === abilityAccessCtrl.SelectedResult.OPENED) {
        this.waitingForGrant = true;
        this.startPolling();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.error = '无法打开权限设置：' + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column() {
      Column({ space: 16 }) {
        Image($r('app.media.startIcon'))
          .width(56)
          .height(56)
          .borderRadius(12)

        Text(this.needsRestart
          ? '权限已开启'
          : (this.waitingForGrant ? '等待开启全盘文件访问' : '允许 GenOffice 访问本机文件'))
          .fontSize(22)
          .fontWeight(FontWeight.Medium)
          .fontColor('#182431')
          .textAlign(TextAlign.Center)

        Text(this.needsRestart
          ? '已获得全盘文件访问权限，重新加载应用后即可进入 GenOffice。'
          : (this.waitingForGrant
            ? '请在系统设置中开启“允许访问全盘文件”。开启后会自动进入 GenOffice，无需手动重开。'
            : 'GenOffice 需要访问本机用户目录以打开和保存文档、读取配置并启动本地处理引擎。仅需在首次启动时开启一次“允许访问全盘文件”。'))
          .fontSize(14)
          .lineHeight(22)
          .fontColor('#5E6573')
          .textAlign(TextAlign.Center)

        if (this.needsRestart) {
          Button('立即启动 GenOffice')
            .width('100%')
            .height(40)
            .backgroundColor('#0A59F7')
            .fontColor('#FFFFFF')
            .onClick(() => { this.requestRestart(); })
        } else if (this.waitingForGrant) {
          Button('我已开启，立即继续')
            .width('100%')
            .height(40)
            .backgroundColor('#0A59F7')
            .fontColor('#FFFFFF')
            .onClick(() => { this.checkAndNotify(true); })
          Text(this.busy ? '正在打开设置…' : '重新打开系统设置')
            .fontSize(14)
            .fontColor('#0A59F7')
            .onClick(() => { this.requestFullDiskPermission(); })
        } else {
          Button(this.busy ? '正在打开设置…' : '前往系统设置开启')
            .width('100%')
            .height(40)
            .enabled(!this.busy)
            .backgroundColor('#0A59F7')
            .fontColor('#FFFFFF')
            .onClick(() => { this.requestFullDiskPermission(); })
        }

        if (this.error.length > 0) {
          Text(this.error)
            .fontSize(13)
            .fontColor('#E84026')
            .textAlign(TextAlign.Center)
        }
      }
      .width('100%')
      .constraintSize({ maxWidth: 440 })
      .padding(28)
      .borderRadius(16)
      .backgroundColor('#FFFFFF')
      .border({ width: 1, color: '#E3E6EA' })
      .alignItems(HorizontalAlign.Center)
    }
    .padding(24)
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#F1F3F5')
  }
}
