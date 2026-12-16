@Entry
@Component
struct StatusBarPage {
  build() {
    Row() {
      Column({ space: 4 }) {
        Text('Warp')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F2FBF9')
        Text('正在后台运行 · 右键查看窗口快捷操作')
          .fontSize(11)
          .fontColor('#9EB7BA')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#121826')
  }
}
