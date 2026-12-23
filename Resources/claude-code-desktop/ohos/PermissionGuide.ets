import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';

@Entry
@Component
struct PermissionGuide {
  @State private busy: boolean = false;
  @State private error: string = '';

  onPageShow(): void {
    this.notifyPermissionGranted();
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

  private notifyPermissionGranted(): void {
    if (!this.hasRequiredAccess()) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.emit('claudePermissionGranted');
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
        this.notifyPermissionGranted();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.error = '无法打开权限设置：' + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Text('授予文件访问权限')
        .fontSize(24)
        .fontWeight(FontWeight.Medium)
        .fontColor('#fafafa')
      Text('Hybrora CC 需要访问本机用户目录以读取导入的 Claude 组件并启动内置 CLI。请在系统设置中开启“允许访问全盘文件”后返回。')
        .fontColor('#a1a1aa')
        .textAlign(TextAlign.Center)
      Button(this.busy ? '正在打开设置…' : '去设置开启')
        .enabled(!this.busy)
        .onClick(() => {
          this.requestFullDiskPermission();
        })
      if (this.error.length > 0) {
        Text(this.error).fontColor('#f87171')
      }
    }
    .padding(24)
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor('#111114')
  }
}
