@Entry
@Component
struct StatusBarPage {
  build() {
    Row() {
      Column() {
        Text('服务坞')
          .fontSize(14)
          .fontColor('#172D31')
      }
      .padding(12)
    }
    .width('100%')
    .height('100%')
  }
}
