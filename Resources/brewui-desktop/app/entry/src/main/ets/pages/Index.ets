import { common } from '@kit.AbilityKit';
import abilityAccessCtrl from '@ohos.abilityAccessCtrl';
import bundleManager from '@ohos.bundle.bundleManager';
import { BusinessError } from '@kit.BasicServicesKit';
import { window } from '@kit.ArkUI';
import fs from '@ohos.file.fs';
import http from '@ohos.net.http';

interface ReadyResponse {
  ready: boolean;
}

@Entry
@Component
struct Index {
  @State private token: string = '';
  @State private busy: boolean = false;
  @State private error: string = '';
  @State private hasSavedToken: boolean = false;
  @State private showPairing: boolean = false;

  private tokenPath(): string {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    return `${context.filesDir}/brewui-sideload-token`;
  }

  aboutToAppear(): void {
    const token = this.savedToken();
    this.hasSavedToken = token.length > 0;
  }

  onPageShow(): void {
    this.notifyPermissionGranted();
  }

  private hasFullDiskPermission(): boolean {
    try {
      const bundle = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        bundle.appInfo.accessTokenId, 'ohos.permission.ACCESS_USER_FULL_DISK') ===
        abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (error) {
      return false;
    }
  }

  private notifyPermissionGranted(): void {
    if (!this.hasFullDiskPermission()) {
      return;
    }
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    context.eventHub.emit('brewuiPermissionGranted');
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
      if (result === abilityAccessCtrl.SelectedResult.GRANTED || this.hasFullDiskPermission()) {
        this.notifyPermissionGranted();
      }
    } catch (error) {
      const failure = error as BusinessError;
      this.error = '无法打开权限设置：' + (failure.message ? failure.message : JSON.stringify(error));
    } finally {
      this.busy = false;
    }
  }

  private savedToken(): string {
    try {
      const token = fs.readTextSync(this.tokenPath()).trim();
      return /^[0-9a-f]{64}$/.test(token) ? token : '';
    } catch (error) {
      return '';
    }
  }

  private async connect(rawToken: string): Promise<void> {
    const token = rawToken.trim();
    if (this.busy) {
      return;
    }
    if (!/^[0-9a-f]{64}$/.test(token)) {
      this.error = '请输入 brewui-host --pair 输出的 64 位配对码。';
      return;
    }
    this.busy = true;
    this.error = '';
    const request = http.createHttp();
    try {
      const response = await request.request('http://127.0.0.1:19877/ready', {
        method: http.RequestMethod.GET,
        header: { 'Authorization': `Bearer ${token}` },
        usingProxy: false,
        connectTimeout: 1500,
        readTimeout: 1500,
        expectDataType: http.HttpDataType.STRING,
      });
      if (response.responseCode === 401) {
        this.error = '配对码与执行端不匹配。请重新运行 brewui-host --pair。';
        return;
      }
      if (response.responseCode !== 200 || (JSON.parse(response.result as string) as ReadyResponse).ready !== true) {
        this.error = '本机执行端返回了意外的响应。';
        return;
      }
    } catch (error) {
      this.error = '无法连接本机执行端。请确认服务已启动，再重试。';
      return;
    } finally {
      request.destroy();
      if (this.error.length > 0) {
        this.busy = false;
      }
    }

    try {
      if (token !== this.savedToken()) {
        const path = this.tokenPath();
        const temp = `${path}.tmp`;
        const file = fs.openSync(temp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
        try {
          fs.writeSync(file.fd, token);
        } finally {
          fs.closeSync(file.fd);
        }
        fs.renameSync(temp, path);
      }
      this.hasSavedToken = true;
      this.token = '';
      await window.findWindow(this.getUIContext().getWindowName()).loadContentByName('NativeAbility');
    } catch (error) {
      this.error = '无法保存配对或打开 BrewUI。请重试。';
    } finally {
      this.busy = false;
    }
  }

  @Builder
  permissionCard() {
    Text('授予文件访问权限').fontSize(24).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
    Text('BrewUI 需要访问本机用户目录以启动 Homebrew 执行端。请在系统设置中开启“允许访问全盘文件”后返回。')
      .fontColor($r('app.color.text_secondary'))
    Button(this.busy ? '正在打开设置…' : '去设置开启')
      .enabled(!this.busy)
      .onClick(() => { this.requestFullDiskPermission(); })
    Text('改用配对码连接用户服务')
      .fontSize(14)
      .fontColor($r('app.color.text_secondary'))
      .onClick(() => { this.showPairing = true; this.error = ''; })
  }

  @Builder
  pairingCard() {
    Text('连接本机 Homebrew').fontSize(24).fontWeight(FontWeight.Medium).fontColor($r('app.color.text_primary'))
    Text('BrewUI 通过用户服务管理已有的 Homebrew。在本机终端运行：')
      .fontColor($r('app.color.text_secondary'))
    Text('brew install social4hyq/core/brewui-desktop\nbrew-services start brewui-desktop\nbrewui-host --pair')
      .fontFamily('monospace')
      .fontColor($r('app.color.text_primary'))
      .copyOption(CopyOptions.LocalDevice)
    TextInput({ text: this.token, placeholder: '粘贴配对码' })
      .type(InputType.Password)
      .enabled(!this.busy)
      .onChange((value: string) => { this.token = value; })
      .onSubmit(() => { this.connect(this.token.length > 0 ? this.token : this.savedToken()); })
    Button(this.busy ? '正在连接…' : (this.hasSavedToken && !this.token ? '重试连接' : '配对并连接'))
      .enabled(!this.busy && (this.hasSavedToken || this.token.length > 0))
      .onClick(() => { this.connect(this.token.length > 0 ? this.token : this.savedToken()); })
    Text('返回文件访问授权')
      .fontSize(14)
      .fontColor($r('app.color.text_secondary'))
      .onClick(() => { this.showPairing = false; this.error = ''; })
  }

  build() {
    Column({ space: 14 }) {
      if (this.showPairing) {
        this.pairingCard()
      } else {
        this.permissionCard()
      }
      if (this.error.length > 0) {
        Text(this.error).fontColor($r('app.color.status_error'))
      }
    }
    .padding(24)
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor($r('app.color.window_base'))
  }
}
