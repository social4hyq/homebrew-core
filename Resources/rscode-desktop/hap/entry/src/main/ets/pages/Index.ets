import { common } from "@kit.AbilityKit";
import abilityAccessCtrl from "@ohos.abilityAccessCtrl";
import bundleManager from "@ohos.bundle.bundleManager";
import { BusinessError } from "@kit.BasicServicesKit";

@Entry
@Component
struct Index {
  @State private busy: boolean = false;
  @State private error: string = "";

  onPageShow(): void {
    this.notifyPermissionGranted();
  }

  private hasFullDiskPermission(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION,
      );
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        bundle.appInfo.accessTokenId, "ohos.permission.ACCESS_USER_FULL_DISK",
      ) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private notifyPermissionGranted(): void {
    if (!this.hasFullDiskPermission()) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.emit("rscodePermissionGranted");
  }

  private async requestFullDiskPermission(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.error = "";
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const result = await abilityAccessCtrl.createAtManager()
        .openPermissionOnSetting(context, "ohos.permission.ACCESS_USER_FULL_DISK");
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasFullDiskPermission()) {
        this.notifyPermissionGranted();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.error = "无法打开权限设置：" + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 14 }) {
      Text("授予文件访问权限")
        .fontSize(24)
        .fontWeight(FontWeight.Medium)
        .fontColor($r("app.color.text_primary"))
      Text("RSCode 需要访问本机用户目录以打开项目、使用终端并加载语言工具。请在系统设置中开启“允许访问全盘文件”后返回。")
        .fontColor($r("app.color.text_secondary"))
      Button(this.busy ? "正在打开设置…" : "去设置开启")
        .enabled(!this.busy)
        .onClick(() => {
          this.requestFullDiskPermission();
        })
      if (this.error.length > 0) {
        Text(this.error).fontColor($r("app.color.status_error"))
      }
    }
    .padding(24)
    .width("100%")
    .height("100%")
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor($r("app.color.window_base"))
  }
}
