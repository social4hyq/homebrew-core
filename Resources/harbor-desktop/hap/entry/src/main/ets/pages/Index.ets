import { DaemonController } from '../daemon/DaemonController';

@Entry
@Component
struct Index {
  @State statusText: string = '';
  @State prefixText: string = '';
  private daemon: DaemonController = new DaemonController();

  aboutToAppear(): void {
    this.refresh();
  }

  private refresh(): void {
    this.statusText = this.daemon.statusText();
    this.prefixText = this.daemon.prefixPath();
  }

  build() {
    Column({ space: 16 }) {
      Text('服务坞')
        .fontSize(30)
        .fontWeight(FontWeight.Bold)
        .fontColor('#172D31')
      Text('Harbor · ohos-systemd 用户态服务管理器')
        .fontSize(16)
        .fontColor('#516A6D')
      Text(this.statusText)
        .fontSize(18)
        .fontWeight(FontWeight.Medium)
        .fontColor('#076452')
        .padding(16)
        .backgroundColor('#DEF2EA')
        .borderRadius(12)
      Button('刷新状态')
        .onClick(() => {
          this.refresh();
        })
      Text('关闭窗口后会缩到系统托盘继续运行；在系统设置中开启“开机自启动”后，开机时会直接通过托盘运行并拉起已启用的服务。')
        .fontSize(14)
        .fontColor('#516A6D')
        .textAlign(TextAlign.Center)
        .padding({ left: 32, right: 32 })
      Text('安装前缀：' + this.prefixText)
        .fontSize(12)
        .fontColor('#8A9A9C')
        .padding({ left: 24, right: 24 })
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#F4F6F4')
  }
}
