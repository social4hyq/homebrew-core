@Entry
@Component
struct StatusBarPage {
  build() {
    Row() {
      Column({ space: 4 }) {
        Text('服务坞')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#F2FBF9')
        Text('后台常驻中 · 右键查看服务快捷操作')
          .fontSize(11)
          .fontColor('#9EB7BA')
      }
      .alignItems(HorizontalAlign.Start)
      .padding(12)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#0E1D2A')
  }
}
